defmodule Autogenesis.MessageReads do
  @moduledoc """
  Cross-device read state for community chat. Because users run miniapps on
  multiple devices, "unread since I last looked" CANNOT live in client memory —
  reading on a phone must clear the badge on a laptop. So last-read is persisted
  per (user, build), and unread is computed against it server-side.
 
  Unread for (user, build) = count of messages in that build with
    id > last_read_message_id AND user_id != me AND not deleted
  (your own messages never count as unread, and a message the sender took
  back or a host removed is gone from the badge the moment it is gone).
 
  PUBLIC builds are intentionally excluded from the home-screen counter (too
  noisy) — that exclusion is applied at the fan-out site (BuildMessages post
  path / UserChannel), not here; this module just counts.
  """
 
  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.MessageReads.Read
  alias Autogenesis.BuildMessages.Message
 
  # ==========================================================================
  # READ STATE
  # ==========================================================================
 
  @doc """
  Mark a build's chat as read up to the newest message for this user. Upserts
  the (user, build) row with the current max message id. Returns {:ok, 0} with
  the now-zero unread count so callers can rebroadcast.
  """
  def mark_read(user_id, build_id)
      when is_integer(user_id) and is_integer(build_id) do
    max_id =
      from(m in Message,
        where: m.build_id == ^build_id,
        select: max(m.id)
      )
      |> Repo.one() || 0
 
    %Read{}
    |> Read.changeset(%{
      user_id: user_id,
      build_id: build_id,
      last_read_message_id: max_id
    })
    |> Repo.insert(
      on_conflict: [set: [last_read_message_id: max_id]],
      conflict_target: [:user_id, :build_id]
    )
 
    {:ok, 0}
  end
 
  def mark_read(_, _), do: {:ok, 0}
 
  @doc "Unread count for one (user, build)."
  def unread_count(user_id, build_id)
      when is_integer(user_id) and is_integer(build_id) do
    last_read = get_last_read(user_id, build_id)
 
    from(m in Message,
      where:
        m.build_id == ^build_id and m.id > ^last_read and is_nil(m.deleted_at) and
          (is_nil(m.user_id) or m.user_id != ^user_id),
      select: count(m.id)
    )
    |> Repo.one() || 0
  end
 
  def unread_count(_, _), do: 0
 
  @doc """
  Unread counts for many builds at once, for the home screen. Returns
  %{build_id => count} for builds with >0 unread (others omitted). `build_ids`
  should already be the user's NON-PUBLIC builds (caller filters public out).
  """
  def unread_counts(user_id, build_ids)
      when is_integer(user_id) and is_list(build_ids) and build_ids != [] do
    # ONE grouped query (no N+1): left-join each message to this user's per-build
    # read watermark and count newer messages not authored by them. The per-build
    # threshold is handled in SQL via coalesce, so a build with no read row counts
    # everything (> 0). group_by emits a row only for builds that actually have
    # unread messages, so the result map is already filtered to count > 0.
    from(m in Message,
      left_join: r in Read,
      on: r.build_id == m.build_id and r.user_id == ^user_id,
      where:
        m.build_id in ^build_ids and is_nil(m.deleted_at) and (is_nil(m.user_id) or m.user_id != ^user_id) and
          m.id > coalesce(r.last_read_message_id, 0),
      group_by: m.build_id,
      select: {m.build_id, count(m.id)}
    )
    |> Repo.all()
    |> Map.new()
  end
 
  def unread_counts(_, _), do: %{}
 
  defp get_last_read(user_id, build_id) do
    from(r in Read,
      where: r.user_id == ^user_id and r.build_id == ^build_id,
      select: r.last_read_message_id
    )
    |> Repo.one() || 0
  end
end