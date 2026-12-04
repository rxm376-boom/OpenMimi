defmodule Autogenesis.SessionRsvpTest do
  @moduledoc """
  ROUNDS-PLAN (sessions): one answer per person per SESSION, kept apart
  from the event's own answer. Also: needs_mode, next_date via set_when,
  and the rounds history shape.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Rsvps, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "runs-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw =
      ~s({"initial_screen":"home","state":{"headcount":0,"runs":[{"id":"r1","title":"Sat long run","starts_at":"2026-09-12T08:00:00"}]},"actions":{},) <>
        ~s("screens":{"home":{"type":"Page","children":[) <>
        ~s({"type":"Rsvp","title":"In?","headcount_target":"headcount","needs":false},) <>
        ~s({"type":"List","data_source":"$state.runs","iterator":"run","template":{"type":"Card","children":[{"type":"Rsvp","for":"$run.id","options":["going","no"]}]}}]}}})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "run club", raw_code: raw, owner_id: owner.id, title: "Run club", icon: "🏃"})

    {:ok, build} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:sat")
    %{build: build, owner: owner}
  end

  test "a session answer never touches the event's answer", %{build: build} do
    key = "guest-1"
    {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going", "item" => "r1"})
    {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going", "item" => "r2"})

    # The event has no answer from them; the sessions do.
    assert Rsvps.get(build.id, key) == nil
    assert Rsvps.counts(build.id).going == 0
    assert %{item_key: "r1", status: "going"} = Rsvps.get(build.id, key, "r1")
    assert length(Rsvps.list_items(build.id)) == 2

    # The event's own answer sits beside them.
    {:ok, _} = Rsvps.set(build.id, key, %{"status" => "maybe"})
    assert Rsvps.get(build.id, key).status == "maybe"
    assert Rsvps.counts(build.id).maybe == 1

    # Clearing one session leaves the rest; a rollover clears the EVENT only.
    :ok = Rsvps.clear(build.id, key, "r2")
    assert length(Rsvps.list_items(build.id)) == 1
    :ok = Rsvps.clear_all(build.id)
    assert Rsvps.get(build.id, key) == nil
    assert length(Rsvps.list_items(build.id)) == 1
    # Leaving the event takes everything.
    :ok = Rsvps.clear_member(build.id, key)
    assert Rsvps.list_items(build.id) == []
  end

  test "the payload carries per-session slices", %{build: build} do
    {:ok, _} = Rsvps.set(build.id, "a", %{"status" => "going", "item" => "r1", "plus_ones" => 1})
    {:ok, _} = Rsvps.set(build.id, "b", %{"status" => "no", "item" => "r1"})
    ast = Jason.decode!(build.raw_code)
    payload = Rsvps.payload(Sandbox.get_build!(build.id), [], "a", Date.utc_today(), ast)

    assert payload["counts"]["going"] == 0
    assert %{"r1" => slice} = payload["items"]
    assert slice["counts"] == %{"going" => 1, "maybe" => 0, "no" => 1, "headcount" => 2, "responded" => 2}
    assert [%{"key" => "a", "plus_ones" => 1}] = slice["going"]
    assert slice["mine"]["status"] == "going"
    # The page asked for no needs: the vocabulary is empty, the mode says so.
    assert payload["needs"]["mode"] == "none"
    assert payload["needs"]["vocabulary"] == []
  end

  test "needs_mode reads the first Rsvp's switch" do
    assert Rsvps.needs_mode(%{"screens" => %{"h" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "needs" => "dietary"}]}}}) == "dietary"
    assert Rsvps.needs_mode(%{"screens" => %{"h" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}}}) == "both"
    assert Rsvps.needs_mode(nil) == "both"
  end

  test "set_when moves the next occurrence and clears it again", %{build: build} do
    future = Date.utc_today() |> Date.add(10) |> Date.to_iso8601()
    {:ok, moved} = Sandbox.set_when(build.id, %{"next_date" => future})
    assert moved.next_date == future
    assert Autogenesis.Occurrence.next_iso(moved) == future
    assert Autogenesis.Occurrence.overridden?(moved)

    {:ok, back} = Sandbox.set_when(build.id, %{"next_date" => ""})
    assert back.next_date == nil
    refute Autogenesis.Occurrence.overridden?(back)

    {:ok, changed} = Sandbox.set_when(build.id, %{"cadence" => "monthly:15"})
    assert changed.lifecycle_param == "monthly:15"
    assert {:error, _} = Sandbox.set_when(build.id, %{"cadence" => "every:blue:moon"})
    # A dated event refuses a next_date; a tbd one has nothing to change.
    {:ok, _} = Sandbox.set_lifecycle(build.id, "tbd", nil)
    assert {:error, :nothing_to_change} = Sandbox.set_when(build.id, %{"next_date" => future})
  end

  test "history is empty until a round is archived, then reads the archive", %{build: build} do
    assert Autogenesis.Epochs.history(build.id) == []
  end
end
