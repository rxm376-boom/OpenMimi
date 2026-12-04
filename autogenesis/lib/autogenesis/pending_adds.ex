defmodule Autogenesis.PendingAdds do
  @moduledoc """
  ONE-PASS N3 — the additions that are being built RIGHT NOW, per event.

  One row, two jobs:

    * **The host can see what is happening.** A suggestion the host accepted
      shows as a pending block until it lands. It has to survive a backgrounded
      app and a refresh, which is the whole reason this is a Store row and not
      socket state: on a device the app is backgrounded constantly, and a badge
      that vanishes when you switch away to check the group chat is worse than
      no badge at all. It is also why a FAILURE is kept rather than cleared —
      "that didn't work, try again" is a thing the host must be able to act on
      after coming back, not a toast they were not looking at.
    * **A planner can see what a sibling already claimed.** The names an
      in-flight addition chose are fed to the next one's
      `ScopedEdit.contract_summary/2` as reserved, so two additions do not pick
      the same state key and the loser does not escalate. See `taken/2`.

  ## Why the writes are locked

  This row is a read-modify-write list, which is the exact bug ONE-PASS exists
  to prevent one layer up: two accepts landing together both read the list,
  both append, and one addition is silently forgotten. `Store.put_quiet/3` is a
  single-statement upsert with no compare-and-swap, so every mutation here runs
  inside a transaction that first takes `FOR UPDATE` on the BUILD row.

  The build row rather than the store row, deliberately: a store row may not
  exist yet, and `FOR UPDATE` on nothing locks nothing — two first-ever claims
  would both insert and the upsert's conflict target would resolve to one
  winner. The build always exists.

  ## The record

      %{
        "id"     => "pa_<8 hex>",     # the handle the client and the worker share
        "label"  => "A bring list…",  # host-facing, already approved words
        "card"   => "bring_list",     # so a retry can re-accept the same thing
        "status" => "planning" | "applying" | "failed",
        "names"  => %{"state" => [..], "actions" => [..], "derived" => [..]},
        "reason" => "…",              # failures only
        "at"     => ISO8601
      }

  A landed addition is REMOVED: once the block is on the page, the page is the
  record. Only the unfinished and the failed live here.
  """

  # only: from/2 — a bare `import Ecto.Query` brings in its own update/2 and
  # shadows any private helper of that name, which is a compile error inside
  # the macro rather than anywhere near the call.
  import Ecto.Query, only: [from: 2]

  require Logger

  alias Autogenesis.{Repo, Sandbox.Build, Sandbox.Store}

  @store_key "pending_adds"

  # The Store column is Ecto `:map`, so a bare top-level list does not cast.
  # Wrapped under one key, which is the convention every other list-shaped
  # Store row already uses ("deferred", the automations rows).
  @records "records"

  # More than this many unfinished additions on one event is not a use case, it
  # is a runaway. Oldest are dropped rather than refused so a wedged record can
  # never permanently block the host from accepting anything else.
  @max_records 12

  @statuses ~w(planning applying failed)

  # ====================================================================
  # READS
  # ====================================================================

  @doc "Every unfinished or failed addition on this event, oldest first."
  def list(build_id) when is_integer(build_id) do
    case Store.get_raw(build_id, @store_key) do
      %{@records => rows} when is_list(rows) -> Enum.filter(rows, &valid_record?/1)
      _ -> []
    end
  end

  def list(_), do: []

  # How many additions may be planning or applying on one event at once.
  @max_in_flight 4

  @doc "How many additions may build on one event at once."
  def max_in_flight, do: @max_in_flight

  @doc "How many additions are planning or applying on this event right now."
  def in_flight(build_id), do: build_id |> list() |> Enum.count(&(&1["status"] in ["planning", "applying"]))

  @doc "The one record, or nil."
  def get(build_id, id) when is_binary(id) do
    Enum.find(list(build_id), &(&1["id"] == id))
  end

  def get(_, _), do: nil

  @doc """
  The names already claimed on this event, shaped for
  `ScopedEdit.attempt_fragment/3`'s `:taken`.

  `except_id` leaves one record out, which is what a RE-PLAN of that record
  needs: its own names are not a collision with itself, and passing them would
  make the model rename a key for no reason.

  Only records that have got as far as naming things contribute — a record
  still in "planning" has no names yet, and a "failed" one never landed, so
  neither reserves anything.
  """
  def taken(build_id, except_id \\ nil) do
    list(build_id)
    |> Enum.reject(&(&1["id"] == except_id or &1["status"] == "failed"))
    |> Enum.reduce(%{state: [], actions: [], derived: []}, fn rec, acc ->
      names = rec["names"] || %{}

      %{
        state: acc.state ++ names_at(names, "state"),
        actions: acc.actions ++ names_at(names, "actions"),
        derived: acc.derived ++ names_at(names, "derived")
      }
    end)
    |> Map.new(fn {k, v} -> {k, Enum.uniq(v)} end)
  end

  # ====================================================================
  # WRITES — every one of them under the build lock
  # ====================================================================

  @doc """
  Record that the host accepted something and the work has started. Returns
  `{:ok, record}`; the `id` is what every later call uses.

  The label is HOST-FACING and is stored verbatim: it is the words the host
  already saw on the chip they tapped, so the pending block cannot describe
  itself differently from the thing they agreed to.
  """
  #
  # `auto: true` marks an add MIMI started (the "let Mimi shape the page"
  # switch), not the host: its landing is logged in "What Mimi did" and the
  # hosts are told, the way a tapped add is not.
  def claim(build_id, label, card_id \\ nil, opts \\ [])

  def claim(build_id, label, card_id, opts) when is_integer(build_id) and is_binary(label) do
    record = %{
      "auto" => Keyword.get(opts, :auto, false) == true,
      "id" => "pa_" <> (:crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)),
      "label" => String.slice(label, 0, 120),
      # The card this came from, so a RETRY can re-accept the same thing. The
      # label alone cannot do it: the planner is given the card's own working
      # prompt, never the words on the chip.
      "card" => if(is_binary(card_id), do: String.slice(card_id, 0, 40)),
      "status" => "planning",
      "names" => %{"state" => [], "actions" => [], "derived" => []},
      "at" => DateTime.utc_now() |> DateTime.to_iso8601()
    }

    case mutate(build_id, fn rows -> trim(rows ++ [record]) end) do
      {:ok, _rows} -> {:ok, record}
      other -> other
    end
  end

  def claim(_, _, _, _), do: {:error, :bad_args}

  @doc """
  The planner came back: these are the names this addition is going to add.
  Recorded BEFORE the splice, so a sibling planning at the same moment sees
  them even if this one's write has not happened yet.
  """
  def record_names(build_id, id, %{} = names) do
    mutate(build_id, fn rows ->
      patch(rows, id, fn rec ->
        rec
        |> Map.put("status", "applying")
        # Callers come from both sides of the JSON boundary, so accept atom and
        # string keys alike; uniq because accepting both can see one name twice.
        |> Map.put("names", %{
          "state" => Enum.uniq(names_at(names, "state") ++ names_at(names, :state)),
          "actions" => Enum.uniq(names_at(names, "actions") ++ names_at(names, :actions)),
          "derived" => Enum.uniq(names_at(names, "derived") ++ names_at(names, :derived))
        })
      end)
    end)
  end

  def record_names(_, _, _), do: {:error, :bad_args}

  @doc """
  The block is on the page. The record goes away — the page is the record now.
  """
  def landed(build_id, id) when is_binary(id) do
    mutate(build_id, fn rows -> Enum.reject(rows, &(&1["id"] == id)) end)
  end

  def landed(_, _), do: {:error, :bad_args}

  @doc """
  It did not work. KEPT, not removed, because the host accepted something and
  is owed an answer about it — the client renders this as the retry.

  `reason` is for us, not for the host: the client shows the label and a retry,
  never a validator string.
  """
  def failed(build_id, id, reason) when is_binary(id) do
    mutate(build_id, fn rows ->
      patch(rows, id, fn rec ->
        rec
        |> Map.put("status", "failed")
        |> Map.put("reason", reason |> to_string() |> String.slice(0, 200))
        # A failed addition reserves nothing: it never landed, so its names are
        # free again and the next planner should be allowed to pick them.
        |> Map.put("names", %{"state" => [], "actions" => [], "derived" => []})
      end)
    end)
  end

  def failed(_, _, _), do: {:error, :bad_args}
  @doc "The host dismissed a failed addition, or a retry superseded it."
  def dismiss(build_id, id) when is_binary(id), do: landed(build_id, id)
  def dismiss(_, _), do: {:error, :bad_args}

  @doc """
  AI-DOOR-PLAN: the host left edit mode with these still building and chose
  "Save now – add the rest when ready". They land LIVE when they finish, on
  that explicit say-so, rather than in a draft the host just closed.
  """
  def allow_live(build_id, ids) when is_integer(build_id) and is_list(ids) do
    mutate(build_id, fn rows ->
      Enum.map(rows, fn r -> if r["id"] in ids, do: Map.put(r, "live_ok", true), else: r end)
    end)
  end

  def allow_live(_, _), do: {:error, :bad_args}

  # ====================================================================
  # JUST LANDED — what Undo needs (Sep 17 2026)
  # ====================================================================
  #
  # A landed addition leaves the list above, because the page is the record.
  # But the host gets an Undo when it lands, and Undo has to know WHICH block
  # and WHICH names were this addition's — the page alone cannot say. So a
  # landing is remembered here, briefly, in its own row:
  #
  #     %{"id", "label", "card", "at",
  #       "nid"   => root nid of the block (quick lane) | nil,
  #       "names" => %{"state", "actions", "derived"} (quick lane),
  #       "versions" => version count right after it landed (full lane),
  #       "auto"  => true when Mimi added it by herself}
  #
  # Kept a short while and a few deep: Undo is an "oops" on a toast that fades,
  # not a history. The version history is the history. (Mimi's own adds keep a
  # week — see @landed_ttl_auto_s.)

  @landed_key "pending_adds_landed"
  @landed_keep 8
  @landed_ttl_s 30 * 60

  @doc "Remember a landing so its Undo can find it."
  def remember_landed(build_id, %{"id" => id} = rec) when is_integer(build_id) and is_binary(id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    rec = Map.put(rec, "at", DateTime.to_iso8601(now))
    rows = [rec | Enum.reject(recent_landed(build_id), &(&1["id"] == id))] |> Enum.take(@landed_keep)
    Store.put_quiet(build_id, @landed_key, %{@records => rows})
    :ok
  rescue
    e ->
      Logger.warning("PendingAdds.remember_landed failed: #{Exception.message(e)}")
      :ok
  end

  def remember_landed(_, _), do: :ok

  @doc "The landing Undo is for, or nil once it has aged out or been undone."
  def get_landed(build_id, id) when is_integer(build_id) and is_binary(id),
    do: Enum.find(recent_landed(build_id), &(&1["id"] == id))

  def get_landed(_, _), do: nil

  @doc "Undone (or no longer undoable): forget it."
  def forget_landed(build_id, id) when is_integer(build_id) and is_binary(id) do
    Store.put_quiet(build_id, @landed_key, %{@records => Enum.reject(recent_landed(build_id), &(&1["id"] == id))})
    :ok
  rescue
    _ -> :ok
  end

  def forget_landed(_, _), do: :ok

  # An add MIMI made by herself is undone from "What Mimi did", which a host
  # reads days later — so it stays undoable for a week, not half an hour.
  @landed_ttl_auto_s 7 * 24 * 3600

  defp recent_landed(build_id) do
    now = DateTime.utc_now()

    case Store.get_raw(build_id, @landed_key) do
      %{@records => rows} when is_list(rows) ->
        Enum.filter(rows, fn
          %{"id" => id, "at" => at} = r when is_binary(id) and is_binary(at) ->
            ttl = if r["auto"] == true, do: @landed_ttl_auto_s, else: @landed_ttl_s

            case DateTime.from_iso8601(at) do
              {:ok, t, _} -> DateTime.diff(now, t) < ttl
              _ -> false
            end

          _ ->
            false
        end)

      _ ->
        []
    end
  end

  # ====================================================================
  # IDEAS THE HOST SAID NO TO (Sep 17 2026)
  # ====================================================================
  #
  # The desk's Ideas are offers, and an offer with no "no thanks" is the same
  # six things on every visit. A declined card is not offered again on this
  # event. Kept by card id, capped, and never shown anywhere — it only
  # subtracts. A GAP row keeps its own "Not a problem" (the desk's dismiss),
  # which is a different answer: that one is about evidence, this one taste.

  @declined_key "ideas_declined"
  @declined_keep 60

  @doc "The card ids the host turned down on this event."
  def declined(build_id) when is_integer(build_id) do
    case Store.get_raw(build_id, @declined_key) do
      %{"cards" => cards} when is_list(cards) -> Enum.filter(cards, &is_binary/1)
      _ -> []
    end
  end

  def declined(_), do: []

  @doc "Turn one idea down for good on this event."
  def decline(build_id, card) when is_integer(build_id) and is_binary(card) do
    cards = [String.slice(card, 0, 40) | declined(build_id)] |> Enum.uniq() |> Enum.take(@declined_keep)
    Store.put_quiet(build_id, @declined_key, %{"cards" => cards})
    :ok
  rescue
    e ->
      Logger.warning("PendingAdds.decline failed: #{Exception.message(e)}")
      {:error, :store_failed}
  end

  def decline(_, _), do: {:error, :bad_args}

  # ====================================================================
  # INTERNALS
  # ====================================================================

  # Read-modify-write under FOR UPDATE on the build. `fun` gets the current
  # list and returns the new one. NOT called `update` — see the import above.
  defp mutate(build_id, fun) when is_integer(build_id) do
    Repo.transaction(fn ->
      # The lock. Its VALUE is unused on purpose — what matters is that every
      # other writer for this build waits here.
      from(b in Build, where: b.id == ^build_id, select: b.id, lock: "FOR UPDATE")
      |> Repo.one()

      current =
        case Repo.get_by(Store, build_id: build_id, key: @store_key) do
          %Store{value: %{@records => rows}} when is_list(rows) ->
            Enum.filter(rows, &valid_record?/1)

          _ ->
            []
        end

      rows = current |> fun.() |> Enum.filter(&valid_record?/1)
      Store.put_quiet(build_id, @store_key, %{@records => rows})
      rows
    end)
  rescue
    e ->
      # A pending-add row is bookkeeping for a badge. Losing the write must
      # never take down the addition it is describing.
      Logger.warning("PendingAdds.mutate failed for build #{build_id}: #{Exception.message(e)}")
      {:error, :store_failed}
  end

  defp mutate(_, _), do: {:error, :bad_args}

  defp patch(rows, id, fun) do
    Enum.map(rows, fn
      %{"id" => ^id} = rec -> fun.(rec)
      rec -> rec
    end)
  end

  # FAILED RECORDS GO FIRST, oldest first. Dropping the head used to drop the
  # stalest record whatever it was – including one still planning, whose job
  # ran on and billed with nothing left to show for it. With the in-flight cap
  # at the door (`max_in_flight/0`) the unfinished never outnumber the room.
  defp trim(rows) when length(rows) > @max_records do
    excess = length(rows) - @max_records
    failed_ids = rows |> Enum.filter(&(&1["status"] == "failed")) |> Enum.take(excess) |> MapSet.new(& &1["id"])
    rows = Enum.reject(rows, &MapSet.member?(failed_ids, &1["id"]))
    Enum.take(rows, -@max_records)
  end

  defp trim(rows), do: rows

  defp valid_record?(%{"id" => id, "status" => s}) when is_binary(id), do: s in @statuses
  defp valid_record?(_), do: false

  defp names_at(names, key) when is_map(names) do
    names
    |> Map.get(key, [])
    |> List.wrap()
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
  end

  defp names_at(_, _), do: []
end
