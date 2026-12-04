defmodule Autogenesis.AgentReference.Teaching do
  @moduledoc "Versioned short authoring guidance and examples from the shipped event corpus."
  alias Autogenesis.{
    AstWalker,
    CapabilityRegistry,
    InsertTemplates,
    Templates
  }

  @examples_file Path.expand("../../../priv/agent_reference/vocabulary_examples.json", __DIR__)
  @external_resource @examples_file
  @examples @examples_file |> File.read!() |> Jason.decode!()

  @voice_file Path.expand("../../../priv/agent_reference/voice_memories.json", __DIR__)
  @external_resource @voice_file
  @voice_memories @voice_file |> File.read!() |> Jason.decode!()

  @station_file Path.expand("../../../priv/agent_reference/examples/water_station_reading.json", __DIR__)
  @external_resource @station_file
  @water_station @station_file |> File.read!() |> Jason.decode!()

  @constructs %{
    "initial_screen" => "Name of the Plans screen displayed when a guest arrives.",
    "screens" =>
      "Named screens for Plans, Memories and inner activities. Use a navigate action to open an inner screen.",
    "ui" => "Single-root document shape accepted on older pages.",
    "theme" => "Theme tokens and heading/body fonts shared by all screens on the surface.",
    "vibe" => "Named visual foundation selected by the event designer.",
    "state" => "Shared initial values. Use durable records for long-lived guest submissions.",
    "local" => "Per-device defaults for transient inputs and navigation.",
    "schemas" => "Field names and value types for durable collection rows.",
    "collection_views" => "Named data views. Each lowers to a state seed, mount and collection_query action. Multiple views of the same collection refresh after writes and share its privacy rules.",
    "collections" =>
      "CRUD macro. The compiler expands it to ordinary editable screens, actions, queries and schemas.",
    "derived_keys" =>
      "Computed projections, keyed by the name they populate in state. Each declares its from kind.",
    "actions" =>
      "Named commands referenced from controls or other actions, with explicit caller and data scope.",
    "on_mount" =>
      "Read actions performed when a surface starts. A draft can load state without mutating participant data.",
    "scheduled_actions" =>
      "Periodic authorized work. Each entry names a declared action and its time rule.",
    "triggers" => "React to state changes or collection field transitions with typed actions.",
    "scopes" => "Server projections for sensitive collection rows and fields.",
    "agenda" => "Names the schedule source and fields used for calendars and day-of notices.",
    "claims" =>
      "Maps guest commitments, stable owner identity, quantities and times for the desk.",
    "poll" => "Declares how a composed decision can be read or settled by the event.",
    "pulse" => "Names the headline that summarizes progress for the event.",
    "memories" => "Names a lasting source of contributed media for the Memories page.",
    "epochs" => "Selects data that resets between rounds of a recurring event.",
    "audiences" =>
      "An external audience fork is an independent surface. Ask for the matching revision and scope.",
    "goal_target" => "Declares the target threshold for an event that tracks an outcome.",
    "outcome_source" => "Selects the source of the event's recorded outcome.",
    "suggested_reminders" =>
      "Inactive template reminders. Each suggestion has id, schedule and action. Set the optional anchor_nid to the UI block that gives the reminder its purpose. Preview and activate the named reminder as host. Mimi checks its anchor on preview, activation and every scheduled delivery. Removing that block stops the reminder even if its collection rows still exist."
  }
  @additional_examples %{
    "ui" => %{"type" => "Text", "content" => "$context.event.title"},
    "collection_views" => %{"outstanding" => %{"collection" => "dues", "where" => [%{"field" => "status", "op" => "eq", "value" => "due"}], "limit" => 20}},
    "collections" => [
      %{"name" => "ideas", "fields" => [%{"key" => "title", "type" => "text", "label" => "Idea"}]}
    ],
    "scheduled_actions" => [
      %{"id" => "update_today", "action_id" => "refresh_calendar", "at_minute" => 540}
    ],
    "audiences" => %{
      "external" => %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}}
      }
    }
  }

  def constructs, do: @constructs

  def construct_detail(name) do
    examples =
      for doc <- Templates.by_slugs(Templates.routable_slugs()),
          value = doc["ast"][name],
          value not in [nil, %{}, []],
          do: %{source: "template:" <> doc["slug"], fragment: value}

    # A bound excerpt keeps common requests for state/screens from returning a complete event.
    shortest = Enum.min_by(examples, &:erlang.external_size(&1.fragment), fn -> nil end)

    example =
      if shortest do
        case shortest.fragment do
          map when is_map(map) and name in ~w(screens actions schemas state local derived_keys) ->
            {key, val} = Enum.min_by(map, fn {_, v} -> :erlang.external_size(v) end)
            %{shortest | fragment: %{key => val}}

          _ ->
            shortest
        end
      else
        %{source: "v1 worked example", fragment: @additional_examples[name]}
      end

    %{description: @constructs[name], example: example}
  end

  def guides do
    %{
      "custom_interactions" =>
        guide(
          "Expose a custom button to a guest's agent",
          "Declare typed input and a durable result for a visible button on a reachable screen.",
          ~w(agent_interaction button input perform_interaction receipt number station collection row guest),
          [
            "For a direct collection_insert, bind the visible input to $local and pass it through action_payload under that name. Mimi can infer bounded text and number fields, literal select choices and toggles, and can use a single visible row label. Use agent_interaction to supply a description, pick a row_label or narrow inputs (for example to integers). Ambiguous, hidden and device-only input stays in the native UI.",
            "For a created_record result, name the same collection as the direct collection_insert action. Store each input and row selector from $action_payload. Use $generate_id for id and $context.caller_id for created_by.",
            "The guest's agent discovers the visible interaction, selects a visible row, and calls perform_interaction with the typed input. The checked result includes the collection, record_id and receipt. A device result hands control to the guest's browser for an interaction that needs it."
          ]
        )
        |> Map.put(:document, @water_station),
      "event_time" =>
        guide(
          "Set the event date or recurrence",
          "Set event facts for a dated, recurring or undecided occasion.",
          ~w(time date dates scheduling lifecycle lifecycle_param recurring cadence facts),
          [
            "For a single date, set facts.date to an ISO calendar date. For a lifecycle, set facts.lifecycle and supply the matching lifecycle_param when required. Choose one representation per update.",
            "The dated lifecycle takes an ISO calendar date. A recurring lifecycle takes a cadence such as weekly:thu. Use tbd for an undecided date. Read the draft after applying set_facts to see the normalized event facts."
          ]
        )
        |> Map.put(:examples, [
          %{"op" => "set_facts", "facts" => %{"date" => "2027-05-06"}},
          %{
            "op" => "set_facts",
            "facts" => %{"lifecycle" => "recurring", "lifecycle_param" => "weekly:thu"}
          }
        ]),
      "voice_memories" =>
        Map.put(
          guide(
            "Record a voice memory",
            "A complete Plans and Memories document with a working recorder and playback list.",
            ~w(audio voice record recording voice_note voice_recorder speaker microphone playback),
            [
              "The browser or phone asks for microphone access. On a successful upload the recorder action receives url, duration in seconds and the mime type. The action stores the authenticated speaker with the clip. Opening the Memories page loads existing contributions."
            ]
          ),
          :document,
          @voice_memories
        ),
      "orientation" =>
        guide(
          "Design an event",
          "Make the invitation and the guest's next action clear.",
          ~w(start create onboarding doctrine),
          [
            "Lead with the occasion in the host's words. Give guests the time and place that are known and a single obvious next action. Name what the group still needs to decide.",
            "Start from a template, a private draft or a blank page. An ordinary event opens on Plans. Set up Memories for the people returning afterward. Preview through the guest's role and check the first contribution and the empty state.",
            "Read template:<slug> for a starter's controls and initial lists, or template_source:<slug> for its complete document. Search a recipe for a working feature or author your own screens and actions. Read edit:<operation> for one operation's schema. Mimi runs the page after the agent disconnects.",
            "Use the event operation for a date, address, RSVP rule or guest response. A page can bind to these facts. Publish the reviewed revision, then share using the event's actual access policy."
          ]
        ),
      "pages" =>
        guide(
          "Pages, surfaces and blocks",
          "Author Plans, Memories and inner screens over the chosen audience surface.",
          ~w(document screens layout fork audience private external navigation),
          [
            "Set initial_screen to the name of the Plans screen and declare screens.after for Memories. A Page holds children. Inner screens have named navigate actions. Older pages may have a ui root.",
            "Give each page a specific job. Put questions and commitments on Plans. On Memories, make room for what guests actually contributed. Empty media sections can explain who can add the first photo.",
            "Full audience documents can have their own actions, data and screens. Always edit the intended surface and revision. Platform parts expose named presets and display-only slots."
          ]
        ),
      "bindings" =>
        guide(
          "Bindings and scope",
          "Connect a declarative screen to existing data and caller context.",
          ~w(local state expression gates formatter payload row item condition),
          [
            "Use $state for synchronized event values, $local for one viewer's inputs and navigation, and $context.event for platform event facts. Use $item inside a repeated row. A named iterator replaces item where supported.",
            "In a Form, name a field with key and read it in the submit action as $action_payload.<key>. The renderer owns temporary field state. Format display values with a pipe, for example $state.total | currency.",
            "Use derived_keys for computed values, and bind the visible or hidden state of a control to a declared value. Action and derivation kinds have separate vocabularies."
          ]
        ),
      "data" =>
        guide(
          "State, collections and identity",
          "Choose synchronized seeds, durable rows and private data scopes.",
          ~w(schema seed durable collection scope read write local form data migration),
          [
            "Shared structural seeds initialize the event. Use stable IDs for existing seeded rows. Guest submissions that must survive a redesign belong in durable collections. Keep the page's schema separate from participant rows.",
            "Declare fields under schemas.<name>.fields. Use collection_views.<state_key> with collection and optional static where/order_by/order/limit for named data-only views. The compiler adds the mount and load_<state_key> query. Use an explicit collection_query for parameterized queries or joins. For private values use scopes.<collection> and a server-authoritative identity. Device state and hiding a widget cannot protect data.",
            "Use a server-resolved $context.caller_id for the acting person. A repeated per-person, per-item record needs the compound match. Give guest mutations an explicit audience and enforce ownership on writes."
          ]
        ),
      "actions" =>
        guide(
          "Actions and custom interactions",
          "Wire controls and viewer-specific actions to the shared runtime.",
          ~w(interaction submit button guard authorization payload custom),
          [
            "Use get_draft view=definition and edit:set_definition for a single action, derivation, schema, or pointer. Looking up a key returns dependencies and paginated readers with block nids or declaration paths. A control references an action_id in the document's actions map. Its component contract describes the payload. Supply an action and the values it reads together.",
            "Use sequence for multiple operations and a derivation for display. Page actions, platform intents and device-only effects have different outcomes. A guest agent can perform only actions offered to its current actor.",
            "Personal agents can write page content. Mimi runs the published action for the person using it, including approved notifications, image extraction and data refreshes. The original author can disconnect."
          ]
        ),
      "semantics" =>
        guide(
          "Let the event read custom designs",
          "Declare commitments, agenda items, decisions and the headline.",
          ~w(pointer claims agenda poll pulse schedule reminders desk),
          [
            "A claims declaration maps a list to what people take, its stable identifier, and their participant identity. For a separate list of claims use via.source, via.key, via.who and via.who_key. If one claim uses several seats, map via.qty.",
            "The agenda maps the time and title fields for calendar and day-of notices. The poll declaration maps a decision. Pulse selects the headline statistic. Many native parts already declare their own data.",
            "When a custom mechanic stops being drawn, its associated reminder or desk reading can disappear. Removing or replacing a node retires its newly unused handlers and initial defaults after the edit batch. Review impacts before publishing. Live guest records stay in Mimi."
          ]
        ),
      "recipes" =>
        guide(
          "Insert working recipes",
          "Place a ready-made feature and then tailor its appearance or layout.",
          ~w(add block insert id names),
          [
            "Use edit:insert_recipe with a sibling anchor_nid from the draft outline. In the edit receipt, locate the recipe by operation index. Its nid identifies the inserted block and seed_keys names its actual design bindings, including any renamed on collision. Inspect one binding with get_draft view=seed or the block with view=node.",
            "Configure signup_slots at insertion with inputs.choices (id, label, optional at), or schedule with inputs.entries (id, title, at, optional place). For a later seed edit take the key from the insertion receipt. Read recipe:signup_slots and adapt the rows from seed_example.value. Submit a set_seed operation with that key and your rows. Give each choice a distinct stable id and label. Existing participant records stay in Mimi.",
            "Vote on a date or place changes the event's own scheduling setting. Connect these through the event operation. The RSVP, date poll and other platform parts accept only the approved appearances and slots in their component contract."
          ]
        ),
      "appearance" =>
        guide(
          "Appearance and artwork",
          "Use the event theme, typography, motifs and platform-part appearance.",
          ~w(art artwork design cover theme color motif style font typography),
          [
            "Choose the page's theme and type pair first. Use the same accent for actions with the same significance. A Band, the Section role and a single opening title give the page a readable hierarchy.",
            "The theme contains heading_font and body_font. Custom artwork and saved host looks are attached to the event. Preserve identities, host copy and artwork when rearranging a page.",
            "Choose an RSVP preset such as poster and place display blocks in its named slots. Keep the native answer and headcount behavior available to visitors."
          ]
        ),
      "automation" =>
        guide(
          "Rules after publication",
          "Keep schedules, state triggers and delivery decisions on Mimi.",
          ~w(schedule recurring trigger rule watcher automation notify delivery epoch),
          [
            "Use on_mount for initial reads, triggers for changes in state, and scheduled_actions for declared scheduled work. Inspect the action, topic and lifecycle contracts before adding a trigger.",
            "An automation that acts on an event needs a validated rule, authorized actor, audience and timing. The platform handles consent, pacing and delivery. Use reviewed host operations for outward sends.",
            "A recurring event has an occurrence boundary. Decide which records continue across rounds. Mimi applies approved rules on its own and surfaces an edit it could not reconcile on the host desk."
          ]
        )
    }
  end

  defp guide(title, summary, terms, rules),
    do: %{title: title, summary: summary, terms: terms, rules: rules}

  def example(kind, name) do
    id = kind <> ":" <> name

    Map.get(examples(), id) ||
      case @examples[id] do
        nil -> nil
        fragment -> %{source: "v1 worked example", fragment: fragment}
      end
  end

  defp examples do
    key =
      {__MODULE__, __MODULE__.__info__(:md5), Templates.__info__(:md5),
       InsertTemplates.__info__(:md5)}

    case :persistent_term.get(key, nil) do
      nil ->
        rows = gather_examples()
        :persistent_term.put(key, rows)
        rows

      rows ->
        rows
    end
  end

  defp gather_examples do
    actions = MapSet.new(CapabilityRegistry.actions())
    docs = Templates.by_slugs(Templates.routable_slugs())

    corpus =
      Enum.reduce(docs, %{}, fn doc, acc ->
        ast = doc["ast"]
        source = "template:" <> doc["slug"]
        acc = AstWalker.reduce_nodes(ast, acc, &component_example(&1, &2, source))

        acc =
          Enum.reduce(ast["derived_keys"] || %{}, acc, fn {_, d}, a ->
            put(a, "derivation", d["from"], d, source)
          end)

        Enum.reduce(
          Map.values(ast["actions"] || %{}),
          acc,
          &walk_actions(&1, &2, source, actions)
        )
      end)

    Enum.reduce(InsertTemplates.recipe_palette(), corpus, fn recipe, acc ->
      with "instant" <- recipe["tier"],
           {:ok, node, _, _} <- InsertTemplates.materialize_fragment(recipe["id"], %{}) do
        node = AstWalker.map_node(node, &Map.delete(&1, "nid"))
        AstWalker.reduce_node(node, acc, &component_example(&1, &2, "recipe:" <> recipe["id"]))
      else
        _ -> acc
      end
    end)
  end

  defp component_example(%{"type" => name} = node, acc, source),
    do: put(acc, "component", name, node, source)

  defp component_example(_, acc, _), do: acc

  defp walk_actions(%{"type" => name} = action, acc, source, allowed) do
    acc =
      if MapSet.member?(allowed, name), do: put(acc, "action", name, action, source), else: acc

    action |> Map.values() |> Enum.reduce(acc, &walk_actions(&1, &2, source, allowed))
  end

  defp walk_actions(map, acc, source, allowed) when is_map(map),
    do: map |> Map.values() |> Enum.reduce(acc, &walk_actions(&1, &2, source, allowed))

  defp walk_actions(list, acc, source, allowed) when is_list(list),
    do: Enum.reduce(list, acc, &walk_actions(&1, &2, source, allowed))

  defp walk_actions(_, acc, _, _), do: acc

  defp put(acc, kind, name, value, source) when is_binary(name) do
    id = kind <> ":" <> name
    candidate = %{fragment: value, source: source}
    # The source points at the full working example and its dependencies.
    Map.update(acc, id, candidate, fn old ->
      if :erlang.external_size(value) < :erlang.external_size(old.fragment),
        do: candidate,
        else: old
    end)
  end

  defp put(acc, _, _, _, _), do: acc
end
