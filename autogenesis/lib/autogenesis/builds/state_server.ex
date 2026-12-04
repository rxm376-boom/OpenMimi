defmodule Autogenesis.Builds.StateServer do
  @moduledoc """
  Per-build write serializer for app_state.

  THE PROBLEM (pass-23 audit): every state write — user dispatches, the live
  bridge, rule fires, sweeper writes, scheduled runs — was an unlocked
  read-modify-write over the whole app_state blob. Two writers in the same
  instant meant one silently lost their update. Rare with 3 users, constant
  with 100.

  THE FIX: one GenServer per ACTIVE build (same Registry + DynamicSupervisor
  pattern as TopicServers), through which every write flows. The server holds
  NO state — the Store stays the single source of truth — it is purely a
  mailbox that serializes `update/3` calls:

      StateServer.update(build_id, fn current_state ->
        new_state = ...mutate...
        {new_state, reply_value}
      end)

  The updater runs inside the server: reads the freshest stored state, returns
  `{new_state, reply}`; the server persists (skipping no-op writes) and
  replies. Servers idle-stop after 10 minutes; restart cost is nil since
  there's no in-memory state to rebuild.

  Updaters MAY do real work (executing actions involves topic fetches), so
  the default call timeout is generous. Keep updaters bounded — anything
  long-running (LLM calls) is already async-by-design elsewhere.
  """

  use GenServer, restart: :transient

  require Logger
  alias Autogenesis.Sandbox

  @idle_ms 10 * 60_000
  @default_timeout 30_000

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc """
  Serialize a state mutation for a build. `fun` receives the current stored
  app_state (string-keyed map, possibly empty) and must return
  `{new_state, reply}`. Persists new_state when it differs and returns
  `{:ok, reply}`, or `{:error, reason}` if the server can't start or the
  updater raises (the raise is logged and contained — the server survives).
  """
  def update(build_id, fun, timeout \\ @default_timeout)
      when is_integer(build_id) and is_function(fun, 1) do
    update_on(build_id, "internal", fun, timeout)
  end

  @doc """
  Like `update/3` but for a specific audience SURFACE namespace ("internal" |
  "external"). Each surface persists to its own `build_stores` row
  ("app_state" for internal, "app_state:<surface>" otherwise), so surfaces
  never share runtime state. Still one server per build, so writes
  across a build's surfaces stay serialized against each other.
  """
  def update_on(build_id, surface, fun, timeout \\ @default_timeout)
      when is_integer(build_id) and is_binary(surface) and is_function(fun, 1) do
    with {:ok, pid} <- ensure_started(build_id) do
      GenServer.call(pid, {:update, surface, fun}, timeout)
    end
  catch
    :exit, reason ->
      Logger.error(
        "StateServer.update_on exit for build #{build_id}/#{surface}: #{inspect(reason)}"
      )

      {:error, :state_server_unavailable}
  end

  def ensure_started(build_id) do
    case Registry.lookup(Autogenesis.BuildStateRegistry, build_id) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        case DynamicSupervisor.start_child(
               Autogenesis.BuildStateSupervisor,
               {__MODULE__, build_id}
             ) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  def start_link(build_id) do
    GenServer.start_link(__MODULE__, build_id,
      name: {:via, Registry, {Autogenesis.BuildStateRegistry, build_id}}
    )
  end

  # ====================================================================
  # GENSERVER
  # ====================================================================

  @impl GenServer
  def init(build_id) do
    {:ok, build_id, @idle_ms}
  end

  @impl GenServer
  def handle_call({:update, surface, fun}, _from, build_id) do
    key = state_key(surface)
    # get_raw (NOT get): app_state is arbitrary string-keyed user data. Store.get
    # would String.to_atom every key — an atom-table-exhaustion risk on imported
    # collection columns — and stringify_keys would just undo it. Read it raw.
    current =
      (Sandbox.Store.get_raw(build_id, key, nil) || %{})
      |> stringify_keys()

    result =
      try do
        fun.(current)
      rescue
        e ->
          Logger.error(
            "StateServer updater crashed for build #{build_id}/#{surface}: #{Exception.message(e)}"
          )

          {:updater_error, e}
      end

    case result do
      {:atomic, operation} when is_function(operation, 0) ->
        # A published page effect and its visible pending/result state must
        # survive or roll back together. Ordinary page writes retain their path.
        case commit_operation(build_id, key, current, operation) do
          {:ok, {new_state, reply}} ->
            if new_state != current do
              Sandbox.Store.broadcast_put(build_id, key, new_state)
              if surface == "internal", do: Autogenesis.Pulse.refresh(build_id, new_state)
            end

            {:reply, {:ok, reply}, build_id, @idle_ms}

          {:error, reason} ->
            {:reply, {:error, reason}, build_id, @idle_ms}
        end

      {new_state, reply} when is_map(new_state) ->
        if new_state != current do
          Sandbox.Store.put(build_id, key, new_state)

          # Pulse cache (events pivot): the home rail's headline stat is
          # resolved HERE, inside the single writer, so the cached text can
          # never lag the state it claims to describe. Internal surface only
          # — the rail shows members their own page's truth. Best-effort by
          # construction (Pulse.refresh swallows its own failures).
          if surface == "internal", do: Autogenesis.Pulse.refresh(build_id, new_state)
        end

        {:reply, {:ok, reply}, build_id, @idle_ms}

      {:updater_error, e} ->
        {:reply, {:error, Exception.message(e)}, build_id, @idle_ms}

      other ->
        Logger.error(
          "StateServer updater returned bad shape for build #{build_id}: #{inspect(other)}"
        )

        {:reply, {:error, :bad_updater_return}, build_id, @idle_ms}
    end
  end

  defp commit_operation(build_id, key, current, operation) do
    Autogenesis.Repo.transaction(fn ->
      {new_state, reply} = operation.()
      if new_state != current, do: Sandbox.Store.put_quiet(build_id, key, new_state, strict: true)
      {new_state, reply}
    end)
  rescue
    error ->
      Logger.error("StateServer could not commit build #{build_id}/#{key}: #{Exception.message(error)}")
      {:error, :state_write_failed}
  end

  @impl GenServer
  def handle_info(:timeout, build_id) do
    {:stop, :normal, build_id}
  end

  def handle_info(_msg, build_id), do: {:noreply, build_id, @idle_ms}

  # internal → the legacy "app_state" row (byte-identical to pre-isolation);
  # each other surface gets its own row so surfaces never share state.
  defp state_key("internal"), do: "app_state"
  defp state_key(surface), do: "app_state:" <> surface

  defp stringify_keys(m) when is_map(m) do
    Map.new(m, fn {k, v} -> {to_string(k), stringify_keys(v)} end)
  end

  defp stringify_keys(l) when is_list(l), do: Enum.map(l, &stringify_keys/1)
  defp stringify_keys(v), do: v
end
