defmodule Autogenesis.Repo.Migrations.UnnameEmailDerivedInvitees do
  @moduledoc """
  NEVER THE ADDRESS (Sep 2026, `Participants.invite_by_email/3`).

  An invitee the host named nothing was named from the email's local part —
  "jordan.lee@x" became "Jordan Lee" on every guest list and name chip
  other guests saw. New invitees are "Guest". This renames the ones already
  written that way, and only those:

    * still PENDING (`pending:` token, never opened, not absorbed) — nobody
      has ever acted as them, so no name of their own can be lost;
    * whose name is exactly the old derivation. `initcap` over the local
      part with `.`, `_`, `-` runs turned into spaces reproduces it; where it
      does not (an apostrophe, say) the row is simply left alone.

  Not reversible: the old names were the leak.
  """
  use Ecto.Migration

  def up do
    execute("""
    UPDATE participants
       SET name = 'Guest', updated_at = now()
     WHERE token LIKE 'pending:%'
       AND absorbed_at IS NULL
       AND email IS NOT NULL
       AND name = initcap(regexp_replace(split_part(email, '@', 1), '[._-]+', ' ', 'g'))
    """)
  end

  def down, do: :ok
end
