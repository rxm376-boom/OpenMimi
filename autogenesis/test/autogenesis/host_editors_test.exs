defmodule Autogenesis.HostEditorsTest do
  @moduledoc """
  CRUD-PLAN §4D — the host editor's contract: which list a block writes,
  which columns a host may touch, and what an edit does to the rows. Plus the
  write itself against real storage, both page-state and collection-backed,
  and the renderer's mirror of the column table.
  """
  use ExUnit.Case

  alias Autogenesis.{Collections, HostEditors, Repo, Sandbox}

  defp agenda(extra \\ %{}),
    do: Map.merge(%{"type" => "Agenda", "nid" => "n1", "data_source" => "$state.blocks", "date_field" => "at", "title" => "what"}, extra)

  defp page(node, state \\ %{"blocks" => []}, extra \\ %{}) do
    Map.merge(
      %{"state" => state, "screens" => %{"home" => %{"type" => "Page", "children" => [node]}}},
      extra
    )
  end

  describe "plan/4" do
    test "columns come from the node's own props" do
      assert Enum.map(HostEditors.columns(agenda()), & &1["key"]) == ["what", "at", "subtitle"]
    end

    test "an add writes only allowed columns" do
      assert {:ok, plan} = HostEditors.plan(page(agenda()), agenda(), "add", %{"fields" => %{"what" => "Doors", "at" => "2026-10-01T19:00"}})
      assert plan.key == "blocks" and plan.collection == false
      assert {:error, _} = HostEditors.plan(page(agenda()), agenda(), "add", %{"fields" => %{"what" => "x", "secret" => "y"}})
    end

    test "refuses a derived source, a nested path and a non-host-editor block" do
      derived = page(agenda(), %{}, %{"derived_keys" => %{"blocks" => %{"from" => "array_sort"}}})
      assert {:error, _} = HostEditors.plan(derived, agenda(), "add", %{"fields" => %{"what" => "x"}})

      nested = agenda(%{"data_source" => "$state.plan.blocks"})
      assert {:error, _} = HostEditors.plan(page(nested), nested, "add", %{"fields" => %{"what" => "x"}})

      list = %{"type" => "List", "nid" => "n2", "data_source" => "$state.blocks"}
      assert {:error, _} = HostEditors.plan(page(list), list, "add", %{"fields" => %{"title" => "x"}})
    end

    test "a value that looks like a binding is stored as text" do
      {:ok, plan} = HostEditors.plan(page(agenda()), agenda(), "add", %{"fields" => %{"what" => "$context.caller_id"}})
      {:ok, [row]} = HostEditors.apply_to_list([], plan)
      assert row["what"] == "$context.caller_id"
    end

    test "collection-backed when the page queries a collection of that name" do
      ast = page(agenda(), %{}, %{"actions" => %{"load" => %{"type" => "collection_query", "collection" => "blocks", "target" => "blocks"}}})
      assert {:ok, %{collection: true}} = HostEditors.plan(ast, agenda(), "remove", %{"id" => "r1"})
    end
  end

  describe "apply_to_list/2" do
    test "add, update and remove by id; update of a missing row says so" do
      node = %{"type" => "Checklist", "nid" => "c", "data_source" => "$state.todos"}
      ast = page(node, %{"todos" => []})
      {:ok, add} = HostEditors.plan(ast, node, "add", %{"fields" => %{"label" => "Ice"}})
      {:ok, [row]} = HostEditors.apply_to_list([], add)
      assert row["label"] == "Ice" and row["done"] == false and is_binary(row["id"])

      {:ok, upd} = HostEditors.plan(ast, node, "update", %{"id" => row["id"], "fields" => %{"label" => "Ice, lots"}})
      assert {:ok, [%{"label" => "Ice, lots", "done" => false}]} = HostEditors.apply_to_list([row], upd)

      {:ok, gone} = HostEditors.plan(ast, node, "update", %{"id" => "nope", "fields" => %{"label" => "x"}})
      assert {:error, _} = HostEditors.apply_to_list([row], gone)

      {:ok, rm} = HostEditors.plan(ast, node, "remove", %{"id" => row["id"]})
      assert {:ok, []} = HostEditors.apply_to_list([row], rm)
    end

    test "SlotBoard rows arrive open, under the node's own column names" do
      node = %{"type" => "SlotBoard", "nid" => "s", "data_source" => "$state.slots", "label_key" => "when", "available_key" => "free"}
      {:ok, plan} = HostEditors.plan(page(node, %{"slots" => []}), node, "add", %{"fields" => %{"when" => "Sat 10am"}})
      assert {:ok, [%{"when" => "Sat 10am", "free" => true}]} = HostEditors.apply_to_list([], plan)
    end

    test "DatePoll candidates are a scalar list: add once, remove by value, no update" do
      node = %{"type" => "DatePoll", "nid" => "d", "collection" => "date_votes", "options" => "$state.candidate_dates"}
      ast = page(node, %{"candidate_dates" => ["2026-10-01"]})
      {:ok, add} = HostEditors.plan(ast, node, "add", %{"fields" => %{"value" => "2026-10-08"}})
      assert {:ok, ["2026-10-01", "2026-10-08"]} = HostEditors.apply_to_list(["2026-10-01"], add)
      assert {:ok, ["2026-10-01"]} = HostEditors.apply_to_list(["2026-10-01"], %{add | fields: %{"value" => "2026-10-01"}})

      {:ok, rm} = HostEditors.plan(ast, node, "remove", %{"value" => "2026-10-01"})
      assert {:ok, []} = HostEditors.apply_to_list(["2026-10-01"], rm)
      assert {:error, _} = HostEditors.plan(ast, node, "update", %{"value" => "2026-10-01", "fields" => %{"value" => "x"}})
    end
  end

  describe "the renderer's mirror" do
    @dart "../autogenesis_frontend/lib/renderer/ast_renderer.dart"

    # Parse `kHostListColumns` out of the Dart source: one line per type,
    # tuples of ('prop' | null, 'default', 'kind', 'Label').
    defp dart_table do
      src = Autogenesis.SourceText.read!(@dart)
      [_, body] = Regex.run(~r/kHostListColumns = \{\n(.*?)\n\};/s, src)

      for line <- String.split(body, "\n"), [_, type, tuples] <- [Regex.run(~r/^\s*'(\w+)': \[(.*)\],\s*$/, line)], into: %{} do
        cols =
          for [_, prop, default, kind, _label] <- Regex.scan(~r/\((null|'\w+'), '(\w+)', '(\w+)', '([^']+)'\)/, tuples) do
            {if(prop == "null", do: nil, else: String.trim(prop, "'")), default, kind}
          end

        {type, cols}
      end
    end

    test "kHostListColumns names the same columns as @policies" do
      dart = dart_table()
      assert Enum.sort(Map.keys(dart)) == Enum.sort(HostEditors.types())

      for type <- HostEditors.types() do
        # A node with no column props resolves every column to its default.
        elixir = HostEditors.columns(%{"type" => type}) |> Enum.map(&{&1["key"], &1["kind"]})
        assert Enum.map(dart[type], fn {_p, d, k} -> {d, k} end) == elixir, "#{type} columns drifted"
      end
    end

    test "negative control: the parser sees a drifted table" do
      src = Autogenesis.SourceText.read!(@dart)
      assert src =~ "'Checklist': [(null, 'label', 'text', 'Item')],"
      refute Map.get(dart_table(), "Checklist") == [{nil, "title", "text"}]
    end
  end

  describe "write/5 against storage" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "hosteditors-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "wedding",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id
        })

      %{build: build, owner: owner}
    end

    test "a page-state list is written and returned", %{build: b} do
      node = %{"type" => "Checklist", "nid" => "c", "data_source" => "$state.todos"}
      ast = page(node, %{"todos" => []})
      {:ok, plan} = HostEditors.plan(ast, node, "add", %{"fields" => %{"label" => "Chairs"}})
      assert {:ok, %{"todos" => [%{"label" => "Chairs"}]}} = HostEditors.write(b.id, ast, "internal", plan, nil)
    end

    test "a collection-backed list is written as rows and mirrored into state", %{build: b, owner: o} do
      ast = page(agenda(), %{}, %{"actions" => %{"load" => %{"type" => "collection_query", "collection" => "blocks", "target" => "blocks"}}})
      {:ok, plan} = HostEditors.plan(ast, agenda(), "add", %{"fields" => %{"what" => "Speeches"}})
      assert {:ok, %{"blocks" => [%{"what" => "Speeches"} = row]}} = HostEditors.write(b.id, ast, "internal", plan, o.id)
      assert [%{"what" => "Speeches"}] = Collections.list(b.id, "blocks")

      {:ok, rm} = HostEditors.plan(ast, agenda(), "remove", %{"id" => row["id"]})
      assert {:ok, %{"blocks" => []}} = HostEditors.write(b.id, ast, "internal", rm, o.id)
    end
  end
end
