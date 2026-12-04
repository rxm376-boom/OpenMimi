defmodule Autogenesis.PendingAddsTest do
  @moduledoc """
  ONE-PASS N3 — the in-flight additions registry.

  Two consumers, and a test for each: the host's pending badge (so it survives
  a backgrounded app, which is why this is a row and not socket state), and
  `ScopedEdit`'s reserved names (so two additions planned at the same moment do
  not choose the same key).

  DB-backed on purpose. The value of this module is the LOCKED
  read-modify-write, and a pure test of it would be a test of nothing.
  """
  use ExUnit.Case

  alias Autogenesis.{PendingAdds, Sandbox}

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "pending-#{unique}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "p",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night"
      })

    {:ok, build: build}
  end

  describe "the record" do
    test "an event starts with nothing pending", %{build: build} do
      assert PendingAdds.list(build.id) == []
      assert PendingAdds.taken(build.id) == %{state: [], actions: [], derived: []}
    end

    test "claim stores the host-facing label verbatim and starts in planning",
         %{build: build} do
      {:ok, rec} =
        PendingAdds.claim(build.id, "A bring list guests can claim", "bring_list")

      assert rec["status"] == "planning"
      assert rec["label"] == "A bring list guests can claim"
      assert String.starts_with?(rec["id"], "pa_")
      # The card rides along so a RETRY can re-accept the same thing: the
      # planner gets the card's own prompt, never the words on the chip.
      assert rec["card"] == "bring_list"
      assert PendingAdds.get(build.id, rec["id"])["card"] == "bring_list"

      # And it is READABLE BACK — the point of the row over socket state.
      assert [stored] = PendingAdds.list(build.id)
      assert stored["id"] == rec["id"]
      assert stored["label"] == "A bring list guests can claim"
    end

    test "a claim with no card is still a valid record", %{build: build} do
      {:ok, rec} = PendingAdds.claim(build.id, "typed by hand")
      assert rec["card"] == nil
      assert [stored] = PendingAdds.list(build.id)
      assert stored["label"] == "typed by hand"
    end

    test "a claim on one event is invisible to another", %{build: build} do
      unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
      {:ok, owner2} = Autogenesis.Accounts.register_user(%{email: "other-#{unique}@example.com"})

      {:ok, other} =
        Sandbox.create_build(%{prompt: "p", raw_code: @ast, owner_id: owner2.id, title: "Other"})

      {:ok, _} = PendingAdds.claim(build.id, "mine")

      assert PendingAdds.list(other.id) == []
      assert PendingAdds.taken(other.id) == %{state: [], actions: [], derived: []}
    end

    test "a landed addition leaves no record — the page is the record",
         %{build: build} do
      {:ok, rec} = PendingAdds.claim(build.id, "A photo wall")
      {:ok, _} = PendingAdds.landed(build.id, rec["id"])

      assert PendingAdds.list(build.id) == []
    end

    test "a failure is KEPT, so the host can still act on it", %{build: build} do
      {:ok, rec} = PendingAdds.claim(build.id, "A scoreboard")
      {:ok, _} = PendingAdds.failed(build.id, rec["id"], "escalated: anchor gone")

      assert [kept] = PendingAdds.list(build.id)
      assert kept["status"] == "failed"
      assert kept["label"] == "A scoreboard"
      # The reason is ours, not the host's — but it is recorded.
      assert kept["reason"] =~ "anchor gone"

      {:ok, _} = PendingAdds.dismiss(build.id, rec["id"])
      assert PendingAdds.list(build.id) == []
    end
  end

  describe "reserved names" do
    test "names are only reserved once the planner has chosen them",
         %{build: build} do
      {:ok, rec} = PendingAdds.claim(build.id, "A bring list")

      # Still planning: nothing to reserve yet.
      assert PendingAdds.taken(build.id) == %{state: [], actions: [], derived: []}

      {:ok, _} =
        PendingAdds.record_names(build.id, rec["id"], %{
          state: ["bring_items"],
          actions: ["claim_item"],
          derived: ["items_left"]
        })

      assert PendingAdds.taken(build.id) == %{
               state: ["bring_items"],
               actions: ["claim_item"],
               derived: ["items_left"]
             }

      assert PendingAdds.get(build.id, rec["id"])["status"] == "applying"
    end

    test "two in-flight additions reserve the union", %{build: build} do
      {:ok, a} = PendingAdds.claim(build.id, "A bring list")
      {:ok, b} = PendingAdds.claim(build.id, "A photo wall")

      {:ok, _} = PendingAdds.record_names(build.id, a["id"], %{state: ["bring_items"]})
      {:ok, _} = PendingAdds.record_names(build.id, b["id"], %{state: ["photos"]})

      assert PendingAdds.taken(build.id).state |> Enum.sort() == ["bring_items", "photos"]
    end

    test "except_id leaves a record's own names out, for its re-plan",
         %{build: build} do
      {:ok, a} = PendingAdds.claim(build.id, "A bring list")
      {:ok, b} = PendingAdds.claim(build.id, "A photo wall")
      {:ok, _} = PendingAdds.record_names(build.id, a["id"], %{state: ["bring_items"]})
      {:ok, _} = PendingAdds.record_names(build.id, b["id"], %{state: ["photos"]})

      assert PendingAdds.taken(build.id, a["id"]).state == ["photos"]
      assert PendingAdds.taken(build.id, b["id"]).state == ["bring_items"]
    end

    test "a failed addition frees its names again", %{build: build} do
      {:ok, rec} = PendingAdds.claim(build.id, "A scoreboard")
      {:ok, _} = PendingAdds.record_names(build.id, rec["id"], %{state: ["scores"]})
      assert PendingAdds.taken(build.id).state == ["scores"]

      {:ok, _} = PendingAdds.failed(build.id, rec["id"], "escalated")
      assert PendingAdds.taken(build.id).state == []
    end

    test "accepts atom and string keys from either side of the JSON boundary",
         %{build: build} do
      {:ok, a} = PendingAdds.claim(build.id, "atoms")
      {:ok, b} = PendingAdds.claim(build.id, "strings")

      {:ok, _} = PendingAdds.record_names(build.id, a["id"], %{state: ["from_atom"]})
      {:ok, _} = PendingAdds.record_names(build.id, b["id"], %{"state" => ["from_string"]})

      assert PendingAdds.taken(build.id).state |> Enum.sort() == ["from_atom", "from_string"]
    end
  end

  describe "the write is serialized" do
    test "concurrent claims do not lose each other", %{build: build} do
      # The bug this module exists to prevent, one layer down: without the
      # build-row lock these all read the same list and all but one append is
      # forgotten. 8 is enough to fail reliably on an unlocked implementation
      # and stays under @max_records.
      labels = for n <- 1..8, do: "addition #{n}"

      labels
      |> Enum.map(fn label ->
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
          PendingAdds.claim(build.id, label)
        end)
      end)
      |> Task.await_many(15_000)

      stored = PendingAdds.list(build.id) |> Enum.map(& &1["label"]) |> Enum.sort()
      assert stored == Enum.sort(labels)
    end

    test "concurrent name writes all land", %{build: build} do
      recs =
        for n <- 1..6 do
          {:ok, rec} = PendingAdds.claim(build.id, "addition #{n}")
          {rec, "key_#{n}"}
        end

      recs
      |> Enum.map(fn {rec, key} ->
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
          PendingAdds.record_names(build.id, rec["id"], %{state: [key]})
        end)
      end)
      |> Task.await_many(15_000)

      assert PendingAdds.taken(build.id).state |> Enum.sort() ==
               Enum.sort(for n <- 1..6, do: "key_#{n}")
    end
  end

  describe "just landed — what Undo reads" do
    test "a landing is remembered until it is undone", %{build: build} do
      :ok = PendingAdds.remember_landed(build.id, %{"id" => "pa_1", "label" => "A photo wall", "nid" => "n1"})

      assert %{"nid" => "n1", "label" => "A photo wall", "at" => at} = PendingAdds.get_landed(build.id, "pa_1")
      assert is_binary(at)

      :ok = PendingAdds.forget_landed(build.id, "pa_1")
      assert PendingAdds.get_landed(build.id, "pa_1") == nil
    end

    test "only a few are kept, newest first", %{build: build} do
      for n <- 1..10, do: PendingAdds.remember_landed(build.id, %{"id" => "pa_#{n}"})

      assert PendingAdds.get_landed(build.id, "pa_10")
      refute PendingAdds.get_landed(build.id, "pa_1")
    end

    test "Mimi's own add stays undoable for days – it is undone from the log", %{build: build} do
      two_days = DateTime.utc_now() |> DateTime.add(-2 * 86_400, :second) |> DateTime.to_iso8601()

      Sandbox.Store.put_quiet(build.id, "pending_adds_landed", %{
        "records" => [%{"id" => "pa_auto", "at" => two_days, "auto" => true}, %{"id" => "pa_tap", "at" => two_days}]
      })

      assert PendingAdds.get_landed(build.id, "pa_auto")
      refute PendingAdds.get_landed(build.id, "pa_tap")
    end

    test "an old landing is no longer undoable", %{build: build} do
      old = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.to_iso8601()
      Sandbox.Store.put_quiet(build.id, "pending_adds_landed", %{"records" => [%{"id" => "pa_old", "at" => old}]})

      assert PendingAdds.get_landed(build.id, "pa_old") == nil
    end
  end

  describe "ideas the host said no to" do
    test "a declined card is remembered once, per event", %{build: build} do
      assert PendingAdds.declined(build.id) == []

      :ok = PendingAdds.decline(build.id, "photo_wall")
      :ok = PendingAdds.decline(build.id, "photo_wall")
      :ok = PendingAdds.decline(build.id, "guestbook")

      assert Enum.sort(PendingAdds.declined(build.id)) == ["guestbook", "photo_wall"]
    end

    test "bad arguments are refused, not raised", %{build: build} do
      assert PendingAdds.decline(build.id, nil) == {:error, :bad_args}
      assert PendingAdds.declined(nil) == []
    end
  end

  describe "it cannot run away" do
    test "the list is capped, dropping the stalest rather than refusing",
         %{build: build} do
      for n <- 1..15, do: {:ok, _} = PendingAdds.claim(build.id, "addition #{n}")

      rows = PendingAdds.list(build.id)
      assert length(rows) == 12
      # Oldest dropped, newest kept: a wedged record can never block the host.
      labels = Enum.map(rows, & &1["label"])
      assert "addition 15" in labels
      refute "addition 1" in labels
    end

    test "a call for a record that does not exist changes nothing",
         %{build: build} do
      {:ok, rec} = PendingAdds.claim(build.id, "real")

      {:ok, _} = PendingAdds.record_names(build.id, "pa_nope", %{state: ["ghost"]})
      {:ok, _} = PendingAdds.landed(build.id, "pa_nope")

      assert [only] = PendingAdds.list(build.id)
      assert only["id"] == rec["id"]
      assert PendingAdds.taken(build.id).state == []
    end

    test "bad arguments are refused, not raised", %{build: build} do
      assert PendingAdds.claim(nil, "x") == {:error, :bad_args}
      assert PendingAdds.claim(build.id, nil) == {:error, :bad_args}
      assert PendingAdds.record_names(build.id, "pa_1", nil) == {:error, :bad_args}
      assert PendingAdds.landed(build.id, nil) == {:error, :bad_args}
      assert PendingAdds.list(nil) == []
      assert PendingAdds.get(build.id, nil) == nil
    end
  end
end
