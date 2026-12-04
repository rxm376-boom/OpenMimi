defmodule Autogenesis.CoverTermsTest do
  @moduledoc """
  THE WORDS IN AN EVENT THAT ARE PICTURES OF SOMETHING – the picture picker's
  first search chips (`PicturePicker.moods/1`).

  They once drove an AUTOMATIC cover, searched for a host who did nothing;
  that is gone (owner, Sep 27 2026 – "if they wanted a photo they'd pick
  one"), and the last test here pins that it stays gone.

  The walk of Sep 22 built "Taco night at my place, Saturday October 10 at
  7pm. Bring a topping or a drink!" and got no photo: the gate matched whole
  words only, the table held "drinks" and no "taco", and "a drink" is not
  "drinks". Food and drink occasions are a large share of what hosts throw,
  and the table was thin on them. A word now matches in either number.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Cover

  defp build(title, prompt, archetype \\ "gathering"),
    do: %{title: title, prompt: prompt, archetype: archetype}

  # WALK-LOG journey 7: "Harry Potter Marathon" got a road race.
  test "a marathon of films is not a road race – an ambiguous word alone is no picture" do
    assert Cover.terms(build("Harry Potter Marathon", "Harry Potter marathon at mine")) == []

    # Words that say what it is still count ("films" – a film picture).
    terms = Cover.terms(build("Harry Potter Marathon", "All eight films back to back"))
    assert terms != []
    refute "marathon" in terms

    # Inside a phrase the table knows, the word still counts.
    assert Cover.terms(build("Thursday run club", "")) == ["run club"]
  end

  test "taco night offers tacos" do
    assert "taco" in Cover.terms(build("Taco Night", "Taco night at my place, Saturday October 10 at 7pm. Bring a topping or a drink!"))
  end

  test "a word matches in either number, both ways" do
    assert Cover.terms(build("Tacos on the roof", "")) == ["taco"]
    assert Cover.terms(build("Drink after work", "")) == ["drinks"]
    assert Cover.terms(build("Cookie swap", "")) == ["cookies"]
    assert Cover.terms(build("Office parties", "")) == ["party"]
    assert Cover.terms(build("Game night", "")) == ["game night"]
  end

  test "the new food and drink occasions are recognised" do
    for {title, term} <- [
          {"Sushi Friday", "sushi"},
          {"Dumpling making", "dumplings"},
          {"Margarita Monday", "margarita"},
          {"Ramen crawl", "ramen"},
          {"Ice cream social", "ice cream"},
          {"Hot pot at ours", "hot pot"}
        ] do
      assert term in Cover.terms(build(title, "")), "#{title} should search #{term}"
    end
  end

  test "short words are never cut down, and nothing unrecognised is searched" do
    assert Cover.forms("bus") == ["bus"]
    assert Cover.forms("chess") == ["chess"]
    assert Cover.terms(build("The usual", "Thursday thing with Ana + Bo")) == []
  end

  test "a stock photo is served at the size a wide screen needs" do
    small = "https://images.pexels.com/photos/13179883/pexels-photo-13179883.jpeg?auto=compress&cs=tinysrgb&h=650&w=940"
    sharp = Cover.sharp(small)
    assert URI.decode_query(URI.parse(sharp).query)["dpr"] == "2"
    assert Cover.sharp(sharp) == sharp
    assert Cover.sharp("https://mimi.test/files/prompt-uploads/1/a.jpg") == "https://mimi.test/files/prompt-uploads/1/a.jpg"
    assert Autogenesis.Motif.cover_for(%{cover_image: small}) == sharp
    assert Autogenesis.Motif.cover_for(%{cover_image: ""}) == nil
  end

  test "the platform never picks a cover itself – no planner, no job, nothing queued at create" do
    refute function_exported?(Cover, :plan, 1)
    refute Code.ensure_loaded?(Autogenesis.Workers.CoverRunner)
    refute File.read!("lib/autogenesis/ai.ex") =~ "CoverRunner"
    refute function_exported?(Autogenesis.Archetype, :cover_register, 1)
  end
end
