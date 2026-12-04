defmodule Autogenesis.Repo.Migrations.DropMyPageStorage do
  use Ecto.Migration

  # HANDOFF-NEXT task C (owner-ruled Sep 15 2026): My Page and the cross-event
  # features are deleted. What they stored:
  #
  #   export_grants  — a host making one component readable by their other
  #                    events (the `app_data` topic's grant half).
  #   page_views     — one row per visit to someone's My Page, feeding the
  #                    daily "your page got N visits" digest.
  #   slug_holds, builds.slug_changed_hands_at
  #                  — the 3-day hold on a My Page's old address after a
  #                    username change, and the "this page changed hands" note.
  #   builds.people_listed (+ its partial index)
  #                  — the Discover "People" shelf opt-in.
  #   builds_owner_profile_unique_idx
  #                  — one My Page per person.
  #
  # And the rows only My Page ever wrote: the builds of kind "profile" (the
  # owner confirmed none exist in production; build deletion cascades to their
  # versions, state and collection rows), the platform's page-visits digest
  # rules, and the "refreshed their page" activity events.
  #
  # `builds.kind` stays: queries filter on kind == "app".
  #
  # Irreversible on purpose: nothing reads any of it any more.

  def up do
    execute "DELETE FROM notification_rules WHERE topic = 'page_visits_daily'"
    execute "DELETE FROM dispatch_events WHERE action_id = 'refreshed_their_page'"
    execute "DELETE FROM builds WHERE kind = 'profile'"

    drop_if_exists table(:export_grants)
    drop_if_exists table(:page_views)
    drop_if_exists table(:slug_holds)

    drop_if_exists index(:builds, [:people_listed], name: :builds_people_listed_profiles_idx)
    drop_if_exists index(:builds, [:owner_id], name: :builds_owner_profile_unique_idx)

    alter table(:builds) do
      remove_if_exists :people_listed, :boolean
      remove_if_exists :slug_changed_hands_at, :utc_datetime
    end
  end

  def down do
    raise Ecto.MigrationError, "irreversible: My Page and its storage were deleted"
  end
end
