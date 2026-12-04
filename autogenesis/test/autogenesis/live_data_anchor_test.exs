defmodule Autogenesis.LiveDataAnchorTest do
  # LIVE-DATA-PLAN §1 — a world read on an event page is about the event's DAY.
  # Pure: no provider is called. The live half (TheSportsDB by date, Open-Meteo's
  # past day and 16-day horizon) was probed against the vendors on Sep 13 2026.
  use ExUnit.Case, async: true

  alias Autogenesis.{ActionExecutor, DataResolver}

  defp ctx(lifecycle, date), do: %{"$context" => %{"event" => %{"lifecycle" => lifecycle, "date" => date}}}

  describe "the executor anchors only reads about the event" do
    test "weather reading the event's pin on a dated event carries the date" do
      assert %{"__on" => "2026-09-20"} =
               ActionExecutor.__event_anchor__(
                 %{"lat" => 51.5, "lon" => -0.1},
                 %{"lat" => "$context.event.lat", "lon" => "$context.event.lon"},
                 "weather",
                 ctx("dated", "2026-09-20")
               )
    end

    test "a recurring event anchors to its next occurrence" do
      assert %{"__on" => "2026-09-17"} =
               ActionExecutor.__event_anchor__(%{"lat" => 1.0}, %{"lat" => "$context.event.lat"}, "weather", ctx("recurring", "2026-09-17"))
    end

    test "weather at the viewer's own location is not about the event" do
      refute Map.has_key?(
               ActionExecutor.__event_anchor__(%{"lat" => 51.5}, %{"lat" => "$local.my_geo.lat"}, "weather", ctx("dated", "2026-09-20")),
               "__on"
             )
    end

    # `goal` is in this list as a RETIRED shape now (UX-AUDIT-9, Sep 20
    # 2026), not as a live one with no day — and it belongs here either way,
    # which is the point: a row carrying a shape the platform no longer has
    # anchors to nothing rather than to a date nobody can read.
    test "an undecided or retired shape has no day to anchor to" do
      for lc <- ["ongoing", "tbd", "goal"] do
        refute Map.has_key?(
                 ActionExecutor.__event_anchor__(%{"lat" => 51.5}, %{"lat" => "$context.event.lat"}, "weather", ctx(lc, "2026-10-01")),
                 "__on"
               ),
               lc
      end
    end

    test "sports: matchup and slate anchor; standings, local mode and no context do not" do
      c = ctx("dated", "2026-09-19")
      assert %{"__on" => _} = ActionExecutor.__event_anchor__(%{"league" => "epl"}, %{"league" => "$state.league"}, "sports", c)
      assert %{"__on" => _} = ActionExecutor.__event_anchor__(%{"league" => "epl", "home" => "ARS", "away" => "TOT"}, %{}, "sports", c)
      refute Map.has_key?(ActionExecutor.__event_anchor__(%{"league" => "epl", "mode" => "standings"}, %{}, "sports", c), "__on")
      refute Map.has_key?(ActionExecutor.__event_anchor__(%{"league" => "epl", "scope" => "local"}, %{}, "sports", c), "__on")
      refute Map.has_key?(ActionExecutor.__event_anchor__(%{"league" => "epl"}, %{}, "sports", %{}), "__on")
    end

    test "other topics are never anchored" do
      refute Map.has_key?(ActionExecutor.__event_anchor__(%{"query" => "x"}, %{}, "news", ctx("dated", "2026-09-19")), "__on")
    end
  end

  describe "keys" do
    test "a sports read keys on the event's day, so Saturday never shares today's poller" do
      assert DataResolver.topic_key_params("sports", %{"league" => "EPL", "home" => "ars", "away" => "tot", "__on" => "2026-09-19"}) ==
               %{"league" => "epl", "home" => "ARS", "away" => "TOT", "on" => "2026-09-19"}

      assert DataResolver.topic_key_params("sports", %{"league" => "EPL"}) == %{"league" => "epl"}
      assert DataResolver.topic_key_params("sports", %{"league" => "EPL", "__on" => "not a date"}) == %{"league" => "epl"}
    end

    test "an AST-authored \"on\" is not the platform's anchor" do
      assert DataResolver.topic_key_params("sports", %{"league" => "EPL", "on" => "2030-01-01"}) == %{"league" => "epl"}
    end

    test "weather keeps its city-sharing key; the 16-day horizon is its own payload" do
      assert DataResolver.topic_key_params("weather", %{"lat" => 51.501, "lon" => -0.12}) ==
               %{"lat" => 51.5, "lon" => -0.12, "name" => "Location"}

      assert DataResolver.topic_key_params("weather", %{"lat" => 51.501, "lon" => -0.12, "days" => 16})["days"] == 16
    end
  end

  describe "the weather payload for the event's day" do
    setup do
      today = Date.utc_today()

      days =
        for i <- 0..15 do
          %{
            "date" => Date.to_iso8601(Date.add(today, i)),
            "day_name" => "D#{i}",
            "high" => "#{20 + i}°",
            "high_raw" => 20 + i,
            "low" => "10°",
            "precip_chance" => "#{i * 5}%",
            "precip_chance_raw" => i * 5,
            "condition" => "Partly cloudy",
            "icon" => "⛅"
          }
        end

      value = %{
        "city" => "The park",
        "temperature" => "18°C",
        "feels_like" => "17°C",
        "humidity" => "80%",
        "wind_speed" => "9 km/h",
        "condition" => "Cloudy",
        "icon" => "☁️",
        "forecast" => days
      }

      %{today: today, value: value}
    end

    test "a day inside the horizon headlines THAT day and blanks the 'now' fields", %{today: today, value: value} do
      p = DataResolver.__weather_for_day__(value, Date.add(today, 5), 5)

      assert p["temperature"] == "25°C"
      assert p["condition"] == "Partly cloudy – 25% chance of rain"
      assert p["feels_like"] == "--"
      assert p["humidity"] == "--"
      assert p["for_date"] == Date.to_iso8601(Date.add(today, 5))
      assert p["for_label"] =~ "'s forecast"
      assert p["city"] == "The park"
    end

    test "the strip is seven days with the event's day marked, clamped at both ends", %{today: today, value: value} do
      mid = DataResolver.__weather_for_day__(value, Date.add(today, 5), 5)["forecast"]
      assert length(mid) == 7
      assert Enum.map(mid, & &1["is_event_day"]) == [false, false, false, true, false, false, false]

      last = DataResolver.__weather_for_day__(value, Date.add(today, 15), 15)["forecast"]
      assert length(last) == 7
      assert List.last(last)["is_event_day"] == true

      tomorrow = DataResolver.__weather_for_day__(value, Date.add(today, 1), 1)
      assert tomorrow["for_label"] == "Tomorrow's forecast"
      assert hd(tomorrow["forecast"])["day_name"] == "D0"
    end

    test "on the day itself the live conditions stay", %{today: today, value: value} do
      p = DataResolver.__weather_for_day__(value, today, 0)
      assert p["for_label"] == "Today"
      assert p["temperature"] == "18°C"
      assert p["feels_like"] == "17°C"
    end

    test "a loading or failed read passes through untouched, so the executor keeps what it had", %{today: today, value: value} do
      stale = Map.put(value, "stale", true)
      assert DataResolver.__weather_for_day__(stale, Date.add(today, 5), 5) == stale
      assert DataResolver.__weather_for_day__(%{"error" => true}, Date.add(today, 5), 5) == %{"error" => true}
    end

    test "rain in the condition is not said twice", %{today: today, value: value} do
      rainy = update_in(value, ["forecast"], fn ds -> Enum.map(ds, &Map.put(&1, "condition", "Rain showers")) end)
      assert DataResolver.__weather_for_day__(rainy, Date.add(today, 6), 6)["condition"] == "Rain showers – 30% chance"
    end

    test "beyond the horizon it says when the forecast opens, and is not a loading state", %{today: today} do
      date = Date.add(today, 40)
      p = DataResolver.__weather_not_yet__(%{"name" => "The park"}, date)

      assert p["opens_on"] == Date.to_iso8601(Date.add(date, -15))
      assert p["condition"] =~ "Forecast opens "
      assert p["temperature"] == "--"
      refute Map.has_key?(p, "stale")
      assert p["forecast"] == []
    end
  end
end
