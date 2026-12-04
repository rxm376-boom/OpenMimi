defmodule Autogenesis.AlertCrossingTest do
  @moduledoc """
  EVENT-ALERTS-PLAN §3.1 — an alert fires once per CROSSING — and §7 R1, an
  event alert never publishes the host's facts into the page.

  The defect this closes was invisible in every test that fired a rule once:
  "tell me when 20 are going", once true, fired on every poll and every later
  RSVP for as long as it stayed true. Only a SECOND evaluation shows it.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Notifications, Repo, Sandbox}
  alias Autogenesis.Notifications.{Rule, Trigger}
  alias Autogenesis.Workers.NotificationSweeper

  describe "the decision, pure" do
    @gte [%{"op" => "gte", "left" => "$state.event.going", "right" => 20}]
    @changed [%{"op" => "changed", "left" => "$state.event"}]

    test "true twice fires once" do
      assert {true, true} = Trigger.crossing(@gte, true, false)
      assert {false, true} = Trigger.crossing(@gte, true, true)
    end

    test "true, false, true fires twice — it re-arms" do
      assert {true, true} = Trigger.crossing(@gte, true, false)
      assert {false, false} = Trigger.crossing(@gte, false, true)
      assert {true, true} = Trigger.crossing(@gte, true, false)
    end

    test "a changed rule is already an edge, so every new hash fires" do
      assert {true, true} = Trigger.crossing(@changed, true, true)
      assert {false, false} = Trigger.crossing(@changed, false, true)
    end

    test "a nil stored value reads as not matched, so a fresh rule can fire" do
      assert {true, true} = Trigger.crossing(@gte, true, nil)
    end

    test "a re-anchored baseline is armed again after it fires" do
      assert Trigger.matched_after_fire(%{baseline: %{"pct" => 10}}, true) == false
      assert Trigger.matched_after_fire(%{baseline: nil}, true) == true
      assert Trigger.matched_after_fire(%{}, false) == false
    end
  end

  describe "has" do
    test "a list contains a value, ignoring case and spaces" do
      clause = [%{"op" => "has", "left" => "$state.event.answered_names", "right" => " sam "}]
      state = %{"event" => %{"answered_names" => ["Priya", "Sam"]}}

      assert Trigger.fires?(clause, "and", state)
      refute Trigger.fires?(clause, "and", %{"event" => %{"answered_names" => ["Samantha"]}})
      refute Trigger.fires?(clause, "and", %{"event" => %{"answered_names" => nil}})
    end

    test "it validates as text-on-the-right only" do
      assert :ok = Trigger.validate_clauses([%{"op" => "has", "left" => "$state.event.x", "right" => "ice"}])
      assert {:error, _} = Trigger.validate_clauses([%{"op" => "has", "left" => "$state.event.x", "right" => 3}])
    end
  end

  test "both lanes make the one decision" do
    # The poll/push lane and the managed-topic lane are separate modules; the
    # only thing keeping them agreed is that both call the same function.
    for path <- ~w(lib/autogenesis/workers/notification_sweeper.ex lib/autogenesis/topics/rule_evaluator.ex) do
      assert Autogenesis.SourceText.read!(path) =~ "Trigger.crossing(", "#{path} decides firing on its own"
    end
  end

  describe "the event lane, against the database" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
      :ok
    end

    @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

    defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

    defp host_and_event do
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "crossing-#{unique()}@example.com"})

      {:ok, build} =
        Sandbox.create_build(%{prompt: "p", raw_code: @ast, owner_id: owner.id, title: "Crossing"})

      {owner, build}
    end

    # `going >= 0` is true on an event nobody has answered, so the condition
    # holds from the first look — exactly the case that used to repeat.
    defp always_true_rule(owner, build) do
      {:ok, rule, :created} =
        Notifications.find_or_create_rule(%{
          "user_id" => owner.id,
          "build_id" => build.id,
          "topic" => "event",
          "params" => %{"build_id" => build.id, "viewer_id" => owner.id},
          "trigger_clauses" => [%{"op" => "gte", "left" => "$state.event.going", "right" => 0}],
          "trigger_combinator" => "and",
          "target_state_key" => "event",
          "poll_interval_minutes" => 15,
          "display_text" => "When anyone is going",
          "message_template" => "${going} going"
        })

      rule
    end

    defp fires(rule_id) do
      Repo.aggregate(from(d in Notifications.Delivery, where: d.rule_id == ^rule_id), :count)
    end

    test "a condition that stays true is told once, then re-arms when it stops" do
      {owner, build} = host_and_event()
      rule = always_true_rule(owner, build)

      NotificationSweeper.sweep_build(build.id)
      NotificationSweeper.sweep_build(build.id)
      assert fires(rule.id) == 1
      assert Repo.get!(Rule, rule.id).last_matched == true

      # It stops being true: nothing is sent, and the rule is armed again.
      Repo.update_all(from(r in Rule, where: r.id == ^rule.id),
        set: [trigger_clauses: [%{"op" => "gte", "left" => "$state.event.going", "right" => 1000}]]
      )

      NotificationSweeper.sweep_build(build.id)
      assert fires(rule.id) == 1
      assert Repo.get!(Rule, rule.id).last_matched == false

      # And true again is a new crossing.
      Repo.update_all(from(r in Rule, where: r.id == ^rule.id),
        set: [trigger_clauses: [%{"op" => "gte", "left" => "$state.event.going", "right" => 0}]]
      )

      NotificationSweeper.sweep_build(build.id)
      assert fires(rule.id) == 2
    end

    test "a rule the other lane already saw as true does not fire again" do
      # The stored crossing is the only thing the lanes share; a row that says
      # "already matched" must hold the push lane back.
      {owner, build} = host_and_event()
      rule = always_true_rule(owner, build)
      Repo.update_all(from(r in Rule, where: r.id == ^rule.id), set: [last_matched: true])

      NotificationSweeper.sweep_build(build.id)
      assert fires(rule.id) == 0
    end

    test "an edit that moves the line is not news on the very next look" do
      # Lowering a threshold the event already meets, with no preview to say
      # so, must not push the host about the thing they just typed.
      {owner, build} = host_and_event()
      rule = always_true_rule(owner, build)

      new_line = [%{"op" => "gte", "left" => "$state.event.going", "right" => -1}]
      assert {:ok, updated} = Notifications.update_rule(rule.id, owner.id, %{"trigger_clauses" => new_line})
      assert updated.last_matched == true

      NotificationSweeper.sweep_build(build.id)
      assert fires(rule.id) == 0

      # Same line again: nothing to re-arm.
      Repo.update_all(from(r in Rule, where: r.id == ^rule.id), set: [last_matched: false])
      assert {:ok, same} = Notifications.update_rule(rule.id, owner.id, %{"trigger_clauses" => new_line})
      assert same.last_matched == false
    end

    test "a test-fire leaves the crossing where it was" do
      {owner, build} = host_and_event()
      rule = always_true_rule(owner, build)

      assert :ok = Autogenesis.Topics.RuleEvaluator.manual_fire(Repo.get!(Rule, rule.id))
      assert fires(rule.id) == 1
      assert Repo.get!(Rule, rule.id).last_matched == false

      # WALK-LOG journey 4: a test is delivered, but it is not a firing – it
      # neither counts nor logs as one, so Activity shows it once, as a test.
      assert (Repo.get!(Rule, rule.id).fire_count || 0) == 0

      kinds =
        Repo.all(from(e in Autogenesis.AutomationLog.Event, where: e.rule_id == ^rule.id, select: e.kind))

      assert "run_now" in kinds
      refute "rule_fire" in kinds
    end

    # WALK-LOG journey 4: Test on "…, close RSVPs" closed them, with alerts
    # allowed to act. A Test sends; it never changes the event.
    test "a test-fire of an alert that closes RSVPs leaves them open" do
      {owner, build} = host_and_event()
      rule = always_true_rule(owner, build)

      {:ok, _} =
        Repo.update(Ecto.Changeset.change(rule, on_fire_actions: [%{"type" => "event_action", "verb" => "rsvp_close"}]))

      {:ok, _} = Autogenesis.Manager.set(build, %{"act" => %{"on" => true, "alerts" => true}})

      assert :ok = Autogenesis.Topics.RuleEvaluator.manual_fire(Repo.get!(Rule, rule.id))
      assert fires(rule.id) == 1
      refute Sandbox.get_build!(build.id).rsvp_closed == true

      [line] = build.id |> Autogenesis.Running.log(10) |> Enum.map(& &1["summary"])
      assert line == "Test – When anyone is going (RSVPs left as they were)"
    end

    test "firing never writes the host's facts into the page" do
      # §7 R1: the fact map carries who has not answered and what people need.
      # Written into shared state it went to every guest's socket.
      {owner, build} = host_and_event()
      rule = always_true_rule(owner, build)

      NotificationSweeper.sweep_build(build.id)
      assert fires(rule.id) == 1

      state = Sandbox.Store.get_raw(build.id, "app_state", %{}) || %{}
      refute Map.has_key?(state, "event")
    end
  end
end
