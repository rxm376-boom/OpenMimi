defmodule Autogenesis.DatePollGuaranteeTest do
  @moduledoc """
  THE DATEPOLL GUARANTEE — a `tbd` page that can actually settle a date.

  `tbd` means the date is not decided, and the only instrument that decides
  one is DatePoll: its lock-in is a reserved channel event that writes the
  lifecycle through `Sandbox.set_lifecycle/3`. Nothing guaranteed a tbd page
  got one. `ast_repair.ex` mentions neither "tbd" nor "DatePoll",
  `ValidatorSuite.run/1` and `AstRepair.repair_all/1` both take only the AST
  so neither can see a lifecycle COLUMN, and `Shape`'s watcher only notices
  after publish — a desk card that starts another generation.

  And the hole was wider than "no DatePoll". The component has no built-in
  "add a date" (the doctrine says so and tells the builder to author one), and
  `options` binds a plain `$state` array with no Edit Mode CRUD behind it — so
  a poll whose page never authored the control welds the host to whatever days
  the model guessed. `reunion.json` shipped in exactly that state, with an
  empty-state promising "The organiser can put a few autumn weekends on the
  board". At zero candidates and no declared `empty` the renderer returns
  `SizedBox.shrink()`, so the page's most important block is blank space.

  Two gates, at the two layers that can see the two facts: the tree-visible
  half is a validator; "is this build tbd" lives where the lifecycle is
  already in hand, in `AI.finalize_ast/2`.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.DatePollValidator, as: V

  defp poll(extra \\ %{}) do
    Map.merge(
      %{"type" => "DatePoll", "collection" => "date_votes", "options" => "$state.candidate_dates"},
      extra
    )
  end

  defp page(node, state, actions) do
    %{
      "state" => state,
      "actions" => actions,
      "screens" => %{"home" => %{"children" => [node]}}
    }
  end

  defp adder(target \\ "candidate_dates") do
    %{
      "add_date" => %{
        "type" => "array_push",
        "target" => target,
        "value_source" => "$local.new_date",
        "owner_only" => true
      }
    }
  end

  describe "a poll the host can add to" do
    test "passes when the page authored the control" do
      assert V.validate(
               page(poll(), %{"candidate_dates" => ["2026-10-10"]}, adder())
             ) == :ok
    end

    test "a $state.-prefixed target counts as the same key" do
      assert V.validate(
               page(poll(), %{"candidate_dates" => ["2026-10-10"]}, adder("$state.candidate_dates"))
             ) == :ok
    end

    test "an add nested inside a conditional counts" do
      nested = %{
        "maybe_add" => %{
          "type" => "conditional",
          "on_true" => %{
            "type" => "array_push",
            "target" => "candidate_dates",
            "value_source" => "$local.new_date"
          }
        }
      }

      assert V.validate(page(poll(), %{"candidate_dates" => ["2026-10-10"]}, nested)) == :ok
    end
  end

  describe "the dead ends" do
    test "no add path at all is fine on a bare key — the platform host editor adds dates" do
      # CRUD-PLAN §4D closed the reunion defect at the platform: a bare
      # $state key is editable on the page by the hosts with nothing authored.
      assert V.validate(page(poll(), %{"candidate_dates" => ["2026-10-10"]}, %{})) == :ok
    end

    test "no add path on a list the host editor cannot reach still fails" do
      nested = poll(%{"options" => "$state.plan.dates"})

      assert {:error, errors} =
               V.validate(page(nested, %{"plan" => %{"dates" => ["2026-10-10"]}}, %{}))

      assert Enum.any?(errors, &String.contains?(&1, "nothing on this page adds a date"))

      derived =
        page(poll(), %{"candidate_dates" => ["2026-10-10"]}, %{})
        |> Map.put("derived_keys", %{"candidate_dates" => %{"from" => "array_sort"}})

      assert {:error, _} = V.validate(derived)
    end

    test "a page that can only REMOVE dates still cannot add one" do
      remove_only = %{
        "drop" => %{
          "type" => "array_remove",
          "target" => "candidate_dates",
          "match_value" => "$action_payload"
        }
      }

      nested = poll(%{"options" => "$state.plan.dates"})
      assert {:error, _} = V.validate(page(nested, %{"plan" => %{"dates" => ["a"]}}, remove_only))
    end

    test "inline options can never be added to" do
      assert {:error, errors} =
               V.validate(page(poll(%{"options" => ["2026-10-10"]}), %{}, adder()))

      assert Enum.any?(errors, &String.contains?(&1, "inline list"))
    end

    test "seeded empty with no empty state renders as nothing at all" do
      assert {:error, errors} =
               V.validate(page(poll(), %{"candidate_dates" => []}, adder()))

      assert Enum.any?(errors, &String.contains?(&1, "renders as nothing"))
    end

    test "seeded empty is fine once the node declares empty" do
      declared = poll(%{"empty" => %{"icon" => "calendar", "title" => "No dates yet"}})
      assert V.validate(page(declared, %{"candidate_dates" => []}, adder())) == :ok
    end
  end

  describe "it stays out of the way" do
    test "a page with no DatePoll is untouched" do
      assert V.validate(%{"screens" => %{"home" => %{"children" => []}}}) == :ok
    end

    test "a non-map is untouched" do
      assert V.validate(nil) == :ok
    end

    # The two CORPUS invariants this rule implies live in
    # template_corpus_test.exs, beside docs_on_disk/0 and the rest of the
    # corpus guards: every template passes the rule, and every template
    # declaring lifecycle tbd carries a DatePoll.
  end
end
