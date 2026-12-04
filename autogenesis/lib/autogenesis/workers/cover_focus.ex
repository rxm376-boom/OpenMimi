defmodule Autogenesis.Workers.CoverFocus do
  @moduledoc """
  Finds the point of one event's cover photo that every crop keeps
  (`Autogenesis.CoverFocus`). A download and a libvips read, so off every
  request path; the `thumbs` queue, because it is a nicety that must never take
  a slot from work somebody is waiting on. Unique per event: asked for when a
  cover is set and whenever an event is opened with a cover and no point.
  """

  use Oban.Worker,
    queue: :thumbs,
    max_attempts: 2,
    unique: [period: 600, keys: [:build_id], states: [:available, :scheduled, :executing, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => id}}) when is_integer(id), do: Autogenesis.CoverFocus.run(id)
  def perform(_job), do: {:cancel, :bad_args}
end
