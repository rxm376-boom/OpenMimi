defmodule Autogenesis.Repo.Migrations.AddSubjectModelToBuilds do
  use Ecto.Migration

  # SUBJECT MODEL (multiplayer topology) — the load-bearing "who uses this app"
  # decision: solo | shared_device | own_devices | open_guests | roster_managed.
  #
  # Persisted on the build (not just injected into one generation prompt) so the
  # SAME declared fact drives every later evolve/fix prompt, exemplar routing,
  # and the SubjectModelValidator's declared-topology checks. A one-shot prompt
  # hint would regress on the first evolve: the evolve model re-guesses the
  # topology from the AST, and both guesses render as coherent trees.
  #
  # pending_question is the paused-generation clarification: when intake cannot
  # confidently classify the topology, generation PAUSES before spending build
  # tokens and this map carries the question (kind, options, best_guess, and the
  # resume args needed to re-enqueue the job). NULL means nothing is pending.
  # Survives restarts/deploys — the tile re-shows the question from list_builds.
  def change do
    alter table(:builds) do
      add :subject_model, :string
      add :pending_question, :map
    end
  end
end
