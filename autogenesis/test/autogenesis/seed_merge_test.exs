defmodule Autogenesis.SeedMergeTest do
  @moduledoc """
  DATA-PLAN §1. The mount used to be `Map.merge(seed_state, stored)` and it
  persisted what it merged, so the FIRST mount froze every seeded value for the
  life of the event: an evolve could redesign the whole page and could not add
  one course to the potluck.

  These cases are written as the questions a host would ask, because that is
  what the merge is for. The two that matter most are the pair at the top of
  "a declaration that changed": the new course lands AND every claim survives.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.SeedMerge

  # The real potluck shape: `courses` is the skeleton (a quota declaration),
  # `dishes` is the participation list the claims pointer fills.
  defp courses do
    [
      %{"id" => "mains", "label" => "Mains", "needed" => 2},
      %{"id" => "sides", "label" => "Sides", "needed" => 4},
      %{"id" => "desserts", "label" => "Desserts", "needed" => 3}
    ]
  end

  defp seed, do: %{"courses" => courses(), "dishes" => [], "note" => "Bring a dish"}

  defp base(seed), do: SeedMerge.baseline(seed, seed)

  defp dishes do
    [
      %{"id" => "d1", "course_id" => "mains", "name" => "Ana", "user_id" => 11},
      %{"id" => "d2", "course_id" => "sides", "name" => "Bo", "user_id" => 12}
    ]
  end

  defp ids(rows), do: Enum.map(rows, & &1["id"])

  describe "a declaration that has not changed" do
    test "the live event wins, exactly as it did before any of this existed" do
      live = %{seed() | "dishes" => dishes()}

      assert SeedMerge.merge(base(seed()), seed(), seed(), live) ==
               Map.merge(seed(), live)
    end

    test "an accumulating list is untouched by construction" do
      # Its declaration is [] and stays [], so it never even reaches a merge
      # rule. This is why the 65 accumulating lists in the corpus cannot be
      # harmed by this change.
      live = %{seed() | "dishes" => dishes()}
      assert SeedMerge.merge(base(seed()), seed(), seed(), live)["dishes"] == dishes()
    end

    test "with NO baseline recorded, every key falls through to the live value" do
      # Every event alive today, on its next mount.
      live = %{seed() | "dishes" => dishes(), "note" => "Bring a dish or a drink"}
      assert SeedMerge.merge(nil, seed(), seed(), live) == Map.merge(seed(), live)
    end
  end

  describe "a declaration that changed - adding to the skeleton" do
    setup do
      live = %{seed() | "dishes" => dishes()}
      veg = %{"id" => "veg", "label" => "Vegetarian mains", "needed" => 2}
      next = %{seed() | "courses" => List.insert_at(courses(), 1, veg)}
      %{live: live, next: next, out: SeedMerge.merge(base(seed()), next, next, live)}
    end

    test "the new course lands", %{out: out} do
      assert "veg" in ids(out["courses"])
    end

    test "it lands where it was declared, not at the bottom", %{out: out} do
      assert ids(out["courses"]) == ["mains", "veg", "sides", "desserts"]
    end

    test "every dish anyone brought survives", %{out: out} do
      assert out["dishes"] == dishes()
    end

    test "and every dish still points at a course that exists", %{out: out} do
      live_ids = ids(out["courses"])
      assert Enum.all?(out["dishes"], &(&1["course_id"] in live_ids))
    end

    test "an untouched quota on another course is not disturbed", %{out: out} do
      assert Enum.find(out["courses"], &(&1["id"] == "mains"))["needed"] == 2
    end
  end

  describe "a declaration that changed - editing and removing" do
    test "an edit lands on a row somebody has already claimed" do
      live = put_in_row(courses(), "sides", "taken_by", "Ana")

      next = %{
        seed()
        | "courses" =>
            Enum.map(courses(), fn
              %{"id" => "sides"} = r -> %{r | "label" => "Sides & salads", "needed" => 5}
              r -> r
            end)
      }

      row =
        SeedMerge.merge(base(seed()), next, next, %{seed() | "courses" => live})
        |> Map.fetch!("courses")
        |> Enum.find(&(&1["id"] == "sides"))

      assert row["label"] == "Sides & salads"
      assert row["needed"] == 5
      assert row["taken_by"] == "Ana", "the claim must outlive the edit"
    end

    test "a field the host edited on the page outranks the declaration" do
      live = put_in_row(courses(), "sides", "label", "Salads")

      next = %{
        seed()
        | "courses" =>
            Enum.map(courses(), fn
              %{"id" => "sides"} = r -> %{r | "label" => "Sides & salads", "needed" => 5}
              r -> r
            end)
      }

      row =
        SeedMerge.merge(base(seed()), next, next, %{seed() | "courses" => live})
        |> Map.fetch!("courses")
        |> Enum.find(&(&1["id"] == "sides"))

      assert row["label"] == "Salads", "the person's own words win"
      assert row["needed"] == 5, "but a field they never touched still updates"
    end

    test "a removed row that nobody touched goes" do
      next = %{seed() | "courses" => Enum.reject(courses(), &(&1["id"] == "desserts"))}
      out = SeedMerge.merge(base(seed()), next, next, seed())
      assert ids(out["courses"]) == ["mains", "sides"]
    end

    test "a removed row that somebody CLAIMED stays" do
      live = put_in_row(courses(), "desserts", "taken_by", "Ana")
      next = %{seed() | "courses" => Enum.reject(courses(), &(&1["id"] == "desserts"))}
      out = SeedMerge.merge(base(seed()), next, next, %{seed() | "courses" => live})

      assert "desserts" in ids(out["courses"]),
             "a row carrying somebody's participation outranks a tidy-up"

      assert Enum.find(out["courses"], &(&1["id"] == "desserts"))["taken_by"] == "Ana"
    end

    test "a row created on the page is never removed by a declaration" do
      live = courses() ++ [%{"id" => "made-here", "label" => "Cheese", "needed" => 1}]
      next = %{seed() | "courses" => Enum.take(courses(), 1)}
      out = SeedMerge.merge(base(seed()), next, next, %{seed() | "courses" => live})
      assert "made-here" in ids(out["courses"])
    end
  end

  describe "it refuses to guess" do
    test "rows without a stable id keep the live value whole" do
      rows = [%{"label" => "A"}]
      live = %{"k" => [%{"label" => "A", "brought_by" => "Ana"}]}
      next = %{"k" => rows ++ [%{"label" => "C"}]}
      assert SeedMerge.merge(SeedMerge.baseline(%{"k" => rows}, %{"k" => rows}), next, next, live) ==
               live
    end

    test "a shape change between a scalar and a list keeps the live value" do
      old = %{"k" => "a line of text"}
      live = %{"k" => "what the host typed"}
      next = %{"k" => courses()}
      assert SeedMerge.merge(SeedMerge.baseline(old, old), next, next, live) == live
    end

    test "an edited scalar keeps the event's value; an untouched one adopts" do
      old = %{"note" => "Bring a dish"}
      next = %{"note" => "Bring a dish or a drink"}

      assert SeedMerge.merge(SeedMerge.baseline(old, old), next, next, old)["note"] ==
               "Bring a dish or a drink"

      typed = %{"note" => "Bring whatever you like"}

      assert SeedMerge.merge(SeedMerge.baseline(old, old), next, next, typed)["note"] ==
               "Bring whatever you like"
    end
  end

  describe "the DATA CONTRACT the prompt states" do
    test "a key the declaration dropped keeps its rows" do
      old = Map.put(seed(), "gone", [])
      live = %{old | "gone" => dishes()}
      out = SeedMerge.merge(SeedMerge.baseline(old, old), seed(), seed(), live)

      assert out["gone"] == dishes(),
             "an evolve that stops displaying a key must not destroy it"
    end
  end

  describe "dates" do
    test "an unchanged macro does not read as an edit just because a day passed" do
      # The baseline keeps the RAW declaration, so `$today+3d` compares equal to
      # itself even though it expanded to different bytes on each mount.
      raw = %{"when" => "$today+3d"}
      applied_then = %{"when" => "2026-09-01T12:00:00Z"}
      applied_now = %{"when" => "2026-09-14T12:00:00Z"}
      live = %{"when" => "2026-09-01T12:00:00Z"}

      assert SeedMerge.merge(
               SeedMerge.baseline(raw, applied_then),
               raw,
               applied_now,
               live
             ) == live
    end
  end

  defp put_in_row(rows, id, field, value) do
    Enum.map(rows, fn
      %{"id" => ^id} = r -> Map.put(r, field, value)
      r -> r
    end)
  end
end
