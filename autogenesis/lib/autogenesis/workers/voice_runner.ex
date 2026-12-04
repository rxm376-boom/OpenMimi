defmodule Autogenesis.Workers.VoiceRunner do
  @moduledoc """
  ASKING-PLAN §2 — runs `Autogenesis.VoicePass` for a new event, off the
  create path.

  Queued where the page is composed (`AI.compose_from_shell` and the builder
  lane) with the page's own opening words in its args, because the row may
  not hold the finished page yet when the job starts. Unique per event for a
  day: intake can run twice for one event, and a second voicing is spend, not
  variety. An event that already has voiced lines is left alone – including
  one run again from an earlier event, which carried its words.

  Failure is quiet and final: the platform's own lines are correct, so a pass
  that did not answer costs the event nothing.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  alias Autogenesis.{Sandbox, VoicePass, Words}

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id} = args}) do
    started = System.monotonic_time(:millisecond)

    try do
      with true <- VoicePass.enabled?(),
           %{} = build <- Sandbox.get_build(build_id),
           false <- Words.voiced_already?(build.id) do
        page = List.wrap(args["page"])

        case VoicePass.run(build, page) do
          {:ok, %{offered: offered, kept: kept, usage: usage}} ->
            track(build, true, offered, kept, usage, System.monotonic_time(:millisecond) - started)

          _ ->
            track(build, false, map_size(VoicePass.offer()), 0, %{}, System.monotonic_time(:millisecond) - started)
        end
      end
    after
      # However it ended, the desk stops waiting (LLM-CALLS-PLAN D).
      finished(build_id)
    end

    :ok
  end

  def perform(_job), do: :ok

  @doc "Queue the pass for one event, with the page's own words to match."
  def enqueue(build_id, page_lines \\ [])

  def enqueue(build_id, page_lines) when is_integer(build_id) do
    if VoicePass.enabled?() do
      %{"build_id" => build_id, "page" => page_lines |> List.wrap() |> Enum.filter(&is_binary/1) |> Enum.take(10)}
      |> __MODULE__.new(unique: [period: 86_400, fields: [:worker, :args], keys: [:build_id]])
      |> Oban.insert()
      |> case do
        # The desk waits over its messages from now until the pass ends. Not
        # for a second queueing of the same event, which runs nothing new.
        {:ok, %Oban.Job{conflict?: false}} -> VoicePass.mark_writing(build_id)
        _ -> :ok
      end
    else
      :ok
    end
  rescue
    e ->
      Logger.warning("VoiceRunner enqueue failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def enqueue(_, _), do: :ok

  # The pass is over: the desk stops waiting, and every host with the event
  # open is told (their sockets only), so the messages redraw with the
  # event's own words.
  defp finished(build_id) do
    VoicePass.done_writing(build_id)

    case Sandbox.get_build(build_id) do
      %{} = build ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(
          build_id,
          {:host_chat, "words_voiced", %{}, Autogenesis.HostChat.team_ids(build)}
        )

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  # What it cost and what it kept – the one row that says whether the pass
  # earns its call (ASKING-PLAN §7).
  defp track(build, ok?, offered, kept, usage, ms) do
    Autogenesis.Funnel.track("voice_pass", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{
        "ok" => ok?,
        "offered" => offered,
        "kept" => kept,
        "fell_back" => offered - kept,
        "input_tokens" => Map.get(usage, :input_tokens) || 0,
        "output_tokens" => Map.get(usage, :output_tokens) || 0,
        "archetype" => Map.get(build, :archetype) || "",
        # LLM-CALLS-PLAN D: how long the host's desk waited.
        "ms" => ms
      }
    })
  end
end
