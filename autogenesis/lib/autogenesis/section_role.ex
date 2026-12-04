defmodule Autogenesis.SectionRole do
  @moduledoc """
  OCCASION-PLAN §1: what a section is ABOUT.

  THE GAP. `Section` has been a real component since long before the pivot,
  and the corpus uses it hundreds of times — but nothing on it says what it
  is FOR. So the platform reads a page the way a stranger reads a poster: it
  can see that there is a Map in here somewhere and guess. Three consequences,
  all of them things a host notices:

    * the manager infers a page's blocks from COMPONENT TYPES
      (`Archetype.expects/1` → `Shape.watch`), which is inference over a
      drawing rather than reading a statement;
    * a long event page has no navigation — the location facts, the getting-
      there facts and the bring list are three scrolls apart with nothing
      tying them together;
    * the platform has nowhere to put its OWN location block, which is what
      the timed reveal (OCCASION-PLAN §2) needs.

  THE SHAPE OF THE ANSWER. An optional `role` prop on Section, from a CLOSED
  vocabulary, sitting beside `phase` — the same shape, the same precedent,
  the same layer. The model declares; the platform reads. It is deliberately
  NOT a pointer: a pointer names a FACT the platform reads and writes
  against (claims, agenda, poll), whereas this labels a UI node, which is
  exactly what `phase` already is.

  ## The nine

  Each is a question a guest actually asks, not a taxonomy:

      location    where, the map, parking, how to get in
      transport   rides, carpool, who is driving
      schedule    agenda, run of show, timings
      food        menu, dietary, what is being served
      stuff       the bring list, gear, packing — claims live here
      money       cost, splitting, payment
      people      the RSVP, who is coming, roles
      memories    photos, guestbook, sticker wall — the after section
      updates     announcements, Q&A, chat

  `food` and `stuff` stay separate on purpose: "what are we eating" and "what
  do I carry" are different questions, and a potluck answers both. A section
  declares the DOMINANT one — no section carries two.

  ## What it is not

  It is not a GATE and does not imply one. Visibility is `visible_when` /
  `hidden_when` / `visible_roles` (any node, a whole Section included) and,
  above those, the server-side ones that actually withhold — `Audiences`
  strips the tree per tier, `GuestPrivacy` redacts fields. A role says what a
  section is ABOUT; who may see it is a different question with its own
  answer.

  It is not an IDENTITY either: two sections may resolve to the same role and
  do in the corpus today (bake-sale's "Your bag" and "Your orders" are both
  `money`). Anything keyed per-section keys on the nid.

  It applies to TOP-LEVEL sections — a direct child of a screen's Page. A
  Section nested in a Tabs panel or a Card is not one: tabs are already
  navigation, and the walk below never descends past the first level for this
  reason.

  UNDECLARED IS ALWAYS VALID. This is a hint, never a requirement, and there
  is deliberately no validator lane for it: `phase` set that precedent (it is
  read tolerantly by `PagePhase.declared/1` and validated nowhere), and
  `ValidatorSuite` has no advisory concept to hang it on. An unknown role
  string reads exactly like no role at all.

  ## Inference, and why it insists on being sure

  Pages built before any of this exist in their thousands, so `classify/1`
  falls back to reading the component types — but ONLY when they resolve to
  exactly ONE role. A section holding both a Map and an Rsvp is about two
  things, and the platform does not guess which one wins; it says nothing,
  and the section gets no chip. That is the same discipline the claims
  pointer follows in refusing to match a holder name back to the roster: a
  confident wrong answer here is worse than silence, because the manager now
  believes it.

  There is no inference from a section's TITLE. Matching "Where to find us"
  to `location` would be a third source of truth that drifts from the other
  two, and the corpus sweep declares roles outright anyway.
  """

  alias Autogenesis.{AstRoots, Claims, PagePhase}

  @roles ~w(location transport schedule food stuff money people memories updates)

  # The page's own chrome. Never carries a role, declared or inferred: these
  # are navigation and page furniture, not chapters, and inferring from what
  # they CONTAIN is how a top-level TabView holding a Map gets read as the
  # location section. (bake-sale does exactly that today.) Same list, and the
  # same reasoning, as `PagePhase`'s chrome.
  @chrome ~w(PageHeader Toolbar NavBar Tabs TabView TabPanel StickyBar Fab Breadcrumbs Sidebar Drawer)

  # Fallback chip words. The jump bar prefers the section's OWN title — those
  # are the host's words about their own event — and reaches for these only
  # when a section has no title. Kept short: they render in a chip.
  @labels %{
    "location" => "Where",
    "transport" => "Getting there",
    "schedule" => "Schedule",
    "food" => "Food",
    "stuff" => "Bring",
    "money" => "Money",
    "people" => "Who's coming",
    "memories" => "Photos",
    "updates" => "Updates"
  }

  # Inference, back-compat only. A role appears here only where its
  # components are UNAMBIGUOUS about it. `transport` and `food` have no entry
  # on purpose: nothing in the component vocabulary means "this is about
  # getting there" or "this is about the menu" — those are declared or they
  # are nothing, which is more honest than a keyword guess.
  @by_type %{
    "location" => ~w(Map PlaceInput),
    "schedule" => ~w(Agenda Timeline NextUp DayStrip),
    "money" => ~w(Settlement PayButton Cart),
    "people" => ~w(Rsvp Waitlist SeatingChart),
    "memories" => ~w(PhotoGallery StickerWall Collage Guestbook),
    "updates" => ~w(QABox ChatThread CommentThread)
  }

  @doc "The nine roles a section may declare."
  def roles, do: @roles

  @doc "True when the string is one of the nine."
  def valid?(r), do: r in @roles

  @doc "The fallback chip word for a role, when a section has no title of its own."
  def label(r), do: Map.get(@labels, r)

  @doc """
  Every top-level section of every screen that resolves to a role, as
  `%{nid => role}` — the same shape and the same key as
  `PagePhase.classify/1`, so the client looks both up the same way.

  A declared `role` wins. Otherwise the section's component types are read,
  and only a UNIQUE match counts. Sections that resolve to nothing are absent
  from the map rather than present with a nil.
  """
  def classify(ast) when is_map(ast) do
    claims_source = claims_source(ast)

    ast
    |> AstRoots.roots()
    |> Enum.flat_map(&top_level/1)
    |> Enum.reduce(%{}, fn node, acc ->
      with nid when is_binary(nid) and nid != "" <- node["nid"],
           role when is_binary(role) <- role_of(node, claims_source) do
        Map.put(acc, nid, role)
      else
        _ -> acc
      end
    end)
  rescue
    _ -> %{}
  end

  def classify(_), do: %{}

  @doc "The set of roles this page resolves to at all. The manager's read."
  def roles_in(ast) do
    ast |> classify() |> Map.values() |> MapSet.new()
  end

  @doc "Does this page have a section about `role`?"
  def has?(ast, role), do: MapSet.member?(roles_in(ast), role)

  # ── resolution ────────────────────────────────────────────────────────────

  defp role_of(%{"type" => t}, _claims_source) when t in @chrome, do: nil

  defp role_of(node, claims_source) do
    case declared(node) do
      nil -> inferred(node, claims_source)
      role -> role
    end
  end

  defp declared(%{"role" => r}) when is_binary(r), do: if(r in @roles, do: r, else: nil)
  defp declared(_), do: nil

  # UNIQUENESS OR NOTHING. Every role whose components appear in this section
  # is a candidate; exactly one candidate resolves, anything else stays
  # silent. The bring list is checked the same way the phase reader checks it
  # — by the declared `claims` pointer's source, not by a component type,
  # because a bring list is an ordinary List bound to a declared source.
  defp inferred(node, claims_source) do
    types = PagePhase.types_in(node)

    candidates =
      @by_type
      |> Enum.filter(fn {_role, list} -> Enum.any?(list, &MapSet.member?(types, &1)) end)
      |> Enum.map(&elem(&1, 0))

    candidates =
      if claims_source && MapSet.member?(PagePhase.sources_in(node), claims_source),
        do: ["stuff" | candidates],
        else: candidates

    case Enum.uniq(candidates) do
      [one] -> one
      _ -> nil
    end
  end

  defp claims_source(ast) do
    case Claims.spec(ast) do
      %{source: s} when is_binary(s) and s != "" -> s
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp top_level(%{"children" => children}) when is_list(children),
    do: Enum.filter(children, &is_map/1)

  defp top_level(_), do: []
end
