defmodule Autogenesis.AgentEvents.Delivery do
  @moduledoc """
  The durable outbox for a held agent broadcast. An intent owns one delivery id
  and a retriable Oban job. An interrupted provider call cannot safely be
  repeated, since a guest's mail service may have accepted it before the crash.
  """
  use Oban.Worker, queue: :default, max_attempts: 20
  import Ecto.Query

  alias Autogenesis.{
    AgentEvents.Host,
    AgentEvents.MessageQuota,
    Intents,
    Repo,
    Sandbox,
    SentMessages
  }

  alias Autogenesis.AutomationLog.Event
  alias Autogenesis.Intents.Intent
  alias AutogenesisWeb.BuildChannel.{Access, Writes}

  # A manual send uses the same persisted job as its scheduled counterpart.
  # Run it immediately for feedback; a concurrent Oban worker can win safely.
  def deliver(build, row) do
    with {:ok, _} <- enqueue(build.id, row.id) do
      case process(row.id) do
        :ok -> :ok
        :skipped -> :skipped
        _ -> :error
      end
    end
  end

  def enqueue(build_id, id) do
    Repo.transaction(fn ->
      row =
        Repo.one!(
          from i in Intent,
            where: i.id == ^id and i.build_id == ^build_id and i.verb == "agent_message",
            lock: "FOR UPDATE"
        )

      if row.state == "held" do
        {:ok, _} =
          Intents.mark(row, "queued", %{
            broadcast_id: SentMessages.new_id(),
            result: "Queued for delivery"
          })

        {:ok, _} = %{"id" => id} |> new() |> Oban.insert()
      end
    end)
  end

  @impl true
  def perform(%Oban.Job{args: %{"id" => id}}) do
    case process(id) do
      :in_flight -> {:snooze, 60}
      _ -> :ok
    end
  end

  @doc false
  def process(id, authorize \\ &authorized?/2, submit \\ &submit/3) do
    {:ok, claim} =
      Repo.transaction(fn ->
        build_id =
          Repo.one(
            from i in Intent, where: i.id == ^id and i.verb == "agent_message", select: i.build_id
          )

        if build_id, do: MessageQuota.lock(build_id)

        row =
          Repo.one(
            from i in Intent, where: i.id == ^id and i.verb == "agent_message", lock: "FOR UPDATE"
          )

        case row do
          %Intent{state: "queued"} ->
            build = Sandbox.get_build(row.build_id)

            if build && authorize.(build, row) do
              case MessageQuota.reserve(build, row.audience, row.args["user_id"], now(), row.id) do
                {:ok, reservation, permitted} ->
                  {:ok, claimed} =
                    Intents.mark(row, "delivering", %{
                      result: "Submitting for delivery",
                      args: Map.merge(row.args, reservation)
                    })

                  {:send, build, %{claimed | args: Map.put(claimed.args, "send_to", permitted)}}

                {:error, :weekly_cap} ->
                  Intents.mark(row, "skipped", %{
                    result: "The recipient's weekly limit was reached"
                  })

                  :skipped
              end
            else
              Intents.mark(row, "skipped", %{result: "Sender or event access changed"})
              :skipped
            end

          %Intent{state: "delivering"} ->
            reconcile(row)

          %Intent{state: "sent"} ->
            :ok

          _ ->
            :skipped
        end
      end)

    case claim do
      {:send, build, row} ->
        case submit.(build, row, row.args["user_id"]) do
          :ok ->
            submitted(row)

          :no_recipients ->
            Intents.mark(row, "skipped", %{result: "Nobody in this audience is reachable"})
            :skipped

          :refused ->
            Intents.mark(row, "failed", %{result: "Delivery was refused before submission"})
            :failed

          _ ->
            unknown(row, "One or more submissions could not be confirmed")
        end

      status ->
        status
    end
  end

  defp authorized?(build, row) do
    with user when is_integer(user) <- row.args["user_id"],
         true <- Sandbox.host?(build, user),
         {:ok, _, _} <- Access.authorize_join(build.id, user, nil, nil, nil),
         false <- Autogenesis.Announce.cancelled?(build),
         do: true,
         else: (_ -> false)
  end

  defp reconcile(row) do
    cond do
      Repo.exists?(
        from e in Event,
          where:
            e.kind == "broadcast" and e.build_id == ^row.build_id and
                fragment("?->>'broadcast_id' = ?", e.detail, ^row.broadcast_id)
      ) ->
        Intents.mark(row, "sent", %{result: "Submitted for delivery", sent_at: now()})
        :ok

      DateTime.diff(now(), row.updated_at) < 600 ->
        :in_flight

      true ->
        unknown(row, "Delivery was interrupted. Some recipients may have received it.")
    end
  end

  defp submitted(row) do
    fields = %{result: "Submitted for delivery", sent_at: now()}
    case Intents.mark(row, "sent", fields) do
      {:ok, _} -> :ok
      {:error, _} ->
        # The recovery worker may have reconciled the durable broadcast or
        # marked a long provider attempt uncertain while it was still running.
        case Repo.get!(Intent, row.id) do
          %{state: "sent"} -> :ok
          %{state: "delivery_unknown", broadcast_id: id} = current when id == row.broadcast_id ->
            {:ok, _} = Intents.mark(current, "sent", fields)
            :ok
          _ -> :unknown
        end
    end
  end

  defp unknown(row, reason) do
    Intents.mark(row, "delivery_unknown", %{result: reason})
    :unknown
  end

  defp submit(_build, %{args: %{"send_to" => []}}, _sender), do: :no_recipients

  defp submit(build, row, sender) do
    with {:ok, words} when words == row.words <- Host.canonical_words(row.words) do
      action = %{
        "type" => "notify_all",
        "literal_message" => words,
        "audience" => row.audience,
        "only_keys" => row.args["send_to"],
        "exclude_caller" => true,
        "broadcast_id" => row.broadcast_id,
        "written_by" => "host"
      }

      case observe_mail(fn -> Writes.run_platform_notify(action, build, sender, "internal") end) do
        :ok ->
          Access.log_broadcast(build.id, sender, words, row.audience, nil, nil,
            broadcast_id: row.broadcast_id,
            written_by: "host"
          )

          :ok

        _ ->
          :unconfirmed
      end
    else
      _ -> :refused
    end
  end

  # The shared fan-out intentionally catches recipient mail failures so the
  # rest of the audience can be reached. Swoosh reports provider outcomes in
  # the submitting process. Track only failure, never recipient data.
  defp observe_mail(fun) do
    :telemetry.attach_many(
      __MODULE__,
      [[:swoosh, :deliver, :stop], [:swoosh, :deliver, :exception]],
      &__MODULE__.mail_outcome/4,
      nil
    )

    Process.put(__MODULE__, :ok)
    if fun.() == :ok, do: Process.get(__MODULE__), else: :unconfirmed
  after
    Process.delete(__MODULE__)
  end

  @doc false
  def mail_outcome(event, _, metadata, _) do
    if Process.get(__MODULE__) &&
         (List.last(event) == :exception or Map.has_key?(metadata, :error)),
       do: Process.put(__MODULE__, :unconfirmed)
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
