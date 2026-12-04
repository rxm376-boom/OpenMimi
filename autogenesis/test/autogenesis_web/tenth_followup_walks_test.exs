defmodule AutogenesisWeb.TenthFollowupWalksTest do
  @moduledoc """
  The tenth follow-up walks (Oct 20 2026, Journeys 60–61 – Marlow Kitchen's
  paired pasta workshop and Copperlight's reading club;
  MANUAL-LIFECYCLE-AUDIT-2026-10-09's tenth section): the server's half.

    * F64 – a companion's answer to a question asked of each person was
      dropped on every save; the guest's own answer survived.
    * F67 – Run it again brought back the pottery template's kit over a
      cooking class's own.
    * F68 – no star and no words saved a 0-star review and said "Review in".
    * F69 – calling off a later meeting said the next one was the one after
      it, while an earlier meeting was still on.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Announce, Asks, Epochs, Repo, Rsvps, Sandbox}
  alias Autogenesis.ActionExecutor.Values

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  defp event do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "marlow-#{unique()}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: "{}", owner_id: u.id, title: "Pasta & Aperitivo"})
    build
  end

  # ── F64 ────────────────────────────────────────────────────────────────────

  describe "F64 – everyone in the party keeps their answer" do
    setup do
      {:ok, build: event(), party: Asks.party_key()}
    end

    test "a companion's answer is saved beside the guest's own", %{build: build, party: party} do
      key = "guest:lena-#{unique()}"

      answers = %{"avoid" => "Nothing", party => [%{"avoid" => "Dairy"}]}
      {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going", "plus_ones" => 1, "answers" => answers})

      assert %{"avoid" => "Nothing", ^party => [%{"avoid" => "Dairy"}]} = Rsvps.get(build.id, key).answers

      # A catch-up save of the answers alone keeps them too.
      {:ok, _} = Rsvps.set(build.id, key, %{"answers" => %{"avoid" => "Nothing", party => [%{"avoid" => "Dairy, nuts"}]}})
      assert [%{"avoid" => "Dairy, nuts"}] = Rsvps.get(build.id, key).answers[party]
    end

    test "a smaller party keeps answers only for who is still coming", %{build: build, party: party} do
      key = "guest:theo-#{unique()}"
      answers = %{"avoid" => "None", party => [%{"avoid" => "Gluten"}]}
      {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going", "plus_ones" => 1, "answers" => answers})

      {:ok, _} = Rsvps.set(build.id, key, %{"plus_ones" => 0})
      row = Rsvps.get(build.id, key)
      assert row.answers == %{"avoid" => "None"}
    end

    test "only scalars ride inside, and a false is still an answer", %{build: build, party: party} do
      key = "guest:quinn-#{unique()}"
      answers = %{"wheel" => false, party => [%{"wheel" => true, "evil" => %{"nested" => 1}}, "junk"]}
      {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going", "plus_ones" => 2, "answers" => answers})

      assert %{"wheel" => false, ^party => [%{"wheel" => true}, %{}]} = Rsvps.get(build.id, key).answers
    end
  end

  # ── F67 ────────────────────────────────────────────────────────────────────

  describe "F67 – the lists only the host keeps come along" do
    test "a workshop's kit and what's included are the host's" do
      written = Epochs.host_written(template("workshop"))
      assert "kit" in written
      assert "included" in written
      assert "schedule" in written
    end

    test "a list a page action writes is the event's life, not its plan" do
      refute "rounds" in Epochs.host_written(template("prediction-pool"))
      refute "questions" in Epochs.host_written(template("workshop"))
    end
  end

  # ── F68 ────────────────────────────────────────────────────────────────────

  describe "F68 – a review is a choice of stars" do
    setup do
      {:ok, ast: template("book-club")}
    end

    defp review(ast, stars) do
      ctx = %{"ast" => ast, "caller_id" => "g:asha", "local_state" => %{"rating_draft" => stars, "review_draft" => ""}}
      {_state, effects} = ActionExecutor.execute(ast["actions"]["add_review"], Values.recompute_derived_keys(ast["state"], ast), ctx)
      inspect(effects)
    end

    test "no star says pick one and saves nothing", %{ast: ast} do
      said = review(ast, 0)
      assert said =~ "Pick a star first."
      refute said =~ "Review in"
    end

    test "a star saves", %{ast: ast} do
      said = review(ast, 4)
      assert said =~ "Review in"
      refute said =~ "Pick a star first."
    end

    test "the button waits for a star, not for any value" do
      button =
        template("book-club")["screens"]["shelf"]
        |> Jason.encode!()
        |> then(&Regex.run(~r/\{[^{}]*"action_id":"add_review"[^{}]*\}/, &1))
        |> hd()

      assert button =~ ~s("disabled":"$local.rating_draft < 1")
      refute button =~ "requires"
    end
  end

  # ── F69 ────────────────────────────────────────────────────────────────────

  describe "F69 – calling off a later meeting names the one still on" do
    defp club(attrs) do
      struct(Sandbox.Build, Map.merge(%{title: "Copperlight", lifecycle: "recurring", lifecycle_param: "weekly:mon", skipped_dates: [], next_date: nil}, attrs))
    end

    # The club's next meeting as the platform reads it (today, when today is
    # a Monday), and the two after it.
    defp mondays do
      first = Autogenesis.Occurrence.next(club(%{}), Autogenesis.Occurrence.event_today(club(%{})))
      {first, Date.add(first, 7), Date.add(first, 14)}
    end

    test "the meeting before the cancelled one is still on, and the one after follows" do
      {first, second, third} = mondays()
      text = Announce.round_off_draft(club(%{}), second)

      assert text =~ "still #{Announce.long_date(first)}"
      assert text =~ "after that, #{Announce.long_date(third)}"
    end

    test "calling off the next meeting names the one after it" do
      {first, second, _} = mondays()
      text = Announce.round_off_draft(club(%{}), first)
      assert text =~ "The next one is #{Announce.long_date(second)}."
      refute text =~ "still"
    end
  end
end
