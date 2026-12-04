defmodule Autogenesis.ManagedListRepair do
  @moduledoc """
  `"manage": true` on a collection-backed List/Table synthesizes the whole CRUD
  loop — the read-side sibling of what CollectionForm already does for saves.

  ## The problem

  `CollectionForm` is the best-designed thing in the catalog: *"OMIT
  submit_action ENTIRELY. With `collection` set, the platform wires the save
  itself."* One node, no actions, nothing to get wrong. It has no counterpart on
  the read side, so a managed list still costs the model a List + a Form + a
  Modal + three actions + the staging tap that loads a row into the form. Six
  interdependent pieces, and every one of them is a validator surface:
  `integrity` for dangling action refs and cross-screen modals, `state_binding`
  for the draft keys, `required_props` for the form fields, `interaction` for
  the row affordance. `AstIntegrityValidator.check_dead_staging_taps/1` exists
  *because* models write staging taps that nothing reads.

  It is also why owner and member see different apps. Edit Mode gives the OWNER
  row add/edit/delete over any collection with no AST at all, so a build that
  forgot to author CRUD looks complete to the person who made it and is a dead
  end for everyone else. Synthesizing the loop INTO the tree fixes that as a
  side effect: the affordances are ordinary nodes and ordinary actions, so
  `host_only` / `owner_only` / `open_to` authorize them like anything else.

  ## What it synthesizes

  For `{"type":"List","collection":"tasks","manage":true,"template":{...}}`:

    * `data_source` (if absent) — `$state.tasks`, so CollectionHydrationRepair
      then adds the load query
    * `edit_tasks` — stages the tapped row into `$local.tasks_record`
    * `delete_tasks` — `collection_delete` with `own_only`, behind a confirm
    * row `actions:[]` entries wired to both
    * a `CollectionForm` sibling bound to `record: "$local.tasks_record"` with
      `collection` set, so its save self-wires through CollectionFormRepair and
      one form serves both add and edit

  Nothing here is a modal. A form rendered under its list needs no open/close
  state, no `opens_modal` id, and no cross-screen reference — the three things
  the integrity validator most often rejects. The author can still wrap it.

  ## Field inference

  The form's fields come from the row template's own `$item.<field>` reads: the
  fields a row DISPLAYS are the fields worth editing, and using them keeps the
  form and the row in step by construction. Server-owned columns (`id`,
  `created_at`, `created_by`) are never editable.

  IDEMPOTENT: keyed on the synthesized action ids being absent, which stops
  being true after the first pass. An author-written action of the same name
  always wins — this only ever fills gaps.
  """

  require Logger

  # Never editable: the executor stamps these and a form must not fight it.
  @server_owned ~w(id created_at created_by updated_at)

  @doc "Entry point for AstRepair.repair_all/1."
  def repair(ast) when is_map(ast) do
    managed = collect_managed(ast)

    if managed == [] do
      ast
    else
      Logger.info(
        "[ast_repair] managed_list_repair wiring CRUD for #{inspect(Enum.map(managed, & &1.collection))}"
      )

      Enum.reduce(managed, ast, &wire_one/2)
    end
  rescue
    e ->
      Logger.error("[ast_repair] managed_list_repair failed: #{inspect(e)}")
      ast
  end

  def repair(other), do: other

  # ---- discovery ----

  defp collect_managed(ast) do
    ast
    |> render_roots()
    |> Enum.flat_map(&scan/1)
    |> Enum.uniq_by(& &1.collection)
  end

  defp render_roots(ast) do
    case Map.get(ast, "screens") do
      s when is_map(s) -> Map.values(s)
      _ -> if is_map(ast["ui"]), do: [ast["ui"]], else: []
    end
  end

  defp scan(node) when is_map(node) do
    self =
      if node["type"] in ~w(List Table) and node["manage"] == true and
           is_binary(node["collection"]) and node["collection"] != "" do
        [
          %{
            collection: node["collection"],
            iterator: iterator_of(node),
            fields: infer_fields(node)
          }
        ]
      else
        []
      end

    self ++ Enum.flat_map(Map.values(node), &scan/1)
  end

  defp scan(list) when is_list(list), do: Enum.flat_map(list, &scan/1)
  defp scan(_), do: []

  defp iterator_of(node) do
    case Map.get(node, "iterator") do
      it when is_binary(it) and it != "" -> it
      _ -> "item"
    end
  end

  # The fields the ROW shows, in the order it shows them. A Table names them
  # outright in `columns`; a List reveals them through its template's bindings.
  defp infer_fields(%{"type" => "Table"} = node) do
    (node["columns"] || [])
    |> Enum.filter(&is_map/1)
    |> Enum.map(&(&1["key"] || &1["field"]))
    |> Enum.filter(&(is_binary(&1) and &1 not in @server_owned))
    |> Enum.uniq()
  end

  defp infer_fields(node) do
    it = iterator_of(node)
    re = ~r/\$(?:item|#{Regex.escape(it)})\.([a-zA-Z_][A-Za-z0-9_]*)/

    node
    |> Map.get("template")
    |> Jason.encode!()
    |> then(&Regex.scan(re, &1))
    |> Enum.map(fn [_, f] -> f end)
    |> Enum.reject(&(&1 in @server_owned))
    |> Enum.uniq()
  rescue
    _ -> []
  end

  # ---- synthesis ----

  defp wire_one(%{collection: c, fields: fields}, ast) do
    fields = writable_fields(ast, c, fields)
    edit_id = "edit_#{c}"
    delete_id = "delete_#{c}"
    record_key = "#{c}_record"

    ast
    |> put_action_new(edit_id, stage_action(record_key))
    |> put_action_new(delete_id, delete_action(c))
    |> map_managed_nodes(c, &default_data_source/1)
    |> map_managed_nodes(c, &attach_row_actions(&1, edit_id, delete_id))
    |> ensure_form(c, record_key, fields)
    |> put_schema_new(c, fields)
  end

  # The fields an AUTHOR-WRITTEN form on this collection submits. A hand-rolled
  # CollectionForm is the collection's real WRITE side — materialization turns
  # it into a collection_upsert carrying every one of its field keys — while
  # infer_fields/1 only sees what a row DISPLAYS. Inferring the schema from the
  # display side alone published a shape the app's own form contradicted, and
  # CollectionShapeValidator then rejected the writes (job-hunt: a 7-field form
  # against a 4-field inferred schema, three errors, no way to satisfy both).
  defp author_form_fields(ast, collection) do
    ast
    |> render_roots()
    |> Enum.flat_map(&form_fields(&1, collection))
    |> Enum.uniq()
  end

  defp form_fields(node, collection) when is_map(node) do
    self =
      if node["type"] in ~w(CollectionForm FormCard Form) and node["collection"] == collection do
        (node["fields"] || [])
        |> Enum.filter(&is_map/1)
        |> Enum.map(&{&1["key"], &1["type"]})
        |> Enum.filter(fn {k, _t} -> is_binary(k) and k not in @server_owned end)
      else
        []
      end

    self ++ Enum.flat_map(Map.values(node), &form_fields(&1, collection))
  end

  defp form_fields(list, collection) when is_list(list),
    do: Enum.flat_map(list, &form_fields(&1, collection))

  defp form_fields(_, _), do: []

  # A form field's declared input type, where it maps cleanly onto the schema
  # vocabulary. Otherwise fall back to the name-based guess — types are
  # advisory (the validator checks NAMES), so a miss costs nothing.
  defp declared_type("number"), do: "number"
  defp declared_type("date"), do: "date"
  defp declared_type("datetime"), do: "datetime"
  defp declared_type("toggle"), do: "boolean"
  defp declared_type("checkbox"), do: "boolean"
  defp declared_type("photo"), do: "image"
  defp declared_type(_), do: nil

  # Publish the inferred shape as the collection's declared schema (top-level
  # "schemas" — the contract CollectionShapeValidator enforces). A managed
  # collection can't drift BY CONSTRUCTION while it stays managed — the form
  # is derived from the row — but the common trajectory is "start managed,
  # then an evolve adds a bespoke hand-written action against the same
  # collection", and THAT action was unprotected because nothing had ever
  # declared the shape. Publishing here closes the seam: the same field list
  # this module derives for the form becomes the referent later hand-written
  # ops are checked against. Mirrors AstMacros.put_schema for the collections
  # macro. put_new twice over: an author-declared schema always wins, and a
  # re-run never overwrites.
  #
  # Types are ADVISORY (the validator checks field NAMES; types inform future
  # consumers), inferred from the only signal a row template offers — the
  # field name. The renderer's own CollectionForm defaults untyped fields to
  # text the same way (_cfType), so this can't disagree with the form.
  defp put_schema_new(ast, collection, fields) do
    from_rows =
      fields
      |> Enum.filter(&is_binary/1)
      |> Enum.into(%{}, fn f -> {f, schema_type(f)} end)

    # The author's own form widens the shape; its declared input type wins over
    # the name-based guess for the fields it names.
    from_form =
      ast
      |> author_form_fields(collection)
      |> Enum.into(%{}, fn {k, t} -> {k, declared_type(t) || schema_type(k)} end)

    declared = Map.merge(from_rows, from_form)

    if map_size(declared) == 0 do
      ast
    else
      schemas = if is_map(ast["schemas"]), do: ast["schemas"], else: %{}
      Map.put(ast, "schemas", Map.put_new(schemas, collection, %{"fields" => declared}))
    end
  end

  # A synthesized form field, TYPED where the name is an unambiguous signal —
  # the renderer defaults untyped fields to a text input, which turns an
  # image_url field into a box the user is expected to paste a CDN link into.
  # "photo" synthesizes the upload picker; number/toggle/date reuse the same
  # name heuristics the schema declaration already trusts. Ambiguous names
  # stay untyped (text) — a wrong guess here is worse than a plain input.
  defp field_spec(field, declared) do
    base = %{"key" => field, "label" => humanize(field)}

    case (declared && schema_form_type(declared)) || form_field_type(field) do
      nil -> base
      type -> Map.put(base, "type", type)
    end
  end

  # WHAT THE FORM WRITES (MANUAL-LIFECYCLE-AUDIT F98, Journey 75). A kit
  # list shows its rows through two derivations – `low` (stock at or under
  # the threshold) and `im_grabbing` (this viewer's own pledge) – and the
  # form built from the row offered both as fields to type into, while the
  # threshold `reorder_at` opened a date-and-time picker. A field a derived
  # key ADDS to the row is the page's own reading, never stored, so it is
  # never a form field. A schema the page declares for the collection is
  # the contract: its fields are the form's, typed as it says; only without
  # one does the name guess the type.
  defp writable_fields(ast, collection, shown) do
    derived = derived_row_fields(ast)

    case declared_schema(ast, collection) do
      declared when map_size(declared) > 0 ->
        kept = Enum.filter(shown, &Map.has_key?(declared, &1))
        kept ++ (declared |> Map.keys() |> Enum.sort() |> Enum.reject(&(&1 in kept or &1 in @server_owned)))

      _ ->
        Enum.reject(shown, &(&1 in derived))
    end
  end

  defp declared_schema(ast, collection) do
    case get_in(ast, ["schemas", collection, "fields"]) do
      %{} = f -> f
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # Every field a derivation writes onto a row: row_compute's `fields`, and
  # the `as` an annotate or lookup names.
  defp derived_row_fields(ast) do
    case ast["derived_keys"] do
      %{} = dk ->
        Enum.flat_map(Map.values(dk), fn
          %{"from" => "row_compute", "fields" => %{} = f} -> Map.keys(f)
          %{"as" => as} when is_binary(as) -> [as]
          _ -> []
        end)

      _ ->
        []
    end
  end

  defp schema_form_type("number"), do: "number"
  defp schema_form_type("boolean"), do: "toggle"
  defp schema_form_type("date"), do: "date"
  defp schema_form_type("datetime"), do: "datetime"
  defp schema_form_type("image"), do: "photo"
  defp schema_form_type(_), do: nil

  @photo_fields ~w(image image_url photo photo_url picture picture_url img img_url thumbnail thumbnail_url cover cover_url avatar_url)

  defp form_field_type(field) do
    cond do
      field in @photo_fields ->
        "photo"

      true ->
        case schema_type(field) do
          "number" -> "number"
          "boolean" -> "toggle"
          "date" -> "date"
          # "datetime" was untyped while the form families stopped at "date",
          # because a date-only picker TRUNCATES a timestamp. They carry a real
          # datetime field now, so a *_at column gets a date+time picker with
          # nothing declared — which is the whole "add a stop to the plan" case.
          "datetime" -> "datetime"
          # "text" stays untyped: text IS the default.
          _ -> nil
        end
    end
  end

  defp schema_type(field) do
    cond do
      field in @photo_fields -> "image"
      String.ends_with?(field, "_at") -> "datetime"
      String.ends_with?(field, "_date") or field == "date" -> "date"
      String.ends_with?(field, ["_seconds", "_minutes", "_days", "_count"]) -> "number"
      field in ~w(amount price qty quantity points count total cost balance rating score) -> "number"
      String.starts_with?(field, ["is_", "has_"]) -> "boolean"
      field in ~w(done paid active pinned hidden completed checked confirmed) -> "boolean"
      true -> "text"
    end
  end

  # `collection` already names the data; making the author repeat it as
  # `data_source` is the kind of plumbing this module exists to remove.
  # CollectionHydrationRepair then adds the load query for that key.
  defp default_data_source(node) do
    case Map.get(node, "data_source") do
      s when is_binary(s) and s != "" -> node
      _ -> Map.put(node, "data_source", "$state." <> node["collection"])
    end
  end

  defp put_action_new(ast, id, action) do
    actions = Map.get(ast, "actions") || %{}
    Map.put(ast, "actions", Map.put_new(actions, id, action))
  end

  # Stage the tapped row into a $local draft the form reads. $local, not $state:
  # which record I am editing is MY view, not shared data — two people managing
  # the same list must not fight over one draft.
  defp stage_action(record_key) do
    %{
      "type" => "set_local_fields",
      "fields" => %{record_key => "$action_payload"}
    }
  end

  # own_only so a collaborator can only remove their own row; the owner is a
  # superuser through the same flag, so no second action is needed.
  defp delete_action(collection) do
    %{
      "type" => "collection_delete",
      "collection" => collection,
      "match_key" => "id",
      "match_value" => "$action_payload",
      "own_only" => true
    }
  end

  defp attach_row_actions(node, edit_id, delete_id) do
    case Map.get(node, "template") do
      %{"type" => "ListRow"} = row ->
        existing = if is_list(row["actions"]), do: row["actions"], else: []
        it = iterator_of(node)

        wanted =
          [
            %{
              "action_id" => edit_id,
              "action_payload" => "$#{it}",
              "icon" => "edit",
              "label" => "Edit"
            },
            %{
              "action_id" => delete_id,
              "action_payload" => "$#{it}.id",
              "icon" => "trash",
              "label" => "Delete",
              "tone" => "danger",
              "own_only" => true,
              "confirm" => %{
                "title" => "Delete this?",
                "message" => "This can't be undone.",
                "confirm_label" => "Delete"
              }
            }
          ]
          |> Enum.reject(fn a -> Enum.any?(existing, &(&1["action_id"] == a["action_id"])) end)

        Map.put(node, "template", Map.put(row, "actions", existing ++ wanted))

      _ ->
        # A Table routes row edits through its own edit_action_id, and any other
        # row shape is the author's composition — don't restructure it.
        node
    end
  end

  # ONE CollectionForm serves add and edit: with `record` bound to the staged
  # draft it edits, with the draft empty it adds. Its save is NOT written here —
  # CollectionFormRepair wires the upsert from `collection`, which is the whole
  # point of that component.
  defp ensure_form(ast, collection, record_key, fields) do
    if form_present?(ast, collection) or fields == [] do
      ast
    else
      declared = declared_schema(ast, collection)

      form = %{
        "type" => "CollectionForm",
        "collection" => collection,
        "record" => "$local.#{record_key}",
        "reset_on_submit" => true,
        "fields" => Enum.map(fields, &field_spec(&1, declared[&1]))
      }

      map_render_roots(ast, &insert_after_managed(&1, collection, form))
    end
  end

  defp form_present?(ast, collection) do
    ast
    |> render_roots()
    |> Enum.any?(&has_form?(&1, collection))
  end

  defp has_form?(node, collection) when is_map(node) do
    (node["type"] in ~w(CollectionForm FormCard Form) and node["collection"] == collection) or
      Enum.any?(Map.values(node), &has_form?(&1, collection))
  end

  defp has_form?(list, collection) when is_list(list),
    do: Enum.any?(list, &has_form?(&1, collection))

  defp has_form?(_, _), do: false

  # Place the form immediately after the list it manages, inside the same
  # children list — so it reads as part of that section rather than drifting to
  # the bottom of the screen.
  defp insert_after_managed(node, collection, form) when is_map(node) do
    case Map.get(node, "children") do
      children when is_list(children) ->
        new_children =
          Enum.flat_map(children, fn child ->
            if managed_for?(child, collection), do: [child, form], else: [child]
          end)

        Map.put(node, "children", new_children)

      _ ->
        node
    end
  end

  defp insert_after_managed(node, _c, _f), do: node

  defp managed_for?(node, collection) when is_map(node),
    do: node["type"] in ~w(List Table) and node["manage"] == true and node["collection"] == collection

  defp managed_for?(_, _), do: false

  # ---- traversal ----

  defp map_render_roots(ast, fun) do
    case Map.get(ast, "screens") do
      s when is_map(s) ->
        Map.put(ast, "screens", Map.new(s, fn {k, v} -> {k, deep_map(v, fun)} end))

      _ ->
        if is_map(ast["ui"]), do: Map.put(ast, "ui", deep_map(ast["ui"], fun)), else: ast
    end
  end

  defp map_managed_nodes(ast, collection, fun) do
    map_render_roots(ast, fn node ->
      if managed_for?(node, collection), do: fun.(node), else: node
    end)
  end

  defp deep_map(node, fun) when is_map(node),
    do: node |> fun.() |> Map.new(fn {k, v} -> {k, deep_map(v, fun)} end)

  defp deep_map(list, fun) when is_list(list), do: Enum.map(list, &deep_map(&1, fun))
  defp deep_map(other, _fun), do: other

  defp humanize(field) do
    field
    |> String.replace("_", " ")
    |> String.split(" ")
    |> Enum.map(&String.capitalize/1)
    |> Enum.join(" ")
  end
end
