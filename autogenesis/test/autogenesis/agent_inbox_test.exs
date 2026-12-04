defmodule Autogenesis.AgentInboxTest do
  use ExUnit.Case

  alias Autogenesis.{Accounts, AgentInbox, Notifications, Repo}
  alias Autogenesis.MCP.Server
  alias Autogenesis.Notifications.Delivery

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    %{me: account(), other: account()}
  end

  defp account do
    {:ok, user} =
      Accounts.register_user(%{email: "inbox-#{System.unique_integer([:positive])}@example.test"})

    %{user_id: user.id, grant_id: user.id, scopes: ~w(notifications:read notifications:write)}
  end

  defp insert(person, message, data \\ %{}) do
    %Delivery{}
    |> Delivery.insert_changeset(%{
      user_id: person.user_id,
      message: message,
      inserted_at: DateTime.utc_now(),
      data: data
    })
    |> Repo.insert!()
  end

  defp rpc(method, params, actor),
    do:
      Server.handle(
        %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params},
        actor
      )

  test "inbox discovery is account scoped, bounded and projects only notification text and read state",
       %{me: me, other: other} do
    old = insert(me, "The doors open at six.")
    private = insert(me, "Contact host@example.test for the event code")
    linked = insert(me, "Redeem https://example.test/invite/abc")

    newest =
      insert(me, "Dinner is ready.", %{
        "participant_token" => "private-secret",
        "user_id" => other.user_id
      })

    insert(other, "Private note for the other person.")

    usual = %{me | scopes: ["events:read"]}
    {:reply, %{result: %{tools: usual_tools}}} = rpc("tools/list", %{}, usual)
    refute Enum.any?(usual_tools, &(&1["name"] in Map.keys(AgentInbox.scopes())))

    assert {:forbidden, "notifications:read"} =
             rpc("tools/call", %{"name" => "list_notifications"}, usual)

    read_only = %{me | scopes: ["notifications:read"]}

    assert {:forbidden, "notifications:write"} =
             rpc("tools/call", %{"name" => "mark_notifications_read"}, read_only)

    {:reply, %{result: %{structuredContent: page}}} =
      rpc(
        "tools/call",
        %{"name" => "list_notifications", "arguments" => %{"limit" => 2}},
        read_only
      )

    assert Enum.map(page["notifications"], & &1["notification_id"]) == [newest.id, linked.id]
    assert hd(page["notifications"])["message"] == "Dinner is ready."
    assert page["next_before_id"] == linked.id
    assert page["unread_count"] == 4
    {:ok, tail} = AgentInbox.call("list_notifications", %{"before_id" => linked.id}, me)
    assert Enum.map(tail["notifications"], & &1["notification_id"]) == [private.id, old.id]
    assert tail["next_before_id"] == nil
    result = Jason.encode!([page, tail])

    for forbidden <-
          ~w(private-secret participant_token user_id host@example.test https://example.test/invite),
        do: refute(result =~ forbidden)

    assert {:error, "invalid_arguments", _} =
             AgentInbox.call("list_notifications", %{"limit" => 500}, me)

    assert {:error, "invalid_arguments", _} =
             AgentInbox.call("list_notifications", %{"user_id" => other.user_id}, me)

    assert {:error, "forbidden", _} =
             AgentInbox.call("list_notifications", %{}, %{me | user_id: nil})
  end

  test "one and all share native state, cannot touch another inbox and replay their original receipts",
       %{me: me, other: other} do
    first = insert(me, "One")
    second = insert(me, "Two")
    theirs = insert(other, "Private")
    mark = fn args -> AgentInbox.call("mark_notifications_read", args, me) end

    assert {:error, "not_found", _} =
             mark.(%{"notification_id" => theirs.id, "idempotency_key" => "other"})

    assert {:error, "invalid_arguments", _} =
             mark.(%{
               "notification_id" => first.id,
               "all" => true,
               "idempotency_key" => "ambiguous"
             })

    {:ok, receipt} = mark.(%{"notification_id" => first.id, "idempotency_key" => "one"})
    assert receipt["unread_count"] == 1
    assert {:ok, read} = Notifications.get_delivery(first.id, me.user_id)
    assert receipt["read_at"] == DateTime.to_iso8601(read.read_at)
    assert {:ok, ^receipt} = mark.(%{"notification_id" => first.id, "idempotency_key" => "one"})

    assert {:ok, %{"marked" => 1, "unread_count" => 0} = all} =
             mark.(%{"all" => true, "idempotency_key" => "all"})

    assert {:ok, %{read_at: %DateTime{}}} = Notifications.get_delivery(second.id, me.user_id)
    insert(me, "Arrived after the original mark-all")
    assert {:ok, ^all} = mark.(%{"all" => true, "idempotency_key" => "all"})
    assert Notifications.unread_count(me.user_id) == 1
    assert Notifications.unread_count(other.user_id) == 1
  end
end
