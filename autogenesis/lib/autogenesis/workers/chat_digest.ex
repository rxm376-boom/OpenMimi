defmodule Autogenesis.Workers.ChatDigest do
  @moduledoc """
  The email half of `Autogenesis.ChatDelivery`, debounced per build.

  A conversation is a burst, and an email per line is an inbox flood. The
  write path signals on every post; the job runs a while after the burst
  starts and is unique per build for that window, so a thread of twenty
  messages is one pass — and the pass itself holds each person to one email
  per cooldown and to what they have not already read.

  The decisions live in `ChatDelivery.digest/1`; this is only the timer.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  # Long enough that somebody reading along in the app has marked it read
  # before anybody is emailed about it; short enough that a guest without the
  # app hears about a question the same afternoon.
  @debounce_seconds 600
  @unique_seconds 600

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id}}) do
    case as_id(build_id) do
      nil -> :ok
      id -> Autogenesis.ChatDelivery.digest(id)
    end

    :ok
  end

  def perform(_job), do: :ok

  @doc "Queue an email pass for this build. Best-effort by construction."
  def signal(build_id, delay \\ @debounce_seconds)

  def signal(build_id, delay) when is_integer(build_id) and is_integer(delay) do
    %{"build_id" => build_id}
    |> __MODULE__.new(
      schedule_in: max(delay, 1),
      unique: [period: @unique_seconds, fields: [:worker, :args], states: [:available, :scheduled]]
    )
    |> Oban.insert()
  rescue
    e ->
      Logger.debug("ChatDigest signal failed for build #{build_id}: #{inspect(e)}")
      {:error, :enqueue_failed}
  end

  def signal(_, _), do: :ok

  defp as_id(id) when is_integer(id), do: id

  defp as_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp as_id(_), do: nil
end
