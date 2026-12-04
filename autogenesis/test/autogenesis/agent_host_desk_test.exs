defmodule Autogenesis.AgentHostDeskTest do
  use ExUnit.Case

  alias Autogenesis.{
    Accounts,
    AgentHostDesk,
    Answers,
    Automations,
    Builds,
    Notifications,
    Repo,
    Sandbox
  }

  alias Autogenesis.Notifications.Rule

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    {:ok, host} = Accounts.register_user(%{email: "desk-#{Ecto.UUID.generate()}@example.org"})
    {:ok, other} = Accounts.register_user(%{email: "guest-#{Ecto.UUID.generate()}@example.org"})

    raw =
      Jason.encode!(%{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}},
        "actions" => %{
          "send" => %{"type" => "notify", "to" => "$owner", "message" => "Check the plan"}
        },
        "scheduled_actions" => [
          %{"id" => "check_in", "action_id" => "send", "every_minutes" => 180}
        ],
        "state" => %{}
      })

    {:ok, build} =
      Sandbox.create_build(%{prompt: "Desk", title: "Desk", owner_id: host.id, raw_code: raw})

    Builds.sync_schedules(build.id, raw)

    actor = %{
      user_id: host.id,
      grant_id: System.unique_integer([:positive]),
      scopes: ~w(events:read events:write messages:send)
    }

    %{build: build, actor: actor, other: Map.put(actor, :user_id, other.id)}
  end

  defp call(ctx, name, args, actor \\ nil),
    do: AgentHostDesk.call(name, Map.put(args, "event_id", ctx.build.id), actor || ctx.actor)

  test "human and agent share approved answers; writes require a host and contact scope and replay once",
       c do
    {:ok, manual} = Answers.save(c.build, %{"q" => "Start time?", "a" => "Seven"}, "desk")
    assert {:ok, %{"answers" => answers}} = call(c, "list_saved_answers", %{})
    assert Enum.any?(answers, &(&1["id"] == manual["id"]))

    change = %{
      "idempotency_key" => "new",
      "change" => %{"op" => "save", "question" => "What to bring?", "answer" => "A plate."}
    }

    assert {:error, "forbidden", _} = call(c, "manage_saved_answer", change, c.other)

    assert {:error, "insufficient_scope", _} =
             call(c, "manage_saved_answer", %{change | "idempotency_key" => "without"}, %{
               c.actor
               | scopes: ["events:write"]
             })

    assert {:ok, %{"answer" => %{"id" => id}, "receipt_id" => receipt}} =
             call(c, "manage_saved_answer", change)

    assert {:ok, %{"answer" => %{"id" => ^id}, "receipt_id" => ^receipt}} =
             call(c, "manage_saved_answer", change)

    assert length(Answers.approved(c.build)) == 2
    assert "A plate." == Answers.text_of(c.build, id)

    assert {:ok, _} =
             call(c, "manage_saved_answer", %{
               "idempotency_key" => "remove",
               "change" => %{"op" => "delete", "id" => manual["id"]}
             })

    assert Answers.text_of(c.build, manual["id"]) == nil
  end

  test "a selection in flight cannot deliver an answer the host just changed", c do
    {:ok, item} = Answers.save(c.build, %{"q" => "Parking?", "a" => "Lot A"})
    parent = self()
    old = Application.get_env(:autogenesis, :tool_call_fixture)

    Application.put_env(:autogenesis, :tool_call_fixture, fn "pick_answer", _, _ ->
      send(parent, {:selecting, self()})

      receive do
        :finish -> {:ok, %{"answer_id" => item["id"]}, %{}}
      end
    end)

    on_exit(fn ->
      if old,
        do: Application.put_env(:autogenesis, :tool_call_fixture, old),
        else: Application.delete_env(:autogenesis, :tool_call_fixture)
    end)

    matcher =
      Task.async(fn -> Answers.match(c.build, "chat:park", "Where should we leave the car?") end)

    assert_receive {:selecting, worker}, 2500

    assert {:ok, _} =
             Answers.save(c.build, %{"id" => item["id"], "q" => "Parking?", "a" => "Lot B"})

    send(worker, :finish)
    assert {:ok, "none"} = Task.await(matcher)
    refute Answers.matched(c.build, "chat:park")
  end

  test "published page schedules can be inspected, retimed and removed from either desk", c do
    assert {:ok, %{"automations" => rows}} = call(c, "list_event_automations", %{})
    assert Enum.any?(rows, &(&1["id"] == "check_in"))
    target = %{"kind" => "scheduled", "id" => "check_in"}

    args = %{
      "idempotency_key" => "retime",
      "target" => target,
      "change" => %{
        "op" => "daily",
        "minute" => 615,
        "utc_offset_minutes" => -240,
        "weekdays" => [1, 5]
      }
    }

    assert {:ok, _} = call(c, "update_event_automation", args)
    assert %{"at_minute" => 615, "days" => [1, 5]} = hd(Automations.list(c.build.id)["scheduled"])

    assert {:ok, _} =
             call(c, "delete_event_automation", %{
               "target" => target,
               "idempotency_key" => "remove-check"
             })

    assert Automations.list(c.build.id)["scheduled"] == []
  end

  test "typed alert edits retain rule identity, require a fresh review and cannot cross owners",
       c do
    opts = %{
      "user_id" => c.actor.user_id,
      "build_id" => c.build.id,
      "params" => %{"build_id" => c.build.id, "viewer_id" => c.actor.user_id},
      "topic" => "event",
      "trigger_clauses" => [%{"op" => "gte", "left" => "going", "right" => 2}],
      "shape" => %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 2},
      "display_text" => "2 going"
    }

    assert {:ok, rule, _} = Notifications.find_or_create_rule(opts)
    other_rule = Repo.insert!(Rule.changeset(%Rule{}, %{opts | "user_id" => c.other.user_id}))
    target = %{"kind" => "alert", "id" => rule.id}

    assert {:error, "not_found", _} =
             call(c, "delete_event_automation", %{
               "target" => %{"kind" => "alert", "id" => other_rule.id},
               "idempotency_key" => "other"
             })

    args = %{
      "rule_id" => rule.id,
      "rule" => %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 12}
    }

    assert {:ok, p} = call(c, "preview_event_alert_change", args)

    assert {:ok, _} =
             Notifications.update_rule(rule.id, c.actor.user_id, %{"display_text" => "New label"})

    edit = %{
      "target" => target,
      "idempotency_key" => "stale",
      "change" => %{"op" => "apply_preview", "preview_token" => p["preview_token"]}
    }

    assert {:error, "preview_expired", _} = call(c, "update_event_automation", edit)
    assert {:ok, p} = call(c, "preview_event_alert_change", args)

    edit = %{
      edit
      | "idempotency_key" => "apply",
        "change" => %{"op" => "apply_preview", "preview_token" => p["preview_token"]}
    }

    assert {:ok, %{"rule_id" => id}} = call(c, "update_event_automation", edit)
    assert id == rule.id
    assert Repo.get!(Rule, id).shape["value"] == 12

    assert {:ok, _} =
             call(c, "delete_event_automation", %{
               "target" => target,
               "idempotency_key" => "delete"
             })

    refute Repo.get(Rule, id)
  end
end
