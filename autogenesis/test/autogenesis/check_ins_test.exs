defmodule Autogenesis.CheckInsTest do
  @moduledoc """
  CHECK-IN (Sep 17 2026) — a host's own record of who arrived. Optional, off
  by default, never a gate.

  End to end against the database, through the real channel handlers: the
  code a guest is shown, what a scan does twice, walk-ins and party sizes, who
  may do any of it, and the one thing it changes elsewhere — the memory's
  "who came" gains the arrivals, and never loses anybody who said going
  (UX-AUDIT-6: check-in only adds).
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{CheckIns, Repo, Rsvps, Sandbox}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Components

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    %{owner: user("host"), guest: user("guest"), other: user("other")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "checkin-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp key(u), do: to_string(u.id)

  defp event(owner, opts \\ []) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "A launch party",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "Launch Party"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.to_iso8601())

    if Keyword.get(opts, :on, true),
      do: {:ok, _} = Sandbox.set_event_details(build.id, %{"check_in" => true, "capacity" => 40})

    Sandbox.get_build!(build.id)
  end

  defp going(build, u, plus_ones \\ 0) do
    :ok = Sandbox.add_member(build, u.id, "invite")
    {:ok, _} = Rsvps.set(build.id, key(u), %{"status" => "going", "plus_ones" => plus_ones})
  end

  defp socket(build, u), do: %Phoenix.Socket{assigns: %{user_id: u && u.id, build_id: build.id}}
  defp reply({:reply, {status, body}, _}), do: {status, body}
  defp call(event, params, build, u), do: reply(BuildChannel.handle_in(event, params, socket(build, u)))

  describe "the code" do
    test "is stable, per person, per event, and reads back from a scan or a keyboard", %{owner: owner, guest: guest, other: other} do
      a = event(owner)
      b = event(owner)

      code = CheckIns.code_for(a.id, key(guest))
      assert code =~ ~r/^[0-9A-HJKMNP-TV-Z]{8}$/
      assert CheckIns.code_for(a.id, key(guest)) == code
      refute CheckIns.code_for(a.id, key(other)) == code
      refute CheckIns.code_for(b.id, key(guest)) == code

      assert {:ok, ^code} = CheckIns.parse(CheckIns.qr_payload(a.id, key(guest)), a.id)
      assert {:error, :other_event} = CheckIns.parse(CheckIns.qr_payload(b.id, key(guest)), a.id)

      typed = code |> CheckIns.display() |> String.downcase()
      assert {:ok, ^code} = CheckIns.parse(" #{typed} ", a.id)
      assert {:error, :unreadable} = CheckIns.parse("hello", a.id)
    end

    test "a guest sees their own code on their RSVP only while check-in is on", %{owner: owner, guest: guest} do
      build = event(owner)
      going(build, guest)

      mine = Components.rsvp_payload(build, guest.id)["check_in"]
      assert mine["on"] == true
      assert mine["qr"] == CheckIns.qr_payload(build.id, key(guest))
      assert mine["code"] == CheckIns.display(CheckIns.code_for(build.id, key(guest)))
      assert mine["checked_in_at"] == nil

      off = event(owner, on: false)
      assert Components.rsvp_payload(off, guest.id)["check_in"] == nil
    end
  end

  describe "at the door" do
    test "a scan checks in with their plus-ones, and a second scan says already", %{owner: owner, guest: guest} do
      build = event(owner)
      going(build, guest, 2)
      qr = CheckIns.qr_payload(build.id, key(guest))

      assert {:ok, %{"result" => "new", "person" => person, "check_in" => door}} =
               call("check_in_scan", %{"code" => qr}, build, owner)

      assert person["key"] == key(guest)
      assert person["party"] == 3
      assert door["summary"]["here"] == 3
      assert door["summary"]["going"] == 3
      # WALK (Sep 23 2026): the going heads still out, and nobody unexpected.
      assert door["summary"]["to_come"] == 0
      assert door["summary"]["walk_ins"] == 0
      assert door["summary"]["capacity"] == 40

      assert {:ok, %{"result" => "already"}} = call("check_in_scan", %{"code" => qr}, build, owner)
      assert length(CheckIns.list(build.id)) == 1

      assert Components.rsvp_payload(build, guest.id)["check_in"]["checked_in_at"] != nil
    end

    test "a code for somebody else's event, a junk scan and an unknown code are refused with a reason", %{owner: owner, guest: guest} do
      build = event(owner)
      other = event(owner)
      going(build, guest)

      assert {:error, %{code: "other_event"}} =
               call("check_in_scan", %{"code" => CheckIns.qr_payload(other.id, key(guest))}, build, owner)

      assert {:error, %{code: "unreadable"}} = call("check_in_scan", %{"code" => "https://example.com"}, build, owner)
      assert {:error, %{code: "not_found"}} = call("check_in_scan", %{"code" => "AAAA-AAAA"}, build, owner)
    end

    test "from the list, a walk-in, a party change and an undo", %{owner: owner, guest: guest} do
      build = event(owner)
      going(build, guest)
      assert CheckIns.summary(build)["to_come"] == 1

      assert {:ok, %{"result" => "new", "person" => %{"check_in_id" => id}}} =
               call("check_in_member", %{"member_key" => key(guest)}, build, owner)

      assert {:ok, %{"check_in" => door}} = call("check_in_party", %{"id" => id, "party" => 2}, build, owner)
      assert door["summary"]["here"] == 2

      assert {:ok, %{"check_in" => door}} = call("check_in_walk_in", %{"name" => "Sam from next door", "party" => 1}, build, owner)
      assert door["summary"]["here"] == 3
      assert door["summary"]["walk_ins"] == 1
      assert door["summary"]["to_come"] == 0
      assert [%{"name" => "Sam from next door", "party" => 1}] = door["walk_ins"]

      assert {:error, %{code: "invalid"}} = call("check_in_walk_in", %{"name" => "  "}, build, owner)

      assert {:ok, %{"check_in" => door}} = call("check_in_undo", %{"id" => id}, build, owner)
      assert door["summary"]["here"] == 1
    end

    test "a guest cannot check anybody in, and nobody can while it is off", %{owner: owner, guest: guest} do
      build = event(owner)
      going(build, guest)

      assert {:error, %{code: "forbidden"}} = call("check_in_member", %{"member_key" => key(guest)}, build, guest)
      assert {:error, %{code: "forbidden"}} = call("check_in_list", %{}, build, nil)

      off = event(owner, on: false)
      assert {:error, %{code: "off"}} = call("check_in_list", %{}, off, owner)
    end

    test "a co-host runs the door too", %{owner: owner, guest: guest, other: cohost} do
      build = event(owner)
      going(build, guest)
      :ok = Sandbox.add_member(build, cohost.id, "invite")
      {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

      assert {:ok, %{"result" => "new"}} = call("check_in_member", %{"member_key" => key(guest)}, build, cohost)
    end
  end

  describe "who came" do
    # UX-AUDIT-6 (owner, Sep 19 2026): check-in only ever ADDS to who came.
    # Under the old rule this event's memory said 3 – the one guest scanned
    # plus Priya's two – and forgot `other`, who said going and was simply
    # never scanned.
    test "a half-used door adds its arrivals and forgets nobody who said going", %{owner: owner, guest: guest, other: other} do
      build = event(owner)
      going(build, guest)
      going(build, other, 1)

      # Before anybody is checked in the memory reads the RSVPs, as it always did.
      assert Autogenesis.Archive.memory(build, owner.id)["came"]["count"] == 3

      {:ok, _} = call("check_in_member", %{"member_key" => key(guest)}, build, owner)
      {:ok, _} = call("check_in_walk_in", %{"name" => "Priya", "party" => 2}, build, owner)

      came = Autogenesis.Archive.memory(build, owner.id)["came"]
      assert came["count"] == 5
      names = Autogenesis.Rsvps.member_names(build.id, [key(guest), key(other)])
      assert Enum.sort(came["names"]) == Enum.sort([names[key(guest)], names[key(other)], "Priya"])
      assert Enum.sort(Autogenesis.Attendance.keys(build)) == Enum.sort([key(guest), key(other)])

      # WALK-LOG journey 6: once it has happened, the RSVP card says the same
      # number the memory does (`came_total`); `came` stays people, for sends.
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-1) |> Date.to_iso8601())
      past = Sandbox.get_build!(build.id)
      counts = Autogenesis.Rsvps.payload(past, [], nil)["counts"]
      assert counts["came_total"] == Autogenesis.Archive.memory(past, owner.id)["came"]["count"]
      assert counts["came"] == 2
    end

    test "an arrival who never said going is added, and a bigger party counts as it arrived", %{owner: owner, guest: guest, other: other} do
      build = event(owner)
      going(build, guest)
      :ok = Sandbox.add_member(build, other.id, "invite")
      {:ok, _} = Rsvps.set(build.id, key(other), %{"status" => "maybe"})

      assert Autogenesis.Attendance.count(build, Rsvps.counts(build.id)) == 1

      # The maybe turns up with a friend; the going guest brings one unannounced.
      {:ok, _} = call("check_in_member", %{"member_key" => key(other), "party" => 2}, build, owner)
      {:ok, _} = call("check_in_member", %{"member_key" => key(guest), "party" => 2}, build, owner)

      assert Autogenesis.Attendance.count(build, Rsvps.counts(build.id)) == 4
      assert Enum.sort(Autogenesis.Attendance.keys(build)) == Enum.sort([key(guest), key(other)])
    end

    test "an event with check-in on and nobody checked in is unaffected", %{owner: owner, guest: guest} do
      build = event(owner)
      going(build, guest, 1)
      assert Autogenesis.Attendance.count(build, Rsvps.counts(build.id)) == 2
    end

    test "a round keeps its arrivals and the next round starts empty", %{owner: owner, guest: guest} do
      build = event(owner)
      going(build, guest, 1)
      {:ok, _} = call("check_in_member", %{"member_key" => key(guest), "party" => 1}, build, owner)

      date = Date.utc_today() |> Date.to_iso8601()
      :ok = CheckIns.snapshot_and_clear(build.id, date)

      assert CheckIns.list(build.id) == []
      assert [%{"party" => 1}] = CheckIns.round_snapshot(build.id, date)
    end
  end

  describe "showing guests who is here" do
    defp here_marks(build, viewer) do
      payload = Components.rsvp_payload(Sandbox.get_build!(build.id), viewer.id)
      {Map.new(payload["going"] || [], &{&1["key"], &1["here"]}), payload["here_count"]}
    end

    test "hosts always see it; guests only when the host shows it", %{owner: owner, guest: guest, other: other} do
      build = event(owner)
      going(build, guest)
      going(build, other)
      {:ok, _} = call("check_in_member", %{"member_key" => key(guest)}, build, owner)

      assert {%{} = marks, 1} = here_marks(build, owner)
      assert marks[key(guest)] == true
      assert marks[key(other)] == false

      assert {marks, nil} = here_marks(build, other)
      assert marks[key(guest)] == nil, "a guest saw who is here while the host kept it to hosts"

      {:ok, _} = Sandbox.set_event_details(build.id, %{"check_in_public" => true})
      assert {marks, 1} = here_marks(build, other)
      assert marks[key(guest)] == true
    end

    test "never past the guest-list gate", %{owner: owner, guest: guest, other: other} do
      build = event(owner)
      going(build, guest)
      {:ok, _} = Sandbox.set_event_details(build.id, %{"check_in_public" => true, "guest_list" => "hosts"})
      {:ok, _} = call("check_in_member", %{"member_key" => key(guest)}, build, owner)

      payload = Components.rsvp_payload(Sandbox.get_build!(build.id), other.id)
      assert payload["going"] == []
    end

    test "turning it on is recorded with its door", %{owner: owner} do
      build = event(owner)

      {:ok, _} =
        BuildChannel.handle_in("set_event_details", %{"details" => %{"check_in_public" => true}}, socket(build, owner))
        |> reply()

      assert [%{"public" => true}] =
               Repo.all(
                 from f in "funnel_events",
                   where: f.build_id == ^build.id and f.event == "check_in_visibility_set",
                   select: f.props
               )
    end
  end

  describe "the doors" do
    test "Ask Mimi's details marker may turn it on", %{} do
      # TWO DOORS (Sep 17 2026): the details marker's keys are HostCard's
      # settings keys, and the card applies through set_event_details.
      assert "check_in" in Autogenesis.HostCard.settings_keys()
      assert "check_in_public" in Autogenesis.HostCard.settings_keys()
    end

    test "the desk offers the door on the day, only when it is on", %{owner: owner} do
      on = event(owner)
      off = event(owner, on: false)

      ids = fn build -> Autogenesis.EventBrief.desk(build.id) |> Map.get("rows", []) |> Enum.map(& &1["id"]) end

      assert "check_in" in ids.(on)
      refute "check_in" in ids.(off)
    end
  end

  describe "telemetry" do
    test "turning it on, a check-in, a refusal and an undo are recorded", %{owner: owner, guest: guest} do
      build = event(owner, on: false)
      going(build, guest)

      {:ok, _} =
        BuildChannel.handle_in("set_event_details", %{"details" => %{"check_in" => true}}, socket(build, owner))
        |> reply()

      build = Sandbox.get_build!(build.id)
      {:ok, %{"person" => %{"check_in_id" => id}}} = call("check_in_member", %{"member_key" => key(guest)}, build, owner)
      call("check_in_scan", %{"code" => "zzzz"}, build, owner)
      call("check_in_undo", %{"id" => id}, build, owner)

      props = fn event ->
        Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props)
      end

      assert [%{"on" => true}] = props.("check_in_set")
      assert [%{"method" => "list", "result" => "new", "by" => "owner", "rsvp" => "going"}] = props.("check_in_recorded")
      assert [%{"reason" => "unreadable"}] = props.("check_in_refused")
      assert [%{"method" => "list"}] = props.("check_in_undone")
    end
  end
end
