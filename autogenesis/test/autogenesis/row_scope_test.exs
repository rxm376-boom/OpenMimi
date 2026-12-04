defmodule Autogenesis.RowScopeTest do
  @moduledoc """
  `$item` INSIDE A SERVER-SIDE `row_compute`, and the empty-literal comparison.

  Both are the `only_if` defect wearing a different hat: an expression the
  doctrine prescribes, evaluating to a CONSTANT on the server while the Dart
  engine answered it correctly per row — silent, because the client recomputes
  derived keys and merges them over state, so the screen looked right while
  every server-side reader (a chained array_sum, an action gate, a trigger,
  `pulse`) read the constant.

  `enrich_row/3` bound the row as `state["$item"]` and nothing resolved the
  token: the injection passes covered `$state`/`$context`/`$local` only. Per
  operator the failure differed and none of it surfaced — `==` compared the
  literal string against the RHS (constant false), `<`/`>` fell through to a
  truthiness test on the unparsed string (constant true), arithmetic errored
  and the field stayed absent. 42 row_compute fields across 23 shipped
  templates sat on it.

  These tests assert the VALUES, not the mechanism, so they keep meaning if the
  resolution ever moves.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor

  defp rows do
    [
      %{"id" => "r1", "run_by" => "", "filled" => 0, "needed" => 2, "qty" => 2, "price" => 5},
      %{"id" => "r2", "run_by" => "Ana", "filled" => 3, "needed" => 2, "qty" => 3, "price" => 10}
    ]
  end

  defp derive(fields, opts \\ []) do
    ast = %{
      "derived_keys" => %{
        "jobs_x" => %{"from" => "row_compute", "source" => "jobs", "fields" => fields}
      }
    }

    state = %{
      "jobs" => Keyword.get(opts, :rows, rows()),
      "$context" => %{"caller_id" => Keyword.get(opts, :caller, "r1")}
    }

    ActionExecutor.recompute_derived(state, ast)["jobs_x"]
  end

  describe "a row field resolves per row" do
    test "a comparison against a row's own field" do
      assert [%{"is_covered" => false}, %{"is_covered" => true}] =
               derive(%{"is_covered" => "$item.filled >= $item.needed"})
    end

    test "arithmetic over two of the row's fields" do
      out = derive(%{"takings" => "$item.qty * $item.price"})
      # == rather than a pattern, so an integer or a float both satisfy it.
      assert Enum.map(out, & &1["takings"]) == [10, 30]
    end

    test "a row field against $context — the is_mine shape 8 templates use" do
      assert [%{"is_mine" => true}, %{"is_mine" => false}] =
               derive(%{"is_mine" => "$item.id == $context.caller_id"})
    end

    test "the field is per row, not one constant repeated" do
      out = derive(%{"is_covered" => "$item.filled >= $item.needed"})
      assert out |> Enum.map(& &1["is_covered"]) |> Enum.uniq() |> length() == 2
    end
  end

  describe "the empty literal, which the two engines used to answer differently" do
    test "== '' is true only for the blank row" do
      assert [%{"is_open" => true}, %{"is_open" => false}] =
               derive(%{"is_open" => "$item.run_by == ''"})
    end

    test "!= '' is the exact inverse" do
      assert [%{"is_claimed" => false}, %{"is_claimed" => true}] =
               derive(%{"is_claimed" => "$item.run_by != ''"})
    end

    test "an ABSENT field reads blank, like the client's collapse of null to ''" do
      rows = [%{"id" => "r1"}, %{"id" => "r2", "run_by" => "Ana"}]

      assert [%{"is_open" => true}, %{"is_open" => false}] =
               derive(%{"is_open" => "$item.run_by == ''"}, rows: rows)
    end

    test "a real zero is a VALUE, not a blank" do
      rows = [%{"id" => "r1", "spots" => 0}]
      assert [%{"blank" => false}] = derive(%{"blank" => "$item.spots == ''"}, rows: rows)
    end

    test "the same rule on a top-level key, not just a row" do
      assert Autogenesis.ActionExecutor.condition_true?("$state.note == ''", %{"note" => ""}, %{})
      refute Autogenesis.ActionExecutor.condition_true?("$state.note == ''", %{"note" => "hi"}, %{})
    end
  end

  describe "a stray $item outside a row" do
    test "resolves to nothing rather than to garbage" do
      # Not a supported spelling — pinned because the OLD behaviour was a
      # truthiness test on the unparsed string, i.e. constant true, which is
      # the fail-OPEN direction on anything that gates.
      refute ActionExecutor.condition_true?("$item.anything == 'x'", %{}, %{})
    end
  end

  defp phones(state), do: Enum.map(state["roster"], &Map.has_key?(&1, "phone"))
  defp names(state), do: Enum.map(state["roster"], & &1["name"])

  # ── the hosting team reads what the owner reads ───────────────────────────
  #
  # `own_guard` bypasses for the owner OR a co-host, `host_only` admits both,
  # and every platform host surface shows both the same thing — scopes were the
  # last place reading OWNER alone. So following the doctrine's own two
  # instructions (gate the manage screen on $context.is_host, protect the data
  # with read_roles) handed a co-host a fully rendered screen of empty cells:
  # the same view/enforcement split host_only was added to close, in the read
  # direction. Found by a route-test build for a school trip with four staff.
  describe "a co-host in the scope layer" do
    setup do
      rows = [
        %{"name" => "Ana", "phone" => "07700 900001", "author_id" => "u1"},
        %{"name" => "Bo", "phone" => "07700 900002", "author_id" => "u2"}
      ]

      %{
        state: %{"roster" => rows},
        owner: %{owner?: true, roles: ["host"], caller_id: "u0", tz_offset: 0},
        cohost: %{owner?: false, roles: ["participant", "host"], caller_id: "u9", tz_offset: 0},
        member: %{owner?: false, roles: ["participant"], caller_id: "u1", tz_offset: 0},
        guest: %{owner?: false, roles: [], caller_id: "g1", tz_offset: 0}
      }
    end

    test "an undeclared hide_fields default admits the hosting team", ctx do
      scopes = %{"roster" => %{"hide_fields" => %{"phone" => %{}}}}

      assert phones(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.owner)) == [true, true]
      assert phones(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.cohost)) == [true, true]
      assert phones(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.member)) == [false, false]
      assert phones(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.guest)) == [false, false]
    end

    test "a declared read_roles:[\"host\"] resolves, and still excludes a member", ctx do
      scopes = %{"roster" => %{"hide_fields" => %{"phone" => %{"read_roles" => ["host"]}}}}

      assert phones(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.cohost)) == [true, true]
      assert phones(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.member)) == [false, false]
    end

    test "a whole key scoped to host is readable by a co-host and not by a member", ctx do
      scopes = %{"secrets" => %{"read_roles" => ["host"]}}

      assert Autogenesis.StateProjection.can_read_key?(scopes, "secrets", ctx.cohost)
      refute Autogenesis.StateProjection.can_read_key?(scopes, "secrets", ctx.member)
    end

    test "row_scope author shows a co-host the whole list, a member only their own", ctx do
      scopes = %{"roster" => %{"row_scope" => "author", "author_field" => "author_id"}}

      assert names(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.cohost)) == ["Ana", "Bo"]
      assert names(Autogenesis.StateProjection.project(ctx.state, scopes, ctx.member)) == ["Ana"]
    end
  end
end
