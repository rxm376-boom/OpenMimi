defmodule Autogenesis.HostBypassTest do
  @moduledoc """
  `own_only`'s SUPERUSER IS THE HOSTING TEAM.

  own_only means "your own row", with an override for whoever is running the
  event — and until Sep 2026 that override was the owner alone, while every
  platform host surface (the desk, a blast, rsvp_close, the date and slot
  locks) admitted the co-hosts too. The split surfaced when the corpus was
  swept onto `host_only`: a tidy-up control gated on `$context.is_host` would
  have rendered for a co-host and then been refused by the guard behind it,
  which is the view/enforcement mismatch the doctrine warns about, one layer
  further in.

  This is an AUTHORIZATION change, so it gets its own pins in both directions:
  a host may clear anyone's row, and an ordinary member still may not.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor

  defp rows do
    [
      %{"id" => "r1", "created_by" => "u1", "text" => "Ana's"},
      %{"id" => "r2", "created_by" => "u2", "text" => "Bo's"}
    ]
  end

  # Remove somebody ELSE's row: the caller is never the author here.
  defp remove_others(ctx) do
    action = %{
      "type" => "array_remove",
      "target" => "notes",
      "match_key" => "id",
      "match_value" => "r2",
      "own_only" => true
    }

    {state, _effects} = ActionExecutor.execute(action, %{"notes" => rows()}, ctx)
    Enum.map(state["notes"], & &1["id"])
  end

  test "a co-host may clear a row they did not write" do
    assert remove_others(%{"caller_id" => "u9", "is_host" => true}) == ["r1"]
  end

  test "so may the owner, as before" do
    assert remove_others(%{"caller_id" => "u9", "is_owner" => true}) == ["r1"]
  end

  test "an ordinary member still may not" do
    assert remove_others(%{"caller_id" => "u9"}) == ["r1", "r2"]
  end

  test "and a guest with no identity at all certainly may not" do
    assert remove_others(%{}) == ["r1", "r2"]
  end

  test "a member may still clear their OWN row" do
    action = %{
      "type" => "array_remove",
      "target" => "notes",
      "match_key" => "id",
      "match_value" => "r2",
      "own_only" => true
    }

    {state, _} = ActionExecutor.execute(action, %{"notes" => rows()}, %{"caller_id" => "u2"})
    assert Enum.map(state["notes"], & &1["id"]) == ["r1"]
  end

  test "own_field is honoured for a host too — the bypass is not a shortcut past the field" do
    action = %{
      "type" => "array_remove",
      "target" => "notes",
      "match_key" => "id",
      "match_value" => "r2",
      "own_only" => true,
      "own_field" => "logged_by"
    }

    rows = [%{"id" => "r2", "logged_by" => "u2", "created_by" => "u9"}]
    {state, _} = ActionExecutor.execute(action, %{"notes" => rows}, %{"caller_id" => "u9", "is_host" => true})
    assert state["notes"] == []
  end

  defp stops do
    [
      %{"id" => "s1", "title" => "The Anchor", "added_by" => "u1"},
      %{"id" => "s2", "title" => "The Crown", "added_by" => "u2"}
    ]
  end

  defp rename(ctx, over \\ %{}) do
    action =
      Map.merge(
        %{
          "type" => "array_set_field",
          "target" => "stops",
          "match_key" => "id",
          "match_value" => "s2",
          "field" => "title",
          "value" => "RENAMED",
          "own_only" => true,
          "own_field" => "added_by"
        },
        over
      )

    {state, _} = ActionExecutor.execute(action, %{"stops" => stops()}, ctx)
    Enum.find(state["stops"], &(&1["id"] == "s2"))["title"]
  end

  # ── array_set_field: the sibling that had no guard at all ──────────────────
  #
  # own_guard was called at six write sites and NOT here, while
  # AstIntegrityValidator counts a declared own_only as "guarded" — so the one
  # write the doctrine's own rename recipe uses accepted the gate and ignored
  # it. Authorization is per ACTION, not per row: once a caller was admitted,
  # nothing constrained WHICH row their payload named. Found by a route-test
  # verification pass, Sep 2026.
  describe "array_set_field honours own_only like every other row write" do
    test "a member cannot rename a row somebody else added" do
      assert rename(%{"caller_id" => "u1"}) == "The Crown"
    end

    test "and an anonymous caller certainly cannot" do
      assert rename(%{}) == "The Crown"
    end

    test "the author may rename their own" do
      assert rename(%{"caller_id" => "u2"}) == "RENAMED"
    end

    test "the hosting team bypasses it, as everywhere else" do
      assert rename(%{"caller_id" => "u9", "is_host" => true}) == "RENAMED"
      assert rename(%{"caller_id" => "u9", "is_owner" => true}) == "RENAMED"
    end

    # The guard is opt-in, so nothing that shipped without it changed behaviour.
    test "an UNGUARDED array_set_field is untouched by the change" do
      assert rename(%{"caller_id" => "u1"}, %{"own_only" => false}) == "RENAMED"
    end
  end
end
