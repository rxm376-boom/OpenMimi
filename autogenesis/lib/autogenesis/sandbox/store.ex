defmodule Autogenesis.Sandbox.Store do
  use Ecto.Schema
  alias Autogenesis.Repo

  schema "build_stores" do
    belongs_to :build, Autogenesis.Sandbox.Build
    field :key, :string
    field :value, :map

    timestamps()
  end

  @doc """
  Fetches a value for a specific build. Returns the default if it doesn't exist.
  Automatically converts string keys from JSON back to atom keys.

  ⚠️ PREFER `get_raw/3` for anything holding arbitrary or user-supplied data
  (state, roles, prefs, collections). This variant runs `String.to_atom` on every
  key, which (a) breaks server-side string-key lookups like `Map.get(map, "id")`,
  and (b) is an atom-table-exhaustion risk on attacker-influenced keys (e.g.
  imported CSV column names). It exists only for small, fixed, atom-keyed configs.
  As of the member_roles/app_state audit there are no callers — think twice before
  adding one.
  """
  def get(build_id, key, default \\ nil) do
    case Repo.get_by(__MODULE__, build_id: build_id, key: key) do
      nil -> default
      record -> atomize_keys(record.value)
    end
  end

  @doc """
  Like get/3 but returns the value with STRING keys exactly as stored (no
  atomizing). Use for durable collections, whose record fields are arbitrary
  user data — calling String.to_atom on every field would risk atom-table
  exhaustion and clashes with the string-keyed convention used everywhere else.
  """
  def get_raw(build_id, key, default \\ nil) do
    # Read-through an open Autogenesis.ReadScope (the desk reads the same
    # handful of keys from five modules). The ROW is cached, not the default,
    # so two callers passing different defaults still each get their own.
    row =
      Autogenesis.ReadScope.fetch({:store, build_id, key}, fn ->
        case Repo.get_by(__MODULE__, build_id: build_id, key: key) do
          nil -> :none
          record -> {:ok, record.value}
        end
      end)

    case row do
      {:ok, value} -> value
      :none -> default
    end
  end

  @doc """
  Batch get_raw: one query for the same key across MANY builds — returns
  %{build_id => value} (missing rows simply absent). Kills the N+1 in
  callers that loop get_raw over a build list (AppInventory reads 20
  app_state blobs per profile generation).
  """
  def get_raw_many(build_ids, key) when is_list(build_ids) and is_binary(key) do
    import Ecto.Query

    from(s in __MODULE__,
      where: s.build_id in ^build_ids and s.key == ^key,
      select: {s.build_id, s.value}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  `get_raw_many/2`, and each answer — present or absent — primed into an open
  `Autogenesis.ReadScope` in the shape `get_raw/3` caches, so the per-build
  code after it reads from the scope. Returns the same map `get_raw_many/2`
  does. A list handler's way of turning N `get_raw/3` calls into one query.
  """
  def prime_many([], _key), do: %{}

  def prime_many(build_ids, key) when is_list(build_ids) and is_binary(key) do
    rows = get_raw_many(build_ids, key)

    for id <- build_ids do
      Autogenesis.ReadScope.prime(
        {:store, id, key},
        if(Map.has_key?(rows, id), do: {:ok, rows[id]}, else: :none)
      )
    end

    rows
  end

  @doc """
  Saves or updates a JSON/Map value for a specific build.
  """
  def put(build_id, key, value) do
    put_quiet(build_id, key, value)
    broadcast_put(build_id, key, value)
    {:ok, value}
  end

  @doc false
  def broadcast_put(build_id, key, value) do
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build_id}",
      {:state_updated, key, value}
    )
  end

  @doc """
  Like put/3 but WITHOUT the {:state_updated, ...} broadcast.

  For high-churn internal rows (the Edit Mode draft and its undo snapshots)
  where no subscriber consumes the notification: put/3 copies the WHOLE value
  into the mailbox of every process subscribed to the build topic, which for
  multi-hundred-KB draft rows on every edit op is pure waste — the 3-tuple
  {:state_updated, key, value} shape has no handler anywhere.
  """
  def put_quiet(build_id, key, value, opts \\ []) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    result =
      Repo.insert(
        %__MODULE__{build_id: build_id, key: key, value: value, inserted_at: now, updated_at: now},
        on_conflict: [set: [value: value, updated_at: now]],
        conflict_target: [:build_id, :key]
      )

    if opts[:strict] == true and match?({:error, _}, result), do: Repo.rollback(:state_write_failed)
    Autogenesis.ReadScope.forget({:store, build_id, key})
    {:ok, value}
  end

  @doc """
  Delete a stored row (no-op when absent, no broadcast). Added for epoch
  snapshot pruning — the first caller that ever needed to remove a Store row
  rather than overwrite it. Deliberately quiet: deletions here are
  housekeeping, never a state change anyone renders.
  """
  def delete(build_id, key) do
    import Ecto.Query

    from(s in __MODULE__, where: s.build_id == ^build_id and s.key == ^key)
    |> Repo.delete_all()

    Autogenesis.ReadScope.forget({:store, build_id, key})
    :ok
  end

  # --- Helpers to convert string keys to atom keys ---
  
  defp atomize_keys(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_binary(k) -> {String.to_atom(k), atomize_keys(v)}
      {k, v} -> {k, atomize_keys(v)}
    end)
  end
  
  defp atomize_keys(list) when is_list(list) do
    Enum.map(list, &atomize_keys/1)
  end
  
  defp atomize_keys(value), do: value

end