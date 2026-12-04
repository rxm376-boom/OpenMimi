defmodule Autogenesis.Shape do
  @moduledoc """
  MANAGER-PLAN §3 — Level 3: the manager decides the event needs a
  mechanism that does not exist (or carries one it does not need), and
  proposes the change through the edit ladder.

  DETERMINISTIC TRIGGERS. `watch/3` is an ordinary watcher: it reads the
  brief's facts and the page's own shape (which components it declares) and
  emits concerns of family "shape" with two proposal kinds:

    * `:add`  — a capability card (Autogenesis.CapabilityCards) the evidence
                calls for. Executed by the OWNER as an ordinary edit through
                the draft session (the edit ladder, its validators and the
                Keep / Undo preview) — the desk row's "Add it" enters edit
                mode with the card's prompt and sends it. Never automatic in
                this pass: an evolve on a page guests are using is the one
                change worth a human's eyes (MANAGER-PLAN "Not done").
    * `:tidy` — a deterministic prop change or hide on ONE node, applied
                here (`apply_tidy/3`) through `Builds.Draft.apply_node_op`
                — the same function a host's edit-mode tap runs — and
                published with the quick publish (no model). Reversible
                (`undo_tidy/3` = the opposite op). Runs by itself under
                "Let Mimi shape the page · tidy", with a note and an Undo.

  BOUNDARIES. One shape change a day per event; never on the event's day;
  never a delete; a tidy on a node the index cannot address is not proposed.
  """

  require Logger

  alias Autogenesis.{Builds, CapabilityCards, HostNotify, StructuralEdit}

  # WHOLE WORDS, NOT SUBSTRINGS. `String.contains?` matched "eat" inside great,
  # seat, feature, repeat, create and heat — so 18 of the 57 offerable templates
  # registered as "food is in the air" on noise alone, and their hosts would be
  # proposed a bring list for a game night, a photo wall or a yard sale. This is
  # the second half of the same defect as @structural_keys below: that one
  # stopped component NAMES being read as copy, this stops ordinary English
  # being read as food.
  #
  # "bar" is gone with it: as a whole word it is a VENUE, and nobody brings a
  # dish to one. It was the only food word in book-club, fundraiser,
  # momentum-habits, project-tracker, recall, run-club and star-bank — every one
  # of them a progress bar. barbecue/bbq/grill still carry the cookout case.
  #
  # A RESTAURANT IS FOOD (walk, Journey 11): "Stop asking about food at RSVP?
  # No food is mentioned anywhere" sat on an opening night's desk – plates,
  # oysters, steak, mezcal, flan and a kitchen – because none of those words
  # was here. The words a menu and a kitchen are written in joined – as FOOD
  # SERVED (`@served_words`): they make diet questions belong, and never ask
  # for a bring list, since nobody brings a dish to a restaurant or a supper
  # club (the popup template's "supper club" asked for one).
  @food_words ~w(food dinner lunch brunch breakfast potluck snack snacks dish dishes bring cook bbq barbecue
                 grill pizza cake dessert drink drinks menu catering picnic taco feast meal eat eating)
  @served_words ~w(restaurant kitchen chef supper tasting plates oysters oyster steak wine cocktail cocktails
                   bakery bread cheese appetizers tapas mezcal flan sushi curry noodles dumplings)
  @food_re Regex.compile!("\\b(?:" <> Enum.join(@food_words ++ @served_words, "|") <> ")\\b")
  @bring_re Regex.compile!("\\b(?:" <> Enum.join(@food_words, "|") <> ")\\b")
  # The props Mimi may propose a change to. A strict subset of `Draft`'s
  # `@style_props` — the WRITE is validated there, and this list is only about
  # what the assistant is allowed to bring up. `hidden` rides along: hiding a
  # block is the same kind of change, through the same writer.
  @tidy_props ~w(hidden needs show_place show_countdown plus_ones show_list transport)

  # How many chips the rail may offer at once. The catalog is 44 and the rail
  # is a Wrap with no "more" affordance, so this is the line between a
  # suggestion and a wall. Browsing the whole shelf is the block palette's job.
  @max_chips 6

  @doc "Whether words are about food (the same words the tidy rail reads)."
  def food_text?(text) when is_binary(text), do: Regex.match?(@food_re, String.downcase(text))
  def food_text?(_), do: false

  @doc "The props Mimi may propose a change to (PHASE-PLAN §4)."
  def tidy_props, do: @tidy_props

  @doc "The Level 3 watcher (registered in Autogenesis.Watchers)."
  def watch(facts, build, _today) do
    ast = decode(Map.get(build, :raw_code))

    if ast == %{} do
      []
    else
      types = component_types(ast)
      index = StructuralEdit.node_index(ast)
      text = String.downcase(page_text(ast) <> " " <> to_string(Map.get(build, :prompt)) <> " " <> to_string(Map.get(build, :title)))
      food? = Regex.match?(@food_re, text)
      # Food guests could bring – what a bring list is for.
      bring? = Regex.match?(@bring_re, text)
      going = get_in(facts, [:counts, :going]) || 0
      lifecycle = Map.get(build, :lifecycle)
      # DECIDE TOGETHER: what a tbd page is deciding its way toward, so the
      # expectation asks for the instrument that can settle THAT question.
      # Defaults to "dated", which is what every tbd event meant before the
      # param carried anything. Read off the build the same way `lifecycle`
      # is, so a synthetic build (two of the three watcher paths) answers.
      # ROUND-DAY-PLAN: an undecided event whose HOST will announce the day
      # is deciding nothing with anybody, so it is owed no poll and no grid –
      # proposing one would put a question to guests nobody means to read.
      tbd_target =
        if Autogenesis.Sandbox.Build.host_announces?(build),
          do: "announced",
          else: Autogenesis.Sandbox.Build.tbd_target(build)
      # SKELETON §2: the occasion's shape. From the facts first (the watchers
      # get a synthetic build on two of three paths), the build second.
      archetype = Map.get(facts, :archetype) || Autogenesis.Archetype.for_build(build)

      # What a page of this shape is expected to declare. These come FIRST so
      # that when a shape rule and a heuristic rule name the same card, the
      # shape's reason is the one the host reads — "a series with no 'next
      # one' block" is a better sentence than the lifecycle's version of it,
      # and it fires for a series whose lifecycle was never set to recurring.
      shape_rules = archetype_rules(archetype, ast, types, bring?, lifecycle, tbd_target)

      add_rules = shape_rules ++ [
        # A crowd, food in the air, nothing to claim.
        {going >= 6 and bring? and not has_claim_list?(ast), "bring_list", "#{going} going and food is involved – nothing to claim yet"},
        # Still picking the day with nothing to vote on.
        {lifecycle == "tbd" and tbd_target == "dated" and "DatePoll" not in types, "date_poll",
         "The date is still being picked and there's no poll"},
        # Still picking the repeating slot with nothing to mark.
        {lifecycle == "tbd" and tbd_target == "recurring" and "AvailabilityGrid" not in types,
         "slot_poll", "The night is still being picked and there's nothing to mark availability on"},
        # A cost declared, nothing to settle it with. Chip-in IS a way to pay
        # it – the RSVP carries the button (SETTINGS-PLAN §4).
        {is_cost(Map.get(build, :cost_per_person)) and not Autogenesis.Payment.chip_in?(build) and
           not (("Settlement" in types) or ("PayButton" in types)), "settle_up",
         "A cost per person is set – nothing on the page collects or splits it"},
        # A series that resets, without the block that shows the next one.
        {lifecycle == "recurring" and "NextUp" not in types, "next_up", "A series without a 'next one' block – guests can't see when it is"},
        # Guests are asking in the chat and there is nowhere to ask.
        {length(Map.get(facts, :chat_questions, [])) >= 2 and "QABox" not in types, "questions_box", "Questions keep landing in the chat – a Q&A box would catch them"},
        # OCCASION-PLAN §4: THE EVENT'S AFTERLIFE. The day has passed and
        # there is nowhere for the photos to land, so the page — the one
        # thing everyone who came already has a link to — goes quiet at
        # exactly the moment people have something to put on it.
        #
        # Fired on days_to_go rather than the desk's phase because Shape is
        # handed a synthetic build on two of three paths and `facts` is what
        # survives that (the same trap that made archetype ride in facts).
        # Windowed to a month: proposing a photo wall a year later is noise,
        # not a nudge. And only for shapes people ATTEND — a log or a
        # decision has no afterwards worth photographing.
        {photos_wanted?(facts, archetype, ast), "photo_wall",
         "It's over and there's nowhere for anyone's photos to go"}
      ]

      adds =
        for {true, card_id, why} <- Enum.uniq_by(Enum.filter(add_rules, &elem(&1, 0)), &elem(&1, 1)),
            card = card(card_id),
            card != nil do
          %{
            id: "shape:add:#{card_id}",
            family: "shape",
            severity: :info,
            about: :hosts,
            title: offer_title(card),
            detail: why,
            proposal: %{kind: :add, card: card_id, prompt: card.prompt, audience: nil, topic: "shape", draft: nil, voice: :mimi},
            icon: "plus"
          }
        end

      tidies =
        Enum.flat_map(index, fn entry ->
          node = get_in_path(ast, entry["path"])
          tidy_for(node, entry, food?, build)
        end)

      adds ++ tidies
    end
  rescue
    _ -> []
  end

  # ── archetype rules (SKELETON §2) ──────────────────────────────────────────
  #
  # `Archetype.expects/1` says what a page of this shape should declare; this
  # turns each missing one into the capability card that adds it. Only the
  # expectations that HAVE a card are proposable — a gathering with no Rsvp
  # is a real gap but there is no "add an RSVP" card, and inventing a
  # proposal the host cannot act on is worse than staying quiet.
  defp archetype_rules(nil, _ast, _types, _food?, _lifecycle, _tbd_target), do: []

  defp archetype_rules(archetype, ast, types, food?, lifecycle, tbd_target) do
    archetype
    |> Autogenesis.Archetype.expects()
    |> Enum.flat_map(fn {key, requirement} ->
      if required?(requirement, food?, lifecycle, types, tbd_target) and missing?(key, ast, types) do
        case card_for(key) do
          nil -> []
          card_id -> [{true, card_id, why(archetype, key)}]
        end
      else
        []
      end
    end)
  end

  defp required?(:always, _food?, _lifecycle, _types, _tbd_target), do: true

  # Food AND an RSVP: a bake sale and a food truck are full of food words and
  # have no bring list on purpose — they sell, they do not gather. The RSVP is
  # what says the people coming are guests rather than customers.
  defp required?({:when, :food_with_guests}, food?, _lifecycle, types, _tbd_target),
    do: food? and "Rsvp" in types

  # A decision page wants a DatePoll only when the DAY is the undecided thing
  # — a group vote is a decision with nothing date-shaped about it, and a
  # group picking a weekly NIGHT wants the grid instead.
  defp required?({:when, :tbd_date}, _food?, lifecycle, _types, tbd_target),
    do: lifecycle == "tbd" and tbd_target == "dated"

  defp required?({:when, :tbd_slot}, _food?, lifecycle, _types, tbd_target),
    do: lifecycle == "tbd" and tbd_target == "recurring"

  # No cadence, no next occurrence to show.
  defp required?({:when, :recurring}, _food?, lifecycle, _types, _tbd_target),
    do: lifecycle == "recurring"

  # The conditional ones the platform cannot see from the tree alone are left
  # to the heuristic rules below, which already read the build's own columns.
  defp required?({:when, _}, _food?, _lifecycle, _types, _tbd_target), do: false

  # OCCASION-PLAN §1: an expectation may name a SECTION ROLE rather than a
  # component or a pointer — "this page should be about X somewhere" — which
  # is a statement the page makes about itself rather than a shape inferred
  # from what it happens to contain.
  # The day has passed, recently, on a shape people turned up to, and the page
  # says nothing about memories. `SectionRole.has?/2` is what makes the last
  # of those answerable without guessing: a declared `memories` section is a
  # statement, where "does it contain a PhotoGallery" is an inference that
  # misses a guestbook and a sticker wall.
  #
  # MULTIDAY-PLAN §2: "has passed" is the LAST day having passed – on a
  # weekend's Saturday it is still going. `days_to_end` is days-to-go on a
  # one-day event (and a hand-built facts map without it reads days-to-go).
  defp photos_wanted?(facts, archetype, ast) do
    days =
      case Map.fetch(facts, :days_to_end) do
        {:ok, n} when is_integer(n) -> n
        _ -> Map.get(facts, :days_to_go)
      end

    is_integer(days) and days < 0 and days >= -30 and
      archetype in ["gathering", "trip", "day_of", "series"] and
      not Autogenesis.SectionRole.has?(ast, "memories")
  end

  defp missing?("role:" <> role, ast, _types), do: not Autogenesis.SectionRole.has?(ast, role)
  defp missing?("claims", ast, _types), do: not has_claim_list?(ast)
  defp missing?("agenda", ast, _types), do: Autogenesis.Agenda.spec(ast) == nil
  defp missing?("pulse", ast, _types), do: blank_pulse?(ast)
  defp missing?("epochs", ast, _types), do: Autogenesis.Epochs.declared(ast) == nil
  defp missing?(type, _ast, types), do: type not in types

  defp blank_pulse?(ast) do
    case Map.get(ast, "pulse") do
      s when is_binary(s) -> String.trim(s) == ""
      nil -> true
      _ -> false
    end
  end

  defp card_for("claims"), do: "bring_list"
  defp card_for("agenda"), do: "day_of"
  defp card_for("pulse"), do: "goal_bar"
  defp card_for("epochs"), do: "next_up"
  defp card_for("NextUp"), do: "next_up"
  defp card_for("DatePoll"), do: "date_poll"
  defp card_for("AvailabilityGrid"), do: "slot_poll"
  defp card_for("Settlement"), do: "settle_up"
  defp card_for("PayButton"), do: "settle_up"
  defp card_for(_), do: nil

  defp why("series", "NextUp"), do: "A series without a 'next one' block – guests can't see when it is"
  defp why("series", "epochs"), do: "A series that never starts a new round – the page reads the same every time"
  defp why("trip", "agenda"), do: "A trip with no day-by-day – the itinerary is the thing people open it for"
  defp why("day_of", "agenda"), do: "A run of show with no schedule on the page"
  defp why("day_of", "claims"), do: "Jobs on the day with nobody assigned to them"
  # `why("drive", "pulse")` WAS HERE and went with the shape (UX-AUDIT-9,
  # Sep 20 2026). The pulse itself is untouched: it is declared per event, not
  # per shape, and a fundraiser on a dated event still has one.
  defp why("log", "pulse"), do: "A tracker with no number on the rail – the count is the whole point"
  defp why("gathering", "claims"), do: "Food is in the air and there's nothing to claim yet"
  defp why("decision", "DatePoll"), do: "The group is picking a date and there's no poll"

  defp why("decision", "AvailabilityGrid"),
    do: "The group is picking a repeating night and there's nothing to mark availability on"
  defp why(archetype, key), do: "A #{archetype} page usually declares #{key}"

  # ── tidy rules (one node each) ─────────────────────────────────────────────

  defp tidy_for(%{"type" => "Rsvp"} = node, entry, food?, build) do
    needs = Map.get(node, "needs")
    venue? = is_map(Map.get(build, :location)) and (Map.get(build, :location)["address"] || "") != ""

    transport =
      # PHASE-PLAN §2: a trip and a day_of are the two shapes where getting
      # there is part of the plan rather than an afterthought. Advisory, one
      # prop, and only on the event's own Rsvp (a per-session one answers
      # attendance, not travel).
      if Map.get(node, "for") == nil and Map.get(node, "transport") != true and venue? and
           Autogenesis.Archetype.for_build(build) in ["trip", "day_of"] do
        [
          tidy(entry, "transport", true, "Ask guests how they're getting there?",
            "A trip or a day with a run of show usually has a lift question in it – one more line on the Going step, and Mimi can match riders to spare seats.")
        ]
      else
        []
      end

    transport ++
    cond do
      needs in [false, "none", "false"] ->
        []

      not food? and needs in [nil, true, "both"] ->
        {value, why} =
          if venue?,
            do: {"access", "No food is mentioned anywhere – asking guests what they can't eat looks odd here. Access needs stay."},
            else: {false, "No food and no venue address – the RSVP asks guests about diet and access for nothing."}

        [tidy(entry, "needs", value, "Stop asking about #{if(venue?, do: "food", else: "food and access")} at RSVP?", why)]

      not food? and needs == "dietary" ->
        [tidy(entry, "needs", false, "Stop asking about food at RSVP?", "No food is mentioned anywhere on the event.")]

      true ->
        []
    end
  end

  defp tidy_for(%{"type" => "Map"} = node, entry, _food?, build) do
    address = get_in(Map.get(build, :location) || %{}, ["address"]) || ""
    bound = to_string(Map.get(node, "markers")) =~ "$context.event"

    # `asks: "address"` (owner, Sep 26 2026): hiding the map treats the
    # symptom. On a new event the real question is WHERE IT IS, so Make it
    # yours asks for the address first and offers the hide as the answer for
    # an event with none. The desk keeps the row as it reads here.
    # WALK 2026-10-09: an event the host has said is ONLINE has no address to
    # ask for – the Design fixes told a host who had just picked Online to add
    # one. There the hide is the whole answer.
    cond do
      not bound or address != "" ->
        []

      Autogenesis.Channel.virtual?(build) ->
        [tidy(entry, "hidden", true, "Hide the map?", "This event is online, so there's no place for a map to show.")]

      true ->
        [
          tidy(entry, "hidden", true, "Hide the map?", "There's no street address yet, so the map has nothing to show.")
          |> Map.update!(:proposal, &Map.put(&1, :asks, "address"))
        ]
    end
  end

  defp tidy_for(%{"type" => "NextUp"} = node, entry, _food?, build) do
    # The host's own answer first; the sentence only for an event that never
    # said how people come.
    online? =
      Autogenesis.Channel.virtual?(build) or
        (Autogenesis.Channel.of(build) in [nil, ""] and
           String.contains?(String.downcase(to_string(Map.get(build, :prompt))), ["online", "zoom", "video call", "remote"]))

    if online? and Map.get(node, "show_place") != false,
      do: [tidy(entry, "show_place", false, "Drop the place from the next-up block?", "This looks like an online series – a venue line only confuses.")],
      else: []
  end

  defp tidy_for(_, _, _, _), do: []

  defp tidy(entry, prop, value, title, why) do
    %{
      id: "shape:tidy:#{entry["nid"]}:#{prop}",
      family: "shape",
      severity: :info,
      about: :hosts,
      title: title,
      detail: why,
      proposal: %{kind: :tidy, nid: entry["nid"], prop: prop, value: value, audience: nil, topic: "shape", draft: nil, voice: :mimi},
      icon: "eye-off"
    }
  end

  # ── applying a tidy (deterministic, no model) ──────────────────────────────

  @doc """
  Apply a tidy — `hidden` through the same node op a host's edit-mode tap
  runs, a sub-feature prop through a whitelisted prop splice — then publish
  with the quick publish. Returns {:ok, summary} | {:error, reason}.
  `undo?` true applies the opposite.

  `stage: true` WAITS FOR SAVE instead (the save rule, owner Sep 24 2026:
  nothing on the page is live until saved, whichever door). The change goes
  into the host's draft – opened if there was none – on top of whatever it
  already holds, every edit-session screen shows it at once, and Save or
  Discard decides it with everything else. Nothing is published and nothing is
  logged: it is the host's own edit, not something Mimi did. Returns
  `{:ok, summary, was}`, `was` being the value an undo puts back.
  """
  def apply_tidy(build, t, opts \\ [])

  def apply_tidy(build, %{"nid" => nid, "prop" => prop} = t, opts) when is_binary(nid) and is_binary(prop) do
    if Keyword.get(opts, :stage, false),
      do: stage_tidy(build, t, opts),
      else: publish_tidy(build, t, opts)
  end

  defp publish_tidy(build, %{"nid" => nid, "prop" => prop} = t, opts) do
    undo? = Keyword.get(opts, :undo, false)
    ast = decode(build.raw_code)
    value = if undo?, do: t["was"], else: t["value"]

    with entry when is_map(entry) <- Enum.find(StructuralEdit.node_index(ast), &(&1["nid"] == nid)),
         node when is_map(node) <- get_in_path(ast, entry["path"]),
         {:ok, new_ast, was} <- splice(ast, entry, node, prop, value) do
      json = Jason.encode!(new_ast)
      Builds.Draft.put_ast(build.id, json, "manager")

      case Builds.publish_draft_quick(build, build.owner_id, false) do
        :ok ->
          summary = summary_for(node, prop, value, undo?)

          Autogenesis.AutomationLog.record("manager_shape", %{
            build_id: build.id,
            user_id: build.owner_id,
            detail: %{
              "summary" => summary,
              "auto" => Keyword.get(opts, :auto, false),
              "undo" => if(undo?, do: nil, else: %{"nid" => nid, "prop" => prop, "value" => value, "was" => was})
            }
          })

          if Keyword.get(opts, :auto, false) do
            HostNotify.hosts(build, "Mimi: #{summary}", %{"kind" => "manager_shaped", "open" => "desk", "nid" => nid, "prop" => prop, "was" => was})
          end

          {:ok, summary}

        other ->
          Builds.Draft.clear(build.id)
          {:error, other}
      end
    else
      nil -> {:error, :not_found}
      {:error, r} -> {:error, r}
      _ -> {:error, :failed}
    end
  rescue
    e ->
      Logger.warning("Shape.apply_tidy failed for build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  # Into the draft, on top of what it holds: the same splice, read off the
  # draft's tree when there is one (a look the host is trying, an idea that
  # landed) so none of it is lost, and pushed to the host's edit-session
  # screens exactly as an edit-mode tap is.
  defp stage_tidy(build, %{"nid" => nid, "prop" => prop} = t, opts) do
    undo? = Keyword.get(opts, :undo, false)
    value = if undo?, do: t["was"], else: t["value"]
    Builds.Draft.start(build.id)
    ast = decode(Builds.Draft.ast_json(Builds.Draft.get(build.id)) || build.raw_code)

    with entry when is_map(entry) <- Enum.find(StructuralEdit.node_index(ast), &(&1["nid"] == nid)),
         node when is_map(node) <- get_in_path(ast, entry["path"]),
         {:ok, new_ast, was} <- splice(ast, entry, node, prop, value) do
      Builds.Draft.put_ast(build.id, Jason.encode!(new_ast), "manager")

      AutogenesisWeb.BuildChannel.Components.broadcast_build(
        build.id,
        {:draft_changed, %{build: build, ast: new_ast, has_changes: true, can_undo: true, can_redo: false}}
      )

      {:ok, summary_for(node, prop, value, undo?), was}
    else
      nil -> {:error, :not_found}
      {:error, r} -> {:error, r}
      _ -> {:error, :failed}
    end
  rescue
    e ->
      Logger.warning("Shape.stage_tidy failed for build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  # PHASE-PLAN §4 — ONE WRITER. Every prop change goes through the same
  # function a host's tap goes through, so it inherits the path grammar (which
  # can only ever reach UI children arrays), the type fingerprint, the nid
  # race guard and the closed value table.
  #
  # This used to be two clauses: `hidden` went through `apply_node_op`, and
  # the sub-feature props went through a bare `put_in_path` with none of those
  # four guards and no value check at all — so a tidy applied against a stale
  # index could write an arbitrary value onto whichever node had drifted into
  # that path. The props now live in `Draft`'s table, which is what makes this
  # single clause possible.
  defp splice(ast, entry, node, prop, value) when prop in @tidy_props do
    # `false` is a real value for a switch; only nil clears back to default.
    v = if is_nil(value), do: "", else: value
    props = %{prop => v, "nid" => entry["nid"]}

    case Builds.Draft.apply_node_op(ast, "set_style", entry["path"], entry["type"], props) do
      {:ok, new_ast} ->
        # The value that was actually written — the guard may have refused an
        # off-vocabulary one, and "was" is what an undo restores.
        if get_in_path(new_ast, entry["path"]) == node,
          do: {:error, :refused},
          else: {:ok, new_ast, Map.get(node, prop)}

      other ->
        other
    end
  end

  defp splice(_, _, _, _, _), do: {:error, :bad_prop}

  defp summary_for(node, "hidden", true, false), do: "Hid the #{label(node)}"
  defp summary_for(node, "hidden", _, _), do: "Showed the #{label(node)} again"
  defp summary_for(_node, "transport", true, false), do: "Started asking guests how they're getting there"
  defp summary_for(_node, "transport", _, _), do: "Stopped asking about lifts at RSVP"
  defp summary_for(_node, "needs", false, false), do: "Stopped asking about food and access at RSVP"
  defp summary_for(_node, "needs", "access", false), do: "Stopped asking about food at RSVP (access needs stay)"
  defp summary_for(_node, "needs", _, true), do: "The RSVP asks about needs again"
  defp summary_for(_node, "show_place", false, false), do: "Dropped the place from the next-up block"
  defp summary_for(node, prop, value, undo?), do: "#{if(undo?, do: "Undid ", else: "Set ")}#{prop} on the #{label(node)}#{if(undo?, do: "", else: " to #{inspect(value)}")}"

  defp label(node) do
    case node["title"] || node["label"] || node["type"] do
      t when is_binary(t) and t != "" -> String.slice(t, 0, 40)
      _ -> "block"
    end
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  @doc """
  WHAT THE HOST MIGHT WANT ON THIS EVENT, for the desk's Ideas (ONE-PASS; it
  was a chip rail over the page until Sep 17 2026).

  TWO KINDS OF CHIP, and the difference is the whole design:

    * GAPS — things the page is MISSING. `watch/3`'s `:add` proposals, minus
      the tidies. Each carries a `why`: the desk's own evidence sentence.
    * WANTS — things the page could HAVE. The curated capability catalog
      (`CapabilityCards.for_build/1`), which existed and which nothing called.
      No `why`, because there is no evidence: a want claims nothing about the
      page, it is an offer. The blurb is the whole pitch.

  GAPS ARE STILL WATCH'S ALONE. The invariant that mattered — no second
  opinion about what a page NEEDS — is intact: the archetype expectations, the
  card resolution and the reason sentence are all `watch/3`'s, because a
  parallel implementation is how "a bring list proposed to potluck" happened
  the first time. Wants make no such claim, so they cannot disagree with the
  desk about anything.

  CORRECTED Sep 16 2026 (owner). The rail shipped as gaps only, and a good
  shell is missing nothing — so a freshly composed gathering, decision and
  drive offered the host NOTHING, which made "accept a suggestion" almost
  unreachable on the day an event is made. The client had always said
  "Want any of these?"; only the server was answering a narrower question.

  WHAT IS WITHHELD, and why each:

    * a card whose component is already on the page (`already_there?/2`) —
      it has nothing to add, whatever raised it;
    * a card already offered as a GAP — the evidence sentence is the better
      version of the same chip, so the gap wins;
    * a card needing collections on a page that has none — `for_build/1`'s
      own `requires_collections` gate.

  CAPPED at #{@max_chips}. The catalog is 44 cards and the rail is a Wrap with
  no "more" affordance, so an uncapped list is a wall rather than a
  suggestion — and browsing the whole shelf is what the block palette is for.
  Deterministic: gaps first, then wants in a fixed category order, so the same
  event shows the same rail twice.

  NOT RANKED BY OCCASION. There is no archetype-to-card table and inventing one
  here would be a second proposer by the back door — the exact mistake the gap
  half is written to avoid. A relevance table is a product decision; the
  category order below is the honest placeholder.

  Two differences from the desk's use of the same list, both deliberate:

    * NO BOUNDARIES. "One shape change a day, never on the event's day" exists
      because a desk row can apply itself. A chip is the host choosing, and
      rationing a host's own choices is not a safety rule.
    * FACTS ARE OPTIONAL. `watch/3` reads a handful of brief facts (the going
      count, open questions, days-to-go) and tolerates their absence, so a
      caller with nothing but the build still gets the ARCHETYPE rules and the
      declared-fact rules — which are exactly the ones that matter on an event
      whose guests have not arrived yet. Pass `:facts` when you already have a
      brief; do not assemble one for this.

  Stays PURE, like every watcher: what is already pending, and what the host
  said no to, are the CALLER's to read — a database read is not this layer's —
  and are handed in as `:skip`, a list of card ids. Skipped BEFORE the cap, so a
  host who turns down one idea is shown the next one rather than five.

  THE DESK ASKS FOR `wants_only: true` (owner, Sep 17 2026). The rail left the
  top of the event for the desk, and on the desk every GAP is already a row —
  the same `watch/3` proposal with its evidence sentence and its own "Add it".
  So the desk's Ideas section is the wants alone. The gaps are still computed
  either way, because a want that duplicates a gap is withheld: the host sees
  the better version of that card as a row.
  """
  def additions_for(build, opts \\ []) do
    # THE NIGHT IS NOT FOR IDEAS, the desk's own half too (walk, Journey 35:
    # "Weather" and "Cap the spots" on race morning). On one of a dated
    # event's own days the desk offers nothing to add; they come back after.
    if Keyword.get(opts, :wants_only, false) and on_its_days?(build),
      do: [],
      else: additions(build, opts)
  end

  defp on_its_days?(build) do
    Map.get(build, :lifecycle) in ["dated", "multiple-day", "recurring"] and
      Map.get(build, :lifecycle_param) not in [nil, ""] and
      Autogenesis.PagePhase.for_build(build) == "during"
  rescue
    _ -> false
  end

  defp additions(build, opts) do
    facts = Keyword.get(opts, :facts) || %{}
    today = Keyword.get(opts, :today) || Date.utc_today()
    skip = opts |> Keyword.get(:skip, []) |> List.wrap() |> MapSet.new()
    ast = decode_raw(build)
    on_page = component_types(ast)

    gaps = gaps_for(facts, build, today, on_page)
    taken = gaps |> MapSet.new(& &1["card"]) |> MapSet.union(skip)
    wants = wants_for(ast, on_page, taken, build)
    offered = if Keyword.get(opts, :wants_only, false), do: wants, else: gaps ++ wants

    offered
    |> Enum.reject(&MapSet.member?(skip, &1["card"]))
    |> spread_phases(@max_chips)
  rescue
    e ->
      # A rail that cannot be computed is an empty rail. It must never be the
      # reason a page fails to open.
      Logger.warning("Shape.additions_for failed: #{Exception.message(e)}")
      []
  end

  # EVERY PHASE GETS A SAY IN THE CAP (AI-DOOR-PLAN). The ideas are shown
  # grouped Before · On the day · After, and a plain take(6) of a ranked list
  # could fill all six with "before" ideas – the After group, the one a host
  # least thinks to plan, would never appear. So the best idea of each phase
  # that has one is kept first, then the rest by rank; the result is back in
  # rank order, so nothing about the ranking itself changes.
  @doc false
  def spread_phases(ideas, cap) do
    ranked = Enum.with_index(ideas)

    firsts =
      ranked
      |> Enum.uniq_by(fn {idea, _i} -> idea["phase"] end)
      |> Enum.take(cap)

    kept = MapSet.new(firsts, &elem(&1, 1))
    rest = ranked |> Enum.reject(&MapSet.member?(kept, elem(&1, 1))) |> Enum.take(cap - length(firsts))

    (firsts ++ rest)
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  # THE GAP HALF — unchanged, and still watch/3's alone.
  defp gaps_for(facts, build, today, on_page) do
    facts
    |> watch(build, today)
    |> Enum.filter(&(get_in(&1, [:proposal, :kind]) == :add))
    |> Enum.flat_map(fn concern ->
      id = get_in(concern, [:proposal, :card])

      case card(id) do
        nil ->
          []

        c ->
          if already_there?(c, on_page) do
            []
          else
          [
            %{
              "card" => id,
              "title" => c.title,
              "blurb" => c.blurb,
              "icon" => c.icon,
              # The desk's sentence for WHY, which is the half a bare title
              # cannot carry ("A series without a 'next one' block").
              "why" => Map.get(concern, :detail),
              # AI-DOOR-PLAN: the group it is shown under (nil = any time).
              "phase" => CapabilityCards.phase(id)
            }
          ]
          end
      end
    end)
  end

  # THE WANT HALF — the curated catalog, minus what the page has or was
  # already offered. No `why`: a want is an offer, not a claim about the page.
  # NO WANTS ON A PAGE NOBODY CAN READ. `decode/1` gives `%{}` for unusable
  # raw_code, and every suppression below depends on seeing the tree: with no
  # tree, `already_there?` is blind and `has_claim_list?` answers "no" for a
  # page that may well have one. Offering six things to add to a page we
  # cannot read is guessing, and the gap half already declines to guess here
  # (`watch/3` returns [] on the same input). Pinned by "an unusable page
  # returns an empty rail", which caught this.
  defp wants_for(ast, _on_page, _taken, _build) when map_size(ast) == 0, do: []

  # ORDER IS THE CATALOG'S, not this module's. `for_build/1` ranks by occasion
  # and category; what happens here is only what the PAGE rules out. Keeping
  # the two apart is the same rule the gap half follows — one place decides
  # which card, and it is not this one.
  defp wants_for(ast, on_page, taken, build) do
    # FULLY QUALIFIED, like every other Archetype call in this file: there is
    # no `Archetype` alias here, and an undefined module is a WARNING in
    # Elixir, never an error — so a bare `Archetype.` would have shipped and
    # raised the first time the rail was drawn.
    ideas = read_ideas(build)

    [
      has_collections: collections?(ast),
      occasion: Autogenesis.Archetype.for_build(build)
    ]
    |> CapabilityCards.for_build()
    |> for_this_event(ideas)
    |> Enum.reject(&MapSet.member?(taken, &1["id"]))
    |> Enum.reject(fn c -> already_there?(card(c["id"]), on_page) end)
    |> Enum.filter(&want_ok?(&1["id"], ast, build))
    |> Enum.filter(&(ideas != nil or fallback_ok?(&1["id"], build)))
    |> Enum.map(
      &%{
        "card" => &1["id"],
        "title" => &1["title"],
        "blurb" => &1["blurb"],
        "icon" => &1["icon"],
        "why" => nil,
        "phase" => &1["phase"],
        # The theme a "theme" idea was written for, for its group's title.
        "theme" => &1["theme"]
      }
    )
  end

  # IDEAS THAT FIT THE EVENT (owner, Sep 23 2026, after the create walk: "the
  # ideas dont fit the event" – a waitlist for twelve friends at a potluck, a
  # scoreboard for an office Secret Santa). The table above ranks by SHAPE; it
  # cannot read the occasion. `Autogenesis.IdeasPass` can, and a new event
  # stores its answer (`builds.ideas`): the catalog cards that fit it, best
  # first, and – when the event has a theme – media ideas written for it.
  #
  # With that answer the wants ARE that answer, in its order: the themed
  # media first (a catalog card wearing the idea's own title and blurb; its
  # request is `AdditionRunner.start/4`'s to look up), then the picked cards.
  # Nothing else from the catalog – a short list that fits beats six that do
  # not. The page's own rules below still apply to all of it: the pass says
  # what suits the occasion, never what this page can take.
  #
  # Without one (every older event, or a pass that failed) the catalog ranking
  # stands, minus the misfits the walk found (`fallback_ok?/2`).
  defp read_ideas(build) do
    case Map.get(build, :ideas) do
      %{"cards" => cards} = ideas when is_list(cards) -> ideas
      _ -> nil
    end
  end

  defp for_this_event(catalog, nil), do: catalog

  defp for_this_event(catalog, ideas) do
    by_id = Map.new(catalog, &{&1["id"], &1})

    themed =
      ideas
      |> Map.get("media", [])
      |> List.wrap()
      |> Enum.flat_map(fn
        %{"card" => id, "title" => t, "blurb" => b} ->
          case Map.get(by_id, id) do
            nil -> []
            # Its own group, first (the walk, Sep 23 2026): the owner asked
            # for media on a themed event, and grouped by when-it-happens a
            # playlist fell to the bottom as "any time".
            c -> [Map.merge(c, %{"title" => t, "blurb" => b, "phase" => "theme", "theme" => ideas["theme"]})]
          end

        _ ->
          []
      end)

    picked = ideas["cards"] |> Enum.flat_map(&List.wrap(Map.get(by_id, &1)))

    Enum.uniq_by(themed ++ picked, & &1["id"])
  end

  # THE FALLBACK'S MISFITS – only where no pass read the event. A game card
  # on an event with no game in it was the walk's own example.
  @game_words ~w(game games tournament match league trivia quiz score scores bracket contest competition championship poker cup race tourney)
  defp fallback_ok?(id, build) when id in ["scoreboard", "quiz"] do
    words =
      [Map.get(build, :title), Map.get(build, :prompt)]
      |> Enum.filter(&is_binary/1)
      |> Enum.join(" ")
      |> String.downcase()
      |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)

    Enum.any?(words, &(&1 in @game_words))
  end

  defp fallback_ok?(_id, _build), do: true

  # FIVE CARDS ARE WRONG RATHER THAN MERELY UNWANTED, and a want that is wrong
  # is the whole failure this rail keeps producing. Each of these already has a
  # gate in `watch/3`'s add rules; the point here is that when the gate does
  # NOT fire, the card must not come back as a want through the side door.
  #
  # ONLY THESE FIVE, deliberately. Most gated cards are gated on EVIDENCE — a
  # Q&A box when questions pile up, a photo wall once the day has passed — and
  # those are perfectly good things to offer a host who has none of that
  # evidence yet. They are the wants worth having. These four are different:
  # each is incoherent on a page that fails its condition.
  #
  # Anything beyond this is a relevance table, which is a product decision and
  # a second proposer if it is invented here.
  defp want_ok?("date_poll", _ast, build),
    # Nothing to vote on when the day is already set.
    do: Map.get(build, :lifecycle) == "tbd"

  defp want_ok?("slot_poll", _ast, build),
    # Same, for the repeating-slot half of a decision.
    do: Map.get(build, :lifecycle) == "tbd"

  defp want_ok?("next_up", _ast, build),
    # "The next one" needs a cadence to project one from.
    do: Map.get(build, :lifecycle) == "recurring"

  defp want_ok?("bring_list", ast, _build),
    # The one the plan names by name: a bring list proposed to a potluck.
    # `already_there?` cannot see it — a claim list is Lists and Selects, not a
    # component called BringList — so the pointer is what answers.
    do: not has_claim_list?(ast)

  defp want_ok?("weather", _ast, build),
    # Live weather on an indoor dinner is furniture. Outdoors or mixed – the
    # same test Mimi's own weather warnings use – or a trip, where the forecast
    # at the destination matters wherever the nights are spent. Never virtual.
    do:
      Autogenesis.Conditions.outdoors?(build) or
        (Autogenesis.Archetype.for_build(build) == "trip" and not Autogenesis.Channel.virtual?(build))

  defp want_ok?("waitlist_cap", _ast, build),
    # A waitlist is what happens past a limit. With no limit and no public
    # audience to fill one, it is a feature for a problem the event does not
    # have – twelve friends at a potluck (the walk, Sep 22 2026). And with a
    # limit set it is already there: past the cap the platform's own waitlist
    # takes the next person (walk, Journey 35: offered to a race capped at 150
    # whose waitlist had a runner on it).
    do: not is_integer(Map.get(build, :capacity)) and Map.get(build, :share_with) == "everyone"

  defp want_ok?(_id, _ast, _build), do: true

  defp collections?(ast) do
    case Map.get(ast, "schemas") do
      m when is_map(m) -> map_size(m) > 0
      _ -> false
    end
  end

  @doc "The capability card for an id, or nil."
  def card(id), do: Enum.find(CapabilityCards.all(), &(&1.id == id))

  # The desk's question for each card Shape can add. "Add <title>?" read as
  # "Add split the cost and settle up?" (WALK-LOG journey 4): half the titles
  # are verbs. A card missing here falls back to that shape, and the test
  # holds every card the add rules name to having its own line.
  @offers %{
    "bring_list" => "Add a bring list?",
    "settle_up" => "Split the cost?",
    "date_poll" => "Let guests vote on the date?",
    "slot_poll" => "Let everyone mark when they're free?",
    "next_up" => "Show the next one on the event?",
    "questions_box" => "Add a place for questions?",
    "photo_wall" => "Add a photo wall?",
    "day_of" => "Add a day-of schedule?",
    "goal_bar" => "Show progress toward the goal?"
  }

  @doc false
  def offers, do: @offers

  defp offer_title(card), do: Map.get(@offers, card.id) || "Add #{String.downcase(card.title)}?"

  # A CARD IS NEVER OFFERED FOR A COMPONENT THE PAGE ALREADY HAS.
  #
  # FOUND Sep 16 2026 by simulating the flow on a freshly composed event. Two
  # DIFFERENT expectations map to one card in `card_for/1` — `"NextUp"` and
  # `"epochs"` both resolve to `next_up` — and the series shell ships WITH a
  # NextUp block and deliberately WITHOUT epochs. So the one chip a fresh
  # series offered was `next_up`, whose prompt is "Lead the first screen with a
  # NextUp block…". Accepting it landed a SECOND NextUp, introduced no
  # validator error (a duplicate block is not malformed), and left the epochs
  # the chip was raised for still undeclared. The host read a reason about
  # rounds, tapped a title about dates, and got a duplicate.
  #
  # This is the mechanical half of the fix and it closes the whole CLASS: every
  # card declares the capability it installs, so a card that installs a
  # component already on the page has nothing to add whatever raised it. The
  # SEMANTIC half — that a missing `epochs` has no card of its own to propose,
  # so the concern is now silent rather than wrong — is a product decision and
  # is recorded in ONE-PASS-PLAN, beside the same-shaped `card_for("Rsvp") ==
  # nil` hole.
  #
  # Only `{:component, _}` cards can be tested this way. A card that installs
  # an action, a pointer or a whole recipe is left alone: "is that already
  # here" is not answerable from the component list, and a silent drop would be
  # worse than a repeat.
  defp already_there?(%{capability: {:component, type}}, on_page) when is_binary(type),
    do: type in on_page

  defp already_there?(_card, _on_page), do: false

  defp decode_raw(build), do: decode(Map.get(build, :raw_code))

  defp is_cost(%Decimal{} = d), do: Decimal.compare(d, 0) == :gt
  defp is_cost(n) when is_number(n), do: n > 0
  defp is_cost(_), do: false

  # SKELETON §1: the declared pointer answers this outright. The substring
  # fallback stays for pages built before the pointer existed — and it was
  # always wrong on potluck, which claims with a plain collection_insert and
  # has no action named "claim…", so the card was proposed to the very
  # template that IS a bring list.
  defp has_claim_list?(ast) do
    if Autogenesis.Claims.declared?(ast) do
      true
    else
      s = Jason.encode!(Map.get(ast, "actions", %{}))
      String.contains?(s, "unique_by") or String.contains?(s, "\"claim")
    end
  end

  defp component_types(ast) do
    ast |> Autogenesis.AstRoots.roots() |> collect_types() |> Enum.uniq()
  end

  defp collect_types(%{"type" => t} = m) when is_binary(t), do: [t | Enum.flat_map(Map.values(m), &collect_types/1)]
  defp collect_types(%{} = m), do: Enum.flat_map(Map.values(m), &collect_types/1)
  defp collect_types(l) when is_list(l), do: Enum.flat_map(l, &collect_types/1)
  defp collect_types(_), do: []

  defp page_text(ast) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> strings()
    |> Enum.reject(&String.starts_with?(&1, "$"))
    |> Enum.join(" ")
    |> String.slice(0, 20_000)
  end

  # STRUCTURAL KEYS ARE NOT COPY. `strings/1` used to collect every string in
  # the tree, which includes each node's own `"type"` — so a page holding a
  # ProgressBar read as containing "bar", and one holding a WeatherCard as
  # containing "eat". Both are @food_words substrings (the test is
  # String.contains?, not a word match), so a gathering with a progress bar,
  # an RSVP and no bring list was told "food is in the air and there's
  # nothing to claim yet" — about a page with no food on it. 14 templates in
  # the corpus have their food verdict decided by a component name today.
  #
  # A component's type is vocabulary, never something a person wrote.
  @structural_keys ~w(type nid)

  defp strings(%{} = m) do
    Enum.flat_map(m, fn
      {k, _v} when k in @structural_keys -> []
      {_k, v} -> strings(v)
    end)
  end
  defp strings(l) when is_list(l), do: Enum.flat_map(l, &strings/1)
  defp strings(s) when is_binary(s), do: [s]
  defp strings(_), do: []

  defp get_in_path(ast, path), do: get_in(ast, Enum.map(path, &access/1))
  defp access(i) when is_integer(i), do: Access.at(i)
  defp access(k), do: Access.key(k)

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}
end
