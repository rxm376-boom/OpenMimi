defmodule Autogenesis.AgentNativeTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, AgentBrowser, AgentNative, Repo, Sandbox, SavedPlaces}
  alias Autogenesis.AgentEvents.Receipt
  alias Autogenesis.MCP.{OAuth, Server}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    previous = Application.get_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      "native-client" => %{
        "name" => "Connected assistant",
        "redirect_uris" => ["https://agent.example.org/callback"]
      }
    })

    on_exit(fn ->
      if previous,
        do: Application.put_env(:autogenesis, :mcp_oauth_clients, previous),
        else: Application.delete_env(:autogenesis, :mcp_oauth_clients)
    end)

    {:ok, user} = Accounts.register_user(%{email: "#{Ecto.UUID.generate()}@example.org"})
    {:ok, other} = Accounts.register_user(%{email: "#{Ecto.UUID.generate()}@example.org"})

    {:ok, build} =
      Sandbox.create_build(%{
        owner_id: user.id,
        title: "Art club",
        prompt: "Workshop",
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{"project_supply":"Paper"}})
      })

    %{
      user: user,
      actor: grant(user.id, ["account:act"]),
      other_actor: grant(other.id, ["account:act"]),
      build: build
    }
  end

  defp grant(user, scopes) do
    now = DateTime.utc_now(:second)

    grant =
      Repo.insert!(%OAuth.Grant{
        client_id: "native-client",
        user_id: user,
        scopes: scopes,
        resource: OAuth.resource(),
        redirect_uri: "https://agent.example.org/callback",
        challenge: "test",
        code_expires_at: now,
        access_hash: :crypto.strong_rand_bytes(32),
        access_expires_at: DateTime.add(now, 600),
        expires_at: DateTime.add(now, 3600)
      })

    {:ok, actor} = OAuth.active_actor(grant.id)
    actor
  end

  defp run(args, actor), do: AgentNative.call("run_native_operation", args, actor)
  defp step(name, args \\ %{}), do: %{"operation" => name, "arguments" => args}

  defp native(channel, steps),
    do: %{"channel" => channel, "idempotency_key" => Ecto.UUID.generate(), "steps" => steps}

  test "compile-time catalog finds native operations including guarded aliases and identifies direct sign-in",
       c do
    list = fn channel, search ->
      {:ok, %{"operations" => found}} =
        AgentNative.call(
          "list_native_operations",
          %{"channel" => channel, "search" => search},
          c.actor
        )

      found
    end

    assert [%{"argument_hints" => fields, "transport" => "mcp"}] =
             list.("event", "update_owner_field")

    assert "key" in fields and "value" in fields
    assert [%{"operation" => "memory_unlike"}] = list.("event", "memory_unlike")
    assert [%{"transport" => "direct_sign_in_or_checkout"}] = list.("account", "change_password")
    assert Enum.any?(Server.tool_catalog(), &(&1["name"] == "run_native_operation"))

    assert {:error, "unsupported_native_operation", _} =
             run(native("account", [step("change_password")]), c.actor)

    assert {:error, "unsupported_native_operation", _} =
             run(
               native("event", [step("pay_member_intent")]) |> Map.put("event_id", c.build.id),
               c.actor
             )

    assert {:error, "unsupported_native_operation", _} =
             run(native("account", [step("phx_join")]), c.actor)
  end

  test "account operations share one live native connection, preserve order, cap output and never repeat on replay",
       c do
    args =
      native("account", [
        step("save_place", %{
          "place" => %{"name" => "Blue Studio", "arrival_note" => "Private door note"}
        }),
        step("list_places")
      ])

    assert {:ok, %{"steps" => [saved, read], "receipt_id" => id, "replayed" => false} = fresh} =
             run(args, c.actor)

    assert saved["status"] == "ok"
    assert [%{"name" => "Blue Studio"}] = read["result"]["places"]
    refute Jason.encode!(fresh) =~ "Private door note"
    assert [%{name: "Blue Studio"}] = SavedPlaces.list(c.user.id)
    refute Jason.encode!(Repo.get!(Receipt, id).result) =~ "Blue Studio"

    assert {:ok, %{"receipt_id" => ^id, "replayed" => true, "steps" => [_, replay]}} =
             run(args, c.actor)

    refute Map.has_key?(replay, "result")
    assert [_] = SavedPlaces.list(c.user.id)
    assert 0 == Repo.aggregate(AgentBrowser, :count)

    assert {:error, "idempotency_conflict", _} =
             run(Map.put(args, "steps", [step("list_places")]), c.actor)

    args =
      native("account", [
        step("save_place"),
        step("save_place", %{"place" => %{"name" => "Should never run"}})
      ])

    assert {:error, "native_operation_failed",
            %{"steps" => [%{"status" => "error", "result" => %{"code" => "invalid"}}]}} =
             run(args, c.actor)

    assert [_] = SavedPlaces.list(c.user.id)
  end

  test "a host changes a custom field through the normal event channel while another account cannot",
       c do
    args =
      native("event", [
        step("update_owner_field", %{"key" => "project_supply", "value" => "Wood"})
      ])
      |> Map.put("event_id", c.build.id)

    assert {:ok, %{"steps" => [%{"status" => "ok", "result" => projected}]}} = run(args, c.actor)
    refute Map.has_key?(projected, "state")

    assert AutogenesisWeb.BuildChannel.Writes.read_app_state(c.build.id, "internal")[
             "project_supply"
           ] == "Wood"

    denied =
      put_in(args, ["steps"], [
        step("update_owner_field", %{"key" => "project_supply", "value" => "Someone else's edit"})
      ])

    case run(denied, c.other_actor) do
      {:error, "native_join_denied", _} -> :ok
      {:error, "native_operation_failed", %{"steps" => [%{"status" => "error"}]}} -> :ok
    end

    assert AutogenesisWeb.BuildChannel.Writes.read_app_state(c.build.id, "internal")[
             "project_supply"
           ] == "Wood"

    assert 0 == Repo.aggregate(AgentBrowser, :count)
  end

  test "raw app state, credentials, payment details and capability fields are excluded, while a native asset upload can return its scoped link" do
    alias Autogenesis.AgentNative.Projection

    raw = %{
      "token" => "sensitive-device-bearer",
      "state" => %{"dynamic" => "raw state"},
      "members" => [
        %{
          "id" => "guest:device-secret",
          "label" => "Visitor",
          "claim_code" => "a-door-code",
          "checkout_secret" => "sensitive-payment-secret"
        }
      ],
      "code" => "an_admission_code",
      "upload_url" => "https://files.example/upload-designated-object"
    }

    assert Projection.reply("list_members", "ok", raw) == %{
             "members" => [%{"label" => "Visitor"}]
           }

    assert Projection.reply("request_prompt_upload_url", "ok", raw)["upload_url"] ==
             raw["upload_url"]

    refute Map.has_key?(Projection.reply("request_prompt_upload_url", "ok", raw), "token")
  end

  test "full native consent is required on dispatch and replay", c do
    narrow = grant(c.user.id, ["events:write"])
    args = native("account", [step("list_places")])

    assert {:forbidden, "account:act"} =
             Server.handle(
               %{
                 "jsonrpc" => "2.0",
                 "id" => 1,
                 "method" => "tools/call",
                 "params" => %{"name" => "run_native_operation", "arguments" => args}
               },
               narrow
             )

    assert {:error, "insufficient_scope", _} = run(args, %{narrow | scopes: ["account:act"]})

    assert {:error, "insufficient_scope", _} =
             run(args, %{c.actor | user_id: c.other_actor.user_id})

    assert {:ok, _} = run(args, c.actor)

    Repo.delete!(Repo.get!(OAuth.Grant, c.actor.grant_id))

    assert {:error, "insufficient_scope", _} = run(args, c.actor)
    assert 0 == Repo.aggregate(AgentBrowser, :count)
  end
end
