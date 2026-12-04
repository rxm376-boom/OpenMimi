defmodule Autogenesis.Topics.Registry do
  @moduledoc """
  Process registry abstraction. Today this wraps Elixir's built-in `Registry`.
  When you scale to multi-node, swap the body of every function below to call
  `Horde.Registry` with the same signatures — no callsite changes needed.

  Topic keys are 2-tuples of `{topic_class, params_hash}` where params_hash
  is a stable hash of the params map. This means `("markets", {symbol: "AAPL"})`
  always maps to the same registry key regardless of map key ordering, etc.
  """

  @registry_name __MODULE__

  # ====================================================================
  # CHILD SPEC — wired into the application supervisor
  # ====================================================================

  def child_spec(_opts) do
    # `:unique` because exactly one TopicServer exists per topic key.
    # When swapping to Horde, this becomes:
    #   {Horde.Registry, name: @registry_name, keys: :unique, members: :auto}
    Registry.child_spec(keys: :unique, name: @registry_name)
  end

  # ====================================================================
  # KEY DERIVATION
  # ====================================================================

  @doc """
  Stable registry key for a topic. The params are normalized through the
  same hash routine the notification Rule schema uses for dedup, so the
  same logical subscription always produces the same key.
  """
  def key(topic, params) when is_binary(topic) and is_map(params) do
    # Structural canonicalization — shared with every other consumer via
    # Autogenesis.TopicParams (this used to be one of six private copies;
    # see that module's doc for the drift history).
    {topic, Autogenesis.TopicParams.canonical(params)}
  end

  # ====================================================================
  # LOOKUPS
  # ====================================================================

  @doc """
  Look up the pid for a topic, or nil if no TopicServer is running.

  Horde swap: this becomes `Horde.Registry.lookup/2` with the same return shape.
  """
  def whereis(topic_key) do
    case Registry.lookup(@registry_name, topic_key) do
      [{pid, _value}] -> pid
      [] -> nil
    end
  end

  @doc """
  Register the calling process under a topic key. Used by the TopicServer's
  init callback to claim its key.

  Returns {:ok, pid} on success; {:error, {:already_registered, pid}} if
  another process beat us to it (race condition; caller should defer to that pid).
  """
  def register(topic_key, value \\ nil) do
    Registry.register(@registry_name, topic_key, value)
  end

  @doc """
  List all currently-registered topic keys. Used by metrics / health endpoints.
  Cheap on single-node; on Horde clusters this is a remote-call across nodes,
  so prefer caching the result for dashboards rather than calling per-request.
  """
  def all_keys do
    Registry.select(@registry_name, [{{:"$1", :"$2", :"$3"}, [], [:"$1"]}])
  end

end