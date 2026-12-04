defmodule AutogenesisWeb.BuildChannel.StagedSettings do
  @moduledoc """
  ONE-PANEL-PLAN §4 – THE EVENT'S SETTINGS WAIT FOR SAVE.

  Make it yours, edit mode and Settings are one panel (owner, Sep 26 2026),
  and everything in it waits for Save – the day, the place, the RSVPs, who
  sees the address, the photos, who it is shown to. So does a desk card that
  changes a detail ("Add a place"), as page fixes already did.

  THE WRITERS DO NOT CHANGE. Every settings save a host makes is one of a
  handful of calls, each with its own rules and consequences (the watermark,
  the vote block, whoever was waiting being let in, the photo batch). While
  the panel is open – or when a desk card asks to stage – the call is checked
  exactly as it would be, then kept in the draft AS THE CALL IT WAS
  (`Draft.put_setting/3`) instead of written. Save runs the calls in order
  through the very same handlers (`publish/3`), so a staged save and a live
  one can never mean different things.

  Meanwhile the host's own screen draws the event as the calls would leave it
  (`preview/2`) – the date, the countdown, the place, the cost – through the
  one choke point every copy of the event passes on its way to an editing
  screen (`Writes.gated_detail/2`). Nothing is written to do that: each call's
  change is built the way its writer builds it and applied in memory.

  What stays immediate is not here at all: calling it off, handing it over,
  running it again, the cover picture, the host using their own event
  in-page, and Mimi's own acts under the two switches.

  SETTINGS-PLAN §2 (owner, Sep 27 2026): SAVE IS FOR WHAT GUESTS SEE ON THE
  EVENT. The settings that do not change the event page itself – who can find
  it and who may invite (`@live`), what the memory is afterwards, whether the
  chat takes replies, what Mimi watches for, when a round ends – are written
  the moment they change, panel open or not (`split/1`). Who can get in
  (visibility) and the email-reply route already were: they have their own
  calls, which never staged.
  """

  require Logger

  alias Autogenesis.Builds.Draft
  alias Autogenesis.Sandbox
  alias Autogenesis.Sandbox.Build
  alias AutogenesisWeb.BuildChannel.Writes

  # The calls that stage. Each maps to the build-channel handler Save runs,
  # except `set_build_facts`, the account channel's door (Make it yours'
  # chips, the desk's details row), which Save runs through its two halves.
  @ops ~w(set_event_details set_when set_group_picks apply_fact_change rsvp_closed set_build_facts)

  def ops, do: @ops

  # SETTINGS-PLAN §2: details columns nothing on the event page draws, so they
  # never wait for Save. Everything else on `Build.details_fields/0` does –
  # including the ones a page can bind (`$context.event.*`: the setting, the
  # floor, the payment) and the ones the RSVP draws (check-in, the chip-in).
  @live ~w(share_with open_to_ids invite_policy memory_public chat_closed archetype round_reset)

  @doc "The details keys that write at once, never staged."
  def live_keys, do: @live

  @doc "Split a details map into what writes now and what waits for Save."
  def split(details) when is_map(details) do
    {live, held} = Enum.split_with(details, fn {k, _} -> to_string(k) in @live end)
    {Map.new(live), Map.new(held)}
  end

  @doc false
  def track_live(socket, build, live) do
    Autogenesis.Funnel.track("settings_live", %{
      user_id: socket.assigns[:user_id],
      build_id: build.id,
      props: %{"keys" => live |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()}
    })
  end

  @doc """
  Does this call stage rather than write? While THIS screen is in the edit
  session (the panel is open), always; outside it only when the caller asks
  (`"stage" => true` – a desk card, which keeps the host on the live event).
  """
  def staging?(socket, build, params \\ %{}) do
    Writes.editor?(socket.assigns[:user_id], build) and
      ((is_map(params) and params["stage"] == true) or
         (socket.assigns[:draft_session] == true and Draft.active?(build.id)))
  end

  @doc """
  Keep one checked call for Save and answer the way the live call answers:
  the event as this screen should now see it, marked staged, with the lines
  Save will write.
  """
  def stage(socket, build, op, params) when op in @ops and is_map(params) do
    params = Map.drop(params, ["stage"])
    was = preview(build, Draft.get(build.id))
    draft = Draft.put_setting(build.id, op, params)
    draft = follow_votes(build, was, draft)

    Autogenesis.Funnel.track("settings_staged", %{
      user_id: socket.assigns[:user_id],
      build_id: build.id,
      props: %{
        "op" => op,
        "door" => if(socket.assigns[:draft_session] == true, do: "panel", else: "desk"),
        "waiting" => length(Draft.settings(draft))
      }
    })

    # Every other screen of the event stays on the saved one.


    {:reply,
     {:ok,
      %{
        "build" => Writes.gated_detail(build, socket),
        "staged" => true,
        "lines" => lines(build, draft)
      }}, socket}
  end


  # A waiting call that changes which votes the event owes ("the group picks
  # the day", "everyone votes on the place", a day named at last) brings the
  # vote onto the draft now – or takes ours off – so the host sees the page
  # as Save will leave it. Save ships that same vote live (`GroupPicks.sync/3`
  # takes it from the draft). Part of the same undo step as the call.
  defp follow_votes(build, was, draft) do
    case Autogenesis.GroupPicks.follow_in_draft(build, was, preview(build, draft)) do
      %{} = ast ->
        amended = Draft.amend_ast(build.id, Jason.encode!(ast)) || draft

        AutogenesisWeb.BuildChannel.Components.broadcast_build(
          build.id,
          {:draft_changed, %{build: build, ast: ast, has_changes: true, can_undo: true, can_redo: false}}
        )

        amended

      nil ->
        draft
    end
  end

  @doc """
  Open or close RSVPs: staged from the panel, written live anywhere else
  (the RSVP card's own switch outside edit mode is the host using their
  event).
  """
  def rsvp_closed(socket, params, closed?) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    cond do
      not Writes.host?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{code: "forbidden", message: "Only a host can open or close RSVPs."}}, socket}

      staging?(socket, build, params) ->
        stage(socket, build, "rsvp_closed", %{"closed" => closed?})

      true ->
        AutogenesisWeb.BuildChannel.Components.set_rsvp_closed(socket, closed?)
    end
  end

  @doc """
  A fact change (Settings' day, Ask Mimi's card) while the panel is open: into
  the draft's facts through the edit box's own staging (`EditFacts.stage/3`),
  which re-checks the whole staged set, starts a shape change's page rebuild
  in the draft, and is written at Save by `Hosting.publish_staged_facts/4`.
  """
  def stage_fact_change(socket, build, raw) do
    today = Autogenesis.FactChange.owner_today(build)
    was = preview(build, Draft.get(build.id))

    case Autogenesis.EditFacts.stage(build, raw, today) do
      {:staged, _facts, _lines, rebuilding} ->
        draft = follow_votes(build, was, Draft.get(build.id))

        Autogenesis.Funnel.track("settings_staged", %{
          user_id: socket.assigns[:user_id],
          build_id: build.id,
          props: %{"op" => "fact_change", "door" => "panel", "rebuild" => rebuilding == true}
        })

        {:reply,
         {:ok,
          %{
            "build" => Writes.gated_detail(build, socket),
            "staged" => true,
            "rebuilding" => rebuilding == true,
            "lines" => lines(build, draft)
          }}, socket}

      :same ->
        {:reply, {:error, %{code: "same", message: "That's already how it is."}}, socket}

      {:clone, to} ->
        {:reply, {:error, %{code: "clone", shape: to, message: "That's a new occasion – run it again and keep this one as it was."}}, socket}

      {:refused, message} ->
        {:reply, {:error, %{code: "invalid", message: message}}, socket}
    end
  end

  @doc """
  Make it yours' chips and the desk's details row, on the EVENT channel: the
  account channel's `set_build_facts` checked now (the shape lock, answered
  votes) and held for Save. Any host, like that door (Oct 2 2026); a co-host's
  call never moves the event to a team.
  """
  def stage_build_facts(socket, params) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    locale = (socket.assigns[:caller_locale_ctx] || %{})["caller_locale"]

    cond do
      not Writes.editor?(socket.assigns[:user_id], build) ->
        {:reply, {:error, %{message: "Only the hosts can change this"}}, socket}

      refusal = AutogenesisWeb.UserChannel.owner_only_refusal(params, build, socket.assigns[:user_id]) ->
        {:reply, {:error, %{message: refusal}}, socket}

      true ->
        params =
          params
          |> Map.drop(["build_id"])
          |> Map.put("device_locale", locale)
          |> AutogenesisWeb.UserChannel.owner_only_facts(build, socket.assigns[:user_id])

        owner_locale = if build.owner_id == socket.assigns[:user_id], do: locale

        case AutogenesisWeb.UserChannel.check_build_facts(build, params, owner_locale) do
          {:ok, _facts} ->
            {:reply, {:ok, body}, socket} = stage(socket, build, "set_build_facts", Map.put(params, "stage", true))
            shown = preview(build, Draft.get(build.id))
            {:reply, {:ok, Map.put(body, "facts", AutogenesisWeb.ChannelSerializers.build_facts(shown))}, socket}

          {:error, body} ->
            {:reply, {:error, body}, socket}
        end
    end
  end

  @doc """
  ONE-PANEL-PLAN §5: the event exactly as the host is editing it – the
  draft's page as its `raw_code`, the staged artwork and every staged fact
  and setting – for Preview and Guest view. The saved row for anybody not in
  the edit session (and when nothing is waiting).
  """
  def as_edited(build, socket) do
    if socket.assigns[:draft_session] == true and Writes.editor?(socket.assigns[:user_id], build) do
      as_edited(build)
    else
      build
    end
  end

  @doc "The event as its open draft would leave it (the saved row when none)."
  def as_edited(build) do
    case Draft.get(build.id) do
      nil ->
        build

      draft ->
        shown =
          build
          |> AutogenesisWeb.BuildChannel.Hosting.with_staged_look()
          |> preview(draft)

        case Draft.ast_json(draft) do
          json when is_binary(json) and json != "" -> %{shown | raw_code: json}
          _ -> shown
        end
    end
  end

  # ── the event as the calls would leave it ──────────────────────────────

  @doc """
  The event with the draft's staged facts and settings calls applied IN
  MEMORY, in order – nothing is written. A call that cannot be drawn (it is
  refused as things stand) is left out of the picture, and Save says why.
  """
  def preview(build, nil), do: build

  def preview(build, draft) when is_map(draft) do
    facts = Draft.facts(draft)
    ops = Draft.settings(draft)

    if map_size(facts) == 0 and ops == [] do
      build
    else
      build
      |> preview_fact(facts)
      |> then(fn b -> Enum.reduce(ops, b, &preview_op/2) end)
    end
  rescue
    e ->
      Logger.warning("StagedSettings.preview failed for build #{build.id}: #{Exception.message(e)}")
      build
  end

  def preview(build, _), do: build

  defp preview_op(%{"op" => "set_event_details", "params" => %{"attrs" => attrs}}, b) when is_map(attrs),
    do: details(b, attrs)

  defp preview_op(%{"op" => "set_when", "params" => attrs}, b), do: lifecycle(b, Sandbox.when_changes(b, attrs))

  defp preview_op(%{"op" => "set_group_picks", "params" => params}, b) do
    case AutogenesisWeb.BuildChannel.Components.group_picks_next(b, params) do
      {:ok, next} ->
        b
        |> lifecycle(Map.take(next, [:lifecycle, :lifecycle_param, :day_by]))
        |> then(fn b -> if Map.has_key?(next, :place_vote), do: %{b | place_vote: next.place_vote}, else: b end)
        |> then(fn b -> if Map.get(next, :place_vote) == true, do: %{b | location: nil}, else: b end)

      _ ->
        b
    end
  end

  defp preview_op(%{"op" => "apply_fact_change", "params" => %{"change" => change}}, b) when is_map(change),
    do: preview_fact(b, change)

  defp preview_op(%{"op" => "rsvp_closed", "params" => %{"closed" => closed}}, b) when is_boolean(closed),
    do: %{b | rsvp_closed: closed}

  defp preview_op(%{"op" => "set_build_facts", "params" => params}, b), do: preview_build_facts(b, params)
  defp preview_op(_op, b), do: b

  # A NORMALIZED FactChange, drawn through the same mapping `FactChange.apply`
  # writes it with (its `time_attrs/1` and `detail_attrs/2`).
  defp preview_fact(b, change) when map_size(change) == 0, do: b

  defp preview_fact(b, change) do
    b
    |> then(fn b ->
      case change do
        %{"shape" => %{"to" => to} = shape} ->
          lifecycle(b, %{lifecycle: to, lifecycle_param: shape["date"] || shape["cadence"]})

        _ ->
          b
      end
    end)
    |> then(fn b -> if is_binary(change["day_by"]), do: lifecycle(b, %{day_by: change["day_by"]}), else: b end)
    |> then(fn b ->
      case {b.lifecycle, change} do
        {"tbd", %{"date" => d}} when is_binary(d) -> lifecycle(b, %{lifecycle: "dated", lifecycle_param: d})
        _ -> lifecycle(b, Sandbox.when_changes(b, Autogenesis.FactChange.time_attrs(change)))
      end
    end)
    |> details(Autogenesis.FactChange.detail_attrs(b, change))
    |> then(fn b -> if is_binary(change["visibility"]), do: %{b | visibility: change["visibility"]}, else: b end)
  end

  # Make it yours' chips and the desk's details row: the account channel's
  # declarations, drawn the way `Builds.apply_creation_declarations/3` writes
  # them – the settled shape, the series' end, the audience, the details and
  # the place vote.
  defp preview_build_facts(b, params) do
    shape = params["time_shape"]
    declared = AutogenesisWeb.UserChannel.Helpers.declared_lifecycle(shape || %{})

    b =
      if declared do
        param =
          case {declared, AutogenesisWeb.UserChannel.Helpers.declared_lifecycle_param(shape)} do
            {l, nil} when l in ["recurring", "dated"] and l == b.lifecycle -> b.lifecycle_param
            {_, p} -> p
          end

        {l, p} = Build.settle_declaration(declared, param)
        day_by = AutogenesisWeb.UserChannel.Helpers.declared_day_by(shape)
        series_end = AutogenesisWeb.UserChannel.Helpers.declared_series_end(shape)

        b
        |> lifecycle(%{lifecycle: l, lifecycle_param: p} |> maybe(:day_by, day_by))
        |> then(fn b ->
          if l == "recurring" and is_binary(series_end), do: lifecycle(b, %{lifecycle_end: series_end}), else: b
        end)
      else
        b
      end

    b =
      case AutogenesisWeb.UserChannel.Helpers.declared_audience(params["audience"]) do
        "invite_only" -> %{b | visibility: "private"}
        "link" -> %{b | visibility: "link"}
        # TEAMS-PLAN §1: only onto a domain the event already names; picking
        # one is the Who page's own write.
        "domain" -> if is_binary(b.door_domain), do: %{b | visibility: "domain"}, else: b
        _ -> b
      end

    b =
      case AutogenesisWeb.UserChannel.Helpers.declared_details(params["details"]) do
        %{} = d when map_size(d) > 0 -> details(b, merge_location(d, b))
        _ -> b
      end

    b =
      case AutogenesisWeb.UserChannel.Helpers.declared_place_vote(params["place_vote"]) do
        v when is_boolean(v) -> %{b | place_vote: v}
        _ -> b
      end

    # The Name chip, drawn the way `apply_build_facts` writes it.
    case AutogenesisWeb.UserChannel.Helpers.clone_title(params["name"]) do
      name when is_binary(name) -> %{b | title: name}
      _ -> b
    end
  end

  # A chip that names the place keeps the street beside it (the account
  # channel's `merge_place/2`, which Save runs).
  defp merge_location(%{"location" => %{} = loc} = d, b),
    do: Map.put(d, "location", Map.merge(b.location || %{}, loc))

  defp merge_location(d, _b), do: d

  defp maybe(map, _k, nil), do: map
  defp maybe(map, k, v), do: Map.put(map, k, v)

  defp lifecycle(b, changes) when map_size(changes) == 0, do: b

  defp lifecycle(b, changes) do
    attrs = Map.merge(%{lifecycle: b.lifecycle, lifecycle_param: b.lifecycle_param}, changes)
    cs = Build.lifecycle_changeset(b, attrs)
    if cs.valid?, do: Ecto.Changeset.apply_changes(cs), else: b
  end

  defp details(b, attrs) when map_size(attrs) == 0, do: b

  defp details(b, attrs) do
    cs = Build.details_changeset(b, attrs)
    if cs.valid?, do: Ecto.Changeset.apply_changes(cs), else: b
  end

  # ── what Save will write ───────────────────────────────────────────────

  @doc """
  One line per fact that differs between the saved event and the event as
  the draft would leave it, in the `FactChange.describe/2` shape
  (`%{"key", "label", "from", "to"}`) – the staged facts' own lines first,
  then every setting the staged calls move. Read from the difference, so a
  setting added to Settings tomorrow is listed without a line of code here
  beyond its words.
  """
  def lines(build, draft) do
    facts = Draft.facts(draft)
    fact_lines = Autogenesis.FactChange.describe(build, facts)
    after_facts = preview_fact(build, facts)
    shown = MapSet.new(fact_lines, & &1["key"])

    settings_lines =
      if Draft.settings(draft) == [] do
        []
      else
        diff_lines(after_facts, preview(build, draft))
      end

    fact_lines ++ Enum.reject(settings_lines, &MapSet.member?(shown, &1["key"]))
  rescue
    _ -> []
  end

  # Every other setting: its label and the words for each value, as the
  # Settings pages say them.
  @worded [
    {:title, "Name"},
    {:rsvp_closed, "RSVPs"},
    {:plus_ones_max, "Plus-ones"},
    {:rsvp_deadline, "Answers close"},
    {:check_in, "Check-in"},
    {:per_day, "Each day"},
    {:outcome_target, "Aiming for"},
    {:outcome_floor, "At least"},
    {:guest_privacy, "Who sees the address"},
    {:guest_list, "Who sees who's coming"},
    {:reveal_at, "Address shown"},
    {:photo_drop, "Guests' photos"},
    {:photo_approval, "Photos checked first"},
    {:guest_photos, "Photos without an account"},
    {:memory_public, "The memory"},
    {:share_with, "Where it's shown"},
    {:chat_closed, "Group chat"},
    {:channel, "How people come"},
    {:join_url, "Joining link"},
    {:time_zone, "Time zone"},
    {:arrival_note, "Getting in"},
    {:setting, "Indoors or out"},
    {:round_reset, "A round ends"},
    {:payment, "Chip-in"},
    {:payment_required, "Spot waits for the chip-in"},
    {:archetype, "What it is"},
    {:place_vote, "The place"}
  ]

  def diff_lines(before, after_) do
    fact_keyed(before, after_) ++ Enum.flat_map(@worded, &worded_line(before, after_, &1))
  end

  # The facts FactChange already has words for – the same words every door
  # shows for them.
  defp fact_keyed(before, after_) do
    change =
      %{}
      |> put_if(
        after_.lifecycle != before.lifecycle and not (before.lifecycle == "tbd" and after_.lifecycle == "dated"),
        "shape",
        %{"to" => after_.lifecycle}
      )
      |> put_if(
        after_.lifecycle in ["dated"] and after_.lifecycle_param != before.lifecycle_param,
        "date",
        after_.lifecycle_param
      )
      |> put_if(
        after_.lifecycle == "recurring" and before.lifecycle == "recurring" and after_.lifecycle_param != before.lifecycle_param,
        "cadence",
        after_.lifecycle_param
      )
      |> put_if(after_.next_date != before.next_date, "next_date", after_.next_date || "")
      |> put_if(after_.lifecycle_end != before.lifecycle_end and after_.lifecycle == before.lifecycle, "ends_on", after_.lifecycle_end || "")
      |> put_if(after_.day_by != before.day_by, "day_by", after_.day_by)
      |> put_if(after_.start_time != before.start_time, "start_time", after_.start_time)
      |> put_if(after_.end_time != before.end_time, "end_time", after_.end_time)
      |> put_if(place(after_) != place(before), "place", place(after_) || "")
      |> put_if(address(after_) != address(before), "address", address(after_) || "")
      |> put_if(after_.cost_per_person != before.cost_per_person, "cost", after_.cost_per_person)
      |> put_if(after_.capacity != before.capacity, "capacity", after_.capacity)
      |> put_if(after_.visibility != before.visibility, "visibility", after_.visibility)

    # "carried" last day lines are FactChange's own business; the diff
    # already has the event's real last day.
    Autogenesis.FactChange.describe(before, change)
    |> Enum.reject(&(&1["key"] == "ends_on" and not Map.has_key?(change, "ends_on")))
  end

  defp put_if(map, true, k, v), do: Map.put(map, k, v)
  defp put_if(map, _, _k, _v), do: map

  defp place(b), do: get_in(b.location || %{}, ["name"])
  defp address(b), do: get_in(b.location || %{}, ["address"])

  defp worded_line(before, after_, {field, label}) do
    from = Map.get(before, field)
    to = Map.get(after_, field)

    if from == to do
      []
    else
      [%{"key" => to_string(field), "label" => label, "from" => word(field, from), "to" => word(field, to)}]
    end
  end

  # A name is the host's own words, capitals and all.
  defp word(:title, v) when is_binary(v) and v != "", do: v
  defp word(:rsvp_closed, true), do: "Closed"
  defp word(:rsvp_closed, _), do: "Open"
  defp word(:plus_ones_max, nil), do: "Any"
  defp word(:plus_ones_max, 0), do: "None"
  defp word(:plus_ones_max, n), do: "Up to #{n}"
  defp word(:check_in, true), do: "On"
  defp word(:check_in, _), do: "Off"

  # DAYS-AND-SLOTS-PLAN §A: "Sat 4: own door, up to 40 · Sun 5: up to 30" –
  # read by day number, the way the map is stored.
  defp word(:per_day, m) when is_map(m) and map_size(m) > 0 do
    m
    |> Enum.sort_by(fn {d, _} -> String.to_integer(to_string(d)) end)
    |> Enum.map_join(" · ", fn {d, e} ->
      bits =
        [if(e["door"] == true, do: "own door"), if(is_integer(e["capacity"]), do: "up to #{e["capacity"]}")]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(", ")

      "Day #{d}: #{bits}"
    end)
  end

  defp word(:per_day, _), do: "Every day the same"
  defp word(:guest_privacy, "rsvp"), do: "After they RSVP"
  defp word(:guest_privacy, "approval"), do: "After you approve them"
  defp word(:guest_privacy, _), do: "Anyone who opens it"
  defp word(:guest_list, nil), do: "Same as the address"
  defp word(:guest_list, v), do: word(:guest_privacy, v)
  defp word(:photo_drop, false), do: "Off"
  defp word(:photo_drop, _), do: "On"
  defp word(:guest_photos, true), do: "Allowed"
  defp word(:guest_photos, _), do: "Account needed"
  defp word(:photo_approval, true), do: "Yes"
  defp word(:photo_approval, _), do: "No"
  defp word(:memory_public, true), do: "Public"
  defp word(:memory_public, false), do: "Private"
  defp word(:memory_public, _), do: "Follows who it's shown to"
  defp word(:chat_closed, true), do: "Closed"
  defp word(:chat_closed, _), do: "Open"
  defp word(:channel, "in_person"), do: "In person"
  defp word(:channel, "virtual"), do: "Online"
  defp word(:channel, "hybrid"), do: "In person and online"
  defp word(:setting, "indoor"), do: "Indoors"
  defp word(:setting, "outdoor"), do: "Outdoors"
  defp word(:place_vote, true), do: "Everyone votes"
  defp word(:place_vote, _), do: "You choose"
  defp word(:payment, "chip_in"), do: "On"
  defp word(:payment, _), do: "Off"
  defp word(:payment_required, true), do: "Yes"
  defp word(:payment_required, _), do: "No"
  defp word(:share_with, "none"), do: "Only people you invite"
  defp word(:share_with, nil), do: "Only people you invite"
  defp word(_field, nil), do: "Not set"
  defp word(_field, ""), do: "Not set"
  defp word(_field, %DateTime{} = at), do: Calendar.strftime(at, "%a, %b %-d")
  defp word(_field, %Decimal{} = d), do: Decimal.to_string(d, :normal)
  defp word(_field, v) when is_binary(v), do: v |> String.replace("_", " ") |> String.capitalize()
  defp word(_field, v) when is_boolean(v), do: if(v, do: "On", else: "Off")
  defp word(_field, v), do: to_string(v)

  # ── Save ───────────────────────────────────────────────────────────────

  @doc """
  Save: run the staged calls in order through their own handlers, as this
  host, outside the session – so each writes live, with every consequence it
  has from Settings. A call refused now (a day that passed while it waited)
  stops the run: it and everything after it stay in the draft, and the reply
  says why. Returns `%{reply: map, held: [ops] | nil}`; the reply carries the
  lines written, the one announce block for the whole Save, the plan's move
  and the fresh event.
  """
  def publish(build, draft, socket) do
    ops = Draft.settings(draft)

    if ops == [] do
      %{reply: %{}, held: nil}
    else
      before_lines = diff_lines(preview_fact(build, Draft.facts(draft)), preview(build, draft))
      live = Phoenix.Socket.assign(socket, :draft_session, false)
      Draft.drop_settings(build.id)

      {done, held, error} = run(ops, live, build)
      after_build = Sandbox.get_build!(build.id)

      Autogenesis.Funnel.track("settings_published", %{
        user_id: socket.assigns[:user_id],
        build_id: build.id,
        props: %{"calls" => length(done), "held" => length(held)}
      })

      # MEDIA-AUDIT S2: a Save can change the name, the day or the look, all of
      # which the preview and the poster show – draw them again now.
      Autogenesis.ShareArt.warm_later(build.id)

      reply =
        %{
          "settings_lines" => if(held == [], do: before_lines, else: diff_lines(build, after_build)),
          "build" => Writes.gated_detail(after_build, socket),
          "plan" =>
            if(after_build.lifecycle_param != build.lifecycle_param,
              do: Autogenesis.Agenda.plan_shift(build, after_build)
            )
        }
        |> Map.merge(AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, after_build))
        |> then(fn r -> if error, do: Map.put(r, "settings_error", error), else: r end)
        |> Map.reject(fn {_k, v} -> is_nil(v) end)

      %{reply: reply, held: if(held == [], do: nil, else: held)}
    end
  rescue
    e ->
      Logger.warning("StagedSettings.publish failed for build #{build.id}: #{Exception.message(e)}")
      %{reply: %{"settings_error" => %{"message" => "Couldn't save the event's settings – they're still waiting."}}, held: Draft.settings(draft)}
  end

  defp run(ops, socket, build) do
    Enum.reduce_while(Enum.with_index(ops), {[], [], nil}, fn {op, i}, {done, _held, _err} ->
      case replay(op, socket, build) do
        :ok ->
          {:cont, {done ++ [op], [], nil}}

        {:error, message} ->
          {:halt, {done, Enum.drop(ops, i), %{"op" => op["op"], "message" => message}}}
      end
    end)
  end

  # One staged call, through the handler that answers it live.
  defp replay(%{"op" => "rsvp_closed", "params" => %{"closed" => closed}}, socket, _build),
    do: reply_ok(AutogenesisWeb.BuildChannel.Components.set_rsvp_closed(socket, closed))

  defp replay(%{"op" => "set_build_facts", "params" => params}, socket, _build) do
    fresh = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]
    retract = Map.put(params, "confirm_retract", true)

    with {:ok, facts} <- AutogenesisWeb.UserChannel.check_build_facts(fresh, retract, params["device_locale"]),
         {:ok, _} <- AutogenesisWeb.UserChannel.apply_build_facts(fresh, user_id, retract, facts) do
      :ok
    else
      {:error, %{message: m}} -> {:error, m}
      _ -> {:error, "Couldn't save the details – try again."}
    end
  end

  defp replay(%{"op" => op, "params" => params}, socket, _build) when op in @ops do
    params =
      case op do
        # The attrs were whitelisted and stamped when they were staged.
        "set_event_details" -> %{"details" => params["attrs"] || %{}, "door" => params["door"]}
        # Answered votes were asked about when the host tapped.
        "set_group_picks" -> Map.put(params, "confirm_retract", true)
        "apply_fact_change" -> %{"change" => params["change"], "door" => params["door"], "confirm_retract" => true}
        _ -> params
      end

    reply_ok(AutogenesisWeb.BuildChannel.handle_in(op, params, socket))
  end

  defp replay(_op, _socket, _build), do: :ok

  defp reply_ok({:reply, {:ok, _}, _}), do: :ok
  defp reply_ok({:reply, :ok, _}), do: :ok

  defp reply_ok({:reply, {:error, %{message: m}}, _}) when is_binary(m) and m != "votes_cast", do: {:error, m}
  defp reply_ok({:reply, {:error, %{"message" => m}}, _}) when is_binary(m), do: {:error, m}
  defp reply_ok(_), do: {:error, "Couldn't save that – try again."}
end
