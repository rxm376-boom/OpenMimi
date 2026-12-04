defmodule Autogenesis.FormatterArgsTest do
  @moduledoc """
  THE ARGUMENT HALF OF THE FORMATTER CONTRACT.

  The formatter NAMES have been a table read by both the prompt and the
  validator since the pipe was closed. The ARGUMENTS were never anywhere:
  `Formatters.apply/2` splits the spec on ":" and hands each formatter its own
  args, and each one falls back to a default for anything it does not
  recognise. So `date:full` renders a medium date, `duration:h` reads seconds,
  `percent:two` rounds to zero places — and every check in the pipeline passed,
  because every check only ever read the name before the colon.

  These pin the table, its agreement with the other name list, and the
  deliberately narrow shape of the check.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ComponentReference
  alias Autogenesis.UiExpressionValidator

  describe "the tables agree with each other" do
    test "every formatter name has an argument entry" do
      documented = ComponentReference.formatter_args() |> Enum.map(fn {n, _, _} -> n end)

      # `relative` and the two count aliases share an entry with the name they
      # alias — the table documents FORMATTERS, not spellings.
      aliases = ~w(relative array_count length)

      missing = ComponentReference.formatter_names() -- (documented ++ aliases)
      assert missing == [], "formatters with no argument entry: #{inspect(missing)}"
    end

    test "the argument tables only name real formatters" do
      names = ComponentReference.formatter_names()

      for {name, _} <- ComponentReference.formatter_enum_args() do
        assert name in names, "#{name} has an argument rule but is not a formatter"
      end

      for {name, _} <- ComponentReference.formatter_int_args() do
        assert name in names, "#{name} has an argument rule but is not a formatter"
      end
    end

    # Two hand-kept Elixir copies of one closed menu, in modules that never
    # referred to each other. Neither is wrong today; nothing said so.
    test "the validator's menu is the reference's menu" do
      assert Enum.sort(UiExpressionValidator.formatters()) ==
               Enum.sort(ComponentReference.formatter_names())
    end

    test "the rendered block names every formatter that takes an argument" do
      block = ComponentReference.formatter_arg_block()

      for {name, shape, _note} <- ComponentReference.formatter_args(), shape != "(none)" do
        assert String.contains?(block, name), "#{name}'s arguments are not in the prompt block"
      end
    end
  end

  # A binding lives in a string prop on a UI node; the validator walks the
  # screens' roots. This is the smallest tree that reaches the check.
  defp ast(binding) do
    %{
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [%{"type" => "Text", "content" => binding}]
        }
      }
    }
  end

  defp errors(binding) do
    case UiExpressionValidator.validate(ast(binding)) do
      :ok -> []
      {:error, list} -> list
    end
  end

  describe "an argument the formatter does not know" do
    test "a date style that does not exist" do
      assert [msg] = errors("$item.due | date:full")
      assert msg =~ "date:full"
      assert msg =~ "short / medium / long / time / weekday / weekday_date"
    end

    test "a duration unit that does not exist" do
      assert [msg] = errors("$item.secs | duration:h")
      assert msg =~ "s / m"
    end

    test "a count that is not a number" do
      assert [msg] = errors("$state.ratio | percent:two")
      assert msg =~ "whole number"
    end

    test "truncate's character count, same rule" do
      assert [_] = errors("$state.note | truncate:120px")
    end

    test "pluralize with one half — every count would print the singular" do
      assert [msg] = errors("$state.n | pluralize:dish")
      assert msg =~ "BOTH halves"
    end

    test "currency's decimals, which sit in the SECOND argument" do
      assert [_] = errors("$state.total | currency:USD:zero")
    end
  end

  describe "what it must never touch" do
    test "every legal argument the corpus actually uses" do
      for binding <- [
            "$item.due | date:medium",
            "$item.due | date:short",
            "$item.at | date:time",
            "$state.total | currency",
            "$state.total | currency:EUR",
            "$state.value | currency:USD:0",
            "$state.ratio | percent:0",
            "$state.avg | round:1",
            "$state.n | number",
            "$state.n | pluralize:day:days",
            "$state.secs | duration",
            "$item.secs | duration:m",
            "$state.going | count",
            "$item.at | relative_time"
          ] do
        assert errors(binding) == [], "flagged a legal binding: #{binding}"
      end
    end

    # "long" renders exactly as medium. It is not taught any more, but 57
    # corpus bindings use it and every one of them renders correctly today —
    # rejecting it would be inventing a defect out of a synonym.
    test "date:long stays legal" do
      assert errors("$item.due | date:long") == []
    end

    # The inline spelling: the renderer formats the embedded path and prints
    # the rest as text, so what follows the argument is not an argument. An
    # earlier draft of this check read it as one and rejected fifteen correct
    # bindings.
    test "prose after a legitimate pipe is prose" do
      assert errors("$sh.start | date:time · $sh.hours h") == []
      assert errors("$item.price | currency · $item.stock in stock") == []
      assert errors("Home | Away") == []
    end
  end

  # ══ WHICH DAY, NOT WHICH DATE ══════════════════════════════════════════
  #
  # The menu was short | medium | time, so a rota could only ever print
  # "Sep 10, 2026" when the question every reader was actually asking is "who
  # has Thursday" — a conversion done in the reader's head, on every row, every
  # week. An event platform whose two scheduling primitives are a DatePoll and
  # a weekly AvailabilityGrid has no business being unable to print a weekday.
  describe "the weekday styles" do
    test "both are accepted" do
      assert errors("$item.shift_on | date:weekday") == []
      assert errors("$item.shift_on | date:weekday_date") == []
    end

    test "the doctrine teaches them where the model will look" do
      block = ComponentReference.formatter_arg_block()
      assert block =~ "date:weekday "
      assert block =~ "date:weekday_date "
      assert block =~ "Thursday"
    end
  end

  # THE HALF THAT IS EASY TO FORGET. A style the validator accepts and the
  # renderer does not know is worse than one it rejects: nothing errors, and
  # the value silently renders as a medium date. Read the real switch.
  @date_switch Path.expand(
                 "../../../autogenesis_frontend/lib/renderer/state_resolver.dart",
                 __DIR__
               )

  if File.exists?(@date_switch) do
    @resolver_src Autogenesis.SourceText.read!(@date_switch)

    test "every taught date style is a case in the renderer's own switch" do
      # String.split/slice, not binary_part: this file is full of en dashes and
      # middots, and a byte slice can land mid-character — which makes the
      # region invalid UTF-8 and the Regex raise instead of report.
      [_, tail] = String.split(@resolver_src, "static String _date(dynamic v, String style)", parts: 2)
      region = String.slice(tail, 0, 1_400)

      cases =
        Regex.scan(~r/case '([a-z_]+)':/, region)
        |> Enum.map(fn [_, c] -> c end)
        |> MapSet.new()

      for style <- ComponentReference.formatter_enum_args()["date"] do
        assert MapSet.member?(cases, style),
               "date:#{style} is taught but the renderer has no case for it — it would " <>
                 "silently render as a medium date"
      end
    end
  end
end
