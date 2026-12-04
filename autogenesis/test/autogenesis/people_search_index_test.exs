defmodule Autogenesis.PeopleSearchIndexTest do
  @moduledoc """
  PEOPLE SEARCH FOLLOW-UPS (Sep 2026).

    * The substring match must be one the trigram indexes of migration
      20260917210000 can serve. Postgres reaches an expression index only
      through the identical expression, so this EXPLAINs the very filter
      `search_users/2` runs (`Social.name_filter/2`) with sequential scans
      priced out, and fails if either index is not in the plan — which is
      what happens if the query and the index stop spelling `lower(col)` the
      same way, or the migration is missing.
    * An address stored with capitals is still found by its whole address.
      Before this, `users.email` was stored as typed and every lookup
      lowercased first, so such an account was invisible.
  """
  use ExUnit.Case, async: false

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Accounts, Repo, Social}
  alias Autogenesis.Accounts.User

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  test "the name filter is served by both trigram indexes" do
    query = Social.name_filter(from(u in User, select: u.id), "%zephyr%")
    {sql, params} = Repo.to_sql(:all, query)

    {:ok, plan} =
      Repo.transaction(fn ->
        # A fresh database has so few named accounts that scanning its partial
        # username B-tree can be cheaper than a selective substring lookup.
        # Give the planner a populated directory with the actual migrated
        # indexes. Only this connection sees the fixture or its statistics.
        Repo.query!("CREATE TEMP TABLE users (LIKE public.users INCLUDING DEFAULTS) ON COMMIT DROP")

        Repo.query!("""
        INSERT INTO pg_temp.users (id, email, username, signature_name, inserted_at, updated_at)
        SELECT n, 'member' || n || '@example.test',
               CASE n WHEN 1 THEN 'zephyr' ELSE 'member' || n END,
               CASE n WHEN 2 THEN 'Zephyr' ELSE 'Member ' || n END,
               now(), now()
        FROM generate_series(1, 4096) AS n
        """)

        indexes = Repo.query!("""
        SELECT indexdef FROM pg_indexes WHERE schemaname = 'public' AND tablename = 'users'
        """)

        for [index] <- indexes.rows do
          Repo.query!(String.replace(index, " ON public.users ", " ON pg_temp.users "))
        end

        Repo.query!("ANALYZE pg_temp.users")
        Repo.query!("SET LOCAL enable_seqscan = off")
        Repo.query!("EXPLAIN " <> sql, params).rows |> Enum.map_join("\n", &hd/1)
      end)

    assert plan =~ "users_lower_username_trgm_index", plan
    assert plan =~ "users_lower_signature_name_trgm_index", plan
  end

  test "an address stored with capitals is found by the whole address, any case" do
    u = unique()
    {:ok, me} = Accounts.register_user(%{email: "me#{u}@example.com"})

    # Written the way rows were before writes normalised: straight past the
    # changeset, exactly as typed.
    legacy = Repo.insert!(%User{email: "Dana.Lee#{u}@Example.com"})

    assert Accounts.get_user_by_email("dana.lee#{u}@example.com").id == legacy.id
    assert Accounts.user_by_any_email(" DANA.LEE#{u}@example.COM ").id == legacy.id
    assert Enum.map(Social.search_users(me.id, "dana.lee#{u}@example.com"), & &1.user.id) == [legacy.id]
  end

  test "a new address is stored lowercased and trimmed" do
    u = unique()
    {:ok, user} = Accounts.register_user(%{email: "  Ana.Ruiz#{u}@Example.COM "})
    assert user.email == "ana.ruiz#{u}@example.com"
  end
end
