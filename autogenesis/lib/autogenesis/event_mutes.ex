defmodule Autogenesis.EventMutes do
  @moduledoc """
  ALERTS-PLAN §3.1 — ONE PERSON, ONE EVENT, TURNED DOWN.

  ## Why this exists

  Muting was per-CATEGORY and global. A guest on a noisy event could silence
  "From Mimi" and lose the manager on every other event they are on, or put up
  with it. That is not a control, and the bolt's second half would have been a
  list of things reaching somebody with no way to stop any of them — which
  reads worse than not showing the list at all.

  ## What it does NOT silence

  A change of plan, a cancellation, a restoration. `Announce` sets `critical`
  on exactly those three and nothing else does, and the fan-out skips this set
  when it is set. The reasoning is the one `Participants.with_contact/2`
  already carries for the email opt-out: an unsubscribe is from the CHATTER,
  never from the event itself, and somebody who turns up to a cancelled event
  because they muted it is the worst outcome this feature could have.

  Nor does it silence a HOST. `HostNotify.user/4` exempts the owner and the
  co-hosts before it looks here: the desk is work, not chatter, and a host who
  wants their own event quieter has the switches in "Runs by itself" — which
  turn the thing OFF for everybody rather than hiding it from one person.

  ## Where it is applied, and where it deliberately is not

  Two places: the `notify_all` fan-out (both halves of it — accounts and
  participants), and `HostNotify.user/4`. NOT `Notifications.deliver/2`, which
  is the lower and more tempting layer: deliver/2 cannot see whether what it
  is carrying is critical, so putting the check there would silence a
  cancellation and there would be nothing at the call site left to say
  otherwise.
  """

  import Ecto.Query

  alias Autogenesis.EventMutes.Mute
  alias Autogenesis.Repo

  @doc """
  Everyone who has turned this event down, as a MapSet of member keys.

  One query per fan-out, and empty for almost every event — the common case
  costs an index hit and nothing else.
  """
  def keys(build_id) when is_integer(build_id) do
    from(m in Mute, where: m.build_id == ^build_id, select: m.member_key)
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def keys(_), do: MapSet.new()

  @doc "Has this one person turned this event down?"
  def muted?(build_id, member_key) when is_integer(build_id) and is_binary(member_key) do
    Repo.exists?(from(m in Mute, where: m.build_id == ^build_id and m.member_key == ^member_key))
  rescue
    _ -> false
  end

  def muted?(_, _), do: false

  @doc """
  Turn this event down, or back up. Idempotent in both directions — a person
  tapping mute twice has muted it, not muted it and errored.
  """
  def set(build_id, member_key, true) when is_integer(build_id) and is_binary(member_key) do
    %Mute{}
    |> Mute.changeset(%{build_id: build_id, member_key: member_key})
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:build_id, :member_key])
    |> case do
      {:ok, _} -> {:ok, true}
      {:error, _} -> {:error, :failed}
    end
  end

  def set(build_id, member_key, false) when is_integer(build_id) and is_binary(member_key) do
    from(m in Mute, where: m.build_id == ^build_id and m.member_key == ^member_key)
    |> Repo.delete_all()

    {:ok, false}
  end

  def set(_, _, _), do: {:error, :bad_args}
end
