defmodule Autogenesis.IntakeExemplarCountTest do
  # How many exemplars ride along with a build is ONE number
  # (AI.exemplar_count/0). The schema and the cap read it; the router's prose
  # spells it in words, and prose is where a count quietly goes stale — so the
  # words are pinned here, both directions.
  use ExUnit.Case, async: true

  @words %{1 => "one", 2 => "two", 3 => "three", 4 => "four"}

  test "the router is told the same count the build uses" do
    n = Autogenesis.AI.exemplar_count()
    word = Map.fetch!(@words, n)
    src = Autogenesis.SourceText.read!("lib/autogenesis/intake.ex")

    assert src =~ "the #{word} apps the build engine will imitate"
    assert src =~ "Return exactly #{word} slugs"
    assert src =~ "EXACTLY #{String.upcase(word)} slugs"

    # Negative control: no other count survives in the same sentences.
    for {other, w} <- @words, other != n do
      refute src =~ "the #{w} apps the build engine will imitate"
      refute src =~ "Return exactly #{w} slugs"
      refute src =~ "EXACTLY #{String.upcase(w)} slugs"
    end
  end

  test "the schema and the cap read the one number" do
    src = Autogenesis.SourceText.read!("lib/autogenesis/intake.ex")
    assert src =~ ~s|"maxItems" => Autogenesis.AI.exemplar_count()|
    assert src =~ "Enum.take(Autogenesis.AI.exemplar_count())"
    refute src =~ ~s|"maxItems" => 3|
  end
end
