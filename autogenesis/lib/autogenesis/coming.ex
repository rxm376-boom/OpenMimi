defmodule Autogenesis.Coming do
  @moduledoc """
  ALERTS-PLAN §3.1 — WHAT IS GOING TO REACH ME ABOUT THIS EVENT, AND HOW I STOP
  IT.

  The bolt has always been history: what reached me. This is its other half,
  and it exists because the honest version of that surface has to be
  actionable — a list of things arriving with no way to stop any of them reads
  worse than not showing the list at all.

  ## The boundary, which is the whole design

  This is the GUEST'S side of a platform whose other readers are all hosts, so
  it obeys the rule `Commitments` was written to: it reads the event's own
  platform facts and nothing about anybody else. No `EventBrief` (that module
  is full of host-only facts and one careless call there puts the roster in a
  guest's inbox), no roster, no counts, no other person's answer. A reader
  learns what the EVENT does, never what anybody on it has done.

  It is also not per-person in its content — the rows are the same for every
  reader, and only `muted` is theirs. That is deliberate: the moment this had
  to say "and you're bringing the ice" it would need the brief, and the day
  that becomes worth it, `Commitments` is where the sentence already lives.

  ## What muting does and does not do

  It stops Mimi PUSHING and EMAILING this reader about this event. It does not
  touch the group chat, which is a room they can leave on its own terms and
  which carries other people's words as well as Mimi's. And it never suppresses
  a change of plan or a cancellation — `Announce` marks those `critical` and
  the fan-out skips the mute set for them, for the reason the email opt-out
  already carries: an unsubscribe is from the chatter, not from the event.
  """

  alias Autogenesis.{Automations, EventMutes, Room, Running}

  @doc """
  `%{"muted" => bool, "rows" => [%{"id", "title", "detail"}]}` for one reader.

  `member_key` is the roster's unified id — an account id as a string or a
  participant token — so a link guest gets the same answer an account holder
  does, which is the point of the surface.
  """
  def for_viewer(build, member_key) do
    %{
      "muted" => is_binary(member_key) and EventMutes.muted?(Map.get(build, :id), member_key),
      "rows" => countdown(build) ++ room_rows(build) ++ page_rows(build)
    }
  rescue
    _ -> %{"muted" => false, "rows" => []}
  end

  # THE COUNTDOWN, in the second person. The host's row in "Runs by itself"
  # describes what it does to their guests; this is the same fact told to one
  # of them, and it says nothing when the host has turned it off — a list of
  # what is coming that names something that is not coming is worse than short.
  defp countdown(build) do
    lifecycle = Map.get(build, :lifecycle)

    cond do
      lifecycle not in ["dated", "recurring"] ->
        []

      is_nil(Map.get(build, :lifecycle_param)) ->
        []

      not Running.arc_on?(Map.get(build, :id)) ->
        []

      lifecycle == "recurring" ->
        [row("arc", "The countdown", "You'll hear the day before and on the day.")]

      true ->
        [
          row(
            "arc",
            "The countdown",
            "You'll hear a week out, the day before and on the day – and afterwards, about photos."
          )
        ]
    end
  end

  defp room_rows(build) do
    case Room.guest_lines(build) do
      [] -> []
      lines -> Enum.map(lines, fn %{"id" => id, "detail" => detail} -> row(id, "In the chat", detail) end)
    end
  end

  # THE EVENT'S OWN VOICE (UX-AUDIT-10 M2). The page can message one person
  # about their own part in it – an order that is ready, a slot that is theirs,
  # their turn coming round – and none of it was on this list, so the list
  # implied it was the whole list and was not.
  #
  # ONE row, not one per send, and that is the design rather than a shortcut.
  # Those sentences are written against page bindings ("You're up at
  # $local.assign_time"), so quoting them here would print "you're up at this";
  # and a page with nine of them would push the countdown off the screen. The
  # row also says the true thing about muting, which is the sharper half of the
  # defect: the switch said only a change of plan would reach you, and a page
  # send reached you anyway.
  defp page_rows(build) do
    case Map.get(build, :id) do
      id when is_integer(id) ->
        if Automations.page_speaks_to_guests?(id) do
          [
            row(
              "page",
              "The event itself",
              "This event can message you about your own part in it – an order that's ready, a slot that's yours, your turn coming round. Those still reach you if you mute."
            )
          ]
        else
          []
        end

      _ ->
        []
    end
  end

  defp row(id, title, detail), do: %{"id" => id, "title" => title, "detail" => detail}
end
