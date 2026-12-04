defmodule Autogenesis.DraftWordsTest do
  @moduledoc """
  WALK-LOG journey 7: "add a guestbook" in edit mode drew the new section
  under the bring list's "Host tools" heading, with a "What to ask for"
  button. The AI edit renumbers the page's `_cN` words in the draft; the
  owner's view took the live value for every number the live event already
  had. Publishing reads the draft's words (it clears the live `_c*`), so the
  view must too – and only after an AI edit, since a node-op draft keeps the
  live numbering and a host's published inline edits live in the live state.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel.Support

  @live %{
    "_c26" => "Host tools",
    "_c27" => "The list",
    "_c40" => "A word the draft no longer has",
    "guests" => [%{"name" => "Ann"}]
  }

  defp draft(evolved?, overrides \\ %{}) do
    ast = %{"state" => %{"_c26" => "Guestbook", "_c27" => "Leave a note", "_c30" => "Host tools", "guestbook" => []}}

    %{"active" => true, "ast" => Jason.encode!(ast), "has_evolve" => evolved?, "state_overrides" => overrides}
  end

  test "after an AI edit, the draft's words win and the live numbering is dropped" do
    view = Draft.overlay_state(@live, draft(true))

    assert view["_c26"] == "Guestbook"
    assert view["_c27"] == "Leave a note"
    assert view["_c30"] == "Host tools"
    refute Map.has_key?(view, "_c40")
    # Nothing but the words is touched.
    assert view["guests"] == [%{"name" => "Ann"}]
  end

  test "the host's inline edits in the session still win over the draft's words" do
    view = Draft.overlay_state(@live, draft(true, %{"_c27" => "Sign here"}))
    assert view["_c27"] == "Sign here"
  end

  test "without an AI edit, the live words stand" do
    view = Draft.overlay_state(@live, draft(false))
    assert view["_c26"] == "Host tools"
    assert view["_c40"] == "A word the draft no longer has"
  end

  test "the owner's view carries the draft's new keys too, as the join does" do
    view = Support.draft_view_state(@live, draft(true))
    assert view["guestbook"] == []
    assert view["_c26"] == "Guestbook"
    assert Support.draft_view_state(@live, nil) == @live
  end
end
