defmodule Autogenesis.HomeNeedsTest do
  @moduledoc """
  HOME NEEDS (owner, Sep 27 2026): the home's Waiting on you is one row per
  thing, with the desk's own "Not now"; Coming up lists the next sends across
  events; an event's missing setup and "nobody invited" ride its own card.

  Pinned against the database: what the saved copy keeps, what the home is
  never shown (a page-part suggestion, a stopped or past send), and that the
  home's ✕ is the desk's act – the same `Care` record, host-gated.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Care, EventBrief, OpenDecisions, Repo, Sandbox}

  @raw ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = account("home-needs")
    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: @raw, owner_id: owner.id, title: "Party", icon: "🎉"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(6) |> Date.to_iso8601())
    %{build: Sandbox.get_build!(build.id), owner: owner}
  end

  defp account(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp at(seconds), do: DateTime.utc_now() |> DateTime.add(seconds, :second) |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp needs do
    [
      %{"id" => "share", "title" => "Nobody's been invited yet", "action" => %{"kind" => "share"}},
      %{"id" => "details", "title" => "No time yet", "action" => %{"kind" => "details"}},
      %{"id" => "maybes:5", "title" => "4 maybes – ask them to decide?", "action" => %{"kind" => "nudge"}, "family" => "maybes", "severity" => "attention"},
      %{"id" => "shape:asks", "title" => "Stop asking about food at RSVP?", "action" => %{"kind" => "act"}, "family" => "shape", "severity" => "info"},
      # No action: not a thing to decide, never saved.
      %{"id" => "note", "title" => "Looking good"}
    ]
  end

  defp coming do
    %{
      "dated" => [
        %{"key" => "send:102", "title" => "Bring the folding chairs", "at" => at(3600), "state" => "planned", "kind" => "scheduled"},
        %{"key" => "concern:x", "title" => "Stopped one", "at" => at(7200), "state" => "stopped", "kind" => "held"}
      ]
    }
  end

  test "the saved copy is the whole desk; the home gets gaps apart and no page parts", %{build: build, owner: owner} do
    OpenDecisions.remember_desk(build.id, needs(), coming())

    # The count is still the desk's own (Preview's "nothing else needs you").
    assert OpenDecisions.count(build.id) == 4

    assert [row] = OpenDecisions.for_user(owner.id)
    assert row["build_id"] == build.id
    assert [%{"id" => "maybes:5", "family" => "maybes", "severity" => "attention"}] = row["items"]
    assert [%{"id" => "details", "title" => "No time yet"}] = row["gaps"]
    # Nobody invited: a link handed round a group chat is an invite the
    # platform never sees, so the home never says it – not as a gap, not as
    # a row.
    refute Enum.any?(row["items"] ++ row["gaps"], &(&1["id"] == "share"))
    # Only what is still planned is coming.
    assert [%{"key" => "send:102", "title" => "Bring the folding chairs"}] = row["coming"]
  end

  test "date announcements cannot use up the home slots; host messages and slot reminders keep theirs", %{build: build, owner: owner} do
    row = fn key, title -> %{"key" => key, "at" => at(3600), "state" => "planned", "kind" => "scheduled", "title" => title} end
    dates = for day <- ~w(d7 d1 d0 wrap d1), do: row.("arc:#{day}:2026-12-05", "Calendar announcement")
    later = [
      row.("soon:2026-12-05T09:00:00", "Your volunteer shift starts soon"),
      row.("send:74", "Bring a folding chair"),
      Map.merge(row.("arc:d1:2026-12-20", "Taco Night is tomorrow"), %{"edited" => true, "words" => "Bring the tortillas"})
    ]
    OpenDecisions.remember_desk(build.id, [], %{"dated" => dates ++ later})
    assert [%{"coming" => coming}] = OpenDecisions.for_user(owner.id)
    assert Enum.map(coming, & &1["title"]) == ["Your volunteer shift starts soon", "Bring a folding chair", "Bring the tortillas"]
  end

  test "existing desk snapshots show Secret Santa shopping but omit the automatic countdown on the home", %{build: plain, owner: owner} do
    template = Autogenesis.Templates.get_by_slug("gift-exchange")
    {:ok, gift} = Sandbox.clone_template_to_build(template, owner.id, %{}, title: "Secret Santa")
    Autogenesis.TemplateExtras.carry(template, gift.id)
    today = Date.utc_today()
    for {build, day} <- [{gift, 10}, {plain, 2}] do
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(today, day)))
      # The snapshot on a browser refresh can predate the home-specific filter.
      Sandbox.Store.put_quiet(build.id, "needs_cache", %{"items" => [], "coming" => [
        %{"key" => "arc:d1:2026-12-05", "at" => at(3600), "title" => "Event is tomorrow", "kind" => "scheduled"}
      ]})
    end
    visible = for event <- OpenDecisions.for_user(owner.id), line <- event["coming"], do: {event["build_id"], line["title"]}
    assert {gift.id, "Shop for your match"} in visible
    assert {gift.id, "Wrap your gift"} in visible
    refute Enum.any?(visible, fn {id, _} -> id == plain.id end)
    # Saving the desk again gives the same home result.
    for build <- [gift, plain], do: AutogenesisWeb.BuildChannel.Mimi.refresh_needs(Sandbox.get_build!(build.id), today)
    after_refresh = for event <- OpenDecisions.for_user(owner.id), line <- event["coming"], do: {event["build_id"], line["title"]}
    assert Enum.sort(after_refresh) == Enum.sort(visible)
  end

  test "an explicit host message takes precedence over the template's task label", %{owner: owner} do
    template = Autogenesis.Templates.get_by_slug("gift-exchange")
    {:ok, build} = Sandbox.clone_template_to_build(template, owner.id)
    Autogenesis.TemplateExtras.carry(template, build.id)
    {:ok, _} = Autogenesis.Words.set(build, "arc.d7", "Bring a wrapped book to {title}")
    today = Date.utc_today()
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(today, 10)))
    AutogenesisWeb.BuildChannel.Mimi.refresh_needs(Sandbox.get_build!(build.id), today)
    assert [%{"coming" => rows}] = OpenDecisions.for_user(owner.id)
    titles = Enum.map(rows, & &1["title"])
    assert "Bring a wrapped book to Gift Exchange" in titles
    refute "Shop for your match" in titles
  end

  test "the home takes what asks, not every row with a button", %{build: build, owner: owner} do
    # Sep 29 2026: "Meeting 3 · Change" and "Nothing logged yet · Message"
    # sat on the home as things to decide because they carried a button.
    rows = [
      %{"id" => "rounds", "title" => "Meeting 3", "action" => %{"kind" => "details"}, "urgent" => false},
      %{"id" => "capacity", "title" => "12 going · 3 spots left", "action" => %{"kind" => "close_rsvp"}, "urgent" => false},
      %{"id" => "chase", "title" => "4 haven't answered", "action" => %{"kind" => "nudge"}, "urgent" => true},
      # The event happening right now (owner, Sep 29 2026).
      %{"id" => "check_in", "title" => "Check people in", "action" => %{"kind" => "check_in"}, "urgent" => false},
      %{"id" => "maybes:5", "title" => "4 maybes – ask them to decide?", "action" => %{"kind" => "nudge"}, "family" => "maybes", "severity" => "attention", "urgent" => false}
    ]

    OpenDecisions.remember_desk(build.id, rows, coming())
    assert OpenDecisions.count(build.id) == 5

    assert [row] = OpenDecisions.for_user(owner.id)
    assert Enum.map(row["items"], & &1["id"]) == ["chase", "check_in", "maybes:5"]
  end

  test "a send whose time has passed is no longer coming", %{build: build, owner: owner} do
    OpenDecisions.remember(build.id, 0, nil, nil, [], [%{"key" => "arc:d1", "title" => "Gone", "at" => at(-60)}])
    assert OpenDecisions.for_user(owner.id) == []
  end

  test "the desk writes the list the home reads", %{build: build, owner: owner} do
    today = Date.utc_today()
    desk = EventBrief.desk(build.id, today: today, viewer: owner.id)
    facts = EventBrief.build(build.id, today: today, viewer: owner.id)
    running = Autogenesis.Running.list_json(build, owner.id)
    AutogenesisWeb.BuildChannel.Mimi.desk_parts(build, desk, facts, running, owner.id)

    # Saved whole – the desk's own "Send the link" row included – and the
    # home still leaves that one out.
    saved = Sandbox.Store.get_raw(build.id, "needs_cache", nil)
    assert Enum.any?(saved["items"], &(&1["id"] == "share"))

    for row <- OpenDecisions.for_user(owner.id) do
      refute Enum.any?(row["items"] ++ row["gaps"], &(&1["id"] == "share"))
    end
  end

  describe "Not now from the home" do
    setup %{owner: owner} do
      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{owner.id}", %{})

      %{socket: socket}
    end

    test "is the desk's own put-down, and its Undo picks it back up", %{build: build, socket: socket} do
      OpenDecisions.remember_desk(build.id, needs(), coming())

      ref = push(socket, "home_put_down", %{"build_id" => build.id, "id" => "maybes:5", "severity" => "attention", "family" => "maybes"})
      assert_reply ref, :ok, %{"open_decisions" => open}, 5_000

      # The same record the desk's ✕ writes, at the row's severity.
      assert Map.has_key?(Care.dismissed(build.id), "maybes:5")
      refute Enum.any?(open, fn e -> Enum.any?(e["items"], &(&1["id"] == "maybes:5")) end)

      ref = push(socket, "home_pick_up", %{"build_id" => build.id, "id" => "maybes:5"})
      assert_reply ref, :ok, %{"open_decisions" => _}, 10_000
      refute Map.has_key?(Care.dismissed(build.id), "maybes:5")
    end

    test "only a host can put a row down", %{build: build} do
      stranger = account("home-needs-stranger")

      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{stranger.id}", %{user_id: stranger.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{stranger.id}", %{})

      ref = push(socket, "home_put_down", %{"build_id" => build.id, "id" => "maybes:5"})
      assert_reply ref, :error, %{code: "forbidden"}, 5_000
      assert Care.dismissed(build.id) == %{}
    end
  end
end
