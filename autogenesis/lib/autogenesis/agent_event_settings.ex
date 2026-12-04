defmodule Autogenesis.AgentEventSettings do
  @moduledoc """
  Typed settings for a current event host. A preview is bound to its event,
  grant, actor and the state being changed. Mimi executes the native effects.
  For a shape conversion, page authoring returns to the caller's own agent.
  """
  alias Autogenesis.{Accounts, Brand, Care, Epochs, FactChange, GroupPicks, HostOffers, Sandbox}
  alias Autogenesis.AgentEvents.Receipt
  alias Autogenesis.MCP.Input
  alias AutogenesisWeb.BuildChannel.{Components, StagedSettings}
  import Autogenesis.AgentEvents.HostChannel, only: [host: 2, channel: 3, scope: 2]
  import Autogenesis.AgentEvents, only: [error: 2]

  @salt "event-setting-preview-v1"
  @id %{"type" => "integer", "minimum" => 1}
  @bool %{"type" => "boolean"}
  @date %{"type" => "string", "maxLength" => 10}
  @key %{"type" => "string", "minLength" => 1, "maxLength" => 128}
  @ownership ~w(offer_ownership withdraw_ownership answer_ownership)
  @access_fields ~w(guest_privacy guest_list reveal_at list_reveal_at memory_public open_to_ids invite_policy share_with check_in_public payment payment_required)

  def tools do
    shape = %{
      "oneOf" => [
        obj(
          %{"to" => %{"const" => "recurring"}, "cadence" => str(64), "ends_on" => @date},
          ~w(to cadence)
        ),
        obj(%{"to" => %{"const" => "dated"}, "date" => @date}, ~w(to date))
      ]
    }

    change = %{
      "oneOf" => [
        op("details", %{"fields" => obj(detail_fields())}, ["fields"]),
        op(
          "schedule",
          %{
            "fields" =>
              obj(
                Map.new(~w(date next_date ends_on deadline), &{&1, @date})
                |> Map.put("cadence", str(64))
              )
          },
          ["fields"]
        ),
        op("change_shape", %{"shape" => shape, "confirm_retract" => @bool}, ["shape"]),
        op(
          "group_picks",
          %{
            "day" => @bool,
            "date" => @date,
            "cadence" => str(64),
            "day_by" => enum(~w(guests host)),
            "place" => @bool,
            "confirm_retract" => @bool
          },
          []
        ),
        op("advance_round", %{}, []),
        op("call_off_round", %{"date" => @date, "note" => str(240)}, ["date"]),
        op("cancel_event", %{"reason" => str(300)}, []),
        op("restore_event", %{}, []),
        op(
          "copy_event",
          %{
            "lifecycle" => enum(~w(dated recurring tbd)),
            "lifecycle_param" => str(64),
            "people" => enum(~w(none came yes ordered)),
            "waitlist" => @bool,
            "stock" => enum(["left"]),
            "lots" => enum(["none"])
          },
          []
        ),
        op("rsvp_open", %{"open" => @bool}, ["open"]),
        op("slug", %{"slug" => str(80)}, ["slug"]),
        op(
          "care",
          %{"weather" => @bool, "coverage" => @bool, "coverage_template" => str(500)},
          []
        ),
        op(
          "brand",
          %{
            "colors" => nullable(%{"type" => "array", "items" => str(7), "maxItems" => 2}),
            "logo" => nullable(str(500)),
            "logo_dark" => nullable(str(500)),
            "new_events" => @bool
          },
          []
        ),
        op(
          "offer_ownership",
          %{"cohost_id" => @id, "previous_owner" => enum(~w(cohost leave))},
          ~w(cohost_id previous_owner)
        ),
        op("withdraw_ownership", %{}, []),
        op("answer_ownership", %{"accept" => @bool}, ["accept"])
      ]
    }

    [
      tool(
        "get_event_settings",
        "Read host settings, series, ownership or brand.",
        %{
          "view" => enum(~w(settings series ownership brand)),
          "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 100},
          "offset" => %{"type" => "integer", "minimum" => 0, "maximum" => 100_000}
        },
        ["view"]
      ),
      tool(
        "preview_event_setting",
        "Preview a host change. Read tool:preview_event_setting for operations.",
        %{"change" => change},
        ["change"]
      ),
      tool(
        "apply_event_setting",
        "Apply the exact host change previewed.",
        %{"preview" => str(20_000), "idempotency_key" => @key},
        ~w(preview idempotency_key)
      )
    ]
  end

  defp detail_fields do
    strings =
      Map.new(
        ~w(start_time end_time rsvp_deadline reveal_at list_reveal_at time_zone language cost_currency join_url arrival_note outcome_target outcome_floor),
        &{&1, nullable(str(500))}
      )

    flags =
      Map.new(
        ~w(chat_closed guest_photos check_in check_in_public photo_drop memory_public payment_required),
        &{&1, @bool}
      )

    Map.merge(strings, flags)
    |> Map.merge(%{
      "location" =>
        nullable(
          obj(%{
            "name" => str(160),
            "address" => str(240),
            "lat" => %{"type" => "number", "minimum" => -90, "maximum" => 90},
            "lon" => %{"type" => "number", "minimum" => -180, "maximum" => 180}
          })
        ),
      "per_day" => %{
        "type" => "object",
        "additionalProperties" =>
          obj(%{
            "door" => @bool,
            "capacity" => nullable(%{"type" => "integer", "minimum" => 1, "maximum" => 99999})
          })
      },
      "cost_per_person" =>
        nullable(%{"type" => "number", "minimum" => 0, "maximum" => 999_999.99}),
      "capacity" => nullable(%{"type" => "integer", "minimum" => 1, "maximum" => 99999}),
      "plus_ones_max" => nullable(%{"type" => "integer", "minimum" => 0, "maximum" => 10}),
      "share_with" => enum(Sandbox.Build.share_withs()),
      "guest_privacy" => enum(Sandbox.Build.guest_privacies()),
      "guest_list" => nullable(enum(Sandbox.Build.guest_lists())),
      "invite_policy" => enum(Sandbox.Build.invite_policies()),
      "open_to_ids" => %{"type" => "array", "items" => @id, "maxItems" => 500},
      "round_reset" => enum(Sandbox.Build.round_resets()),
      "archetype" => enum(~w(gathering series trip day_of decision)),
      "outcome_kind" => nullable(enum(~w(ready headcount amount decided kept))),
      "channel" => nullable(enum(Sandbox.Build.channels())),
      "setting" => enum(Sandbox.Build.settings()),
      "payment" => nullable(enum(Autogenesis.Payment.kinds()))
    })
  end

  defp str(length), do: %{"type" => "string", "maxLength" => length}
  defp enum(values), do: %{"enum" => values}
  defp nullable(spec), do: %{"anyOf" => [spec, %{"type" => "null"}]}

  defp obj(props, req \\ []),
    do: %{
      "type" => "object",
      "properties" => props,
      "required" => req,
      "additionalProperties" => false
    }

  defp op(name, props, req), do: obj(Map.put(props, "op", %{"const" => name}), ["op" | req])

  defp tool(name, desc, props, req),
    do: %{
      "name" => name,
      "description" => desc,
      "inputSchema" => obj(Map.put(props, "event_id", @id), ["event_id" | req])
    }

  def call(name, args, %{user_id: uid, grant_id: grant, scopes: scopes} = actor)
      when is_map(args) and is_integer(uid) and is_integer(grant) and is_list(scopes) do
    with %{} = t <- Enum.find(tools(), &(&1["name"] == name)),
         :ok <- Input.validate(args, t["inputSchema"]),
         :ok <-
           scope(actor, if(name == "get_event_settings", do: "events:read", else: "events:write")),
         {:ok, c} <- host(args["event_id"], actor) do
      case name do
        "get_event_settings" -> read(c, actor, args)
        "preview_event_setting" -> preview(c, actor, args["change"])
        "apply_event_setting" -> apply_preview(c, actor, args)
      end
    else
      nil -> error("unknown_tool", "Unknown event settings tool.")
      {:error, reason} -> error("invalid_arguments", reason)
      other -> other
    end
  end

  def call(_, _, _), do: error("forbidden", "A host account is required.")

  defp read(c, actor, %{"view" => "ownership"}) do
    with :ok <- scope(actor, "events:ownership"), do: channel(c, "host_offer", %{})
  end

  defp read(c, actor, %{"view" => "brand"}) do
    with :ok <- owner(c),
         :ok <- scope(actor, "profile:brand"),
         do: {:ok, %{"brand" => Brand.get(Accounts.get_user(c.user))}}
  end

  defp read(c, _, %{"view" => "series"} = args) do
    with {:ok, options} <- channel(c, "shape_options", %{}) do
      # This view contains dates and counts. The native host sheet may also
      # contain door identities and arbitrary archived participant records.
      opts = [limit: args["limit"] || 24, offset: args["offset"] || 0]

      rounds =
        Epochs.history(c.build.id, %{}, false, "internal", opts)
        |> Enum.map(&Map.take(&1, ~w(round date headcount responded off)))

      {:ok,
       Map.merge(options, %{
         "rounds" => rounds,
         "total" => Epochs.total(c.build.id),
         "schedule" => schedule(c)
       })}
    end
  end

  defp read(c, actor, %{"view" => "settings"}) do
    keys =
      Map.keys(detail_fields()) --
        if("events:share" in actor.scopes, do: [], else: ["open_to_ids"])

    {:ok,
     %{
       "details" => fields(c, keys),
       "rsvp_open" => !c.build.rsvp_closed,
       "group_picks" => fields(c, ~w(day_by place_vote)),
       "slug" => c.build.slug,
       "schedule" => schedule(c),
       "cancelled" => c.build.cancelled_at != nil,
       "care" => care(c)
     }}
  end

  defp owner(%{role: "owner"}), do: :ok
  defp owner(_), do: error("forbidden", "The event owner is required.")
  defp fields(c, keys), do: Map.new(keys, &{&1, Map.fetch!(c.build, String.to_existing_atom(&1))})
  defp schedule(c), do: fields(c, ~w(lifecycle lifecycle_param lifecycle_end next_date))
  defp care(c), do: Map.take(Care.settings_for(c.build), ~w(weather coverage coverage_template))

  defp authorize_change(c, actor, change) do
    kind = change["op"]
    owner_only = kind in ~w(offer_ownership withdraw_ownership brand slug copy_event change_shape)

    required =
      cond do
        kind in @ownership ->
          ["events:ownership"]

        kind == "brand" ->
          ["profile:brand"]

        kind == "slug" ->
          ["events:share"]

        kind == "copy_event" ->
          # Reuse also carries the source's standing jobs and sends co-host
          # invitations even when the owner chooses no guests.
          ["events:create", "events:publish", "events:share", "messages:send"] ++
            if(Sandbox.cohost_user_ids(c.build.id) == [], do: [], else: ["events:hosts"])

        kind in ~w(call_off_round cancel_event restore_event care) ->
          ["messages:send"]

        kind in ~w(change_shape schedule group_picks) ->
          ["events:publish"]

        kind == "details" ->
          keys = Map.keys(change["fields"])

          Enum.concat(
            if(Enum.any?(keys, &(&1 in @access_fields)), do: ["events:share"], else: []),
            if(keys -- StagedSettings.live_keys() == [], do: [], else: ["events:publish"])
          )

        true ->
          []
      end

    with :ok <- if(owner_only, do: owner(c), else: :ok) do
      Enum.reduce_while(required, :ok, fn perm, _ ->
        case scope(actor, perm) do
          :ok -> {:cont, :ok}
          other -> {:halt, other}
        end
      end)
    end
  end

  defp preview(c, actor, change) do
    with :ok <- authorize_change(c, actor, change), {:ok, before} <- before_change(c, change) do
      binding = {actor.grant_id, actor.user_id, c.build.id, change, fingerprint(c, before)}
      token = Phoenix.Token.encrypt(AutogenesisWeb.Endpoint, @salt, binding)

      {:ok,
       %{"change" => change, "current" => before, "preview" => token, "expires_in_seconds" => 900}}
    end
  end

  defp apply_preview(c, actor, args) do
    with {:ok, {grant, uid, event, change, digest}}
         when grant == actor.grant_id and uid == actor.user_id and event == c.build.id <-
           Phoenix.Token.decrypt(AutogenesisWeb.Endpoint, @salt, args["preview"], max_age: 900),
         :ok <- authorize_change(c, actor, change) do
      Receipt.run(
        actor,
        args["idempotency_key"],
        {"apply_event_setting", event, change, digest},
        fn ->
          with {:ok, fresh} <- host(event, actor),
               :ok <- authorize_change(fresh, actor, change),
               {:ok, before} <- before_change(fresh, change),
               true <- fingerprint(fresh, before) == digest do
            execute(fresh, change)
          else
            false -> error("stale_preview", "The event changed. Preview this change again.")
            other -> other
          end
        end
      )
    else
      {:error, _, _} = err -> err
      _ -> error("invalid_preview", "Preview the change again with this event and grant.")
    end
  end

  defp fingerprint(c, before),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary({c.build.owner_id, before}, [:deterministic]))

  defp before_change(_, %{"fields" => fields}) when map_size(fields) == 0,
    do: error("invalid_arguments", "Select at least one setting.")

  defp before_change(c, %{"op" => "details", "fields" => patch}) do
    changeset = Sandbox.event_details_changeset(c.build, patch, preview: true)

    if changeset.valid?,
      do: {:ok, fields(c, Map.keys(patch))},
      else:
        error(
          "invalid_arguments",
          "Check " <> Enum.map_join(changeset.errors, ", ", fn {key, _} -> to_string(key) end)
        )
  end

  defp before_change(c, %{"op" => "schedule"}), do: {:ok, schedule(c)}

  defp before_change(c, %{"op" => "change_shape", "shape" => shape}) do
    with {:ok, result} <- channel(c, "preview_fact_change", %{"change" => %{"shape" => shape}}) do
      next = %{lifecycle: shape["to"], lifecycle_param: shape["date"] || shape["cadence"]}
      votes = if c.build.lifecycle == "tbd", do: votes_at_stake(c, next)

      {:ok,
       %{"schedule" => schedule(c), "confirm" => result["confirm"], "votes_to_remove" => votes}}
    end
  end

  defp before_change(c, %{"op" => "group_picks"} = change) do
    case Components.group_picks_next(c.build, change) do
      {:ok, next} when map_size(next) > 0 ->
        {:ok,
         %{
           "schedule" => schedule(c),
           "place" => fields(c, ~w(location day_by place_vote)),
           "votes_to_remove" => votes_at_stake(c, next)
         }}

      {:ok, _} ->
        error("invalid_arguments", "Select a day or place decision.")

      {:error, message} ->
        error("invalid_arguments", message)
    end
  end

  defp before_change(c, %{"op" => "advance_round"}),
    do: {:ok, Map.put(schedule(c), "rounds_closed", Epochs.total(c.build.id))}

  defp before_change(c, %{"op" => "call_off_round"} = p),
    do: channel(c, "round_off", Map.take(p, ~w(date note)) |> Map.put("preview", true))

  defp before_change(c, %{"op" => kind}) when kind in ~w(cancel_event restore_event),
    do:
      {:ok,
       %{
         "cancelled" => c.build.cancelled_at != nil,
         "notice" => "Mimi notifies the event audience."
       }}

  defp before_change(c, %{"op" => "copy_event"}) do
    {:ok,
     %{
       "source_event_id" => c.build.id,
       "schedule" => schedule(c),
       "copy_includes_existing_jobs" => true,
       "co_hosts_invited" => length(Sandbox.cohost_user_ids(c.build.id))
     }}
  end

  defp before_change(c, %{"op" => "rsvp_open"}), do: {:ok, %{"open" => !c.build.rsvp_closed}}
  defp before_change(c, %{"op" => "slug"}), do: {:ok, %{"slug" => c.build.slug}}

  defp before_change(c, %{"op" => "care"} = p) do
    if map_size(p) > 1,
      do: {:ok, care(c)},
      else: error("invalid_arguments", "Select a care setting.")
  end

  defp before_change(c, %{"op" => "brand"} = p) do
    cond do
      map_size(p) == 1 ->
        error("invalid_arguments", "Select brand colors or a logo.")

      Enum.any?(~w(logo logo_dark), fn key ->
        p[key] not in [nil, ""] and not Brand.own_upload?(p[key], c.user)
      end) ->
        error("invalid_logo", "Use an image uploaded by the event owner.")

      not Enum.all?(p["colors"] || [], &Regex.match?(~r/^#[[:xdigit:]]{6}$/, &1)) ->
        error("invalid_arguments", "Use six-digit hex colors.")

      true ->
        {:ok, %{"account_brand" => Brand.get(Accounts.get_user(c.user)), "account_wide" => true}}
    end
  end

  defp before_change(c, %{"op" => "offer_ownership", "cohost_id" => to}) do
    cond do
      HostOffers.pending(c.build) != nil ->
        error("pending", "Withdraw the open offer first.")

      true ->
        case Enum.find(HostOffers.candidates(c.build), &(&1["user_id"] == to)) do
          nil -> error("not_cohost", "Choose a current co-host.")
          target -> {:ok, %{"offered_to" => target, "requires_their_acceptance" => true}}
        end
    end
  end

  defp before_change(c, %{"op" => kind}) when kind in ~w(withdraw_ownership answer_ownership) do
    case HostOffers.for_viewer(c.build, c.user) do
      %{"for_you" => true} = offer when kind == "answer_ownership" -> {:ok, offer}
      %{"for_you" => false} = offer when kind == "withdraw_ownership" -> {:ok, offer}
      _ -> error("gone", "There is no matching offer for this account.")
    end
  end

  defp votes_at_stake(c, next) do
    case GroupPicks.votes_at_stake(c.build, next) do
      {kind, count} -> %{"kind" => kind, "count" => count}
      nil -> nil
    end
  end

  defp execute(c, %{"op" => "brand"} = change) do
    # This is the same brand merge and profile changeset as the native
    # settings card. Only brand fields from this tool can enter the patch.
    user = Accounts.get_user(c.user)
    patch = Map.take(change, ~w(logo logo_dark colors new_events))
    first_palette? = (patch["colors"] || []) != [] and Brand.get(user)["colors"] == nil
    patch = if first_palette?, do: Map.put_new(patch, "new_events", true), else: patch

    case Brand.merge(user, patch) do
      {:ok, updated} -> {:ok, %{"applied" => true, "brand" => Brand.get(updated)}}
      {:error, _} -> error("invalid_brand", "The account could not save this brand.")
    end
  end

  defp execute(c, %{"op" => "change_shape", "shape" => shape} = p) do
    # The native facts writer preserves the previous meeting and broadcasts
    # the new schedule. This caller owns any requested page redesign.
    with :ok <- owner(c),
         {:ok, normalized} <- FactChange.normalize(c.build, %{"shape" => shape}),
         {:ok, _, info} <-
           FactChange.apply(c.build, normalized, c.user,
             confirm_retract: p["confirm_retract"] == true,
             door: "settings_form"
           ) do
      Components.push_draft_if_open(c.build.id)

      {:ok,
       %{
         "applied" => true,
         "round_closed" => info["round_closed"],
         "page_edit_brief" => info["page"]
       }}
    else
      {:error, code, detail} when is_map(detail) -> {:error, to_string(code), detail}
      {:error, code, detail} -> error(to_string(code), detail)
      {:error, code, message, _} -> error(to_string(code), message)
      _ -> error("refused", "The event refused this shape change.")
    end
  end

  defp execute(c, %{"op" => kind} = change) do
    params = Map.delete(change, "op")

    {event, payload} =
      case kind do
        "details" ->
          {"set_event_details", %{"details" => params["fields"]}}

        "schedule" ->
          {"set_when", params["fields"]}

        "group_picks" ->
          {"set_group_picks", params}

        "advance_round" ->
          {"epoch_rollover", %{}}

        "call_off_round" ->
          {"round_off", params}

        "cancel_event" ->
          {"cancel_event", params}

        "restore_event" ->
          {"restore_event", %{}}

        "copy_event" ->
          {"fork_event", params}

        "rsvp_open" ->
          {if(params["open"], do: "rsvp_open", else: "rsvp_close"), %{}}

        "slug" ->
          {"set_slug", params}

        "care" ->
          {"set_care", params}

        "offer_ownership" ->
          {"offer_host", %{"user_id" => params["cohost_id"], "then" => params["previous_owner"]}}

        "withdraw_ownership" ->
          {"withdraw_host_offer", %{}}

        "answer_ownership" ->
          {"answer_host_offer", params}
      end

    with {:ok, result} <- channel(c, event, payload) do
      out =
        Map.take(
          result,
          ~w(accepted date day off slug url host_offer brand invited skipped waiting)
        )

      copy_id = if kind == "copy_event", do: result["build"]["id"] || result["build"][:id]

      {:ok,
       out
       |> Map.put("applied", true)
       |> then(&if(copy_id, do: Map.put(&1, "new_event_id", copy_id), else: &1))}
    end
  end
end
