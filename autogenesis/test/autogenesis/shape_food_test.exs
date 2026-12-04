defmodule Autogenesis.ShapeFoodTest do
  @moduledoc """
  A component's own type is not something a person wrote.

  `Shape`'s food test is `String.contains?`, not a word match, so every page
  holding a ProgressBar contained "bar" and every page holding a WeatherCard
  contained "eat" — both @food_words. A gathering with a progress bar, an
  RSVP and no bring list was therefore told "food is in the air and there's
  nothing to claim yet" about a page with no food on it. Fourteen templates
  in the corpus had their food verdict decided by a component name.
  """
  use ExUnit.Case, async: true

  defp page(kids), do: %{"screens" => %{"home" => %{"type" => "Page", "children" => kids}}}

  defp bring_list_proposed?(ast, prompt) do
    build = %{
      id: 0,
      title: "An event",
      prompt: prompt,
      raw_code: Jason.encode!(ast),
      cost_per_person: nil,
      lifecycle: "dated",
      archetype: "gathering"
    }

    %{counts: %{going: 0}, open_questions: [], archetype: "gathering"}
    |> Autogenesis.Shape.watch(build, Date.utc_today())
    |> Enum.any?(&(&1.id == "shape:add:bring_list"))
  end

  defp with_rsvp(extra), do: page([%{"type" => "Rsvp", "nid" => "r"} | extra])

  test "a progress bar is not food" do
    refute bring_list_proposed?(with_rsvp([%{"type" => "ProgressBar", "nid" => "p"}]), "")
  end

  test "a weather card is not food" do
    refute bring_list_proposed?(with_rsvp([%{"type" => "WeatherCard", "nid" => "w"}]), "")
  end

  test "a seating chart is not food" do
    refute bring_list_proposed?(with_rsvp([%{"type" => "SeatingChart", "nid" => "s"}]), "")
  end

  test "actual copy still counts" do
    assert bring_list_proposed?(
             with_rsvp([%{"type" => "Text", "nid" => "t", "content" => "Bring a dish to share"}]),
             ""
           )
  end

  test "the event's own prompt still counts" do
    assert bring_list_proposed?(with_rsvp([]), "a potluck for the street")
  end

  test "a nid is not copy either" do
    refute bring_list_proposed?(
             with_rsvp([%{"type" => "Text", "nid" => "barbecue_1", "content" => "hello"}]),
             ""
           )
  end
end
