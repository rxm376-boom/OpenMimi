defmodule Autogenesis.LifecycleSweeperBatchTest do
  @moduledoc """
  THE SWEEPER READS ITS SETTINGS PER BATCH (Sep 2026).

  Every 15 minutes, with nobody online, `LifecycleSweeper` used to read each
  event's small Store settings one event at a time — `owner_tz`, `care_swept`,
  `auto_chase`, `arc`, and `lifecycle_fired` two or three times — and loaded
  every undated event touched in 90 days WHOLE, page tree included, only to
  learn it had already been swept today. Several hundred queries a run on a
  dev database, growing with every active event.

  Two things are pinned here, and the second is the one that matters:

    * THE COST — a batch is a fixed number of Store reads however many events
      are in it, and an undated event already swept today is never loaded.
    * THE ANSWERS DID NOT MOVE — the fired set is read once and handed down,
      so a stamp written earlier in the same sweep must survive the write at
      the end of it, and an existing stamp must never be dropped.

  No test here runs `perform/1`: it sweeps the whole table. The three passes
  are public for exactly this.
  """
  use ExUnit.Case

  # UX-AUDIT-2 M1: every send now waits for its slot on the owner's clock
  # (10 AM, 9 AM on the day, noon for the wrap), so a sweep run at the real
  # clock sends nothing before breakfast. The sweep is run at midday UTC –
  # the owner here has no zone and no offset, so that is their midday too.
  defp noon, do: DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Workers.LifecycleSweeper

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "sweepbatch-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    make = fn attrs ->
      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "sweep batch",
          raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
          owner_id: owner.id,
          title: "Sweep batch",
          icon: "🎈"
        })

      case attrs do
        %{lifecycle: lc, param: param} -> {:ok, _} = Sandbox.set_lifecycle(build.id, lc, param)
        _ -> :ok
      end

      build = Sandbox.get_build!(build.id)

      case Map.drop(attrs, [:lifecycle, :param]) do
        empty when map_size(empty) == 0 -> build
        changes -> build |> Ecto.Changeset.change(changes) |> Repo.update!()
      end
    end

    {:ok, owner: owner, make: make}
  end

  # Every build_stores query this process runs while `fun` does, as
  # {sql, params}. Telemetry handlers run in the calling process, so the pid
  # check keeps other tests' queries out.
  defp store_queries(fun) do
    me = self()
    ref = make_ref()
    id = "sweep-batch-#{inspect(ref)}"

    :telemetry.attach(
      id,
      [:autogenesis, :repo, :query],
      fn _event, _measure, meta, _ ->
        if self() == me and meta[:source] == "build_stores" do
          send(me, {ref, meta[:query], meta[:params]})
        end
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    collect(ref, [])
  end

  defp collect(ref, acc) do
    receive do
      {^ref, q, p} -> collect(ref, [{q, p} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp fired_keys(build_id) do
    case Sandbox.Store.get_raw(build_id, "lifecycle_fired", nil) do
      %{"keys" => keys} -> Enum.sort(keys)
      _ -> []
    end
  end

  defp today, do: Date.utc_today()
  defp swept_today(build_id), do: Sandbox.Store.put_quiet(build_id, "care_swept", %{"for" => Date.to_iso8601(today())})

  describe "owner_day/2 — the day math, over the row the batch read" do
    test "an absent or garbage row is UTC, and a real offset moves the day" do
      now = ~U[2026-09-13 23:30:00Z]
      assert LifecycleSweeper.owner_day(nil, now) == ~D[2026-09-13]
      assert LifecycleSweeper.owner_day(%{"minutes" => "60"}, now) == ~D[2026-09-13]
      assert LifecycleSweeper.owner_day(%{"minutes" => 5000}, now) == ~D[2026-09-13]
      assert LifecycleSweeper.owner_day(%{"minutes" => 60}, now) == ~D[2026-09-14]
      assert LifecycleSweeper.owner_day(%{"minutes" => -60}, ~U[2026-09-14 00:30:00Z]) == ~D[2026-09-13]
    end
  end

  describe "the undated pass" do
    # Three since UX-AUDIT-12 M2: the host's own ask times, so a date vote's
    # asks can go at the host's hour; the fired set only for events that set one.
    test "events already swept today cost three reads for the batch and are never loaded", %{make: make} do
      builds = for _ <- 1..4, do: make.(%{})
      Enum.each(builds, &swept_today(&1.id))
      ids = Enum.map(builds, & &1.id)

      queries = store_queries(fn -> LifecycleSweeper.sweep_undated(ids, noon()) end)

      assert length(queries) == 3, "expected one read per key for the batch, got:\n#{inspect(queries, pretty: true)}"
    end

    test "an event not yet swept today still gets swept, beside one that was", %{make: make} do
      done = make.(%{})
      fresh = make.(%{})
      swept_today(done.id)

      LifecycleSweeper.sweep_undated([done.id, fresh.id], noon())

      assert %{"for" => d} = Sandbox.Store.get_raw(fresh.id, "care_swept", nil)
      assert d == Date.to_iso8601(today())
    end
  end

  describe "the dated pass" do
    # Six since UX-AUDIT-11 M2: the home's "Waiting on you" row is read with
    # the batch, so a manager that has stood down can take it off for free.
    # Seven since UX-AUDIT-12 M2: the host's own days and times for Mimi's
    # messages.
    test "a quiet event costs a fixed seven reads for its batch, whatever its size", %{make: make} do
      far = Date.to_iso8601(Date.add(today(), 40))
      builds = for _ <- 1..3, do: make.(%{lifecycle: "dated", param: far})
      Enum.each(builds, &swept_today(&1.id))

      queries = store_queries(fn -> LifecycleSweeper.sweep_dated(builds, noon()) end)

      assert length(queries) == 7, "expected one read per setting for the batch, got:\n#{inspect(queries, pretty: true)}"
    end

    test "a due milestone is stamped AND a stamp already there survives", %{make: make} do
      tomorrow = Date.add(today(), 1)
      build = make.(%{lifecycle: "dated", param: Date.to_iso8601(tomorrow)})
      swept_today(build.id)
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => ["d7:#{tomorrow}"]})

      LifecycleSweeper.sweep_dated([build], noon())

      assert fired_keys(build.id) == Enum.sort(["d7:#{tomorrow}", "d1:#{tomorrow}"])
    end

    test "nothing due writes nothing — the absent row stays absent", %{make: make} do
      build = make.(%{lifecycle: "dated", param: Date.to_iso8601(Date.add(today(), 40))})
      swept_today(build.id)

      LifecycleSweeper.sweep_dated([build], noon())

      assert Sandbox.Store.get_raw(build.id, "lifecycle_fired", nil) == nil
    end

    # Every milestone pushes the hosts their own heads-up (HostNotify, topic
    # "lifecycle"), so the audience line must not reach them too — a host got
    # "That's a wrap on X" credited to themselves and then the same sentence
    # with the brief on it. A co-host is a host; a plain member is audience.
    test "the audience line skips owner and co-hosts, who get only their heads-up", %{make: make} do
      tomorrow = Date.add(today(), 1)
      build = make.(%{lifecycle: "dated", param: Date.to_iso8601(tomorrow)})
      swept_today(build.id)

      register = fn tag ->
        {:ok, u} =
          Autogenesis.Accounts.register_user(%{
            email: "sweep-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
          })

        u
      end

      cohost = register.("cohost")
      member = register.("member")
      Repo.insert!(%Autogenesis.Sandbox.Collaborator{build_id: build.id, user_id: cohost.id, cohost: true})
      Repo.insert!(%Autogenesis.Sandbox.Collaborator{build_id: build.id, user_id: member.id, cohost: false})

      LifecycleSweeper.sweep_dated([build], noon())

      topics = fn uid ->
        import Ecto.Query

        Repo.all(
          from d in "notification_deliveries",
            where: d.build_id == ^build.id and d.user_id == ^uid,
            select: d.topic
        )
        |> Enum.sort()
      end

      assert topics.(build.owner_id) == ["lifecycle"]
      assert topics.(cohost.id) == ["lifecycle"]
      assert topics.(member.id) == ["app"]
    end

    # The switch filtered the whole batch, and this pass is the only door to
    # Care for a dated event — so "countdown off" quietly meant "no manager".
    test "the countdown off still leaves the event managed", %{make: make} do
      soon = Date.add(today(), 3)
      build = make.(%{lifecycle: "dated", param: Date.to_iso8601(soon)})
      Sandbox.Store.put_quiet(build.id, "arc", %{"on" => false})

      LifecycleSweeper.sweep_dated([build], noon())

      assert %{"for" => d} = Sandbox.Store.get_raw(build.id, "care_swept", nil)
      assert d == Date.to_iso8601(today())
    end

    test "a host who turned the arc off hears nothing, read from the batch", %{make: make} do
      tomorrow = Date.add(today(), 1)
      build = make.(%{lifecycle: "dated", param: Date.to_iso8601(tomorrow)})
      swept_today(build.id)
      Sandbox.Store.put_quiet(build.id, "arc", %{"on" => false})

      LifecycleSweeper.sweep_dated([build], noon())

      assert fired_keys(build.id) == []
    end
  end

  describe "the rsvp pass" do
    test "a passed deadline closes and is stamped, keeping the countdown's stamps", %{make: make} do
      yesterday = Date.add(today(), -1)
      build = make.(%{rsvp_deadline: Date.to_iso8601(yesterday)})
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => ["d1:2026-01-01"]})

      LifecycleSweeper.sweep_rsvp([build], noon())

      assert fired_keys(build.id) == Enum.sort(["d1:2026-01-01", "rsvp_close:#{yesterday}"])
      assert Sandbox.get_build!(build.id).rsvp_closed == true
    end
  end
end
