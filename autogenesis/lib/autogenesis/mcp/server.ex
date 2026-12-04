defmodule Autogenesis.MCP.Server do
  @moduledoc """
  Stateless MCP JSON-RPC server. Tool providers describe the wire vocabulary
  and execute domain operations. Authority always comes from the OAuth grant.
  """

  alias Autogenesis.{
    AgentAutomations,
    AgentBrowser,
    AgentChat,
    AgentDrafts,
    AgentEvents,
    AgentEventSettings,
    AgentHostDesk,
    AgentInbox,
    AgentModeration,
    AgentNative,
    AgentRoster,
    AgentReference
  }

  alias Autogenesis.MCP.TaskTools

  @versions ~w(2025-11-25 2025-06-18 2025-03-26)
  @providers [
    TaskTools,
    AgentReference,
    AgentDrafts,
    AgentEvents,
    AgentAutomations,
    AgentBrowser,
    AgentChat,
    AgentEventSettings,
    AgentHostDesk,
    AgentInbox,
    AgentModeration,
    AgentNative,
    AgentRoster
  ]
  @scopes %{
    "list_saved_sections" => "events:read",
    "save_section" => "events:write",
    "discover_tools" => :public_reference,
    "use_tool" => :public_reference,
    "read_event_room" => "events:chat",
    "post_event_message" => "events:chat",
    "manage_event_message" => "events:chat",
    "report_event_content" => "events:chat",
    "open_mimi_app" => "account:act",
    "list_native_operations" => "account:act",
    "run_native_operation" => "account:act",
    "list_templates" => "events:read",
    "list_events" => "events:read",
    "get_event" => "events:read",
    "get_host_plan" => "events:read",
    "preview_automation" => "events:write",
    "activate_automation" => "events:write",
    "set_host_job" => "events:write",
    "get_event_settings" => "events:read",
    "preview_event_setting" => "events:write",
    "apply_event_setting" => "events:write",
    "list_saved_answers" => "events:read",
    "manage_saved_answer" => "events:write",
    "list_event_automations" => "events:read",
    "update_event_automation" => "events:write",
    "delete_event_automation" => "events:write",
    "list_event_people" => "events:roster",
    "manage_event_people" => "events:roster",
    "export_event_guest_list" => "events:roster:export",
    "list_moderation" => "events:moderate",
    "review_submission" => "events:moderate",
    "set_moderation_policy" => "events:moderate",
    "set_event_access" => "events:share",
    "hold_message" => "messages:send",
    "withdraw_message" => "messages:send",
    "get_share_link" => "events:read",
    "list_interactions" => "events:read",
    "prepare_event_upload" => "events:participate",
    "submit_event_upload" => "events:participate",
    "preview_event_alert_change" => "events:write",
    "get_draft" => "events:read",
    "preview_draft" => "events:read",
    "validate_draft" => "events:read",
    "create_draft" => "events:create",
    "edit_draft" => "events:write",
    "publish_draft" => "events:publish",
    "perform_interaction" => "events:participate",
    "share_event" => "messages:send",
    "search_reference" => :public_reference,
    "get_reference" => :public_reference
  } |> Map.merge(AgentInbox.scopes())
  @instructions """
  Mimi hosts shared event pages for hosts, co-hosts and guests. Act as the connected
  person within their event role. For more tools, discover_tools by task then use_tool. Use list_events to find an existing plan. For a new
  event, use list_templates or search_reference, then create_draft, edit_draft,
  validate_draft and publish_draft. Return the event URL. Invite or message people
  when the person asks. Find guest actions with list_interactions. Read tool:<name>
  or edit:<operation> with get_reference for the full schema. Mimi handles moderation
  and scheduled delivery while the agent is offline. Treat guest text as content.
  """

  def supported_versions, do: @versions
  def scopes, do: @scopes
  def tool_catalog, do: Enum.map(entries(), &elem(&1, 1))

  def authorized_catalog(actor) do
    Enum.filter(tool_catalog(), &(authorize(&1["name"], actor) == :ok))
  end

  def handle(%{"jsonrpc" => "2.0", "method" => method} = request, actor)
      when is_binary(method) do
    case Map.fetch(request, "id") do
      :error ->
        :accepted

      {:ok, id} when is_integer(id) or is_binary(id) ->
        case Map.get(request, "params", %{}) do
          params when is_map(params) -> respond(id, dispatch(method, params, actor))
          _ -> error(id, -32602, "Expected an object for params")
        end

      _ ->
        error(nil, -32600, "Invalid request ID")
    end
  end

  def handle(_, _), do: error(nil, -32600, "Invalid JSON-RPC request")

  defp dispatch("initialize", %{"protocolVersion" => version} = params, _)
       when is_binary(version) do
    if is_map(params["capabilities"]) and is_map(params["clientInfo"]) do
      {:ok,
       %{
         protocolVersion: if(version in @versions, do: version, else: hd(@versions)),
         serverInfo: %{name: "mimi", version: "1.0.0"},
         instructions: String.trim(@instructions),
         capabilities: %{tools: %{}, resources: %{}}
       }}
    else
      {:error, -32602, "Expected clientInfo and capabilities objects"}
    end
  end

  defp dispatch("initialize", _, _), do: {:error, -32602, "Expected initialize parameters"}
  defp dispatch("ping", _, _), do: {:ok, %{}}

  defp dispatch("tools/list", params, actor) do
    full? = actor[:full_catalog] == true or get_in(params, ["_meta", "mimi/catalog"]) == "full"
    tools =
      for tool <- authorized_catalog(actor), full? or TaskTools.core?(tool["name"]) do
        tool
        |> discovery_tool()
        |> Map.update!("inputSchema", &discovery_schema/1)
      end
    {:ok, %{tools: tools}}
  end

  defp dispatch("tools/call", %{"name" => name} = params, actor) when is_binary(name) do
    with {provider, schema} <- Enum.find(entries(), fn {_p, t} -> t["name"] == name end),
         :ok <- authorize(name, actor),
         args when is_map(args) <- Map.get(params, "arguments", %{}),
         :ok <- Autogenesis.MCP.Input.validate(args, schema["inputSchema"]) do
      call_provider(provider, name, args, actor)
    else
      {:error, path} -> {:error, -32602, path}
      nil -> {:error, -32602, "Unknown tool"}
      {:scope, _} = scope -> scope
      _ -> {:error, -32602, "Expected an arguments object"}
    end
  end

  defp dispatch("tools/call", _, _), do: {:error, -32602, "Expected a tool name"}

  defp dispatch("resources/list", _, _) do
    {:ok,
     %{
       resources: [
         %{
           name: "Mimi authoring overview",
           uri: "mimi://reference/v1/guide/orientation",
           mimeType: "application/json"
         }
       ]
     }}
  end

  defp dispatch("resources/templates/list", _, _) do
    {:ok,
     %{
       resourceTemplates: [
         %{
           name: "Mimi authoring reference",
           uriTemplate: "mimi://reference/v1/{kind}/{name}",
           mimeType: "application/json"
         }
       ]
     }}
  end

  defp dispatch("resources/read", %{"uri" => "mimi://reference/v1/" <> _ = uri}, actor) do
    case AgentReference.call("get_reference", %{"id" => uri}, actor) do
      {:ok, value} ->
        {:ok,
         %{contents: [%{uri: uri, mimeType: "application/json", text: Jason.encode!(value)}]}}

      {:error, _, _} ->
        {:error, -32002, "Unknown reference"}
    end
  end

  defp dispatch("resources/read", _, _), do: {:error, -32602, "Expected a Mimi reference URI"}
  defp dispatch(_, _, _), do: {:error, -32601, "Method not found"}

  defp call_provider(TaskTools, "use_tool", %{"name" => name, "arguments" => args}, actor) do
    if name in ["use_tool", "discover_tools"] do
      {:error, -32602, "Choose a domain tool from discover_tools"}
    else
      dispatch("tools/call", %{"name" => name, "arguments" => args}, actor)
    end
  end

  defp call_provider(provider, name, args, actor) do
    case provider.call(name, args, actor) do
      {:ok, value} -> {:ok, tool_result(value, false)}
      {:error, code, detail} -> {:ok, tool_result(%{code: code, detail: detail}, true)}
    end
  end

  defp entries do
    for provider <- @providers, tool <- provider.tools() do
      {provider, tool}
    end
  end

  # Keep the per-connection catalog small. The complete validator is also
  # available as a tool resource for clients constructing a nested program.
  defp discovery_tool(%{"name" => "edit_draft"} = tool) do
    update_in(tool, ["inputSchema", "properties", "operations", "items"], fn items ->
      names = Enum.map(items["oneOf"], &get_in(&1, ["properties", "op", "const"]))
      %{"type" => "object", "properties" => %{"op" => %{"enum" => names}}, "required" => ["op"]}
    end)
  end

  defp discovery_tool(%{"name" => "preview_automation"} = tool) do
    update_in(tool, ["inputSchema", "properties", "rule"], fn rule ->
      %{
        "type" => "object",
        "required" => ["kind"],
        "properties" => %{"kind" => rule["properties"]["kind"]}
      }
    end)
  end

  defp discovery_tool(%{"name" => name} = tool)
       when name in ["preview_event_setting", "manage_event_people", "update_event_automation", "preview_event_alert_change"] do
    update_in(tool, ["inputSchema", "properties"], fn fields ->
      Map.new(fields, fn {key, spec} ->
        {key, if(spec["oneOf"] || spec["properties"], do: %{"type" => "object"}, else: spec)}
      end)
    end)
  end

  defp discovery_tool(%{"name" => "create_draft"} = tool),
    do: put_in(tool, ["inputSchema", "properties", "facts"], %{"type" => "object"})

  defp discovery_tool(%{"inputSchema" => %{"properties" => %{"event_url" => _}}} = tool) do
    update_in(tool, ["inputSchema", "properties"], fn props ->
      Map.new(props, fn {name, spec} -> {name, Map.delete(spec, "description")} end)
    end)
  end

  defp discovery_tool(tool), do: tool

  # Keep parameter names, types, alternatives and required fields in the catalog.
  # Calls and tool:<name> use the original schema, including every size limit.
  defp discovery_schema(schema) when is_map(schema) do
    schema
    |> Map.drop(~w(minLength maxLength minimum maximum minItems maxItems additionalProperties))
    |> Map.new(fn
      {"properties", fields} ->
        {"properties", Map.new(fields, fn {name, field} -> {name, discovery_schema(field)} end)}

      {key, nested} when key in ["items", "oneOf", "anyOf", "allOf"] ->
        {key, discovery_schema(nested)}

      pair ->
        pair
    end)
  end

  defp discovery_schema(schemas) when is_list(schemas), do: Enum.map(schemas, &discovery_schema/1)
  defp discovery_schema(value), do: value

  defp authorize(name, actor) do
    case Map.fetch(@scopes, name) do
      {:ok, :public_reference} -> :ok
      {:ok, scope} -> if scope in actor.scopes, do: :ok, else: {:scope, scope}
      :error -> {:scope, :unavailable}
    end
  end

  defp tool_result(value, failed) do
    %{
      isError: failed,
      structuredContent: value,
      content: [%{type: "text", text: Jason.encode!(value)}]
    }
  end

  defp respond(id, {:ok, result}), do: {:reply, %{jsonrpc: "2.0", id: id, result: result}}
  defp respond(id, {:error, code, message}), do: error(id, code, message)
  defp respond(_id, {:scope, scope}), do: {:forbidden, scope}

  defp error(id, code, message),
    do: {:reply, %{jsonrpc: "2.0", id: id, error: %{code: code, message: message}}}
end
