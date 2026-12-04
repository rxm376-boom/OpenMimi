defmodule Autogenesis.SchedulingTest do
  @moduledoc """
  How far along a `tbd` page's scheduling decision is.

  The rule that every test here is really about: **the PEOPLE, not the rows.**
  Both instruments store one row per (person, option) — a DatePoll row per
  date voted for, a grid mark per slot marked — so reading the row count as
  the answer count overcounts, and it overcounts in the FLATTERING direction,
  which is the kind that ships. "Ready to pick" is a claim the host acts on.
  """
  # NOT async, and the ids below carry a wall-clock stamp as well as a unique
  # integer: the Ecto sandbox runs `:auto` in this repo, so rows outlive the
  # run while `System.unique_integer/1` restarts with the VM.
  use ExUnit.Case

  alias Autogenesis.{Scheduling, Sandbox}
  alias Autogenesis.Sandbox.CollectionRecord

  # THE REPO'S CONVENTION FOR ANY TEST THAT TOUCHES THE DATABASE, and the one
  # thing running this file ALONE cannot tell you it is missing: on its own it
  # owns the connection and passes, and inside the suite all thirteen tests
  # fail on sandbox ownership. `rail_payload_test.exs` carries the same block
  # for the same reason.
  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  # ── fixtures ─────────────────────────────────────────────────────────────

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp owner do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{email: "sched-#{unique()}@example.com"})

    user
  end

  # `owner_id`, not `user_id` — an unknown key is silently dropped by the
  # changeset and dies at the Postgres null constraint instead of here.
  defp build_with(ast, lifecycle, param \\ nil) do
    user = owner()

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "when works for everyone",
        raw_code: Jason.encode!(ast),
        title: "Deciding",
        owner_id: user.id
      })

    {:ok, build} = Sandbox.set_lifecycle(build.id, lifecycle, param)
    build
  end

  defp date_poll_ast(collection \\ nil) do
    node = %{"type" => "DatePoll"}
    node = if collection, do: Map.put(node, "collection", collection), else: node
    %{"ui" => %{"type" => "Column", "children" => [node]}}
  end

  defp grid_ast(source, member_field \\ nil) do
    node = %{"type" => "AvailabilityGrid", "data_source" => source, "days" => ["Mon"]}
    node = if member_field, do: Map.put(node, "member_field", member_field), else: node
    %{"ui" => %{"type" => "Column", "children" => [node]}}
  end

  defp bare_ast, do: %{"ui" => %{"type" => "Column", "children" => [%{"type" => "Text"}]}}

  defp put_rows(build, collection, rows) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    Autogenesis.Repo.insert_all(
      CollectionRecord,
      Enum.with_index(rows, fn data, i ->
        %{
          build_id: build.id,
          surface: "internal",
          collection: collection,
          record_id: "r#{i}-#{unique()}",
          data: data,
          inserted_at: now,
          updated_at: now
        }
      end)
    )
  end

  defp answered(build) do
    Scheduling.progress_for_builds([build]) |> Map.get(build.id)
  end

  # ── which instrument ─────────────────────────────────────────────────────

  describe "finding the instrument" do
    test "a DatePoll with no collection prop uses the default name" do
      spec = Scheduling.sources_for(date_poll_ast())
      assert spec.instrument == :date_poll
      assert spec.collections == ["date_votes"]
    end

    test "a DatePoll naming its own collection is read at that name" do
      spec = Scheduling.sources_for(date_poll_ast("when_works"))
      assert spec.collections == ["when_works"]
    end

    test "a grid bound to a $state key is read from state, not a collection" do
      spec = Scheduling.sources_for(grid_ast("$state.marks"))
      assert spec.instrument == :slot_grid
      assert spec.state_keys == ["marks"]
      assert spec.collections == []
    end

    test "a grid bound to a bare name is read as a collection" do
      spec = Scheduling.sources_for(grid_ast("night_marks"))
      assert spec.collections == ["night_marks"]
      assert spec.state_keys == []
    end

    test "a nested state path is read as neither rather than guessed at" do
      spec = Scheduling.sources_for(grid_ast("$state.poll.marks"))
      assert spec.state_keys == []
      assert spec.collections == []
    end

    test "a page carrying neither instrument has no source at all" do
      # NOT the same as "nobody has answered" — this is the state where
      # nobody can, and the card says so.
      assert Scheduling.sources_for(bare_ast()) == nil
    end

    test "the walk reaches nodes nested inside screens" do
      ast = %{
        "screens" => %{
          "home" => %{
            "type" => "Column",
            "children" => [%{"type" => "Card", "children" => [%{"type" => "DatePoll"}]}]
          }
        }
      }

      assert Scheduling.sources_for(ast).instrument == :date_poll
    end
  end

  # ── the count ────────────────────────────────────────────────────────────

  describe "counting a date poll" do
    test "one person voting for three dates is ONE answer" do
      build = build_with(date_poll_ast(), "tbd", "dated")

      put_rows(build, "date_votes", [
        %{"voter_key" => "7:2026-10-01", "date" => "2026-10-01", "name" => "Ana"},
        %{"voter_key" => "7:2026-10-02", "date" => "2026-10-02", "name" => "Ana"},
        %{"voter_key" => "7:2026-10-03", "date" => "2026-10-03", "name" => "Ana"}
      ])

      assert answered(build).answered == 1
    end

    test "three people on one date are THREE answers" do
      build = build_with(date_poll_ast(), "tbd", "dated")

      put_rows(build, "date_votes", [
        %{"voter_key" => "7:2026-10-01", "date" => "2026-10-01"},
        %{"voter_key" => "8:2026-10-01", "date" => "2026-10-01"},
        %{"voter_key" => "guest-abc:2026-10-01", "date" => "2026-10-01"}
      ])

      assert answered(build).answered == 3
    end

    test "a guest voter counts, and is not collapsed with the other guests" do
      # `voter_key` carries the unified member id, so a participant token is
      # as distinct as an account id. Counting `created_by` instead would
      # have folded every guest into one nil.
      build = build_with(date_poll_ast(), "tbd", "dated")

      put_rows(build, "date_votes", [
        %{"voter_key" => "guest-a:2026-10-01"},
        %{"voter_key" => "guest-b:2026-10-01"}
      ])

      assert answered(build).answered == 2
    end

    test "rows in a DIFFERENT collection are not counted" do
      build = build_with(date_poll_ast("when_works"), "tbd", "dated")

      put_rows(build, "date_votes", [%{"voter_key" => "7:2026-10-01"}])

      assert answered(build).answered == 0
    end

    test "no rows is zero, and the instrument is still found" do
      build = build_with(date_poll_ast(), "tbd", "dated")
      progress = answered(build)

      assert progress.answered == 0
      assert progress.instrument == :date_poll
    end
  end

  describe "counting an availability grid" do
    test "one person marking four nights is ONE answer" do
      build = build_with(grid_ast("$state.marks"), "tbd", "recurring")

      Sandbox.Store.put(build.id, "app_state", %{
        "marks" => [
          %{"slot" => "Mon", "member" => "7", "name" => "Ana"},
          %{"slot" => "Tue", "member" => "7", "name" => "Ana"},
          %{"slot" => "Wed", "member" => "7", "name" => "Ana"},
          %{"slot" => "Thu", "member" => "7", "name" => "Ana"}
        ]
      })

      assert answered(build).answered == 1
    end

    test "marks in state are counted per person across slots" do
      build = build_with(grid_ast("$state.marks"), "tbd", "recurring")

      Sandbox.Store.put(build.id, "app_state", %{
        "marks" => [
          %{"slot" => "Mon", "member" => "7"},
          %{"slot" => "Mon", "member" => "8"},
          %{"slot" => "Tue", "member" => "8"},
          %{"slot" => "Wed", "member" => "9"}
        ]
      })

      assert answered(build).answered == 3
    end

    test "a declared member_field is honoured over the default" do
      build = build_with(grid_ast("$state.marks", "who"), "tbd", "recurring")

      Sandbox.Store.put(build.id, "app_state", %{
        "marks" => [%{"slot" => "Mon", "who" => "7"}, %{"slot" => "Tue", "who" => "8"}]
      })

      assert answered(build).answered == 2
    end

    test "an empty state array is zero, not a missing instrument" do
      build = build_with(grid_ast("$state.marks"), "tbd", "recurring")
      Sandbox.Store.put(build.id, "app_state", %{"marks" => []})

      progress = answered(build)
      assert progress.answered == 0
      assert progress.instrument == :slot_grid
    end
  end

  # ── what the rail asks for ───────────────────────────────────────────────

  describe "what reaches the rail" do
    test "an event that is not deciding anything is ABSENT, never zeroed" do
      # A zero would be a claim about a question nobody asked, and the card
      # would have to tell it apart from "nobody has answered yet".
      build = build_with(date_poll_ast(), "dated", "2026-10-01")
      assert Scheduling.progress_for_builds([build]) == %{}
    end

    test "a tbd page with no instrument reports nil rather than nothing" do
      # The DIFFERENCE that earns the "Nothing to answer yet" line: the event
      # IS deciding, and there is no way to answer.
      build = build_with(bare_ast(), "tbd", "dated")
      progress = answered(build)

      assert progress.instrument == nil
      assert progress.answered == 0
    end

    test "several deciding events are answered in ONE pass" do
      # The batching claim, stated as behaviour: two builds, two different
      # instruments, two different storage shapes, one call.
      poll = build_with(date_poll_ast(), "tbd", "dated")
      grid = build_with(grid_ast("$state.marks"), "tbd", "recurring")
      other = build_with(bare_ast(), "dated")

      put_rows(poll, "date_votes", [%{"voter_key" => "1:2026-10-01"}])
      Sandbox.Store.put(grid.id, "app_state", %{"marks" => [%{"member" => "2"}]})

      out = Scheduling.progress_for_builds([poll, grid, other])

      assert map_size(out) == 2
      assert out[poll.id] == %{instrument: :date_poll, answered: 1}
      assert out[grid.id] == %{instrument: :slot_grid, answered: 1}
      refute Map.has_key?(out, other.id)
    end

    test "an empty list and a list with no deciders both cost nothing" do
      assert Scheduling.progress_for_builds([]) == %{}
      assert Scheduling.progress_for_builds([build_with(bare_ast(), "dated")]) == %{}
    end
  end
end
