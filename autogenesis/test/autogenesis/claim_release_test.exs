defmodule Autogenesis.ClaimReleaseTest do
  @moduledoc """
  UX-AUDIT-5 M1 and L1 — somebody who backs out no longer holds what they
  were bringing, and a guest with no account can take themselves off.

  Every block runs the REAL write (the one RSVP write path, `Memberships`,
  the guest's own leave) against the database and reads the list back through
  `Claims.items/1` and the host's desk – the same reads the bring list, the
  desk and the brief use. Each rule is pinned with a MIRRORED PAIR: the same
  fixture, one input flipped, and the answer must flip with it.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{ClaimRelease, Claims, Collections, EventBrief, Memberships, Participants, Repo, Rsvps, Sandbox}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Members

  # POTLUCK'S SHAPE: courses carry the count, the dishes are the fills, and
  # each fill names its cook by name AND by the declared identity field.
  @quota ~s({"initial_screen":"home","actions":{},) <>
           ~s("claims":{"source":"courses","item":"label","needed":"needed",) <>
           ~s("via":{"source":"dishes","key":"course_id","who":"name","who_key":"user_id"}},) <>
           ~s("state":{"courses":[],"dishes":[]},) <>
           ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

  # ONE-PER-ROW: the row itself carries who has it.
  @holder ~s({"initial_screen":"home","actions":{},) <>
            ~s("claims":{"source":"jobs","item":"title","holder":"claimed_by_name","holder_key":"claimed_by"},) <>
            ~s("state":{"jobs":[]},) <>
            ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

  # The quota shape with its fills in a COLLECTION, the way a host's seating
  # (`claim_assign`) stamps them.
  @collection ~s({"initial_screen":"home","actions":{},) <>
                ~s("collections":{"dishes":{}},) <>
                ~s("claims":{"source":"courses","item":"label","needed":"needed",) <>
                ~s("via":{"source":"dishes","key":"course_id","who":"name"}},) <>
                ~s("state":{"courses":[]},) <>
                ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

  @courses [
    %{"id" => "c1", "label" => "Dessert", "needed" => 1},
    %{"id" => "c2", "label" => "Salad", "needed" => 1}
  ]

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "claims-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp event(ast, state, days \\ 20) do
    owner = account("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "potluck", raw_code: ast, owner_id: owner.id, title: "Potluck"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(days) |> Date.to_iso8601())
    if state, do: Sandbox.Store.put_quiet(build.id, "app_state", state)
    Sandbox.get_build!(build.id)
  end

  defp guest(build, name) do
    token = "guest:#{String.downcase(name)}-#{stamp()}"
    {:ok, _} = Participants.upsert(build.id, token, %{"name" => name, "email" => "claims-#{String.downcase(name)}-#{stamp()}@example.com"})
    token
  end

  defp ctx, do: %{identity: nil, user_id: nil, surface: "internal"}

  defp answer(build, key, status),
    do: BuildChannel.write_rsvp(ctx(), Sandbox.get_build!(build.id), key, %{"status" => status}, key, false)

  defp item(build, label), do: build.id |> Claims.items() |> Enum.find(&(&1.item == label))

  defp desk_rows(build), do: build.id |> EventBrief.desk() |> Map.get("rows")

  defp freed_row(build), do: build |> desk_rows() |> Enum.find(&String.starts_with?(&1["id"], "freed:"))

  defp funnel(build, event) do
    Repo.all(from(f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props))
  end

  defp sock(build, assigns),
    do: %Phoenix.Socket{assigns: Map.merge(%{build_id: build.id}, assigns), transport_pid: self()}

  defp potluck(dishes), do: event(@quota, %{"courses" => @courses, "dishes" => dishes})

  # ══ M1 – a no frees it ═════════════════════════════════════════════════════

  describe "M1 – a Can't frees what that person was bringing" do
    test "Priya's no opens the dessert; Sam's salad stays taken; the desk names her" do
      build = potluck([])
      priya = guest(build, "Priya")
      sam = guest(build, "Sam")

      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "courses" => @courses,
        "dishes" => [
          %{"id" => "d1", "course_id" => "c1", "name" => "Priya", "user_id" => priya},
          %{"id" => "d2", "course_id" => "c2", "name" => "Sam", "user_id" => sam}
        ]
      })

      assert item(build, "Dessert").claimed?
      assert {:ok, %{status: "no"}} = answer(build, priya, "no")

      refute item(build, "Dessert").claimed?
      assert item(build, "Dessert").holders == []
      assert item(build, "Salad").claimed?
      assert item(build, "Salad").holders == ["Sam"]

      # The desk: named after a Can't, with Ask the group.
      row = freed_row(build)
      assert row["title"] == "Priya can't make it – Dessert is open again"
      assert row["label"] == "Ask the group"
      assert %{"kind" => "nudge", "audience" => "everyone", "topic" => "unclaimed", "items" => ["Dessert"]} = row["action"]

      # And the brief's "still unclaimed" sees it.
      assert {_, ["Dessert"]} = build.id |> EventBrief.build() |> Map.get(:unclaimed) |> hd()

      assert [%{"trigger" => "no", "count" => 1, "shape" => "quota"}] = funnel(build, "claims_freed")
    end

    test "the mirror: a maybe frees nothing" do
      build = potluck([])
      priya = guest(build, "Priya")

      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "courses" => @courses,
        "dishes" => [%{"id" => "d1", "course_id" => "c1", "name" => "Priya", "user_id" => priya}]
      })

      assert {:ok, %{status: "maybe"}} = answer(build, priya, "maybe")

      assert item(build, "Dessert").claimed?
      assert freed_row(build) == nil
      assert funnel(build, "claims_freed") == []
    end

    test "a row that carries only a typed name is left alone – no guessing by name" do
      build = potluck([])
      priya = guest(build, "Priya")

      # Same fixture as above with the identity field removed.
      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "courses" => @courses,
        "dishes" => [%{"id" => "d1", "course_id" => "c1", "name" => "Priya"}]
      })

      assert {:ok, %{status: "no"}} = answer(build, priya, "no")

      assert item(build, "Dessert").claimed?
      assert item(build, "Dessert").holders == ["Priya"]
      assert freed_row(build) == nil
    end

    test "a claim taken again takes the row away" do
      build = potluck([])
      priya = guest(build, "Priya")

      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "courses" => @courses,
        "dishes" => [%{"id" => "d1", "course_id" => "c1", "name" => "Priya", "user_id" => priya}]
      })

      answer(build, priya, "no")
      assert freed_row(build)

      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "courses" => @courses,
        "dishes" => [%{"id" => "d9", "course_id" => "c1", "name" => "Bo", "user_id" => "guest:bo"}]
      })

      assert freed_row(build) == nil
    end

    test "after the event, a no leaves the list as the record of who brought what" do
      priya_key = "guest:priya-#{stamp()}"

      state = %{
        "courses" => @courses,
        "dishes" => [%{"id" => "d1", "course_id" => "c1", "name" => "Priya", "user_id" => priya_key}]
      }

      past = event(@quota, state, -5)
      ahead = event(@quota, state, 5)

      assert ClaimRelease.free(past, priya_key, "no") == {:ok, []}
      assert item(past, "Dessert").claimed?

      assert ClaimRelease.free(ahead, priya_key, "no") == {:ok, ["Dessert"]}
      refute item(ahead, "Dessert").claimed?
    end
  end

  # ══ M1 – a leave frees it, and never says who ══════════════════════════════

  describe "M1 – leaving and being removed free it, unnamed" do
    test "an account's Leave blanks the one-per-row holder and the desk says only what is open" do
      build = event(@holder, nil)
      ana = account("ana")
      :ok = Sandbox.add_member(build, ana.id, "invite")

      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "jobs" => [
          %{"id" => "j1", "title" => "Ice", "claimed_by_name" => "Ana", "claimed_by" => ana.id},
          %{"id" => "j2", "title" => "Cups", "claimed_by_name" => "Bo", "claimed_by" => "guest:bo"}
        ]
      })

      assert item(build, "Ice").claimed?
      assert {:ok, :released} = Memberships.release(build, ana.id, "left")

      ice = item(build, "Ice")
      refute ice.claimed?
      assert ice.people == []
      assert item(build, "Cups").claimed?

      # The identity field is cleared too – a freed row names nobody.
      stored = Sandbox.Store.get_raw(build.id, "app_state") |> Map.get("jobs") |> Enum.find(&(&1["id"] == "j1"))
      assert stored["claimed_by_name"] == ""
      assert stored["claimed_by"] == ""

      row = freed_row(build)
      assert row["title"] == "Ice is open again"
      refute row["title"] =~ "Ana"
      refute row["detail"] =~ "Ana"
      assert [%{"trigger" => "left", "shape" => "holder"}] = funnel(build, "claims_freed")

      # Nothing recorded can name them.
      assert [%{"name" => nil, "trigger" => "left"}] = ClaimRelease.recent(build.id)
    end

    test "a host's Remove frees a stamped seat in a collection" do
      build = event(@collection, %{"courses" => @courses})
      bo = account("bo")
      :ok = Sandbox.add_member(build, bo.id, "invite")

      :ok = Collections.insert(build.id, "dishes", %{"id" => "s1", "course_id" => "c2", "name" => "Bo", "member_key" => to_string(bo.id)})
      :ok = Collections.insert(build.id, "dishes", %{"id" => "s2", "course_id" => "c1", "name" => "Cy", "member_key" => "guest:cy"})

      assert item(build, "Salad").claimed?
      Memberships.release(build, bo.id, "removed")

      assert Collections.list(build.id, "dishes") |> Enum.map(& &1["id"]) == ["s2"]
      refute item(build, "Salad").claimed?
      assert freed_row(build)["title"] == "Salad is open again"
      assert [%{"trigger" => "removed", "storage" => "collection"}] = funnel(build, "claims_freed")
    end
  end

  # ══ L1 – a guest takes themselves off ══════════════════════════════════════

  describe "L1 – Take me off this event" do
    test "the guest record, the answer and the claim go; the host is not told who" do
      build = potluck([])
      priya = guest(build, "Priya")
      sam = guest(build, "Sam")
      {:ok, _} = Rsvps.set(build.id, priya, %{"status" => "going"})
      {:ok, _} = Rsvps.set(build.id, sam, %{"status" => "going"})

      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "courses" => @courses,
        "dishes" => [%{"id" => "d1", "course_id" => "c1", "name" => "Priya", "user_id" => priya}]
      })

      assert {:reply, {:ok, %{"left" => true}}, _} = Members.leave_as_guest(sock(build, %{guest_id: priya}))

      assert Participants.get(build.id, priya) == nil
      assert Rsvps.get(build.id, priya) == nil
      refute item(build, "Dessert").claimed?

      # Only their own: the other guest is untouched.
      assert Participants.get(build.id, sam)
      assert %{status: "going"} = Rsvps.get(build.id, sam)

      # The desk says what is open, never who left.
      row = freed_row(build)
      assert row["title"] == "Dessert is open again"
      refute Enum.any?(desk_rows(build), &(to_string(&1["title"]) =~ "Priya"))

      assert [%{"answered" => true, "had_email" => true, "freed" => 1, "past" => false}] = funnel(build, "guest_left_event")
    end

    test "only a guest's own token – an account, or somebody not on the list, is refused" do
      build = potluck([])
      priya = guest(build, "Priya")
      ana = account("ana")

      # An account uses its own Leave; the guest id it might carry is ignored.
      assert {:reply, {:error, %{"code" => "not_on_event"}}, _} =
               Members.leave_as_guest(sock(build, %{user_id: ana.id, guest_id: priya}))

      assert Participants.get(build.id, priya)

      # A device that never named itself is on nothing.
      assert {:reply, {:error, %{"code" => "not_on_event"}}, _} =
               Members.leave_as_guest(sock(build, %{guest_id: "guest:stranger-#{stamp()}"}))

      assert funnel(build, "guest_left_event") == []
    end
  end
end
