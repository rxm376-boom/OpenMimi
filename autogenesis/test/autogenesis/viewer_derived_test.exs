defmodule Autogenesis.ViewerDerivedTest do
  @moduledoc """
  A `mine` key is not shared state — its value is a function of who is asking.
  The engine computed it with the mounting/dispatching caller's identity and
  then PERSISTED it, so the stored value was whoever moved last.

  These tests pin the two halves of the fix: the keys never reach the store
  (`drop_viewer_derived/2`) and they are recomputed for the viewer being served
  (`project/3`). They also pin the half nobody had named — a count or a sum
  CHAINED off a `mine` key is just as personal, and is covered by the same rule.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.StateProjection, as: SP

  @ast %{
    "derived_keys" => %{
      # rank 0 — the root
      "my_items" => %{"from" => "mine", "source" => "items"},
      # rank 1 — just as personal, and nothing in its own spec says so
      "my_count" => %{"from" => "array_count", "source" => "my_items"},
      # rank 2 — chains are legal and must still order correctly
      "my_count_label" => %{"from" => "array_count", "source" => "my_count"},
      # not personal at all — must be left alone
      "everyone_count" => %{"from" => "array_count", "source" => "items"}
    }
  }

  @state %{
    "items" => [
      %{"id" => 1, "created_by" => "ana", "note" => "ana one"},
      %{"id" => 2, "created_by" => "ana", "note" => "ana two"},
      %{"id" => 3, "created_by" => "bo", "note" => "bo one"}
    ]
  }

  defp viewer(id, opts \\ []) do
    %{
      owner?: Keyword.get(opts, :owner?, false),
      roles: Keyword.get(opts, :roles, []),
      caller_id: id
    }
  end

  defp scopes(base \\ %{}), do: SP.expand_viewer_derived(base, @ast)

  describe "viewer_derived/1 — which keys depend on who is looking" do
    test "finds the mine root AND everything transitively sourced from it" do
      vd = SP.viewer_derived(@ast)

      assert Enum.sort(Map.keys(vd)) == ["my_count", "my_count_label", "my_items"]
      refute Map.has_key?(vd, "everyone_count")
    end

    test "ranks a chain so a source is always computed before its consumer" do
      vd = SP.viewer_derived(@ast)

      assert vd["my_items"].rank == 0
      assert vd["my_count"].rank == 1
      assert vd["my_count_label"].rank == 2
    end

    test "carries each key's own sources, so a narrowed payload can be detected" do
      assert SP.viewer_derived(@ast)["my_count"].sources == ["my_items"]
    end

    test "an app with no mine derivation pays nothing" do
      assert SP.viewer_derived(%{"derived_keys" => %{"n" => %{"from" => "array_count", "source" => "x"}}}) ==
               %{}

      assert SP.viewer_derived(%{}) == %{}
      assert SP.viewer_derived(nil) == %{}
    end
  end

  describe "expand_viewer_derived/2" do
    test "marks each per-viewer key with its spec, sources and rank" do
      rule = scopes()["my_items"]

      assert rule["viewer_derive"] == @ast["derived_keys"]["my_items"]
      assert rule["viewer_sources"] == ["items"]
      assert rule["viewer_rank"] == 0
    end

    test "MERGES into an inherited rule rather than skipping it" do
      # This is the case expand_row_scopes/2 already produces: a mine key over a
      # row_scoped source inherits hide_fields. It needs BOTH — the recompute
      # answers whose rows, the inherited rule answers which columns of them.
      inherited = %{
        "my_items" => %{
          "row_scope" => "author",
          "author_field" => "created_by",
          "hide_fields" => %{"note" => %{}}
        }
      }

      rule = scopes(inherited)["my_items"]

      assert rule["row_scope"] == "author"
      assert is_map(rule["hide_fields"])
      assert is_map(rule["viewer_derive"])
    end
  end

  describe "drop_viewer_derived/2 — the keys never reach the store" do
    test "removes the root and everything chained off it, and nothing else" do
      stored =
        @state
        |> Map.put("my_items", [%{"id" => 3, "created_by" => "bo"}])
        |> Map.put("my_count", 1)
        |> Map.put("my_count_label", 1)
        |> Map.put("everyone_count", 3)

      out = SP.drop_viewer_derived(stored, @ast)

      refute Map.has_key?(out, "my_items")
      refute Map.has_key?(out, "my_count")
      refute Map.has_key?(out, "my_count_label")
      assert out["everyone_count"] == 3
      assert out["items"] == @state["items"]
    end

    test "no mine derivation, no change" do
      assert SP.drop_viewer_derived(@state, %{"derived_keys" => %{}}) == @state
    end
  end

  describe "project/3 — recomputed for the viewer being served" do
    test "THE BUG: a stored value belonging to another viewer is replaced, not shipped" do
      # Exactly the shape the store held before this fix: Bo mounted last.
      stored = Map.put(@state, "my_items", [%{"id" => 3, "created_by" => "bo"}])

      out = SP.project(stored, scopes(), viewer("ana"))

      assert Enum.map(out["my_items"], & &1["id"]) == [1, 2]
    end

    test "two viewers of the same state get their own rows" do
      ana = SP.project(@state, scopes(), viewer("ana"))
      bo = SP.project(@state, scopes(), viewer("bo"))

      assert length(ana["my_items"]) == 2
      assert length(bo["my_items"]) == 1
    end

    test "a key chained off mine is recomputed too — the half nobody had named" do
      stored = Map.put(@state, "my_count", 99)

      assert SP.project(stored, scopes(), viewer("ana"))["my_count"] == 2
      assert SP.project(stored, scopes(), viewer("bo"))["my_count"] == 1
    end

    test "a shared aggregate is untouched" do
      out = SP.project(@state, scopes(), viewer("ana"))
      assert out["everyone_count"] == nil or out["everyone_count"] == 3
      assert length(out["items"]) == 3
    end

    test "an anonymous viewer gets nothing of anyone's, not the last mover's" do
      stored = Map.put(@state, "my_items", [%{"id" => 3, "created_by" => "bo"}])

      assert SP.project(stored, scopes(), viewer(nil))["my_items"] == []
    end

    test "the source is redacted first, so both rules apply to a scoped mine key" do
      base = %{
        "items" => %{
          "row_scope" => "author",
          "author_field" => "created_by",
          "hide_fields" => %{"note" => %{}}
        }
      }

      sc =
        base
        |> SP.expand_row_scopes(@ast)
        |> SP.expand_viewer_derived(@ast)

      out = SP.project(@state, sc, viewer("ana"))

      assert length(out["my_items"]) == 2
      refute Enum.any?(out["my_items"], &Map.has_key?(&1, "note"))
    end

    test "a viewer key whose source never reached this viewer is dropped, not fabricated" do
      # Audience narrowing removes `items` before projection; deriving from
      # nothing would put an empty key on a payload that deliberately has none.
      narrowed = %{"unrelated" => 1}

      out = SP.project(narrowed, scopes(), viewer("ana"))

      refute Map.has_key?(out, "my_items")
      refute Map.has_key?(out, "my_count")
    end

    test "a visible lookup alone cannot materialize a missing primary row source" do
      board = %{
        "from" => "array_annotate_exists",
        "source" => "results",
        "lookup_source" => "votes",
        "lookup_key" => "option_id",
        "lookup_where" => [%{"field" => "created_by", "op" => "eq", "value" => "$context.caller_id"}]
      }

      ast = %{"derived_keys" => %{"board" => board}}
      rules = SP.expand_viewer_derived(%{}, ast)
      refute Map.has_key?(SP.project(%{"votes" => []}, rules, viewer("ana")), "board")
      assert SP.project(%{"votes" => [], "results" => []}, rules, viewer("ana"))["board"] == []
    end

    test "$context is left exactly as it was found" do
      with_ctx = Map.put(@state, "$context", %{"caller_id" => "zed", "keep" => 1})
      out = SP.project(with_ctx, scopes(), viewer("ana"))
      assert out["$context"] == %{"caller_id" => "zed", "keep" => 1}

      refute Map.has_key?(SP.project(@state, scopes(), viewer("ana")), "$context")
    end
  end

  describe "the corpus" do
    @tag :corpus
    test "every mine key in every template is covered by the same rule" do
      dir = Path.expand("../../priv/templates", __DIR__)

      if File.dir?(dir) do
        for path <- Path.wildcard(Path.join(dir, "*.json")) do
          ast = path |> Autogenesis.SourceText.read!() |> Jason.decode!() |> Map.get("ast", %{})
          derived = Map.get(ast, "derived_keys") || %{}

          mine =
            for {k, s} <- derived, is_map(s), s["from"] == "mine", do: k

          covered = SP.viewer_derived(ast)

          for k <- mine do
            assert Map.has_key?(covered, k),
                   "#{Path.basename(path)}: `#{k}` is a mine derivation and is not covered"
          end

          # And a key reading one of them is covered as well.
          for {k, s} <- derived,
              is_map(s),
              src = s["source"],
              is_binary(src),
              String.replace_prefix(src, "$state.", "") in mine do
            assert Map.has_key?(covered, k),
                   "#{Path.basename(path)}: `#{k}` reads a mine key and is not covered"
          end
        end
      end
    end
  end

  # ── the other per-viewer shape ────────────────────────────────────────────
  #
  # A `mine` derivation was never the only one. "$item.claimed_by ==
  # $context.caller_id" is the corpus's commonest row test — 10 templates — and
  # it resolves on both engines, so until Sep 2026 it was computed with the
  # DISPATCHING caller's identity and then persisted for everybody. Latent while
  # such a key only feeds a render prop (the client recomputes per viewer and
  # wins); live the moment one gates an action, a trigger or a pulse token.
  describe "a $context read makes a derivation per-viewer" do
    test "a row_compute testing the caller is viewer-derived, and so is its chain" do
      ast = %{
        "derived_keys" => %{
          "jobs_marked" => %{
            "from" => "row_compute",
            "source" => "jobs",
            "fields" => %{"is_mine" => "$item.claimed_by == $context.caller_id"}
          },
          "my_count" => %{"from" => "array_count", "source" => "jobs_marked"}
        }
      }

      vd = Autogenesis.StateProjection.viewer_derived(ast)

      assert Map.has_key?(vd, "jobs_marked")
      assert Map.has_key?(vd, "my_count"), "the transitive closure must cover the chained key"
    end

    test "a $context read inside a where clause counts too" do
      ast = %{
        "derived_keys" => %{
          "mine_only" => %{
            "from" => "array_filter",
            "source" => "rows",
            "where" => [%{"field" => "owner", "op" => "eq", "value" => "$context.caller_id"}]
          }
        }
      }

      assert Map.has_key?(Autogenesis.StateProjection.viewer_derived(ast), "mine_only")
    end

    test "a plain aggregate is left alone" do
      ast = %{"derived_keys" => %{"total" => %{"from" => "array_sum", "source" => "rows", "field" => "n"}}}

      assert Autogenesis.StateProjection.viewer_derived(ast) == %{}
    end

    # The scan is broad on purpose: $context.event is privacy-gated per viewer
    # as well, so a false positive costs one recompute at egress while a false
    # negative ships one viewer's answer to everyone else.
    test "a $context.event read is treated the same way" do
      ast = %{
        "derived_keys" => %{
          "days_left" => %{"from" => "compute", "expression" => "$context.event.capacity - 1"}
        }
      }

      assert Map.has_key?(Autogenesis.StateProjection.viewer_derived(ast), "days_left")
    end
  end
end
