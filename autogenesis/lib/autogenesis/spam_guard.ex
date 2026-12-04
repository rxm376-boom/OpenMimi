defmodule Autogenesis.SpamGuard do
  @moduledoc """
  Per-user, per-build rate limiting for user-generated writes on PUBLIC
  builds — the abuse gate for surfaces strangers can reach (guestbook signs,
  dispatched actions, chat messages, open input writes, reports, assistant
  questions).

  Scope policy lives in the channels (BuildChannel.spam_guard/3): only
  link/public builds are limited — and private allowlist circles too
  builds are trusted circles — and the owner is always exempt.

  Mechanics: fixed-window counters in a public ETS table, one bucket per
  {key, window, window_index}. `allow?/2` takes a LIST of {limit,
  window_seconds} pairs so a surface can carry both a burst cap and a daily
  cap; a hit must fit within every pair. Counting is a single
  `update_counter` — no GenServer round-trip on the hot path; the GenServer
  only owns the table and sweeps stale buckets. FAIL OPEN: if the table
  isn't up (boot race), traffic passes — spam control must never take down
  legitimate use.
  """

  use GenServer
  require Logger

  @table :autogenesis_spam_guard
  @sweep_every :timer.minutes(10)

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  end

  @doc """
  Count a hit against `key` and return whether it fits within EVERY
  {limit, window_seconds} pair.

      SpamGuard.allow?({:guestbook, build_id, member_id}, [{3, 60}, {20, 86_400}])
  """
  def allow?(key, limits) when is_list(limits) do
    now = System.system_time(:second)

    Enum.all?(limits, fn {limit, window} ->
      bucket = {key, window, div(now, window)}
      count = :ets.update_counter(@table, bucket, {2, 1}, {bucket, 0})
      count <= limit
    end)
  rescue
    # Table not up yet (boot race) — fail open.
    ArgumentError -> true
  end

  @doc """
  `allow?/2` for a QUANTITY rather than a hit: add `amount` to each window's
  counter and answer whether every total is still within its limit. Uploads
  count bytes against a daily allowance this way. Same buckets, same sweep,
  same fail-open.

      SpamGuard.allow_amount?({:upload_bytes_day, user_id}, 4_000_000, [{3_000_000_000, 86_400}])
  """
  def allow_amount?(key, amount, limits) when is_integer(amount) and amount >= 0 and is_list(limits) do
    now = System.system_time(:second)

    Enum.all?(limits, fn {limit, window} ->
      bucket = {key, window, div(now, window)}
      :ets.update_counter(@table, bucket, {2, amount}, {bucket, 0}) <= limit
    end)
  rescue
    ArgumentError -> true
  end

  @doc """
  HOW MUCH OF A WINDOW IS LEFT, WITHOUT SPENDING ANY OF IT (SEND-PLAN §7).

  `allow?/2` and `allow_amount?/3` both COUNT the call, which is right for a
  gate and useless for a display: a host who opens the invite sheet twice
  would have spent two invitations looking at the number. This reads the same
  bucket and adds nothing.

  `nil` when the counter is not up yet, which the caller shows as no number
  rather than as zero left – fail-open, like everything else here.

      SpamGuard.left({:invite_daily, user_id}, 2_000, 86_400)
  """
  def left(key, limit, window) when is_integer(limit) and is_integer(window) and window > 0 do
    bucket = {key, window, div(System.system_time(:second), window)}

    used =
      case :ets.lookup(@table, bucket) do
        [{^bucket, n}] -> n
        _ -> 0
      end

    max(limit - used, 0)
  rescue
    ArgumentError -> nil
  end

  def left(_, _, _), do: nil

  # ====================================================================
  # GENERATION QUOTAS — the wallet-side twin of the public-build limits.
  # ====================================================================
  # Every build/evolve/automation request is an LLM call the platform pays
  # for, and none of them had a per-user ceiling. These are DAILY caps per
  # USER across all their builds — generous enough that no real person hits
  # them, tight enough that a scripted client (or a stuck retry loop) is
  # bounded. Owner-exemption deliberately does NOT apply: the owner is
  # exactly who generates. Tune per-environment:
  #
  #     config :autogenesis, :generation_quotas, builds: {100, 86_400}
  #
  # PRODUCT-FLOW "Paid model calls with no ceiling" (Sep 16 2026) added the
  # three that had none: new artwork, the host's ask box, and the AI a PAGE
  # runs when its buttons are pressed – that one per EVENT, charged whoever
  # presses, because guests pressing them is the product and the host is who
  # the event belongs to. Accepting a suggestion counts as an AI edit.
  @generation_quotas %{
    builds: {30, 86_400},
    evolves: {150, 86_400},
    automations: {100, 86_400},
    motifs: {20, 86_400},
    assistant: {200, 86_400},
    page_ai: {1_000, 86_400}
  }

  @doc """
  Count a generation request against the user's daily quota.
  Returns :ok or {:error, friendly_message}. Guests pass through — they
  can't reach generation endpoints anyway.
  """
  def check_generation_quota(kind, user_id) when is_integer(user_id) do
    {limit, window} = quota_for(kind)

    if allow?({:gen_quota, kind, user_id}, [{limit, window}]) do
      :ok
    else
      {:error, quota_words(kind)}
    end
  end

  def check_generation_quota(_kind, _user_id), do: :ok

  # What a person reads at the ceiling, in the product's words and house style.
  # The client shows it as it is (code "rate_limited").
  defp quota_words(:builds), do: "You've made a lot of events today – you can make more tomorrow."
  defp quota_words(:evolves), do: "You've made a lot of changes with Mimi today – you can make more tomorrow."
  defp quota_words(:automations), do: "You've set up a lot today – you can add more tomorrow."
  defp quota_words(:motifs), do: "You've made a lot of new artwork today – you can make more tomorrow."
  defp quota_words(:assistant), do: "You've asked Mimi a lot today – you can ask more tomorrow."
  # No "AI" in anything a person reads (owner, Sep 29 2026) – a guest meets
  # this one.
  defp quota_words(:page_ai), do: "This event has done a lot today – try again tomorrow."
  defp quota_words(_), do: "You've done a lot of this today – you can do more tomorrow."

  @doc """
  GIVE A SLOT BACK when the request it paid for came to nothing – a build that
  crashed or never became a page (PRODUCT-FLOW "A failed build is a dead end").
  A host whose event failed should not also lose a turn for it.

  Bounded: at most #{5} refunds a day per person and kind, so a sentence that
  fails every time cannot turn the ceiling into no ceiling. Never below zero.
  """
  def refund_generation_quota(kind, user_id) when is_integer(user_id) do
    {_limit, window} = quota_for(kind)

    if allow?({:gen_refund, kind, user_id}, [{5, 86_400}]) do
      bucket = {{:gen_quota, kind, user_id}, window, div(System.system_time(:second), window)}

      case :ets.lookup(@table, bucket) do
        [{^bucket, n}] when n > 0 -> :ets.update_counter(@table, bucket, {2, -1})
        _ -> :ok
      end
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  def refund_generation_quota(_kind, _user_id), do: :ok

  # ====================================================================
  # DISPATCH IDEMPOTENCY — a seen-set for client-minted dispatch ids.
  # ====================================================================
  # A dropped ack or a re-sent buffered push would otherwise double-execute a
  # non-idempotent write (a second booking/order row). `dedup_mark/1` records an
  # id AFTER a successful dispatch; `dedup_seen?/1` tests it so a retry with the
  # SAME id is replayed, not re-run. TTL'd — a retry beyond the window re-executes,
  # which is safe (the socket is long back by then). Shares the rate table and is
  # swept alongside the rate buckets. FAIL OPEN on a table race.
  @dedup_ttl 120

  def dedup_seen?(key) do
    now = System.system_time(:second)

    case :ets.lookup(@table, {:dedup, key}) do
      [{_, expires}] -> expires > now
      _ -> false
    end
  rescue
    ArgumentError -> false
  end

  def dedup_mark(key) do
    :ets.insert(@table, {{:dedup, key}, System.system_time(:second) + @dedup_ttl})
    :ok
  rescue
    ArgumentError -> :ok
  end

  # ONE SUBMIT, ONE ROW (MANUAL-LIFECYCLE-AUDIT F75, Journey 73). True the
  # first time `key` is seen in the next couple of seconds, false for a
  # repeat inside it. A double-click mints two dispatch ids, so the seen-set
  # above cannot see it; the key here is the intent itself (who, which
  # action, which draft). Same entry shape, so the sweep drops it.
  def first_within?(key, seconds \\ 2) do
    now = System.system_time(:second)
    entry = {:dedup, {:intent, key}}

    case :ets.lookup(@table, entry) do
      [{_, expires}] when expires > now ->
        false

      _ ->
        :ets.insert(@table, {entry, now + seconds})
        true
    end
  rescue
    ArgumentError -> true
  end

  defp quota_for(kind) do
    :autogenesis
    |> Application.get_env(:generation_quotas, [])
    |> Keyword.get(kind, Map.fetch!(@generation_quotas, kind))
  end

  # ====================================================================
  # TABLE OWNER + SWEEPER
  # ====================================================================

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    schedule_sweep()
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    now = System.system_time(:second)

    # Drop buckets from past windows: a bucket {key, window, index} is stale
    # when index < div(now, window).
    deleted =
      :ets.select_delete(@table, [
        {{{:"$1", :"$2", :"$3"}, :_}, [{:<, :"$3", {:div, {:const, now}, :"$2"}}], [true]}
      ])

    # Dedup entries have a distinct shape ({{:dedup, key}, expires}); drop expired.
    :ets.select_delete(@table, [
      {{{:dedup, :_}, :"$1"}, [{:<, :"$1", now}], [true]}
    ])

    if deleted > 0, do: Logger.debug("SpamGuard swept #{deleted} stale buckets")
    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_every)
end
