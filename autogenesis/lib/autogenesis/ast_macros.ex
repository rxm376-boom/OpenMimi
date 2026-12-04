defmodule Autogenesis.AstMacros do
  @moduledoc """
  Compact composites that expand into ordinary AST BEFORE validation/repair.

  The LLM can declare a top-level "collections" list — a few lines per
  collection — and this pass inflates each into the full CRUD feature it would
  otherwise hand-write hundreds of lines for: an on_mount query, a list/table/
  cards screen, an add+edit Form screen (one Form, prefilled for edit), and the
  add/save/delete/restore/open/edit actions, plus an array_find derived key for
  the edit prefill.

  TWO PRINCIPLES baked in:

    1. It standardizes the boring PLUMBING, never the look. Builds stay distinct
       via the theme, the "presentation" knob (table | cards | list), which
       fields/title/icon the author picks, and any bespoke screens/sections they
       add around the generated ones. The expansion output is plain, themeable
       AST — not one fixed design.

    2. Escape hatches everywhere: anything the author already defined with the
       same key (a screen, an action, a state key) is kept as-is (put_new), so
       they can override any generated piece or add their own screens. After
       expansion the "collections" key is removed.

  Expansion is a no-op when there's no "collections" key, so it's safe to run on
  both fresh builds and edits.
  """

  @doc "Expand the `collections` macro into full AST. No-op if absent."
  def expand(ast), do: ast |> expand_collections() |> Autogenesis.CollectionViews.expand()

  defp expand_collections(%{"collections" => specs} = ast) when is_list(specs) do
    expanded =
      specs
      |> Enum.filter(&valid_spec?/1)
      |> Enum.reduce(Map.delete(ast, "collections"), &expand_one/2)

    ensure_initial_screen(expanded, specs)
  end

  defp expand_collections(ast), do: ast

  defp valid_spec?(%{"name" => n, "fields" => f}) when is_binary(n) and is_list(f) and f != [], do: true
  defp valid_spec?(_), do: false

  defp expand_one(spec, ast) do
    name = spec["name"]
    fields = Enum.filter(spec["fields"], &is_map/1)

    ast
    |> put_state(name)
    |> put_schema(name, fields, Autogenesis.GuestNames.declared_names(spec))
    |> put_derived("editing_#{name}", editing_derived(name))
    |> add_on_mount("load_#{name}")
    |> put_action("load_#{name}", load_action(name, spec))
    |> put_action("view_#{name}", %{"type" => "navigate", "screen" => "#{name}_list"})
    |> put_action("open_new_#{name}", open_new_action(name))
    |> put_action("edit_#{name}", edit_action(name))
    |> put_action("save_#{name}", save_action(name, fields))
    |> put_action("delete_#{name}", delete_action(name, spec))
    |> put_action("bulk_delete_#{name}", bulk_delete_action(name, spec))
    |> put_action("restore_#{name}", restore_action(name))
    |> put_screen("#{name}_list", list_screen(name, spec, fields))
    |> put_screen("#{name}_form", form_screen(name, spec, fields))
  end

  # ====================================================================
  # MERGE HELPERS — author-provided keys always win (put_new).
  # ====================================================================
  defp put_state(ast, name) do
    state = Map.get(ast, "state", %{}) |> ensure_map()
    Map.put(ast, "state", Map.put_new(state, name, []))
  end

  defp put_derived(ast, key, spec) do
    d = Map.get(ast, "derived_keys", %{}) |> ensure_map()
    Map.put(ast, "derived_keys", Map.put_new(d, key, spec))
  end

  defp put_action(ast, id, action) do
    a = Map.get(ast, "actions", %{}) |> ensure_map()
    Map.put(ast, "actions", Map.put_new(a, id, action))
  end

  defp put_screen(ast, id, screen) do
    s = Map.get(ast, "screens", %{}) |> ensure_map()
    Map.put(ast, "screens", Map.put_new(s, id, screen))
  end

  defp add_on_mount(ast, id) do
    om = Map.get(ast, "on_mount", [])
    om = if is_list(om), do: om, else: []
    if id in om, do: ast, else: Map.put(ast, "on_mount", om ++ [id])
  end

  defp ensure_map(m) when is_map(m), do: m
  defp ensure_map(_), do: %{}

  defp ensure_initial_screen(ast, specs) do
    has? = is_binary(ast["initial_screen"]) and ast["initial_screen"] != ""

    if has? do
      ast
    else
      case Enum.find(specs, &valid_spec?/1) do
        %{"name" => name} -> Map.put(ast, "initial_screen", "#{name}_list")
        _ -> ast
      end
    end
  end

  # ====================================================================
  # DERIVED — the record currently being edited (for Form prefill).
  # ====================================================================
  defp editing_derived(name) do
    %{
      "from" => "array_find",
      "source" => name,
      "match_key" => "id",
      "match_value" => "$local.__edit_#{name}_id"
    }
  end

  # ====================================================================
  # ACTIONS
  # ====================================================================
  defp load_action(name, spec) do
    base = %{"type" => "collection_query", "collection" => name, "target" => name}

    case spec["sort"] do
      %{"by" => by} = s when is_binary(by) ->
        base |> Map.put("order_by", by) |> Map.put("order", s["order"] || "desc")

      _ ->
        base
    end
  end

  defp open_new_action(name) do
    %{
      "type" => "set_local_fields",
      "fields" => %{"__edit_#{name}_id" => ""},
      "then_navigate" => "#{name}_form"
    }
  end

  defp edit_action(name) do
    %{
      "type" => "set_local_fields",
      "fields" => %{"__edit_#{name}_id" => "$action_payload.id"},
      "then_navigate" => "#{name}_form"
    }
  end

  # One save action handles BOTH add and edit via collection_upsert: the Form
  # always submits the (hidden) id used as match_value. A NEW record carries id
  # "" → matches nothing → inserted with a fresh auto-id (value_source omits
  # "id", which is what triggers id generation). An EDIT carries the real id →
  # matches → fields merged. created_at/created_by are auto-stamped on insert.
  # (We deliberately avoid a conditional on `id == ""` — empty values resolve to
  # 0 in the expression engine, so that comparison is rejected and wouldn't work.)
  defp save_action(name, fields) do
    value_source = Map.new(field_keys(fields), fn k -> {k, "$action_payload.#{k}"} end)

    %{
      "type" => "sequence",
      "steps" => [
        %{
          "type" => "collection_upsert",
          "collection" => name,
          "match_key" => "id",
          "match_value" => "$action_payload.id",
          "value_source" => value_source
        },
        %{"type" => "navigate", "screen" => "#{name}_list"}
      ]
    }
  end

  defp delete_action(name, spec) do
    label = singular(spec)

    %{
      "type" => "sequence",
      "steps" => [
        %{
          "type" => "collection_delete",
          "collection" => name,
          "match_key" => "id",
          "match_value" => "$action_payload.id"
        },
        %{
          "type" => "show_toast",
          "message" => "#{label} deleted",
          "tone" => "info",
          "action_label" => "Undo",
          "action_id" => "restore_#{name}",
          "action_payload" => "$action_payload"
        },
        # Return to the list (a no-op when delete was triggered from the list
        # itself, a real navigation when triggered from the edit form).
        %{"type" => "navigate", "screen" => "#{name}_list"}
      ]
    }
  end

  # Bulk delete consumes the Table's {ids:[...]} from a bulk_action. The list
  # match_value deletes every selected row in one shot.
  defp bulk_delete_action(name, spec) do
    %{
      "type" => "sequence",
      "steps" => [
        %{
          "type" => "collection_delete",
          "collection" => name,
          "match_key" => "id",
          "match_value" => "$action_payload.ids"
        },
        %{"type" => "show_toast", "message" => "#{plural(singular(spec))} deleted", "tone" => "info"}
      ]
    }
  end

  defp restore_action(name) do
    %{
      "type" => "sequence",
      "steps" => [
        %{"type" => "collection_insert", "collection" => name, "value_source" => "$action_payload"}
      ]
    }
  end

  # ====================================================================
  # SCREENS
  # ====================================================================
  defp list_screen(name, spec, fields) do
    label = singular(spec)
    title = spec["title"] || (plural(label) |> String.capitalize())
    icon = spec["icon"] || "📋"

    %{
      "type" => "Page",
      "max_width" => 1100,
      "children" => [
        %{
          "type" => "Band",
          "background" => "none",
          "pad_y" => "relaxed",
          "children" => [
            %{
              "type" => "Flex",
              "direction" => "row",
              "justify" => "between",
              "align" => "center",
              "wrap" => true,
              "gap" => "snug",
              "children" => [
                %{"type" => "Heading", "level" => 1, "content" => title},
                %{
                  "type" => "Button",
                  "label" => "New #{label}",
                  "action_id" => "open_new_#{name}",
                  "variant" => "primary",
                  "size" => "sm"
                }
              ]
            },
            %{"type" => "Spacer", "size" => "normal"},
            presentation_view(name, spec, fields),
            %{
              "type" => "EmptyState",
              "icon" => icon,
              "title" => "No #{plural(label)} yet",
              "subtitle" => "Tap New #{label} to add your first.",
              "empty_when" => "$state.#{name}"
            }
          ]
        }
      ]
    }
  end

  # The presentation knob is where per-build variety lives — same data, the
  # author's chosen look.
  defp presentation_view(name, spec, fields) do
    case spec["presentation"] do
      "cards" -> cards_view(name, fields)
      "list" -> cards_view(name, fields)
      _ -> table_view(name, fields)
    end
  end

  defp table_view(name, fields) do
    # Tap a row to edit it; select rows for a bulk Delete.
    %{
      "type" => "Table",
      "data_source" => "$state.#{name}",
      "variant" => "striped",
      "sortable" => true,
      "selectable" => true,
      "row_action_id" => "edit_#{name}",
      "bulk_actions" => [
        %{
          "label" => "Delete",
          "tone" => "danger",
          "action_id" => "bulk_delete_#{name}",
          "confirm" => "Delete the selected items?"
        }
      ],
      "columns" => Enum.map(visible(fields), fn f -> %{"key" => f["key"], "header" => f["label"] || f["key"]} end)
    }
  end

  defp cards_view(name, fields) do
    [primary | rest] = visible(fields)

    detail =
      rest
      |> Enum.take(3)
      |> Enum.map(fn f ->
        %{"type" => "Text", "content" => "#{f["label"] || f["key"]}: $item.#{f["key"]}", "tone" => "muted", "size" => "sm"}
      end)

    %{
      "type" => "List",
      "data_source" => "$state.#{name}",
      "iterator" => "item",
      "gap" => "snug",
      "template" => %{
        "type" => "Card",
        "variant" => "elevated",
        "padding" => "relaxed",
        "children" =>
          [
            %{
              "type" => "Flex",
              "direction" => "row",
              "justify" => "between",
              "align" => "center",
              "children" => [
                %{"type" => "Heading", "level" => 3, "content" => "$item.#{primary["key"]}"},
                %{
                  "type" => "Flex",
                  "direction" => "row",
                  "gap" => "xtight",
                  "children" => [
                    %{"type" => "Button", "label" => "Edit", "action_id" => "edit_#{name}", "action_payload" => "$item", "variant" => "ghost", "size" => "sm"},
                    %{
                      "type" => "Button",
                      "label" => "Delete",
                      "action_id" => "delete_#{name}",
                      "action_payload" => "$item",
                      # Button has no "tone" prop — the renderer reads tone only
                      # off the confirm spec — so variant:ghost + tone:danger
                      # painted an ordinary ghost button. "danger" IS a Button
                      # variant; use it.
                      "variant" => "danger",
                      "size" => "sm",
                      "confirm" => %{"title" => "Delete?", "message" => "You can undo right after.", "confirm_label" => "Delete"}
                    }
                  ]
                }
              ]
            }
          ] ++ detail
      }
    }
  end

  defp form_screen(name, spec, fields) do
    label = singular(spec)

    form_fields =
      [%{"key" => "id", "type" => "text", "hidden" => true}] ++
        Enum.map(fields, fn f -> Map.drop(f, ["hidden"]) end)

    %{
      "type" => "Page",
      "max_width" => 640,
      "children" => [
        %{
          "type" => "Band",
          "background" => "none",
          "pad_y" => "relaxed",
          "children" => [
            # ONE node where three used to be. This was a two-item Breadcrumbs
            # whose last crumb repeated the Heading directly under it — and
            # `_breadcrumbs` refuses a tap handler on the last crumb, so half the
            # control was decoration. The renderer's own note records the bug that
            # came of using a trail as a back button ("painted as inert bold text
            # and its action never fired ... the user was stranded") and the fix:
            # PageHeader.back is a REAL control, and the platform guarantees an
            # exit — with a screen trail to unwind it emits `__back__` and pops
            # $local.__screen_stack__ even when nothing is authored. The explicit
            # action_id is kept because it names a destination, which beats
            # popping whatever happens to be on the stack.
            %{
              "type" => "PageHeader",
              "title" => label,
              "back" => %{
                "label" => plural(label) |> String.capitalize(),
                "action_id" => "view_#{name}"
              }
            },
            %{"type" => "Spacer", "size" => "normal"},
            %{
              "type" => "Card",
              "variant" => "elevated",
              "padding" => "relaxed",
              "children" => [
                %{
                  "type" => "Form",
                  "values" => "$state.editing_#{name}",
                  "submit_label" => "Save",
                  "action_id" => "save_#{name}",
                  "fields" => form_fields
                }
              ]
            },
            # Delete only appears when editing a real record (not when adding).
            %{
              "type" => "Button",
              "label" => "Delete #{label}",
              "action_id" => "delete_#{name}",
              "action_payload" => "$state.editing_#{name}",
              "variant" => "danger",
              # visible_when, not the legacy "show" — this generator is the
              # platform's own output and templates double as the model's
              # exemplars, so emitting the legacy spelling teaches it. (Also
              # "tone" was set here alongside variant:ghost, and Button has no
              # tone prop — the renderer ignored it, so the destructive action
              # rendered as a plain ghost button.)
              "visible_when" => "$state.editing_#{name}",
              "confirm" => %{
                "title" => "Delete #{label}?",
                "message" => "You can undo right after.",
                "confirm_label" => "Delete"
              }
            }
          ]
        }
      ]
    }
  end

  # ====================================================================
  # FIELD / NAMING HELPERS
  # ====================================================================
  defp field_keys(fields), do: fields |> Enum.map(& &1["key"]) |> Enum.filter(&is_binary/1)

  # The macro already knows the record shape — publish it as the collection's
  # declared schema (top-level "schemas", the contract CollectionShapeValidator
  # enforces), so macro-built collections get field-typo protection for free
  # and later hand-written actions against the same collection are checked
  # against the same shape. put_new: an author-declared schema wins.
  # `names` — the fields a collection declares hold a person's name
  # (Autogenesis.GuestNames) — rides into the schema, because this pass
  # deletes the "collections" key it was declared on.
  defp put_schema(ast, name, fields, names) do
    declared =
      fields
      |> Enum.filter(&is_binary(&1["key"]))
      |> Enum.into(%{}, fn f -> {f["key"], schema_type(f["type"])} end)

    case declared do
      empty when map_size(empty) == 0 ->
        ast

      shape ->
        schemas = as_map(Map.get(ast, "schemas"))
        schema = if names == [], do: %{"fields" => shape}, else: %{"fields" => shape, "names" => names}
        Map.put(ast, "schemas", Map.put_new(schemas, name, schema))
    end
  end

  # Form-field types → schema types. The schema vocabulary is deliberately
  # smaller (storage shape, not input affordance).
  defp schema_type("number"), do: "number"
  defp schema_type("date"), do: "date"
  defp schema_type("toggle"), do: "boolean"
  defp schema_type("checkbox"), do: "boolean"
  defp schema_type(_), do: "text"

  defp as_map(m) when is_map(m), do: m
  defp as_map(_), do: %{}

  defp visible(fields) do
    vis = Enum.reject(fields, fn f -> f["hidden"] == true end)
    if vis == [], do: fields, else: vis
  end

  defp singular(spec) do
    spec["label"] || (spec["name"] |> to_string() |> String.trim_trailing("s") |> String.capitalize())
  end

  defp plural(label) do
    s = to_string(label)
    cond do
      String.ends_with?(s, "y") -> String.slice(s, 0..-2//1) <> "ies"
      String.ends_with?(s, "s") -> s
      true -> s <> "s"
    end
  end
end
