defmodule AutogenesisWeb.SeventeenthFollowupWalksTest do
  @moduledoc """
  The seventeenth follow-up walks (Oct 22 2026, Journeys 74–76 – Saffron &
  Slate, Fieldwork and Stilllight; MANUAL-LIFECYCLE-AUDIT-2026-10-09's
  seventeenth section): the server's half.

    * F102 – a portrait customer's contact and private note reached every
      visitor's payload.
    * F98 – the kit form offered derived flags as fields and a date picker
      for a stock threshold.
    * F99 – stocked kit read as unclaimed jobs; a claimed low line was
      "nobody has claimed".
    * F100 – a guest could not release their own restock pledge.
    * And the bounded ones: the archive's "Red torches – Red torches", and the
      appointment board's full, paused and After cases.
  """
  use ExUnit.Case

  alias Autogenesis.{Claims, Collections, Repo, Sandbox, StateProjection}
  alias AutogenesisWeb.BuildChannel.Writes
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

  defp build(slug, ast \\ nil) do
    owner = user(slug)
    {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast || template(slug)), owner_id: owner.id, title: slug})
    {Sandbox.get_build!(b.id), owner}
  end

  # ── F102 ───────────────────────────────────────────────────────────────

  describe "F102 – a booking's private fields stay with the booker and the hosts" do
    @slots [
      %{"id" => "s1", "label" => "13:00", "available" => false, "name" => "Asha", "contact" => "asha@example.com", "note" => "No photos online, please", "customer_token" => "g:asha"},
      %{"id" => "s2", "label" => "13:30", "available" => true, "name" => "", "contact" => "", "note" => "", "customer_token" => ""}
    ]

    defp project(b, state, who), do: StateProjection.project(state, Writes.scopes_for(b), Writes.scope_viewer(who, b))
    defp slot(state, id), do: Enum.find(state["slots"], &(&1["id"] == id))

    test "a fresh visitor gets the slot and whether it is free, nothing of Asha's" do
      {b, _owner} = build("tutor-schedule")
      s1 = %{"slots" => @slots} |> then(&project(b, &1, "g:stranger")) |> slot("s1")
      assert s1 == %{"id" => "s1", "label" => "13:00", "available" => false}
    end

    test "Asha keeps her own row whole; the host reads everything" do
      {b, owner} = build("tutor-schedule")
      assert %{"contact" => "asha@example.com", "note" => "No photos online, please"} = %{"slots" => @slots} |> then(&project(b, &1, "g:asha")) |> slot("s1")
      assert %{"name" => "Asha", "contact" => "asha@example.com"} = %{"slots" => @slots} |> then(&project(b, &1, owner.id)) |> slot("s1")
    end

    test "a derived list over the slots is redacted the same way" do
      ast =
        template("tutor-schedule")
        |> put_in(["derived_keys", "taken_slots"], %{"from" => "array_filter", "source" => "slots", "match_key" => "available", "match_value" => false})

      {b, _owner} = build("tutor-schedule", ast)
      [row] = project(b, %{"slots" => @slots, "taken_slots" => [hd(@slots)]}, "g:stranger")["taken_slots"]
      refute Map.has_key?(row, "contact")
      refute Map.has_key?(row, "note")
    end

    test "a Waitlist block's note is the hosts' and the waiter's" do
      {b, owner} = build("tutor-schedule")
      state = %{"waitlist" => [%{"id" => "w1", "name" => "Will", "note" => "Any afternoon", "customer_token" => "g:will"}]}
      refute Map.has_key?(hd(project(b, state, "g:stranger")["waitlist"]), "note")
      assert hd(project(b, state, "g:will")["waitlist"])["note"] == "Any afternoon"
      assert hd(project(b, state, owner.id)["waitlist"])["note"] == "Any afternoon"
    end

    test "a field called contact is a contact field by default" do
      assert StateProjection.pii_field?("contact")
      assert StateProjection.pii_field?("buyer_contact")
      refute StateProjection.pii_field?("contact_preference_shown")
    end
  end

  # ── F98 ────────────────────────────────────────────────────────────────

  describe "F98 – the kit form writes what the kit stores" do
    test "name, place, how many and a numeric threshold; no derived flags" do
      repaired = Autogenesis.ManagedListRepair.repair(template("gear-locker"))
      form = find_node(repaired, &(&1["type"] == "CollectionForm" and &1["collection"] == "gear"))
      fields = Map.new(form["fields"], &{&1["key"], &1["type"]})

      assert Map.keys(fields) |> Enum.sort() == ~w(location name qty reorder_at)
      assert fields["reorder_at"] == "number"
      assert fields["qty"] == "number"
    end

    test "without a schema, fields a derivation adds still never reach the form" do
      ast =
        template("gear-locker")
        |> Map.update!("schemas", &Map.delete(&1, "gear"))

      repaired = Autogenesis.ManagedListRepair.repair(ast)
      keys = find_node(repaired, &(&1["type"] == "CollectionForm" and &1["collection"] == "gear"))["fields"] |> Enum.map(& &1["key"])
      refute "low" in keys
      refute "im_grabbing" in keys
      refute "pledged" in keys
    end
  end

  # ── F99 ────────────────────────────────────────────────────────────────

  describe "F99 – a kit line is a job only while it runs low" do
    @gear [
      %{"id" => "red", "name" => "Red torches", "qty" => 0, "reorder_at" => 1, "low" => true},
      %{"id" => "aa", "name" => "AA battery packs", "qty" => 0, "reorder_at" => 2, "low" => true},
      %{"id" => "cloth", "name" => "Microfibre cloths", "qty" => 3, "reorder_at" => 1, "low" => false}
    ]

    test "stocked cloths are no job; the pledged lines are covered, not unclaimed" do
      [spec] = Claims.declared_specs(template("gear-locker"))
      fills = [%{"item_id" => "red", "user_name" => "Tess Vale", "user_id" => "g:tess"}, %{"item_id" => "aa", "user_name" => "Rory Shaw", "user_id" => "g:rory"}]
      items = Claims.parse_items(@gear, fills, spec)

      assert Enum.map(items, & &1.item) == ["Red torches", "AA battery packs"]
      assert Enum.all?(items, & &1.claimed?)
    end

    test "a pledge for a stocked line is refused, a low one is taken once" do
      [spec] = Claims.declared_specs(template("gear-locker"))
      refute Claims.quota_reached?(spec, @gear, [], %{"item_id" => "red"})
      assert Claims.quota_reached?(spec, @gear, [%{"item_id" => "red"}], %{"item_id" => "red"})
      assert Claims.quota_reached?(spec, @gear, [], %{"item_id" => "cloth"})
    end

    test "the page's counts say three different things" do
      ast = template("gear-locker")
      state = Map.merge(ast["state"], %{"gear" => Enum.map(@gear, &Map.delete(&1, "low")), "restock_claims" => [%{"item_id" => "red", "user_id" => "g:tess"}]})
      d = Autogenesis.ActionExecutor.Values.recompute_derived_keys(state, ast)
      assert {d["low_count"], d["low_covered"], d["low_open"]} == {2, 1, 1}
      assert ast["pulse"] =~ "low_covered"
    end
  end

  # ── F100 ───────────────────────────────────────────────────────────────

  describe "F100 – the pledge's maker can take it back" do
    test "Never mind is not held to the kit line's author" do
      repaired = Autogenesis.AstRepair.Forms.propagate_own_only(template("gear-locker"))
      never_mind = find_node(repaired, &(&1["action_id"] == "drop_restock"))
      refute Map.has_key?(never_mind, "own_only")
      # The server still holds the delete to the caller's own pledge.
      assert get_in(repaired, ["actions", "drop_restock", "steps", Access.at(0), "own_only"]) == true
    end

    test "a write keyed on the caller alone keeps its control gated" do
      ast = %{
        "actions" => %{"leave" => %{"type" => "collection_delete", "collection" => "seats", "match_key" => "user_id", "match_value" => "$context.caller_id", "own_only" => true}},
        "ui" => %{"type" => "List", "template" => %{"type" => "Button", "action_id" => "leave", "action_payload" => "$s.id"}}
      }

      assert get_in(Autogenesis.AstRepair.Forms.propagate_own_only(ast), ["ui", "template", "own_only"]) == true
    end
  end

  # ── Bounded ────────────────────────────────────────────────────────────

  describe "the bounded observations" do
    test "a past week names who took which kit line" do
      ast = template("gear-locker")
      {b, _owner} = build("gear-locker", ast)
      b = b |> Ecto.Changeset.change(%{lifecycle: "recurring", lifecycle_param: "weekly:sun"}) |> Repo.update!()
      gear = [%{"id" => "red", "name" => "Red torches", "qty" => 0, "reorder_at" => 1}]
      StateServer.update(b.id, fn _ -> {Map.put(ast["state"], "gear", gear), Map.put(ast["state"], "gear", gear)} end)
      :ok = Collections.insert(b.id, "restock_claims", %{"id" => "f1", "item_id" => "red", "item_name" => "Red torches", "user_id" => "g:tess", "user_name" => "Tess Vale", "created_by" => "g:tess"})

      Autogenesis.Epochs.rollover(b.id, "internal", undeclared: :platform)
      [round | _] = Autogenesis.Epochs.history(b.id)
      assert [%{"_line" => "Tess Vale – Red torches"}] = round["records"]["restock_claims"]
    end

    test "the appointment board: no booking form on a full board, the line while paused, the board door after" do
      ast = template("tutor-schedule")
      book = Jason.encode!(ast["screens"]["book"])
      assert book =~ ~s("visible_when":"$state.taking_signups && $state.open_count")
      assert book =~ ~s("hidden_when":"$state.open_count && $state.taking_signups")
      assert find_node(ast["screens"]["after"], &(&1["action_id"] == "open_manage"))
    end
  end

  defp find_node(%{} = node, pred) do
    if pred.(node), do: node, else: Enum.find_value(Map.values(node), &find_node(&1, pred))
  end

  defp find_node(list, pred) when is_list(list), do: Enum.find_value(list, &find_node(&1, pred))
  defp find_node(_, _), do: nil
end
