defmodule Autogenesis.ScheduledMessages do
  @moduledoc """
  UX-AUDIT-3 M9 — WRITE IT NOW, SEND IT LATER.

  The pitch is "set it up on day one and it runs itself", and the most direct
  way to do that – a host's own message at a time the host chooses – was
  missing: the composer sent on tap. "Parking is on Oak St, come in the side
  gate" belongs to the morning of; "Thanks for coming – the photos are up!"
  to the day after.

  ## When it goes

  A message is scheduled against the EVENT, not a clock, wherever it can be:

    * `morning_of`   – the event's day, at the countdown's own "on the day" slot
    * `hour_before`  – an hour before it starts (the morning slot when it has
                       no start time)
    * `day_after`    – the day after, at noon
    * `at`           – a moment the host picked (`at`, UTC)

  so a message follows its event when the date moves. A dated event reads its
  CURRENT date; a series reads the occurrence it was written for (`for_date`),
  because "the morning of" means THAT Thursday. Times are the owner's clock
  (`LifecycleSweeper.owner_clock/3`), the same one the countdown keeps.

  ## What stops it

  Calling the event off drops every unsent message (they would be about an
  event that is not happening). A host can switch one off in "Runs by itself",
  where every scheduled message is a row (`Running`) – the one list of what
  acts on the event without a tap – and back on until it has gone.

  ## How it goes

  Exactly as if the host had tapped Send at that moment: the same
  `notify_all` door, the same audiences, the one delivery rule (push with the
  app, email without, in-app always), attributed to the host who wrote it.

  ## In the chat (owner, Sep 25 2026)

  A row whose `channel` is "chat" is a host's message scheduled from the
  event's chat. At its moment it is POSTED in the chat as that host, through
  the chat's own door (`BuildChannel.Inputs.post_chat/2`), so it reaches
  people exactly as a message typed then would. It has no audience – the chat
  is the audience. Until it goes it is the hosts' alone: inline in the chat
  for them, in Coming up and in the preview; a guest never sees it early.

  A host can change its words and its time, send it now, switch it off, or
  delete it, until it has gone (`edit/3`, `reschedule/3`, `send_now/2`,
  `set_enabled/3`, `delete/2`).
  """

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  require Logger

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Workers.LifecycleSweeper

  @anchors ~w(morning_of hour_before day_after at)
  @channels ~w(alerts chat)
  # A message whose moment passed this long ago while nothing swept (an
  # outage) is dropped rather than sent late – "see you in an hour" at 9pm
  # is worse than nothing.
  @stale_seconds 6 * 3600

  schema "scheduled_messages" do
    belongs_to :build, Sandbox.Build
    field :sender_id, :integer
    field :message, :string
    field :subject, :string
    field :audience, :string, default: "everyone"
    field :channel, :string, default: "alerts"
    field :anchor, :string
    field :at, :utc_datetime
    field :for_date, :date
    field :sent_at, :utc_datetime
    field :cancelled_at, :utc_datetime
    field :cancelled_reason, :string

    timestamps(type: :utc_datetime)
  end

  def anchors, do: @anchors

  @doc """
  Schedule `message` on `build`. `attrs`: "message", "anchor", "at" (ISO UTC,
  for `at`), "audience", "subject", "channel" ("alerts", the default, or
  "chat"). `{:ok, row}` | `{:error, reason}`.
  """
  def create(%{id: build_id} = build, sender_id, attrs) when is_map(attrs) do
    anchor = attrs["anchor"]
    text = String.trim(to_string(attrs["message"] || ""))
    channel = if attrs["channel"] in @channels, do: attrs["channel"], else: "alerts"

    with :ok <- check_text(text),
         :ok <- check_anchor(build, anchor),
         {:ok, at} <- parse_at(anchor, attrs["at"]),
         # The chat is its own audience.
         {:ok, audience} <- if(channel == "chat", do: {:ok, "everyone"}, else: audience(attrs["audience"])) do
      %__MODULE__{}
      |> change(%{
        build_id: build_id,
        sender_id: sender_id,
        message: String.slice(text, 0, 2000),
        # Cut like the message: an over-long subject used to reach the column
        # as-is and come back as a changeset error the handler could not read.
        subject: attrs["subject"] && String.slice(to_string(attrs["subject"]), 0, 200),
        audience: audience,
        channel: channel,
        anchor: anchor,
        at: at,
        for_date: if(Map.get(build, :lifecycle) == "recurring", do: Autogenesis.Occurrence.next(build, today(build)))
      })
      |> Repo.insert()
      |> announced()
    end
  end

  defp check_text(""), do: {:error, :empty}
  defp check_text(_), do: :ok

  defp check_anchor(_build, "at"), do: :ok

  # An anchor needs a day to anchor to.
  defp check_anchor(build, a) when a in @anchors do
    if Autogenesis.Occurrence.next(build, today(build)) || dated_day(build), do: :ok, else: {:error, :no_date}
  end

  defp check_anchor(_, _), do: {:error, :bad_anchor}

  defp parse_at("at", at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} ->
        if DateTime.compare(dt, DateTime.utc_now()) == :gt,
          do: {:ok, DateTime.truncate(dt, :second)},
          else: {:error, :in_the_past}

      _ ->
        {:error, :bad_time}
    end
  end

  defp parse_at("at", _), do: {:error, :bad_time}
  defp parse_at(_, _), do: {:ok, nil}

  defp audience(a) do
    case Autogenesis.Rsvps.blast_audience(a) do
      {:ok, audience} -> {:ok, audience}
      _ -> {:error, :unknown_audience}
    end
  end

  @doc "The unsent, uncancelled-or-switched-off messages on a build, soonest first."
  def list(build_id) when is_integer(build_id) do
    # A row the HOST switched off is still theirs to switch back on, so it
    # stays. One the platform dropped – the event was called off, its moment
    # passed unsent – is over, and used to sit in "Runs by itself" for ever
    # promising a send that will never happen (audit review, Sep 19 2026).
    from(m in __MODULE__,
      where:
        m.build_id == ^build_id and is_nil(m.sent_at) and
          (is_nil(m.cancelled_at) or m.cancelled_reason == "host"),
      order_by: [asc: m.inserted_at]
    )
    |> Repo.all()
  rescue
    _ -> []
  end

  def list(_), do: []

  @doc """
  Switch one off (`enabled: false`) or back on. A sent message stays sent;
  one dropped because the event was called off cannot be switched back on.
  """
  def set_enabled(build_id, id, enabled) when is_integer(build_id) and is_boolean(enabled) do
    case Repo.get_by(__MODULE__, id: id, build_id: build_id) do
      %__MODULE__{sent_at: nil, cancelled_reason: reason} = row when reason in [nil, "host"] ->
        row
        |> change(
          if enabled,
            do: %{cancelled_at: nil, cancelled_reason: nil},
            else: %{cancelled_at: now(), cancelled_reason: "host"}
        )
        |> Repo.update()
        |> announced()

      %__MODULE__{} ->
        {:error, :not_pausable}

      nil ->
        {:error, :unknown_row}
    end
  end

  @doc "One row on a build, or nil."
  def get(build_id, id) when is_integer(build_id) do
    case to_id(id) do
      n when is_integer(n) -> Repo.get_by(__MODULE__, id: n, build_id: build_id)
      _ -> nil
    end
  end

  def get(_, _), do: nil

  # Still the host's to change: not sent, and not dropped by the platform.
  defp open(build_id, id) do
    case get(build_id, id) do
      %__MODULE__{sent_at: nil, cancelled_reason: reason} = row when reason in [nil, "host"] -> {:ok, row}
      %__MODULE__{} -> {:error, :gone}
      nil -> {:error, :unknown_row}
    end
  end

  @doc "Change the words of one that has not gone yet."
  def edit(build_id, id, text) when is_integer(build_id) do
    text = String.trim(to_string(text || ""))

    with :ok <- check_text(text),
         {:ok, row} <- open(build_id, id) do
      row |> change(%{message: String.slice(text, 0, 2000)}) |> Repo.update() |> announced()
    end
  end

  @doc """
  Move one to a moment the host picked (`at`, ISO UTC, in the future). An
  event-anchored one ("the morning of") becomes a fixed time: the host has
  just said when.
  """
  def reschedule(build_id, id, at) when is_integer(build_id) do
    with {:ok, at} <- parse_at("at", at),
         {:ok, row} <- open(build_id, id) do
      row |> change(%{anchor: "at", at: at}) |> Repo.update() |> announced()
    end
  end

  @doc "Take one back for good – it never goes. Only until it has gone."
  def delete(build_id, id) when is_integer(build_id) do
    with {:ok, row} <- open(build_id, id) do
      row |> change(%{cancelled_at: now(), cancelled_reason: "deleted"}) |> Repo.update() |> announced()
    end
  end

  @doc "Send one now instead of at its time."
  def send_now(%{id: build_id} = build, id) when is_integer(build_id) do
    case open(build_id, id) do
      {:ok, %__MODULE__{cancelled_at: nil} = row} ->
        deliver(row, build)
        {:ok, row}

      {:ok, _switched_off} ->
        {:error, :switched_off}

      other ->
        other
    end
  end

  @doc """
  THE CHAT'S OWN SCHEDULED MESSAGES, for the hosts: every one still to go,
  soonest first, with when it goes (UTC) and whether it is switched off.
  """
  def chat_rows(build) do
    build.id
    |> list()
    |> Enum.filter(&(&1.channel == "chat"))
    |> Enum.map(fn m -> %{row: m, at: due_utc(m, build)} end)
    |> Enum.sort_by(&(&1.at && DateTime.to_unix(&1.at)))
  end

  @doc """
  The same list as the hosts' chat draws it: the words, when (ISO UTC), the
  Coming-up key its controls take, whether it is switched off, and who wrote
  it. A row with no time any more (its event lost its day) is left out, as it
  is in Coming up.
  """
  def chat_json(build) do
    names =
      build
      |> chat_rows()
      |> Enum.map(& &1.row.sender_id)
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()
      |> Map.new(fn id -> {id, writer_name(id)} end)

    for %{row: m, at: %DateTime{} = at} <- chat_rows(build) do
      %{
        "id" => m.id,
        "key" => "send:#{m.id}",
        "body" => m.message,
        "at" => DateTime.to_iso8601(DateTime.truncate(at, :second)),
        "state" => if(is_nil(m.cancelled_at), do: "planned", else: "stopped"),
        "sender_id" => m.sender_id,
        "sender_name" => Map.get(names, m.sender_id)
      }
    end
  rescue
    _ -> []
  end

  defp writer_name(id) do
    case Autogenesis.Accounts.get_user(id) do
      %{signature_name: s} when is_binary(s) and s != "" -> s
      %{username: u} when is_binary(u) and u != "" -> u
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # Every host with the event open redraws the chat's scheduled list – the
  # one who wrote it, a co-host, and whoever is looking when it goes. Host
  # sockets only (the co-hosts chat's own host-only push); a guest's socket
  # is never sent it.
  defp announce_chat(%__MODULE__{channel: "chat", build_id: build_id}) do
    build = Sandbox.get_build!(build_id)

    AutogenesisWeb.BuildChannel.Components.broadcast_build(
      build_id,
      {:host_chat, "scheduled_chat", %{"scheduled" => chat_json(build)}, Autogenesis.HostChat.team_ids(build)}
    )

    :ok
  rescue
    _ -> :ok
  end

  defp announce_chat(_), do: :ok

  # Pass a write's result through, telling the hosts' chats when it touched a
  # chat row.
  defp announced({:ok, row} = result) do
    announce_chat(row)
    result
  end

  defp announced(other), do: other

  @doc "When one goes, in UTC, or nil when the event has no day to anchor it."
  def due_utc(%{anchor: "at", at: %DateTime{} = at}, _build), do: at

  def due_utc(row, build) do
    case due_local(row, build) do
      %NaiveDateTime{} = l -> Autogenesis.OwnerClock.to_utc(build, l, DateTime.utc_now())
      _ -> nil
    end
  end

  defp to_id(n) when is_integer(n), do: n

  defp to_id(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_id(_), do: nil

  @doc """
  WHEN THIS MESSAGE GOES, in the owner's clock (a NaiveDateTime), or nil when
  the event has no day to anchor it to any more. `at` is compared in UTC by
  the sweep and never reaches here.
  """
  def due_local(%{anchor: "at"}, _build), do: nil

  def due_local(%{anchor: anchor} = row, build) do
    case anchor_day(row, build) do
      %Date{} = day ->
        case anchor do
          "morning_of" ->
            NaiveDateTime.new!(day, minute_time(LifecycleSweeper.slot_minute("d0", build)))

          "hour_before" ->
            case start_minute(Map.get(build, :start_time)) do
              m when is_integer(m) and m >= 60 -> NaiveDateTime.new!(day, minute_time(m - 60))
              # Before 1 AM: the hour before is the previous evening.
              m when is_integer(m) -> NaiveDateTime.new!(Date.add(day, -1), minute_time(m + 23 * 60))
              _ -> NaiveDateTime.new!(day, minute_time(LifecycleSweeper.slot_minute("d0", build)))
            end

          "day_after" ->
            NaiveDateTime.new!(Date.add(day, 1), ~T[12:00:00])
        end

      _ ->
        nil
    end
  end

  # A series: the occurrence it was written for. A one-off: its day NOW, so a
  # moved event carries its messages with it.
  defp anchor_day(%{for_date: %Date{} = d}, _build), do: d
  defp anchor_day(_row, build), do: dated_day(build) || Autogenesis.Occurrence.next(build, today(build))

  defp dated_day(build) do
    with "dated" <- Map.get(build, :lifecycle),
         p when is_binary(p) <- Map.get(build, :lifecycle_param),
         {:ok, d} <- Date.from_iso8601(String.slice(p, 0, 10)) do
      d
    else
      _ -> nil
    end
  end

  @doc """
  THE SWEEP (one a minute, `Workers.ScheduledMessages`): every unsent message
  that is due goes; every one on a called-off event is dropped. Returns
  `%{sent: n, dropped: n}`.
  """
  def sweep(now \\ DateTime.utc_now()) do
    rows =
      from(m in __MODULE__, where: is_nil(m.sent_at) and is_nil(m.cancelled_at))
      |> Repo.all()

    builds =
      rows
      |> Enum.map(& &1.build_id)
      |> Enum.uniq()
      |> then(fn ids -> from(b in Sandbox.Build, where: b.id in ^ids) |> Repo.all() end)
      |> Map.new(&{&1.id, &1})

    Enum.reduce(rows, %{sent: 0, dropped: 0}, fn row, acc ->
      case decide(row, Map.get(builds, row.build_id), now) do
        :send ->
          deliver(row, Map.fetch!(builds, row.build_id))
          %{acc | sent: acc.sent + 1}

        {:drop, reason} ->
          row |> change(%{cancelled_at: now(), cancelled_reason: reason}) |> Repo.update() |> announced()
          %{acc | dropped: acc.dropped + 1}

        :wait ->
          acc
      end
    end)
  rescue
    e ->
      Logger.warning("ScheduledMessages.sweep failed: #{Exception.message(e)}")
      %{sent: 0, dropped: 0}
  end

  @doc false
  # Pure over its inputs, for the tests: :send | :wait | {:drop, reason}.
  def decide(_row, nil, _now), do: {:drop, "gone"}

  def decide(row, build, now) do
    cond do
      not is_nil(Map.get(build, :cancelled_at)) ->
        {:drop, "called_off"}

      row.anchor == "at" ->
        due_by_utc(row.at, now)

      true ->
        case due_local(row, build) do
          nil ->
            :wait

          due ->
            local = LifecycleSweeper.owner_clock(build, Sandbox.Store.get_raw(build.id, "owner_tz", nil), now)
            late = NaiveDateTime.diff(local, due)

            cond do
              late < 0 -> :wait
              late > @stale_seconds -> {:drop, "missed"}
              true -> :send
            end
        end
    end
  end

  defp due_by_utc(%DateTime{} = at, now) do
    late = DateTime.diff(now, at)

    cond do
      late < 0 -> :wait
      late > @stale_seconds -> {:drop, "missed"}
      true -> :send
    end
  end

  defp due_by_utc(_, _), do: {:drop, "bad_time"}

  # IN THE CHAT: posted as the host who wrote it, through the chat's own door –
  # the live broadcast, the unread badge, the push and the batched email are
  # the ones a message typed at that moment gets. A writer who is no longer a
  # host of the event does not speak for it later.
  defp deliver(%{channel: "chat"} = row, build) do
    sender = row.sender_id || build.owner_id

    if AutogenesisWeb.BuildChannel.Writes.host?(sender, build) do
      # CLAIMED FIRST, like the Alerts send below. The hosts' chats drop it
      # from the scheduled list as the post itself arrives.
      if claim(row) == :ok do
        announce_chat(row)

        case AutogenesisWeb.BuildChannel.Inputs.post_chat(build.id, sender, row.message) do
          {:ok, _message} ->
            Autogenesis.Funnel.track("scheduled_message_sent", %{
              user_id: row.sender_id,
              build_id: build.id,
              props: %{"anchor" => row.anchor, "channel" => "chat"}
            })

          other ->
            Logger.warning("ScheduledMessages: chat post #{row.id} failed: #{inspect(other)}")
        end
      end
    else
      row |> change(%{cancelled_at: now(), cancelled_reason: "not_host"}) |> Repo.update() |> announced()
    end
  rescue
    e -> Logger.warning("ScheduledMessages: send #{row.id} failed: #{Exception.message(e)}")
  end

  # As if the host tapped Send now: the composer's own action through the
  # composer's own door.
  defp deliver(row, build) do
    # CLAIMED FIRST: a crash mid-send must not send it again next minute.
    if claim(row) == :ok, do: send_alerts(row, build)
  rescue
    e -> Logger.warning("ScheduledMessages: send #{row.id} failed: #{Exception.message(e)}")
  end

  # ONE SEND PER ROW, whoever gets there first. "Send now" (a host's tap) and
  # the minute sweep both read a row as not sent and then deliver it, so a tap
  # in the minute the row was due could send it twice. The claim is ONE
  # conditional write – only the caller that turns `sent_at` from nil to now
  # delivers; the other finds it taken and does nothing. A switched-off row
  # is never claimed.
  @doc false
  def claim(%__MODULE__{id: id}) do
    case from(m in __MODULE__, where: m.id == ^id and is_nil(m.sent_at) and is_nil(m.cancelled_at))
         |> Repo.update_all(set: [sent_at: now()]) do
      {1, _} -> :ok
      _ -> :taken
    end
  end

  defp send_alerts(row, build) do
    broadcast_id = Autogenesis.SentMessages.new_id()

    action = %{
      "type" => "notify_all",
      "broadcast_id" => broadcast_id,
      "message" => row.message,
      "audience" => row.audience,
      "subject" => row.subject,
      "exclude_caller" => true
    }

    AutogenesisWeb.BuildChannel.Writes.run_platform_notify(action, build, row.sender_id || build.owner_id, "internal")

    # The host's Sent list and the one log: the same entry a tapped Send makes.
    AutogenesisWeb.BuildChannel.Access.log_broadcast(build.id, row.sender_id || build.owner_id, row.message, row.audience, nil, nil,
      broadcast_id: broadcast_id
    )

    Autogenesis.Funnel.track("scheduled_message_sent", %{
      user_id: row.sender_id,
      build_id: build.id,
      props: %{"anchor" => row.anchor, "audience" => row.audience}
    })
  rescue
    e -> Logger.warning("ScheduledMessages: send #{row.id} failed: #{Exception.message(e)}")
  end

  @doc "A plain label for when it goes – the desk row's cadence."
  def when_label(%{anchor: "morning_of"}), do: "the morning of"
  def when_label(%{anchor: "hour_before"}), do: "an hour before it starts"
  def when_label(%{anchor: "day_after"}), do: "the day after"

  def when_label(%{anchor: "at", at: %DateTime{} = at}),
    do: Calendar.strftime(at, "%a %b %-d, %-I:%M %p UTC")

  def when_label(_), do: "later"

  defp today(build) do
    build
    |> LifecycleSweeper.owner_clock(Sandbox.Store.get_raw(Map.get(build, :id), "owner_tz", nil), DateTime.utc_now())
    |> NaiveDateTime.to_date()
  rescue
    _ -> Date.utc_today()
  end

  defp minute_time(m), do: Time.new!(div(m, 60), rem(m, 60), 0)

  defp start_minute(hhmm) when is_binary(hhmm) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})/, String.trim(hhmm)) do
      [_, h, m] -> String.to_integer(h) * 60 + String.to_integer(m)
      _ -> nil
    end
  end

  defp start_minute(_), do: nil

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
