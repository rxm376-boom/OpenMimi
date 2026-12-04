defmodule Autogenesis.ArrayGuardTest do
  @moduledoc """
  THE MATCH IS THE ENFORCEMENT POINT — on a $state array too.

  Until Sep 2026 that sentence was only true of the collection ops. A $state
  array could be addressed by exactly ONE client-supplied value and had no
  guard at all, so `own_only` — which the model does emit on an array_remove —
  was read by nothing, and a page whose rows named their owner still let any
  member delete any row. These tests pin both halves of the fix: the compound
  `match` (which puts the caller's half of an identity out of the client's
  reach) and the `own_only` guard (which refuses a row the caller does not own
  however it was addressed).
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor

  # A when2meet-style availability grid: three marks, two people, two slots.
  defp marks do
    [
      %{"id" => "m1", "slot" => "Sat | 7pm", "member" => "u1", "name" => "Ana"},
      %{"id" => "m2", "slot" => "Sat | 7pm", "member" => "u2", "name" => "Bo"},
      %{"id" => "m3", "slot" => "Sun | 7pm", "member" => "u1", "name" => "Ana"}
    ]
  end

  defp ids({state, _effects}), do: state["marks"] |> Enum.map(& &1["id"])
  defp names({state, _effects}), do: state["marks"] |> Enum.map(& &1["name"])

  defp run(action, caller, opts \\ []) do
    state = %{"marks" => Keyword.get(opts, :marks, marks())}
    ctx = %{"caller_id" => caller, "caller_name" => Keyword.get(opts, :name, "Ana")}
    ctx = if Keyword.get(opts, :owner, false), do: Map.put(ctx, "is_owner", true), else: ctx
    ActionExecutor.execute(action, state, ctx)
  end

  # The tapped cell is all the client sends; the person is the server's.
  defp unmark do
    %{
      "type" => "array_remove",
      "target" => "marks",
      "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"},
      "payload" => %{"slot" => "Sat | 7pm"}
    }
  end

  # The shape the AvailabilityGrid recipe used to teach: the row's id is
  # composed on the CLIENT as "<slot>|<caller id>", so the address is a value
  # the caller can invent. (Module level — ExUnit refuses a def inside describe.)
  defp forged do
    %{
      "type" => "array_remove",
      "target" => "marks",
      "match_key" => "id",
      "match_value" => "$action_payload.mark_id",
      "payload" => %{"mark_id" => "m1"}
    }
  end

  defp mark do
    %{
      "type" => "array_upsert",
      "target" => "marks",
      "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"},
      "value_source" => %{
        "slot" => "$action_payload.slot",
        "name" => "$context.caller_name",
        "member" => "$context.caller_id"
      },
      "payload" => %{"slot" => "Sat | 7pm"}
    }
  end

  describe "compound match on a $state array" do
    test "removes the caller's own row for the addressed thing" do
      assert run(unmark(), "u1") |> ids() == ["m2", "m3"]
    end

    test "the SAME action fired by someone else hits their own row, never the first person's" do
      assert run(unmark(), "u2") |> ids() == ["m1", "m3"]
    end

    test "a caller with nothing there removes nothing" do
      assert run(unmark(), "u9") |> ids() == ["m1", "m2", "m3"]
    end

    test "array_update takes the same shape" do
      action = %{
        "type" => "array_update",
        "target" => "marks",
        "match" => %{"slot" => "$action_payload.slot", "member" => "$context.caller_id"},
        "update_payload" => %{"name" => "Ana B"},
        "payload" => %{"slot" => "Sat | 7pm"}
      }

      assert run(action, "u1") |> names() == ["Ana B", "Bo", "Ana"]
    end
  end

  describe "own_only, the guard the array ops did not have" do
    test "unguarded, a client-supplied id really does delete another member's row" do
      assert run(forged(), "u2") |> ids() == ["m2", "m3"]
    end

    test "own_only + own_field refuses it" do
      assert run(Map.merge(forged(), %{"own_only" => true, "own_field" => "member"}), "u2")
             |> ids() == ["m1", "m2", "m3"]
    end

    test "and says so — a refusal that renders as a dead button is the old bug in a new place" do
      {_state, effects} =
        run(Map.merge(forged(), %{"own_only" => true, "own_field" => "member"}), "u2")

      assert Enum.any?(effects, &match?({:toast, _, "warning"}, &1))
    end

    test "the row's own author may still remove it" do
      assert run(Map.merge(forged(), %{"own_only" => true, "own_field" => "member"}), "u1")
             |> ids() == ["m2", "m3"]
    end

    test "the build owner bypasses, as everywhere else" do
      assert run(Map.merge(forged(), %{"own_only" => true, "own_field" => "member"}), "u2",
               owner: true
             )
             |> ids() == ["m2", "m3"]
    end

    test "array_update is guarded too — rewriting someone's row is the same hole as deleting it" do
      action = %{
        "type" => "array_update",
        "target" => "marks",
        "match_key" => "id",
        "match_value" => "$action_payload",
        "update_payload" => %{"name" => "HACKED"},
        "own_only" => true,
        "own_field" => "member",
        "payload" => "m1"
      }

      assert run(action, "u2") |> names() == ["Ana", "Bo", "Ana"]
    end

    test "it fails CLOSED: a row with no author field can never be the caller's" do
      action = %{
        "type" => "array_remove",
        "target" => "marks",
        "match_key" => "id",
        "match_value" => "$action_payload",
        "own_only" => true,
        "payload" => "m1"
      }

      # No "created_by" anywhere in these rows, and none declared via own_field.
      assert run(action, "u1") |> ids() == ["m1", "m2", "m3"]
    end
  end

  describe "nothing that already worked stops working" do
    test "an unguarded remove by resolved match_value is unchanged" do
      action = %{
        "type" => "array_remove",
        "target" => "marks",
        "match_key" => "id",
        "match_value" => "$action_payload",
        "payload" => "m2"
      }

      assert run(action, "u1") |> ids() == ["m1", "m3"]
    end

    # The legacy clause reads match_key instead of destructuring it, so the
    # three array_remove clauses are discriminated by the same three keys
    # ActionShapeValidator's either-or group names. Requiring it in the head
    # made it a fourth discriminator the validator did not know about, which
    # capability_parity_test catches: an author supplying only match_key
    # satisfied the shape check and matched no clause — the logged no-op.
    test "a payload with no match_key removes by id, instead of doing nothing" do
      action = %{"type" => "array_remove", "target" => "marks", "payload" => "m2"}
      assert run(action, "u1") |> ids() == ["m1", "m3"]
    end

    test "an explicit match_key still wins" do
      action = %{
        "type" => "array_remove",
        "target" => "marks",
        "match_key" => "member",
        "payload" => "u1"
      }

      assert run(action, "u2") |> ids() == ["m2"]
    end

    test "an array of BARE SCALARS is still removable (build 434's roommate Remove)" do
      action = %{
        "type" => "array_remove",
        "target" => "roster",
        "match_key" => "id",
        "match_value" => "$action_payload",
        "payload" => "u2"
      }

      {state, _} =
        ActionExecutor.execute(action, %{"roster" => ["u1", "u2"]}, %{"caller_id" => "u1"})

      assert state["roster"] == ["u1"]
    end
  end

  describe "array_upsert: one row per (person, thing)" do
    test "first tap inserts, and the matched fields are seeded onto the new row" do
      {state, _} = run(mark(), "u1", marks: [])
      assert [row] = state["marks"]
      # created_by/created_at are the platform's stamps (DATA-PLAN §3), not part
      # of what seed_match_fields put here, which is what this asserts.
      assert Map.drop(row, ["id", "created_by", "created_at"]) ==
               %{"slot" => "Sat | 7pm", "name" => "Ana", "member" => "u1"}
      assert is_binary(row["id"])
    end

    test "a second tap updates in place — the one-per-person promise, with no composed key" do
      {state, _} = run(mark(), "u1", marks: [])
      {state2, _} = ActionExecutor.execute(mark(), state, %{"caller_id" => "u1", "caller_name" => "Ana"})
      assert length(state2["marks"]) == 1
    end

    test "a second person marking the same slot gets their OWN row" do
      {state, _} = run(mark(), "u1", marks: [])
      {state2, _} = ActionExecutor.execute(mark(), state, %{"caller_id" => "u2", "caller_name" => "Bo"})
      assert length(state2["marks"]) == 2
    end
  end

  describe "why the composite string was never the answer" do
    # Three places in this codebase recommended composing the identity as
    # "$context.caller_id-$action_payload.x" — the integrity validator's own
    # error message, the DURABLE COLLECTIONS doctrine and array_upsert's
    # comment. There is no string composition in a value slot: it is one
    # unresolvable path, deep_get returns "" for it, and "" is a perfectly
    # valid match value. It was never run before it was recommended.
    test "it resolves to nothing and addresses whatever holds nothing" do
      action = %{
        "type" => "array_remove",
        "target" => "rows",
        "match_key" => "id",
        "match_value" => "$context.caller_id-$action_payload.slot",
        "payload" => %{"slot" => "Sat | 7pm"}
      }

      state = %{"rows" => [%{"id" => "", "slot" => "blank"}, %{"id" => "m1"}]}
      {out, _} = ActionExecutor.execute(action, state, %{"caller_id" => "u1"})

      assert out["rows"] == [%{"id" => "m1"}]
    end
  end

  # ── claim it only while it is free ────────────────────────────────────────
  #
  # The compound match's OTHER job. Matching a claim on the row id alone means
  # any later tap overwrites the holder: the second person takes the job from
  # the first, both are told they have it, and nobody is told otherwise. It
  # needs no race — a screen that has not refreshed is enough, which is why 11
  # shipped templates carried it for months. With the holder's emptiness in the
  # match, the loser's write matches nothing, and the platform now says so and
  # halts the rest of their sequence, the same contract unique_by has on the
  # insert side. Found by a route-test verification pass, Sep 2026.
  defp jobs do
    [
      %{"id" => "j1", "job" => "Book the table", "claimed_by_name" => ""},
      %{"id" => "j2", "job" => "Badges", "claimed_by_name" => "Ana", "claimed_by" => "u1"}
    ]
  end
  defp claim(id, ctx, over \\ %{}) do
    action =
      Map.merge(
        %{
          "type" => "array_update",
          "target" => "jobs",
          "match" => %{"id" => id, "claimed_by_name" => ""},
          "update_payload" => %{
            "claimed_by_name" => "$context.caller_name",
            "claimed_by" => "$context.caller_id"
          }
        },
        over
      )

    ActionExecutor.execute(action, %{"jobs" => jobs()}, ctx)
  end

  defp holder(state, id), do: Enum.find(state["jobs"], &(&1["id"] == id))["claimed_by_name"]
  defp toasts(effects), do: for({:toast, m, _} <- effects, do: m)

  defp flatten_steps(%{"type" => "sequence", "steps" => steps}) when is_list(steps), do: steps
  defp flatten_steps(%{"type" => "conditional"} = a),
    do: (a["on_true"] || []) ++ (a["on_false"] || [])

  defp flatten_steps(a) when is_map(a), do: [a]
  defp flatten_steps(_), do: []

  # Every control anywhere in a tree that fires this action id, as
  # {own_only, own_field}. A row action is reached twice - once as the entry
  # and again descending into "actions" - so the list is deduped.
  defp controls_firing(ast, id) do
    ast
    |> Map.get("screens", %{})
    |> nodes()
    |> Enum.flat_map(fn n ->
      direct = if n["action_id"] == id, do: [{n["own_only"], n["own_field"]}], else: []
      rows = for e <- List.wrap(n["actions"]), is_map(e), e["action_id"] == id,
                 do: {e["own_only"], e["own_field"]}
      direct ++ rows
    end)
    |> Enum.uniq()
  end

  defp nodes(n) when is_map(n), do: [n | Enum.flat_map(Map.values(n), &nodes/1)]
  defp nodes(l) when is_list(l), do: Enum.flat_map(l, &nodes/1)
  defp nodes(_), do: []

  describe "a one-per-row claim" do
    test "a free row is claimed, silently" do
      {state, effects} = claim("j1", %{"caller_id" => "u2", "caller_name" => "Bo"})

      assert holder(state, "j1") == "Bo"
      assert toasts(effects) == []
    end

    test "a taken row is not, and the second person is told" do
      {state, effects} = claim("j2", %{"caller_id" => "u2", "caller_name" => "Bo"})

      assert holder(state, "j2") == "Ana", "Ana keeps the job she claimed"
      assert toasts(effects) == ["That one was just taken – pick another."]
    end

    # The halt marker is a TRANSIENT — `execute/3` strips it before returning,
    # correctly — so the only honest way to pin it is by what it prevents. A
    # real claim is a sequence: take the row, then tell them they have it.
    test "and the rest of their sequence is skipped, so no \"you've got it\"" do
      sequence = fn id ->
        %{
          "type" => "sequence",
          "steps" => [
            %{
              "type" => "array_update",
              "target" => "jobs",
              "match" => %{"id" => id, "claimed_by_name" => ""},
              "update_payload" => %{"claimed_by_name" => "$context.caller_name"}
            },
            %{"type" => "show_toast", "message" => "You've got it", "tone" => "success"}
          ]
        }
      end

      ctx = %{"caller_id" => "u2", "caller_name" => "Bo"}

      {_, won} = ActionExecutor.execute(sequence.("j1"), %{"jobs" => jobs()}, ctx)
      {_, lost} = ActionExecutor.execute(sequence.("j2"), %{"jobs" => jobs()}, ctx)

      assert "You've got it" in toasts(won), "a successful claim still says so"

      refute "You've got it" in toasts(lost),
             "the conflict must halt the sequence like unique_by does, or the loser is " <>
               "congratulated on a job they did not get"

      assert toasts(lost) == ["That one was just taken – pick another."]
    end

    test "the words are the page's to choose" do
      {_, effects} =
        claim("j2", %{"caller_id" => "u2"}, %{"conflict_message" => "Sam got there first."})

      assert toasts(effects) == ["Sam got there first."]
    end

    test "a row with no holder field at all counts as free" do
      action = %{
        "type" => "array_update",
        "target" => "jobs",
        "match" => %{"id" => "j3", "claimed_by_name" => ""},
        "update_payload" => %{"claimed_by_name" => "Bo"}
      }

      {state, _} = ActionExecutor.execute(action, %{"jobs" => [%{"id" => "j3", "job" => "Taxi"}]}, %{})

      assert holder(state, "j3") == "Bo"
    end

    # The rule is scoped to a COMPOUND match on purpose: a single-field miss is
    # an ordinary no-op (a deleted row, a stale id) and must stay silent, as it
    # always has.
    test "a single-field match that hits nothing is still silent" do
      action = %{
        "type" => "array_update",
        "target" => "jobs",
        "match_key" => "id",
        "match_value" => "gone",
        "update_payload" => %{"claimed_by_name" => "Bo"}
      }

      {state, effects} = ActionExecutor.execute(action, %{"jobs" => jobs()}, %{})

      assert toasts(effects) == []
      assert state["jobs"] == jobs()
    end

    test "every one-per-row claim in the corpus matches on the holder too" do
      for t <- Autogenesis.Templates.corpus(),
          spec = get_in(t, ["ast", "claims"]),
          is_map(spec),
          holder = spec["holder"],
          is_binary(holder) do
        claims =
          t["ast"]
          |> Map.get("actions", %{})
          |> Enum.flat_map(fn {id, a} -> for s <- flatten_steps(a), do: {id, s} end)
          |> Enum.reject(fn {id, _s} ->
            # A HOST ASSIGNING IS NOT A RACE. The compare-and-set protects
            # someone who cannot see the current state from silently taking a
            # row that is already held; a host reassigning a slot from their own
            # manage screen is looking straight at it, and refusing them would
            # be refusing the person running the event (showcase-day's
            # owner-only assign_slot is the shipped case).
            a = t["ast"]["actions"][id]
            a["owner_only"] == true or a["host_only"] == true
          end)
          |> Enum.filter(fn {_id, s} ->
            is_map(s) and is_map(s["update_payload"]) and
              s["update_payload"][holder] not in [nil, ""] and
              s["type"] in ~w(array_update collection_update)
          end)

        for {id, step} <- claims do
          assert is_map(step["match"]) and Map.has_key?(step["match"], holder),
                 "#{t["slug"]}/#{id} claims a row without checking it is free — " <>
                   "match on {id, #{holder}: \"\"} or the second tapper silently steals it. " <>
                   "(A host-gated ASSIGNMENT is exempt: they can see the row.)"
        end
      end
    end

    test "every release in the corpus is gated to the holder, on both sides" do
      # THE MIRROR OF THE CLAIM STEAL. The claim side got the compare-and-set;
      # the release side had no rule at all, and the corpus had three postures:
      # guarded, hidden-but-unguarded, and nothing. Eight of eleven releases
      # let any guest free a row they did not hold, and two of the three that
      # looked correct carried own_only with NO own_field - which the renderer
      # resolves against `created_by`, a field a claim row does not carry, so
      # the holder could not release their own claim while the server would
      # have allowed it. One rule fixes both directions.
      for t <- Autogenesis.Templates.corpus(),
          spec = get_in(t, ["ast", "claims"]),
          is_map(spec) do
        via = spec["via"] || %{}
        holder = spec["holder"] || via["who"]
        key = spec["holder_key"] || via["who_key"]

        releases =
          t["ast"]
          |> Map.get("actions", %{})
          |> Enum.flat_map(fn {id, a} -> for s <- flatten_steps(a), do: {id, a, s} end)
          |> Enum.reject(fn {_id, a, _s} ->
            # A host clearing a row is looking straight at it - showcase-day's
            # clear_slot, match-day's free_job, meal-train's free_day.
            a["owner_only"] == true or a["host_only"] == true
          end)
          |> Enum.filter(fn {_id, _a, s} ->
            is_map(s) and is_map(s["update_payload"]) and
              Map.has_key?(s["update_payload"], holder) and
              s["update_payload"][holder] in [nil, ""] and
              s["type"] in ~w(array_update collection_update)
          end)

        for {id, _a, step} <- releases do
          assert step["own_only"] == true,
                 "#{t["slug"]}/#{id} releases a claim with no own_only - " <>
                   "any guest can free a row they do not hold."

          assert step["own_field"] == key,
                 "#{t["slug"]}/#{id} declares own_field #{inspect(step["own_field"])} " <>
                   "but the pointer's identity field is #{inspect(key)}. own_guard " <>
                   "would read the wrong column and fail closed on the holder."

          ctrls = controls_firing(t["ast"], id)
          assert ctrls != [], "#{t["slug"]}/#{id}: no control fires it"

          for {own_only, own_field} <- ctrls do
            assert own_only == true and own_field == key,
                   "#{t["slug"]}/#{id}: the control is {#{inspect(own_only)}, " <>
                     "#{inspect(own_field)}}. A gate must pair with the guard, and " <>
                     "own_field is NOT optional here - the renderer defaults to " <>
                     "created_by, which a claim row does not carry, so the button " <>
                     "would hide from the one person allowed to press it."
          end
        end
      end
    end
  end

  # ── who wrote this row ────────────────────────────────────────────────────
  #
  # DATA-PLAN §3. collection_insert has always stamped the author server-side;
  # the $state twins left it to an opt-in prop the corpus used THREE times in
  # 131 insert sites. These pin the stamp as structural, and the forge closed in
  # both directions.
  describe "attribution on the $state insert steps" do
    test "array_push stamps the true caller, over anything the client sent" do
      action = %{
        "type" => "array_push",
        "target" => "rows",
        "value_source" => %{"id" => "r1", "text" => "hi", "created_by" => "someone-else"}
      }

      {state, _} = ActionExecutor.execute(action, %{"rows" => []}, %{"caller_id" => "u1"})
      [row] = state["rows"]

      assert row["created_by"] == "u1", "a client cannot forge authorship"
      assert is_binary(row["created_at"])
    end

    test "array_add stamps without anyone declaring \"attribute\"" do
      action = %{"type" => "array_add", "target" => "rows", "value_source" => %{"text" => "hi"}}
      {state, _} = ActionExecutor.execute(action, %{"rows" => []}, %{"caller_id" => "u2"})

      assert List.first(state["rows"])["created_by"] == "u2"
    end

    test "an automation run stamps a time and no author, never a wrong one" do
      action = %{"type" => "array_add", "target" => "rows", "value_source" => %{"text" => "hi"}}
      {state, _} = ActionExecutor.execute(action, %{"rows" => []}, %{})
      [row] = state["rows"]

      assert row["created_by"] == nil
      assert is_binary(row["created_at"])
    end

    test "a scalar push is left exactly as it was" do
      action = %{"type" => "array_push", "target" => "tags", "value_source" => "new"}
      {state, _} = ActionExecutor.execute(action, %{"tags" => ["a"]}, %{"caller_id" => "u1"})

      assert state["tags"] == ["a", "new"]
    end

    test "an upsert stamps on insert and keeps the first author on update" do
      # marks: [] deliberately — run/3's DEFAULT fixture already holds a u1 row
      # at the very slot mark() targets, so without this the "insert" is an
      # update and the filter matches two rows.
      {state, _} = run(mark(), "u1", marks: [])
      [row] = state["marks"]
      assert row["created_by"] == "u1"

      # The same person taps again, and a client that tried to rewrite the
      # author on the way through does not get to.
      {state2, _} =
        ActionExecutor.execute(mark(), state, %{"caller_id" => "u1", "caller_name" => "Ana"})

      [row2] = state2["marks"]
      assert row2["created_by"] == "u1"
      assert row2["created_at"] == row["created_at"], "the update must not restamp the time"
    end
  end

  # ── the two adds are one add ──────────────────────────────────────────────
  #
  # DATA-PLAN §5. array_add carried "defaults", "id_field", "toast" and "then";
  # collection_insert carried none of them. The doctrine presented the two as
  # the same ergonomics differing only in where the row lands, and they were
  # not — so a builder wanting a one-tap add with a form reset and a
  # confirmation reached for the step that only writes $state, and the STORAGE
  # decision was being made by the vocabulary rather than by anything about the
  # data. That is a third structural reason the corpus keeps participation in
  # $state, alongside the rule the event builder was never shown.
  #
  # A source-reading parity test rather than a behavioural one, because the risk
  # is not that it works today — it is one of the two gaining a prop later and
  # the pull coming back. Same shape as the capability parity test.
  describe "add-prop parity between array_add and collection_insert" do
    @add_props ~w(defaults id_field toast then clear_bind)

    test "both adds read every prop the other reads" do
      src = Autogenesis.SourceText.read!("lib/autogenesis/action_executor.ex")

      clause = fn anchor ->
        [_, body] = String.split(src, anchor, parts: 2)
        [body | _] = String.split(body, "\n  # collection_update:", parts: 2)
        [body | _] = String.split(body, "\n  # array_upsert:", parts: 2)
        body
      end

      array_add = clause.(~s(%{"type" => "array_add"))
      collection_insert = clause.(~s(# collection_insert: append a resolved record))

      for prop <- @add_props do
        assert String.contains?(array_add, ~s(action["#{prop}"])) or
                 String.contains?(array_add, ~s(action["clear_binds"])),
               "array_add no longer reads #{prop}"

        assert String.contains?(collection_insert, ~s(action["#{prop}"])),
               "collection_insert does not read #{prop} — the two adds have drifted, " <>
                 "and the one with more batteries decides where records live"
      end
    end

    test "the anchors still find something" do
      # A source-reading test passes trivially once an anchor stops matching.
      src = Autogenesis.SourceText.read!("lib/autogenesis/action_executor.ex")
      assert String.contains?(src, ~s(%{"type" => "array_add"))
      assert String.contains?(src, "# collection_insert: append a resolved record")
      assert String.contains?(src, "defp merge_row_defaults(")
    end

    test "one helper fills the defaults for both, so they cannot mean different things" do
      src = Autogenesis.SourceText.read!("lib/autogenesis/action_executor.ex")

      assert length(String.split(src, "merge_row_defaults(")) - 1 >= 4,
             "expected the shared defaults helper to be defined twice and called twice"
    end
  end
end
