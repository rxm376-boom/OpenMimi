defmodule Autogenesis.Workers.BuildRunner do
  @moduledoc """
  Runs LLM build generation + evolution on the bounded `:builds` Oban queue.

  Replaces unsupervised `Task.start`. Why this scales WITHOUT hurting latency:

    * The queue's concurrency is set near Anthropic's sustainable ceiling, so
      under normal load every job starts immediately (sub-second NOTIFY pickup)
      — no queue wait, latency unchanged. The cap only engages during a spike,
      exactly where the old `Task.start` would otherwise drive Anthropic into
      429s. Backpressure converts tail-FAILURES into tail-WAITS.
    * Retries: a transient crash (API blip) is retried with backoff instead of
      silently dying. A deterministic give-up still completes-with-fallback in
      `finalize_*` (no exception → no wasted retry).
    * Crash visibility: a job that dies is recorded by Oban, not swallowed.
    * Survives deploys/restarts: queued builds aren't lost.

  Args are JSON (build_id, prompt, user_id, user_context, attachments) — the
  worker just dispatches to `Builds`, which reloads the build row by id.
  """

  use Oban.Worker, queue: :builds, max_attempts: 3

  import Ecto.Query

  # One event's asks in order – see `older_ask_waiting?/1`.
  @ask_wait_s 3
  @ask_wait_max_s 900
  @live_states ~w(available scheduled executing retryable)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"kind" => "evolve"} = args, attempt: attempt, max_attempts: max} = job) do
    if older_ask_waiting?(job),
      do: {:snooze, @ask_wait_s},
      else: Autogenesis.Builds.run_evolution(args, attempt, max)
  end

  # Edit Mode publish gate: ship a staged draft through the evolve pipeline
  # (smoke check can call fix_code — an LLM call — hence the queue).
  def perform(%Oban.Job{
        args: %{"kind" => "publish_draft"} = args,
        attempt: attempt,
        max_attempts: max
      }) do
    Autogenesis.Builds.run_draft_publish(args, attempt, max)
  end

  def perform(%Oban.Job{args: args, attempt: attempt, max_attempts: max}) do
    Autogenesis.Builds.run_generation(args, attempt, max)
  end

  # ONE EVENT'S ASKS RUN IN THE ORDER THEY WERE ASKED (AI-DOOR audit, Sep 30
  # 2026). Make it yours' Ask box sends every ask at once – the host can type
  # the next while Mimi works, close the app, or ask from another device – and
  # the order is kept HERE, where it survives all three: an ask from the box
  # (it carries a token) waits while an older ask for the same event is still
  # waiting or running. "Make it blue" then "now bigger" must not land the
  # other way round, and two asks read against one draft would each land a
  # page without the other. Oldest first by job id; an older ask that died or
  # was withdrawn leaves the live states and stops holding the line. Bounded:
  # after @ask_wait_max_s an ask runs anyway, so nothing can wait forever.

  @doc false
  def older_ask_waiting?(%Oban.Job{id: id, args: %{"ask" => ask, "build_id" => build_id}} = job)
      when is_binary(ask) and ask != "" and is_integer(id) do
    waited = if job.inserted_at, do: DateTime.diff(DateTime.utc_now(), job.inserted_at), else: 0

    waited < @ask_wait_max_s and
      Autogenesis.Repo.exists?(
        from j in Oban.Job,
          where:
            j.worker == "Autogenesis.Workers.BuildRunner" and j.id < ^id and j.state in @live_states and
              fragment("?->>'kind' = 'evolve'", j.args) and
              fragment("(?->>'build_id')::bigint = ?", j.args, ^build_id) and
              fragment("coalesce(?->>'ask', '') <> ''", j.args)
      )
  rescue
    _ -> false
  end

  def older_ask_waiting?(_job), do: false

  @doc """
  Withdraw an ask that has not started (the × on a waiting ask in the box).
  `true` when one was withdrawn.
  """
  def withdraw_ask(build_id, ask) when is_integer(build_id) and is_binary(ask) and ask != "" do
    query =
      from j in Oban.Job,
        where:
          j.worker == "Autogenesis.Workers.BuildRunner" and j.state in ["available", "scheduled", "retryable"] and
            fragment("(?->>'build_id')::bigint = ?", j.args, ^build_id) and
            fragment("?->>'ask' = ?", j.args, ^ask)

    case Oban.cancel_all_jobs(query) do
      {:ok, n} when n > 0 -> true
      _ -> false
    end
  rescue
    _ -> false
  end

  def withdraw_ask(_build_id, _ask), do: false
end
