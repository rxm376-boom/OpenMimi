defmodule Autogenesis.Repo.Migrations.AddMotifChoicesToBuilds do
  use Ecto.Migration

  # EVENT-IMAGE-PLAN §1/§3 — the host's own two answers about their event's
  # artwork, kept off the generated spec.
  #
  # `motif_variant` is how loud the event is: "ground" (the quiet texture this
  # pipeline shipped with), "subject" (a hero with real height and the focal
  # figure at full strength) or "none". `motif_display` is the short string the
  # platform draws over the artwork — a numeral, an initial, one word.
  #
  # Both are NULL until somebody chooses, and both are resolved at read time
  # against what the model suggested, so this migration changes no pixel of any
  # event that already exists and is safe to run ahead of the code.
  def change do
    alter table(:builds) do
      add :motif_variant, :string
      add :motif_display, :string
    end
  end
end
