defmodule Autogenesis.AgentChat do
  @moduledoc "Delegated participation and attendee reporting in an admitted event's shared room."
  alias Autogenesis.{AgentEvents, Moderation}
  alias Autogenesis.AgentEvents.{HostChannel, Interactions, Privacy, Receipt}
  alias Autogenesis.MCP.Input
  alias AutogenesisWeb.BuildChannel.Access

  @salt "mimi-agent-room-v1"
  @ref %{
    "event_id" => %{"type" => "integer", "minimum" => 1, "maximum" => 9_223_372_036_854_775_807},
    "event_url" => %{"type" => "string", "minLength" => 1, "maxLength" => 2048}
  }
  @key %{"type" => "string", "minLength" => 1, "maxLength" => 128}
  @handle %{"type" => "string", "minLength" => 1, "maxLength" => 2048}
  @body %{"type" => "string", "minLength" => 1, "maxLength" => 2000}

  def tools do
    [
      tool(
        "read_event_room",
        "Read visible room messages newest first, or list page and photo items you can report. Handles apply to this viewer and event.",
        %{
          "view" => %{"enum" => ~w(messages reportable_items)},
          "cursor" => @handle,
          "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 50}
        },
        []
      ),
      tool(
        "post_event_message",
        "Speak in the shared room as yourself. A reply to a visible message is posted to the same conversation.",
        %{"body" => @body, "reply_to" => @handle, "idempotency_key" => @key},
        ~w(body idempotency_key)
      ),
      tool(
        "manage_event_message",
        "Edit or delete your own visible room message.",
        %{
          "message" => @handle,
          "operation" => %{"enum" => ~w(edit delete)},
          "body" => @body,
          "idempotency_key" => @key
        },
        ~w(message operation idempotency_key)
      ),
      tool(
        "report_event_content",
        "Report a currently visible message, guestbook entry, review or shared photo for independent review.",
        %{
          "content" => @handle,
          "reason" => %{"enum" => Moderation.reasons()},
          "idempotency_key" => @key
        },
        ~w(content idempotency_key)
      )
    ]
  end

  defp tool(name, description, fields, required),
    do: %{
      "name" => name,
      "description" => description,
      "inputSchema" => %{
        "type" => "object",
        "properties" => Map.merge(@ref, fields),
        "required" => required,
        "oneOf" => [%{"required" => ["event_id"]}, %{"required" => ["event_url"]}],
        "additionalProperties" => false
      }
    }

  def call(name, args, %{scopes: scopes, grant_id: grant} = actor)
      when is_list(scopes) and not is_nil(grant) and is_map(args) do
    with :ok <- HostChannel.scope(actor, "events:chat"),
         %{} = spec <- Enum.find(tools(), &(&1["name"] == name)),
         :ok <- Input.validate(args, spec["inputSchema"]),
         {:ok, c} <- AgentEvents.authorize(args, actor) do
      if name == "read_event_room" do
        read(c, args)
      else
        Receipt.run(actor, args["idempotency_key"], {name, args}, fn ->
          with {:ok, fresh} <- AgentEvents.authorize(args, actor), do: write(name, fresh, args)
        end)
      end
    else
      nil -> AgentEvents.error("unknown_tool", "Unknown room tool.")
      {:error, why} -> AgentEvents.error("invalid_arguments", why)
      other -> other
    end
  end

  def call(_, _, _), do: AgentEvents.error("forbidden", "An event connection is required.")

  defp read(c, args) do
    view = args["view"] || "messages"
    limit = args["limit"] || 20

    with {:ok, offset} <- cursor(c, args["cursor"], view) do
      case view do
        "messages" ->
          with {:ok, page} <- messages(c, limit, offset) do
            cursor =
              if page.has_more and page.messages != [],
                do: seal(c, {:cursor, view, List.last(page.messages).id})

            {:ok,
             %{
               "messages" => Enum.map(page.messages, &message_row(c, &1)),
               "next_cursor" => cursor,
               "can_post" =>
                 is_integer(c.user) and
                   (c.build.chat_closed != true or c.role in ~w(owner cohost))
             }}
          end

        "reportable_items" ->
          items = reportable(c)
          offset = offset || 0

          rows =
            for {target, description, digest} <- Enum.slice(items, offset, limit),
                do:
                  Map.put(
                    description,
                    "content",
                    seal(c, {:item, target, digest})
                  )

          cursor = if offset + limit < length(items), do: seal(c, {:cursor, view, offset + limit})
          {:ok, %{"items" => rows, "next_cursor" => cursor}}
      end
    end
  end

  defp cursor(_, nil, _), do: {:ok, nil}

  defp cursor(c, token, view) do
    case open(c, token) do
      {:ok, {:cursor, ^view, n}} when is_integer(n) and n > 0 -> {:ok, n}
      _ -> unavailable()
    end
  end

  defp messages(c, limit, before) do
    params = if before, do: %{"limit" => limit, "before_id" => before}, else: %{"limit" => limit}
    HostChannel.channel(c, "list_messages", params)
  end

  defp message_row(c, msg) do
    mine = msg.sender_key == to_string(c.identity)

    %{
      "message" => seal(c, {:message, msg.id, fingerprint({msg.body, msg.edited_at})}),
      "body" => public_words(msg.body),
      "author" => public_words(msg.sender.signature_name),
      "mine" => mine,
      "platform" => msg.sender[:mimi] == true,
      "sent_at" => msg.inserted_at,
      "edited_at" => msg.edited_at
    }
  end

  defp message(c, token) do
    with {:ok, {:message, id, digest}} <- open(c, token),
         {:ok, %{messages: [%{id: ^id} = msg]}} <- messages(c, 1, id + 1),
         true <- fingerprint({msg.body, msg.edited_at}) == digest do
      {:ok, msg}
    else
      _ -> unavailable()
    end
  end

  defp write("post_event_message", c, args) do
    with :ok <- reply_visible(c, args["reply_to"]),
         {:ok, %{id: id}} <- HostChannel.channel(c, "send_message", Map.take(args, ["body"])) do
      # Screening can immediately hold the new line. The receipt confirms its
      # submission without promising that it is (or stays) visible in the room.
      {:ok,
       %{
         "outcome" => "posted",
         "message" => seal(c, {:message, id, fingerprint({String.trim(args["body"]), nil})})
       }}
    end
  end

  defp write("manage_event_message", c, args) do
    with {:ok, msg} <- message(c, args["message"]),
         true <-
           msg.sender_key == to_string(c.identity) ||
             AgentEvents.error("forbidden", "Only your own messages can be changed."),
         {:ok, event, params} <- mutation(args, msg.id),
         {:ok, _} <- HostChannel.channel(c, event, params),
         do: {:ok, %{"outcome" => if(event == "delete_message", do: "deleted", else: "edited")}}
  end

  defp write("report_event_content", c, args) do
    with {:ok, target} <- open(c, args["content"]),
         {:ok, event, params} <- report_target(c, target, args["content"]),
         {:ok, _} <- HostChannel.channel(c, event, Map.merge(params, Map.take(args, ["reason"]))) do
      {:ok, %{"outcome" => "reported"}}
    end
  end

  defp mutation(%{"operation" => "edit", "body" => body}, id),
    do: {:ok, "edit_message", %{"id" => id, "body" => body}}

  defp mutation(%{"operation" => "delete"} = args, id) when not is_map_key(args, "body"),
    do: {:ok, "delete_message", %{"id" => id}}

  defp mutation(_, _),
    do:
      AgentEvents.error(
        "invalid_arguments",
        "Provide a body for an edit and only a message for deletion."
      )

  defp reply_visible(_, nil), do: :ok
  defp reply_visible(c, token), do: with({:ok, _} <- message(c, token), do: :ok)

  defp report_target(c, {:message, _, _}, token) do
    with {:ok, msg} <- message(c, token), do: {:ok, "report_message", %{"id" => msg.id}}
  end

  defp report_target(c, {:item, target, digest}, _) do
    with {^target, _description, ^digest} <- List.keyfind(reportable(c), target, 0),
         true <- report_matches?(c, target, digest),
         do: {:ok, "report_item", target},
         else: (_ -> unavailable())
  end

  defp report_target(_, _, _), do: unavailable()

  defp report_matches?(_c, %{"kind" => "photo"}, _digest), do: true

  defp report_matches?(c, %{"collection" => collection, "id" => id}, digest) do
    {_ast, surface} = AgentEvents.surface(c)

    case Autogenesis.Collections.fetch_by_ids(c.build.id, collection, [id], surface) do
      [%{"text" => body}] -> fingerprint(body) == digest
      _ -> false
    end
  end

  defp reportable(c) do
    {ast, surface} = AgentEvents.surface(c)
    socket = Interactions.socket(c, ast, surface)

    photos =
      for item <- Access.memories_payload(c.build, socket)["items"],
          item["mine"] != true and item["hidden"] != true and item["pending"] != true,
          id = item["id"],
          is_binary(id) and id != "",
          do:
            {%{"kind" => "photo", "id" => id},
             %{
               "kind" => "photo",
               "caption" => public_words(item["caption"]),
               "created_at" => public_words(item["at"])
             }, fingerprint({item["caption"], item["url"]})}

    photos ++ Interactions.visible_nodes(c, &entries/2)
  end

  defp entries(%{"type" => type} = node, e) when type in ["Guestbook", "Reviews"] do
    {kind, default} =
      if type == "Reviews", do: {"review", "reviews"}, else: {"guestbook", "guestbook"}

    collection = node["collection"] || default

    with true <- e.role not in ["owner", "cohost"] and is_binary(collection),
         true <- node["data_source"] in [nil, "$state." <> collection],
         true <- Privacy.display_field?(collection, "text", e.socket.assigns.scope_config),
         rows when is_list(rows) <- e.state[collection] do
      rows = rows |> Enum.filter(&is_map/1) |> Enum.sort_by(&(&1["created_at"] || ""), :desc)

      limit =
        case node["limit"] do
          n when is_integer(n) and n > 0 ->
            n

          n when is_binary(n) ->
            case Integer.parse(n) do
              {v, ""} when v > 0 -> v
              _ -> length(rows)
            end

          _ ->
            length(rows)
        end

      for row <- Enum.take(rows, limit),
          id = row["id"],
          is_binary(id) and id != "",
          row["mine"] != true,
          to_string(row["created_by"] || "") != to_string(e.ctx.identity),
          body when is_binary(body) <- [row["text"]],
          do:
            {%{"kind" => kind, "collection" => collection, "id" => id},
             %{"kind" => kind, "text" => public_words(body)}, fingerprint(body)}
    else
      _ -> []
    end
  end

  defp entries(_, _), do: []

  # Native sender projection already applies roster privacy. URLs, contact
  # details, device tokens and private media addresses need no chat tool field.
  defp public_words(value) when is_binary(value) do
    value
    |> String.replace(
      ~r/(?:https?:\/\/|data:|guest:|mailto:|tel:|sms:|facetime:)[^\s]+/iu,
      "[omitted]"
    )
    |> Privacy.without_contacts()
  end

  defp public_words(_), do: nil

  defp fingerprint(value), do: :crypto.hash(:sha256, :erlang.term_to_binary(value))

  defp seal(c, target),
    do: Phoenix.Token.encrypt(AutogenesisWeb.Endpoint, @salt, {c.build.id, c.identity, target})

  defp open(c, token) do
    case Phoenix.Token.decrypt(AutogenesisWeb.Endpoint, @salt, token, max_age: 86_400) do
      {:ok, {event, actor, target}} when event == c.build.id and actor == c.identity ->
        {:ok, target}

      _ ->
        unavailable()
    end
  end

  defp unavailable,
    do:
      AgentEvents.error(
        "content_unavailable",
        "Read the event room again to select a currently visible entry."
      )
end
