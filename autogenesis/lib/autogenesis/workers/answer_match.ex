defmodule Autogenesis.Workers.AnswerMatch do
  @moduledoc """
  Picks a saved answer for one guest question, once (`Autogenesis.Answers`).

  Out of every request path on purpose: the watchers are pure and the desk
  must not wait on a model. The pick is cached per question, and the event's
  lane is signalled afterwards so a job on Handle it can answer with it.

  A chat question arrives with its message id and runs only while the
  questions job is on Handle it: the chat is where the host already reads it,
  so an answer there is only worth a model call when Mimi will post it
  (ASSISTANT-BLUEPRINT §3.4; owner, Sep 21 2026: chat questions leave the desk).

  A PRIVATE question (a guest's line to the hosts) arrives with its message id
  the same way, and only while the job is Handle it (`HostMessages.ask/5`
  decides). A saved answer that fits goes to the guest in the host's words
  (`HostMessages.answer_saved/3`); none, or a failed look, and the hosts are
  pushed about it as they would have been with the job off – they must never
  go unheard because a model call did.
  """

  use Oban.Worker, queue: :default, max_attempts: 2

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "key" => key, "text" => text} = args}) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = build ->
        {:ok, pick} = Autogenesis.Answers.match(build, key, text)

        case {args["chat_message_id"], args["private_message_id"], pick} do
          {msg_id, _, id} when is_integer(msg_id) and id != "none" ->
            Autogenesis.Care.answer_in_chat(build, msg_id, id)

          {_, msg_id, "none"} when is_integer(msg_id) ->
            private_fallback(args)

          {_, msg_id, id} when is_integer(msg_id) ->
            case Autogenesis.Answers.text_of(build, id) do
              text when is_binary(text) ->
                if Autogenesis.HostMessages.answer_saved(build, msg_id, text) != :ok,
                  do: private_fallback(args)

              _ ->
                private_fallback(args)
            end

          _ ->
            Autogenesis.Workers.MimiLane.signal(build_id)
        end

      _ ->
        :ok
    end

    :ok
  rescue
    e ->
      Logger.warning("AnswerMatch failed: #{Exception.message(e)}")
      private_fallback(args)
      :ok
  end

  def perform(_), do: :ok

  # No saved answer fits, or the look failed: a private question still
  # reaches the hosts – unless it already did when it came in ("notified").
  defp private_fallback(%{"notified" => true}), do: :ok

  defp private_fallback(%{"build_id" => build_id, "private_message_id" => msg_id}) when is_integer(msg_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = build -> Autogenesis.HostMessages.unanswered(build, msg_id)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  defp private_fallback(_), do: :ok

  @doc "Queue a pick for one question (unique per event and question)."
  def enqueue(build_id, key, text, extra \\ %{}) when is_integer(build_id) and is_binary(key) do
    %{"build_id" => build_id, "key" => key, "text" => String.slice(to_string(text), 0, 600)}
    |> Map.merge(extra)
    |> new(unique: [period: 3600, keys: [:build_id, :key], fields: [:worker, :args]])
    |> Oban.insert()

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  A guest's chat message: worth a pick only when it reads as a question, the
  sender is not a host, and the questions job is on Handle it.
  """
  def chat_posted(build, %{id: msg_id, body: body} = _message, sender_is_host?) do
    if not sender_is_host? and is_binary(body) and String.contains?(body, "?") and
         Autogenesis.Manager.handed_over?(build, "questions") and Autogenesis.Answers.approved(build) != [] do
      enqueue(build.id, "chat:#{msg_id}", body, %{"chat_message_id" => msg_id})
    end

    :ok
  rescue
    _ -> :ok
  end
end
