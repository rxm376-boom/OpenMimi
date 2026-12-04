defmodule Autogenesis.Obs do
  @moduledoc """
  Correlation plumbing for socket/channel logs.

  Every websocket gets a `conn_id` at connect (UserSocket). Channels call
  `channel_meta/2` at the top of `join/3`, which stamps the process's Logger
  metadata — Logger metadata is process-local and a channel IS a process, so
  every subsequent log line from that channel carries the ids. A `build:*` join
  is then attributable to the same connection as the `user:*` join beside it,
  with zero IP archaeology.

  Configure the JSON log formatter (or add `:conn_id, :user_id, :chan` to
  `:console` metadata) to surface these in prod logs.
  """

  def channel_meta(socket, topic) do
    Logger.metadata(
      conn_id: socket.assigns[:conn_id],
      user_id: socket.assigns[:user_id] || socket.assigns[:guest_id],
      chan: topic
    )

    :ok
  rescue
    _ -> :ok
  end
end
