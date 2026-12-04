defmodule AutogenesisWeb.FifteenthFollowupWalksTest do
  @moduledoc """
  The fifteenth follow-up walks (Oct 22 2026, Journeys 70–71 – Sidequest
  Doubles and Common Voice; MANUAL-LIFECYCLE-AUDIT-2026-10-09's fifteenth
  section): the server's half.

    * F94 – a losing semifinalist withdrew and the old semifinal decided the
      new final.
    * F95 – a pair refused the last places was let in off the line as one
      person, no team, no partner.
    * F96 – link guests the host kept on going invite-only were refused on
      the same device.
    * F67 – a copied choir came back with the band template's songs.
  """
  use ExUnit.Case

  alias Autogenesis.{BracketGate, Collections, Participants, Repo, Rsvps, Sandbox}
  alias AutogenesisWeb.BuildChannel.Access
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

  # ── F94 ────────────────────────────────────────────────────────────────

  describe "F94 – a result decides its match only between the sides it was played by" do
    @semi %{"match_id" => "r1m0", "winner" => "Double Shot", "loser" => "Lucky Dice"}

    test "Lucky Dice withdraws: the semifinal no longer decides a final against Spare Change" do
      assert BracketGate.decided_between([@semi], "Double Shot", "Lucky Dice") == "Double Shot"
      assert BracketGate.decided_between([@semi], "Double Shot", "Spare Change") == nil

      # Through the gate's own walk: two teams left, r1m0 is the final and open.
      assert BracketGate.pairing(["Double Shot", "Spare Change"], %{"r1m0" => [@semi]}, "r1m0") == {"Double Shot", "Spare Change"}

      # Lucky Dice back: the semifinal stands again and the final is theirs to play.
      names = ["Double Shot", "Lucky Dice", "Spare Change"]
      assert BracketGate.pairing(names, %{"r1m0" => [@semi]}, "r2m0") == {"Double Shot", "Spare Change"}
    end

    test "a result recorded before results named the loser still counts by its winner" do
      assert BracketGate.decided_between([%{"match_id" => "r1m0", "winner" => "A"}], "A", "B") == "A"
    end

    test "the tournament records who it was against, once per pairing" do
      advance = template("table-tournament")["actions"]["advance"]
      assert advance["unique_by"] == "pairing"
      assert advance["value_source"]["loser"] == "$action_payload.loser"
      assert advance["value_source"]["pairing"] == "$action_payload.pairing"
      {_ids, {:map, keys, _words}} = Autogenesis.ComponentReference.action_payloads()["Bracket"]
      assert keys == ~w(match_id winner loser pairing round)
    end

    test "Memories draws how it finished" do
      after_screen = Jason.encode!(template("table-tournament")["screens"]["after"])
      assert after_screen =~ ~s("title":"How it finished")
    end
  end

  # ── F95 ────────────────────────────────────────────────────────────────

  describe "F95 – the party that waits comes in whole" do
    defp cafe do
      owner = user("sidequest")
      page = %{"initial_screen" => "home", "state" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "waitlist" => "waitlist"}]}}}
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(page), owner_id: owner.id, title: "Sidequest Doubles"})
      {:ok, _} = Sandbox.set_event_details(b.id, %{"capacity" => 6})
      Sandbox.get_build!(b.id)
    end

    test "cleaned on the way in" do
      assert Autogenesis.DayCapacity.waiting_party(%{"plus_ones" => 1, "team" => " Night Owls ", "guests" => ["Alex Chen", ""]}) ==
               %{"plus_ones" => 1, "team" => "Night Owls", "guests" => ["Alex Chen"]}

      assert Autogenesis.DayCapacity.waiting_party(%{"plus_ones" => 0}) == nil
      assert Autogenesis.DayCapacity.waiting_party(nil) == nil
    end

    test "admitted as the pair, only once two places are free" do
      b = cafe()
      ast = Jason.decode!(b.raw_code)
      [one, two, three, riley] = for t <- ~w(one two three riley), do: user(t)
      for u <- [one, two, three, riley], do: :ok = Sandbox.add_member(b, u.id, "invite")
      for u <- [one, two, three], do: {:ok, _} = Rsvps.set(b.id, to_string(u.id), %{"status" => "going", "plus_ones" => 1})

      coll = Rsvps.waitlist_collection(ast)

      Collections.insert(b.id, coll, %{
        "id" => "w-riley",
        "name" => "Riley",
        "customer_token" => to_string(riley.id),
        "party" => %{"plus_ones" => 1, "team" => "Night Owls", "guests" => ["Alex Chen"]}
      })

      assert {:error, "No room for them yet – raise the limit first."} =
               Autogenesis.Manager.run(Sandbox.get_build!(b.id), "admit_next", %{"key" => to_string(riley.id)})

      # One pair says Can't: two places, the pair comes in whole.
      {:ok, _} = Rsvps.set(b.id, to_string(three.id), %{"status" => "no"})
      assert {:ok, _} = Autogenesis.Manager.run(Sandbox.get_build!(b.id), "admit_next", %{"key" => to_string(riley.id)})

      r = Rsvps.get(b.id, to_string(riley.id))
      assert r.status == "going"
      assert r.plus_ones == 1
      assert r.team == "Night Owls"
      assert Autogenesis.Guests.names(r) == ["Alex Chen"]
      assert Rsvps.waiting_row(b.id, ast, to_string(riley.id)) == nil
    end
  end

  # ── F96 ────────────────────────────────────────────────────────────────

  describe "F96 – a guest the host kept comes back in" do
    test "on invite-only, the kept guest's device opens it; an outsider's does not" do
      owner = user("common-voice")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: ~s({"screens":{}}), owner_id: owner.id, title: "Common Voice"})
      {:ok, b} = Sandbox.set_visibility(b.id, "link", owner.id)

      {:ok, _} = Participants.upsert(b.id, "guest:taylor-#{unique()}", %{"name" => "Taylor"})
      [p] = Participants.list_link(b.id)
      assert Sandbox.keep_link_participants(b.id, [p.token]) == 1
      {:ok, b} = Sandbox.set_visibility(b.id, "private", owner.id)

      assert {:ok, _, :guest} = Access.authorize_join(b.id, nil, p.token, nil, b.share_token)
      assert {:error, :denied} = Access.authorize_join(b.id, nil, "guest:stranger-#{unique()}", nil, b.share_token)
    end

    test "a guest not allowed back stays out" do
      owner = user("common-voice-ban")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: ~s({"screens":{}}), owner_id: owner.id, title: "Common Voice"})
      {:ok, b} = Sandbox.set_visibility(b.id, "link", owner.id)
      {:ok, _} = Participants.upsert(b.id, "guest:riley-#{unique()}", %{"name" => "Riley"})
      [p] = Participants.list_link(b.id)
      Sandbox.keep_link_participants(b.id, [p.token])
      {:ok, b} = Sandbox.set_visibility(b.id, "private", owner.id)
      Autogenesis.EventBans.ban(b.id, p.token)

      assert {:error, :removed} = Access.authorize_join(b.id, nil, p.token, nil, b.share_token)
    end
  end

  # ── F67 ────────────────────────────────────────────────────────────────

  describe "F67 – a choir's songbook comes along, its progress starting again" do
    test "the copy keeps the songs and notes; each song is back to Learning" do
      owner = user("common-voice-copy")
      ast = template("band-practice")

      songs = [
        %{"id" => "s1", "title" => "Dona Nobis Pacem", "note" => "Three-part round", "status" => "Gig ready"},
        %{"id" => "s2", "title" => "Lean on Me", "note" => "Altos lead the verse", "status" => "Rusty"}
      ]

      state = Map.put(ast["state"], "songs", songs)
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Common Voice"})
      StateServer.update(b.id, fn _ -> {state, state} end)

      {:ok, copy, _} = Autogenesis.Reuse.fork_with(Repo.get!(Sandbox.Build, b.id), owner.id, %{"people" => "none"})
      copied = AutogenesisWeb.BuildChannel.Writes.read_app_state(copy.id, "internal")["songs"]

      assert Enum.map(copied, &{&1["title"], &1["note"], &1["status"]}) == [
               {"Dona Nobis Pacem", "Three-part round", "Learning"},
               {"Lean on Me", "Altos lead the verse", "Learning"}
             ]
    end
  end
end
