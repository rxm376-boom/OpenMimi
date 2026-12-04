defmodule AutogenesisWeb.UserChannel do
  @moduledoc """
  Per-user channel for cross-build operations and notifications.
  Topic: "user:<user_id>" — only the matching user can join.

  Client → server:
    "create_build"  → {prompt, user_context}
    "list_builds"   → {}
    "list_occasions"   → {}
    "dismiss_occasion" → {key}
    "delete_build"  → {build_id}
    "update_title"  → {build_id, title}

  Server → client (pushes):
    "build_complete"      — full state payload for newly generated build
    "build_failed"        — {build_id, error}
    "evolution_complete"  — full state payload after evolution
    "evolution_failed"    — {build_id, error}
    "new_invite"          — {invite}
  """

  # SPLIT: lib/autogenesis_web/channels/user_channel/*.ex
  # Every handle_in/3 and handle_info/2 clause lives here, in order. The private
  # helpers they call live in AutogenesisWeb.UserChannel.Helpers.

  use Phoenix.Channel

  alias Autogenesis.{Builds, Sandbox}
  alias AutogenesisWeb.ChannelSerializers, as: S
  alias Autogenesis.{Accounts, Social, Templates, Notifications}

  @impl true
  def join("user:" <> user_id, params, socket) do
    Autogenesis.Obs.channel_meta(socket, "user:" <> user_id)
    cond do
      String.to_integer(user_id) != socket.assigns.user_id ->
        {:error, %{reason: "forbidden"}}

      # The socket token is a stateless Phoenix.Token — it stays signature-valid
      # for its full max_age even after the account is deleted. Re-check that the
      # user still exists at join time so a deleted account's leftover token
      # can't reconnect (e.g. after a page refresh) and drive handlers that would
      # then crash on a missing row. The client reads this reason to log out.
      Accounts.get_user(socket.assigns.user_id) == nil ->
        {:error, %{reason: "account_deleted"}}

      true ->
        # CAPABILITY LAYER: the device's own locale, which the BUILD channel has
        # taken since Phase 2 and this one never did — so every caller facet
        # derived on this socket (currency above all) fell back to the stored
        # preference, which almost nobody sets, and then to "US". It is what
        # tells a new event whose money it is in.
        # The ZONE rides along with the tag, and it is the better of the two
        # for the one question that asks where somebody LIVES rather than
        # what they read (`Occasions.country_for/2`).
        join_user_channel(
          user_id,
          socket
          |> assign(:device_locale, AutogenesisWeb.UserChannel.Helpers.device_tag(params))
          |> assign(:device_timezone, AutogenesisWeb.UserChannel.Helpers.device_zone(params))
        )
    end
  end

  defp join_user_channel(user_id, socket) do
    # The server-truth session signal ("session_started") is recorded ONCE per
    # websocket, in UserSocket.connect/3, where the validated client
    # descriptor (install_id, platform, conn_id) is in hand. It used to fire
    # here as well, so every session counted twice — once attributed, once
    # bare.

    Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_notifications_#{user_id}")
    Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_builds_#{user_id}")
    Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_friend_events_#{user_id}")
    Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_dm_#{user_id}")

    # Live activity feed: subscribe to each build the user is a member of so
    # new dispatch events (and reaction changes) stream in with no refetch.
    for bid <- Sandbox.member_build_ids(socket.assigns.user_id) do
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_activity:#{bid}")
    end

    {:ok, assign(socket, :device_location, nil)}
  end

  # =====================================================================
  # CLIENT → SERVER
  # =====================================================================

  # Batched client funnel events (screen/tab views, app opens, build opens,
  # onboarding progression) — the durable half of "what did this user actually
  # do?". Design per AUTH_OBSERVABILITY_PLAN P1.6: batch client-side, flush
  # over the already-open user channel, never one push per screen. The event
  # vocabulary and props whitelist live in Autogenesis.Funnel — an unknown
  # event is dropped there, so a stale client can never pollute the table.
  # Best-effort by construction: Funnel.track swallows failures, this handler
  # always replies :ok, and user_id comes from the SOCKET, never the payload.
  @track_events_max_batch 25
  @track_events_str_keys ~w(install_id client_session_id platform app_version os_version device_model dist_channel)

  @impl true
  # A granted event operator can use the full app but cannot establish
  # an independent login or bind a new device to the person's identity.
  def handle_in(event, _, %{assigns: %{agent_browser: _}} = socket)
      when event in ~w(change_password delete_account register_push_token absorb_guest) do
    {:reply, {:error, %{code: "account_verification_required", message: "Sign in directly to change account credentials or devices."}}, socket}
  end

  def handle_in("track_events", %{"events" => events}, socket) when is_list(events) do
    if Autogenesis.SpamGuard.allow?({:track_events, socket.assigns.user_id}, [{30, 60}]) do
      events
      |> Enum.take(@track_events_max_batch)
      |> Enum.each(fn
        %{"event" => event} = e when is_binary(event) ->
          base = %{user_id: socket.assigns.user_id, props: Map.get(e, "props")}

          with_build =
            case Map.get(e, "build_id") do
              bid when is_integer(bid) -> Map.put(base, :build_id, bid)
              _ -> base
            end

          attrs =
            Enum.reduce(@track_events_str_keys, with_build, fn k, acc ->
              case Map.get(e, k) do
                v when is_binary(v) and v != "" -> Map.put(acc, String.to_atom(k), v)
                _ -> acc
              end
            end)

          Autogenesis.Funnel.track(event, attrs)

        _ ->
          :ok
      end)
    end

    {:reply, :ok, socket}
  end

  def handle_in("track_events", _params, socket), do: {:reply, :ok, socket}

  @impl true
  def handle_in("create_build", %{"prompt" => prompt} = params, socket) do
    user_id = socket.assigns.user_id

    # Daily generation quota (cost gate): every build is an LLM call the
    # platform pays for — bound a scripted client / stuck retry loop.
    case Autogenesis.SpamGuard.check_generation_quota(:builds, user_id) do
      {:error, msg} ->
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      :ok ->
        user = Autogenesis.Accounts.get_user!(user_id)

        # Prefer socket-level coords (reported on connect via report_location).
        # Fall back to params-level coords if present (older client builds,
        # or future per-request override). Empty map if neither.
        user_context =
          case AutogenesisWeb.UserChannel.Helpers.build_user_context(socket) do
            %{} = ctx when map_size(ctx) > 0 -> ctx
            _ -> AutogenesisWeb.UserChannel.Helpers.extract_user_context(params)
          end

        attachments = Autogenesis.Uploads.sanitize_descriptors(params["attachments"])

        # EVENTS PIVOT (creation contract): the create sheet's two declared
        # parameters, whitelisted HERE at the socket boundary. They travel as
        # intent, and every persisted effect still runs through a guarded
        # write path (lifecycle_changeset / set_visibility) downstream.
        #   time_shape: %{"lifecycle" => <valid lifecycle>, "param" => <str>}
        #   audience:   "invite_only" | "link"   (an old client's "public" = link)
        creation_opts =
          declared_facts(params) ++
            [
              # (A `look` key, from the retired "Pick a look", is ignored:
              # CLEANUP-PLAN §9 row 5.)
              # PLACE VOTE (creation contract): the host said the GROUP picks
              # where. A generation-time constraint — the platform already owns the bridge that settles a venue from a
              # page vote (Poll's "settles": "place"), and this is the host
              # saying up front that they want one, so the builder designs the
              # page around the vote instead of inventing a venue.
              declared_place_vote: params["place_vote"] == true,
              # Not a declaration — context. The create page no longer sends a
              # hardcoded "USD" beside a cost, so this is what tells the event
              # whose money it is in.
              owner_locale: socket.assigns[:device_locale],
              # WALK 2026-10-09 F13: the device's own zone, for an event the
              # sentence makes online (`AI.build_app` – the one inference the
              # details sheet makes when a host picks Online by hand).
              creator_zone: socket.assigns[:device_timezone],
              # CREATE-PLAN §0: the device's own date, so intake resolves
              # "tonight" against the day the person is having rather than the
              # day the server is. Clamped and validated inside Intake; an
              # older client sends nothing and gets UTC exactly as before.
              today: AutogenesisWeb.UserChannel.Helpers.creator_today(params["today"])
            ]

        %{build: build} =
          Builds.create_from_prompt(prompt, user, user_context, attachments, creation_opts)

        # Lifecycle fact that survives the build row + the funnel's missing
        # head (generation_succeeded/failed already emit from AI at the tail).
        Autogenesis.BuildEvents.record(build.id, user_id, "created")

        # MULTIDAY-PLAN §8: how many days the host declared (1 for one day).
        # `when` (owner, Sep 26 2026 – the sentence lane lost its When chips):
        # "declared" when the host picked the time on the sheet, "sentence"
        # when Mimi had to read it from the words. Joined with the row's
        # lifecycle afterwards, "sentence" with a day set is a sentence that
        # carried its own when.
        Autogenesis.Funnel.track("generation_started", %{
          user_id: user_id,
          build_id: build.id,
          props: %{
            "days" => AutogenesisWeb.UserChannel.Helpers.declared_days(params["time_shape"]),
            "when" => if(is_map(params["time_shape"]) and map_size(params["time_shape"]) > 0, do: "declared", else: "sentence")
          }
        })

        # The card URL rides the reply so the wait screen can start loading the
        # event's share card on the tap. It is a token signature, not a render —
        # the picture is drawn on first fetch. Deliberately NOT added to
        # build_summary: that payload is per row on every home load, and only
        # the build being created needs this.
        {:reply,
         {:ok,
          %{
            build: S.build_summary(build, "owner"),
            card: Autogenesis.ShareCard.email_image_url(build)
          }}, socket}
    end
  end

  def handle_in("create_build", _params, socket) do
    {:reply, {:error, %{message: "Missing prompt"}}, socket}
  end

  # TRY AGAIN on a failed build (PRODUCT-FLOW "A failed build is a dead end"):
  # the same request, on the same row, charged like a new one – the failure
  # already gave its slot back (`SpamGuard.refund_generation_quota/2`).
  def handle_in("retry_build", %{"build_id" => build_id}, socket) do
    user_id = socket.assigns.user_id

    with id when is_integer(id) <- AutogenesisWeb.UserChannel.Helpers.normalize_build_id(build_id),
         :ok <- Autogenesis.SpamGuard.check_generation_quota(:builds, user_id),
         {:ok, build} <- Builds.retry_generation(id, user_id) do
      Autogenesis.BuildEvents.record(build.id, user_id, "retried")
      Autogenesis.Funnel.track("generation_retried", %{user_id: user_id, build_id: build.id})
      {:reply, {:ok, %{build: S.build_summary(build, "owner")}}, socket}
    else
      {:error, msg} when is_binary(msg) ->
        {:reply, {:error, %{code: "rate_limited", message: msg}}, socket}

      {:error, :not_failed} ->
        {:reply, {:error, %{code: "not_failed", message: "That one is already on its way."}}, socket}

      _ ->
        {:reply, {:error, %{code: "gone", message: "That can't be tried again – start it fresh from Create event."}}, socket}
    end
  end

  # SUBJECT-MODEL CLARIFICATION answer: one tap on the question chips resumes
  # the paused generation with the declared topology. "auto" = the "You choose"
  # chip (adopt intake's best guess). No generation quota check — the quota was
  # charged when the build was created; this only resumes it. Owner-gated in
  # Builds.answer_clarification.
  def handle_in("answer_build_question", %{"build_id" => build_id, "choice" => choice}, socket)
      when is_integer(build_id) and is_binary(choice) do
    case Builds.answer_clarification(build_id, socket.assigns.user_id, choice) do
      {:ok, build} ->
        {:reply, {:ok, %{build: S.build_summary(build, "owner")}}, socket}

      {:error, :no_pending_question} ->
        # The timed fallback (or another device) already proceeded — not an
        # error worth alarming over; the client shows "already building".
        {:reply, {:error, %{code: "no_pending_question", message: "Already building"}}, socket}

      {:error, :not_owner} ->
        {:reply, {:error, %{code: "forbidden", message: "Not your event"}}, socket}

      {:error, _changeset} ->
        {:reply, {:error, %{message: "That wasn't a valid choice"}}, socket}
    end
  end

  def handle_in("answer_build_question", _params, socket) do
    {:reply, {:error, %{message: "Missing build_id or choice"}}, socket}
  end

  # CREATE-PLAN §3 — THE CONFIRM'S DOOR, and the FOURTH onto one writer.
  #
  # The create sheet asks for a sentence and nothing else, so every other fact
  # about an event is now either read out of that sentence or set here, from
  # the wait screen, while the page is still being built. It deliberately does
  # NOT care whether generation has finished: the page BINDS the event's date,
  # venue and address rather than copying them (MASTHEAD-PLAN), so a fact set
  # at second nine and a fact set at second four hundred cost exactly the same.
  #
  # ONE WHITELIST (`declared_facts/1`) AND ONE WRITER
  # (`Builds.apply_creation_declarations/3`), shared with create, the gallery
  # clone and the past door. A second hand-kept list is a second place for a
  # declaration to go missing, which is exactly how `setting` was lost for
  # weeks — `create_contract_test` pins all four doors against the one list.
  #
  # ANY HOST (owner, Oct 2 2026: "make sure that what should be co-host
  # editable is"). The event's name, When, Where and Who are not on the list
  # of what stays the owner's (UX-AUDIT-12 H3: who co-hosts, handing over, run
  # it again, start over and delete, the owner's email, "let Mimi shape the
  # page"), and everything underneath – the rename, `set_visibility`, the
  # place – was already any host's. Hosting it AS A TEAM stays the owner's:
  # `owner_only_facts/3` takes the team out of a co-host's call.
  def handle_in("set_build_facts", %{"build_id" => build_id} = params, socket) do
    user_id = socket.assigns.user_id

    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = build ->
        cond do
          not Autogenesis.Sandbox.host?(build, user_id) ->
            {:reply, {:error, %{message: "Only the hosts can change this"}}, socket}

          refusal = owner_only_refusal(params, build, user_id) ->
            {:reply, {:error, %{message: refusal}}, socket}

          true ->
            params = owner_only_facts(params, build, user_id)
            # The event's currency follows the OWNER's device, never a co-host's.
            locale = if build.owner_id == user_id, do: socket.assigns[:device_locale]

            with {:ok, facts} <- check_build_facts(build, params, locale),
                 {:ok, fresh} <- apply_build_facts(build, user_id, params, facts) do
              role = if build.owner_id == user_id, do: "owner", else: "cohost"
              {:reply, {:ok, %{facts: S.build_facts(fresh), build: S.build_summary(fresh, role)}}, socket}
            else
              {:error, body} -> {:reply, {:error, body}, socket}
            end
        end

      _ ->
        {:reply, {:error, %{message: "Event not found"}}, socket}
    end
  end
  def handle_in("set_build_facts", _params, socket) do
    {:reply, {:error, %{message: "Missing build_id"}}, socket}
  end

  # "LET MIMI HANDLE IT ALL" on the create wait screen (owner, Sep 17 2026) –
  # the same shortcut as the desk's (`Manager.handle_all/2`), from the one
  # screen that has no event channel yet. The owner's own new event only.
  def handle_in("mimi_handle_all", %{"build_id" => build_id} = params, socket) do
    user_id = socket.assigns.user_id

    case Autogenesis.Sandbox.get_build(build_id) do
      %{owner_id: ^user_id} = build ->
        {:ok, settings} = Autogenesis.Manager.handle_all(build, owner?: true)

        Autogenesis.Funnel.track("mimi_handle_all", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"door" => to_string(params["door"] || "create"), "by" => "owner"}
        })

        {:reply, {:ok, %{"manager" => settings}}, socket}

      _ ->
        {:reply, {:error, %{message: "Only the owner can do that."}}, socket}
    end
  end

  def handle_in("mimi_handle_all_preview", %{"build_id" => build_id}, socket) do
    user_id = socket.assigns.user_id

    case Autogenesis.Sandbox.get_build(build_id) do
      %{owner_id: ^user_id} = build ->
        {:reply, {:ok, %{"messages" => Autogenesis.Manager.handle_all_preview(build)}}, socket}

      _ ->
        {:reply, {:ok, %{"messages" => []}}, socket}
    end
  end

  # Presign a prompt-time upload (design-inspiration image or CSV dataset).
  # Validation (type/extension allowlist, per-user key namespace, the declared
  # `size` against the kind's cap, size + content type SIGNED into the link,
  # per-account burst and daily quotas) lives in Autogenesis.Uploads.
  #
  # RATE-LIMITED HERE TOO. This door had no ceiling at all, so one socket was
  # an unbounded mint of write credentials; the account-wide quota in
  # `presign/5` is the daily bound, this is the per-minute one for the door.
  @prompt_upload_limits [{20, 60}, {300, 86_400}]

  def handle_in(
        "request_prompt_upload_url",
        %{"filename" => filename, "content_type" => content_type, "kind" => kind} = params,
        socket
      )
      when is_binary(filename) and is_binary(content_type) and kind in ["image", "csv", "pdf"] do
    user_id = socket.assigns.user_id

    if Autogenesis.SpamGuard.allow?({:prompt_upload, user_id}, @prompt_upload_limits) do
      case Autogenesis.Uploads.presign(user_id, filename, content_type, kind, size: params["size"], door: "prompt") do
        {:ok, %{upload_url: upload_url, file_url: file_url}} ->
          {:reply, {:ok, %{"upload_url" => upload_url, "file_url" => file_url}}, socket}

        {:error, msg} ->
          {:reply, {:error, %{"code" => "invalid", "message" => msg}}, socket}
      end
    else
      Autogenesis.Uploads.track_refusal("rate_limited", kind, user_id, door: "prompt")

      {:reply,
       {:error, %{"code" => "rate_limited", "message" => "You're adding files a bit too fast – give it a moment and try again."}},
       socket}
    end
  end

  def handle_in("request_prompt_upload_url", _params, socket) do
    {:reply,
     {:error, %{"code" => "bad_request", "message" => "filename, content_type, kind required"}},
     socket}
  end

  # VideoEmbed in-app video upload. Returns a Cloudflare Stream one-time
  # direct-upload URL + the playback/thumbnail URLs. The client uploads bytes
  # straight to Cloudflare (never through us); Cloudflare transcodes for
  # cross-device playback. See Autogenesis.Uploads.Stream.
  # RESUMABLE (tus) video upload — the client sends the exact byte size and
  # gets back a tus endpoint it uploads to in chunks, resuming after network
  # drops / app backgrounding. Preferred path; the one-shot handler below
  # stays for older clients.
  def handle_in("request_video_tus_upload", %{"size" => size}, socket)
      when is_integer(size) and size > 0 do
    case Autogenesis.Uploads.Stream.create_tus_upload(socket.assigns.user_id, size) do
      {:ok, %{tus_url: tus_url, uid: uid, playback_url: playback, thumbnail_url: thumb}} ->
        {:reply,
         {:ok,
          %{
            "tus_url" => tus_url,
            "uid" => uid,
            "playback_url" => playback,
            "thumbnail_url" => thumb
          }}, socket}

      {:error, msg} ->
        {:reply, {:error, %{"code" => "invalid", "message" => msg}}, socket}
    end
  end

  def handle_in("request_video_tus_upload", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "size (bytes) required"}}, socket}
  end

  def handle_in("request_video_upload_url", _params, socket) do
    case Autogenesis.Uploads.Stream.create_direct_upload(socket.assigns.user_id) do
      {:ok, %{upload_url: upload_url, playback_url: playback_url, thumbnail_url: thumb, uid: uid}} ->
        {:reply,
         {:ok,
          %{
            "upload_url" => upload_url,
            "playback_url" => playback_url,
            "thumbnail_url" => thumb,
            "uid" => uid
          }}, socket}

      {:error, msg} ->
        {:reply, {:error, %{"code" => "invalid", "message" => msg}}, socket}
    end
  end

  # Attachment descriptor shape-checking lives in Autogenesis.Uploads
  # (sanitize_descriptors/1), shared with BuildChannel's evolve handler.

  def handle_in("report_location", %{"lat" => lat, "lon" => lon}, socket)
      when is_number(lat) and is_number(lon) do
    # ~1 km, as the build channel's join keeps it: every reader is regional,
    # and installed clients that predate client-side rounding still send more.
    socket =
      assign(socket, :device_location, %{
        lat: Float.round(lat * 1.0, 2),
        lon: Float.round(lon * 1.0, 2)
      })
    {:reply, {:ok, %{}}, socket}
  end

  def handle_in("report_location", %{"unavailable" => true}, socket) do
    socket = assign(socket, :device_location, nil)
    {:reply, {:ok, %{}}, socket}
  end

  def handle_in("report_location", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "Need lat/lon or unavailable"}},
     socket}
  end

  # Initial community-chat unread counts for the home screen, so badges are
  # correct on launch before any live event. Excludes public builds (too noisy)
  # to match the fan-out rule. Returns %{"counts" => %{build_id => count}}.
  def handle_in("list_build_chat_unread", _params, socket) do
    user_id = socket.assigns.user_id

    # Ids and visibility are all this needs — the refs read, not the full
    # launcher rows with every event's AST.
    build_ids =
      user_id
      |> Sandbox.list_build_refs()
      |> Enum.map(& &1.id)

    counts = Autogenesis.MessageReads.unread_counts(user_id, build_ids)

    {:reply, {:ok, %{"counts" => counts}}, socket}
  end

  def handle_in("list_builds", _params, socket) do
    user_id = socket.assigns.user_id
    builds = Builds.list_for_user(user_id)
    {:reply, {:ok, %{builds: S.build_summaries(builds, &AutogenesisWeb.UserChannel.Helpers.role_for(&1, user_id), viewer: user_id)}}, socket}
  end

  # ── ANSWERING FROM THE HOME RAIL (SHELL-PLAN §3) ─────────────────────────
  #
  # Every card carries Going | Maybe | Can't, so changing your mind never
  # costs a trip into the event. Three answers and nothing else: plus-ones,
  # the event's own questions, needs and transport all stay on the page,
  # because a rail row is an ANSWER and the Going step is a conversation.
  #
  # THE WRITE IS NOT HERE. It is `BuildChannel.write_rsvp/6`, the same
  # function the page calls, reached with a context map instead of a build
  # socket — see its doc for why re-implementing it here would eventually let
  # somebody walk past a full event's waitlist from their home screen.
  #
  # MEMBERS ONLY, and that is a product line rather than a technical one. A
  # friend's open event rides this rail too, and answering one is JOINING it —
  # which means the approval copy, the capacity, the questions the host wants
  # asked. That belongs on the page, so a non-member's card opens the event
  # instead of answering from the row.
  def handle_in("rsvp_set", %{"build_id" => build_id, "status" => status}, socket)
      when is_integer(build_id) and is_binary(status) do
    user_id = socket.assigns.user_id

    cond do
      status not in ["going", "maybe", "no", "clear"] ->
        {:reply, {:error, %{code: "invalid", message: "Answer going, maybe or no."}}, socket}

      not Sandbox.member?(build_id, user_id) ->
        {:reply,
         {:error, %{code: "forbidden", message: "Open the event to answer this one."}}, socket}

      # A tap is a tap; a loop is a loop. Generous enough that changing your
      # mind twice while you think about it never trips it.
      not Autogenesis.SpamGuard.allow?({:rail_rsvp, build_id, user_id}, [{10, 60}, {200, 86_400}]) ->
        {:reply,
         {:error,
          %{
            code: "rate_limited",
            message: "You're doing that a bit too fast – give it a moment and try again."
          }}, socket}

      true ->
        build = Sandbox.get_build!(build_id)
        key = to_string(user_id)

        # `door`: which door the answer came through, for the funnel only.
        ctx = %{identity: user_id, user_id: user_id, surface: "internal", door: "home"}

        # UX-AUDIT-5 H2: a first yes on an event whose Going step asks
        # something goes through that step – the app opens the event on it.
        if status == "going" and AutogenesisWeb.UserChannel.Helpers.step_first?(build, key) do
          Autogenesis.Funnel.track("rsvp_step_redirect", %{user_id: user_id, build_id: build.id, props: %{"door" => "rail"}})
          {:reply, {:error, %{code: "open_step", message: "Open the event to answer this one."}}, socket}
        else
        case AutogenesisWeb.BuildChannel.write_rsvp(
               ctx,
               build,
               key,
               %{"status" => status},
               key,
               false
             ) do
          {:ok, _} ->
            # The ROW back, through the list serializer, so the card repaints
            # from the same projection it was drawn with — my_rsvp, the counts
            # and the outstanding number all measured once, server-side. A
            # client that patched its own copy would be the second reading.
            [summary] =
              S.build_summaries([build], &AutogenesisWeb.UserChannel.Helpers.role_for(&1, user_id), viewer: user_id)

            {:reply, {:ok, %{"build" => summary}}, socket}

          {:error, err} ->
            {:reply, {:error, err}, socket}
        end
        end
    end
  end

  def handle_in("rsvp_set", _params, socket) do
    {:reply, {:error, %{message: "build_id and status required"}}, socket}
  end

  # ── THE ARTWORK PICKER (ARTWORK-PLAN §2) ─────────────────────────────────
  #
  # The wait screen is on THIS channel, and the two handlers it needs live on
  # the build channel. Same shape as `rsvp_set` above: ONE implementation, two
  # doors. Joining a build channel to draw a strip of pictures would be a socket
  # for a picture, and re-implementing the read here is how the sheet and the
  # wait screen come to offer different looks for one event.
  #
  # OWNER-gated, matching the build-channel door: how an event looks is edit-mode
  # tooling, which the doctrine keeps owner-only.
  def handle_in("list_motif_options", %{"build_id" => build_id}, socket)
      when is_integer(build_id) do
    AutogenesisWeb.UserChannel.Helpers.with_owned_build(socket, build_id, fn build ->
      {:ok, %{"options" => AutogenesisWeb.BuildChannel.motif_choices(build)}}
    end)
  end

  def handle_in("pick_motif", %{"build_id" => build_id, "id" => id}, socket)
      when is_integer(build_id) and is_binary(id) do
    AutogenesisWeb.UserChannel.Helpers.with_owned_build(socket, build_id, fn build ->
      case AutogenesisWeb.BuildChannel.set_motif_choice(build, id, :live) do
        {:ok, updated} ->
          # The card is a server render keyed off the build, so the picture
          # only changes once this has landed. The client bumps its own version
          # on this reply rather than being pushed at — it is the only viewer
          # who asked.
          {:ok, %{"motif" => updated.motif}}

        {:error, reason} when is_binary(reason) ->
          {:error, %{code: "unavailable", message: reason}}

        {:error, _} ->
          {:error, %{code: "failed", message: "That didn't save."}}
      end
    end)
  end

  # WAIT-SCREEN THEME (2026-09-13) — everything the wait screen needs to draw
  # the event's OPENING the way the page will: the artwork with its role names
  # still in (so a theme change is a repaint, not a round trip), the band's
  # height, the theme the event wears now, and the presets to try. One read,
  # on the user channel, because the wait screen joins no build channel — the
  # same reason the artwork strip's handlers live here.
  def handle_in("build_look", %{"build_id" => build_id}, socket) when is_integer(build_id) do
    AutogenesisWeb.UserChannel.Helpers.with_owned_build(socket, build_id, fn build ->
      vibes =
        Enum.map(Autogenesis.Vibes.ids(), fn id ->
          %{"id" => id, "theme" => Autogenesis.Vibes.expand(id)}
        end)

      {:ok,
       %{
         "motif" => S.motif_map(build),
         "artwork" => Autogenesis.Motif.artwork(build),
         "theme" => Autogenesis.DeclaredTheme.effective(build),
         "declared" => Autogenesis.DeclaredTheme.get(build.id),
         "vibes" => vibes
       }}
    end)
  end

  # The host's theme picks: declared now, applied over Mimi's theme when the
  # page lands, and written into the page when it already has.
  def handle_in("set_build_theme", %{"build_id" => build_id, "theme" => theme}, socket)
      when is_integer(build_id) and is_map(theme) do
    AutogenesisWeb.UserChannel.Helpers.with_owned_build(socket, build_id, fn build ->
      {:ok, effective} = Autogenesis.DeclaredTheme.declare(build.id, theme)
      {:ok, %{"theme" => effective, "declared" => Autogenesis.DeclaredTheme.get(build.id)}}
    end)
  end

  # TEAMS-PLAN §2 – THE SAME CONTROLS, FOR A TEAM. A team's looks, places
  # and public page are the ones a person has, kept on the team's host
  # account (`Autogenesis.Teams`). So each of these messages with a
  # `team_id` runs as that account, for an organizer of it, through the very
  # clause below that serves a person – one write path, never two – and the
  # socket is handed back as the person it is.
  @team_scoped ~w(list_looks save_look rename_look delete_look set_default_look list_places save_place update_place delete_place set_place_starts_events public_page set_public_page)

  def handle_in(event, %{"team_id" => team_id} = params, socket) when event in @team_scoped and not is_nil(team_id) do
    actor = socket.assigns.user_id

    case Autogenesis.Teams.acting_as(actor, team_id, :organizer) do
      {:ok, host} ->
        {:reply, reply, s} = handle_in(event, Map.delete(params, "team_id"), assign(socket, :user_id, host))
        {:reply, reply, assign(s, :user_id, actor)}

      {:error, words} ->
        {:reply, {:error, %{"code" => "forbidden", "message" => words}}, socket}
    end
  end

  # TEAMS (TEAMS-PLAN §2) – Profile settings' Teams section and each team's
  # page. Every rule is `Autogenesis.Teams`'; these read params and answer
  # the team as it now stands.
  def handle_in("teams", _params, socket) do
    {:reply, {:ok, %{"teams" => Autogenesis.Teams.summaries(current_user(socket))}}, socket}
  end

  def handle_in("team", %{"team_id" => id}, socket) do
    case Autogenesis.Teams.detail(AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil), socket.assigns.user_id) do
      %{} = team -> {:reply, {:ok, %{"team" => team}}, socket}
      _ -> {:reply, {:error, %{"message" => "That team isn't here any more."}}, socket}
    end
  end

  def handle_in("create_team", %{"name" => name}, socket) do
    case Autogenesis.Teams.create(current_user(socket), name) do
      {:ok, team} -> team_reply(team.id, socket)
      {:error, words} -> {:reply, {:error, %{"message" => words}}, socket}
    end
  end

  def handle_in("rename_team", %{"team_id" => id, "name" => name}, socket),
    do: team_act(id, socket, fn t, me -> Autogenesis.Teams.rename(t, me, name) end)

  def handle_in("set_team_handle", %{"team_id" => id, "handle" => handle}, socket),
    do: team_act(id, socket, fn t, me -> Autogenesis.Teams.set_handle(t, me, handle) end)

  def handle_in("invite_organizer", %{"team_id" => id, "email" => email}, socket),
    do: team_act(id, socket, fn t, me -> Autogenesis.Teams.invite(t, me, email) end)

  def handle_in("remove_organizer", %{"team_id" => id, "member_id" => member_id}, socket),
    do: team_act(id, socket, fn t, me -> Autogenesis.Teams.remove(t, me, AutogenesisWeb.UserChannel.Helpers.normalize_int(member_id, nil)) end)

  def handle_in("hand_over_team", %{"team_id" => id, "user_id" => to}, socket),
    do: team_act(id, socket, fn t, me -> Autogenesis.Teams.hand_over(t, me, AutogenesisWeb.UserChannel.Helpers.normalize_int(to, nil)) end)

  def handle_in("respond_team_invite", %{"team_id" => id, "accept" => accept}, socket) when is_boolean(accept) do
    team_id = AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil)

    case Autogenesis.Teams.respond(team_id, current_user(socket), accept) do
      :ok -> {:reply, {:ok, %{"teams" => Autogenesis.Teams.summaries(current_user(socket)), "team" => accept && Autogenesis.Teams.detail(team_id, socket.assigns.user_id)}}, socket}
      {:error, words} -> {:reply, {:error, %{"message" => words}}, socket}
    end
  end

  def handle_in("leave_team", %{"team_id" => id}, socket) do
    case Autogenesis.Teams.leave(AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil), socket.assigns.user_id) do
      :ok -> {:reply, {:ok, %{"teams" => Autogenesis.Teams.summaries(current_user(socket))}}, socket}
      {:error, words} -> {:reply, {:error, %{"message" => words}}, socket}
    end
  end

  def handle_in("delete_team", %{"team_id" => id}, socket) do
    case Autogenesis.Teams.delete(AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil), socket.assigns.user_id) do
      :ok -> {:reply, {:ok, %{"teams" => Autogenesis.Teams.summaries(current_user(socket))}}, socket}
      {:error, words} -> {:reply, {:error, %{"message" => words}}, socket}
    end
  end

  # The team's logo and colours – the brand a person keeps on their account,
  # kept on the team's. A logo must be a picture this organizer uploaded (or
  # the one already there), like the brand card's own rule.
  def handle_in("set_team_brand", %{"team_id" => id, "brand" => %{} = brand}, socket) do
    actor = socket.assigns.user_id

    with {:ok, team_id} <- Autogenesis.Teams.acting_as(actor, id, :organizer),
         %Autogenesis.Accounts.User{} = team <- Autogenesis.Teams.get(team_id),
         current = Autogenesis.Brand.get(team),
         true <-
           Enum.all?(["logo", "logo_dark"], fn k ->
             v = brand[k]
             v in [nil, "", current[k]] or Autogenesis.Brand.own_upload?(v, actor)
           end) || {:error, "That logo has to be a picture you uploaded."},
         {:ok, updated} <- Autogenesis.Accounts.update_profile(team, %{"brand" => brand}) do
      Autogenesis.Funnel.track("team_brand_saved", %{user_id: actor, props: %{"team_id" => team_id}})
      {:reply, {:ok, %{"brand" => Autogenesis.Brand.get(updated)}}, socket}
    else
      {:error, words} when is_binary(words) -> {:reply, {:error, %{"message" => words}}, socket}
      _ -> {:reply, {:error, %{"message" => "Couldn't save the team's look just now."}}, socket}
    end
  end

  # SAVED LOOKS (Sep 17 2026, owner) — a host's named looks, theirs across
  # every event (`Autogenesis.SavedLooks`). On the user channel because a look
  # belongs to the person, and the wait screen joins no build channel. Putting
  # one ON an event is the build channel's `apply_look`.
  def handle_in("list_looks", _params, socket) do
    looks = socket.assigns.user_id |> Autogenesis.SavedLooks.list() |> Enum.map(&Autogenesis.SavedLooks.to_json/1)
    {:reply, {:ok, %{"looks" => looks}}, socket}
  end

  def handle_in("save_look", %{"theme" => theme} = params, socket) when is_map(theme) do
    user_id = socket.assigns.user_id

    case Autogenesis.SavedLooks.save(user_id, params["name"], theme) do
      {:ok, look} ->
        Autogenesis.Funnel.track("look_saved", %{
          user_id: user_id,
          props:
            %{"theme_keys" => map_size(Autogenesis.ThemeTokenValidator.sanitize_theme(theme))}
            |> then(&if(is_binary(params["door"]), do: Map.put(&1, "door", params["door"]), else: &1))
        })

        {:reply, {:ok, %{"look" => Autogenesis.SavedLooks.to_json(look)}}, socket}

      _ ->
        {:reply, {:error, %{code: "invalid", message: "That look can't be saved – try again from the event."}}, socket}
    end
  end

  def handle_in("save_look", _params, socket) do
    {:reply, {:error, %{code: "invalid", message: "That look can't be saved – try again from the event."}}, socket}
  end

  def handle_in("rename_look", %{"id" => id, "name" => name}, socket) when is_integer(id) do
    case Autogenesis.SavedLooks.rename(socket.assigns.user_id, id, name) do
      {:ok, look} ->
        Autogenesis.Funnel.track("look_renamed", %{user_id: socket.assigns.user_id})
        {:reply, {:ok, %{"look" => Autogenesis.SavedLooks.to_json(look)}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{code: "not_found", message: "That look isn't saved any more."}}, socket}

      _ ->
        {:reply, {:error, %{code: "invalid", message: "Give it a name."}}, socket}
    end
  end

  def handle_in("rename_look", _params, socket) do
    {:reply, {:error, %{code: "invalid", message: "Give it a name."}}, socket}
  end

  def handle_in("delete_look", %{"id" => id}, socket) when is_integer(id) do
    case Autogenesis.SavedLooks.delete(socket.assigns.user_id, id) do
      :ok ->
        Autogenesis.Funnel.track("look_deleted", %{user_id: socket.assigns.user_id})
        {:reply, {:ok, %{"ok" => true}}, socket}

      _ ->
        {:reply, {:error, %{code: "not_found", message: "That look isn't saved any more."}}, socket}
    end
  end

  def handle_in("delete_look", _params, socket) do
    {:reply, {:error, %{code: "not_found", message: "That look isn't saved any more."}}, socket}
  end

  # "Use on new events": one look at most, `null` clears. Every event created
  # after this starts wearing it (`SavedLooks.wear_default/3` at each door).
  def handle_in("set_default_look", %{"id" => id}, socket) when is_integer(id) or is_nil(id) do
    user_id = socket.assigns.user_id

    case Autogenesis.SavedLooks.set_default(user_id, id) do
      {:ok, looks} ->
        Autogenesis.Funnel.track("look_default_set", %{user_id: user_id, props: %{"on" => not is_nil(id)}})
        {:reply, {:ok, %{"looks" => Enum.map(looks, &Autogenesis.SavedLooks.to_json/1)}}, socket}

      _ ->
        {:reply, {:error, %{code: "not_found", message: "That look isn't saved any more."}}, socket}
    end
  end

  def handle_in("set_default_look", _params, socket) do
    {:reply, {:error, %{code: "invalid", message: "Which look?"}}, socket}
  end

  # SAVED PLACES (owner, Sep 26 2026) — a host's places, theirs across every
  # event (`Autogenesis.SavedPlaces`). On the user channel because a place
  # belongs to the person: Profile settings has no event open. Putting one ON
  # an event is `set_build_facts` with a `place_id`.
  #
  # The list comes with the host's RECENT streets (their own events', minus
  # the saved ones) – what the address search offers first.
  def handle_in("list_places", _params, socket) do
    user_id = socket.assigns.user_id
    {:reply, {:ok, places_payload(user_id)}, socket}
  end

  def handle_in("save_place", %{"place" => %{} = attrs}, socket) do
    user_id = socket.assigns.user_id

    case Autogenesis.SavedPlaces.save(user_id, attrs) do
      {:ok, place} ->
        Autogenesis.Funnel.track("place_saved", %{user_id: user_id, props: %{"door" => "settings", "address" => place.address not in [nil, ""]}})
        {:reply, {:ok, Map.put(places_payload(user_id), "place", Autogenesis.SavedPlaces.to_json(place))}, socket}

      _ ->
        {:reply, {:error, %{code: "invalid", message: "Give the place a name."}}, socket}
    end
  end

  def handle_in("save_place", _params, socket),
    do: {:reply, {:error, %{code: "invalid", message: "Give the place a name."}}, socket}

  def handle_in("update_place", %{"id" => id, "place" => %{} = attrs}, socket) when is_integer(id) do
    user_id = socket.assigns.user_id

    case Autogenesis.SavedPlaces.update(user_id, id, attrs) do
      {:ok, _} ->
        Autogenesis.Funnel.track("place_updated", %{user_id: user_id})
        {:reply, {:ok, places_payload(user_id)}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{code: "not_found", message: "That place isn't saved any more."}}, socket}

      _ ->
        {:reply, {:error, %{code: "invalid", message: "Give the place a name."}}, socket}
    end
  end

  def handle_in("update_place", _params, socket),
    do: {:reply, {:error, %{code: "invalid", message: "Which place?"}}, socket}

  def handle_in("delete_place", %{"id" => id}, socket) when is_integer(id) do
    user_id = socket.assigns.user_id

    case Autogenesis.SavedPlaces.delete(user_id, id) do
      :ok ->
        Autogenesis.Funnel.track("place_deleted", %{user_id: user_id})
        {:reply, {:ok, places_payload(user_id)}, socket}

      _ ->
        {:reply, {:error, %{code: "not_found", message: "That place isn't saved any more."}}, socket}
    end
  end

  def handle_in("delete_place", _params, socket),
    do: {:reply, {:error, %{code: "not_found", message: "That place isn't saved any more."}}, socket}

  # "Start events with this address": one place at most, `null` turns it off.
  def handle_in("set_place_starts_events", %{"id" => id}, socket) when is_integer(id) or is_nil(id) do
    user_id = socket.assigns.user_id

    case Autogenesis.SavedPlaces.set_starts_events(user_id, id) do
      {:ok, _} ->
        Autogenesis.Funnel.track("place_starts_events_set", %{user_id: user_id, props: %{"on" => not is_nil(id)}})
        {:reply, {:ok, places_payload(user_id)}, socket}

      _ ->
        {:reply, {:error, %{code: "not_found", message: "That place isn't saved any more."}}, socket}
    end
  end

  def handle_in("set_place_starts_events", _params, socket),
    do: {:reply, {:error, %{code: "invalid", message: "Which place?"}}, socket}

  # THE ADDRESS SEARCH, off any event – Profile settings' place form. The same
  # lookup and the same answer shape as the build channel's `place_search`,
  # biased toward where this device said it is, when it said.
  def handle_in("place_search", %{"query" => query}, socket) when is_binary(query) do
    if Autogenesis.SpamGuard.allow?({:place_search, socket.assigns.user_id}, [{40, 60}]) do
      ctx = AutogenesisWeb.UserChannel.Helpers.build_user_context(socket)

      # `build_user_context/1` keys the device's point by ATOM.
      bias =
        case {ctx[:lat], ctx[:lon]} do
          {lat, lon} when is_number(lat) and is_number(lon) -> {lat, lon}
          _ -> nil
        end

      case Autogenesis.Geoapify.autocomplete(query, bias) do
        {:ok, results} -> {:reply, {:ok, %{"results" => results, "ok" => true}}, socket}
        {:error, _} -> {:reply, {:ok, %{"results" => [], "ok" => false}}, socket}
      end
    else
      {:reply, {:ok, %{"results" => [], "ok" => false}}, socket}
    end
  end

  def handle_in("place_search", _params, socket),
    do: {:reply, {:error, %{"code" => "bad_request", "message" => "query required"}}, socket}

  def handle_in("pick_motif", _params, socket) do
    {:reply, {:error, %{message: "build_id and id required"}}, socket}
  end

  # UPLOAD, the front door. The presign and the PUT already run over this
  # channel (`request_prompt_upload_url`), so the only piece that lived only on
  # the build channel was the write — and that is now `Cover.set/2`, which both
  # doors and the runner call.
  def handle_in("set_cover_image", %{"build_id" => build_id} = params, socket)
      when is_integer(build_id) do
    AutogenesisWeb.UserChannel.Helpers.with_owned_build(socket, build_id, fn build ->
      case Autogenesis.Cover.set(build, params) do
        {:ok, updated} ->
          {:ok, %{"cover_image" => updated.cover_image, "motif_variant" => updated.motif_variant}}

        {:error, message} when is_binary(message) ->
          {:error, %{code: "invalid", message: message}}

        {:error, _} ->
          {:error, %{code: "failed", message: "That didn't save."}}
      end
    end)
  end

  # ── THE MEMORIES DOOR (SHELL-PLAN §4) ────────────────────────────────────
  #
  # Opening the grid is what clears its badge, so the stamp is written by the
  # act of looking and by nothing else. It replies with the stamp it wrote
  # rather than assuming the client's clock — the badge is a comparison
  # between two timestamps and both halves must come from here.
  def handle_in("memories_seen", _params, socket) do
    seen =
      case Accounts.get_user(socket.assigns.user_id) do
        nil -> nil
        user -> Accounts.mark_memories_seen(user)
      end

    {:reply, {:ok, %{"memories_seen_at" => seen}}, socket}
  end

  # COLD-START-PLAN §1 — the occasions a new person's rail is prefilled with.
  #
  # ITS OWN EVENT, not a key on list_builds. The FIRST read for a person may
  # have to reach the holidays provider, and list_builds is on the path of
  # every rail paint in the product — the rail's first paint must never wait
  # on a network call it can live without. Every read after the stamp is a
  # column read with no I/O at all.
  #
  # The device tag comes off the SOCKET, never the payload: it is the second
  # rung of the country chain, and a client that could name its own country
  # could name somebody else's occasions.
  def handle_in("list_occasions", _params, socket) do
    rows =
      case Accounts.get_user(socket.assigns.user_id) do
        nil -> []
        user ->
          user
          |> Autogenesis.Occasions.for_user(%{
            "locale" => socket.assigns[:device_locale],
            "timezone" => socket.assigns[:device_timezone]
          })
          |> Autogenesis.Occasions.drop_taken(user)
      end

    {:reply, {:ok, %{"occasions" => occasion_thumbnails(rows)}}, socket}
  end

  # Deleting one is deletion, per person, like any other row on the rail
  # (§1.3) — so it replies with what is left, exactly as delete_build does.
  def handle_in("dismiss_occasion", %{"key" => key}, socket) when is_binary(key) do
    rows =
      case Accounts.get_user(socket.assigns.user_id) do
        nil -> []
        user -> user |> Autogenesis.Occasions.dismiss(key) |> Autogenesis.Occasions.drop_taken(user)
      end

    {:reply, {:ok, %{"occasions" => occasion_thumbnails(rows)}}, socket}
  end

  def handle_in("dismiss_occasion", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "key required"}}, socket}
  end

  defp occasion_thumbnails(rows) do
    Enum.map(rows, &Map.put(&1, "photo", Autogenesis.TemplatePhotos.thumbnail(&1["slug"])))
  end

  # WHAT DELETE WOULD ACTUALLY DESTROY, asked for by the confirm dialog before
  # it draws itself.
  #
  # MEMORIES-PLAN §9. "This will permanently remove it for everyone" was true
  # and said nothing — a host cannot weigh a decision against a sentence that
  # is identical for an empty draft and for a night twelve people photographed.
  # Owner-gated for the same reason delete is: nobody else needs the shape of
  # somebody's guest list.
  def handle_in("delete_preview", %{"build_id" => build_id}, socket) do
    user_id = socket.assigns.user_id

    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_owned(build_id, user_id) do
      {:reply,
       {:ok,
        %{
          "warning" => Autogenesis.Reuse.delete_warning(build),
          "toll" => Autogenesis.Reuse.toll(build)
        }}, socket}
    else
      {:error, reason} -> {:reply, {:error, %{message: reason}}, socket}
    end
  end

  def handle_in("delete_build", %{"build_id" => build_id}, socket) do
    user_id = socket.assigns.user_id

    # CALLED OFF FIRST (owner, Sep 29 2026): an event is deleted only once it
    # has been called off – everyone on it told – or when it never became an
    # event at all (a build that failed or is still being made, which the
    # home prunes by itself).
    deletable? = fn build -> not is_nil(build.cancelled_at) or build.raw_code in [nil, "", "bad_code"] end

    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_owned(build_id, user_id),
         {:called_off, true} <- {:called_off, deletable?.(build)} do
      # UX-AUDIT-3 H3: an event other people are on leaves the HOST and stays
      # for them – called off and told first if it had not happened yet, kept
      # in their memories with their photos if it had (`Removal.let_go/2`, the
      # road account deletion already took). Only an event nobody else was
      # ever on is deleted outright.
      kept? = Autogenesis.Accounts.Removal.others?(build.id, user_id)

      builds =
        if kept? do
          Autogenesis.Accounts.Removal.let_go(build, user_id)
          Builds.list_for_user(user_id)
        else
          Builds.delete(build.id, nil, user_id).builds
        end

      # "Created one and deleted it" must stay a queryable truth after the row
      # is gone — that is BuildEvents' whole reason to exist.
      Autogenesis.BuildEvents.record(build.id, user_id, "deleted", %{"kept_for_others" => kept?})

      Autogenesis.Funnel.track("build_deleted", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"kept_for_others" => kept?}
      })

      {:reply, {:ok, %{builds: S.build_summaries(builds, &AutogenesisWeb.UserChannel.Helpers.role_for(&1, user_id), viewer: user_id)}}, socket}
    else
      {:called_off, false} -> {:reply, {:error, %{code: "not_called_off", message: "Call it off first – then it can be deleted."}}, socket}
      {:error, reason} -> {:reply, {:error, %{message: reason}}, socket}
    end
  end

  def handle_in("leave_build", %{"build_id" => build_id} = params, socket) do
    user_id = socket.assigns.user_id

    # UX-AUDIT-6 M3: somebody who paid chose to let the host know they left,
    # so the host can pay them back. Without that choice leaving is private.
    if params["tell_paid"] == true do
      case Autogenesis.Sandbox.get_build(build_id) do
        %Autogenesis.Sandbox.Build{} = b ->
          unless Autogenesis.Memberships.happened?(b), do: Autogenesis.PaidBack.keep(b, to_string(user_id), "left")

        _ ->
          :ok
      end
    end

    # MEMORIES-PLAN §5. Leaving an event that has not happened is what it has
    # always been: the row goes and the RSVP goes with it, because a "going +1"
    # from somebody who left must not keep holding two seats in the headcount
    # and the capacity check. Leaving one that HAS happened is a different act
    # — it takes you off the page, not out of your own year — so the fact of
    # having been there is kept and the record of who came is left alone.
    # UX-AUDIT-6 M1: plus-ones who rode their answer go with it (before the
    # event – afterwards they came, and their memory stays).
    case Autogenesis.Sandbox.get_build(build_id) do
      %Autogenesis.Sandbox.Build{} = b -> unless Autogenesis.Memberships.happened?(b), do: Autogenesis.Companions.drop(b, to_string(user_id))
      _ -> :ok
    end

    Autogenesis.Memberships.release(build_id, user_id, "left")
    AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:rsvp_changed, build_id})

    case Autogenesis.Sandbox.get_build(build_id) do
      %Autogenesis.Sandbox.Build{} = b -> Autogenesis.Rsvps.mirror_headcount(b)
      _ -> :ok
    end

    # After removal, return the updated list of builds
    builds = Builds.list_for_user(user_id)
    {:reply, {:ok, %{builds: S.build_summaries(builds, &AutogenesisWeb.UserChannel.Helpers.role_for(&1, user_id), viewer: user_id)}}, socket}
  end

  def handle_in("update_title", %{"build_id" => build_id, "title" => title}, socket) do
    user_id = socket.assigns.user_id

    # Hosts only (Helpers.fetch_hosted/3): the title is the event's address,
    # share card and every message's subject.
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, user_id, "rename"),
         {:ok, result} <- Builds.save_title(build.id, title, build, user_id) do

      # Broadcast to any open BuildChannel sessions so other collaborators
      # see the new title immediately.
      Phoenix.PubSub.broadcast(
        Autogenesis.PubSub,
        "build_#{build.id}",
        {:title_changed, result.active_build || build}
      )

      {:reply,
       {:ok,
        %{
          builds: S.build_summaries(result.builds, &AutogenesisWeb.UserChannel.Helpers.role_for(&1, user_id), viewer: user_id),
          active_build:
            result.active_build &&
              S.build_summary(result.active_build, AutogenesisWeb.UserChannel.Helpers.role_for(result.active_build, user_id))
        }}, socket}
    else
      {:error, reason} -> {:reply, {:error, %{message: reason}}, socket}
    end
  end

  # update_icon — change the app's emoji/icon (the launcher tile face). Same
  # authorization as update_title (a host: owner or co-host). Paired
  # with update_title in the home-screen edit sheet; kept separate so either can
  # change independently and so the title-broadcast path stays untouched.
  def handle_in("update_icon", %{"build_id" => build_id, "icon" => icon}, socket)
      when is_binary(icon) do
    user_id = socket.assigns.user_id

    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, user_id, "icon"),
         {:ok, updated} <- Sandbox.update_build(build, %{icon: icon}) do
      Phoenix.PubSub.broadcast(
        Autogenesis.PubSub,
        "build_#{build.id}",
        {:title_changed, updated}
      )

      builds = Builds.list_for_user(user_id)

      {:reply,
       {:ok,
        %{
          builds: S.build_summaries(builds, &AutogenesisWeb.UserChannel.Helpers.role_for(&1, user_id), viewer: user_id),
          active_build: S.build_summary(updated, AutogenesisWeb.UserChannel.Helpers.role_for(updated, user_id))
        }}, socket}
    else
      {:error, reason} when is_binary(reason) -> {:reply, {:error, %{message: reason}}, socket}
      {:error, cs} -> {:reply, {:error, %{message: AutogenesisWeb.UserChannel.Helpers.format_changeset_errors(cs)}}, socket}
    end
  end

  # (A "public" clause asked for a username here. The rung folded into link
  # in ADDRESS-PLAN; an old client's "public" arrives below and is mapped.)
  def handle_in("set_visibility", %{"build_id" => build_id, "visibility" => visibility} = params, socket)
      when is_integer(build_id) and is_binary(visibility) do
    # TEAMS-PLAN §1: "domain" names which of the host's domains it opens to.
    domain = if is_binary(params["domain"]), do: params["domain"]
    AutogenesisWeb.UserChannel.Helpers.do_set_visibility(build_id, visibility, socket, domain)
  end

  def handle_in("set_visibility", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "Need build_id and visibility"}},
     socket}
  end

  # ---- request_join (Phase 6r2) ----
  # An authed user reached an app link they aren't invited to; the denied
  # landing's CTA asks the owner for access. Delivers ONE in-app (+push)
  # notification to the owner; SpamGuard caps repeats (3/day per
  # requester+build) so a stranger can't nag. The reply is ALWAYS ok —
  # a constant response can't be used to probe whether a build exists,
  # who owns it, or whether the cap was hit.
  def handle_in("request_join", %{"build_id" => build_id}, socket) do
    user_id = socket.assigns.user_id

    with id when is_integer(id) <- AutogenesisWeb.UserChannel.Helpers.normalize_build_id(build_id),
         %{owner_id: owner_id, title: title} when owner_id != user_id <-
           Autogenesis.Sandbox.get_build(id),
         # Not allowed back (Autogenesis.EventBans): dropped silently. The
         # reply below is the same constant ok either way.
         false <- Autogenesis.EventBans.banned?(id, user_id),
         true <-
           Autogenesis.SpamGuard.allow?({:join_request, user_id, id}, [{3, 86_400}]) do
      requester = AutogenesisWeb.UserChannel.Helpers.requester_display_name(socket)

      # EVERY HOST, not only the owner (Sep 16 2026): a co-host is there to
      # run the event, and a request that waits for one person is a request
      # that waits. The first host to answer settles it for all of them
      # (`Notifications.settle_join_requests/3`).
      [owner_id | Autogenesis.Sandbox.cohost_user_ids(id)]
      |> Enum.filter(&(is_integer(&1) and &1 != user_id))
      |> Enum.uniq()
      |> Enum.each(fn host_id ->
        Autogenesis.Notifications.deliver(
          %{id: nil, user_id: host_id, build_id: id, channels: ["push"]},
          %{
            rule_id: nil,
            origin: :others,
            user_id: host_id,
            build_id: id,
            topic: "join_request",
            message: "#{requester} asked to join #{title} – let them in if you want them there.",
            data: %{"kind" => "join_request", "requester_id" => user_id},
            from_user_ids: [user_id]
          }
        )
      end)
    end

    {:reply, {:ok, %{"requested" => true}}, socket}
  end

  def handle_in("request_join", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "Need build_id"}}, socket}
  end

  # ---- respond_join_request (Phase 6r2) ----
  # Inline approve/decline on the join-request alert. Everything is
  # re-derived SERVER-SIDE from the delivery the owner actually received
  # (requester + build ids in its data) — the client only names the delivery
  # and the verdict. Approve = collaborator row (idempotent) + a "you're in"
  # notification to the requester; decline settles silently. Either way the
  # delivery is stamped handled so the buttons render settled everywhere.
  def handle_in(
        "respond_join_request",
        %{"delivery_id" => delivery_id, "approve" => approve},
        socket
      )
      when is_boolean(approve) do
    user_id = socket.assigns.user_id

    result =
      with id when is_integer(id) <- AutogenesisWeb.UserChannel.Helpers.normalize_build_id(delivery_id),
           {:ok, %{data: %{"kind" => "join_request"} = data, build_id: build_id}}
           when is_integer(build_id) <-
             Autogenesis.Notifications.get_delivery(id, user_id),
           # Another host already answered it: say how, rather than fail. The
           # request reaches every host, so a stale Approve is ordinary.
           false <- (is_binary(data["handled"]) && {:settled, data["handled"]}) || false,
           requester_id when is_integer(requester_id) <-
             AutogenesisWeb.UserChannel.Helpers.normalize_build_id(data["requester_id"]),
           %{} = build <- Autogenesis.Sandbox.get_build(build_id),
           # Any host of the event, checked NOW: a co-host who lost the role
           # since the alert arrived cannot answer it.
           true <- Autogenesis.Sandbox.host?(build, user_id) do
        resolution = if approve, do: "approved", else: "declined"
        if approve, do: AutogenesisWeb.UserChannel.Helpers.approve_join_request(build, requester_id)
        Autogenesis.Notifications.mark_handled(id, user_id, resolution)
        Autogenesis.Notifications.settle_join_requests(build.id, requester_id, resolution)

        Autogenesis.Funnel.track("join_request_answered", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"resolution" => resolution, "by" => AutogenesisWeb.BuildChannel.Hosting.acted_by(build, user_id)}
        })

        {:ok, resolution}
      else
        {:settled, resolution} -> {:ok, resolution}
        _ -> :error
      end

    case result do
      {:ok, resolution} ->
        {:reply, {:ok, %{"handled" => resolution}}, socket}

      :error ->
        {:reply,
         {:error, %{"code" => "error", "message" => "Could not update that request."}}, socket}
    end
  end

  def handle_in("respond_join_request", _params, socket) do
    {:reply,
     {:error, %{"code" => "bad_request", "message" => "Need delivery_id and approve"}}, socket}
  end

  # ---- list_friends_apps ----
  # Payload: {} (no params; user_id comes from socket assigns)
  # Reply: {"builds": [<friends_app_card>, ...]}
  #
  # Each card includes the owner's public_user payload so the UI can show
  # "from @alice42" attribution.

  def handle_in("list_activity_feed", params, socket) do
    limit = if is_integer(params["limit"]), do: min(params["limit"], 50), else: 30
    events = Autogenesis.Sandbox.recent_friend_activity(socket.assigns.user_id, limit)
    {:reply, {:ok, %{"events" => events}}, socket}
  end

  # ---- react_to_activity ----
  # Payload: {"build_id": 42, "event_id": 1234, "emoji": "👍"}
  # Toggles this user's emoji reaction on a feed event. Gated on membership of
  # the build the event belongs to (only people in the app can react). Replies
  # with the fresh count map + this user's reactions, and broadcasts the change
  # to every other viewer of that build's activity.
  def handle_in(
        "react_to_activity",
        %{"build_id" => build_id, "event_id" => event_id, "emoji" => emoji},
        socket
      )
      when is_integer(build_id) and is_binary(emoji) and emoji != "" do
    user_id = socket.assigns.user_id

    if Sandbox.member?(build_id, user_id) do
      {counts, mine} = Sandbox.toggle_activity_reaction(build_id, event_id, emoji, user_id)

      # Surface (or clear) the author-facing "liked your activity" feed entry —
      # private to the person whose activity was reacted to.
      if emoji in mine do
        Sandbox.log_reaction_to_activity(build_id, user_id, event_id, emoji)
      else
        Sandbox.remove_reaction_to_activity(build_id, user_id, event_id, emoji)
      end

      Phoenix.PubSub.broadcast(
        Autogenesis.PubSub,
        "build_activity:#{build_id}",
        {:activity_reaction,
         %{"build_id" => build_id, "event_id" => event_id, "reactions" => counts}}
      )

      {:reply, {:ok, %{"reactions" => counts, "my_reactions" => mine}}, socket}
    else
      {:reply, {:error, %{"code" => "forbidden", "message" => "Not a member of this event"}},
       socket}
    end
  end

  def handle_in("react_to_activity", _params, socket) do
    {:reply,
     {:error, %{"code" => "bad_request", "message" => "build_id, event_id, emoji required"}},
     socket}
  end

  def handle_in("list_friends_apps", _params, socket) do
    user_id = socket.assigns.user_id
    builds = Sandbox.list_friends_public_builds(user_id)

    cards = Enum.map(builds, &AutogenesisWeb.UserChannel.Helpers.friend_app_card/1)

    {:reply, {:ok, %{"builds" => cards}}, socket}
  end

  # The home rail's events from people you know: upcoming, soonest first.
  def handle_in("list_friends_events", _params, socket) do
    user_id = socket.assigns.user_id
    events = Sandbox.list_friends_events(user_id)

    owner_ids = events |> Enum.map(& &1.build.owner_id) |> Enum.uniq()
    through_ids = events |> Enum.flat_map(& &1.through) |> Enum.uniq()
    users = Accounts.get_users_map((owner_ids ++ through_ids) |> Enum.uniq())

    # SHELL-PLAN §2: a friend's event rides the home rail like one of yours,
    # so its card owes the same four facts — which means the same two batched
    # reads, taken once for the list. Serialized per row they would be the
    # count flood this whole payload is shaped to avoid.
    friend_builds = Enum.map(events, & &1.build)
    friend_ids = Enum.map(friend_builds, & &1.id)
    friend_rosters = Autogenesis.Rsvps.roster_sizes(friend_builds)
    friend_to_answer = Autogenesis.Rsvps.rail_rosters(friend_builds, friend_rosters)
    # WALKS-37-40-PLAN §3: the helpers are not "to answer" here either.
    friend_to_answer = Autogenesis.Helping.unanswered_counts(friend_builds) |> Enum.reduce(friend_to_answer, fn {id, n}, acc -> if is_integer(acc[id]), do: Map.put(acc, id, max(acc[id] - n, 0)), else: acc end)
    friend_albums = Autogenesis.ArchiveActivity.changed_ats(friend_ids)
    # And the two this list was already taking per row, taken once. They were
    # a pre-existing flood rather than anything this pass added, but the ids
    # are in hand and the batches are the same ones the rail's own list uses.
    friend_collabs = Sandbox.collaborator_counts(friend_ids)
    friend_counts = Autogenesis.Rsvps.counts_for_builds(friend_ids)

    cards =
      Enum.map(events, fn e ->
        owner = Map.get(users, e.build.owner_id)

        AutogenesisWeb.ChannelSerializers.build_summary(
          e.build,
          "viewer",
          Map.get(friend_collabs, e.build.id, 0),
          :fetch,
          Map.get(friend_counts, e.build.id, Autogenesis.Rsvps.counts([])),
          %{
            roster_size: Map.get(friend_rosters, e.build.id, 0),
            to_answer: Map.get(friend_to_answer, e.build.id),
            memories_at: Map.get(friend_albums, e.build.id)
          }
        )
        |> Map.put("owner", if(owner, do: AutogenesisWeb.ChannelSerializers.public_user(owner)))
        |> Map.put("via", e.via)
        |> Map.put("next", Date.to_iso8601(e.next))
        # A link event opened to friends: the token IS the invite.
        |> Map.put("share_token", if(e.build.visibility == "link", do: e.build.share_token))
        |> Map.put("through", e.through |> Enum.map(&Map.get(users, &1)) |> Enum.reject(&is_nil/1) |> Enum.map(&Autogenesis.Accounts.User.signature_name/1) |> Enum.take(2))
        |> Map.put("details", AutogenesisWeb.ChannelSerializers.details_map(e.build) |> Map.take(["start_time", "location", "capacity", "guest_privacy"]) |> AutogenesisWeb.UserChannel.Helpers.scrub_card_location(e.build))
      end)

    {:reply, {:ok, %{"events" => cards}}, socket}
  end

  # People you've met at events — friend suggestions from co-attendance.
  def handle_in("list_suggested_people", _params, socket) do
    people =
      Autogenesis.Social.suggested_people(socket.assigns.user_id)
      |> Enum.map(fn p ->
        AutogenesisWeb.ChannelSerializers.public_user(p.user)
        |> Map.put("shared_count", p.shared_count)
        |> Map.put("shared_title", p.shared_title)
      end)

    {:reply, {:ok, %{"people" => people}}, socket}
  end

  # ---- invite_friend_to_build ----
  # Payload: {"build_id": 42, "friend_user_id": 17}
  #
  # Authorization: same as email invite (owner OR any collaborator — the
  # ladder has no visibility precondition). The build is fetched on this user
  # channel rather than
  # the build channel because the user may not have that build's channel
  # open — they might tap "invite friend" from their friends list.

  # ---- send_friend_request ----
  # Payload: {"identifier": "alice42"} OR {"identifier": "alice@example.com"}
  # Gated on the requester having a username (per Batch A pattern).

  # By account id (the "People you've met" suggestions and search rows): the
  # account is resolved directly — NOT through its email, which would refuse
  # everyone who keeps their address private.
  #
  # BOTH DOORS ANSWER A MISS THE SAME WAY (Sep 2026): no such account, a
  # private address and a person who blocked you are one code and one
  # message (`Social.not_found_message/0`), and both doors share a rate
  # limit, so the reply is not an oracle for which addresses have accounts.
  def handle_in("send_friend_request", %{"user_id" => uid}, socket) when is_integer(uid) do
    if Autogenesis.SpamGuard.allow?({:friend_request, socket.assigns.user_id}, [{20, 60}, {200, 86_400}]) do
      case AutogenesisWeb.UserChannel.Helpers.require_username(socket) do
        {:ok, user} ->
          target = with %Accounts.User{} = u <- Accounts.get_user(uid), false <- Accounts.steward?(u), do: u, else: (_ -> nil)

          case Social.send_friend_request_to(user, target) do
            {:ok, _friend} -> {:reply, {:ok, %{"sent" => true}}, socket}
            {:error, reason} when is_binary(reason) -> {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
          end

        {:error, reply} ->
          reply |> elem(1) |> then(fn p -> {:reply, {:error, p}, socket} end)
      end
    else
      Autogenesis.Funnel.track("people_search_refused", %{
        user_id: socket.assigns.user_id,
        props: %{"reason" => "rate_limited", "door" => "friend_request"}
      })

      {:reply, {:error, %{"code" => "rate_limited", "message" => "That's a lot of requests at once – try again in a minute."}}, socket}
    end
  end

  def handle_in("send_friend_request", %{"identifier" => identifier}, socket)
      when is_binary(identifier) do
    if Autogenesis.SpamGuard.allow?({:friend_request, socket.assigns.user_id}, [{20, 60}, {200, 86_400}]) do
      case AutogenesisWeb.UserChannel.Helpers.require_username(socket) do
        {:ok, user} ->
          case Social.send_friend_request(user, identifier) do
            {:ok, _friend} ->
              {:reply, {:ok, %{"sent" => true}}, socket}

            {:error, reason} when is_binary(reason) ->
              {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
          end

        {:error, reply} ->
          reply |> elem(1) |> then(fn p -> {:reply, {:error, p}, socket} end)
      end
    else
      Autogenesis.Funnel.track("people_search_refused", %{
        user_id: socket.assigns.user_id,
        props: %{"reason" => "rate_limited", "door" => "friend_request"}
      })

      {:reply, {:error, %{"code" => "rate_limited", "message" => "That's a lot of requests at once – try again in a minute."}}, socket}
    end
  end

  def handle_in("send_friend_request", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "identifier required"}}, socket}
  end

  # ---- respond_friend_request ----
  # Payload: {"friend_id": 7, "response": "accept" | "decline"}

  def handle_in(
        "respond_friend_request",
        %{"friend_id" => friend_id, "response" => response},
        socket
      )
      when is_integer(friend_id) and response in ["accept", "decline"] do
    user = Accounts.get_user!(socket.assigns.user_id)

    case Social.respond_to_request(user, friend_id, response) do
      {:ok, _} ->
        {:reply, {:ok, %{"responded" => true}}, socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
    end
  end

  def handle_in("respond_friend_request", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "friend_id and response required"}},
     socket}
  end

  # ---- cancel_friend_request ----
  # Payload: {"friend_id": 7}

  def handle_in("cancel_friend_request", %{"friend_id" => friend_id}, socket)
      when is_integer(friend_id) do
    user = Accounts.get_user!(socket.assigns.user_id)

    case Social.cancel_request(user, friend_id) do
      :ok ->
        {:reply, {:ok, %{}}, socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
    end
  end

  # ---- unfriend ----
  # Payload: {"user_id": 12} — the OTHER user's id

  def handle_in("unfriend", %{"user_id" => other_id}, socket)
      when is_integer(other_id) do
    user = Accounts.get_user!(socket.assigns.user_id)

    case Social.unfriend(user, other_id) do
      :ok ->
        {:reply, {:ok, %{}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
    end
  end

  # ---- block_user ----
  # Payload: {"user_id": 12}

  def handle_in("block_user", %{"user_id" => other_id}, socket)
      when is_integer(other_id) do
    user = Accounts.get_user!(socket.assigns.user_id)

    case Social.block_user(user, other_id) do
      {:ok, _} ->
        {:reply, {:ok, %{}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
    end
  end

  # ---- unblock_user ----

  def handle_in("unblock_user", %{"user_id" => other_id}, socket)
      when is_integer(other_id) do
    user = Accounts.get_user!(socket.assigns.user_id)

    case Social.unblock_user(user, other_id) do
      :ok ->
        {:reply, {:ok, %{}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
    end
  end

  # ---- search_users ----
  # Payload: {"query": "ali"}
  #
  # RATE-LIMITED (Sep 2026): a search is an enumeration primitive — every
  # query answers "is there somebody like this" — so it gets the same kind of
  # brake as every other stranger-reachable read. 30 a minute is well past a
  # person typing with the client's 350ms debounce; 500 a day bounds a script.
  # The client's minimum mirrors `Social.search_users/2`, so a short query
  # never reaches here to spend the budget.

  def handle_in("search_users", %{"query" => query}, socket)
      when is_binary(query) do
    uid = socket.assigns.user_id

    if Autogenesis.SpamGuard.allow?({:people_search, uid}, [{30, 60}, {500, 86_400}]) do
      results = Social.search_users(uid, query)

      if Social.email_query?(query) do
        Autogenesis.Funnel.track("people_search_email", %{user_id: uid, props: %{"matched" => results != []}})
      end

      serialized =
        Enum.map(results, fn %{user: u, relationship: rel} ->
          Map.put(
            AutogenesisWeb.ChannelSerializers.public_user(u),
            "relationship",
            AutogenesisWeb.UserChannel.Helpers.serialize_relationship(rel)
          )
        end)

      {:reply, {:ok, %{"results" => serialized}}, socket}
    else
      Autogenesis.Funnel.track("people_search_refused", %{
        user_id: uid,
        props: %{"reason" => "rate_limited", "door" => "search"}
      })

      {:reply,
       {:error, %{"code" => "rate_limited", "message" => "That's a lot of searching – try again in a minute."}},
       socket}
    end
  end

  def handle_in("search_users", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "query required"}}, socket}
  end

  # ---- list_friends ----

  def handle_in("list_friends", _params, socket) do
    rows = Social.list_friends(socket.assigns.user_id)

    serialized =
      Enum.map(rows, fn %{user: u, accepted_at: at, friend_id: fid} ->
        AutogenesisWeb.ChannelSerializers.public_user(u)
        |> Map.put("friend_id", fid)
        |> Map.put("accepted_at", at && DateTime.to_iso8601(at))
      end)

    {:reply, {:ok, %{"friends" => serialized}}, socket}
  end

  # ---- list_friend_requests ----
  # Returns both incoming and outgoing pending. Useful for the requests UI
  # which often shows both lists in one place.

  def handle_in("list_friend_requests", _params, socket) do
    user_id = socket.assigns.user_id
    incoming = Social.list_pending_requests(user_id)
    outgoing = Social.list_sent_requests(user_id)

    serialize_request = fn %{user: u, friend_id: fid, sent_at: at} ->
      AutogenesisWeb.ChannelSerializers.public_user(u)
      |> Map.put("friend_id", fid)
      |> Map.put("sent_at", at && NaiveDateTime.to_iso8601(at))
    end

    {:reply,
     {:ok,
      %{
        "incoming" => Enum.map(incoming, serialize_request),
        "outgoing" => Enum.map(outgoing, serialize_request)
      }}, socket}
  end

  # ---- list_blocked ----

  def handle_in("list_blocked", _params, socket) do
    rows = Social.list_blocked(socket.assigns.user_id)

    serialized =
      Enum.map(rows, fn %{user: u, blocked_at: at} ->
        AutogenesisWeb.ChannelSerializers.public_user(u)
        |> Map.put("blocked_at", at && NaiveDateTime.to_iso8601(at))
      end)

    {:reply, {:ok, %{"blocked" => serialized}}, socket}
  end

  # ---- get_my_profile ----
  # Returns the current user's full profile. Called by settings on open.

  def handle_in("get_my_profile", _params, socket) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil -> AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)
      user -> {:reply, {:ok, %{"profile" => AutogenesisWeb.UserChannel.Helpers.serialize_profile(user)}}, socket}
    end
  end

  # ---- update_profile ----
  # Generic profile update. Used by settings screen for any combination of
  # username, profile icon, email-hiding toggle.

  def handle_in("update_profile", params, socket) when is_map(params) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil -> AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)
      user -> AutogenesisWeb.UserChannel.Helpers.do_update_profile(user, params, socket)
    end
  end

  # ---- change_password ----
  # Change (or set for the first time) the signed-in user's password.
  #
  # Current-password proof is REQUIRED when the account already has a password;
  # magic-link-only accounts (no password yet) may set one freely, since the
  # socket token already proves identity. update_user_password wipes the user's
  # UserToken rows (lingering web sessions + magic links), but the app's API
  # token is a stateless Phoenix.Token signature — not stored there — so the
  # caller stays signed in and needs no new token.
  def handle_in("change_password", %{"new_password" => new_password} = params, socket)
      when is_binary(new_password) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil ->
        AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)

      user ->
        has_password? = is_binary(user.hashed_password)
        current = to_string(params["current_password"] || "")

        if has_password? and
             is_nil(Accounts.get_user_by_email_and_password(user.email, current)) do
          {:reply,
           {:error,
            %{"code" => "invalid_current_password", "message" => "Your current password is incorrect."}},
           socket}
        else
          case Accounts.update_user_password(user, %{password: new_password}) do
            {:ok, {_user, _expired_tokens}} ->
              {:reply, {:ok, %{"message" => "Password updated."}}, socket}

            {:error, %Ecto.Changeset{} = changeset} ->
              {:reply,
               {:error, %{"code" => "invalid_password", "message" => AutogenesisWeb.UserChannel.Helpers.password_error(changeset)}},
               socket}
          end
        end
    end
  end

  def handle_in("change_password", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "new_password is required."}}, socket}
  end

  # ---- delete_account_preview ----
  # THE TOLL, before the dialog (Sep 2026): what happens to each event they
  # host and what leaves other people's events with them — the same plan the
  # deletion carries out (`Accounts.Removal.preview/1`), so the warning can
  # only say what will happen. Reads only.

  def handle_in("delete_account_preview", _params, socket) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil ->
        AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)

      user ->
        preview = Autogenesis.Accounts.Removal.preview(user)

        Autogenesis.Funnel.track("account_deletion_previewed", %{
          user_id: user.id,
          props: Map.take(preview, ~w(hosting to_cohost to_member memories deleted media_elsewhere))
        })

        {:reply, {:ok, %{"preview" => preview}}, socket}
    end
  end

  # ---- delete_account ----
  # Authenticated by the channel token and guarded by an explicit confirmation
  # phrase from the destructive-action dialog.

  def handle_in("delete_account", %{"confirmation" => "DELETE"}, socket) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil ->
        AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)

      user ->
        AutogenesisWeb.UserChannel.Helpers.do_delete_account(user, socket)
    end
  end

  def handle_in("delete_account", _params, socket) do
    {:reply,
     {:error,
      %{
        "code" => "confirmation_required",
        "message" => "Type DELETE to confirm permanent account deletion."
      }}, socket}
  end

  # ---- check_username_available ----
  # Inline availability check for the settings UI as user types.
  # Cheap: just one indexed lookup. We don't rate-limit because the UI
  # already debounces.

  def handle_in("check_username_available", %{"username" => username}, socket)
      when is_binary(username) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil -> AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)
      user -> AutogenesisWeb.UserChannel.Helpers.do_check_username(user, username, socket)
    end
  end

  def handle_in("check_username_available", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "username required"}}, socket}
  end

  # ---- set_username ----
  # Used by the "needs username" popup. Returns the same shape as update_profile
  # so the client can reuse handlers.

  def handle_in("set_username", %{"username" => username}, socket) when is_binary(username) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil -> AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)
      user -> AutogenesisWeb.UserChannel.Helpers.do_set_username(user, username, socket)
    end
  end

  # ---- list_templates ----
  # Placeholder. Returns []. Endpoint exists so Flutter can wire up the
  # Templates tab now without a no-such-event error.

  def handle_in("list_templates", _params, socket) do
    summaries = Templates.list_summaries()
    {:reply, {:ok, %{"templates" => summaries}}, socket}
  end

  # The gallery's ARTWORK, deliberately a second round-trip.
  #
  # Every offerable template ships a hand-authored motif and the gallery has
  # never drawn one - it shows an emoji on a brand-blue tile, so the shelf
  # advertises Mimi rather than the occasions on it. This composes each card
  # server-side, painted with the template's OWN vibe.
  #
  # It is its own event rather than more keys on "list_templates" for two
  # reasons: the payload is images and the list is text, so the names arrive
  # instantly and the pictures fill in behind them; and every existing caller
  # of list_templates keeps the exact payload it has today.
  def handle_in("list_template_art", _params, socket) do
    {:reply, {:ok, %{"art" => Templates.gallery_art()}}, socket}
  end

  # ARCHIVE-PLAN §1: the wall of past events. The rail already folds them into
  # one expandable row; this is what the fold opens into.
  #
  # THE CLIENT SENDS THE IDS IT IS SHOWING rather than the server re-deriving
  # which events are past, and that is deliberate: the rail buckets rows from
  # server-projected data it was already given (lifecycle_next, ended), so
  # asking the server the same question a second way is how the wall and the
  # river come to disagree about one event. What the server owns here is
  # AUTHORIZATION — an id that is not one of this viewer's own builds simply
  # gets no picture back.
  #
  # Its own event for the same two reasons `list_template_art` is: the payload
  # is images where the rail is text, so the rows are there instantly and the
  # pictures fill in behind them; and no existing caller of `list_builds`
  # changes shape.
  def handle_in("list_archive_art", %{"ids" => ids}, socket) when is_list(ids) do
    user_id = socket.assigns.user_id
    # MEMORIES-PLAN §5: the wall shows events this person was AT, which is a
    # wider set than the events they are still on. `list_builds` is left
    # exactly as it was — it authorizes a dozen other calls — and the released
    # ones are unioned in here, where the only thing being handed out is a
    # picture of something the person was already at.
    wanted =
      ids
      |> Enum.map(&AutogenesisWeb.UserChannel.Helpers.normalize_int(&1, nil))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.take(Autogenesis.Archive.limit())

    # Same two doors as before (still on it, or was at it), narrowed to the
    # ids asked for — the wall names its events, so loading every one the
    # viewer has to pick a dozen out of it was pure weight.
    mine =
      (Sandbox.list_builds_by_ids(user_id, wanted) ++
         Autogenesis.Attendances.builds(user_id, wanted))
      |> Map.new(&{&1.id, &1})

    builds =
      wanted
      |> Enum.map(&Map.get(mine, &1))
      |> Enum.reject(&is_nil/1)

    # Each tile reads its event's state, its media collection's legacy blob and
    # its rows — three queries per event, on every home load. Read them for the
    # whole wall at once and let each tile find its answer in the scope. A read
    # handler: nothing here writes except a one-time legacy lift, which
    # Collections forgets on its own.
    art =
      Autogenesis.ReadScope.run(fn ->
        Autogenesis.Memories.prime_tiles(builds)
        Autogenesis.Archive.wall_art(builds)
      end)

    {:reply, {:ok, %{"art" => art}}, socket}
  end

  # ONE MEMORY, off the wall, WITHOUT opening the event.
  #
  # Same door as the wall above and for the same reason: an id that is not one
  # of the viewer's own builds gets nothing back. The viewer is the socket's
  # user, never a parameter — this surface shows who came, and the one way to
  # get that wrong is to let the caller say who they are.
  # HIDE FROM MY MEMORIES (owner, Sep 25 2026) – one person takes one past
  # event out of their own gallery, or brings it back. Same door as the memory
  # itself: an event this person was never at gets nothing.
  def handle_in("memory_hide", %{"id" => id, "hidden" => hidden}, socket) when is_boolean(hidden) do
    user_id = socket.assigns.user_id

    with build_id when is_integer(build_id) <- AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil),
         %{} <- AutogenesisWeb.UserChannel.Helpers.memorable(user_id, build_id),
         :ok <- Autogenesis.PublicMemories.set_hidden(user_id, build_id, hidden) do
      {:reply, {:ok, %{"id" => build_id, "hidden" => hidden}}, socket}
    else
      {:error, msg} when is_binary(msg) -> {:reply, {:error, %{code: "failed", message: msg}}, socket}
      _ -> {:reply, {:error, %{code: "not_found", message: "That one isn't yours to hide."}}, socket}
    end
  end

  # REMOVE FOR GOOD (owner, Sep 27 2026) – from the Hidden memories page: a
  # hidden memory that never comes back, and an event that stops reaching
  # this person. Same door as hiding it.
  def handle_in("memory_remove", %{"id" => id}, socket) do
    user_id = socket.assigns.user_id

    with build_id when is_integer(build_id) <- AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil),
         %{} <- AutogenesisWeb.UserChannel.Helpers.memorable(user_id, build_id),
         :ok <- Autogenesis.PublicMemories.remove(user_id, build_id) do
      {:reply, {:ok, %{"id" => build_id, "removed" => true}}, socket}
    else
      {:error, msg} when is_binary(msg) -> {:reply, {:error, %{code: "failed", message: msg}}, socket}
      _ -> {:reply, {:error, %{code: "not_found", message: "That one isn't yours to remove."}}, socket}
    end
  end

  def handle_in("archive_memory", %{"id" => id}, socket) do
    user_id = socket.assigns.user_id

    with build_id when is_integer(build_id) <- AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil),
         %{} = build <- AutogenesisWeb.UserChannel.Helpers.memorable(user_id, build_id),
         %{} = memory <- Autogenesis.Archive.memory(build, user_id) do
      {:reply, {:ok, %{"memory" => memory}}, socket}
    else
      _ -> {:reply, {:error, %{code: "not_found", message: "That one isn't yours to open."}}, socket}
    end
  end

  # A LIKE ON ONE PHOTOGRAPH — MEMORIES-PLAN §2.
  #
  # The first properly social act in the after phase. Same door as the memory
  # itself (`memorable/2`): an event this viewer was not at gets nothing back,
  # and the viewer is the socket's user rather than a parameter, because a like
  # is an identity-stamped act and the one way to get that wrong is to let the
  # caller say who they are.
  #
  # NOT A COUNTER — the row is keyed by who, so a second tap withdraws rather
  # than stacking (DOCTRINE-AUDIT §9c). The spam guard is therefore about
  # traffic rather than about truth: the data cannot be inflated by tapping,
  # only the database can be bothered by it.
  #
  # Replies with the picture's new count so the client reconciles its optimistic
  # toggle against the server rather than counting for itself.
  def handle_in("memory_like", %{"id" => id, "media" => ref}, socket)
      when is_binary(ref) do
    AutogenesisWeb.UserChannel.Helpers.toggle_memory_like(socket, id, ref, :like)
  end

  def handle_in("memory_unlike", %{"id" => id, "media" => ref}, socket)
      when is_binary(ref) do
    AutogenesisWeb.UserChannel.Helpers.toggle_memory_like(socket, id, ref, :unlike)
  end

  def handle_in(event, _params, socket) when event in ~w(memory_like memory_unlike) do
    {:reply, {:error, %{code: "bad_request", message: "That picture can't be liked."}}, socket}
  end

  # THE ONE LINK IN THE COVER PRECEDENCE THAT IS A CHOICE — MEMORIES-PLAN §4.
  #
  # Hosts only, checked here as well as drawn from `can_pin` on the payload: a
  # flag on a payload is what the client uses to decide whether to draw a
  # control, and never what the server uses to decide whether to honour it.
  #
  # `media: nil` unpins, which is how a host gets the automatic precedence back.
  # The ref is not checked against the page's rows: a pin that no longer
  # resolves falls through to the next link, so validating it would turn a
  # graceful fallback into a rejected write.
  def handle_in("memory_pin", %{"id" => id} = params, socket) do
    user_id = socket.assigns.user_id
    ref = params["media"]

    with build_id when is_integer(build_id) <- AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil),
         %{} = build <- AutogenesisWeb.UserChannel.Helpers.memorable(user_id, build_id),
         true <- Sandbox.host?(build, user_id) do
      case build
           |> Sandbox.Build.memory_pin_changeset(%{memory_pin: if(is_binary(ref), do: ref)})
           |> Autogenesis.Repo.update() do
        {:ok, updated} ->
          Autogenesis.Funnel.track("memory_cover_set", %{
            user_id: user_id,
            build_id: build.id,
            props: %{"surface" => "memory_or_album", "cleared" => is_nil(updated.memory_pin)}
          })

          {:reply, {:ok, %{"pin" => updated.memory_pin}}, socket}

        _ ->
          {:reply, {:error, %{code: "failed", message: "That didn't stick."}}, socket}
      end
    else
      false ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can set the cover."}},
         socket}

      _ ->
        {:reply, {:error, %{code: "not_found", message: "That one isn't yours to open."}}, socket}
    end
  end

  # SAVING ONE PICTURE OR CLIP from the memory or the album
  # (Autogenesis.MediaExport). The URL is one the viewer is already looking at;
  # the answer is what a device can keep — an attachment link, or a clip's MP4.
  def handle_in("media_download_url", %{"url" => url}, socket) when is_binary(url) do
    if Autogenesis.SpamGuard.allow?({:media_download, socket.assigns.user_id}, [{120, 60}]) do
      answer = Autogenesis.MediaExport.download_for(url)
      Autogenesis.MediaExport.track_download(answer, url, "account", socket.assigns.user_id, nil)

      case answer do
        {:ok, link} -> {:reply, {:ok, %{"url" => link}}, socket}
        :pending -> {:reply, {:ok, %{"pending" => true}}, socket}
        {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
      end
    else
      {:reply, {:error, %{code: "rate_limited", message: "Slow down a moment."}}, socket}
    end
  end

  # ONE EVENT'S PHOTOS AND VIDEOS AS A ZIP, for a browser. Same door as the
  # memory itself: an event this viewer was never at gets no link.
  def handle_in("memory_zip_url", %{"id" => id}, socket) do
    user_id = socket.assigns.user_id

    with build_id when is_integer(build_id) <- AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil),
         %{} <- AutogenesisWeb.UserChannel.Helpers.memorable(user_id, build_id) do
      Autogenesis.Funnel.track("media_zip_requested", %{user_id: user_id, build_id: build_id, props: %{"surface" => "account"}})
      {:reply, {:ok, %{"url" => Autogenesis.MediaExport.zip_url(build_id, to_string(user_id))}}, socket}
    else
      _ -> {:reply, {:error, %{code: "not_found", message: "That one isn't yours to open."}}, socket}
    end
  end

  # THE EVENTS THIS PERSON WAS AT BUT IS NO LONGER ON.
  #
  # MEMORIES-PLAN §5. A host removing somebody from an event that has already
  # happened, and a person leaving one, both used to delete the row that put
  # the event on their rail — so the night fell out of their archive with it.
  # The membership still ends; the fact does not, and it comes back here so the
  # wall can show it beside the ones they are still on.
  #
  # Its own call rather than a wider `list_builds` on purpose: that list is an
  # authorization source for a dozen other handlers, and these events are
  # precisely the ones this person may NOT act on. Every row is flagged
  # `memory_only` so the client offers the memory and nothing else.
  def handle_in("list_memories", _params, socket) do
    user_id = socket.assigns.user_id
    builds = Autogenesis.Memberships.memory_builds(user_id)

    {:reply,
     {:ok, %{builds: S.build_summaries(builds, fn _ -> "memory" end, viewer: user_id)}}, socket}
  end

  # THE ALBUM — every picture from every event, newest first.
  #
  # The wall's own question turned round: the grid asks which nights you have,
  # this asks where a photograph is when you cannot remember whose night it
  # was. Composed by `Archive.album/3`; everything about the ordering, the
  # gate and the paging lives in that docstring.
  #
  # THE SAME BUILD SET `memorable/2` AUTHORIZES, and deliberately not
  # `memory_builds/1` alone: that one is the events somebody was RELEASED from,
  # while `list_memories` is unioned with the rail's own past events on the
  # client. A picture exists whether or not its event has happened yet, and
  # "every event ever" is what this surface promises, so the union is composed
  # here rather than being half of it.
  #
  # The viewer is the socket's user and never a parameter — the rule every
  # other read on this channel runs on.
  def handle_in("list_album", params, socket) do
    user_id = socket.assigns.user_id
    limit = AutogenesisWeb.UserChannel.Helpers.normalize_int(Map.get(params, "limit"), nil)
    offset = AutogenesisWeb.UserChannel.Helpers.normalize_int(Map.get(params, "offset"), 0)

    opts =
      [offset: offset]
      |> then(fn o -> if is_integer(limit), do: [{:limit, limit} | o], else: o end)

    # ONE MEMORY'S FILES (owner, Sep 29 2026): the memory tile's preview –
    # swiped through on hover or a long press without opening the event –
    # asks for one event, narrowed from the same authorized set, so a
    # `build_id` this viewer cannot see answers an empty album.
    builds =
      case AutogenesisWeb.UserChannel.Helpers.normalize_int(Map.get(params, "build_id"), nil) do
        id when is_integer(id) -> user_id |> AutogenesisWeb.UserChannel.Helpers.album_builds() |> Enum.filter(&(&1.id == id))
        _ -> AutogenesisWeb.UserChannel.Helpers.album_builds(user_id)
      end

    # The same three reads per event the memory wall used to spend — state,
    # the media collection's legacy blob, the rows — and the same fix:
    # `album_items/2` picks its source exactly the way `tile_items/1` does, so
    # `prime_tiles/1` reads them for every event at once. A read handler, like
    # `list_archive_art` above.
    album =
      Autogenesis.ReadScope.run(fn ->
        Autogenesis.Memories.prime_tiles(builds)
        Autogenesis.Archive.album(builds, user_id, opts)
      end)

    {:reply, {:ok, album}, socket}
  end

  # WHO IS THIS — the same card an event page draws, off an event.
  #
  # The other door is on the build channel, where the gate is the guest list
  # plus that event's roster. Here there is no roster to be on, so the gate is
  # the relationship: `PersonCard.known?/2` asks `CapabilityPolicy` the
  # `:circle` question — a friend, or somebody this viewer has been at an
  # event with. Anybody else is refused in the same words as a stranger, so
  # the handler is no oracle about who exists.
  #
  # "Been at an event with" means as MEMBERS, on an event whose guest list
  # showed them to this viewer (Sandbox.share_any_build?/2, Sep 17 2026) —
  # one vote through a link is not knowing everyone there. And a budget
  # (PersonCard.within_rate?/1): a card is a person you tapped, not a sweep.
  # A rate refusal answers in the stranger's words too.
  #
  # The viewer is the socket's user and never a parameter.
  def handle_in("person_card", %{"member_key" => key}, socket) when is_binary(key) do
    user_id = socket.assigns.user_id

    cond do
      not Autogenesis.PersonCard.within_rate?(user_id) ->
        Autogenesis.Funnel.track("privileged_refused", %{
          user_id: user_id,
          props: %{"call" => "person_card", "reason" => "rate_limited", "door" => "account"}
        })

        {:reply,
         {:error, %{"code" => "not_found", "message" => "There's no profile to open there."}},
         socket}

      Autogenesis.PersonCard.known?(user_id, key) ->
        card = Autogenesis.PersonCard.compose(user_id, key)
        {:reply, {:ok, Autogenesis.PersonCard.track_opened(card, "account", user_id, nil)}, socket}

      true ->
        Autogenesis.Funnel.track("privileged_refused", %{
          user_id: user_id,
          props: %{"call" => "person_card", "reason" => "not_known", "door" => "account"}
        })

        {:reply,
         {:error, %{"code" => "not_found", "message" => "There's no profile to open there."}},
         socket}
    end
  end

  # YOUR PUBLIC PAGE (PUBLIC-PAGE-PLAN) — what Profile settings › Your public
  # page draws: the address to put in a bio, the code for the all-events
  # website embed, and which events are on it. Only ever the socket's own
  # user. `has_page` is false for somebody who hosts nothing anyone with a
  # link can open: the address would answer "nobody here" (PublicPage.host?).
  def handle_in("public_page", _params, socket) do
    case Autogenesis.Repo.get(Autogenesis.Accounts.User, socket.assigns.user_id) do
      %Autogenesis.Accounts.User{} = user -> {:reply, {:ok, Autogenesis.PublicPage.for_owner(user)}, socket}
      _ -> {:reply, {:error, %{"message" => "Couldn't load your public page just now."}}, socket}
    end
  end

  # PUBLIC-PAGE-PLAN part 2 — Customize: the look, the words, the layout and
  # the pins, all one write (`PublicPages.update/3`) shared with Ask Mimi's
  # card. Only ever the socket's own page. Answers the whole page again, so
  # what is drawn is what the server now has.
  def handle_in("set_public_page", params, socket) when is_map(params) do
    user_id = socket.assigns.user_id
    door = if params["door"] == "ask_mimi", do: "ask_mimi", else: "settings"

    with %Autogenesis.Accounts.User{} = user <- Autogenesis.Repo.get(Autogenesis.Accounts.User, user_id),
         {:ok, _settings, _what} <- Autogenesis.PublicPages.update(user_id, Map.drop(params, ["door"]), door) do
      {:reply, {:ok, Autogenesis.PublicPage.for_owner(user)}, socket}
    else
      {:error, words} when is_binary(words) -> {:reply, {:error, %{"message" => words}}, socket}
      _ -> {:reply, {:error, %{"message" => "Couldn't change that just now."}}, socket}
    end
  end

  # MUTE A PERSON (Sep 18 2026) — silent, not gone: what they send still
  # arrives, with no push, no email and no badge (`Autogenesis.PersonMutes`).
  # The viewer is the socket's user; the other person is never told.
  def handle_in("mute_person", %{"user_id" => id, "muted" => muted}, socket) when is_boolean(muted) do
    user_id = socket.assigns.user_id

    result =
      case AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil) do
        other when is_integer(other) and muted -> Autogenesis.PersonMutes.mute(user_id, other)
        other when is_integer(other) -> Autogenesis.PersonMutes.unmute(user_id, other)
        _ -> {:error, "There's nobody by that name."}
      end

    case result do
      :ok -> {:reply, {:ok, %{"muted" => muted, "people" => Autogenesis.PersonMutes.list(user_id)}}, socket}
      {:error, msg} -> {:reply, {:error, %{"message" => msg}}, socket}
    end
  end

  def handle_in("list_muted_people", _params, socket) do
    {:reply, {:ok, %{"people" => Autogenesis.PersonMutes.list(socket.assigns.user_id)}}, socket}
  end

  # MEMORIES ON YOUR PROFILE (PUBLIC-MEMORIES-PLAN) — every event in this
  # person's memory gallery, with the host's answer, their own, and whether
  # they may change either. The viewer is the socket's user; there is no way
  # to ask about somebody else's list.
  def handle_in("profile_memories", _params, socket) do
    {:reply, {:ok, %{"memories" => Autogenesis.PublicMemories.manage(socket.assigns.user_id)}}, socket}
  end

  # One memory on or off this person's profile – from the memories gallery or
  # from their own profile card (`door`, telemetry only). The rules – theirs
  # to change, the host's privacy first – are `PublicMemories`'; this only
  # reads the params.
  def handle_in("set_profile_memory", %{"id" => id} = params, socket) do
    user_id = socket.assigns.user_id
    build_id = AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil)

    result =
      cond do
        not is_integer(build_id) -> {:error, "That isn't one of your events."}
        is_boolean(params["shown"]) -> Autogenesis.PublicMemories.set_shown(user_id, build_id, params["shown"], params["door"])
        true -> {:error, "Nothing to change."}
      end

    case result do
      {:ok, _} -> {:reply, {:ok, %{"memories" => Autogenesis.PublicMemories.manage(user_id)}}, socket}
      {:error, msg} -> {:reply, {:error, %{"message" => msg}}, socket}
    end
  end

  # A PUBLIC MEMORY, for somebody who was not there — off a profile or a
  # friend's alert. `PublicMemories.may_view?/2` is the door: somebody who
  # could see it on a card they may open, or somebody who was there. An id
  # alone opens nothing (ids count up). `door` is telemetry only.
  def handle_in("public_memory", %{"id" => id} = params, socket) do
    user_id = socket.assigns.user_id

    with build_id when is_integer(build_id) <- AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil),
         %Sandbox.Build{} = build <- Sandbox.get_build(build_id),
         true <- Autogenesis.PublicMemories.may_view?(build, user_id),
         %{} = memory <- Autogenesis.PublicMemories.public_view(build) do
      door = if params["door"] in ~w(profile alert), do: params["door"], else: "profile"

      Autogenesis.Funnel.track("public_memory_opened", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"door" => door}
      })

      {:reply, {:ok, %{"memory" => memory}}, socket}
    else
      _ ->
        {:reply, {:error, %{"code" => "not_found", "message" => "That memory isn't shared any more."}}, socket}
    end
  end

  # THE GALLERY LANE ASKS FOR THE EVENT'S DETAILS NOW.
  #
  # It used to take the slug and nothing else, so a cloned event had no date,
  # no time, no place, no capacity, no cost, no RSVP deadline and no audience
  # rung — while the prompt lane collected every one of them on the create page
  # and handed them to the builder as DECLARED DETAILS. The template's demo
  # seed hid it: a clone stated a date the host never picked. With the masthead
  # rebind the page correctly shows nothing until a date exists, which is
  # honest and makes the omission plain.
  #
  # Same params as create_build, same whitelist (declared_facts/1), and the
  # details step is SKIPPABLE — a clone with no answers is exactly the clone
  # this handler made before, and the desk's first-word row chases what is
  # missing.
  def handle_in("clone_template_to_build", %{"slug" => slug} = params, socket)
      when is_binary(slug) do
    # The record exemplar and the shells have their own doors, with their own
    # checks; by name through this one they are the same as not found.
    template = if Templates.server_owned_slug?(slug), do: nil, else: Templates.get_by_slug(slug)

    case template do
      nil ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Template not found"}}, socket}

      template ->
        clone_to_build(template, slug, params, socket, [])
    end
  end

  def handle_in("clone_template_to_build", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "slug required"}}, socket}
  end

  def handle_in("create_blank_event", %{"title" => title} = params, socket) do
    case AutogenesisWeb.UserChannel.Helpers.clone_title(title) do
      nil ->
        {:reply, {:error, %{"message" => "Give the event a name."}}, socket}

      title ->
        template = %{
          "slug" => "blank",
          "title" => title,
          "category" => "gathering",
          "ast" => Autogenesis.AgentDrafts.Compiler.blank(title)
        }

        clone_to_build(template, "blank", Map.take(params, ["title", "team_id"]), socket,
          extra_facts: [declared_audience: "invite_only"]
        )
    end
  end

  def handle_in("create_blank_event", _, socket),
    do: {:reply, {:error, %{"message" => "Give the event a name."}}, socket}

  # ---- create_past_event (PAST-PLAN §1) ----
  #
  # "ADD PAST EVENT". The host is recording something that already happened, so
  # they get the album, the guest list and the leave-behind with NO model call:
  # this clones the RECORD exemplar and applies their own facts over it.
  # Instant, free, and its artwork is a bank pick rather than a generation.
  #
  # THE SLUG IS THE SERVER'S. The client asks for a past event and never spells
  # an exemplar name, so which page a record is stays one decision, in
  # `Templates.record_slug/0`.
  #
  # THE DAY IS REQUIRED AND MUST ALREADY HAVE PASSED, refused here as well as
  # in the changeset and through the SAME predicate rather than a second copy
  # of the rule — `Build.day_has_passed?/1` takes the shape, so the door can
  # ask it about a declaration nothing has written yet. Without the door check
  # a future date would be dropped by the changeset and quietly produce an
  # ordinary forthcoming event wearing the record page.
  def handle_in(
        "create_past_event",
        %{"time_shape" => %{"lifecycle" => "dated", "param" => day}} = params,
        socket
      )
      when is_binary(day) and day != "" do
    cond do
      # MULTIDAY-PLAN §1: a past trip is recorded with its last day, and it is
      # past only once that day is – the same predicate, given the whole span.
      not Autogenesis.Sandbox.Build.day_has_passed?(%{
        lifecycle: "dated",
        lifecycle_param: day,
        lifecycle_end: AutogenesisWeb.UserChannel.Helpers.declared_series_end(params["time_shape"])
      }) ->
        {:reply,
         {:error,
          %{
            "code" => "not_past",
            "message" => "Pick the day it happened – it has to be today or earlier."
          }}, socket}

      is_nil(Templates.record_template()) ->
        {:reply,
         {:error,
          %{"code" => "unavailable", "message" => "Past events aren't available right now."}},
         socket}

      true ->
        clone_to_build(
          Templates.record_template(),
          Templates.record_slug(),
          params,
          socket,
          extra_facts: [declared_retro: true],
          funnel_event: "past_event_created",
          look_door: "past_event"
        )
    end
  end

  def handle_in("create_past_event", _params, socket) do
    {:reply,
     {:error, %{"code" => "bad_request", "message" => "A past event needs the day it happened."}},
     socket}
  end

  # The ONE clone path, behind both doors. This was the body of
  # `clone_template_to_build`; `opts` is what the two doors differ by and
  # nothing else about it changed.
  defp clone_to_build(template, slug, params, socket, opts) do
    user_id = socket.assigns.user_id
    clone_opts = [title: AutogenesisWeb.UserChannel.Helpers.clone_title(params["title"])]

    case Sandbox.clone_template_to_build(template, user_id, AutogenesisWeb.UserChannel.Helpers.build_user_context(socket), clone_opts) do
      {:ok, new_build} ->
        # AFTER the clone, never before: clone_template_to_build carries the
        # template's own archetype and (tbd/ongoing) lifecycle, and the
        # host's answer has to beat the envelope's when they disagree. The
        # envelope still cannot declare a shape that needs a parameter — a
        # file on disk knows the occasion, never the day.
        # PAST-PLAN: `extra_facts` FIRST in the keyword list on purpose —
        # `Keyword.get/2` takes the first match, so a door that forces a
        # declaration beats whatever `declared_facts/1` read out of the
        # payload. The past-event door forces `declared_retro` rather than
        # trusting a flag the client sent.
        facts =
          Keyword.get(opts, :extra_facts, []) ++
            declared_facts(params) ++ [owner_locale: socket.assigns[:device_locale]]

        Builds.apply_creation_declarations(new_build.id, user_id, facts)

        # A GALLERY TEMPLATE'S OWN IDEAS AND MESSAGES (owner, Sep 26 2026):
        # written once per template, carried here with no model call – what a
        # sentence-made event gets from its two background passes.
        Autogenesis.TemplateExtras.carry(template, new_build.id)

        # SAVED LOOKS: the host's "Use on new events" look. A clone already
        # has its page, so the declaration is written straight into it.
        Autogenesis.SavedLooks.wear_default(new_build.id, user_id, Keyword.get(opts, :look_door, "template"))
        Autogenesis.MimiDefaults.apply(new_build.id, user_id, Keyword.get(opts, :look_door, "template"))

        # SAVED PLACES: the host's "Start events with this address" place, when
        # the details step named none (a past event, an online one and a place
        # the group votes on are all left alone – `SavedPlaces.start_new_event`).
        # Before the vote sync below, which reads whether a place is named.
        Autogenesis.SavedPlaces.start_new_event(new_build.id, user_id)

        # GROUP-PICKS: a clone never passes `persist_generated`, so it takes its
        # votes here — the place vote the details step declared, or the day vote
        # a tbd occasion owes when its exemplar carries none.
        Autogenesis.GroupPicks.sync(new_build.id, user_id)

        # ARTWORK: a clone of an exemplar that carries NO motif of its own
        # would be permanently plain, which is the defect EVENT-IMAGE-PLAN
        # fixed for the 68 exemplars that do carry one. `MotifRunner.seed/2`
        # is a BANK PICK — a map read, synchronous, no model call
        # (ARTWORK-PLAN §1) — so the event has its artwork before this reply
        # is built.
        #
        # AFTER the declarations for the reason ai.ex gives at its own seed
        # call: the pick reads the title, the occasion shape and the time
        # shape, and the last of those is written by the line above.
        #
        # GATED ON HAVING NONE, so a gallery clone keeps the exemplar's
        # artwork exactly as it does today — `skip?/2` would not protect it
        # (it returns false for `from_template?` artwork on purpose, so a
        # stand-in can be replaced by a real pick later).
        #
        # This is what PAST-PLAN §1 rests on: `looking-back` ships no motif,
        # because every retro event cloning one file would wear one face.
        if is_nil(new_build.motif) do
          Autogenesis.Workers.MotifRunner.seed(new_build.id, slug)
        end

        # NO COVER RUNNER ON A RECORD, deliberately (PAST-PLAN §1). A cover
        # is a network retrieval, and on an event that already happened the
        # face is going to be a real photograph within minutes —
        # `Archive.face/2` prefers a memory photo over the cover — so the
        # call would buy a placeholder that is immediately outranked.

        # `build_cloned` has been in Funnel's event list for months and was
        # never once emitted, so the gallery lane is the one create path
        # nothing measures. The props say what the copy was made with; `door`
        # says which way in – "gallery" (Use this template, straight into
        # Make it yours since Sep 26 2026), "occasion" (a rail suggestion
        # with its day), or "details" (an older app still showing the form).
        Autogenesis.Funnel.track(Keyword.get(opts, :funnel_event, "build_cloned"), %{
          user_id: user_id,
          build_id: new_build.id,
          props: %{
            "slug" => slug,
            "door" => if(params["door"] in ["gallery", "occasion"], do: params["door"], else: "details"),
            "time_shape" => Keyword.get(facts, :declared_lifecycle) || "none",
            "audience" => Keyword.get(facts, :declared_audience) || "none",
            "details" => map_size(Keyword.get(facts, :declared_details) || %{}),
            "cohosts" => length(Keyword.get(facts, :cohost_emails, [])),
            "days" => AutogenesisWeb.UserChannel.Helpers.declared_days(params["time_shape"])
          }
        })

        # Re-read so the reply already carries what those writes stamped —
        # the rail's first paint of this event, not a later push.
        new_build = Sandbox.get_build!(new_build.id)
        builds = Builds.list_for_user(user_id)

        {:reply,
         {:ok,
          %{
            "build" => S.build_summary(new_build, "owner"),
            "builds" => S.build_summaries(builds, &AutogenesisWeb.UserChannel.Helpers.role_for(&1, user_id), viewer: user_id)
          }}, socket}

      {:error, %Ecto.Changeset{} = cs} ->
        msg =
          cs.errors
          |> Enum.map(fn {f, {m, _}} -> "#{f}: #{m}" end)
          |> Enum.join("; ")

        {:reply, {:error, %{"code" => "invalid", "message" => msg}}, socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}
    end
  end

  # ---- preview_template / preview_build ----
  # Read-only "look before adding": returns {ast, state} so the client can
  # render the miniapp without creating a build (template) or joining /
  # becoming a collaborator (public build). No side effects, no membership.
  def handle_in("preview_template", %{"slug" => slug}, socket) when is_binary(slug) do
    case Templates.get_by_slug(slug) do
      nil ->
        {:reply, {:error, %{"message" => "Template not found"}}, socket}

      t ->
        # Templates carry a "vibe" token — expand to the concrete theme so the
        # preview renders exactly what a clone would. Same for relative-date
        # macros in the seed rows ("$today+1d@15:15"), which load_state expands
        # on a real clone — without this the preview would show raw macros.
        ast = Autogenesis.Vibes.expand_ast(t["ast"] || %{})

        state =
          Map.get(ast, "state", %{})
          # NO ANCHOR, deliberately: this is a TEMPLATE, and a template has no
          # date until somebody makes an event of it. $event_date falls back to
          # today here, which is what the preview should show.
          |> Autogenesis.SeedDates.expand()
          |> Autogenesis.ActionExecutor.recompute_derived(ast)

        # The artwork the clone would get, composed from the template's OWN
        # motif — every offerable template carries one since the sweep, and a
        # preview without it shows a page missing the first thing a host sees.
        # Shaped as a build because that is what the composition reads.
        art = %{
          id: nil,
          title: t["title"],
          raw_code: Jason.encode!(ast),
          motif: nil,
          motif_display: nil,
          cover_image: nil
        }
        |> Map.merge(Templates.artwork_attrs(t))

        {:reply,
         {:ok,
          %{
            "ast" => ast,
            "state" => state,
            "title" => t["title"],
            "icon" => t["icon"],
            "ground" => S.ground_map(art),
            "motif" => S.motif_map(art),
            "artwork" => Autogenesis.Motif.artwork(art)
          }}, socket}
    end
  end

  def handle_in("mark_build_chat_read", %{"build_id" => build_id}, socket)
      when is_integer(build_id) do
    user_id = socket.assigns.user_id
    {:ok, _zero} = Autogenesis.MessageReads.mark_read(user_id, build_id)

    # Tell THIS user's other devices to clear the badge too.
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "user_builds_#{user_id}",
      {:build_message_read, build_id}
    )

    {:reply, {:ok, %{"build_id" => build_id, "unread" => 0}}, socket}
  end

  def handle_in("mark_build_chat_read", _params, socket) do
    {:reply, {:error, %{message: "build_id required"}}, socket}
  end

  # The read broadcast (from this or another device) → push zero to clear.
  def handle_info({:build_message_read, build_id}, socket) do
    push(socket, "build_message_unread", %{
      "build_id" => build_id,
      "unread" => 0
    })

    {:noreply, socket}
  end

  # DARK MODE set on one of this account's devices (HOUSE-PALETTE-PLAN): every
  # open session follows, since the look is the account's.
  def handle_info({:house_look, on}, socket) when is_boolean(on) do
    push(socket, "house_look", %{"dark_mode" => on})
    {:noreply, socket}
  end

  # =====================================================================
  # SERVER PUBSUB → CLIENT PUSHES
  # =====================================================================

  # EVENTS PIVOT: this account just landed on an event's list — by acting on
  # it (Sandbox.record_participation/2) or any other way in
  # (Sandbox.add_member/3) — tell its rail to re-list.
  @impl true
  def handle_info({:build_joined, build}, socket) do
    push(socket, "build_joined", %{build: S.build_summary(build, "collaborator")})
    {:noreply, socket}
  end

  # The viewer's own RSVP changed (theirs, the host's on their behalf, an
  # approval): the rail's "You're going" pill re-lists.
  @impl true
  def handle_info({:rail_changed, build}, socket) do
    push(socket, "rail_changed", %{"build_id" => build.id})
    {:noreply, socket}
  end

  def handle_info({:build_message_unread, build_id}, socket) do
    user_id = socket.assigns.user_id
    count = Autogenesis.MessageReads.unread_count(user_id, build_id)

    push(socket, "build_message_unread", %{
      "build_id" => build_id,
      "unread" => count
    })

    {:noreply, socket}
  end

  # A host corrected a message this person got (SentMessages): the in-app copy
  # changes in place, marked edited. Nothing new arrives, so no badge moves.
  def handle_info({:notification_edited, payload}, socket) do
    push(socket, "notification_edited", payload)
    {:noreply, socket}
  end

  # Sweeper fired a rule → fan-out brought us here → push to the client so the
  # launcher can badge / show the notification.
  def handle_info({:notification_delivered, event}, socket) do
    read_at =
      case Map.get(event, :read_at) do
        %DateTime{} = dt -> DateTime.to_iso8601(dt)
        other -> other
      end

    push(socket, "notification_delivered", %{
      "id" => Map.get(event, :delivery_id),
      "rule_id" => event.rule_id,
      "build_id" => event.build_id,
      # The SAME key the list sends. A row that arrived live and a row
      # fetched a minute later must draw identically, and a payload that
      # carries the name on one path only is how they come apart.
      "build_title" =>
        Sandbox.titles_for_builds([event.build_id]) |> Map.get(event.build_id),
      "topic" => event.topic,
      "message" => event.message,
      "data" => event.data,
      "inserted_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "read_at" => read_at
    })

    {:noreply, socket}
  end

  # Generation/evolution results arrive ALREADY PERSISTED by the Oban job
  # (Builds.run_generation / run_evolution). These handlers only push — they
  # run once per subscribed socket, so any work here would duplicate on a
  # second device or extra browser tab (the old double-persist bug).
  # Intake named the app, seconds into generation. The launcher shows the real
  # title + emoji on the still-building tile instead of sitting on the neutral
  # "Building…"/⏳ placeholder until the whole run finishes. A full summary (not
  # just the two fields) so the client swaps the row wholesale and `status`
  # keeps driving the timer.
  def handle_info({:build_labeled, build}, socket) do
    # CREATE-PLAN §3 — THE FACTS RIDE THE NAMING BEAT, and not `build_summary`.
    # This is the moment intake's read exists, which is the moment the wait
    # screen can stop saying "reading your plan" and start showing what it
    # read. Kept off the summary deliberately: that payload is per row on every
    # home load and only ever ONE build is being confirmed — the same
    # reasoning as the `card` URL beside it.
    push(socket, "build_labeled", %{
      build: S.build_summary(build, "owner"),
      facts: S.build_facts(build)
    })

    {:noreply, socket}
  end

  # SUBJECT-MODEL CLARIFICATION: generation paused to ask who will use the app.
  # A full summary (the tile swaps wholesale, same contract as build_labeled)
  # plus the wire-safe question (resume args stripped by the serializer). The
  # client shows the one-tap chip sheet; the tile shows "needs your answer"
  # until answered or the timed fallback proceeds.
  def handle_info({:build_question, build}, socket) do
    push(socket, "build_question", %{
      build: S.build_summary(build, "owner"),
      question: S.public_pending_question(build.pending_question)
    })

    {:noreply, socket}
  end

  # The event's artwork landed (MotifRunner), which is a different moment from
  # the page landing and usually an EARLIER one — the motif is one cheap call
  # and generation is many. Carries the id alone: the client already holds the
  # card URL and re-fetches it past its own cache.
  def handle_info({:build_artwork, build_id}, socket) do
    push(socket, "build_artwork", %{build_id: build_id})
    {:noreply, socket}
  end

  def handle_info({:build_persisted, result}, socket) do
    push(socket, "build_complete", S.full_state(result))
    {:noreply, socket}
  end

  def handle_info({:build_failed, _bad_code, error_msg, build}, socket) do
    # Already marked failed by the job — push only.
    # `retryable` is what puts Try again beside the words: a failure that was
    # ours can be asked again, a decline cannot.
    push(socket, "build_failed", %{
      build_id: build.id,
      error: error_msg,
      retryable: Builds.retryable?(Autogenesis.Sandbox.get_build(build.id))
    })
    {:noreply, socket}
  end

  def handle_info({:build_updating, build_id}, socket) do
    # Evolve/reconcile started — the client marks the build "updating" and runs
    # its elapsed timer. Clearing happens on evolution_complete/build_updated.
    push(socket, "build_updating", %{build_id: build_id})
    {:noreply, socket}
  end

  # PHASE-TAGGED variant (Phase 6r3): the pipeline says WHICH stage started —
  # "generating" (an LLM evolve is running) vs "publishing" (an already-seen
  # draft is shipping). The client keys its progress copy off the phase so a
  # publish never re-dresses as generation. meta.audience = the surface tab
  # the work addresses (informational).
  def handle_info({:build_updating, build_id, meta}, socket) when is_map(meta) do
    push(socket, "build_updating", %{
      build_id: build_id,
      phase: Map.get(meta, :phase) || Map.get(meta, "phase") || "generating",
      surface: Map.get(meta, :audience) || Map.get(meta, "audience")
    })

    {:noreply, socket}
  end

  def handle_info({:evolution_persisted, result}, socket) do
    push(socket, "evolution_complete", S.full_state(result))
    {:noreply, socket}
  end

  # A DRAFT evolve landed (Edit Mode publish gate): nothing published, so no
  # full_state — the staged AST reaches the owner via the build channel's
  # draft_updated push. The client clears its "updating…" timer off this, so
  # it carries the FULL build detail (raw_code is untouched by a draft evolve,
  # so the real detail correctly reads "ready").
  def handle_info({:draft_evolution_persisted, build_id}, socket) do
    build = Autogenesis.Sandbox.get_build!(build_id)
    push(socket, "evolution_complete", %{build: S.build_detail(build), draft: true})
    {:noreply, socket}
  end

  def handle_info({:evolution_failed, _bad_code, error_msg, build}, socket) do
    push(socket, "evolution_failed", %{build_id: build.id, error: error_msg})
    {:noreply, socket}
  end

  # A new direct message arrived (or we sent one from another device) — push it
  # so any open thread appends live and the community unread badge updates.
  def handle_info({:new_dm, message}, socket) do
    push(socket, "new_dm", message)
    {:noreply, socket}
  end

  # A direct message was taken back by its sender, or reported by this user.
  def handle_info({:dm_deleted, id}, socket) do
    push(socket, "dm_deleted", %{"id" => id})
    {:noreply, socket}
  end

  # A direct message was corrected by its sender – the new words, in place.
  def handle_info({:dm_edited, message}, socket) do
    push(socket, "dm_edited", message)
    {:noreply, socket}
  end

  # Someone sent us a friend request — push to client so badge updates.
  def handle_info({:friend_request_received, friend}, socket) do
    push(socket, "friend_request_received", %{"friend_id" => friend.id})
    {:noreply, socket}
  end

  # Our outgoing request was accepted — push so the UI updates "Pending" → "Friends".
  def handle_info({:friend_request_accepted, friend}, socket) do
    push(socket, "friend_request_accepted", %{"friend_id" => friend.id})
    {:noreply, socket}
  end

  # The other user removed us as a friend.
  def handle_info({:friend_removed, friend}, socket) do
    push(socket, "friend_removed", %{"friend_id" => friend.id})
    {:noreply, socket}
  end

  # Live activity: a member of one of our shared apps did something. Push it so
  # the feed prepends it in real time. Skip events we authored ourselves.
  def handle_info({:activity_event, event}, socket) do
    if event["user_id"] != socket.assigns.user_id do
      push(socket, "activity_event", event)
    end

    {:noreply, socket}
  end

  # Live reactions: someone toggled a reaction on a feed event. Push the new
  # count map so every viewer's row updates.
  def handle_info({:activity_reaction, payload}, socket) do
    push(socket, "activity_reaction", payload)
    {:noreply, socket}
  end

  # SAVED PLACES (owner, Sep 26 2026) – the Where editor's side of a facts
  # write. A `place_id` is one of the host's own places, resolved HERE (name,
  # street, pin and getting-in note come from their list, never the client);
  # any other place written is counted by how it was set, and ends the chip's
  # suggestion. "Save to my places" rides the same write.
  # ── SET_BUILD_FACTS, IN TWO HALVES ──────────────────────────────────────
  #
  # The wait screen's door, which Make it yours' chips and the desk's details
  # row use too. Split so the EVENT channel can hold the same write for Save
  # (ONE-PANEL-PLAN §4): `check_build_facts/3` asks everything that must be
  # asked before a write – the shape lock, answered votes – without writing;
  # `apply_build_facts/4` writes. The account channel runs both at once; the
  # event channel runs the first when the host taps and the second at Save
  # (`AutogenesisWeb.BuildChannel.StagedSettings`).

  @doc false
  def check_build_facts(build, params, device_locale) do
    # A chip that names the place keeps the street beside it – before the
    # whitelist sees the params.
    params = merge_place(params, build)

    facts =
      declared_facts(params) ++
        [
          # The caller IS the owner on every creation door, which is what
          # makes their device tag the event's own currency signal — so a
          # cost typed on the confirm is denominated exactly as one typed
          # on the create sheet.
          owner_locale: device_locale
        ]

    # GROUP-PICKS: a fact that takes a vote AWAY is asked about before it is
    # written, not after — once anybody has voted, un-picking "the group
    # picks" throws their answers out, so the host is told the count and
    # confirms. Checked against the facts as they WOULD be, without writing.
    # TIME-SHAPE-PLAN §3: THE SHAPE IS FREE ONLY WHILE THE EVENT IS STILL
    # BEING MADE. This door re-declares facts wholesale and cannot close a
    # round or rebuild the page, so once anybody has been told or has
    # answered, a different shape goes through `apply_fact_change` (which
    # can) — or, for a new occasion, Run it again. The app used to hold this
    # line alone (`allowShapeChange`); the server holds it now.
    shape_locked? =
      case facts[:declared_lifecycle] do
        nil ->
          false

        l ->
          {settled, _} = Autogenesis.Sandbox.Build.settle_declaration(l, facts[:declared_lifecycle_param])

          settled != build.lifecycle and build.lifecycle not in [nil, "tbd"] and settled != "tbd" and
            not Autogenesis.ShapeChange.fresh?(build)
      end

    case shape_locked? || AutogenesisWeb.UserChannel.Helpers.retract_blocked(build, facts, params) do
      true ->
        {:error,
         %{
           code: "shape_locked",
           message: "People already know this event – change how often it happens from its settings."
         }}

      {kind, n} ->
        {:error, %{message: "votes_cast", code: "votes_cast", kind: kind, votes: n}}

      nil ->
        {:ok, facts}
    end
  end

  @doc false
  def apply_build_facts(build, user_id, params, facts) do
    Builds.apply_creation_declarations(build.id, user_id, facts)
    relink(params["audience"], build, user_id)
    Builds.clear_declared_facts(build.id, params["clear"])
    settle_place(build.id, user_id, params)

    # THE NAME (owner, Sep 26 2026) – Make it yours' Name chip. Through the
    # one writer of a title, so the page's big title follows it as it does
    # every rename.
    with name when is_binary(name) <- AutogenesisWeb.UserChannel.Helpers.clone_title(params["name"]),
         true <- name != build.title do
      Builds.save_title(build.id, name, nil, user_id)
      Autogenesis.Funnel.track("event_renamed", %{user_id: user_id, build_id: build.id, props: %{"door" => "facts"}})
    end

    # A live page takes its vote (or loses ours) now; a page still
    # being written takes it when it lands (persist_generated).
    Autogenesis.GroupPicks.sync(build.id, user_id, confirm_retract: true)

    # CALLS-PLAN §3.2: the link chip's "Create the Zoom meeting".
    call_error =
      if params["create_call"] == true do
        case Autogenesis.Calls.create(Autogenesis.Sandbox.get_build!(build.id), user_id, "desk") do
          {:ok, _} -> nil
          {:error, words} -> words
        end
      end

    fresh = Autogenesis.Sandbox.get_build!(build.id)

    # EVERY OPEN SCREEN OF THE EVENT HEARS IT (owner, Sep 26 2026: "the
    # date didn't update"). This door was the wait screen's, when no
    # event screen was open yet, so it wrote the row and told nobody;
    # Make it yours and the desk's details row use it now, with the
    # event open beside them. The chip read the reply and showed the new
    # day while the event under it kept the old one until it was
    # reopened. The same two messages Settings' own writes send.
    AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:lifecycle_changed, fresh})
    AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, fresh})

    Autogenesis.Funnel.track("build_facts_set", %{
      user_id: user_id,
      build_id: build.id
    })

    if call_error,
      do: {:error, %{code: "call_failed", message: call_error}},
      else: {:ok, fresh}
  end
  @place_hows ~w(saved suggested recent search typed)

  defp places_payload(user_id) do
    %{
      "places" => user_id |> Autogenesis.SavedPlaces.list() |> Enum.map(&Autogenesis.SavedPlaces.to_json/1),
      "recent" => Autogenesis.SavedPlaces.recent(user_id)
    }
  end

  defp settle_place(build_id, user_id, params) do
    how = fn default -> if params["place_how"] in @place_hows, do: params["place_how"], else: default end

    case params["place_id"] do
      id when is_integer(id) ->
        case Autogenesis.SavedPlaces.get_owned(user_id, id) do
          %{} = place -> Autogenesis.SavedPlaces.apply_to_event(build_id, place, how.("saved"), user_id)
          _ -> :ok
        end

      _ ->
        if match?(%{"details" => %{"location" => %{}}}, params) do
          Autogenesis.SavedPlaces.clear_suggestion(build_id)
          Autogenesis.SavedPlaces.track_set(build_id, user_id, how.("typed"))
        end
    end

    with %{} = attrs <- params["save_place"],
         {:ok, _} <- Autogenesis.SavedPlaces.save(user_id, attrs) do
      Autogenesis.Funnel.track("place_saved", %{user_id: user_id, props: %{"door" => "event"}})
    end

    :ok
  rescue
    _ -> :ok
  end

  defp declared_facts(params) do
    [
      declared_lifecycle: AutogenesisWeb.UserChannel.Helpers.declared_lifecycle(params["time_shape"]),
      declared_lifecycle_param: AutogenesisWeb.UserChannel.Helpers.declared_lifecycle_param(params["time_shape"]),
      # SERIES-END: the last day of a repeat, when the host already knows it.
      # A SECOND fact about the same time shape, so it rides its own key —
      # `param` is the cadence and cannot answer two questions.
      declared_series_end: AutogenesisWeb.UserChannel.Helpers.declared_series_end(params["time_shape"]),
      # ROUND-DAY-PLAN: when the day is not fixed, who fixes it – the create
      # sheet's "Everyone votes / I'll announce it".
      declared_day_by: AutogenesisWeb.UserChannel.Helpers.declared_day_by(params["time_shape"]),
      declared_retro: AutogenesisWeb.UserChannel.Helpers.declared_retro(params["time_shape"]),
      declared_audience: AutogenesisWeb.UserChannel.Helpers.declared_audience(params["audience"]),
      # TEAMS-PLAN §1: which of the host's domains "anyone at …" opens to
      # (checked against the host's own at the write).
      declared_audience_domain: AutogenesisWeb.UserChannel.Helpers.declared_audience_domain(params["audience"]),
      # TEAMS-PLAN §2: "Host as" – a team the maker organizes for (checked at
      # the write, `Teams.declare_on_create/3`).
      declared_team: if(is_integer(params["team_id"]), do: params["team_id"]),
      # HOST-PLAN §2: the "More details" declarations — whitelisted keys only,
      # stamped through details_changeset downstream; and up to five co-host
      # emails, invited as co-hosts the moment the event exists.
      declared_details: AutogenesisWeb.UserChannel.Helpers.declared_details(params["details"]),
      cohost_emails: AutogenesisWeb.UserChannel.Helpers.cohost_emails(params["cohost_emails"]),
      # GROUP-PICKS: "the group picks the place". A boolean when the caller
      # said either way, nil when they did not — so a door that never asks
      # (the past lane) cannot switch off a vote somebody else declared.
      declared_place_vote: AutogenesisWeb.UserChannel.Helpers.declared_place_vote(params["place_vote"])
    ]
  end

  # CREATE-PLAN §3 — A PLACE IS TWO FIELDS IN ONE COLUMN, so a chip that sets
  # the NAME must not drop the address beside it. `location` is a map column
  # and a details write REPLACES it, so the merge has to happen before the
  # whitelist sees it. Only this door needs it: at create there is nothing to
  # merge with, and the details sheet sends the whole map because it edits both
  # halves at once.
  #
  # A NEW STREET DROPS THE OLD PIN (Sep 26 2026). Merging kept the old
  # `lat`/`lon` beside a street typed by hand, and the save's own lookup skips
  # a location that already has a pin – so the map, the calendar file and the
  # weather went on pointing at the OLD place. A street picked from search
  # brings its own pin; one typed is looked up again on save.
  defp merge_place(%{"details" => %{"location" => %{} = loc} = details} = params, build) do
    current = Map.get(build, :location) || %{}

    current =
      if Map.has_key?(loc, "address") and loc["address"] != current["address"] and not Map.has_key?(loc, "lat"),
        do: Map.drop(current, ["lat", "lon"]),
        else: current

    merged = Map.merge(current, loc)

    %{params | "details" => Map.put(details, "location", merged)}
  end

  defp merge_place(params, _build), do: params

  # "link" IS THE DEFAULT AT BIRTH and therefore writes nothing on the create
  # path — `apply_creation_declarations` has no clause for it, correctly, since
  # `Build.default_link_visibility/1` already put the row there. On an EDIT the
  # same value means something else: a host coming BACK from invite-only, which
  # is a real change and needs a real write. Same shape as the create path's
  # own rule, one rung along.
  defp relink("link", build, user_id) do
    if Map.get(build, :visibility) != "link" do
      Autogenesis.Sandbox.set_visibility(build.id, "link", user_id)
    end

    :ok
  end

  defp relink(_audience, _build, _user_id), do: :ok

  def handle_in("list_invites", _params, socket) do
    user_id = socket.assigns.user_id
    # ALL received invites (pending + resolved): the timeline keeps answered
    # invites as history. Clients derive "actionable/badged" from status.
    received = Autogenesis.Invites.list_received_for_user(user_id)
    sent = Autogenesis.Invites.list_sent_by_user(user_id)
    {:reply, {:ok, %{received: received, sent: sent}}, socket}
  end

  # UX-AUDIT-2 H2: the invitation's own Going | Maybe | Can't. The membership
  # half is `Invites.answer/3`; the answer is the ONE RSVP write, the same
  # function the page and the rail call, so an answer from the invitation
  # meets the same capacity, approval and waitlist gates as one from the page.
  # If that write refuses (full, closed), they are still in the event and the
  # reply says why, so the app can open the page where the waitlist is.
  def handle_in("respond_invite", %{"invite_id" => id, "answer" => status}, socket)
      when status in ["going", "maybe", "no"] do
    user_id = socket.assigns.user_id

    case Autogenesis.Invites.answer(id, user_id, status) do
      {:ok, invite} ->
        build = Sandbox.get_build!(invite.build_id)
        key = to_string(user_id)
        ctx = %{identity: user_id, user_id: user_id, surface: "internal", door: "invite"}

        # UX-AUDIT-5 H2: a Going on an event whose Going step asks something
        # joins them and opens the event on that step, rather than skipping
        # the host's questions, needs and names – the same reply shape as a
        # refused answer, which the app already opens the event on.
        rsvp =
          cond do
            not (Sandbox.member?(build.id, user_id) or build.owner_id == user_id) ->
              {:error, %{code: "not_member", message: nil}}

            status == "going" and AutogenesisWeb.UserChannel.Helpers.step_first?(build, key) ->
              {:error, %{code: "open_step", message: "Almost done – finish your answer on the event."}}

            true ->
              AutogenesisWeb.BuildChannel.write_rsvp(ctx, build, key, %{"status" => status}, key, false)
          end

        Autogenesis.Funnel.track("invite_answered", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"answer" => status, "rsvp" => if(match?({:ok, _}, rsvp), do: "saved", else: "refused")}
        })

        reply =
          case rsvp do
            {:ok, _} -> %{"status" => "success", "build_id" => build.id, "answer" => status}
            {:error, err} -> %{"status" => "joined", "build_id" => build.id, "answer" => status, "rsvp_error" => err[:message], "code" => err[:code]}
          end

        {:reply, {:ok, reply}, socket}

      {:error, msg} ->
        {:reply, {:error, %{message: msg}}, socket}
    end
  end

  def handle_in("respond_invite", %{"invite_id" => id, "response" => response}, socket) do
    user_id = socket.assigns.user_id

    case Autogenesis.Invites.respond(id, user_id, response) do
      {:ok, _} -> {:reply, {:ok, %{status: "success"}}, socket}
      {:error, msg} -> {:reply, {:error, %{message: msg}}, socket}
    end
  end

  def handle_in("list_notifications", params, socket) do
    user_id = socket.assigns.user_id
    limit = Map.get(params, "limit", 30) |> min(50)
    before_id = Map.get(params, "before_id")

    deliveries = Notifications.list_recent(user_id, before_id, limit)

    # THE EVENT'S NAME TRAVELS WITH THE ROW. The timeline used to look each
    # one up in its own launcher list and fall through to a generic "Page"
    # chip on a miss — and it missed for every alert about a build that list
    # does not carry (a page shared with you may not have landed yet), which
    # is most of them. A fact the
    # server knows should not be re-derived by a client that half-knows it.
    #
    # One grouped query for the page of rows, never one per row.
    titles = Sandbox.titles_for_builds(Enum.map(deliveries, & &1.build_id))

    serialized = Enum.map(deliveries, &AutogenesisWeb.UserChannel.Helpers.serialize_delivery(&1, titles))

    {:reply,
     {:ok,
      %{
        "notifications" => serialized,
        # If we got exactly the limit back, there may be more older rows.
        "has_more" => length(deliveries) >= limit,
        # Always include unread_count so any list-load doubles as a badge refresh.
        "unread_count" => Notifications.unread_count(user_id),
        # ASSISTANT-BLUEPRINT §3.6: what waits on this host across their
        # events, for the strip above the history. First page only.
        "open_decisions" => if(is_nil(before_id), do: Autogenesis.OpenDecisions.for_user(user_id), else: [])
      }}, socket}
  end

  # HOME-NEEDS (owner, Sep 27 2026): "Not now" on a Waiting on you row, from
  # the home. THE DESK'S OWN ACT – `Care.dismiss/3` at the row's severity,
  # host-gated the way the desk's `dismiss_concern` is – so putting a thing
  # down from the home and from inside the event are the same consequence.
  # The saved list drops the row at once; the reply is the fresh list.
  def handle_in("home_put_down", %{"build_id" => bid, "id" => id} = params, socket)
      when is_integer(bid) and is_binary(id) do
    user_id = socket.assigns.user_id

    with %{} = build <- Sandbox.get_build(bid),
         true <- AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      severity =
        case params["severity"] do
          s when s in ["info", "attention", "urgent"] -> String.to_existing_atom(s)
          _ -> :attention
        end

      case Autogenesis.Care.dismiss(build.id, id, severity) do
        {:ok, _} ->
          Autogenesis.OpenDecisions.drop(build.id, id)
          Autogenesis.Funnel.track("home_need_put_down", %{user_id: user_id, build_id: build.id, props: %{"family" => params["family"]}})
          {:reply, {:ok, %{"open_decisions" => Autogenesis.OpenDecisions.for_user(user_id)}}, socket}

        _ ->
          {:reply, {:error, %{message: "Couldn't put that down – try again."}}, socket}
      end
    else
      _ -> {:reply, {:error, %{code: "forbidden", message: "Only a host can do that."}}, socket}
    end
  end

  # Its Undo: pick it back up, and redraw the saved list the way the morning
  # sweep does (the desk as the owner would open it today), so the row comes
  # back where the desk would put it.
  def handle_in("home_pick_up", %{"build_id" => bid, "id" => id}, socket)
      when is_integer(bid) and is_binary(id) do
    user_id = socket.assigns.user_id

    with %{} = build <- Sandbox.get_build(bid),
         true <- AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) do
      Autogenesis.Care.undismiss(build.id, id)
      AutogenesisWeb.BuildChannel.Mimi.refresh_needs(build, Autogenesis.Occurrence.event_today(build))
      Autogenesis.Funnel.track("home_need_picked_up", %{user_id: user_id, build_id: build.id})
      {:reply, {:ok, %{"open_decisions" => Autogenesis.OpenDecisions.for_user(user_id)}}, socket}
    else
      _ -> {:reply, {:error, %{code: "forbidden", message: "Only a host can do that."}}, socket}
    end
  end

  def handle_in("mark_notification_read", %{"id" => id}, socket)
      when is_integer(id) do
    user_id = socket.assigns.user_id

    case Notifications.mark_read(id, user_id) do
      {:ok, _} ->
        {:reply, {:ok, %{"unread_count" => Notifications.unread_count(user_id)}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Notification not found"}},
         socket}

      {:error, _other} ->
        {:reply, {:error, %{"code" => "error", "message" => "Could not mark read"}}, socket}
    end
  end

  # RUN-IT-PLAN part 2, §B: reading one event's list reads its rows. The
  # client used to clear only its own counters here, so the rows stayed unread
  # and the badge came back on the next refresh.
  def handle_in("mark_build_read", %{"build_id" => build_id}, socket) when is_integer(build_id) do
    user_id = socket.assigns.user_id
    {:ok, marked} = Autogenesis.Activity.mark_build_read(user_id, build_id)

    {:reply, {:ok, %{"unread_count" => Notifications.unread_count(user_id), "marked" => marked}}, socket}
  end

  def handle_in("mark_all_notifications_read", _params, socket) do
    user_id = socket.assigns.user_id
    {:ok, marked} = Notifications.mark_all_read(user_id)

    {:reply, {:ok, %{"unread_count" => 0, "marked" => marked}}, socket}
  end

  def handle_in("mark_notification_read", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "id required"}}, socket}
  end

  def handle_in("delete_notifications", %{"ids" => ids}, socket) when is_list(ids) do
    user_id = socket.assigns.user_id

    {:ok, deleted} = Notifications.delete_deliveries(user_id, ids)

    {:reply,
     {:ok,
      %{
        "deleted" => deleted,
        "unread_count" => Notifications.unread_count(user_id)
      }}, socket}
  end

  def handle_in("delete_notifications", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "ids required"}}, socket}
  end

  @doc """
  Free-text notification request from the in-app menu. Translates via LLM,
  inserts via find_or_create_rule, returns the rule (or an error).

  Client payload:
    {"build_id": 42, "prompt": "alert me when humidity drops below 40%"}

  Replies:
    ok    -> {"rule_id": 17, "status": "created" | "existing", "topic": "weather", ...}
    error -> {"code": "translation_failed", "message": "..."}
  """

  # ==========================================================================
  # IN-APP AUTOMATIONS — structured (non-LLM) management of an app's baked
  # scheduled_actions and date-based reminders. Any host (UX-AUDIT-12, owner
  # Sep 26 2026: co-hosts are trusted with the page and what runs on it).
  # ==========================================================================
  # Any member may READ the automations (so collaborators see them, read-only);
  # the mutation handlers below take any host via fetch_hosted.
  def handle_in("list_automations", %{"build_id" => build_id}, socket) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_authorized(build_id, socket.assigns.user_id) do
      {:reply, {:ok, Autogenesis.Automations.list(build.id)}, socket}
    else
      {:error, reason} -> {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  def handle_in(
        "set_automation_enabled",
        %{"build_id" => build_id, "kind" => kind, "id" => id, "enabled" => enabled},
        socket
      )
      when is_binary(kind) and is_boolean(enabled) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, socket.assigns.user_id, "set_automation_enabled"),
         {:ok, automations} <-
           Autogenesis.Automations.set_enabled(build.id, kind, to_string(id), enabled) do
      {:reply, {:ok, automations}, socket}
    else
      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Automation not found"}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  # Preview an automation: send ONLY its notification, to the person asking.
  # Never a real run — see Automations.test_fire/4 for why.
  def handle_in("test_automation", %{"build_id" => build_id, "kind" => kind, "id" => id}, socket)
      when is_binary(kind) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, socket.assigns.user_id, "test_automation"),
         {:ok, count} <-
           Autogenesis.Automations.test_fire(
             build.id,
             kind,
             to_string(id),
             socket.assigns.user_id
           ) do
      {:reply, {:ok, %{"sent" => count}}, socket}
    else
      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"message" => reason}}, socket}

      _ ->
        {:reply, {:error, %{"message" => "Couldn't test that one."}}, socket}
    end
  end

  # Where an automation's notifications go. in_app is always on (Automations
  # normalizes it back in), so the client only ever sends email/push opt-ins.
  def handle_in(
        "set_automation_channels",
        %{"build_id" => build_id, "kind" => kind, "id" => id, "channels" => channels},
        socket
      )
      when is_binary(kind) and is_list(channels) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, socket.assigns.user_id, "set_automation_channels"),
         {:ok, automations} <-
           Autogenesis.Automations.set_channels(build.id, kind, to_string(id), channels) do
      {:reply, {:ok, automations}, socket}
    else
      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Automation not found"}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  def handle_in(
        "set_automation_cadence",
        %{"build_id" => build_id, "kind" => kind, "id" => id, "minutes" => minutes},
        socket
      )
      when is_binary(kind) and is_integer(minutes) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, socket.assigns.user_id, "set_automation_cadence"),
         {:ok, automations} <-
           Autogenesis.Automations.set_cadence(build.id, kind, to_string(id), minutes) do
      {:reply, {:ok, automations}, socket}
    else
      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Automation not found"}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  def handle_in(
        "set_automation_time",
        %{"build_id" => build_id, "id" => id, "at_minute" => at, "tz_offset" => tz} = params,
        socket
      )
      when is_integer(at) and is_integer(tz) do
    days = params["days"]

    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, socket.assigns.user_id, "set_automation_time"),
         {:ok, automations} <-
           Autogenesis.Automations.set_time_of_day(build.id, to_string(id), at, tz, days) do
      {:reply, {:ok, automations}, socket}
    else
      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Automation not found"}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  def handle_in("set_automation_time", _params, socket) do
    {:reply,
     {:error,
      %{
        "code" => "bad_request",
        "message" => "build_id, id, at_minute (int), tz_offset (int) required"
      }}, socket}
  end

  # Unified natural-language add: classify (monitor / scheduled / reminder) and
  # create the right thing. Owner-or-collaborator may attempt; the router blocks
  # non-owners from AST-changing kinds.
  def handle_in("add_automation", %{"build_id" => build_id, "prompt" => prompt} = params, socket)
      when is_integer(build_id) and is_binary(prompt) do
    tz = if is_integer(params["tz_offset"]), do: params["tz_offset"], else: 0

    # Delivery/cadence the user chose in the UI before submitting. Fed to the
    # router's LLM as context AND applied deterministically to the created rule.
    channels =
      case params["channels"] do
        list when is_list(list) ->
          allowed = Enum.filter(list, &(&1 in ["in_app", "email", "push"]))
          Enum.uniq(["in_app" | allowed])

        _ ->
          ["in_app"]
      end

    opts = [channels: channels]

    opts =
      case params["poll_interval_minutes"] do
        n when is_integer(n) and n > 0 -> Keyword.put(opts, :poll_interval_minutes, n)
        _ -> opts
      end

    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_authorized(build_id, socket.assigns.user_id),
         # Daily generation quota (cost gate): routing runs an LLM classifier.
         :ok <- Autogenesis.SpamGuard.check_generation_quota(:automations, socket.assigns.user_id) do
      # Unified discovery funnel: a request that started from a suggested chip
      # or from an assistant "set this up" button.
      if is_binary(params["suggestion"]) and params["suggestion"] != "" do
        surface =
          if params["source"] == "assistant",
            do: "assistant_automation",
            else: "automation_chip"

        Autogenesis.DiscoveryEvent.record(%{
          user_id: socket.assigns.user_id,
          build_id: build_id,
          surface: surface,
          suggestion: params["suggestion"],
          prompt: prompt,
          edited: String.trim(prompt) != String.trim(params["suggestion"])
        })
      end

      Autogenesis.NotificationRequest.reset_usage()
      result = Autogenesis.AutomationRouter.route(build, socket.assigns.user_id, prompt, tz, opts)

      AutogenesisWeb.UserChannel.Helpers.log_notification_request("build", build_id, socket.assigns.user_id, prompt, result)

      case result do
        {:ok, result} ->
          {:reply, {:ok, result}, socket}

        {:error, reason} when is_binary(reason) ->
          {:reply, {:error, %{"message" => reason}}, socket}

        {:error, _other} ->
          {:reply, {:error, %{"message" => "I couldn't set that up. Try rephrasing it."}}, socket}
      end
    else
      {:error, reason} -> {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  def handle_in("add_automation", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "build_id and prompt required"}},
     socket}
  end

  # Suggested automation prompts for the Automations & Notifications box —
  # deterministic chips computed from what the app actually contains (its
  # topics, collections, date/status fields). Tapping one prefills the
  # free-text box. Any member with access may read them.
  def handle_in("automation_suggestions", %{"build_id" => build_id}, socket)
      when is_integer(build_id) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_authorized(build_id, socket.assigns.user_id) do
      {:reply, {:ok, %{"suggestions" => Autogenesis.AutomationSuggestions.for_build(build)}},
       socket}
    else
      {:error, reason} -> {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  def handle_in("automation_suggestions", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "build_id required"}}, socket}
  end

  # QUIET HOURS — the push do-not-disturb window, stored under
  # notification_prefs["quiet_hours"]. Dedicated sanitized write: a stale
  # client can never clobber the
  # sibling keys in the column, and junk shapes can't poison
  # Notifications.quiet_hours_now?. The client sends its CURRENT utc offset
  # so the window tracks the user's wall clock without a server tz database.
  def handle_in("set_quiet_hours", %{"quiet_hours" => qh}, socket) when is_map(qh) do
    case AutogenesisWeb.UserChannel.Helpers.current_user(socket) do
      nil ->
        AutogenesisWeb.UserChannel.Helpers.account_gone_reply(socket)

      user ->
        case AutogenesisWeb.UserChannel.Helpers.sanitize_quiet_hours(qh) do
          {:ok, clean} ->
            prefs = Map.put(user.notification_prefs || %{}, "quiet_hours", clean)

            case Accounts.update_profile(user, %{"notification_prefs" => prefs}) do
              {:ok, _} -> {:reply, {:ok, %{"quiet_hours" => clean}}, socket}
              {:error, _} -> {:reply, {:error, %{"message" => "Could not save."}}, socket}
            end

          :error ->
            {:reply, {:error, %{"code" => "bad_request", "message" => "Bad quiet hours."}},
             socket}
        end
    end
  end

  def handle_in("cancel_one_off", %{"build_id" => build_id, "id" => id}, socket) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, socket.assigns.user_id, "cancel_one_off"),
         {:ok, automations} <- Autogenesis.Automations.cancel_once(build.id, to_string(id)) do
      {:reply, {:ok, automations}, socket}
    else
      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Reminder not found"}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"message" => reason}}, socket}
    end
  end

  def handle_in("cancel_one_off", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "build_id and id required"}},
     socket}
  end

  # Delete one automation of any kind (scheduled / reminder / condition / once).
  # AST-derived kinds are soft-deleted server-side; one-offs are removed.
  def handle_in(
        "delete_automation",
        %{"build_id" => build_id, "kind" => kind, "id" => id},
        socket
      )
      when is_binary(kind) do
    with {:ok, build} <- AutogenesisWeb.UserChannel.Helpers.fetch_hosted(build_id, socket.assigns.user_id, "delete_automation"),
         {:ok, automations} <- Autogenesis.Automations.delete(build.id, kind, to_string(id)) do
      Autogenesis.Funnel.track("automation_deleted", %{
        user_id: socket.assigns.user_id,
        build_id: build.id,
        props: %{"kind" => kind, "role" => if(build.owner_id == socket.assigns.user_id, do: "owner", else: "cohost")}
      })

      {:reply, {:ok, automations}, socket}
    else
      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Automation not found"}}, socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"message" => reason}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{"message" => "#{inspect(reason)}"}}, socket}
    end
  end

  def handle_in("delete_automation", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "build_id, kind, id required"}},
     socket}
  end

  # ---- Direct messages (1:1, community members only) ----------------------

  def handle_in("send_dm", %{"to_user_id" => to, "body" => body}, socket)
      when is_integer(to) and is_binary(body) do
    case Autogenesis.Messaging.send_message(socket.assigns.user_id, to, body) do
      {:ok, message} ->
        {:reply, {:ok, message}, socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"message" => reason}}, socket}

      {:error, _} ->
        {:reply, {:error, %{"message" => "Could not send message"}}, socket}
    end
  end

  def handle_in("send_dm", _params, socket) do
    {:reply,
     {:error, %{"code" => "bad_request", "message" => "to_user_id (int) and body required"}},
     socket}
  end

  def handle_in("list_dm_thread", %{"user_id" => other}, socket) when is_integer(other) do
    messages = Autogenesis.Messaging.list_thread(socket.assigns.user_id, other)
    Autogenesis.Messaging.mark_read(socket.assigns.user_id, other)
    {:reply, {:ok, %{"messages" => messages}}, socket}
  end

  def handle_in("list_dm_thread", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "user_id (int) required"}}, socket}
  end

  def handle_in("mark_dm_read", %{"user_id" => other}, socket) when is_integer(other) do
    Autogenesis.Messaging.mark_read(socket.assigns.user_id, other)

    {:reply, {:ok, %{"unread" => Autogenesis.Messaging.unread_count(socket.assigns.user_id)}},
     socket}
  end

  def handle_in("mark_dm_read", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "user_id (int) required"}}, socket}
  end

  def handle_in("list_dm_unread", _params, socket) do
    {:reply, {:ok, Autogenesis.Messaging.unread_summary(socket.assigns.user_id)}, socket}
  end

  # The sender takes a direct message back. Soft; both threads lose it live.
  def handle_in("delete_dm", %{"id" => id}, socket) when is_integer(id) do
    case Autogenesis.Messaging.delete_own(socket.assigns.user_id, id) do
      {:ok, id} ->
        Autogenesis.Funnel.track("dm_deleted", %{user_id: socket.assigns.user_id})
        {:reply, {:ok, %{"id" => id}}, socket}

      _ ->
        {:reply, {:error, %{"code" => "not_found", "message" => "That message is already gone."}}, socket}
    end
  end

  def handle_in("delete_dm", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "id (int) required"}}, socket}
  end

  # The sender corrects a direct message. Both threads get the new words live;
  # nothing is pushed or emailed again. Metered like posting a correction in
  # the event chat.
  def handle_in("edit_dm", %{"id" => id, "body" => body}, socket) when is_integer(id) and is_binary(body) do
    uid = socket.assigns.user_id

    if Autogenesis.SpamGuard.allow?({:edit_dm, uid}, [{20, 60}, {300, 86_400}]) do
      case Autogenesis.Messaging.edit_own(uid, id, body) do
        {:ok, map} ->
          Autogenesis.Funnel.track("dm_edited", %{user_id: uid})
          {:reply, {:ok, %{"message" => map}}, socket}

        {:error, :unchanged} ->
          {:reply, {:ok, %{"unchanged" => true}}, socket}

        {:error, :empty} ->
          {:reply, {:error, %{"code" => "empty", "message" => "A message can't be empty – delete it instead."}}, socket}

        _ ->
          {:reply, {:error, %{"code" => "not_found", "message" => "That message is already gone."}}, socket}
      end
    else
      {:reply, {:error, %{"code" => "rate_limited", "message" => "You're doing that a bit too fast – give it a moment and try again."}}, socket}
    end
  end

  def handle_in("edit_dm", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "id (int) and body required"}}, socket}
  end

  # The recipient reports a direct message: the platform queue only, hidden
  # for them at once. Metered like the event chat's reports (10 an hour).
  def handle_in("report_dm", %{"id" => id} = params, socket) when is_integer(id) do
    user_id = socket.assigns.user_id

    if Autogenesis.SpamGuard.allow?({:report_dm, user_id}, [{10, 3_600}]) do
      case Autogenesis.Messaging.report(user_id, id, params["reason"]) do
        {:ok, id} ->
          reason = if params["reason"] in Autogenesis.Moderation.reasons(), do: params["reason"], else: "none"
          Autogenesis.Funnel.track("dm_reported", %{user_id: user_id, props: %{"reason" => reason}})
          {:reply, {:ok, %{"id" => id}}, socket}

        {:error, :invalid_reason} ->
          {:reply, {:error, %{"code" => "invalid", "message" => "Pick one of the reasons, or none."}}, socket}

        {:error, :failed} ->
          {:reply, {:error, %{"code" => "failed", "message" => "Couldn't send that – try again."}}, socket}

        _ ->
          {:reply, {:error, %{"code" => "not_found", "message" => "That message is already gone."}}, socket}
      end
    else
      {:reply,
       {:error, %{"code" => "rate_limited", "message" => "You're doing that a bit too fast – give it a moment and try again."}},
       socket}
    end
  end

  def handle_in("report_dm", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "id (int) required"}}, socket}
  end

  def handle_in("list_automations", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "build_id required"}}, socket}
  end

  def handle_in("set_automation_enabled", _params, socket) do
    {:reply,
     {:error,
      %{"code" => "bad_request", "message" => "build_id, kind, id, enabled (bool) required"}},
     socket}
  end

  def handle_in("set_automation_cadence", _params, socket) do
    {:reply,
     {:error,
      %{"code" => "bad_request", "message" => "build_id, kind, id, minutes (int) required"}},
     socket}
  end

  def handle_in("set_automation_channels", _params, socket) do
    {:reply,
     {:error,
      %{"code" => "bad_request", "message" => "build_id, kind, id, channels (list) required"}},
     socket}
  end

  def handle_in("list_notification_rules", _params, socket) do
    rules = Autogenesis.Notifications.list_for_user(socket.assigns.user_id)

    # Semantic editing needs the build's AST; compute once per build.
    build_ok =
      rules
      |> Enum.map(& &1.build_id)
      |> Enum.uniq()
      |> Map.new(fn id -> {id, AutogenesisWeb.UserChannel.Helpers.build_ast_ok?(id)} end)

    serialized =
      Enum.map(rules, &AutogenesisWeb.UserChannel.Helpers.serialize_rule(&1, Map.get(build_ok, &1.build_id, false)))

    {:reply, {:ok, %{"rules" => serialized}}, socket}
  end

  def handle_in(
        "set_notification_rule_enabled",
        %{"rule_id" => rule_id, "enabled" => enabled},
        socket
      )
      when is_integer(rule_id) and is_boolean(enabled) do
    case Autogenesis.Notifications.set_rule_enabled(rule_id, socket.assigns.user_id, enabled) do
      {:ok, rule} ->
        {:reply, {:ok, %{"rule" => AutogenesisWeb.UserChannel.Helpers.serialize_rule(rule, AutogenesisWeb.UserChannel.Helpers.build_ast_ok?(rule.build_id))}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Rule not found"}}, socket}

      {:error, :unauthorized} ->
        {:reply, {:error, %{"code" => "unauthorized", "message" => "Not your rule"}}, socket}

      {:error, _} ->
        {:reply, {:error, %{"code" => "unknown", "message" => "Could not update"}}, socket}
    end
  end

  def handle_in("set_notification_rule_enabled", _params, socket) do
    {:reply,
     {:error,
      %{"code" => "bad_request", "message" => "rule_id (int) and enabled (bool) required"}},
     socket}
  end

  # STRUCTURED rule edit: cadence, labels, threshold clauses. Topic, target,
  # and params are immutable here — the server rejects anything else.
  def handle_in("update_notification_rule", %{"rule_id" => rule_id} = params, socket)
      when is_integer(rule_id) do
    attrs =
      Map.take(params, [
        "poll_interval_minutes",
        "trigger_clauses",
        "trigger_combinator",
        "display_text",
        "message_template",
        "channels"
      ])

    case Autogenesis.Notifications.update_rule(rule_id, socket.assigns.user_id, attrs) do
      {:ok, rule} ->
        {:reply, {:ok, %{"rule" => AutogenesisWeb.UserChannel.Helpers.serialize_rule(rule, AutogenesisWeb.UserChannel.Helpers.build_ast_ok?(rule.build_id))}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Rule not found"}}, socket}

      {:error, :unauthorized} ->
        {:reply, {:error, %{"code" => "unauthorized", "message" => "Not your rule"}}, socket}

      {:error, {:immutable_fields, fields}} ->
        {:reply,
         {:error,
          %{
            "code" => "immutable",
            "message" =>
              "These can't be edited on an existing alert: #{Enum.join(fields, ", ")}. Create a new alert instead."
          }}, socket}

      {:error, :duplicate_rule} ->
        {:reply,
         {:error, %{"code" => "duplicate", "message" => "You already have an identical alert."}},
         socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"code" => "invalid", "message" => reason}}, socket}

      {:error, _} ->
        {:reply, {:error, %{"code" => "unknown", "message" => "Could not update"}}, socket}
    end
  end

  def handle_in("update_notification_rule", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "rule_id (int) required"}}, socket}
  end

  # Register this device's push token (FCM/APNs). Stored per user so
  # Autogenesis.Push can target the device when a "push"-channel rule fires.
  def handle_in("register_push_token", %{"token" => token} = params, socket)
      when is_binary(token) and token != "" do
    Autogenesis.Push.register_token(
      socket.assigns.user_id,
      token,
      to_string(params["platform"] || "unknown")
    )

    {:reply, {:ok, %{}}, socket}
  end

  def handle_in("register_push_token", _params, socket) do
    {:reply, {:error, %{"message" => "invalid push token"}}, socket}
  end

  # SEMANTIC rule edit: free-text change request, re-translated by the LLM
  # and applied in place (same rule id and history).
  def handle_in(
        "edit_notification_rule_prompt",
        %{"rule_id" => rule_id, "prompt" => prompt},
        socket
      )
      when is_integer(rule_id) and is_binary(prompt) do
    case Autogenesis.Notifications.edit_rule_via_prompt(rule_id, socket.assigns.user_id, prompt) do
      {:ok, rule} ->
        {:reply, {:ok, %{"rule" => AutogenesisWeb.UserChannel.Helpers.serialize_rule(rule, AutogenesisWeb.UserChannel.Helpers.build_ast_ok?(rule.build_id))}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Rule not found"}}, socket}

      {:error, :unauthorized} ->
        {:reply, {:error, %{"code" => "unauthorized", "message" => "Not your rule"}}, socket}

      {:error, :not_editable} ->
        {:reply,
         {:error,
          %{
            "code" => "not_editable",
            "message" =>
              "This alert can't be edited because its app is unavailable. You can pause or delete it."
          }}, socket}

      {:error, :topic_change_not_allowed} ->
        {:reply,
         {:error,
          %{
            "code" => "topic_change",
            "message" =>
              "That change needs a different data source. Keep this alert and create a new one instead."
          }}, socket}

      {:error, :duplicate_rule} ->
        {:reply,
         {:error, %{"code" => "duplicate", "message" => "You already have an identical alert."}},
         socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"code" => "invalid", "message" => reason}}, socket}

      {:error, _} ->
        {:reply, {:error, %{"code" => "unknown", "message" => "Could not edit"}}, socket}
    end
  end

  def handle_in("edit_notification_rule_prompt", _params, socket) do
    {:reply,
     {:error, %{"code" => "bad_request", "message" => "rule_id (int) and prompt required"}},
     socket}
  end

  def handle_in("delete_notification_rule", %{"rule_id" => rule_id}, socket)
      when is_integer(rule_id) do
    case Autogenesis.Notifications.delete_rule(rule_id, socket.assigns.user_id) do
      :ok ->
        {:reply, {:ok, %{}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Rule not found"}}, socket}

      {:error, :unauthorized} ->
        {:reply, {:error, %{"code" => "unauthorized", "message" => "Not your rule"}}, socket}

      {:error, _} ->
        {:reply, {:error, %{"code" => "unknown", "message" => "Could not delete"}}, socket}
    end
  end

  # Catch the broadcast from Invites.send/3
  def handle_info({:new_invite_received, invite}, socket) do
    push(socket, "new_invite", %{invite: invite})
    {:noreply, socket}
  end

  # ---- run_rule_now ----
  # Manual test-fire from the Watching list: fetch the topic's CURRENT value
  # and run the real fire path (state write + effects + delivery), so the
  # user can SEE what their automation does before trusting it.
  def handle_in("run_rule_now", %{"rule_id" => rule_id}, socket)
      when is_integer(rule_id) do
    user_id = socket.assigns.user_id

    case Autogenesis.Repo.get(Autogenesis.Notifications.Rule, rule_id) do
      %{user_id: ^user_id} = rule ->
        case Autogenesis.Topics.RuleEvaluator.manual_fire(rule) do
          :ok -> {:reply, {:ok, %{"fired" => true}}, socket}
          {:error, msg} -> {:reply, {:error, %{"message" => msg}}, socket}
        end

      _ ->
        {:reply, {:error, %{"code" => "forbidden", "message" => "Not your alert."}}, socket}
    end
  end

  def handle_in("run_rule_now", _params, socket) do
    {:reply, {:error, %{"code" => "bad_request", "message" => "rule_id required"}}, socket}
  end

  def handle_in("mark_first_build_hint_seen", _params, socket) do
    user = Accounts.get_user!(socket.assigns.user_id)

    case Accounts.mark_first_build_hint_seen(user) do
      {:ok, updated} ->
        {:reply, {:ok, %{"profile" => AutogenesisWeb.UserChannel.Helpers.serialize_profile(updated)}}, socket}

      {:error, cs} ->
        {:reply, {:error, %{"code" => "invalid", "message" => AutogenesisWeb.UserChannel.Helpers.format_changeset_errors(cs)}},
         socket}
    end
  end

  # ONE PERSON, ONE IDENTITY (IDENTITY-PLAN §4) — the same-device merge.
  #
  # Most people arrive as a guest: answering an RSVP takes a name and an email
  # and never an account. Everything they do lands against a server-signed
  # "guest:<uuid>" this device holds, and when they later sign up NONE of it
  # follows them — not the events, not their RSVPs, not their photos.
  #
  # The client hands back the token it is still holding. POSSESSION IS THE
  # PROOF: the token is server-signed, so verifying it is the whole check, and
  # a stale or forged one simply is not that person. The OTHER devices' guest
  # records come by email, at sign-in, and only under an address the account
  # has confirmed (`Identity.absorb_by_email/1`, UX-AUDIT-3 M8).
  def handle_in("absorb_guest", %{"guest_token" => token}, socket) when is_binary(token) do
    case Autogenesis.Identity.absorb_signed(socket.assigns.user_id, token) do
      {:ok, tally} ->
        # The events they went to as a guest are on their rail now, so the
        # client refreshes rather than waiting for the next cold load.
        {:reply, {:ok, %{"builds" => tally.builds, "rows" => tally.rows}}, socket}

      {:error, :not_verified} ->
        {:reply, {:ok, %{"builds" => 0, "rows" => 0}}, socket}

      {:error, _} ->
        {:reply, {:error, %{"code" => "absorb_failed", "message" => "Could not move that over."}},
         socket}
    end
  end

  def handle_in("absorb_guest", _params, socket),
    do: {:reply, {:ok, %{"builds" => 0, "rows" => 0}}, socket}

  def handle_in("mark_home_tour_seen", _params, socket) do
    user = Accounts.get_user!(socket.assigns.user_id)

    case Accounts.mark_home_tour_seen(user) do
      {:ok, updated} ->
        {:reply, {:ok, %{"profile" => AutogenesisWeb.UserChannel.Helpers.serialize_profile(updated)}}, socket}

      {:error, cs} ->
        {:reply, {:error, %{"code" => "invalid", "message" => AutogenesisWeb.UserChannel.Helpers.format_changeset_errors(cs)}},
         socket}
    end
  end

  def handle_in(_unhandled_event, _params, socket), do: {:noreply, socket}
  def handle_info(_unhandled, socket), do: {:noreply, socket}
  # ── TEAMS-PLAN §2 helpers ────────────────────────────────────────────────

  defp current_user(socket), do: Autogenesis.Repo.get(Autogenesis.Accounts.User, socket.assigns.user_id)

  defp team_act(id, socket, fun) do
    team_id = AutogenesisWeb.UserChannel.Helpers.normalize_int(id, nil)

    case fun.(team_id, socket.assigns.user_id) do
      {:ok, _} -> team_reply(team_id, socket)
      :ok -> team_reply(team_id, socket)
      {:error, words} when is_binary(words) -> {:reply, {:error, %{"message" => words}}, socket}
      _ -> {:reply, {:error, %{"message" => "Couldn't do that just now – try again."}}, socket}
    end
  end

  defp team_reply(team_id, socket) do
    {:reply,
     {:ok,
      %{
        "team" => Autogenesis.Teams.detail(team_id, socket.assigns.user_id),
        "teams" => Autogenesis.Teams.summaries(current_user(socket))
      }}, socket}
  end

  @doc """
  A fact call with what stays the OWNER's taken out when a co-host makes it:
  which team hosts the event (`team_id`), the device the event's currency is
  read from (`device_locale`) and naming co-hosts (`cohost_emails`). Shared
  with the build channel's staged door (`StagedSettings.stage_build_facts/2`).
  """
  def owner_only_facts(params, %{owner_id: owner_id}, user_id) when owner_id == user_id, do: params
  def owner_only_facts(params, _build, _user_id), do: Map.drop(params, ["team_id", "device_locale", "cohost_emails"])

  @doc """
  THE TIME SHAPE IS THE OWNER'S (owner, Sep 16 2026): a co-host's When may set
  or move the day, never change one day into several or into a repeating
  event. A refusal's words, or nil. The owner – and a call carrying no time
  shape – is never refused here.
  """
  def owner_only_refusal(%{"time_shape" => shape}, %{owner_id: owner_id} = build, user_id)
      when owner_id != user_id and is_map(shape) do
    to = AutogenesisWeb.UserChannel.Helpers.declared_lifecycle(shape)
    from = build.lifecycle

    if to in [nil, from] or (from in [nil, "tbd"] and to == "dated"),
      do: nil,
      else: "Changing how often it happens is the owner's – ask them."
  end

  def owner_only_refusal(_params, _build, _user_id), do: nil
end
