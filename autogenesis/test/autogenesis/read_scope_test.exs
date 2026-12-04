defmodule Autogenesis.ReadScopeTest do
  use ExUnit.Case, async: true

  alias Autogenesis.ReadScope

  # A reader that counts how many times it actually ran.
  defp counting(key, value) do
    fn ->
      send(self(), {:ran, key})
      value
    end
  end

  defp runs(key) do
    receive do
      {:ran, ^key} -> 1 + runs(key)
    after
      0 -> 0
    end
  end

  test "outside a scope every fetch runs the reader" do
    ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
    ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
    assert runs(:a) == 2
    refute ReadScope.active?(:store)
  end

  test "inside a scope a key is read once, and the scope is gone afterwards" do
    result =
      ReadScope.run(fn ->
        assert ReadScope.active?(:store)
        v1 = ReadScope.fetch({:store, 1, "a"}, counting(:a, :first))
        v2 = ReadScope.fetch({:store, 1, "a"}, counting(:a, :second))
        {v1, v2}
      end)

    assert result == {:first, :first}
    assert runs(:a) == 1
    refute ReadScope.active?(:store)
  end

  test "nil is a cached answer, not a miss" do
    ReadScope.run(fn ->
      assert ReadScope.fetch({:build, 9}, counting(:b, nil)) == nil
      assert ReadScope.fetch({:build, 9}, counting(:b, :late)) == nil
    end)

    assert runs(:b) == 1
  end

  test "forget drops one key so the next fetch reads again" do
    ReadScope.run(fn ->
      ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
      ReadScope.fetch({:store, 1, "b"}, counting(:b, 1))
      ReadScope.forget({:store, 1, "a"})
      ReadScope.fetch({:store, 1, "a"}, counting(:a, 2))
      ReadScope.fetch({:store, 1, "b"}, counting(:b, 2))
    end)

    assert runs(:a) == 2
    assert runs(:b) == 1
  end

  test "only: caches the named families and passes everything else through" do
    ReadScope.run(
      fn ->
        assert ReadScope.active?(:user)
        refute ReadScope.active?(:store)
        ReadScope.fetch({:user, 7}, counting(:u, 1))
        ReadScope.fetch({:user, 7}, counting(:u, 1))
        ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
        ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
      end,
      only: [:user]
    )

    assert runs(:u) == 1
    assert runs(:a) == 2
  end

  test "a raise is not cached and still closes the scope" do
    assert_raise RuntimeError, fn ->
      ReadScope.run(fn ->
        ReadScope.fetch({:store, 1, "a"}, fn -> raise "boom" end)
      end)
    end

    refute ReadScope.active?(:store)
  end

  test "a nested run shares the outer scope" do
    ReadScope.run(fn ->
      ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
      ReadScope.run(fn -> ReadScope.fetch({:store, 1, "a"}, counting(:a, 1)) end, only: [:user])
      assert ReadScope.active?(:store)
    end)

    assert runs(:a) == 1
  end

  test "widen turns on families mid-scope, keeping what is already cached" do
    ReadScope.run(
      fn ->
        ReadScope.fetch({:user, 7}, counting(:u, 1))
        ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
        ReadScope.widen(:all)
        ReadScope.fetch({:user, 7}, counting(:u, 1))
        ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
        ReadScope.fetch({:store, 1, "a"}, counting(:a, 1))
      end,
      only: [:user]
    )

    # the user read stays cached across the widen; the store read passed
    # through once before it and is cached after
    assert runs(:u) == 1
    assert runs(:a) == 2
  end

  test "widen with a list adds to the current set" do
    ReadScope.run(
      fn ->
        ReadScope.widen([:store])
        assert ReadScope.active?(:user)
        assert ReadScope.active?(:store)
        refute ReadScope.active?(:build)
      end,
      only: [:user]
    )
  end

  test "prime answers a later fetch without running the reader" do
    ReadScope.run(fn ->
      ReadScope.prime({:collection, 1, "photos", "internal"}, [:row])
      assert ReadScope.fetch({:collection, 1, "photos", "internal"}, counting(:c, [])) == [:row]
    end)

    assert runs(:c) == 0
  end

  test "prime is ignored for a family the scope does not cache, and outside a scope" do
    ReadScope.prime({:store, 1, "a"}, :primed)
    assert ReadScope.fetch({:store, 1, "a"}, fn -> :read end) == :read

    ReadScope.run(
      fn ->
        ReadScope.prime({:store, 1, "a"}, :primed)
        assert ReadScope.fetch({:store, 1, "a"}, fn -> :read end) == :read
      end,
      only: [:user]
    )
  end

  test "forget_where drops every matching key and nothing else" do
    ReadScope.run(fn ->
      ReadScope.prime({:warehouse, "geo", %{"a" => 1}}, {:ok, 1})
      ReadScope.prime({:warehouse, "geo", %{"a" => 2}}, {:ok, 2})
      ReadScope.prime({:warehouse, "sports", %{}}, {:ok, 3})
      ReadScope.forget_where(&match?({:warehouse, "geo", _}, &1))

      assert ReadScope.fetch({:warehouse, "geo", %{"a" => 1}}, fn -> :reread end) == :reread
      assert ReadScope.fetch({:warehouse, "sports", %{}}, fn -> :reread end) == {:ok, 3}
    end)
  end

  test "another process never sees this process's scope" do
    ReadScope.run(fn ->
      ReadScope.fetch({:store, 1, "a"}, fn -> :cached end)
      parent = self()

      Task.async(fn -> send(parent, {:child_active, ReadScope.active?(:store)}) end)
      |> Task.await()

      assert_received {:child_active, false}
    end)
  end
end
