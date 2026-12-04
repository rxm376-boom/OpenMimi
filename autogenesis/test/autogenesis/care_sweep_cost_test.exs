defmodule Autogenesis.CareSweepCostTest do
  @moduledoc """
  THE DAILY CARE SWEEP READS EACH ROW ONCE (Sep 2026).

  `Care.sweep/2` composes the brief, the watchers, the phase rule, the
  dismissals and the manager's settings — each a module that reads what it
  needs for itself. Run once per event per day from the LifecycleSweeper, that
  meant the build row (page tree included) five times, the guest list three
  times and the roster twice: 42 queries for an EMPTY event (32 after), and
  more for a real one, once per event per day across the platform.

  The READ half now runs under an `Autogenesis.ReadScope` primed with the row
  the sweeper already holds. The ACT half runs after the scope has closed, so
  a verb or a page change never reads a snapshot its own writes cannot reach.

  Pinned here: the cost (no builds read at all, no Store key read twice), and
  that the answers did not move (the day is still stamped).
  """
  use ExUnit.Case

  alias Autogenesis.{Care, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "carecost-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "care cost",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Care cost",
        icon: "🎈"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), 3)))

    {:ok, build: Sandbox.get_build!(build.id)}
  end

  # Every query this process runs while `fun` does, as {source, sql, params}.
  defp queries(fun) do
    me = self()
    ref = make_ref()
    id = "care-cost-#{inspect(ref)}"

    :telemetry.attach(
      id,
      [:autogenesis, :repo, :query],
      fn _event, _measure, meta, _ ->
        if self() == me, do: send(me, {ref, meta[:source], meta[:query], meta[:params]})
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
      {^ref, s, q, p} -> collect(ref, [{s, q, p} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "the build row is never re-read and no Store key is read twice", %{build: build} do
    today = Date.utc_today()
    all = queries(fn -> Care.sweep(build, today) end)

    # THE READ HALF — everything before Care first tells anybody anything. The
    # act half runs outside the scope on purpose (it must see its own writes),
    # and sending reads what it needs, like the event's name for an email.
    # ASSISTANT-BLUEPRINT §3.8 (Sep 21 2026): the digest is no longer pushed
    # from here – it is left for the host's one morning brief
    # (`Workers.HostBrief`) – so the read half ends at that write instead.
    qs =
      Enum.take_while(all, fn {s, q, params} ->
        not ((s == "notification_deliveries" and q =~ ~r/^INSERT/) or
               (s == "build_stores" and q =~ ~r/^(INSERT|UPDATE)/ and inspect(params) =~ "digest_pending"))
      end)

    builds = Enum.filter(qs, fn {s, q, _} -> s == "builds" and q =~ ~r/^SELECT/ end)
    assert builds == [], "the sweeper hands Care the row; got:\n#{inspect(builds, pretty: true)}"

    store_reads =
      qs
      |> Enum.filter(fn {s, q, _} -> s == "build_stores" and q =~ ~r/^SELECT/ end)
      |> Enum.map(fn {_, _, params} -> params end)

    dupes = store_reads |> Enum.frequencies() |> Enum.filter(fn {_, n} -> n > 1 end)
    assert dupes == [], "Store rows read more than once:\n#{inspect(dupes, pretty: true)}"

    for src <- ["participants", "rsvps"] do
      n = Enum.count(qs, fn {s, q, _} -> s == src and q =~ ~r/^SELECT/ end)
      assert n <= 1, "#{src} read #{n} times"
    end

    assert length(qs) < length(all), "expected the sweep to reach the act half (a told concern)"
    assert Care.swept_on?(Sandbox.Store.get_raw(build.id, "care_swept", nil), today)
  end

  # WALK-LOG journey 3: Mimi's hello has nothing for the host to do, and the
  # morning brief counted it as a thing that needed them.
  test "the digest keeps a note apart from what needs the host", %{build: build} do
    Care.sweep(build, Date.utc_today())
    pending = Sandbox.Store.get_raw(build.id, "digest_pending", %{})

    assert Enum.any?(pending["notes"] || [], &(&1 =~ "I'll help")), inspect(pending)
    refute Enum.any?(pending["titles"] || [], &(&1 =~ "I'll help")), inspect(pending)
  end
end
