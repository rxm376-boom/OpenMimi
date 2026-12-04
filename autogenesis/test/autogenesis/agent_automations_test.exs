defmodule Autogenesis.AgentAutomationsTest do
  use ExUnit.Case
  import Ecto.Query
  alias Autogenesis.{Accounts, AgentAutomations, Intents, Jobs, Repo, Sandbox}
  alias Autogenesis.AgentAutomations.Reminder
  alias Autogenesis.MCP.OAuth
  alias Autogenesis.Notifications.{Delivery, Rule}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    client = "automation-test"
    old = Application.get_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      client => %{"name" => "Test", "redirect_uris" => ["https://example.org/callback"]}
    })

    on_exit(fn ->
      if old,
        do: Application.put_env(:autogenesis, :mcp_oauth_clients, old),
        else: Application.delete_env(:autogenesis, :mcp_oauth_clients)
    end)

    {:ok, owner} = Accounts.register_user(%{email: "host-#{Ecto.UUID.generate()}@example.org"})
    {:ok, driver} = Accounts.register_user(%{email: "driver-#{Ecto.UUID.generate()}@example.org"})
    now = DateTime.utc_now(:second)
    scopes = ~w(events:write messages:send)

    grant =
      Repo.insert!(%OAuth.Grant{
        user_id: owner.id,
        client_id: client,
        scopes: scopes,
        resource: OAuth.resource(),
        redirect_uri: "https://example.org/callback",
        challenge: "fixture",
        code_expires_at: now,
        expires_at: DateTime.add(now, 3600),
        access_hash: :crypto.strong_rand_bytes(32)
      })

    {:ok, actor} = OAuth.active_actor(grant.id)

    spec = %{
      "id" => "pickup",
      "schedule" => %{
        "id" => "pickup",
        "action_id" => "notify_driver",
        "at_minute" => 450,
        "only_if" => "$state.driver.member_id"
      },
      "action" => %{
        "type" => "notify",
        "to" => "$state.driver.member_id",
        "message" => "Pickup at $state.destination"
      }
    }

    ast = %{
      "initial_screen" => "main",
      "screens" => %{"main" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}},
      "suggested_reminders" => [spec],
      "actions" => %{},
      "state" => %{}
    }

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "Carpool",
        raw_code: Jason.encode!(ast),
        owner_id: owner.id,
        title: "Carpool"
      })

    Sandbox.add_member(build, driver.id, "invite")
    %{build: build, driver: driver, actor: actor, grant: grant, ast: ast}
  end

  defp preview(c, args, actor \\ nil),
    do:
      AgentAutomations.call(
        "preview_automation",
        Map.put(args, "event_id", c.build.id),
        actor || c.actor
      )

  defp activate(c, p, key \\ "approved") do
    AgentAutomations.call(
      "activate_automation",
      %{
        "event_id" => c.build.id,
        "preview_token" => p["preview_token"],
        "idempotency_key" => key
      },
      c.actor
    )
  end

  test "a personal agent opts the host in and exactly one current driver is notified at local 07:30",
       c do
    Sandbox.Store.put(c.build.id, "app_state", %{
      "driver" => %{"member_id" => c.driver.id},
      "destination" => "camp"
    })

    Sandbox.Store.put(c.build.id, "owner_tz", %{"minutes" => -300})
    at = ~U[2027-03-08 12:30:00Z]

    none = fn ->
      Repo.aggregate(from(d in Delivery, where: d.build_id == ^c.build.id), :count) == 0
    end

    Reminder.sweep(at)
    assert none.()

    assert {:error, "insufficient_scope", _} =
             preview(c, %{"reminder_id" => "pickup"}, %{c.actor | scopes: ["events:write"]})

    assert {:ok,
            %{"audience" => "$state.driver.member_id", "schedule" => %{"at_minute" => 450}} = p} =
             preview(c, %{"reminder_id" => "pickup"})

    assert {:ok, %{"job_id" => "agent-reminder:pickup"} = first} = activate(c, p)
    assert {:ok, ^first} = activate(c, p)

    assert {:ok, "on"} = Jobs.set(c.build, "agent-reminder:pickup", "off", c.actor.user_id)
    Reminder.sweep(at)
    assert none.()
    assert {:ok, "off"} = Jobs.set(c.build, "agent-reminder:pickup", "on", c.actor.user_id)
    Reminder.sweep(DateTime.add(at, -300))
    assert none.()
    Reminder.sweep(at)
    Reminder.sweep(DateTime.add(at, 300))
    assert [row] = Repo.all(from d in Delivery, where: d.build_id == ^c.build.id)
    assert row.user_id == c.driver.id
    assert row.message =~ "camp"

    Repo.update!(
      Ecto.Changeset.change(c.grant, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert :error = OAuth.active_actor(c.grant.id)
    # Vary the pickup for each simulated day. The real-time duplicate-send
    # guard still sees these consecutive sweeps only milliseconds apart.
    set_stop = fn name ->
      Sandbox.Store.put(c.build.id, "app_state", %{
        "driver" => %{"member_id" => c.driver.id},
        "destination" => name
      })
    end

    set_stop.("station")
    Reminder.sweep(DateTime.add(at, 1, :day))
    Repo.delete!(c.grant)
    set_stop.("museum")
    Reminder.sweep(DateTime.add(at, 2, :day))
    assert Repo.aggregate(from(d in Delivery, where: d.build_id == ^c.build.id), :count) == 3

    Sandbox.remove_collaborator(c.build.id, c.driver.id)
    Reminder.sweep(DateTime.add(at, 3, :day))
    assert Repo.aggregate(from(d in Delivery, where: d.build_id == ^c.build.id), :count) == 3
  end

  test "a host can inspect and activate a suggested reminder entirely in the native jobs desk",
       c do
    owner = c.actor.user_id
    [proposal] = Reminder.running_rows(c.build, owner)
    assert proposal.enabled == false
    assert proposal.detail =~ "Pickup at"
    assert proposal.cadence =~ "07:30"

    Repo.delete!(c.grant)
    assert {:error, _} = Reminder.set_enabled(c.build, proposal.id, true, c.driver.id)
    assert {:ok, "off"} = Jobs.set(c.build, proposal.id, "on", owner)
    [row] = Repo.all(Reminder)
    assert row.approved_by_id == owner
    assert row.grant_id == nil
    assert row.enabled
    assert {:ok, "on"} = Jobs.set(c.build, "agent-reminder:pickup", "off", owner)
    assert {:ok, "off"} = Jobs.set(c.build, "agent-reminder:pickup", "on", owner)

    [spec] = c.ast["suggested_reminders"]

    ast =
      Map.put(c.ast, "suggested_reminders", [put_in(spec, ["action", "message"], "New words")])

    build = c.build |> Ecto.Changeset.change(raw_code: Jason.encode!(ast)) |> Repo.update!()
    assert {:error, _} = Jobs.set(build, proposal.id, "on", owner)
    [changed] = Reminder.running_rows(build, owner)
    refute changed.enabled
    assert changed.id != proposal.id
    assert {:ok, "off"} = Jobs.set(build, changed.id, "on", owner)
    assert Repo.aggregate(Reminder, :count) == 1
  end

  test "a named event zone follows DST and overrides the host's captured device offset", c do
    Sandbox.Store.put(c.build.id, "owner_tz", %{"minutes" => 330})
    build = %{c.build | time_zone: "America/New_York"}
    schedule = %{"at_minute" => 450}
    clock = &Autogenesis.Workers.ScheduleRunner.reminder_clock(schedule, nil, build, &1)
    assert {true, -300} = clock.(~U[2027-01-08 12:30:00Z])
    assert {true, -240} = clock.(~U[2027-07-08 11:30:00Z])
    assert {false, -240} = clock.(~U[2027-07-08 11:25:00Z])
  end

  test "a host can resume a personal alert without granting permission to message guests", c do
    actor = %{c.actor | scopes: ["events:write"]}
    rule = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 2}
    assert {:ok, preview} = preview(c, %{"rule" => rule}, actor)
    assert {:ok, %{"job_id" => job}} = activate(c, preview)

    for position <- ["off", "on"] do
      args = %{
        "event_id" => c.build.id,
        "job_id" => job,
        "position" => position,
        "idempotency_key" => position
      }

      assert {:ok, %{"position" => ^position}} =
               Autogenesis.AgentEvents.call("set_host_job", args, actor)
    end
  end

  test "a delegated host uses the same reminder switch, with messaging authority checked on approval",
       c do
    [proposal] = Reminder.running_rows(c.build, c.actor.user_id)

    params = %{
      "event_id" => c.build.id,
      "job_id" => proposal.id,
      "position" => "on",
      "idempotency_key" => "turn-on"
    }

    limited = %{c.actor | scopes: ["events:write"]}

    assert {:error, "insufficient_scope", _} =
             Autogenesis.AgentEvents.call("set_host_job", params, limited)

    refute Repo.exists?(Reminder)

    assert {:ok, %{"previous" => "off"}} =
             Autogenesis.AgentEvents.call(
               "set_host_job",
               %{params | "idempotency_key" => "allow"},
               c.actor
             )

    assert [approved] = Reminder.running_rows(c.build, c.actor.user_id)
    assert approved.enabled
    assert {:ok, "on"} = Jobs.set(c.build, approved.id, "off", c.actor.user_id)
  end

  test "a changed suggestion, injected recipient, or private host role cannot reuse a preview",
       c do
    assert {:error, "forbidden", _} =
             preview(c, %{"reminder_id" => "pickup"}, %{c.actor | user_id: c.driver.id})

    assert {:error, "invalid_arguments", _} =
             preview(c, %{"reminder_id" => "pickup", "to" => c.driver.id})

    assert {:error, "invalid_arguments", _} =
             preview(c, %{"reminder_id" => "pickup", "rule" => %{"kind" => "count"}})

    {:ok, p} = preview(c, %{"reminder_id" => "pickup"})
    [spec] = c.ast["suggested_reminders"]

    ast =
      Map.put(c.ast, "suggested_reminders", [put_in(spec, ["action", "message"], "Different")])

    c.build |> Ecto.Changeset.change(raw_code: Jason.encode!(ast)) |> Repo.update!()
    assert {:error, "preview_expired", _} = activate(c, p)
    assert Repo.aggregate(Reminder, :count) == 0
  end

  test "fact alert guest words are previewed and held once after the approving agent disconnects",
       c do
    shape = %{
      "kind" => "count",
      "fact" => "going",
      "op" => "gte",
      "value" => 2,
      "tell_everyone" => "We have two players."
    }

    assert {:error, "insufficient_scope", _} =
             preview(c, %{"rule" => shape}, %{c.actor | scopes: ["events:write"]})

    assert {:ok,
            %{"guest_words" => "We have two players.", "guest_minimum_hold_minutes" => 60} = p} =
             preview(c, %{"rule" => shape})

    assert {:ok, %{"rule_id" => id}} = activate(c, p)
    rule = Repo.get!(Rule, id)
    refute Enum.any?(rule.on_fire_actions, &(&1["type"] == "notify_all"))
    assert {:ok, _} = AgentAutomations.for_fire(rule, true)
    assert [] = Intents.held(c.build.id)
    Repo.delete!(c.grant)
    assert :error = OAuth.active_actor(c.grant.id)
    assert Repo.get(Rule, id)
    assert {:ok, _} = AgentAutomations.for_fire(rule, false)
    assert {:ok, _} = AgentAutomations.for_fire(rule, false)
    assert [intent] = Intents.held(c.build.id)
    assert intent.words == "We have two players."
    assert DateTime.diff(intent.due_at, DateTime.utc_now(), :second) >= 3598
    assert {:ok, _} = Autogenesis.Notifications.set_rule_enabled(id, rule.user_id, false)
    assert :skip = AgentAutomations.for_fire(rule, false)
    assert {:ok, _} = Autogenesis.Notifications.set_rule_enabled(id, rule.user_id, true)
    moved = c.build |> Ecto.Changeset.change(owner_id: c.driver.id) |> Repo.update!()
    refute Sandbox.host?(moved, rule.user_id)
    assert :skip = AgentAutomations.for_fire(rule, false)
  end
end
