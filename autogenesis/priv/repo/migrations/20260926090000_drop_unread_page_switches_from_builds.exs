defmodule Autogenesis.Repo.Migrations.DropUnreadPageSwitchesFromBuilds do
  @moduledoc """
  UX-AUDIT-12 (Sep 26 2026): two page switches nothing reads any more.

    * `after_page` – the Memories on/off switch, retired Sep 25 2026 (owner):
      every event shows its Memories page once it is over.
    * `phase_layout` – the switch for the fold-and-rank the platform stopped
      doing on Sep 24 2026; replaced by `after_page` and unread since.

  Dropped rather than left as columns every reader has to be told to ignore.
  """
  use Ecto.Migration

  def up do
    alter table(:builds) do
      remove_if_exists :after_page, :boolean
      remove_if_exists :phase_layout, :string
    end
  end

  def down do
    alter table(:builds) do
      add_if_not_exists :after_page, :boolean, default: true, null: false
      add_if_not_exists :phase_layout, :string
    end
  end
end
