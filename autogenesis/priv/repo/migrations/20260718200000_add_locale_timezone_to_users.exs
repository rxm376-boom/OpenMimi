defmodule Autogenesis.Repo.Migrations.AddLocaleTimezoneToUsers do
  use Ecto.Migration

  # PERSONAL CAPABILITY LAYER — Phase 2 (locale & time).
  #
  #   * locale   — BCP-47 (e.g. "en-US", "pt-BR"). Drives FORMATTING (currency,
  #     units, date/time, first-day-of-week — all DERIVED, never stored). May
  #     disagree with content_language (a Spanish speaker in the US), which stays
  #     the audience/filter field.
  #   * timezone — IANA (e.g. "America/New_York"). The PUBLISHED facet other
  #     members resolve ("it's 3pm for Alex"); the viewer's OWN local time keeps
  #     deriving from live session coords. Seeded from last-known country;
  #     overridable in settings.
  #
  # nil defaults: absent → the derivation falls back to the session country, so a
  # user who never sets these still formats sensibly. No backfill needed.
  def change do
    alter table(:users) do
      add :locale, :string
      add :timezone, :string
    end
  end
end
