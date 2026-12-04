defmodule Autogenesis.RowFieldValidatorTest do
  @moduledoc """
  The validator's whole value is that it stays quiet unless it can enumerate
  every key a row can carry. So the negative cases matter more than the
  positive one: a false positive here fails a CORRECT build, which is strictly
  worse than the silent-zero bug it exists to catch.

  Every "must stay silent" case below is a real shape from `priv/templates`
  that an earlier draft of this module flagged.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.RowFieldValidator

  defp validate(ast), do: RowFieldValidator.validate(ast)

  defp errors(ast) do
    case validate(ast) do
      :ok -> []
      {:error, errs} -> errs
    end
  end

  defp base(extra) do
    Map.merge(
      %{
        "state" => %{},
        "actions" => %{},
        "derived_keys" => %{},
        "screens" => %{"home" => %{"type" => "Page", "children" => []}}
      },
      extra
    )
  end

  # ====================================================================
  # THE BUG IT EXISTS FOR
  # ====================================================================

  describe "form bind vs row key" do
    # A FormCard field with no "key" writes the LAST SEGMENT OF ITS BIND, so
    # this app inserts rows keyed "draft_distance" while the derivation sums
    # "distance" — and sums of a missing numeric field are 0, forever, with no
    # error anywhere.
    @bind_named_rows %{
      "state" => %{"logs" => []},
      "actions" => %{
        "log_run" => %{
          "type" => "array_add",
          "target" => "logs",
          "value_source" => "$action_payload"
        }
      },
      "derived_keys" => %{
        "total_miles" => %{"from" => "array_sum", "source" => "logs", "field" => "distance"}
      },
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "FormCard",
              "submit" => "log_run",
              "fields" => [
                %{"bind" => "$local.draft_distance", "label" => "Distance", "type" => "number"}
              ]
            }
          ]
        }
      }
    }

    test "flags a derivation whose field no writer produces" do
      assert [error] = errors(@bind_named_rows)
      assert error =~ "derived_keys.total_miles"
      assert error =~ ~s(reads field "distance")
    end

    test "names the draft-bind key as the likely culprit" do
      [error] = errors(@bind_named_rows)
      assert error =~ ~s("draft_distance")
      assert error =~ ~s(Add "key":"distance")
    end

    test "an explicit \"key\" on the field resolves it" do
      fixed =
        put_in(
          @bind_named_rows,
          ["screens", "home", "children", Access.at(0), "fields", Access.at(0), "key"],
          "distance"
        )

      assert :ok = validate(fixed)
    end

    test "flags $item reads a row template's source never carries" do
      ast =
        put_in(@bind_named_rows, ["screens", "home", "children"], [
          %{
            "type" => "List",
            "data_source" => "$state.logs",
            "iterator" => "l",
            "template" => %{"type" => "ListRow", "title" => "$l.distance mi"}
          }
        ])
        |> Map.put("derived_keys", %{})
        |> put_in(["actions", "log_run", "value_source"], %{"draft_distance" => 1})

      assert [error] = errors(ast)
      assert error =~ "$l.distance"
    end
  end

  # ====================================================================
  # GROUPED JOINS
  # ====================================================================

  describe "grouped derivations" do
    # array_group_agg emits [{label, value}] — a lookup onto it must join on
    # "label". "run_id" matches nothing and every count silently reads the
    # default.
    @grouped %{
      "state" => %{
        "runs" => [%{"id" => "r1", "title" => "Loop"}],
        "rsvps" => []
      },
      "actions" => %{
        "rsvp" => %{
          "type" => "collection_insert",
          "collection" => "rsvps",
          "value_source" => %{"run_id" => "r1", "user_name" => "Sam"}
        }
      },
      "derived_keys" => %{
        "counts" => %{
          "from" => "array_group_agg",
          "source" => "rsvps",
          "key" => "run_id",
          "op" => "count"
        },
        "runs_counted" => %{
          "from" => "array_lookup_field",
          "source" => "runs",
          "lookup_source" => "counts",
          "lookup_key" => "run_id",
          "source_key" => "id",
          "bring" => "value"
        }
      },
      "screens" => %{"home" => %{"type" => "Page", "children" => []}}
    }

    test "flags a lookup_key that is not on the grouped output" do
      assert [error] = errors(@grouped)
      assert error =~ ~s(reads field "run_id" from "counts")
      assert error =~ ~s("label")
    end

    test "joining on label is accepted" do
      assert :ok =
               validate(put_in(@grouped, ["derived_keys", "runs_counted", "lookup_key"], "label"))
    end
  end

  # ====================================================================
  # SILENCE — every one of these was a live false positive
  # ====================================================================

  describe "stays silent when the shape is not enumerable" do
    test "an enrichment over an unknown source stays unknown (gear-locker)" do
      # `state` is empty and `gear` is collection-backed, so the source shape is
      # unknown. row_compute adds "low" — the result must NOT then look like a
      # one-field row and flag every other field the template reads.
      ast =
        base(%{
          "state" => %{"gear" => []},
          "actions" => %{
            "load" => %{"type" => "collection_query", "collection" => "gear", "target" => "gear"}
          },
          "derived_keys" => %{
            "flagged" => %{
              "from" => "row_compute",
              "source" => "gear",
              "fields" => %{"low" => "$item.qty <= $item.reorder_at"}
            }
          },
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [
                %{
                  "type" => "List",
                  "data_source" => "$state.flagged",
                  "iterator" => "g",
                  "template" => %{"type" => "ListRow", "title" => "$g.name"}
                }
              ]
            }
          }
        })

      assert :ok = validate(ast)
    end

    test "an update_payload proves the field exists (on-loan)" do
      ast =
        base(%{
          "state" => %{"loans" => [%{"id" => "l1", "item" => "Drill", "status" => "out"}]},
          "actions" => %{
            "mark_returned" => %{
              "type" => "array_update",
              "target" => "loans",
              "match_key" => "id",
              "match_value" => "$action_payload.id",
              "update_payload" => %{"status" => "returned", "returned_at" => "$now"}
            }
          },
          "derived_keys" => %{
            "recent" => %{"from" => "array_sort", "source" => "loans", "key" => "returned_at"}
          }
        })

      assert :ok = validate(ast)
    end

    test "a collection_query join grafts a field onto every row (project-tracker)" do
      ast =
        base(%{
          "state" => %{"projects" => []},
          "actions" => %{
            "load" => %{
              "type" => "collection_query",
              "collection" => "projects",
              "target" => "projects",
              "joins" => [
                %{"collection" => "tasks", "foreign_key" => "project", "as" => "tasks",
                  "type" => "has_many"}
              ]
            },
            "add" => %{
              "type" => "collection_insert",
              "collection" => "projects",
              "value_source" => %{"name" => "New"}
            }
          },
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [
                %{
                  "type" => "List",
                  "data_source" => "$state.projects",
                  "iterator" => "project",
                  "template" => %{"type" => "ListRow", "title" => "$project.tasks"}
                }
              ]
            }
          }
        })

      assert :ok = validate(ast)
    end

    test "checkout composes its order row through record_to (yard-sale)" do
      ast =
        base(%{
          "state" => %{"claims" => [], "items" => []},
          "actions" => %{
            "reserve" => %{
              "type" => "checkout",
              "cart" => "$local.cart",
              "stock" => "items",
              "record_to" => "claims",
              "order_payload" => %{"status" => "reserved"}
            },
            "toggle_paid" => %{
              "type" => "array_toggle_field",
              "target" => "claims",
              "match_key" => "id",
              "match_value" => "$action_payload",
              "field" => "paid"
            }
          },
          "derived_keys" => %{
            "reserved_total" => %{"from" => "array_sum", "source" => "claims", "field" => "total"}
          }
        })

      assert :ok = validate(ast)
    end

    test "a write target with no enumerable source is skipped" do
      ast =
        base(%{
          "state" => %{"feed" => []},
          "actions" => %{
            "load" => %{"type" => "fetch_data", "topic" => "news", "target" => "feed"}
          },
          "derived_keys" => %{
            "top" => %{"from" => "array_sort", "source" => "feed", "key" => "published_at"}
          }
        })

      assert :ok = validate(ast)
    end

    test "a seeded array is checked against its own example rows" do
      ast =
        base(%{
          "state" => %{"runs" => [%{"id" => "r1", "starts_at" => "$today+1d"}]},
          "derived_keys" => %{
            "upcoming" => %{
              "from" => "array_date_filter",
              "source" => "runs",
              "field" => "date",
              "window" => "upcoming"
            }
          }
        })

      assert [error] = errors(ast)
      assert error =~ ~s(reads field "date")
      assert error =~ ~s("starts_at")
    end

    test "no derived_keys and no row templates short-circuits" do
      assert :ok = validate(base(%{}))
    end

    test "a non-map ast is ignored" do
      assert :ok = validate("nope")
    end
  end

  # ====================================================================
  # THE CORPUS
  # ====================================================================

  # corpus/0, NOT list_summaries/0: the gallery set excludes hidden templates,
  # and a hidden template is precisely the one nobody would notice rotting.
  test "every shipped template passes" do
    for %{"ast" => ast, "title" => title, "slug" => slug} <- Autogenesis.Templates.corpus() do
      assert :ok == RowFieldValidator.validate(ast),
             "template #{title} (#{slug}) fails RowFieldValidator: " <>
               inspect(RowFieldValidator.validate(ast))
    end
  end
end
