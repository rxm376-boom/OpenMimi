defmodule Autogenesis.HostNotify do
  @moduledoc """
  One door for the platform's own pushes to people about an event — the
  hosts (owner + co-hosts) when the event needs them, or one guest when the
  host decided something about them. Rides the ordinary notification
  pipeline (push + in-app, the user's channel prefs), `data` reaches the
  client verbatim (kind "manager_brief" / "rsvp_request" open the desk,
  "blast_suggested" the composer, "rsvp_approved" the event).
  """

  require Logger

  # MANAGER-PLAN §3 (owner decision): a page change Mimi made by itself is
  # the surprising kind — it goes by email too, so a host with push off never
  # opens a rearranged event cold. Messages and admissions stay push-only.
  @email_kinds ~w(manager_shaped)

  # ONE EMAIL A DAY (owner, Oct 2 2026; walk Journey 14): the news people
  # make on an event reaches a host who has no app as a daily digest
  # (`Workers.HostDigest`), never an email per join or answer.
  @digest_kinds ~w(invite_accepted member_joined rsvps guestbook stickers)

  @doc "Push `headline` to the build's owner and co-hosts."
  def hosts(build, headline, data) when is_map(data) do
    [build.owner_id | Autogenesis.Sandbox.cohost_user_ids(build.id)]
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.each(&user(&1, build, headline, data))
  rescue
    e -> Logger.warning("HostNotify: hosts push failed for build #{build.id}: #{Exception.message(e)}")
  end

  @doc """
  Push `headline` to one account about a build.

  ALERTS-PLAN §3.1: a guest who turned this event down is skipped, and a HOST
  never is. Both halves matter. This door carries the audience's own pushes as
  well as the hosts' (`ArchiveActivity` reaches everyone who was there through
  it), so without the check a mute would be honoured by the blast and ignored
  by the photographs. And a host's desk is WORK rather than chatter — a host
  who wants their own event quieter turns a row off in "Runs by itself", which
  stops the thing happening instead of hiding it from one person.
  """
  def user(uid, build, headline, data) when is_integer(uid) do
    if muted_for?(uid, build) do
      :ok
    else
      deliver_to_user(uid, build, headline, data)
    end
  rescue
    e -> Logger.warning("HostNotify: push failed for user #{uid}: #{Exception.message(e)}")
  end

  def user(_, _, _, _), do: :ok

  defp muted_for?(uid, build) do
    not host?(uid, build) and
      Autogenesis.EventMutes.muted?(Map.get(build, :id), to_string(uid))
  rescue
    _ -> false
  end

  defp host?(uid, build) do
    uid == Map.get(build, :owner_id) or
      uid in Autogenesis.Sandbox.cohost_user_ids(Map.get(build, :id))
  rescue
    _ -> false
  end

  # SPLIT OUT OF `user/4` so the mute check can stand in a HEAD rather than
  # inside the body it guards — a `rescue` cannot see a variable bound in the
  # body it is guarding, and this file has one.
  # THE EVENT'S NAME IS THE PUSH'S TITLE, NOT PART OF ITS SENTENCE.
  #
  # `dispatch(:push, …)` builds a two-part notification: the TITLE from the
  # rule's `display_text` and the BODY from the event's `message`. Both were
  # handed the same `headline`, so every push this door sent showed one
  # sentence twice — once bold, once under it — and the in-app row then said
  # the event's name a third time in its own chip.
  #
  # Split, which is what the two fields were always for:
  #
  #   push title   the event's name, which is what a person scanning a lock
  #                screen is looking for. Same judgement VISUAL-PLAN §2 made
  #                for the email signature and for the same reason: "Mimi: 3
  #                days to go" tells them which product sent it, not which of
  #                their plans it is about.
  #   push body    the headline, unchanged.
  #   in-app       the headline, unchanged — the row draws the name itself.
  #
  # So a caller passes the SENTENCE and never the name. `care.ex` was
  # prefixing "<title>: " onto its own headline to make up for this and no
  # longer has to.
  defp deliver_to_user(uid, build, headline, data) do
    channels = if Map.get(data, "kind") in @email_kinds, do: ["push", "email"], else: ["push"]

    # PERSON-MUTE: who this is on behalf of. A caller names the person who
    # did something ("_from": Sam wants in, Sam joined); to somebody who is
    # not a host, the event's own words are its HOST's. A host is never
    # silenced by their own co-host's event – the desk is work.
    {from, data} = Map.pop(data, "_from")
    # MEDIA-AUDIT U8: a picture for the push, never part of the routing data.
    {image, data} = Map.pop(data, "_image")

    from =
      cond do
        List.wrap(from) != [] -> List.wrap(from)
        host?(uid, build) -> []
        true -> [Map.get(build, :owner_id)]
      end

    title =
      case Map.get(build, :title) do
        t when is_binary(t) and t != "" -> t
        _ -> "Mimi"
      end

    Autogenesis.Notifications.deliver(
      %{id: nil, user_id: uid, build_id: build.id, channels: channels, display_text: title, digest: Map.get(data, "kind") in @digest_kinds},
      %{
        rule_id: nil,
        origin: :mine,
        user_id: uid,
        build_id: build.id,
        topic: "lifecycle",
        message: headline,
        data: data,
        image: image,
        from_user_ids: from
      }
    )
  end
end
