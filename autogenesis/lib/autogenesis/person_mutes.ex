defmodule Autogenesis.PersonMutes do
  @moduledoc """
  MUTE A PERSON (Sep 18 2026).

  The owner: "a per-user 'mute' option – 'mute all notifications from sam' –
  so a person can be unbothered by a community member without blocking
  them." And: one switch, not a menu of them – somebody who wants to be
  unbothered by another wants it everywhere.

  ## What it is

  SILENT, NOT GONE. Everything the muted person sends still arrives where it
  always did – the DM thread, the invites list, the bell, the event chat –
  with no push, no email and no badge. A bell row is written already read.
  Hiding it outright would be a block by another name, and would cost the
  person the invitation they did want.

  UNILATERAL AND INVISIBLE. The muted person is not told and nothing about
  them changes: still a friend, still able to message, invite and post.

  ## "From" whom

  Every send the platform makes on a person's behalf names them: a DM, an
  invitation, a friend request, a join request, their chat posts, their
  photos and memories in a friend alert, and – for somebody who is not a host
  of it – anything an event THEY host sends: their blasts, Mimi's countdown
  and nudges on it, "you're in". The senders pass `from_user_ids` to
  `Notifications.deliver/2` (or `from_user_id` to `reach_out/2`) and the
  decision is made here, once. A batch of several people is silent only when
  every one of them is muted.

  ## The one thing a mute never silences

  A change of plan, a cancellation or a restoration (`Announce`, the only
  `critical` sends) on an event the person has actually committed to: they
  RSVP'd going or maybe, or they co-host it. Anywhere else a mute wins – the
  owner, Sep 18 2026: "if i haven't + i mute, i clearly don't care."
  """

  import Ecto.Query

  alias Autogenesis.Repo

  defmodule Mute do
    @moduledoc false
    use Ecto.Schema
    import Ecto.Changeset

    schema "person_mutes" do
      field :user_id, :integer
      field :muted_user_id, :integer
      timestamps(type: :utc_datetime, updated_at: false)
    end

    def changeset(row, attrs) do
      row
      |> cast(attrs, [:user_id, :muted_user_id])
      |> validate_required([:user_id, :muted_user_id])
      |> unique_constraint([:user_id, :muted_user_id])
    end
  end

  @doc "Mute `muted_id` for `user_id`. Idempotent. Never yourself."
  def mute(user_id, muted_id) when is_integer(user_id) and is_integer(muted_id) and user_id != muted_id do
    case Repo.get(Autogenesis.Accounts.User, muted_id) do
      nil ->
        {:error, "There's nobody by that name."}

      _ ->
        %Mute{}
        |> Mute.changeset(%{user_id: user_id, muted_user_id: muted_id})
        |> Repo.insert(on_conflict: :nothing, conflict_target: [:user_id, :muted_user_id])

        track("person_muted", user_id, true)
        :ok
    end
  end

  def mute(_, _), do: {:error, "You can't mute that."}

  @doc "Unmute. Idempotent."
  def unmute(user_id, muted_id) when is_integer(user_id) and is_integer(muted_id) do
    from(m in Mute, where: m.user_id == ^user_id and m.muted_user_id == ^muted_id) |> Repo.delete_all()
    track("person_muted", user_id, false)
    :ok
  end

  def unmute(_, _), do: {:error, "You can't unmute that."}

  @doc "Does `user_id` mute `other_id`?"
  def muted?(user_id, other_id) when is_integer(user_id) and is_integer(other_id) do
    Repo.exists?(from(m in Mute, where: m.user_id == ^user_id and m.muted_user_id == ^other_id))
  rescue
    _ -> false
  end

  def muted?(_, _), do: false

  @doc "Everybody `user_id` mutes, as a MapSet of ids."
  def muted_ids(user_id) when is_integer(user_id) do
    from(m in Mute, where: m.user_id == ^user_id, select: m.muted_user_id) |> Repo.all() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def muted_ids(_), do: MapSet.new()

  @doc "Everybody who mutes `other_id`, as a MapSet of ids – for a fan-out."
  def muters_of(other_id) when is_integer(other_id) do
    from(m in Mute, where: m.muted_user_id == ^other_id, select: m.user_id) |> Repo.all() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def muters_of(_), do: MapSet.new()

  @doc "The people `user_id` mutes, for the list they undo it from."
  def list(user_id) when is_integer(user_id) do
    from(m in Mute,
      join: u in Autogenesis.Accounts.User,
      on: u.id == m.muted_user_id,
      where: m.user_id == ^user_id,
      order_by: [desc: m.inserted_at],
      select: u
    )
    |> Repo.all()
    |> Enum.map(fn u ->
      %{"user_id" => u.id, "name" => Autogenesis.Accounts.User.signature_name(u), "handle" => u.username || ""}
    end)
  rescue
    _ -> []
  end

  def list(_), do: []

  @doc """
  Should this delivery to `recipient` arrive silently? `from` is the account
  ids it is on behalf of: silent when there is at least one and every one of
  them is muted. `opts`: `critical: true` with `build_id:` lets a change of
  plan through to somebody committed to that event.
  """
  def silence?(recipient, from, opts \\ [])

  def silence?(recipient, from, opts) when is_integer(recipient) do
    senders = from |> List.wrap() |> Enum.filter(&(is_integer(&1) and &1 != recipient)) |> Enum.uniq()

    cond do
      senders == [] ->
        false

      not all_muted?(recipient, senders) ->
        false

      Keyword.get(opts, :critical) == true and committed?(Keyword.get(opts, :build_id), recipient) ->
        false

      true ->
        true
    end
  rescue
    _ -> false
  end

  def silence?(_, _, _), do: false

  defp all_muted?(recipient, senders) do
    muted = muted_ids(recipient)
    Enum.all?(senders, &MapSet.member?(muted, &1))
  end

  # Committed to the event: RSVP'd going or maybe, or co-hosting it.
  defp committed?(build_id, user_id) when is_integer(build_id) do
    Autogenesis.Sandbox.cohost?(build_id, user_id) or
      match?(%{status: s} when s in ["going", "maybe"], Autogenesis.Rsvps.get(build_id, Integer.to_string(user_id)))
  rescue
    _ -> false
  end

  defp committed?(_, _), do: false

  defp track(event, user_id, on) do
    Autogenesis.Funnel.track(event, %{user_id: user_id, props: %{"on" => on}})
  rescue
    _ -> :ok
  end
end
