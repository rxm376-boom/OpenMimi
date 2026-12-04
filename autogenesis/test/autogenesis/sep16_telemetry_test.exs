defmodule Autogenesis.Sep16TelemetryTest do
  @moduledoc """
  The Sep 16 passes (TIME-SHAPE-PLAN, MODERATION-PLAN) leave rows in
  `funnel_events`: which door a fact change came through, what a shape change
  did, clones with who came along, and that a report's email went.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Accounts, BuildMessages, EditFacts, FactChange, Funnel, Moderation, Participants, Repo, Reuse, Sandbox}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Accounts.register_user(%{email: "tele-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: @ast, owner_id: owner.id, title: "Dinner"})
    %{owner: owner, build: build}
  end

  defp rows(build_id, event) do
    Repo.all(
      from e in "funnel_events",
        where: e.build_id == ^build_id and e.event == ^event,
        select: e.props
    )
  end

  test "every new event name is in the closed vocabulary" do
    for e <- ~w(fact_change_offered fact_change_applied fact_change_refused fact_changes_staged
                fact_changes_published shape_changed version_restored member_removed member_unbanned
                ban_refused chat_message_deleted chat_message_reported chat_report_resolved dm_deleted
                dm_reported photo_hidden photo_shown report_emailed) do
      assert e in Funnel.events()
    end
  end

  test "a fact change records its door, keys and never a value", %{owner: owner, build: build} do
    day = Date.utc_today() |> Date.add(-2) |> Date.to_iso8601()
    {:ok, b} = Sandbox.set_lifecycle(build.id, "dated", day)

    {:ok, change} = FactChange.normalize(b, %{"shape" => %{"to" => "recurring", "cadence" => "weekly:mon"}, "capacity" => 12})
    {:ok, _, _} = FactChange.apply(b, change, owner.id, door: "ask_mimi")

    assert [applied] = rows(b.id, "fact_change_applied")
    assert applied["door"] == "ask_mimi"
    assert applied["keys"] == "capacity,shape"
    assert applied["shape_to"] == "recurring"
    assert applied["round_closed"] == true
    refute Enum.any?(Map.values(applied), &(&1 == 12 or &1 == day))

    assert [shape] = rows(b.id, "shape_changed")
    assert %{"from" => "dated", "to" => "recurring", "kind" => "in_place", "round_closed" => true} = shape
  end

  test "the edit box's outcomes are tracked with door edit_box", %{build: build} do
    {:ok, b} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(5) |> Date.to_iso8601())

    EditFacts.handle(b, %{"capacity" => "20"}, draft: false)
    assert [%{"door" => "edit_box", "keys" => "capacity"}] = rows(b.id, "fact_change_offered")

    EditFacts.handle(b, %{"start_time" => "7pm"}, draft: false)
    assert [%{"door" => "edit_box", "code" => "invalid", "step" => "intake"}] = rows(b.id, "fact_change_refused")
  end

  test "run it again records who came along and the shapes", %{owner: owner, build: build} do
    {:ok, b} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-3) |> Date.to_iso8601())
    {:ok, copy, _} = Reuse.fork_with(b, owner.id, %{"people" => "none", "lifecycle" => "tbd", "door" => "desk"})

    assert [props] = rows(copy.id, "build_cloned")
    assert %{"source" => "run_it_again", "door" => "desk", "people" => "none", "shape_from" => "dated", "shape_to" => "tbd", "source_over" => true} = props
  end

  test "a report's email is tracked", %{owner: owner, build: build} do
    guest = "guest:" <> Ecto.UUID.generate()
    {:ok, _} = Participants.upsert(build.id, guest, %{"name" => "Sam"})
    {:ok, msg} = BuildMessages.create(build.id, owner.id, "hi")
    {:ok, _, :new} = Moderation.report_message(build.id, msg, {:participant, guest}, reason: "spam", host_authored: true)

    assert [%{"kind" => "chat_message", "sent" => true, "reason" => "spam"}] = rows(build.id, "report_emailed")
  end

  test "a details save counts only the fact fields", %{owner: owner, build: build} do
    {:ok, updated} = Sandbox.set_event_details(build.id, %{"capacity" => 8, "photo_approval" => true})
    AutogenesisWeb.BuildChannel.Hosting.track_details_save(build, updated, owner.id, "settings_form")

    assert [%{"door" => "settings_form", "keys" => "capacity"}] = rows(build.id, "fact_change_applied")
  end
end
