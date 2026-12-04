defmodule Autogenesis.Workers.PageAI do
  @moduledoc "Complete a published page's persisted model action on Mimi, independently of its author or client."
  use Oban.Worker, queue: :default, max_attempts: 5
  import Ecto.Query
  alias Autogenesis.{LlmResult, Repo, Sandbox}
  alias Autogenesis.Builds.StateServer

  def enqueue!(id, surface, effect) do
    [type | args] = Tuple.to_list(effect)

    %{"build_id" => id, "surface" => surface, "effect" => [Atom.to_string(type) | args]}
    |> new()
    |> Oban.insert!()
  end

  @impl true
  def perform(%Oban.Job{id: id}) do
    case Repo.get(Oban.Job, id) do
      %Oban.Job{meta: %{"page_ai_applied" => true}} -> :ok
      %Oban.Job{} = job -> finish(job)
      nil -> :ok
    end
  end

  defp finish(%Oban.Job{args: %{"build_id" => id, "surface" => surface, "effect" => args}} = job) do
    case {Sandbox.get_build(id), task(args)} do
      {%{}, %{} = work} ->
        result =
          if job.state == "discarded" do
            {:llm_error, "Mimi couldn't complete this request. Try again."}
          else
            LlmResult.safe(work.call)
          end

        case StateServer.update_on(id, surface, fn current ->
               {:atomic,
                fn ->
                  # Claim once and remove the transient prompt/upload address in
                  # the same transaction that writes the visible result.
                  changed = mark_applied(job)

                  state =
                    if changed == 1,
                      do: LlmResult.merge(current, work.target, result, work.append),
                      else: current

                  {state, state}
                end}
             end) do
          {:ok, state} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(
              id,
              {:app_state_changed, surface, state}
            )

            :ok

          {:error, _} = error ->
            error
        end

      _ ->
        mark_applied(job)
        :ok
    end
  end

  defp mark_applied(job) do
    {count, _} =
      Repo.update_all(
        from(j in Oban.Job,
          where: j.id == ^job.id and fragment("NOT jsonb_exists(?, 'page_ai_applied')", j.meta)
        ),
        set: [
          meta: Map.put(job.meta, "page_ai_applied", true),
          args: Map.delete(job.args, "effect")
        ]
      )

    count
  end

  defp task(["llm_prompt", prompt, target, format, append]),
    do: LlmResult.fill_task({:llm_prompt, prompt, target, format, append})

  defp task(["ai_extract", url, instruction, schema, target]),
    do: LlmResult.fill_task({:ai_extract, url, instruction, schema, target})

  defp task(_), do: nil

  # This queue uses the basic Oban engine. Recover only our own interrupted
  # jobs, after a window longer than all supported page requests and uploads.
  def recover(now) do
    cutoff = DateTime.add(now, -15, :minute)
    worker = Oban.Worker.to_string(__MODULE__)

    # If the database couldn't accept the result across every attempt, clear
    # the pending flag when it recovers without making another provider call.
    from(j in Oban.Job,
      where:
        j.worker == ^worker and j.state == "discarded" and
          fragment("NOT jsonb_exists(?, 'page_ai_applied')", j.meta),
      order_by: j.id,
      limit: 50
    )
    |> Repo.all()
    |> Enum.each(&finish/1)

    Repo.update_all(
      from(j in Oban.Job,
        where: j.worker == ^worker and j.state == "executing" and j.attempted_at < ^cutoff,
        update: [
          set: [
            state: "available",
            max_attempts: fragment("GREATEST(?, ? + 1)", j.max_attempts, j.attempt)
          ]
        ]
      ),
      []
    )
  end
end
