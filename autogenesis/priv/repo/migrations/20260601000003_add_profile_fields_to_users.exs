defmodule Autogenesis.Repo.Migrations.AddProfileFieldsToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      # Username is optional, set lazily when the user wants to publish a
      # build or send a friend request. Nullable on purpose — most users
      # won't have one initially.
      add :username, :string

      # Profile icon: either an emoji string ("🦊") OR a URL to an uploaded
      # image. Mutually exclusive at the app level (we display url if set,
      # else emoji). Both nullable; users default to no profile icon.
      add :profile_icon_emoji, :string
      add :profile_icon_url, :string

      # When true, the user's email is hidden from other users (e.g. in
      # invite UIs, friends searches). Defaults to false so existing users
      # don't suddenly become unreachable; the settings UI flips this to
      # true automatically when the user sets a username for the first time.
      add :hide_email_from_others, :boolean, null: false, default: false
    end

    # Case-insensitive unique index on username. We use lower() because
    # PostgreSQL string equality is case-sensitive by default but usernames
    # by convention aren't (so "Alice" and "alice" should collide).
    # Partial index on NOT NULL because we have many users with no username
    # and they shouldn't all conflict with each other.
    create unique_index(:users, ["lower(username)"],
             where: "username IS NOT NULL",
             name: :users_username_lower_unique_idx
           )
  end
end
