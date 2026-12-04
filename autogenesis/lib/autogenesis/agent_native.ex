defmodule Autogenesis.AgentNative do
  @moduledoc """
  Bounded, short-lived access to the same Phoenix channels used by the app,
  for an account that explicitly delegated native actions to an assistant.
  """
  alias Autogenesis.{AgentBrowser, AgentEvents}
  alias Autogenesis.AgentEvents.Receipt
  alias Autogenesis.AgentNative.{Catalog, Transport}
  alias Autogenesis.MCP.Input

  @catalog "list_native_operations"
  @run "run_native_operation"
  @channel %{"enum" => ["account", "event"]}
  @name %{"type" => "string", "minLength" => 1, "maxLength" => 100}
  @text %{"type" => "string", "minLength" => 1, "maxLength" => 128}

  def tools do
    [
      tool(
        @catalog,
        "Find native app operations and their argument names. Search by channel and partial operation name. Operations that require direct sign-in, checkout or a visual preview identify their transport.",
        %{
          "channel" => @channel,
          "search" => %{"type" => "string", "maxLength" => 100},
          "offset" => %{"type" => "integer", "minimum" => 0},
          "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 50}
        },
        ["channel"]
      ),
      tool(
        @run,
        "Perform native operations as the connected account, in order on one real channel. An event needs event_id. Each step has operation and optional arguments. Stops on first error; completed steps stand. Native delivery and moderation apply. Returns acknowledgments and selected data; use specific MCP read tools for richer results. Retry the same key for a receipt, or use a fresh key for a fresh read.",
        %{
          "channel" => @channel,
          "event_id" => %{"type" => "integer", "minimum" => 1},
          "invite" => @text,
          "share_token" => @text,
          "idempotency_key" => @text,
          "steps" => %{
            "type" => "array",
            "minItems" => 1,
            "maxItems" => 8,
            "items" =>
              object(%{"operation" => @name, "arguments" => %{"type" => "object"}}, ["operation"])
          }
        },
        ~w(channel steps idempotency_key)
      )
    ]
  end

  defp tool(name, description, properties, required),
    do: %{
      "name" => name,
      "description" => description,
      "inputSchema" => object(properties, required)
    }

  defp object(properties, required),
    do: %{
      "type" => "object",
      "properties" => properties,
      "required" => required,
      "additionalProperties" => false
    }

  def call(name, args, %{scopes: scopes, user_id: user, grant_id: grant} = actor)
      when name in [@run, @catalog] and is_list(scopes) and is_integer(user) and is_integer(grant) and
             is_map(args) do
    with true <- "account:act" in scopes,
         {:ok, %{user_id: ^user, scopes: actual}} <- Autogenesis.MCP.OAuth.active_actor(grant),
         true <- "account:act" in actual,
         true <-
           IO.iodata_length(Jason.encode_to_iodata!(args)) <= 65_536 ||
             {:error, "Maximum request size is 64 KiB."},
         :ok <- Input.validate(args, Enum.find(tools(), &(&1["name"] == name))["inputSchema"]) do
      if name == @catalog, do: {:ok, Catalog.list(args)}, else: run(args, actor)
    else
      {:error, msg} when is_binary(msg) -> AgentEvents.error("invalid_arguments", msg)
      _ -> AgentEvents.error("insufficient_scope", "account:act")
    end
  end

  def call(_, _, _), do: AgentEvents.error("insufficient_scope", "account:act")

  defp run(args, actor) do
    channel = args["channel"]

    with {:ok, topic} <- topic(channel, args, actor),
         nil <- Enum.find(args["steps"], &(not Catalog.runnable?(channel, &1["operation"]))) do
      key = args["idempotency_key"]
      unique = make_ref()
      # Store status only. A replay after a membership change never releases
      # data previously read from an account or event.
      try do
        result =
          Receipt.run(actor, key, {@run, args}, fn ->
            with {:ok, steps} <-
                   invoke(actor, topic, Map.take(args, ~w(invite share_token)), args["steps"]) do
              Process.put(unique, steps)
              {:ok, %{"steps" => Enum.map(steps, &Map.take(&1, ~w(operation status)))}}
            end
          end)

        case {result, Process.get(unique)} do
          {{:ok, receipt}, nil} ->
            outcome(Map.put(receipt, "replayed", true))

          {{:ok, receipt}, steps} ->
            outcome(Map.merge(receipt, %{"steps" => steps, "replayed" => false}))

          {other, _} ->
            other
        end
      after
        Process.delete(unique)
      end
    else
      {:error, _, _} = e ->
        e

      %{"operation" => op} ->
        AgentEvents.error(
          "unsupported_native_operation",
          "Use list_native_operations to find a supported operation or its designated flow: #{op}"
        )
    end
  end

  defp outcome(receipt) do
    case List.last(receipt["steps"]) do
      %{"status" => "error"} -> {:error, "native_operation_failed", receipt}
      %{"status" => "outcome_unknown"} -> {:error, "outcome_unknown", receipt}
      _ -> {:ok, receipt}
    end
  end

  defp topic("account", args, %{user_id: user}) do
    if Map.take(args, ~w(invite share_token event_id)) == %{},
      do: {:ok, "user:#{user}"},
      else:
        AgentEvents.error("invalid_arguments", "Event admission fields require an event channel.")
  end

  defp topic("event", %{"event_id" => id}, _), do: {:ok, "build:#{id}"}

  defp topic(_, _, _),
    do: AgentEvents.error("invalid_arguments", "Supply event_id for the event channel.")

  defp invoke(actor, topic, join, steps) do
    with {:ok, %{"url" => url}} <- AgentBrowser.call("open_mimi_app", %{}, actor),
         "agent_session=" <> handle <- URI.parse(url).fragment,
         {:ok, %{"token" => token}} <- AgentBrowser.redeem(handle) do
      try do
        # The channel monitors its transport process. It closes even on a
        # timeout, and no native session credential leaves this request.
        task =
          Task.async(fn ->
            try do
              Transport.run(token, topic, join, steps)
            rescue
              _ -> unknown()
            catch
              :exit, _ -> unknown()
            end
          end)

        case Task.yield(task, 30_000) || Task.shutdown(task, :brutal_kill) do
          {:ok, result} -> result
          _ -> unknown()
        end
      after
        AgentBrowser.end_session(token)
      end
    else
      {:error, _, _} = e -> e
      _ -> AgentEvents.error("grant_expired", "Reconnect this account.")
    end
  end

  defp unknown,
    do:
      AgentEvents.error(
        "outcome_unknown",
        "Mimi could not confirm the outcome. Read the current account or event before trying another action."
      )
end
