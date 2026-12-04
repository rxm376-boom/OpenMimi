defmodule Autogenesis.SeedStripTest do
  @moduledoc """
  THE PREVIEW IS THE DEMO; THE CLONE IS THE EVENT.

  One seed map has been serving both since before the pivot, when they wanted
  the same thing — a clone WAS a demo, and the fake rows were the tutorial.
  Post-pivot a clone is somebody's event, shared within minutes, and `move-day`
  is the case that proves the cost: all eight of its jobs ship claimed, by five
  people who do not exist, so the one thing that page is for reads as solved.

  The two paths diverging is the whole feature, so it is asserted directly —
  `materialize_ast` (the clone) against `Vibes.expand_ast` (the preview), on
  the real exemplar. Everything else here pins the rules that decide WHAT gets
  taken, because "does this list contain people" is a guess and a wrong guess
  deletes an author's scaffolding.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.SeedStrip
  alias Autogenesis.Templates

  defp ast_of(slug), do: Templates.get_by_slug(slug)["ast"]

  defp rows(ast, key), do: ast |> Map.fetch!("state") |> Map.fetch!(key)

  defp values(ast, key, field), do: ast |> rows(key) |> Enum.map(&Map.get(&1, field))

  # A page with a one-per-row claim list: the job is skeleton, who took it is not.
  defp claimed_ast do
    %{
      "state" => %{
        "jobs" => [
          %{"id" => "j1", "title" => "Pick up the van", "claimed_by" => "sam", "claimed_by_name" => "Sam"},
          %{"id" => "j2", "title" => "Cancel the internet", "claimed_by" => "", "claimed_by_name" => ""}
        ]
      },
      "claims" => %{
        "source" => "jobs",
        "item" => "title",
        "holder" => "claimed_by_name",
        "holder_key" => "claimed_by"
      }
    }
  end

  # A page whose own write path CREATES rows stamped with the caller: every row
  # on it exists because a person did something.
  defp authored_ast do
    %{
      "state" => %{
        "arrivals" => [
          %{"id" => "priya", "name" => "Priya", "arriving" => "$today+2d@16:00"},
          %{"id" => "sam", "name" => "Sam", "arriving" => "$today+2d@18:00"}
        ],
        "kit" => [%{"id" => "k1", "item" => "Stove"}]
      },
      "actions" => %{
        "set_my_times" => %{
          "type" => "array_upsert",
          "target" => "arrivals",
          "match_key" => "id",
          "match_value" => "$context.caller_id",
          "value_source" => %{"id" => "$context.caller_id", "name" => "$context.caller_name"}
        }
      }
    }
  end

  describe "the claims pointer" do
    test "blanks the holder and its identity field, and keeps the job" do
      stripped = SeedStrip.repair(claimed_ast())

      assert values(stripped, "jobs", "claimed_by") == ["", ""]
      assert values(stripped, "jobs", "claimed_by_name") == ["", ""]
      assert values(stripped, "jobs", "title") == ["Pick up the van", "Cancel the internet"]
    end

    test "the plan names exactly what it will touch" do
      assert SeedStrip.plan(claimed_ast()) == %{
               blank: %{"jobs" => ["claimed_by", "claimed_by_name"]},
               drop: %{},
               empty: []
             }
    end

    test "a quota fills list empties — it is participation in its entirety" do
      ast = %{
        "state" => %{
          "courses" => [%{"id" => "c1", "label" => "Pudding", "needed" => 2}],
          "dishes" => [%{"id" => "d1", "course_id" => "c1", "name" => "Priya"}]
        },
        "claims" => %{
          "source" => "courses",
          "item" => "label",
          "needed" => "needed",
          "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name"}
        }
      }

      stripped = SeedStrip.repair(ast)

      assert rows(stripped, "dishes") == []
      assert length(rows(stripped, "courses")) == 1
    end
  end

  describe "authored rows" do
    test "drop, because the row only exists because a person acted" do
      stripped = SeedStrip.repair(authored_ast())

      assert rows(stripped, "arrivals") == []
      assert length(rows(stripped, "kit")) == 1
    end

    test "a row nobody has authored yet survives" do
      ast = put_in(authored_ast(), ["state", "arrivals"], [%{"id" => "", "name" => ""}])

      assert length(rows(SeedStrip.repair(ast), "arrivals")) == 1
    end

    test "the caller's own field is found inside a nested branch" do
      ast = %{
        "state" => %{"log" => [%{"id" => "l1", "user_id" => "seed-maya", "minutes" => 40}]},
        "actions" => %{
          "log_it" => %{
            "type" => "sequence",
            "steps" => [
              %{
                "type" => "conditional",
                "condition" => "$local.for == \"buddy\"",
                "on_true" => [
                  %{
                    "type" => "array_push",
                    "target" => "log",
                    "value_source" => %{"id" => "$generate_id", "user_id" => "$context.caller_id"}
                  }
                ]
              }
            ]
          }
        }
      }

      assert rows(SeedStrip.repair(ast), "log") == []
    end
  end

  describe "blank vs drop" do
    # The case that decides it. `leaving-do` declares own_field "claimed_by" on
    # its JOBS — dropping every row that names a person would delete the jobs
    # themselves, silently, on the exemplar that exists to demonstrate
    # per-person commitments.
    test "an own_field blanks the field and never drops the row" do
      ast = ast_of("leaving-do")
      plan = SeedStrip.plan(ast)

      refute Map.has_key?(plan.drop, "jobs")
      assert Map.has_key?(plan.blank, "jobs")

      stripped = SeedStrip.repair(ast)
      assert length(rows(stripped, "jobs")) == length(rows(ast, "jobs"))
      assert values(stripped, "jobs", "title") == values(ast, "jobs", "title")
    end

    test "an update stamping the caller blanks the field, not the row it addresses" do
      ast = %{
        "state" => %{"seats" => [%{"id" => "s1", "table" => "1", "sitter" => "Priya"}]},
        "actions" => %{
          "take_seat" => %{
            "type" => "array_update",
            "target" => "seats",
            "match_key" => "id",
            "match_value" => "$context.caller_id",
            "update_payload" => %{"sitter" => "$context.caller_id"}
          }
        }
      }

      stripped = SeedStrip.repair(ast)

      # The match names WHICH row on an update, not whose — blanking "id" here
      # would leave a row nothing can address.
      assert values(stripped, "seats", "id") == ["s1"]
      assert values(stripped, "seats", "sitter") == [""]
    end

    test "the reserved stamps are blanked with no evidence needed" do
      ast = %{"state" => %{"notes" => [%{"id" => "n1", "created_by" => "sam", "body" => "Hi"}]}}
      stripped = SeedStrip.repair(ast)

      assert values(stripped, "notes", "created_by") == [""]
      assert values(stripped, "notes", "body") == ["Hi"]
    end
  end

  describe "demo_rows" do
    test "empties a declared list, which nothing else can name" do
      ast = %{"state" => %{"squad" => [%{"id" => "s1", "name" => "Tom"}]}, "demo_rows" => ["squad"]}

      assert SeedStrip.plan(ast).empty == ["squad"]
      assert rows(SeedStrip.repair(ast), "squad") == []
    end

    test "a key that names no seeded list is a typo, not a contract" do
      ast = %{"state" => %{"squad" => [%{"id" => "s1"}]}, "demo_rows" => ["sqaud"]}

      assert SeedStrip.plan(ast).empty == []
    end

    test "match-day declares it, because the host types those names in by hand" do
      ast = ast_of("match-day")

      assert "squad" in (Map.get(ast, "demo_rows") || []),
             "match-day's squad is seeded with 17 invented players and no write path " <>
               "stamps them, so the only honest way to keep the preview lively is to " <>
               "declare them"

      assert rows(SeedStrip.repair(ast), "squad") == []
    end
  end

  describe "what it refuses to do" do
    # This test's whole point is that the report fires, so its warning is
    # captured rather than printed into a green suite run.
    @tag :capture_log
    test "a name in a field nothing declares is REPORTED, never stripped" do
      ast = %{"state" => %{"squad" => [%{"id" => "s1", "name" => "Tom Whelan"}]}}

      assert SeedStrip.suspects(ast) == [%{key: "squad", field: "name", sample: "Tom Whelan"}]
      assert rows(SeedStrip.repair(ast), "squad") == rows(ast, "squad")
    end

    test "a declaration takes a list out of the report" do
      ast = %{"state" => %{"squad" => [%{"name" => "Tom"}]}, "demo_rows" => ["squad"]}

      assert SeedStrip.suspects(ast) == []
    end

    test "an ordinary list of things is not people" do
      ast = %{
        "state" => %{
          "services" => [%{"id" => "s1", "name" => "Deep clean"}],
          "habits" => [%{"id" => "h1", "name" => "Morning run"}]
        }
      }

      assert SeedStrip.suspects(ast) == []
    end

    test "malformed and empty shapes pass through untouched" do
      assert SeedStrip.repair("nope") == "nope"
      assert SeedStrip.repair(%{"screens" => %{}}) == %{"screens" => %{}}
      assert SeedStrip.repair(%{"state" => %{"n" => 3}}) == %{"state" => %{"n" => 3}}
      assert SeedStrip.repair(%{"state" => %{"tags" => ["a"]}}) == %{"state" => %{"tags" => ["a"]}}
    end
  end

  describe "the two paths" do
    test "a clone of move-day is unclaimed, and its preview is not" do
      template = Templates.get_by_slug("move-day")

      clone = Templates.materialize_ast(template["ast"])
      preview = Autogenesis.Vibes.expand_ast(template["ast"])

      assert Enum.all?(values(clone, "jobs", "claimed_by"), &(&1 == "")),
             "a clone is somebody's event: nothing may arrive pre-claimed"

      assert "sam" in values(preview, "jobs", "claimed_by"),
             "the preview is the demo, and a page of empty states sells nothing"

      assert length(rows(clone, "jobs")) == length(rows(preview, "jobs")),
             "the jobs are SKELETON — the whole value of the template"
    end

    test "the strip is idempotent, like every other repair" do
      once = SeedStrip.repair(ast_of("camping-weekend"))

      assert SeedStrip.repair(once) == once
    end
  end
end
