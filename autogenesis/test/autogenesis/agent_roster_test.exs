defmodule Autogenesis.AgentRosterTest do
  use ExUnit.Case

  alias Autogenesis.{
    Accounts,
    AgentRoster,
    CheckIns,
    EventBans,
    Participants,
    Repo,
    Rsvps,
    Sandbox
  }

  alias Autogenesis.Notifications.Delivery

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    {:ok, host} = Accounts.register_user(%{email: "door-#{Ecto.UUID.generate()}@example.org"})

    {:ok, candidate} =
      Accounts.register_user(%{email: "invite-#{Ecto.UUID.generate()}@example.org"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "Party",
        title: "Party",
        owner_id: host.id,
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.utc_today()))
    {:ok, _} = Sandbox.set_event_details(build.id, %{"check_in" => true})
    token = "guest:" <> Ecto.UUID.generate()
    mail = "sam-#{Ecto.UUID.generate()}@example.org"
    {:ok, _} = Participants.upsert(build.id, token, %{"name" => "Sam", "email" => mail})
    {:ok, _} = Rsvps.set(build.id, token, %{"status" => "going", "note" => "Private door note"})

    actor = %{
      user_id: host.id,
      grant_id: System.unique_integer([:positive]),
      scopes: ~w(events:write events:share events:roster messages:send)
    }

    %{
      build: Sandbox.get_build!(build.id),
      token: token,
      mail: mail,
      actor: actor,
      candidate: candidate
    }
  end

  defp call(c, name, args, actor \\ nil),
    do: AgentRoster.call(name, Map.put(args, "event_id", c.build.id), actor || c.actor)

  defp manage(c, k, change, actor \\ nil),
    do: call(c, "manage_event_people", %{"idempotency_key" => k, "change" => change}, actor)

  defp roster(c), do: call(c, "list_event_people", %{"view" => "roster"})

  test "attendance permissions project an opaque person handle and never return the native credentials or the full guest export",
       c do
    assert {:ok, %{"members" => members} = list} = roster(c)
    sam = Enum.find(members, &(&1["signature_name"] == "Sam"))
    assert is_binary(sam["person"])
    text = Jason.encode!(list)
    for private <- [c.token, c.mail, "Private door note"], do: refute(text =~ private)
    assert {:ok, door} = call(c, "list_event_people", %{"view" => "check_in"})
    refute Jason.encode!(door) =~ c.token
    refute Enum.any?(door["guests"], &Map.has_key?(&1, "code"))

    assert {:error, "insufficient_scope", _} = call(c, "export_event_guest_list", %{})
    exporting = %{c.actor | scopes: ["events:roster:export"]}
    assert {:ok, %{"content" => csv}} = call(c, "export_event_guest_list", %{}, exporting)
    assert csv =~ c.mail
    assert csv =~ "Private door note"
    refute csv =~ c.token

    assert {:error, "forbidden", _} =
             call(c, "list_event_people", %{"view" => "roster"}, %{
               c.actor
               | user_id: c.candidate.id
             })

    assert {:error, "insufficient_scope", _} =
             call(c, "list_event_people", %{"view" => "roster"}, %{
               c.actor
               | scopes: ["events:read"]
             })
  end

  test "marking an arrival, editing an RSVP and undo work on the native door and reject another grant's handle",
       c do
    {:ok, %{"members" => members}} = roster(c)
    sam = Enum.find(members, &(&1["signature_name"] == "Sam"))
    check = %{"op" => "check_in_member", "person" => sam["person"], "party" => 2}

    assert {:error, "invalid_handle", _} =
             manage(c, "wrong", check, %{c.actor | grant_id: c.actor.grant_id + 1})

    assert {:ok, %{"check_in_id" => id, "receipt_id" => receipt}} = manage(c, "arrived", check)
    assert {:ok, %{"receipt_id" => ^receipt}} = manage(c, "arrived", check)
    assert [%{party: 2}] = CheckIns.list(c.build.id)
    assert {:ok, _} = manage(c, "undo", %{"op" => "undo_check_in", "check_in_id" => id})
    assert [] = CheckIns.list(c.build.id)

    assert {:ok, _} =
             manage(c, "maybe", %{
               "op" => "set_rsvp",
               "person" => sam["person"],
               "status" => "maybe"
             })

    assert Rsvps.get(c.build.id, c.token).status == "maybe"
  end

  test "join approval and ban decisions use the host's native event scope and retained membership rules",
       c do
    Repo.insert!(%Delivery{
      user_id: c.actor.user_id,
      build_id: c.build.id,
      topic: "join_request",
      message: "asked to join",
      data: %{"requester_id" => c.candidate.id},
      inserted_at: DateTime.utc_now()
    })

    assert {:ok, %{"join_requests" => [%{"request" => request}]}} =
             call(c, "list_event_people", %{"view" => "admissions"})

    op = %{"op" => "answer_join_request", "request" => request, "approve" => true}

    assert {:error, "insufficient_scope", _} =
             manage(c, "no", op, %{c.actor | scopes: ["events:roster"]})

    assert {:ok, %{"handled" => "approved"}} = manage(c, "join", op)
    assert Sandbox.collaborator?(c.build.id, c.candidate.id)
    {:ok, %{"members" => members}} = roster(c)
    guest = Enum.find(members, &(&1["is_owner"] == false and &1["signature_name"] != "Sam"))

    appoint = %{"op" => "set_cohost", "person" => guest["person"], "on" => true}
    assert {:error, "insufficient_scope", _} = manage(c, "role", appoint)
    owner_with_hosts = %{c.actor | scopes: ["events:roster", "events:hosts"]}
    assert {:ok, _} = manage(c, "appoint", appoint, owner_with_hosts)
    assert Sandbox.cohost?(c.build.id, c.candidate.id)
    assert {:ok, _} = manage(c, "demote", %{appoint | "on" => false}, owner_with_hosts)
    refute Sandbox.cohost?(c.build.id, c.candidate.id)

    assert {:ok, _} =
             manage(c, "ban", %{
               "op" => "remove_member",
               "person" => guest["person"],
               "ban" => true
             })

    assert EventBans.banned?(c.build.id, c.candidate.id)

    assert {:ok, %{"bans" => [%{"id" => ban_id}]}} =
             call(c, "list_event_people", %{"view" => "bans"})

    assert {:ok, _} = manage(c, "restore", %{"op" => "unban_member", "ban_id" => ban_id})
    refute EventBans.banned?(c.build.id, c.candidate.id)
  end
end
