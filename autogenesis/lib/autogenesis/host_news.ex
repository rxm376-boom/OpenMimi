defmodule Autogenesis.HostNews do
  @moduledoc """
  THE HOST HEARS WHAT PEOPLE DO ON THEIR EVENT (Sep 2026).

  Four things a person does on an event used to reach the host only if they
  happened to be looking at it:

    * **joins** — an invite accepted (the inviter was told nothing, so a host
      who asked somebody to co-host never learned they said yes), or an invite
      code claimed;
    * **rsvps** — "Sam's coming" / "Sam can't make it". Only the approval
      gate's "wants to join" and the waitlist ever notified anybody;
    * **guestbook** — a signature. The app had an icon and a settings row for
      it since July; the server never sent one;
    * **stickers** — the same, for the sticker wall.

  Each is a row in "Runs by itself" (`rows/2`, kind `:news`) the host can put
  down, and each goes out through `HostNotify`, so the delivery rule is the
  platform's one rule: in-app and push, email when there is no app.

  ## Loud enough, not louder

  A signature and a join are individual and go out as they happen. Answers
  and stickers come in bursts, so they SETTLE: the write signals
  `Workers.HostNews`, which waits a couple of minutes and says it once — "3
  new answers – Sam and Ana are coming, Lee can't make it · 12 going". A
  sticker is never attributed: the wall's attribution is the owner's alone
  on the page, and a push is not the place to widen that.

  Nobody is told about their own doing: the person who acted is left out,
  and an answer a host set on somebody's behalf is not news to the hosts.
  """

  require Logger

  alias Autogenesis.{HostNotify, Rsvps, Sandbox}

  @off_key "host_news_off"
  @marks_key "host_news"

  @kinds [
    {"joins",
     %{
       title: "People joining",
       detail: "Tells you when someone accepts your invite, joins with their code, or joins by the link.",
       cadence: "when someone joins"
     }},
    {"rsvps",
     %{
       title: "Answers coming in",
       detail: "Tells you who's coming and who can't – a few at once arrive as one line.",
       cadence: "as people answer"
     }},
    {"guestbook",
     %{
       title: "Guestbook signatures",
       detail: "Tells you when someone signs, with what they wrote.",
       cadence: "when someone signs"
     }},
    {"stickers",
     %{
       title: "Stickers on the wall",
       detail: "Tells you when stickers are added – never who added them.",
       cadence: "as stickers land"
     }}
  ]

  def kinds, do: Enum.map(@kinds, &elem(&1, 0))

  # ── the four doors ─────────────────────────────────────────────────────────

  @doc "An invite was accepted: tell whoever sent it."
  def invite_accepted(%{build_id: build_id, sender_id: sender_id, receiver_id: receiver_id} = invite)
      when is_integer(build_id) and is_integer(sender_id) do
    with build when not is_nil(build) <- Sandbox.get_build(build_id),
         true <- on?(build_id, "joins"),
         true <- sender_id != receiver_id do
      who = name_of(build_id, receiver_id)
      title = title_of(build)

      line =
        if Map.get(invite, :as_cohost) == true,
          do: "#{who} will co-host #{title}",
          else: "#{who} joined #{title}"

      HostNotify.user(sender_id, build, line, %{"kind" => "invite_accepted", "open" => "event", "_from" => receiver_id})
      log(build, "joins", line)
    end

    :ok
  rescue
    e ->
      Logger.warning("HostNews.invite_accepted failed: #{Exception.message(e)}")
      :ok
  end

  def invite_accepted(_), do: :ok

  @doc "Somebody claimed an invite code: tell the hosts."
  def joined(build_id, member_key) when is_integer(build_id) do
    with build when not is_nil(build) <- Sandbox.get_build(build_id),
         true <- on?(build_id, "joins") do
      line = "#{name_of(build_id, member_key)} joined #{title_of(build)}"
      tell_hosts(build, line, %{"kind" => "member_joined", "open" => "event"}, member_key)
      log(build, "joins", line)
    end

    :ok
  rescue
    _ -> :ok
  end

  def joined(_, _), do: :ok

  @doc """
  Somebody took part through the LINK and landed on the list (Sep 17 2026).
  The host was told nothing: an account that voted on a date was added
  silently, and the People sheet could not tell them from an invitee. Same
  "joins" switch as an accepted invite — it is the same question, who is on my
  event — but a shared link can bring twenty people in a minute, so it
  SETTLES like answers do: "Sam joined Party by the link", or "3 people joined
  Party by the link – Sam, Ana and Lee".
  """
  def joined_by_link(build_id, member_key) when is_integer(build_id) do
    if on?(build_id, "joins") do
      marks = marks(build_id)
      pending = Map.get(marks, "link_joins") || []
      put_marks(build_id, Map.put(marks, "link_joins", Enum.uniq(pending ++ [to_string(member_key)])))
      Autogenesis.Workers.HostNews.signal(build_id, "link_joins")
    end

    :ok
  rescue
    _ -> :ok
  end

  def joined_by_link(_, _), do: :ok

  @doc "The link-joins line for a settled batch of names. Pure."
  def link_joins_line(build, names) do
    title = title_of(build)

    case names do
      [one] -> "#{one} joined #{title} by the link"
      many -> "#{length(many)} people joined #{title} by the link – #{join_names(many)}"
    end
  end

  @doc "A guestbook signature: the hosts, with the words."
  def signed(build, member_key, name, text) when is_binary(text) do
    with %{id: build_id} when is_integer(build_id) <- build,
         true <- on?(build_id, "guestbook") do
      words = text |> String.replace(~r/\s+/, " ") |> String.trim() |> String.slice(0, 100)
      who = presence(name) || name_of(build_id, member_key)
      line = "#{who} signed the guestbook on #{title_of(build)}: “#{words}”"
      tell_hosts(build, line, %{"kind" => "guestbook", "open" => "event"}, member_key)
      log(build, "guestbook", line)
    end

    :ok
  rescue
    _ -> :ok
  end

  def signed(_, _, _, _), do: :ok

  @doc "A sticker landed. Counted now, told once it settles."
  def sticker_added(%{id: build_id}, member_key, emoji) when is_integer(build_id) do
    if on?(build_id, "stickers") do
      marks = marks(build_id)
      pending = Map.get(marks, "stickers") || %{}

      next = %{
        "n" => (pending["n"] || 0) + 1,
        "emoji" => Enum.take([to_string(emoji) | pending["emoji"] || []], 5),
        "by" => Enum.uniq([to_string(member_key) | pending["by"] || []])
      }

      put_marks(build_id, Map.put(marks, "stickers", next))
      Autogenesis.Workers.HostNews.signal(build_id, "stickers")
    end

    :ok
  rescue
    _ -> :ok
  end

  def sticker_added(_, _, _), do: :ok

  @doc "The channel's write tag landed (the same choke point the room uses)."
  def touched(build_id, :rsvp_changed) when is_integer(build_id) do
    if on?(build_id, "rsvps"), do: Autogenesis.Workers.HostNews.signal(build_id, "rsvps")
    :ok
  rescue
    _ -> :ok
  end

  def touched(_, _), do: :ok

  # ── settling (the worker) ──────────────────────────────────────────────────

  @doc "Say what settled. Called by `Workers.HostNews` and by tests."
  def settle(build_id, "rsvps") when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    marks = marks(build_id)
    since = parse_at(marks["rsvps_at"]) || DateTime.add(now, -15 * 60, :second)
    hosts = host_keys(build)

    fresh =
      build_id
      |> Rsvps.list()
      |> Enum.filter(fn r ->
        after?(r.updated_at, since) and r.status in ~w(going maybe no) and
          Map.get(r, :approval) != "pending" and
          to_string(r.member_key) not in hosts and to_string(r.set_by || r.member_key) not in hosts
      end)

    put_marks(build_id, Map.put(marks, "rsvps_at", DateTime.to_iso8601(now)))

    if fresh != [] and on?(build_id, "rsvps") do
      names = Rsvps.member_names(build_id, Enum.map(fresh, & &1.member_key))
      line = rsvp_line(build, fresh, names, Rsvps.counts(build_id))
      tell_hosts(build, line, %{"kind" => "rsvps", "open" => "event"}, nil)
      log(build, "rsvps", line)
    end

    :ok
  rescue
    e ->
      Logger.warning("HostNews.settle rsvps failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def settle(build_id, "stickers") when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    marks = marks(build_id)
    pending = Map.get(marks, "stickers") || %{}
    put_marks(build_id, Map.delete(marks, "stickers"))

    n = pending["n"] || 0

    if n > 0 and on?(build_id, "stickers") do
      emoji = (pending["emoji"] || []) |> Enum.reverse() |> Enum.join(" ")
      title = title_of(build)

      line =
        if n == 1,
          do: "Someone added #{emoji} to #{title}",
          else: "#{n} new stickers on #{title} #{emoji}"

      # The hosts who placed them are not told about their own.
      tell_hosts(build, String.trim(line), %{"kind" => "stickers", "open" => "event"}, pending["by"] || [])
      log(build, "stickers", line)
    end

    :ok
  rescue
    _ -> :ok
  end

  def settle(build_id, "link_joins") when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    marks = marks(build_id)
    keys = Map.get(marks, "link_joins") || []
    put_marks(build_id, Map.delete(marks, "link_joins"))
    hosts = host_keys(build)
    keys = Enum.reject(keys, &(&1 in hosts))

    # WALK-LOG journey 4: a guest who came by the link AND answered was two
    # lines at once – "joined by the link" and "…is coming". Their answer's
    # line says it, so the join line keeps only the people who have not
    # answered (or whose answer the host will not hear about: answers off,
    # or held for approval).
    answered =
      if on?(build_id, "rsvps") do
        build_id
        |> Rsvps.list()
        |> Enum.filter(&(&1.status in ~w(going maybe no) and Map.get(&1, :approval) != "pending"))
        |> MapSet.new(&to_string(&1.member_key))
      else
        MapSet.new()
      end

    keys = Enum.reject(keys, &MapSet.member?(answered, &1))

    if keys != [] and on?(build_id, "joins") do
      names = Rsvps.member_names(build_id, keys)
      line = link_joins_line(build, Enum.map(keys, &(Map.get(names, &1) || "Someone")))
      tell_hosts(build, line, %{"kind" => "member_joined", "via" => "link", "open" => "event"}, keys)
      log(build, "joins", line)
    end

    :ok
  rescue
    _ -> :ok
  end

  def settle(_, _), do: :ok

  @doc """
  The one line for a batch of answers. Pure over the rows, names and counts,
  so every phrasing is pinned without a database.
  """
  def rsvp_line(build, rows, names, counts) do
    title = title_of(build)
    name = fn r -> Map.get(names, to_string(r.member_key)) || "Someone" end

    case rows do
      [r] ->
        case r.status do
          "going" -> "#{name.(r)} is coming to #{title}"
          "maybe" -> "#{name.(r)} might come to #{title}"
          _ -> "#{name.(r)} can't make it to #{title}"
        end

      rows ->
        groups =
          ~w(going maybe no)
          |> Enum.flat_map(fn status ->
            case Enum.filter(rows, &(&1.status == status)) do
              [] -> []
              rs -> [join_names(Enum.map(rs, name)) <> " " <> predicate(status, length(rs))]
            end
          end)

        going = Map.get(counts, :headcount) || Map.get(counts, :going) || 0
        "#{length(rows)} new answers on #{title} – #{Enum.join(groups, ", ")} · #{going} going"
    end
  end

  defp predicate("going", 1), do: "is coming"
  defp predicate("going", _), do: "are coming"
  defp predicate("maybe", _), do: "might come"
  defp predicate(_, _), do: "can't make it"

  defp join_names([a]), do: a
  defp join_names([a, b]), do: "#{a} and #{b}"
  defp join_names([a, b, c]), do: "#{a}, #{b} and #{c}"
  defp join_names([a, b | rest]), do: "#{a}, #{b} and #{length(rest)} more"

  # ── "Runs by itself" ───────────────────────────────────────────────────────

  @doc "The switch rows for `Autogenesis.Running`, only where the event can produce them."
  def rows(build, log_index \\ %{}) do
    over = overrides(Map.get(build, :id))
    types = page_types(build)

    @kinds
    |> Enum.reject(fn {kind, _} -> irrelevant?(kind, types) end)
    |> Enum.map(fn {kind, meta} ->
      %{
        id: "news:" <> kind,
        kind: :news,
        author: :platform,
        title: meta.title,
        detail: meta.detail,
        cadence: meta.cadence,
        audience: :you,
        acts?: false,
        enabled: Map.get(over, kind, true) != false,
        pausable: true,
        last_run: Map.get(log_index, "news:" <> kind)
      }
    end)
  end

  @doc "Switch one kind on or off for an event."
  def set_on(build_id, kind, enabled) when is_integer(build_id) and is_boolean(enabled) do
    if kind in kinds() do
      Sandbox.Store.put_quiet(build_id, @off_key, %{"kinds" => Map.put(overrides(build_id), kind, enabled)})
      {:ok, %{"id" => "news:" <> kind, "enabled" => enabled}}
    else
      {:error, :unknown_row}
    end
  end

  def set_on(_, _, _), do: {:error, :bad_args}

  def on?(build_id, kind), do: Map.get(overrides(build_id), kind, true) != false

  defp irrelevant?("guestbook", types), do: not MapSet.member?(types, "Guestbook")
  defp irrelevant?("stickers", types), do: not MapSet.member?(types, "StickerWall")
  defp irrelevant?(_, _), do: false

  defp page_types(build) do
    case Map.get(build, :raw_code) do
      raw when is_binary(raw) and raw not in ["", "bad_code"] -> raw |> Jason.decode!() |> Autogenesis.PagePhase.types_in()
      _ -> MapSet.new()
    end
  rescue
    _ -> MapSet.new()
  end

  # ── shared ─────────────────────────────────────────────────────────────────

  # The hosts, minus whoever did it (a key, or a list of keys).
  defp tell_hosts(build, line, data, actor) do
    actors = actor |> List.wrap() |> Enum.map(&to_string/1)

    # PERSON-MUTE: news only about people this host muted arrives silently;
    # a batch with anybody else in it is still news.
    data =
      Map.put(data, "_from", Enum.flat_map(actors, fn a ->
        case Integer.parse(a) do
          {id, ""} -> [id]
          _ -> []
        end
      end))

    [build.owner_id | Sandbox.cohost_user_ids(build.id)]
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.reject(&(to_string(&1) in actors))
    |> Enum.each(&HostNotify.user(&1, build, line, data))
  end

  defp host_keys(build) do
    [build.owner_id | Sandbox.cohost_user_ids(build.id)] |> Enum.filter(&is_integer/1) |> Enum.map(&to_string/1)
  end

  defp log(build, kind, line) do
    Autogenesis.AutomationLog.record("host_news", %{
      build_id: build.id,
      user_id: build.owner_id,
      detail: %{"message" => line, "kind" => kind}
    })
  rescue
    _ -> :ok
  end

  # Every line here goes to the HOSTS. An invitee the host named only by
  # address is "Guest" to everyone else, and was "Guest joined …" to the host
  # who typed that address (walk, Journey 35) – the address is the host's own
  # word for them.
  defp name_of(build_id, key) do
    key = to_string(key)
    name = Map.get(Rsvps.member_names(build_id, [key]), key)

    if name in [nil, "", Autogenesis.Participants.invitee_fallback_name()] do
      case Autogenesis.Participants.get(build_id, key) do
        %{email: e} when is_binary(e) and e != "" -> e
        _ -> name || "Someone"
      end
    else
      name
    end
  rescue
    _ -> "Someone"
  end

  defp title_of(build), do: presence(Map.get(build, :title)) || "your event"

  defp overrides(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @off_key, nil) do
      %{"kinds" => %{} = k} -> k
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp overrides(_), do: %{}

  defp marks(build_id), do: Sandbox.Store.get_raw(build_id, @marks_key, nil) || %{}
  defp put_marks(build_id, m), do: Sandbox.Store.put_quiet(build_id, @marks_key, m)

  defp parse_at(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp parse_at(_), do: nil

  defp after?(%DateTime{} = at, since), do: DateTime.compare(at, since) == :gt
  defp after?(%NaiveDateTime{} = at, since), do: after?(DateTime.from_naive!(at, "Etc/UTC"), since)
  defp after?(_, _), do: false

  defp presence(s) when is_binary(s) and s != "", do: s
  defp presence(_), do: nil
end
