defmodule Autogenesis.Memories do
  @moduledoc """
  THE MEMORIES POINTER — what an event left behind, declared once so the
  platform can read it.

  THE PROBLEM. The photos guests add live in a collection whose NAME and
  SCHEMA the model chose, and the corpus does not even agree with itself
  (`photo-wall` calls it `photos`, three gatherings call it `memories`). So
  the only cross-cutting thing the platform could ever ask was "are there any
  rows on this page", via `EventBrief.count_component_rows/3` — enough for one
  nudge and nothing else. The archive tile cannot show what happened, a
  notification cannot say what somebody added, and nothing can count or rank.

  Same shape as `agenda` and `claims`, for the same reason and by the same
  four-way test: the page keeps drawing its own gallery however it likes, and
  the platform reads THROUGH the declaration rather than owning the rows.

      "memories": {"source": "photos", "media": "image_url",
                   "caption": "caption", "at": "created_at", "kind": "type"}

    * `source`   a bare state key, derived key or collection name — never a
                 `$state.` binding (the derived-key rule);
    * `media`    the row field holding the URL. Defaults to `image_url`,
                 which is what all four photo surfaces in the corpus already
                 call it;
    * `caption`  optional;
    * `at`       optional, the row field holding when it was added;
    * `kind`     optional, the row field naming what each row IS —
                 `image` | `video` | `file`. A ROW FIELD, not a constant, so
                 one source holds mixed media: a study session that leaves
                 slides AND photographs needs no second declaration. An
                 unrecognised or absent value is read off the URL's extension
                 rather than assumed, so a page that says "clip" over an .mp4
                 still gets a video.

  `created_by` needs no declaration: the platform stamps it server-side on
  every collection insert and on `array_add "attribute": true`, which is what
  the archive's contributor read already relies on.

  ## THE PLATFORM'S OWN HOME (FACTS-HANDOFF §1)

  A DECLARATION IS NOT A GUARANTEE, and for eight months this pointer was one:
  4 of 84 exemplars declared it, 48 of the 52 occasions that obviously leave
  something behind had nowhere for a photograph to land, and the platform asked
  for them anyway — `msg_wrap` the day after and the archive nudge a week
  later, both keyed on `Archetype.afterwards/1`, both pointing at a page with
  no gallery on it. Every read surface was built (the album, the wall, the tile,
  the memory view, approvals, likes, the "photos arrived" push) and the WRITE
  was left to whatever the model happened to build.

  So when the archetype expects a leave-behind and the page declares no
  pointer, the platform keeps one itself in the reserved collection
  `__memories__` and `spec_for/2` hands back a spec over it. This is the
  RSVP overflow's argument exactly (`Rsvps.platform_waitlist/0`): capacity is
  the platform's declaration, so the overflow it creates must be the platform's
  too. Here the platform does the ASKING, so the receiving is its job.

  NOTHING GENERATED ENTERS THE TREE — no node, no schema, no action, no state
  key, and the reserved name is refused to a page that tries to declare it
  (`MemoriesValidator`). A page that DOES declare a pointer keeps its own
  gallery and the platform stands down, which is the whole opt-out for the
  builder; `builds.photo_drop` is the host's.

  ## MEDIA IS DURABLE, NEVER EPOCHAL — the decision, so it is not re-litigated

  A recurring event's rounds archive and RESET their declared keys
  (`Autogenesis.Epochs`). Photos must never be in that set: clearing them at
  rollover destroys exactly what an archive is for. So a memories source is
  durable, and per-round views come from slicing on `at` against the round
  boundaries at READ time. That also keeps row ids stable, which is what any
  later per-photo interaction (a like) has to key on.

  Everything here is pure except `items/1`'s two reads — the synced state blob
  and, when that key is empty, the collection — which is `Agenda.items/1`'s
  arrangement exactly.
  """

  alias Autogenesis.{Archetype, Collections, MemoryApprovals, Sandbox, StateProjection}

  # The reserved collection the platform keeps an event's media in when the
  # page declares no home of its own. Named like `Rsvps.platform_waitlist/0`,
  # which is the same idea one component along.
  @platform_source "__memories__"

  @doc "The reserved collection the platform keeps an event's own media in."
  def platform_source, do: @platform_source

  @doc """
  Does the PLATFORM provide this event's leave-behind home?

  Two questions, and both are already the platform's own facts: does an
  occasion of this shape leave anything behind (`Archetype.afterwards/1` —
  since AFTER-PLAN §4 every shape does: a gathering, a trip and a day_of leave
  pictures, and a series, a drive and a decision leave files as well), and has
  the host turned it off. It says nothing about whether the PAGE has a home —
  `spec_for/2` asks that first, because a declared gallery always wins.
  """
  def platform_home?(build), do: offers_home?(build) and Map.get(build, :photo_drop) != false

  @doc """
  Would the platform offer this occasion a home AT ALL — the archetype's
  answer, with the host's switch left out of it.

  The switch's own UI needs this: `platform_home?/1` is false for a host who
  turned the drop OFF, so a control drawn on that would disappear the moment it
  was used and there would be no way back. Same shape as `Rsvps.open?/2` versus
  the closed switch that sets it.
  """
  def offers_home?(build), do: Archetype.afterwards(Archetype.for_build(build)) in [:photos, :files]

  @doc """
  Does this occasion's platform drop take DOCUMENTS as well as photos and
  videos? AFTER-PLAN §4 — the `:files` answer in `Archetype.afterwards/1`: a
  series, a drive and a decision leave notes, receipts and write-ups behind
  far more often than pictures.

  A document here means what the upload system can verify, which today is a
  PDF. Both doors ask this — the upload link and the add — so a client that
  skipped the first cannot slip a document past the second.
  """
  def takes_files?(build), do: Archetype.afterwards(Archetype.for_build(build)) == :files

  @doc """
  DOES THIS EVENT HAVE ANYWHERE FOR ITS MEDIA TO LAND — the page's own gallery,
  or the platform's home?

  What the two photo nudges ask before asking. For eight months they did not:
  `msg_wrap` said "add the photos you took while they're fresh" and the archive
  nudge said "add yours" to every gathering, trip and day_of, including the 48
  of 52 whose page had no photo surface on it at all. Asking somebody for
  something they have nowhere to put is worse than not asking.
  """
  def home?(build), do: accepts?(decode(Map.get(build, :raw_code)), build)

  @doc """
  CAN MEDIA BE ADDED — the WRITE question, which the host's switch answers.

  A page's own gallery always takes writes (the page decides who), and the
  platform's drop takes them while the occasion offers one and the host has
  not turned it off. Every door that ADDS, and every nudge that ASKS, reads
  this; nothing that SHOWS does.
  """
  def accepts?(ast, build) do
    case spec(ast) do
      %{} -> true
      _ -> platform_home?(build)
    end
  end

  @doc """
  THE ONE READ every media surface goes through: the page's declaration if it
  has one, else the platform's own home, else nil.

  THE SWITCH GATES ADDING, NEVER SHOWING (PRODUCT-FLOW "Switches that do more
  than they say"). This used to answer nil the moment the host turned "Let
  people add photos" off, or moved the event to a shape that leaves nothing
  behind — and every surface reads through here, so the album, the wall, the
  tile and the export all went empty, and account deletion skipped those rows
  and left them to come back when the switch did. Rows already in the
  platform's collection keep their home; only `accepts?/2` says no to more.

  Takes the decoded AST as well as the build so the hot paths that already
  decoded it do not do it twice. The count is asked only when the platform is
  NOT the home, and it is one indexed aggregate.
  """
  def spec_for(ast, build) do
    case spec(ast) do
      %{} = declared -> declared
      _ -> if platform_home?(build) or kept?(build), do: platform_spec(), else: nil
    end
  end

  defp kept?(%{id: id}) when is_integer(id), do: Collections.count(id, @platform_source) > 0
  defp kept?(_), do: false

  # The reserved collection's own field names. The platform writes these rows,
  # so unlike a declared pointer there is nothing to discover — `image_url` is
  # what all four declaring exemplars call it and what `media` already defaults
  # to, and `kind` is per-row so one drop holds pictures, clips and files.
  defp platform_spec do
    %{source: @platform_source, media: "image_url", caption: "caption", at: nil, kind: "kind"}
  end

  @doc """
  The declared pointer, normalized, or nil.
  """
  def spec(%{"memories" => %{"source" => source} = m})
      when is_binary(source) and source != "" do
    %{
      source: source,
      media: field(m["media"], "image_url"),
      caption: optional(m["caption"]),
      at: optional(m["at"]),
      kind: optional(m["kind"])
    }
  end

  def spec(_), do: nil

  defp field(v, _default) when is_binary(v) and v != "", do: v
  defp field(_, default), do: default

  defp optional(v) when is_binary(v) and v != "", do: v
  defp optional(_), do: nil

  @doc """
  The event's media, oldest first: `%{"url", "kind", "caption", "at", "by"}`.

  Oldest first because the tile takes the first one and a face that changes
  every time somebody uploads is not a face.
  """
  def items(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)

    case spec_for(ast, build) do
      nil ->
        []

      spec ->
        state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})

        build.id
        |> rows_for(ast, state, spec.source)
        |> parse_items(spec)
    end
  rescue
    _ -> []
  end

  def items(build_id) when is_integer(build_id), do: items(Sandbox.get_build!(build_id))
  def items(_), do: []

  @doc "How many pieces of media this event has. 0 when it has no home."
  def count(build), do: build |> items() |> length()

  @doc """
  BOTH DESK NUMBERS FROM ONE READ: `%{count: n, pending: n}`.

  `EventBrief` needs how much is here and how much is waiting, and asking
  separately walks the same rows twice on the desk's hot path. `pending/1`
  still exists and is still the right call on its own — it answers zero
  without reading anything when the gate is off, which is nearly always.
  """
  def counts(build) do
    items = items(build)

    # WAITING, not "not approved": a photograph a host kept hidden has had its
    # decision, and counting it here would leave it on the desk for ever.
    pending =
      if MemoryApprovals.gated?(build) do
        {approved, hidden} = MemoryApprovals.decisions(build)
        {_shown, waiting, _hidden} = MemoryApprovals.triage(items, approved, hidden)
        waiting
      else
        []
      end

    %{count: length(items), pending: length(pending)}
  rescue
    _ -> %{count: 0, pending: 0}
  end

  @doc """
  THE PURE COUNT: the DECLARED pointer read over a state map, with no database
  behind it.

  For `EventBrief.assemble/7`, which is pure and is handed a synthetic build on
  two paths. It can only see a declaration — the platform's own home lives in a
  collection and needs a real read — so the impure caller passes its own number
  in and this is the fallback. Honest either way: what it cannot see it reports
  as nothing, rather than counting component types and calling that photos.
  """
  def count_from(ast, state) when is_map(ast) and is_map(state) do
    case spec(ast) do
      %{source: source} = spec -> state |> Map.get(source, []) |> List.wrap() |> parse_items(spec) |> length()
      _ -> 0
    end
  rescue
    _ -> 0
  end

  def count_from(_, _), do: 0

  @doc """
  The media THIS VIEWER may see, oldest first.

  The third of three reads, and the only one that takes a person: `items/1` is
  the raw list the platform uses on itself, `tile_items/1` composes one face
  for everybody, and this one is the album — so it is the one that has to obey
  the approval gate.

  Gate off: everything, and no query. Gate on: the approved set, plus the
  viewer's own pending rows, plus everything for a host. That is the same rule
  `StateProjection` applies to the page's own gallery, stated here because the
  memory view does not go through a scope config — it is composed server-side
  and handed straight to one person.
  """
  def items_for(%Sandbox.Build{} = build, viewer_key) do
    build |> items() |> gate(build, viewer_key) |> without_reported(build, viewer_key)
  rescue
    _ -> []
  end

  def items_for(_build, _viewer_key), do: []

  # UX-AUDIT-6 M2: a photo this viewer asked to have taken down is gone for
  # them at once, whatever the host later decides – the chat report's rule.
  defp without_reported(items, build, viewer_key) do
    viewer =
      case Integer.parse(to_string(viewer_key || "")) do
        {id, ""} -> {:account, id}
        _ -> {:participant, to_string(viewer_key || "")}
      end

    refs = Autogenesis.Moderation.reported_photo_refs(build.id, viewer)

    if MapSet.size(refs) == 0,
      do: items,
      else: Enum.reject(items, &MapSet.member?(refs, to_string(Map.get(&1, "id") || "")))
  end

  @doc """
  THIS EVENT'S CONTRIBUTION TO THE CROSS-EVENT ALBUM, gated the same way.

  `items_for/2` with two differences, and both are about AGGREGATION rather
  than about this event.

  IT REFUSES A SCOPED SOURCE, the way `tile_items/1` does and for a stronger
  reason. A `scopes` rule on the media source means the page itself shows some
  viewers fewer rows than others; the album is composed ACROSS events by the
  platform, and aggregating rows a page has declared are not everybody's is the
  wrong direction to fail in. No template in the corpus declares one, so this
  costs nothing today and cannot leak tomorrow.

  IT READS THE AST ONCE. `items_for/2` decodes inside `items/1`, so asking it
  and then asking `scoped?/2` separately would decode the same JSON twice per
  event — on the one path that fans out over every event somebody has.
  """
  def album_items(%Sandbox.Build{} = build, viewer_key) do
    ast = decode(build.raw_code)

    with %{source: source} = spec <- spec_for(ast, build),
         false <- scoped?(ast, source) do
      state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})

      build.id
      |> rows_for(ast, state, source)
      |> parse_items(spec)
      |> gate(build, viewer_key)
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  def album_items(_build, _viewer_key), do: []

  # THE APPROVAL GATE, factored out of `items_for/2` so the album reads the
  # same one. Two callers, one rule: the moment they are two rules, a picture
  # a host has not let through reaches somebody on one surface and not the
  # other, and nobody finds out from a test.
  defp gate(items, build, viewer_key) do
    cond do
      not MemoryApprovals.gated?(build) -> items
      Autogenesis.GuestPrivacy.host?(build, viewer_key) -> items
      true ->
        {approved, hidden} = MemoryApprovals.decisions(build)
        Enum.filter(items, &visible_to?(&1, approved, hidden, viewer_key))
    end
  end

  # A row with no usable id can never have been approved, so it stays private
  # to whoever added it. The safe direction to fail, and the same test
  # `StateProjection.apply_row_scope/3` makes on the page's own rows. A photo
  # kept HIDDEN reaches not even its adder (Sep 18 2026) — they were told.
  defp visible_to?(item, approved, hidden, viewer_key) do
    ref = to_string(Map.get(item, "id") || "")
    cid = to_string(viewer_key || "")

    (ref != "" and MapSet.member?(approved, ref)) or
      (cid != "" and to_string(Map.get(item, "by") || "") == cid and not MapSet.member?(hidden, ref))
  end

  @doc """
  The pictures a PER-EVENT surface may wear — images only, oldest first.

  IMAGES ONLY IS LOAD-BEARING, not a leftover: a tile is a FACE, and a video
  has no still to show and a file is not a picture at all. The filter below is
  what keeps a study session's PDF from becoming the event's face now that
  `kind` can say `file`.

  EMPTY WHEN THE PAGE SCOPES ITS OWN MEDIA. A `scopes` rule on the source means
  some viewers are meant to see fewer rows than others, and a tile is composed
  per event rather than per row — so the honest answer there is the event's
  artwork, not a picture the gate might have withheld. Every link in the
  memories cover precedence (MEMORIES §4) reads through here, so that refusal
  is stated once and cannot come apart between the pin, the ranking and the
  first photo.
  """
  def tile_items(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)

    with %{source: source} = spec <- spec_for(ast, build),
         false <- scoped?(ast, source) do
      state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})

      build.id
      |> rows_for(ast, state, source)
      |> parse_items(spec)
      |> Enum.filter(&(&1["kind"] == "image"))
      |> tile_approved(build)
    else
      _ -> []
    end
  rescue
    _ -> []
  end

  def tile_items(_), do: []

  @doc """
  Prime an open `Autogenesis.ReadScope` with what `tile_items/1` will read
  for each of `builds` — in THREE queries for the whole list, where the wall
  used to spend three per event (the state blob, the collection's legacy
  blob, the rows).

  Reads the same things `tile_items/1` does and decides the same way which
  source is a collection, then gets out of the way: `tile_items/1` runs
  unchanged and finds its answers cached. A collection still holding a legacy
  blob is left unprimed so its first `Collections.list/3` does the lift.
  No-op without a scope.
  """
  def prime_tiles(builds) when is_list(builds) do
    builds = Enum.filter(builds, &match?(%Sandbox.Build{}, &1))

    if builds != [] and Autogenesis.ReadScope.active?(:collection) do
      ids = Enum.map(builds, & &1.id)
      states = Sandbox.Store.prime_many(ids, "app_state")

      pairs =
        Enum.flat_map(builds, fn build ->
          ast = decode(build.raw_code)
          state = Map.get(states, build.id) || Map.get(ast, "state", %{})

          with %{source: source} <- spec_for(ast, build),
               false <- scoped?(ast, source),
               true <- collection_source?(ast, state, source) do
            [{build.id, source}]
          else
            _ -> []
          end
        end)

      Collections.prime_lists(pairs)
    end

    :ok
  rescue
    _ -> :ok
  end

  def prime_tiles(_), do: :ok

  # The branch rows_for/4 takes to Collections.list/3, decided the same way.
  defp collection_source?(_ast, _state, @platform_source), do: true

  defp collection_source?(ast, state, source) do
    case Map.get(state, source) do
      [_ | _] -> false
      _ -> collection?(ast, source)
    end
  end

  # FILTER, DON'T REFUSE — and the difference is worth stating, because
  # `tile_items` refuses outright over a page-declared scope four lines up.
  #
  # That refusal is right for a `row_scope: "author"` set, whose CONTENTS
  # differ per viewer: a tile is composed once per event, so there is no
  # single honest picture to compose it from. An APPROVED set is not like
  # that. It is the same set for everybody — approved means approved — so a
  # tile can wear an approved photograph and simply never wear a pending one.
  defp tile_approved(items, build) do
    if MemoryApprovals.gated?(build) do
      {approved, _pending} = MemoryApprovals.partition(items, MemoryApprovals.approved_refs(build))
      approved
    else
      items
    end
  end

  # ====================================================================
  # PHOTO APPROVAL — the host's gate on what the album shows other people
  # ====================================================================

  @doc """
  Add the platform's approval rule to a scope config, when this event is
  gating its photographs. A no-op — and NO QUERY AT ALL — for every event that
  never turned it on, which is nearly all of them.

  This is the one place that knows both halves: `MemoryApprovals` owns the
  table and `StateProjection` owns the rule mechanics, and neither should have
  to learn about the `memories` pointer to do its job. Called wherever a scope
  config is assembled, FIRST, so the gate rides the derived-key cascade the
  same way a page's own row scope does.
  """
  def expand_gate(scopes, ast, build) when is_map(scopes) and is_map(ast) do
    if MemoryApprovals.gated?(build) do
      {approved, hidden} = MemoryApprovals.decisions(build)
      StateProjection.expand_media_gate(scopes, ast, approved, hidden)
    else
      scopes
    end
  end

  def expand_gate(scopes, _ast, _build), do: scopes

  @doc """
  This event's media split into `{approved, pending}`.

  THE ONE READ BOTH HOST SURFACES USE. The desk row counts what is waiting and
  the album marks it; computed separately, the count would say four while the
  wall showed three and the host would trust neither. An ungated event has
  nothing pending by definition — every picture is already visible to
  everybody, which is what the gate being off MEANS.
  """
  #
  # The second element is WAITING only (Sep 16 2026): a photograph a host kept
  # hidden is in neither half. Every caller wanted exactly that — the desk and
  # the markers ask what still needs a decision, and the archive's count and
  # the switch-on batch read the first half alone. `decided/1` has all three.
  def partitioned(%Sandbox.Build{} = build) do
    {approved, waiting, _hidden} = decided(build)
    {approved, waiting}
  end

  def partitioned(_build), do: {[], []}

  @doc """
  This event's media as `{approved, waiting, hidden}` — `partitioned/1` with
  the photographs a host kept hidden (or took back) as their own third list,
  for the host surfaces that offer "Show everyone" on them.

  One read of the rows and one of the table. An ungated event has everything
  approved and nothing else, which is what the gate being off MEANS.
  """
  def decided(%Sandbox.Build{} = build) do
    items = items(build)

    if MemoryApprovals.gated?(build) do
      {approved, hidden} = MemoryApprovals.decisions(build)
      MemoryApprovals.triage(items, approved, hidden)
    else
      {items, [], []}
    end
  end

  def decided(_build), do: {[], [], []}

  @doc """
  What is waiting for the host. Empty whenever the gate is off.

  ASKS THE GATE BEFORE READING ANYTHING, which `partitioned/1` deliberately
  cannot: its FIRST element is the album, and the switch-on batch needs that
  list from a build whose gate is still off. This is the read on the host
  desk's hot path (`EventBrief` counts what is waiting on every load), so it
  is the one that must not decode an AST and read the store to arrive at a
  zero it already knows.
  """
  def pending(build) do
    if MemoryApprovals.gated?(build) do
      {_approved, pending} = partitioned(build)
      pending
    else
      []
    end
  end

  @doc """
  The URL the archive tile should wear when nothing has been pinned and nobody
  has liked anything: the first picture. The third link of six.
  """
  def cover(build) do
    case tile_items(build) do
      [%{"url" => url} | _] -> url
      _ -> nil
    end
  end

  @doc false
  def scoped?(%{} = ast, source) do
    case Map.get(ast, "scopes") do
      %{} = scopes -> Map.has_key?(scopes, source)
      _ -> false
    end
  end

  def scoped?(_, _), do: false

  @doc """
  The pure half — rows in, media out. Public so it can be tested without a
  build, the same reason `Agenda.parse_items/3` is.
  """
  def parse_items(rows, spec) when is_list(rows) do
    rows
    |> Enum.filter(&is_map/1)
    |> Enum.flat_map(fn row ->
      case url_of(row, spec) do
        nil ->
          []

        url ->
          kind = kind_of(row, spec, url)

          [
            %{
              "url" => url,
              # A CLIP'S STILL, so a contact sheet can show what the video is of
              # rather than a play glyph on grey. Only a Stream clip has one the
              # platform can name; anything else draws its placeholder.
              "poster" => if(kind == "video", do: Autogenesis.Uploads.Stream.poster_for(url)),
              # THE ROW'S OWN ID, which is what a like keys on (MEMORIES §2).
              # `$generate_id` puts one on every generated row and the executor
              # stamps one on every collection insert, so this is present on
              # everything a page writes; a row that somehow has none gets no
              # like control rather than a key that will not survive an edit.
              "id" => text(Map.get(row, "id")),
              # The URL is passed in because it is the evidence: an
              # unrecognised or missing `kind` is decided by the extension.
              "kind" => kind,
              "caption" => (spec.caption && text(Map.get(row, spec.caption))) || nil,
              "at" => (spec.at && text(Map.get(row, spec.at))) || text(Map.get(row, "created_at")),
              # THE PLATFORM'S OWN STAMP, kept beside the page's `at` and never
              # merged with it. `at` is a field the PAGE named, in a format the
              # page writes, so it is right for display and wrong for anything
              # the platform has to compute — the same reasoning that kept
              # ArchiveActivity counting rather than comparing dates. This is
              # what MEMORIES §4's round slicing reads.
              "stamped" => text(Map.get(row, "created_at")),
              "by" => Map.get(row, "created_by"),
              # CALLS-PLAN §4: where a platform-added row came from ("zoom" for
              # a call recording), so the members-only rule can be kept.
              "from" => text(Map.get(row, "from"))
            }
          ]
      end
    end)
    |> Enum.sort_by(& &1["at"], fn
      # BOTH UNDATED KEEPS THE ORDER THEY CAME IN. `Enum.sort_by` treats the
      # sorter as "<=", so a pair it answers `false` to is a pair it will swap
      # — and without this clause two undated rows answered `false` in both
      # directions, which REVERSES them. An all-undated source came back
      # newest-first, the exact opposite of the oldest-first this function
      # exists to guarantee.
      #
      # Rare but not theoretical: `at` falls back to the platform's
      # `created_at`, so anything INSERTED has one, and a gallery the page
      # itself seeded has none at all.
      nil, nil -> true
      nil, _ -> false
      _, nil -> true
      a, b -> a <= b
    end)
  end

  def parse_items(_, _), do: []

  # A row with no usable media is not media. An empty string is the shape a
  # cleared FileInput leaves behind, and it must not become a broken image.
  defp url_of(row, spec) do
    case Map.get(row, spec.media) do
      u when is_binary(u) ->
        case String.trim(u) do
          "" -> nil
          trimmed -> trimmed
        end

      _ ->
        nil
    end
  end

  # THE VOCABULARY IS CLOSED AT THREE, and everything else is READ OFF THE URL
  # rather than assumed. It used to be one word and a fallback — "video", and
  # anything else is an image — which was fine while an event's leave-behind
  # was photos. It is not: a study session leaves FILES, and `kind` names a ROW
  # FIELD rather than a constant, so one source has always been able to hold
  # mixed media. What was missing was a word for the third kind and a fallback
  # that did not guess.
  #
  # NOT A REFUSAL, deliberately. Dropping a row whose kind is unrecognised
  # would lose media, and defaulting an unrecognised one to `file` would
  # reclassify every gallery that never declared a kind at all. Reading the
  # extension is the same move as SchemaDateRepair's: decide on STRUCTURAL
  # EVIDENCE, never on a name somebody chose. A page that says "clip" over an
  # .mp4 gets `video` — the right answer, which neither the old rule nor a
  # closed vocabulary would have reached.
  defp kind_of(_row, %{kind: nil}, url), do: kind_from(nil, url)
  defp kind_of(row, %{kind: key}, url), do: kind_from(Map.get(row, key), url)

  defp kind_from("video", _url), do: "video"
  defp kind_from("image", _url), do: "image"
  defp kind_from("file", _url), do: "file"
  defp kind_from(_, url), do: kind_from_url(url)

  @video_ext ~w(.mp4 .mov .m4v .webm .avi .mkv .3gp .mpg .mpeg)
  @file_ext ~w(.pdf .doc .docx .xls .xlsx .ppt .pptx .csv .txt .md .rtf .zip
               .pages .numbers .key .epub .json .xml)

  # The path only — a query string or a fragment is not a file type, and a
  # signed URL carries plenty of both.
  defp kind_from_url(url) when is_binary(url) do
    ext =
      url
      |> String.split(["?", "#"], parts: 2)
      |> hd()
      |> Path.extname()
      |> String.downcase()

    cond do
      ext in @video_ext -> "video"
      ext in @file_ext -> "file"
      # An unknown or absent extension stays an image, which is what every row
      # in the corpus already is. The new words are additive; nothing that
      # renders today starts rendering differently.
      true -> "image"
    end
  end

  defp kind_from_url(_), do: "image"

  defp text(v) when is_binary(v), do: v
  defp text(_), do: nil

  # The synced state blob first (a collection-backed key is hydrated there by
  # the on_mount collection_query); the collection itself when the key is
  # empty — a fresh server restart, or a page whose on_mount has not run.
  # THE RESERVED HOME IS READ FROM THE COLLECTION AND NOWHERE ELSE. Nothing
  # mirrors it into `$state` — the channel drops the key on its way out for the
  # same reason it drops the platform waitlist — so there is no synced blob to
  # prefer, and a page cannot shadow the platform's rows by seeding a key with
  # the same name.
  defp rows_for(build_id, _ast, _state, @platform_source),
    do: Collections.list(build_id, @platform_source)

  defp rows_for(build_id, ast, state, source) do
    case Map.get(state, source) do
      [_ | _] = rows -> rows
      _ -> if collection?(ast, source), do: Collections.list(build_id, source), else: []
    end
  end

  defp collection?(ast, source) do
    schemas = Map.get(ast, "schemas") || %{}
    collections = Map.get(ast, "collections") || %{}

    (is_map(schemas) and Map.has_key?(schemas, source)) or
      (is_map(collections) and Map.has_key?(collections, source))
  end

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}
end
