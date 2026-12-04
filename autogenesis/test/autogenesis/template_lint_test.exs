defmodule Autogenesis.TemplateLintTest do
  # THE TEMPLATE SWEEP (walk, Journeys 11–16): the whole corpus is held to
  # `Autogenesis.TemplateLint`, and each rule refuses the shape the walks saw.
  use ExUnit.Case, async: true

  alias Autogenesis.TemplateLint

  @dir Path.join(:code.priv_dir(:autogenesis), "templates")

  test "every template passes the sweep's guard" do
    failures =
      for path <- Path.wildcard(Path.join(@dir, "*.json")),
          errs = path |> File.read!() |> Jason.decode!() |> TemplateLint.check(),
          errs != [],
          do: {Path.basename(path), errs}

    assert failures == []
  end

  defp doc(children, extra \\ %{}) do
    %{"ast" => Map.merge(%{"state" => %{"place_line" => "The Foundry"}, "screens" => %{"home" => %{"type" => "Page", "children" => children}}}, extra)}
  end

  @editor %{"type" => "EditInline", "bind" => "$state.place_line", "value" => "$state.place_line", "visible_when" => "$context.is_owner"}

  test "a line shown to everyone and edited by the owner under it is refused, and passes once gated" do
    kv = %{"type" => "KeyValue", "items" => [%{"label" => "Where", "value" => "$state.place_line"}]}
    assert [msg] = TemplateLint.check(doc([kv, @editor]))
    assert msg =~ "doubled words"

    gated = put_in(kv, ["items", Access.at(0), "visible_when"], "!$context.is_owner")
    assert TemplateLint.check(doc([gated, @editor])) == []

    text = %{"type" => "Text", "content" => "$state.place_line"}
    assert [_] = TemplateLint.check(doc([text, @editor]))
    assert TemplateLint.check(doc([Map.put(text, "visible_when", "!$context.is_owner"), @editor])) == []
  end

  test "a Q&A box titled as its section is refused" do
    section = %{"type" => "Section", "title" => "Ask the host", "children" => [%{"type" => "QABox", "title" => "Ask the host"}]}
    assert [msg] = TemplateLint.check(doc([section]))
    assert msg =~ "Ask the host"
    assert TemplateLint.check(doc([put_in(section, ["children"], [%{"type" => "QABox"}])])) == []
  end

  test "a sentence about the cap shows only where there is one" do
    line = %{"type" => "Text", "content" => "The room has a cap. Once it's full, saying yes puts you on the waitlist."}
    assert [msg] = TemplateLint.check(doc([line]))
    assert msg =~ "capacity"
    assert TemplateLint.check(doc([Map.put(line, "visible_when", "$context.event.capacity")])) == []

    under = %{"type" => "Section", "visible_when" => "$context.event.capacity", "children" => [line]}
    assert TemplateLint.check(doc([under])) == []
  end

  test "a pulse key must be state or derived, and samples must be state keys" do
    assert [msg] = TemplateLint.check(doc([], %{"pulse" => "$state.places_filled slots taken"}))
    assert msg =~ "places_filled"

    assert TemplateLint.check(doc([], %{"pulse" => "$state.places_filled slots taken", "derived_keys" => %{"places_filled" => %{}}})) == []

    assert [_] = TemplateLint.check(Map.put(doc([]), "samples", ["meet_line"]))
    assert TemplateLint.check(Map.put(doc([]), "samples", ["place_line"])) == []
  end

  test "using a template clears its sample facts" do
    ast = %{"state" => %{"meet_line" => "The bandstand, Victoria Park", "pitch" => "Two hours"}}
    assert Autogenesis.Templates.clear_samples(ast, ["meet_line"])["state"] == %{"meet_line" => "", "pitch" => "Two hours"}
    assert Autogenesis.Templates.clear_samples(ast, nil) == ast
  end
end
