defmodule AutogenesisWeb.NinthFollowupWalksTest do
  @moduledoc """
  The ninth follow-up walks (Oct 12 2026, Journeys 58–59 – Atelier Moss's
  paid, approval-only ceramics workshop and Margin House's reading circle;
  MANUAL-LIFECYCLE-AUDIT-2026-10-09's last section): the server's half.

    * F56 – chip-in AND approval: two unpaid Goings holding both spots read
      "Raise spots" on the host's sheet; the payload marks a holder (`holds`)
      so the sheet reads the room off the seated heads.
    * F57 – an arrival stayed under the guest key when the guest made an
      account; the account checked in again and one person was two here.
    * F58 – reviews joined books by title, so two "Home"s shared a rating.
    * F59 – a series' moved final meeting stayed open past its end.
    * F60 – an ended club's after screen had no way to its shelf or its past
      meetings.
    * F61 – Run it again brought back the template's demo book.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{CapabilityRegistry, CheckIns, Epochs, Occurrence, PagePhase, Repo, Rsvps, Sandbox}
  alias Autogenesis.ActionExecutor.Values
  alias Autogenesis.Builds.StateServer
  alias AutogenesisWeb.BuildChannel.Writes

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
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "The Day"})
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

  # ── F56: chip-in and approval together ────────────────────────────────────

  describe "F56 – two holders filling two spots can each be let in" do
    setup do
      owner = user("atelier")

      build =
        event(owner, %{"screens" => %{}}, %{}, %{
          payment: "chip_in",
          payment_required: true,
          cost_per_person: Decimal.new(85),
          guest_privacy: "approval",
          capacity: 2
        })

      for key <- ["guest:ivy-#{unique()}", "guest:noah-#{unique()}"] do
        {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going"})
        {:ok, _} = Rsvps.set_approval(build.id, key, "pending")
      end

      {:ok, build: Repo.get!(Sandbox.Build, build.id), owner: owner}
    end

    test "each pending row says it holds a seat, and the room is full of holds", %{build: build, owner: owner} do
      payload = Rsvps.payload(build, [], to_string(owner.id))

      assert [_, _] = payload["pending"]
      assert Enum.all?(payload["pending"], &(&1["holds"] == true and &1["chip_in"] == false))
      assert payload["counts"]["headcount"] == 0
      assert payload["counts"]["spots_left"] == 0
    end

    test "Approve lets either holder in without raising the spots, and never a third", %{build: build, owner: owner} do
      [ivy, noah] = Rsvps.payload(build, [], to_string(owner.id))["pending"] |> Enum.map(& &1["key"])
      socket = host(build, owner)

      assert_reply push(socket, "rsvp_approve", %{"member_key" => ivy, "decision" => "approve"}), :ok, _, 2_000
      assert_reply push(socket, "rsvp_approve", %{"member_key" => noah, "decision" => "approve"}), :ok, _, 2_000

      late = "guest:remy-#{unique()}"
      {:ok, _} = Rsvps.set(build.id, late, %{"status" => "going"})
      {:ok, _} = Rsvps.set_approval(build.id, late, "pending")
      assert_reply push(socket, "rsvp_approve", %{"member_key" => late, "decision" => "approve"}), :error, %{code: "full"}, 2_000
    end

    test "Mark paid on a holder ticks the money and leaves the decision to the host", %{build: build, owner: owner} do
      [ivy | _] = Rsvps.payload(build, [], to_string(owner.id))["pending"] |> Enum.map(& &1["key"])
      socket = host(build, owner)

      assert_reply push(socket, "rsvp_paid", %{"member_key" => ivy, "paid" => true}), :ok, _, 2_000
      row = Rsvps.get(build.id, ivy)
      assert row.paid_at
      assert row.approval == "pending"

      [paid] = Enum.filter(Rsvps.payload(Repo.get!(Sandbox.Build, build.id), [], to_string(owner.id))["pending"], &(&1["key"] == ivy))
      assert paid["paid"] == true
      assert paid["holds"] == false
    end
  end

  # ── F57: the arrival follows the person ────────────────────────────────────

  describe "F57 – an arrival moves with its person to a new key" do
    setup do
      owner = user("remy-host")
      {:ok, build: event(owner, %{"screens" => %{}}, %{}, %{check_in: true}), owner: owner}
    end

    test "a guest who arrived and then made an account is still here, once", %{build: build, owner: owner} do
      guest = "guest:remy-#{unique()}"
      account = to_string(user("remy").id)
      {:ok, _} = Rsvps.set(build.id, guest, %{"status" => "going"})
      {:ok, _, :new} = CheckIns.check_in(build, %{"key" => guest}, "list", to_string(owner.id), nil, 0)

      :ok = Rsvps.migrate_key(build.id, guest, account)

      assert CheckIns.get(build.id, guest) == nil
      assert %{checked_in_by: by, method: "list"} = CheckIns.get(build.id, account)
      assert by == to_string(owner.id)

      # Checking the account in again finds the arrival – never a second one.
      assert {:ok, _, :already} = CheckIns.check_in(build, %{"key" => account}, "list", to_string(owner.id), nil, 0)
      assert length(CheckIns.list(build.id)) == 1
    end

    test "two arrivals for one person become one: the earlier, the bigger party", %{build: build, owner: owner} do
      old = "guest:old-#{unique()}"
      new = "guest:new-#{unique()}"
      {:ok, first, _} = CheckIns.check_in(build, %{"key" => old}, "scan", to_string(owner.id), 3, 0)
      {:ok, second, _} = CheckIns.check_in(build, %{"key" => new}, "list", to_string(owner.id), 1, 0)

      earlier = DateTime.add(second.inserted_at, -600, :second)
      first |> Ecto.Changeset.change(%{inserted_at: earlier}) |> Repo.update!()

      assert CheckIns.migrate_key(build.id, old, new) == 1

      assert [%{member_key: ^new, party: 3, method: "scan", inserted_at: ^earlier}] = CheckIns.rows(build.id)
    end

    test "a walk-in with the same name is a different person", %{build: build, owner: owner} do
      guest = "guest:sam-#{unique()}"
      {:ok, _, _} = CheckIns.check_in(build, %{"key" => guest}, "list", to_string(owner.id), nil, 0)
      {:ok, _} = CheckIns.walk_in(build, "Sam Arden", 1, to_string(owner.id), nil, 0)

      CheckIns.migrate_key(build.id, guest, "guest:sam-new-#{unique()}")
      assert length(CheckIns.list(build.id)) == 2
    end
  end

  # ── F58: a review belongs to a book, not a title ───────────────────────────

  describe "F58 – two books called Home keep their own reviews" do
    setup do
      ast = template("book-club")

      reviews = [
        %{"book" => "Home", "author" => "Evelyn Stone", "rating" => 1, "name" => "Sam Arden"},
        %{"book" => "Home", "author" => "Evelyn Stone", "rating" => 5, "name" => "Sam Arden"}
      ]

      {:ok, ast: ast, reviews: reviews}
    end

    test "the second Home starts with no reviews, and its own one is its rating", %{ast: ast, reviews: reviews} do
      rae = %{"title" => "Home", "author" => "Rae Bell", "pages" => 220, "cover_url" => "", "id" => "s1"}

      before = Values.recompute_derived_keys(%{"current_book" => rae, "reviews" => reviews}, ast)
      assert before["current_reviews"] == []

      after_ = Values.recompute_derived_keys(%{"current_book" => rae, "reviews" => reviews ++ [%{"book" => "Home", "author" => "Rae Bell", "rating" => 5}]}, ast)
      assert length(after_["current_reviews"]) == 1
      assert after_["rating_avg"] == 5
    end

    test "the first Home keeps its own mean", %{ast: ast, reviews: reviews} do
      evelyn = %{"title" => "Home", "author" => "Evelyn Stone", "pages" => 180, "cover_url" => "", "id" => ""}
      state = Values.recompute_derived_keys(%{"current_book" => evelyn, "reviews" => reviews ++ [%{"book" => "Home", "author" => "Rae Bell", "rating" => 5}]}, ast)
      assert state["rating_avg"] == 3
    end

    test "a review and a check-in write the author beside the title", %{ast: ast} do
      for id <- ~w(add_review check_in) do
        [insert | _] = ast["actions"][id]["steps"] || ast["actions"][id]["on_true"]
        assert insert["value_source"]["author"] == "$state.current_book.author", id
      end
    end
  end

  # ── F59: the final meeting that actually happens ───────────────────────────

  describe "F59 – a series' moved final meeting closes at its end" do
    defp club(attrs),
      do:
        Map.merge(
          %{
            lifecycle: "recurring",
            lifecycle_param: "monthly:last",
            archetype: "series",
            next_date: "2026-10-12",
            lifecycle_end: "2026-10-12",
            start_time: "10:00",
            end_time: "10:01",
            skipped_dates: [],
            inserted_at: ~U[2026-10-12 09:00:00Z]
          },
          attrs
        )

    test "a monthly-on-the-last club made today with its one meeting moved to today" do
      assert Occurrence.last_occurrence(club(%{})) == ~D[2026-10-12]
      assert PagePhase.for_build(club(%{}), today: ~D[2026-10-12], now: ~N[2026-10-12 10:00:30]) == "during"
      assert PagePhase.for_build(club(%{}), today: ~D[2026-10-12], now: ~N[2026-10-12 10:02:00]) == "after"
    end

    test "a final meeting moved LATER than its cadence day is the last one" do
      later = club(%{next_date: "2026-11-02", lifecycle_end: "2026-11-05", inserted_at: ~U[2026-10-01 09:00:00Z]})
      assert Occurrence.last_occurrence(later) == ~D[2026-11-02]
    end

    test "on cadence, nothing moved: the cadence's last day" do
      on = club(%{next_date: nil, lifecycle_end: "2026-11-05", inserted_at: ~U[2026-10-01 09:00:00Z]})
      assert Occurrence.last_occurrence(on) == ~D[2026-10-31]
    end

    test "a called-off last meeting leaves the one before it as the last" do
      off = club(%{lifecycle_param: "weekly:mon", next_date: nil, lifecycle_end: "2026-10-26", skipped_dates: ["2026-10-26"], inserted_at: ~U[2026-10-01 09:00:00Z]})
      assert Occurrence.last_occurrence(off) == ~D[2026-10-19]
    end

    test "a continuing series has no last meeting" do
      assert Occurrence.last_occurrence(club(%{lifecycle_end: nil})) == nil
    end
  end

  # ── F60: the after screen keeps the club's reading ─────────────────────────

  describe "F60 – an ended club reaches its shelf and its past meetings" do
    test "the after screen lists the shelf and opens the shelf and Past meetings" do
      after_screen = template("book-club")["screens"]["after"] |> Jason.encode!()

      assert after_screen =~ ~s("data_source":"$state.shelf")
      assert after_screen =~ ~s("action_id":"nav_to_shelf")
      assert after_screen =~ ~s("action_id":"__epoch_history__")
      # The photos stay first – the after page is for memories.
      assert :binary.match(after_screen, "PhotoGallery") < :binary.match(after_screen, "__epoch_history__")
    end

    test "Past meetings is a door a page may name, and the template validates" do
      assert CapabilityRegistry.authorable_intent?("__epoch_history__")
      assert Autogenesis.AstIntegrityValidator.validate(template("book-club")) == :ok
      refute CapabilityRegistry.authorable_intent?("__epoch_histroy__")
    end
  end

  # ── F61: the host's current read comes along ───────────────────────────────

  describe "F61 – Run it again keeps what the host typed in" do
    test "the book a host saved is the host's; a ballot's reveal flag is not" do
      assert "current_book" in Epochs.host_written(template("book-club"))
      refute "meeting" in Epochs.host_written(template("book-club"))
      refute "revealed" in Epochs.host_written(template("secret-ballot"))
    end

    test "the copy opens on the club's own book, with nobody's reviews" do
      owner = user("margin")
      ast = template("book-club")
      atlas = %{"title" => "The Quiet Atlas", "author" => "Mara Ellis", "pages" => 240, "cover_url" => "", "id" => ""}
      build = event(owner, ast, Map.merge(ast["state"], %{"current_book" => atlas}))

      socket = host(build, owner)
      ref = push(socket, "fork_event", %{"people" => "none"})
      assert_reply ref, :ok, %{"build" => %{"id" => id}}, 5_000

      copy = Writes.read_app_state(id, "internal") || %{}
      assert copy["current_book"]["title"] == "The Quiet Atlas"
      assert copy["current_book"]["author"] == "Mara Ellis"
      assert (copy["reviews"] || []) == []
    end
  end
end
