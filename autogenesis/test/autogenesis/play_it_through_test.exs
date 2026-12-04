defmodule Autogenesis.PlayItThroughTest do
  @moduledoc """
  PLAY-IT-THROUGH-PLAN (Sep 21 2026): "How your event runs" – the replay of
  every send and every phase. What it must never do is disagree with what
  actually goes out, so most of these pin it to the thing it reads.
  """
  use ExUnit.Case

  alias Autogenesis.{ExampleCrowd, Intents, Jobs, Notifications, PagePhase, Plan, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "run-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw =
      ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[) <>
        ~s({"type":"Section","nid":"s1","title":"Coming?","children":[{"type":"Rsvp","title":"In?"}]}]},) <>
        ~s("after":{"type":"Page","children":[) <>
        ~s({"type":"Section","nid":"s2","role":"memories","title":"Photos","children":[{"type":"PhotoGallery"}]}]}}})

    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Friendsgiving", icon: "🦃"})
    # A FIXED noon (UX-AUDIT-2): the sweeper's pieces are slot-timed.
    today = Date.utc_today()
    now = DateTime.new!(today, ~T[12:00:00], "Etc/UTC")
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", today |> Date.add(10) |> Date.to_iso8601())
    build = Sandbox.get_build!(build.id)
    facts = Autogenesis.EventBrief.build(build.id, today: today)
    jobs = Jobs.list(build, owner.id)

    %{build: build, owner: owner, now: now, today: today, facts: facts, jobs: jobs}
  end

  test "the run carries every line Coming up would show, with the same keys", ctx do
    %{"dated" => dated} = Plan.coming(ctx.build, ctx.facts, ctx.jobs, now: ctx.now)
    run = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now)

    assert run["available"]
    keys = MapSet.new(run["items"], & &1["key"])
    assert dated != []

    for l <- dated do
      assert MapSet.member?(keys, l["key"]), "#{l["key"]} is in Coming up but not in the run"
    end

    # And past the desk's fortnight: the wrap is 11 days out, the replay goes on.
    assert Enum.any?(run["items"], &String.starts_with?(&1["key"] || "", "arc:wrap:"))
  end

  test "the phase band is what the page is laid out by, day by day", ctx do
    run = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now)

    for %{"phase" => p, "from" => from, "to" => to} <- run["phases"],
        d <- Date.range(Date.from_iso8601!(from), Date.from_iso8601!(to)) do
      assert PagePhase.page_for(ctx.build, today: d) == p
    end

    assert Enum.map(run["phases"], & &1["phase"]) |> Enum.uniq() |> Enum.take(1) == ["before"]
    assert "after" in Enum.map(run["phases"], & &1["phase"])
    # A phase change is a moment on the page's own lane, and sends nothing.
    assert Enum.any?(run["items"], &(&1["lane"] == "page" and &1["phase"] == "after"))
  end

  # COMPONENT-CONTRACT-PLAN §1: two pages – the day itself is Before – and
  # one when the event has no Memories page to switch to. (The host's switch
  # is gone, Sep 25 2026.)
  test "the replay has the two pages, and one when there is no Memories page", ctx do
    build = ctx.build
    run = Plan.run(build, ctx.facts, ctx.jobs, now: ctx.now)
    assert Enum.map(run["phases"], & &1["phase"]) == ["before", "after"]
    assert run["tabs"] == ["before", "after"]
    assert run["totals"]["phases"] == 2

    plans_only = Jason.encode!(Map.update!(Jason.decode!(build.raw_code), "screens", &Map.delete(&1, "after")))
    {:ok, _} = build |> Ecto.Changeset.change(raw_code: plans_only) |> Repo.update()
    off = Plan.run(Sandbox.get_build!(ctx.build.id), ctx.facts, ctx.jobs, now: ctx.now)
    assert off["tabs"] == ["before"]
    assert off["totals"]["phases"] == 0
    assert Enum.map(off["phases"], & &1["phase"]) == ["before"]
  end

  test "a guest's line looks the way the push that goes out is worded", ctx do
    run = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now)
    d1 = Enum.find(run["items"], &String.starts_with?(&1["key"] || "", "arc:d1:"))

    # Signed by the event, the whole sentence as the body.
    assert %{"push" => %{"title" => "Friendsgiving", "body" => body}, "email" => %{"subject" => subject}} = d1["looks"]
    assert String.starts_with?(body, d1["words"])
    assert subject == Notifications.email_subject(body, "Friendsgiving", body)
    # Never the push's title twice, never the whole body (walk, Journey 14).
    assert String.starts_with?(subject, "Friendsgiving – ")

    # And the host gets their own heads-up at the same moment.
    assert Enum.any?(run["items"], &(&1["key"] == "you:" <> d1["key"] and &1["lane"] == "you"))
  end

  test "push_face is the sender's rule: a distinct display text titles it, no web address survives" do
    assert Notifications.push_face("Same", "Same", "Party") == %{"title" => "Party", "body" => "Same"}
    assert Notifications.push_face(nil, "Hi", nil) == %{"title" => "Mimi", "body" => "Hi"}
    assert Notifications.push_face("Heads up", "Go to https://x.test now", "Party")["body"] == "Go to now"
    assert Notifications.email_subject("Tomorrow", nil) == "Mimi: Tomorrow"
    assert Notifications.email_subject(nil, "Party") == "Party – an update"
    assert Notifications.email_subject("Party", "Party", "Sam is coming to Party") == "Party – Sam is coming to Party"
    long = String.duplicate("word ", 30) <> "
