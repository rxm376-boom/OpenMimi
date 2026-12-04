defmodule Autogenesis.Workers.AnnounceAuto do
  @moduledoc """
  THE CHANGE NOTICE, SENT BY MIMI (Sep 17 2026) — only when the host handed
  the `announce` family over ("let Mimi handle it all", or its own switch).

  `Announce.record_change/2` schedules this after every material change; it
  sends once the edits have been quiet for `Announce.auto_delay_s/0`. Three
  nudges to the time in an afternoon are one message, because each change
  pushes the send back and the watermark answers with the NET change.

  Every check is re-made at send time, never trusted from the schedule: still
  handed over, still something owed, not called off, and quiet long enough.
  Anything else and it does nothing — the desk row is still standing for the
  host, exactly as it is when the family is theirs.

  NOT A FOURTH ENGINE: no rules, no schedule of its own. Armed only by the one
  write that needs it, like `Workers.ShapeCheck`.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  alias Autogenesis.{Announce, Sandbox}

  @doc "Ask again in `delay_s` seconds."
  def schedule(build_id, delay_s) when is_integer(build_id) do
    %{"build_id" => build_id}
    |> new(schedule_in: max(delay_s, 1))
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.warning("AnnounceAuto.schedule failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  @doc """
  THE DECISION, pure: `:send`, `{:wait, seconds}` or `:skip`. `quiet_s` is how
  long since the last material change (nil when unknown).
  """
  def decide(auto?, pending?, cancelled?, quiet_s, delay_s) do
    cond do
      not auto? or not pending? or cancelled? -> :skip
      is_integer(quiet_s) and quiet_s < delay_s -> {:wait, delay_s - quiet_s}
      true -> :send
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id}}) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)

    quiet_s =
      case Announce.last_change_at(build_id) do
        %DateTime{} = t -> DateTime.diff(DateTime.utc_now(), t)
        _ -> nil
      end

    case decide(Announce.auto?(build), Announce.pending(build) != nil, not is_nil(Map.get(build, :cancelled_at)), quiet_s, Announce.auto_delay_s()) do
      :send ->
        send_through_gate(build)

      # A later edit armed its own job, due after this one — that job sends.
      # Re-arming here too would only pile up jobs that find nothing owed.
      {:wait, _s} ->
        :ok

      :skip ->
        :ok
    end

    :ok
  rescue
    e ->
      Logger.warning("AnnounceAuto failed for build #{inspect(build_id)}: #{Exception.message(e)}")
      :ok
  end

  def perform(_job), do: :ok

  # ASSISTANT-BLUEPRINT §4.2: the host may have stopped this notice, or
  # rewritten it, from Coming up while it settled.
  defp send_through_gate(build) do
    pending = Announce.pending(build)
    key = Announce.intent_key(pending)

    gate = if key, do: Autogenesis.Intents.gate(build, key), else: :go

    case gate do
      :stop ->
        :ok

      _ ->
        words = if match?({:go, _}, gate), do: elem(gate, 1)

        case Announce.send_notice(build, words, auto: true) do
          {:ok, summary} ->
            if key do
              Autogenesis.Intents.record_sent(build, key, %{
                job: "announce",
                title: "What changed",
                words: words || (pending && pending[:draft]),
                audience: "everyone on the event",
                recipients: pending && pending[:count],
                result: if(is_binary(summary), do: summary)
              })
            end

          _ ->
            :ok
        end
    end
  end
end
