defmodule Autogenesis.BuildFailure do
  @moduledoc """
  One row per failed generation — the queryable "why did it fail". Written from
  the two places a build can die: `AI.record_generation_cost` (the model errored,
  or the fix_code circuit breaker returned a fallback) and `Builds.handle_build_crash`
  (an exception in the generation job). See the migration for the `stage` values.

  Best-effort: `record/1` never raises into the caller — a logging failure must
  not turn a recoverable build into a crash.
  """

  use Ecto.Schema
  import Ecto.Changeset
  require Logger

  @primary_key {:id, :id, autogenerate: true}

  schema "build_failures" do
    field :build_id, :integer
    field :kind, :string
    field :stage, :string
    field :reason, :string
    field :model, :string
    field :attempt, :integer
    field :inserted_at, :utc_datetime_usec
  end

  @fields ~w(build_id kind stage reason model attempt inserted_at)a

  def changeset(failure, attrs) do
    failure
    |> cast(attrs, @fields)
    |> validate_required([:stage, :inserted_at])
    # reason can be long (validator dumps); keep the column tidy.
    |> update_change(:reason, fn r -> r && String.slice(r, 0, 2000) end)
  end

  @doc "Insert a failure row. Returns :ok regardless (best-effort)."
  def record(attrs) when is_map(attrs) do
    attrs = Map.put_new(attrs, :inserted_at, DateTime.utc_now())

    %__MODULE__{}
    |> changeset(attrs)
    |> Autogenesis.Repo.insert()
    |> case do
      {:ok, _} -> :ok
      {:error, cs} -> Logger.warning("build_failure insert failed: #{inspect(cs)}")
    end

    :ok
  rescue
    e ->
      Logger.warning("build_failure record raised: #{inspect(e)}")
      :ok
  end
end
