defmodule Autogenesis.DeskWidgetsTest do
  @moduledoc """
  DESK-PLAN §1, §2 and §5 — what a desk row SHOWS.

  The desk was a list of sentences with a Send button. A row earns a widget
  when the decision needs data the sentence cannot hold, and the widget is a
  VIEW over facts the platform already has plus verbs that already exist.

  These pin the halves that can be pinned without a provider or a DB:

    * WHICH rows get one (the plan's §2 table, and the nine that do not), and
      that the payloads live ONCE on the desk however many rows open them
    * WHAT the row was about, as `view_focus` — one forecast sheet serves rain,
      heat, daylight and air, and the difference is which number the host came
      to read
    * that a day in the strip proposes `set_when` and nothing else, gated by
      the event's own time shape, and carries its own hours so the move is
      decided on the same quality of information as staying put
    * the hour band's economies: compacted keys, and the waking window
    * the act that follows a move, and the ONE copy of the words it confirms
    * DESK-PLAN §0's tail: a viewer the address gate has not admitted is told
      so, instead of reading "Loading…" for ever

  No DB. `desk_from/6` is the pure half and `assemble/7` is pure; the roster
  read behind the chase widget is the one fact these hand in ready-made,
  exactly as `announce` and `own_alerts` are handed in.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Announce, Conditions, DataResolver, EventBrief, Manager, ShareCopy}

  # NO `id`, deliberately: that is what keeps this file DB-free. `desk_from/6`
  # is the pure half, and the three reads that key on a build id (the paused
  # set, the dismissed set, the waitlist) all fall through on nil.
  @build %{
    title: "Supper Club",
    lifecycle: "dated",
    lifecycle_param: "2026-11-20",
    setting: "outdoor",
    start_time: "17:00",
    end_time: "21:00",
    location: %{"name" => "Dolores Park", "lat" => 37.76, "lon" => -122.43},
    capacity: nil,
    rsvp_closed: false,
    rsvp_deadline: nil
  }

  # The cache's shape, as `Conditions.weather/2` writes it: the week, each day
  # carrying its own compacted hours.
  # Written out rather than built by a helper: a module attribute is evaluated
  # before any function of its own module exists, so `@friday_hours [hour(...)]`
  # does not compile (priv/dev/arity_check.exs catches exactly this).
  @friday_hours [
    %{"at" => "14:00", "t" => 61, "p" => 70, "icon" => "🌧️"},
    %{"at" => "17:00", "t" => 59, "p" => 20, "icon" => "☁️"},
    %{"at" => "20:00", "t" => 54, "p" => 10, "icon" => "🌙"}
  ]

  @saturday_hours [
    %{"at" => "14:00", "t" => 74, "p" => 0, "icon" => "☀️"},
    %{"at" => "17:00", "t" => 71, "p" => 0, "icon" => "☀️"}
  ]

  @days [
    %{
      "date" => "2026-11-20",
      "day_name" => "Fri",
      "icon" => "🌧️",
      "condition" => "Rain",
      "high" => "62°",
      "low" => "51°",
      "high_raw" => 62,
      "low_raw" => 51,
      "precip_chance" => "70%",
      "precip_chance_raw" => 70,
      "sunrise" => "06:51",
      "sunset" => "16:52",
      "hours" => @friday_hours
    },
    %{
      "date" => "2026-11-21",
      "day_name" => "Sat",
      "icon" => "☀️",
      "condition" => "Clear",
      "high" => "74°",
      "low" => "55°",
      "high_raw" => 74,
      "low_raw" => 55,
      "precip_chance" => "0%",
      "precip_chance_raw" => 0,
      "sunrise" => "06:52",
      "sunset" => "16:51",
      "hours" => @saturday_hours
    }
  ]

  @conditions %{
    "weather" => %{
      "date" => "2026-11-20",
      "precip_chance" => 70,
      "high" => 62,
      "unit" => "°F",
      "condition" => "Rain",
      "label" => "Rain, 70% chance of rain, high 62°F",
      "sunrise" => "06:51",
      "sunset" => "16:52",
      "days" => @days
    }
  }

  defp rsvp(key, opts \\ []) do
    %{
      member_key: key,
      status: Keyword.get(opts, :status, "going"),
      plus_ones: 0,
      approval: nil,
      needs: Keyword.get(opts, :needs, %{}),
      transport: Keyword.get(opts, :transport),
      spare_seats: Keyword.get(opts, :seats, 0),
      answers: Keyword.get(opts, :answers, %{})
    }
  end

  defp desk(build, facts), do: EventBrief.desk_from(build, facts, 5, [], %{}, ~D[2026-11-17])

  defp row(desk, id), do: Enum.find(desk["rows"], &(&1["id"] == id))

  # A row names its view; the payload lives once, on the desk.
  defp view(desk, id) do
    case row(desk, id) do
      %{"view" => key} -> get_in(desk, ["views", key])
      _ -> nil
    end
  end

  # A BRAND NEW EVENT: nobody invited, nothing answered — the `just_created`
  # phase, and the only one the setup strip is up in.
  #
  # THROUGH `facts_for`, NOT `%{}`: the phase cond reads `days_to_go` FIRST, and
  # an empty facts map has none, so a bare desk falls to "always_on" and the
  # premise would be wrong rather than the code.
  defp fresh_desk(build) do
    EventBrief.desk_from(build, facts_for(build, roster: 1), 1, [], %{}, ~D[2026-11-17])
  end

  defp facts_for(build, opts) do
    EventBrief.assemble(
      build,
      Keyword.get(opts, :ast, %{}),
      Keyword.get(opts, :state, %{}),
      Keyword.get(opts, :rows, []),
      Keyword.get(opts, :roster, 5),
      ~D[2026-11-17],
      conditions: Keyword.get(opts, :conditions, @conditions),
      names: Keyword.get(opts, :names, %{}),
      outstanding: Keyword.get(opts, :outstanding, [])
    )
  end

  describe "§5 the payloads live once" do
    test "rain, heat and daylight are three rows of one family and ONE forecast" do
      hot = put_in(@conditions, ["weather", "high"], 96)
      facts = facts_for(@build, rows: [rsvp("1")], conditions: hot)
      d = desk(@build, facts)

      pointing =
        d["rows"]
        |> Enum.filter(&(&1["view"] == "forecast"))
        |> Enum.map(& &1["id"])

      # Rain and heat both fire on this day; both open the forecast.
      assert "weather:rain:70" in pointing
      assert Enum.any?(pointing, &String.starts_with?(&1, "heat:"))
      assert length(pointing) >= 2

      # ONE payload, however many doors: the rows carry a KEY, and no row
      # carries the thing itself. Three copies of a seven-day hour band is
      # invisible on one event and expensive on a busy one.
      assert Map.has_key?(d["views"], "forecast")
      assert is_list(d["views"]["forecast"]["days"])
      assert Enum.all?(d["rows"], &(not is_map(&1["view"])))
    end

    test "what the row was about travels with the row, not with the payload" do
      hot = put_in(@conditions, ["weather", "high"], 96)
      d = desk(@build, facts_for(@build, rows: [rsvp("1")], conditions: hot))

      assert row(d, "weather:rain:70")["view_focus"] == "rain"
      assert Enum.find(d["rows"], &String.starts_with?(&1["id"], "heat:"))["view_focus"] == "heat"
      refute Map.has_key?(d["views"]["forecast"], "focus")
    end

    test "a row with no widget has no key, and a desk with no facts has no views" do
      d = desk(@build, facts_for(@build, rows: [rsvp("1")]))
      details = row(d, "details")
      if details, do: refute(Map.has_key?(details, "view"))

      bare = EventBrief.desk_from(@build, %{}, 5, [], %{}, ~D[2026-11-17])
      assert bare["views"] == %{}
      refute Enum.any?(bare["rows"], &Map.has_key?(&1, "view"))
      assert is_list(bare["rows"])
    end
  end

  describe "§1 the forecast sheet" do
    test "the week, each day with its own hours, and the acts the sheet owns" do
      v = desk(@build, facts_for(@build, rows: [rsvp("1")])) |> view("weather:rain:70")

      assert v["kind"] == "forecast"
      assert v["title"] == "The forecast"
      assert v["place"] == "Dolores Park"
      assert v["window"] == %{"start" => "17:00", "end" => "21:00", "label" => "5 PM – 9 PM"}
      assert Enum.map(v["days"], & &1["date"]) == ["2026-11-20", "2026-11-21"]
      assert Enum.all?(v["days"], &(length(&1["hours"]) > 0))

      # The sheet owns ONE act; the other is the row's own button, which the
      # client passes through rather than the server sending a second copy.
      assert Enum.map(v["actions"], & &1["label"]) == ["Move the time"]
      assert hd(v["actions"])["action"] == %{"kind" => "details"}
      assert row(desk(@build, facts_for(@build, rows: [rsvp("1")])), "weather:rain:70")["label"] == "Heads-up"
    end

    test "a day in the strip proposes set_when and nothing else; the event's own day proposes nothing" do
      v = desk(@build, facts_for(@build, rows: [rsvp("1")])) |> view("weather:rain:70")

      today = Enum.find(v["days"], & &1["current"])
      assert today["date"] == "2026-11-20"
      refute Map.has_key?(today, "action")

      other = Enum.find(v["days"], &(&1["date"] == "2026-11-21"))
      assert other["action"]["kind"] == "act"
      assert other["action"]["verb"] == "set_when"
      assert other["action"]["args"] == %{"date" => "2026-11-21"}
      assert other["action"]["confirm"]["title"] == "Move it to Saturday, Nov 21?"
      # And it carries the hours that make the move decidable.
      assert other["hours"] == @saturday_hours
    end

    test "a recurring event moves THIS ROUND; a shape with no day has no strip to move" do
      recurring = %{@build | lifecycle: "recurring", lifecycle_param: "weekly:fri"}
      v = desk(recurring, facts_for(recurring, rows: [rsvp("1")])) |> view("weather:rain:70")
      other = Enum.find(v["days"], &(&1["date"] == "2026-11-21"))
      assert other["action"]["args"] == %{"next_date" => "2026-11-21"}

      # This read a `goal` with a deadline until that shape was removed
      # (UX-AUDIT-9, Sep 20 2026). `tbd` is the remaining shape with no day to
      # move, and it carries the same rule: no day, no move action.
      tbd = %{@build | lifecycle: "tbd", lifecycle_param: nil}
      gv = desk(tbd, facts_for(tbd, rows: [rsvp("1")])) |> view("weather:rain:70")
      refute Enum.any?(gv["days"] || [], &Map.has_key?(&1, "action"))
    end

    test "the air reading rides the same sheet, because the air row opens it" do
      with_air = Map.put(@conditions, "air", %{"aqi" => 132.4, "category" => "Unhealthy", "uv_index" => 3.2, "uv_level" => "Moderate"})
      d = desk(@build, facts_for(@build, rows: [rsvp("1")], conditions: with_air))

      assert row(d, "air:aqi")["view_focus"] == "air"
      assert d["views"]["forecast"]["air"] == %{"aqi" => 132, "category" => "Unhealthy", "uv" => 3, "uv_level" => "Moderate"}

      # No reading, no key at all — a nil is a thing the client has to test for.
      plain = desk(@build, facts_for(@build, rows: [rsvp("1")]))
      refute Map.has_key?(plain["views"]["forecast"], "air")
    end

    test "the venue's offset rides along, so the band can mark the hour it is THERE" do
      # An OFFSET, never an instant: this set is refreshed once a day and a
      # cached "now" would be stale the moment it was written.
      with_offset = put_in(@conditions, ["weather", "utc_offset"], -28_800)
      v = desk(@build, facts_for(@build, rows: [rsvp("1")], conditions: with_offset)) |> view("weather:rain:70")
      assert v["utc_offset"] == -28_800

      # No offset, no key — which is the client's signal to draw no marker at
      # all rather than pass the device's own clock off as the venue's.
      plain = desk(@build, facts_for(@build, rows: [rsvp("1")])) |> view("weather:rain:70")
      refute Map.has_key?(plain, "utc_offset")
    end

    test "the calm forecast row opens it too, and no days means no sheet" do
      indoor = %{@build | setting: "indoor"}
      d = desk(indoor, facts_for(indoor, rows: [rsvp("1")]))
      assert row(d, "conditions")["view"] == "forecast"
      refute Map.has_key?(row(d, "conditions"), "view_focus")

      bare = %{"weather" => %{"date" => "2026-11-20", "precip_chance" => 70, "label" => "Rain"}}
      d2 = desk(@build, facts_for(@build, rows: [rsvp("1")], conditions: bare))
      assert view(d2, "weather:rain:70") == nil
      assert row(d2, "weather:rain:70")
    end
  end

  describe "the hour band's economies" do
    test "the waking window, widened to whatever the event itself declared" do
      assert Conditions.hour_window(@build) == {6, 23}
      assert Conditions.hour_window(%{@build | start_time: "05:00", end_time: "09:00"}) == {4, 23}
      assert Conditions.hour_window(%{start_time: nil, end_time: nil}) == {6, 23}
    end

    test "hours are filtered to the day, trimmed to the window, and compacted" do
      rich = fn date, clock, temp, p ->
        %{
          "time" => "#{date}T#{clock}",
          "date" => date,
          "clock" => clock,
          "temp" => "#{temp}°F",
          "temp_raw" => temp + 0.4,
          "precip" => "#{p}%",
          "precip_raw" => p,
          "condition" => "Rain",
          "icon" => "🌧️",
          "weather_code" => 61
        }
      end

      hours = [
        rich.("2026-11-20", "03:00", 48, 5),
        rich.("2026-11-20", "17:00", 59, 20),
        rich.("2026-11-21", "17:00", 71, 0)
      ]

      kept = Conditions.hours_on(hours, "2026-11-20", {6, 23})

      # 3am is dropped — nobody moves an event on the strength of it — and what
      # survives carries four short keys and no display strings: the client
      # knows the unit from the view and formats the numbers itself.
      assert kept == [%{"at" => "17:00", "t" => 59, "p" => 20, "icon" => "🌧️"}]
      assert Conditions.hours_on(hours, "2026-11-20", {0, 23}) |> length() == 2
      assert Conditions.hours_on(nil, "2026-11-20", {6, 23}) == []
    end

    test "positional arrays become hour rows, with a day/night icon off the clock" do
      body = %{
        "time" => ["2026-11-20T00:00", "2026-11-20T14:00"],
        "temperature_2m" => [55.2, 61.4],
        "precipitation_probability" => [10, 70],
        "weather_code" => [0, 61]
      }

      [midnight, afternoon] = Autogenesis.Providers.Weather.__hourly_for_test__(body, :imperial)

      assert afternoon["clock"] == "14:00"
      assert afternoon["date"] == "2026-11-20"
      assert afternoon["temp"] == "61°F"
      assert afternoon["precip_raw"] == 70
      assert afternoon["icon"] == "🌧️"
      assert midnight["icon"] == "🌙"
      assert Autogenesis.Providers.Weather.__hourly_for_test__(%{}, :metric) == []
    end
  end

  describe "§2 the other four" do
    @claims_ast %{
      "claims" => %{"source" => "dishes", "item" => "name", "holder" => "claimed_by"},
      "collections" => %{},
      "state" => %{}
    }

    test "coverage opens the bring list with the open rows marked" do
      state = %{"dishes" => [%{"name" => "Main", "claimed_by" => "Ana"}, %{"name" => "Pudding", "claimed_by" => ""}]}

      facts =
        facts_for(@build,
          ast: @claims_ast,
          state: state,
          rows: [rsvp("1", needs: %{"dietary" => ["vegetarian"]})]
        )

      v = desk(@build, facts) |> view("coverage:vegetarian")
      assert v["kind"] == "coverage"
      assert v["summary"] == "1 of 2 still open"
      assert Enum.map(v["rows"], & &1["item"]) == ["Main", "Pudding"]
      assert Enum.find(v["rows"], &(&1["item"] == "Main"))["claimed"] == true
      assert Enum.find(v["rows"], &(&1["item"] == "Pudding"))["holders"] == []
    end

    test "the rides view names who is driving, who needs a lift, and the seats" do
      ast = %{"ui" => %{"type" => "Rsvp", "transport" => true}}

      rows = [
        rsvp("1", transport: "driving", seats: 1),
        rsvp("2", transport: "need_ride"),
        rsvp("3", transport: "need_ride")
      ]

      facts = facts_for(@build, ast: ast, rows: rows, names: %{"1" => "Ana", "2" => "Bo", "3" => "Cy"})
      v = desk(@build, facts) |> view("transport")

      assert v["kind"] == "rides"
      assert v["summary"] == "1 driving · 2 need a ride · 1 spare seat"

      assert v["rows"] == [
               %{"name" => "Ana", "mode" => "driving", "label" => "Driving", "seats" => 1},
               %{"name" => "Bo", "mode" => "need_ride", "label" => "Needs a ride", "seats" => 0},
               %{"name" => "Cy", "mode" => "need_ride", "label" => "Needs a ride", "seats" => 0}
             ]
    end

    test "the chase row opens the people its own count is about" do
      facts =
        facts_for(@build,
          rows: [rsvp("1"), rsvp("2", status: "maybe")],
          roster: 4,
          outstanding: [%{key: "7", name: "Dee"}, %{key: "8", name: "Eli"}]
        )

      v = desk(@build, facts) |> view("chase")
      assert v["kind"] == "roster"
      assert v["rows"] == [%{"name" => "Dee"}, %{"name" => "Eli"}]
      # The list under a row has to be the people that row's count is about.
      assert length(v["rows"]) == facts[:not_responded]
      assert v["summary"] == "1 going · 1 maybe · 2 yet to say"
    end

    test "the asks widget shows who said what, and opens on the question the row named" do
      ast = %{
        "ui" => %{
          "type" => "Rsvp",
          "asks" => [
            %{"key" => "shirt", "label" => "Shirt size?", "kind" => "text", "required" => true},
            %{"key" => "drink", "label" => "What are you drinking?", "kind" => "text"}
          ]
        }
      }

      # EVERYONE HAS ANSWERED THE DRINK, so the question the desk is about can
      # only be the shirt: the row names the question with the most people
      # still to answer, and a second unanswered question would have taken the
      # row (and the focus) with it. Both still appear in the sheet — the fold
      # is about which one OPENS, not which one is there.
      rows = [
        rsvp("1", answers: %{"shirt" => "L", "drink" => "Beer"}),
        rsvp("2", answers: %{"drink" => "Wine"})
      ]

      facts = facts_for(@build, ast: ast, rows: rows, names: %{"1" => "Ana", "2" => "Bo"})
      assert Enum.map(facts[:asks_owing], & &1.key) == ["shirt"]

      d = desk(@build, facts)
      v = view(d, "asks:shirt")

      assert v["kind"] == "asks"
      assert length(v["questions"]) == 2
      assert Enum.find(v["questions"], &(&1["key"] == "drink"))["owing"] == []
      q = Enum.find(v["questions"], &(&1["key"] == "shirt"))
      assert q["label"] == "Shirt size?"
      assert q["required"] == true
      assert q["answered"] == [%{"name" => "Ana", "value" => "L"}]
      assert q["owing"] == [%{"name" => "Bo"}]
      assert q["of"] == 2

      # Six questions and sixty guests is a scroll nobody reads, so the sheet
      # opens on the one the host tapped: the focus IS the question's key.
      assert row(d, "asks:shirt")["view_focus"] == "shirt"
    end
  end

  describe "§5 what follows a move" do
    @moved %{
      title: "Supper Club",
      lifecycle: "dated",
      lifecycle_param: "2026-11-21",
      start_time: "17:00",
      end_time: "21:00",
      location: %{"name" => "Dolores Park"},
      announced: %{"snapshot" => %{"param" => "2026-11-20", "start_time" => "17:00", "venue" => "Dolores Park"}}
    }

    test "moving a date comes back with the change notice, as a proposal like any other" do
      next = Manager.follow_on(@moved, "set_when")

      assert next["label"] == "Blast"
      assert next["action"]["kind"] == "act"
      assert next["action"]["verb"] == "announce_send"
      assert is_binary(next["action"]["args"]["message"])
      # The same words the desk row confirms with — ONE table, three readers.
      assert next["action"]["confirm"] == Announce.confirm(next["action"]["draft"])
      assert next["action"]["confirm"]["title"] == "Blast everyone?"
    end

    test "nothing follows an event nobody was ever told about, or any other verb" do
      untold = Map.delete(@moved, :announced)
      assert Manager.follow_on(untold, "set_when") == nil
      assert Manager.follow_on(@moved, "admit_next") == nil
      assert Manager.follow_on(@moved, "send_blast") == nil
      assert Announce.confirm(nil) == nil
    end

    test "the confirm and the summary name the same day, through the same formatter" do
      assert ShareCopy.day_phrase("2026-11-21") == "Saturday, Nov 21"
      assert ShareCopy.day_phrase(~D[2026-11-21]) == "Saturday, Nov 21"
      assert ShareCopy.day_phrase("not a date") == nil
      assert ShareCopy.day_phrase(nil) == nil
    end
  end

  describe "DESK-PLAN §0's tail — withheld, not loading" do
    test "a viewer the address gate has not admitted is told so; an admitted one with no pin still sees the placeholder" do
      # ONE VARIABLE between these two: whether the gate is holding the pin.
      {:ok, locked} = DataResolver.fetch("weather", %{"name" => "The Bell", "__locked" => "approval"})
      {:ok, warming} = DataResolver.fetch("weather", %{"name" => "The Bell"})

      assert locked["condition"] == "Opens with the address"
      assert locked["locked"] == true
      assert locked["city"] == "The Bell"
      # NOT stale: the renderer shimmers a stale source, which is the same
      # permanent spinner in another costume.
      refute Map.has_key?(locked, "stale")

      assert warming["condition"] == "Loading…"
      assert warming["stale"] == true

      {:ok, air} = DataResolver.fetch("air_quality", %{"name" => "The Bell", "__locked" => "open"})
      assert air["category"] == "Opens with the address"
      refute Map.has_key?(air, "stale")
    end

    test "the gate's level reaches the resolver from $context, and only for the topics that read the pin" do
      action = %{
        "type" => "fetch_data",
        "target" => "wx",
        "topic" => "weather",
        "params" => %{"name" => "$context.event.venue"}
      }

      ctx = fn locked -> %{"caller_id" => "9", "event" => %{"venue" => "The Bell", "locked" => locked}} end

      {gated, _} = Autogenesis.ActionExecutor.execute(action, %{}, ctx.("approval"))
      {admitted, _} = Autogenesis.ActionExecutor.execute(action, %{}, ctx.(""))

      assert gated["wx"]["condition"] == "Opens with the address"
      assert admitted["wx"]["condition"] == "Loading…"
    end
  end
  # ── CREATE-PLAN §9 — THE SETUP STRIP ──────────────────────────────────────
  #
  # The strip on the event page is drawn from the desk, so the desk is where
  # its rule lives: the SERVER decides whether it is up, and it decides with
  # the same table the `details` row already reads. Two surfaces asking "is
  # anything missing" and answering differently about one event, a minute
  # apart, is the whole thing this key exists to prevent.
  describe "the setup strip's own key" do
    test "it is up on a new event with a gap, and it carries the whole table" do
      build = Map.put(@build, :location, nil)
      setup = fresh_desk(build)["setup"]

      assert setup["open"] == true
      assert setup["facts"] == Autogenesis.SetupFacts.facts(build)
      assert "place" in Autogenesis.SetupFacts.missing(build)
    end

    test "it is down when nothing is missing" do
      setup = fresh_desk(@build)["setup"]

      assert Autogenesis.SetupFacts.missing(@build) == []
      assert setup["open"] == false
      # The facts still ride: down is not the same as absent, and a client that
      # has them can draw the chips somewhere else without another round trip.
      refute setup["facts"] == []
    end

    # ONCE IT HAS BEEN SHARED THE PAGE IS THE GUESTS'. The strip is platform
    # chrome on a page other people are now reading, so the desk takes the
    # question back — the `details` row says the same thing behind its own door.
    test "it is down once anybody has been invited, gap or no gap" do
      build = Map.put(@build, :location, nil)
      shared =
        EventBrief.desk_from(build, facts_for(build, roster: 8), 8, [], %{}, ~D[2026-11-17])

      refute shared["phase"] == "just_created"
      assert shared["setup"]["open"] == false
      assert Autogenesis.SetupFacts.missing(build) != []
    end

    # THE DRIFT PAIR: the strip and the row are one table or they are two
    # opinions. This is the assertion that fails the day somebody gives either
    # of them a list of its own.
    test "the strip and the desk's own row agree about what is missing" do
      build = Map.put(@build, :location, nil)
      desk = fresh_desk(build)

      assert desk["setup"]["open"] == true
      assert row(desk, "details")["title"] =~ "place"
    end
  end

end
