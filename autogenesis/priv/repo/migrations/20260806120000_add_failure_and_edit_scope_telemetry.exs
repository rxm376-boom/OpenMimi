defmodule Autogenesis.Repo.Migrations.AddFailureAndEditScopeTelemetry do
  @moduledoc """
  Two intake-telemetry gaps, both found while diagnosing one declined build
  (#129, "cute photo taker … photo booth style" — a false decline; the reworded
  "photo booth app" then built first-pass clean):

  1. A decline's REASON — the user-facing sentence the intake router writes —
     rode the build_failed push and landed only in build_failures, a table no
     cost analysis joins. On generation_costs the decline was three near-empty
     columns (success=false, intake_status="declined", intake_topics=["*"])
     with the "why" absent, so whether a decline was policy working or policy
     misfiring could not be answered from the table people actually query.
     fail_stage/fail_reason put the why on the cost row itself, for ALL
     failures (declined / llm_error / validation_exhausted / json_exhausted /
     fix_transport / api_error), written from the same computation as the
     build_failures row so the two can never disagree.

  2. Intake's evolve-lane edit_scope classification was never recorded. The
     `targeted` column says what SHIPPED, so "classified targeted, escalated
     to full" read identically to "classified full outright" — the escalation
     rate the EDIT SCOPE intake policy is explicitly tuned against ("a
     mis-flagged targeted is recoverable but wastes a round-trip") was
     unmeasurable.

  Companion code change (same commit): declined rows now record
  intake_topics=[] instead of inheriting the reset default ["*"], which the
  column docs define as "full catalog (failed open / no intake)" — a decline
  routes nothing.
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      # Failure attribution, success=false rows only (see GenerationCost for
      # the stage vocabulary). fail_reason is capped at 2000 chars at write.
      add :fail_stage, :string
      add :fail_reason, :text
      # Evolve only: "targeted" | "full"; nil for builds / legacy path.
      add :intake_edit_scope, :string
    end

    # "What is failing, and why" groups by stage across success=false rows —
    # same shape as the intake_status index this table already carries.
    create index(:generation_costs, [:fail_stage])
  end
end
