defmodule Autogenesis.Repo.Migrations.CreateMimiIntents do
  @moduledoc """
  ASSISTANT-BLUEPRINT §4.2 — THE ONE QUEUE every send Mimi makes by herself
  passes through (Sep 21 2026).

  The engines still DECIDE on their own terms (watchers, the countdown, the
  chase moments, the change notice). What this adds is a row per ACT, so a
  host can see it before it leaves ("Coming up"), stop it, change its words
  or send it early, and correct it afterwards ("Done"). It is a gate on
  acting, not a fifth engine — RUNNING-PLAN's rule holds.

  `key` is the act's stable identity on its event ("concern:<id>",
  "arc:d1:2026-10-03", "chase:day_before:2026-10-02"), so a stop written
  before a scheduled send exists is found by the sender when its moment comes,
  and a watcher re-firing on the next change never queues the same act twice.
  """
  use Ecto.Migration

  def change do
    create table(:mimi_intents) do
      add :build_id, references(:builds, on_delete: :delete_all), null: false
      add :key, :string, null: false
      add :job, :string, null: false
      # "held"      Mimi will run it at due_at unless stopped (a watcher's act)
      # "scheduled" a clock-driven send whose own sender asks this row at its
      #             moment (the countdown, a chase moment, the change notice)
      add :kind, :string, null: false, default: "held"
      add :state, :string, null: false, default: "held"
      add :title, :string
      add :words, :text
      add :edited, :boolean, null: false, default: false
      add :editable, :boolean, null: false, default: true
      add :audience, :string
      add :recipients, :integer
      add :verb, :string
      add :args, :map, null: false, default: %{}
      add :concern_id, :string
      add :due_at, :utc_datetime
      add :sent_at, :utc_datetime
      add :broadcast_id, :string
      add :result, :string
      add :measure, :map, null: false, default: %{}
      add :by_user_id, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:mimi_intents, [:build_id, :key])
    # The runner's backstop: held rows past due, across every event.
    create index(:mimi_intents, [:state, :due_at])
    create constraint(:mimi_intents, :mimi_intent_state_known,
             check: "state IN ('held','stopped','sent','skipped','failed')"
           )
  end
end
