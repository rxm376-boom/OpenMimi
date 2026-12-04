defmodule Autogenesis.Workers.HostBrief do
  @moduledoc """
  ONE MORNING MESSAGE PER HOST, NOT PER EVENT (ASSISTANT-BLUEPRINT §3.8,
  Sep 21 2026).

  The daily sweep used to push each event's digest on its own: a host with
  four events got four pushes, none of which said what Mimi had already done.
  Now each event's sweep leaves what it would have said (`"digest_pending"`)
  and asks for this host's brief; the brief waits a few minutes so every event
  swept in the same morning run is in it, then sends one push:

      "2 things need you – Friendsgiving: Nobody's bringing dessert · Trivia
       Night: 4 maybes. Mimi sent 5 messages since yesterday."

  With ONE thing on ONE event it opens that decision (the popup); otherwise
  the bell, whose top strip lists what waits on the host per event
  (`Autogenesis.OpenDecisions`). Unique per host and day, so a second event's
  sweep cannot send a second brief.

  A view over each event's own state – no event reads another's records.
  """

  use Oban.Worker, queue: :default, max_attempts: 2

  import Ecto.Query
  require Logger

  alias Autogenesis.{Repo, Sandbox}

  @gather_seconds 15 * 60

  @doc "Ask for this host's brief for `date` (their morning)."
  def enqueue(user_id, %Date{} = date) when is_integer(user_id) do
    %{"user_id" => user_id, "date" => Date.to_iso8601(date)}
    |> new(schedule_in: @gather_seconds, unique: [period: 86_400, keys: [:user_id, :date], fields: [:worker, :args]])
    |> Oban.insert()

    :ok
  rescue
    _ -> :ok
  end

  def enqueue(_, _), do: :ok

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => uid, "date" => date}}) do
    send_brief(uid, date)
    :ok
  rescue
    e ->
      Logger.warning("HostBrief failed for #{inspect(uid)}: #{Exception.message(e)}")
      :ok
  end

  def perform(_), do: :ok

  @doc false
  def send_brief(uid, date) do
    builds = hosted(uid)
    ids = Enum.map(builds, & &1.id)
    pending = Sandbox.Store.get_raw_many(ids, "digest_pending")

    items =
      for b <- builds,
          %{"for" => ^date} = p <- [Map.get(pending, b.id)],
          uid not in List.wrap(p["briefed"]),
          titles = List.wrap(p["titles"]),
          titles != [] or List.wrap(p["notes"]) != [],
          do: {b, titles, p}

    did = sent_since(ids, DateTime.add(DateTime.utc_now(), -86_400, :second))

    case compose(items, did) do
      nil ->
        :ok

      {line, data} ->
        needs = Enum.sum(Enum.map(items, fn {_, t, _} -> length(t) end))

        # NOTHING TO DO IS NOT AN EMAIL (WALK-LOG Journey 39, Found broken
        # 10): a host with no app got "Nothing needs you today" as their
        # first email from the event. The quiet brief is a push, a line in
        # the bell; without the app it is not sent at all.
        if needs > 0 or Autogenesis.Notifications.has_app?(uid), do: deliver(uid, items, line, data)

        Autogenesis.Funnel.track("host_brief_sent", %{
          user_id: uid,
          props: %{"events" => length(items), "needs" => Enum.sum(Enum.map(items, fn {_, t, _} -> length(t) end)), "did" => did}
        })

        Enum.each(items, fn {b, _, _} -> briefed(b.id, uid) end)
    end
  end

  # PER HOST, NOT PER EVENT (UX-AUDIT-11 M3). The sweep leaves ONE pending
  # digest per event and asks for a brief for EACH host; the first host's
  # brief used to clear it, so a co-host's – or the owner's, when the co-host
  # was first – found nothing to say. Each host is struck off on their own
  # instead, and a host whose brief failed is still owed one. The next
  # morning's sweep writes a fresh row, which clears the list.
  defp briefed(build_id, uid) do
    case Sandbox.Store.get_raw(build_id, "digest_pending", nil) do
      %{} = p -> Sandbox.Store.put_quiet(build_id, "digest_pending", Map.put(p, "briefed", Enum.uniq([uid | List.wrap(p["briefed"])])))
      _ -> :ok
    end
  end

  @doc """
  The brief's sentence and where it opens, or nil when there is nothing to
  say. Pure. `items` = `[{build, titles, pending}]`, `did` = sends by Mimi.
  """
  def compose([], 0), do: nil

  def compose([], did), do: {"Nothing needs you today. Mimi sent #{did} message#{plural(did)} since yesterday.", %{"kind" => "host_brief", "open" => "bell"}}

  # Only notes this morning (Mimi's hello, news with nothing to do): said as
  # what it is. "N things need you" counts only what does (WALK-LOG journey 3).
  def compose([_ | _] = items, did) do
    case Enum.split_with(items, fn {_, titles, _} -> titles != [] end) do
      {[], quiet} -> {quiet_line(quiet) <> did_tail(did), %{"kind" => "host_brief", "open" => "bell"}}
      {needing, _quiet} -> compose_needs(needing, did)
    end
  end

  defp compose_needs([{b, [only], p}], did) do
    data =
      case p["concern"] do
        c when is_binary(c) -> %{"kind" => "concerns", "open" => "decision", "concern" => c, "build_id" => b.id}
        _ -> %{"kind" => "concerns", "open" => "desk", "build_id" => b.id}
      end

    {only <> did_tail(did), data}
  end

  defp compose_needs([{b, titles, _p}], did) do
    {Enum.join(Enum.take(titles, 3), " · ") <> did_tail(did), %{"kind" => "concerns", "open" => "desk", "build_id" => b.id, "count" => length(titles)}}
  end

  defp compose_needs(items, did) do
    n = items |> Enum.map(fn {_, t, _} -> length(t) end) |> Enum.sum()
    per = items |> Enum.take(3) |> Enum.map_join(" · ", fn {b, [first | _], _} -> "#{b.title || "An event"}: #{first}" end)
    {"#{n} thing#{plural(n)} need#{if n == 1, do: "s", else: ""} you – #{per}#{did_tail(did)}", %{"kind" => "host_brief", "open" => "bell", "count" => n}}
  end

  # One event's brief goes out UNDER that event (its name is the push's title
  # and the Alerts row's label), so naming it again read "Nothing needs you
  # today – Friendsgiving: I'll help make sure Friendsgiving…" (walk, Oct 1
  # 2026). The name leads each note only when there are several events.
  defp quiet_line([{_b, _, p}]) do
    "Nothing needs you today – " <> to_string(p |> Map.get("notes") |> List.wrap() |> List.first())
  end

  defp quiet_line(quiet) do
    notes =
      quiet
      |> Enum.take(3)
      |> Enum.map_join(" · ", fn {b, _, p} -> "#{b.title || "An event"}: #{p |> Map.get("notes") |> List.wrap() |> List.first()}" end)

    "Nothing needs you today – " <> notes
  end

  defp did_tail(0), do: ""
  defp did_tail(n), do: ". Mimi sent #{n} message#{plural(n)} since yesterday."

  defp plural(1), do: ""
  defp plural(_), do: "s"

  # One event's brief goes out under that event, as the digest always did (its
  # name is the push's title); across events it is Mimi's own.
  defp deliver(uid, [{b, _, _}], line, data), do: Autogenesis.HostNotify.user(uid, b, line, data)

  defp deliver(uid, _items, line, data) do
    Autogenesis.Notifications.deliver(
      %{id: nil, user_id: uid, build_id: nil, channels: ["push"], display_text: "Mimi"},
      %{rule_id: nil, origin: :mine, user_id: uid, build_id: nil, topic: "lifecycle", message: line, data: data, from_user_ids: []}
    )
  end

  defp sent_since(ids, since) when ids != [] do
    from(i in Autogenesis.Intents.Intent,
      where: i.build_id in ^ids and i.state == "sent" and i.sent_at >= ^DateTime.truncate(since, :second),
      select: count(i.id)
    )
    |> Repo.one()
  rescue
    _ -> 0
  end

  defp sent_since(_, _), do: 0

  @doc false
  # The events this person hosts (owner or co-host), lately alive – the
  # digest reads the same list (`Workers.HostDigest`).
  def hosted(uid) do
    cohost = Sandbox.cohost_build_ids(uid) |> MapSet.to_list()

    from(b in Sandbox.Build,
      where: (b.owner_id == ^uid or b.id in ^cohost) and is_nil(b.cancelled_at) and b.updated_at > ago(90, "day"),
      select: %{id: b.id, title: b.title, owner_id: b.owner_id}
    )
    |> Repo.all()
  end
end
