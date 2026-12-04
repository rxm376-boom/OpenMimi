defmodule Autogenesis.SavedSections.Section do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "saved_sections" do
    belongs_to :user, Autogenesis.Accounts.User
    field :name, :string
    field :fragment, :map
    timestamps(type: :utc_datetime)
  end
end
