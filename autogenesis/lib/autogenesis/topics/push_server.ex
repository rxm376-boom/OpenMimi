defmodule Autogenesis.Topics.PushServer do
  @moduledoc """
  Variant of `Autogenesis.Topics.Server` for topics that update reactively
  (via PubSub) instead of by polling.

  Used for `user_activity` and any other topic where:
    - the data lives in our own DB, not an external API
    - someone (build channel, etc.) broadcasts when it changes
    - we never want to "miss" a change between polls

  ## How it differs from Topics.Server

  - **No poll loop.** Instead, on init subscribes to a PubSub topic that
    the producer broadcasts on.
  - **Hibernates aggressively.** Between PubSub events, the process
    enters hibernation (GC'd, ~1KB memory footprint). Wakeup is ~1ms.
  - **Initial fetch on demand.** On first subscriber, fetches the
    current value via the provider, then sits idle.
  - **No rate limiter.** No upstream API calls — provider reads our own DB.

  Memory cost at 100k users with ~2k active push servers: ~60MB total,
  most of which is hibernated.
  """

  use GenServer, restart: :transient

  require Logger

  alias Autogenesis.Topics.Registry

  @idle_timeout_ms 5 * 60_000

  # ====================================================================
  # SUPERVISION
  # ====================================================================

  def child_spec({topic, params, opts}) do
    %{
      id: {__MODULE__, Registry.key(topic, params)},
      start: {__MODULE__, :start_link, [{topic, params, opts}]},
      type: :worker,
      restart: :transient,
      shutdown: 5_000
    }
  end

  def start_link({topic, params, opts}) do
    GenServer.start_link(__MODULE__, {topic, params, opts})
  end

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  def current_value(pid), do: GenServer.call(pid, :current_value, 5_000)
  def subscribe(pid, sub \\ self()), do: GenServer.call(pid, {:subscribe, sub}, 5_000)
  def unsubscribe(pid, sub \\ self()), do: GenServer.cast(pid, {:unsubscribe, sub})

  # ====================================================================
  # GENSERVER
  # ====================================================================

  @impl GenServer
  def init({topic, params, opts}) do
  require Logger
  Logger.info("🟢 PushServer init starting: #{topic} #{inspect(params)} opts=#{inspect(opts)}")
    case Registry.register(Registry.key(topic, params), nil) do
      {:ok, _} ->
        # opts must include: %{pubsub_topic: "...", fetch_mod: Mod, fetch_fun: :name}
        # opts can include: %{coalesce_ms: 250}  -- batch rapid-fire events
        config = %{
          fetch_mod: Map.fetch!(opts, :fetch_mod),
          fetch_fun: Map.fetch!(opts, :fetch_fun),
          pubsub_topic: Map.fetch!(opts, :pubsub_topic),
          coalesce_ms: Map.get(opts, :coalesce_ms, 250)
        }

        # Subscribe to the producer's PubSub topic. Whenever the producer
        # broadcasts, we re-fetch and update subscribers.
        Phoenix.PubSub.subscribe(Autogenesis.PubSub, config.pubsub_topic)

        # Initial value fetch — async so init returns quickly.
        send(self(), :initial_fetch)

        idle_ref = Process.send_after(self(), :idle_timeout, @idle_timeout_ms)

        {:ok,
         %{
           topic: topic,
           params: params,
           config: config,
           current_value: nil,
           current_hash: nil,
           subscribers: %{},
           idle_ref: idle_ref,
           coalesce_ref: nil
         }}

      {:error, {:already_registered, pid}} ->
        {:stop, {:shutdown, {:already_started, pid}}}
    end
  end

  @impl GenServer
  def handle_call(:current_value, _from, state) do
    {:reply, {state.current_value, false}, state, :hibernate}
  end

  @impl GenServer
  def handle_call({:subscribe, sub}, _from, state) do
    if Map.has_key?(state.subscribers, sub) do
      {:reply, {state.current_value, false}, state, :hibernate}
    else
      ref = Process.monitor(sub)
      subs = Map.put(state.subscribers, sub, ref)

      if state.idle_ref, do: Process.cancel_timer(state.idle_ref)

      {:reply, {state.current_value, false}, %{state | subscribers: subs, idle_ref: nil}}
    end
  end

  @impl GenServer
  def handle_cast({:unsubscribe, sub}, state) do
    {:noreply, drop_subscriber(state, sub), :hibernate}
  end

  # Initial fetch — runs once on startup.
  @impl GenServer
  def handle_info(:initial_fetch, state) do
    case do_fetch(state) do
      {:ok, value} ->
        hash = content_hash(value)
        {:noreply, %{state | current_value: value, current_hash: hash}, :hibernate}

      {:error, _} ->
        {:noreply, state, :hibernate}
    end
  end

  # Producer broadcast — DON'T fetch immediately. Schedule a coalesced
  # refetch so rapid-fire events (10 actions in 250ms) result in one
  # DB query, not 10.
  @impl GenServer
  def handle_info({:topic_data_changed, _payload}, state) do
  require Logger
  Logger.info("🟣 PushServer got topic_data_changed: #{state.topic} #{inspect(state.params)}")
    new_state =
      if state.coalesce_ref do
        # Already a refetch pending — let it land.
        state
      else
        ref = Process.send_after(self(), :do_refetch, state.config.coalesce_ms)
        %{state | coalesce_ref: ref}
      end

    {:noreply, new_state, :hibernate}
  end

  @impl GenServer
  def handle_info(:do_refetch, state) do
    state = %{state | coalesce_ref: nil}

    case do_fetch(state) do
      {:ok, value} ->
        new_hash = content_hash(value)

        new_state =
          if new_hash != state.current_hash do
            broadcast_change(state, value, state.current_value)
            %{state | current_value: value, current_hash: new_hash}
          else
            state
          end

        {:noreply, new_state, :hibernate}

      {:error, reason} ->
        Logger.warning(
          "PushServer refetch failed for #{state.topic}/#{inspect(state.params)}: #{inspect(reason)}"
        )

        {:noreply, state, :hibernate}
    end
  end

  @impl GenServer
  def handle_info(:idle_timeout, state) do
    if map_size(state.subscribers) == 0 do
      Logger.debug("PushServer #{state.topic} idle — terminating")
      {:stop, :normal, state}
    else
      {:noreply, %{state | idle_ref: nil}, :hibernate}
    end
  end

  @impl GenServer
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    {:noreply, drop_subscriber(state, pid), :hibernate}
  end

  # ====================================================================
  # INTERNALS
  # ====================================================================

  defp do_fetch(state) do
    apply(state.config.fetch_mod, state.config.fetch_fun, [state.params])
  end

  defp broadcast_change(state, value, prev_value) do
    # Tagged with topic + params — see Topics.Server.broadcast_change/3.
    msg = {:topic_update, state.topic, state.params, value, prev_value}

    Autogenesis.DataSnapshots.record(state.topic, state.params, value)
    # PubSub fan-out for any process that subscribed via subscribe_pubsub_only/2.
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      Autogenesis.Topics.Server.pubsub_topic(state.topic, state.params),
      msg
    )

    # Direct delivery to processes registered via Topics.subscribe/3
    # (these are tracked in state.subscribers for liveness via Process.monitor).
    Enum.each(Map.keys(state.subscribers), fn pid -> send(pid, msg) end)
  end

  defp content_hash(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(canonicalize(value)))
    |> Base.encode16(case: :lower)
  end

  defp canonicalize(m) when is_map(m),
    do: m |> Enum.map(fn {k, v} -> {to_string(k), canonicalize(v)} end) |> Enum.sort()

  defp canonicalize(l) when is_list(l), do: Enum.map(l, &canonicalize/1)
  defp canonicalize(o), do: o

  defp drop_subscriber(state, pid) do
    case Map.pop(state.subscribers, pid) do
      {nil, _} ->
        state

      {ref, subs} ->
        Process.demonitor(ref, [:flush])
        new_state = %{state | subscribers: subs}

        if map_size(subs) == 0 do
          ref = Process.send_after(self(), :idle_timeout, @idle_timeout_ms)
          %{new_state | idle_ref: ref}
        else
          new_state
        end
    end
  end
end