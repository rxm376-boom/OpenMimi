defmodule Autogenesis.Archetype do
  @moduledoc """
  SKELETON §2: the occasion's SHAPE, and what the platform expects of a page
  of that shape.

  The lifecycle says WHEN an event happens; the archetype says WHAT KIND of
  thing it is. That is the fact the manager was missing. Every rule it had
  keyed off the lifecycle and off which components happened to be in the
  tree, so it could tell that a page was recurring but not that it was a
  BOOK CLUB, and "on track" meant the same thing for a fundraiser three days
  from its target as for a dinner party three days out.

  WHERE THE EXPECTATIONS ARE READ. `expects/1` is advisory, and it is read by
  `Autogenesis.Shape` — the post-ship advisory that already turns "this page
  is missing a block" into a host-facing card — NOT by a validator. That is
  deliberate. `ValidatorSuite` has no notion of an advisory error: `run/1`
  returns a fixed set of category results that `AI.finalize_ast` destructures
  positionally, and `flat/1` is set-difference regression detection, where an
  ignorable error would escalate a perfectly good targeted edit. A missing
  block is also not a broken build — it is a suggestion, and suggestions
  already have a home.

  Templates are the forcing function: each one is checked against its own
  category by `scripts/validate_templates.exs`, so an exemplar that claims to
  be a `series` and has no NextUp is caught before it can teach that shape to
  a generation.
  """

  alias Autogenesis.Sandbox.Build

  @labels %{
    "gathering" => "Gathering",
    "series" => "Series",
    "trip" => "Trip",
    "day_of" => "Day of",
    "decision" => "Decision"
  }

  # One line each, for the host's Event details chips. What the shape MEANS
  # to them, not what the platform does with it.
  @blurbs %{
    "gathering" => "People come to one occasion",
    "series" => "The same thing on a rhythm",
    "trip" => "Several days away",
    "day_of" => "One day, a run of show",
    "decision" => "The group is deciding"
  }

  @doc "The five shapes, in the order the host's chips show them."
  def all, do: Build.valid_archetypes()

  @doc "The host-facing name of a shape."
  def label(a), do: Map.get(@labels, a)

  @doc "The one-line description under a shape's chip."
  def blurb(a), do: Map.get(@blurbs, a)

  @doc "True when the string is one of the five."
  def valid?(a), do: a in Build.valid_archetypes()

  # WHAT THE OCCASION IS ASKED FOR AFTERWARDS.
  #
  # Her note: a social night gets "add your photos" and a study group should
  # not — pictures nobody was ever going to take. The manager has been blind
  # to this: `archetype` is read by the page, the outcome, the phases, the
  # shape rules, the templates and the serializer, and by NONE of watchers.ex,
  # care.ex or the sweeper, so every occasion has been chased in the same
  # words.
  #
  # A TABLE, read by the sweeper's two after-event surfaces (the wrap line and
  # the nudge), because a rule in prose is not a contract — the same reason
  # `expects/1` below is a table read by Shape.
  #
  # COARSE ON PURPOSE. A finer vocabulary would be guessing at domains the
  # archetype does not carry: `series` is a book club AND a run club, and the
  # platform cannot tell them apart.
  #
  # THREE VALUES NOW, NOT TWO (AFTER-PLAN §4, owner, Sep 17 2026). This table
  # used to answer `:none` for series and decision — "where it cannot tell, it
  # asks for nothing" — and that asked the wrong question: not "was there an
  # evening?" but "did anything come out of this?". Something always does. A
  # book club leaves its notes and the next book, a fundraiser leaves the
  # receipts and the final tally, a decision leaves the thing that was decided.
  # Photographs are the wrong ask for all three and silence is worse, so the
  # third value this comment reserved for "the day it earns itself" is here:
  #
  #   :photos  people were in a room — the drop takes photos and videos, and
  #            the wrap line asks for the pictures;
  #   :files   something came OUT of it — the drop ALSO takes documents, and
  #            the wrap line asks for what people took away.
  #
  # It still counts MEDIA and never "notes": a file is an upload the platform
  # verified, not a sentence somebody typed.
  #
  # `:none` IS NO LONGER USED by any shape and stays a legal answer, so a table
  # entry can still say "ask for nothing" the day a shape really means it.
  #
  # UNKNOWN FALLS BACK TO :photos, which is what every event does today: a
  # table nobody has taught about a new archetype should change nothing.
  @afterwards %{
    # People were in a room together. Somebody has pictures.
    "gathering" => :photos,
    "trip" => :photos,
    "day_of" => :photos,
    # Something came out of it that is worth keeping, and it is rarely a
    # photograph: the notes and the next book, the write-up of what was
    # decided.
    "series" => :files,
    "decision" => :files
  }

  @doc """
  What this occasion is asked for once it is over: `:photos`, `:files` or
  `:none`. Anything unrecognised is `:photos`, which is what the platform did
  before this table existed.
  """
  def afterwards(archetype), do: Map.get(@afterwards, archetype, :photos)

  @doc "The table, so a test reads the same thing the sweeper does."
  def afterwards_table, do: @afterwards

  # (The cover REGISTER table lived here – which kind of picture the platform
  # would search for on an occasion's behalf. Gone with the automatic cover,
  # owner Sep 27 2026: a picture is only ever the host's own pick.)

  @doc """
  What a page of this shape is expected to declare, as
  `[{key, requirement}]` where `key` is a component type, a platform pointer
  or a lifecycle, and `requirement` is `:always` or `{:when, condition}`.

  `Shape` turns a missing `:always` entry into a host-facing card; the
  conditional ones only fire when the page's own content asks for them (a
  gathering needs a bring list only if food is in the air). Nothing here
  fails a build.
  """
  def expects("gathering"),
    do: [{"Rsvp", :always}, {"claims", {:when, :food_with_guests}}]

  # NextUp and epochs are gated on the RECURRING lifecycle, not on the
  # archetype alone: without a cadence there is no next occurrence to
  # project, so NextUp would have nothing to show. A standing page with a
  # rhythm but no declared cadence (a running tally, a playgroup that meets
  # "most Thursdays") is still a series — it just has no "next one" block to
  # be missing. That clause is also where `log` landed when AFTER-PLAN
  # removed it: the shape it described was always a series without a cadence.
  def expects("series"),
    do: [{"NextUp", {:when, :recurring}}, {"epochs", {:when, :recurring}}, {"Rsvp", {:when, :guests}}]

  def expects("trip"),
    do: [{"agenda", :always}, {"Settlement", {:when, :cost}}]

  # `drive` HAD A CLAUSE HERE and both it and the `goal` time shape are gone
  # (UX-AUDIT-9, owner, Sep 20 2026). The rule it broke is the one `log` broke
  # before it, one notch stricter: an event is an occasion, and an occasion is
  # a place and a time that people are at TOGETHER. A deadline is not that. It
  # is an accounting cutoff, nobody is anywhere at 11:59pm on the 30th, and a
  # page with no moment has no before — which is the half of "it has an after"
  # that went unsaid when `log` went.
  #
  # AND IT HAD BECOME THE DRAWER NON-EVENTS WERE FILED IN. `log` was retired
  # because trackers are not events; four trackers then came straight back as
  # drives (Exam Prep, The 30-Day Challenge, Race Training, The Weight Plan)
  # on the reasoning that "a tracker with a target and a date IS a drive",
  # because `drive` was the only shape that accepted a target. It was not a
  # slip in the re-founding — it is what a shape with no moment in it attracts.
  #
  # WHAT SURVIVES, and it is the whole of the capability: `outcome_kind` is
  # DECLARED-else-defaulted, never pinned to a shape, so "amount" is still one
  # of the five kinds and everything that reads it — the floor, the shortfall
  # watcher, the pulse, `goal_target`, PayButton — works unchanged on a DATED
  # event. A fundraiser is a gathering with a target and a day, which is what
  # one nearly always is: the house needs £800 because there is a weekend at
  # the house. The case that does not survive is a standing fundraiser with no
  # occasion behind it, which is a different product.
  def expects("day_of"),
    do: [{"agenda", :always}, {"claims", :always}]

  # WHICH instrument depends on WHAT is undecided: a DatePoll settles a day,
  # an AvailabilityGrid settles a repeating slot. Both are platform-drawn and
  # both carry a host lock-in that writes the lifecycle; neither can do the
  # other's job (the doctrine has said so since the grid got its own section).
  def expects("decision"),
    do: [
      {"DatePoll", {:when, :tbd_date}},
      {"AvailabilityGrid", {:when, :tbd_slot}},
      {"poll", {:when, :decided_thing}}
    ]

  def expects(_), do: []

  @doc """
  The shape a declared time shape implies, used to fill the gap when nothing
  else says — the create sheet's chips constrain the archetype the same way
  they constrain intake's classification.
  """
  def from_lifecycle("recurring"), do: "series"
  def from_lifecycle("tbd"), do: "decision"
  def from_lifecycle("dated"), do: "gathering"
  # `goal` HAD ITS OWN SHAPE HERE (`drive`) AND BOTH ARE GONE — UX-AUDIT-9,
  # Sep 20 2026. See `expects/1` above for why. An event made before the
  # removal keeps whatever is in its column and classifies to nothing, which
  # is the same answer this function has always given a shape it cannot name.
  #
  # `ongoing` HAD ITS OWN SHAPE HERE (`log`) AND BOTH ARE GONE — AFTER-PLAN,
  # Sep 17 2026. SKELETON §5 added it so a standing page classified to
  # something rather than to nothing; the events pivot then made the question
  # different. A page with no terminus never reaches `after`, so it has no
  # afterlife, and the afterlife is half of what an event is. The pages that
  # were genuinely occasions (a playgroup's standing night) are series with no
  # declared cadence, which `expects/1` above already handles; the ones that
  # were dashboards are not events and left the corpus with the shape.
  def from_lifecycle(_), do: nil

  @doc """
  THE TIME SHAPE A SHAPE IMPLIES — the inverse of `from_lifecycle/1`, and the
  answer to "what kind of when is this occasion".

  A TEMPLATE IS A FILE ON DISK, so it cannot know a date. It does know what
  kind of thing it is, because every template declares its `category`, which
  SKELETON §2 made the archetype — and the archetype is the occasion's shape.
  So the gallery already knows a book club repeats and a date poll is waiting
  on a vote, without one new declaration anywhere. The clone's details step
  states that shape and asks only for its PARAMETER, which is the half a host
  supplies.

  `trip` and `day_of` have no entry in `from_lifecycle/1` (nothing maps a
  lifecycle ONTO them) and both are dated: several days away still starts on
  a day, and a run of show is one day by definition.

  Advisory, like `expects/1`. Nothing rejects a build whose lifecycle and
  archetype disagree — a monthly bake sale is a real thing, it is just not
  what a page written for one Saturday says.
  """
  def lifecycle("gathering"), do: "dated"
  def lifecycle("series"), do: "recurring"
  def lifecycle("trip"), do: "dated"
  def lifecycle("day_of"), do: "dated"
  def lifecycle("decision"), do: "tbd"
  def lifecycle(_), do: nil

  @doc """
  DOES ANYBODY TURN UP? — the shapes whose attendees are somewhere.

  Lifted out of `EventBrief.details_row/1`, which has asked this since
  VIRTUAL-PLAN and is now one of two readers: the desk decides whether to
  nag a host for a missing place, and the home rail decides whether a card
  says "Place not set" or says nothing about a place at all. A decision has
  no venue and no attendees yet — there is no day to be anywhere on. Both
  surfaces must answer the same way or a host is told to fix something the
  rail never asked for.

  An UNCLASSIFIED event gathers, which keeps every page built before the
  archetype column behaving exactly as it did.

  This is the SHAPE half of the question. `Autogenesis.Channel` is the other
  half — shape says whether there are attendees, channel says where they
  are — and a caller that cares about a place needs both.
  """
  def gathers?(build) do
    case for_build(build) do
      nil -> true
      shape -> shape in ~w(gathering series trip day_of)
    end
  end

  @doc """
  The archetype for a build, falling back to the shape its lifecycle implies
  so a pre-pivot page (archetype NULL) still reads as something. nil only
  when neither is known.
  """
  def for_build(build) do
    case Map.get(build, :archetype) do
      a when is_binary(a) -> a
      # ROUND-DAY-PLAN: a date the host will announce is nobody deciding
      # anything – the event is a gathering whose day is still to come.
      _ -> if announced?(build), do: "gathering", else: from_lifecycle(Map.get(build, :lifecycle))
    end
  end

  @doc """
  ROUND-DAY-PLAN: is this an undecided event whose HOST will announce the
  day? Then it is not a `decision` – that shape is a page whose whole job is
  the group's vote, and the first thing it would put on the page is a poll.
  """
  def announced?(build) do
    Map.get(build, :lifecycle) == "tbd" and Autogenesis.Sandbox.Build.host_announces?(build)
  end
end
