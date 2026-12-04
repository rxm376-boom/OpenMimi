defmodule Autogenesis.LlmResult do
  @moduledoc """
  Runs a published page's model actions through Mimi's job queue.

  ActionExecutor marks the target pending. The channel, mount or schedule
  stages the job in the same transaction as that state change. PageAI writes
  the result to the original audience surface even when every client has
  disconnected. Failures clear the pending flag and preserve the last value.
  """

  require Logger

  alias Autogenesis.Builds.StateServer

  @doc "Persist a published action and its result job together through the event state writer."
  def stage(build_id, surface, state, effects, reply, last_call \\ nil) do
    if Enum.any?(effects, &fill_task/1) do
      {:atomic, fn ->
        {signals, {settled, _clock}} =
          Enum.map_reduce(effects, {state, last_call}, &stage_effect(&1, &2, build_id, surface))

        {settled, reply.(settled, signals)}
      end}
    else
      {state, reply.(state, effects)}
    end
  end

  defp stage_effect(effect, {state, clock} = acc, build_id, surface) do
    case fill_task(effect) do
      nil ->
        {effect, acc}

      work ->
        now = System.system_time(:second)
        case authorize(build_id, clock, now) do
          :ok ->
            Autogenesis.Workers.PageAI.enqueue!(build_id, surface, effect)
            {:page_ai_queued, {state, if(is_integer(clock), do: now)}}

          {:error, message} ->
            settled = merge(state, work.target, {:llm_error, message}, work.append)
            {{:toast, message, "warning"}, {settled, clock}}
        end
    end
  end

  defp authorize(_, last, now) when is_integer(last) and now - last < 5,
    do: {:error, "One moment – try that again in a few seconds."}
  defp authorize(id, _, _), do: Autogenesis.SpamGuard.check_generation_quota(:page_ai, id)

  # Compatibility for an effect already returned by an older mount or worker.
  def run_effects(id, surface, effects, clock \\ nil) do
    if Enum.any?(effects, &fill_task/1) do
      case StateServer.update_on(id, surface, fn state ->
             stage(id, surface, state, effects, fn _, signals -> signals end, clock)
           end) do
        {:ok, signals} -> signals
        {:error, _} -> [{:toast, "Mimi could not save this request.", "error"}]
      end
    else
      effects
    end
  end

  @doc """
  The model call an AI effect needs, as `%{call, target, append}`, or nil for
  any other effect. The call returns the value to write or `{:llm_error, msg}`.
  """
  def fill_task({:llm_prompt, prompt, target, format, append}) do
    %{
      target: target,
      append: append,
      call: fn ->
        case Autogenesis.RuntimeLLM.generate(prompt) do
          {:ok, text} -> decode(text, format)
          # Tagged, NOT the bare string: write/5 must be able to tell a failure
          # from a legitimate text result, or the message overwrites the
          # target's seeded shape.
          {:error, msg} -> {:llm_error, msg}
        end
      end
    }
  end

  def fill_task({:ai_extract, source_url, instruction, schema, target}) do
    %{
      target: target,
      append: false,
      call: fn ->
        case Autogenesis.AI.extract_fields(source_url, instruction, schema) do
          {:ok, data} -> data
          {:error, msg} -> {:llm_error, msg}
        end
      end
    }
  end

  def fill_task(_), do: nil

  # A crash in the call is a failed read, not a block left pending forever.
  def safe(call) do
    call.()
  rescue
    e ->
      Logger.warning("LlmResult: AI step crashed: #{Exception.message(e)}")
      {:llm_error, "That didn't work – try again."}
  end

  @doc """
  Write one result into `target` on `surface` and tell every open page.
  Returns `{:ok, new_state} | {:error, term}`.
  """
  def write(build_id, surface, target, result, append) do
    case StateServer.update_on(build_id, surface, fn stored ->
           ns = merge(stored, target, result, append)
           {ns, ns}
         end) do
      {:ok, new_state} = ok ->
        AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, surface, new_state})
        ok

      other ->
        other
    end
  end

  @doc false
  def merge(stored, target, result, append) do
    existing = Map.get(stored, target)

    cond do
      # The read failed. Leave the target ALONE and record why. This used to
      # write the error sentence straight into `target`, so a key seeded as
      # {summary, columns, chart_data} became the string "Couldn't read that
      # image." — every sub-path then resolved to nil and the UI sat on its
      # empty state forever with nothing logged and no toast. <target>_error
      # gives the app something it can actually bind an Alert to.
      match?({:llm_error, _}, result) ->
        {:llm_error, msg} = result

        stored
        |> Map.put("#{target}_pending", false)
        |> Map.put("#{target}_error", msg)

      # Shape guard: a structured target never degrades to a bare string. A
      # model that answers with prose where a map was seeded is a failed read,
      # not a new value.
      is_binary(result) and (is_map(existing) or is_list(existing)) ->
        stored
        |> Map.put("#{target}_pending", false)
        |> Map.put("#{target}_error", "The reader returned an unexpected shape.")

      true ->
        merged =
          if append and is_list(result) do
            base = if is_list(existing), do: existing, else: []
            base ++ result
          else
            result
          end

        stored
        |> Map.put(target, merged)
        |> Map.put("#{target}_pending", false)
        |> Map.delete("#{target}_error")
    end
  end

  # When an llm_prompt declares "format":"json", parse the model's output into
  # structured data (list/map) so the UI can render and interact with it (e.g. a
  # quiz with tappable options). Strips ```json fences; on ANY parse failure
  # returns [] so the UI shows its empty state instead of a raw blob.
  @doc false
  def decode(text, "json") do
    cleaned =
      text
      |> String.replace("```json", "")
      |> String.replace("```", "")
      |> String.trim()

    case Jason.decode(cleaned) do
      {:ok, decoded} -> decoded
      _ -> []
    end
  end

  def decode(text, _), do: text
end
