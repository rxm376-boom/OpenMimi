defmodule Autogenesis.DraftRubric do
  @moduledoc """
  CHECKBACK-PLAN §4 — a rubric for words the platform sends in somebody's name.

  WHY THIS EXISTS. The AST has a repair loop, twelve validators and a corpus
  test. The WORDS have had one check: `String.slice(text, 0, 320)`. Every
  sentence Mimi sends is assembled or drafted somewhere and then goes out, and
  the only reader before a guest is a host who may have handed that family
  over.

  NOT WIRED INTO ANY RUNTIME PATH, deliberately. It is a test-time and
  script-time instrument. Rejecting a draft at send time would mean the
  platform going quiet on a rule this module cannot be sure of, and a false
  rejection is the most expensive defect class this codebase has. If it ever
  does gate anything, the honest place is `NudgeDrafter`, which already has a
  deterministic `fallback/3` to fall back TO.

  WHAT IT DOES NOT CHECK, and why the absence is deliberate: whether a stated
  date is the right one. The heat watcher names the FORECAST day, which is
  legitimately not the event's day, so any date rule strict enough to catch a
  wrong date also fails a correct draft. A rule that cannot tell those apart
  is a rule that teaches people to ignore it.

  Every rule is mechanical, and each one has a negative control in
  `draft_words_test.exs` proving it bites.
  """

  @default_max 320

  # TWO CLASSES, and the distinction was paid for by running the real drafter
  # rather than reasoning about it.
  #
  #   :defect — the PLATFORM assembled this badly. A blank piece, an
  #     unresolved token, punctuation left hanging. Nothing a person typed can
  #     cause it, so a test may assert there are none.
  #
  #   :review — worth a human's eye, but the cause may be INPUT. A venue the
  #     host typed with an em dash in it flows straight into the message; a
  #     bring-list item reading "Ana's trifle" puts a name in front of
  #     everybody. Neither is the drafter's fault and neither can be judged
  #     from the finished string, so these are REPORTED, never failed.
  #
  # Classing them together would have made the corpus test fail on a host's
  # own punctuation, which is how a check comes to be ignored.
  @classes %{
    empty: :defect,
    placeholder: :defect,
    doubled_punctuation: :defect,
    trailing_separator: :defect,
    too_long: :defect,
    em_dash: :review,
    device: :review,
    names_a_guest: :review
  }

  @doc "The rules, so a test enumerates the same list the checker runs."
  def rules, do: Map.keys(@classes)

  @doc """
  House style, applied rather than judged: an em dash becomes an en dash.

  THIS IS NOT THE RUBRIC GATING ANYTHING. The module refuses to reject a draft
  at send time because a false rejection means going quiet; normalizing is the
  opposite operation — it never changes whether words send, only how they are
  punctuated. It is the one thing safe to do to a model's output on the way
  out, and models produce em dashes constantly, so the one place a host reads
  model prose was also the likeliest place to break the house rule.

  Nothing else is rewritten. Swapping "phone" for "device" would change what a
  sentence says ("pass the phone around" is a physical act), and that is a
  person's call, which is why it stays a `:review` finding instead.
  """
  def normalize(text) when is_binary(text), do: String.replace(text, "—", "–")
  def normalize(text), do: text

  @doc "Which class a rule belongs to: `:defect` or `:review`."
  def class(rule), do: Map.get(@classes, rule)

  @doc "Only the findings the platform is responsible for."
  def defects(text, opts \\ []), do: text |> check(opts) |> Enum.filter(&(&1.class == :defect))

  @doc "Only the findings that want a person to look, cause unknown."
  def reviews(text, opts \\ []), do: text |> check(opts) |> Enum.filter(&(&1.class == :review))

  @doc """
  Check one drafted string. Returns `[]` for a clean draft, or a list of
  `%{rule:, note:}` — the note is what a person reads, so it names the offending
  fragment rather than restating the rule.

  Options:

    * `:audience` — `:guests` (the room, a blast, a push) or `:hosts`. Only a
      guest-facing draft is held to `:names_a_guest`.
    * `:names` — the roster's display names, as the platform knows them.
    * `:host_name` — the one name a guest-facing draft may carry: it is sent
      in the host's name, so signing it is not a leak.
    * `:max` — length cap (default #{@default_max}).
  """
  def check(text, opts \\ [])

  def check(text, opts) when is_binary(text) do
    audience = Keyword.get(opts, :audience, :guests)
    names = Keyword.get(opts, :names, [])
    host = Keyword.get(opts, :host_name)
    max = Keyword.get(opts, :max, @default_max)

    trimmed = String.trim(text)

    if trimmed == "" do
      [finding(:empty, "the draft is blank")]
    else
      Enum.flat_map(
        [
          placeholder(text),
          doubled_punctuation(text),
          trailing_separator(trimmed),
          em_dash(text),
          device(text),
          names_a_guest(text, audience, names, host),
          too_long(text, max)
        ],
        & &1
      )
    end
  end

  def check(_text, _opts), do: [finding(:empty, "the draft is not a string")]

  @doc """
  True when the platform assembled this correctly. Deliberately keyed on
  DEFECTS: a draft carrying the host's own em dash is not a draft the platform
  got wrong.
  """
  def clean?(text, opts \\ []), do: defects(text, opts) == []

  # ── the rules ──────────────────────────────────────────────────────────────

  # An interpolation that did not resolve, or a template token that was never
  # substituted. `{item}` shipped to guests once as itself would be the whole
  # coverage message reading as machinery.
  defp placeholder(text) do
    cond do
      String.contains?(text, "\#{") -> [finding(:placeholder, "an unresolved interpolation")]
      String.contains?(text, "%{") -> [finding(:placeholder, "a map printed into the copy")]
      Regex.match?(~r/\{[a-z_]+\}/, text) -> [finding(:placeholder, "an unsubstituted {token}")]
      Regex.match?(~r/(^|\s)nil(\s|$|[.,!?])/, text) -> [finding(:placeholder, "the word nil")]
      String.contains?(text, "  ") -> [finding(:placeholder, "a doubled space, so a piece resolved to nothing")]
      true -> []
    end
  end

  # "It's tomorrow at 6pm.." and " ." — what happens when a sentence helper
  # punctuates something that was already punctuated.
  defp doubled_punctuation(text) do
    if Regex.match?(~r/([.!?])\s*[.!?]/, text) or Regex.match?(~r/\s[.,!?]/, text) do
      [finding(:doubled_punctuation, "punctuation doubled or left hanging after a space")]
    else
      []
    end
  end

  defp trailing_separator(trimmed) do
    if Regex.match?(~r/[,;:\-–]$/u, trimmed) do
      [finding(:trailing_separator, "ends on a separator, so something was meant to follow")]
    else
      []
    end
  end

  defp em_dash(text) do
    if String.contains?(text, "—"),
      do: [finding(:em_dash, "an em dash – house style is en dashes in product copy")],
      else: []
  end

  defp device(text) do
    if Regex.match?(~r/\bphones?\b/i, text),
      do: [finding(:device, ~s|says "phone" – house style is "device"|)],
      else: []
  end

  # THE ONE RULE THAT IS ABOUT HARM RATHER THAN POLISH. ALERTS-PLAN's standing
  # ban is that nothing naming a person as owing goes to a room, and the
  # small-n trap is that an aggregate over four guests names everybody anyway.
  # A guest-facing draft carrying a roster name is at least worth a human
  # looking at it. The host's own name is exempt: the message is sent in their
  # name, so signing it is not a leak.
  defp names_a_guest(text, :guests, names, host) when is_list(names) do
    hits =
      names
      |> Enum.filter(&is_binary/1)
      |> Enum.reject(&(&1 == host))
      |> Enum.filter(fn n ->
        n != "" and Regex.match?(~r/(^|\W)#{Regex.escape(n)}(\W|$)/u, text)
      end)

    case hits do
      [] -> []
      hits -> [finding(:names_a_guest, "names #{Enum.join(hits, ", ")} in a message everyone reads")]
    end
  end

  defp names_a_guest(_text, _audience, _names, _host), do: []

  defp too_long(text, max) do
    n = String.length(text)

    if n > max,
      do: [finding(:too_long, "#{n} characters against a cap of #{max}")],
      else: []
  end

  defp finding(rule, note), do: %{rule: rule, class: Map.fetch!(@classes, rule), note: note}
end
