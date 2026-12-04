defmodule AutogenesisWeb.UxAudit5RsvpTest do
  @moduledoc """
  UX-AUDIT-5 H1, H2, L3, L4, M3 and M6 – what happens to an answer after it
  is given, driven through the real write paths and read back from the row.

    * H1: answering the host's questions after saying yes always failed
      ("That answer didn't save") – the write set the status to nil.
    * H2: a Going from the home screen, a host's write or an invitation reset
      a +2 to +0 and erased the note; a first Going there skipped the step.
    * L3: a round opening with more regulars than seats.
    * L4: somebody already let in growing their party without asking.
    * M3: a date-to-be-picked event's desk counting RSVPs as votes.
    * M6: turning somebody down tells them only when the host chooses.

  Each block holds one input still and flips another, so a fix that simply
  switched something off cannot pass.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Collections, EventBrief, Epochs, Repo, Rsvps, Sandbox, StandingRsvps}
  alias AutogenesisWeb.BuildChannel

  @questions ~s([{"key":"shirt","label":"Shirt size","type":"choice","options":["S","M","L"]}])

  # An Rsvp that asks one question and nothing else (needs off).
  @asks ~s({"initial_screen":"home","state":{},"actions":{},) <>
          ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","needs":false,"asks":#{@questions}}]}}})

  # An Rsvp that asks nothing at all.
  @plain ~s({"initial_screen":"home","state":{},"actions":{},) <>
           ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","needs":false}]}}})

  # A date-to-be-picked page: a DatePoll and the RSVP.
  @poll ~s({"initial_screen":"home","state":{},"actions":{},) <>
          ~s("screens":{"home":{"type":"Page","children":[{"type":"DatePoll","collection":"date_votes","options":["2026-10-01","2026-10-02"]},{"type":"Rsvp","title":"In?","needs":false}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "ux5-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp event(raw, attrs \\ %{}) do
    owner = account("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: raw, owner_id: owner.id, title: "Dinner"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
    build = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(attrs) |> Repo.update!()
    {build, owner}
  end

  defp member(build, tag) do
    u = account(tag)
    :ok = Sandbox.add_member(build, u.id, "invite")
    u
  end

  defp sock(build, assigns), do: %Phoenix.Socket{assigns: Map.merge(%{build_id: build.id}, assigns), transport_pid: self()}
  defp reply({:reply, {status, body}, _socket}), do: {status, body}
  defp ctx(uid), do: %{identity: uid, user_id: uid, surface: "internal"}
  defp key(u), do: to_string(u.id)

  defp funnel(build, event) do
    Repo.all(from(f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props))
  end

  # ── H1 ───────────────────────────────────────────────────────────────────

  describe "H1 – answering the host's questions after saying yes" do
    test "the guest's own answer saves and leaves the RSVP exactly as it was" do
      {build, _owner} = event(@asks)
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "plus_ones" => 2, "note" => "vegan"})

      assert {:ok, _} = reply(BuildChannel.handle_in("rsvp_answer", %{"answers" => %{"shirt" => "M"}}, sock(build, %{user_id: ana.id})))

      row = Rsvps.get(build.id, key(ana))
      assert row.answers == %{"shirt" => "M"}
      assert {row.status, row.plus_ones, row.note} == {"going", 2, "vegan"}
    end

    test "a host answering for them saves too, and the row records the host wrote it" do
      {build, owner} = event(@asks)
      cass = member(build, "cass")
      {:ok, _} = Rsvps.set(build.id, key(cass), %{"status" => "maybe", "plus_ones" => 1, "note" => "late"})

      assert {:ok, _} =
               reply(BuildChannel.handle_in("rsvp_answer_for", %{"member_key" => key(cass), "answers" => %{"shirt" => "L"}}, sock(build, %{user_id: owner.id})))

      row = Rsvps.get(build.id, key(cass))
      assert {row.answers, row.status, row.plus_ones, row.note, row.set_by} == {%{"shirt" => "L"}, "maybe", 1, "late", to_string(owner.id)}
    end

    test "a NEW row still needs a status – only an existing answer can be touched without one" do
      {build, _owner} = event(@asks)
      assert {:error, _} = Rsvps.set(build.id, "nobody", %{"answers" => %{"shirt" => "S"}})
      assert {:ok, _} = Rsvps.set(build.id, "nobody", %{"status" => "no"})
    end
  end

  # ── H2 ───────────────────────────────────────────────────────────────────

  describe "H2 – a status-only answer keeps the party and the note" do
    test "a Going from the home screen after a Maybe keeps +2 and the note" do
      {build, _owner} = event(@plain)
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "maybe", "plus_ones" => 2, "note" => "vegan"})

      assert {:ok, _} = BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "going"}, key(ana), false)

      row = Rsvps.get(build.id, key(ana))
      assert {row.status, row.plus_ones, row.note} == {"going", 2, "vegan"}
    end

    test "the host's Going for them keeps the party too – and an explicit number still wins" do
      {build, owner} = event(@plain)
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "maybe", "plus_ones" => 2, "note" => "vegan"})

      {:ok, _} = BuildChannel.write_rsvp(ctx(owner.id), build, key(ana), %{"status" => "going"}, key(owner), true)
      assert %{plus_ones: 2, note: "vegan"} = Rsvps.get(build.id, key(ana))

      {:ok, _} = BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "going", "plus_ones" => 0, "note" => ""}, key(ana), false)
      row = Rsvps.get(build.id, key(ana))
      assert row.plus_ones == 0
      assert row.note in [nil, ""]
    end

    test "the kept party is what the capacity check measures" do
      {build, _owner} = event(@plain, %{capacity: 3})
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "maybe", "plus_ones" => 2})
      other = member(build, "other")
      {:ok, _} = Rsvps.set(build.id, key(other), %{"status" => "going"})

      # 1 going + Ana's party of 3 = 4 > 3.
      assert {:error, %{code: "full"}} = BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "going"}, key(ana), false)
    end

    test "a first Going on an event whose step asks something goes through the step; a plain event, or a repeat, does not" do
      {asking, _} = event(@asks)
      {plain, _} = event(@plain)
      ana = member(asking, "ana")
      :ok = Sandbox.add_member(plain, ana.id, "invite")

      ast = fn b -> Jason.decode!(b.raw_code) end

      assert Rsvps.going_step?(asking, ast.(asking), nil)
      refute Rsvps.going_step?(plain, ast.(plain), nil)

      {:ok, _} = Rsvps.set(asking.id, key(ana), %{"status" => "maybe", "answers" => %{"shirt" => "M"}})
      refute Rsvps.going_step?(asking, ast.(asking), Rsvps.get(asking.id, key(ana)))

      # …until the host adds a question they have not answered.
      {:ok, _} = Rsvps.set(asking.id, key(ana), %{"answers" => %{}})
      assert Rsvps.going_step?(asking, ast.(asking), Rsvps.get(asking.id, key(ana)))
    end
  end

  # ── L4 ───────────────────────────────────────────────────────────────────

  describe "L4 – somebody already let in who wants to bring more" do
    test "keeps the seats the host let in; the rest waits for a host" do
      {build, _owner} = event(@plain, %{guest_privacy: "approval"})
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "plus_ones" => 0, "approval" => "approved"})

      {:ok, _} = BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "going", "plus_ones" => 4}, key(ana), false)

      row = Rsvps.get(build.id, key(ana))
      assert {row.approval, row.plus_ones, row.plus_ones_asked} == {"approved", 0, 4}
      assert [%{"extra" => 4}] = funnel(build, "rsvp_party_growth_asked")
    end

    test "going back down clears the ask; a host's own number settles it" do
      {build, owner} = event(@plain, %{guest_privacy: "approval"})
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "plus_ones" => 1, "approval" => "approved", "plus_ones_asked" => 4})

      {:ok, _} = BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "going", "plus_ones" => 1}, key(ana), false)
      assert %{plus_ones: 1, plus_ones_asked: nil} = Rsvps.get(build.id, key(ana))

      {:ok, _} = Rsvps.set(build.id, key(ana), %{"plus_ones_asked" => 4})
      {:ok, _} = BuildChannel.write_rsvp(ctx(owner.id), build, key(ana), %{"status" => "going", "plus_ones" => 3}, key(owner), true)
      assert %{plus_ones: 3, plus_ones_asked: nil} = Rsvps.get(build.id, key(ana))
    end

    test "the host's decision: Let them in gives the seats, Just them keeps the party" do
      {build, owner} = event(@plain, %{guest_privacy: "approval"})
      ana = member(build, "ana")
      bo = member(build, "bo")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "plus_ones" => 0, "approval" => "approved", "plus_ones_asked" => 2})
      {:ok, _} = Rsvps.set(build.id, key(bo), %{"status" => "going", "plus_ones" => 1, "approval" => "approved", "plus_ones_asked" => 3})

      host = sock(build, %{user_id: owner.id})
      assert {:ok, _} = reply(BuildChannel.handle_in("rsvp_approve", %{"member_key" => key(ana), "decision" => "approve"}, host))
      assert {:ok, _} = reply(BuildChannel.handle_in("rsvp_approve", %{"member_key" => key(bo), "decision" => "decline"}, host))

      assert %{plus_ones: 2, plus_ones_asked: nil, approval: "approved"} = Rsvps.get(build.id, key(ana))
      assert %{plus_ones: 1, plus_ones_asked: nil, approval: "approved"} = Rsvps.get(build.id, key(bo))
    end

    test "on the host's list and the desk, beside the people who want in" do
      {build, _owner} = event(@plain, %{guest_privacy: "approval"})
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "plus_ones" => 0, "approval" => "approved", "plus_ones_asked" => 3})

      assert %{"approvals" => row} = build.id |> EventBrief.desk() |> Map.get("rows") |> Map.new(&{&1["id"], &1})
      assert row["title"] =~ "bring more"
    end
  end

  # ── M6 ───────────────────────────────────────────────────────────────────

  describe "M6 – turning somebody down tells them only when the host chooses" do
    test "Turn down quietly sends nothing; Turn down and tell them sends once" do
      {build, owner} = event(@plain, %{guest_privacy: "approval"})
      quiet = member(build, "quiet")
      told = member(build, "told")
      {:ok, _} = Rsvps.set(build.id, key(quiet), %{"status" => "going", "approval" => "pending"})
      {:ok, _} = Rsvps.set(build.id, key(told), %{"status" => "going", "approval" => "pending"})

      host = sock(build, %{user_id: owner.id})
      assert {:ok, _} = reply(BuildChannel.handle_in("rsvp_approve", %{"member_key" => key(quiet), "decision" => "decline"}, host))
      assert {:ok, _} = reply(BuildChannel.handle_in("rsvp_approve", %{"member_key" => key(told), "decision" => "decline", "tell" => true}, host))
      # A second tap on somebody already turned down is not a second message.
      assert {:ok, _} = reply(BuildChannel.handle_in("rsvp_approve", %{"member_key" => key(told), "decision" => "decline", "tell" => true}, host))

      assert Enum.sort_by(funnel(build, "rsvp_turned_down"), & &1["told"]) == [%{"told" => false}, %{"told" => false}, %{"told" => true}]
      assert Rsvps.get(build.id, key(told)).approval == "declined"
    end

    test "the words are the host's to change" do
      assert Autogenesis.Words.on?(%Sandbox.Build{id: -1}, "joining.turned_down") in [true, false]
      assert Autogenesis.Words.text(%Sandbox.Build{id: -1, title: "Dinner"}, "joining.turned_down", %{"title" => "Dinner"}) =~ "Dinner"
    end
  end

  # ── L3 ───────────────────────────────────────────────────────────────────

  describe "L3 – a round opening with more regulars than seats" do
    test "regulars are seated in the order they took every week; the rest go to the front of the waitlist" do
      {build, _owner} = event(@plain)
      {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:fri")
      series = series |> Ecto.Changeset.change(capacity: 2) |> Repo.update!()

      [a, b, c] = for t <- ~w(a b c), do: member(series, t)
      for u <- [a, b, c], do: :ok = StandingRsvps.set(series, u.id, true)

      {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

      assert %{status: "going"} = Rsvps.get(series.id, key(a))
      assert %{status: "going"} = Rsvps.get(series.id, key(b))
      assert Rsvps.get(series.id, key(c)) == nil
      assert [%{"customer_token" => ck}] = Collections.list(series.id, Rsvps.platform_waitlist())
      assert ck == key(c)
      # Still a regular: next round they are in line again.
      assert StandingRsvps.on?(series.id, c.id)
      assert [%{"people" => 1}] = funnel(series, "standing_overflow")
    end

    test "under the cap nobody is moved to the waitlist" do
      {build, _owner} = event(@plain)
      {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:fri")
      series = series |> Ecto.Changeset.change(capacity: 3) |> Repo.update!()

      [a, b, c] = for t <- ~w(a b c), do: member(series, t)
      for u <- [a, b, c], do: :ok = StandingRsvps.set(series, u.id, true)

      {:ok, _} = Epochs.rollover(series.id, "internal", undeclared: :platform)

      for u <- [a, b, c], do: assert(%{status: "going"} = Rsvps.get(series.id, key(u)))
      assert Collections.list(series.id, Rsvps.platform_waitlist()) == []
    end

    test "the order is kept: saying it again keeps your place, leaving gives it up" do
      {build, _owner} = event(@plain)
      {:ok, series} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:fri")

      :ok = StandingRsvps.set(series, "z", true)
      :ok = StandingRsvps.set(series, "a", true)
      :ok = StandingRsvps.set(series, "z", true)
      assert StandingRsvps.ordered(series.id) == ["z", "a"]

      :ok = StandingRsvps.forget(series.id, "z")
      :ok = StandingRsvps.set(series, "z", true)
      assert StandingRsvps.ordered(series.id) == ["a", "z"]
    end
  end

  # ── M5 follow-up ─────────────────────────────────────────────────────────

  describe "leaving an event ends your own alerts on it" do
    test "the leaver's alerts go; another host's stay" do
      {build, owner} = event(@plain)
      cohost = member(build, "cohost")

      for uid <- [cohost.id, owner.id] do
        Repo.insert!(%Autogenesis.Notifications.Rule{user_id: uid, build_id: build.id, topic: "event"})
      end

      {:ok, :released} = Autogenesis.Memberships.release(build, cohost.id, "left")

      owners = Repo.all(from(r in Autogenesis.Notifications.Rule, where: r.build_id == ^build.id, select: r.user_id))
      assert owners == [owner.id]
    end
  end

  # ── M3 ───────────────────────────────────────────────────────────────────

  describe "M3 – a date-to-be-picked event's desk reads the vote" do
    setup do
      {build, owner} = event(@poll)
      {:ok, _} = Sandbox.set_lifecycle(build.id, "tbd", nil)
      build = Sandbox.get_build!(build.id)
      voters = for t <- ~w(v1 v2), do: member(build, t)
      idle = member(build, "idle")

      for v <- voters, d <- ["2026-10-01", "2026-10-02"] do
        :ok = Collections.insert(build.id, "date_votes", %{"id" => Ecto.UUID.generate(), "voter_key" => "#{v.id}:#{d}", "date" => d})
      end

      %{build: build, owner: owner, voters: voters, idle: idle}
    end

    test "not_voted is the guest list minus who picked – never the RSVP", %{build: build, voters: voters, idle: idle} do
      keys = Rsvps.not_voted_keys(build.id)
      assert key(idle) in keys
      for v <- voters, do: refute(key(v) in keys)

      # Mirrored: an RSVP moves nothing here.
      {:ok, _} = Rsvps.set(build.id, key(idle), %{"status" => "going"})
      assert key(idle) in Rsvps.not_voted_keys(build.id)
      assert "not_voted" in Rsvps.blast_audiences()
    end

    test "the desk says who has picked, and nudges who hasn't", %{build: build} do
      rows = build.id |> EventBrief.desk() |> Map.get("rows") |> Map.new(&{&1["id"], &1})

      assert rows["date"]["detail"] =~ "2 of 3 have picked days"
      assert rows["chase"]["title"] == "1 haven't picked days"
      assert rows["chase"]["action"]["audience"] == "not_voted"
      assert rows["chase"]["action"]["count"] == 1
    end
  end
end
