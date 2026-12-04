defmodule Autogenesis.AgentNative.Transport do
  @moduledoc false
  alias AutogenesisWeb.AgentBrowserSocket, as: Socket

  def run(token, topic, join, steps) do
    config = %{
      endpoint: AutogenesisWeb.Endpoint,
      transport: :mcp,
      options: [serializer: [{Phoenix.Socket.V2.JSONSerializer, "~> 2.0.0"}]],
      params: %{"vsn" => "2.0.0"},
      connect_info: %{auth_token: token}
    }

    with {:ok, pending} <- Socket.connect(config),
         {:ok, initial} <- Socket.init(pending),
         {:ok, joined, "ok", _join_payload} <- frame(initial, topic, "1", "phx_join", join) do
      steps
      |> Enum.with_index(2)
      |> Enum.reduce_while({joined, []}, fn {step, index}, {state, done} ->
        name = step["operation"]

        case frame(state, topic, Integer.to_string(index), name, step["arguments"] || %{}) do
          {:ok, next, status, payload} ->
            result = %{
              "operation" => name,
              "status" => status,
              "result" => Autogenesis.AgentNative.Projection.reply(name, status, payload)
            }

            if status == "ok",
              do: {:cont, {next, [result | done]}},
              else: {:halt, {next, [result | done]}}

          _ ->
            {:halt, {state, [%{"operation" => name, "status" => "outcome_unknown"} | done]}}
        end
      end)
      |> then(fn {state, done} ->
        Socket.terminate(:normal, state)
        {:ok, Enum.reverse(done)}
      end)
    else
      _ ->
        {:error, "native_join_denied",
         %{"message" => "Mimi could not open this channel for the connected account."}}
    end
  end

  defp frame(state, topic, ref, name, args) do
    message = {Jason.encode!(["1", ref, topic, name, args]), [opcode: :text]}

    receive_reply(
      Socket.handle_in(message, state),
      topic,
      ref,
      System.monotonic_time(:millisecond) + 8_000
    )
  end

  defp receive_reply({:reply, _, {:text, bytes}, state}, topic, ref, deadline),
    do: read_frame(bytes, state, topic, ref, deadline)

  defp receive_reply({:push, {:text, bytes}, state}, topic, ref, deadline),
    do: read_frame(bytes, state, topic, ref, deadline)

  defp receive_reply({:ok, state}, topic, ref, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining > 0 do
      receive do
        event -> receive_reply(Socket.handle_info(event, state), topic, ref, deadline)
      after
        remaining -> :timeout
      end
    else
      :timeout
    end
  end

  defp receive_reply(_, _, _, _), do: :closed

  defp read_frame(bytes, state, topic, ref, deadline) do
    case Jason.decode(IO.iodata_to_binary(bytes)) do
      {:ok, [_, ^ref, ^topic, "phx_reply", %{"status" => status, "response" => response}]} ->
        {:ok, state, status, response}

      {:ok, [_, _, ^topic, event, _]} when event in ["phx_error", "phx_close"] ->
        :closed

      _ ->
        receive_reply({:ok, state}, topic, ref, deadline)
    end
  end
end
