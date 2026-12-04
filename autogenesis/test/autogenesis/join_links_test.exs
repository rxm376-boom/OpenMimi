defmodule Autogenesis.JoinLinksTest do
  @moduledoc """
  CALLS-PLAN §2 — the personal join link, end to end against the database and
  through the real /j/ routes: who is handed one, who gets through (only a
  removal or a ban closes the door – a "no" who turns up is welcome), what a
  join records, and that a mail scanner's GET records nothing.
  """
  use ExUnit.Case

  import Phoenix.ConnTest

  alias Autogenesis.{Attendance, Channel, CheckIns, EventContext, JoinLinks, Repo, Rsvps, Sandbox}

  @endpoint AutogenesisWeb.Endpoint
  @zoom "https://us02web.zoom.us/j/8391?pwd=x"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    %{owner: user("host"), guest: user("guest"), other: user("other")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "join-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp key(u), do: to_string(u.id)

  defp event(owner, opts \\ []) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "Book club on Zoom",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "Book club"
      })

    day = Keyword.get(opts, :day, Date.utc_today())
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(day))
    {:ok, _} = Sandbox.set_event_details(build.id, Map.merge(%{"channel" => "virtual", "join_url" => @zoom}, Keyword.get(opts, :details, %{})))
    Sandbox.get_build!(build.id)
  end

  defp answer(build, u, status) do
    :ok = Sandbox.add_member(build, u.id, "invite")
    {:ok, _} = Rsvps.set(build.id, key(u), %{"status" => status})
  end

  defp code(build, u), do: JoinLinks.code_for(build.id, key(u))

  describe "the code and the address" do
    test "stable per person and per event, and read back whatever the case", %{owner: owner, guest: guest, other: other} do
      a = event(owner)
      b = event(owner)

      c = code(a, guest)
      assert c =~ ~r/^[2-9A-HJKMNP-Z]{10}$/
      assert code(a, guest) == c
      refute code(a, other) == c
      refute code(b, guest) == c
      refute CheckIns.code_for(a.id, key(guest)) == String.slice(c, 0, 8), "never the check-in code"

      assert {:ok, id, ^c} = JoinLinks.parse("#{a.id}-#{String.downcase(c)}")
      assert id == a.id
      assert :error = JoinLinks.parse("nonsense")
      assert :error = JoinLinks.parse("#{a.id}-short")
    end

    test "the URL carries a code, never the member key (a guest's key is their device token)" do
      token = "participant-device-token-123"
      url = JoinLinks.url_for(%{id: 42}, token)
      assert url =~ ~r|/j/42-[2-9A-HJKMNP-Z]{10}$|
      refute url =~ token
    end
  end

  describe "who reads which link" do
    test "an answered guest reads their own link, the host the raw one, nobody else anything", %{owner: owner, guest: guest, other: other} do
      build = event(owner)
      answer(build, guest, "going")

      assert Channel.link_for(build, key(guest)) == JoinLinks.url_for(build, key(guest))
      assert Channel.link_for(build, key(owner)) == @zoom
      assert Channel.link_for(build, "preview:going") == @zoom, "the host's own preview is the host"
      assert Channel.link_for(build, key(other)) == nil, "unanswered: the VIRTUAL-PLAN floor still holds"

      ctx = EventContext.for_build(build, key(guest))
      assert ctx["join_url"] == JoinLinks.url_for(build, key(guest))
      refute ctx["join_url"] =~ "zoom.us"
      assert ctx["join_service"] == "Zoom"
      assert EventContext.for_build(build, key(other))["join_service"] == "Zoom", "the service is not the door key"
    end

    test "the service names, and the one nobody has heard of" do
      assert JoinLinks.service_name("https://meet.google.com/abc-defg") == "Google Meet"
      assert JoinLinks.service_name("https://us02web.zoom.us/j/1") == "Zoom"
      assert JoinLinks.service_name("https://www.whereby.com/room") == "Whereby"
      assert JoinLinks.service_name("https://call.example.org/x") == ""
      assert JoinLinks.service_name(nil) == ""
      assert JoinLinks.service_key("https://call.example.org/x") == "other"
    end
  end

  describe "the tap" do
    test "a going guest on the day goes to the call and is counted as came", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")

      assert {:ok, @zoom, :recorded} = JoinLinks.tap(build, code(build, guest))
      assert {:ok, @zoom, :already} = JoinLinks.tap(build, code(build, guest))
      assert CheckIns.get(build.id, key(guest)).method == "join"
      assert key(guest) in Attendance.keys(build)
    end

    test "a NO who turns up is let in and counts as came; their answer stands", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "no")

      assert {:ok, @zoom, :recorded} = JoinLinks.tap(build, code(build, guest))
      assert Rsvps.get(build.id, key(guest)).status == "no"
      assert key(guest) in Attendance.keys(build)
      refute MapSet.member?(Attendance.declined_keys(build), key(guest)), "an arrival beats the answer"
    end

    test "somebody who was never on the event (or was removed) gets nothing", %{owner: owner, other: other} do
      build = event(owner)
      assert {:error, :not_found} = JoinLinks.tap(build, code(build, other))
    end

    test "a ban closes the door", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")
      {:ok, _} = Autogenesis.EventBans.ban(build.id, guest.id)

      assert {:error, :banned} = JoinLinks.tap(build, code(build, guest))
      assert CheckIns.get(build.id, key(guest)) == nil
    end

    test "a week early the link works but nobody has come to anything yet", %{owner: owner, guest: guest} do
      build = event(owner, day: Date.add(Date.utc_today(), 7))
      answer(build, guest, "going")

      assert {:ok, @zoom, :early} = JoinLinks.tap(build, code(build, guest))
      assert CheckIns.get(build.id, key(guest)) == nil
    end

    test "on the day, a join counts from an hour before a declared start", %{owner: owner} do
      now = DateTime.utc_now()
      later = now |> DateTime.add(3 * 3600, :second) |> Calendar.strftime("%H:%M")
      soon = now |> DateTime.add(30 * 60, :second) |> Calendar.strftime("%H:%M")

      # Near midnight UTC these land on tomorrow; the rule under test is the
      # hour, so skip rather than assert something about a different day.
      if later > soon do
        tz = %{"time_zone" => "Etc/UTC"}
        refute JoinLinks.counts_now?(event(owner, details: Map.put(tz, "start_time", later)), now)
        assert JoinLinks.counts_now?(event(owner, details: Map.put(tz, "start_time", soon)), now)
      end
    end

    test "a called-off event sends nobody anywhere", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")
      {:ok, _} = Sandbox.set_cancelled(build.id, true)

      assert {:error, :no_link} = JoinLinks.tap(Sandbox.get_build!(build.id), code(build, guest))
    end
  end

  describe "the /j/ routes" do
    test "GET shows a page that records nothing and does not contain the call's address", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")

      conn = get(build_conn(), "/j/#{build.id}-#{code(build, guest)}")
      body = html_response(conn, 200)
      assert body =~ "Join on Zoom"
      assert body =~ ~s(method="post")
      refute body =~ "zoom.us"
      assert CheckIns.get(build.id, key(guest)) == nil
    end

    test "nobody is asked anything: the page goes straight through, and from the app says it is them", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")
      path = "/j/#{build.id}-#{code(build, guest)}"

      page = build_conn() |> get(path) |> html_response(200)
      assert page =~ "<script>document.getElementById('go').submit();</script>"
      refute page =~ ~s(name="me")

      assert build_conn() |> get(path <> "?me=1") |> html_response(200) =~ ~s(name="me" value="1")
    end

    test "the first browser claims the link; any other browser gets in and counts nobody", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")
      path = "/j/#{build.id}-#{code(build, guest)}"

      first = post(build_conn(), path)
      assert redirected_to(first, 302) == @zoom
      browser = first.resp_cookies["mimi_jb"].value
      assert CheckIns.get(build.id, key(guest)) != nil

      # The link as dropped in the group chat, tapped on somebody else's device.
      other = post(build_conn(), path)
      assert redirected_to(other, 302) == @zoom
      assert length(Enum.filter(CheckIns.list(build.id), &(&1.member_key == key(guest)))) == 1

      # Next round: the arrivals are cleared, the claim is not.
      CheckIns.snapshot_and_clear(build.id, Date.to_iso8601(Date.utc_today()))
      assert {:ok, @zoom, :not_them} = JoinLinks.tap(build, code(build, guest), browser: "somebody-else")
      assert CheckIns.get(build.id, key(guest)) == nil
      assert {:ok, @zoom, :recorded} = JoinLinks.tap(build, code(build, guest), browser: browser)
    end

    test "from their own event (me=1) the person counts on any browser", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")
      c = code(build, guest)

      assert {:ok, _, :recorded} = JoinLinks.tap(build, c, browser: "phone")
      CheckIns.snapshot_and_clear(build.id, Date.to_iso8601(Date.utc_today()))
      assert {:ok, _, :recorded} = JoinLinks.tap(build, c, browser: "laptop", known: true)
    end

    test "a refused POST lands on the event, never on the call", %{owner: owner, other: other} do
      build = event(owner)
      conn = post(build_conn(), "/j/#{build.id}-#{code(build, other)}")
      refute redirected_to(conn, 302) =~ "zoom.us"
    end

    test "an unreadable link is a 404", %{} do
      assert build_conn() |> get("/j/nonsense") |> html_response(404) =~ "Link not found"
    end
  end

  describe "the host's list" do
    test "marks who joined, with the time, to a host – without the door being switched on", %{owner: owner, guest: guest} do
      build = event(owner)
      answer(build, guest, "going")
      {:ok, _, :recorded} = JoinLinks.tap(build, code(build, guest))

      payload = %{"going" => [%{"key" => key(guest), "name" => "Guest"}]}

      [p] = CheckIns.mark_here(payload, build, key(owner))["going"]
      assert p["here"] == true
      assert p["here_how"] == "joined"
      assert is_binary(p["here_at"])

      assert CheckIns.mark_here(payload, build, key(guest)) == payload,
             "guests see who joined only when the host shows who is here"
    end
  end
end
