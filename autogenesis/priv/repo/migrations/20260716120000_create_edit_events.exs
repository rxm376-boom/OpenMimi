defmodule Autogenesis.Repo.Migrations.CreateEditEvents do
  use Ecto.Migration

  # One row per DIRECT-MANIPULATION edit event — the telemetry for Edit Mode's
  # non-LLM surface (quick node ops) and the draft lifecycle around it:
  #
  #   node_delete    — a block removed via the quick-op overlay
  #   node_move_up   — a block moved among its siblings
  #   node_move_down
  #   draft_publish  — an edit session published (meta: has_ast, overrides)
  #   draft_discard  — an edit session thrown away (meta: had_ast, had_changes)
  #
  # Evolve costs/reverts stay on generation_costs; this table answers whether
  # quick ops earn their place and how sessions end:
  #
  #   SELECT kind, count(*) FROM edit_events GROUP BY 1;
  #   SELECT kind, node_type, count(*) FROM edit_events
  #   WHERE kind LIKE 'node_%' GROUP BY 1, 2 ORDER BY 3 DESC;
  #   -- publish vs discard ratio = how often staged work ships
  def change do
    create table(:edit_events) do
      add :user_id, :bigint
      add :build_id, :bigint
      add :kind, :string, null: false
      # The AST node type a node_* op touched (Table, Form, Band, …).
      add :node_type, :string
      add :meta, :map

      timestamps(updated_at: false, type: :utc_datetime)
    end

    create index(:edit_events, [:kind])
    create index(:edit_events, [:build_id])
    create index(:edit_events, [:user_id])
  end
end
