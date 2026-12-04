defmodule Autogenesis.AgentDrafts.Tools do
  @moduledoc false

  def all do
    id = %{"type" => "integer", "minimum" => 1}
    string = %{"type" => "string"}
    obj = %{"type" => "object"}
    surface = %{"enum" => ~w(internal external), "default" => "internal"}
    write = %{"draft_id" => id, "base_revision" => id, "idempotency_key" => string}

    facts =
      object(
        %{
          "date" => string,
          "lifecycle" => %{"enum" => ~w(dated recurring tbd)},
          "lifecycle_param" => string,
          "location" => obj,
          "capacity" => id,
          "start_time" => string,
          "end_time" => string,
          "time_zone" => string,
          "rsvp_deadline" => string,
          "language" => string,
          "archetype" => %{"enum" => Autogenesis.Sandbox.Build.valid_archetypes()}
        },
        []
      )

    facts =
      Map.merge(facts, %{
        "description" =>
          "Use date alone (ISO YYYY-MM-DD), or lifecycle with lifecycle_param. Omit date for the latter.",
        "not" => %{
          "allOf" => [
            %{"required" => ["date"]},
            %{"anyOf" => [%{"required" => ["lifecycle"]}, %{"required" => ["lifecycle_param"]}]}
          ]
        }
      })

    named = %{
      "family" => %{"enum" => Autogenesis.AgentDrafts.Definitions.families()},
      "key" => %{"type" => "string", "minLength" => 1, "maxLength" => 128},
      "surface" => surface
    }

    operations = [
      op("insert_saved_section", %{
        "id" => string, "anchor_nid" => string, "surface" => surface,
        "position" => %{"enum" => ~w(before after inside)}, "settings" => obj,
        "enable_delivery" => %{"type" => "boolean"}
      }, ~w(id anchor_nid)),
      op("set_definition", Map.put(named, "value", %{"type" => ["object", "array", "string"]}), ~w(family key value)),
      op("remove_definition", named, ~w(family key)),
      op("replace_surface", %{"document" => obj, "surface" => surface}, ~w(document)),
      op("replace_node", %{"nid" => string, "subtree" => obj, "surface" => surface}, ~w(nid subtree)),
      op("remove_node", %{"nid" => string, "surface" => surface}, ~w(nid)),
      op("move_node", %{"nid" => string, "anchor_nid" => string, "position" => %{"enum" => ~w(before after)}, "surface" => surface}, ~w(nid anchor_nid)),
      op("set_seed", %{"key" => string, "value" => %{}, "surface" => surface}, ~w(key value)),
      op("patch_node", %{"nid" => string, "props" => obj, "surface" => surface}, ~w(nid props)),
      op(
        "insert_block",
        %{
          "anchor_nid" => string,
          "position" => %{"enum" => ~w(before after)},
          "subtree" => obj,
          "surface" => surface
        },
        ~w(anchor_nid subtree)
      ),
      op(
        "insert_recipe",
        %{
          "anchor_nid" => string,
          "position" => %{"enum" => ~w(before after)},
          "recipe" => string,
          "inputs" => %{"type" => "object", "description" => "Optional named inputs from recipe:<id>."},
          "surface" => surface
        },
        ~w(anchor_nid recipe)
      ),
      op(
        "set_artwork",
        %{
          "artwork" =>
            object(
              %{
                "motif" => obj,
                "motif_variant" => %{"enum" => Autogenesis.Motif.variants()},
                "cover_height" => %{"enum" => Autogenesis.Motif.cover_heights()},
                "motif_display" => string,
                "motif_display_style" => obj,
                "cover_image" => string
              },
              []
            )
        },
        ~w(artwork)
      ),
      op("set_theme", %{"theme" => obj, "surface" => surface}, ~w(theme)),
      op("set_title", %{"title" => string}, ~w(title)),
      op("set_facts", %{"facts" => facts}, ~w(facts))
    ]

    read = %{"draft_id" => id, "surface" => surface}

    [
      tool("list_saved_sections", "List your reusable sections, their named settings and delivery options.", %{}, []),
      tool("save_section", "Save one section from your own draft revision for use on other events.",
        Map.merge(write, %{"nid" => string, "name" => string, "surface" => surface}),
        ~w(draft_id base_revision idempotency_key nid name)),
      tool(
        "list_templates",
        "Find event templates or starter shells. Use query and limit to keep results short.",
        %{"query" => string, "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 100}},
        []
      ),
      tool(
        "create_draft",
        "Create a detached draft. Choose template_slug, shell, event_id, or blank. Use facts.date alone or lifecycle with lifecycle_param.",
        %{
          "title" => string,
          "template_slug" => string,
          "shell" => string,
          "event_id" => id,
          "facts" => facts,
          "idempotency_key" => string
        },
        ~w(idempotency_key)
      ),
      tool(
        "get_draft",
        "Read outline, node (nid), screen (screen), seed (key), definition (family, optional key), or document.",
        Map.merge(read, %{
          "view" => %{"enum" => ~w(outline node screen seed definition document)},
          "family" => named["family"],
          "nid" => string,
          "screen" => string,
          "key" => string,
          "revision" => id,
          "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 40},
          "offset" => %{"type" => "integer", "minimum" => 0}
        }),
        ~w(draft_id)
      ),
      tool(
        "edit_draft",
        "Edit this revision. Move around anchors. set_seed sets initial values.",
        Map.put(write, "operations", %{
          "type" => "array",
          "minItems" => 1,
          "maxItems" => 32,
          "items" => %{"oneOf" => operations}
        }),
        ~w(draft_id base_revision idempotency_key operations)
      ),
      tool(
        "validate_draft",
        "Check all surfaces and return diagnostics without executing the page.",
        %{"draft_id" => id},
        ~w(draft_id)
      ),
      tool(
        "preview_draft",
        "Preview the draft as its host, a new guest, or a guest going. The review link requires a host login.",
        Map.merge(read, %{"revision" => id, "mode" => %{"enum" => ~w(host new going)}}),
        ~w(draft_id)
      ),
      tool(
        "publish_draft",
        "Commit the reviewed revision. A new event starts invite-only. Publishing never sends invitations.",
        Map.put(write, "confirmed_impacts", %{
          "type" => "array",
          "items" => string,
          "description" =>
            "Reviewed IDs from validate_draft for removed access to active guest data. The stored data is retained under its original keys."
        }),
        ~w(draft_id base_revision idempotency_key)
      )
    ]
  end

  defp op(name, props, required),
    do: object(Map.put(props, "op", %{"const" => name}), ["op" | required])

  defp tool(name, description, props, required),
    do: %{"name" => name, "description" => description, "inputSchema" => object(props, required)}

  defp object(props, required),
    do: %{
      "type" => "object",
      "properties" => props,
      "required" => required,
      "additionalProperties" => false
    }
end
