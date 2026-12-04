defmodule Autogenesis.DeclaredControlsTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, Addresses, AgentDrafts, AgentEvents, Collections, Sandbox, Repo}
  alias Autogenesis.AgentDrafts.Compiler
  alias Autogenesis.AgentEvents.DeclaredControls

  defp button_path,
    do: ["screens", "stations", "children", Access.at(2), "template", "children", Access.at(1)]

  @scopes ~w(events:read events:participate events:create events:write events:publish)
  defp example,
    do: File.read!("priv/agent_reference/examples/water_station_reading.json") |> Jason.decode!()

  defp actor do
    {:ok, u} = Accounts.register_user(%{email: "watershed-#{Ecto.UUID.generate()}@example.org"})
    %{user_id: u.id, grant_id: u.id, client_id: "watershed-agent", scopes: @scopes}
  end

  defp discover(ref, actor) do
    assert {:ok, %{"interactions" => rows}} = AgentEvents.call("list_interactions", ref, actor)
    rows
  end

  defp submit(ref, actor, choice, input, key),
    do:
      AgentEvents.call(
        "perform_interaction",
        Map.merge(ref, %{
          "interaction_id" => choice["interaction_id"],
          "input" => input,
          "idempotency_key" => key
        }),
        actor
      )

  test "compiler refuses invalid schemas, hidden input destinations, unbound rows and mismatched result collections" do
    original = example()
    assert DeclaredControls.errors(original) == []

    invalid = [
      put_in(
        original,
        button_path() ++ ["agent_interaction", "inputs", "reading", "maximum"],
        101
      ),
      put_in(original, button_path() ++ ["agent_interaction", "inputs", "reading", "oneOf"], []),
      put_in(
        original,
        ["screens", "stations", "children", Access.at(1), "write_action"],
        "separate_route"
      ),
      put_in(original, ["actions", "record_reading", "on_conflict"], "replace"),
      put_in(original, button_path() ++ ["action_payload", "station_id"], "$local.station_id"),
      put_in(original, button_path() ++ ["agent_interaction", "result", "collection"], "orders"),
      put_in(
        original,
        ["actions", "record_reading", "value_source", "created_by"],
        "$action_payload.reading"
      ),
      put_in(original, button_path() ++ ["agent_interaction", "row_label"], "guest_email"),
      put_in(original, button_path() ++ ["agent_interaction", "row_label"], "secret_notes"),
      put_in(original, button_path() ++ ["agent_interaction", "inputs", "caller_id"], %{
        "type" => "boolean"
      }),
      put_in(original, button_path() ++ ["agent_interaction", "result", "kind"], "run_code"),
      put_in(
        original,
        ["state", "some_record", "agent_interaction"] |> Enum.map(&Access.key(&1, %{})),
        %{}
      )
    ]

    for bad <- invalid do
      assert [%{"code" => "invalid_agent_interaction", "path" => path} | _] =
               DeclaredControls.errors(bad)

      assert List.last(path) == "agent_interaction"
      assert Enum.any?(Compiler.policy_errors(bad), &(&1["code"] == "invalid_agent_interaction"))
    end
  end

  test "a published custom station action is reachable through native navigation, verifies its durable row and replays one receipt" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    host = actor()
    guest = actor()

    {:ok, d} =
      AgentDrafts.call(
        "create_draft",
        %{"title" => "Watershed walk", "idempotency_key" => "new"},
        host
      )

    {:ok, edit} =
      AgentDrafts.call(
        "edit_draft",
        %{
          "draft_id" => d["draft_id"],
          "base_revision" => d["revision"],
          "operations" => [
            %{
              "op" => "replace_surface",
              "document" => put_in(example(), button_path() ++ ["hidden"], "")
            }
          ],
          "idempotency_key" => "sample-page"
        },
        host
      )

    assert {:ok, %{"valid" => true}} =
             AgentDrafts.call("validate_draft", %{"draft_id" => d["draft_id"]}, host)

    assert {:ok, result} =
             AgentDrafts.call(
               "publish_draft",
               %{
                 "draft_id" => d["draft_id"],
                 "base_revision" => edit["revision"],
                 "idempotency_key" => "publish"
               },
               host
             )

    {:ok, b} = Sandbox.set_visibility(result["event_id"], "link", host.user_id)
    ref = %{"event_url" => Addresses.url_for(b)}
    options = Enum.filter(discover(ref, guest), &(&1["kind"] == "declared"))
    assert length(options) == 2
    north = Enum.find(options, &String.ends_with?(&1["label"], "North bend"))
    assert north["description"] =~ "clarity"
    assert Enum.sort(Map.keys(north["inputSchema"]["properties"])) == ["reading"]

    assert {:error, "invalid_input", _} =
             submit(ref, guest, north, %{"reading" => 101}, "outside")

    assert {:error, "invalid_input", _} =
             submit(ref, guest, north, %{"reading" => 4, "station_id" => "marsh"}, "forge-row")

    assert {:error, "invalid_input", _} =
             submit(ref, guest, north, %{"reading" => "4"}, "wrong-type")

    assert {:error, "invalid_input", _} =
             submit(
               ref,
               guest,
               north,
               %{"reading" => 4, "created_by" => host.user_id},
               "forge-author"
             )

    assert {:error, "interaction_changed", _} =
             submit(ref, host, north, %{"reading" => 4}, "wrong-role")

    assert {:error, "interaction_changed", _} =
             submit(ref, actor(), north, %{"reading" => 4}, "wrong-guest")

    assert {:ok,
            %{"outcome" => "created_record", "record_id" => id, "receipt_id" => receipt} = first} =
             submit(ref, guest, north, %{"reading" => 42}, "north-reading")

    assert is_integer(receipt) and is_binary(id)
    assert {:ok, ^first} = submit(ref, guest, north, %{"reading" => 42}, "north-reading")

    assert [%{"id" => ^id, "station_id" => "north", "reading" => 42, "created_by" => actual}] =
             Collections.list(b.id, "water_readings")

    assert actual == guest.user_id
    # Simulate a process stopping after the native insert and before saving its receipt.
    alias Autogenesis.AgentEvents.Receipt
    Repo.get!(Receipt, receipt) |> Ecto.Changeset.change(result: nil) |> Repo.update!()
    assert {:ok, ^first} = submit(ref, guest, north, %{"reading" => 42}, "north-reading")
    assert length(Collections.list(b.id, "water_readings")) == 1

    state = Sandbox.Store.get_raw(b.id, "app_state")

    Sandbox.Store.put(b.id, "app_state", %{
      state
      | "stations" => [%{"id" => "marsh", "label" => "Marsh landing"}]
    })

    assert {:error, "interaction_changed", _} =
             submit(ref, guest, north, %{"reading" => 35}, "stale-row")

    assert length(Collections.list(b.id, "water_readings")) == 1
  end

  test "unreachable, disabled and hidden controls do not advertise a submission; an unverified existing page hands off without writing" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    host = actor()

    for {which, ast} <- [
          hidden_link:
            put_in(example(), ["screens", "home", "children", Access.at(1), "hidden"], true),
          disabled_link:
            put_in(example(), ["screens", "home", "children", Access.at(1), "disabled"], true),
          hidden_input:
            put_in(
              example(),
              ["screens", "stations", "children", Access.at(1), "hidden"],
              true
            ),
          suppressed_action: put_in(example(), button_path() ++ ["show"], false),
          hidden_row_name:
            put_in(
              example(),
              [
                "screens",
                "stations",
                "children",
                Access.at(2),
                "template",
                "children",
                Access.at(0),
                "hidden"
              ],
              true
            ),
          disabled_action: put_in(example(), button_path() ++ ["disabled"], true),
          invalid_live:
            put_in(
              example(),
              button_path() ++ ["agent_interaction", "result", "collection"],
              "other"
            )
        ] do
      {:ok, b} =
        Sandbox.create_build(%{
          owner_id: host.user_id,
          title: "Wetland",
          prompt: "Water",
          raw_code: Jason.encode!(ast)
        })

      ref = %{"event_id" => b.id}
      rows = discover(ref, host)
      refute Enum.any?(rows, &(&1["kind"] == "declared"))

      if which == :invalid_live do
        choice = Enum.find(rows, &(&1["kind"] == "device" and &1["label"] == "Record clarity"))
        assert {:ok, %{"outcome" => "open_in_mimi"}} = submit(ref, host, choice, %{}, "device")
        assert Collections.list(b.id, "water_readings") == []
      end
    end
  end

  test "a guest can submit an inferred bounded row control and retry the verified record" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    host = actor()
    guest = actor()
    {_, doc} = pop_in(example(), button_path() ++ ["agent_interaction"])

    {:ok, b} =
      Sandbox.create_build(%{
        owner_id: host.user_id,
        title: "Station sampling",
        prompt: "Water",
        raw_code: Jason.encode!(doc)
      })

    {:ok, b} = Sandbox.set_visibility(b.id, "link", host.user_id)
    ref = %{"event_url" => Addresses.url_for(b)}

    north =
      Enum.find(
        discover(ref, guest),
        &(&1["kind"] == "declared" and String.ends_with?(&1["label"], "North bend"))
      )

    assert north["inputSchema"]["properties"] == %{
             "reading" => %{"type" => "number", "minimum" => 0, "maximum" => 100}
           }

    assert {:error, "invalid_input", _} = submit(ref, guest, north, %{"reading" => 120}, "bad")

    assert {:ok, %{"outcome" => "created_record", "record_id" => id} = receipt} =
             submit(ref, guest, north, %{"reading" => 3.5}, "reading")

    assert {:ok, ^receipt} = submit(ref, guest, north, %{"reading" => 3.5}, "reading")

    assert [%{"reading" => 3.5, "created_by" => who, "id" => ^id}] =
             Collections.list(b.id, "water_readings")

    assert who == guest.user_id
  end

  test "explicit narrower bounds override inferred inputs and duplicate controls are ambiguous" do
    dev = example()
    bounds = %{"type" => "integer", "minimum" => 2, "maximum" => 8}
    doc = put_in(dev, button_path() ++ ["agent_interaction", "inputs", "reading"], bounds)
    assert DeclaredControls.errors(doc) == []
    {_, inferred} = pop_in(doc, button_path() ++ ["agent_interaction", "inputs"])
    assert DeclaredControls.errors(inferred) == []
    station = get_in(inferred, ["screens", "stations"])
    [_, input, list | _] = station["children"]
    duplicate = update_in(inferred, ["screens", "stations", "children"], &(&1 ++ [input]))
    assert [%{"code" => "invalid_agent_interaction"}] = DeclaredControls.errors(duplicate)
    fields = [input | list["template"]["children"]]

    assert {:ok, %{schema: %{"properties" => %{"reading" => ^bounds}}}} =
             DeclaredControls.describe(get_in(doc, button_path()), doc, list, fields)
  end

  test "local text, toggles and literal choices inherit only the visible field's constraints" do
    ast = %{
      "actions" => %{
        "submit" => %{
          "type" => "collection_insert",
          "collection" => "entries",
          "value_source" => %{"entry" => "$action_payload.entry"}
        }
      }
    }

    button = %{
      "type" => "Button",
      "action_id" => "submit",
      "label" => "Save",
      "action_payload" => %{"entry" => "$local.entry"}
    }

    for {native, schema} <- [
          {%{"type" => "TextArea", "max_length" => 48, "required" => true},
           %{"type" => "string", "minLength" => 1, "maxLength" => 48}},
          {%{"type" => "Toggle"}, %{"type" => "boolean"}},
          {%{"type" => "Select", "options" => [%{"label" => "First", "value" => "A"}, "B"]},
           %{"type" => "string", "enum" => ["A", "B"]}}
        ] do
      field = Map.put(native, "bind", "$local.entry")

      assert {:ok, %{schema: %{"properties" => %{"entry" => ^schema}}}} =
               DeclaredControls.describe(button, ast, nil, [field])
    end

    assert :error =
             DeclaredControls.describe(button, ast, nil, [
               %{"bind" => "$local.entry", "type" => "NumberInput"}
             ])
  end

  test "Game Day host can toggle predictions from the same page button with their agent" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    host = actor()
    guest = actor()
    ast = Autogenesis.Templates.get_by_slug("game-day")["ast"]

    {:ok, b} =
      Sandbox.create_build(%{
        owner_id: host.user_id,
        title: "Game Day",
        prompt: "Final",
        raw_code: Jason.encode!(ast)
      })

    {:ok, b} = Sandbox.set_visibility(b.id, "link", host.user_id)
    ref = %{"event_url" => Addresses.url_for(b)}

    choice =
      Enum.find(
        discover(ref, host),
        &(&1["kind"] == "button" and &1["label"] == "Open / close calls")
      )

    assert is_map(choice)
    limited = %{host | scopes: ~w(events:read events:participate)}
    refute Enum.any?(discover(ref, limited), &(&1["kind"] == "button" and &1["label"] == choice["label"]))
    refute Enum.any?(discover(ref, guest), &(&1["label"] == choice["label"]))
    assert {:ok, %{"outcome" => "accepted"} = first} = submit(ref, host, choice, %{}, "toggle")
    assert %{"predictions_locked" => true} = Sandbox.Store.get_raw(b.id, "app_state")
    assert {:ok, ^first} = submit(ref, host, choice, %{}, "toggle")
    assert %{"predictions_locked" => true} = Sandbox.Store.get_raw(b.id, "app_state")
  end

  test "Score Keeper's real history reset requires confirmation, clears state and excludes link visitors" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    owner = actor()
    guest = actor()
    ast = Autogenesis.Templates.get_by_slug("score-keeper")["ast"]

    {:ok, b} =
      Sandbox.create_build(%{
        owner_id: owner.user_id,
        title: "Score keeper",
        prompt: "Game",
        raw_code: Jason.encode!(ast)
      })

    {:ok, b} = Sandbox.set_visibility(b.id, "link", owner.user_id)
    ref = %{"event_url" => Addresses.url_for(b), "limit" => 50}
    find = fn user -> Enum.find(discover(ref, user), &(&1["label"] == "Clear match history")) end
    button = find.(owner)
    assert button["kind"] == "button"
    assert button["confirmation"] =~ "every saved match"
    assert is_nil(find.(guest))
    Sandbox.Store.put_quiet(b.id, "app_state", %{"matches" => [%{"id" => "m"}]})
    target = Map.delete(ref, "limit")
    assert {:error, "invalid_input", _} = submit(target, owner, button, %{}, "no-confirm")

    assert {:ok, %{"outcome" => "accepted"} = result} =
             submit(target, owner, button, %{"confirm" => true}, "clear")

    assert Sandbox.Store.get_raw(b.id, "app_state")["matches"] == []
    assert {:ok, ^result} = submit(target, owner, button, %{"confirm" => true}, "clear")
  end
end
