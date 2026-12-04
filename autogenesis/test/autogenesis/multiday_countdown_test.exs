defmodule Autogenesis.MultidayCountdownTest do
  @moduledoc """
  MULTIDAY-PLAN §2 — the countdown and the manager over an event that runs
  several days. A Friday-to-Sunday weekend (Oct 2 – Oct 4 2026) throughout:

    * countdown things count to the FIRST day – "is today" fires on Friday
      only;
    * after-things count from the day after the LAST – no wrap, no "How it
      went", no memories proposal on the Saturday; all of them on Monday;
    * during-things apply every day – the desk is "day_of" on Saturday, the
      plan for tomorrow goes out the evening before Sunday with Sunday's
      items, the daily line goes out on a scheduled morning and not on an
      empty one.

  And a one-day event reads exactly as it did.
  """
  use ExUnit.Case

  alias Autogenesis.{Care, EventBrief, Occurrence, Repo, Sandbox, Watchers, Words}
  alias Autogenesis.Workers.LifecycleSweeper

  @fri ~D[2026-10-02]
  @sat ~D[2026-10-03]
  @sun ~D[2026-10-04]
  @mon ~D[2026-10-05]
  @thu ~D[2026-10-01]

  defp weekend(extra \\ %{}) do
    Map.merge(
      %{
        title: "Lake Weekend",
        lifecycle: "dated",
        lifecycle_param: "2026-10-02",
        lifecycle_end: "2026-10-04",
        setting: "outdoor",
        capacity: nil,
        rsvp_closed: false,
        rsvp_deadline: nil
      },
      extra
    )
  end

  defp one_day(extra \\ %{}), do: weekend(Map.merge(%{title: "Picnic", lifecycle_end: nil}, extra))

  defp item(%Date{} = d, hh, title),
    do: %{at: NaiveDateTime.new!(d, Time.new!(hh, 0, 0)), all_day: false, title: title, detail: nil, day: d}

  defp items, do: [item(@fri, 16, "Check in"), item(@sat, 10, "Kayaks"), item(@sun, 9, "Hike"), item(@sun, 13, "Lunch")]

  defp facts(build, today, extra \\ []), do: EventBrief.assemble(build, %{}, %{}, [], 3, today, extra)

  describe "the countdown's milestones" do
    test "d0 fires on the first day only" do
      assert [{"d0:2026-10-02", _}] = LifecycleSweeper.due_milestones(@fri, @fri, MapSet.new(), LifecycleSweeper.milestones_for(%{lifecycle: "dated"}), @sun)
      assert [] == LifecycleSweeper.due_milestones(@fri, @sat, MapSet.new(), LifecycleSweeper.milestones_for(%{lifecycle: "dated"}), @sun)
    end

    test "no wrap on Saturday or Sunday; the wrap on Monday" do
      ms = LifecycleSweeper.milestones_for(%{lifecycle: "dated"})

      assert LifecycleSweeper.due_milestones(@fri, @sat, MapSet.new(), ms, @sun) == []
      assert LifecycleSweeper.due_milestones(@fri, @sun, MapSet.new(), ms, @sun) == []
      assert [{"wrap:2026-10-02", _}] = LifecycleSweeper.due_milestones(@fri, @mon, MapSet.new(), ms, @sun)
    end

    test "a one-day event wraps the day after, as before" do
      assert [{"wrap:2026-10-02", _}] = LifecycleSweeper.due_milestones(@fri, @sat, MapSet.new())
      assert [{"wrap:2026-10-02", _}] = LifecycleSweeper.due_milestones(@fri, @sat, MapSet.new(), LifecycleSweeper.milestones_for(%{lifecycle: "dated"}), nil)
    end
  end

  describe "the desk" do
    test "phase is day_of on every day of the span and after from Monday" do
      assert EventBrief.phase(weekend(), facts(weekend(), @fri), 3, @fri) == "day_of"
      assert EventBrief.phase(weekend(), facts(weekend(), @sat), 3, @sat) == "day_of"
      assert EventBrief.phase(weekend(), facts(weekend(), @sun), 3, @sun) == "day_of"
      assert EventBrief.phase(weekend(), facts(weekend(), @mon), 3, @mon) == "after"
    end

    test "the when-line names the day of the span" do
      assert facts(weekend(), @thu).when_line == "It's tomorrow – through Sunday"
      assert facts(weekend(), @fri).when_line == "It's today – day 1 of 3, ends Sunday"
      assert facts(weekend(), @sat).when_line == "Day 2 of 3 – ends Sunday"
      assert facts(weekend(), @sun).when_line == "Day 3 of 3 – ends today"
      assert facts(weekend(), @mon).when_line == "It ended yesterday"
      assert facts(weekend(), ~D[2026-09-25]).when_line == "7 days to go (Fri, Oct 2 – Sun, Oct 4)"
    end

    test "a one-day event is unchanged" do
      assert EventBrief.phase(one_day(), facts(one_day(), @fri), 3, @fri) == "day_of"
      assert EventBrief.phase(one_day(), facts(one_day(), @sat), 3, @sat) == "after"
      assert facts(one_day(), @thu).when_line == "It's tomorrow"
      assert facts(one_day(), @fri).when_line == "It's today"
      assert facts(one_day(), @sat).when_line == "It was yesterday"
      assert facts(one_day(), ~D[2026-09-25]).when_line == "7 days to go (Fri, Oct 2)"
      f = facts(one_day(), @sat)
      assert f.days_to_end == f.days_to_go
      assert f.span_day == nil
    end
  end

  describe "the plan for tomorrow" do
    test "the evening before Sunday, with Sunday's items" do
      [c] = Watchers.roundup(facts(weekend(), @sat, agenda: items()), weekend(), @sat)
      draft = c.proposal.draft

      assert draft =~ "Tomorrow is day 3 of 3."
      assert draft =~ "Hike"
      refute draft =~ "Kayaks"
    end

    test "the evening before day one reads as it always did" do
      [c] = Watchers.roundup(facts(weekend(), @thu, agenda: items()), weekend(), @thu)
      assert c.proposal.draft =~ "It's tomorrow"
    end

    test "each evening is its own concern" do
      [fri] = Watchers.roundup(facts(weekend(), @fri, agenda: items()), weekend(), @fri)
      [sat] = Watchers.roundup(facts(weekend(), @sat, agenda: items()), weekend(), @sat)
      assert fri.id != sat.id
    end

    test "nothing the evening of the last day, and nothing before an empty later day" do
      assert Watchers.roundup(facts(weekend(), @sun, agenda: items()), weekend(), @sun) == []

      only_friday = [item(@fri, 16, "Check in")]
      assert Watchers.roundup(facts(weekend(), @sat, agenda: only_friday), weekend(), @sat) == []
    end

    test "a one-day event: the day before only" do
      items = [item(@fri, 12, "Lunch")]
      assert [_] = Watchers.roundup(facts(one_day(), @thu, agenda: items), one_day(), @thu)
      assert Watchers.roundup(facts(one_day(), @fri, agenda: items), one_day(), @fri) == []
    end
  end

  describe "after-things wait for the last day" do
    test "How it went: not on Saturday, on Monday" do
      assert Watchers.closing(facts(weekend(), @sat), weekend(), @sat) == nil
      assert %{id: "closing"} = Watchers.closing(facts(weekend(), @mon), weekend(), @mon)
    end

    test "the memories proposal: not on Saturday, on Monday" do
      page = %{"screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "text" => "Lake"}]}}, "initial_screen" => "home"}
      build = weekend(%{raw_code: Jason.encode!(page), archetype: "gathering"})
      ids = fn today -> build |> facts(today) |> Autogenesis.Shape.watch(build, today) |> Enum.map(& &1.id) end

      refute "shape:add:photo_wall" in ids.(@sat)
      assert "shape:add:photo_wall" in ids.(@mon)
    end

    test "Care is due through the last day + 3; a one-day event through its day + 3" do
      assert Care.due?(weekend(), ~D[2026-10-07])
      refute Care.due?(weekend(), ~D[2026-10-08])
      assert Care.due?(one_day(), ~D[2026-10-05])
      refute Care.due?(one_day(), ~D[2026-10-06])
    end

    test "Care keeps the manager through the last day + 3 and never tidies mid-span" do
      assert Care.on_the_day?(facts(weekend(), @fri))
      assert Care.on_the_day?(facts(weekend(), @sat))
      assert Care.on_the_day?(facts(weekend(), @sun))
      refute Care.on_the_day?(facts(weekend(), @mon))
      refute Care.on_the_day?(facts(weekend(), @thu))
      assert Care.on_the_day?(facts(one_day(), @fri))
      refute Care.on_the_day?(facts(one_day(), @sat))
    end
  end

  describe "the weather reads every day of the span" do
    @conditions %{
      "weather" => %{
        "date" => "2026-10-02",
        "precip_chance" => 40,
        "high" => 20,
        "unit" => "°C",
        "label" => "Showers",
        "sunset" => "18:50",
        "days" => [
          %{"date" => "2026-10-02", "precip_chance_raw" => 40, "high_raw" => 20, "sunset" => "18:50"},
          %{"date" => "2026-10-03", "precip_chance_raw" => 30, "high_raw" => 21, "sunset" => "18:48"},
          %{"date" => "2026-10-04", "precip_chance_raw" => 90, "high_raw" => 22, "sunset" => "18:46"}
        ]
      }
    }

    test "Sunday's storm, named, with the day in the id" do
      c = Watchers.weather(facts(weekend(), @fri, conditions: @conditions), weekend(), @fri)
      assert c.id == "weather:rain:90:2026-10-04"
      assert c.title == "90% chance of rain Sunday"
      assert c.reading["date"] == "2026-10-04"
    end

    test "a day already behind is not judged" do
      dry_sunday = put_in(@conditions, ["weather", "days"], [
        %{"date" => "2026-10-02", "precip_chance_raw" => 95, "high_raw" => 20},
        %{"date" => "2026-10-03", "precip_chance_raw" => 10, "high_raw" => 21},
        %{"date" => "2026-10-04", "precip_chance_raw" => 10, "high_raw" => 22}
      ])

      assert Watchers.weather(facts(weekend(), @sat, conditions: dry_sunday), weekend(), @sat) == nil
    end

    test "a one-day event reads its headline, with the id it always had" do
      wet = put_in(@conditions, ["weather", "precip_chance"], 70)
      c = Watchers.weather(facts(one_day(), @fri, conditions: wet), one_day(), @fri)
      assert c.id == "weather:rain:70"
      refute Map.has_key?(c, :reading)
      assert Watchers.weather(facts(one_day(), @fri, conditions: @conditions), one_day(), @fri) == nil
    end

    test "a holiday anywhere in the span" do
      conds = %{"collisions" => [%{"kind" => "holiday", "name" => "Harvest Day", "date" => "2026-10-03"}]}
      c = Watchers.collision(facts(weekend(), @thu, conditions: conds), weekend(), @thu)
      assert c.id == "collision:2026-10-03"
      assert c.title == "It's Harvest Day on Saturday"
    end
  end

  describe "the forecast window" do
    test "the span overlapping the next week" do
      assert Occurrence.span_overlaps?(weekend(), @sat, 7)
      assert Occurrence.span_overlaps?(weekend(), @sun, 7)
      refute Occurrence.span_overlaps?(weekend(), @mon, 7)
      assert Occurrence.span_overlaps?(weekend(), ~D[2026-09-25], 7)
      refute Occurrence.span_overlaps?(weekend(), ~D[2026-09-24], 7)
      refute Occurrence.span_overlaps?(one_day(), @sat, 7)
      assert Occurrence.span_overlaps?(one_day(), @fri, 7)
    end
  end

  describe "the daily line's words" do
    test "a host-editable, switchable countdown line with the facts as slots" do
      entry = Words.entry("arc.daily")
      assert entry.row == "arc"
      assert entry.slots == ~w(title day_number days first_up)
      assert Words.switchable?("arc.daily")
      refute entry.default =~ "—"

      assert LifecycleSweeper.daily_line(%{title: "Lake Weekend"}, 2, 3, item(@sat, 9, "Hike")) ==
               "Day 2 of Lake Weekend – Hike at 9 AM"
    end

    test "every slot has help for the host's sheet" do
      for s <- Words.entry("arc.daily").slots, do: assert(Map.has_key?(Words.slot_help(), s), s)
    end

    test "per-day answers are asked for only when that module is there" do
      assert is_list(LifecycleSweeper.absent_keys(%{id: nil}, @sat))
    end

    test "the send is an allowed funnel event" do
      assert "multiday_daily_line_sent" in Autogenesis.Funnel.events()
    end
  end

  describe "the sweep, over a real event" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      register = fn tag ->
        {:ok, u} =
          Autogenesis.Accounts.register_user(%{
            email: "multiday-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
          })

        u
      end

      owner = register.("owner")
      member = register.("member")
      today = Date.utc_today()

      make = fn items ->
        page = %{
          "initial_screen" => "home",
          "screens" => %{"home" => %{"type" => "Page", "children" => []}},
          "agenda" => %{"source" => "plan"},
          "state" => %{"plan" => items}
        }

        {:ok, build} =
          Sandbox.create_build(%{
            prompt: "a weekend away",
            raw_code: Jason.encode!(page),
            owner_id: owner.id,
            title: "Lake Weekend",
            icon: "🏕️"
          })

        {:ok, _} =
          Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(today, -1)),
            last_day: Date.to_iso8601(Date.add(today, 1))
          )

        Repo.insert!(%Autogenesis.Sandbox.Collaborator{build_id: build.id, user_id: member.id, cohost: false})
        # The daily Care sweep is not what these tests are about.
        Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(today)})
        Sandbox.get_build!(build.id)
      end

      noon = DateTime.new!(today, ~T[12:00:00], "Etc/UTC")
      {:ok, make: make, member: member, owner: owner, today: today, noon: noon}
    end

    defp topics(build_id, uid) do
      import Ecto.Query

      Repo.all(from d in "notification_deliveries", where: d.build_id == ^build_id and d.user_id == ^uid, select: d.topic)
    end

    defp fired(build_id) do
      case Sandbox.Store.get_raw(build_id, "lifecycle_fired", nil) do
        %{"keys" => keys} -> keys
        _ -> []
      end
    end

    test "day two with something on: the guest gets the daily line, and no wrap", ctx do
      build = ctx.make.([%{"at" => "#{ctx.today}T09:00:00", "title" => "Hike"}])
      assert Occurrence.day_of_span(build, ctx.today) == {2, 3}

      LifecycleSweeper.sweep_dated([build], ctx.noon)

      assert "daily:#{ctx.today}" in fired(build.id)
      refute Enum.any?(fired(build.id), &String.starts_with?(&1, "wrap:"))
      assert topics(build.id, ctx.member.id) == ["app"]
      # The host is not sent their own event's line.
      assert topics(build.id, ctx.owner.id) == []

      [entry | _] = Autogenesis.AutomationLog.recent(build.id, "lifecycle_fire", 5)
      assert entry.detail["message"] =~ "Day 2 of Lake Weekend – Hike at 9 AM"
    end

    test "day two with nothing on the schedule: nothing, decided once", ctx do
      build = ctx.make.([%{"at" => "#{Date.add(ctx.today, 1)}T09:00:00", "title" => "Hike"}])

      LifecycleSweeper.sweep_dated([build], ctx.noon)

      assert "daily:#{ctx.today}" in fired(build.id)
      assert topics(build.id, ctx.member.id) == []
    end

    test "switched off on its own: stamped, not sent", ctx do
      build = ctx.make.([%{"at" => "#{ctx.today}T09:00:00", "title" => "Hike"}])
      {:ok, _} = Words.set_on(build, "arc.daily", false)

      LifecycleSweeper.sweep_dated([build], ctx.noon)

      assert "daily:#{ctx.today}" in fired(build.id)
      assert topics(build.id, ctx.member.id) == []
    end
  end
end
