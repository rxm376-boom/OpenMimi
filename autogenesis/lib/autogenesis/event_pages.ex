defmodule Autogenesis.EventPages do
  @moduledoc """
  COMPONENT-CONTRACT-PLAN §1–§2 (owner, Sep 24 2026) – AN EVENT HAS TWO
  PAGES, AND EACH IS ITS OWN SCREEN.

  People call them **Plans** and **Memories**; the code calls them `before`
  and `after`.

    * The PLANS page is the screen `initial_screen` names – the screen every
      event already opened on, so every reader that means "the event's page"
      (the platform's own vote insert, reachability, the renderer's fallback)
      keeps meaning it. Everyone sees it until the event is over, the day
      itself included.
    * The MEMORIES page is the screen named `"after"`. It replaces Plans once
      the event is over – always; there is no switch (owner, Sep 25 2026).
      EVERY event has one (owner, Sep 25 2026): the doctrine asks for it, every
      template carries it, and `MemoriesPageRepair` adds it to a tree that
      came back without. A tree that still has none (a build older than the
      repair, never edited since) keeps showing Plans.

  The two pages share everything underneath – state, collections, actions,
  pointers, the event's facts and the platform's records – and nothing on
  top: a block lives on ONE page. There is no inheritance, no per-page
  override and no "shows on"; a heading wanted on both pages is two headings.
  Any other screen is an inner screen a button opens, from either page.

  What this replaced (the first build of the same day): one page whose
  top-level blocks carried a `placement` per phase – hidden here, pinned to a
  position there – pre-picked from their content when added. The owner ruled
  it out: each phase is its own page, and only the data is shared.
  """

  alias Autogenesis.PagePhase

  @after_screen "after"

  @doc "The two pages, in the code's spelling: before | after."
  def pages, do: PagePhase.pages()

  @doc "The screen name that IS the Memories page."
  def after_screen, do: @after_screen

  @doc "A page tab value, or nil for anything that is not one of the two."
  def tab(t) when is_binary(t), do: if(t in pages(), do: t, else: nil)
  def tab(_), do: nil

  @doc """
  What people call each page – EXACTLY the words edit mode's tabs use
  (`phaseTabLabel` in phase_tabs.dart), so a reply names the tab they see.
  """
  def label("before"), do: "Plans"
  def label("after"), do: "Memories"
  def label(_), do: nil

  @doc """
  The screen that draws `page` in this tree, or nil when the tree has none:
  the Plans page is `initial_screen` (else the first screen); the Memories
  page is the screen named "after", when there is one.
  """
  def screen_for(ast, "after") when is_map(ast) do
    case Map.get(ast, "screens") do
      %{@after_screen => %{}} -> @after_screen
      _ -> nil
    end
  end

  def screen_for(ast, "before") when is_map(ast) do
    case Map.get(ast, "screens") do
      %{} = screens when map_size(screens) > 0 ->
        initial = Map.get(ast, "initial_screen")

        cond do
          is_binary(initial) and is_map(screens[initial]) -> initial
          true -> screens |> Map.keys() |> Enum.reject(&(&1 == @after_screen)) |> List.first()
        end

      _ ->
        nil
    end
  end

  def screen_for(_, _), do: nil

  @doc "Does this tree have a Memories page?"
  def after?(ast), do: screen_for(ast, "after") != nil

  # WHAT ONLY WORKS BEFORE THE EVENT (owner, Sep 30 2026): the answer, the
  # votes and the countdown. A block holding one is never moved or copied to
  # Memories – by the host's "Move to Memories" or by Mimi's. The teaching
  # below says the same in prose; this is the list both doors check, and the
  # app draws the same list (`kPlansOnlyTypes`).
  @plans_only ~w(Rsvp DatePoll PlaceVote Countdown)

  @doc "The block types that stay on Plans."
  def plans_only_types, do: @plans_only

  @doc "Whether a block – or anything inside it – only works before the event."
  def plans_only?(%{} = node) do
    Map.get(node, "type") in @plans_only or Enum.any?(Map.values(node), &plans_only?/1)
  end

  def plans_only?(list) when is_list(list), do: Enum.any?(list, &plans_only?/1)
  def plans_only?(_), do: false

  @doc """
  Which page a node-op path addresses: "before" (Plans), "after" (Memories),
  "inner" (a screen a button opens), or nil for a path that is not in a
  screen. An audience fork's prefix is looked through. For the funnel.
  """
  def page_of_path(ast, ["audiences", _tier | rest]), do: page_of_path(ast, rest)
  def page_of_path(_ast, ["ui" | _]), do: "before"

  def page_of_path(ast, ["screens", @after_screen | _]) when is_map(ast), do: "after"

  def page_of_path(ast, ["screens", name | _]) when is_map(ast) and is_binary(name),
    do: if(name == screen_for(ast, "before"), do: "before", else: "inner")

  def page_of_path(_, _), do: nil

  @doc """
  The page a NEW block's content belongs to when nobody said which: photos, a
  collage, a guestbook, a sticker wall or a wrap-up read as Memories; the RSVP
  and everything else as Plans. Read from the block's content the way the
  platform always read it (`PagePhase.phases_for_node/2`).
  """
  def page_for_node(ast, node) when is_map(node) do
    set = PagePhase.phases_for_node(ast, node)
    # The day itself is Plans – unless the block also reads afterwards, as
    # photos do (taken on the day, looked at after): then it is Memories'.
    if "after" in set and "before" not in set, do: "after", else: "before"
  end

  def page_for_node(_, _), do: "before"

  @doc """
  Where an edit's NEW top-level blocks landed: `%{"before" => n, "after" => m}`
  counting the blocks (by nid) the new tree's page screens hold that the old
  tree did not. Pages with none are absent. JSON strings or maps; anything
  unreadable counts as nothing. Read by the AI door's reply ("added to
  Memories") and its funnel event.
  """
  def added_to(old, new) do
    old = decode(old)
    new = decode(new)
    old_nids = old |> Autogenesis.AstRoots.roots() |> Enum.flat_map(&top_nids/1) |> MapSet.new()

    for page <- pages(),
        screen = screen_for(new, page),
        screen != nil,
        n = new |> get_in(["screens", screen]) |> top_nids() |> Enum.count(&(not MapSet.member?(old_nids, &1))),
        n > 0,
        into: %{},
        do: {page, n}
  end

  defp top_nids(%{"children" => kids}) when is_list(kids),
    do: for(%{"nid" => nid} when is_binary(nid) and nid != "" <- kids, do: nid)

  defp top_nids(_), do: []

  defp decode(%{} = m), do: m

  defp decode(s) when is_binary(s) do
    case Jason.decode(s) do
      {:ok, %{} = m} -> m
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  @doc """
  THE teaching of the two pages, for every model that writes or edits an
  event. One description, read by the builder's catalog and every edit rung.
  """
  def teaching do
    """
    ====================================================================
    TWO PAGES – PLANS AND MEMORIES
    ====================================================================
    EVERY event has two pages, and each is its own screen. Write BOTH, on a
    new event and whenever a tree you return lacks one:
      PLANS     the screen "initial_screen" names. Everyone sees it until the
                event is over, the day itself included: the invitation, the
                answer, the plan.
      MEMORIES  the screen named "#{@after_screen}". It replaces Plans once the
                event is over: the photos, the guestbook, the thanks, how it
                went. Design it for that moment – it is not a copy of Plans.
    The two share everything UNDERNEATH – state, collections, actions,
    pointers, the event's facts ($context.event) – and no blocks. A block
    lives on ONE page; something wanted on both is two blocks.
    The Rsvp and the planning parts (a bring list, a poll, a schedule, a date
    vote, a countdown, sign-up slots) belong on Plans – never put an Rsvp on
    "#{@after_screen}". The PhotoDrop, a collage, a guestbook, a sticker wall
    and a wrap-up belong on Memories.
    Any OTHER screen is an inner screen a Button opens (navigate); a navigate
    to the initial_screen returns to whichever page is showing. There is no
    tab bar: never declare "nav".
    A block you ADD goes on the page the host is looking at, unless the words
    name the other one; with neither, put it where its content belongs.
    """
  end

  @doc """
  The line telling a model which page the host is looking at, or "" when
  there is none. Used by every AI edit rung.
  """
  def tab_note(tab) do
    case tab(tab) do
      nil ->
        ""

      t ->
        screen = if t == "after", do: ~s(the screen named "#{@after_screen}"), else: ~s(the screen "initial_screen" names)

        """

        THE HOST IS LOOKING AT THE #{String.upcase(label(t))} PAGE (#{screen}).
        A block they ask for goes on THIS page, and "move this up" means its
        place on this page – unless the words name the other page.
        """
    end
  end
end
