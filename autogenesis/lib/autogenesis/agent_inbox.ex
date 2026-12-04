defmodule Autogenesis.AgentInbox do
  @moduledoc "An account's notification inbox, shared with its authorized personal agent."

  alias Autogenesis.{AgentEvents, Notifications}
  alias Autogenesis.AgentEvents.{Privacy, Receipt}
  alias Autogenesis.MCP.Input

  @id %{"type" => "integer", "minimum" => 1, "maximum" => 9_007_199_254_740_991}
  @scopes %{
    "list_notifications" => "notifications:read",
    "mark_notifications_read" => "notifications:write"
  }

  def scopes, do: @scopes

  def tools do
    [
      %{
        "name" => "list_notifications",
        "description" =>
          "Read your recent Mimi notifications, newest first. Continue with next_before_id. Listing keeps your read state.",
        "inputSchema" => %{
          "type" => "object",
          "properties" => %{
            "before_id" => @id,
            "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 40}
          },
          "additionalProperties" => false
        }
      },
      %{
        "name" => "mark_notifications_read",
        "description" =>
          "Mark one of your notifications read by notification_id, or set all=true to mark your current inbox read.",
        "inputSchema" => %{
          "type" => "object",
          "properties" => %{
            "notification_id" => @id,
            "all" => %{"const" => true},
            "idempotency_key" => %{"type" => "string", "minLength" => 1, "maxLength" => 128}
          },
          "required" => ["idempotency_key"],
          "oneOf" => [%{"required" => ["notification_id"]}, %{"required" => ["all"]}],
          "additionalProperties" => false
        }
      }
    ]
  end

  def call(name, args, %{user_id: user_id, scopes: scopes, grant_id: grant} = actor)
      when is_integer(user_id) and is_integer(grant) and is_map(args) and is_list(scopes) do
    with scope when is_binary(scope) <- Map.get(@scopes, name),
         true <- scope in scopes || AgentEvents.error("insufficient_scope", scope),
         tool <- Enum.find(tools(), &(&1["name"] == name)),
         :ok <- Input.validate(args, tool["inputSchema"]) do
      case name do
        "list_notifications" ->
          list(user_id, args)

        "mark_notifications_read" ->
          Receipt.atomic(actor, args["idempotency_key"], {name, args}, fn ->
            mark(user_id, args)
          end)
      end
    else
      {:error, reason} -> AgentEvents.error("invalid_arguments", reason)
      {:error, _, _} = error -> error
      _ -> AgentEvents.error("unknown_tool", "Unknown notification operation.")
    end
  end

  def call(_, _, _),
    do: AgentEvents.error("forbidden", "An account grant is required to access its inbox.")

  defp list(user_id, args) do
    limit = Map.get(args, "limit", 20)
    rows = Notifications.list_recent(user_id, args["before_id"], limit + 1)
    {page, rest} = Enum.split(rows, limit)

    {:ok,
     %{
       "notifications" => Enum.map(page, &notification/1),
       "next_before_id" => if(rest != [], do: List.last(page).id),
       "unread_count" => Notifications.unread_count(user_id)
     }}
  end

  # Native deep-link data contains actionable IDs and sometimes private invite
  # links or contact details. Agents acknowledge with the delivery ID alone.
  defp notification(row) do
    %{
      "notification_id" => row.id,
      "message" => display_message(row.message),
      "inserted_at" => DateTime.to_iso8601(row.inserted_at),
      "read_at" => row.read_at && DateTime.to_iso8601(row.read_at)
    }
  end

  @private_detail ~r"""
  (?:https?://|mimi://|www\.)
  | \b(?:passcode|password|guest[_\s-]?key|door[_\s-]?code|invite[_\s-]?code)\b
  | \b(?:token|secret|user_id|participant_id|member_key)[\s"]*[:=]
  | \b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b
  | \b[A-Za-z0-9_-]{32,}\b
  """ixu

  defp display_message(message) do
    if Privacy.safe_text(message) && not Regex.match?(@private_detail, message),
      do: String.slice(message, 0, 1_000),
      else: "Open Mimi to read the private details in this notification."
  end

  defp mark(user, %{"all" => true}) do
    {:ok, marked} = Notifications.mark_all_read(user)
    {:ok, %{"marked" => marked, "unread_count" => Notifications.unread_count(user)}}
  end

  defp mark(user, %{"notification_id" => id}) do
    case Notifications.mark_read(id, user) do
      {:ok, row} ->
        {:ok,
         %{
           "notification_id" => row.id,
           "read_at" => DateTime.to_iso8601(row.read_at),
           "unread_count" => Notifications.unread_count(user)
         }}

      {:error, :not_found} ->
        AgentEvents.error("not_found", "Notification not found.")

      {:error, _} ->
        AgentEvents.error("update_failed", "Mimi could not mark this notification read.")
    end
  end
end
