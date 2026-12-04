defmodule Autogenesis.AgentEvents.Interactions do
  @moduledoc """
  Translate visible controls in the published audience surface into bounded
  participation operations. Handles are rebuilt against the live page and
  actor on submission. Unsupported controls keep their normal browser door.
  """
  alias Autogenesis.{
    AgentEvents,
    Asks,
    Audiences,
    Claims,
    EventPages,
    GuestNames,
    PagePhase,
    Screening
  }

  alias Autogenesis.AgentEvents.{DeclaredControls, NativeControls, Privacy}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.{Access, Writes}
  @empty %{"type" => "object", "properties" => %{}, "additionalProperties" => false}
  @text %{"type" => "string", "maxLength" => 500}

  def list(c, args) do
    {_socket, choices} = discover(c)
    start = args["cursor"] || 0
    limit = args["limit"] || 25

    %{
      "event_id" => c.build.id,
      "revision" => AgentEvents.revision(c),
      "interactions" => choices |> Enum.slice(start, limit) |> Enum.map(& &1.public),
      "next_cursor" => if(start + limit < length(choices), do: start + limit),
      "browser_url" => Autogenesis.Addresses.url_for(c.build)
    }
  end

  def recover(c, args, actor) do
    handle = args["interaction_id"]
    input = args["input"] || %{}
    {socket, choices} = discover(c, nil, true)

    with %{operation: {:declared, spec, fixed}} <-
           Enum.find(choices, &(&1.public["interaction_id"] == handle)),
         id = DeclaredControls.record_id(actor.grant_id, args["idempotency_key"], handle),
         {:ok, result} <-
           DeclaredControls.verify(
             c.build.id,
             socket.assigns.state_surface,
             spec,
             id,
             c.identity,
             Map.merge(input, fixed)
           ) do
      {:ok, result}
    else
      _ -> :unknown
    end
  end

  def perform(c, id, input) do
    {socket, choices} = discover(c)

    with %{public: %{"inputSchema" => schema}} = choice <-
           Enum.find(choices, &(&1.public["interaction_id"] == id)),
         true <-
           Autogenesis.MCP.Input.validate(input, schema) == :ok and
             required_values?(choice.operation, input, c),
         :ok <- Writes.authorize_called_off(c.build, c.identity) do
      run(choice.operation, Phoenix.Socket.assign(socket, :agent_interaction_id, id), input, c)
    else
      nil ->
        AgentEvents.error(
          "interaction_changed",
          "This action is no longer available. Read list_interactions again."
        )

      false ->
        AgentEvents.error(
          "invalid_input",
          "Use the fields and choices declared by this interaction."
        )

      {:error, :called_off} ->
        AgentEvents.error("called_off", "This event was called off.")
    end
  end

  defp required_values?({:declared, spec, _}, input, _ctx) do
    Enum.all?(input, fn {key, value} ->
      if is_binary(value) do
        trimmed = String.trim(value)

        (key not in spec.required_values or trimmed != "") and
          String.length(trimmed) >= Map.get(spec.schema["properties"][key], "minLength", 0)
      else
        true
      end
    end)
  end

  defp required_values?(:rsvp, %{"answers" => answers} = input, ctx) do
    case answers[Asks.party_key()] do
      people when is_list(people) ->
        plus = Map.get_lazy(input, "plus_ones", fn ->
          case Autogenesis.Rsvps.get(ctx.build.id, ctx.identity) do
            nil -> 0
            row -> row.plus_ones || 0
          end
        end)
        length(people) <= plus
      _ -> true
    end
  end

  defp required_values?(_, _, _), do: true

  def socket(c, ast, surface) do
    viewer = Writes.scope_viewer(c.identity, c.build)

    {name, font} =
      Access.caller_display(c.user, if(!c.user, do: c.identity))
      |> Writes.participant_identity(c.build.id, c.identity)

    %Phoenix.Socket{
      assigns: %{
        build_id: c.build.id,
        user_id: c.user,
        guest_id: if(!c.user, do: c.identity),
        viewer_tier: c.tier,
        agent_revision: AgentEvents.revision(c),
        state_surface: surface,
        scope_viewer: viewer,
        scope_config: Writes.scopes_for(c.build, surface),
        external_read_keys: if(c.tier == "external", do: Audiences.referenced_state_keys(ast)),
        guest_names: GuestNames.egress(ast),
        screen_held: Screening.held_needles(c.build.id),
        caller_name: name,
        caller_signature_font: font,
        shared_build: Autogenesis.Visibility.shared?(c.build)
      }
    }
  end

  @doc false
  def visible_nodes(c, collect) do
    {_socket, rows} = discover(c, nil, false, collect)
    rows
  end

  defp discover(c, live_state \\ nil, declared_only \\ false, collect \\ nil) do
    {ast, surface} = AgentEvents.surface(c)
    socket = socket(c, ast, surface)

    state =
      Writes.project_for_socket(
        live_state || Writes.read_app_state(c.build.id, surface) || ast["state"] || %{},
        socket
      )

    page = PagePhase.page_for(c.build)
    initial = EventPages.screen_for(ast, page) || EventPages.screen_for(ast, "before")
    root = get_in(ast, ["screens", initial]) || ast["ui"]

    env = %{
      ctx: c,
      event: Autogenesis.EventContext.for_build(c.build, c.identity),
      ast: ast,
      socket: socket,
      state: state,
      revision: AgentEvents.revision(c),
      role: c.role,
      declared_only: declared_only,
      collect: collect,
      routed: false,
      reachable: true,
      siblings: [],
      list: nil,
      row: nil
    }

    choices = visit(root, [initial || "ui"], env)
    screens = ast["screens"] || %{}

    routes = reachable_screens(navigation_targets(root, env), MapSet.new([initial]), env, [])
    choices = choices ++ Enum.flat_map(routes, &visit(screens[&1], [&1], %{env | routed: true}))

    {socket, if(collect, do: Enum.uniq(choices), else: Enum.uniq_by(choices, & &1.public["interaction_id"]))}
  end

  defp visit(%{} = node, path, env) do
    if visible?(node, env) do
      children = if is_list(node["children"]), do: node["children"], else: []

      own =
        cond do
          env.collect && env.reachable -> env.collect.(node, env)
          env.collect -> []
          Map.has_key?(node, "agent_interaction") or DeclaredControls.eligible?(node, env.ast) -> declared_choices(node, path, env)
          env.declared_only or (env.routed and not env.reachable) -> []
          true -> controls(node, path, env)
        end

      # Only explicit native navigation and ordinary visible layout containers
      # establish reachability. Modals, conditional branches and device state
      # with no server-readable route retain the browser handoff.
      child_env = %{
        env
        | siblings: children ++ env.siblings,
          reachable:
            env.reachable and
              node["type"] in ~w(Page Section Flex Container Card)
      }

      own ++
        Enum.flat_map(Enum.with_index(children), fn {child, i} ->
          visit(child, [i | path], child_env)
        end) ++
        if(env.collect, do: [], else: declared_rows(node, path, env))
    else
      []
    end
  end

  defp visit(_, _, _), do: []

  defp declared_rows(
         %{"type" => "List", "template" => template, "data_source" => "$state." <> source} = list,
         path,
         %{reachable: true, row: nil} = e
       ) do
    if is_map(template) and contains_declaration?(template, e.ast) and DeclaredControls.unfiltered?(list) do
      rows = records(e.state[source])
      counts = Enum.frequencies_by(rows, & &1["id"])

      for row <- rows,
          unique_id?(row["id"], counts),
          choice <-
            visit(template, ["template" | path], %{
              e
              | declared_only: true,
                row: row,
                list: list,
                siblings: DeclaredControls.shared_inputs(e.siblings)
            }),
          do: choice
    else
      []
    end
  end

  defp declared_rows(_, _, _), do: []

  defp unique_id?(id, counts),
    do: (is_integer(id) or (is_binary(id) and byte_size(id) in 1..128)) and counts[id] == 1

  defp contains_declaration?(%{"agent_interaction" => _}, _), do: true

  defp contains_declaration?(%{} = n, ast),
    do: DeclaredControls.eligible?(n, ast) or Enum.any?(List.wrap(n["children"]) ++ List.wrap(n["template"]), &contains_declaration?(&1, ast))

  defp contains_declaration?(_, _), do: false

  defp reachable_screens([], _, _, acc), do: Enum.reverse(acc)

  defp reachable_screens([screen | rest], seen, e, acc) do
    root = get_in(e.ast, ["screens", screen])

    if MapSet.member?(seen, screen) or not is_map(root) do
      reachable_screens(rest, seen, e, acc)
    else
      reachable_screens(navigation_targets(root, e) ++ rest, MapSet.put(seen, screen), e, [
        screen | acc
      ])
    end
  end

  defp navigation_targets(%{"type" => "Button", "action_id" => id} = b, e) do
    with true <- visible?(b, e) and button_ready?(b, e) and b["requires"] in [nil, []],
         %{"type" => "navigate", "screen" => screen} = a <- e.ast["actions"][id],
         true <- is_binary(screen) and a["params"] in [nil, %{}] and permitted?(e, a),
         do: [screen],
         else: (_ -> [])
  end

  defp navigation_targets(%{"type" => type} = n, e)
       when type in ~w(Page Section Flex Container Card) do
    if visible?(n, e),
      do: Enum.flat_map(List.wrap(n["children"]), &navigation_targets(&1, e)),
      else: []
  end

  defp navigation_targets(_, _), do: []

  defp button_ready?(button, e) do
    gate(button["disabled"], e, false) == false and
      gate(button["disabled_when"], e, false) == false and
      gate(button["enabled"], e, true) == true and
      gate(button["enabled_when"], e, true) == true and is_nil(button["disabled_when_empty"]) and
      is_nil(button["opens_modal"]) and is_nil(button["closes_modal"]) and
      is_nil(button["confirm"]) and button["own_only"] in [nil, false]
  end

  defp declared_choices(node, path, %{reachable: true} = e) do
    act = e.ast["actions"][node["action_id"]]

    if is_map(act) and permitted?(e, act) and grant_allows_button?(e, act) and button_ready?(node, e) do
      fields = Enum.filter(e.siblings, &(is_map(&1) and visible?(&1, e) and button_ready?(&1, e)))

      case DeclaredControls.describe(node, e.ast, e.list, fields) do
        {:ok, spec} ->

          row = e.row
          label = label(node["label"], e, "Submit")

          with true <- DeclaredControls.fields_match?(spec, fields),
               {:ok, suffix, fixed} <- declared_target(spec.row, row, e.socket) do
            choice =
              choice(e, path, "declared", label <> suffix, spec.schema, {:declared, spec, fixed})

            [put_in(choice, [:public, "description"], spec.description)]
          else
            _ -> []
          end

        _ ->
          [handoff(e, path, label(node["label"], e, "Open control in Mimi"))]
      end
    else
      []
    end
  end

  defp declared_choices(_, _, _), do: []

  defp declared_target(nil, nil, _), do: {:ok, "", %{}}

  defp declared_target(%{source: src, label: key, key: target}, row, socket) when is_map(row) do
    with true <- Privacy.display_field?(src, key, socket.assigns[:scope_config]),
         display when is_binary(display) <- Privacy.safe_text(row[key], key),
         do: {:ok, " · " <> String.slice(display, 0, 100), %{target => row["id"]}}
  end

  defp declared_target(_, _, _), do: :hidden

  defp visible?(node, e) do
    roles = node["visible_roles"]

    role_ok =
      roles in [nil, []] or
        (is_list(roles) and
           (e.role in ["owner", "cohost"] or
              Enum.any?(
                roles,
                &(&1 in Access.tier_roles(e.ctx.tier, e.ctx.identity, e.ctx.build))
              )))

    # The renderer uses null coalescing for show and a literal boolean for its
    # host edit toggle. Unhiding a block can leave an empty string in old pages.
    show = if is_nil(node["show"]), do: node["visible_when"], else: node["show"]

    role_ok and node["hidden"] != true and gate(show, e, true) == true and
      gate(node["hidden_when"], e, false) == false
  end

  # Unknown gate expressions may need local or row state only Flutter holds.
  # The browser can still evaluate and use them.
  defp gate(nil, _, default), do: default
  defp gate(v, _, _) when is_boolean(v), do: v
  defp gate("$context.is_host", e, _), do: e.role in ["owner", "cohost"]
  defp gate("$context.is_owner", e, _), do: e.role == "owner"

  defp gate(expr, %{selected: locals} = e, _) when is_binary(expr) do
    if String.starts_with?(expr, ["$state.", "$context."]) do
      Autogenesis.ActionExecutor.condition_true?(expr, e.state, %{
        "ast" => e.ast,
        "local_state" => locals,
        "caller_id" => e.ctx.identity,
        "event" => e.event
      })
    else
      :unknown
    end
  end

  # The native venue and date votes hide their controls once the event
  # fact is set. Resolve the same viewer's projected facts as Flutter.
  defp gate("$context.event." <> key, e, _) do
    case Map.fetch(e.event, key) do
      {:ok, text} when is_binary(text) -> String.downcase(text) not in ["", "false", "0"]
      {:ok, value} -> value not in [nil, false, 0, 0.0, [], %{}]
      :error -> :unknown
    end
  end

  defp gate("$state." <> key, e, _) do
    if field?(key), do: Map.get(e.state, key) not in [nil, false, "", 0, []], else: :unknown
  end

  defp gate(_, _, _), do: :unknown

  defp controls(%{"type" => "Rsvp"} = node, path, e) do
    allowed = Asks.questions(e.ast) |> Asks.for_guest()

    answer_props =
      for q <- allowed,
          is_binary(q["key"]),
          not Privacy.sensitive_key?(q["key"]),
          schema = answer_type(q),
          not is_nil(schema),
          into: %{},
          do: {q["key"], schema}

    cap = Autogenesis.Rsvps.plus_cap(e.ctx.build, Autogenesis.Guests.team_size(e.ast))
    per_guest = Map.take(answer_props, for(q <- allowed, q["each"], do: q["key"]))
    answer_props =
      if cap > 0 and per_guest != %{} do
        Map.put(answer_props, Asks.party_key(), %{
          "type" => "array", "maxItems" => cap, "items" => object(per_guest, []),
          "description" => "One answer object per plus-one, in party order. Your own answers go directly in answers."
        })
      else
        answer_props
      end

    fields = %{
      "status" => %{"enum" => ~w(going maybe no clear)},
      "plus_ones" => %{"type" => "integer", "minimum" => 0, "maximum" => cap},
      "note" => @text,
      "answers" => object(answer_props, [])
    }

    waitlist =
      if node["when_full"] != "closed" and is_integer(e.ctx.build.capacity) and
           Autogenesis.Rsvps.full?(e.ctx.build, Autogenesis.Rsvps.counts(e.ctx.build.id), 1) do
        coll = Autogenesis.Rsvps.waitlist_collection(e.ast)

        if is_binary(coll),
          do: [
            choice(
              e,
              path,
              "waitlist",
              "Join the waitlist",
              object(%{"note" => @text}, []),
              {:waitlist, coll}
            )
          ],
          else: []
      else
        []
      end

    [choice(e, path, "rsvp", "Your RSVP", object(fields, ["status"]), :rsvp) | waitlist]
  end

  defp controls(%{"type" => "DatePoll"} = n, path, e) do
    dates =
      (bound(n["options"], e.state) || [])
      |> List.wrap()
      |> Enum.filter(&Writes.valid_date_poll_option?/1)

    if dates == [] or e.ctx.build.lifecycle in ["dated", "multiple-day"],
      do: [],
      else: [
        choice(
          e,
          path,
          "date_vote",
          "Vote for a date",
          object(%{"date" => %{"enum" => dates}, "on" => %{"type" => "boolean"}}, ["date"]),
          {:date, n["collection"] || "date_votes"}
        )
      ]
  end

  defp controls(%{"type" => type} = n, path, e) when type in ["QABox", "Guestbook"] do
    {kind, label, event, field, collection} =
      if type == "QABox",
        do: {"ask", "Ask a question", "qa_submit", "question", n["collection"] || "questions"},
        else:
          {"guestbook", "Sign the guestbook", "guestbook_sign", "text",
           n["collection"] || "guestbook"}

    [
      choice(
        e,
        path,
        kind,
        label,
        object(%{field => @text}, [field]),
        {:native, event, collection}
      )
    ]
  end

  defp controls(
         %{"type" => "SlotBoard", "data_source" => "$state." <> source, "who_key" => who} = n,
         path,
         e
       ) do
    book = n["book_action"]
    snd = n["release_action"]
    avail = n["available_key"] || "available"
    label = n["label_key"] || "label"

    # Flutter defaults the host's visual board to management. The shared
    # default board still declares the same open self-booking actions for
    # every participant, including a host taking their own shift.
    if n["mode"] == "manage",
      do:
        if(e.role in ["owner", "cohost"],
          do: [handoff(e, path, "Manage shifts in Mimi")],
          else: []
        ),
      else:
        records(e.state[source])
        |> Enum.flat_map(fn row ->
          mine = to_string(row[who] || "") == to_string(e.ctx.identity)
          mode = if mine, do: :release, else: :claim
          action = if mine, do: snd, else: book

          if (mine or row[avail] in [true, "true"]) and plain_claim?(action, source, who, mode, e) and
               row["id"] do
            selected_row(e, path, mode, source, who, row, label, action, %{"id" => row["id"]})
          else
            []
          end
        end)
  end

  defp controls(%{"type" => "List", "data_source" => "$state." <> view} = n, path, e) do
    # The bring-list recipe adds one derived column (is_mine). Only the exact
    # row-preserving form may be read through to its identity-bearing source.
    source =
      case get_in(e.ast, ["derived_keys", view]) do
        %{"from" => "row_compute", "source" => raw} when is_binary(raw) ->
          String.replace_prefix(raw, "$state.", "")

        nil ->
          view

        _ ->
          nil
      end

    detail_choices =
      for d <-
            Autogenesis.AgentEvents.DetailControls.describe(
              n,
              view,
              e,
              &visible?/2,
              &permitted?(e, &1)
            ) do
        property =
          if is_number(d.min),
            do: %{"type" => "number", "minimum" => d.min},
            else: %{"type" => "number"}

        choice(e, path, "row_form", d.label, object(%{d.field => property}, [d.field]), d.op)
      end

    host_choices =
      if e.reachable do
        for {label, action, payload, confirm} <- NativeControls.rows(n, e, &permitted?(e, &1)),
            do: native_choice(e, path, label, action, payload, confirm)
      else
        []
      end

    votes =
      for {kind, label, schema, operation} <-
            Autogenesis.AgentEvents.Votes.list_choices(
              n,
              e,
              &(visible?(&1, e) and button_ready?(&1, e)),
              &permitted?(e, &1)
            ),
          do: choice(e, path, kind, label, schema, operation)

    votes ++ host_choices ++ detail_choices ++ claim_choices(n, source, view, path, e)
  end

  defp controls(%{"type" => kind, "submit" => action, "fields" => fields} = n, path, e)
       when kind in ["Form", "FormCard", "CollectionForm"] and is_list(fields) do
    with %{"type" => "collection_insert", "collection" => coll, "value_source" => values} = act
         when is_binary(coll) and is_map(values) <- get_in(e.ast, ["actions", action]),
         true <- permitted?(e, act) and trustworthy_stamps?(values, e.ast),
         {:ok, schema} <- form_schema(fields) do
      [
        choice(
          e,
          path,
          "form",
          label(n["submit_label"], e, "Submit form"),
          schema,
          {:form, action, coll}
        )
      ]
    else
      _ -> [handoff(e, path, "Complete form in Mimi")]
    end
  end

  defp controls(%{"type" => type} = node, path, %{reachable: true} = env)
       when type in ["PlaceVote", "Poll"] do
    for {kind, label, schema, operation} <- Autogenesis.AgentEvents.Votes.choices(node, env, &permitted?(env, &1)),
        do: choice(env, path, kind, label, schema, operation)
  end

  defp controls(%{"type" => t}, path, e)
       when t in ["PayButton", "FileInput", "SignaturePad", "BarcodeScanner", "PlaceVote", "Poll"],
       do: [handoff(e, path, "Open " <> t <> " in Mimi")]

  defp controls(%{"type" => "Button", "action_id" => id} = node, path, %{reachable: true} = e)
       when is_binary(id) do
    action = e.ast["actions"][id]
    label = label(node["label"], e, "Use control")

    if is_map(action) and permitted?(e, action) and button_ready?(Map.delete(node, "confirm"), e) do
      allowed? = fn step -> grant_allows_button?(e, step) and permitted?(e, step) end

      case grant_allows_button?(e, action) && NativeControls.button(node, action, allowed?) do
        {:ok, action_id, payload, confirm} ->
          [native_choice(e, path, label, action_id, payload, confirm)]

        _ ->
          [handoff(e, path, label)]
      end
    else
      []
    end
  end

  defp controls(%{"action_id" => action} = n, path, e) when is_binary(action) do
    case get_in(e.ast, ["actions", action]) do
      %{} = act ->
        if permitted?(e, act),
          do: [handoff(e, path, label(n["label"], e, "Open control in Mimi"))],
          else: []

      _ ->
        []
    end
  end

  defp controls(_, _, _), do: []

  defp claim_choices(n, source, view, path, e) do
    with %{holder_key: who, item: label} when is_binary(who) <- Claims.spec_for(e.ast, source),
         true <- is_nil(n["where"]) and is_nil(n["filter"]) do
      buttons = row_buttons(n["template"])
      # Scope the view and the base independently. A narrowed view can never
      # make a sealed or otherwise unreadable source visible.
      view_rows = e.state[view] || if(view == source, do: e.state[source])
      ids = MapSet.new(records(view_rows), & &1["id"])

      records(e.state[source])
      |> Enum.filter(&MapSet.member?(ids, &1["id"]))
      |> Enum.flat_map(fn row ->
        mine = to_string(row[who] || "") == to_string(e.ctx.identity)
        mode = if mine, do: :release, else: :claim

        if mine or row[who] in [nil, ""] do
          Enum.flat_map(buttons, fn b ->
            if b["action_payload"] == "$item.id" and
                 plain_claim?(b["action_id"], source, who, mode, e) and row["id"] do
              selected_row(e, path, mode, source, who, row, label, b["action_id"], row["id"])
            else
              []
            end
          end)
        else
          []
        end
      end)
    else
      _ -> []
    end
  end

  defp handoff(e, path, label), do: choice(e, path, "device", label, @empty, :device)

  defp app_control(c) do
    result = %{"outcome" => "open_in_mimi", "url" => Autogenesis.Addresses.url_for(c.build)}

    if "account:act" in c.scopes do
      Map.put(result, "next_tool", %{"name" => "open_mimi_app", "arguments" => %{"event_id" => c.build.id}})
    else
      result
    end
  end

  defp selected_row(e, path, mode, source, who, row, label, action, payload) do
    verb = if mode == :claim, do: "Claim", else: "Release"

    with true <- Privacy.display_field?(source, label, e.socket.assigns[:scope_config]),
         display when is_binary(display) <- Privacy.safe_text(row[label] || "item", label) do
      [
        choice(
          e,
          path,
          Atom.to_string(mode),
          verb <> " " <> String.slice(display, 0, 100),
          @empty,
          {:row, action, payload, source, who, row["id"], mode}
        )
      ]
    else
      _ -> []
    end
  end

  defp row_buttons(%{"action_id" => _} = n), do: [n]

  defp row_buttons(%{} = n) do
    if Enum.any?(~w(hidden visible_when show hidden_when visible_roles), &Map.has_key?(n, &1)),
      do: [],
      else: Enum.flat_map((n["children"] || []) ++ (n["actions"] || []), &row_buttons/1)
  end

  defp row_buttons(_), do: []

  defp plain_claim?(action, source, who, mode, e) do
    with %{"type" => "array_update", "target" => ^source, "update_payload" => values} = act
         when is_map(values) <- get_in(e.ast, ["actions", action]),
         true <- permitted?(e, act) do
      case mode do
        :claim ->
          values[who] == "$context.caller_id" and is_map(act["match"]) and
            map_size(act["match"]) > 1

        :release ->
          values[who] == "" and act["own_only"] == true and act["own_field"] == who
      end
    else
      _ -> false
    end
  end

  defp grant_allows_button?(e, act),
    do: (act["host_only"] != true and act["owner_only"] != true) or "events:write" in e.ctx.scopes

  defp permitted?(e, act),
    do:
      Writes.authorize_tier(e.socket, act, e.ctx.build) == :ok and
        Writes.authorize_action(act, e.ctx.identity, e.ctx.build, e.ctx.tier) == :ok

  defp native_choice(e, path, label, action, payload, confirm) do
    schema =
      if confirm, do: object(%{"confirm" => %{"enum" => [true]}}, ["confirm"]), else: @empty

    choice = choice(e, path, "button", label, schema, {:native_button, action, payload})
    if confirm, do: put_in(choice, [:public, "confirmation"], confirm), else: choice
  end

  defp run({:native_button, action, payload}, socket, _, context) do
    handle = socket.assigns.agent_interaction_id

    guard = fn state ->
      with {:ok, fresh} <- context.reauthorize.(),
           true <-
             is_nil(fresh.build.cancelled_at) and
               AgentEvents.revision(fresh) == socket.assigns.agent_revision do
        {_, current} = discover(fresh, state)
        Enum.any?(current, &(&1.public["interaction_id"] == handle))
      else
        _ -> false
      end
    end

    with {:ok, _} <-
           dispatch(Phoenix.Socket.assign(socket, :agent_control_guard, guard), action, payload),
         do: {:ok, %{"outcome" => "accepted"}}
  end

  defp run({:declared, spec, fixed}, socket, input, c) do
    payload = Map.merge(input, fixed)
    handle = socket.assigns.agent_interaction_id
    {grant_id, key} = c.record_request
    id = DeclaredControls.record_id(grant_id, key, handle)

    guard = fn state ->
      with {:ok, fresh} <- c.reauthorize.(),
           true <-
             is_nil(fresh.build.cancelled_at) and
               AgentEvents.revision(fresh) == socket.assigns.agent_revision do
        {_, current} = discover(fresh, state, true)
        Enum.any?(current, &(&1.public["interaction_id"] == handle))
      else
        _ -> false
      end
    end

    socket =
      socket
      |> Phoenix.Socket.assign(:agent_record_request, {spec.collection, id})
      |> Phoenix.Socket.assign(:agent_control_guard, guard)

    with {:ok, _} <- dispatch(socket, spec.action, payload, input) do
      case DeclaredControls.verify(
             c.build.id,
             socket.assigns.state_surface,
             spec,
             id,
             c.identity,
             payload
           ) do
        {:ok, result} ->
          {:ok, result}

        :unconfirmed ->
          {:ok,
           Map.merge(app_control(c), %{
             "submission_status" => "unconfirmed",
             "message" => "Check the event page before making another submission."
           })}
      end
    end
  end

  defp run({:place_vote, event, collection, fixed}, socket, input, _context),
    do: Autogenesis.AgentEvents.Votes.run(event, collection, fixed, socket, input)

  defp run(:device, _, _, c), do: {:ok, app_control(c)}

  defp run(:rsvp, socket, input, c) do
    case BuildChannel.handle_in("rsvp_set", input, socket) do
      {:reply, {:ok, _}, _} ->
        {:ok, %{"outcome" => "saved", "my_rsvp" => AgentEvents.personal_rsvp(c)}}

      response ->
        refused(response)
    end
  end

  defp run({:waitlist, coll}, socket, input, c) do
    with {:reply, {:ok, _}, _} <-
           BuildChannel.handle_in("waitlist_join", Map.put(input, "collection", coll), socket),
         rows <- Autogenesis.Rsvps.waitlist_rows(c.build.id, coll),
         index when is_integer(index) <-
           Enum.find_index(
             rows,
             &(to_string(&1["customer_token"] || "") == to_string(c.identity))
           ) do
      {:ok, %{"outcome" => "waitlisted", "position" => index + 1}}
    else
      nil ->
        AgentEvents.error("not_waitlisted", "Your place in the waitlist could not be confirmed.")

      response ->
        refused(response)
    end
  end

  defp run({:native, event, collection}, socket, input, _) do
    case BuildChannel.handle_in(event, Map.put(input, "collection", collection), socket) do
      {:reply, {:ok, _}, _} -> {:ok, %{"outcome" => "submitted"}}
      response -> refused(response)
    end
  end

  defp run({:date, coll}, socket, input, c) do
    case BuildChannel.handle_in("date_poll_vote", Map.put(input, "collection", coll), socket) do
      {:reply, {:ok, _}, _} ->
        wanted = "#{c.identity}:#{input["date"]}"

        on =
          Enum.any?(
            Autogenesis.Collections.list(c.build.id, coll, socket.assigns.state_surface),
            &(&1["voter_key"] == wanted)
          )

        {:ok, %{"date" => input["date"], "voted" => on}}

      response ->
        refused(response)
    end
  end

  defp run({:detail, action, source, id, local_id, field, who, value}, socket, input, c) do
    locals = %{local_id => id, field => input[field]}

    with {:ok, result} <- dispatch(socket, action, nil, locals),
         row when is_map(row) <- Enum.find(records(result.state[source]), &(&1["id"] == id)),
         true <- to_string(row[who] || "") == to_string(c.identity) and row[value] == input[field] do
      {:ok, %{"outcome" => "applied", "value" => input[field]}}
    else
      {:error, _, _} = err ->
        err

      _ ->
        AgentEvents.error(
          "interaction_refused",
          "This update did not take effect. Read the event again."
        )
    end
  end

  defp run({:row, action, payload, source, who, id, mode}, socket, _, c) do
    with {:ok, result} <- dispatch(socket, action, payload),
         %{} = row <- Enum.find(records(result.state[source]), &(&1["id"] == id)),
         true <-
           if(mode == :claim,
             do: to_string(row[who] || "") == to_string(c.identity),
             else: row[who] in [nil, ""]
           ) do
      {:ok, %{"outcome" => if(mode == :claim, do: "claimed", else: "released")}}
    else
      {:error, _, _} = err ->
        err

      _ ->
        AgentEvents.error(
          "claim_unavailable",
          "The requested change did not take effect. Refresh the available items."
        )
    end
  end

  defp run({:form, action, coll}, socket, input, c) do
    owned = fn ->
      Autogenesis.Collections.list(c.build.id, coll, socket.assigns.state_surface)
      |> Enum.filter(
        &(to_string(&1["created_by"] || &1["user_id"] || "") == to_string(c.identity))
      )
      |> MapSet.new(& &1["id"])
    end

    before = owned.()

    with {:ok, _} <- dispatch(socket, action, input) do
      if MapSet.size(MapSet.difference(owned.(), before)) > 0,
        do: {:ok, %{"outcome" => "submitted"}},
        else:
          AgentEvents.error(
            "submission_unconfirmed",
            "Mimi could not confirm a new submission. Open the event to check it."
          )
    end
  end

  defp dispatch(socket, action, payload, locals \\ %{}) do
    case BuildChannel.handle_in(
           "dispatch_action",
           %{"action_id" => action, "payload" => payload, "local_state" => locals},
           socket
         ) do
      {:reply, {:ok, %{effects: effects} = result}, _} ->
        if Enum.any?(effects, &(&1[:type] == "toast" and &1[:variant] in ["error", "warning"])),
          do:
            AgentEvents.error(
              "interaction_refused",
              "Mimi refused this action. Refresh the event."
            ),
          else: {:ok, result}

      response ->
        refused(response)
    end
  end

  defp refused({:reply, {:error, %{message: "Action failed:" <> _}}, _}),
    do:
      AgentEvents.error(
        "action_failed",
        "Mimi could not verify that this action completed. Check the event before retrying."
      )

  defp refused({:reply, {:error, detail}, _}) when is_map(detail) do
    AgentEvents.error(
      to_string(detail[:code] || detail["code"] || "interaction_refused"),
      detail[:message] || detail["message"] || "Mimi refused this action."
    )
  end

  defp refused(_), do: AgentEvents.error("interaction_refused", "Mimi refused this action.")

  defp choice(e, path, kind, label, schema, op) do
    id =
      :crypto.hash(
        :sha256,
        :erlang.term_to_binary(
          {e.ctx.build.id, e.ctx.identity, e.ctx.tier, e.revision, path, op},
          [:deterministic]
        )
      )
      |> Base.url_encode64(padding: false)

    %{
      public: %{"interaction_id" => id, "kind" => kind, "label" => label, "inputSchema" => schema},
      operation: op
    }
  end

  defp answer_type(%{"kind" => "number", "max" => max}), do: %{"type" => "integer", "minimum" => 0, "maximum" => max}
  defp answer_type(%{"kind" => "yes_no"}), do: %{"type" => "boolean"}

  defp answer_type(%{"kind" => "choice", "options" => choices}) when is_list(choices),
    do: safe_choices(choices)

  defp answer_type(_), do: %{"type" => "string", "maxLength" => Asks.text_max()}

  # A field's friendly name says nothing about the destination the action assigns
  # it to. For identity-bearing sinks, require a stamp supplied by the runtime.
  defp trustworthy_stamps?(values, ast) do
    declared =
      Claims.specs(ast)
      |> Enum.flat_map(fn s -> [s[:holder_key], get_in(s, [:via, :who_key])] end)

    ids =
      ~w(caller_id user_id customer_token member_key created_by owner_id bidder_id actor_id participant_id) ++
        declared

    Enum.all?(values, fn {dest, src} ->
      if dest in ids or String.ends_with?(dest, ["_user_id", "_member_key", "_holder_key"]),
        do: src == "$context.caller_id",
        else: true
    end)
  end

  defp form_schema(fields) do
    Enum.reduce_while(fields, {:ok, %{}, []}, fn f, {:ok, props, req} ->
      key = f["key"]
      type = form_type(f)

      if is_binary(key) and field?(key) and f["hidden"] != true and type != nil and
           key not in ~w(id caller caller_id user_id owner_id created_by guest_id member_key granted_by role roles status_approval) do
        {:cont,
         {:ok, Map.put(props, key, type), if(f["required"] == true, do: [key | req], else: req)}}
      else
        {:halt, :unsupported}
      end
    end)
    |> case do
      {:ok, props, req} when map_size(props) > 0 -> {:ok, object(props, req)}
      _ -> :unsupported
    end
  end

  defp form_type(%{"options" => options, "type" => kind})
       when is_list(options) and kind in ["select", "radio"] do
    safe_choices(options)
  end

  defp form_type(%{"type" => type})
       when type in ["text", "textarea", "date", "time", "datetime", "email"], do: @text

  defp form_type(%{"type" => "number"}), do: %{"type" => "number"}

  defp form_type(%{"type" => type}) when type in ["boolean", "toggle", "checkbox"],
    do: %{"type" => "boolean"}

  defp form_type(_), do: nil

  defp object(properties, required),
    do: %{
      "type" => "object",
      "properties" => properties,
      "required" => required,
      "additionalProperties" => false
    }

  defp safe_choices(options) do
    if Enum.all?(options, &is_binary/1) and Enum.all?(options, &Privacy.safe_text/1),
      do: %{"enum" => options}
  end

  defp field?(key), do: is_binary(key) and Regex.match?(~r/^[A-Za-z][A-Za-z0-9_]*$/, key)
  defp records(value) when is_list(value), do: Enum.filter(value, &is_map/1)
  defp records(_), do: []
  defp bound("$state." <> key, st), do: st[key]
  defp bound(v, _), do: v

  defp label(v, e, default) do
    case bound(v, e.state) do
      s when is_binary(s) ->
        field =
          if is_binary(v) and String.starts_with?(v, "$state."),
            do: String.replace_prefix(v, "$state.", "")

        if Privacy.safe_text(s, field), do: String.slice(s, 0, 150), else: default

      _ ->
        default
    end
  end
end
