defmodule Autogenesis.Topics.Supervisor do
  @moduledoc """
  DynamicSupervisor for both Topics.Server (poll) and Topics.PushServer (push).
  Children spawn on demand.
  """

  use DynamicSupervisor

  def start_link(opts) do
    DynamicSupervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl DynamicSupervisor
  def init(_opts) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end

  def start_poll_topic({topic, params}) do
    DynamicSupervisor.start_child(__MODULE__, {Autogenesis.Topics.Server, {topic, params}})
  end

  def start_push_topic({topic, params, opts}) do
    DynamicSupervisor.start_child(__MODULE__, {Autogenesis.Topics.PushServer, {topic, params, opts}})
  end
end


defmodule Autogenesis.Topics do
  @moduledoc """
  Public API for topic management. Routes between Topics.Server (poll-based)
  and Topics.PushServer (push-based) based on the Providers configuration.

  Callers don't need to know which kind of server backs a topic — both
  expose the same interface: `subscribe/3`, `unsubscribe/3`, `current_value/2`.
  """

  alias Autogenesis.Topics.{Server, PushServer, Supervisor, Registry}
  alias Autogenesis.Providers

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc """
  Subscribe the calling process to a topic. Starts the appropriate
  TopicServer variant (poll or push) if needed.

  Returns `{:ok, current_value, stale?}` where:
    - current_value is nil if the server just started and hasn't fetched yet
    - stale? is true if the server is serving cached data due to rate limiting

  The subscriber will receive `{:topic_update, topic, params, value, prev_value}`
  messages whenever the data changes.
  """
  def subscribe(topic, params, subscriber_pid \\ self()) do
    with {:ok, pid} <- ensure_started(topic, params) do
      {value, stale?} = call_subscribe(topic, params, pid, subscriber_pid)
      {:ok, value, stale?}
    end
  end

  def unsubscribe(topic, params, subscriber_pid \\ self()) do
    case Registry.whereis(Registry.key(topic, params)) do
      nil ->
        :ok

      pid ->
        if Providers.push_based?(topic, params) do
          PushServer.unsubscribe(pid, subscriber_pid)
        else
          Server.unsubscribe(pid, subscriber_pid)
        end
    end
  end

  @doc """
  Read-only access to a topic's current value. Starts the server if
  needed but doesn't subscribe the caller to updates.
  """
  def current_value(topic, params) do
    with {:ok, pid} <- ensure_started(topic, params) do
      {value, stale?} = call_current_value(topic, params, pid)
      {:ok, value, stale?}
    end
  end

  @doc """
  Like `current_value/2`, but if the server is on its FIRST fetch, park (up
  to `timeout_ms`) until that fetch concludes rather than returning nil.

  This is the replacement for DataResolver's cold-start pattern of
  `:timer.sleep(800)` + one retry, which (a) blocked the calling channel or
  executor process for a fixed 800ms per cold topic — an app mounting five
  cold topics stalled ~4s — and (b) still lost the race to any fetch slower
  than 800ms. Push servers answer instantly (they have no first poll).
  """
  def await_value(topic, params, timeout_ms \\ 10_000) do
    with {:ok, pid} <- ensure_started(topic, params) do
      if Providers.push_based?(topic, params) do
        {value, stale?} = PushServer.current_value(pid)
        {:ok, value, stale?}
      else
        {value, stale?} = Server.await_first_value(pid, timeout_ms)
        {:ok, value, stale?}
      end
    end
  end

  @doc """
  Source-health snapshot for a running topic server (nil when not running
  or push-based). Powers /health/providers.
  """
  def health(topic, params) do
    case Registry.whereis(Registry.key(topic, params)) do
      nil ->
        nil

      pid ->
        if Providers.push_based?(topic, params), do: nil, else: Server.health(pid)
    end
  end

  @doc """
  Ensure a TopicServer (poll OR push) exists for the topic. Idempotent.
  """
  def ensure_started(topic, params) do
    key = Registry.key(topic, params)

    case Registry.whereis(key) do
      nil ->
        start_with_config(topic, params)

      pid ->
        {:ok, pid}
    end
  end

  defp start_with_config(topic, params) do
    case Providers.topic_config(topic, params) do
      nil ->
        {:error, :unmanaged_topic}

      %{server_kind: :push, push_opts: push_opts} = config ->
        full_opts = Map.merge(push_opts, %{fetch_mod: config.fetch_mod, fetch_fun: config.fetch_fun})

        case Supervisor.start_push_topic({topic, params, full_opts}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, reason} -> {:error, reason}
        end

      %{server_kind: :poll} ->
        case Supervisor.start_poll_topic({topic, params}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp call_subscribe(topic, params, pid, subscriber_pid) do
    if Providers.push_based?(topic, params) do
      PushServer.subscribe(pid, subscriber_pid)
    else
      Server.subscribe(pid, subscriber_pid)
    end
  end

  defp call_current_value(topic, params, pid) do
    if Providers.push_based?(topic, params) do
      PushServer.current_value(pid)
    else
      Server.current_value(pid)
    end
  end

end