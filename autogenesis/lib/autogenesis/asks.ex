defmodule Autogenesis.Asks do
  @moduledoc """
  ASKS-PLAN §1: the questions an event puts to its guests, generalized.

  WHY THIS EXISTS. The platform already asks guests things — `needs`
  (dietary/access), `transport` (how they're getting there), `plus_ones` — and
  each one cost a schema column, a payload branch, a privacy stripper, a step
  in the RSVP card, a desk line and a watcher. Three questions, three of
  everything, and the next one ("shirt size", "which session", "song request",
  "arrival window") would have cost a fourth. That is a treadmill, not a
  vocabulary.

  So the QUESTION is declared and the ANSWER is platform-owned:

      {"type": "Rsvp",
       "asks": [{"key": "shirt_size", "label": "Shirt size", "kind": "choice",
                 "options": ["S", "M", "L"], "required": true},
                {"key": "song", "label": "A song you want played", "kind": "text"}]}

  WHY A PROP AND NOT A POINTER. Same argument `Transport` makes: this is what
  the RSVP asks, and the RSVP is where the platform already asks people things.
  A prop also means the host edits it through the ordinary `set_style` writer
  every other component prop uses — no second write path, and the human, the
  builder and Mimi all shape it the same way.

  THE KINDS are closed, and each one has a deterministic tally — that is the
  whole reason the set is small:

      choice   options[]  → a count per option
      yes_no              → a count each way
      number   max        → a total and a count
      text                → a count answered, and the answers themselves

  WHAT THE PLATFORM OWNS: storage (`rsvps.answers`, per event, never the
  profile — the same rule `Transport` states), who has answered, the chase,
  the tally, and who said what. WHAT THE PAGE OWNS: nothing. A generated
  action must never write an answer; there is no binding for one.

  Deliberately NOT a column on the host's guest list: the answers are shown
  where the host is already looking — under the RSVP block and on the desk —
  and the roster sheet is a different question ("who is coming") that a per-
  question column would crowd.

  PRIVACY. `tally/2` and `people/3` are HOSTS ONLY and
  `GuestPrivacy.gate_rsvp` strips both. Unlike needs and transport, whose
  aggregates are safe on the page ("3 need a ride"), an ask is whatever the
  host typed — so nothing aggregate leaks either. A guest sees the questions
  and their own answers, and that is all.

  Everything here is pure and total: reads are consumed outside the page's
  error boundary, so they rescue to an empty answer rather than raising.
  """

  @kinds ~w(choice yes_no number text)

  # The kinds whose answers COUNT to something a page can show. Free text does
  # not: five sentences are not an aggregate, and publishing them would be
  # publishing the answers themselves. Enforced at normalize time, so no reader
  # has to re-check it.
  @tallyable ~w(choice yes_no number)

  # A UX ceiling, not a storage one. Six was the platform's call; past six
  # the card becomes a survey and fewer guests finish it, but how many to ask
  # is the host's (owner, Oct 10 2026: the host gets the option). The editor
  # says so once a host goes past six.
  @max_questions 12

  # Keys the RSVP payload already owns. A question named "status" would be
  # answerable and unreadable.
  @reserved_keys ~w(status plus_ones note needs transport spare_seats item
                    remember answers approval member_key key name)

  @key_re ~r/^[a-z][a-z0-9_]{0,31}$/

  # EACH PERSON IN THE PARTY (WALK-LOG Journeys 37–38, Oct 6 2026). A
  # question marked `"each": true` is answered for every head an answer
  # brings – the main course for Joe as well as Marta, a wave for each
  # runner in a family. The guest's own answer stays where it always was
  # (`answers[key]`); their party's ride beside it under this key, one map
  # per plus-one in the order they come. A key the question grammar cannot
  # produce (it starts with "_"), so no question can collide with it.
  @party "_party"
  @party_max 20
  @label_max 60
  @option_max 40
  @options_max 8
  @text_max 120
  @number_max 99
  # A number the HOST gives out – a race number, a table – is not a headcount
  # a guest types, and a 5K has more than 99 runners.
  @host_number_max 99_999

  @doc "The closed kind vocabulary."
  def kinds, do: @kinds

  @doc "The kinds a `show_tally` may be declared on."
  def tallyable_kinds, do: @tallyable

  @doc "The ceiling on how many questions one event may ask."
  def max_questions, do: @max_questions

  @doc "Keys a question may not take, because the payload already uses them."
  def reserved_keys, do: @reserved_keys

  @doc "The ceiling on a number answer."
  def number_max, do: @number_max

  @doc "The ceiling on a text answer."
  def text_max, do: @text_max

  # ==================================================================
  # THE DECLARATION
  # ==================================================================

  @doc """
  The normalized questions the event's Rsvp declares, in declared order.

  Reads the same node `Transport.asked?/1` does — the event's own Rsvp, never
  a per-session one — so a page with a sessions Rsvp asks its questions once
  about the event, not once per session.
  """
  def questions(ast) when is_map(ast) do
    ast
    |> Autogenesis.Rsvps.event_rsvp_node()
    |> case do
      %{"asks" => asks} -> normalize_questions(asks)
      _ -> []
    end
  rescue
    _ -> []
  end

  def questions(_), do: []

  @doc "The questions a guest is actually shown (hidden ones are declared but not asked)."
  def visible(questions) when is_list(questions), do: Enum.reject(questions, & &1["hidden"])
  def visible(_), do: []

  # ==================================================================
  # WHO ANSWERS (owner, Sep 30 2026)
  # ==================================================================
  #
  # A question is answered by the GUEST (the default – put to them in the
  # Going step, chased when it is missing) or by the HOST: a race number, a
  # table, a cabin, a pickup time. A host-set answer is never put to the
  # guest and a guest can never write it; each guest sees their OWN on the
  # event, unless the question is `private` ("has this guest paid"), which
  # stays the hosts' alone. `hidden` still means what it always did – a
  # question nobody is asked any more – and wins over both.

  @doc "True when the HOST answers this question."
  def host_set?(%{"answered_by" => "host"}), do: true
  def host_set?(_), do: false

  @doc "The live questions put to the GUEST – the Going step, the chase, `missing`."
  def for_guest(questions) when is_list(questions),
    do: questions |> visible() |> Enum.reject(&host_set?/1)

  def for_guest(_), do: []

  @doc "The live host-set questions each guest sees their own answer to."
  def shown_to_guest(questions) when is_list(questions),
    do: questions |> visible() |> Enum.filter(&(host_set?(&1) and not &1["private"]))

  def shown_to_guest(_), do: []

  @doc "The live host-set questions – what the host still has to fill in."
  def for_host(questions) when is_list(questions),
    do: questions |> visible() |> Enum.filter(&host_set?/1)

  def for_host(_), do: []

  @doc """
  One guest's own answers, as THEY may see them: a private question's answer
  (the hosts' note about them) is taken out. Everything else is theirs –
  what they answered, and what a host set for them.
  """
  def guest_view(answers, questions) when is_map(answers) and is_list(questions) do
    private = for q <- questions, host_set?(q) and q["private"], do: q["key"]
    Map.drop(answers, private)
  end

  def guest_view(_, _), do: %{}

  @doc """
  The guest's own lines for the event: `[%{"key", "label", "value"}]` for each
  shown host-set question the host has filled in for them.
  """
  def yours(answers, questions) do
    answers = answers || %{}

    for q <- shown_to_guest(questions), Map.has_key?(answers, q["key"]),
        do: %{"key" => q["key"], "label" => q["label"], "value" => display(Map.get(answers, q["key"]), q)}
  rescue
    _ -> []
  end

  @doc """
  What a GUEST's own write stores: their answers to the questions put to
  them, over the host-set answers already on their row, which they cannot
  change or clear.
  """
  def guest_write(existing, submitted, questions) when is_list(questions) do
    existing = existing || %{}
    kept = Map.take(existing, Enum.map(Enum.filter(questions, &host_set?/1), & &1["key"]))
    theirs = if is_map(submitted), do: normalize_answers(submitted, for_guest(questions)), else: %{}
    Map.merge(theirs, kept)
  end

  @doc """
  NUMBER EVERYONE IN ORDER: for a host-set number question, the next free
  number for each person coming who has none yet, in the order they answered
  – after the highest number already given, so nobody's changes. Pure:
  `rows` are the RSVP rows of the people coming. `[{member_key, n}]`.
  """
  def number_in_order(rows, %{"key" => key, "kind" => "number"} = q) when is_list(rows) do
    given = rows |> Enum.map(&answer_of(&1, key)) |> Enum.filter(&is_integer/1)
    start = Enum.max(given, fn -> 0 end) + 1
    top = q["max"] || @host_number_max

    rows
    |> Enum.filter(&is_nil(answer_of(&1, key)))
    |> Enum.sort_by(&(Map.get(&1, :inserted_at) || ~U[1970-01-01 00:00:00Z]), DateTime)
    |> Enum.with_index(start)
    |> Enum.filter(fn {_r, n} -> n <= top end)
    |> Enum.map(fn {r, n} -> {r.member_key, n} end)
  rescue
    _ -> []
  end

  def number_in_order(_, _), do: []

  @doc "True when the event asks anything at all."
  def asked?(ast), do: ast |> questions() |> for_guest() != []

  @doc """
  Canonicalize a declared question list. Total: anything unusable is dropped
  rather than raising, so a half-written declaration degrades to fewer
  questions instead of a broken card. The validator is what reports it.
  """
  def normalize_questions(list) when is_list(list) do
    list
    |> Enum.filter(&is_map/1)
    |> Enum.map(&one_question/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1["key"])
    |> Enum.take(@max_questions)
  end

  def normalize_questions(_), do: []

  defp one_question(%{} = q) do
    key = str(q["key"])
    kind = kind_of(q["kind"])
    options = options_of(q["options"])

    cond do
      key == nil or not Regex.match?(@key_re, key) -> nil
      key in @reserved_keys -> nil
      # A choice with nothing to choose between cannot render.
      kind == "choice" and length(options) < 2 -> nil
      true -> assemble(key, kind, options, q)
    end
  end

  defp assemble(key, kind, options, q) do
    base = %{
      "key" => key,
      "label" => str(q["label"]) |> then(&((&1 && String.slice(&1, 0, @label_max)) || humanize(key))),
      "kind" => kind,
      "required" => q["required"] == true,
      "hidden" => q["hidden"] == true,
      "answered_by" => if(q["answered_by"] == "host", do: "host", else: "guest"),
      "private" => q["answered_by"] == "host" and q["private"] == true,
      # Answered for every person in the party, not once for it (see @party).
      # The guest's own questions only: a host-set answer is per member.
      "each" => q["each"] == true and q["answered_by"] != "host",
      # The host publishing their own question's COUNTS to the page. Off by
      # default — the answers to a question the platform did not write stay the
      # organizer's until they say otherwise — and impossible on free text.
      "show_tally" => q["show_tally"] == true and kind in @tallyable
    }

    case kind do
      "choice" -> Map.put(base, "options", options)
      "number" ->
        top = if base["answered_by"] == "host", do: @host_number_max, else: @number_max
        Map.put(base, "max", clamp_int(q["max"], 1, top, top))
      _ -> base
    end
  end

  defp kind_of(k) do
    k = to_string(k || "")
    if k in @kinds, do: k, else: "text"
  end

  defp options_of(list) when is_list(list) do
    list
    |> Enum.map(&str/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.slice(&1, 0, @option_max))
    |> Enum.uniq()
    |> Enum.take(@options_max)
  end

  defp options_of(_), do: []

  # ==================================================================
  # THE ANSWERS
  # ==================================================================

  @doc """
  Canonicalize one guest's answers against the declaration: unknown keys
  dropped, every value coerced to its kind, nothing stored that cannot be
  read back. A question the page stopped asking loses its answer on the next
  write rather than lingering as a ghost column.
  """
  def normalize_answers(answers, questions) when is_map(answers) and is_list(questions) do
    own = own_answers(answers, questions)

    case party_answers(Map.get(answers, @party), questions) do
      [] -> own
      party -> Map.put(own, @party, party)
    end
  end

  def normalize_answers(_, _), do: %{}

  # NB: `value = coerce(...)` as a comprehension clause would double as a
  # TRUTHINESS filter, and `false` is a legitimate answer to a yes_no. Hence
  # the explicit map/reject rather than the shorter-looking generator.
  defp own_answers(answers, questions) do
    questions
    |> Enum.filter(&Map.has_key?(answers, &1["key"]))
    |> Enum.map(&{&1["key"], coerce(Map.get(answers, &1["key"]), &1)})
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  # The party's answers: one map per plus-one, in order, holding only the
  # `each` questions. An empty map keeps a head's place; trailing empties go.
  defp party_answers(list, questions) when is_list(list) do
    each = Enum.filter(questions, & &1["each"])

    if each == [] do
      []
    else
      list
      |> Enum.take(@party_max)
      |> Enum.map(&if(is_map(&1), do: own_answers(&1, each), else: %{}))
      |> Enum.reverse()
      |> Enum.drop_while(&(&1 == %{}))
      |> Enum.reverse()
    end
  end

  defp party_answers(_, _), do: []

  @doc "The answers stored for the people a guest brings, one map each (see @party)."
  def party_of(answers) when is_map(answers) do
    case Map.get(answers, @party) do
      l when is_list(l) -> Enum.map(l, &if(is_map(&1), do: &1, else: %{}))
      _ -> []
    end
  end

  def party_of(_), do: []

  @doc "The reserved key the party's answers ride under."
  def party_key, do: @party

  defp coerce(v, %{"kind" => "choice", "options" => options}) do
    s = str(v)
    if s in options, do: s, else: nil
  end

  defp coerce(v, %{"kind" => "yes_no"}) do
    case v do
      true -> true
      false -> false
      "true" -> true
      "false" -> false
      "yes" -> true
      "no" -> false
      _ -> nil
    end
  end

  defp coerce(v, %{"kind" => "number"} = q),
    do: clamp_int(v, 0, q["max"] || @number_max, nil)

  defp coerce(v, %{"kind" => "text"}) do
    case str(v) do
      nil -> nil
      s -> s |> String.slice(0, @text_max) |> scrub()
    end
  end

  defp coerce(_, _), do: nil

  @doc "The visible questions this row has not answered."
  def missing(answers, questions, plus \\ 0) do
    answers = answers || %{}
    questions |> for_guest() |> Enum.reject(&all_heads?(answers, &1, plus)) |> Enum.map(& &1["key"])
  end

  @doc "The visible REQUIRED questions this row has not answered – what `ready` counts."
  def missing_required(answers, questions, plus \\ 0) do
    answers = answers || %{}

    questions
    |> for_guest()
    |> Enum.filter(& &1["required"])
    |> Enum.reject(&all_heads?(answers, &1, plus))
    |> Enum.map(& &1["key"])
  end

  # Answered by everyone it is asked of: the guest, and – on an "each"
  # question (WALKS-37-40-PLAN §2) – every one of the `plus` people they
  # bring, so "the host asked one more thing" stays up until Joe's main is in
  # too, as the host's own chase (`owing/2`) already counts it.
  defp all_heads?(answers, %{"key" => key, "each" => true}, plus) when is_integer(plus) and plus > 0 do
    party = party_of(answers)
    Map.has_key?(answers, key) and Enum.all?(0..(plus - 1), &(blank_nil(Map.get(Enum.at(party, &1) || %{}, key)) != nil))
  end

  defp all_heads?(answers, q, _plus), do: Map.has_key?(answers, q["key"])

  @doc "True when every visible required question has an answer."
  def answered?(answers, questions), do: missing_required(answers, questions) == []

  # ==================================================================
  # READING BACK (hosts)
  # ==================================================================

  @doc """
  Per-question aggregate over the rows handed in. The caller pre-filters to
  the people who are actually coming, exactly like `Transport.summary/1`.

      choice/yes_no -> %{"answered" => n, "of" => n, "counts" => %{value => n},
                         "breakdown" => [%{"value","label","count"}]}
      number        -> %{"answered" => n, "of" => n, "total" => n}
      text          -> %{"answered" => n, "of" => n}

  `counts` is keyed by the ANSWER VALUE and holds only values somebody has
  given. `breakdown` is the same numbers in the shape a PAGE can bind — see
  `breakdown/2`.
  """
  def tally(rows, %{"kind" => kind} = q) when is_list(rows) do
    # Every head for an "each" question: Joe's main counts beside Marta's.
    values = rows |> Enum.flat_map(&values_of(&1, q)) |> Enum.reject(&is_nil/1)
    base = %{"answered" => length(values), "of" => rows |> Enum.map(&heads(&1, q)) |> Enum.sum()}

    case kind do
      "number" ->
        Map.put(base, "total", Enum.sum(values))

      k when k in ["choice", "yes_no"] ->
        counts = count_by(values)

        base
        |> Map.put("counts", counts)
        |> Map.put("breakdown", breakdown(q, counts))

      _ ->
        base
    end
  rescue
    _ -> %{"answered" => 0, "of" => 0}
  end

  def tally(_, _), do: %{"answered" => 0, "of" => 0}

  @doc """
  The questions whose counts the host has published to the page.

  A hidden question is not published even if the flag is set: it is not being
  asked any more, so a tally of it is a number about a question nobody can see.
  """
  def published(questions) when is_list(questions),
    do: questions |> visible() |> Enum.filter(&(&1["show_tally"] and not &1["private"]))

  def published(_), do: []

  @doc """
  The page-facing aggregate: `%{key => tally}` for the published questions only,
  from the rows that are actually COMING (the caller pre-filters, as `tally/2`
  asks).

  COUNTS ONLY, and only for questions the host chose to publish. `people/3` —
  who said what — is not reachable from here and stays the organizer's, which is
  what keeps this on the right side of the line: the host asked the question, so
  the host may show the answer; the platform never decides that for them.
  """
  def page_tallies(rows, questions) when is_list(rows) and is_list(questions) do
    questions
    |> published()
    |> Map.new(fn q -> {q["key"], tally(rows, q)} end)
  rescue
    _ -> %{}
  end

  def page_tallies(_, _), do: %{}

  @doc "A one-line host summary of a question's answers, or nil when nobody has answered."
  def line(rows, question) do
    t = tally(rows, question)

    cond do
      t["answered"] == 0 ->
        nil

      question["kind"] in ["choice", "yes_no"] ->
        t["counts"]
        |> Enum.sort_by(fn {_v, n} -> -n end)
        |> Enum.map_join(" · ", fn {v, n} -> "#{display(v, question)} #{n}" end)

      question["kind"] == "number" ->
        "#{t["total"]} in total"

      true ->
        "#{t["answered"]} answered"
    end
  end

  @doc """
  Everyone coming, against their answers. HOSTS ONLY — `GuestPrivacy.gate_rsvp`
  strips this for everyone else, and nothing but the host desk should ever call
  it.

  Each entry carries the member `key` (so a host can answer FOR that person —
  matching a name back to the roster is the inference the platform refuses),
  the display `name`, `answers` as the host-facing STRINGS ("Yes", "3") and
  `raw` as the stored values those strings render. Both, because the two
  readers want different things: a list prints the string, an editor has to
  pre-select the value.
  """
  def people(rows, questions, name_of) when is_list(rows) and is_list(questions) do
    visible = visible(questions)

    # EVERYONE COMING, not only those who have said something. The host list
    # used to be handed the answerers alone and worked out who still owed by
    # matching the NAMES in it against the RSVP lists — so two guests called
    # Sam were one person, and nothing in the list carried the member key a
    # host now needs to answer FOR somebody. Non-answerers come through with an
    # empty "answers" map, which is exactly what "still to answer" means.
    rows
    |> Enum.map(&{&1, row_answers(&1)})
    |> Enum.map(fn {r, answers} ->
      %{
        "key" => r.member_key,
        "name" => Map.get(name_of || %{}, r.member_key, "Guest"),
        "answers" =>
          visible
          |> Enum.map(&{&1["key"], Map.get(answers, &1["key"]), &1})
          |> Enum.reject(fn {_k, v, _q} -> is_nil(v) end)
          |> Map.new(fn {k, v, q} -> {k, display(v, q)} end),
        "raw" =>
          visible
          |> Enum.map(&{&1["key"], Map.get(answers, &1["key"])})
          |> Enum.reject(fn {_k, v} -> is_nil(v) end)
          |> Map.new(),
        # The people they bring, against the questions each person answers:
        # "Joe – Risotto" beside Marta, so place cards are one list.
        "party" => party_people(r, answers, visible)
      }
    end)
  rescue
    _ -> []
  end

  def people(_, _, _), do: []

  defp party_people(row, answers, visible) do
    each = Enum.filter(visible, & &1["each"])
    n = plus_of(row)

    if each == [] or n == 0 do
      []
    else
      names = Autogenesis.Guests.names(row)
      party = party_of(answers)

      for i <- 0..(n - 1) do
        mine = Enum.at(party, i) || %{}

        %{
          "name" => Enum.at(names, i) || "Guest #{i + 2}",
          "answers" =>
            each
            |> Enum.map(&{&1["key"], Map.get(mine, &1["key"]), &1})
            |> Enum.reject(fn {_k, v, _q} -> is_nil(v) end)
            |> Map.new(fn {k, v, q} -> {k, display(v, q)} end),
          "raw" => Map.take(mine, Enum.map(each, & &1["key"]))
        }
      end
    end
  end

  @doc """
  The member keys of people who are coming and still owe an answer to this
  question — what the desk row counts and the chase draft names.
  """
  def owing(rows, question) when is_list(rows) do
    # An "each" question is owed until every head has an answer.
    for r <- rows, Enum.any?(values_of(r, question), &is_nil/1), do: r.member_key
  rescue
    _ -> []
  end

  def owing(_, _), do: []

  @doc """
  For the HOST's guest list and door: member key -> their short answers in one
  line, "Wave B – 50 to 70 min · M" – the pick-one and number questions, the
  ones a host sorts people by (walk, Journey 35: a race director's list showed
  neither wave nor shirt). Free text stays in the answers list. Hosts only –
  the caller gates it.
  """
  def short_lines(rows, questions) when is_list(rows) and is_list(questions) do
    short = questions |> visible() |> Enum.filter(&(&1["kind"] in ["choice", "number"]))

    if short == [] do
      %{}
    else
      for r <- rows,
          (Map.get(r, :item_key) || "") == "",
          answers = row_answers(r),
          parts = for(q <- short, v = Map.get(answers, q["key"]), v not in [nil, ""], do: display(v, q)),
          party = party_short(r, answers, short),
          parts != [] or party != [],
          into: %{},
          do: {to_string(r.member_key), Enum.join(parts ++ party, " · ")}
    end
  rescue
    _ -> %{}
  end

  def short_lines(_, _), do: %{}

  @doc "Host-facing rendering of one answer value."
  def display(v, %{"kind" => "yes_no"}) when v in [true, "true"], do: "Yes"
  def display(v, %{"kind" => "yes_no"}) when v in [false, "false"], do: "No"
  def display(v, _), do: to_string(v)

  # ==================================================================

  defp row_answers(%{answers: %{} = a}), do: a
  defp row_answers(_), do: %{}

  # "Joe: Risotto" for each person brought, on the host's one-line answers.
  defp party_short(row, answers, short) do
    each = Enum.filter(short, & &1["each"])

    if each == [] do
      []
    else
      names = Autogenesis.Guests.names(row)

      answers
      |> party_of()
      |> Enum.take(plus_of(row))
      |> Enum.with_index()
      |> Enum.flat_map(fn {mine, i} ->
        case for(q <- each, v = Map.get(mine, q["key"]), v not in [nil, ""], do: display(v, q)) do
          [] -> []
          vs -> ["#{Enum.at(names, i) || "Guest #{i + 2}"}: #{Enum.join(vs, ", ")}"]
        end
      end)
    end
  end

  defp plus_of(%{plus_ones: n}) when is_integer(n) and n > 0, do: n
  defp plus_of(_), do: 0

  # How many answer this question on one row: the member, and – for an
  # "each" question – everyone they bring.
  defp heads(row, %{"each" => true}), do: 1 + plus_of(row)
  defp heads(_row, _q), do: 1

  # Every answer one row gives to a question, nil where a head has none.
  defp values_of(row, %{"key" => key, "each" => true}) do
    party = row |> row_answers() |> party_of()
    extra = for i <- 0..(plus_of(row) - 1)//1, do: blank_nil(Map.get(Enum.at(party, i) || %{}, key))
    [answer_of(row, key) | extra]
  end

  defp values_of(row, %{"key" => key}), do: [answer_of(row, key)]

  defp blank_nil(""), do: nil
  defp blank_nil(v), do: v

  defp answer_of(row, key) do
    case row |> row_answers() |> Map.get(key) do
      nil -> nil
      "" -> nil
      v -> v
    end
  end

  defp count_by(values), do: Enum.reduce(values, %{}, fn v, acc -> Map.update(acc, to_string(v), 1, &(&1 + 1)) end)

  @doc """
  The tally in the shape a page can BIND: one row per DECLARED option, in the
  organizer's own order, zeros included, each carrying the word a person reads.

  `counts` cannot do that job and three route-test agents proved it in one
  round. Its key is the answer VALUE, so a yes_no reads "true"/"false" while
  the host UI says Yes/No; an option nobody has picked is absent from the map
  entirely, so a fresh page bound to `counts.Walking` renders blank; and an
  option label with a space in it ("Not this time") is not a path any binding
  can reach — the resolver stops at the space and the tail leaks onto the page
  as prose. Two of the three agents abandoned the `yes_no` this doctrine
  prescribes and hand-rolled a `choice` purely to get a key they could name.

  An answered value the host has since REMOVED from the options is appended
  rather than dropped, so a live number never vanishes off the page mid-event.
  """
  def breakdown(%{} = q, %{} = counts) do
    declared =
      case q do
        %{"kind" => "yes_no"} -> [true, false]
        %{"options" => opts} when is_list(opts) -> opts
        _ -> []
      end

    rows =
      for v <- declared do
        %{"value" => v, "label" => display(v, q), "count" => Map.get(counts, to_string(v), 0)}
      end

    known = MapSet.new(rows, fn r -> to_string(r["value"]) end)

    extra =
      for {k, n} <- counts,
          not MapSet.member?(known, k),
          do: %{"value" => k, "label" => k, "count" => n}

    rows ++ Enum.sort_by(extra, & &1["label"])
  end

  def breakdown(_, _), do: []

  defp humanize(key) do
    key |> String.split("_") |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp str(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      s -> s
    end
  end

  defp str(v) when is_number(v), do: to_string(v)
  defp str(_), do: nil

  # Control characters out, whitespace collapsed — the same treatment the
  # RSVP note gets, for the same reason.
  defp scrub(s) do
    s |> String.replace(~r/[\x00-\x1f\x7f]/u, " ") |> String.replace(~r/\s+/u, " ") |> String.trim()
  end

  defp clamp_int(v, lo, hi, default) do
    n =
      cond do
        is_integer(v) -> v
        is_binary(v) -> case Integer.parse(v) do
          {i, _} -> i
          _ -> nil
        end
        true -> nil
      end

    case n do
      nil -> default
      i -> i |> max(lo) |> min(hi)
    end
  end
end
