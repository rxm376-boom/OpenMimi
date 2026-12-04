defmodule Autogenesis.MCP.TaskTools do
  @moduledoc "Short, task-based MCP discovery over the same underlying tools and grants."
  alias Autogenesis.MCP.Server

  @core ~w(discover_tools use_tool search_reference get_reference list_templates list_events get_event
           create_draft get_draft edit_draft validate_draft preview_draft publish_draft list_interactions perform_interaction)
  @groups %{
    "design" =>
      ~w(list_templates create_draft get_draft edit_draft validate_draft preview_draft publish_draft
                   list_saved_sections save_section search_reference get_reference),
    "participate" =>
      ~w(list_events get_event list_interactions perform_interaction prepare_event_upload submit_event_upload),
    "hosting" =>
      ~w(get_host_plan set_host_job get_event_settings preview_event_setting apply_event_setting
                    list_saved_answers manage_saved_answer preview_automation activate_automation list_event_automations
                    update_event_automation delete_event_automation preview_event_alert_change),
    "people" =>
      ~w(list_event_people manage_event_people export_event_guest_list set_event_access get_share_link share_event),
    "messages" =>
      ~w(read_event_room post_event_message manage_event_message list_notifications mark_notifications_read
                     hold_message withdraw_message),
    "moderation" =>
      ~w(list_moderation review_submission set_moderation_policy report_event_content),
    "account" => ~w(open_mimi_app list_native_operations run_native_operation)
  }

  def core?(name), do: name in @core
  def groups, do: @groups

  def tools do
    [
      %{
        "name" => "discover_tools",
        "description" =>
          "Find tools for a task with your current access. Read tool:<name> for a full schema.",
        "inputSchema" =>
          object(%{"task" => %{"enum" => Map.keys(@groups) |> Enum.sort()}}, ["task"])
      },
      %{
        "name" => "use_tool",
        "description" =>
          "Call a Mimi tool found through discover_tools. Use the arguments from its tool reference.",
        "inputSchema" =>
          object(
            %{
              "name" => %{"type" => "string", "maxLength" => 128},
              "arguments" => %{"type" => "object"}
            },
            ["name", "arguments"]
          )
      }
    ]
  end

  def call("discover_tools", %{"task" => task}, actor) do
    wanted = Map.get(@groups, task, [])

    items =
      for tool <- Server.authorized_catalog(actor), tool["name"] in wanted do
        %{
          "name" => tool["name"],
          "description" => tool["description"],
          "schema" => "tool:" <> tool["name"]
        }
      end

    {:ok, %{"task" => task, "tools" => items}}
  end

  defp object(properties, required),
    do: %{
      "type" => "object",
      "properties" => properties,
      "required" => required,
      "additionalProperties" => false
    }
end
