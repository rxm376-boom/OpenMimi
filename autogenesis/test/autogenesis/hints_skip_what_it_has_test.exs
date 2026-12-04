defmodule Autogenesis.HintsSkipWhatItHasTest do
  @moduledoc """
  WALK-LOG journey 7: the edit box suggested "Add a photo wall for after" and
  "Add a photo gallery" on an event whose page already takes photos. Every
  hint – the platform's candidates and the model's stored chips – is checked
  against what the event has.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.SuggestionCandidates, as: S

  defp page(children, extra \\ %{}),
    do: Map.merge(%{"screens" => %{"home" => %{"type" => "Page", "children" => children}}}, extra)

  @hints [
    "Add a photo wall for after",
    "Add a photo gallery",
    "Add a day-of schedule",
    "Add a bring list guests can claim",
    "Let guests bring a plus-one",
    "Add a guestbook",
    "Remind everyone the night before"
  ]

  test "an event that takes photos is not offered a photo wall – the platform's drop counts" do
    out = S.drop_covered(@hints, page([]), photo_drop: true)
    refute "Add a photo wall for after" in out
    refute "Add a photo gallery" in out
    assert "Add a day-of schedule" in out
  end

  test "with the photo drop off and no gallery, photos are still worth offering" do
    out = S.drop_covered(@hints, page([]), photo_drop: false)
    assert "Add a photo wall for after" in out
    # …but a page with its own gallery has one.
    out = S.drop_covered(@hints, page([%{"type" => "PhotoGallery"}]), photo_drop: false)
    refute "Add a photo gallery" in out
  end

  test "a schedule, a bring list and a guestbook on the page retire their hints" do
    ast =
      page(
        [%{"type" => "Section", "children" => [%{"type" => "Agenda"}, %{"type" => "Guestbook"}]}],
        %{"claims" => %{"source" => "bring", "holder" => "who"}}
      )

    out = S.drop_covered(@hints, ast, photo_drop: false)
    refute "Add a day-of schedule" in out
    refute "Add a bring list guests can claim" in out
    refute "Add a guestbook" in out
    # "bring" alone is not a bring list.
    assert "Let guests bring a plus-one" in out
    assert "Remind everyone the night before" in out
  end
end
