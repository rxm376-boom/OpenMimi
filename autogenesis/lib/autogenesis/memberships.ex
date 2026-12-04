defmodule Autogenesis.Memberships do
  @moduledoc """
  WHAT LEAVING AN EVENT MEANS, in one place, because it means two different
  things either side of the event itself.

  Before it has happened, leaving is simple: you are not coming, so the
  collaborator row goes and the RSVP goes with it. Nothing happened, so there
  is nothing to remember.

  After it has happened, the same tap used to delete the same row, and the
  event fell out of the person's rail, their archive wall and their memories
  with it. That is the defect MEMORIES-PLAN §5 is about, and it ran in both
  directions: a host's "Remove" erased somebody's night out, and a person's own
  "Leave" erased it more thoroughly than they could have meant.

  So after the event, releasing somebody writes an `attendances` row first. The
  membership still ends — they come off the roster and the page closes to them
  — but the fact that they were there survives it, and the grid reads the union
  of live membership and attendance.

  ## Two acts, no longer conflated

  Removing somebody from a past event ends their membership. It does NOT
  change the record of who came: their RSVP stands, the headcount stands, and
  everyone else's memory of that night says what it said this morning. A host
  who means "she didn't actually come" has a tool for that already — setting
  somebody's RSVP — and it is the honest one. Before the event the RSVP is
  still cleared, because there the seat is real and holding it costs somebody
  else a place.

  ## Not for guests

  Accounts only, deliberately. A token guest has no rail and no grid, so there
  is no memory here for the platform to keep; `Participants.remove/2` stays
  exactly what it was.
  """

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Autogenesis.{Attendances, PagePhase, Rsvps, Sandbox}

  @reasons ~w(removed left)

  @doc """
  End `user_id`'s membership of `build`, keeping the fact of their attendance
  if the event has already happened.

  `reason` is "removed" (the host took them off) or "left" (their own tap).
  Returns `{:ok, :released}` when a row was actually taken away, matching
  `Sandbox.remove_collaborator/2`'s contract closely enough for its callers.
  """
  def release(build, user_id, reason \\ "removed")

  def release(%Sandbox.Build{} = build, user_id, reason)
      when is_integer(user_id) and reason in @reasons do
    past? = happened?(build)
    # A RUNNING series with a closed round is already somebody's memory
    # (MEMORIES-PLAN §5, owner Sep 16 2026) without having "happened": its
    # rounds did. So the fact is kept on `memory?/1` (`keep?`), while the seat below is
    # still cleared on `past?` — the live round's place is real.
    keep? = past? or memory?(build)

    # Only somebody who was actually ON it can have been at it. Without this
    # a stray remove_member for a non-member would mint an attendance row and
    # put an event on the archive wall of a person who never had it. The owner
    # has no collaborator row and is never removed, so they never land here.
    was_member? = Sandbox.collaborator?(build.id, user_id)

    # FIRST, so a failure to record cannot be preceded by a successful delete.
    # An event that has happened keeps the fact even if the roster write below
    # goes wrong; the reverse would lose it silently.
    if keep? and was_member? do
      case Attendances.record(build.id, user_id, reason) do
        {:ok, _} ->
          :ok

        {:error, reason_struct} ->
          Logger.error(
            "Memberships.release: attendance not recorded for " <>
              "build #{build.id}/user #{user_id}: #{inspect(reason_struct)}"
          )
      end
    end

    result = Sandbox.remove_collaborator(build.id, user_id)

    # UX-AUDIT-3 M6: a standing "every week" ends with the membership – they
    # left, or the host took a regular who drifted away off the event.
    Autogenesis.StandingRsvps.forget(build.id, user_id)

    # UX-AUDIT-5 M5: and so do their own alerts on it. Custom alerts are a
    # host's, and somebody who is off the event – a co-host who left, an owner
    # who handed it on and chose to go – has no business hearing about it.
    # One delete, whatever the reason they went.
    if is_integer(user_id) do
      Autogenesis.Repo.delete_all(
        from(r in Autogenesis.Notifications.Rule, where: r.build_id == ^build.id and r.user_id == ^user_id)
      )
    end

    # The seat only exists while the event is still to come. Afterwards the
    # RSVP is a record of what happened rather than a claim on a place, and
    # this act is not the one that says it didn't.
    unless past? do
      Rsvps.clear_member(build.id, to_string(user_id))
      # UX-AUDIT-5 M1: and what they were bringing is open again. Worded on
      # the desk without their name – leaving is private.
      Autogenesis.ClaimRelease.free(build, to_string(user_id), reason)
    end

    case result do
      {:ok, _} -> {:ok, :released}
      other -> other
    end
  end

  def release(build_id, user_id, reason) when is_integer(build_id) do
    case Sandbox.get_build(build_id) do
      %Sandbox.Build{} = build -> release(build, user_id, reason)
      _ -> {:error, "Build not found"}
    end
  end

  def release(_, _, _), do: {:error, "Build not found"}

  @doc """
  Did this event already happen? `PagePhase.past?/2` is the platform's one
  answer (a three-day trip is not past on day one), and a cancelled event is
  never past for this purpose: nothing happened, so there is nothing to keep.
  """
  def happened?(%Sandbox.Build{} = build) do
    is_nil(Map.get(build, :cancelled_at)) and PagePhase.past?(build)
  rescue
    _ -> false
  end

  def happened?(_), do: false

  @doc """
  IS THIS EVENT A MEMORY YET — `happened?/1`, or a recurring series still
  running with at least one closed round (`Epochs.running_memory?/1`).

  The server's reading of the client's `Build.inMemories`. Different from
  `happened?/1` on exactly one shape, and deliberately: a running series is
  "during" to the page, the RSVP and the countdown, and a memory to the grid.
  """
  def memory?(%Sandbox.Build{} = build) do
    happened?(build) or Autogenesis.Epochs.running_memory?(build)
  rescue
    _ -> false
  end

  def memory?(_), do: false

  @doc """
  Every event this person can still reach as a memory, whether or not they are
  still a member: their own builds plus the ones they were released from.

  The launcher's list is deliberately NOT widened — it is an authorization
  source for a dozen callers, and a released event belongs on the archive wall
  rather than in the rail's live half.
  """
  def memory_builds(user_id) when is_integer(user_id) do
    Attendances.builds(user_id)
  end

  def memory_builds(_), do: []

  @doc """
  HOW MANY PEOPLE HOLD THIS EVENT AS A MEMORY, the owner excluded.

  Live members plus everyone released from it, counted once each. This is the
  number `delete_build` owes somebody before it destroys the row: photos and
  messages are things ON the event, and this is the count of people whose own
  archive the event would leave.
  """
  def remembered_by_count(build_id) when is_integer(build_id) do
    members =
      Autogenesis.Repo.all(
        from(c in Sandbox.Collaborator, where: c.build_id == ^build_id, select: c.user_id)
      )

    released =
      Autogenesis.Repo.all(
        from(a in Sandbox.Attendance, where: a.build_id == ^build_id, select: a.user_id)
      )

    (members ++ released) |> Enum.uniq() |> length()
  rescue
    _ -> 0
  end

  def remembered_by_count(_), do: 0

  @doc """
  Can this viewer reach the platform's composed memory of this event — the
  archive tile and the memory view? True for a member, and true for somebody
  released from it, and false for anybody else.
  """
  def may_remember?(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    Sandbox.member?(build_id, user_id) or Attendances.attended?(build_id, user_id)
  end

  def may_remember?(_, _), do: false
end
