defmodule Autogenesis.DateMacroTest do
  @moduledoc """
  THE DATE MACRO GRAMMAR, AND THE SLOT EACH FORM IS LIVE IN.

  The forms were always documented. WHERE they work was taught three times in
  hand-typed prose against three separate implementations — SeedDates (seed),
  ActionExecutor.resolve_action_value (action values, and derived match/where,
  which go through the same function) and the renderers' path resolvers
  (bindings) — and the copies disagreed. DATA MODELING taught that "$today" in
  an action slot stays a literal, which stopped being true when bare "$today"
  became a runtime token; StateBindingValidator's error message told the model
  a derived spec could not read it while the carve-out five lines above
  deliberately permitted exactly that.

  `SeedDates.grammar/0` is now the one table, rendered into the prompt. These
  tests drive every cell of it against the real code, so the table cannot drift
  from the thing it describes — which is the whole point of moving a contract
  out of prose.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor
  alias Autogenesis.SeedDates
  alias Autogenesis.StateBindingValidator

  # A macro is LIVE in a slot when the value that comes out is not the macro.
  defp seed_result(macro), do: SeedDates.expand(%{"d" => macro}) |> Map.get("d")

  defp action_result(macro) do
    {state, _} =
      ActionExecutor.execute(
        %{"type" => "array_add", "target" => "rows", "value_source" => %{"d" => macro}},
        %{"rows" => []},
        %{"caller_id" => "u1"}
      )

    state["rows"] |> List.first() |> Map.get("d")
  end

  # A derived array_filter whose match_value is the macro, over one row whose
  # field holds the macro's own LITERAL TEXT. Dead → literal equals literal and
  # the row survives; live → the macro resolved to a date, which does not equal
  # the literal, and the key comes back empty. Written this way on purpose: it
  # tests RESOLUTION rather than a date comparison, so it reads the same for
  # "$now" (an instant nothing can predict) as for "$today".
  defp derived_live?(macro) do
    ast = %{
      "derived_keys" => %{
        "hits" => %{
          "from" => "array_filter",
          "source" => "rows",
          "match_key" => "d",
          "match_value" => macro
        }
      }
    }

    {state, _} =
      ActionExecutor.execute(
        %{"type" => "update_state", "target" => "touched", "value_source" => "1"},
        %{"rows" => [%{"id" => "r1", "d" => macro}]},
        %{"caller_id" => "u1", "ast" => ast}
      )

    state["hits"] == []
  end

  # The platform's answer for a binding is the validator: a build carrying a
  # dead macro in the tree is rejected before anyone can see it swallowed.
  # Matched on the SEED-MACRO error specifically — asserting on "any error
  # mentioning the macro" would pass for the wrong reason the day an unrelated
  # check learns to mention it.
  @macro_error_phrases [
    "appears OUTSIDE an action value slot",
    "is a SEED-TIME date macro used at runtime"
  ]

  defp binding_rejected?(macro) do
    ast = %{
      "state" => %{"n" => 0},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [%{"type" => "Text", "content" => macro}]
        }
      }
    }

    errors =
      case StateBindingValidator.validate(ast) do
        {:error, list} -> list
        _ -> []
      end

    Enum.any?(errors, fn e ->
      String.contains?(e, macro) and Enum.any?(@macro_error_phrases, &String.contains?(e, &1))
    end)
  end

  describe "every cell of the published table is what the code does" do
    for row <- Autogenesis.SeedDates.grammar() do
      @row row

      test "#{row.macro}: SEED" do
        expanded = seed_result(@row.macro)

        if @row.seed do
          refute expanded == @row.macro, "#{@row.macro} did not expand in seed state"
        else
          assert expanded == @row.macro
        end
      end

      test "#{row.macro}: ACTION value slot" do
        got = action_result(@row.macro)

        if @row.action do
          refute got == @row.macro, "#{@row.macro} stayed a literal in an action value"
        else
          assert got == @row.macro,
                 "#{@row.macro} resolved in an action value — the table says it does not"
        end
      end

      test "#{row.macro}: DERIVED match_value" do
        assert derived_live?(@row.macro) == @row.derived
      end

      test "#{row.macro}: UI BINDING" do
        # The table's BINDING column is "may a binding read this"; the
        # validator's job is the opposite, so the two are inverses.
        assert binding_rejected?(@row.macro) == not @row.binding
      end
    end
  end

  # $EVENT_DATE — the anchor that was missing. A run of show is not measured
  # from when someone opens the page: doors at 7:30 means 7:30 on the DAY. With
  # only $today to reach for, NINE of the fourteen corpus templates with a
  # schedule baked it as "$today+21d@19:00", three weeks from first open and a
  # different day from the one the organizer picked.
  describe "$event_date" do
    @day ~D[2026-11-20]

    test "it anchors on the event, not on today" do
      assert SeedDates.expand("$event_date", @day) == "2026-11-20"
      assert SeedDates.expand("$event_date@19:30", @day) == "2026-11-20T19:30:00"
    end

    test "offsets go both ways — a trip forwards, a run-up backwards" do
      assert SeedDates.expand("$event_date+2d", @day) == "2026-11-22"
      assert SeedDates.expand("$event_date+1d@00:45", @day) == "2026-11-21T00:45:00"
      assert SeedDates.expand("$event_date-14d@18:00", @day) == "2026-11-06T18:00:00"
    end

    test "no anchor degrades to today — never a literal token left on screen" do
      today = Date.to_iso8601(Date.utc_today())

      assert SeedDates.expand("$event_date", nil) == today
      assert SeedDates.expand("$event_date@19:30", nil) == today <> "T19:30:00"
    end

    test "it recurses like the rest of the family" do
      assert SeedDates.expand(%{"plan" => [%{"at" => "$event_date@19:00"}]}, @day) ==
               %{"plan" => [%{"at" => "2026-11-20T19:00:00"}]}
    end

    test "a near-miss passes through rather than corrupting a value" do
      assert SeedDates.expand("$event_date@99", @day) == "$event_date@99"
      assert SeedDates.expand("$event_dates_are_fun", @day) == "$event_dates_are_fun"
    end

    test "it is SEED-ONLY in every form, bare included — unlike bare $today" do
      # The anchor is a fact about the BUILD and an action runs against state,
      # so there is no clause for it anywhere else and never will be.
      for macro <- ["$event_date", "$event_date@19:00", "$event_date-1d"] do
        assert action_result(macro) == macro
      end

      row = Enum.find(SeedDates.grammar(), &(&1.macro == "$event_date"))
      assert row.seed
      refute row.action
      refute row.derived
      refute row.binding
    end

    test "a build carrying one outside the seed maps is rejected, with the reason" do
      ast = %{
        "state" => %{"n" => 0},
        "screens" => %{"h" => %{"type" => "Page", "children" => [
          %{"type" => "Text", "content" => "$event_date@19:00"}]}}
      }

      {:error, errs} = StateBindingValidator.validate(ast)
      msg = Enum.find(errs, &String.contains?(&1, "$event_date"))

      assert msg =~ "SEED-TIME"
      assert msg =~ "$context.event.date"
    end
  end

  describe "the grammar and the table are the same grammar" do
    test "every published form is one expand/1 recognises" do
      for %{macro: macro} <- SeedDates.grammar() do
        assert SeedDates.macro?(macro), "#{macro} is published but not recognised"
      end
    end

    test "a literal is never touched" do
      assert seed_result("2026-06-12") == "2026-06-12"
      assert seed_result("$5 off") == "$5 off"
      refute SeedDates.macro?("$todayish")
    end

    test "the rendered block carries every form and both verdicts" do
      block = SeedDates.grammar_block()

      for %{macro: macro} <- SeedDates.grammar() do
        assert String.contains?(block, macro)
      end

      assert String.contains?(block, "NO")
      assert String.contains?(block, "yes")
    end
  end
end
