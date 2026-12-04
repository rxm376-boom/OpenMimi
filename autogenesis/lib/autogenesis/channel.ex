defmodule Autogenesis.Channel do
  @moduledoc """
  WHERE THE ATTENDEES ARE — the one place that question is answered.

  VIRTUAL-PLAN §1. An event's venue may be a link instead of a place, or as
  well as one. That is the whole axis: Mimi remains a planning tool, it does
  not host the call and does not run the event while it happens.

  THE RULE THE CORPUS FOLLOWS: the channel describes where the ATTENDEES are,
  not where the coordination happens. Every Mimi event already has an online
  coordination surface — that is the product — so a shift board and a packing
  list are `in_person` events with online admin, not virtual events.

      "in_person"  a place, and the place is the point
      "virtual"    a link, and nobody travels
      "hybrid"     both, and the platform plans for both cohorts
      nil          UNSAID, which is every event that existed before this and
                   behaves exactly as it did

  ## The link is an address, with one extra rule

  `join_url` rides the ADDRESS gate — the same `guest_privacy` rung, the same
  `reveal_at` instant, redacted in the same places the street is. One secret,
  one gate; a second privacy control would be a second thing for a host to get
  wrong.

  The extra rule is a FLOOR, and it is the reason this function exists rather
  than a call to `GuestPrivacy.address_allowed?/2`: **a join link is never
  shown to somebody who has not answered**, whatever the rung says. An address
  leak means a stranger has to travel and be seen. A link leak means an
  anonymous stranger is in the room instantly — and on a recurring event,
  forever. `guest_privacy` defaults to `"open"`, so without the floor the
  commonest configuration in the product publishes the door key to every
  link-holder.

  A host who genuinely wants an unguarded link (a public webinar) can put one
  in the page itself, where it is their content and their choice. The platform
  will not do it on their behalf.
  """

  alias Autogenesis.GuestPrivacy

  @channels ~w(in_person virtual hybrid)

  @doc "The declared channels. nil — unsaid — is the fourth state and is not here."
  def channels, do: @channels

  @doc "This event's channel, or nil when it has not said."
  def of(build) when is_map(build) do
    case Map.get(build, :channel) do
      c when c in @channels -> c
      _ -> nil
    end
  end

  def of(_), do: nil

  @doc "Attendees are on a link and nobody travels."
  def virtual?(build), do: of(build) == "virtual"

  @doc "A room and a link, with two cohorts to plan for."
  def hybrid?(build), do: of(build) == "hybrid"

  @doc """
  There is a link to be at: virtual or hybrid. The question every link-shaped
  reader asks.
  """
  def online?(build), do: of(build) in ["virtual", "hybrid"]

  @doc """
  There is a place to be at: in_person, hybrid, or UNSAID.

  Unsaid counts, and that is what keeps every event built before this axis
  existed behaving exactly as it did — the desk still asks an undeclared event
  for its place.
  """
  def in_person?(build), do: of(build) in ["in_person", "hybrid", nil]

  @doc "The link itself, or nil. Says nothing about who may see it."
  def join_url(build) when is_map(build) do
    case Map.get(build, :join_url) do
      u when is_binary(u) -> if String.trim(u) == "", do: nil, else: String.trim(u)
      _ -> nil
    end
  end

  def join_url(_), do: nil

  @doc "Does this event have a link at all?"
  def has_link?(build), do: not is_nil(join_url(build))

  @doc """
  May this viewer see the link? The address gate, plus the floor.

  A host always may. Everybody else must be admitted by the address gate AND
  have actually answered — an `open` event's link still waits for an RSVP.
  """
  def link_allowed?(build, viewer_key) do
    cond do
      not online?(build) -> false
      GuestPrivacy.host?(build, viewer_key) -> true
      not GuestPrivacy.address_allowed?(build, viewer_key) -> false
      true -> answered?(build, viewer_key)
    end
  rescue
    _ -> false
  end

  @doc """
  The link this viewer may read, or nil. The one call every surface should
  make — the detail payload, `$context.event`, the calendar file and the push.

  CALLS-PLAN §2: a GUEST reads their own personal link
  (`Autogenesis.JoinLinks`), never the host's raw one — the raw link leaves the
  server only when somebody taps. A host reads the raw link: they set it and
  edit it. So does the host's "see it as a guest" preview, which is the host.
  """
  def link_for(build, viewer_key) do
    cond do
      not link_allowed?(build, viewer_key) -> nil
      personal?(build, viewer_key) -> Autogenesis.JoinLinks.url_for(build, viewer_key) || join_url(build)
      true -> join_url(build)
    end
  end

  defp personal?(build, viewer_key) do
    key = viewer_key && to_string(viewer_key)

    is_integer(Map.get(build, :id)) and is_binary(key) and key != "" and
      not String.starts_with?(key, "preview:") and not GuestPrivacy.host?(build, key)
  rescue
    _ -> false
  end

  @doc """
  WHY the link is withheld, so a surface can say something useful instead of
  showing a hole: "reveal" (not yet), "rsvp" (answer first), the rung's own
  name when the rung is what stops them, or nil when nothing does.

  Same argument as `details.locked` reporting whether it is the gate or a
  pending reveal holding the address: only one of those is something the
  viewer can act on.
  """
  def link_locked(build, viewer_key) do
    cond do
      not online?(build) -> nil
      # NOTHING IS HELD BACK WHEN THERE IS NOTHING TO HOLD. Without this the
      # answer for an unanswered viewer is "rsvp" whether or not a link
      # exists, and the page's own guard — which is written to stay silent
      # about a link the host has not added — never fires, so the event
      # promises a door it does not have. The host is told about the gap on
      # the desk, which is where they can close it.
      not has_link?(build) -> nil
      link_allowed?(build, viewer_key) -> nil
      not GuestPrivacy.revealed?(build) -> "reveal"
      not GuestPrivacy.address_allowed?(build, viewer_key) -> Map.get(build, :guest_privacy) || "open"
      true -> "rsvp"
    end
  rescue
    _ -> "rsvp"
  end

  # The floor. Deliberately not `at_level?("rsvp", …)` reimplemented here: a
  # going/maybe answer that is not awaiting approval is the same test the
  # address gate applies at its `rsvp` rung, asked through the RSVP itself so
  # there is one definition of "has answered".
  # UX-AUDIT-6 M5: the preview's answered stand-in has answered.
  defp answered?(_build, "preview:going"), do: true

  defp answered?(build, viewer_key) do
    case viewer_key && Autogenesis.Rsvps.get(Map.get(build, :id), to_string(viewer_key)) do
      %{status: s, approval: a} when s in ["going", "maybe"] and a in [nil, "approved"] -> true
      _ -> false
    end
  end
end
