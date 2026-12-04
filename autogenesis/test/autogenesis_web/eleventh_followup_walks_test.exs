defmodule AutogenesisWeb.EleventhFollowupWalksTest do
  @moduledoc """
  The eleventh follow-up walks (Oct 20 2026, Journeys 62–63 – Form &
  Thread's denim workshop and Alder Run's weekly club;
  MANUAL-LIFECYCLE-AUDIT-2026-10-09's eleventh section): the server's half.

    * F71 – a paid party asking for one more lost that person's answer
      before the host said yes.
    * F77 – a run on a called-off Saturday still took "I'm in".
    * F78 – Start next week archived every run still to come.
    * F79 – a week of runs read "Nobody answered"; the rail said "5 going"
      for two people.
    * F74 – two runners called Sam Lee were one row on the board.
    * F67 – a club's 50-mile target came back as the template's 60.
    * F80 – "it never leaves your account" over goals the hosts receive.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Asks, Epochs, Repo, Rsvps, Sandbox}
  alias Autogenesis.Builds.StateServer
  alias AutogenesisWeb.BuildChannel.Components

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

  defp event(owner, ast, state, attrs \\ %{}) do
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Alder Run"})
    build = if attrs == %{}, do: build, else: build |> Ecto.Changeset.change(attrs) |> Repo.update!()
    StateServer.update(build.id, fn _ -> {state, state} end)
    build
  end

  defp host(build, owner) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp day(n), do: Date.utc_today() |> Date.add(n)
  defp at(n), do: "#{Date.to_iso8601(day(n))}T08:00:00"

  # ── F71 ────────────────────────────────────────────────────────────────────

  describe "F71 – the answer for the person waiting on a host survives the host's answer" do
    setup do
      owner = user("thread")
      build = event(owner, %{"screens" => %{}}, %{}, %{guest_privacy: "approval"})
      party = Asks.party_key()
      avery = "guest:avery-#{unique()}"

      # Avery is in with one companion and asks for one more, with Noor's answer.
      answers = %{"repair" => "Knee patch", party => [%{"repair" => "Torn pocket"}, %{"repair" => "Hem repair"}]}
      {:ok, _} = Rsvps.set(build.id, avery, %{"status" => "going", "plus_ones" => 1, "answers" => answers})
      {:ok, _} = Rsvps.set_approval(build.id, avery, "approved")
      {:ok, _} = Rsvps.set(build.id, avery, %{"plus_ones_asked" => 2, "answers" => answers})

      {:ok, build: build, owner: owner, avery: avery, party: party}
    end

    test "while it waits, the new person's answer is kept", %{build: build, avery: avery, party: party} do
      row = Rsvps.get(build.id, avery)
      assert row.plus_ones == 1
      assert [%{"repair" => "Torn pocket"}, %{"repair" => "Hem repair"}] = row.answers[party]
    end

    test "the host says yes: three people, three answers", %{build: build, owner: owner, avery: avery, party: party} do
      assert_reply push(host(build, owner), "rsvp_approve", %{"member_key" => avery, "decision" => "approve"}), :ok, _, 2_000

      row = Rsvps.get(build.id, avery)
      assert row.plus_ones == 2
      assert [_, %{"repair" => "Hem repair"}] = row.answers[party]
      assert Asks.missing(row.answers, [%{"key" => "repair", "label" => "Repair", "kind" => "text", "required" => true, "each" => true}], row.plus_ones) == []
    end

    test "the host says just them: the waiting answer goes", %{build: build, owner: owner, avery: avery, party: party} do
      assert_reply push(host(build, owner), "rsvp_approve", %{"member_key" => avery, "decision" => "decline"}), :ok, _, 2_000
      assert [%{"repair" => "Torn pocket"}] = Rsvps.get(build.id, avery).answers[party]
    end
  end

  # ── F77 ────────────────────────────────────────────────────────────────────

  describe "F77 – a session's Going obeys its day" do
    setup do
      owner = user("alder")
      ast = template("run-club")

      runs = [
        %{"id" => "r1", "title" => "Easy three", "starts_at" => at(4), "pace_group" => "Easy", "distance_miles" => 3},
        %{"id" => "r2", "title" => "Halloween four", "starts_at" => at(11), "pace_group" => "Steady", "distance_miles" => 4},
        %{"id" => "r0", "title" => "Last week's", "starts_at" => at(-3), "pace_group" => "Easy", "distance_miles" => 3}
      ]

      build =
        event(owner, ast, Map.put(ast["state"], "runs", runs), %{
          lifecycle: "recurring",
          lifecycle_param: "weekly:sat",
          skipped_dates: [Date.to_iso8601(day(11))]
        })

      {:ok, build: build}
    end

    test "open, called off, past and gone", %{build: build} do
      assert Components.item_closed(build, "r1") == nil
      assert Components.item_closed(build, "r2") == "off"
      assert Components.item_closed(build, "r0") == "past"
      assert Components.item_closed(build, "deleted-run") == "gone"
    end

    test "a called-off event takes no Going on any run", %{build: build} do
      off = build |> Ecto.Changeset.change(%{cancelled_at: DateTime.utc_now() |> DateTime.truncate(:second)}) |> Repo.update!()
      assert Components.item_closed(off, "r1") == "cancelled"
    end
  end

  # ── F78 / F79 ──────────────────────────────────────────────────────────────

  describe "F78/F79 – a week keeps the runs still to come and records the ones it held" do
    test "the runs behind the schedule are the host's plan, and the week keeps its word" do
      ast = template("run-club")
      assert "runs" in Epochs.host_plan(ast)
      assert Autogenesis.EpochValidator.validate(ast) == :ok
      # A page that still declares its runs per week loses them to the plan,
      # and keeps the week's word.
      stripped = Epochs.strip_host_written(Map.put(ast, "epochs", %{"state" => ["runs"], "label" => "week"}))["epochs"]
      assert stripped["label"] == "week"
      assert stripped["state"] == []
    end

    test "Start next week keeps later runs; the week records who was at its runs, once each" do
      owner = user("alder-week")
      ast = template("run-club")

      runs = [
        %{"id" => "held", "title" => "Easy three", "starts_at" => at(-1), "pace_group" => "Easy", "distance_miles" => 3},
        %{"id" => "held2", "title" => "Tempo two", "starts_at" => at(-2), "pace_group" => "Steady", "distance_miles" => 2},
        %{"id" => "later", "title" => "Steady five", "starts_at" => at(13), "pace_group" => "Steady", "distance_miles" => 5}
      ]

      build = event(owner, ast, Map.put(ast["state"], "runs", runs), %{lifecycle: "recurring", lifecycle_param: "weekly:sat"})

      for {who, item} <- [{"north", "held"}, {"south", "held"}, {"south", "held2"}, {"north", "later"}] do
        {:ok, _} = Rsvps.set(build.id, "guest:#{who}", %{"status" => "going", "item" => item})
      end

      today = Date.to_iso8601(Date.utc_today())
      assert {:ok, _} = Epochs.rollover(build.id, "internal", date: today, undeclared: :platform)

      live = AutogenesisWeb.BuildChannel.Writes.read_app_state(build.id, "internal") || %{}
      assert Enum.map(live["runs"], & &1["id"]) |> Enum.sort() == ~w(held held2 later)

      [week] = Epochs.history(build.id, %{"guest:north" => "North", "guest:south" => "South"})
      assert week["headcount"] == 2
      assert week["responded"] == 2

      by_title = Map.new(week["sessions"], &{&1["title"], &1})
      assert by_title["Easy three"]["going"] == 2
      assert by_title["Tempo two"]["going"] == 1
      refute Map.has_key?(by_title, "Steady five")
    end

    test "the home rail counts the event's answers, not each session's" do
      owner = user("alder-rail")
      build = event(owner, %{"screens" => %{}}, %{})

      for {who, item} <- [{"a", "r1"}, {"a", "r2"}, {"b", "r1"}] do
        {:ok, _} = Rsvps.set(build.id, "guest:#{who}", %{"status" => "going", "item" => item})
      end

      assert Map.get(Rsvps.counts_for_builds([build.id]), build.id, %{going: 0}).going == 0
    end
  end

  # ── F74 / F67 / F80 / F72 ──────────────────────────────────────────────────

  describe "the run club's own words and boards" do
    setup do
      {:ok, ast: template("run-club"), json: "priv/templates/run-club.json" |> File.read!()}
    end

    test "F74 – the boards rank runners, named by their names", %{json: json} do
      refute json =~ ~s("group_by": "user_name")
      assert length(Regex.scan(~r/"group_by": "created_by",\s*"label_by": "user_name"/, json)) == 3
      refute json =~ ~s("me": "$context.caller_name")
    end

    test "F67 – the club's target comes along; a match's score does not", %{ast: ast} do
      assert "club_weekly_goal" in Epochs.host_written(ast)
      written = Epochs.host_written(template("match-day"))
      refute "our_score" in written
      refute "their_score" in written
    end

    test "F80 – the goal says who sees it", %{json: json} do
      refute json =~ "never leaves your account"
      assert json =~ "only you and the club's organizers"
    end

    test "F72 – a run's card names the run, its day and time, where and how far", %{ast: ast} do
      card = Jason.encode!(ast["screens"]["runs"])
      assert card =~ ~s("content":"$r.title")
      assert card =~ "$r.starts_at | date:weekday_date"
      assert card =~ "$r.address"
      assert card =~ "$r.distance_miles mi"
    end

    test "F60 – the club's After keeps Progress and Past weeks", %{ast: ast} do
      after_screen = Jason.encode!(ast["screens"]["after"])
      assert after_screen =~ ~s("action_id":"nav_to_progress")
      assert after_screen =~ ~s("action_id":"__epoch_history__")
    end
  end
end
