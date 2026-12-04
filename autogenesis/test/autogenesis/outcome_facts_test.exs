defmodule Autogenesis.OutcomeFactsTest do
  @moduledoc """
  UX-AUDIT-9 H1 — THE SEAM BETWEEN `Outcome.progress/2` AND `EventFacts`.

  `EventFacts` forwards fields off the outcome map into the alert vocabulary,
  and for as long as the field has existed it read `:met` where the map says
  `:met?`. Nothing failed. The fact was simply `false` on every event in every
  state, so "When the goal is met" — an alert the catalogue offers a host in
  exactly those words — compiled to a clause that could never fire, while the
  row sat in "Runs by itself" reporting enabled, no error, fired 0. A host who
  writes an alert and hears nothing reads that as "it hasn't happened yet".
  `outcome_pct` was correct only by luck of spelling.

  So the rule this file holds is NOT "check `met?`". It is: every key
  `EventFacts` reads off the outcome map must be a key `Outcome.progress/2`
  actually returns. The forwarded names are read from the source, so the next
  field added is held to it too rather than being a coin toss.

  Pure — no DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Outcome, SourceText}

  @facts_source "lib/autogenesis/event_facts.ex"

  # One build + facts pair per kind, each one chosen to be MET, so what is
  # under test is the fully populated map rather than an early nil return.
  @cases [
    {"ready", %{archetype: "gathering", location: "Sam's"},
     %{counts: %{responded: 4}, not_responded: 0, when_line: "Saturday", unclaimed: []}},
    {"headcount", %{archetype: "gathering", outcome_kind: "headcount", outcome_target: "20"},
     %{counts: %{going: 20}}},
    {"amount", %{archetype: "gathering", outcome_kind: "amount", outcome_target: "500", cost_currency: "GBP"},
     %{amount_at: 520}},
    {"decided", %{archetype: "decision", outcome_kind: "decided", lifecycle: "dated"}, %{}},
    {"kept", %{archetype: "series", outcome_kind: "kept"}, %{quiet_days: 0}}
  ]

  defp progress_maps do
    for {kind, build, facts} <- @cases do
      p = Outcome.progress(build, facts)

      assert is_map(p),
             "Outcome.progress/2 returned #{inspect(p)} for #{kind} — every declared kind must be readable"

      assert p.kind == kind
      {kind, p}
    end
  end

  describe "the outcome map itself" do
    test "every declared kind is readable, and carries the fields the platform forwards" do
      for {kind, p} <- progress_maps() do
        assert Map.has_key?(p, :met?), "#{kind} has no :met? — the question mark is the field's name"
        assert Map.has_key?(p, :pct)
        assert Map.has_key?(p, :floor)
        assert Map.has_key?(p, :short?)
      end
    end

    test "each case is actually met, so a met outcome is what the seam is tested against" do
      for {kind, p} <- progress_maps() do
        assert p.met? == true, "the #{kind} fixture is meant to be met but reads #{inspect(p.line)}"
      end
    end

    test "every kind in the vocabulary has a case here" do
      # Without this, a kind added later would be exempt from the whole file.
      assert Enum.sort(Enum.map(@cases, &elem(&1, 0))) == Enum.sort(Outcome.kinds())
    end
  end

  describe "what EventFacts reads off it" do
    test "every key forwarded from the outcome map is a key the outcome map has" do
      forwarded = forwarded_keys()

      # A scan that matched nothing would pass every assertion below for the
      # wrong reason, so the two live fields are named outright.
      assert "met?" in forwarded,
             "EventFacts no longer forwards :met? — if outcome_met moved, move this test with it"

      assert "pct" in forwarded
      assert length(forwarded) >= 2

      real = progress_maps() |> Enum.flat_map(fn {_k, p} -> Map.keys(p) end) |> MapSet.new()

      for name <- forwarded do
        assert MapSet.member?(real, String.to_atom(name)),
               """
               #{@facts_source} reads `Map.get(outcome, :#{name})`, and \
               Outcome.progress/2 returns no such key. The fact it feeds is \
               dead — it will be nil or false on every event, and the alert \
               built on it will report itself healthy and never fire.

               Keys the outcome map actually has: #{real |> MapSet.to_list() |> Enum.sort() |> inspect()}
               """
      end
    end
  end

  # The atoms EventFacts pulls off the outcome map, by name, from the source —
  # so a field added tomorrow is covered without anyone remembering to add it.
  defp forwarded_keys do
    ~r/Map\.get\(\s*outcome\s*,\s*:([a-zA-Z_][a-zA-Z0-9_]*[?!]?)/
    |> Regex.scan(SourceText.read!(@facts_source))
    |> Enum.map(fn [_, name] -> name end)
    |> Enum.uniq()
  end
end
