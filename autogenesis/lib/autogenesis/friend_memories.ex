defmodule Autogenesis.FriendMemories do
  @moduledoc """
  TELLING FRIENDS ABOUT A PUBLIC MEMORY (PUBLIC-MEMORIES-PLAN, Sep 18 2026).

  Two alerts, both to the friends of somebody who holds a public memory, and
  never to anybody who was part of the event – they have it already, and
  the photos half of that is `ArchiveActivity`'s job.

  ## "New memory from Sam" – ONE PER EVENT

  When a memory becomes public on somebody's profile: the event ends, the
  host switches the memory to public, or a person adds it to their profile.
  Three friends with the same night on their profiles is ONE alert that
  names them, and a fourth who adds it tomorrow is not a second one. The
  `friend_memory_notices` row is the proof, written BEFORE the delivery with
  its unique index doing the refusing, so two sweeps racing cannot both send.

  ## "Sam shared 14 photos" – ONE PER FRIEND, PER BATCH

  When somebody's photos land in a public memory – a host's or a guest's
  (every guest's are in it since Sep 27 2026). Decided in the photo sweep
  every collection insert already debounces into (`Workers.ArchiveActivity`).
  Rarer, and exactly the thing a friend wants to hear
  about per person, so it is not grouped by event: two friends uploading to
  the same night are two alerts. A camera roll is one (the worker waits five
  minutes after the last row), and a picture is announced at most once – the
  told set per uploader only grows, the same rule `ArchiveActivity` keeps.

  Only a person who shows the memory on their own profile has their photos
  announced: the alert's tap opens the memory, and a friend can only open
  one that is on a profile they may see.

  ## Where it lands

  The ordinary delivery door (`Notifications.deliver/2`): the bell and a
  push, the owner's reach rule, under its own category – "friends_memories",
  one switch in notification settings – because it is neither your event
  nor activity on one you are in.
  """

  import Ecto.Query

  require Logger

  alias Autogenesis.{PublicMemories, Repo, Sandbox}
  alias Autogenesis.Sandbox.Build

  @category "friends_memories"
  @photos_told_key "friend_photos_told"

  # The most names an alert spells out before "and N more".
  @named 2

  def category, do: @category

  # ── signals ────────────────────────────────────────────────────────────────

  @doc "A memory may have become public on somebody's profile."
  def signal_memory(build_id) when is_integer(build_id),
    do: Autogenesis.Workers.FriendMemories.signal(%{"kind" => "memory", "build_id" => build_id})

  def signal_memory(_), do: :ok

  @doc """
  Every uploader's photos alert for one event, from `Workers.ArchiveActivity`
  – the job every collection insert already debounces into – so a row
  landing queues nothing of its own. A public memory only; each person whose
  photos are in it is decided on their own (`announce_photos/2`). Guest
  tokens are nobody's to publish and have no friends to tell.
  """
  def announce_build_photos(build_id) when is_integer(build_id) do
    with %Build{} = build <- Sandbox.get_build(build_id),
         true <- PublicMemories.listed?(build) do
      build
      |> PublicMemories.public_items()
      |> Enum.map(&to_string(&1["by"]))
      |> Enum.uniq()
      |> Enum.flat_map(fn key ->
        case Integer.parse(key) do
          {id, ""} -> [id]
          _ -> []
        end
      end)
      |> Enum.each(&announce_photos(build.id, &1))
    end

    :ok
  rescue
    _ -> :ok
  end

  def announce_build_photos(_), do: :ok

  # ── "new memory from Sam" ──────────────────────────────────────────────────

  @doc "Decide and deliver the event's memory alert. `{:ok, n}` told, or `:ok`."
  def announce_memory(build_id) when is_integer(build_id) do
    with %Build{} = build <- Sandbox.get_build(build_id),
         true <- PublicMemories.listed?(build) do
      # Whatever photos are public by now are part of the memory this alert
      # announces, not news of their own a minute later.
      stamp_all_quietly(build)

      people = PublicMemories.people_ids(build.id)
      showers = PublicMemories.showers(build)
      told = told_ids(build.id)
      steward = Autogenesis.Accounts.steward_id()

      grouped =
        Enum.reduce(showers, %{}, fn shower, acc ->
          shower
          |> Autogenesis.Social.friend_ids()
          |> Enum.reject(fn f ->
            f == steward or MapSet.member?(people, f) or MapSet.member?(told, f) or
              Autogenesis.Social.blocked_between?(f, shower) or
              # PERSON-MUTE: a muted friend is left out of the line; an alert
              # only about people this person muted is not sent at all.
              Autogenesis.PersonMutes.muted?(f, shower)
          end)
          |> Enum.reduce(acc, fn f, a -> Map.update(a, f, [shower], &[shower | &1]) end)
        end)

      names = names(showers)

      sent =
        Enum.count(grouped, fn {recipient, via} ->
          if claim(recipient, build.id) do
            deliver(recipient, build, memory_line(via, names), "friend_memory")
            true
          else
            false
          end
        end)

      if sent > 0 do
        Autogenesis.Funnel.track("friend_memory_notified", %{
          build_id: build.id,
          props: %{"people" => sent, "friends" => length(showers)}
        })
      end

      {:ok, sent}
    else
      _ -> :ok
    end
  rescue
    e ->
      Logger.warning("FriendMemories: memory alert failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def announce_memory(_), do: :ok

  # ── "Sam shared 14 photos" ─────────────────────────────────────────────────

  @doc "Decide and deliver one person's photos alert. `{:ok, n}` told, or `:ok`."
  def announce_photos(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    # Every account's collection insert signals this, so the cheap question
    # goes first: an event that is not a public memory has nothing to
    # announce and reads no rows. Anything that lands meanwhile is stamped
    # by `announce_memory/1` at the moment the memory does become public.
    with %Build{} = build <- Sandbox.get_build(build_id),
         true <- PublicMemories.listed?(build) do
      key = Integer.to_string(user_id)
      items = build |> PublicMemories.public_items() |> Enum.filter(&(to_string(&1["by"]) == key))
      told = told_refs(build.id, key)
      fresh = Enum.reject(items, &MapSet.member?(told, ref(&1)))

      cond do
        fresh == [] ->
          :ok

        # Not a public memory on this person's profile yet – during the event,
        # a private memory, a profile it is hidden from. What is there now is
        # stamped, so nothing old is announced the day it goes public.
        not PublicMemories.shown?(build, user_id) ->
          stamp(build.id, key, items)
          :ok

        true ->
          stamp(build.id, key, items)
          people = PublicMemories.people_ids(build.id)
          steward = Autogenesis.Accounts.steward_id()

          recipients =
            user_id
            |> Autogenesis.Social.friend_ids()
            |> Enum.reject(fn f ->
              f == steward or MapSet.member?(people, f) or Autogenesis.Social.blocked_between?(f, user_id) or
                Autogenesis.PersonMutes.muted?(f, user_id)
            end)

          name = Map.get(names([user_id]), user_id, "A friend")
          line = photos_line(name, fresh)
          Enum.each(recipients, &deliver(&1, build, line, "friend_photos"))

          if recipients != [] do
            Autogenesis.Funnel.track("friend_photos_notified", %{
              user_id: user_id,
              build_id: build.id,
              props: %{"people" => length(recipients), "added" => length(fresh)}
            })
          end

          {:ok, length(recipients)}
      end
    else
      _ -> :ok
    end
  rescue
    e ->
      Logger.warning("FriendMemories: photos alert failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def announce_photos(_, _), do: :ok

  # ── words ──────────────────────────────────────────────────────────────────

  # The event's name is the push's TITLE (the HostNotify rule), so the line is
  # the sentence without it.
  @doc false
  def memory_line(via, names) do
    shown =
      via
      |> Enum.uniq()
      |> Enum.map(&Map.get(names, &1, "A friend"))
      |> Enum.sort()

    "New memory from " <> people_phrase(shown)
  end

  defp people_phrase([one]), do: one
  defp people_phrase([a, b]), do: "#{a} and #{b}"

  defp people_phrase(list) do
    {first, rest} = Enum.split(list, @named)
    Enum.join(first, ", ") <> " and #{length(rest)} more"
  end

  @doc false
  def photos_line(name, items) do
    kinds = items |> Enum.map(&(&1["kind"] || "image")) |> Enum.uniq()
    n = length(items)

    what =
      cond do
        n == 1 and kinds == ["video"] -> "a video"
        n == 1 -> "a photo"
        kinds == ["video"] -> "#{n} videos"
        "video" in kinds -> "#{n} photos and videos"
        true -> "#{n} photos"
      end

    "#{name} shared #{what}"
  end

  # ── plumbing ───────────────────────────────────────────────────────────────

  defp deliver(recipient, build, line, kind) do
    title =
      case build.title do
        t when is_binary(t) and t != "" -> t
        _ -> "Mimi"
      end

    Autogenesis.Notifications.deliver(
      %{id: nil, user_id: recipient, build_id: build.id, channels: ["push"], display_text: title},
      %{
        rule_id: nil,
        origin: :others,
        user_id: recipient,
        build_id: build.id,
        topic: "memories",
        category: @category,
        message: line,
        # `open: memory` – the tap opens the PUBLIC memory, not the event,
        # which this person was never on.
        data: %{"kind" => kind, "open" => "memory"}
      }
    )
  rescue
    e -> Logger.warning("FriendMemories: delivery to #{recipient} failed: #{Exception.message(e)}")
  end

  defp claim(user_id, build_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {n, _} =
      Repo.insert_all("friend_memory_notices", [%{user_id: user_id, build_id: build_id, inserted_at: now}],
        on_conflict: :nothing,
        conflict_target: [:user_id, :build_id]
      )

    n == 1
  rescue
    _ -> false
  end

  defp told_ids(build_id) do
    from(n in "friend_memory_notices", where: n.build_id == ^build_id, select: n.user_id)
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  defp names(ids) do
    ids = Enum.filter(ids, &is_integer/1)

    from(u in Autogenesis.Accounts.User, where: u.id in ^ids)
    |> Repo.all()
    |> Map.new(&{&1.id, Autogenesis.Accounts.User.signature_name(&1)})
  rescue
    _ -> %{}
  end

  defp ref(item) do
    case Map.get(item, "id") do
      id when is_binary(id) and id != "" -> id
      _ -> "url:" <> to_string(Map.get(item, "url") || "")
    end
  end

  defp told_all(build_id) do
    case Sandbox.Store.get_raw(build_id, @photos_told_key, nil) do
      %{} = m -> m
      _ -> %{}
    end
  end

  defp told_refs(build_id, key), do: build_id |> told_all() |> Map.get(key, []) |> List.wrap() |> MapSet.new()

  # The told set only grows: a picture hidden and shown again, or deleted and
  # undone, is not announced a second time.
  defp stamp(build_id, key, items) do
    all = told_all(build_id)
    refs = (Map.get(all, key, []) ++ Enum.map(items, &ref/1)) |> Enum.uniq() |> Enum.sort()
    Sandbox.Store.put_quiet(build_id, @photos_told_key, Map.put(all, key, refs))
  end

  defp stamp_all_quietly(build) do
    build
    |> PublicMemories.public_items()
    |> Enum.group_by(&to_string(&1["by"]))
    |> Enum.each(fn {key, items} -> stamp(build.id, key, items) end)
  end
end
