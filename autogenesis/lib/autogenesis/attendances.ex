defmodule Autogenesis.Attendances do
  @moduledoc """
  THE FACT THAT YOU WERE THERE, once the membership that proved it is gone.

  Read alongside `Autogenesis.Memberships`, which is what writes here. This
  module only answers questions:

    * `build_ids/1`   — the events this person was at and is no longer on
    * `builds/1`      — the same, as builds, flagged `memory_only`
    * `attended?/2`   — is this one of them

  NOT AN AUTHORIZATION SOURCE for a page. It authorizes exactly two platform
  reads — the archive tile and the memory view — both of which are composed by
  the server out of things this person already saw. The page itself stays
  behind `Sandbox.member?/2`, which knows nothing about this table.
  """

  import Ecto.Query, warn: false

  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.{Attendance, Build}

  @doc "Build ids this user was at and is no longer a member of."
  def build_ids(user_id) when is_integer(user_id) do
    from(a in Attendance, where: a.user_id == ^user_id, select: a.build_id)
    |> Repo.all()
  end

  def build_ids(_), do: []

  @doc """
  The same events as builds, each flagged `memory_only: true`.

  A CANCELLED event is excluded because nothing happened —
  it is not a memory, it is a thing that did not occur.
  """
  def builds(user_id) when is_integer(user_id) do
    from(b in Build,
      join: a in Attendance,
      on: a.build_id == b.id,
      where: a.user_id == ^user_id and is_nil(b.cancelled_at),
      order_by: [desc: b.updated_at]
    )
    |> Repo.all()
    |> Enum.map(&%{&1 | memory_only: true})
  end

  def builds(_), do: []

  @doc "`builds/1` narrowed to `ids` — for a caller that names the events it wants."
  def builds(user_id, ids) when is_integer(user_id) and is_list(ids) do
    case Enum.filter(ids, &is_integer/1) do
      [] ->
        []

      ids ->
        from(b in Build,
          join: a in Attendance,
          on: a.build_id == b.id,
          where:
            a.user_id == ^user_id and b.id in ^ids and is_nil(b.cancelled_at)
        )
        |> Repo.all()
        |> Enum.map(&%{&1 | memory_only: true})
    end
  end

  def builds(_, _), do: []

  @doc "Was this person at this event, and are they now off it?"
  def attended?(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    from(a in Attendance, where: a.build_id == ^build_id and a.user_id == ^user_id)
    |> Repo.exists?()
  end

  def attended?(_, _), do: false

  @doc """
  Record it. Re-stamps rather than stacking, so a person who leaves, is
  re-added and leaves again has one row saying when it last ended.
  """
  def record(build_id, user_id, reason)
      when is_integer(build_id) and is_integer(user_id) and is_binary(reason) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    %Attendance{}
    |> Attendance.changeset(%{
      build_id: build_id,
      user_id: user_id,
      released_at: now,
      reason: reason
    })
    |> Repo.insert(
      on_conflict: [set: [released_at: now, reason: reason, updated_at: now]],
      conflict_target: [:build_id, :user_id]
    )
  end

  def record(_, _, _), do: {:error, :invalid}
end
