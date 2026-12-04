defmodule Autogenesis.RequiredPropsValidator do
  @required_props %{
    # data_source moved to ComponentReference @either_or: a "collection" List
    # gets its rows from the renderer's $state.<collection> fallback, which is
    # the canonical CRUD spelling. "template" stays required — the managed-list
    # macro synthesizes one only for manage:true, so a bare collection List with
    # no template still renders nothing.
    "List" => ["template"],
    # Same half-fix, one component over: the comment above says data_source moved
    # to @either_or, and List was updated while Table was not — so the catalog's
    # own "put collection + manage:true on a List (or Table)" spelling was listed
    # to the builder as missing a REQUIRED prop. Harmless at build time
    # (ManagedListRepair synthesizes the data_source at ast_repair, which runs
    # before the suite) and wrong in the prompt, which is where it costs.
    "Table" => ["columns"],
    # SEAT-PLAN §2: without all three the chart cannot draw a single table —
    # the rows, the seats, and the field that ties a seat to its table.
    "SeatingChart" => ["data_source", "fills_source", "key_field"],
    # action_id is optional if it's just a dummy button, but label is required
    "Button" => ["label"],
    "TextInput" => ["bind"],
    "SearchInput" => ["bind"],
    "PlaceInput" => ["bind"],
    "NumberInput" => ["bind"],
    "TextArea" => ["bind"],
    "Checkbox" => ["bind"],
    "Toggle" => ["bind"],
    # Select/RadioGroup/SegmentedControl/MultiSelect require "bind" plus options
    # from EITHER "options" or "options_source" — enforced separately below.
    "Select" => ["bind"],
    "RadioGroup" => ["bind"],
    "MultiSelect" => ["bind"],
    "DatePicker" => ["bind"],
    # Rating intentionally omitted: it takes EITHER "bind" (input) or "value"
    # (read-only display, e.g. $item.rating in a list), so neither is required.
    "SegmentedControl" => ["bind"],
    "Countdown" => ["to"],
    "Gauge" => ["value"],
    "Map" => ["markers"],
    "Kanban" => ["data_source", "columns", "group_key", "template"],
    # Counter READS `value` and FIRES `action_id` — it never writes state
    # itself, so without an action it is a Stat with two dead buttons, which is
    # exactly the "works-but-wrong" shape it exists to replace.
    "Counter" => ["value", "action_id"],
    # Matrix needs the row population; `cols_source` defaults to it (the square
    # everyone-vs-everyone case) and `values_source` is legitimately absent on a
    # brand-new board, where every cell correctly reads 0.
    "Matrix" => ["rows_source"],
    "Calendar" => ["data_source"],
    # DatePoll (events pivot): both halves are load-bearing — "collection" is
    # where the platform vote path writes, "options" is the candidate list
    # (inline ISO dates or a binding); without either the node renders an
    # empty shell that looks like a broken poll.
    "DatePoll" => ["collection", "options"],
    # PlaceVote (Sep 25 2026): "collection" is where the platform writes the
    # places and the votes; the options are the rows themselves.
    "PlaceVote" => ["collection"],
    "EditInline" => ["value"],
    "StatRow" => ["items"],
    "StatCluster" => ["stats"],
    "ListRow" => ["title"],
    "Match" => ["value", "cases"],
    "NavBar" => ["items"],
    "TabView" => ["tabs"],
    # bind moved to ComponentReference @either_or (bind|import_to): an
    # import-only FileInput has nothing to bind — the CSV goes to the server and
    # the collection refreshes for everyone — and the doctrine's own RUNTIME
    # DATA IMPORT recipe omits it. Requiring it failed a build for following the
    # recipe, the List/CollectionForm story again.
    # BarcodeScanner needs neither (it can just fire action_id or write a bind).
    "SignaturePad" => ["bind"],
    # VoiceRecorder MUST fire an action with the recorded clip, else it's dead.
    "VoiceRecorder" => ["action_id"],
    "ImageViewer" => ["src"],
    "PdfViewer" => ["src"],
    "Quiz" => ["data_source"],
    # WordGuess without a target word has nothing to play — the ONLY game
    # mechanic with a hard-required prop. The other eight (SlideMergeGrid /
    # MemoryGrid / DiceRoller / CardDeck / TicTacToe / ConnectFour /
    # Minesweeper / SlidingPuzzle) are deliberately absent here: their
    # registry entries declare NO required props (everything defaults,
    # a bare node is a playable game), and requiring anything would repeat
    # the ReactionBar contradiction documented below.
    "WordGuess" => ["word"],
    "Scoreboard" => ["data_source"],
    # ReactionBar's registry entry declares NO required props — "reactions" is
    # one of several ways to feed it (set / data_source / post_id are others).
    # Requiring it here contradicted the prop table the model is given, so a
    # correctly-built ReactionBar was rejected and cost a fix_code round-trip.
    # The two tables are now kept in step by CapabilityParityTest.
    "ChatThread" => ["data_source"],
    # Chart / Leaderboard / Funnel / Sparkline take EITHER a pre-aggregated
    # "data_source" (a derived_key) or an inline "source" they aggregate
    # themselves — enforced as an either-or below, so requiring data_source
    # here would reject the preferred spelling.
    "Poll" => ["data_source"],
    "TickerStrip" => ["data_source"],
    "WeatherCard" => ["data_source"],
    "LocalTime" => ["data_source"],
    "Form" => ["fields"],
    # submit_action moved to ComponentReference @either_or: with a "collection"
    # the macro wires submit, and the catalog's own example omits it.
    "CollectionForm" => ["fields"],
    # FormCard needs its fields; its submit action (submit | submit_action |
    # action_id) is enforced separately below.
    "FormCard" => ["fields"],
    # ContactCapture is the fifth form composite and has the same fields
    # contract as the other four — but only its FIELD SPECS were ever checked
    # (via @form_composites below); the fields array itself was not, so a
    # ContactCapture with no fields rendered an empty card. ComponentReference
    # has always declared "fields" required, which is what CapabilityParityTest
    # flagged. Enforced here rather than pinned, since it matches Form exactly.
    "ContactCapture" => ["fields"],
    # CheckRow is dead without a bound bool AND the action that flips it.
    "CheckRow" => ["checked", "action_id"],
    # AsyncContent needs a target to gate on (source | data_source) — enforced
    # separately below. PageHeader defaults every prop, so a bare node renders.
    "AsyncContent" => [],
    "PageHeader" => [],
    "Checklist" => ["data_source"],
    # SlotPicker needs data_source OR a generate spec — enforced below.
    # AudioPlayer accepts either src or url — enforced separately below.
    # VideoEmbed intentionally omitted: it takes EITHER "url" (the video) OR a
    # "placeholder"/"poster" (a fill-in-later slot), so neither is required.
    # MediaCard likewise omitted: EITHER "bind" (an owner-fillable slot) OR
    # "source":"now_playing" (the owner's live Spotify) — enforced by @either_or.
    "TagInput" => ["bind"],
    "RangeSlider" => ["bind"],
    "MapPicker" => ["bind"],
    # SpinWheel needs options OR options_source — enforced separately below.
    "TreeView" => ["data_source"],
    "Heatmap" => ["data_source"],
    "Pagination" => ["bind"],
    # Banner accepts either content or title — enforced separately below.
    "DateRangePicker" => ["bind"],
    # CodeBlock accepts either content or code — enforced separately below.
    "CodeBlock" => [],
    # Guestbook: require the collection so the backing store is explicit (the
    # AST must also declare the state key + on_mount collection_query).
    "Guestbook" => ["collection"],
    # PhotoGallery takes EITHER "bind" (owner-fillable) or "data_source"
    # (read-only) — enforced separately below.
    # ProfileHeader intentionally omitted: every prop defaults (name/avatar
    # from $context.owner_*), so a bare node is valid.
    "PhotoGallery" => [],
    # Currently renders NOTHING without a bind (the wall's rows live in the
    # bound owner-writable $state array), so a bind-less node is always a
    # generation mistake. AstRepair.Navigation.normalize_durable_binds defaults a missing
    # bind to "currently" before validation, so this only fires if that
    # repair is bypassed.
    "Currently" => ["bind"],
    # Collage without a bind has nowhere to store its items — same class of
    # requirement as Currently.
    "Collage" => ["bind"],
    # Enterprise-shell components. HeroCard / CounterRing / IntervalTimer / Fab
    # each default every prop, so a bare node still renders (no required keys).
    "DayStrip" => ["days"],
    "ActivityRings" => ["rings"],
    "StickyBar" => ["children"],
    # Collaborative / hub components. Tile needs a title; AvatarGroup needs its
    # people; Agenda needs its events. PeriodSelector defaults everything.
    "AvatarGroup" => ["avatars"],
    "Tile" => ["title"],
    "Agenda" => ["data_source"],
    # Enterprise chrome. Menu needs its items; FilterBar its facets; Attachment
    # List its files. Toolbar/SplitView default everything (a bare node renders).
    "Menu" => ["items"],
    "FilterBar" => ["filters"],
    "AttachmentList" => ["data_source"],
    # AvailabilityGrid without its marks, its columns, or its toggle pair is a
    # dead poll — all four are load-bearing. (Bracket is either-or on
    # entrants|entrants_source, enforced via ComponentReference.either_or;
    # advance_action stays optional for a display-only bracket.)
    "AvailabilityGrid" => ["data_source", "days", "mark_action", "unmark_action"]
  }

  def validate(ast) do
    errors =
      Autogenesis.AstRoots.roots(ast)
      |> Enum.reduce([], fn root, acc -> walk(root, acc) end)

    if errors == [], do: :ok, else: {:error, Enum.reverse(errors)}
  end

  @doc "The gatekeeper's required-prop map."
  def required_props, do: @required_props

  # These need a choices list from EITHER "options" or "options_source".
  @needs_options ~w(Select RadioGroup SegmentedControl MultiSelect)

  # Form composites whose "fields" arrays synthesize real inputs at render
  # time — their field specs are validated like components (see
  # validate_form_fields below). Attributes live above walk/2 because Elixir
  # resolves them textually at compile time.
  @form_composites ~w(Form FormCard CollectionForm CustomFields ContactCapture)
  @select_field_types ~w(select multiselect multi_select reference radio)

  # Free-text inputs that must never sit inside a row template: one bind is
  # shared by every rendered row, so typing in one row echoes into all of
  # them. The sanctioned pattern is a row Button -> set_local_fields prefill
  # -> then_navigate to a present:"sheet" screen holding the inputs.
  @texty_inputs ~w(TextInput TextArea NumberInput SearchInput)

  defp walk(node, errors) when is_map(node) do
    type = node["type"]
    required = Map.get(@required_props, type, [])

    # Check if this node is missing any required keys
    errors =
      Enum.reduce(required, errors, fn req_key, acc ->
        if Map.has_key?(node, req_key) do
          acc
        else
          ["Component '#{type}' is missing the required property: '#{req_key}'." | acc]
        end
      end)

    # EITHER-OR requirements, from Autogenesis.ComponentReference.either_or/0.
    #
    # These were nine hand-written `if` blocks living only here, which made them
    # invisible to the model (the prompt renders ComponentReference's required
    # props, and these were not in it) and invisible to CapabilityParityTest
    # (which diffs the @required_props map). Banner was the one the catalog's
    # prose didn't happen to backstop, and the catalog also shipped a Banner
    # example with neither `content` nor `title` — a rule the model was never
    # given and was actively taught to break, with no repair to catch it.
    #
    # One table now. Adding a component there tells the model AND enforces it.
    errors = check_either_or(node, type, errors)

    # FORM COMPOSITE FIELDS (Form/FormCard/CollectionForm/CustomFields/
    # ContactCapture): the fields array synthesizes REAL inputs at render
    # time, so it must honor the same contracts as standalone components —
    # but no validator ever looked inside it. Two silent dead-ends shipped:
    # a select-type field with no choices (empty dropdown), and a draft
    # bound to $state.* (typing round-trips the server per keystroke, is
    # refused for external viewers — the field reads as DEAD — and leaks
    # half-typed drafts to every viewer). AstRepair fixes the unambiguous
    # $state cases first; anything reaching here needs the model's intent.
    errors =
      if type in @form_composites do
        validate_form_fields(node, type, errors)
      else
        errors
      end

    # FREE-TEXT INPUT INSIDE A ROW TEMPLATE: every row shares the single
    # bind, so typing in one row's field echoes into all of them — a
    # silently-broken entry UX no static prop check catches.
    errors =
      if is_map(node["template"]) do
        node["template"]
        |> collect_texty_inputs([])
        |> Enum.reduce(errors, fn bind, acc ->
          [
            "'#{type}' row template contains a free-text input (bind '#{bind}'). " <>
              "One bind is shared by EVERY row — typing in one row echoes into all " <>
              "of them. Move the entry out of the row: give the row a Button whose " <>
              "action is a set_local_fields (prefill the row's id/name into $local, " <>
              "blank the draft) with then_navigate to a present:\"sheet\" screen " <>
              "holding the inputs; the sheet's submit reads the $local keys and " <>
              "ends with a navigate back to the parent screen."
            | acc
          ]
        end)
      else
        errors
      end

    # Recurse via the SHARED slot-aware walker (children + template + the
    # component-specific node slots: TabView tabs, SplitView panes, Match
    # branches) — a hand-rolled children/template walk left nodes in those
    # slots with unvalidated required props.
    node
    |> Autogenesis.AstWalker.child_nodes()
    |> Enum.reduce(errors, fn child, acc -> walk(child, acc) end)
  end

  defp walk(_, errors), do: errors

  # Texty inputs anywhere in a row-template subtree (nested slots included).
  defp collect_texty_inputs(node, acc) when is_map(node) do
    acc =
      if node["type"] in @texty_inputs do
        [to_string(node["bind"] || node["type"]) | acc]
      else
        acc
      end

    node
    |> Autogenesis.AstWalker.child_nodes()
    |> Enum.reduce(acc, fn child, a -> collect_texty_inputs(child, a) end)
  end

  defp collect_texty_inputs(_, acc), do: acc

  defp validate_form_fields(node, type, errors) do
    node["fields"]
    |> List.wrap()
    |> Enum.reduce(errors, fn
      field, acc when is_map(field) ->
        ftype = field["type"] |> to_string() |> String.downcase()
        label = field["label"] || field["key"] || field["bind"] || "?"

        acc =
          if ftype in @select_field_types and not has_choices?(field) do
            [
              "#{type} field '#{label}' is a #{ftype} with no choices: give it a " <>
                "NON-EMPTY 'options' list (plain strings or {value,label} maps) or an " <>
                "'options_source'. An option-less dropdown is a dead end the user " <>
                "cannot complete, which blocks the whole form's submit."
              | acc
            ]
          else
            acc
          end

        case field["bind"] do
          "$state." <> key ->
            [
              "#{type} field '#{label}' binds its draft to '$state.#{key}'. Form " <>
                "drafts must bind $local.* (or a bare key): $state input writes " <>
                "round-trip the server on every keystroke, are refused for public " <>
                "visitors (the field cannot be typed in), and expose half-typed " <>
                "drafts to every viewer. Rebind to '$local.#{key}' and have the " <>
                "submit action read the value from $action_payload.#{key} (or $local.#{key})."
              | acc
            ]

          _ ->
            acc
        end

      _field, acc ->
        acc
    end)
  end

  # A non-empty static choices list (canonical "options" or the model-emitted
  # "choices"/"items" aliases AstRepair folds) or any options_source.
  defp has_choices?(map) do
    static =
      Enum.any?(["options", "choices", "items"], fn k ->
        case map[k] do
          l when is_list(l) and l != [] -> true
          _ -> false
        end
      end)

    static or (Map.has_key?(map, "options_source") and map["options_source"] not in [nil, ""])
  end
  # `@needs_options` components are the one variant: presence is not enough, the
  # options list must be NON-EMPTY (a present-but-empty picker is as dead as a
  # missing one), so they satisfy the rule through has_choices?/1 instead.
  defp check_either_or(node, type, errors) do
    case Autogenesis.ComponentReference.either_or(type) do
      nil ->
        errors

      {props, msg} ->
        satisfied? =
          if type in @needs_options,
            do: has_choices?(node),
            else: Enum.any?(props, &Map.has_key?(node, &1))

        if satisfied?, do: errors, else: [either_or_message(type, props, msg) | errors]
    end
  end

  defp either_or_message(type, _props, :non_empty) do
    "Component '#{type}' needs a NON-EMPTY 'options' list or an 'options_source'. " <>
      "An option-less picker renders as a dead dropdown the user cannot complete."
  end

  defp either_or_message(_type, _props, msg) when is_binary(msg), do: msg

  defp either_or_message(type, props, _nil) do
    "Component '#{type}' needs either #{Enum.map_join(props, " or ", &"'#{&1}'")}."
  end

end
