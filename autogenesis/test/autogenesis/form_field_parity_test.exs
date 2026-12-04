defmodule Autogenesis.FormFieldParityTest do
  @moduledoc """
  FORM FIELD TYPES ARE NOT ONE SET, AND THE DIFFERENCE IS SILENT.

  CollectionForm, FormCard and ContactCapture share one mapping in the renderer
  (`_cfInputType`); the plain Form has its own chain, which is smaller. Both
  families fall back to a one-line text box for a type they do not recognise,
  so a wrong type never errors — it renders and submits a string.

  The doctrine got this wrong twice from opposite directions: first "the SAME
  set as CollectionForm", then "CollectionForm's set PLUS stepper and
  multiselect, the two it does not have" — while listing `place` for a family
  that has never handled it. Both readings came from prose rather than from the
  renderer, which is the whole argument for a table.

  So this test reads BOTH Dart switches and holds them against
  `ComponentReference.form_field_types/0`. If the renderer learns a type and
  the table does not, the builder is never offered it; if the table claims one
  the renderer lacks, every build using it ships a text box.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ComponentReference

  @dart_renderer Path.expand(
                   "../../../autogenesis_frontend/lib/renderer/ast_renderer.dart",
                   __DIR__
                 )

  # Aliases the table publishes for each family, minus the ones it documents as
  # the DEFAULT branch (those are deliberately absent from the switch).
  # Looked up by KEY, not by name. Matching the label with String.contains?
  # picked the CollectionForm family for "Form" — the first draft of this test
  # did exactly that and reported the Form chain as a mismatch, which is the
  # argument for running a guard rather than reading it.
  defp published(key, defaults) do
    ComponentReference.form_field_types()
    |> Enum.find(fn {k, _label, _rows} -> k == key end)
    |> elem(2)
    |> Enum.flat_map(fn {aliases, _input} -> aliases end)
    |> Kernel.--(defaults)
    |> Enum.sort()
  end

  test "the table names both families and nothing else" do
    keys = ComponentReference.form_field_types() |> Enum.map(&elem(&1, 0))
    assert Enum.sort(keys) == [:cf, :form]

    labels = ComponentReference.form_field_types() |> Enum.map(&elem(&1, 1))
    assert Enum.any?(labels, &String.contains?(&1, "CollectionForm"))
    assert Enum.any?(labels, &(&1 == "Form"))
  end

  test "a family's aliases are unique within it" do
    for {_key, label, rows} <- ComponentReference.form_field_types() do
      aliases = Enum.flat_map(rows, fn {a, _} -> a end)
      assert aliases == Enum.uniq(aliases), "#{label} lists an alias twice"
    end
  end

  if File.exists?(@dart_renderer) do
    @renderer_src Autogenesis.SourceText.read!(@dart_renderer)

    # _cfInputType is a switch; _form is an if/else chain on `type ==`.
    defp cf_labels do
      src = @renderer_src
      i = :binary.match(src, "String _cfInputType(String type) {") |> elem(0)
      region = binary_part(src, i, min(2_000, byte_size(src) - i))

      Regex.scan(~r/case '([a-z_]+)':/, region)
      |> Enum.map(fn [_, t] -> t end)
      |> Enum.uniq()
      |> Enum.sort()
    end

    defp form_labels do
      src = @renderer_src
      i = :binary.match(src, "Widget _form(BuildContext context) {") |> elem(0)
      rest = binary_part(src, i, byte_size(src) - i)
      # The next top-level Widget def ends this one.
      len =
        case :binary.match(binary_part(rest, 10, byte_size(rest) - 10), "\n  Widget ") do
          {at, _} -> at + 10
          :nomatch -> byte_size(rest)
        end

      Regex.scan(~r/type == '([a-z_]+)'/, binary_part(rest, 0, len))
      |> Enum.map(fn [_, t] -> t end)
      |> Enum.uniq()
      |> Enum.sort()
    end

    test "the scans still find something — the renderer's shape may have moved" do
      assert length(cf_labels()) > 5
      assert length(form_labels()) > 5
    end

    test "CollectionForm / FormCard / ContactCapture: the table IS the switch" do
      assert published(:cf, ~w(text email)) == cf_labels()
    end

    test "Form: the table IS the chain" do
      assert published(:form, ~w(text)) == form_labels()
    end

    test "the families really do differ, in both directions" do
      cf = cf_labels()
      form = form_labels()

      # The trap the doctrine used to teach: place is Form's alone.
      assert "place" in form
      refute "place" in cf

      # And these are the CollectionForm family's alone.
      for t <- ~w(stepper multiselect reference boolean) do
        assert t in cf
        refute t in form, "#{t} is claimed for Form but the renderer does not handle it"
      end
    end

    test "text is the DEFAULT branch in both, never a case" do
      refute "text" in cf_labels()
      refute "text" in form_labels()
      refute "email" in cf_labels()
    end
  end

  test "the rendered block carries every alias" do
    block = ComponentReference.form_field_block()

    for {_key, _label, rows} <- ComponentReference.form_field_types(),
        {aliases, _input} <- rows,
        a <- aliases do
      assert String.contains?(block, a), "#{a} is not in the rendered block"
    end
  end
end
