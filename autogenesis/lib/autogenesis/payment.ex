defmodule Autogenesis.Payment do
  @moduledoc """
  SETTINGS-PLAN §4 — HOW AN EVENT TAKES MONEY, and the one reader of it.

  Mimi never touches money (owner, Sep 19 2026). What an event can do is send
  a guest to the OWNER's own Venmo, Cash App or PayPal with the amount filled
  in, and let a host tick who it reached. That is CHIP-IN (after Partiful's):

    * `builds.payment` – nil, or "chip_in". nil is "nothing asked through
      Mimi": a price still shows where guests decide (pay at the door, cash
      on the night), there is just no button for it.
    * `builds.cost_per_person` – the amount, the same column it always was.
      Chip-in with no amount lets each guest choose what to send.
    * `builds.payment_required` – the GATE. A guest's Going waits, like an
      approval (`rsvp.approval = "pending"`), until a host marks their chip-in
      as arrived (`rsvp_paid`), which lets them in. Off, chip-in is a request
      and nobody's place depends on it.

  THE BUTTON IS THE PLATFORM'S. The RSVP draws it after a guest says Going,
  from `$context.event.payment` and the owner's handles (`$profile.owner`),
  so it works on every event whatever the page is – never a generated
  PayButton, which the doctrine now tells the builder not to add for the same
  money.

  Tickets and memberships are NAMED here (`coming/0`) and shown greyed in
  Settings as coming later. They are not values the column accepts.
  """

  @kinds ~w(chip_in)
  @coming ~w(tickets membership)

  @doc "The values `builds.payment` accepts (nil aside)."
  def kinds, do: @kinds

  @doc "Ways to take money that Settings names and does not offer yet."
  def coming, do: @coming

  @doc "Does this event take chip-ins?"
  def chip_in?(build) when is_map(build), do: Map.get(build, :payment) == "chip_in"
  def chip_in?(_), do: false

  @doc "Does a guest's spot wait for their chip-in?"
  def required?(build) when is_map(build), do: chip_in?(build) and Map.get(build, :payment_required) == true
  def required?(_), do: false

  @doc """
  Is this answer held for its chip-in? Only a GOING answer holds a seat, so
  only a Going waits; a maybe is not asked for money it has not committed.
  """
  def holds?(build, status), do: required?(build) and status == "going"

  @doc """
  Somebody the gate is holding: a going answer, still waiting, not yet ticked
  as paid. The host's approvals list marks these so its one button is "It
  arrived – let them in" rather than a plain Approve.
  """
  def waiting_on_it?(build, %{status: "going", approval: "pending"} = row),
    do: required?(build) and is_nil(Map.get(row, :paid_at))

  def waiting_on_it?(_build, _row), do: false

  @doc """
  The owner's handles a guest can be sent to (%{"venmo" => "sam"} …), or %{}.
  Chip-in with none is a switch with nowhere to send anybody, so Settings asks
  for one first and the RSVP draws nothing.
  """
  def handles(%{owner_id: owner_id}) when is_integer(owner_id) do
    case Autogenesis.Accounts.get_user(owner_id) do
      %Autogenesis.Accounts.User{} = u ->
        u
        |> Autogenesis.Accounts.User.payments()
        |> Map.filter(fn {k, v} -> k in Autogenesis.Accounts.User.payment_fields() and is_binary(v) and String.trim(v) != "" end)

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  def handles(_), do: %{}

  @doc "Chip-in is on AND there is somewhere to send it."
  def ready?(build), do: chip_in?(build) and handles(build) != %{}
end
