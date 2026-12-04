defmodule AutogenesisWeb.TwoGuestsTest do
  @moduledoc """
  TWO GUESTS AT ONCE (stress pass, Sep 30 2026). The doctrine teaches a
  handful of shapes whose whole point is what happens when two people reach
  for the same thing: the last item, the one free job, the last open slot, a
  secret vote. Each is fired here from two real guest sockets, back to back,
  through the real channel, and the shared state is read afterwards – so a
  taught shape that is only safe on paper fails here, not at a bake sale.

  The doctrine test of Sep 30 found the stock shape wrong (a bare decrement
  "can't oversell") and the booking shape wrong (an id-only match); these pin
  the shapes the doctrine now teaches.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel.Writes

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{email: "two-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    %{owner: owner}
  end

  defp event(owner, state, actions, extra \\ %{}) do
    ast =
      Map.merge(
        %{
          "initial_screen" => "home",
          "state" => state,
          "actions" => actions,
          "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "Hi"}]}}
        },
        extra
      )

    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Bake sale"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    build
  end

  defp guest(build, name) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    assert_reply push(socket, "set_participant", %{"name" => name}), :ok, _, 2_000
    socket
  end

  defp host(build, owner) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp fire(socket, action_id, payload),
    do: push(socket, "dispatch_action", %{"action_id" => action_id, "payload" => payload, "local_state" => %{}})

  defp state(build), do: Writes.read_app_state(build.id, "internal") || %{}

  # Both taps are in flight before either reply is read – the second guest
  # never sees the first one's result before tapping.
  defp both(a, b, action_id, payload) do
    ra = fire(a, action_id, payload)
    rb = fire(b, action_id, payload)
    assert_reply ra, _, reply_a, 5_000
    assert_reply rb, _, reply_b, 5_000
    {reply_a, reply_b}
  end

  test "the last item: a guarded spend sells it once", %{owner: owner} do
    build =
      event(
        owner,
        %{"items" => [%{"id" => "xl", "label" => "XL coat", "qty_left" => 1}], "claims" => []},
        %{
          "take" => %{
            "type" => "sequence",
            "open_to" => "everyone",
            "steps" => [
              %{"type" => "spend", "target" => "items", "match_key" => "id", "match_value" => "$action_payload",
                "field" => "qty_left", "cost" => 1, "insufficient_message" => "That one just went."},
              %{"type" => "array_push", "target" => "claims",
                "value_source" => %{"item" => "$action_payload", "by" => "$context.caller_id"}}
            ]
          }
        }
      )

    both(guest(build, "Ana"), guest(build, "Ben"), "take", "xl")

    s = state(build)
    assert [%{"qty_left" => 0}] = s["items"], "the count went below zero: #{inspect(s["items"])}"
    assert length(s["claims"]) == 1, "both guests got the last coat: #{inspect(s["claims"])}"
  end

  test "the one free job: the compound match gives it to one guest", %{owner: owner} do
    build =
      event(
        owner,
        %{"jobs" => [%{"id" => "ice", "label" => "Bring ice", "claimed_by" => ""}]},
        %{
          "claim" => %{
            "type" => "sequence",
            "open_to" => "everyone",
            "steps" => [
              %{"type" => "array_update", "target" => "jobs",
                "match" => %{"id" => "$action_payload", "claimed_by" => ""},
                "update_payload" => %{"claimed_by" => "$context.caller_id"}},
              %{"type" => "show_toast", "message" => "You've got it"}
            ]
          }
        }
      )

    a = guest(build, "Ana")
    b = guest(build, "Ben")
    {reply_a, reply_b} = both(a, b, "claim", "ice")

    [job] = state(build)["jobs"]
    assert job["claimed_by"] not in [nil, ""]

    # Exactly one of them was told they have it.
    told = for r <- [reply_a, reply_b], %{effects: fx} <- [r], %{message: "You've got it"} <- fx, do: :told
    assert length(told) == 1, "both guests were told they have the job"
  end

  test "the last open slot: the booking's compound match (available: true) books it once", %{owner: owner} do
    build =
      event(
        owner,
        %{"slots" => [%{"id" => "s1", "label" => "4 PM", "available" => true, "buyer_id" => ""}]},
        %{
          "book" => %{
            "type" => "array_update",
            "open_to" => "everyone",
            "target" => "slots",
            "match" => %{"id" => "$action_payload", "available" => true},
            "update_payload" => %{"available" => false, "buyer_id" => "$context.caller_id"}
          }
        }
      )

    a = guest(build, "Ana")
    b = guest(build, "Ben")
    both(a, b, "book", "s1")
    first = state(build)["slots"] |> hd() |> Map.get("buyer_id")

    # A late tap from either guest changes nothing: the slot stays with its booker.
    assert_reply fire(b, "book", "s1"), _, _, 5_000
    assert_reply fire(a, "book", "s1"), _, _, 5_000
    assert [%{"available" => false, "buyer_id" => ^first}] = state(build)["slots"]
  end

  # The silent-auction TEMPLATE, as shipped: its bid is guarded by a condition
  # over a derived key ("higher than the leading bid"), not by a compound
  # match – safe only if the second bid is judged against the first one's
  # result. Two bidders tapping the same amount: one leads, one is told to go
  # higher, and the lot's leading bid is recorded once.
  test "the silent auction: two bids of the same amount, one leader", %{owner: owner} do
    doc = Jason.decode!(File.read!("priv/templates/silent-auction.json"))
    tree = doc["ast"] || doc
    lot = %{"id" => "lot1", "title" => "Quilt", "status" => "open", "min_bid" => 10, "high_bid" => 40, "high_bidder_id" => "", "high_bidder_name" => ""}
    ast = tree |> put_in(["state", "lots"], [lot]) |> Map.put("on_mount", [])

    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Auction"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)

    bid = fn socket ->
      push(socket, "dispatch_action", %{
        "action_id" => "place_bid",
        "payload" => nil,
        "local_state" => %{"selected_lot_id" => "lot1", "bid_amount" => 50}
      })
    end

    # Link guests with no account, as the template promises ("guests bid from
    # their phones"). Until Sep 30 2026 place_bid carried no open_to, and a
    # guest without an account is a visitor at the gate even after answering
    # Going – so nobody who came by the link could bid at all.
    a = guest(build, "Ana")
    b = guest(build, "Ben")

    for s <- [a, b] do
      assert_reply push(s, "set_participant", %{"name" => "Bidder", "email" => "bid-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"}), :ok, _, 2_000
      assert_reply push(s, "rsvp_set", %{"status" => "going"}), :ok, _, 2_000
    end

    ra = bid.(a)
    rb = bid.(b)
    assert_reply ra, status_a, reply_a, 5_000
    assert_reply rb, status_b, reply_b, 5_000

    [lot] = state(build)["lots"]
    assert lot["high_bid"] == 50, "no bid landed: #{inspect({status_a, reply_a, status_b, reply_b})}"

    leading =
      for %{effects: fx} <- [reply_a, reply_b], %{message: "You're the leading bid" <> _} <- fx, do: :lead

    assert length(leading) == 1, "both bidders were told they lead: #{inspect(leading)}"
  end

  # The camping-weekend TEMPLATE: a link guest could add their arrival times
  # and a shared cost, and could take neither back – the removals carried no
  # open_to (found Sep 30 2026). They undo only the guest's own row; the
  # other guest's stays put.
  test "camping weekend: a guest takes back their own times and cost, never another's", %{owner: owner} do
    doc = Jason.decode!(File.read!("priv/templates/camping-weekend.json"))
    ast = Map.put(doc["ast"] || doc, "on_mount", [])
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Camping"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)

    a = guest(build, "Ana")
    b = guest(build, "Ben")
    local = %{"arrive_draft" => "Fri 6 PM", "leave_draft" => "Sun noon", "cost_desc" => "Firewood", "cost_amount" => 20, "cost_category" => "Food shop"}
    go = fn s, id, payload -> push(s, "dispatch_action", %{"action_id" => id, "payload" => payload, "local_state" => local}) end

    for s <- [a, b] do
      assert_reply go.(s, "set_my_times", nil), :ok, _, 5_000
      assert_reply go.(s, "add_cost", nil), :ok, _, 5_000
    end

    # The template ships rows of its own; count from them.
    seeded_arrivals = length(ast["state"]["arrivals"] || [])
    guests_costs = fn -> Enum.filter(state(build)["costs"] || [], &String.starts_with?(to_string(&1["paid_by"]), "guest:")) end
    assert length(state(build)["arrivals"]) == seeded_arrivals + 2
    [cost_a, cost_b] = guests_costs.()

    # Ben cannot take Ana's cost away…
    assert_reply go.(b, "remove_cost", cost_a["id"]), _, _, 5_000
    assert length(guests_costs.()) == 2

    # …and each takes back their own.
    assert_reply go.(a, "clear_my_times", nil), :ok, _, 5_000
    assert_reply go.(b, "remove_cost", cost_b["id"]), :ok, _, 5_000

    s = state(build)
    assert length(s["arrivals"]) == seeded_arrivals + 1
    assert Enum.map(guests_costs.(), & &1["id"]) == [cost_a["id"]]
  end

  # STRESS (Sep 30 2026): three guests, two left – all three taps in flight
  # before any reply is read. Exactly two sell and the count stops at zero.
  test "three guests, two left: the guarded spend sells exactly two", %{owner: owner} do
    build =
      event(
        owner,
        %{"items" => [%{"id" => "pie", "label" => "Pecan pie", "qty_left" => 2}], "claims" => []},
        %{
          "take" => %{
            "type" => "sequence",
            "open_to" => "everyone",
            "steps" => [
              %{"type" => "spend", "target" => "items", "match_key" => "id", "match_value" => "$action_payload",
                "field" => "qty_left", "cost" => 1, "insufficient_message" => "That one just went."},
              %{"type" => "array_push", "target" => "claims",
                "value_source" => %{"item" => "$action_payload", "by" => "$context.caller_id"}}
            ]
          }
        }
      )

    sockets = for n <- ~w(Ana Ben Cy), do: guest(build, n)
    refs = for s <- sockets, do: fire(s, "take", "pie")
    for r <- refs, do: assert_reply(r, _, _, 5_000)

    s = state(build)
    assert [%{"qty_left" => 0}] = s["items"], "the count went wrong: #{inspect(s["items"])}"
    assert length(s["claims"]) == 2, "#{length(s["claims"])} of three guests got one of two pies"
  end

  # STRESS: a guest firing the host's own action by id – the reveal a sealed
  # vote waits for – is refused, and the votes stay sealed.
  test "a guest firing a host-only action is refused", %{owner: owner} do
    build =
      event(
        owner,
        %{"votes" => [], "revealed" => false},
        %{"reveal" => %{"type" => "update_state", "owner_only" => true, "target" => "revealed", "value" => true}}
      )

    assert_reply fire(guest(build, "Ana"), "reveal", nil), _, _, 5_000
    assert state(build)["revealed"] == false, "a guest revealed the votes"
  end

  # STRESS: the last spot. Capacity 2, one already going; two link guests
  # answer Going at the same moment. At most one of them gets in.
  test "the last RSVP spot: two guests answer Going at once, one gets it", %{owner: owner} do
    build = event(owner, %{}, %{})
    {:ok, _} = Autogenesis.Participants.upsert(build.id, "early-#{build.id}", %{"name" => "Early", "email" => "early-#{build.id}@example.com"})
    {:ok, _} = Autogenesis.Rsvps.set(build.id, "early-#{build.id}", %{"status" => "going"})
    {:ok, _} = build |> Ecto.Changeset.change(capacity: 2) |> Repo.update()

    [a, b] =
      for n <- ~w(Ana Ben) do
        s = guest(build, n)
        assert_reply push(s, "set_participant", %{"name" => n, "email" => "#{String.downcase(n)}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"}), :ok, _, 2_000
        s
      end

    ra = push(a, "rsvp_set", %{"status" => "going"})
    rb = push(b, "rsvp_set", %{"status" => "going"})
    assert_reply ra, status_a, _, 5_000
    assert_reply rb, status_b, _, 5_000

    going = Autogenesis.Rsvps.counts(build.id).going
    assert going <= 2, "capacity 2, #{going} going (replies #{status_a}/#{status_b}) – both guests took the last spot"
  end

  # The control: the same two answers one after the other – the second is
  # told the event is full. (If this passes and the one above fails, the
  # check is right and only the race gets past it.)
  test "the last RSVP spot, one after the other: the second is told it's full", %{owner: owner} do
    build = event(owner, %{}, %{})
    {:ok, _} = Autogenesis.Participants.upsert(build.id, "early-#{build.id}", %{"name" => "Early", "email" => "early-#{build.id}@example.com"})
    {:ok, _} = Autogenesis.Rsvps.set(build.id, "early-#{build.id}", %{"status" => "going"})
    {:ok, _} = build |> Ecto.Changeset.change(capacity: 2) |> Repo.update()

    [a, b] =
      for n <- ~w(Ana Ben) do
        s = guest(build, n)
        assert_reply push(s, "set_participant", %{"name" => n, "email" => "#{String.downcase(n)}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"}), :ok, _, 2_000
        s
      end

    assert_reply push(a, "rsvp_set", %{"status" => "going"}), :ok, _, 5_000
    assert_reply push(b, "rsvp_set", %{"status" => "going"}), :error, %{code: "full"}, 5_000
    assert Autogenesis.Rsvps.counts(build.id).going == 2
  end

  # STRESS SET 4 (Sep 30 2026). Two HOSTS, one seat: the owner and a co-host
  # each let a different waiting guest in at the same moment. The Approve
  # door's room check and write are one locked step (`Rsvps.seat_locked/2`).
  test "two hosts let two waiting guests into the last seat at once: one gets it", %{owner: owner} do
    build = event(owner, %{}, %{})
    {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_privacy" => "approval"})
    {:ok, _} = build |> Ecto.Changeset.change(capacity: 2) |> Repo.update()

    {:ok, _} = Autogenesis.Participants.upsert(build.id, "in-#{build.id}", %{"name" => "In", "email" => "in-#{build.id}@example.com"})
    {:ok, _} = Autogenesis.Rsvps.set(build.id, "in-#{build.id}", %{"status" => "going", "approval" => "approved"})

    for k <- ~w(ana ben) do
      {:ok, _} = Autogenesis.Participants.upsert(build.id, "#{k}-#{build.id}", %{"name" => k, "email" => "#{k}-#{build.id}@example.com"})
      {:ok, _} = Autogenesis.Rsvps.set(build.id, "#{k}-#{build.id}", %{"status" => "going", "approval" => "pending"})
    end

    {:ok, cohost} = Autogenesis.Accounts.register_user(%{email: "co-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    a = host(build, owner)
    b = host(build, cohost)
    ra = push(a, "rsvp_approve", %{"member_key" => "ana-#{build.id}", "decision" => "approve"})
    rb = push(b, "rsvp_approve", %{"member_key" => "ben-#{build.id}", "decision" => "approve"})
    assert_reply ra, status_a, _, 5_000
    assert_reply rb, status_b, _, 5_000

    going = Autogenesis.Rsvps.counts(build.id).going
    assert going <= 2, "capacity 2, #{going} going (#{status_a}/#{status_b}) – both hosts let someone into the last seat"
    assert Enum.sort([status_a, status_b]) == [:error, :ok]
  end

  # STRESS SET 4: the claims pointer's quota – dessert needs ONE dish, and
  # two guests bring one at the same moment. One lands; the other is told.
  test "the last dish a course needs: two guests bring one at once, one lands", %{owner: owner} do
    build =
      event(
        owner,
        %{"courses" => [%{"id" => "dessert", "label" => "Dessert", "needed" => 1}], "dishes" => []},
        %{
          "bring" => %{
            "type" => "collection_insert",
            "open_to" => "everyone",
            "collection" => "dishes",
            "value_source" => %{"course_id" => "$action_payload", "name" => "$context.caller_name", "user_id" => "$context.caller_id"}
          }
        },
        %{
          "claims" => %{
            "source" => "courses",
            "item" => "label",
            "category" => "id",
            "needed" => "needed",
            "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name", "who_key" => "user_id"}
          }
        }
      )

    both(guest(build, "Ana"), guest(build, "Ben"), "bring", "dessert")

    dishes = Autogenesis.Collections.list(build.id, "dishes")
    assert length(dishes) == 1, "dessert needed one dish and got #{length(dishes)}"
  end

  # STRESS SET 4: one guest, one vote – a double tap, both taps in flight.
  test "a double tap on a one-per-person vote counts once", %{owner: owner} do
    build =
      event(owner, %{"votes" => []}, %{
        "vote" => %{
          "type" => "array_push",
          "open_to" => "everyone",
          "target" => "votes",
          "unique_by" => "voter_id",
          "value_source" => %{"choice" => "$action_payload", "voter_id" => "$context.caller_id"}
        }
      })

    ana = guest(build, "Ana")
    r1 = fire(ana, "vote", "tacos")
    r2 = fire(ana, "vote", "tacos")
    assert_reply r1, _, _, 5_000
    assert_reply r2, _, _, 5_000

    assert length(state(build)["votes"]) == 1, "one guest's double tap voted #{length(state(build)["votes"])} times"
  end

  # STRESS SET 5 (Sep 30 2026) – the shipped templates' own claim shapes.
  defp from_template(owner, slug) do
    doc = Jason.decode!(File.read!("priv/templates/#{slug}.json"))
    ast = Map.put(doc["ast"] || doc, "on_mount", [])
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: doc["title"]})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    build
  end

  # The hike's kit list is a claims pointer with a quota ("needed": 1 on the
  # map and compass); a claim is a row in "packed". Two guests take the map at
  # the same moment: one carries it.
  test "the hike's kit list: two guests take the last map at once, one carries it", %{owner: owner} do
    build = from_template(owner, "mountain-hike")
    both(guest(build, "Ana"), guest(build, "Ben"), "claim_line", %{"gear_id" => "g1"})

    packed = Autogenesis.Collections.list(build.id, "packed") |> Enum.filter(&(&1["gear_id"] == "g1"))
    assert length(packed) == 1, "the map was needed once and claimed #{length(packed)} times"
  end

  # The spare flask is needed twice; three guests reach for it at once.
  test "the hike's spare flask, needed twice: three guests at once, two carry it", %{owner: owner} do
    build = from_template(owner, "mountain-hike")
    sockets = for n <- ~w(Ana Ben Cy), do: guest(build, n)
    refs = for s <- sockets, do: fire(s, "claim_line", %{"gear_id" => "g3"})
    for r <- refs, do: assert_reply(r, _, _, 5_000)

    packed = Autogenesis.Collections.list(build.id, "packed") |> Enum.filter(&(&1["gear_id"] == "g3"))
    assert length(packed) == 2, "two flasks were needed and #{length(packed)} were claimed"
  end

  # The bar crawl's jobs: a compound match (the job AND nobody on it).
  test "the bar crawl: two guests take the same job at once, one holds it", %{owner: owner} do
    build = from_template(owner, "bar-crawl")
    a = guest(build, "Ana")
    b = guest(build, "Ben")
    both(a, b, "claim_job", "jb_table")

    job = Enum.find(state(build)["jobs"], &(&1["id"] == "jb_table"))
    assert job["claimed_by_name"] in ["Ana", "Ben"], "nobody holds the job: #{inspect(job)}"
    holder = job["claimed_by"]

    # The one who missed out cannot release it either (own_only).
    loser = if job["claimed_by_name"] == "Ana", do: b, else: a
    assert_reply fire(loser, "unclaim_job", "jb_table"), _, _, 5_000
    assert Enum.find(state(build)["jobs"], &(&1["id"] == "jb_table"))["claimed_by"] == holder,
           "a guest released another guest's job"
  end

  # The gift exchange is a known circle signed in on their own devices
  # (own_devices): two members claim the same wish at once – one holds it,
  # and only that one is told they have it.
  test "the gift exchange: two members claim the same wish at once, one holds it", %{owner: owner} do
    build = from_template(owner, "gift-exchange")

    [a, b] =
      for n <- ~w(Ana Ben) do
        {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{String.downcase(n)}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
        u = u |> Ecto.Changeset.change(signature_name: n) |> Repo.update!()
        :ok = Sandbox.add_member(build, u.id, "invite")
        host(build, u)
      end

    :ok =
      Autogenesis.Collections.insert(build.id, "wishes", %{
        "id" => "w1", "owner_id" => "someone-else", "owner_name" => "Cy", "item" => "Wool scarf",
        "claimed" => false, "claimed_by_id" => "", "claimed_by_name" => ""
      })

    {reply_a, reply_b} = both(a, b, "claim_wish", "w1")

    [wish] = Autogenesis.Collections.list(build.id, "wishes")
    assert wish["claimed_by_name"] in ["Ana", "Ben"], "nobody holds the wish: #{inspect({wish, reply_a, reply_b})}"

    told = for %{effects: fx} <- [reply_a, reply_b], %{message: "Claimed" <> _} <- fx, do: :told
    assert length(told) == 1, "#{length(told)} members were told they claimed the one scarf"
  end

  test "a sealed vote: nobody sees another guest's pick before the reveal", %{owner: owner} do
    build =
      event(
        owner,
        %{"votes" => [], "revealed" => false},
        %{
          "vote" => %{
            "type" => "array_push",
            "open_to" => "everyone",
            "target" => "votes",
            "value_source" => %{"choice" => "$action_payload", "voter_id" => "$context.caller_id"}
          },
          "reveal" => %{"type" => "update_state", "owner_only" => true, "target" => "revealed", "value" => true}
        },
        %{"scopes" => %{"votes" => %{"sealed_until" => "revealed", "author_field" => "voter_id"}}}
      )

    a = guest(build, "Ana")
    b = guest(build, "Ben")

    assert_reply fire(a, "vote", "the butler"), :ok, _, 5_000
    assert_reply fire(b, "vote", "the cook"), :ok, %{state: seen_by_b}, 5_000

    assert Enum.map(seen_by_b["votes"] || [], & &1["choice"]) == ["the cook"],
           "Ben's device received Ana's sealed vote: #{inspect(seen_by_b["votes"])}"

    assert_reply fire(host(build, owner), "reveal", nil), :ok, _, 5_000
    assert_reply fire(b, "vote", "the gardener"), :ok, %{state: after_reveal}, 5_000
    assert "the butler" in Enum.map(after_reveal["votes"], & &1["choice"])
  end
end
