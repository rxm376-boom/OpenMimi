defmodule Autogenesis.Providers.UserActivity do
  @moduledoc """
  Provider for the `user_activity` topic.

  Reads dispatch_events from the database, joins with users for display
  info, and shapes the output for both UI consumption and rule triggers.

  ## Output shape (v2 — enriched)

      %{
        "build_id" => 42,
        "events" => [
          %{
            "id" => 837,
            "user_id" => 2,
            "username" => "sarah",
            "display_handle" => "sarah",
            "signature_name" => "Sarah",
            "signature_font" => "Dancing Script",
            "action_id" => "add_item",
            "payload" => %{"name" => "Milk", "category" => "Dairy"},
            "inserted_at" => "2026-06-01T18:33:00Z"
          },
          ...
        ],
        "event_count" => 2,

        # Latest event flattened — for trigger expressions that filter
        # by user. Without this, expressing "alert when Sarah does X"
        # would require array indexing inside Abacus, which it doesn't
        # support. The flat shape lets us write:
        #   $state.live_data.latest_event.username == "sarah"
        "latest_event" => %{
          "user_id" => 2,
          "username" => "sarah",
          "display_handle" => "sarah",
          "action_id" => "add_item",
          "inserted_at" => "2026-06-01T18:33:00Z"
        },

        "latest_event_id" => 837,
        "content_hash" => "837"
      }
  """

  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.DispatchEvent
  alias Autogenesis.Accounts.User

  # ====================================================================
  # PUBLIC FETCH
  # ====================================================================

  @max_limit 200

  def fetch(%{"build_id" => build_id} = params) when is_integer(build_id) do
    exclude_user_id = params["exclude_user_id"]
    # Cap the limit — it arrives from AST params, so an unbounded
    # {"limit": 100000} would be an unbounded query. (In the unified topic
    # model the resolver serves one shared value and applies the display
    # limit per-caller; this cap protects the underlying query regardless.)
    limit =
      case params["limit"] do
        n when is_integer(n) and n > 0 -> min(n, @max_limit)
        _ -> 20
      end

    events = list_enriched_events(build_id, exclude_user_id, limit)

    latest =
      case events do
        [first | _] -> latest_event_summary(first)
        [] -> nil
      end

    latest_id =
      case events do
        [first | _] -> first["id"]
        [] -> nil
      end

    {:ok,
     %{
       "build_id" => build_id,
       "events" => events,
       "event_count" => length(events),
       "latest_event" => latest,
       "latest_event_id" => latest_id,
       # Content hash drives $changed detection. Use the latest_event_id
       # so identical-payload edits by the same user don't double-trigger.
       "content_hash" => to_string(latest_id || "empty")
     }}
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: user_activity requires build_id"}

  # ====================================================================
  # INTERNAL — query + enrichment
  # ====================================================================

  defp list_enriched_events(build_id, exclude_user_id, limit) do
    # Single query: events JOIN users. One DB round-trip regardless of
    # event count. PostgreSQL handles this trivially with an index on
    # (build_id, inserted_at desc).
    base =
      from(e in DispatchEvent,
        where: e.build_id == ^build_id,
        # LEFT join: an INNER join silently DROPPED every event whose actor
        # was later deleted, changing history (and event_count) out from
        # under the feed. left_join keeps the event; username/email come
        # back nil and the enrichment step already tolerates that.
        left_join: u in User,
        on: u.id == e.user_id,
        order_by: [desc: e.inserted_at],
        limit: ^limit,
        select: %{
          id: e.id,
          user_id: e.user_id,
          # EVENTS PIVOT: guest actors carry their own name on the row.
          actor_name: e.actor_name,
          username: u.username,
          email: u.email,
          signature_name: u.signature_name,
          signature_font: u.signature_font,
          action_id: e.action_id,
          payload: e.payload,
          inserted_at: e.inserted_at
        }
      )

    query =
      if is_integer(exclude_user_id) do
        from([e, u] in base, where: e.user_id != ^exclude_user_id)
      else
        base
      end

    query
    |> Repo.all()
    |> Enum.map(&serialize_event/1)
  end

  defp serialize_event(row) do
    %{
      "id" => row.id,
      "user_id" => row.user_id,
      # A guest's name stands in for a username so `user_filter` ("when Sam
      # RSVPs") matches the same field for accounts and participants alike.
      "username" => row.username || Map.get(row, :actor_name),
      "display_handle" => display_handle(row),
      "signature_name" => row.signature_name || display_handle(row),
      "signature_font" => row.signature_font,
      "action_id" => row.action_id,
      "payload" => row.payload,
      "inserted_at" => DateTime.to_iso8601(row.inserted_at)
    }
  end

  # latest_event is a slim copy of the most recent event — just the
  # fields a trigger expression would compare against. Keep it flat so
  # `$state.live_data.latest_event.username` resolves cleanly.
  defp latest_event_summary(event) when is_map(event) do
    %{
      "user_id" => event["user_id"],
      "username" => event["username"],
      "display_handle" => event["display_handle"],
      "action_id" => event["action_id"],
      "inserted_at" => event["inserted_at"]
    }
  end

  defp display_handle(%{username: u}) when is_binary(u) and u != "", do: u
  defp display_handle(%{actor_name: n}) when is_binary(n) and n != "", do: n
  # Never the email's local part (Sep 2026) – see `User.display_handle/1`.
  defp display_handle(%{signature_name: n}) when is_binary(n) and n != "", do: n
  defp display_handle(_), do: Autogenesis.Accounts.User.fallback_name()

  # ====================================================================
  # CLASSIFICATION + PUSH METADATA
  # ====================================================================

  def classify(_params), do: {:none, :push_only}

  def pubsub_topic_for(build_id) when is_integer(build_id) do
    "build_activity:#{build_id}"
  end
end
