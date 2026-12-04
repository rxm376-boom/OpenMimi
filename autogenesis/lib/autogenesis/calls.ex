defmodule Autogenesis.Calls do
  @moduledoc """
  CALLS-PLAN §3 — THE EVENT'S ZOOM MEETING, kept in step with the event.

  A host with Zoom connected can have Mimi create the event's meeting (Event
  details, Ask Mimi's card, the desk's row, or Mimi herself on the setup job).
  Mimi then owns THAT meeting and nothing else: a link the host pasted is
  never touched, and the moment the host replaces Mimi's link with their own,
  Mimi stops managing it (`managed?/1`).

  ## Which kind of meeting

    * A ONE-DAY DATED EVENT WITH A START TIME → a scheduled meeting (Zoom type
      2) at that time, on the event's clock, for its length (end time, else two
      hours). Moving the event moves the meeting.
    * EVERYTHING ELSE → a standing meeting (Zoom type 3, "recurring, no fixed
      time"): ONE link that works whenever it is started. That is the right
      shape for a club – a weekly book club keeps the same link for good, a
      floating "a round a week" series needs no per-round meeting, and a
      called-off round needs nothing done at Zoom at all. It is also what a
      several-day event and an event with no time yet want.

  ## What Zoom never does

  Email the guests. Registration's confirmation and reminder emails are
  switched OFF on every meeting Mimi creates (`registrants_email_notification`,
  `registrants_confirmation_email`), and deleting a meeting never sends Zoom's
  cancellation: guests only ever get words their host approved, and Mimi's own
  notices already say what changed.

  ## Registration: OFF (owner, Sep 26 2026)

  Zoom registration gives every guest their own Zoom link, so Zoom names them
  exactly – and it makes the meeting's plain link open Zoom's sign-up form
  first. Hosts drop that link in group chats all the time ("it's so common to
  just drop a link in a group chat, even a zoom link"), and a form in front of
  everybody on it is worse than a slightly less exact attendance list. So
  every meeting is created WITHOUT registration (`@registration false`).

  Kept plumbed, not deleted: with the switch on, a guest's first tap would
  register them (`target_for/2`) and send them to their own Zoom link, and the
  attendance reader already matches `registrant_id` first.

  ## Stored

  One Store row per event, `"call"`:

      %{"provider" => "zoom", "meeting_id" => "8391…", "host_user_id" => 7,
        "join_url" => "https://…", "kind" => "scheduled" | "standing",
        "registration" => true, "pushed" => %{…the last params sent…},
        "registrants" => %{member_key => %{"id" => …, "join_url" => …}},
        "deleted" => false, "sync_failed_at" => nil | iso}
  """

  import Ecto.Query, only: [from: 2]
  require Logger

  alias Autogenesis.{Channel, Occurrence, Repo, Sandbox}
  alias Autogenesis.Integrations.Zoom
  alias Autogenesis.Sandbox.Store

  @store "call"
  @default_minutes 120

  # See "Registration: OFF" above.
  @registration false

  # ══ reading ══════════════════════════════════════════════════════════════

  @doc "The event's call row, or nil."
  def get(build_id) when is_integer(build_id), do: Store.get_raw(build_id, @store, nil)
  def get(_), do: nil

  @doc """
  Does Mimi manage this event's link? Only while the link on the event is the
  one Mimi created – a host who pastes their own link takes it back.
  """
  def managed?(build) do
    case get(Map.get(build, :id)) do
      %{"join_url" => url, "deleted" => deleted} when is_binary(url) ->
        deleted == true or url == Channel.join_url(build)

      _ ->
        false
    end
  end

  @doc "The build whose Mimi-made meeting this is, or nil."
  def build_for_meeting(meeting_id) do
    mid = to_string(meeting_id)

    # Zoom's meeting ids are unique, but a row is never deleted when its
    # meeting is, so the newest row is the one that means it.
    from(s in Store,
      where: s.key == @store and fragment("?->>'meeting_id' = ?", s.value, ^mid),
      order_by: [desc: s.updated_at, desc: s.id],
      select: s.build_id,
      limit: 1
    )
    |> Repo.one()
    |> then(&(&1 && Sandbox.get_build(&1)))
  end

  @doc """
  What the host's Event details and desk offer: `"connect"` (no Zoom yet),
  `"create"`, `"created"` (Mimi's meeting is the link), or nil (not an online
  event, or the host has their own link).
  """
  def offer(build, user_id) do
    cond do
      not Channel.online?(build) -> nil
      managed?(build) -> "created"
      Channel.has_link?(build) -> nil
      Zoom.connected?(user_id) -> "create"
      true -> "connect"
    end
  end

  # ══ creating ═════════════════════════════════════════════════════════════

  @doc """
  Create the event's Zoom meeting on `user_id`'s account and put its link on
  the event through the one details write every door uses (so the change
  notice, the calendar SEQUENCE and the page all follow).

  `door`: settings | ask_mimi | desk | mimi. `{:ok, build}` or
  `{:error, words}` in product copy.
  """
  def create(build, user_id, door \\ "settings") do
    cond do
      not Channel.online?(build) ->
        {:error, "Make it an online event first – set where people join in Event details."}

      not Sandbox.host?(build, user_id) ->
        {:error, "Only a host can create the event's call."}

      managed?(build) ->
        {:error, "This event already has its Zoom meeting."}

      not Zoom.connected?(user_id) ->
        {:error, "Connect Zoom in Profile settings first."}

      true ->
        do_create(build, user_id, door)
    end
  end

  defp do_create(build, user_id, door) do
    params = meeting_params(build)

    result =
      case Zoom.create_meeting(user_id, with_registration(params, @registration)) do
        {:ok, %{"id" => _} = meeting} ->
          {:ok, meeting, @registration}

        # A free Zoom account cannot require registration. Ask again without.
        {:error, {:http, status, _}} when status in [400, 403] and @registration ->
          case Zoom.create_meeting(user_id, with_registration(params, false)) do
            {:ok, %{"id" => _} = meeting} -> {:ok, meeting, false}
            other -> other
          end

        other ->
          other
      end

    case result do
      {:ok, meeting, registration?} ->
        url = meeting["join_url"]

        Store.put_quiet(build.id, @store, %{
          "provider" => "zoom",
          "meeting_id" => to_string(meeting["id"]),
          "host_user_id" => user_id,
          "join_url" => url,
          "kind" => kind(build),
          "registration" => registration? and meeting_registration?(meeting),
          "pushed" => params,
          "registrants" => %{},
          "deleted" => false,
          "created_at" => DateTime.to_iso8601(DateTime.utc_now()),
          "sync_failed_at" => nil
        })

        {:ok, updated} = Sandbox.set_event_details(build.id, %{"join_url" => url})

        Autogenesis.Funnel.track("call_created", %{
          build_id: build.id,
          user_id: user_id,
          props: %{"provider" => "zoom", "door" => door, "kind" => kind(build), "registration" => registration?}
        })

        {:ok, updated}

      {:error, :not_connected} ->
        {:error, "Connect Zoom in Profile settings first."}

      {:error, :revoked} ->
        {:error, "Zoom disconnected Mimi. Connect Zoom again in Profile settings."}

      other ->
        Logger.warning("[calls] create failed for build #{build.id}: #{inspect(other)}")
        {:error, "Zoom didn't create the meeting. Try again in a minute."}
    end
  end

  # The meeting Zoom made asks for registration only when we asked AND Zoom
  # agreed (approval_type 0 or 1; 2 is "no registration").
  defp meeting_registration?(%{"settings" => %{"approval_type" => t}}) when t in [0, 1], do: true
  defp meeting_registration?(%{"registration_url" => u}) when is_binary(u) and u != "", do: true
  defp meeting_registration?(_), do: false

  @doc "scheduled | standing – see the moduledoc."
  def kind(build) do
    one_day? = Map.get(build, :lifecycle) == "dated" and (Occurrence.span_length(build) || 1) == 1
    timed? = is_binary(Map.get(build, :start_time)) and Map.get(build, :start_time) != ""
    if one_day? and timed? and Occurrence.next(build) != nil, do: "scheduled", else: "standing"
  end

  @doc """
  Zoom's meeting body for this event, WITHOUT the registration settings
  (`with_registration/2` adds them). The comparison `sync/1` makes is over
  exactly this map.
  """
  def meeting_params(build) do
    topic = build |> Map.get(:title) |> to_string() |> String.slice(0, 200)
    topic = if topic == "", do: "Event", else: topic

    base = %{
      "topic" => topic,
      "settings" => %{
        "join_before_host" => true,
        "waiting_room" => false,
        # Guests hear from their host, never from Zoom.
        "registrants_email_notification" => false,
        "registrants_confirmation_email" => false
      }
    }

    case kind(build) do
      "scheduled" ->
        date = Occurrence.next(build)
        start = Map.get(build, :start_time)

        base
        |> Map.put("type", 2)
        |> Map.put("start_time", "#{Date.to_iso8601(date)}T#{String.slice(start, 0, 5)}:00")
        |> Map.put("duration", minutes(start, Map.get(build, :end_time)))
        |> then(fn p ->
          # The event's own clock when it has one; without, Zoom reads the
          # time on the host's Zoom account clock, which is the host's.
          case Map.get(build, :time_zone) do
            tz when is_binary(tz) and tz != "" -> Map.put(p, "timezone", tz)
            _ -> p
          end
        end)

      _ ->
        Map.put(base, "type", 3)
    end
  end

  @doc false
  def with_registration(params, true),
    do: update_in(params, ["settings"], &Map.merge(&1, %{"approval_type" => 0, "registration_type" => 1}))

  def with_registration(params, false),
    do: update_in(params, ["settings"], &Map.put(&1, "approval_type", 2))

  defp minutes(start, finish) do
    with {:ok, s} <- clock(start), {:ok, f} <- clock(finish) do
      diff = f - s
      diff = if diff <= 0, do: diff + 24 * 60, else: diff
      min(diff, 24 * 60)
    else
      _ -> @default_minutes
    end
  end

  defp clock(t) when is_binary(t) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})/, t) do
      [_, h, m] -> {:ok, String.to_integer(h) * 60 + String.to_integer(m)}
      _ -> :error
    end
  end

  defp clock(_), do: :error

  # ══ keeping it in step ═══════════════════════════════════════════════════

  @doc """
  Something about the event changed (its time, its date, called off or put
  back on). Queue a sync when Mimi made its meeting; do nothing otherwise –
  one Store read on every details write, and no job for the events (nearly
  all of them) that have no Mimi-made call.
  """
  def changed(build_id) when is_integer(build_id) do
    if get(build_id) do
      %{"build_id" => build_id}
      |> Autogenesis.Workers.CallSync.new()
      |> Oban.insert()
    end

    :ok
  rescue
    _ -> :ok
  end

  def changed(_), do: :ok

  @doc """
  Bring the meeting in line with the event. `:ok`, or `{:error, reason}` for
  the job to retry. Called off → deleted at Zoom (kept here as `deleted`, so
  putting the event back on makes a new one); anything else → patched when
  what Zoom holds differs from what the event now says.
  """
  def sync(%{} = build) do
    row = get(build.id)

    cond do
      is_nil(row) or not managed?(build) ->
        :ok

      Map.get(build, :cancelled_at) != nil ->
        if row["deleted"], do: :ok, else: delete_meeting(build, row)

      row["deleted"] == true ->
        recreate(build, row)

      true ->
        desired = meeting_params(build)

        if desired == row["pushed"] do
          :ok
        else
          # A kind change (a dated evening became a series) is a type change,
          # which PATCH accepts; registration settings are left as they were.
          case Zoom.update_meeting(row["host_user_id"], row["meeting_id"], desired) do
            :ok ->
              put(build.id, %{row | "pushed" => desired, "kind" => kind(build), "sync_failed_at" => nil})
              :ok

            {:error, {:http, 404, _}} ->
              # Deleted at Zoom by hand: make it again rather than keep a dead link.
              recreate(build, row)

            {:error, reason} ->
              failed(build, row, "update", reason)
          end
        end
    end
  end

  def sync(_), do: :ok

  defp delete_meeting(build, row) do
    case Zoom.delete_meeting(row["host_user_id"], row["meeting_id"]) do
      :ok ->
        put(build.id, Map.merge(row, %{"deleted" => true, "sync_failed_at" => nil, "registrants" => %{}}))
        :ok

      {:error, reason} ->
        failed(build, row, "delete", reason)
    end
  end

  # Put back on after being called off (or deleted at Zoom by hand): a NEW
  # meeting with a new link, on the account that made the first one.
  defp recreate(build, row) do
    Store.delete(build.id, @store)

    case do_create(Map.put(build, :join_url, nil), row["host_user_id"], "restore") do
      {:ok, _} ->
        :ok

      {:error, words} ->
        Store.put_quiet(build.id, @store, Map.put(row, "sync_failed_at", now()))
        failed(build, row, "recreate", words)
    end
  end

  defp failed(build, row, op, reason) do
    Logger.warning("[calls] #{op} failed for build #{build.id}: #{inspect(reason)}")
    put(build.id, Map.put(row, "sync_failed_at", now()))
    Autogenesis.Funnel.track("call_sync_failed", %{build_id: build.id, props: %{"provider" => "zoom", "op" => op}})
    {:error, reason}
  end

  @doc "The event is being deleted: its meeting goes with it (best effort)."
  def forget(%{id: id} = _build) when is_integer(id) do
    case get(id) do
      %{"deleted" => false, "host_user_id" => uid, "meeting_id" => mid} ->
        Task.start(fn -> Zoom.delete_meeting(uid, mid) end)
        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def forget(_), do: :ok

  # ══ a guest's own Zoom link ══════════════════════════════════════════════

  @doc """
  Where this guest's tap goes: their own registered Zoom link when the meeting
  takes registration (registering them on their first tap), else nil – and the
  caller falls back to the event's link.
  """
  def target_for(build, member_key) do
    key = to_string(member_key)

    with %{"registration" => true, "deleted" => false} = row <- get(build.id),
         true <- managed?(build) do
      case get_in(row, ["registrants", key, "join_url"]) do
        url when is_binary(url) -> url
        _ -> register(build, row, key)
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp register(build, row, key) do
    with %{email: email, name: name} when is_binary(email) and email != "" <- contact(build, key),
         {:ok, %{"join_url" => url} = reg} <-
           Zoom.add_registrant(row["host_user_id"], row["meeting_id"], registrant_body(email, name)) do
      entry = %{"id" => to_string(reg["registrant_id"] || reg["id"] || ""), "join_url" => url}
      fresh = get(build.id) || row
      put(build.id, put_in(fresh, [Access.key("registrants", %{}), key], entry))
      url
    else
      other ->
        Logger.info("[calls] no registrant for #{key} on build #{build.id}: #{inspect(other)}")
        nil
    end
  end

  defp registrant_body(email, name) do
    {first, last} =
      case String.split(String.trim(name || ""), " ", parts: 2) do
        [f, l] -> {f, l}
        [f] when f != "" -> {f, ""}
        _ -> {"Guest", ""}
      end

    %{"email" => email, "first_name" => String.slice(first, 0, 64), "last_name" => String.slice(last, 0, 64)}
  end

  @doc false
  def contact(build, key) do
    name = Map.get(Autogenesis.Rsvps.member_names(build.id, [key]), key) || "Guest"

    email =
      case Integer.parse(key) do
        {id, ""} ->
          case Repo.get(Autogenesis.Accounts.User, id) do
            %{email: e} -> e
            _ -> nil
          end

        _ ->
          case Autogenesis.Participants.get(build.id, key) do
            %{email: e} -> e
            _ -> nil
          end
      end

    %{email: email, name: name}
  end

  @doc "The member key a Zoom registrant id belongs to on this event, or nil."
  def member_for_registrant(build_id, registrant_id) when is_binary(registrant_id) and registrant_id != "" do
    case get(build_id) do
      %{"registrants" => %{} = regs} ->
        Enum.find_value(regs, fn {key, r} -> if r["id"] == registrant_id, do: key end)

      _ ->
        nil
    end
  end

  def member_for_registrant(_, _), do: nil

  defp put(build_id, row), do: Store.put_quiet(build_id, @store, row)
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
