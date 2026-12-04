defmodule Autogenesis.BowlingDepositsTest do
  use ExUnit.Case

  alias Autogenesis.{
    Accounts,
    ActionExecutor,
    Automations,
    EventBrief,
    OpenDecisions,
    Plan,
    Repo,
    Sandbox,
    Templates
  }

  alias Sandbox.Store

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    {:ok, host} = Accounts.register_user(%{email: "bowling-deposits@example.test"})
    template = Templates.get_by_slug("bowling-night")
    {:ok, build} = Sandbox.clone_template_to_build(template, host.id)
    %{build: build, ast: template["ast"], host: host}
  end

  test "a new bowling night asks for RSVPs and makes no payment request, alert or zero-value receipt",
       ctx do
    state = ctx.ast["state"]
    assert state["deposit_amount"] == 0 and state["deposit_due"] == ""
    section = Enum.find(ctx.ast["screens"]["home"]["children"], &(&1["title"] == "Deposits"))
    refute ActionExecutor.condition_true?(section["visible_when"], state)
    facts = EventBrief.assemble(ctx.build, ctx.ast, state, [], 0, Date.utc_today())
    refute facts.pay_button or facts.pay_link or facts.pay_nowhere

    context = %{"build_id" => ctx.build.id, "caller_id" => ctx.host.id, "ast" => ctx.ast}

    for id <- ["record_deposit", "nudge_organiser"] do
      assert {_, []} = ActionExecutor.execute(ctx.ast["actions"][id], state, context)
    end

    assert Autogenesis.Collections.list(ctx.build.id, "deposits") == []
  end

  test "the scheduled worker delivers the real count only while deposits are enabled and unpaid",
       ctx do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    id = ctx.build.id
    [entry] = Store.get_raw(id, "schedules", %{})["entries"]

    run = fn state ->
      Store.put_quiet(id, "app_state", Map.merge(ctx.ast["state"], state))
      due = entry |> Map.delete("at_minute") |> Map.put("every_minutes", 1440)
      Store.put_quiet(id, "schedules", %{"entries" => [due]})
      :ok = Autogenesis.Workers.ScheduleRunner.perform(%Oban.Job{})
      for d <- Repo.all(Autogenesis.Notifications.Delivery), d.build_id == id, do: d.message
    end

    owing = %{"headcount" => 2, "deposit_due" => Date.to_iso8601(Date.add(Date.utc_today(), 2))}
    assert run.(owing) == []
    assert run.(Map.put(owing, "deposit_amount", 10)) == ["Deposits to collect: 2"]

    settled =
      Map.merge(owing, %{
        "deposit_amount" => 10,
        "deposits" => List.duplicate(%{"confirmed" => true}, 2)
      })

    assert run.(settled) == ["Deposits to collect: 2"]
  end

  test "the home discards a cached zero row and tracks the real balance without opening the event",
       ctx do
    id = ctx.build.id
    now = DateTime.utc_now()
    tomorrow = Date.add(DateTime.to_date(now), 1)
    at = DateTime.new!(tomorrow, ~T[10:00:00])

    stale = %{
      "key" => "auto:scheduled:deposit_nudge:" <> DateTime.to_iso8601(at),
      "at" => DateTime.to_iso8601(at),
      "kind" => "page",
      "title" => "0 deposits still outstanding"
    }

    OpenDecisions.remember(id, 0, nil, nil, [], [stale])

    rows = fn ->
      for event <- OpenDecisions.for_user(ctx.host.id), row <- event["coming"], do: row["title"]
    end

    state =
      Map.merge(ctx.ast["state"], %{"headcount" => 3, "deposit_due" => Date.to_iso8601(tomorrow)})

    Store.put_quiet(id, "app_state", state)
    assert rows.() == []
    Store.put_quiet(id, "app_state", Map.put(state, "deposit_amount", 10))
    assert rows.() == ["Deposits to collect: 3"]

    # The next day's run falls on the deadline. The following day is too late.
    assert [%{at: ^at, message: "Deposits to collect: 3"}] =
             Automations.fires_between(id, at, DateTime.add(at, 86400))

    paid =
      Map.merge(state, %{
        "deposit_amount" => 10,
        "deposits" => List.duplicate(%{"confirmed" => true}, 3)
      })

    Store.put_quiet(id, "app_state", paid)
    assert rows.() == []
    assert Plan.page_lines(id, now) == []

    Store.put_quiet(
      id,
      "app_state",
      Map.merge(state, %{"deposit_amount" => 10, "deposit_due" => ""})
    )

    assert rows.() == []
  end
end
