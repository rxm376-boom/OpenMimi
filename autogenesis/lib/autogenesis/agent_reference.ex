defmodule Autogenesis.AgentReference do
  @moduledoc """
  Installation-local reference for the version 1 event document language.
  Search results contain summaries. Only an explicit read materializes a
  contract, worked example or template. All content is platform-authored.
  """
  alias Autogenesis.{
    ActionShapeValidator,
    AstWalker,
    CapabilityRegistry,
    ComponentReference,
    InsertTemplates,
    Templates,
    TopicReference,
    TopicValidator
  }

  alias Autogenesis.AgentDrafts.Compiler
  alias Autogenesis.AgentReference.Teaching

  @base "mimi://reference/v1/"
  @kinds ~w(guide tool edit construct component action derivation topic formatter intent recipe template template_source)
  @device_components ~w(VoiceRecorder FileInput SignaturePad MapPicker BarcodeScanner)
  @stop_words ~w(a an the to of for from me my how do can add let on with people it)
  @aliases %{
    "signup_slots" =>
      "shift volunteer ride carpool pick take book reserve booking time commitment",
    "SlotBoard" => "shift ride carpool appointment reservation pick a time volunteer",
    "bring_list" => "claim potluck dishes bring item pickup responsibility commitments",
    "Rsvp" => "attend going headcount invitation answer waiting list",
    "AvailabilityGrid" => "availability when works weeknight repeating slot schedule",
    "date_poll" => "decide date group availability choose day",
    "seating" => "choose seat table guest capacity seating assignment",
    "PhotoDrop" => "upload share pictures gallery camera",
    "VoiceRecorder" => "record voice audio clip microphone",
    "RangeSlider" => "minimum maximum interval two thumbs range",
    "Carousel" => "swipe horizontal gallery pictures",
    "OpenSign" => "close open window orders available"
  }

  def tools do
    [
      %{
        "name" => "search_reference",
        "description" =>
          "Find versioned Mimi capabilities, templates, recipes, and DSL examples by intent or symbol.",
        "inputSchema" => %{
          "type" => "object",
          "additionalProperties" => false,
          "properties" => %{
            "query" => %{"type" => "string", "maxLength" => 240},
            "kind" => %{"type" => "string", "enum" => @kinds},
            "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 50},
            "offset" => %{"type" => "integer", "minimum" => 0}
          }
        }
      },
      %{
        "name" => "get_reference",
        "description" => "Read a single reference by ID or URI. Start with guide:orientation.",
        "inputSchema" => %{
          "type" => "object",
          "additionalProperties" => false,
          "properties" => %{"id" => %{"type" => "string", "maxLength" => 240}},
          "required" => ["id"]
        }
      }
    ]
  end

  def call("search_reference", args, _actor) when is_map(args) do
    q = Map.get(args, "query", "")
    kind = args["kind"]
    offset = Map.get(args, "offset", 0)
    limit = Map.get(args, "limit", 10)

    if is_binary(q) and byte_size(q) <= 960 and (is_nil(kind) or kind in @kinds) and
         is_integer(limit) and limit in 1..50 and is_integer(offset) and offset >= 0 do
      query = normalize(q)
      words = query |> String.split() |> Enum.reject(&(&1 in @stop_words))

      ranked =
        index()
        |> Enum.filter(fn item ->
          if kind, do: item.kind == kind, else: item.kind != "template_source"
        end)
        |> Enum.flat_map(fn item ->
          rating = score(item, query, words)
          if query == "" or rating > 0, do: [{rating, item}], else: []
        end)
        |> Enum.sort_by(fn {rating, item} -> {-rating, item.id} end)

      selected =
        ranked |> Enum.slice(offset, limit) |> Enum.map(fn {_, item} -> summary(item) end)

      next = offset + length(selected)

      {:ok,
       %{
         version: 1,
         results: selected,
         total: length(ranked),
         next_offset: if(next < length(ranked), do: next)
       }}
    else
      {:error, "invalid_arguments",
       "Use a known kind, a short query, a positive limit up to 50, and a nonnegative offset."}
    end
  end

  def call("get_reference", %{"id" => id}, _actor) when is_binary(id) and byte_size(id) <= 960 do
    id =
      if String.starts_with?(id, @base),
        do: id |> String.replace_prefix(@base, "") |> String.replace("/", ":", global: false),
        else: id

    item = Enum.find(index(), &(String.downcase(&1.id) == String.downcase(id)))

    if item do
      {:ok, resource(item)}
    else
      {:error, "reference_not_found", "Search the reference for the capability or recipe name."}
    end
  end

  def call(_, _, _),
    do: {:error, "invalid_arguments", "A reference ID or search arguments are required."}

  defp index do
    # Tools reflect the running installation. Their descriptors are small to
    # search by name and fetched in full only on an explicit lookup.
    dynamic =
      for tool <- Autogenesis.MCP.Server.tool_catalog(),
          do: item("tool", tool["name"], tool["name"], tool["description"], [])

    edits =
      for operation <- edit_operations() do
        name = get_in(operation, ["properties", "op", "const"])
        item("edit", name, name, "One operation inside edit_draft.", [])
      end

    dynamic ++ edits ++ static_index()
  end

  defp edit_operations do
    tool = Enum.find(Autogenesis.AgentDrafts.tools(), &(&1["name"] == "edit_draft"))
    get_in(tool, ["inputSchema", "properties", "operations", "items", "oneOf"])
  end

  defp static_index do
    key =
      {__MODULE__, :index, __MODULE__.__info__(:md5), Templates.__info__(:md5),
       ComponentReference.__info__(:md5), InsertTemplates.__info__(:md5), Teaching.__info__(:md5)}

    case :persistent_term.get(key, nil) do
      nil ->
        rows = build_index()
        :persistent_term.put(key, rows)
        rows

      rows ->
        rows
    end
  end

  defp build_index do
    constructs =
      for {name, desc} <- Teaching.constructs(), do: item("construct", name, name, desc, [])

    templates =
      for template <- Templates.list_summaries(), kind <- ~w(template template_source) do
        item(kind, template["slug"], template["title"], template["description"], template["tags"])
      end

    recipes =
      for entry <- InsertTemplates.recipe_palette(),
          {id, title} <- [
            {entry["id"], entry["label"]}
            | Enum.map(entry["designs"] || [], &{&1["id"], &1["label"]})
          ],
          do:
            item("recipe", id, title, "Insert or customize " <> entry["label"], [entry["group"]])

    components =
      for {name, group, _, _} <- ComponentReference.components(),
          do: item("component", name, name, "Page component for " <> to_string(group), [])

    actions =
      for name <- CapabilityRegistry.actions(),
          do: item("action", name, name, "Action in the event document", [])

    derives =
      for name <- CapabilityRegistry.derivations(),
          do: item("derivation", name, name, "Computed projection of event data", [])

    topics =
      for name <- TopicValidator.allowed_topics(),
          do:
            item("topic", name, name, TopicReference.description(name) || "Legacy data topic", [])

    formats =
      for name <- ComponentReference.formatter_names(),
          do: item("formatter", name, name, "Display binding formatter", [])

    intents =
      for name <- CapabilityRegistry.authorable_intents(),
          do: item("intent", name, name, "Reserved control handled by Mimi", [])

    guides =
      for {name, guide} <- Teaching.guides(),
          do: item("guide", name, guide.title, guide.summary, guide.terms)

    (guides ++
       constructs ++
       recipes ++ components ++ actions ++ derives ++ formats ++ intents ++ topics ++ templates)
    |> Enum.uniq_by(& &1.id)
  end

  @doc "Static v1 reference for offline clients and source distributions."
  def export do
    %{version: 1, resources: index() |> Enum.sort_by(& &1.id) |> Enum.map(&resource/1)}
  end

  defp resource(item), do: summary(item) |> Map.merge(detail(item)) |> Map.put(:version, 1)

  defp item(kind, name, title, description, terms) do
    %{
      kind: kind,
      name: name,
      title: title || name,
      description: description,
      id: kind <> ":" <> name,
      uri: @base <> kind <> "/" <> name,
      terms: normalize(Enum.join([name, title, description, @aliases[name] | terms], " "))
    }
  end

  defp normalize(s),
    do:
      s
      |> String.replace(~r/([a-z])([A-Z])/u, "\\1 \\2")
      |> String.downcase()
      |> String.replace(~r/[^\p{L}\d]+/u, " ")
      |> String.trim()

  defp score(row, query, words) do
    name = normalize(row.name)

    cond do
      query == "" ->
        0

      query in [name, normalize(row.id), normalize(row.title)] ->
        1000

      true ->
        vocabulary = String.split(row.terms)
        matches = Enum.count(words, &(&1 in vocabulary))

        if matches == 0,
          do: 0,
          else:
            matches * 10 + if(row.kind == "recipe", do: 4, else: 0) +
              if(String.starts_with?(name, query), do: 15, else: 0)
    end
  end

  defp summary(row),
    do:
      Map.take(row, [:kind, :name, :title, :id, :uri])
      |> Map.put(:availability, availability(row.kind, row.name))

  defp availability("component", name) do
    cond do
      name in ComponentReference.retired_from_index() -> "legacy_readable"
      name in @device_components -> "requires_device"
      true -> "available"
    end
  end

  defp availability("action", name) do
    cond do
      name in CapabilityRegistry.model_actions() -> "requires_platform_model"
      name in CapabilityRegistry.platform_only_actions() -> "platform_only"
      name in CapabilityRegistry.retired_actions() -> "legacy_readable"
      name in Compiler.restricted_actions() -> "requires_separate_authorization"
      name in CapabilityRegistry.device_actions() or name in CapabilityRegistry.feedback_actions() -> "requires_device"
      true -> "available"
    end
  end

  defp availability("topic", "web_extract"), do: "requires_platform_model"

  defp availability("topic", name) do
    cond do
      name in TopicValidator.retired_topics() -> "legacy_readable"
      name in Compiler.restricted_topics() -> "requires_separate_authorization"
      name in ~w(user_activity owner_events) -> "available"
      true -> "requires_external_data_service"
    end
  end

  defp availability("recipe", name) when name in ~w(date_poll place_vote), do: "event_operation"
  defp availability(_, _), do: "available"

  defp detail(%{kind: "tool", name: name}) do
    descriptor = Enum.find(Autogenesis.MCP.Server.tool_catalog(), &(&1["name"] == name))
    %{description: descriptor["description"], inputSchema: descriptor["inputSchema"]}
  end

  defp detail(%{kind: "edit", name: name}) do
    schema = Enum.find(edit_operations(), &(get_in(&1, ["properties", "op", "const"]) == name))
    detail = %{inputSchema: schema}

    case name do
      "insert_recipe" ->
        Map.put(detail, :example, %{op: name, anchor_nid: "<sibling nid>", recipe: "signup_slots"})

      "set_definition" ->
        Map.put(detail, :example, %{op: name, family: "action", key: "thank_guest", value: %{type: "show_toast", message: "Thank you!"}})

      "set_seed" ->
        Map.put(detail, :example, %{op: name, key: "<declared seed key>", value: []})

      "patch_node" ->
        Map.put(detail, :example, %{
          op: name,
          nid: "<heading nid>",
          props: %{content: "Saturday supper"}
        })

      _ ->
        detail
    end
  end

  defp detail(%{kind: "construct", name: name}), do: Teaching.construct_detail(name)

  defp detail(%{kind: "guide", name: name}), do: Teaching.guides()[name] |> Map.drop([:terms])

  defp detail(%{kind: "component", name: name}) do
    {_, group, req, opt} = Enum.find(ComponentReference.components(), &(elem(&1, 0) == name))
    retired = Map.get(ComponentReference.retired_props(), name, [])

    either =
      case ComponentReference.either_or(name) do
        {keys, _} -> keys
        _ -> []
      end

    part =
      case ComponentReference.part_contract(name) do
        nil ->
          nil

        contract ->
          %{
            presets: Map.new(contract.presets),
            default: contract.default,
            slots: Map.new(contract.slots),
            slot_components:
              if(contract.slots == [], do: [], else: ComponentReference.slot_blocks())
          }
      end

    %{
      group: group,
      required: req,
      optional: opt -- retired,
      one_of: either,
      legacy_props: retired,
      enums: ComponentReference.enum_props_for(name),
      binding_shapes: ComponentReference.binding_shapes(name),
      property_kinds: Autogenesis.ComponentProperties.kinds(name),
      payload: payload(ComponentReference.action_payloads()[name]),
      platform_part: part,
      example: Teaching.example("component", name),
      related:
        cond do
          name == "Button" -> ["guide:custom_interactions", "guide:bindings"]
          name in ~w(VoiceNote VoiceRecorder) -> ["guide:voice_memories", "guide:bindings"]
          true -> ["guide:bindings", "guide:pages"]
        end
    }
  end

  defp detail(%{kind: "action", name: name}) do
    %{
      required: ActionShapeValidator.required_keys()[name] || [],
      one_of: ActionShapeValidator.either_or_keys()[name] || [],
      client_effect: not is_nil(CapabilityRegistry.client_effect_for(name)),
      effect_kind: CapabilityRegistry.client_effect_for(name),
      agent_button: cond do
        name in CapabilityRegistry.generic_button_actions() -> "server_when_inputs_resolve"
        name in CapabilityRegistry.feedback_actions() -> "device_feedback"
        name in CapabilityRegistry.device_actions() -> "requires_device"
        name in CapabilityRegistry.platform_only_actions() -> "platform_only"
        true -> "requires_specialized_control_or_handoff"
      end,
      example: Teaching.example("action", name),
      related: ["guide:actions", "guide:data"]
    }
  end

  defp detail(%{kind: "derivation", name: name}),
    do: %{
      server_only: name in CapabilityRegistry.server_only_derivations(),
      example: Teaching.example("derivation", name),
      related: ["guide:bindings", "guide:data"]
    }

  defp detail(%{kind: "topic", name: name}) do
    case availability("topic", name) do
      "legacy_readable" ->
        %{contract: "Retained for reading stored documents."}

      _ ->
        %{
          description: TopicReference.description(name),
          contract: TopicReference.schema(name),
          fields: TopicValidator.known_fields(name),
          related: ["action:fetch_data"]
        }
    end
  end

  defp detail(%{kind: "intent", name: name}) do
    label = if name == "__poll_lock__", do: "Settle the event place", else: "Past meetings"
    %{handled_by: "Mimi", example: %{type: "Button", label: label, action_id: name}}
  end

  defp detail(%{kind: "formatter", name: name}) do
    base =
      Map.get(
        %{"relative" => "relative_time", "length" => "count", "array_count" => "count"},
        name,
        name
      )

    case Enum.find(ComponentReference.formatter_args(), &(elem(&1, 0) == base)) do
      {_, args, note} -> %{arguments: args, note: note, example: "$state.value | " <> name}
      _ -> %{example: "$state.value | " <> name}
    end
  end

  defp detail(%{kind: "recipe", name: name}) when name in ~w(date_poll place_vote),
    do: %{
      contract:
        "Change the event's group-pick setting. Mimi owns the matching vote, calendar and reminders."
    }

  defp detail(%{kind: "recipe", name: name}) do
    {:ok, node, seeds, extras} = InsertTemplates.materialize_fragment(name, %{})
    node = AstWalker.map_node(node, &Map.delete(&1, "nid"))

    ref = %{
      template_id: name,
      inputs: Autogenesis.RecipeInputs.schema(name),
      fragment: %{node: node, seeds: seeds, extras: extras},
      related: ["guide:recipes"]
    }

    if name == "signup_slots" do
      ref
      |> Map.put(:inputs_example, %{choices: [%{id: "pickup-1", label: "North-side carpool"}]})
      |> Map.put(:seed_example, %{
        key_from: "Use this recipe's returned insertions entry, seed_keys[0].",
        value: [
          %{id: "pickup-1", label: "North-side carpool", available: true, who: "", name: ""}
        ]
      })
    else
      ref
    end
  end

  defp detail(%{kind: "template", name: name}) do
    doc = Templates.get_by_slug(name)
    tree = Templates.clear_samples(doc["ast"], doc["samples"])

    sections =
      for {section, true} <- [
            {"agenda", not is_nil(Autogenesis.Agenda.spec(tree))},
            {"commitments", Autogenesis.Claims.specs(tree) != []}
          ],
          do: section

    %{
      description: doc["description"],
      archetype: doc["category"],
      subject_model: doc["subject_model"],
      screens: Map.keys(tree["screens"] || %{}) |> Enum.sort(),
      initial_screen: tree["initial_screen"],
      entry_controls:
        (get_in(tree, ["screens", tree["initial_screen"]]) || tree["ui"])
        |> entry_controls(tree["actions"] || %{})
        |> Enum.uniq()
        |> Enum.take(10),
      event_sections: sections,
      initial_list_sizes:
        for(
          {key, list} <- tree["state"] || %{},
          is_list(list),
          into: %{},
          do: {key, length(list)}
        ),
      clone: %{
        tool: "create_draft",
        arguments: %{template_slug: name, idempotency_key: "<unique key>"}
      },
      full_source: "template_source:" <> name,
      suggested_reminders:
        Enum.map(doc["ast"]["suggested_reminders"] || [], fn item ->
          %{
            id: item["id"],
            schedule: item["schedule"],
            message: item["action"]["message"],
            activation_tool: "preview_automation"
          }
        end),
      example_data: "Gallery samples are removed when cloning."
    }
  end

  defp detail(%{kind: "template_source", name: name}),
    do: %{template: "template:" <> name, document: Templates.get_by_slug(name)["ast"]}

  # Catalog controls represent an authored entry screen, including choices that
  # appear after someone fills a form or selects a row. Actual availability is
  # evaluated by list_interactions for the live event and the caller's grant.
  defp entry_controls(node, actions) when is_map(node) do
    gate = Map.get(node, "show", node["visible_when"])
    action = actions[node["action_id"]] || %{}

    host_only =
      node["host_only"] == true or node["owner_only"] == true or action["host_only"] == true

    restricted =
      node["visible_roles"] not in [nil, []] or
        gate in [false, "$context.is_host", "$context.is_owner"]

    if host_only or restricted or node["hidden"] == true do
      []
    else
      label =
        cond do
          node["type"] in ~w(Rsvp SlotBoard DatePoll PlaceVote Waitlist QABox AvailabilityGrid PhotoDrop) ->
            node["type"]

          is_binary(node["action_id"]) and is_binary(node["label"]) and
              not String.contains?(node["label"], "$") ->
            node["label"]

          true ->
            nil
        end

      children = AstWalker.child_nodes(node) ++ List.wrap(node["actions"])
      List.wrap(label) ++ Enum.flat_map(children, &entry_controls(&1, actions))
    end
  end

  defp entry_controls(_, _), do: []

  defp payload(nil), do: nil

  defp payload({props, {:map, keys, description}}),
    do: %{emitter_props: props, kind: "map", keys: keys, description: description}

  defp payload({props, {:merged, payload_props, keys}}),
    do: %{emitter_props: props, kind: "merged", payload_props: payload_props, added_keys: keys}

  defp payload({props, {kind, description}}),
    do: %{emitter_props: props, kind: to_string(kind), description: description}
end
