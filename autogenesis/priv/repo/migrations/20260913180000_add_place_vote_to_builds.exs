defmodule Autogenesis.Repo.Migrations.AddPlaceVoteToBuilds do
  @moduledoc """
  GROUP-PICKS — "the group picks the place", as a platform fact.

  It used to ride the generation job as `declared_place_vote` and die with it:
  a hint to the model, readable by nothing afterwards. The platform now puts
  the vote on the page itself (`Autogenesis.GroupPicks`), at creation, while
  the page is being written, and weeks later from the details sheet — so the
  declaration has to outlive the job, and the facts table, the desk and the
  wait screen's form all have to read it without a second query.

  A column beside `lifecycle` for the same reason `tbd` is a lifecycle and not
  a store key: it is the PLACE's shape. False is the ordinary answer.
  """
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :place_vote, :boolean, default: false, null: false
    end
  end
end
