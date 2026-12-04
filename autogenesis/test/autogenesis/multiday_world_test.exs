defmodule Autogenesis.MultidayWorldTest do
  @moduledoc """
  MULTIDAY-PLAN §2/§7 — the world readers and the editable last day, for a
  Fri–Sun event (Fri Oct 2 – Sun Oct 4 2026 in the pure half, days from
  today in the database half), and the one-day event beside it reading
  exactly as it did.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  import Ecto.Query, only: [from: 2]
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{
    ActionExecutor,
    Archive,
    Availability,
    Conditions,
    DataResolver,
    DataWindow,
    EditFacts,
    EventAlert,
    EventFacts,
    FactChange,
    Occurrence,
    Repo,
    RuntimeLLM,
    Sandbox,
    StaleDateRepair
  }

  alias Autogenesis.Sandbox.Build
  alias AutogenesisWeb.BuildChannel

  @fri ~D[2026-10-02]
  @sat ~D[2026-10-03]
  @sun ~D[2026-10-04]

  defp weekend(extra \\ %{}) do
    Map.merge(
      %{
        lifecycle: "dated",
        lifecycle_param: "2026-10-02",
        lifecycle_end: "2026-10-04",
        next_date: nil,
        archetype: "gathering",
        start_time: "18:00",
        end_time: "22:00",
        setting: "outdoor",
        location: %{"lat" => 40.0, "lon" => -74.0}
      },
      extra
    )
  end

  defp one_day(extra \\ %{}), do: weekend(Map.put(extra, :lifecycle_end, nil))

  # The provider's weather payload for 16 days from `from`.
  defp wx(from) do
    %{
      "forecast" =>
        for i <- 0..15 do
          d = Date.add(from, i)

          %{
            "date" => Date.to_iso8601(d),
            "condition" => "Rain",
            "icon" => "🌧️",
            "weather_code" => 61,
            "precip_chance_raw" => 10 * i,
            "high_raw" => 20 + i,
            "low_raw" => 10 - i,
            "sunrise_clock" => "07:00",
            "sunset_clock" => "19:05"
          }
        end
    }
  end

  # ── conditions ───────────────────────────────────────────────────────────

  describe "conditions for every day of the span" do
    test "the window stays open through the last day, and the focus is today while it is on" do
      assert Conditions.in_window?(weekend(), @sat)
      assert Conditions.in_window?(weekend(), @sun)
      refute Conditions.in_window?(weekend(), Date.add(@sun, 1))
      assert Conditions.focus_day(weekend(), @sat) == @sat
      assert Conditions.focus_day(weekend(), ~D[2026-09-30]) == @fri

      # One day: exactly the old 0..7 window on its date.
      refute Conditions.in_window?(one_day(), @sat)
      assert Conditions.in_window?(one_day(), @fri)
      assert Conditions.focus_day(one_day(), @sat) == @fri
    end

    test "the read asks for 16 days only when the last day needs it, never for one day" do
      long = weekend(%{lifecycle_end: "2026-10-10"})
      assert Conditions.fetch_days(long, ~D[2026-09-27]) == 14
      assert Conditions.fetch_days(weekend(), ~D[2026-09-30]) == nil
      assert Conditions.fetch_days(one_day(), ~D[2026-09-25]) == nil
    end

    test "a forecast, daylight and holiday per day, from the Wednesday before" do
      holidays = {"US", [%{"date" => "2026-10-03", "name" => "Harvest Day", "local_name" => "Harvest Day"}]}
      days = Conditions.span_entries(weekend(), ~D[2026-09-30], wx(~D[2026-09-30]), holidays)

      assert Enum.map(days, &{&1["date"], &1["day"], &1["of"]}) ==
               [{"2026-10-02", 1, 3}, {"2026-10-03", 2, 3}, {"2026-10-04", 3, 3}]

      assert Enum.all?(days, &(&1["weather"]["unit"] == "°F" and is_binary(&1["weather"]["label"])))
      assert Enum.map(days, & &1["weather"]["precip_chance"]) == [20, 30, 40]
      assert Enum.all?(days, &(&1["daylight"]["minutes_of_light_at_start"] == 65))
      assert [nil, "Harvest Day", nil] == Enum.map(days, &get_in(&1, ["holiday", "name"]))
      refute Enum.any?(days, &Map.has_key?(&1, "air"))
      refute Enum.any?(days, & &1["today"])
    end

    test "on the Saturday: Saturday and Sunday, today's air on today's entry" do
      air = %{"aqi" => 40, "category" => "Good", "uv_index" => 3, "uv_level" => "Moderate"}
      days = Conditions.span_entries(weekend(), @sat, wx(@sat), nil, air)

      assert Enum.map(days, & &1["date"]) == ["2026-10-03", "2026-10-04"]
      assert [%{"today" => true, "air" => ^air}, %{"today" => false} = sun] = days
      refute Map.has_key?(sun, "air")
    end

    test "capped at the forecast horizon; nothing for one day or a span that has passed" do
      long = weekend(%{lifecycle_end: "2026-10-10"})
      days = Conditions.span_entries(long, ~D[2026-09-20], wx(~D[2026-09-20]), nil)
      assert List.last(days)["date"] == "2026-10-05"

      assert Conditions.span_entries(one_day(), ~D[2026-09-30], wx(~D[2026-09-30]), nil) == []
      assert Conditions.span_entries(weekend(), ~D[2026-10-06], wx(~D[2026-10-06]), nil) == []
    end

    test "days/2 reads a span as it is and a one-day set as a list of one in the same shape" do
      span = [%{"date" => "2026-10-02", "day" => 1, "of" => 3, "today" => false}]
      assert Conditions.days(%{"span" => span}) == span

      one = %{
        "weather" => %{"date" => "2026-10-02", "label" => "Rain", "days" => [%{}], "utc_offset" => 0},
        "collisions" => %{"kind" => "holiday", "name" => "X", "date" => "2026-10-02"}
      }

      assert [%{"date" => "2026-10-02", "day" => 1, "of" => 1, "today" => true, "weather" => w, "holiday" => %{"name" => "X"}}] =
               Conditions.days(one, @fri)

      refute Map.has_key?(w, "days")
      assert Conditions.days(%{}) == []
    end

    test "the brief's lines name each day; one day reads as before" do
      span =
        Conditions.span_entries(weekend(), ~D[2026-09-30], wx(~D[2026-09-30]), {"US", [%{"date" => "2026-10-03", "name" => "Harvest Day"}]})

      lines = Conditions.lines(%{"span" => span, "collisions" => %{"kind" => "holiday", "name" => "Harvest Day", "date" => "2026-10-03"}}, weekend())
      assert Enum.count(lines, &String.starts_with?(&1, "Forecast for ")) == 3
      assert "It's Harvest Day on Sat" in lines

      assert Conditions.lines(%{"collisions" => %{"kind" => "holiday", "name" => "Harvest Day", "date" => "2026-10-02"}}, one_day()) ==
               ["It's Harvest Day that day"]
    end

    test "with no pin there is nothing to compute, several days or one" do
      assert Conditions.compute(weekend(%{location: nil}), @sat) == %{}
      assert Conditions.compute(one_day(%{location: nil}), @fri) == %{}
    end
  end

  # ── the page's own weather ───────────────────────────────────────────────

  describe "the page's WeatherCard" do
    test "live on every event day, how it was only after the last" do
      assert DataResolver.weather_anchor("2026-10-02", "2026-10-04", ~D[2026-09-30]) == {:day, @fri, 2}
      assert DataResolver.weather_anchor("2026-10-02", "2026-10-04", @sat) == {:day, @sat, 0}
      assert DataResolver.weather_anchor("2026-10-02", "2026-10-04", @sun) == {:day, @sun, 0}
      assert DataResolver.weather_anchor("2026-10-02", "2026-10-04", ~D[2026-10-05]) == {:past, @fri, @sun}

      # One day: the rule it always had.
      assert DataResolver.weather_anchor("2026-10-02", nil, @sat) == {:past, @fri, @fri}
      assert DataResolver.weather_anchor("2026-10-02", nil, @fri) == {:day, @fri, 0}
      # A `__to` on or before the first day is ignored.
      assert DataResolver.weather_anchor("2026-10-02", "2026-10-02", @sat) == {:past, @fri, @fri}
    end

    test "every span day in the strip is the event's day" do
      today = Date.utc_today()

      value = %{
        "temperature" => "18°C",
        "forecast" =>
          for(i <- 0..15, do: %{"date" => Date.to_iso8601(Date.add(today, i)), "high" => "20°", "condition" => "Clear"})
      }

      first = Date.add(today, 5)
      strip = DataResolver.__weather_for_day__(value, first, 5, {first, Date.add(first, 2)})["forecast"]
      assert Enum.map(strip, & &1["is_event_day"]) == [false, false, false, true, true, true, false]

      # Without a span, one day marked, as before.
      one = DataResolver.__weather_for_day__(value, first, 5)["forecast"]
      assert Enum.count(one, & &1["is_event_day"]) == 1
    end

    test "the executor puts the last day on a weather read and today's day on a fixture" do
      today = Date.utc_today()
      first = today |> Date.add(-1) |> Date.to_iso8601()
      last = today |> Date.add(1) |> Date.to_iso8601()
      ctx = %{"$context" => %{"event" => %{"lifecycle" => "dated", "date" => first, "end_date" => last}}}

      assert %{"__on" => ^first, "__to" => ^last} =
               ActionExecutor.__event_anchor__(%{"lat" => 1.0}, %{"lat" => "$context.event.lat"}, "weather", ctx)

      iso_today = Date.to_iso8601(today)
      assert %{"__on" => ^iso_today} = ActionExecutor.__event_anchor__(%{"league" => "epl"}, %{}, "sports", ctx)

      # Mid-span weather is a live read, not a past day with no server.
      assert %{"days" => 16} = DataResolver.live_key_params("weather", %{"lat" => 1.0, "lon" => 2.0, "__on" => first, "__to" => last})
      assert DataResolver.live_key_params("weather", %{"lat" => 1.0, "lon" => 2.0, "__on" => first}) == nil

      # One day: no `__to`, and a fixture keeps the event's day.
      one = %{"$context" => %{"event" => %{"lifecycle" => "dated", "date" => first, "end_date" => ""}}}
      refute Map.has_key?(ActionExecutor.__event_anchor__(%{"lat" => 1.0}, %{"lat" => "$context.event.lat"}, "weather", one), "__to")
      assert %{"__on" => ^first} = ActionExecutor.__event_anchor__(%{"league" => "epl"}, %{}, "sports", one)
    end
  end

  # ── over, retro, the end ─────────────────────────────────────────────────

  describe "after the LAST day" do
    test "live data is not frozen on the Saturday; it freezes a day after Sunday" do
      refute DataWindow.frozen?(weekend(), @sat)
      refute DataWindow.frozen?(weekend(), @sun)
      refute DataWindow.frozen?(weekend(), ~D[2026-10-05])
      assert DataWindow.frozen?(weekend(), ~D[2026-10-06])

      # One day: the day after the day after.
      assert DataWindow.frozen?(one_day(), @sun)
    end

    test "a trip in progress cannot be flagged retro; its last day can" do
      today = Date.utc_today()
      iso = &Date.to_iso8601(Date.add(today, &1))

      refute Build.day_has_passed?(%{lifecycle: "dated", lifecycle_param: iso.(-1), lifecycle_end: iso.(1)})
      assert Build.day_has_passed?(%{lifecycle: "dated", lifecycle_param: iso.(-2), lifecycle_end: iso.(0)})
      assert Build.day_has_passed?(%{lifecycle: "dated", lifecycle_param: iso.(-1)})

      mid = %Build{lifecycle: "dated", lifecycle_param: iso.(-1), lifecycle_end: iso.(1)}
      assert {"can only be set" <> _, _} = Build.details_changeset(mid, %{"retro" => true}).errors[:retro]
      assert Build.details_changeset(%Build{lifecycle: "dated", lifecycle_param: iso.(-1)}, %{"retro" => true}).errors[:retro] == nil
    end

    test "'when it ends' is Sunday at the end time" do
      at = ~N[2026-10-03 12:00:00]
      f = EventFacts.time_facts(weekend(), at)
      assert f["hours_to_end"] == 34.0
      assert f["hours_since_end"] == nil

      # One day: Friday 10 PM has passed.
      assert EventFacts.time_facts(one_day(), at)["hours_since_end"] == 14.0

      after_ = EventFacts.time_facts(weekend(), ~N[2026-10-05 08:00:00])
      assert after_["hours_since_end"] == 10.0
      assert after_["hours_since_day"] == 8.0
    end

    test "an alert two hours after it ends is still ahead on the Saturday" do
      shape = %{"kind" => "time", "anchor" => "end", "offset_hours" => 2}
      now = ~N[2026-10-03 12:00:00]

      ctx = fn build ->
        %{
          facts: EventFacts.time_facts(build, now),
          people: [],
          items: [],
          lifecycle: "dated",
          next_date: @fri,
          last_day: Occurrence.last_day(build),
          start_time: "18:00",
          end_time: "22:00",
          now: now,
          title: "Lake Weekend"
        }
      end

      assert {:ok, _} = EventAlert.preview(shape, ctx.(weekend()))
      assert {:error, msg} = EventAlert.preview(shape, ctx.(one_day()))
      assert msg =~ "already passed"
    end
  end

  # ── availability, stale years, the memories label ────────────────────────

  test "availability blocks every day of the span" do
    trip = %Build{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-04", title: "Lake Weekend"}
    horizon = ~D[2027-03-01]

    assert Enum.map(Availability.entries_for(trip, ~D[2026-09-19], horizon), & &1["date"]) ==
             ["2026-10-02", "2026-10-03", "2026-10-04"]

    assert Enum.map(Availability.entries_for(trip, @sat, horizon), & &1["dow"]) == ["sat", "sun"]

    assert [%{"date" => "2026-10-02"}] =
             Availability.entries_for(%{trip | lifecycle_end: nil}, ~D[2026-09-19], horizon)
  end

  describe "stale-year repair moves both ends" do
    test "Dec 30 – Jan 2 does not split across New Year" do
      # Rolled one end at a time on Dec 31, this was 2027-12-30 .. 2027-01-02.
      assert StaleDateRepair.roll_span_forward("2025-12-30", "2026-01-02", ~D[2026-12-31]) ==
               {"2027-12-30", "2028-01-02"}

      assert StaleDateRepair.roll_span_forward("2024-12-30", "2025-01-02", ~D[2026-09-19]) ==
               {"2026-12-30", "2027-01-02"}

      # The model wrote the first day's year on a January last day.
      assert StaleDateRepair.roll_span_forward("2026-12-30", "2026-01-02", ~D[2026-09-19]) ==
               {"2026-12-30", "2027-01-02"}
    end

    test "a span already ahead is untouched, and a bad last day passes through" do
      assert StaleDateRepair.roll_span_forward("2026-10-02", "2026-10-04", ~D[2026-09-19]) == {"2026-10-02", "2026-10-04"}
      assert StaleDateRepair.roll_span_forward("2024-10-19", "$event_date+2d", ~D[2026-09-19]) == {"2026-10-19", "$event_date+2d"}
      assert StaleDateRepair.roll_span_forward("2024-10-19", nil, ~D[2026-09-19]) == {"2026-10-19", nil}
    end
  end

  test "the memories label is the range for several days and absent on one" do
    assert Archive.range_label(weekend()) == "Fri, Oct 2 – Sun, Oct 4"
    assert Archive.range_label(one_day()) == nil
  end

  # ── the last day as an editable fact ─────────────────────────────────────

  describe "the last day through both doors" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "multiday-world-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      raw =
        ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Text","content":"Hi"}]}}})

      {:ok, build} = Sandbox.create_build(%{prompt: "weekend", raw_code: raw, owner_id: owner.id, title: "Lake Weekend", icon: "🏕️"})

      today = Date.utc_today()
      first = today |> Date.add(10) |> Date.to_iso8601()
      last = today |> Date.add(12) |> Date.to_iso8601()
      {:ok, one} = Sandbox.set_lifecycle(build.id, "dated", first)

      %{owner: owner, build: one, today: today, first: first, last: last}
    end

    test "Ask Mimi's card: a one-day event made to run till Sunday", %{build: b, owner: owner, today: today, last: last} do
      assert {:ok, %{"ends_on" => ^last} = change} = FactChange.normalize(b, %{"ends_on" => last}, today)
      assert [%{"label" => "Last day", "from" => "One day"}] = FactChange.describe(b, change)
      assert FactChange.confirm(b, change, today)["title"] =~ "Make it run till "

      {:ok, updated, _} = FactChange.apply(b, change, owner.id, today: today, door: "ask_mimi")
      assert updated.lifecycle_end == last
      assert Occurrence.span_length(updated) == 3

      props =
        Repo.all(
          from(f in "funnel_events",
            where: f.event == "fact_change_applied" and f.build_id == ^b.id,
            select: f.props
          )
        )

      assert [%{"door" => "ask_mimi", "last_day" => "set", "days" => 3}] = props

      # "" makes it one day again.
      assert {:ok, %{"ends_on" => ""} = clear} = FactChange.normalize(updated, %{"ends_on" => ""}, today)
      assert FactChange.confirm(updated, clear, today)["title"] == "Make it one day?"
      {:ok, cleared, _} = FactChange.apply(updated, clear, owner.id, today: today, door: "ask_mimi")
      assert cleared.lifecycle_end == nil
    end

    test "refused in product copy: before the first day, past, too long, not a date", %{build: b, today: today, first: first} do
      before = first |> Date.from_iso8601!() |> Date.add(-1) |> Date.to_iso8601()
      too_long = first |> Date.from_iso8601!() |> Date.add(62) |> Date.to_iso8601()

      assert {:error, "The last day can't be before the first day."} = FactChange.normalize(b, %{"ends_on" => before}, today)
      assert {:error, "An event can run at most 62 days."} = FactChange.normalize(b, %{"ends_on" => too_long}, today)
      assert {:error, "That isn't a date."} = FactChange.normalize(b, %{"ends_on" => "Sunday"}, today)

      {:ok, past} = Sandbox.set_lifecycle(b.id, "dated", today |> Date.add(-5) |> Date.to_iso8601())
      assert {:error, "Pick a last day that hasn't passed."} =
               FactChange.normalize(past, %{"ends_on" => today |> Date.add(-1) |> Date.to_iso8601()}, today)

      # The first day itself, or "" on a one-day event, is nothing to change.
      assert {:ok, %{}} = FactChange.normalize(b, %{"ends_on" => first}, today)
      assert {:ok, %{}} = FactChange.normalize(b, %{"ends_on" => ""}, today)
    end

    test "moving the first day shows and carries the last", %{build: b, owner: owner, today: today, first: first, last: last} do
      {:ok, trip} = Sandbox.set_lifecycle(b.id, "dated", first, last_day: last)
      moved = first |> Date.from_iso8601!() |> Date.add(7) |> Date.to_iso8601()
      carried = last |> Date.from_iso8601!() |> Date.add(7) |> Date.to_iso8601()

      {:ok, change} = FactChange.normalize(trip, %{"date" => moved}, today)
      assert change == %{"date" => moved}
      assert [%{"label" => "First day"}, %{"label" => "Last day", "to" => to}] = FactChange.describe(trip, change)
      assert to == Autogenesis.ShareCopy.day_phrase(carried)

      {:ok, updated, _} = FactChange.apply(trip, change, owner.id, today: today)
      assert {updated.lifecycle_param, updated.lifecycle_end} == {moved, carried}
    end

    test "a shape change to dated can carry an end; a several-day event does not become a series", %{build: b, owner: owner, today: today, first: first, last: last} do
      {:ok, tbd} = Sandbox.set_lifecycle(b.id, "tbd", nil)
      shape = %{"shape" => %{"to" => "dated", "date" => first, "ends_on" => last}}
      assert {:ok, %{"shape" => %{"ends_on" => ^last}} = change} = FactChange.normalize(tbd, shape, today)
      assert FactChange.confirm(tbd, change, today)["title"] =~ " – "

      {:ok, updated, _} = FactChange.apply(tbd, change, owner.id, today: today, confirm_retract: true)
      assert {updated.lifecycle, updated.lifecycle_end} == {"dated", last}

      assert {:error, msg} = FactChange.normalize(updated, %{"shape" => %{"to" => "recurring", "cadence" => "weekly:sat"}}, today)
      assert msg =~ "several days"
    end

    test "the edit box and Ask Mimi are told the last day", %{build: b, today: today, first: first, last: last} do
      assert EditFacts.facts_note(b) =~ "last day (ends_on): none – one day"
      assert RuntimeLLM.fact_sheet(b, today, true) =~ "last day: none"

      {:ok, trip} = Sandbox.set_lifecycle(b.id, "dated", first, last_day: last)
      assert EditFacts.facts_note(trip) =~ "last day (ends_on): #{last}"
      assert RuntimeLLM.fact_sheet(trip, today, true) =~ "last day #{last} (ends_on) · 3 days"
    end

    test "Settings: set_when takes a dated last day and refuses a bad one", %{build: b, owner: owner, first: first, last: last} do
      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(BuildChannel, "build:#{b.id}", %{})

      before = first |> Date.from_iso8601!() |> Date.add(-1) |> Date.to_iso8601()
      ref = push(socket, "set_when", %{"ends_on" => before})
      assert_reply ref, :error, %{message: "The last day can't be before the first day."}, 3000

      ref = push(socket, "set_when", %{"ends_on" => "2020-01-01"})
      assert_reply ref, :error, %{message: _}, 3000

      ref = push(socket, "set_when", %{"ends_on" => last})
      assert_reply ref, :ok, _, 3000
      assert Sandbox.get_build!(b.id).lifecycle_end == last

      props =
        Repo.all(
          from(f in "funnel_events",
            where: f.event == "fact_change_applied" and f.build_id == ^b.id,
            select: f.props
          )
        )

      assert Enum.any?(props, &match?(%{"door" => "settings_form", "last_day" => "set", "days" => 3}, &1))

      # A moved first day carries the end through this door too.
      moved = first |> Date.from_iso8601!() |> Date.add(1) |> Date.to_iso8601()
      ref = push(socket, "set_when", %{"date" => moved})
      assert_reply ref, :ok, _, 3000
      assert Sandbox.get_build!(b.id).lifecycle_end == last |> Date.from_iso8601!() |> Date.add(1) |> Date.to_iso8601()

      ref = push(socket, "set_when", %{"ends_on" => ""})
      assert_reply ref, :ok, _, 3000
      assert Sandbox.get_build!(b.id).lifecycle_end == nil
    end
  end
end
