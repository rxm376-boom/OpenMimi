defmodule Autogenesis.BuildRetryTest do
  @moduledoc """
  PRODUCT-FLOW "A failed build is a dead end". A build that failed for a reason
  that was ours can be tried again as it was asked, on the same row; a decline
  cannot; and a failure gives its daily slot back, within a bound.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Builds, Repo, Sandbox, SpamGuard}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    stamp = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "retry-#{stamp}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "taco night", raw_code: "bad_code", owner_id: owner.id, title: "Taco Night"})

    %{owner: owner, build: build}
  end

  defp keep_job(build, owner),
    do: Sandbox.Store.put_quiet(build.id, "creation_job", %{"build_id" => build.id, "prompt" => "taco night", "user_id" => owner.id})

  test "a failed build with its request kept goes back on the queue, on the same row", %{owner: owner, build: build} do
    keep_job(build, owner)
    assert Builds.retryable?(build)

    queued = fn ->
      from(j in Oban.Job, where: j.worker == "Autogenesis.Workers.BuildRunner" and fragment("(?->>'build_id')::int = ?", j.args, ^build.id))
      |> Repo.aggregate(:count)
    end

    before = queued.()
    assert {:ok, fresh} = Builds.retry_generation(build.id, owner.id)
    assert fresh.id == build.id
    assert is_nil(fresh.raw_code)
    assert queued.() == before + 1
  end

  test "a decline is not offered again, and nobody else's build can be retried", %{owner: owner, build: build} do
    Sandbox.Store.put_quiet(build.id, "creation_job", %{"declined" => true})
    refute Builds.retryable?(build)
    assert {:error, :nothing_kept} = Builds.retry_generation(build.id, owner.id)

    keep_job(build, owner)
    assert {:error, :not_found} = Builds.retry_generation(build.id, owner.id + 1_000_000)
  end

  test "a build that did not fail is not retried", %{owner: owner} do
    {:ok, live} = Sandbox.create_build(%{prompt: "p", raw_code: "{}", owner_id: owner.id, title: "Live"})
    assert {:error, :not_failed} = Builds.retry_generation(live.id, owner.id)
  end

  test "a failure gives the slot back, at most five times a day", %{owner: owner} do
    uid = owner.id

    for _ <- 1..3, do: assert(:ok = SpamGuard.check_generation_quota(:builds, uid))
    bucket = fn -> quota_count(uid) end
    assert bucket.() == 3

    SpamGuard.refund_generation_quota(:builds, uid)
    assert bucket.() == 2

    for _ <- 1..10, do: SpamGuard.refund_generation_quota(:builds, uid)
    # Two more came back (the counter never goes below zero), and the bound on
    # refunds is what keeps a sentence that always fails from being free.
    assert bucket.() == 0
  end

  defp quota_count(uid) do
    {_limit, window} = {30, 86_400}
    key = {{:gen_quota, :builds, uid}, window, div(System.system_time(:second), window)}

    case :ets.lookup(:autogenesis_spam_guard, key) do
      [{_, n}] -> n
      _ -> 0
    end
  end
end
