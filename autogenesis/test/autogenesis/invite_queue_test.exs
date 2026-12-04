defmodule Autogenesis.InviteQueueTest do
  @moduledoc """
  UX-AUDIT M7 — a whole guest list, not twenty at a time.

    * the first `send_rate/0` go at once, the rest are queued, and the reply
      says how many of each;
    * THE ALREADY-INVITED ARE LEFT OUT BEFORE ANYTHING IS COUNTED — the bug
      where re-uploading the same file retried the same first twenty forever;
    * the queue sends the next slice, writes the progress the host watches,
      and schedules the slice after.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Invites, Repo, Sandbox}
  alias Autogenesis.Workers.InviteQueue

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "iq-owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    # EmailConsent (Sep 29 2026): Mimi invites a list only at the host's own
    # proven workplace domain – here example.com, like every address below.
    owner = owner |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "invite queue",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Supper club",
        icon: "🍽️"
      })

    {:ok, owner: owner, build: Sandbox.get_build!(build.id)}
  end

  defp contacts(n, tag) do
    for i <- 1..n, do: %{email: "iq-#{tag}-#{i}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com", name: "Guest #{i}"}
  end

  test "the first batch goes now and the rest are queued", %{owner: owner, build: build} do
    list = contacts(40, "a")

    assert {:ok, r} = Invites.send_many(build, owner.id, list)
    assert r.sent == 25
    assert r.queued == 15
    assert r.over_cap == 0

    assert %{"total" => 40, "sent" => 25, "left" => 15} = Invites.import_progress(build.id)
  end

  test "sending the same file again goes on from where it was, not the first 25 again",
       %{owner: owner, build: build} do
    list = contacts(30, "b")
    {now, _later} = Enum.split(list, 25)

    # The first 25 went out earlier; nothing else did.
    assert {:ok, %{sent: 25}} = Invites.send_many(build, owner.id, now)

    assert {:ok, r} = Invites.send_many(build, owner.id, list)
    assert r.already == 25
    assert r.sent == 5, "the file retried the addresses already invited: #{inspect(r)}"
    assert r.queued == 0
  end

  test "the queue sends the next slice, reports it, and chains the rest", %{owner: owner, build: build} do
    rest = contacts(30, "c")
    import_id = Ecto.UUID.generate()
    Invites.put_progress(build.id, %{"id" => import_id, "total" => 55, "sent" => 25, "skipped" => 0, "left" => 30})

    args = %{
      "build_id" => build.id,
      "user_id" => owner.id,
      "import_id" => import_id,
      "contacts" => Enum.map(rest, &%{"email" => &1.email, "name" => &1.name})
    }

    # Oban runs no queues in tests (config/test.exs), so the job is run by
    # hand and the chained one is read off the table.
    assert :ok = InviteQueue.perform(%Oban.Job{args: args})

    assert %{"sent" => 50, "left" => 5} = Invites.import_progress(build.id)

    chained =
      Repo.all(
        from j in "oban_jobs",
          where: j.worker == "Autogenesis.Workers.InviteQueue",
          select: j.args
      )
      |> Enum.filter(&(&1["import_id"] == import_id))

    assert [%{"contacts" => left}] = chained
    assert length(left) == 5
  end
end
