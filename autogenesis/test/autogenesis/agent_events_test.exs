defmodule Autogenesis.AgentEventsTest do
  use ExUnit.Case
  import Ecto.Query
  alias Autogenesis.AgentEvents.Delivery
  alias Autogenesis.MCP.OAuth

  alias Autogenesis.{
    Accounts,
    AgentEvents,
    Claims,
    Collections,
    InsertTemplates,
    Intents,
    Participants,
    Repo,
    Rsvps,
    Sandbox
  }

  defmodule FailingMail do
    use Swoosh.Adapter

    def deliver(_email, config) do
      send(config[:test_pid], :mailer_rejected)
      {:error, :provider_unavailable}
    end
  end

  @scopes ~w(events:read events:participate events:write events:share messages:send)
  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    owner = actor()
    guest = actor()
    {:ok, node, seeds, extra} = InsertTemplates.materialize_fragment("signup_slots", %{})

    slot = %{
      "id" => "early",
      "label" => "Pick up chairs",
      "available" => true,
      "who" => "",
      "name" => ""
    }

    form = %{
      "type" => "Form",
      "submit" => "workshop_entry",
      "fields" => [%{"type" => "text", "key" => "dish", "required" => true}]
    }

    action = %{
      "type" => "collection_insert",
      "collection" => "entries",
      "open_to" => "everyone",
      "value_source" => %{
        "dish" => "$action_payload.dish",
        "user_id" => "$context.caller_id",
        "id" => "$generate_id"
      }
    }

    doc = %{
      "initial_screen" => "home",
      "state" => Map.put(seeds, "slots", [slot]),
      "actions" => Map.put(extra["actions"], "workshop_entry", action),
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Rsvp"},
            node,
            form,
            %{"type" => "PayButton", "link" => "hidden", "hidden" => true}
          ]
        }
      }
    }

    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "share supper",
        raw_code: Jason.encode!(doc),
        owner_id: owner.user_id,
        title: "Supper"
      })

    {:ok, b} = Sandbox.set_visibility(b.id, "link", owner.user_id)
    %{b: b, owner: owner, guest: guest, ref: %{"event_url" => Autogenesis.Addresses.url_for(b)}}
  end

  defp actor do
    {:ok, u} = Accounts.register_user(%{email: "agent-#{Ecto.UUID.generate()}@example.com"})
    %{user_id: u.id, grant_id: u.id, client_id: "test", scopes: @scopes}
  end

  defp c(tool, args, actor), do: AgentEvents.call(tool, args, actor)

  defp interact(ref, interaction, key, input, actor),
    do:
      c(
        "perform_interaction",
        Map.merge(ref, %{
          "interaction_id" => interaction,
          "idempotency_key" => key,
          "input" => input
        }),
        actor
      )

  defp interaction(ref, kind, actor) do
    {:ok, data} = c("list_interactions", ref, actor)
    Enum.find_value(data["interactions"], &if(&1["kind"] == kind, do: &1["interaction_id"]))
  end

  test "an address admits its guest and an id does not; reads exclude the roster", %{
    b: b,
    ref: ref,
    guest: guest
  } do
    assert {:error, "event_unavailable", _} = c("get_event", %{"event_id" => b.id}, guest)

    assert {:ok, %{"role" => "visitor", "facts" => %{"title" => "Supper"}} = result} =
             c("get_event", ref, guest)

    refute Map.has_key?(result, "members")
    assert {:error, "forbidden", _} = c("get_host_plan", ref, guest)

    assert {:error, "invalid_arguments", _} =
             c("get_event", Map.put(ref, "caller_id", b.owner_id), guest)

    assert {:error, "insufficient_scope", _} = c("get_event", ref, %{guest | scopes: []})
  end

  test "keyset pages fill through concealed candidates and terminate after the last admitted event",
       %{owner: owner, guest: member} do
    events =
      for access <- [:closed_link, :private, :banned, :private, :closed_link, :private, :banned] do
        {:ok, b} =
          Sandbox.create_build(%{
            title: "List entry",
            prompt: "list",
            owner_id: owner.user_id,
            raw_code: ~s({"state":{},"ui":{"type":"Text","text":"private page content"}})
          })

        Sandbox.add_member(
          b,
          member.user_id,
          if(access == :closed_link, do: "link", else: "invite")
        )

        case access do
          :closed_link -> {:ok, _} = Sandbox.set_visibility(b.id, "private", owner.user_id)
          :banned -> Autogenesis.EventBans.ban(b.id, member.user_id, banned_by: owner.user_id)
          _ -> :ok
        end

        {access, b.id}
      end

    expect = for {:private, id} <- events, do: id

    assert {:ok, %{"events" => first, "next_cursor" => cursor}} =
             c("list_events", %{"limit" => 2}, member)

    assert Enum.map(first, & &1["event_id"]) == Enum.take(expect, 2)
    assert cursor == Enum.at(expect, 1)

    assert {:ok, %{"events" => [%{"event_id" => last}], "next_cursor" => nil}} =
             c("list_events", %{"limit" => 2, "cursor" => cursor}, member)

    assert last == List.last(expect)

    assert {:ok, %{"events" => [], "next_cursor" => nil}} =
             c("list_events", %{"limit" => 2, "cursor" => last}, member)

    refs = Sandbox.page_build_refs(member.user_id, 0, 2)
    assert length(refs) == 2
    assert Enum.all?(refs, &is_nil(&1.raw_code))
  end

  test "RSVP uses the server write and stable receipt; stale handles never impersonate", %{
    b: b,
    ref: ref,
    guest: guest,
    owner: owner
  } do
    id = interaction(ref, "rsvp", guest)
    assert is_binary(id)

    assert {:error, "interaction_changed", _} =
             interact(ref, id, "wrong-actor", %{"status" => "going"}, owner)

    assert {:error, "invalid_input", _} =
             interact(ref, id, "bad", %{"member_key" => "other", "status" => "going"}, guest)

    assert {:ok, %{"my_rsvp" => %{"status" => "going"}, "receipt_id" => n} = one} =
             interact(ref, id, "yes", %{"status" => "going"}, guest)

    assert is_integer(n)
    assert Rsvps.get(b.id, guest.user_id).status == "going"
    assert {:ok, ^one} = interact(ref, id, "yes", %{"status" => "going"}, guest)

    assert {:error, "idempotency_conflict", _} =
             interact(ref, id, "yes", %{"status" => "maybe"}, guest)
  end

  test "each-person RSVP questions use the native party shape and host-only answers stay private", %{b: build, guest: guest, ref: ref} do
    asks = [
      %{"key" => "shoe_size", "label" => "Rental shoes", "kind" => "choice", "options" => ["7", "8", "9"], "each" => true, "required" => true},
      %{"key" => "equipment", "label" => "Have a ball", "kind" => "yes_no"},
      %{"key" => "lane", "kind" => "number", "answered_by" => "host", "private" => true},
      %{"key" => "retired", "kind" => "text", "each" => true, "hidden" => true}
    ]
    ast = put_in(Jason.decode!(build.raw_code), ["screens", "home", "children", Access.at(0), "asks"], asks)
    {:ok, _} = Sandbox.update_build(build, %{raw_code: Jason.encode!(ast)})
    {:ok, b} = Sandbox.set_event_details(build.id, %{"plus_ones_max" => 2})
    {:ok, data} = c("list_interactions", ref, guest)
    rsvp = Enum.find(data["interactions"], &(&1["kind"] == "rsvp"))
    props = rsvp["inputSchema"]["properties"]["answers"]["properties"]
    assert Map.keys(props) |> Enum.sort() == ~w(_party equipment shoe_size)
    assert props["_party"]["items"]["properties"] == %{"shoe_size" => %{"enum" => ["7","8","9"]}}
    assert props["_party"]["maxItems"] == 2
    base = %{"status" => "going", "plus_ones" => 1, "answers" => %{"shoe_size" => "7", "_party" => [%{"shoe_size" => "9"}]}}
    id = rsvp["interaction_id"]
    for {key, override} <- [{"forged", [%{"lane" => 3}]}, {"too-many", [%{}, %{}, %{}]}, {"party-mismatch", [%{}, %{}]}, {"wrong-choice", [%{"shoe_size" => "12"}]}] do
      assert {:error, "invalid_input", _} = interact(ref, id, key, put_in(base, ["answers","_party"], override), guest)
    end
    assert {:ok, %{"my_rsvp" => %{"status" => "going", "plus_ones" => 1}} = receipt} = interact(ref, id, "rental", base, guest)
    assert {:ok, ^receipt} = interact(ref, id, "rental", base, guest)
    assert Rsvps.get(b.id, guest.user_id).answers == base["answers"]
    payload = Rsvps.payload(b, [], b.owner_id, nil, ast)
    assert payload["asks"]["tally"]["shoe_size"]["counts"] == %{"7" => 1, "9" => 1}
    assert [%{"answers" => %{"shoe_size" => "7"}, "party" => [%{"answers" => %{"shoe_size" => "9"}}]}] = payload["asks"]["people"]
    other = actor()
    private = Autogenesis.GuestPrivacy.gate_rsvp(Rsvps.payload(b, [], other.user_id, nil, ast), b, other.user_id)
    assert private["asks"]["people"] == []
    refute Map.has_key?(private["asks"]["tally"] || %{}, "shoe_size")
    {:ok, other_view} = c("get_event", ref, other)
    assert other_view["my_rsvp"] == nil
    refute Map.has_key?(other_view, "answers")
  end

  test "a real signup recipe claims and releases the guest's own slot; old handles fail", %{
    b: b,
    ref: ref,
    guest: guest
  } do
    id = interaction(ref, "claim", guest)
    assert is_binary(id)
    assert {:ok, %{"outcome" => "claimed"}} = interact(ref, id, "chair", %{}, guest)
    assert {:error, "interaction_changed", _} = interact(ref, id, "again", %{}, guest)

    assert Enum.any?(
             Claims.items(b),
             &(to_string(&1[:holder_key]) == to_string(guest.user_id) or &1.claimed?)
           )

    own = interaction(ref, "release", guest)
    assert is_binary(own)
    assert {:ok, %{"outcome" => "released"}} = interact(ref, own, "release-chair", %{}, guest)
    refute Enum.any?(Claims.items(b), & &1.claimed?)
  end

  test "custom form honors typed inputs, persists a real row and replays without duplication", %{
    b: b,
    ref: ref,
    guest: guest
  } do
    id = interaction(ref, "form", guest)
    assert is_binary(id)
    assert {:error, "invalid_input", _} = interact(ref, id, "missing", %{}, guest)
    assert {:ok, result} = interact(ref, id, "pie", %{"dish" => "Apple pie"}, guest)
    assert {:ok, ^result} = interact(ref, id, "pie", %{"dish" => "Apple pie"}, guest)
    assert [%{"dish" => "Apple pie", "user_id" => who}] = Collections.list(b.id, "entries")
    assert to_string(who) == to_string(guest.user_id)
    refute interaction(ref, "device", guest)
  end

  test "a named guest grant is scoped to its event", %{b: b, ref: ref, guest: account} do
    identity = "guest:" <> Ecto.UUID.generate()
    {:ok, participant} = Participants.upsert(b.id, identity, %{name: "Ava"})

    actor = %{
      user_id: nil,
      grant_id: 1_000_000_000 + account.user_id,
      event_id: b.id,
      guest_id: identity,
      participant_id: participant.id,
      scopes: ~w(events:read events:participate)
    }

    assert {:ok, %{"events" => [%{"event_id" => id}]}} = c("list_events", %{}, actor)
    assert id == b.id
    assert {:error, "event_unavailable", _} = c("get_event", %{"event_id" => b.id + 1}, actor)
    rsvp = interaction(ref, "rsvp", actor)

    assert {:ok, %{"my_rsvp" => %{"status" => "maybe"}}} =
             interact(ref, rsvp, "maybe", %{"status" => "maybe"}, actor)

    assert Rsvps.get(b.id, identity).status == "maybe"
  end

  test "host access changes, held messages and withdrawal are independent", %{b: b, owner: owner} do
    ref = %{"event_id" => b.id}

    assert {:ok, %{"visibility" => "private", "url" => url}} =
             c(
               "set_event_access",
               Map.merge(ref, %{"visibility" => "private", "idempotency_key" => "close"}),
               owner
             )

    assert is_binary(url)

    assert {:ok,
            %{
              "url" => ^url,
              "visibility" => "private",
              "link_admits_new_visitors" => false,
              "discoverability" => %{
                "share_with" => "none",
                "listed_as_upcoming" => false,
                "listed_as_memory" => false
              }
            }} =
             c("get_share_link", ref, owner)

    assert {:ok, %{"status" => "held", "message_id" => id}} =
             c(
               "hold_message",
               Map.merge(ref, %{
                 "message" => "Meet at noon",
                 "audience" => "going",
                 "idempotency_key" => "note"
               }),
               owner
             )

    assert %Intents.Intent{words: "Meet at noon", state: "held"} = Intents.fetch(b.id, id)

    assert {:ok, %{"status" => "stopped"}} =
             c(
               "withdraw_message",
               Map.merge(ref, %{"message_id" => id, "idempotency_key" => "withdraw"}),
               owner
             )

    assert Intents.fetch(b.id, id).state == "stopped"
  end

  defp message(build, owner, key, words, attrs \\ %{}) do
    c(
      "hold_message",
      Map.merge(
        %{
          "event_id" => build.id,
          "audience" => "members",
          "idempotency_key" => key,
          "message" => words
        },
        attrs
      ),
      owner
    )
  end

  test "held words stay literal through preview, edits and actual account delivery", %{
    b: b,
    owner: owner,
    guest: recipient
  } do
    client = "held-message-test"
    old = Application.get_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      client => %{"name" => "Test", "redirect_uris" => ["https://example.org/callback"]}
    })

    on_exit(fn -> Application.put_env(:autogenesis, :mcp_oauth_clients, old || %{}) end)
    now = DateTime.utc_now(:second)

    grant =
      Repo.insert!(%OAuth.Grant{
        user_id: owner.user_id,
        client_id: client,
        resource: OAuth.resource(),
        scopes: @scopes,
        redirect_uri: "https://example.org/callback",
        challenge: "fixture",
        code_expires_at: now,
        expires_at: DateTime.add(now, 3600),
        access_hash: :crypto.strong_rand_bytes(32)
      })

    {:ok, sender} = OAuth.active_actor(grant.id)
    Sandbox.add_member(b, recipient.user_id, "invite")
    assert {:error, _, _} = message(b, sender, "long", String.duplicate("a", 501))

    quiet =
      DateTime.utc_now(:second)
      |> DateTime.add(3 * 86400)
      |> DateTime.to_date()
      |> DateTime.new!(~T[23:00:00])

    assert {:ok, %{"message" => "Exact words", "message_id" => id, "send_at" => due} = preview} =
             message(b, sender, "literal", "  Exact" <> <<0>> <> " words  ", %{
               "send_at" => DateTime.to_iso8601(quiet)
             })

    assert is_integer(preview["audience_count"])
    refute Map.has_key?(preview, "reach")
    {:ok, scheduled, _} = DateTime.from_iso8601(due)
    assert Autogenesis.OwnerClock.now_local(b, scheduled).hour == 8
    assert DateTime.compare(scheduled, quiet) == :gt
    row = Intents.fetch(b.id, id)

    assert Repo.exists?(
             from(d in Autogenesis.Notifications.Delivery,
               where:
                 d.user_id == ^owner.user_id and d.build_id == ^b.id and
                   fragment(
                     "?->>'kind' = 'intent_held' AND ?->>'intent' = ?",
                     d.data,
                     d.data,
                     ^to_string(id)
                   )
             )
           )

    literal = String.duplicate("é", 479) <> " $state.secret"

    assert {:error, :invalid_words} =
             Intents.edit(b, row.key, String.duplicate("é", 501), %{}, owner.user_id)

    assert {:ok, edited} = Intents.edit(b, row.key, literal, %{}, owner.user_id)
    assert :ok = Delivery.deliver(b, edited)
    assert :ok = Delivery.deliver(b, edited)
    sent = Intents.fetch(b.id, id)
    assert sent.state == "sent"
    assert sent.sent_at

    assert [delivery] =
             Repo.all(
               from(d in Autogenesis.Notifications.Delivery,
                 where:
                   d.build_id == ^b.id and d.user_id == ^recipient.user_id and
                     fragment("?->>'broadcast_id' = ?", d.data, ^sent.broadcast_id)
               )
             )

    assert delivery.message == literal

    {:ok, _participant} =
      Participants.upsert(b.id, "guest:" <> Ecto.UUID.generate(), %{
        "name" => "A guest",
        "email" => "guest-#{Ecto.UUID.generate()}@example.org"
      })

    assert {:ok, %{"message_id" => mail_id}} =
             message(b, sender, "mailer", "Email guests", %{"audience" => "guests"})

    mailer = Application.fetch_env!(:autogenesis, Autogenesis.Mailer)

    try do
      Application.put_env(
        :autogenesis,
        Autogenesis.Mailer,
        Keyword.merge(mailer, adapter: FailingMail, test_pid: self())
      )

      assert :error = Delivery.deliver(b, Intents.fetch(b.id, mail_id))
      assert_receive :mailer_rejected
      assert Intents.fetch(b.id, mail_id).state == "delivery_unknown"
      assert :skipped = Delivery.deliver(b, Intents.fetch(b.id, mail_id))
      refute_received :mailer_rejected
    after
      Application.put_env(:autogenesis, Autogenesis.Mailer, mailer)
    end

    # The event retains an approved send after the client loses access.
    assert {:ok, %{"message_id" => revoked}} = message(b, sender, "revoke", "Later")
    Repo.delete!(grant)
    assert :error = OAuth.active_actor(grant.id)
    assert :ok = Delivery.deliver(b, Intents.fetch(b.id, revoked))
    assert Intents.fetch(b.id, revoked).state == "sent"
  end

  test "recovery distinguishes queued, partially submitted and acknowledged messages", %{
    b: b,
    owner: owner
  } do
    queue = fn key ->
      {:ok, %{"message_id" => id}} = message(b, owner, key, "Dinner is ready")
      assert {:ok, _} = Delivery.enqueue(b.id, id)
      assert {:ok, _} = Delivery.enqueue(b.id, id)

      assert 1 ==
               Repo.aggregate(
                 from(j in Oban.Job,
                   where:
                     j.worker == "Autogenesis.AgentEvents.Delivery" and
                       fragment("?->>'id' = ?", j.args, ^to_string(id))
                 ),
                 :count
               )

      id
    end

    yes = fn _, _ -> true end
    never = fn _, _, _ -> flunk("duplicate submission") end
    first = queue.("provider")
    assert :unknown = Delivery.process(first, yes, fn _, _, _ -> {:error, :provider_rejected} end)
    assert :skipped = Delivery.process(first, yes, never)
    assert Intents.fetch(b.id, first).state == "delivery_unknown"

    interrupted = queue.("crashed")

    assert_raise RuntimeError, "interrupted after handoff", fn ->
      Delivery.process(interrupted, yes, fn _, _, _ -> raise "interrupted after handoff" end)
    end

    assert :in_flight = Delivery.process(interrupted, yes, never)
    old = DateTime.add(DateTime.utc_now(:second), -700)

    Repo.update_all(from(i in Intents.Intent, where: i.id == ^interrupted),
      set: [updated_at: old]
    )

    assert :unknown = Delivery.process(interrupted, yes, never)
    assert Intents.fetch(b.id, interrupted).state == "delivery_unknown"

    acknowledged = queue.("acknowledged")

    assert_raise RuntimeError, "lost acknowledgment", fn ->
      Delivery.process(acknowledged, yes, fn _, row, sender ->
        AutogenesisWeb.BuildChannel.Access.log_broadcast(
          b.id,
          sender,
          row.words,
          row.audience,
          nil,
          nil,
          broadcast_id: row.broadcast_id
        )

        raise "lost acknowledgment"
      end)
    end

    assert :ok = Delivery.process(acknowledged, yes, never)
    assert Intents.fetch(b.id, acknowledged).state == "sent"
  end

  test "an interrupted cross-process action ages into a durable unknown without replay, and a committed hold can be recovered",
       %{b: b, owner: owner} do
    alias Autogenesis.AgentEvents.Receipt
    key = "uncertain"
    req = {"perform_interaction", %{"event_id" => b.id}}

    assert_raise RuntimeError, fn ->
      Receipt.run(owner, key, req, fn -> raise "process interrupted" end)
    end

    never = fn -> flunk("uncertain action repeated") end

    assert {:error, "outcome_pending", %{"receipt_id" => rid}} =
             Receipt.run(owner, key, req, never)

    Repo.update_all(from(r in Receipt, where: r.id == ^rid),
      set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -180)]
    )

    assert {:error, "outcome_unknown", %{"message" => hint, "receipt_id" => ^rid}} =
             Receipt.run(owner, key, req, never)

    assert hint =~ "list_interactions"
    assert Repo.get!(Receipt, rid).result["error"] == "outcome_unknown"

    assert {:ok, %{"message_id" => mid, "receipt_id" => hold_id}} =
             message(b, owner, "recover-hold", "Doors open")

    Repo.update_all(from(r in Receipt, where: r.id == ^hold_id), set: [result: nil])

    assert {:ok, %{"message_id" => ^mid, "receipt_id" => ^hold_id}} =
             message(b, owner, "recover-hold", "Doors open")

    assert 1 ==
             Repo.aggregate(
               from(i in Intents.Intent,
                 where: i.build_id == ^b.id and i.verb == "agent_message"
               ),
               :count
             )

    key = "atomic"

    assert_raise RuntimeError, fn ->
      Receipt.atomic(owner, key, {"withdraw_message", %{}}, fn ->
        _ = Intents.stop(b, Intents.fetch(b.id, mid).key, %{}, owner.user_id)
        raise "transaction interrupted"
      end)
    end

    assert Intents.fetch(b.id, mid).state == "held"

    refute Repo.exists?(
             from(r in Receipt, where: r.key == ^key and r.grant_id == ^to_string(owner.grant_id))
           )

    assert {:ok, _} =
             c(
               "withdraw_message",
               %{"event_id" => b.id, "message_id" => mid, "idempotency_key" => key},
               owner
             )
  end

  test "overlapping audiences reserve the per-person weekly cap and stopped or failed attempts release it",
       %{b: b, owner: owner, guest: guest} do
    Sandbox.add_member(b, guest.user_id, "invite")
    assert {:ok, %{"message_id" => first}} = message(b, owner, "first", "One")
    second = message(b, owner, "second", "Two", %{"audience" => "everyone"})
    assert second == message(b, owner, "second", "Two", %{"audience" => "everyone"})
    assert {:ok, _} = second
    assert {:error, "weekly_cap", _} = message(b, owner, "third", "Three")

    assert {:ok, _} =
             c(
               "withdraw_message",
               %{"message_id" => first, "event_id" => b.id, "idempotency_key" => "stop"},
               owner
             )

    assert {:ok, %{"message_id" => other}} = message(b, owner, "fourth", "Four")
    {:ok, _} = Delivery.enqueue(b.id, other)
    assert :failed = Delivery.process(other, fn _, _ -> true end, fn _, _, _ -> :refused end)
    assert {:ok, %{"message_id" => sent}} = message(b, owner, "fifth", "Five")
    {:ok, _} = Delivery.enqueue(b.id, sent)
    assert :ok = Delivery.process(sent, fn _, _ -> true end, fn _, _, _ -> :ok end)
    assert {:error, "weekly_cap", _} = message(b, owner, "sixth", "Six")

    refute Autogenesis.AgentEvents.MessageQuota.remaining_for_chase?(
             Autogenesis.AgentEvents.MessageQuota.chase_history(b.id),
             to_string(guest.user_id),
             []
           )

    assert {:ok, _} =
             message(b, owner, "nextweek", "Later", %{
               "send_at" =>
                 DateTime.to_iso8601(DateTime.add(DateTime.utc_now(:second), 9 * 86400))
             })
  end

  test "two simultaneous holds cannot spend the same last recipient allowance", %{
    b: b,
    owner: owner,
    guest: guest
  } do
    Sandbox.add_member(b, guest.user_id, "invite")
    assert {:ok, _} = message(b, owner, "initial", "One")
    parent = self()

    contenders =
      Enum.map(["left", "right"], fn id ->
        Task.async(fn ->
          send(parent, {:ready, self()})
          receive do: (:go -> message(b, owner, id, id))
        end)
      end)

    for _ <- contenders, do: assert_receive({:ready, _})
    Enum.each(contenders, &send(&1.pid, :go))
    results = Enum.map(contenders, &Task.await(&1, 15000))
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &match?({:error, "weekly_cap", _}, &1)) == 1
  end

  test "design-only grants cannot activate existing guest-contact jobs", %{b: b, owner: owner} do
    for position <- ["handle", "on"] do
      assert {:error, _, _} =
               c(
                 "set_host_job",
                 %{
                   "event_id" => b.id,
                   "job_id" => "watch:guests",
                   "position" => position,
                   "idempotency_key" => position
                 },
                 %{owner | scopes: ["events:write"]}
               )
    end
  end

  test "moderating through the common host switch requires explicit moderation access", %{
    b: build,
    owner: owner
  } do
    alias Autogenesis.Screening.Check
    text = "Private words awaiting independent review"

    Repo.insert!(
      Check.changeset(%Check{}, %{
        build_id: build.id,
        subject: "message",
        ref: "321",
        verdict: "flag",
        excerpt: text
      })
    )

    assert {:ok, plan} =
             c("get_host_plan", %{"event_id" => build.id}, %{owner | scopes: ["events:read"]})

    refute Jason.encode!(plan) =~ text
    screen = Enum.find(plan["jobs"], &(&1["id"] == "watch:screen"))
    assert screen["positions"] == []

    params = %{
      "event_id" => build.id,
      "job_id" => "watch:screen",
      "position" => "off",
      "idempotency_key" => "switch"
    }

    assert {:error, "insufficient_scope", %{"message" => "events:moderate"}} = c("set_host_job", params, owner)

    assert {:ok, %{"job_id" => "watch:screen"}} =
             c("set_host_job", %{params | "idempotency_key" => "permitted"}, %{
               owner
               | scopes: ["events:write", "events:moderate"]
             })
  end

  test "a personal agent's published potluck exposes all populated signup shifts to the host and admitted guests",
       %{owner: account, guest: visitor} do
    client = "published-signup-test"
    old = Application.get_env(:autogenesis, :mcp_oauth_clients)

    Application.put_env(:autogenesis, :mcp_oauth_clients, %{
      client => %{"name" => "Test", "redirect_uris" => ["https://example.org/callback"]}
    })

    on_exit(fn -> Application.put_env(:autogenesis, :mcp_oauth_clients, old || %{}) end)
    now = DateTime.utc_now(:second)

    grant =
      Repo.insert!(%OAuth.Grant{
        user_id: account.user_id,
        client_id: client,
        resource: OAuth.resource(),
        scopes: @scopes ++ ["events:create", "events:publish"],
        redirect_uri: "https://example.org/callback",
        challenge: "fixture",
        code_expires_at: now,
        expires_at: DateTime.add(now, 3600),
        access_hash: :crypto.strong_rand_bytes(32)
      })

    {:ok, host} = OAuth.active_actor(grant.id)

    {:ok, draft} =
      Autogenesis.AgentDrafts.call(
        "create_draft",
        %{
          "title" => "Community dinner",
          "template_slug" => "potluck",
          "idempotency_key" => "block"
        },
        host
      )

    document = fn ->
      {:ok, view} =
        Autogenesis.AgentDrafts.call(
          "get_draft",
          %{"draft_id" => draft["draft_id"], "view" => "document"},
          host
        )

      view["document"]
    end

    tree = document.()
    [first | _] = tree["screens"][tree["initial_screen"]]["children"]

    edit = fn rev, ops, key ->
      {:ok, result} =
        Autogenesis.AgentDrafts.call(
          "edit_draft",
          %{
            "draft_id" => draft["draft_id"],
            "base_revision" => rev,
            "operations" => ops,
            "idempotency_key" => key
          },
          host
        )

      result["revision"]
    end

    rev =
      edit.(
        draft["revision"],
        [%{"op" => "insert_recipe", "recipe" => "signup_slots", "anchor_nid" => first["nid"]}],
        "recipe"
      )

    slots =
      for {id, label} <- [
            {"setup", "Set out tables and chairs"},
            {"welcome", "Welcome guests and label dishes"},
            {"pack", "Pack the leftovers"}
          ],
          do: %{"id" => id, "label" => label, "available" => true, "who" => "", "name" => ""}

    seeded = put_in(document.(), ["state", "slots"], slots)
    rev = edit.(rev, [%{"op" => "replace_surface", "document" => seeded}], "populate")

    assert {:ok, %{"published" => true, "event_id" => id}} =
             Autogenesis.AgentDrafts.call(
               "publish_draft",
               %{
                 "draft_id" => draft["draft_id"],
                 "base_revision" => rev,
                 "idempotency_key" => "share"
               },
               host
             )

    ref = %{"event_id" => id}

    claims = fn actor ->
      {:ok, result} = c("list_interactions", ref, actor)

      for item <- result["interactions"],
          item["kind"] == "claim",
          into: %{},
          do: {item["label"], item["interaction_id"]}
    end

    available = claims.(%{host | scopes: ["events:read"]})

    assert Enum.sort(Map.keys(available)) ==
             Enum.sort(Enum.map(slots, &("Claim " <> &1["label"])))

    assert {:error, "event_unavailable", _} = c("list_interactions", ref, visitor)
    Sandbox.add_member(Sandbox.get_build!(id), visitor.user_id, "invite")
    guest_claims = claims.(visitor)
    assert Map.keys(guest_claims) |> Enum.sort() == Enum.sort(Map.keys(available))

    assert {:ok, %{"outcome" => "claimed"}} =
             interact(ref, available["Claim Set out tables and chairs"], "take-host", %{}, host)

    assert {:ok, %{"outcome" => "claimed"}} =
             interact(
               ref,
               guest_claims["Claim Welcome guests and label dishes"],
               "take-guest",
               %{},
               visitor
             )

    assert map_size(claims.(visitor)) == 1

    # A signed, named guest pairs their device after opening the shared address.
    {:ok, event} = Sandbox.set_visibility(id, "link", host.user_id)
    device = Ecto.UUID.generate()
    {:ok, _} = Participants.upsert(id, "guest:" <> device, %{"name" => "Morgan"})
    alias Autogenesis.MCP.GuestConnection

    {:ok, %{code: code}} =
      GuestConnection.pair(Autogenesis.Auth.sign_guest(device), id, event.share_token)

    {:ok, proof} = GuestConnection.redeem(code)

    accountless =
      %OAuth.Grant{
        client_id: client,
        resource: OAuth.resource(),
        scopes: ~w(events:read events:participate),
        redirect_uri: "https://example.org/callback",
        challenge: "fixture",
        code_expires_at: now,
        expires_at: DateTime.add(now, 3600),
        access_hash: :crypto.strong_rand_bytes(32)
      }
      |> struct(proof)
      |> Repo.insert!()

    {:ok, named_guest} = OAuth.active_actor(accountless.id)
    assert %{"Claim Pack the leftovers" => token} = claims.(named_guest)

    assert {:ok, %{"outcome" => "claimed"}} =
             interact(ref, token, "take-named-guest", %{}, named_guest)

    assert claims.(host) == %{}
  end

  test "a real silent auction resolves a visible lot and records only an accepted bid", %{
    owner: owner,
    guest: guest
  } do
    ast =
      Autogenesis.Templates.get_by_slug("silent-auction")["ast"]
      |> Autogenesis.Templates.materialize_ast()

    open = %{
      "id" => "print",
      "title" => "Studio print",
      "status" => "open",
      "min_bid" => 10,
      "high_bid" => 30
    }

    closed = %{
      "id" => "other",
      "title" => "Closed lot",
      "status" => "closed",
      "min_bid" => 5,
      "high_bid" => 5
    }

    ast = put_in(ast, ["state", "lots"], [open, closed])

    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "auction",
        title: "Auction",
        owner_id: owner.user_id,
        raw_code: Jason.encode!(ast)
      })

    {:ok, b} = Sandbox.set_visibility(b.id, "link", owner.user_id)
    ref = %{"event_url" => Autogenesis.Addresses.url_for(b)}
    {:ok, listing} = c("list_interactions", ref, guest)
    assert [one] = Enum.filter(listing["interactions"], &(&1["kind"] == "row_form"))
    assert one["label"] =~ "Studio print"

    assert {:ok, %{"outcome" => "applied", "value" => 35}} =
             interact(ref, one["interaction_id"], "first-bid", %{"bid_amount" => 35}, guest)

    assert {:error, "interaction_refused", _} =
             interact(ref, one["interaction_id"], "low-bid", %{"bid_amount" => 34}, guest)

    assert [%{"amount" => 35, "lot_id" => "print", "bidder_id" => bidder}] =
             Collections.list(b.id, "bids")

    assert to_string(bidder) == to_string(guest.user_id)

    close_choice = fn actor ->
      {:ok, view} = c("list_interactions", Map.put(ref, "limit", 50), actor)
      Enum.find(view["interactions"], &(&1["label"] == "Close · Studio print"))
    end

    refute close_choice.(guest)
    refute close_choice.(%{owner | scopes: ~w(events:read events:participate)})
    assert %{"interaction_id" => close, "confirmation" => question} = close_choice.(owner)
    assert question =~ "winner"
    assert {:error, "invalid_input", _} = interact(ref, close, "unconfirmed-close", %{}, owner)
    assert {:ok, %{"outcome" => "accepted"}} =
             interact(ref, close, "close-print", %{"confirm" => true}, owner)

    assert Enum.find(Sandbox.Store.get_raw(b.id, "app_state")["lots"], &(&1["id"] == "print"))["status"] == "sold"
    refute close_choice.(owner)
  end
end
