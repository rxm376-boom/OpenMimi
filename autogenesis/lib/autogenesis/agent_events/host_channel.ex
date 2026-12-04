defmodule Autogenesis.AgentEvents.HostChannel do
  @moduledoc false
  alias Autogenesis.AgentEvents
  alias Autogenesis.AgentEvents.Interactions
  alias AutogenesisWeb.BuildChannel
  import Autogenesis.AgentEvents, only: [error: 2]

  def host(id, actor) do
    case AgentEvents.authorize(%{"event_id" => id}, actor) do
      {:ok, %{role: role} = c} when role in ["owner", "cohost"] -> {:ok, c}
      _ -> error("forbidden", "A current event host is required.")
    end
  end

  def scope(actor, needed) do
    if needed in actor.scopes, do: :ok, else: error("insufficient_scope", needed)
  end

  defp socket(c) do
    {ast, surface} = AgentEvents.surface(c)
    Interactions.socket(c, ast, surface)
  end

  def channel(c, event, params) do
    case BuildChannel.handle_in(event, params, socket(c)) do
      {:reply, {:ok, result}, _} ->
        {:ok, result}

      {:reply, {:error, result}, _} when is_map(result) ->
        error(
          to_string(result[:code] || result["code"] || "refused"),
          result[:message] || result["message"] || "The event refused that action."
        )

      _ ->
        error("refused", "The event could not apply that action.")
    end
  end
end
