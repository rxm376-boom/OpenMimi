defmodule Autogenesis.AgentEvents.Media do
  @moduledoc "Use the event's native upload and submission checks for a delegated participant."
  alias Autogenesis.{AgentEvents, AgentEvents.Interactions}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.{Access, Support, Writes}

  def prepare(context, args) do
    with {:ok, socket} <- open_drop(context) do
      if String.starts_with?(args["content_type"], "video/") do
        case BuildChannel.handle_in(
               "request_memory_video_upload",
               Map.take(args, ["size"]),
               socket
             ) do
          {:reply, {:ok, urls}, _} ->
            {:ok,
             %{
               "protocol" => "tus",
               "upload_url" => urls["tus_url"],
               "file_url" => urls["playback_url"],
               "kind" => "video"
             }}

          reply ->
            refused(reply)
        end
      else
        params = Map.take(args, ~w(filename content_type size))

        case BuildChannel.handle_in("request_memory_upload_url", params, socket) do
          {:reply, {:ok, urls}, _} ->
            kind = if params["content_type"] == "application/pdf", do: "file", else: "image"

            {:ok,
             %{
               "protocol" => "put",
               "upload_url" => urls.upload_url,
               "file_url" => urls.file_url,
               "kind" => kind,
               "content_type" => params["content_type"],
               "size" => params["size"]
             }}

          reply ->
            refused(reply)
        end
      end
    end
  end

  def submit(context, args) do
    with {:ok, socket} <- open_drop(context) do
      case BuildChannel.handle_in("memory_add", Map.take(args, ~w(url kind caption)), socket) do
        {:reply, {:ok, _}, _} -> {:ok, %{"outcome" => "submitted"}}
        reply -> refused(reply)
      end
    end
  end

  defp open_drop(context) do
    {surface_ast, surface} = AgentEvents.surface(context)
    socket = Interactions.socket(context, surface_ast, surface)
    build = context.build

    cond do
      Writes.authorize_called_off(build, context.identity) != :ok ->
        AgentEvents.error("called_off", "This event was called off.")

      not Access.platform_drop_open_for_adds?(Support.decode_ast(build), build) ->
        AgentEvents.error("drop_closed", "This event’s shared drop is closed.")

      not is_integer(context.user) and not Access.guest_adds?(build, socket) ->
        AgentEvents.error("sign_in", "Sign in to add to this event.")

      true ->
        {:ok, socket}
    end
  end

  defp refused({:reply, {:error, reason}, _}) do
    AgentEvents.error(
      to_string(reason[:code] || "upload_refused"),
      reason[:message] || "Mimi could not accept this upload."
    )
  end
end
