defmodule Autogenesis.StateDueTest do
  @moduledoc """
  `due` OVER A $state ARRAY (Sep 2026).

  Reminding people is the manager's whole job, and until now the only place a
  `due` trigger could read from was a durable COLLECTION. A template clone does
  not seed collections — a template's rows are baked into `state` — so no
  template could ever ship a working reminder, however plainly the doctrine
  taught `due`. Both halves were in the prompt; nothing joined them, and the
  corpus quietly taught that reminders are something other people's events have.

  Three seams, and each one was a way for the feature to be silently dead:

    * INDEXING — `sync_reminders_from_ast` has to recognise the `source` form
      and keep the addressing grammar to ONE spelling (a bare top-level state
      key, the same one derived_keys use).
    * VALIDATION — a `source` that names nothing, or a field no row carries,
      must be caught at build time, since a dead trigger looks exactly like a
      live one.
    * READING — the sweeper has to read the rows the way the PAGE reads them:
      the AST seed backs a build nobody has opened yet, seed dates are macros
      until something expands them, and a `due` over "the jobs still to do" is
      a DERIVED key, which is computed and never stored.
  """
  use ExUnit.Case

  alias Autogenesis.{Builds, Repo, Sandbox, TriggerFieldValidator}
  alias Autogenesis.Workers.ReminderSweeper

  defp soon(hours), do: DateTime.utc_now() |> DateTime.add(hours * 3600, :second) |> DateTime.to_iso8601()

  defp entries(build_id) do
    case Sandbox.Store.get_raw(build_id, "reminders", %{"entries" => []}) do
      %{"entries" => list} when is_list(list) -> list
      _ -> []
    end
  end

  defp fired_keys(build_id) do
    case Sandbox.Store.get_raw(build_id, "reminder_fired", %{"keys" => []}) do
      %{"keys" => keys} when is_list(keys) -> keys
      _ -> []
    end
  end

  # A leaving-do in miniature: jobs baked into state, a derived "still to do",
  # and one reminder over it.
  defp ast(overrides \\ %{}) do
    Map.merge(
      %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "state" => %{
          "jobs" => [
            %{"id" => "j1", "title" => "Book the back room", "due" => soon(4), "done" => true, "claimed_by" => ""},
            %{"id" => "j2", "title" => "Sort the cake", "due" => soon(6), "done" => false, "claimed_by" => ""},
            %{"id" => "j3", "title" => "Buy the present", "due" => soon(24 * 9), "done" => false, "claimed_by" => ""}
          ]
        },
        "derived_keys" => %{
          "to_do" => %{
            "from" => "array_filter",
            "source" => "jobs",
            "op" => "eq",
            "match_key" => "done",
            "match_value" => false
          }
        },
        "actions" => %{},
        "triggers" => [
          %{
            "due" => %{"source" => "to_do", "field" => "due", "within_minutes" => 1440},
            "do" => [
              %{"type" => "notify", "to" => "$action_payload.claimed_by", "message" => "\"$action_payload.title\" is due tomorrow."}
            ]
          }
        ]
      },
      overrides
    )
  end

  # ── the build-time check (pure) ────────────────────────────────────────

  describe "TriggerFieldValidator — a dead trigger looks exactly like a live one" do
    test "a source naming a seeded array, watching a field its rows carry, passes" do
      assert :ok = TriggerFieldValidator.validate(ast())
    end

    test "a field no row carries is caught, and the message says where it looked" do
      bad = put_in(ast(), ["triggers"], [
        %{"due" => %{"source" => "jobs", "field" => "deadline"}, "do" => [%{"type" => "notify", "to" => "x", "message" => "y"}]}
      ])

      assert {:error, [msg]} = TriggerFieldValidator.validate(bad)
      assert msg =~ "'deadline'"
      assert msg =~ "'jobs'"
      # the noun changes with the form: a state array is not a collection
      assert msg =~ "state array" or msg =~ "known fields"
    end

    test "a source that names nothing at all is caught" do
      bad = put_in(ast(), ["triggers"], [
        %{"due" => %{"source" => "chores", "field" => "due"}, "do" => [%{"type" => "notify", "to" => "x", "message" => "y"}]}
      ])

      assert {:error, [msg]} = TriggerFieldValidator.validate(bad)
      assert msg =~ "state array 'chores'"
    end

    test "a derived key is a legitimate source (the whole point: 'the ones still to do')" do
      assert :ok = TriggerFieldValidator.validate(ast())
      # to_do is not seeded state — it is only reachable because known/1 counts
      # derived_keys as defined names.
      refute Map.has_key?(ast()["state"], "to_do")
    end
  end

  # ── indexing + the sweep (DB) ──────────────────────────────────────────

  describe "the index and the sweep" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "statedue-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      make = fn tree ->
        {:ok, build} =
          Sandbox.create_build(%{
            prompt: "leaving do",
            raw_code: Jason.encode!(tree),
            owner_id: owner.id,
            title: "Leaving do",
            icon: "🎈"
          })

        build
      end

      {:ok, owner: owner, make: make}
    end

    test "a $state source is indexed under 'source', not 'collection'", %{make: make} do
      build = make.(ast())
      :ok = Builds.sync_schedules(build.id, build.raw_code)

      assert [entry] = entries(build.id)
      assert entry["source"] == "to_do"
      assert entry["field"] == "due"
      assert entry["within_minutes"] == 1440
      refute Map.has_key?(entry, "collection")
    end

    test "ONE addressing grammar: a path or a $local spelling is not indexed", %{make: make} do
      for spelling <- ["$state.jobs.0", "jobs.due", "$local.draft", "  "] do
        tree =
          put_in(ast(), ["triggers"], [
            %{"due" => %{"source" => spelling, "field" => "due"}, "do" => [%{"type" => "notify", "to" => "x", "message" => "y"}]}
          ])

        build = make.(tree)
        :ok = Builds.sync_schedules(build.id, build.raw_code)
        assert entries(build.id) == [], "#{inspect(spelling)} must not index"
      end
    end

    test "'$state.' is tolerated as a prefix, since the doctrine writes state keys both ways", %{make: make} do
      tree =
        put_in(ast(), ["triggers"], [
          %{"due" => %{"source" => "$state.jobs", "field" => "due"}, "do" => [%{"type" => "notify", "to" => "x", "message" => "y"}]}
        ])

      build = make.(tree)
      :ok = Builds.sync_schedules(build.id, build.raw_code)
      assert [%{"source" => "jobs"}] = entries(build.id)
    end

    test "collection wins when both are given (the older spelling, and the one AutomationRouter writes)", %{make: make} do
      tree =
        put_in(ast(), ["triggers"], [
          %{
            "due" => %{"collection" => "tasks", "source" => "jobs", "field" => "due"},
            "do" => [%{"type" => "notify", "to" => "x", "message" => "y"}]
          }
        ])

      build = make.(tree)
      :ok = Builds.sync_schedules(build.id, build.raw_code)
      assert [entry] = entries(build.id)
      assert entry["collection"] == "tasks"
      refute Map.has_key?(entry, "source")
    end

    # THE ONE THAT MATTERS. Every step here was a way to read [] and call it
    # "nothing due": no app_state row on a fresh clone, macros in the baked
    # dates, and a derived key that is computed rather than stored.
    test "the sweep fires from a build nobody has opened, over a DERIVED key", %{make: make} do
      build = make.(ast())
      :ok = Builds.sync_schedules(build.id, build.raw_code)

      # nothing has written state — the rows exist only in the AST
      assert Sandbox.Store.get_raw(build.id, "app_state", nil) in [nil, %{}]

      assert :ok = ReminderSweeper.perform(%Oban.Job{args: %{}})

      fired = fired_keys(build.id)

      # j2 is due in 6h and not done. j1 is due sooner but DONE — the derivation
      # is what keeps it off the list, and firing it would nag someone about a
      # job they already finished. j3 is nine days out.
      assert "0:j2" in fired
      refute "0:j1" in fired
      refute "0:j3" in fired
    end

    # Walk, Journey 35: the Meal Train's nights are wall-clock times with no
    # zone ("2026-10-07T18:00:00"); the sweep read none of them, so nobody was
    # ever told "Tomorrow is your night to cook".
    test "a time with no zone is read on the organizer's clock", %{make: make} do
      naive = fn hours ->
        DateTime.utc_now() |> DateTime.add(hours * 3600, :second) |> DateTime.to_naive() |> NaiveDateTime.truncate(:second) |> NaiveDateTime.to_iso8601()
      end

      tree =
        put_in(ast(), ["state", "jobs"], [
          %{"id" => "n1", "title" => "Wed dinner", "due" => naive.(20), "done" => false, "claimed_by" => ""},
          %{"id" => "n2", "title" => "Sat dinner", "due" => naive.(24 * 5), "done" => false, "claimed_by" => ""}
        ])

      build = make.(tree)
      :ok = Builds.sync_schedules(build.id, build.raw_code)
      assert :ok = ReminderSweeper.perform(%Oban.Job{args: %{}})

      assert "0:n1" in fired_keys(build.id)
      refute "0:n2" in fired_keys(build.id)
    end

    # The review: the organizer's clock, not UTC. Five hours behind, a night
    # written as 21 hours from now (UTC digits) is really 26 away – outside
    # the day's window – and one written 17 hours out is 22 away.
    test "a time with no zone moves with the organizer's offset", %{make: make} do
      naive = fn hours ->
        DateTime.utc_now() |> DateTime.add(hours * 3600, :second) |> DateTime.to_naive() |> NaiveDateTime.truncate(:second) |> NaiveDateTime.to_iso8601()
      end

      tree =
        put_in(ast(), ["state", "jobs"], [
          %{"id" => "far", "title" => "Wed dinner", "due" => naive.(21), "done" => false, "claimed_by" => ""},
          %{"id" => "near", "title" => "Tue dinner", "due" => naive.(17), "done" => false, "claimed_by" => ""}
        ])

      build = make.(tree)
      Sandbox.Store.put_quiet(build.id, "owner_tz", %{"minutes" => -300})
      :ok = Builds.sync_schedules(build.id, build.raw_code)
      assert :ok = ReminderSweeper.perform(%Oban.Job{args: %{}})

      assert "0:near" in fired_keys(build.id)
      refute "0:far" in fired_keys(build.id)
    end

    test "a second sweep does not re-nag", %{make: make} do
      build = make.(ast())
      :ok = Builds.sync_schedules(build.id, build.raw_code)

      assert :ok = ReminderSweeper.perform(%Oban.Job{args: %{}})
      before = Enum.sort(fired_keys(build.id))
      assert before != []
      assert :ok = ReminderSweeper.perform(%Oban.Job{args: %{}})
      assert Enum.sort(fired_keys(build.id)) == before
    end
  end

  # ── the corpus actually ships one ──────────────────────────────────────

  describe "the exemplar" do
    test "leaving-do declares a due over its baked jobs, and it is well-formed" do
      tpl = Autogenesis.Templates.get_by_slug("leaving-do")
      assert tpl, "leaving-do must be in the corpus"
      tree = tpl["ast"]

      assert [%{"due" => %{"source" => src, "field" => field}, "do" => [_ | _]}] = tree["triggers"]
      assert is_map(tree["derived_keys"][src]), "the source must resolve to a derived key or seeded array"
      assert Enum.all?(tree["state"]["jobs"], &Map.has_key?(&1, field)),
             "every baked row must carry the watched field"
      assert Enum.all?(tree["state"]["jobs"], &Map.has_key?(&1, "id")),
             "a row with no id can never be deduped, so it is never fired"

      assert :ok = TriggerFieldValidator.validate(tree)
    end
  end
end
