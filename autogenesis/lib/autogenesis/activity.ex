defmodule Autogenesis.Activity do
  @moduledoc """
  ONE HISTORY FOR A HOST (RUN-IT-PLAN part 2, §B).

  A host's event said the same thing in up to four places. The desk's log
  (`Running.log/2`, every AutomationLog kind), the host's "Just you" (their
  notification deliveries for the event), "Sent", and the home bell. Almost
  every push a host gets about their own event is the PAIR of a log row —
  Mimi's act and its "Mimi sent…" push, a guest's answer and its HostNews
  push, an alert firing and its delivery — so reading both lists meant
  reading most things twice.

  This is the merge, and it is deliberately a READ over the two sources that
  already exist: the log is the record of what happened, and a delivery is
  kept only when nothing in the log says the same thing. No new table, no
  new writer, and the engines are untouched (RUNNING-PLAN's rule).

  ## The table

  `@logged` names the delivery kinds whose event the log already carries, and
  those are dropped. Two more are dropped by shape rather than by kind:

    * a delivery with a `rule_id` — the host's own alert firing, which the log
      records as `rule_fire` under that alert's row;
    * a delivery on topic `"automation"` — `Notifications.log_automation/3`'s
      pre-read "⚡" mirror of a scheduled run.

  Everything else is kept, INCLUDING a kind this table has never heard of.
  That is the failure direction chosen on purpose: a new push showing next to
  its log row is a duplicate a host can read past, while a new push silently
  filtered out is a thing that reached them and then vanished from the one
  list that claims to be complete. `@own` is the known complement, so the
  test can hold every kind the platform sends to exactly one side.
  """

  import Ecto.Query

  alias Autogenesis.{Repo, Running}
  alias Autogenesis.Notifications.Delivery

  @logged ~w(care_sent manager_acted manager_shaped invite_accepted member_joined guestbook rsvps stickers auto_chase_sent)
  @own ~w(concerns manager_brief blast_suggested rsvp_request spot_opened rsvp_closed words_test
          archive_activity archive_nudge nudge waitlist_let_in rsvp_approved host_acted)

  @doc false
  def delivery_kinds, do: %{logged: @logged, own: @own}

  @doc """
  The host's history of one event, newest first: the log, plus the
  deliveries nothing in the log already says. Each entry is
  `%{"at", "who", "text", "row", "ok", "undo", "unread", "source"}`.
  """
  def for_host(build, user_id, opts \\ [])

  def for_host(%{id: build_id}, user_id, opts) when is_integer(build_id) and is_integer(user_id) do
    limit = Keyword.get(opts, :limit, 40)

    logged = build_id |> Running.log(limit) |> Enum.map(&from_log/1)
    delivered = build_id |> deliveries(user_id, limit) |> keep() |> Enum.map(&from_delivery/1)

    merge(logged, delivered, limit)
  rescue
    _ -> []
  end

  def for_host(_, _, _), do: []

  @doc "Pure: which deliveries survive the merge. Public for the test."
  def keep(deliveries) do
    Enum.reject(deliveries, fn d ->
      kind = get_in(d.data || %{}, ["kind"])
      not is_nil(d.rule_id) or d.topic == "automation" or kind in @logged
    end)
  end

  @doc "Pure: newest first, capped."
  def merge(a, b, limit) do
    (a ++ b)
    |> Enum.sort_by(&sort_key/1, :desc)
    |> Enum.take(limit)
  end

  defp sort_key(%{"at" => at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> DateTime.to_unix(dt, :microsecond)
      _ -> 0
    end
  end

  defp sort_key(_), do: 0

  defp deliveries(build_id, user_id, limit) do
    from(d in Delivery,
      where: d.user_id == ^user_id and d.build_id == ^build_id,
      order_by: [desc: d.inserted_at, desc: d.id],
      limit: ^limit
    )
    |> Repo.all()
  end

  @doc false
  def from_log(e) do
    %{
      "at" => iso(e["at"]),
      "who" => who(e["kind"], e["auto"]),
      "text" => e["summary"],
      "row" => e["row"],
      "ok" => e["ok"] != false,
      "undo" => e["undo"],
      "unread" => false,
      "source" => "log"
    }
  end

  @doc false
  def from_delivery(d) do
    %{
      "at" => iso(d.inserted_at),
      "who" => "mimi",
      "text" => d.message,
      "row" => nil,
      "ok" => true,
      "undo" => nil,
      "unread" => is_nil(d.read_at),
      "source" => "delivery",
      "kind" => get_in(d.data || %{}, ["kind"]),
      "open" => get_in(d.data || %{}, ["open"])
    }
  end

  # Who did it, as a host reads it. A guest's answer is the guests', an alert
  # firing is the host's own alert, a message the host sent is theirs, and
  # anything the platform or the manager did by itself is Mimi's.
  defp who("host_news", _), do: "guests"
  defp who(kind, _) when kind in ["rule_fire", "rule_effect", "rule_paused", "rule_repaired", "rebaseline"], do: "alert"
  defp who("broadcast", _), do: "you"
  # A Test is the host's own tap, not something Mimi did by herself.
  defp who("run_now", _), do: "you"
  defp who(_, false), do: "you"
  defp who(_, _), do: "mimi"

  # Both sources, one format: ISO 8601 with an offset.
  defp iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp iso(%NaiveDateTime{} = n), do: n |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()

  defp iso(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _} ->
        DateTime.to_iso8601(dt)

      _ ->
        case NaiveDateTime.from_iso8601(s) do
          {:ok, n} -> iso(n)
          _ -> s
        end
    end
  end

  defp iso(_), do: nil

  @doc """
  Mark every delivery about one event read, for one person, ON THE SERVER.
  The client's `markBuildRead` only cleared its own counters, so the rows
  stayed unread and the badge came back on the next refresh.
  """
  def mark_build_read(user_id, build_id) when is_integer(user_id) and is_integer(build_id) do
    {n, _} =
      from(d in Delivery, where: d.user_id == ^user_id and d.build_id == ^build_id and is_nil(d.read_at))
      |> Repo.update_all(set: [read_at: DateTime.utc_now()])

    {:ok, n}
  end

  def mark_build_read(_, _), do: {:ok, 0}
end
