defmodule Autogenesis.Repo.Migrations.AddExemplarSourceToGenerationCosts do
  @moduledoc """
  `exemplars` recorded WHICH templates were shown to the build model but not
  HOW they were picked, and the two failure modes are indistinguishable in the
  column: the keyword scorer tokenizes on [^a-z0-9]+ against an English
  catalog, so a request in any other language scored zero everywhere and got
  two RANDOM templates — a well-formed list of plausible slugs, identical on
  inspection to a good match.

  Values: "intake" | "intake_partial" (the intake router picked semantically)
  | "keyword" | "mixed" | "random" (fallback scorer) | "profile".

  Nullable with no default on purpose: pre-migration rows genuinely do not
  know their source, and backfilling them with a guess would be worse than
  NULL. Treat NULL as "before routing telemetry existed", not as "random".
  """
  use Ecto.Migration

  def change do
    alter table(:generation_costs) do
      add :exemplar_source, :string
    end
  end
end
