defmodule AutogenesisWeb.SixteenthFollowupWalksTest do
  @moduledoc """
  The sixteenth follow-up walks (Oct 22 2026, Journeys 72–73 – Orchard Table
  and Afterword; MANUAL-LIFECYCLE-AUDIT-2026-10-09's sixteenth section): the
  server's half.

    * F97 – a refused table move deleted the guest's old seat.
    * F14 – a pair let in off the line came in without the mains they chose.
    * F75 – a double-click on a plain Add button wrote the same row twice.
    * And the bounded observations: the pulse counted seat rows, not people;
      the line sat under No answer; a freed chair read "bring it"; a writing
      call asked about food.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Collections, Repo, Rsvps, Sandbox}
  alias Autogenesis.ActionExecutor.Values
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
  defp toasts(effects), do: for({:toast, msg, _} <- effects, do: msg)

  # ── F97 ────────────────────────────────────────────────────────────────

  # Orchard (4 chairs): Nora's pair and Drew's pair. Garden (5): Ellis's three.
  defp orchard_table do
    owner = user("orchard")
    ast = template("seated-dinner")
    tables = [%{"id" => "orchard", "name" => "Orchard", "seats" => 4}, %{"id" => "garden", "name" => "Garden", "seats" => 5}]
    state = Map.put(ast["state"], "tables", tables)
    {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Orchard Table"})
    StateServer.update(b.id, fn _ -> {state, state} end)

    for {who, table, party} <- [{"nora", "orchard", 2}, {"drew", "orchard", 2}, {"ellis", "garden", 3}] do
      Collections.insert(b.id, "seats", %{"id" => "s-#{who}", "table_id" => table, "name" => String.capitalize(who), "user_id" => who, "party" => party, "created_by" => who})
    end

    {b, ast, state}
  end

  defp take_seat(b, ast, state, who, table, party \\ 2) do
    ctx = %{"build_id" => b.id, "caller_id" => who, "caller_name" => String.capitalize(who), "caller_party" => party, "ast" => ast}
    state = Map.put(state, "seats", Collections.list(b.id, "seats"))
    ActionExecutor.execute(Map.put(ast["actions"]["take_seat"], "payload", %{"table_id" => table}), Values.recompute_derived_keys(state, ast), ctx)
  end

  defp seating(b), do: b.id |> Collections.list("seats") |> Map.new(&{&1["user_id"], &1["table_id"]})

  describe "F97 – a refused move keeps the seat you had" do
    test "two pairs race for Garden's last two chairs: one moves, the other stays at Orchard" do
      {b, ast, state} = orchard_table()

      {_s, effects} = take_seat(b, ast, state, "drew", "garden")
      assert "That's your seat." in toasts(effects)

      {_s, effects} = take_seat(b, ast, state, "nora", "garden")
      assert toasts(effects) == ["That table is full – pick another."]
      assert seating(b) == %{"nora" => "orchard", "drew" => "garden", "ellis" => "garden"}
    end

    test "a move within the table, a first seat, and a repeat tap each leave one row a person" do
      {b, ast, state} = orchard_table()
      # Orchard is full with the two pairs; Nora choosing it again is no move.
      {_s, effects} = take_seat(b, ast, state, "nora", "orchard")
      assert "That's your seat." in toasts(effects)
      # Sam's pair takes Garden's last two chairs, and a second tap stays one booking.
      take_seat(b, ast, state, "sam", "garden")
      take_seat(b, ast, state, "sam", "garden")
      rows = Collections.list(b.id, "seats")
      assert Enum.count(rows, &(&1["user_id"] == "nora")) == 1
      assert Enum.count(rows, &(&1["user_id"] == "sam")) == 1
      assert seating(b)["sam"] == "garden"
      # A newcomer finds both tables full and is told so, with nothing written.
      {_s, effects} = take_seat(b, ast, state, "casey", "orchard", 1)
      assert toasts(effects) == ["That table is full – pick another."]
      refute Map.has_key?(seating(b), "casey")
    end

    test "a page built as delete-then-insert is repaired into the same one write" do
      ast = %{
        "actions" => %{
          "take_seat" => %{
            "type" => "sequence",
            "steps" => [
              %{"type" => "collection_delete", "collection" => "seats", "match_key" => "user_id", "match_value" => "$context.caller_id", "own_only" => true},
              %{"type" => "collection_insert", "collection" => "seats", "value_source" => %{"table_id" => "$action_payload.table_id", "user_id" => "$context.caller_id"}},
              %{"type" => "show_toast", "message" => "Seated."}
            ]
          },
          # A delete of something else then an add is left alone.
          "swap" => %{
            "type" => "sequence",
            "steps" => [
              %{"type" => "collection_delete", "collection" => "notes", "match_key" => "id", "match_value" => "$action_payload.id"},
              %{"type" => "collection_insert", "collection" => "notes", "value_source" => %{"user_id" => "$context.caller_id"}}
            ]
          }
        }
      }

      repaired = Autogenesis.ActionShapeRepair.repair(ast)
      [upsert, toast] = repaired["actions"]["take_seat"]["steps"]
      assert upsert["type"] == "collection_upsert"
      assert upsert["match_key"] == "user_id"
      assert upsert["match_value"] == "$context.caller_id"
      assert toast["type"] == "show_toast"
      assert Enum.map(repaired["actions"]["swap"]["steps"], & &1["type"]) == ~w(collection_delete collection_insert)
    end

    test "the pulse counts the people seated, not the bookings" do
      {b, ast, state} = orchard_table()
      state = Map.put(state, "seats", Collections.list(b.id, "seats"))
      assert Values.recompute_derived_keys(state, ast)["seats_taken"] == 7
    end
  end

  # ── F14 ────────────────────────────────────────────────────────────────

  describe "F14 – the mains a refused pair chose come in with them" do
    test "cleaned against the questions asked: each person's main, the needs and the note" do
      ast = template("seated-dinner")

      party =
        Autogenesis.DayCapacity.waiting_party(
          %{
            "plus_ones" => 1,
            "guests" => ["Alex Park"],
            "answers" => %{"main_course" => "Fish", "made_up" => "x", "_party" => [%{"main_course" => "Vegetarian"}]},
            "needs" => %{"dietary" => ["vegetarian", "nonsense"], "note" => " Window seat please "}
          },
          ast
        )

      assert party["answers"] == %{"main_course" => "Fish", "_party" => [%{"main_course" => "Vegetarian"}]}
      assert party["needs"] == %{"dietary" => ["vegetarian"], "note" => "Window seat please"}

      # Somebody alone who answered still has something to keep.
      assert %{"answers" => %{"main_course" => "Beef"}} = Autogenesis.DayCapacity.waiting_party(%{"answers" => %{"main_course" => "Beef"}}, ast)
    end

    test "let in off the line: going with Alex, both mains, the note" do
      owner = user("orchard-host")
      ast = template("seated-dinner")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Orchard Table"})
      {:ok, _} = Sandbox.set_event_details(b.id, %{"capacity" => 2})
      b = Sandbox.get_build!(b.id)
      [sam, drew] = for t <- ~w(sam drew), do: user(t)
      for u <- [sam, drew], do: :ok = Sandbox.add_member(b, u.id, "invite")
      {:ok, _} = Rsvps.set(b.id, to_string(sam.id), %{"status" => "going", "plus_ones" => 1})

      party =
        Autogenesis.DayCapacity.waiting_party(
          %{"plus_ones" => 1, "guests" => ["Alex Park"], "answers" => %{"main_course" => "Fish", "_party" => [%{"main_course" => "Beef"}]}, "needs" => %{"note" => "Nut allergy"}},
          ast
        )

      Collections.insert(b.id, Rsvps.waitlist_collection(ast), %{"id" => "w-drew", "name" => "Drew", "customer_token" => to_string(drew.id), "party" => party})

      {:ok, _} = Rsvps.set(b.id, to_string(sam.id), %{"status" => "no"})
      assert {:ok, _} = Autogenesis.Manager.run(Sandbox.get_build!(b.id), "admit_next", %{"key" => to_string(drew.id)})

      r = Rsvps.get(b.id, to_string(drew.id))
      assert r.status == "going"
      assert r.plus_ones == 1
      assert r.answers["main_course"] == "Fish"
      assert r.answers["_party"] == [%{"main_course" => "Beef"}]
      assert r.note == "Nut allergy"
    end

    test "a page that names its own line keeps the party to the hosts" do
      owner = user("rsvp-line")
      ast = template("event-rsvp")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Line"})
      scopes = AutogenesisWeb.BuildChannel.Writes.scopes_for(b)
      assert get_in(scopes, ["waitlist", "hide_fields", "party"]) == %{}
      # The page's own rule for the note stays as written.
      assert get_in(scopes, ["waitlist", "hide_fields", "note"]) == %{"read_roles" => ["owner"]}
    end
  end

  # ── F75 ────────────────────────────────────────────────────────────────

  describe "F75 – one submit, one row" do
    defp club do
      owner = user("afterword")
      ast = template("online-club")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Afterword"})
      {b, ast}
    end

    defp socket(b), do: %Phoenix.Socket{assigns: %{build_id: b.id}}

    test "a double-click on Add it sends the draft once" do
      {b, ast} = club()
      add = ast["actions"]["add_prep"]
      params = %{"payload" => nil, "local_state" => %{"prep_what" => "500-word scene"}}

      assert :ok = AutogenesisWeb.BuildChannel.Writes.draft_submit_once(socket(b), b.id, "nora", "add_prep", add, params)
      assert {:reply, {:ok, _}, _} = AutogenesisWeb.BuildChannel.Writes.draft_submit_once(socket(b), b.id, "nora", "add_prep", add, params)

      # Somebody else's identical words are their own submit; so is a new draft.
      assert :ok = AutogenesisWeb.BuildChannel.Writes.draft_submit_once(socket(b), b.id, "jordan", "add_prep", add, params)
      assert :ok = AutogenesisWeb.BuildChannel.Writes.draft_submit_once(socket(b), b.id, "nora", "add_prep", add, put_in(params, ["local_state", "prep_what"], "A villanelle"))
    end

    test "a control that clears no draft is never held" do
      {b, _ast} = club()
      tally = %{"type" => "increment", "target" => "$state.count"}
      params = %{"payload" => nil, "local_state" => %{}}
      assert :ok = AutogenesisWeb.BuildChannel.Writes.draft_submit_once(socket(b), b.id, "nora", "tally", tally, params)
      assert :ok = AutogenesisWeb.BuildChannel.Writes.draft_submit_once(socket(b), b.id, "nora", "tally", tally, params)
    end
  end

  # ── Observations ───────────────────────────────────────────────────────

  describe "the bounded observations" do
    test "somebody in line is marked waiting on People, never No answer" do
      owner = user("orchard-people")
      ast = template("seated-dinner")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Orchard Table"})
      Collections.insert(b.id, Rsvps.waitlist_collection(ast), %{"id" => "w1", "name" => "Drew", "customer_token" => "drew"})

      [drew, sam] =
        AutogenesisWeb.BuildChannel.Access.with_waiting([%{"user_id" => "drew"}, %{"user_id" => "sam"}], Sandbox.get_build!(b.id))

      assert drew["waiting"] == true
      refute Map.has_key?(sam, "waiting")
    end

    test "a freed chair asks if someone wants it" do
      [row] = Autogenesis.ClaimRelease.desk_rows([%{"items" => ["Orchard"], "trigger" => "leave"}], ["Orchard"])
      assert row.detail == "Ask the group if someone wants it"
    end

    test "a writing call held on a link asks nothing about food unless its page does" do
      owner = user("afterword-needs")
      ast = template("online-club")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Afterword"})
      b = b |> Ecto.Changeset.change(%{channel: "virtual"}) |> Repo.update!()
      assert Rsvps.needs_mode(ast, b) == "none"

      declared = update_in(ast, ["screens"], &put_needs(&1))
      assert Rsvps.needs_mode(declared, b) == "dietary"
      assert Rsvps.needs_mode(ast, %{b | channel: "in_person"}) == "both"
    end
  end

  defp put_needs(%{"type" => "Rsvp"} = node), do: Map.put(node, "needs", "dietary")
  defp put_needs(%{} = m), do: Map.new(m, fn {k, v} -> {k, put_needs(v)} end)
  defp put_needs(l) when is_list(l), do: Enum.map(l, &put_needs/1)
  defp put_needs(v), do: v
end
