defmodule Autogenesis.Topics.Server do
  @moduledoc """
  Per-(topic, params) long-running process. Owns:

    - the poll loop against the upstream provider
    - the current value (last successful fetch)
    - the list of PubSub subscribers
    - self-termination when idle for too long with no subscribers

  Lifecycle:

    1. First subscriber arrives → DynamicSupervisor spawns this server.
    2. init/1 seeds from the Warehouse warm store (last good value from a
       previous incarnation — a deploy no longer cold-starts every topic
       against its upstream at once), then does an immediate first fetch.
    3. Polls at provider's cadence (with jitter; see below); broadcasts on change.
    4. Last subscriber leaves → 5-minute idle timer starts.
    5. If no new subscribers in the idle window → terminate.

  Subscribers (RuleEvaluator processes, BuildChannel processes) listen on
  the PubSub topic `"topic_data:<key_string>"` for
  `{:topic_update, topic, params, value, prev_value}` messages.

  READINESS: `await_first_value/2` parks the caller until the first fetch
  completes (success OR failure) — the replacement for DataResolver's
  `:timer.sleep(800)`-and-hope cold-start pattern, which blocked the calling
  channel/executor process for a fixed 800ms per cold topic and still raced
  slow fetches.
  """

  use GenServer, restart: :transient

  require Logger

  alias Autogenesis.Topics.{Registry, RateLimiter}
  alias Autogenesis.Providers

  # If no subscribers for this long, terminate.
  @idle_timeout_ms 5 * 60_000

  # Min poll interval — we never poll faster than this regardless of provider config.
  # Defensive guard against bugs that would otherwise hammer upstreams.
  @min_poll_ms 5_000

  # A fetch that hasn't reported back after this long is treated as failed
  # (backoff applies). Covers a hung upstream or a crashed fetch process.
  @fetch_deadline_ms 120_000

  # Warm-store retention: how long a persisted last-good value is offered to
  # a fresh incarnation (always marked stale until the first live fetch).
  @warm_store_ttl_seconds 6 * 3600

  # ====================================================================
  # SUPERVISION
  # ====================================================================

  def child_spec({topic, params}) do
    %{
      id: {__MODULE__, Registry.key(topic, params)},
      start: {__MODULE__, :start_link, [{topic, params}]},
      type: :worker,
      restart: :transient,
      shutdown: 5_000
    }
  end

  def start_link({topic, params}) do
    GenServer.start_link(__MODULE__, {topic, params})
  end

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc """
  Current value cached by the server. Returns `nil` if no successful fetch
  yet (e.g. server just started).
  """
  def current_value(pid) do
    GenServer.call(pid, :current_value, 5_000)
  end

  @doc """
  Park until the FIRST fetch of this server's life completes (either way),
  then return `{value, stale?}`. Returns immediately once any fetch has
  concluded. `timeout_ms` bounds the wait; on timeout the caller gets
  whatever is current (usually `{nil, false}`).
  """
  def await_first_value(pid, timeout_ms \\ 10_000) do
    GenServer.call(pid, :await_first_value, timeout_ms)
  catch
    :exit, _ ->
      {nil, false}
  end

  @doc """
  Subscribe a process to topic updates. Returns the current value
  immediately (could be nil if no fetch has completed yet).

  The caller's process will receive `{:topic_update, value, prev_value}`
  messages whenever the topic data changes.
  """
  def subscribe(pid, subscriber_pid \\ self()) do
    GenServer.call(pid, {:subscribe, subscriber_pid}, 5_000)
  end

  @doc """
  Unsubscribe a process from topic updates. Mostly informational —
  Process.monitor in the server handles automatic cleanup on subscriber crash.
  """
  def unsubscribe(pid, subscriber_pid \\ self()) do
    GenServer.cast(pid, {:unsubscribe, subscriber_pid})
  end

  @doc """
  Source-health snapshot: last fetch time, consecutive failures, staleness.
  Powers the
  /health/providers endpoint.
  """
  def health(pid) do
    GenServer.call(pid, :health, 5_000)
  catch
    :exit, _ -> nil
  end

  # ====================================================================
  # GENSERVER
  # ====================================================================

  @impl GenServer
  def init({topic, params}) do
    case Registry.register(Registry.key(topic, params), nil) do
      {:ok, _} ->
        config = Providers.topic_config(topic, params)

        # Warm start: offer the previous incarnation's last good value
        # (marked stale) so subscribers arriving before the first live fetch
        # see data instead of nil — and a deploy doesn't turn into a
        # synchronized cold-start storm against every upstream.
        {warm_value, warm_hash} = load_warm_store(topic, params)

        # Schedule first fetch immediately — TopicServer should never sit idle
        # without data when a subscriber is waiting.
        send(self(), :poll)

        # Set initial idle timer; if no subscribers join within 5min, terminate.
        # In practice, the caller that started us is already about to subscribe.
        idle_ref = Process.send_after(self(), :idle_timeout, @idle_timeout_ms)

        {:ok,
         %{
           topic: topic,
           params: params,
           config: config,
           current_value: warm_value,
           current_hash: warm_hash,
           is_stale: warm_value != nil,
           subscribers: %{},
           idle_ref: idle_ref,
           last_fetch_at: nil,
           consecutive_failures: 0,
           fetch_ref: nil,
           first_fetch_done: false,
           waiters: []
         }}

      {:error, {:already_registered, pid}} ->
        # Race: someone else started this exact TopicServer between our
        # lookup and our register. Defer to that one.
        {:stop, {:shutdown, {:already_started, pid}}}
    end
  end

  @impl GenServer
  def handle_call(:current_value, _from, state) do
    {:reply, {state.current_value, state.is_stale}, state}
  end

  @impl GenServer
  def handle_call(:await_first_value, from, state) do
    if state.first_fetch_done do
      {:reply, {state.current_value, state.is_stale}, state}
    else
      {:noreply, %{state | waiters: [from | state.waiters]}}
    end
  end

  @impl GenServer
  def handle_call(:health, _from, state) do
    {:reply,
     %{
       topic: state.topic,
       params: state.params,
       last_fetch_at: state.last_fetch_at,
       consecutive_failures: state.consecutive_failures,
       is_stale: state.is_stale,
       has_value: state.current_value != nil,
       subscriber_count: map_size(state.subscribers)
     }, state}
  end

  @impl GenServer
  def handle_call({:subscribe, subscriber_pid}, _from, state) do
    if Map.has_key?(state.subscribers, subscriber_pid) do
      # Already subscribed; return current.
      {:reply, {state.current_value, state.is_stale}, state}
    else
      ref = Process.monitor(subscriber_pid)
      subscribers = Map.put(state.subscribers, subscriber_pid, ref)

      # Cancel the idle timer — we have a subscriber.
      if state.idle_ref do
        Process.cancel_timer(state.idle_ref)
      end

      {:reply, {state.current_value, state.is_stale}, %{state | subscribers: subscribers, idle_ref: nil}}
    end
  end

  @impl GenServer
  def handle_cast({:unsubscribe, subscriber_pid}, state) do
    {:noreply, drop_subscriber(state, subscriber_pid)}
  end

  # A fetch is already in flight — this tick is redundant; the result (or the
  # deadline) schedules the next poll.
  @impl GenServer
  def handle_info(:poll, %{fetch_ref: ref} = state) when not is_nil(ref) do
    {:noreply, state}
  end

  # ASYNC POLLING. The fetch itself runs OUTSIDE this process. It used to run
  # inline here, which serialized every current_value/subscribe call behind
  # it — a cold web_extract (scrape + LLM, 10-40s) made those 5s calls time
  # out, and the caller's exit unwound through the ActionExecutor into the
  # per-build StateServer (build 444). Now the GenServer loop only ever does
  # instant work; a spawned process reports {:fetch_result, ref, result} and
  # a deadline timer converts a hung/crashed fetch into an ordinary failure.
  @impl GenServer
  def handle_info(:poll, state) do
    # Cost-aware checkout: a topic whose one poll fans into N upstream calls
    # (markets watchlist, sports slate) declares poll_cost in its config so
    # the bucket accounting matches reality.
    cost = Map.get(state.config, :poll_cost, 1)

    case RateLimiter.check_out(state.config.provider, cost) do
      :ok ->
        {:noreply, start_fetch(state)}

      {:error, limited} when limited in [:rate_limited, :budget_exhausted] ->
        # We're over budget. Mark current value as stale (UI can show a
        # "delayed" indicator) and skip this poll. Try again at the next
        # interval — by then the bucket may have refilled. Budget exhaustion
        # retries at a slow fixed cadence (it can only reset at UTC midnight).
        Logger.warning(
          "Rate limited (#{limited}) on #{state.config.provider} for topic #{state.topic} — serving stale data"
        )

        retry_ms =
          if limited == :budget_exhausted,
            do: 15 * 60_000,
            else: max(state.config.default_poll_ms, @min_poll_ms)

        Process.send_after(self(), :poll, jitter(retry_ms))
        {:noreply, mark_first_fetch_done(%{state | is_stale: true})}
    end
  end

  @impl GenServer
  def handle_info({:fetch_result, ref, result}, %{fetch_ref: ref} = state) do
    {new_state, next_ms} = apply_fetch_result(state, result)
    Process.send_after(self(), :poll, jitter(max(next_ms, @min_poll_ms)))
    {:noreply, %{new_state | fetch_ref: nil}}
  end

  # A result from a superseded fetch (deadline already fired) — ignore.
  @impl GenServer
  def handle_info({:fetch_result, _stale_ref, _result}, state), do: {:noreply, state}

  @impl GenServer
  def handle_info({:fetch_deadline, ref}, %{fetch_ref: ref} = state) do
    {new_state, next_ms} = apply_fetch_result(state, {:error, :fetch_deadline})
    Process.send_after(self(), :poll, jitter(max(next_ms, @min_poll_ms)))
    {:noreply, %{new_state | fetch_ref: nil}}
  end

  # Deadline for a fetch that already completed — ignore.
  @impl GenServer
  def handle_info({:fetch_deadline, _ref}, state), do: {:noreply, state}

  @impl GenServer
  def handle_info(:idle_timeout, state) do
    if map_size(state.subscribers) == 0 do
      Logger.debug("TopicServer #{inspect(state.topic)} idle — terminating")
      {:stop, :normal, state}
    else
      # False alarm — subscribers exist. Cancel quietly.
      {:noreply, %{state | idle_ref: nil}}
    end
  end

  # Subscriber crashed → auto-cleanup.
  @impl GenServer
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    {:noreply, drop_subscriber(state, pid)}
  end

  # ====================================================================
  # POLL LOGIC
  # ====================================================================

  # Spawn the fetch (unlinked — its crash must never take the server down;
  # the deadline timer reclassifies silence as failure) and arm the deadline.
  # Honors config.fetch_fun (v1 hardcoded :fetch here while PushServer
  # honored it — a live asymmetry waiting for the first non-:fetch config).
  defp start_fetch(state) do
    parent = self()
    ref = make_ref()
    fetch_mod = state.config.fetch_mod
    fetch_fun = Map.get(state.config, :fetch_fun, :fetch)
    params = state.params

    spawn(fn ->
      result =
        try do
          apply(fetch_mod, fetch_fun, [params])
        rescue
          e -> {:error, Exception.message(e)}
        catch
          kind, reason -> {:error, "fetch #{kind}: #{inspect(reason)}"}
        end

      send(parent, {:fetch_result, ref, result})
    end)

    Process.send_after(parent, {:fetch_deadline, ref}, @fetch_deadline_ms)
    %{state | fetch_ref: ref}
  end

  defp apply_fetch_result(state, result) do
    fetch_mod = state.config.fetch_mod

    case result do
      {:ok, value} ->
        new_hash = content_hash(value)
        changed? = new_hash != state.current_hash

        if changed? do
          broadcast_change(state, value, state.current_value)
          persist_warm_store(state.topic, state.params, value)
        end

        next_ms =
          if state.config.adaptive_poll? do
            safe_next_poll_ms(fetch_mod, value, state.config.default_poll_ms)
          else
            state.config.default_poll_ms
          end

        new_state =
          %{
            state
            | current_value: value,
              current_hash: new_hash,
              is_stale: false,
              last_fetch_at: DateTime.utc_now(),
              consecutive_failures: 0
          }
          |> mark_first_fetch_done()

        {new_state, next_ms}

      {:error, reason} ->
        Logger.warning(
          "TopicServer fetch failed for #{state.topic}/#{inspect(state.params)}: #{inspect(reason)}"
        )

        # Exponential backoff on consecutive failures, capped at 5min.
        # Doesn't affect existing subscribers — they keep the last good value
        # marked stale.
        failures = state.consecutive_failures + 1
        backoff = min(state.config.default_poll_ms * trunc(:math.pow(2, failures - 1)), 300_000)

        new_state =
          %{state | is_stale: true, consecutive_failures: failures}
          |> mark_first_fetch_done()

        {new_state, backoff}

      other ->
        # A provider returning a non-contract shape must degrade like an
        # error, not crash the server loop.
        apply_fetch_result(state, {:error, {:bad_fetch_return, other}})
    end
  end

  # First conclusion of any kind (success, failure, rate-limit skip) releases
  # every await_first_value/2 caller — they get the best answer available.
  defp mark_first_fetch_done(%{first_fetch_done: true} = state), do: state

  defp mark_first_fetch_done(state) do
    Enum.each(state.waiters, fn from ->
      GenServer.reply(from, {state.current_value, state.is_stale})
    end)

    %{state | first_fetch_done: true, waiters: []}
  end

  # A provider's next_poll_ms is unguarded model output over live data —
  # clamp garbage instead of crashing the loop or hot-polling.
  defp safe_next_poll_ms(fetch_mod, value, default_ms) do
    case apply(fetch_mod, :next_poll_ms, [value]) do
      ms when is_integer(ms) and ms >= @min_poll_ms -> ms
      ms when is_integer(ms) and ms > 0 -> @min_poll_ms
      _ -> default_ms
    end
  rescue
    _ -> default_ms
  end

  # ±10% jitter so poll storms (deploy warm-up, rate-limit recovery) spread
  # instead of synchronizing.
  defp jitter(ms) when is_integer(ms) and ms > 0 do
    delta = div(ms, 10)
    ms - delta + :rand.uniform(2 * delta + 1) - 1
  end

  defp jitter(ms), do: ms

  # Hash the value for change-detection. Shared with the sweeper and the
  # rule evaluator via TopicParams so $changed semantics are consistent
  # across paths — including the %{"content_hash" => _} self-hash convention
  # v1 was missing here while the other two had it.
  defp content_hash(value), do: Autogenesis.TopicParams.content_hash(value)

  # ====================================================================
  # WARM STORE — last good value survives restarts/idle-outs
  # ====================================================================

  @warm_topic "topic_warm"

  defp warm_keys(topic, params) do
    %{"topic" => topic, "params_hash" => Autogenesis.TopicParams.content_hash(params)}
  end

  defp load_warm_store(topic, params) do
    case Autogenesis.Warehouse.lookup(@warm_topic, warm_keys(topic, params)) do
      {:ok, %{"value" => value}} -> {value, Autogenesis.TopicParams.content_hash(value)}
      _ -> {nil, nil}
    end
  rescue
    _ -> {nil, nil}
  end

  defp persist_warm_store(topic, params, value) do
    Autogenesis.Warehouse.store(
      @warm_topic,
      warm_keys(topic, params),
      %{"value" => value},
      ttl_seconds: @warm_store_ttl_seconds
    )

    :ok
  rescue
    _ -> :ok
  end

  defp broadcast_change(state, value, prev_value) do
    # Tagged with topic + params so a subscriber listening to SEVERAL topics
    # (e.g. a BuildChannel bridging all of a build's fetch_data topics) can
    # route the update to the right state key.
    msg = {:topic_update, state.topic, state.params, value, prev_value}

    Autogenesis.DataSnapshots.record(state.topic, state.params, value)
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      pubsub_topic(state.topic, state.params),
      msg
    )

    Enum.each(Map.keys(state.subscribers), fn pid -> send(pid, msg) end)
  end

  defp drop_subscriber(state, pid) do
    case Map.pop(state.subscribers, pid) do
      {nil, _} ->
        state

      {ref, subs} ->
        Process.demonitor(ref, [:flush])

        new_state = %{state | subscribers: subs}

        # If we just lost our last subscriber, start the idle timer.
        if map_size(subs) == 0 do
          ref = Process.send_after(self(), :idle_timeout, @idle_timeout_ms)
          %{new_state | idle_ref: ref}
        else
          new_state
        end
    end
  end

  @doc """
  PubSub topic for change broadcasts. Exposed so RuleEvaluator and
  BuildChannel can subscribe before/without going through GenServer.call.
  """
  def pubsub_topic(topic, params) do
    {_, normalized} = Registry.key(topic, params)
    hash = :erlang.phash2(normalized)
    "topic_data:#{topic}:#{hash}"
  end
end
