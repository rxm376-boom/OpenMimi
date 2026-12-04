defmodule Autogenesis.BuildValidationFailure do
  @moduledoc """
  One row per generation that needed at least one `fix_code` retry — i.e. the AST
  failed validation on the first post-repair pass. Records:

    * `first_pass_categories` — the validator categories that failed on the FIRST
      pass (e.g. ["component", "required_props", "filter"]). This is the
      histogram that should drive the next round of deterministic-repair work.
    * `json_error` — true if the model emitted JSON that wouldn't even parse
      (the purely SYNTACTIC failure mode; the one structured-output / schema
      enforcement would actually eliminate).
    * `retries_used` — how deep the fix_code recursion went (max retry level
      reached). >= 2 means the circuit breaker fired and the build fell back.
    * `success` — whether the build ultimately succeeded.

  Clean first-pass builds write NO row, so:

      -- fix_code rate
      SELECT count(*)::float
             / NULLIF((SELECT count(*) FROM generation_costs WHERE kind = 'build'), 0)
      FROM build_validation_failures;

      -- which validators fire most, and is it syntactic vs semantic?
      SELECT unnest(first_pass_categories) AS category, count(*)
      FROM build_validation_failures GROUP BY 1 ORDER BY 2 DESC;

      SELECT count(*) FILTER (WHERE json_error) AS syntactic,
             count(*) FILTER (WHERE NOT json_error) AS semantic
      FROM build_validation_failures;
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :id, autogenerate: true}

  schema "build_validation_failures" do
    field :build_id, :integer
    field :kind, :string
    field :model, :string
    field :first_pass_categories, {:array, :string}, default: []
    field :json_error, :boolean, default: false
    field :retries_used, :integer, default: 0
    # Full retry-by-retry trail: list of %{"retry","categories","errors"} maps.
    field :passes, {:array, :map}, default: []
    field :success, :boolean, default: true
    field :inserted_at, :utc_datetime_usec
  end

  @fields ~w(build_id kind model first_pass_categories json_error retries_used passes success inserted_at)a

  def changeset(row, attrs) do
    cast(row, attrs, @fields)
  end
end
