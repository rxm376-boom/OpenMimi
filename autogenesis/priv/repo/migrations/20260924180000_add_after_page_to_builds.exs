defmodule Autogenesis.Repo.Migrations.AddAfterPageToBuilds do
  @moduledoc """
  COMPONENT-CONTRACT-PLAN §3 (Sep 24 2026): an event has two pages, Before and
  After, and the host can turn After off – the event then keeps showing its
  Before page once it is over. On by default: every round has a memory.

  Replaces `phase_layout` as the event's one page switch. That column stays,
  unread: it switched a fold-and-rank the platform no longer does.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :after_page, :boolean, default: true, null: false
    end
  end
end
