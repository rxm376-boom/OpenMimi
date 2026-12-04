defmodule Autogenesis.Repo.Migrations.AddGenerationFloorTelemetry do
  @moduledoc """
  GAP-PLAN C — the generation floor program, made measurable.

    * clone_slug        (C1) the exemplar a fresh build was CLONED from and
                        personalized against via the evolve ladder, instead
                        of generated from scratch. nil = generated. Pairs
                        with `rung` (where the personalization landed) so the
                        floor-vs-fit trade-off is a query, not an argument.
    * floor_capture_key (C2) the S3 key of the first-paint capture sampled
                        for this build (every Nth fresh build). nil = not
                        sampled.
    * floor_grade       (C2) the weekly human grade of that capture:
                        "proud" | "fine" | "embarrassing". nil = ungraded.
                        "Embarrassing rate" is the number the exemplar and
                        vibe work is managed against.
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :clone_slug, :string
      add :floor_capture_key, :string
      add :floor_grade, :string
    end

    create index(:generation_costs, [:clone_slug])
    create index(:generation_costs, [:floor_grade])
  end
end
