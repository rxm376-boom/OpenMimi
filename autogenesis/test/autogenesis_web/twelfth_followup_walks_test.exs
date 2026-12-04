defmodule AutogenesisWeb.TwelfthFollowupWalksTest do
  @moduledoc """
  The twelfth follow-up walks (Oct 21 2026, Journeys 64–65 – Clover
  Bakehouse's Saturday box and Switchback Social's Wednesday runs;
  MANUAL-LIFECYCLE-AUDIT-2026-10-09's twelfth section): the server's half.

    * F81 – a buyer's unfinished order vanished from their view once the
      sale ended.
    * F82 – a "keep what's left" copy said "1 sold so far" with no orders.
    * F77 (cards) – a called-off run's card still said "You: Going".
    * F79 (desk) – the desk chased runners who had answered their run.
    * F67 (words) – a tagline retyped in place came back as the template's.
  """
  use ExUnit.Case

  alias Autogenesis.{Epochs, EventBrief, Participants, Repo, Rsvps, Sandbox}
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(prefix) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{prefix}-#{unique()}@example.com"})
    u
  end

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  defp event(owner, ast, state, attrs) do
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Switchback Social"})
    build = build |> Ecto.Changeset.change(attrs) |> Repo.update!()
    StateServer.update(build.id, fn _ -> {state, state} end)
    build
  end

  defp at(n), do: "#{Date.to_iso8601(Date.add(Date.utc_today(), n))}T18:30:00"

  defp club do
    owner = user("switchback")
    ast = template("run-club")

    runs = [
      %{"id" => "sunset", "title" => "Sunset three", "starts_at" => at(2), "pace_group" => "Easy", "distance_miles" => 3},
      %{"id" => "lantern", "title" => "Lantern four", "starts_at" => at(9), "pace_group" => "Steady", "distance_miles" => 4}
    ]

    event(owner, ast, Map.put(ast["state"], "runs", runs), %{
      lifecycle: "recurring",
      lifecycle_param: "weekly:wed",
      skipped_dates: [Date.to_iso8601(Date.add(Date.utc_today(), 9))]
    })
  end

  describe "F77 – a called-off run's card is told so" do
    test "the payload names the closed session, and only that one" do
      build = club()
      payload = Rsvps.payload(build, [], nil, nil, template("run-club"))

      assert payload["items_closed"] == %{"lantern" => "off"}
    end

    test "a page with no sessions carries no closures" do
      owner = user("plain")
      build = event(owner, %{"screens" => %{}}, %{}, %{})
      assert Rsvps.payload(build, [], nil, nil, %{"screens" => %{}})["items_closed"] == %{}
    end
  end

  describe "F79 – the desk does not chase a runner who answered a run" do
    test "a session answer is an answer" do
      build = club()

      for {tok, name} <- [{"guest:alex-1-#{unique()}", "Alex Kim"}, {"guest:alex-2-#{unique()}", "Alex Kim"}, {"guest:sam-#{unique()}", "Sam"}] do
        {:ok, _} = Participants.upsert(build.id, tok, %{"name" => name})
        unless name == "Sam", do: {:ok, _} = Rsvps.set(build.id, tok, %{"status" => "going", "item" => "sunset"})
      end

      outstanding = EventBrief.build(build.id).outstanding |> Enum.map(&(&1["name"] || &1[:name]))
      assert outstanding == ["Sam"]
    end
  end

  describe "F82 – a copy that keeps what's left starts its own sales" do
    test "the copy's baseline is what it starts with" do
      owner = user("clover")
      ast = template("bake-sale")
      items = [%{"id" => "cookie", "name" => "Brown-butter cookie box", "price" => 6, "qty_start" => 6, "qty_left" => 5}]
      build = event(owner, ast, Map.put(ast["state"], "items", items), %{})

      {:ok, copy, _} = Autogenesis.Reuse.fork_with(Repo.get!(Sandbox.Build, build.id), owner.id, %{"people" => "none", "stock" => "left"})
      [row] = AutogenesisWeb.BuildChannel.Writes.read_app_state(copy.id, "internal")["items"]
      assert row["qty_left"] == 5
      assert row["qty_start"] == 5

      {:ok, full, _} = Autogenesis.Reuse.fork_with(Repo.get!(Sandbox.Build, build.id), owner.id, %{"people" => "none"})
      [row] = AutogenesisWeb.BuildChannel.Writes.read_app_state(full.id, "internal")["items"]
      assert row["qty_left"] == 6
      assert row["qty_start"] == 6
    end
  end

  describe "F81 – a buyer's own orders stay theirs after the sale" do
    test "the bake sale's after screen keeps Your orders, read from the buyer's own orders" do
      after_screen = Jason.encode!(template("bake-sale")["screens"]["after"])
      assert after_screen =~ ~s("data_source":"$state.my_orders")
      assert after_screen =~ "Still yours to collect or settle"
      assert Autogenesis.AstIntegrityValidator.validate(template("bake-sale")) == :ok
    end
  end

  describe "F67 – words retyped in place come along" do
    test "a Text bound to a text key nothing writes is the host's words; a number or an action's key is not" do
      written = Epochs.host_written(template("run-club"))
      assert "club_tagline" in written
      assert "club_name" in written
      refute "headcount" in written
    end
  end
end
