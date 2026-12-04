defmodule Autogenesis.Repo.Migrations.ExtendAuthAttempts do
  use Ecto.Migration

  @moduledoc """
  Two additions that make attempts individually truthful:

    * `link_token_hash` — the hashed magic-link token minted for THIS attempt,
      so a successful link verification marks the one attempt whose link was
      actually used instead of blanket-completing every open attempt.
    * `code_used_at` — per-attempt single-use marker for the 6-digit code,
      decoupled from `link_outcome`. This is what lets the code stay honorable
      after the link was verified in a browser (the "finished in Chrome,
      stranded out of the app" fix) while remaining single-use.
  """

  def change do
    alter table(:auth_attempts) do
      add :link_token_hash, :binary
      add :code_used_at, :utc_datetime
    end

    create index(:auth_attempts, [:link_token_hash])
  end
end
