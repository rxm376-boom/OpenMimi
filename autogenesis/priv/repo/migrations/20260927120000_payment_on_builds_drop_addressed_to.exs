defmodule Autogenesis.Repo.Migrations.PaymentOnBuildsDropAddressedTo do
  @moduledoc """
  SETTINGS-PLAN (owner, Sep 27 2026).

    * `payment` – how the event takes money: NULL (nothing through Mimi) or
      "chip_in", the owner's own Venmo, Cash App or PayPal from the RSVP.
    * `payment_required` – chip-in as a gate: a guest's Going waits until a
      host marks it arrived.
    * `addressed_to` – RETIRED. The page for one named person (VIRTUAL-PLAN
      §4.1) had no door since it came off People, and the owner retired it
      whole: the field, its template, and what the builder was taught.
  """
  use Ecto.Migration

  def up do
    alter table(:builds) do
      add_if_not_exists :payment, :string
      add_if_not_exists :payment_required, :boolean, default: false, null: false
      remove_if_exists :addressed_to, :string
    end
  end

  def down do
    alter table(:builds) do
      remove_if_exists :payment, :string
      remove_if_exists :payment_required, :boolean
      add_if_not_exists :addressed_to, :string
    end
  end
end
