defmodule Autogenesis.ReadScope do
  @moduledoc """
  A READ-THROUGH CACHE FOR ONE REQUEST — a snapshot of the rows a single
  handler reads, so the modules it composes stop reading the same row again.

  The desk is the reason this exists. `host_desk` assembles the brief, the
  watchers, Care, Manager and the Running list, and each of those is a module
  that reads what it needs for itself — which is exactly right for each of
  them called alone, and on the desk it meant the build row four times, the
  guest list three times, `auto_chase`/`auto_care`/`watch_off` three times
  each and the automation log four times: about sixty queries for one open,
  run again for every RSVP. Threading a preloaded struct through five modules
  would couple all of them to the desk; this leaves every signature alone.

  ## The contract

    * **Off unless opened.** `fetch/2` outside `run/1` just calls the function.
      No caller anywhere changes behaviour unless a handler opts in.
    * **Process-local.** The cache lives in the process dictionary of the
      process that opened it — a channel process handles one message at a
      time, so one scope is one message. A `Task` started inside sees nothing,
      and an exception still clears it (`after`).
    * **Only for READ-SHAPED handlers.** A scope is a snapshot: a row another
      process writes mid-handler is seen as it was, which is the same answer
      the handler would have got by reading a moment earlier. Writes made
      THROUGH a cached reader's own module invalidate their key
      (`Sandbox.Store.put/3` and friends), but a handler that writes builds or
      users through a changeset and then re-reads them must not open a scope.
    * **Keys are tuples naming the reader** (`{:store, build_id, key}`), so two
      readers can never collide. The first element is the reader's FAMILY.
    * **A write-bearing handler narrows the scope** with `only:` — the join
      mounts state through the StateServer (another process, whose writes this
      scope cannot see), so it caches `[:user]` and nothing else.

  Families in use: `:build`, `:store`, `:user`, `:participants`, `:rsvps`,
  `:audience_user_ids`, `:cohost_user_ids`, `:automation_recent`,
  `:automation_recent_any`, `:brief_last_activity`, `:warehouse` (hits only),
  `:collection`.
  """

  @key :autogenesis_read_scope

  @doc """
  Run `fun` with a read scope open. `only:` limits caching to those reader
  families (default: all). Nested calls share the outer scope as it is.
  """
  def run(fun, opts \\ []) when is_function(fun, 0) do
    case Process.get(@key) do
      nil ->
        only =
          case Keyword.get(opts, :only) do
            nil -> :all
            families -> MapSet.new(families)
          end

        Process.put(@key, %{only: only, cache: %{}})

        try do
          fun.()
        after
          Process.delete(@key)
        end

      _open ->
        fun.()
    end
  end

  @doc "Is a scope open in this process that caches `family`?"
  def active?(family), do: caches?(Process.get(@key), family)

  @doc """
  The cached value for `key`, or `fun.()` — cached when a scope that covers
  the key's family is open. A raise is never cached.
  """
  def fetch(key, fun) when is_tuple(key) and is_function(fun, 0) do
    scope = Process.get(@key)

    if caches?(scope, elem(key, 0)) do
      case Map.fetch(scope.cache, key) do
        {:ok, value} ->
          value

        :error ->
          value = fun.()
          # Re-read: `fun` may itself have filled other keys.
          current = Process.get(@key)
          Process.put(@key, %{current | cache: Map.put(current.cache, key, value)})
          value
      end
    else
      fun.()
    end
  end

  @doc """
  Widen an open scope to more families (`:all`, or a list added to the
  current set). For a write-bearing handler whose writes are all BEHIND it:
  the build join mounts state through the StateServer first, and everything
  it reads after that mount is a read — so from there on it can cache what
  the desk caches. No-op when no scope is open.
  """
  def widen(families) do
    case Process.get(@key) do
      nil ->
        :ok

      %{only: :all} ->
        :ok

      scope ->
        only =
          case families do
            :all -> :all
            list when is_list(list) -> MapSet.union(scope.only, MapSet.new(list))
          end

        Process.put(@key, %{scope | only: only})
        :ok
    end
  end

  @doc """
  Seed `key` with a value a caller read in BATCH — the value `fun` would have
  returned for it. How a list handler turns a per-row reader's N queries into
  one: read everything once, prime, then let the per-row code run unchanged.
  Ignored when no scope caching the family is open.
  """
  def prime(key, value) when is_tuple(key) do
    scope = Process.get(@key)

    if caches?(scope, elem(key, 0)) do
      Process.put(@key, %{scope | cache: Map.put(scope.cache, key, value)})
    end

    :ok
  end

  @doc "Drop every cached key `pred` accepts (a write that affects many keys)."
  def forget_where(pred) when is_function(pred, 1) do
    case Process.get(@key) do
      nil ->
        :ok

      scope ->
        Process.put(@key, %{scope | cache: Map.reject(scope.cache, fn {k, _} -> pred.(k) end)})
        :ok
    end
  end

  @doc "Drop `key` from an open scope (a write through the reader's module)."
  def forget(key) when is_tuple(key) do
    case Process.get(@key) do
      nil ->
        :ok

      scope ->
        Process.put(@key, %{scope | cache: Map.delete(scope.cache, key)})
        :ok
    end
  end

  defp caches?(nil, _family), do: false
  defp caches?(%{only: :all}, _family), do: true
  defp caches?(%{only: only}, family), do: MapSet.member?(only, family)
end
