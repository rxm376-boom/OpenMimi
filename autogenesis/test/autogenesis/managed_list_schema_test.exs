defmodule Autogenesis.ManagedListSchemaTest do
  @moduledoc """
  ManagedListRepair publishes a managed collection's declared shape (top-level
  "schemas"), and it used to infer that shape from the ROW TEMPLATE alone — the
  fields a row displays.

  That is the read side. The write side is the form: materialization turns a
  CollectionForm into a collection_upsert carrying every one of its field keys.
  When an author hand-wrote a richer form than the row shows, the platform
  published a shape the app's own form contradicted, and CollectionShapeValidator
  rejected the writes — job-hunt, whose 7-field form met a 4-field inferred
  schema and produced three unsatisfiable errors.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{CollectionShapeValidator, ManagedListRepair}

  defp ast(children) do
    %{
      "initial_screen" => "home",
      "screens" => %{"home" => %{"type" => "Page", "children" => children}}
    }
  end

  defp managed_list do
    %{
      "type" => "List",
      "collection" => "applications",
      "manage" => true,
      "iterator" => "a",
      "template" => %{
        "type" => "ListRow",
        "title" => "$a.role",
        "subtitle" => "$a.company",
        "trailing" => "$a.status"
      }
    }
  end

  defp author_form do
    %{
      "type" => "CollectionForm",
      "collection" => "applications",
      "record" => "$local.applications_record",
      "fields" => [
        %{"key" => "company", "label" => "Company", "type" => "text"},
        %{"key" => "role", "label" => "Role", "type" => "text"},
        %{"key" => "status", "label" => "Status", "type" => "text"},
        %{"key" => "next_step_on", "label" => "Next step", "type" => "date"},
        %{"key" => "notes", "label" => "Notes", "type" => "textarea"}
      ]
    }
  end

  test "an author's form widens the inferred shape" do
    out = ManagedListRepair.repair(ast([managed_list(), author_form()]))
    fields = get_in(out, ["schemas", "applications", "fields"])

    for f <- ~w(company role status next_step_on notes) do
      assert Map.has_key?(fields, f), "#{f} is written by the app's own form but not declared"
    end

    # The form's declared input type beats the name-based guess.
    assert fields["next_step_on"] == "date"
  end

  test "the widened shape accepts the write the form actually performs" do
    out = ManagedListRepair.repair(ast([managed_list(), author_form()]))

    upsert = %{
      "type" => "collection_upsert",
      "collection" => "applications",
      "match_key" => "id",
      "match_value" => "$action_payload.id",
      "value_source" =>
        Map.new(~w(company role status next_step_on notes), &{&1, "$action_payload.#{&1}"})
    }

    with_write = Map.put(out, "actions", %{"save_applications" => upsert})

    assert CollectionShapeValidator.validate(with_write) == :ok
  end

  test "with no author form the shape is still the row's own fields" do
    out = ManagedListRepair.repair(ast([managed_list()]))
    fields = get_in(out, ["schemas", "applications", "fields"])

    assert Map.keys(fields) |> Enum.sort() == ~w(company role status)
  end

  test "an author-declared schema still wins outright" do
    declared = %{"fields" => %{"company" => "text"}}

    out =
      ast([managed_list(), author_form()])
      |> Map.put("schemas", %{"applications" => declared})
      |> ManagedListRepair.repair()

    assert get_in(out, ["schemas", "applications"]) == declared
  end
end
