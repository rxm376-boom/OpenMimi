defmodule Autogenesis.AgentChatTest do
  use ExUnit.Case
  import Ecto.Query

  alias Autogenesis.{
    Accounts,
    Addresses,
    AgentChat,
    BuildMessages,
    Collections,
    Memories,
    MemoryApprovals,
    Moderation,
    Participants,
    Repo,
    Sandbox,
    Social
  }

  alias Autogenesis.Moderation.ContentReport
  alias Autogenesis.MCP.{OAuth, Server}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    host = account()
    {b, ref} = event(host)
    %{host: host, guest: account(), other: account(), b: b, ref: ref}
  end

  defp account do
    {:ok, u} = Accounts.register_user(%{email: "room-#{Ecto.UUID.generate()}@example.org"})
    %{user_id: u.id, grant_id: u.id, scopes: ["events:chat"]}
  end

  defp event(host, ast \\ %{"ui" => %{"type" => "Page"}, "state" => %{}}) do
    {:ok, b} =
      Sandbox.create_build(%{
        owner_id: host.user_id,
        title: "Outing",
        prompt: "Outing",
        raw_code: Jason.encode!(ast)
      })

    {:ok, b} = Sandbox.set_visibility(b.id, "link", host.user_id)
    {b, %{"event_url" => Addresses.url_for(b)}}
  end

  defp call(actor, ref, name, args), do: AgentChat.call(name, Map.merge(ref, args), actor)

  defp read(actor, ref, args \\ %{}) do
    {:ok, result} = call(actor, ref, "read_event_room", args)
    result
  end

  defp write(actor, ref, name, args, key \\ Ecto.UUID.generate()),
    do: call(actor, ref, name, Map.put(args, "idempotency_key", key))

  test "posts and conversational replies share the native timeline, own changes are idempotent, and other users cannot operate a handle",
       c do
    assert {:ok, post} =
             write(c.guest, c.ref, "post_event_message", %{"body" => "Meet by the door"}, "send")

    assert {:ok, ^post} =
             write(c.guest, c.ref, "post_event_message", %{"body" => "Meet by the door"}, "send")

    assert {:error, "idempotency_conflict", _} =
             write(c.guest, c.ref, "post_event_message", %{"body" => "Changed"}, "send")

    assert [%{"mine" => true, "body" => "Meet by the door"}] = read(c.guest, c.ref)["messages"]
    assert [%{"mine" => false, "message" => seen}] = read(c.other, c.ref)["messages"]

    assert {:error, "content_unavailable", _} =
             write(c.other, c.ref, "manage_event_message", %{
               "operation" => "delete",
               "message" => post["message"]
             })

    assert {:error, "forbidden", _} =
             write(c.other, c.ref, "manage_event_message", %{
               "operation" => "delete",
               "message" => seen
             })

    assert {:ok, _} =
             write(c.other, c.ref, "post_event_message", %{
               "body" => "On my way",
               "reply_to" => seen
             })

    assert {:ok, edited} =
             write(
               c.guest,
               c.ref,
               "manage_event_message",
               %{"operation" => "edit", "message" => post["message"], "body" => "Meet at noon"},
               "edit"
             )

    assert {:ok, ^edited} =
             write(
               c.guest,
               c.ref,
               "manage_event_message",
               %{"operation" => "edit", "message" => post["message"], "body" => "Meet at noon"},
               "edit"
             )

    assert {:error, "content_unavailable", _} =
             write(c.other, c.ref, "post_event_message", %{"body" => "Where?", "reply_to" => seen})

    assert [%{"body" => "On my way"}, %{"message" => mine, "body" => "Meet at noon"}] =
             read(c.guest, c.ref)["messages"]

    assert {:ok, %{"outcome" => "deleted"}} =
             write(c.guest, c.ref, "manage_event_message", %{
               "operation" => "delete",
               "message" => mine
             })

    assert [%{user_id: who, body: "On my way"}] = BuildMessages.list(c.b.id).messages
    assert who == c.other.user_id
  end

  test "read respects holds, both-way blocks, the name gate, pagination, and admission revocation",
       c do
    {:ok, _} = Sandbox.set_event_details(c.b.id, %{"guest_list" => "hosts"})
    stranger = account()
    {:ok, _} = BuildMessages.create(c.b.id, c.host.user_id, "First")
    {:ok, _} = BuildMessages.create(c.b.id, c.other.user_id, "A visible line")
    {:ok, held} = BuildMessages.create(c.b.id, c.other.user_id, "A held line")
    {:ok, _} = BuildMessages.hold(c.b.id, held.id, "mimi")
    {:ok, _} = BuildMessages.create(c.b.id, stranger.user_id, "A blocked line")
    Social.block_user(Accounts.get_user!(stranger.user_id), c.guest.user_id)
    %{"messages" => [row], "next_cursor" => cursor} = read(c.guest, c.ref, %{"limit" => 1})
    assert row["body"] == "A visible line" and row["author"] == "A guest"
    refute Map.has_key?(row, "sender_key")
    assert [%{"body" => "First"}] = read(c.guest, c.ref, %{"cursor" => cursor})["messages"]

    assert {:error, "content_unavailable", _} =
             call(c.other, c.ref, "read_event_room", %{"cursor" => cursor})

    {_second, elsewhere} = event(c.host)

    assert {:error, "content_unavailable", _} =
             write(c.guest, elsewhere, "report_event_content", %{"content" => row["message"]})

    {:ok, _} = Sandbox.set_visibility(c.b.id, "private", c.host.user_id)
    assert {:error, "event_unavailable", _} = call(c.guest, c.ref, "read_event_room", %{})

    assert {:error, "event_unavailable", _} =
             write(c.guest, c.ref, "report_event_content", %{"content" => row["message"]})
  end

  test "a named guest can read and report a visible message once; signing in and the room policy govern posting",
       c do
    guest_id = "guest:" <> Ecto.UUID.generate()
    {:ok, p} = Participants.upsert(c.b.id, guest_id, %{name: "Ana"})

    actor = %{
      user_id: nil,
      event_id: c.b.id,
      guest_id: guest_id,
      participant_id: p.id,
      scopes: ["events:chat"],
      grant_id: c.guest.user_id + 1_000_000_000
    }

    assert OAuth.permitted_scopes(%{participant_id: p.id}, ["events:chat", "events:moderate"]) ==
             ["events:chat"]

    assert {:ok, _} =
             BuildMessages.create(
               c.b.id,
               c.other.user_id,
               "Private link https://private.invalid/record?token=secret"
             )

    assert %{"can_post" => false, "messages" => [row]} = read(actor, c.ref)
    assert row["body"] == "Private link [omitted]"

    assert {:error, "sign_in_required", _} =
             write(actor, c.ref, "post_event_message", %{"body" => "Hi"})

    args = %{"content" => row["message"], "reason" => "spam"}
    assert {:ok, reported} = write(actor, c.ref, "report_event_content", args, "flag")
    assert {:ok, ^reported} = write(actor, c.ref, "report_event_content", args, "flag")
    assert read(actor, c.ref)["messages"] == []

    assert [%ContentReport{reporter_token: ^guest_id, reason: "spam"}] =
             Repo.all(from(r in ContentReport, where: r.build_id == ^c.b.id))

    assert [_] = read(c.host, c.ref)["messages"]
    {:ok, _} = Sandbox.set_event_details(c.b.id, %{"chat_closed" => true})

    assert {:error, "chat_closed", _} =
             write(c.guest, c.ref, "post_event_message", %{"body" => "Hi"})

    assert {:ok, _} = write(c.host, c.ref, "post_event_message", %{"body" => "Host update"})

    assert {:error, "insufficient_scope", _} =
             call(%{actor | scopes: ["events:read"]}, c.ref, "read_event_room", %{})

    assert Server.scopes()["report_event_content"] == "events:chat"
  end

  test "MCP consent gates discovery, and a native post consumes the same rate budget", c do
    list = %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/call",
      "params" => %{"name" => "discover_tools", "arguments" => %{"task" => "messages"}}}
    assert {:reply, %{result: %{structuredContent: %{"tools" => available}}}} = Server.handle(list, c.guest)
    assert Enum.any?(available, &(&1["name"] == "post_event_message"))

    assert {:reply, %{result: %{structuredContent: %{"tools" => ordinary}}}} =
             Server.handle(list, %{c.guest | scopes: ["events:read"]})

    refute Enum.any?(ordinary, &(&1["name"] == "post_event_message"))

    request = %{
      "jsonrpc" => "2.0",
      "id" => 2,
      "method" => "tools/call",
      "params" => %{
        "name" => "post_event_message",
        "arguments" => Map.merge(c.ref, %{"body" => "First", "idempotency_key" => "post"})
      }
    }

    assert {:forbidden, "events:chat"} =
             Server.handle(request, %{c.guest | scopes: ["events:read"]})

    assert {:reply, %{result: %{isError: false}}} = Server.handle(request, c.guest)
    {:ok, ctx} = Autogenesis.AgentEvents.authorize(c.ref, c.guest)
    {ast, surface} = Autogenesis.AgentEvents.surface(ctx)
    socket = Autogenesis.AgentEvents.Interactions.socket(ctx, ast, surface)

    for _ <- 1..9,
        do: assert(:ok == AutogenesisWeb.BuildChannel.Access.spam_guard(socket, c.b, :message))

    assert {:error, "rate_limited", _} =
             write(c.guest, c.ref, "post_event_message", %{"body" => "Over budget"})

    assert length(BuildMessages.list(c.b.id).messages) == 1
  end

  test "only actually shown guestbook entries, reviews and approved drop photos yield report handles",
       c do
    page = %{
      "ui" => %{
        "type" => "Page",
        "children" => [
          %{"type" => "Guestbook", "limit" => 1},
          %{"type" => "Reviews"},
          %{
            "type" => "Card",
            "hidden" => true,
            "children" => [%{"type" => "Guestbook", "collection" => "secret"}]
          }
        ]
      },
      "state" => %{"guestbook" => [], "reviews" => [], "secret" => []}
    }

    {b, _link} = event(c.host, page)
    :ok = Sandbox.add_member(b, c.guest.user_id, "invite")
    ref = %{"event_id" => b.id}

    {:ok, _} =
      Sandbox.set_event_details(b.id, %{"archetype" => "gathering", "photo_approval" => true})

    {:ok, _} =
      Sandbox.set_lifecycle(b.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), -1)))

    rows =
      for {coll, words, stamp} <- [
            {"guestbook", "First (off screen)", "1"},
            {"guestbook", "Thanks for the show", "2"},
            {"reviews", "I enjoyed the event", "3"},
            {"secret", "Hidden guestbook", "4"}
          ] do
        row = %{
          "id" => Ecto.UUID.generate(),
          "created_by" => to_string(c.other.user_id),
          "created_at" => stamp,
          "text" => words,
          "name" => "Bo"
        }

        :ok = Collections.insert(b.id, coll, row)
        {coll, row}
      end

    Sandbox.Store.put_quiet(b.id, "app_state", Enum.group_by(rows, &elem(&1, 0), &elem(&1, 1)))

    [shared, _waiting] =
      for name <- ["Shared", "Waiting for approval"] do
        id = Ecto.UUID.generate()

        :ok =
          Collections.insert(b.id, Memories.platform_source(), %{
            "id" => id,
            "caption" => name,
            "image_url" => "https://private.invalid/#{id}.jpg",
            "created_by" => to_string(c.other.user_id)
          })

        id
      end

    :ok = MemoryApprovals.approve(b.id, shared, c.host.user_id)
    %{"items" => items} = read(c.guest, ref, %{"view" => "reportable_items"})
    assert Enum.sort(Enum.map(items, & &1["kind"])) == ~w(guestbook photo review)
    serialized = Jason.encode!(items)

    for private <- [
          "Waiting for approval",
          "off screen",
          "Hidden guestbook",
          "private.invalid",
          shared
        ],
        do: refute(serialized =~ private)

    for item <- items do
      assert {:ok, %{"outcome" => "reported"}} =
               write(c.guest, ref, "report_event_content", %{
                 "content" => item["content"],
                 "reason" => "in_it"
               })
    end

    assert length(Moderation.open_items_for_hosts(b.id)) == 3

    refute Enum.any?(
             read(c.guest, ref, %{"view" => "reportable_items"})["items"],
             &(&1["kind"] == "photo")
           )
  end
end
