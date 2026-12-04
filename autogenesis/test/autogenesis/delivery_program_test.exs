defmodule Autogenesis.AgentDrafts.DeliveryProgramTest do
  use ExUnit.Case, async: true
  alias Autogenesis.AgentDrafts.{Compiler, DeliveryProgram}
  alias Autogenesis.Templates

  test "adding and staffing a signup board leaves the potluck's existing delivery alone" do
    page = Compiler.from_template(Templates.get_by_slug("potluck"), "Supper")
    anchor = Enum.find(Compiler.outline(page, 0, 40)["blocks"], & &1["sibling_anchor"])
    op = %{"op" => "insert_recipe", "recipe" => "signup_slots", "anchor_nid" => anchor["nid"]}
    {:ok, inserted, _} = Compiler.edit_with_receipt(page, op)
    [key] = Map.keys(inserted["state"]) -- Map.keys(page["state"])

    {:ok, seeded} =
      Compiler.edit(inserted, %{
        "op" => "set_seed",
        "key" => key,
        "value" => [%{"id" => "setup", "label" => "Set the table", "available" => true}]
      })

    assert DeliveryProgram.project(page) == DeliveryProgram.project(seeded)
  end

  test "sender controls, their gates, recipient sources and schedules remain protected" do
    page = %{
      "initial_screen" => "home",
      "actions" => %{
        "send" => %{"type" => "notify", "to" => "$state.recipient", "message" => "Ready"}
      },
      "state" => %{"recipient" => "one", "audience" => "one"},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "Section",
              "visible_when" => "$context.is_host",
              "children" => [
                %{"type" => "Button", "label" => "Notify", "action_id" => "send"}
              ]
            }
          ]
        }
      }
    }

    changed = [
      put_in(page, ["state", "recipient"], "another"),
      put_in(page, ["actions", "send", "to"], "$state.audience"),
      update_in(page, ["screens", "home", "children"], fn [section] ->
        [Map.delete(section, "visible_when")]
      end),
      Map.put(page, "scheduled_actions", [
        %{"id" => "hourly", "every_minutes" => 60, "action_id" => "send"}
      ]),
      put_in(page, ["actions", "redirect"], %{
        "type" => "update_state",
        "target" => "recipient",
        "value" => "another"
      })
    ]

    baseline = DeliveryProgram.project(page)
    for altered <- changed, do: refute(DeliveryProgram.project(altered) == baseline)
  end
end
