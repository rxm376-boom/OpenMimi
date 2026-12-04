defmodule Autogenesis.AgentEvents.Receipt do
  @moduledoc """
  Durable retry protection for agent interactions. Commit the reservation before a
  channel write because some writes take place in the build's StateServer, on a
  separate database connection. A retry can recover a committed hold. Other interrupted writes transition
  from a bounded pending period to an explicit unknown outcome with readback
  instructions. Retrying a receipt never runs a cross-process action twice.
  """
  use Ecto.Schema

  import Ecto.Query
  alias Autogenesis.Repo
  @pending_seconds 120

  schema "agent_event_receipts" do
    field :user_id, :integer
    field :grant_id, :string
    field :key, :string
    field :request_hash, :string
    field :result, :map
    timestamps(type: :utc_datetime)
  end

  @doc "Commit a database-local mutation and its receipt together. An aborted transaction can be retried."
  def atomic(actor, key, request, fun) do
    {:ok, result} = Repo.transaction(fn -> run(actor, key, request, fun) end)
    result
  end

  def run(actor, key, request, fun), do: run(actor, key, request, fun, fn -> :unknown end)

  def run(%{user_id: user_id, grant_id: grant}, key, request, fun, recover)
      when is_binary(key) and byte_size(key) in 1..128 and not is_nil(grant) do
    identity = [grant_id: to_string(grant), key: key]

    hash =
      :crypto.hash(:sha256, :erlang.term_to_binary(request, [:deterministic])) |> Base.encode16()

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    data =
      Map.merge(Map.new(identity), %{
        user_id: user_id,
        request_hash: hash,
        inserted_at: now,
        updated_at: now
      })

    case Repo.insert_all(__MODULE__, [data],
           on_conflict: :nothing,
           conflict_target: [:grant_id, :key],
           returning: [:id]
         ) do
      {1, [%{id: id}]} ->
        row = Repo.get!(__MODULE__, id)

        result =
          case fun.() do
            {:ok, value} -> %{"ok" => value}
            {:error, code, detail} -> %{"error" => to_string(code), "details" => detail}
          end
          |> Jason.encode!()
          |> Jason.decode!()

        row |> Ecto.Changeset.change(result: result) |> Repo.update!()
        unpack(result, id)

      {0, _} ->
        case Repo.get_by!(__MODULE__, identity) do
          %{request_hash: ^hash, result: nil} = row ->
            pending(row, request, recover)

          %{request_hash: ^hash, result: result, id: id} ->
            unpack(result, id)

          _ ->
            {:error, "idempotency_conflict",
             %{"message" => "This key was used for a different request."}}
        end
    end
  end

  def run(_, _, _, _, _),
    do: {:error, "invalid_arguments", %{"message" => "Supply an idempotency_key of 1–128 bytes."}}

  defp pending(row, request, recover) do
    case recover.() do
      {:ok, result} ->
        resolve(row, %{"ok" => result})

      _ ->
        if DateTime.diff(DateTime.utc_now(), row.inserted_at) >= @pending_seconds do
          tool = if is_tuple(request) and tuple_size(request) > 0, do: elem(request, 0)

          next =
            case tool do
              "perform_interaction" ->
                "Read get_event for your RSVP and list_interactions for currently available choices. Check the event page for your submitted row or form."

              room when room in ["post_event_message", "manage_event_message", "report_event_content"] ->
                "Read the event room for the current conversation and visible content."

              "share_event" ->
                "Check the event's invitation history in the host guest list."

              "activate_automation" ->
                "Read get_host_plan for the active automation."

              _ ->
                "Read get_host_plan for current jobs, held messages and delivery results."
            end

          resolve(row, %{
            "error" => "outcome_unknown",
            "details" => %{
              "message" => "Mimi could not confirm the outcome. " <> next,
              "replayed" => false
            }
          })
        else
          {:error, "outcome_pending",
           %{
             "receipt_id" => row.id,
             "message" => "Retry this key to check the receipt.",
             "check_after_seconds" =>
               @pending_seconds - DateTime.diff(DateTime.utc_now(), row.inserted_at)
           }}
        end
    end
  end

  defp resolve(row, result) do
    json = result |> Jason.encode!() |> Jason.decode!()
    # Completion may race the recovery read. A definitive result always wins.
    Repo.update_all(from(r in __MODULE__, where: r.id == ^row.id and is_nil(r.result)),
      set: [result: json, updated_at: DateTime.utc_now(:second)]
    )

    unpack(Repo.get!(__MODULE__, row.id).result, row.id)
  end

  defp unpack(%{"ok" => result}, id), do: {:ok, Map.put(result, "receipt_id", id)}

  defp unpack(%{"error" => code, "details" => details}, id),
    do: {:error, code, Map.put(details, "receipt_id", id)}
end
