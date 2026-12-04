defmodule Autogenesis.SendChannels do
  @moduledoc """
  HOW THIS HOST'S INVITATION GOES OUT (SEND-PLAN §1, §2).

  The channel used to be implicit: a contact with an address was emailed by the
  platform, a contact with only a number was handed back for the host to text,
  and nobody was ever asked. That is the right DEFAULT and the wrong ceiling –
  it meant a host could not say "text them anyway", and events run from a
  Thursday run club to a wedding to a conference.

  ## A DESTINATION, NEVER A TRANSPORT

  The host chooses between:

    * `"email"` – reach them by email;
    * `"phone"` – reach them on their phone;
    * neither (`[]`) – LINK ONLY. The host distributes the link themselves and
      the platform sends nothing.

  `"phone"` is a destination and not a transport on purpose. The host does not
  know who has the app and MUST NOT BE TOLD (§1), so they never pick between
  push and a text: the platform sends a push where the app is there and hands
  back a text for whoever it is not. When platform SMS clears its carrier
  registration, that second branch stops being a hand-off and nothing about
  this choice changes.

  ## TWO GATES, AND THIS IS ONLY THE HOST'S

  This is what the host OFFERS. What each guest ACCEPTS is their own
  (`notification_prefs`, `EventMutes`, and the carrier-level opt-out when SMS
  lands), and the guest's side always wins. A host never overrides a guest's
  preference, and nothing here reports a guest's choices back to them.

  ## WHERE THE ANSWER COMES FROM

  Three layers, first hit wins:

    1. what this event was set to (`Sandbox.Store`, per build);
    2. what this HOST always does (`users.host_defaults`) – the first tenant of
       UX-AUDIT-7 M3's "My usual setup", so a host who always texts their run
       club does not re-choose every week;
    3. both destinations, which is what every event did before this existed.

  ## WHAT IS NOT HERE: the ongoing sends

  SEND-PLAN §2 separates "how people get invited" from "how the event reaches
  them afterwards", and only the first is a channel CHOICE. The second is
  already the host's, through the per-category switches that ship: the
  `HostNews` rows, the pausable watcher families in `Autogenesis.Running`, and
  the countdown's own switch. Adding a second, coarser control over the same
  sends would give a host two places to turn one thing off and no way to tell
  which had won.
  """

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Accounts.User

  @store_key "send_channels"

  @destinations ~w(email phone)

  @doc "The destinations a host may pick between."
  def destinations, do: @destinations

  @doc """
  How this event's invitations go out, as a list in `@destinations` order.
  `[]` is LINK ONLY and is a real answer, not an absent one – which is why the
  store row holds an explicit list rather than being read for truthiness.
  """
  def invite_channels(build) do
    case Sandbox.Store.get_raw(build_id(build), @store_key, nil) do
      %{"invite" => picked} when is_list(picked) -> clean(picked)
      _ -> host_default(Map.get(build, :owner_id))
    end
  rescue
    _ -> @destinations
  end

  @doc """
  Set this event's invitation channels. `nil` clears the event's own answer and
  lets the host's default speak again; a list (including `[]`) is an answer.
  """
  def set_invite_channels(build, nil) do
    Sandbox.Store.put_quiet(build_id(build), @store_key, %{})
    :ok
  end

  def set_invite_channels(build, picked) when is_list(picked) do
    Sandbox.Store.put_quiet(build_id(build), @store_key, %{"invite" => clean(picked)})
    :ok
  end

  def set_invite_channels(_, _), do: {:error, :bad_args}

  @doc "Does this event's invitation go out on this destination?"
  def invites_by?(build, destination), do: destination in invite_channels(build)

  # ── the host's own default (UX-AUDIT-7 M3's first tenant) ──────────────────

  @doc """
  What this host always does, or both destinations when they have never said.
  The precedent is a Saved Look marked "use on new events" – the one host-level
  default the platform already had.
  """
  def host_default(user_id) when is_integer(user_id) do
    case Repo.get(User, user_id) do
      %User{host_defaults: %{"invite" => picked}} when is_list(picked) -> clean(picked)
      _ -> @destinations
    end
  rescue
    _ -> @destinations
  end

  def host_default(_), do: @destinations

  @doc "Set it, or `nil` to go back to the platform's."
  def set_host_default(user_id, picked) when is_integer(user_id) do
    value = if is_list(picked), do: %{"invite" => clean(picked)}, else: %{}

    case Repo.get(User, user_id) do
      %User{} = u ->
        u |> Ecto.Changeset.change(host_defaults: value) |> Repo.update()
        :ok

      _ ->
        {:error, :not_found}
    end
  rescue
    _ -> {:error, :failed}
  end

  def set_host_default(_, _), do: {:error, :bad_args}

  # ── what a send would actually reach ───────────────────────────────────────

  @doc """
  What these contacts can be reached on: `%{total:, email:, phone:, neither:}`.

  PURE, and said BEFORE the tap rather than explained afterwards – the same
  discipline the contacts picker already keeps about its cap. A host choosing
  a channel has to know that a list of 142 addresses with 38 numbers on it can
  be emailed 142 times and reached on the phone 38 times.

  NO APP SPLIT, and this is the point the rule turns on (§1). "26 of these are
  texts and 12 are free pushes" would tell the host which of their guests has
  Mimi installed – identifying on a four-person event, and identifiable on any
  event by watching the number move when somebody is added. The host's real
  questions are how many they can reach and what it might cost, and both are
  answered by a destination count and a ceiling.

  `contacts` are maps with any of `email` / `phone`, string or atom keys.
  """
  def reach(contacts) when is_list(contacts) do
    Enum.reduce(contacts, %{total: 0, email: 0, phone: 0, neither: 0}, fn c, acc ->
      has_email = present?(get(c, :email))
      has_phone = present?(get(c, :phone))

      acc
      |> Map.update!(:total, &(&1 + 1))
      |> then(&if has_email, do: Map.update!(&1, :email, fn n -> n + 1 end), else: &1)
      |> then(&if has_phone, do: Map.update!(&1, :phone, fn n -> n + 1 end), else: &1)
      |> then(&if has_email or has_phone, do: &1, else: Map.update!(&1, :neither, fn n -> n + 1 end))
    end)
  end

  def reach(_), do: %{total: 0, email: 0, phone: 0, neither: 0}

  @doc """
  The same count NARROWED to the channels this event actually uses – what a
  send will reach, rather than what the list holds. Link-only reaches nobody,
  which is the honest answer and not a failure.
  """
  def reachable_by(contacts, picked) when is_list(contacts) and is_list(picked) do
    want = clean(picked)

    Enum.count(contacts, fn c ->
      ("email" in want and present?(get(c, :email))) or ("phone" in want and present?(get(c, :phone)))
    end)
  end

  def reachable_by(_, _), do: 0

  # ── internals ──────────────────────────────────────────────────────────────

  # Order is @destinations', not the caller's, so two hosts who picked the same
  # two channels in a different order have the same stored row.
  defp clean(picked) do
    picked = Enum.map(picked, &to_string/1)
    Enum.filter(@destinations, &(&1 in picked))
  end

  defp build_id(%{id: id}) when is_integer(id), do: id
  defp build_id(id) when is_integer(id), do: id
  defp build_id(_), do: 0

  defp get(map, key) when is_map(map), do: Map.get(map, key) || Map.get(map, to_string(key))
  defp get(_, _), do: nil

  defp present?(v), do: is_binary(v) and String.trim(v) != ""
end
