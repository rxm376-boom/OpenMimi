defmodule Autogenesis.ZoomStub do
  @moduledoc """
  A stand-in Zoom at least as strict as the real one on everything these tests
  lean on: meeting bodies are validated (type, start_time's shape, duration),
  registration is refused for a free account, a registrant needs an email and
  a first name, a refresh token works ONCE (Zoom rotates them), and every API
  call needs the current access token.
  """
  use Agent

  def start(opts \\ []) do
    state = %{
      licensed: Keyword.get(opts, :licensed, false),
      calls: [],
      meetings: %{},
      # Unique across tests AND runs: the :auto sandbox keeps every run's rows,
      # and a webhook finds its event by meeting id.
      next_id: 8_000_000_000 + rem(System.os_time(:microsecond), 1_000_000_000),
      access: "access-1",
      refresh: "refresh-1",
      refreshes: 0,
      participants: Keyword.get(opts, :participants, [])
    }

    case Agent.start(fn -> state end, name: __MODULE__) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> Agent.update(pid, fn _ -> state end) && {:ok, pid}
    end
  end

  def calls, do: Agent.get(__MODULE__, &Enum.reverse(&1.calls))
  def meeting(id), do: Agent.get(__MODULE__, &Map.get(&1.meetings, to_string(id)))
  def refreshes, do: Agent.get(__MODULE__, & &1.refreshes)

  def request(opts) do
    Agent.get_and_update(__MODULE__, fn s ->
      s = %{s | calls: [{opts[:method], opts[:url], opts[:json] || opts[:form]} | s.calls]}
      {resp, s} = answer(opts[:method], URI.parse(opts[:url]), opts, s)
      {{:ok, resp}, s}
    end)
  end

  defp answer(:post, %URI{path: "/oauth/token"}, opts, s) do
    form = opts[:form]

    cond do
      not match?([{"authorization", "Basic " <> _} | _], opts[:headers]) ->
        {%{status: 401, body: %{"error" => "invalid_client"}}, s}

      form["grant_type"] == "authorization_code" and form["code"] == "good-code" ->
        {%{status: 200, body: tokens(s)}, s}

      form["grant_type"] == "refresh_token" and form["refresh_token"] == s.refresh ->
        n = s.refreshes + 1
        s = %{s | refreshes: n, access: "access-#{n + 1}", refresh: "refresh-#{n + 1}"}
        {%{status: 200, body: tokens(s)}, s}

      true ->
        {%{status: 400, body: %{"error" => "invalid_grant"}}, s}
    end
  end

  defp answer(:post, %URI{path: "/oauth/revoke"}, _opts, s), do: {%{status: 200, body: %{"status" => "success"}}, s}

  defp answer(method, %URI{path: "/v2" <> path}, opts, s) do
    if bearer(opts) != s.access, do: {%{status: 401, body: %{"code" => 124}}, s}, else: api(method, path, opts, s)
  end

  defp api(:get, "/users/me", _opts, s),
    do: {%{status: 200, body: %{"id" => "zu_1", "email" => "host@zoom.test", "type" => if(s.licensed, do: 2, else: 1)}}, s}

  defp api(:post, "/users/me/meetings", opts, s) do
    body = opts[:json]

    case validate(body) do
      :ok ->
        if get_in(body, ["settings", "approval_type"]) in [0, 1] and not s.licensed do
          {%{status: 400, body: %{"code" => 3000, "message" => "Registration requires a licensed user"}}, s}
        else
          id = to_string(s.next_id)
          m = Map.merge(body, %{"id" => s.next_id, "uuid" => "uuid-#{id}", "join_url" => "https://us02web.zoom.us/j/#{id}"})
          {%{status: 201, body: m}, %{s | next_id: s.next_id + 1, meetings: Map.put(s.meetings, id, m)}}
        end

      {:error, why} ->
        {%{status: 400, body: %{"code" => 300, "message" => why}}, s}
    end
  end

  defp api(:patch, "/meetings/" <> id, opts, s) do
    cond do
      not Map.has_key?(s.meetings, id) -> {%{status: 404, body: %{"code" => 3001}}, s}
      validate(opts[:json]) != :ok -> {%{status: 400, body: %{"code" => 300}}, s}
      true -> {%{status: 204, body: ""}, %{s | meetings: Map.update!(s.meetings, id, &Map.merge(&1, opts[:json]))}}
    end
  end

  defp api(:delete, "/meetings/" <> id, _opts, s) do
    if Map.has_key?(s.meetings, id),
      do: {%{status: 204, body: ""}, %{s | meetings: Map.delete(s.meetings, id)}},
      else: {%{status: 404, body: %{"code" => 3001}}, s}
  end

  defp api(:post, "/meetings/" <> rest, opts, s) do
    [id, "registrants"] = String.split(rest, "/")
    m = Map.get(s.meetings, id)
    b = opts[:json]

    cond do
      is_nil(m) -> {%{status: 404, body: %{"code" => 3001}}, s}
      get_in(m, ["settings", "approval_type"]) not in [0, 1] -> {%{status: 400, body: %{"code" => 3000}}, s}
      not (is_binary(b["email"]) and b["email"] =~ "@") -> {%{status: 400, body: %{"code" => 300}}, s}
      not (is_binary(b["first_name"]) and b["first_name"] != "") -> {%{status: 400, body: %{"code" => 300}}, s}
      true -> {%{status: 201, body: %{"registrant_id" => "reg-" <> b["email"], "join_url" => "https://us02web.zoom.us/w/#{id}?tk=" <> b["email"]}}, s}
    end
  end

  defp api(:get, "/past_meetings/" <> _rest, _opts, s),
    do: {%{status: 200, body: %{"participants" => s.participants, "next_page_token" => ""}}, s}

  defp api(_, _, _, s), do: {%{status: 404, body: %{"code" => 404}}, s}

  defp validate(%{"topic" => t, "type" => type} = b) when is_binary(t) and type in [1, 2, 3, 8] do
    cond do
      type == 2 and not (is_binary(b["start_time"]) and b["start_time"] =~ ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$/) -> {:error, "start_time"}
      type == 2 and not is_integer(b["duration"]) -> {:error, "duration"}
      true -> :ok
    end
  end

  defp validate(_), do: {:error, "body"}

  defp tokens(s), do: %{"access_token" => s.access, "refresh_token" => s.refresh, "expires_in" => 3599, "scope" => "meeting:write"}

  defp bearer(opts) do
    Enum.find_value(opts[:headers] || [], fn
      {"authorization", "Bearer " <> t} -> t
      _ -> nil
    end)
  end
