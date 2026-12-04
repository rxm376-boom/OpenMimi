defmodule Autogenesis.HostedAuthoringTransportTest do
  use ExUnit.Case

  alias Autogenesis.{Accounts, AskMimi, Builds, NodeIdentity, Repo, Sandbox}
  alias Autogenesis.Builds.Draft

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    on_exit(fn -> Application.delete_env(:autogenesis, :model_http_fixture) end)
  end

  test "a native creation job uses the configured model to interpret the host's prompt" do
    test_pid = self()
    prompt = "Plan a winter supper at Willow Hall."
    {:ok, user} = Accounts.register_user(%{email: "hosted-#{Ecto.UUID.generate()}@example.org"})
    {:ok, event} = Sandbox.create_build(%{owner_id: user.id, title: "Building…", prompt: prompt})

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      payload = Keyword.fetch!(opts, :json)
      name = get_in(payload, ["tool_choice", "name"])
      send(test_pid, {:hosted_request, name, payload["messages"]})

      case name do
        "intake_decision" ->
          input = %{
            "decision" => "proceed",
            "title" => "Willow Supper",
            "archetype" => "gathering",
            "place" => "Willow Hall"
          }

          tool_reply(name, input)

        "page_copy" ->
          tool_reply(name, %{"copy" => %{"pitch" => "Meet us for squash soup and cider."}})

        _ ->
          {:error, :unavailable}
      end
    end)

    args = %{
      "build_id" => event.id,
      "user_id" => user.id,
      "prompt" => prompt,
      "subject_model" => "shared"
    }

    assert :ok = Builds.run_generation(args, 1, 1)
    assert_received {:hosted_request, "intake_decision", [%{"content" => message}]}
    assert message =~ prompt
    assert_received {:hosted_request, "page_copy", _}
    saved = Sandbox.get_build!(event.id)
    assert saved.title == "Willow Supper"
    assert %{"screens" => screens, "state" => state} = Jason.decode!(saved.raw_code)
    assert map_size(screens) > 0
    assert state["pitch"] == "Meet us for squash soup and cider."
  end

  test "a native edit interprets the host's request and lands only in the draft" do
    host = self()
    {:ok, user} = Accounts.register_user(%{email: "edit-#{Ecto.UUID.generate()}@example.org"})

    page =
      NodeIdentity.stamp(%{
        "initial_screen" => "home",
        "state" => %{},
        "actions" => %{},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Section", "title" => "Plan", "children" => []}]
          }
        }
      })

    {:ok, event} =
      Sandbox.create_build(%{
        owner_id: user.id,
        title: "Supper",
        prompt: "A supper",
        raw_code: Jason.encode!(page)
      })

    anchor = hd(page["screens"]["home"]["children"])["nid"]
    prompt = "Add a photos section."

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      payload = Keyword.fetch!(opts, :json)
      name = get_in(payload, ["tool_choice", "name"])
      send(host, {:edit_request, name, payload["messages"]})

      case name do
        "intake_decision" ->
          tool_reply(name, %{"decision" => "proceed", "edit_scope" => "scoped"})

        "scoped_addition" ->
          tool_reply(name, %{
            "decision" => "build",
            "anchor_nid" => anchor,
            "position" => "after",
            "subtree" => %{
              "type" => "Section",
              "title" => "Photos",
              "children" => [%{"type" => "Text", "content" => "Photos land here."}]
            },
            "summary" => "Added a photos section"
          })

        _ ->
          {:error, :unavailable}
      end
    end)

    Draft.start(event.id)

    args = %{
      "build_id" => event.id,
      "prompt" => prompt,
      "draft" => true,
      "audience" => "internal"
    }

    assert :ok = Builds.run_evolution(args, 1, 1)
    assert_received {:edit_request, "intake_decision", [%{"content" => intake}]}
    assert intake =~ prompt
    assert_received {:edit_request, "scoped_addition", _}
    assert Draft.ast_json(Draft.get(event.id)) =~ "Photos land here."
    assert Sandbox.get_build!(event.id).raw_code == event.raw_code
  end

  test "the host desk accepts its ordinary streamed answer through the configured transport" do
    test_pid = self()

    events = [
      %{
        "type" => "content_block_start",
        "index" => 0,
        "content_block" => %{"type" => "text", "text" => ""}
      },
      %{
        "type" => "content_block_delta",
        "index" => 0,
        "delta" => %{"type" => "text_delta", "text" => "Three guests."}
      },
      %{"type" => "message_delta", "delta" => %{"stop_reason" => "end_turn"}}
    ]

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      assert opts[:json]["stream"]

      for event <- events do
        assert {:cont, _} =
                 opts[:into].({:data, "data: " <> Jason.encode!(event) <> "\n\n"}, {nil, nil})
      end

      {:ok, %{status: 200}}
    end)

    assert {:ok, %{blocks: [%{"type" => "text", "text" => "Three guests."}], stop: "end_turn"}} =
             AskMimi.stream_turn(
               "Event facts",
               [%{"role" => "user", "content" => "Who's coming?"}],
               [],
               true,
               fn delta -> send(test_pid, {:delta, delta}) end
             )

    assert_received {:delta, "Three guests."}
  end

  test "a PDF attached to the native build is transcribed and reused without another model call" do
    test_pid = self()

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      send(test_pid, {:transcribe, opts[:json]["messages"]})

      {:ok,
       %{status: 200, body: %{"content" => [%{"type" => "text", "text" => "Menu: squash soup"}]}}}
    end)

    url = "https://files.example.org/#{Ecto.UUID.generate()}.pdf"

    for _read <- 1..2 do
      assert {:ok, "Menu: squash soup"} =
               Autogenesis.PdfTranscripts.get_or_transcribe(url, "QVRUQUNIRUQ=", "menu.pdf")
    end

    assert_received {:transcribe, [%{"content" => parts}]}
    assert Enum.any?(parts, &(&1["type"] == "document"))
    refute_received {:transcribe, _}
  end

  test "a first hosted Bowling Night keeps the deposit flow and collects shoe size per guest" do
    prompt = "Bowling night with deposits. Ask each person for their shoe size."
    {:ok, user} = Accounts.register_user(%{email: "bowling-#{Ecto.UUID.generate()}@example.org"})
    {:ok, event} = Sandbox.create_build(%{owner_id: user.id, title: "Building…", prompt: prompt})
    host = self()

    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      payload = Keyword.fetch!(opts, :json)
      name = get_in(payload, ["tool_choice", "name"])
      send(host, {:request_name, name})

      case name do
        "intake_decision" ->
          tool_reply(name, %{
            "decision" => "proceed",
            "title" => "Bowling Night",
            "archetype" => "gathering",
            "clone_slug" => "bowling-night",
            "clone_confidence" => 0.99,
            "guest_questions" => [
              %{
                "key" => "shoe_size",
                "label" => "Shoe size",
                "kind" => "text",
                "each" => true,
                "required" => true
              }
            ]
          })

        "page_copy" ->
          tool_reply(name, %{"copy" => %{}})

        _ ->
          {:error, :unexpected}
      end
    end)

    assert :ok =
             Builds.run_generation(
               %{
                 "build_id" => event.id,
                 "user_id" => user.id,
                 "subject_model" => "shared",
                 "prompt" => prompt
               },
               1,
               1
             )

    tree = Jason.decode!(Sandbox.get_build!(event.id).raw_code)
    assert %{"record_deposit" => %{}, "confirm_deposit" => %{}} = tree["actions"]
    assert Map.has_key?(tree["state"], "deposits")

    assert Enum.any?(
             Autogenesis.Asks.questions(tree),
             &match?(
               %{
                 "key" => "shoe_size",
                 "each" => true,
                 "required" => true,
                 "answered_by" => "guest"
               },
               &1
             )
           )

    assert_received {:request_name, "intake_decision"}
    refute_received {:request_name, "scoped_addition"}
  end

  test "scoped author requests exact live contracts only when a build needs them" do
    host = self()

    Application.put_env(:autogenesis, :model_http_fixture, fn _, opts ->
      payload = opts[:json]
      name = payload["tool_choice"]["name"]
      text = hd(payload["messages"])["content"]
      send(host, {:contract_request, payload["system"], text})

      if String.contains?(text, "EXACT MIMI CONTRACTS:") do
        tool_reply(name, %{"decision" => "build"})
      else
        tool_reply(name, %{
          "decision" => "reference",
          "reference_ids" => ["component:List", "action:collection_upsert"]
        })
      end
    end)

    alias Autogenesis.ScopedReference

    assert {:ok, %{"decision" => "build"}, _} =
             ScopedReference.call(ScopedReference.index(), "Add an editable list.", scoped_tool())

    assert_received {:contract_request, first_system, "Add an editable list."}
    assert_received {:contract_request, ^first_system, contracts}
    assert byte_size(Jason.encode!(first_system)) < 12_000
    assert contracts =~ "collection_upsert"
    assert contracts =~ "data_source"
    assert contracts =~ "EXACT MIMI CONTRACTS"
  end

  test "an unknown contract or explicit broad request recovers with the complete authoring reference" do
    for {decision, ids} <- [{"reference", ["component:DoesNotExist"]}, {"broad_reference", []}] do
      host = self()

      Application.put_env(:autogenesis, :model_http_fixture, fn _, opts ->
        payload = opts[:json]
        name = payload["tool_choice"]["name"]
        decisions = hd(payload["tools"])["input_schema"]["properties"]["decision"]["enum"]

        if "reference" in decisions do
          tool_reply(name, %{"decision" => decision, "reference_ids" => ids})
        else
          send(host, {:fallback_system, payload["system"]})
          tool_reply(name, %{"decision" => "build"})
        end
      end)

      assert {:ok, %{"decision" => "build"}, _} =
               Autogenesis.ScopedReference.call("Start", "Ask", scoped_tool())

      assert_received {:fallback_system, system}
      assert hd(system)["text"] =~ Autogenesis.AI.authoring_reference()
    end
  end

  test "intake only asks for capability classification when it can actually filter the full edit prompt" do
    flags = [:doctrine_sectioning, :doctrine_relevance_filter]
    previous = Map.new(flags, &{&1, Application.fetch_env(:autogenesis, &1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, v}} -> Application.put_env(:autogenesis, key, v)
        {key, :error} -> Application.delete_env(:autogenesis, key)
      end)
    end)

    for {sectioning, filtering, expected} <- [
          {true, true, true},
          {true, false, false},
          {false, true, false}
        ] do
      Application.put_env(:autogenesis, :doctrine_sectioning, sectioning)
      Application.put_env(:autogenesis, :doctrine_relevance_filter, filtering)

      assert Map.has_key?(
               Autogenesis.Intake.__input_schema__(:evolve)["properties"],
               "capabilities"
             ) == expected

      assert String.contains?(
               Autogenesis.Intake.__system_prompt__(:evolve),
               "CAPABILITIES: List extra full-builder"
             ) == expected
    end
  end

  test "a host saves an existing section through Mimi and installs the same section on another draft" do
    alias Autogenesis.SavedSections
    {:ok, user} = Accounts.register_user(%{email: "library-#{Ecto.UUID.generate()}@example.org"})

    {:ok, outsider} =
      Accounts.register_user(%{email: "other-#{Ecto.UUID.generate()}@example.org"})

    make_event = fn title, words ->
      tree =
        NodeIdentity.stamp(%{
          "initial_screen" => "home",
          "state" => %{},
          "actions" => %{},
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [
                %{
                  "type" => "Section",
                  "title" => title,
                  "children" => [%{"type" => "Text", "content" => words}]
                }
              ]
            }
          }
        })

      {:ok, event} =
        Sandbox.create_build(%{
          owner_id: user.id,
          title: title,
          prompt: title,
          raw_code: Jason.encode!(tree)
        })

      Draft.start(event.id)
      {event, hd(tree["screens"]["home"]["children"])["nid"]}
    end

    {source, selected} = make_event.("Meeting instructions", "Look for the brass door.")
    {destination, anchor} = make_event.("Team night", "After work")

    edit = fn event, prompt ->
      Builds.run_evolution(
        %{
          "build_id" => event.id,
          "prompt" => prompt,
          "draft" => true,
          "audience" => "internal",
          "actor_id" => user.id
        },
        1,
        1
      )
    end

    Application.put_env(:autogenesis, :model_http_fixture, fn _, opts ->
      name = opts[:json]["tool_choice"]["name"]

      tool_reply(name, %{
        "decision" => "proceed",
        "edit_scope" => "save_section",
        "block_nid" => selected,
        "section_name" => "Front door"
      })
    end)

    assert :ok = edit.(source, "Save Meeting instructions in my library as Front door.")
    assert [%{"id" => saved_id, "name" => "Front door"}] = SavedSections.list(user.id)
    assert [] = SavedSections.list(outsider.id)

    Application.put_env(:autogenesis, :model_http_fixture, fn _, opts ->
      payload = opts[:json]
      name = payload["tool_choice"]["name"]

      case name do
        "intake_decision" ->
          tool_reply(name, %{"decision" => "proceed", "edit_scope" => "scoped"})

        "scoped_addition" ->
          assert hd(payload["messages"])["content"] =~ saved_id

          tool_reply(name, %{
            "decision" => "saved_section",
            "saved_id" => saved_id,
            "anchor_nid" => anchor
          })

        _ ->
          {:error, :unexpected}
      end
    end)

    assert :ok = edit.(destination, "Add my saved Front door section.")
    draft = Draft.ast_json(Draft.get(destination.id))
    assert draft =~ "Look for the brass door."
    assert draft =~ "After work"
    assert Sandbox.get_build!(destination.id).raw_code == destination.raw_code
  end

  test "hosted creation sends the original brief and attached notes to broader authoring on the first request" do
    alias Autogenesis.AI
    host = self()
    prompt = "Bowling Night. Make a schedule from my flyer and keep the normal deposits."
    {:ok, user} = Accounts.register_user(%{email: "flyer-#{Ecto.UUID.generate()}@example.org"})

    {:ok, event} =
      Sandbox.create_build(%{owner_id: user.id, title: "Bowling Night", prompt: prompt})

    Application.put_env(:autogenesis, :model_http_fixture, fn _, opts ->
      body = opts[:json]

      case get_in(body, ["tool_choice", "name"]) do
        "intake_decision" = name ->
          tool_reply(name, %{
            "decision" => "proceed",
            "title" => "Bowling Night",
            "archetype" => "gathering",
            "clone_slug" => "bowling-night",
            "clone_confidence" => 1.0,
            "starter_addition" => "Add the flyer's schedule."
          })

        "page_copy" = name ->
          tool_reply(name, %{"copy" => %{}})

        _ ->
          text = Jason.encode!(body["messages"])

          if text =~ "Keep the existing occasion and its controls",
            do: send(host, {:full_build, text})

          {:ok, %{status: 400, body: %{"error" => %{"message" => "Unavailable in fixture"}}}}
      end
    end)

    generated =
      AI.build_app(prompt, event.id, %{}, [%{kind: :note, text: "6:15 Registration"}],
        subject_model: "shared",
        owner_id: user.id,
        library_actor_id: user.id
      )

    assert_received {:full_build, request}
    assert request =~ prompt
    assert request =~ "6:15 Registration"
    assert request =~ "confirm_deposit"
    assert Jason.decode!(generated)["actions"]["confirm_deposit"]
    assert Enum.any?(Process.get(:gen_note) || [], &String.contains?(&1, "Still to add:"))
  end

  test "multimodal additions reach full authoring and a failed rewrite keeps the usable starter" do
    alias Autogenesis.{CreationRequirements, Templates}
    tree = Templates.get_by_slug("bowling-night")["ast"] |> Templates.materialize_ast()
    original = Jason.encode!(tree)
    intake = %{starter_addition: "Build the schedule from the attached flyer."}

    assert {:unresolved, ^original, "Build the schedule from the attached flyer."} =
             CreationRequirements.apply(tree, intake,
               attachments: [%{kind: :note, text: "6:15 Registration"}]
             )

    refute CreationRequirements.extends_starter?(original, original)
    refute CreationRequirements.extends_starter?(original, "invalid")

    refute CreationRequirements.extends_starter?(
             original,
             tree |> update_in(["actions"], &Map.delete(&1, "confirm_deposit")) |> Jason.encode!()
           )

    # Add a reachable section without asking the broad author to redefine the starter.
    target = ["screens", tree["initial_screen"], "children"]

    added =
      update_in(
        tree,
        target,
        &(&1 ++ [%{"type" => "Section", "title" => "Registration", "children" => []}])
      )

    assert CreationRequirements.extends_starter?(original, Jason.encode!(added))

    for key <- ~w(scopes triggers scheduled_actions) do
      assert added[key] not in [nil, [], %{}]

      refute CreationRequirements.extends_starter?(
               original,
               Jason.encode!(Map.delete(added, key))
             )
    end

    refute CreationRequirements.extends_starter?(
             original,
             added |> put_in(["state", "commit_goal"], 999) |> Jason.encode!()
           )

    # A declared action without its real, reachable organizer control is a broken event.
    offered = Jason.encode!(added)

    disconnected =
      String.replace(
        offered,
        ~s("action_id":"confirm_deposit"),
        ~s("action_id":"unconfirm_deposit")
      )

    assert disconnected != offered
    refute CreationRequirements.extends_starter?(original, disconnected)
    hidden = update_in(added, target, &[Map.put(hd(&1), "visible_when", false) | tl(&1)])
    refute CreationRequirements.extends_starter?(original, Jason.encode!(hidden))
  end

  test "a saved section's delivery needs an affirmative instruction from the host" do
    alias Autogenesis.ScopedEdit

    assert ScopedEdit.delivery_requested?(
             "Add Front door and enable its notifications.",
             "enable its notifications",
             "Front door"
           )

    for {prompt, quote, title} <- [
          {"Use Front door. Do not send notifications.", "Do not send notifications",
           "Front door"},
          {"Use Front door and do not enable notifications.", "enable notifications",
           "Front door"},
          {"Use Front door; do not send notifications and enable notifications.",
           "enable notifications", "Front door"},
          {"Add my saved section “Enable notifications”.", "Enable notifications",
           "Enable notifications"},
          {"Use Front door. Example: “enable notifications”.", "enable notifications",
           "Front door"},
          {"If I approve, enable notifications.", "enable notifications", "Front door"},
          {"Use Front door and enable notifications later.", "enable notifications",
           "Front door"},
          {"Use Front door.", "Front door", "Front door"}
        ] do
      refute ScopedEdit.delivery_requested?(prompt, quote, title)
    end
  end

  defp scoped_tool do
    %{
      name: "scoped_addition",
      description: "A subtree",
      input_schema: %{
        "type" => "object",
        "properties" => %{"decision" => %{"type" => "string", "enum" => ["build", "escalate"]}}
      }
    }
  end

  defp tool_reply(name, input) do
    block = %{"type" => "tool_use", "name" => name, "input" => input}
    {:ok, %{status: 200, body: %{"content" => [block]}}}
  end
end
