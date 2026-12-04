defmodule AutogenesisWeb.PrivacyEgressTest do
  @moduledoc """
  WHAT STATE REACHES WHICH VIEWER (Sep 16 2026) — three leaks at egress, each
  tested through the viewer the channel really builds (`Writes.scope_viewer`,
  or a joined socket), never a hand-made `roles: []` map: that map is the one
  shape no joined socket carries, and it is why the default contact redaction
  passed review for a year without ever firing.

    1. Date-poll voter names ignored the event's guest-list gate.
    2. The default contact redaction trusted every viewer holding a role, and
       every viewer holds one.
    3. The Q&A cut found rows by collection name only, so a query into any
       other target shipped every pending question.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{GuestNames, Repo, Sandbox, StateProjection}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Writes

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "pe-#{stamp()}@example.com"})
    %{owner: owner}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp page(children, extra \\ %{}) do
    Map.merge(
      %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => children}},
        "state" => %{},
        "actions" => %{}
      },
      extra
    )
  end

  defp create(owner, ast) do
    {:ok, build} =
      Sandbox.create_build(%{prompt: "privacy", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Privacy"})

    build
  end

  # The egress every state push takes, with the socket assigns the join sets.
  defp egress(state, build, member_id) do
    build = Sandbox.get_build!(build.id)
    ast = Jason.decode!(build.raw_code)

    socket = %Phoenix.Socket{
      assigns: %{
        scope_viewer: Writes.scope_viewer(member_id, build),
        scope_config: Writes.scopes_for(build),
        guest_names: GuestNames.egress(ast)
      }
    }

    Writes.project_for_socket(state, socket)
  end

  @poll %{"type" => "DatePoll", "collection" => "date_votes", "options" => "$state.days"}

  defp votes(owner) do
    [
      %{"id" => "v1", "date" => "2026-10-01", "voter_key" => "#{owner.id}:2026-10-01", "name" => "Olive", "created_by" => owner.id},
      %{"id" => "v2", "date" => "2026-10-01", "voter_key" => "g-ann:2026-10-01", "name" => "Ann", "created_by" => "g-ann"},
      %{"id" => "v3", "date" => "2026-10-02", "voter_key" => "g-bo:2026-10-02", "name" => "Bo", "created_by" => "g-bo"}
    ]
  end

  # ── 1. date poll voters ────────────────────────────────────────────────

  describe "date-poll voter names follow the guest-list gate" do
    test "the web allowlist and the core walk name the same collections" do
      ast = page([@poll, %{"type" => "Section", "children" => [%{"type" => "DatePoll", "options" => []}]}])
      assert Enum.sort(GuestNames.date_poll_collections(ast)) == Enum.sort(Writes.date_poll_collections(ast))
      assert Enum.sort(GuestNames.date_poll_collections(ast)) == ["date_votes"]
    end

    test "a guest on a hosts-only list gets dates and `mine`, no names and no one else's id", %{owner: owner} do
      build = create(owner, page([@poll]))
      {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_list" => "hosts"})
      state = %{"date_votes" => votes(owner)}

      rows = egress(state, build, "g-ann")["date_votes"]
      # counts unchanged
      assert Enum.map(rows, & &1["date"]) == ["2026-10-01", "2026-10-01", "2026-10-02"]
      refute Enum.any?(rows, &Map.has_key?(&1, "name"))
      refute Enum.any?(rows, &Map.has_key?(&1, "created_by"))
      assert Enum.map(rows, & &1["mine"]) == [false, true, false]
      # only the viewer's own row keeps its voter_key (an older app finds its vote by it)
      assert Enum.map(rows, &Map.get(&1, "voter_key")) == [nil, "g-ann:2026-10-01", nil]
    end

    test "the host still gets every name", %{owner: owner} do
      build = create(owner, page([@poll]))
      {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_list" => "hosts"})

      rows = egress(%{"date_votes" => votes(owner)}, build, owner.id)["date_votes"]
      assert Enum.map(rows, & &1["name"]) == ["Olive", "Ann", "Bo"]
      assert Enum.map(rows, & &1["mine"]) == [true, false, false]
    end

    test "an open list shows a guest the names", %{owner: owner} do
      build = create(owner, page([@poll]))
      rows = egress(%{"date_votes" => votes(owner)}, build, "g-ann")["date_votes"]
      assert Enum.map(rows, & &1["name"]) == ["Olive", "Ann", "Bo"]
    end

    test "a query target, a data_source and a derived copy are cut too", %{owner: owner} do
      ast =
        page([Map.put(@poll, "data_source", "$state.poll_rows")], %{
          "actions" => %{"load" => %{"type" => "collection_query", "collection" => "date_votes", "target" => "poll_rows"}},
          "derived_keys" => %{"sorted_votes" => %{"from" => "array_sort", "source" => "poll_rows", "by" => "date"}}
        })

      build = create(owner, ast)
      {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_list" => "hosts"})
      out = egress(%{"poll_rows" => votes(owner), "sorted_votes" => votes(owner)}, build, "g-bo")

      for key <- ["poll_rows", "sorted_votes"] do
        refute Enum.any?(out[key], &Map.has_key?(&1, "name")), "#{key} leaked a name"
      end
    end

    test "answering an RSVP re-pushes the names when the list opens on an answer", %{owner: owner} do
      ast = page([@poll, %{"type" => "Rsvp", "title" => "In?"}], %{"state" => %{"date_votes" => votes(owner), "days" => []}})
      build = create(owner, ast)
      {:ok, build} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(9) |> Date.to_iso8601())
      {:ok, build} = Sandbox.set_event_details(build.id, %{"guest_list" => "rsvp"})

      {:ok, gsock} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      {:ok, reply, gsock} = subscribe_and_join(gsock, "build:#{build.id}", %{"share_token" => build.share_token})

      joined = get_in(reply, [:state, "date_votes"]) || []
      assert length(joined) == 3
      refute Enum.any?(joined, &Map.has_key?(&1, "name"))

      ref = push(gsock, "set_participant", %{"name" => "Cy", "email" => "cy-#{stamp()}@example.com"})
      assert_reply ref, :ok, _
      ref = push(gsock, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :ok, _, 2_000

      assert named_push?(2_000), "no state push carried the voter names after the answer"
    end
  end

  defp named_push?(timeout) do
    receive do
      %Phoenix.Socket.Message{event: "state_updated", payload: %{state: %{"date_votes" => rows}}} ->
        if Enum.any?(rows, &(&1["name"] == "Ann")), do: true, else: named_push?(timeout)

      _other ->
        named_push?(timeout)
    after
      timeout -> false
    end
  end

  # ── 2. default contact redaction ───────────────────────────────────────

  @door [
    %{"id" => "d1", "name" => "Ann", "email" => "ann@example.com", "phone" => "07700 900001", "created_by" => "g-ann",
      "address" => "12 Elm St", "email_sent" => true, "has_email" => true},
    %{"id" => "d2", "name" => "Bo", "email" => "bo@example.com", "contact_email" => "b@x.com", "created_by" => "g-bo"}
  ]

  describe "the default contact redaction" do
    test "a joined viewer the channel builds is untrusted; the hosting team is not", %{owner: owner} do
      build = create(owner, page([]))
      refute StateProjection.pii_trusted?(Writes.scope_viewer("g-lurker", build))
      assert StateProjection.pii_trusted?(Writes.scope_viewer(owner.id, build))

      {:ok, _} = Autogenesis.Participants.upsert(build.id, "g-named", %{"name" => "Named"})
      named = Writes.scope_viewer("g-named", build)
      assert named.role == "participant"
      refute StateProjection.pii_trusted?(named)

      # A page cannot declare its way to trust: there are no custom roles.
      refute StateProjection.pii_trusted?(%{owner?: false, roles: ["staff"], role: "staff", caller_id: "x"})
      assert StateProjection.pii_trusted?(%{owner?: false, roles: ["participant", "host"], role: "participant", caller_id: "x"})
    end

    test "a guest loses other people's email and phone; address, email_sent and flags are untouched", %{owner: owner} do
      build = create(owner, page([]))
      [ann, bo] = egress(%{"door_list" => @door}, build, "g-cy")["door_list"]

      refute Map.has_key?(ann, "email")
      refute Map.has_key?(ann, "phone")
      refute Map.has_key?(bo, "contact_email")
      assert ann["address"] == "12 Elm St"
      assert ann["email_sent"] == true
      assert ann["has_email"] == true
      assert ann["name"] == "Ann"
    end

    test "each person keeps their own row, and the host keeps everything", %{owner: owner} do
      build = create(owner, page([]))
      [ann, bo] = egress(%{"door_list" => @door}, build, "g-ann")["door_list"]
      assert ann["email"] == "ann@example.com"
      refute Map.has_key?(bo, "email")

      assert egress(%{"door_list" => @door}, build, owner.id)["door_list"] == @door
    end

    test "matcher: exact names and suffixes, never a substring" do
      for f <- ~w(email phone phone_number mobile contact_email guest_phone emailAddress) do
        assert StateProjection.pii_field?(f), f
      end

      for f <- ~w(address stop_address email_sent phones_count has_phone is_email stack_mobile name) do
        refute StateProjection.pii_field?(f), f
      end
    end

    test "a carpool opts in: joined people read each other's numbers, an anonymous link-holder does not", %{owner: owner} do
      ast = page([], %{"scopes" => %{"rides" => %{"hide_fields" => %{"phone" => %{"read_roles" => ["participant"]}}}}})
      build = create(owner, ast)
      rides = [%{"id" => "r1", "driver" => "Ann", "phone" => "07700 900001", "created_by" => "g-ann"}]

      {:ok, _} = Autogenesis.Participants.upsert(build.id, "g-rider", %{"name" => "Rider"})
      assert [%{"phone" => "07700 900001"}] = egress(%{"rides" => rides}, build, "g-rider")["rides"]
      refute Map.has_key?(hd(egress(%{"rides" => rides}, build, "g-lurker")["rides"]), "phone")
    end

    test "launch-party: a guest never receives the door list's emails, the host does", %{owner: owner} do
      tpl = "priv/templates/launch-party.json" |> File.read!() |> Jason.decode!()
      build = create(owner, tpl["ast"])
      rows = [%{"id" => "d1", "name" => "Ann", "email" => "ann@example.com", "created_by" => "g-ann"}]

      refute Map.has_key?(hd(egress(%{"door_list" => rows}, build, "g-bo")["door_list"]), "email")
      assert hd(egress(%{"door_list" => rows}, build, owner.id)["door_list"])["email"] == "ann@example.com"
      # the street is no longer page state
      refute tpl["ast"]["state"]["place_line"] =~ ~r/\d/
    end

    test "the join reply itself: a guest socket receives no emails", %{owner: owner} do
      build = create(owner, page([], %{"state" => %{"door_list" => @door}}))

      {:ok, gsock} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      {:ok, reply, _} = subscribe_and_join(gsock, "build:#{build.id}", %{"share_token" => build.share_token})
      rows = get_in(reply, [:state, "door_list"])
      assert length(rows) == 2
      refute Enum.any?(rows, &Map.has_key?(&1, "email"))

      {:ok, oreply, _} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

      assert Enum.map(get_in(oreply, [:state, "door_list"]), & &1["email"]) == ["ann@example.com", "bo@example.com"]
    end
  end

  # ── 3. questions through another target ────────────────────────────────

  describe "a QABox bound through a renamed query target" do
    setup %{owner: owner} do
      ast =
        page([%{"type" => "QABox", "collection" => "questions", "data_source" => "$state.qa_rows"}], %{
          "actions" => %{"load" => %{"type" => "collection_query", "collection" => "questions", "target" => "qa_rows"}},
          "derived_keys" => %{"qa_sorted" => %{"from" => "array_sort", "source" => "qa_rows", "by" => "created_at"}}
        })

      rows = [
        %{"id" => "q1", "question" => "Parking?", "answer" => "Yes", "answered" => true, "created_by" => "g-a", "name" => "Ann", "identity" => "hosts"},
        %{"id" => "q2", "question" => "Secret?", "answer" => "", "answered" => false, "created_by" => "g-b", "name" => "Bo", "identity" => "hosts"}
      ]

      %{build: create(owner, ast), ast: ast, rows: rows}
    end

    test "a guest still gets only the answered question, on the target and its derived copy", %{build: build, rows: rows} do
      out = egress(%{"qa_rows" => rows, "qa_sorted" => rows}, build, "g-c")
      assert Enum.map(out["qa_rows"], & &1["id"]) == ["q1"]
      assert Enum.map(out["qa_sorted"], & &1["id"]) == ["q1"]
      refute Map.has_key?(hd(out["qa_rows"]), "name")
    end

    test "negative control: the collection-name-only map the cut used to read lets it through", %{ast: ast, rows: rows} do
      viewer = %{owner?: false, roles: ["guest"], caller_id: "g-c"}
      old = GuestNames.scrub_state(%{"qa_rows" => rows}, GuestNames.map(ast), viewer)
      assert length(old["qa_rows"]) == 2
    end

    test "the report counts what the alternate target dropped", %{ast: ast, rows: rows} do
      viewer = %{owner?: false, roles: ["guest"], caller_id: "g-c"}
      report = GuestNames.redaction_report(%{"qa_rows" => rows}, GuestNames.egress(ast), viewer, Map.keys(GuestNames.map(ast)))
      assert report.qa_alias_rows == 1
    end
  end
end
