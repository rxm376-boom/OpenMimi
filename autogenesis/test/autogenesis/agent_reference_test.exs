defmodule Autogenesis.AgentReferenceTest do
  use ExUnit.Case, async: true

  alias Autogenesis.{
    ActionExecutor,
    AgentReference,
    AstWalker,
    CapabilityRegistry,
    ComponentReference,
    InsertTemplates,
    Templates,
    ValidatorSuite
  }

  alias Autogenesis.AgentDrafts.Compiler
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel.Writes

  defp get(id) do
    assert {:ok, result} = AgentReference.call("get_reference", %{"id" => id}, nil)
    assert is_binary(Jason.encode!(result))
    result
  end

  test "the collection_views reference example compiles to an ordinary mount query" do
    %{example: %{fragment: views}} = get("construct:collection_views")
    ast = Autogenesis.AstMacros.expand(%{"collection_views" => views})
    assert :ok == Autogenesis.CollectionViews.validate(ast)
    assert %{"collection" => "dues", "target" => "outstanding"} = ast["actions"]["load_outstanding"]
    assert ["load_outstanding"] == ast["on_mount"]
  end

  test "documented client feedback and generic Buttons agree with the action vocabulary" do
    alias Autogenesis.{CapabilityRegistry, AgentEvents.NativeControls}
    button = %{"action_id" => "act"}
    for t <- ~w(toggle_boolean increment_number decrement_number) do
      assert {:ok, "act", nil, nil} = NativeControls.button(button, %{"type" => t, "target" => "value"})
    end
    for t <- ~w(toggle increment decrement scroll_to_toast scroll_to clipboard show_toast celebrate) do
      assert :device = NativeControls.button(button, %{"type" => t})
    end
    assert CapabilityRegistry.client_effect_for("show_toast") == "toast"
    assert CapabilityRegistry.client_effect_for("request_from_member") == "pay_member"
    assert CapabilityRegistry.client_effect_for("set_local_fields") == nil
    assert Enum.all?(~w(navigate open_url), &(&1 in CapabilityRegistry.effects()))
  end

  test "an agent can find a working shift by intent and read the same version from the URI" do
    assert {:ok, %{results: [first | _]}} =
             AgentReference.call("search_reference", %{"query" => "let people pick a shift"}, nil)

    assert first.id == "recipe:signup_slots"
    assert get(first.uri).id == first.id
    ref = get(first.id)
    take = ref.fragment.node["book_action"]
    assert ref.fragment.extras["actions"][take]["match"]["available"]
    assert get("construct:claims").example.fragment != nil
    assert get("guide:orientation").rules != []
    assert {:error, _, _} = AgentReference.call("search_reference", %{"limit" => 1_000_000}, nil)
    assert {:error, _, _} = AgentReference.call("search_reference", %{"kind" => "/"}, nil)

    assert {:error, _, _} =
             AgentReference.call(
               "get_reference",
               %{"id" => "mimi://reference/v2/component/Rsvp"},
               nil
             )
  end

  test "the task directory covers every authorized domain tool" do
    all = Autogenesis.MCP.Server.tool_catalog() |> MapSet.new(& &1["name"])
    grouped = Autogenesis.MCP.TaskTools.groups() |> Map.values() |> List.flatten() |> MapSet.new()
    assert grouped == MapSet.difference(all, MapSet.new(["discover_tools", "use_tool"]))
  end

  test "on-demand tool contracts match the validating provider's full input schema" do
    for tool <- Autogenesis.MCP.Server.tool_catalog() do
      ref = get("mimi://reference/v1/tool/" <> tool["name"])
      assert ref.inputSchema == tool["inputSchema"]
    end

    {:ok, %{results: [first | _]}} =
      AgentReference.call(
        "search_reference",
        %{"kind" => "tool", "query" => "preview_draft"},
        nil
      )

    assert first.id == "tool:preview_draft"
  end

  test "compact template reads expose controls, initial choices and the exact downloadable source" do
    catalog = AgentReference.export().resources |> Map.new(&{&1.id, &1})

    for template <- Templates.list_summaries() do
      slug = template["slug"]
      overview = get("template:" <> slug)
      source = catalog[overview.full_source]
      assert source.document == Templates.get_by_slug(slug)["ast"]
      assert overview == catalog[overview.id]
      assert overview.clone.arguments.template_slug == slug
      refute Map.has_key?(overview, :document)
      assert source == get(source.uri)
    end

    for {slug, control, key, count} <- [
          {"potluck", "I'm bringing this", "courses", 4},
          {"shift-board", "Sign me up", "shifts", 0}
        ] do
      overview = get("template:" <> slug)
      assert control in overview.entry_controls
      assert "commitments" in overview.event_sections
      assert overview.initial_list_sizes[key] == count
      assert overview.initial_screen in overview.screens
      assert byte_size(Jason.encode!(overview)) <= 1_800

      {:reply, %{result: %{contents: [%{text: text}]}}} =
        Autogenesis.MCP.Server.handle(
          %{
            "id" => 1,
            "jsonrpc" => "2.0",
            "method" => "resources/read",
            "params" => %{"uri" => overview.uri}
          },
          %{}
        )

      assert Jason.decode!(text) == overview |> Jason.encode!() |> Jason.decode!()

      {:ok, %{results: results}} =
        AgentReference.call("search_reference", %{"query" => slug}, nil)

      assert Enum.any?(results, &(&1.id == overview.id))
      refute Enum.any?(results, &(&1.kind == "template_source"))
    end

    assert "Rsvp" in get("template:potluck").entry_controls
    refute "Set the table" in get("template:potluck").entry_controls
  end

  test "every scoped operation matches the live validator and the slot seed example can be claimed" do
    ops = get("tool:edit_draft").inputSchema["properties"]["operations"]["items"]["oneOf"]

    for schema <- ops do
      name = schema["properties"]["op"]["const"]
      ref = get("edit:" <> name)
      assert ref.inputSchema == schema

      if example = ref[:example] do
        assert :ok ==
                 Autogenesis.MCP.Input.validate(
                   example |> Jason.encode!() |> Jason.decode!(),
                   schema
                 )
      end
    end

    ref = get("recipe:signup_slots")
    [row] = ref.seed_example.value |> Jason.encode!() |> Jason.decode!()
    slot = ref.fragment.node
    source = String.replace_prefix(slot["data_source"], "$state.", "")
    action = ref.fragment.extras["actions"][slot["book_action"]]
    context = %{"caller_id" => "member-1", "caller_name" => "Sam"}

    {state, _effects} =
      ActionExecutor.execute(
        Map.put(action, "payload", %{"id" => row["id"]}),
        %{source => [row]},
        context
      )

    assert [
             %{
               "available" => false,
               "who" => "member-1",
               "name" => "Sam",
               "label" => "North-side carpool"
             }
           ] = state[source]
  end

  test "the language's executable symbols have serialized examples or an explicit legacy disposition" do
    for {kind, symbols} <- [
          {"component", ComponentReference.component_names()},
          {"action", CapabilityRegistry.actions()},
          {"derivation", CapabilityRegistry.derivations()}
        ],
        symbol <- symbols do
      ref = get(kind <> ":" <> symbol)

      if ref.availability in ~w(available requires_device requires_separate_authorization) do
        assert %{fragment: fragment} = ref.example, ref.id
        assert fragment[if(kind == "derivation", do: "from", else: "type")] == symbol

        if kind in ~w(component action) do
          for key <- ref.required,
              do: assert(Map.has_key?(fragment, key), "#{ref.id} misses #{key}")
        end
      end
    end

    assert get("component:Rsvp").platform_part.slots["header"]
    assert get("component:Section").enums["treatment"] == ~w(plain paper accent)
    assert get("component:VoiceRecorder").example.fragment["action_id"]
    assert get("component:RangeSlider").example.fragment["bind"] == "$local.price_range"
    assert get("component:Carousel").example.fragment["children"] != []
    assert get("action:llm_prompt").availability == "requires_platform_model"
    assert get("component:Grid").availability == "legacy_readable"
    assert "temperature_raw" in get("topic:weather").fields
    assert get("topic:weather").contract =~ "forecast"
    assert get("topic:web_extract").availability == "requires_platform_model"
    assert get("topic:web_extract").contract =~ "fields"
    assert get("action:notify").availability == "available"
  end

  test "every shipped gallery or archetype starter can be authored without model calls" do
    docs = Templates.corpus()
    assert length(docs) >= 71

    for doc <- docs do
      assert MapSet.size(ValidatorSuite.flat(doc["ast"])) == 0, doc["slug"]
      tree = Compiler.from_template(doc, doc["title"])
      assert Compiler.diagnostics(tree, %{}, Compiler.starter_mounts(tree)) == [], doc["slug"]
    end
  end

  test "voice memory example compiles with the renderer upload payload and durable playback" do
    %{document: example} = get("guide:voice_memories")
    assert get("component:VoiceRecorder").payload.keys == ~w(url duration mime)
    assert Compiler.diagnostics(example) == []
    assert example["actions"]["add_memory"]["value_source"]["speaker_id"] == "$context.caller_id"
  end

  test "Button leads to a worked custom interaction and its durable result" do
    button = get("component:Button")
    assert "agent_interaction" in button.optional
    assert "guide:custom_interactions" in button.related
    %{document: doc} = get("guide:custom_interactions")
    assert doc["actions"]["record_reading"]["collection"] == "water_readings"
    assert [] == Autogenesis.AgentEvents.DeclaredControls.errors(doc)
  end

  test "the palette's new interactive recipes install complete features, twice" do
    base = %{
      "screens" => %{"home" => %{"type" => "Page", "children" => []}},
      "initial_screen" => "home"
    }

    path = ["screens", "home", "children", 0]

    for id <-
          ~w(availability seating map scores bracket button list table chart form countdown statusflow opensign) do
      {:ok, first} = Draft.apply_node_op(base, "insert", path, id, %{})
      {:ok, second} = Draft.apply_node_op(first, "insert", path, id, %{})

      assert MapSet.difference(ValidatorSuite.flat(second), ValidatorSuite.flat(base)) ==
               MapSet.new(),
             id

      assert Enum.count(second["screens"]["home"]["children"]) == 2
      assert Enum.find(InsertTemplates.recipe_palette(), &(&1["id"] == id))["tier"] == "instant"
    end
  end

  test "quiz hosts can assemble and run a four-answer question" do
    ast = Templates.get_by_slug("class-quiz")["ast"]

    payload = %{
      "question" => "Which comes third?",
      "option_a" => "First",
      "option_b" => "Second",
      "option_c" => "Third",
      "option_d" => "Fourth",
      "correct" => "C",
      "explanation" => "Third."
    }

    {state, _} =
      ActionExecutor.execute(
        Map.put(ast["actions"]["add_question"], "payload", payload),
        ast["state"]
      )

    assert [q] = state["questions"]
    assert q["answer"] == "Third"
    assert Enum.filter(q["options"], & &1["correct"]) == [%{"correct" => true, "text" => "Third"}]

    words = Templates.get_by_slug("game-night")["ast"]["actions"]
    assert %{"type" => "llm_prompt", "target" => "daily_word"} = words["new_word"]
    assert %{"type" => "random_pick", "source" => source} = words["word_from_deck"]

    assert Enum.all?(
             Templates.get_by_slug("game-night")["ast"]["state"][source],
             &Regex.match?(~r/^[A-Z]{5}$/, &1)
           )
  end

  test "quiz participants can present and reveal; hosts can generate and edit the questions" do
    template = Templates.get_by_slug("class-quiz")
    ast = template["ast"]
    [waiting, question, navigation, answers, controls] = ast["screens"]["present"]["children"]
    assert waiting["hidden_when"] == "$state.question_count"
    assert question["visible_when"] == "$state.question_count"
    setup_button = Enum.find(navigation["children"], &(&1["action_id"] == "nav_to_setup"))
    assert setup_button["visible_when"] == "$context.is_host"

    reveal = Enum.find(answers["children"], &(&1["action_id"] == "reveal"))
    assert reveal["hidden_when"] == "$state.revealed"
    refute reveal["visible_when"]

    for node <- [ast["screens"]["setup"], navigation, answers, controls] ++ controls["children"] do
      refute node["visible_when"]
      refute node["hidden_when"]
    end

    buttons = hd(controls["children"])["children"]
    assert Enum.map(buttons, & &1["action_id"]) == ~w(prev_q restart_present next_q)
    refute Enum.any?(buttons, &(&1["visible_when"] || &1["hidden_when"]))

    member = %{assigns: %{viewer_tier: "internal"}}
    visitor = %{assigns: %{viewer_tier: "external"}}

    for tree <- [Templates.materialize_ast(ast), Compiler.from_template(template, "Quiz night")] do
      for id <- ~w(prev_q next_q reveal restart_present) do
        action = Map.fetch!(tree["actions"], id)
        assert :ok == Writes.authorize_tier(member, action)
        assert :ok == Writes.authorize_action(action, 11, nil, "internal")
        assert {:error, :visitor_not_allowed} == Writes.authorize_tier(visitor, action)
      end

      assert :ok == Writes.authorize_tier(visitor, tree["actions"]["nav_to_setup"])
      assert :ok == Writes.authorize_action(tree["actions"]["nav_to_setup"], 11, nil, "internal")

      for id <- ~w(write_quiz remove_question save_brief load_warmup add_question) do
        assert {:error, :forbidden_host} ==
                 Writes.authorize_action(tree["actions"][id], 11, nil, "internal")
      end
    end
  end

  test "template reminders retain the event schedule and its notification action" do
    for slug <- ~w(meal-train bowling-night big-days carpool-crew) do
      ref = get("template:" <> slug)
      source = get(ref.full_source)
      assert [schedule] = source.document["scheduled_actions"]
      assert %{"type" => "notify"} = source.document["actions"][schedule["action_id"]]

      assert schedule in Compiler.from_template(Templates.get_by_slug(slug), "Test")[
               "scheduled_actions"
             ]
    end

    for {_, slug} <- Templates.shell_slugs() do
      tree = Templates.get_by_slug(slug)["ast"]
      assert tree["theme"]["heading_font"] && tree["theme"]["body_font"]
      assert AstWalker.reduce_nodes(tree, false, fn n, b -> b or n["treatment"] == "accent" end)
    end
  end
end
