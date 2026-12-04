defmodule Autogenesis.LiveBridgeTest do
  # LIVE-DATA-PLAN §2 — "live" means live for any page, not only pages whose
  # fetch params are literals. Pure halves of the resolved bridge: which
  # fetches it takes, the params it resolves (the executor's own resolution),
  # the server key it subscribes to, and the unit guard between two viewers.
  # The channel wiring itself (join, topic_update, re-resolve on a state
  # change) is NOT exercised here — there is no channel harness in the suite.
  use ExUnit.Case, async: true

  alias Autogenesis.{ActionExecutor, DataResolver, Templates}
  alias AutogenesisWeb.BuildChannel

  defp ast(slug), do: Templates.get_by_slug(slug) |> Map.fetch!("ast")

  describe "which fetches the resolved bridge takes" do
    test "game-day's bundle (games + table on $state.league) is now live" do
      specs = BuildChannel.__resolved_live_specs__(ast("game-day"))
      targets = specs |> Enum.map(fn {_t, _p, target} -> target end) |> Enum.sort()
      assert "games" in targets
      assert "table" in targets
    end

    test "a venue weather read on $context.event is live" do
      assert Enum.any?(BuildChannel.__resolved_live_specs__(ast("match-day")), fn {t, _p, target} ->
               t == "weather" and target == "weather"
             end)
    end

    test "$local, $action_payload, interpolated strings, history reads and $local targets stay out" do
      actions = %{
        "a" => %{"type" => "fetch_data", "topic" => "weather", "target" => "w", "params" => %{"lat" => "$local.geo.lat"}},
        "b" => %{"type" => "fetch_data", "topic" => "news", "target" => "n", "params" => %{"query" => "$action_payload.q"}},
        "c" => %{"type" => "fetch_data", "topic" => "news", "target" => "n2", "params" => %{"query" => "news about {{$state.city}}"}},
        "d" => %{"type" => "fetch_data", "topic" => "sports", "target" => "s", "params" => %{"league" => "$state.league", "history" => true}},
        "e" => %{"type" => "fetch_data", "topic" => "sports", "target" => "$local.s", "params" => %{"league" => "$state.league"}},
        "f" => %{"type" => "fetch_data", "topic" => "sports", "target" => "lit", "params" => %{"league" => "epl"}},
        "g" => %{"type" => "fetch_data", "topic" => "sports", "target" => "ok", "params" => %{"league" => "$state.league"}}
      }

      assert BuildChannel.__resolved_live_specs__(%{"actions" => actions}) == [
               {"sports", %{"league" => "$state.league"}, "ok"}
             ]
    end
  end

  describe "the params it resolves are the ones an open resolves" do
    test "$state and $context.event resolve, and the event's day is put on" do
      state = %{
        "league" => "epl",
        "$context" => %{"event" => %{"lifecycle" => "dated", "date" => "2026-09-19", "lat" => 51.5, "lon" => -0.12, "locked" => ""}}
      }

      assert ActionExecutor.live_fetch_params("sports", %{"league" => "$state.league"}, state) ==
               %{"league" => "epl", "__on" => "2026-09-19"}

      assert %{"lat" => 51.5, "lon" => -0.12, "__on" => "2026-09-19"} =
               ActionExecutor.live_fetch_params("weather", %{"lat" => "$context.event.lat", "lon" => "$context.event.lon"}, state)
    end

    test "a viewer the gate holds back resolves no pin, so no live weather key" do
      state = %{"$context" => %{"event" => %{"lifecycle" => "dated", "date" => "2026-09-19", "lat" => nil, "lon" => nil, "locked" => "rsvp"}}}
      params = ActionExecutor.live_fetch_params("weather", %{"lat" => "$context.event.lat", "lon" => "$context.event.lon"}, state)
      assert params["__locked"] == "rsvp"
      assert DataResolver.live_key_params("weather", params) == nil
    end
  end

  describe "the server key it subscribes to" do
    test "an anchored weather read inside the horizon rides the 16-day server; a past or far day has none" do
      soon = Date.utc_today() |> Date.add(3) |> Date.to_iso8601()
      far = Date.utc_today() |> Date.add(40) |> Date.to_iso8601()
      past = Date.utc_today() |> Date.add(-3) |> Date.to_iso8601()
      p = %{"lat" => 51.5, "lon" => -0.12, "name" => "Park"}

      assert %{"days" => 16, "lat" => 51.5} = DataResolver.live_key_params("weather", Map.put(p, "__on", soon))
      assert DataResolver.live_key_params("weather", Map.put(p, "__on", far)) == nil
      assert DataResolver.live_key_params("weather", Map.put(p, "__on", past)) == nil
      assert DataResolver.live_key_params("weather", p) == DataResolver.topic_key_params("weather", p)
    end

    test "sports keys on the day, exactly as the read does" do
      assert DataResolver.live_key_params("sports", %{"league" => "epl", "__on" => "2026-09-19"}) ==
               %{"league" => "epl", "on" => "2026-09-19"}
    end
  end

  describe "two viewers, one state row" do
    test "a refresh never changes the unit the page shows" do
      assert BuildChannel.__unit_clash__(%{"temperature" => "18°C"}, %{"temperature" => "64°F"})
      refute BuildChannel.__unit_clash__(%{"temperature" => "18°C"}, %{"temperature" => "19°C"})
      refute BuildChannel.__unit_clash__(nil, %{"temperature" => "64°F"})
      refute BuildChannel.__unit_clash__(%{"temperature" => "--"}, %{"temperature" => "64°F"})
      refute BuildChannel.__unit_clash__([%{"status" => "Final"}], [%{"status" => "Final"}])
    end
  end
end