end

defmodule Autogenesis.ZoomCallsTest do
  @moduledoc """
  CALLS-PLAN §3 and §4 against the stand-in Zoom above: connecting, token
  rotation (never two refreshes), creating the event's meeting from each kind
  of event, keeping it in step, registration on a guest's first tap, the
  signed webhooks, attendance matching (never by name), and the members-only
  rule for recordings.
  """
  use ExUnit.Case

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]

  alias Autogenesis.{CallAttendance, CallRecordings, Calls, CheckIns, JoinLinks, Repo, Rsvps, Sandbox, ZoomStub}
  alias Autogenesis.Accounts.LinkedAccount
  alias Autogenesis.Integrations.Zoom

  @endpoint AutogenesisWeb.Endpoint
  @secret "test-zoom-secret"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    before_transport = Application.get_env(:autogenesis, :zoom_transport)
    before_cfg = Application.get_env(:autogenesis, Zoom, [])
    Application.put_env(:autogenesis, :zoom_transport, ZoomStub)
    Application.put_env(:autogenesis, Zoom, Keyword.merge(before_cfg, client_id: "cid", client_secret: "csecret", redirect_uri: "http://localhost:4000/auth/zoom/callback", webhook_secret: @secret))

    on_exit(fn ->
      if before_transport, do: Application.put_env(:autogenesis, :zoom_transport, before_transport), else: Application.delete_env(:autogenesis, :zoom_transport)
      Application.put_env(:autogenesis, Zoom, before_cfg)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    {:ok, _} = ZoomStub.start()
    %{host: user("host"), guest: user("guest")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "zoom-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp connect!(u) do
    {:ok, url} = Zoom.authorize_url(u.id)
    state = url |> URI.parse() |> Map.get(:query) |> URI.decode_query() |> Map.fetch!("state")
    {:ok, _, "host@zoom.test"} = Zoom.connect("good-code", state)
  end

  # The event's own day: its clock is America/Chicago (below), and a call is
  # "on the day" by that clock – the UTC date is tomorrow there every evening.
  defp event_today, do: "America/Chicago" |> DateTime.now!() |> DateTime.to_date()

  defp event(host, opts \\ []) do
    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "Book club",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: host.id,
        title: "Book club"
      })

    case Keyword.get(opts, :shape, :dated) do
      :dated -> {:ok, _} = Sandbox.set_lifecycle(b.id, "dated", Date.to_iso8601(Keyword.get(opts, :day, Date.add(Date.utc_today(), 3))))
      :weekly -> {:ok, _} = Sandbox.set_lifecycle(b.id, "recurring", "weekly:thu")
    end

    details = Map.merge(%{"channel" => "virtual", "start_time" => "19:00", "end_time" => "20:30", "time_zone" => "America/Chicago"}, Keyword.get(opts, :details, %{}))
    {:ok, _} = Sandbox.set_event_details(b.id, details)
    Sandbox.get_build!(b.id)
  end

  describe "connecting" do
    test "stores the account with its tokens sealed, never in the clear", %{host: host} do
      connect!(host)
      row = Repo.get_by!(LinkedAccount, user_id: host.id, provider: "zoom")
      assert row.display_name == "host@zoom.test"
      refute row.access_token =~ "access-1"
      refute row.refresh_token =~ "refresh-1"
      assert {:ok, "access-1"} = Zoom.access_token(host.id)
    end

    test "a tampered or foreign state never connects anybody", %{host: host} do
      assert {:error, :bad_state} = Zoom.connect("good-code", "forged")
      refute Zoom.connected?(host.id)
    end

    test "Zoom rotates refresh tokens: two refreshes racing make ONE refresh, and the connection survives", %{host: host} do
      connect!(host)
      expire!(host)

      results = 1..2 |> Enum.map(fn _ -> Task.async(fn -> Zoom.access_token(host.id) end) end) |> Enum.map(&Task.await/1)

      assert Enum.all?(results, &match?({:ok, "access-2"}, &1)), inspect(results)
      assert ZoomStub.refreshes() == 1
      assert Zoom.connected?(host.id)
    end

    test "a refresh Zoom refuses (they removed the app) drops the connection", %{host: host} do
      connect!(host)
      expire!(host)
      Agent.update(ZoomStub, &%{&1 | refresh: "something-else"})

      assert {:error, :revoked} = Zoom.access_token(host.id)
      refute Zoom.connected?(host.id)
    end
  end

  defp expire!(u) do
    Repo.get_by!(LinkedAccount, user_id: u.id, provider: "zoom")
    |> Ecto.Changeset.change(expires_at: DateTime.utc_now() |> DateTime.add(-10, :second) |> DateTime.truncate(:second))
    |> Repo.update!()
  end

  describe "creating the event's meeting" do
    test "a one-day timed event gets a scheduled meeting on its own clock; a free account gets it without registration", %{host: host} do
      connect!(host)
      build = event(host)

      assert {:ok, updated} = Calls.create(build, host.id, "settings")
      row = Calls.get(build.id)
      m = ZoomStub.meeting(row["meeting_id"])

      assert m["type"] == 2
      assert m["start_time"] == "#{Date.to_iso8601(Date.add(Date.utc_today(), 3))}T19:00:00"
      assert m["duration"] == 90
      assert m["timezone"] == "America/Chicago"
      assert m["settings"]["registrants_email_notification"] == false, "guests hear from their host, never from Zoom"
      assert m["settings"]["approval_type"] == 2
      assert row["registration"] == false
      assert Enum.count(ZoomStub.calls(), fn {m, u, _} -> m == :post and u =~ "/users/me/meetings" end) == 1
      assert updated.join_url == m["join_url"]
      assert Calls.managed?(updated)
    end

    test "a series gets ONE standing meeting – the club's link for good", %{host: host} do
      connect!(host)
      build = event(host, shape: :weekly)
      {:ok, _} = Calls.create(build, host.id)
      assert ZoomStub.meeting(Calls.get(build.id)["meeting_id"])["type"] == 3
    end

    test "refuses, in words, when it cannot", %{host: host, guest: guest} do
      build = event(host)
      assert {:error, "Connect Zoom" <> _} = Calls.create(build, host.id)

      connect!(host)
      assert {:error, "Only a host" <> _} = Calls.create(build, guest.id)

      {:ok, in_person} = Sandbox.set_event_details(build.id, %{"channel" => "in_person"})
      assert {:error, "Make it an online event" <> _} = Calls.create(in_person, host.id)
    end

    test "the offer follows the host's situation", %{host: host} do
      build = event(host)
      assert Calls.offer(build, host.id) == "connect"
      connect!(host)
      assert Calls.offer(build, host.id) == "create"
      {:ok, updated} = Calls.create(build, host.id)
      assert Calls.offer(updated, host.id) == "created"
    end
  end

  describe "keeping it in step" do
    test "a new time is patched; called off deletes WITHOUT Zoom's email; put back on makes a new one", %{host: host} do
      connect!(host)
      {:ok, build} = Calls.create(event(host), host.id)
      mid = Calls.get(build.id)["meeting_id"]

      {:ok, moved} = Sandbox.set_event_details(build.id, %{"start_time" => "18:30"})
      assert :ok = Calls.sync(moved)
      assert ZoomStub.meeting(mid)["start_time"] =~ "T18:30:00"

      {:ok, off} = Sandbox.set_cancelled(build.id, true)
      assert :ok = Calls.sync(off)
      assert ZoomStub.meeting(mid) == nil

      {_, url, _} = ZoomStub.calls() |> Enum.find(fn {m, _, _} -> m == :delete end)
      assert url =~ "schedule_for_reminder=false"
      assert url =~ "cancel_meeting_reminder=false"

      {:ok, on} = Sandbox.set_cancelled(build.id, false)
      assert :ok = Calls.sync(on)
      back = Sandbox.get_build!(build.id)
      new_mid = Calls.get(build.id)["meeting_id"]
      refute new_mid == mid
      assert back.join_url == ZoomStub.meeting(new_mid)["join_url"]
    end

    test "a host who pastes their own link takes it back – Mimi stops touching it", %{host: host} do
      connect!(host)
      {:ok, build} = Calls.create(event(host), host.id)
      {:ok, own} = Sandbox.set_event_details(build.id, %{"join_url" => "https://meet.google.com/abc-defg", "start_time" => "20:00"})

      refute Calls.managed?(own)
      patches = Enum.count(ZoomStub.calls(), fn {m, _, _} -> m == :patch end)
      assert :ok = Calls.sync(own)
      assert Enum.count(ZoomStub.calls(), fn {m, _, _} -> m == :patch end) == patches
    end
  end

  describe "a guest's own Zoom link" do
    test "even a paid host's meeting takes no registration – its plain link must open straight into the call", %{host: host} do
      Agent.update(ZoomStub, &%{&1 | licensed: true})
      connect!(host)
      {:ok, build} = Calls.create(event(host), host.id)

      assert Calls.get(build.id)["registration"] == false
      assert ZoomStub.meeting(Calls.get(build.id)["meeting_id"])["settings"]["approval_type"] == 2
      refute Enum.any?(ZoomStub.calls(), fn {m, u, _} -> m == :post and u =~ "/registrants" end)
    end

    test "without registration the tap goes to the meeting's link", %{host: host, guest: guest} do
      connect!(host)
      {:ok, build} = Calls.create(event(host), host.id)
      :ok = Sandbox.add_member(build, guest.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(guest.id), %{"status" => "going"})

      assert {:ok, url, _} = JoinLinks.tap(build, JoinLinks.code_for(build.id, to_string(guest.id)))
      assert url == build.join_url
    end
  end

  describe "the webhook" do
    defp signed_post(body) do
      raw = Jason.encode!(body)
      ts = to_string(System.system_time(:second))
      sig = "v0=" <> (:crypto.mac(:hmac, :sha256, @secret, "v0:#{ts}:#{raw}") |> Base.encode16(case: :lower))

      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-zm-request-timestamp", ts)
      |> put_req_header("x-zm-signature", sig)
      |> post("/webhooks/zoom", raw)
    end

    test "answers Zoom's endpoint check with the token's HMAC" do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/webhooks/zoom", Jason.encode!(%{"event" => "endpoint.url_validation", "payload" => %{"plainToken" => "abc"}}))

      body = json_response(conn, 200)
      assert body["plainToken"] == "abc"
      assert body["encryptedToken"] == :crypto.mac(:hmac, :sha256, @secret, "abc") |> Base.encode16(case: :lower)
    end

    test "refuses anything unsigned, or signed with the wrong secret" do
      raw = Jason.encode!(%{"event" => "app_deauthorized", "payload" => %{"user_id" => "zu_1"}})

      assert build_conn() |> put_req_header("content-type", "application/json") |> post("/webhooks/zoom", raw) |> response(401)

      assert build_conn()
             |> put_req_header("content-type", "application/json")
             |> put_req_header("x-zm-request-timestamp", to_string(System.system_time(:second)))
             |> put_req_header("x-zm-signature", "v0=deadbeef")
             |> post("/webhooks/zoom", raw)
             |> response(401)
    end

    test "app_deauthorized drops the connection", %{host: host} do
      connect!(host)
      assert signed_post(%{"event" => "app_deauthorized", "payload" => %{"user_id" => "zu_1"}}) |> response(200)
      refute Zoom.connected?(host.id)
    end

    test "a joined participant is recorded by email – and never by a name that merely matches", %{host: host, guest: guest} do
      connect!(host)
      {:ok, build} = Calls.create(event(host, day: event_today()), host.id)
      :ok = Sandbox.add_member(build, guest.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(guest.id), %{"status" => "going"})
      mid = Calls.get(build.id)["meeting_id"]
      now = DateTime.utc_now() |> DateTime.to_iso8601()

      by_name = %{"id" => mid, "participant" => %{"user_name" => "Guest", "email" => "", "join_time" => now}}
      assert :ignored = CallAttendance.participant(:joined, by_name)
      assert CheckIns.get(build.id, to_string(guest.id)) == nil

      assert signed_post(%{
               "event" => "meeting.participant_joined",
               "payload" => %{"object" => %{"id" => mid, "participant" => %{"user_name" => "G", "email" => guest.email, "join_time" => now}}}
             })
             |> response(200)

      assert CheckIns.get(build.id, to_string(guest.id)).method == "zoom"
    end

    test "the report adds up each person's time across rejoins", %{host: host, guest: guest} do
      connect!(host)
      {:ok, build} = Calls.create(event(host, day: event_today()), host.id)
      :ok = Sandbox.add_member(build, guest.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(guest.id), %{"status" => "maybe"})

      rows = [
        %{"user_email" => guest.email, "duration" => 1200, "join_time" => "2026-09-26T19:00:00Z", "leave_time" => "2026-09-26T19:20:00Z"},
        %{"user_email" => guest.email, "duration" => 1500, "join_time" => "2026-09-26T19:25:00Z", "leave_time" => "2026-09-26T19:50:00Z"},
        %{"name" => "Somebody", "user_email" => "", "duration" => 60}
      ]

      assert %{"email" => 2, "none" => 1} = CallAttendance.report(build, rows)
      assert CallAttendance.minutes(build)[to_string(guest.id)] == 45
    end
  end

  describe "the other doors" do
    test "Ask Mimi's card: offered for an online event with no link, refused in words otherwise", %{host: host} do
      build = event(host)
      assert {:ok, %{"kind" => "zoom", "confirm" => %{"ok" => "Create it"}}} = Autogenesis.HostCard.card("zoom", nil, build)

      connect!(host)
      {:ok, made} = Calls.create(build, host.id)
      assert {:error, "It already has its Zoom meeting" <> _} = Autogenesis.HostCard.card("zoom", nil, made)

      {:ok, room} = Sandbox.set_event_details(build.id, %{"channel" => "in_person"})
      assert {:error, "It's an in-person event" <> _} = Autogenesis.HostCard.card("zoom", nil, room)
    end

    test "Mimi's [[zoom]] in an answer becomes the card, and leaves the text", %{host: host} do
      build = event(host)
      ctx = %{build: build, owner?: true, today: Date.utc_today(), user_id: host.id}

      {clean, cards} =
        AutogenesisWeb.BuildChannel.Editing.extract_assistant_actions("I can set that up. [[zoom]]", ["zoom"], ctx)

      assert clean == "I can set that up."
      assert [%{"kind" => "zoom"}] = cards
    end

    test "the desk's link chip says what Zoom can do, and its button makes the meeting", %{host: host} do
      build = event(host)
      socket = %Phoenix.Socket{assigns: %{user_id: host.id, device_locale: nil}}

      link = fn facts -> Enum.find(List.wrap(facts["facts"]) ++ List.wrap(facts["form"]), &(&1["key"] == "link")) end
      assert {:reply, {:ok, %{facts: before}}, _} = AutogenesisWeb.UserChannel.handle_in("set_build_facts", %{"build_id" => build.id}, socket)
      assert link.(before)["zoom"] == "connect"

      connect!(host)
      assert {:reply, {:ok, %{facts: now}}, _} = AutogenesisWeb.UserChannel.handle_in("set_build_facts", %{"build_id" => build.id}, socket)
      assert link.(now)["zoom"] == "create"

      assert {:reply, {:ok, %{facts: after_}}, _} =
               AutogenesisWeb.UserChannel.handle_in("set_build_facts", %{"build_id" => build.id, "create_call" => true}, socket)

      assert Sandbox.get_build!(build.id).join_url =~ "zoom.us"
      assert link.(after_)["zoom"] == nil, "a link is there now – nothing to offer"
    end
  end

  describe "recordings" do
    test "the best MP4 view is the one copied" do
      files = [
        %{"file_type" => "M4A", "download_url" => "a", "recording_type" => "audio_only"},
        %{"file_type" => "MP4", "download_url" => "g", "recording_type" => "gallery_view", "status" => "completed"},
        %{"file_type" => "MP4", "download_url" => "s", "recording_type" => "shared_screen_with_speaker_view", "status" => "completed"}
      ]

      assert CallRecordings.pick(files)["download_url"] == "s"
      assert CallRecordings.pick([%{"file_type" => "M4A", "download_url" => "a"}]) == nil
    end

    test "a recording of a meeting Mimi did not make, or with the switch off, is left alone", %{host: host} do
      assert {:ok, :not_ours} = CallRecordings.completed(%{"id" => "999", "recording_files" => []}, "t")

      connect!(host)
      {:ok, build} = Calls.create(event(host), host.id)
      CallRecordings.set(build, false)
      mid = Calls.get(build.id)["meeting_id"]
      assert {:ok, :switched_off} = CallRecordings.completed(%{"id" => mid, "uuid" => "u1", "recording_files" => []}, "t")
    end

    test "a call recording never reaches a public memory", %{host: host} do
      build = event(host)
      source = Autogenesis.Memories.platform_source()
      base = %{"created_by" => host.id, "created_at" => "2026-09-26T20:00:00Z"}
      :ok = Autogenesis.Collections.insert(build.id, source, Map.merge(base, %{"id" => "r1", "image_url" => "https://iframe.videodelivery.net/abc", "kind" => "video", "from" => "zoom"}))
      :ok = Autogenesis.Collections.insert(build.id, source, Map.merge(base, %{"id" => "p1", "image_url" => "https://example.com/p.jpg", "kind" => "image"}))

      items = Autogenesis.Memories.items(Sandbox.get_build!(build.id))
      assert Enum.any?(items, &(&1["from"] == "zoom")), "members still see it"

      refute Enum.any?(Autogenesis.PublicMemories.public_items(Sandbox.get_build!(build.id)), &(&1["from"] == "zoom"))
    end
  end
end
