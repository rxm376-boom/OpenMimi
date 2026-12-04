defmodule Autogenesis.PlaceVoteValidator do
  @moduledoc """
  ONE PLACE VOTE PER EVENT (Sep 25 2026 review of the PlaceVote primitive).

  The event has one place, so a page holds at most one vote on it. The
  doctrine says so ("never add a second PlaceVote"), and a rule in prose is
  not a guard: everything that reads the vote – the standings on the desk and
  in the brief, the watcher, who has voted, and so the "Haven't voted"
  audience – reads the FIRST PlaceVote's rows (`Autogenesis.PlaceVote`). A
  second one would be a vote nobody on the platform can see, and its voters
  would be nudged to vote again.

  Counted by COLLECTION, not by node: an audience fork repeating the same
  block over the same rows is the same vote. A PlaceVote beside a page's
  older pointer vote that settles the place (`"settles": "place"`) is two
  place votes too.

  The edit-mode insert has its own refusal (`Draft.apply_node_op/6`, "insert"),
  since a tap never reaches this suite first.
  """

  def validate(%{} = ast) do
    collections = Autogenesis.PlaceVote.collections(ast)
    pointer? = Autogenesis.Poll.place_spec(ast) != nil

    errors =
      cond do
        length(collections) > 1 ->
          [
            ~s|PlaceVote: this page has #{length(collections)} place votes (#{Enum.map_join(collections, ", ", &~s|"#{&1}"|)}). | <>
              ~s|The event has one place, so it has ONE PlaceVote – keep one and remove the rest.|
          ]

        collections != [] and pointer? ->
          [
            ~s|PlaceVote: the page also has a "poll" entry that settles the place. The event has one place vote – | <>
              ~s|keep the PlaceVote and drop "settles": "place" (and its "__poll_lock__" control).|
          ]

        true ->
          []
      end

    if errors == [], do: :ok, else: {:error, errors}
  end

  def validate(_), do: :ok
end