Hi, I'm Mimi"
    assert Notifications.email_subject(long, "Party", long) =~ ~r/^Party – (word ){12,}word…$/
  end

  test "the example crowd is the same every time and names nobody", ctx do
    a = ExampleCrowd.for(ctx.build, ctx.facts)
    assert a == ExampleCrowd.for(ctx.build, ctx.facts)
    assert a.yes + a.maybes + a.nos + a.silent == a.size
    refute Map.has_key?(a, :names)
    assert ExampleCrowd.day_reaching(a, a.yes + 1) == nil
    assert is_integer(ExampleCrowd.day_reaching(a, 1))
  end

  test "changed since you last looked: nothing the first time, then the words the host changed", ctx do
    first = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now, user_id: ctx.owner.id, remember: true)
    refute Enum.any?(first["items"], &is_binary(&1["changed"]))

    d7 = Enum.find(first["items"], &String.starts_with?(&1["key"] || "", "arc:d7:"))
    {:ok, _} = Intents.edit(ctx.build, d7["key"], "A week to go – bring a dish!", %{job: "arc", title: d7["title"]}, ctx.owner.id)

    again = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now, user_id: ctx.owner.id, remember: true)
    assert %{"changed" => "New words"} = Enum.find(again["items"], &(&1["key"] == d7["key"]))

    # Looked at now, so the next open is quiet again.
    third = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now, user_id: ctx.owner.id, remember: true)
    refute Enum.any?(third["items"], &is_binary(&1["changed"]))
  end

  test "Nothing else needs you only when it is true", ctx do
    run = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now, needs: 0)
    # What MIGHT be asked is counted apart and never spoils the calm.
    assert run["calm"]
    assert run["asks"] == 0
    assert run["maybe_asks"] == Enum.count(run["items"], &(&1["state"] == "example" and &1["lane"] == "you"))

    busy = Plan.run(ctx.build, ctx.facts, ctx.jobs, now: ctx.now, needs: 2)
    refute busy["calm"]
    assert busy["asks"] == 2
  end

  test "an example's words keep Mimi's capital", ctx do
    # The waitlist job exists only where there is a cap (WALK-LOG journey 3).
    build = ctx.build |> Ecto.Changeset.change(capacity: 12) |> Autogenesis.Repo.update!()
    ctx = %{ctx | build: build}
    {:ok, _} = Jobs.set(ctx.build, "watch:waitlist", "ask", ctx.owner.id)
    run = Plan.run(ctx.build, ctx.facts, Jobs.list(ctx.build, ctx.owner.id), now: ctx.now)

    for i <- run["items"], i["state"] == "example", i["lane"] == "you" do
      refute i["looks"]["push"]["body"] =~ "mimi", "lowercased: #{i["looks"]["push"]["body"]}"
    end
  end

  test "a date still being picked replays against an example day", ctx do
    {:ok, _} = Sandbox.set_lifecycle(ctx.build.id, "tbd", nil)
    build = Sandbox.get_build!(ctx.build.id)
    run = Plan.run(build, ctx.facts, ctx.jobs, now: ctx.now)

    assert run["available"]
    assert run["example_date"] == true
    assert run["event_day"] == ctx.today |> Date.add(21) |> Date.to_iso8601()
  end

  test "the page's own daily schedule is placed at its times, in the owner's clock", ctx do
    Sandbox.Store.put(ctx.build.id, "schedules", %{
      "entries" => [%{"id" => "a1", "action_id" => "nudge", "at_minute" => 9 * 60, "tz_offset" => 60, "days" => [1, 2, 3, 4, 5, 6, 7]}]
    })

    from = ctx.now
    to = DateTime.add(from, 3 * 86_400, :second)
    fires = Autogenesis.Automations.fires_between(ctx.build.id, from, to)

    assert length(fires) == 3
    # 09:00 at UTC+1 is 08:00 UTC.
    assert Enum.all?(fires, &(&1.at.hour == 8 and &1.at.minute == 0))
  end

  # Walk, Journey 35: the Meal Train's morning check showed the host
  # "$state.soon_open_count of the next seven days still have nobody cooking."
  test "a scheduled message that reads the page is shown filled in, as it would go", ctx do
    ast = %{
      "state" => %{"days" => [%{"open" => true}, %{"open" => true}, %{"open" => false}]},
      "derived_keys" => %{"open_count" => %{"from" => "array_count", "source" => "days", "where" => [%{"field" => "open", "op" => "eq", "value" => true}]}},
      "actions" => %{"nudge" => %{"type" => "notify", "to" => "$owner", "message" => "$state.open_count of the nights still have nobody cooking."}},
      "screens" => %{"home" => %{"type" => "Page", "children" => []}}
    }

    {:ok, _} = ctx.build |> Ecto.Changeset.change(raw_code: Jason.encode!(ast)) |> Repo.update()
    Sandbox.Store.put(ctx.build.id, "schedules", %{"entries" => [%{"id" => "a1", "action_id" => "nudge", "at_minute" => 600, "days" => [1, 2, 3, 4, 5, 6, 7]}]})

    [fire | _] = Autogenesis.Automations.fires_between(ctx.build.id, ctx.now, DateTime.add(ctx.now, 2 * 86_400, :second))
    assert fire.message == "2 of the nights still have nobody cooking."
    assert fire.summary =~ "2 of the nights"

    # The review: a one-off is filled the same way.
    at = ctx.now |> DateTime.add(3600, :second) |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    once = %{"id" => "o1", "fire_at" => at, "do" => [%{"type" => "notify", "to" => "$owner", "message" => "Still $state.open_count open."}]}
    Sandbox.Store.put(ctx.build.id, "deferred", %{"entries" => [once]})

    fires = Autogenesis.Automations.fires_between(ctx.build.id, ctx.now, DateTime.add(ctx.now, 2 * 86_400, :second))
    assert %{message: "Still 2 open.", summary: "Still 2 open."} = Enum.find(fires, &(&1.id == "auto:once:o1"))

    # Walk, Journey 36: Coming up said "Nothing scheduled yet" over a check
    # that went every morning. Its next time is there – once, not once a day.
    page = Enum.filter(Plan.coming(ctx.build, ctx.facts, ctx.jobs, now: ctx.now)["dated"], &(&1["job"] == "page"))
    assert [%{"words" => "2 of the nights still have nobody cooking.", "by" => "event"}] =
             Enum.filter(page, &String.starts_with?(&1["key"], "auto:scheduled:a1"))
  end

  test "a record of a past event has no replay", ctx do
    build = %{ctx.build | retro: true}
    assert Plan.run(build, ctx.facts, ctx.jobs, now: ctx.now) == %{"available" => false}
  end
end
