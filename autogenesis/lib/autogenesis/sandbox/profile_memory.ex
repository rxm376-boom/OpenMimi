defmodule Autogenesis.Sandbox.ProfileMemory do
  @moduledoc """
  One person's own answer about one past event (PUBLIC-MEMORIES-PLAN).

    * `shown` — on their profile or not. NULL means they never said, and the
      default for who they are applies (`PublicMemories.default_shown?/2`).
    * `hidden` — taken out of their OWN memories gallery and photo album
      (owner, Sep 25 2026). Only theirs; it also keeps the event off their
      profile.
    * `removed` — hidden for good (owner, Sep 27 2026): off the Hidden
      memories list too, never shown again, and the event no longer reaches
      them. Always beside `hidden: true`.

  (`photos_public`, a guest's switch for their own photos in the public
  memory, was dropped Sep 27 2026 – the owner: a guest who did not want
  their photos seen would not have added them.)

  Never a permission on its own. Nothing is on a profile unless the HOST's
  switch (`builds.memory_public`) allows it, and that is asked on every read.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "profile_memories" do
    belongs_to :user, Autogenesis.Accounts.User
    belongs_to :build, Autogenesis.Sandbox.Build

    field :shown, :boolean
    field :hidden, :boolean, default: false
    field :removed, :boolean, default: false

    timestamps(type: :utc_datetime)
  end

  def changeset(row, attrs) do
    row
    |> cast(attrs, [:user_id, :build_id, :shown, :hidden, :removed])
    |> validate_required([:user_id, :build_id])
    |> unique_constraint([:user_id, :build_id])
  end
end
