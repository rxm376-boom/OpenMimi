defmodule Autogenesis.Workers.ScheduledMessages do
  @moduledoc """
  UX-AUDIT-3 M9 — sends the host's scheduled messages that are due, once a
  minute (`Autogenesis.ScheduledMessages.sweep/1`).
  """
  use Oban.Worker, queue: :default, max_attempts: 1, unique: [period: 50]

  @impl Oban.Worker
  def perform(_job) do
    Autogenesis.ScheduledMessages.sweep()
    :ok
  end
end
