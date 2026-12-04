defmodule Autogenesis.AiCeilingsTest do
  @moduledoc """
  PRODUCT-FLOW "Paid model calls with no ceiling". New artwork, the ask box and
  a page's AI each have a daily ceiling now; accepting suggestions is bounded by
  how many may build at once, and the registry never drops one still building.
  """
  use ExUnit.Case

  alias Autogenesis.{PendingAdds, Repo, Sandbox, SpamGuard}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp fresh_id, do: 900_000_000 + System.unique_integer([:positive])

  test "new artwork stops at its ceiling, in the product's words" do
    uid = fresh_id()
    for _ <- 1..20, do: assert(:ok = SpamGuard.check_generation_quota(:motifs, uid))
    assert {:error, words} = SpamGuard.check_generation_quota(:motifs, uid)
    assert words =~ "artwork"
    refute words =~ "—"
  end

  test "the ask box and a page's AI have ceilings of their own" do
    uid = fresh_id()
    for _ <- 1..200, do: SpamGuard.check_generation_quota(:assistant, uid)
    assert {:error, _} = SpamGuard.check_generation_quota(:assistant, uid)

    event = fresh_id()
    for _ <- 1..1_000, do: SpamGuard.check_generation_quota(:page_ai, event)
    assert {:error, words} = SpamGuard.check_generation_quota(:page_ai, event)
    assert words =~ "event"
  end

  describe "suggestions" do
    setup do
      stamp = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "ceil-#{stamp}@example.com"})
      {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: "{}", owner_id: owner.id, title: "T"})
      %{build: build}
    end

    test "count what is building", %{build: build} do
      {:ok, a} = PendingAdds.claim(build.id, "A")
      {:ok, _} = PendingAdds.claim(build.id, "B")
      PendingAdds.failed(build.id, a["id"], "x")

      assert PendingAdds.in_flight(build.id) == 1
    end

    test "a full registry drops failed records, never one still building", %{build: build} do
      {:ok, building} = PendingAdds.claim(build.id, "still building")

      for n <- 1..12 do
        {:ok, r} = PendingAdds.claim(build.id, "failed #{n}")
        PendingAdds.failed(build.id, r["id"], "x")
      end

      ids = build.id |> PendingAdds.list() |> Enum.map(& &1["id"])
      assert length(ids) == 12
      assert building["id"] in ids
    end
  end
end
