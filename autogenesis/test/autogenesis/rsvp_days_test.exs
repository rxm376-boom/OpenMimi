defmodule Autogenesis.RsvpDaysTest do
  @moduledoc """
  MULTIDAY-PLAN §4 — "Which days?". Per-day RSVP as a platform RSVP option:
  declared by the page's Rsvp (`days: true`), asked only on an event that
  runs several days, answered as DAY NUMBERS, counted per day (plus-ones on
  every day picked), gated like transport (counts for everyone, names for
  hosts), exported as a Days column, and read by the countdown through
  `absent_keys/2`.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{GuestPrivacy, Repo, RsvpDays, Rsvps, Sandbox}
  alias Autogenesis.Builds.Draft

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp page(rsvp_props) do
    Jason.encode!(%{
      "initial_screen" => "home",
      "state" => %{},
      "screens" => %{
        "home" => %{"type" => "Page", "children" => [Map.merge(%{"type" => "Rsvp"}, rsvp_props)]}
      }
    })
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  # A Fri–Sun trip well in the future, so answers are open.
  defp trip(rsvp_props \\ %{"days" => true}) do
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "days-#{unique()}@example.com"})
    {:ok, b} = Sandbox.create_build(%{prompt: "lake weekend", raw_code: page(rsvp_props), owner_id: owner.id, title: "Lake Weekend"})
    {:ok, _} = Sandbox.set_lifecycle(b.id, "dated", "2031-10-03", last_day: "2031-10-05")
    {Sandbox.get_build!(b.id), owner}
  end

  defp ast(build), do: Jason.decode!(build.raw_code)

  # ── pure rules ────────────────────────────────────────────────────────────

  describe "the answer" do
    test "normalize keeps day numbers inside the span, sorted and unique; every day is the whole event" do
      assert RsvpDays.normalize([3, 1, 1, "2", 0, 9, "x"], 4) == [1, 2, 3]
      assert RsvpDays.normalize([1, 2, 3], 3) == []
      assert RsvpDays.normalize([], 3) == []
      assert RsvpDays.normalize(nil, 3) == []
    end

    test "numbers past the current span are ignored at read time, never deleted" do
      row = %{days: [2, 5]}
      assert RsvpDays.picked(row, 3) == [2]
      # The trip grows back: the stored answer is still there.
      assert RsvpDays.picked(row, 5) == [2, 5]
      # Every pick past the span reads as the whole event – they said going.
      assert RsvpDays.picked(%{days: [4, 5]}, 3) == [1, 2, 3]
      assert RsvpDays.picked(%{days: []}, 3) == [1, 2, 3]
    end

    test "plus-ones count on each picked day; maybe, no and pending never count" do
      {build, _} = trip()

      rows = [
        %{member_key: "a", status: "going", plus_ones: 1, approval: nil, item_key: "", days: [1, 2]},
        %{member_key: "b", status: "going", plus_ones: 0, approval: nil, item_key: "", days: []},
        %{member_key: "c", status: "maybe", plus_ones: 0, approval: nil, item_key: "", days: [1]},
        %{member_key: "d", status: "going", plus_ones: 0, approval: "pending", item_key: "", days: [3]}
      ]

      per_day = RsvpDays.headcount(build, rows)
      assert Enum.map(per_day, & &1["label"]) == ["Fri 3", "Sat 4", "Sun 5"]
      assert Enum.map(per_day, & &1["headcount"]) == [3, 3, 1]
      assert Enum.map(per_day, & &1["going"]) == [2, 2, 1]
      assert RsvpDays.line(per_day) == "3 on Fri 3 · 3 on Sat 4 · 1 on Sun 5"
    end

    test "the line is quiet when every day holds the same number" do
      assert RsvpDays.line([%{"label" => "Fri 3", "headcount" => 4}, %{"label" => "Sat 4", "headcount" => 4}]) == nil
      assert RsvpDays.line([]) == nil
    end
  end

  describe "when it is asked" do
    test "declared and several days" do
      {build, _} = trip()
      assert RsvpDays.asked?(build, ast(build))
    end

    test "ignored on a one-day event, and off without the prop" do
      {build, _} = trip()
      one_day = %{build | lifecycle_end: nil}
      refute RsvpDays.asked?(one_day, ast(build))
      assert RsvpDays.days(one_day) == []

      {plain, _} = trip(%{})
      refute RsvpDays.asked?(plain, ast(plain))
    end

    test "a per-session Rsvp never asks" do
      refute RsvpDays.declared?(Jason.decode!(page(%{"days" => true, "for" => "$run.id"})))
    end

    test "the heading is the host's to reword" do
      assert RsvpDays.label(Jason.decode!(page(%{"days" => true}))) == "Which days?"
      assert RsvpDays.label(Jason.decode!(page(%{"days" => true, "days_label" => "Which nights are you in?"}))) ==
               "Which nights are you in?"
    end
  end

  # ── the database path ─────────────────────────────────────────────────────

  describe "stored, gated, exported" do
    test "the answer is stored as day numbers and survives a moved event" do
      {build, _} = trip()
      {:ok, row} = Rsvps.set(build.id, "guest:a", %{"status" => "going", "days" => [1, 2]})
      assert row.days == [1, 2]

      # A host answering FOR them without days leaves the pick alone.
      {:ok, row} = Rsvps.set(build.id, "guest:a", %{"status" => "going", "plus_ones" => 1})
      assert row.days == [1, 2]

      # Move the whole trip a week: still days 1 and 2.
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", "2031-10-10", last_day: "2031-10-12")
      moved = Sandbox.get_build!(build.id)
      [first | _] = RsvpDays.headcount(moved, Rsvps.list(build.id))
      assert first["date"] == "2031-10-10" and first["headcount"] == 2
    end

    test "counts reach every viewer; who picked which days is the host's alone" do
      {build, owner} = trip()
      {:ok, _} = Rsvps.set(build.id, "guest:a", %{"status" => "going", "days" => [1]})
      {:ok, _} = Rsvps.set(build.id, "guest:b", %{"status" => "going"})

      payload = Rsvps.payload(build, [], "guest:b", Date.utc_today(), ast(build))
      days = payload["days"]
      assert days["asked"] == true
      assert days["label"] == "Which days?"
      assert Enum.map(days["days"], & &1["headcount"]) == [2, 1, 1]
      assert days["mine"] == [1, 2, 3]
      assert [%{"key" => "guest:a", "days" => [1], "labels" => "Fri 3"}] = days["people"]

      host = GuestPrivacy.gate_rsvp(payload, build, to_string(owner.id))
      assert length(host["days"]["people"]) == 1

      guest = GuestPrivacy.gate_rsvp(payload, build, "guest:b")
      assert guest["days"]["people"] == []
      assert Enum.map(guest["days"]["days"], & &1["headcount"]) == [2, 1, 1]
      assert guest["days"]["mine"] == [1, 2, 3]
    end

    test "absent_keys names the going guests who did not pick that day, and nobody else" do
      {build, _} = trip()
      {:ok, _} = Rsvps.set(build.id, "guest:a", %{"status" => "going", "days" => [1, 2]})
      {:ok, _} = Rsvps.set(build.id, "guest:b", %{"status" => "going"})
      {:ok, _} = Rsvps.set(build.id, "guest:c", %{"status" => "maybe", "days" => [1]})

      assert RsvpDays.absent_keys(build, ~D[2031-10-05]) == ["guest:a"]
      assert RsvpDays.absent_keys(build, ~D[2031-10-04]) == []
      # Not one of the event's days.
      assert RsvpDays.absent_keys(build, ~D[2031-10-06]) == []
      assert RsvpDays.headcount_on(build, ~D[2031-10-05]) == 1
      assert RsvpDays.headcount_on(build, ~D[2031-10-03]) == 2
      assert RsvpDays.headcount_on(build, ~D[2031-10-06]) == nil
    end

    test "through the channel: a going pick is normalized and stored; a maybe's pick is dropped" do
      {build, owner} = trip()

      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

      ref = push(socket, "rsvp_set", %{"status" => "going", "days" => [3, "1", 7]})
      assert_reply ref, :ok, _, 3000
      assert Rsvps.get(build.id, to_string(owner.id)).days == [1, 3]

      import Ecto.Query, only: [from: 2]

      assert [%{"picked" => 2, "of" => 3, "all" => false}] =
               Repo.all(from(f in "funnel_events", where: f.event == "rsvp_days_picked" and f.build_id == ^build.id, select: f.props))

      # Every day picked is stored as the whole event.
      ref = push(socket, "rsvp_set", %{"status" => "going", "days" => [1, 2, 3]})
      assert_reply ref, :ok, _, 3000
      assert Rsvps.get(build.id, to_string(owner.id)).days == []

      ref = push(socket, "rsvp_set", %{"status" => "going", "days" => [2]})
      assert_reply ref, :ok, _, 3000
      ref = push(socket, "rsvp_set", %{"status" => "maybe", "days" => [1]})
      assert_reply ref, :ok, _, 3000
      assert Rsvps.get(build.id, to_string(owner.id)).days == [2]
    end

    test "absent_keys is empty when the question is not asked" do
      {plain, _} = trip(%{})
      {:ok, _} = Rsvps.set(plain.id, "guest:a", %{"status" => "going", "days" => [1]})
      assert RsvpDays.absent_keys(plain, ~D[2031-10-05]) == []
    end

    test "the guest list download gains a Days column only where it is asked" do
      {build, _} = trip()
      {:ok, _} = Rsvps.set(build.id, "guest:a", %{"status" => "going", "days" => [1, 3]})
      {:ok, _} = Rsvps.set(build.id, "guest:b", %{"status" => "going"})
      {:ok, _} = Rsvps.set(build.id, "guest:c", %{"status" => "no"})

      {_name, csv} = Autogenesis.GuestList.csv(build, ast(build))
      assert csv =~ "Days"
      assert csv =~ "Fri 3, Sun 5"
      assert csv =~ "All days"

      {plain, _} = trip(%{})
      {_name, csv} = Autogenesis.GuestList.csv(plain, ast(plain))
      refute csv =~ "Days"
    end
  end

  # ── the one writer ────────────────────────────────────────────────────────

  describe "set_style" do
    defp tree(props) do
      %{"ui" => %{"type" => "Page", "nid" => "n_page", "children" => [Map.merge(%{"type" => "Rsvp", "nid" => "n_rsvp"}, props)]}}
    end

    defp set(ast, props), do: Draft.apply_node_op(ast, "set_style", ["ui", "children", 0], "Rsvp", Map.put(props, "nid", "n_rsvp"))
    defp block(ast), do: get_in(ast, ["ui", "children", Access.at(0)])

    test "days is a switch: false is stored, a stranger value refused, \"\" clears" do
      {:ok, out} = set(tree(%{}), %{"days" => true})
      assert block(out)["days"] == true
      {:ok, out} = set(out, %{"days" => false})
      assert block(out)["days"] == false
      {:ok, out} = set(out, %{"days" => "weekends"})
      assert block(out)["days"] == false
      {:ok, out} = set(out, %{"days" => ""})
      refute Map.has_key?(block(out), "days")
    end

    test "days_label takes the host's words, trimmed and capped, and \"\" goes back to the default" do
      {:ok, out} = set(tree(%{}), %{"days_label" => "  Which nights\nare you in?  "})
      assert block(out)["days_label"] == "Which nights are you in?"
      {:ok, out} = set(out, %{"days_label" => String.duplicate("a", 90)})
      assert String.length(block(out)["days_label"]) == 60
      {:ok, out} = set(out, %{"days_label" => ""})
      refute Map.has_key?(block(out), "days_label")
    end

    test "all three actors can reach it" do
      assert "days" in Draft.style_props() and "days" in Autogenesis.StructuralEdit.style_props()
      assert "days_label" in Draft.style_props() and "days_label" in Autogenesis.StructuralEdit.style_props()
    end
  end
end
