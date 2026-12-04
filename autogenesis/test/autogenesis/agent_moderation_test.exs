defmodule Autogenesis.AgentModerationTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Autogenesis.{Accounts, BuildMessages, Memories, MemoryApprovals, Repo, Sandbox, Screening}
  alias Autogenesis.MCP.Server
  alias Autogenesis.Screening.Check

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    owner = account!()
    guest = account!()

    {:ok, build} =
      Sandbox.create_build(%{
        owner_id: owner.id,
        title: "Supper",
        prompt: "Supper",
        raw_code:
          Jason.encode!(%{
            "screens" => %{"home" => %{"type" => "Page", "children" => []}},
            "memories" => %{"source" => "photos", "media" => "image_url"},
            "state" => %{"photos" => []},
            "actions" => %{}
          })
      })

    %{
      build: build,
      owner: owner,
      guest: guest,
      actor: %{user_id: owner.id, grant_id: owner.id, scopes: ["events:moderate"]}
    }
  end

  defp account! do
    {:ok, user} =
      Accounts.register_user(%{email: "moderation-#{Ecto.UUID.generate()}@example.org"})

    user
  end

  defp call(name, build, actor, fields \\ %{}) do
    Server.handle(
      %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/call",
        "params" => %{"name" => name, "arguments" => Map.put(fields, "event_id", build.id)}
      },
      actor
    )
  end

  defp change(build, actor, field, value) do
    assert {:reply, %{result: %{isError: false, structuredContent: %{"policy" => policy}}}} =
             call("set_moderation_policy", build, actor, %{
               field => value,
               "idempotency_key" => Ecto.UUID.generate()
             })

    policy
  end

  defp rows(build, actor) do
    assert {:reply, %{result: %{isError: false, structuredContent: %{"submissions" => rows}}}} =
             call("list_moderation", build, actor)

    rows
  end

  test "independent review persists the native host decision; personal agent and human can use the same queue",
       c do
    assert {:forbidden, "events:moderate"} =
             call("list_moderation", c.build, %{c.actor | scopes: ["events:write"]})

    assert {:reply, %{result: %{isError: true}}} =
             call("list_moderation", c.build, %{c.actor | user_id: c.guest.id})

    assert change(c.build, c.actor, "position", "ask")["position"] == "ask"

    assert change(c.build, c.actor, "rules", "Use the posted agenda")["rules"] ==
             "Use the posted agenda"

    tester = self()

    Application.put_env(:autogenesis, :tool_call_fixture, fn _tool, system, _content, _opts ->
      send(tester, {:screened, system})

      {:ok, %{"okay" => false, "category" => "house_rule", "description" => "Outside the agenda"},
       %{input_tokens: 1, output_tokens: 1}}
    end)

    on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

    guest_key = "guest:" <> Ecto.UUID.generate()

    {:ok, msg} =
      BuildMessages.create(c.build.id, {:participant, guest_key, "Sam"}, "Agenda question")

    Screening.deliver_after_check(c.build.id, msg)
    assert_received {:screened, system}
    assert system =~ "Use the posted agenda"
    assert [row] = rows(c.build, c.actor)
    refute Jason.encode!(row) =~ guest_key
    assert row["evidence"] == "Agenda question"

    args = %{
      "submission_id" => row["submission_id"],
      "decision" => "remove",
      "idempotency_key" => Ecto.UUID.generate()
    }

    assert {:reply, %{result: %{isError: false}}} =
             call("review_submission", c.build, c.actor, args)

    assert Repo.one!(from s in Check, where: s.build_id == ^c.build.id, select: s.outcome) ==
             "removed"

    check = Repo.get_by!(Check, build_id: c.build.id)
    assert {:error, :changed} = Screening.decide(c.build, check.id, "keep", c.owner.id, :waiting)
    assert [] = rows(c.build, c.actor)

    assert {:reply, %{result: %{isError: false}}} =
             call("review_submission", c.build, c.actor, args)

    assert {:reply, %{result: %{isError: true}}} =
             call(
               "review_submission",
               c.build,
               c.actor,
               Map.put(args, "idempotency_key", Ecto.UUID.generate())
             )
  end

  test "Mimi can hold a message with no session open and the host's agent can undo the decision",
       c do
    assert change(c.build, c.actor, "position", "handle")["position"] == "handle"

    Application.put_env(:autogenesis, :screening_judge, fn _, _, _ ->
      {:ok, %{"okay" => false, "category" => "house_rule", "description" => "Outside the agenda"},
       %{input_tokens: 1, output_tokens: 1}}
    end)

    on_exit(fn -> Application.delete_env(:autogenesis, :screening_judge) end)
    {:ok, message} = BuildMessages.create(c.build.id, c.guest.id, "What about the other topic?")
    Screening.deliver_after_check(c.build.id, message)
    assert Repo.get!(BuildMessages.Message, message.id).held_at
    assert [] = rows(c.build, c.actor)

    assert {:reply, %{result: %{isError: false, structuredContent: %{"submissions" => [item]}}}} =
             call("list_moderation", c.build, c.actor, %{"view" => "recent"})

    assert [%{"value" => "keep"}] = item["options"]

    assert {:reply, %{result: %{isError: false}}} =
             call("review_submission", c.build, c.actor, %{
               "submission_id" => item["submission_id"],
               "decision" => "keep",
               "idempotency_key" => Ecto.UUID.generate()
             })

    refute Repo.get!(BuildMessages.Message, message.id).held_at

    assert {:reply, %{result: %{structuredContent: %{"submissions" => []}}}} =
             call("list_moderation", c.build, c.actor, %{"view" => "recent"})
  end

  test "a host can moderate the same album through their agent, including a photo the host contributed",
       c do
    assert change(c.build, c.actor, "photo_approval", true)["photo_approval"]
    assert change(c.build, c.actor, "blur", true)["blur"]

    {:ok, _} =
      Sandbox.Store.put(c.build.id, "app_state", %{
        "photos" => [
          %{
            "id" => "other",
            "image_url" => "https://example.org/dinner.jpg",
            "created_by" => to_string(c.guest.id)
          },
          %{
            "id" => "self",
            "image_url" => "https://example.org/table.jpg",
            "created_by" => to_string(c.owner.id)
          }
        ]
      })

    assert length(Memories.pending(Sandbox.get_build!(c.build.id))) == 2
    available = rows(c.build, c.actor)

    assert Enum.sort(Enum.map(available, & &1["image"])) ==
             ["https://example.org/dinner.jpg", "https://example.org/table.jpg"]

    row = Enum.find(available, &(&1["image"] == "https://example.org/dinner.jpg"))
    own = Enum.find(available, &(&1["image"] == "https://example.org/table.jpg"))

    assert {:reply, %{result: %{isError: false}}} =
             call("review_submission", c.build, c.actor, %{
               "submission_id" => row["submission_id"],
               "decision" => "show",
               "idempotency_key" => Ecto.UUID.generate()
             })

    assert MemoryApprovals.state_of(c.build.id, "other") == "approved"
    refute MemoryApprovals.state_of(c.build.id, "self") == "approved"

    assert {:reply, %{result: %{structuredContent: %{"submissions" => [approved]}}}} =
             call("list_moderation", c.build, c.actor, %{"view" => "album"})

    assert [%{"value" => "hide"}] = approved["options"]

    assert {:reply, %{result: %{isError: false}}} =
             call("review_submission", c.build, c.actor, %{
               "submission_id" => approved["submission_id"],
               "decision" => "hide",
               "idempotency_key" => Ecto.UUID.generate()
             })

    assert MemoryApprovals.state_of(c.build.id, "other") == "hidden"

    assert {:reply, %{result: %{isError: false}}} =
             call("review_submission", c.build, c.actor, %{
               "submission_id" => own["submission_id"],
               "decision" => "show",
               "idempotency_key" => Ecto.UUID.generate()
             })

    assert MemoryApprovals.state_of(c.build.id, "self") == "approved"
  end
end
