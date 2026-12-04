defmodule Autogenesis.Repo.Migrations.RetireOngoingLifecycle do
  use Ecto.Migration

  # AFTER-PLAN (Sep 17 2026): `ongoing` left the lifecycle vocabulary and `log`
  # left the archetype vocabulary, because a page with no terminus never
  # reaches the `after` phase and so never has an afterlife.
  #
  # WHERE THE ROWS GO. `recurring`, with NO parameter. Every event that carried
  # `ongoing` was a standing page with a rhythm and no declared cadence, which
  # is precisely the case `Archetype.expects("series")` already describes: the
  # NextUp and epochs expectations are gated on `{:when, :recurring}`, and that
  # condition reads the CADENCE, not the lifecycle string — so a recurring row
  # with a nil param asks for neither. Nothing starts being demanded of a page
  # that was fine yesterday.
  #
  # `log` ARCHETYPE ROWS GO TO `series` for the same reason, and the two are
  # separate columns so a row may carry either, both or neither.
  #
  # NOT REVERSIBLE IN THE HONEST SENSE. `down/0` puts the string back, but it
  # cannot know WHICH recurring events were ongoing before, so it would sweep
  # up genuine cadenced series with them. It raises instead: the forward
  # direction is safe and the backward one is not, and a migration that lies
  # about that is worse than one that refuses.
  def up do
    execute("""
    UPDATE builds
       SET lifecycle = 'recurring',
           lifecycle_param = NULL
     WHERE lifecycle = 'ongoing'
    """)

    execute("""
    UPDATE builds
       SET archetype = 'series'
     WHERE archetype = 'log'
    """)
  end

  def down do
    raise Ecto.MigrationError,
      message:
        "RetireOngoingLifecycle is irreversible: rolling back cannot tell which " <>
          "recurring events were ongoing before the forward migration ran."
  end
end
