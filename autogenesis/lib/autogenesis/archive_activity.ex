defmodule Autogenesis.ArchiveActivity do
  @moduledoc """
  SOMEBODY ADDED SOMETHING TO THE ARCHIVE — the one notification that comes
  from an event after it is over.

  The nudges ARCHIVE-PLAN shipped ask people FOR their photos. This is the
  other half: telling the people who were there that photos arrived. It is
  the only reason to open an event that has already happened, and without it
  the archive fills up in silence.

  ## Only after the event

  Before it, a row added to a page is ordinary page activity and the people
  who care are already looking. After it, the same row is the reason to come
  back. `PagePhase.past?/2` is the whole gate.

  ## Batched, because six photos are one thing that happened

  Somebody empties their camera roll and that is ONE event worth telling
  people about, not six. The write path only signals; a job debounced per
  build decides, so a burst collapses into one push naming the total. Same
  arrangement as `Workers.EventRules.signal/1`, and for the same reason.

  ## Counted, not dated

  What is new is what the audience can see now and has never been told about,
  held in a Store row. The obvious alternative is to compare each row's `at`
  against a timestamp, and it is worse: `at` is a field the PAGE named, its
  format is whatever the page writes, and a row the platform cannot parse
  would be either invisible forever or announced repeatedly.

  ## Keyed, so a photograph is announced at most once (Sep 16 2026)

  It used to be a bare count — `count now - count last told` — and the photo
  approval gate broke that twice over once a host could take an approval
  back. Hiding one of five dropped the count to four and re-stamped four;
  showing it again made five, and the same photograph was announced a second
  time. (A deletion plus a new upload had the mirror fault: the count stood
  still and the new picture was never announced.)

  So the stamp keeps the REFS already told (`"refs"`, the row ids — the same
  key a like and an approval use), and only ever grows: a take-back removes
  nothing from it, so showing the picture again is not news. `"count"` stays
  beside it as the number currently visible. A stamp written before this has
  no `"refs"`; its first sweep falls back to the old count delta once and then
  writes the set, so no existing album re-announces its history.

  ## It rides the countdown's switch

  Not a fourth thing to turn off. This is the same audience and the same job
  as the arc — the platform telling the people who are coming about the event
  as it moves — and ARCHIVE-PLAN already put the two photo nudges behind that
  switch for exactly this reason. A host who turned the countdown off gets
  none of it.

  ## Everyone who was coming (owner, Sep 19 2026)

  It used to be accounts only, on the grounds that email was the wrong weight
  for "three photos arrived". The owner's rule replaced that: every
  notification reaches people the way a reminder does – push with the app,
  email without. So a guest without an account who said going or maybe gets
  the email too, capped at one a day per event (`email_guests/2`), and it is
  the moment the "keep this memory" sign-up is for.
  """

  require Logger

  alias Autogenesis.{Archive, Memories, PagePhase, Running, Sandbox}

  @seen_key "archive_media_seen"

  @doc """
  A row landed in a collection on this build — or a host let a photograph
  through (`approve_memory`), which is the same news for the people who were
  there. Cheap by construction: it
  enqueues and nothing else, and the job is unique per build for the debounce
  window, so a burst of inserts is one job.

  Best-effort — a failed enqueue costs a notification, never correctness.
  """
  def touched(build_id) when is_integer(build_id) do
    Autogenesis.Workers.ArchiveActivity.signal(build_id)
    :ok
  end

  def touched(_), do: :ok

  @doc """
  Decide and deliver for one build. Returns `{:ok, n}` with the number of
  people told, or `:ok` when there was nothing to say.
  """
  def sweep(build_id) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)

    with true <- Running.arc_on?(build_id),
         false <- Autogenesis.Announce.cancelled?(build),
         true <- PagePhase.past?(build),
         %{count: added, total: total, since: since, keys: keys} when added > 0 <- delta(build),
         # Switched off on its own (Sep 17 2026): falls to the else below,
         # which re-stamps, so nothing piles up to send later.
         true <- Autogenesis.Words.on?(build, if(added == 1, do: "arc.photos_added.one", else: "arc.photos_added.many")) do
      audience = audience(build, since)
      picture = first_new_picture(build)

      Enum.each(audience, fn uid ->
        Autogenesis.HostNotify.user(uid, build, line(build, added), %{
          "kind" => "archive_activity",
          "open" => "event",
          "_image" => picture
        })
      end)

      guests = email_guests(build, line(build, added))

      # The room's line below is the SAME news, so `Room` marks the archive
      # kind as sent elsewhere and `ChatDelivery` does not push or mail it a
      # second time.


      # ALERTS-PLAN §2: the room hears it too, from the delta computed above
      # rather than from a count of its own — two readings of "how many
      # pictures are there" is exactly how a counted notification comes to sit
      # one number behind itself, and `visible_keys/1` carries the comment
      # because it already happened once.
      Autogenesis.Room.say(build, "archive", %{added: added, total: total})

      stamp(build_id, keys)

      Autogenesis.AutomationLog.record("lifecycle_fire", %{
        build_id: build_id,
        user_id: build.owner_id,
        detail: %{
          "message" => line(build, added),
          "people" => length(audience) + guests,
          "milestone" => "archive_activity"
        }
      })

      {:ok, length(audience) + guests}
    else
      # Nothing new, or the event is not one this speaks about. Either way the
      # count is re-stamped so a page that gained rows BEFORE it was over does
      # not announce them all the first day it is.
      _ ->
        stamp_quiet(build_id)
        :ok
    end
  rescue
    e ->
      Logger.warning("ArchiveActivity: sweep failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def sweep(_), do: :ok

  # ---- internals -----------------------------------------------------------

  # THE PICTURE IN THE PUSH (MEDIA-AUDIT U8): the newest photograph everybody
  # told may see – the same visible set the count is taken from, so a photo a
  # host has not let through never rides a notification. Only one of our own
  # uploads, at its grid thumbnail (a small WebP every device can fetch); a
  # clip, a file or a picture from elsewhere sends the words alone.
  defp first_new_picture(build) do
    told = MapSet.new(seen(build.id)["refs"] || [])

    build
    |> Memories.partitioned()
    |> elem(0)
    |> Enum.reverse()
    |> Enum.find_value(fn item ->
      key = Map.get(item, "id") || "url:" <> to_string(Map.get(item, "url") || "")
      url = Map.get(item, "url")

      if not MapSet.member?(told, key) and Map.get(item, "kind", "image") == "image" and is_binary(url) and
           Autogenesis.Uploads.our_url?(url) do
        Autogenesis.Uploads.thumb_url(url)
      end
    end)
  rescue
    _ -> nil
  end

  # WHAT THE AUDIENCE CAN ACTUALLY SEE, which is not the same as what the album
  # holds. Under the approval gate a pending photograph is invisible to
  # everyone but its author and the host, so counting it here would announce
  # pictures nobody could open AND advance the stamp past them — leaving
  # nothing to say on the morning the host lets them through, which is the one
  # moment this notification exists for. `partitioned/1`'s first element is the
  # album for an ungated event and the approved set for a gated one, which is
  # exactly the number the guests are looking at.
  #
  # A photograph a host HID is not in that first element either, so hiding
  # one is silent — and because the told set below never shrinks, showing it
  # again is silent too. Announced at most once.
  defp delta(build) do
    keys = visible_keys(build)
    seen = seen(build.id)

    added =
      case seen["refs"] do
        refs when is_list(refs) ->
          told = MapSet.new(refs)
          Enum.count(keys, &(not MapSet.member?(told, &1)))

        # A stamp from before the told set existed: the old count delta, once.
        nil ->
          max(length(keys) - seen["count"], 0)
      end

    %{count: added, total: length(keys), since: seen["at"], keys: keys}
  end

  # ONE DEFINITION, read by the delta and by the quiet stamp. Two readings of
  # "how many pictures are there" is how a counted notification comes to sit
  # one number behind itself for ever.
  #
  # KEYED ON THE ROW ID, the key a like and an approval already use. A row
  # with no id cannot be approved (so it is never visible under the gate) but
  # can be visible on an ungated page, and it is keyed by its URL there rather
  # than dropped — dropping it would announce nothing about it, ever.
  defp visible_keys(build) do
    build
    |> Memories.partitioned()
    |> elem(0)
    |> Enum.map(fn item ->
      case Map.get(item, "id") do
        id when is_binary(id) and id != "" -> id
        _ -> "url:" <> to_string(Map.get(item, "url") || "")
      end
    end)
    |> Enum.uniq()
  end

  defp seen(build_id) do
    case Sandbox.Store.get_raw(build_id, @seen_key, nil) do
      %{"count" => c} = row when is_integer(c) ->
        %{"count" => c, "at" => row["at"], "refs" => if(is_list(row["refs"]), do: row["refs"], else: nil)}

      # Never stamped: nothing has been told, so the told set is empty rather
      # than unknown — the first sweep announces everything visible.
      _ ->
        %{"count" => 0, "at" => nil, "refs" => []}
    end
  end

  # `at` MEANS "WHEN THE ALBUM LAST CHANGED", not "when this last ran".
  #
  # It always meant that to `delta/1`, which hands it to `audience/2` as the
  # window to look for contributors in. But every sweep re-stamped it, and
  # most sweeps change nothing — a page with an order list signals this on
  # every collection insert — so an untouched album's timestamp crept forward
  # for ever and the window it described kept closing.
  #
  # SHELL-PLAN §4 made that latent bug live: the memories door badges on this
  # timestamp, so a stamp that moves when nothing arrived is a door that says
  # something is new every time anybody writes anything anywhere on the page.
  # Unchanged count, unchanged `at`.
  #
  # WITH THE TOLD SET, "changed" means SOMETHING NEW ARRIVED: the set grew.
  # A take-back or a deletion shrinks what is visible without anything
  # arriving, so it keeps its time — the door does not badge on a photograph
  # disappearing. A pre-set stamp keeps the old test (the count moved) for its
  # one conversion sweep.
  defp stamp(build_id, keys) do
    previous = seen(build_id)
    total = length(keys)

    told =
      (previous["refs"] || [])
      |> MapSet.new()
      |> MapSet.union(MapSet.new(keys))

    unchanged? =
      case previous["refs"] do
        refs when is_list(refs) -> MapSet.size(told) == length(Enum.uniq(refs))
        nil -> previous["count"] == total
      end

    at =
      if unchanged? and is_binary(previous["at"]) do
        previous["at"]
      else
        DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      end

    Sandbox.Store.put_quiet(build_id, @seen_key, %{
      "count" => total,
      "at" => at,
      "refs" => told |> MapSet.to_list() |> Enum.sort()
    })
  end

  @doc """
  WHEN THIS EVENT'S ALBUM LAST CHANGED, as an ISO string, or nil for a build
  that has never had media.

  SHELL-PLAN §4's badge is "what arrived since I last looked", and this is the
  cheap half of it: the stamp is already kept current by the sweep that runs
  on every collection insert, so the home rail reads a Store row instead of
  decoding an AST per past event on every app open.

  It is a fact about the EVENT, not about a viewer. Whose eyes have seen it is
  the other half, and that lives on the person (`users.memories_seen_at`).
  """
  def changed_at(build_id) when is_integer(build_id), do: seen(build_id)["at"]

  def changed_at(_), do: nil

  @doc """
  Batch `changed_at/1` — ONE grouped Store read for a list of build ids, the
  same shape the rail serializer already uses for the pulse cache.
  `%{build_id => iso}`; a build with no album is absent.
  """
  def changed_ats([]), do: %{}

  def changed_ats(build_ids) when is_list(build_ids) do
    build_ids
    |> Sandbox.Store.get_raw_many(@seen_key)
    |> Enum.reduce(%{}, fn
      {id, %{"at" => at}}, acc when is_binary(at) -> Map.put(acc, id, at)
      _, acc -> acc
    end)
  rescue
    _ -> %{}
  end

  @doc """
  THE MEMORY TILE'S COUNT (owner, Sep 29 2026): how many photos and files
  each event's album holds for everyone, beside when it last changed – the
  same stamp and the same ONE grouped read as `changed_ats/1`, so the
  gallery's count costs the rail nothing more. `%{build_id => %{at: iso |
  nil, count: n}}`; a build never stamped is absent (nothing in it).

  It is the stamp's `"count"` – the visible set, what everybody who opens the
  album sees – re-stamped by the debounced sweep after a row lands or leaves
  (`touched/1`), so it trails a new photo by the debounce window. It cannot
  be stamped sooner: the same stamp is what the sweep compares to decide what
  is news.
  """
  def album_stamps([]), do: %{}

  def album_stamps(build_ids) when is_list(build_ids) do
    build_ids
    |> Sandbox.Store.get_raw_many(@seen_key)
    |> Enum.reduce(%{}, fn
      {id, %{"count" => c} = row}, acc when is_integer(c) ->
        Map.put(acc, id, %{at: if(is_binary(row["at"]), do: row["at"]), count: c})

      _, acc ->
        acc
    end)
  rescue
    _ -> %{}
  end

  # Keep the count current without claiming anything was told, so the first
  # sweep after an event ends does not push a page's whole history at once.
  #
  # Nothing is written for a build with no media and nothing remembered, which
  # is most of them: every collection insert in the product signals this, and a
  # page with an order list has no archive to keep a count of.
  defp stamp_quiet(build_id) do
    # THE SAME COUNT `delta/1` TAKES, and it has to be: a quiet stamp written
    # from the whole album against a delta measured on the approved set would
    # stamp a number the next sweep can never exceed, and the notification
    # would go silent for good.
    keys = visible_keys(Sandbox.get_build!(build_id))
    previous = seen(build_id)

    if keys != [] or previous["count"] > 0 or (previous["refs"] || []) != [] do
      stamp(build_id, keys)
    end

    :ok
  rescue
    _ -> :ok
  end

  # Everyone who was there and holds an account, minus whoever has added
  # something since the last time this spoke — with a batch, the contributors
  # of the window ARE the people who caused it, and §7's rule is that it never
  # reaches them.
  defp audience(build, since) do
    contributed = contributors(build.id, since)

    ([build.owner_id | Sandbox.cohost_user_ids(build.id)] ++ coming(build.id))
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.reject(&MapSet.member?(contributed, &1))
  rescue
    _ -> []
  end

  defp coming(build_id) do
    (Autogenesis.Rsvps.member_keys(build_id, "going") ++
       Autogenesis.Rsvps.member_keys(build_id, "maybe"))
    |> Enum.uniq()
    |> Enum.map(&account_id/1)
    |> Enum.reject(&is_nil/1)
  end

  # GUESTS WITHOUT AN ACCOUNT who said going or maybe, by email – one of the
  # two halves of the platform's one delivery rule (push with the app, email
  # without). At most one a day per person per event: sweeps run minutes apart
  # while an album fills, and an inbox wants the news, not every batch. They
  # cannot add photos themselves (by design – adding is the sign-up hook), so
  # no contributor check applies, and the email's button is their own way
  # back in. Returns how many were sent.
  @guest_email_every_seconds 24 * 3600

  defp email_guests(build, line) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    muted = Autogenesis.EventMutes.keys(build.id)

    (Autogenesis.Rsvps.member_keys(build.id, "going") ++ Autogenesis.Rsvps.member_keys(build.id, "maybe"))
    |> Enum.map(&to_string/1)
    |> Enum.uniq()
    |> Enum.filter(&is_nil(account_id(&1)))
    |> Enum.reject(&MapSet.member?(muted, &1))
    |> Enum.filter(&guest_email_due?(build.id, &1, now))
    |> Enum.map(fn token ->
      Autogenesis.GuestConfirm.send(build, token, "photos", text: line)
      Sandbox.Store.put_quiet(build.id, guest_email_key(token), %{"at" => DateTime.to_iso8601(now)})
    end)
    |> length()
  rescue
    e ->
      Logger.warning("ArchiveActivity: guest emails failed for build #{build.id}: #{Exception.message(e)}")
      0
  end

  defp guest_email_due?(build_id, token, now) do
    with %{"at" => at} <- Sandbox.Store.get_raw(build_id, guest_email_key(token), nil),
         {:ok, dt, _} <- DateTime.from_iso8601(at) do
      DateTime.diff(now, dt) >= @guest_email_every_seconds
    else
      _ -> true
    end
  end

  defp guest_email_key(token), do: "archive_emailed:" <> token

  defp contributors(build_id, since) when is_binary(since) do
    case DateTime.from_iso8601(since) do
      {:ok, dt, _} -> Archive.contributors(build_id, DateTime.to_date(dt))
      _ -> MapSet.new()
    end
  rescue
    _ -> MapSet.new()
  end

  # NO STAMP YET — this is the album's FIRST announcement, so every row in it
  # is new and everybody who added one is a contributor. This clause used to
  # answer "nobody", which told the person who put up an event's first photo
  # that a photo had been added: the one case §7's rule exists to prevent,
  # and the commonest, since most albums are one person's upload.
  defp contributors(build_id, nil), do: Archive.contributors(build_id, ~D[1970-01-01])

  defp contributors(_build_id, _since), do: MapSet.new()

  defp account_id(key) when is_binary(key) do
    case Integer.parse(key) do
      {uid, ""} -> uid
      _ -> nil
    end
  end

  defp account_id(key) when is_integer(key), do: key
  defp account_id(_), do: nil

  # No names, deliberately. Under batching the contributor is often several
  # people, and the ORDER rows come back in belongs to the page rather than to
  # the platform — so naming one would be a guess. The count is the fact.
  # WORDS-PLAN: in this event's words.
  defp line(build, 1), do: Autogenesis.Words.text(build, "arc.photos_added.one", %{"title" => title(build)})
  defp line(build, n), do: Autogenesis.Words.text(build, "arc.photos_added.many", %{"count" => n, "title" => title(build)})

  defp title(build) do
    case Map.get(build, :title) do
      t when is_binary(t) and t != "" -> t
      _ -> "your event"
    end
  end
end
