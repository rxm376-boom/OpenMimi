defmodule Autogenesis.DataWindowTest do
  # LIVE-DATA-PLAN §3 — a past event's live data freezes, on its own, about a
  # day after the event is over. Pure: no DB, no vendor.
  use ExUnit.Case, async: true

  alias Autogenesis.{ActionExecutor, DataWindow}

  defp build(attrs), do: Map.merge(%{lifecycle: nil, lifecycle_param: nil, archetype: nil, next_date: nil}, attrs)

  describe "frozen?/2 — the page's own 'over', a day late" do
    test "a dated event stays live on its day and the day after, and freezes the day after that" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-10", archetype: "gathering"})

      refute DataWindow.frozen?(b, ~D[2026-09-09])
      refute DataWindow.frozen?(b, ~D[2026-09-10])
      refute DataWindow.frozen?(b, ~D[2026-09-11])
      assert DataWindow.frozen?(b, ~D[2026-09-12])
    end

    # `ongoing` and `log` were two more rows here until AFTER-PLAN retired
    # both. A shape-less page stands in for them: it is what a row carrying a
    # retired lifecycle now reads as, and it must not freeze either.
    test "a series with no end, a tbd page and a shapeless page never freeze" do
      refute DataWindow.frozen?(build(%{lifecycle: "recurring", lifecycle_param: "weekly:fri"}), ~D[2027-01-01])
      refute DataWindow.frozen?(build(%{lifecycle: "tbd", archetype: "decision"}), ~D[2027-01-01])
      refute DataWindow.frozen?(build(%{lifecycle: nil}), ~D[2027-01-01])
    end

    test "nothing that is not a build is frozen" do
      refute DataWindow.frozen?(nil, ~D[2027-01-01])
    end
  end

  describe "settled?/3 — what a frozen event keeps" do
    test "an anchored weather read is settled only once it says how it was" do
      on = %{"__on" => "2026-09-10"}
      assert DataWindow.settled?("weather", on, %{"observed" => true, "temperature" => "19°"})
      refute DataWindow.settled?("weather", on, %{"for_label" => "Thursday's forecast", "temperature" => "22°"})
    end

    test "an anchored match is settled at the final whistle, a slate when every game is final" do
      on = %{"__on" => "2026-09-12"}
      assert DataWindow.settled?("sports", on, %{"status" => "Final"})
      assert DataWindow.settled?("sports", on, %{"status" => "No game that day"})
      refute DataWindow.settled?("sports", on, %{"status" => "Scheduled"})
      assert DataWindow.settled?("sports", on, [%{"status" => "Final"}, %{"status" => "Final"}])
      refute DataWindow.settled?("sports", on, [%{"status" => "Final"}, %{"status" => "Scheduled"}])
    end

    test "a read with no event day freezes at whatever it last was" do
      assert DataWindow.settled?("news", %{"query" => "x"}, [%{"title" => "a"}])
      assert DataWindow.settled?("weather", %{}, %{"temperature" => "18°C"})
      refute DataWindow.settled?("news", %{}, [])
      refute DataWindow.settled?("weather", %{}, nil)
    end
  end

  describe "the executor on a frozen event" do
    # `sports` in local mode with no coordinates answers {:ok, []} without a
    # provider — a read that WOULD overwrite, which is what makes the keep
    # observable.
    @action %{"type" => "fetch_data", "topic" => "sports", "target" => "games", "params" => %{"scope" => "local"}}
    @held [%{"home_team" => "Arsenal", "status" => "Final"}]

    test "keeps a settled value and does not read again" do
      {state, _} = ActionExecutor.execute(@action, %{"games" => @held}, %{"data_frozen" => true})
      assert state["games"] == @held
    end

    test "a live event reads as it always has" do
      {state, _} = ActionExecutor.execute(@action, %{"games" => @held}, %{})
      assert state["games"] == []
    end

    test "a frozen event with nothing held reads once" do
      {state, _} = ActionExecutor.execute(@action, %{}, %{"data_frozen" => true})
      assert state["games"] == []
    end

    test "fetch_bundle keeps the same way" do
      bundle = %{"type" => "fetch_bundle", "sources" => [%{"topic" => "sports", "target" => "games", "params" => %{"scope" => "local"}}]}
      {kept, _} = ActionExecutor.execute(bundle, %{"games" => @held}, %{"data_frozen" => true})
      assert kept["games"] == @held
      {read, _} = ActionExecutor.execute(bundle, %{"games" => @held}, %{})
      assert read["games"] == []
    end
  end

  describe "LIVE-DATA-PLAN §0 — one viewer's gate never overwrites everybody's forecast" do
    test "the locked weather sentence does not replace a forecast already on the page" do
      action = %{
        "type" => "fetch_data",
        "topic" => "weather",
        "target" => "weather",
        "params" => %{"lat" => "$context.event.lat", "lon" => "$context.event.lon", "name" => "$context.event.venue"}
      }

      held = %{"city" => "Cwm Farm", "temperature" => "18°C", "condition" => "Cloudy"}
      locked_ctx = %{"event" => %{"lifecycle" => "dated", "date" => "2026-09-20", "lat" => nil, "lon" => nil, "locked" => "rsvp"}}

      {state, _} = ActionExecutor.execute(action, %{"weather" => held}, locked_ctx)
      assert state["weather"] == held

      {fresh, _} = ActionExecutor.execute(action, %{}, locked_ctx)
      assert fresh["weather"]["locked"] == true
    end
  end
end
