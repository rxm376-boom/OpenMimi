defmodule Autogenesis.Workers.HostNews do
  @moduledoc """
  The wait behind `Autogenesis.HostNews`' two settling kinds. Five answers in a
  minute, or a flurry of stickers, is one line to the host — so the write paths
  signal, and this job runs a couple of minutes later, unique per build AND
  kind. Same arrangement as `Workers.Room`, with a host's pace rather than a
  room's: short enough that "Sam's coming" is still news.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  @debounce_seconds 120
  @unique_seconds 240

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "kind" => kind}}) when is_integer(build_id) and is_binary(kind) do
    Autogenesis.HostNews.settle(build_id, kind)
  end

  def perform(_job), do: :ok

  @doc "Queue a settle for this build and kind. Best-effort by construction."
  def signal(build_id, kind) when is_integer(build_id) and is_binary(kind) do
    %{"build_id" => build_id, "kind" => kind}
    |> __MODULE__.new(
      schedule_in: @debounce_seconds,
      unique: [period: @unique_seconds, fields: [:worker, :args], states: [:available, :scheduled]]
    )
    |> Oban.insert()
  rescue
    e ->
      Logger.debug("HostNews signal failed for build #{build_id}: #{inspect(e)}")
      {:error, :enqueue_failed}
  end

  def signal(_, _), do: :ok
end
