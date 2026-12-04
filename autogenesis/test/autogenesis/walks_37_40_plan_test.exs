defmodule Autogenesis.Walks3740PlanTest do
  @moduledoc """
  WALKS-37-40-PLAN (Oct 7 2026): the four problems decided after the review
  of Journeys 37–40 – the +1 as a whole guest, the volunteer who never
  answered, a shop that is not a party, and a surprise. Each test fails on
  the code before the pass.
  """
  use ExUnit.Case
  import Swoosh.TestAssertions

  alias Autogenesis.{Accounts, Asks, AsksValidator, Attendance, ClaimRelease, Claims, EmailConsent, EventBans}
  alias Autogenesis.{GuestPrivacy, Helping, Invites, Orders, Repo, Reuse, Rsvps, Sandbox, Surprise, Watchers}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(prefix \\ "u") do
    {:ok, u} = Accounts.register_user(%{email: "#{prefix}-#{unique()}@example.com"})
    u
  end

  defp event(owner, ast, attrs \\ %{}) do
    {:ok, b} = Sandbox.create_build(Map.merge(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "The Night"}, attrs))
    b
  end

  # ── §2 the +1 as a whole guest ────────────────────────────────────────────

  describe "questions every person in the party answers (§2)" do
    @main [%{"key" => "main", "label" => "Main", "kind" => "choice", "options" => ["Fish", "Beef"], "each" => true}]

    defp row(key, plus, answers, guests \\ []),
      do: %{member_key: key, plus_ones: plus, answers: answers, guests: guests, item_key: ""}

    test "the tally and the chase count heads, not answers" do
      [q] = Asks.normalize_questions(@main)
      marta = row("m", 1, %{"main" => "Fish", "_party" => [%{"main" => "Beef"}]}, ["Joe"])
      sam = row("s", 1, %{"main" => "Fish"})

      assert %{"answered" => 3, "of" => 4} = Asks.tally([marta, sam], q)
      # Sam answered for himself and not for the person he brings.
      assert Asks.owing([marta, sam], q) == ["s"]
    end

    test "the host's list carries each brought guest's answer, under their own name" do
      questions = Asks.normalize_questions(@main)
      marta = row("m", 1, %{"main" => "Fish", "_party" => [%{"main" => "Beef"}]}, ["Joe"])

      [p] = Asks.people([marta], questions, %{"m" => "Marta"})
      assert [%{"name" => "Joe", "answers" => %{"main" => "Beef"}}] = p["party"]
    end

    test "the guest's own \"still to answer\" waits for everyone they bring" do
      questions = Asks.normalize_questions(@main)
      assert Asks.missing(%{"main" => "Fish"}, questions, 1) == ["main"]
      assert Asks.missing(%{"main" => "Fish", "_party" => [%{"main" => "Beef"}]}, questions, 1) == []
      # Alone, their own answer is enough – as it always was.
      assert Asks.missing(%{"main" => "Fish"}, questions) == []
    end

    test "a question the host fills in can't be asked of everyone in a party" do
      ast = %{"ui" => %{"type" => "Rsvp", "asks" => [%{"key" => "t", "label" => "Table", "kind" => "text", "answered_by" => "host", "each" => true}]}}
      assert {:error, [e]} = AsksValidator.validate(ast)
      assert e =~ "\"each\""
      assert :ok == AsksValidator.validate(%{"ui" => %{"type" => "Rsvp", "asks" => @main}})
    end
  end

  describe "a seat for every head (§2)" do
    @seats %{
      "initial_screen" => "home",
      "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}},
      "claims" => %{
        "source" => "tables",
        "item" => "name",
        "needed" => "seats",
        "via" => %{"source" => "seats", "key" => "table_id", "who" => "name", "who_key" => "user_id", "qty" => "party"}
      },
      "state" => %{
        "tables" => [%{"id" => "t1", "name" => "Table 1", "seats" => 4}],
        "seats" => [%{"id" => "s1", "table_id" => "t1", "name" => "Ana", "user_id" => "ana", "party" => 2}]
      },
      "actions" => %{}
    }

    test "a party of three does not fit where two of four are taken; a party of two does" do
      spec = Claims.quota_spec(@seats, "seats")
      items = @seats["state"]["tables"]
      fills = @seats["state"]["seats"]

      assert Claims.quota_reached?(spec, items, fills, %{"table_id" => "t1", "party" => 3})
      refute Claims.quota_reached?(spec, items, fills, %{"table_id" => "t1", "party" => 2})
      # One each, as before, where the fills carry no count.
      refute Claims.quota_reached?(%{spec | via: Map.delete(spec.via, :qty)}, items, fills, %{"table_id" => "t1", "party" => 9})
    end

    test "$context.caller_party is 1 + the plus-ones on a going answer, else 1" do
      b = event(user("host"), @seats)
      assert Rsvps.party_of(b.id, "ana") == 1
      {:ok, _} = Rsvps.set(b.id, "ana", %{"status" => "going", "plus_ones" => 2})
      assert Rsvps.party_of(b.id, "ana") == 3
      {:ok, _} = Rsvps.set(b.id, "ana", %{"status" => "maybe", "plus_ones" => 2})
      assert Rsvps.party_of(b.id, "ana") == 1
    end

    test "a party that grows takes its seats with it" do
      b = event(user("host"), @seats)
      :ok = ClaimRelease.resize(b, "ana", 3)

      seats = Sandbox.Store.get_raw(b.id, "app_state", %{})["seats"]
      assert [%{"id" => "s1", "party" => 3}] = seats
    end
  end

  # ── §3 the volunteer who never answered ───────────────────────────────────

  describe "somebody helping (§3)" do
    @posts %{
      "initial_screen" => "home",
      "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}},
      "claims" => %{"source" => "posts", "item" => "title", "holder" => "who", "holder_key" => "who_id"},
      "state" => %{
        "posts" => [
          %{"id" => "p1", "title" => "Marshal – mile 2", "who" => "Ellen", "who_id" => "ellen"},
          %{"id" => "p2", "title" => "Water table", "who" => "Typed Name"},
          %{"id" => "p3", "title" => "Finish line", "who" => "Ron", "who_id" => "ron"}
        ]
      },
      "actions" => %{}
    }

    test "holders are read by identity only – a typed name is nobody" do
      held = Claims.holders_from(@posts, @posts["state"], nil)
      assert held == %{"ellen" => ["Marshal – mile 2"], "ron" => ["Finish line"]}
    end

    test "is not chased, is not to answer on the home, and hears the day with the people going" do
      host = user("host")
      b = event(host, @posts, %{guest_privacy: "rsvp"})
      # Ron answered; Ellen only took a post.
      {:ok, _} = Rsvps.set(b.id, "ron", %{"status" => "maybe"})

      assert "ellen" in Rsvps.responded_keys(b.id)
      assert Helping.unanswered(b) == %{"ellen" => ["Marshal – mile 2"]}
      assert Helping.unanswered_counts([b]) == %{b.id => 1}

      stand = Attendance.standing(b)
      assert MapSet.member?(stand.going, "ellen")
      # A maybe holding something stays a maybe.
      refute MapSet.member?(stand.going, "ron")

      keys = GuestPrivacy.address_keys(b)
      assert keys == :all or MapSet.member?(keys, "ellen")
    end

    test "a page with no list pays nothing and finds nobody" do
      plain = %{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}, "state" => %{}, "actions" => %{}}
      b = event(user("host"), plain)
      refute Helping.possible?(b)
      assert Helping.unanswered_counts([b]) == %{}
    end
  end

  # ── §4 a shop is not a party ──────────────────────────────────────────────

  describe "a shop's orders (§4)" do
    defp bake_sale do
      "priv/templates/bake-sale.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")
    end

    test "the order list, its paid field and what the buyer picked – never their name or contact" do
      [spec] = Orders.specs(bake_sale())
      assert spec.orders == "orders"
      assert spec.paid == "paid"
      assert spec.picked == ["pickup_window"]
      assert Orders.contact_fields(bake_sale()) == %{name: "buyer_name", email: "buyer_contact"}
    end

    test "the confirmation names the page's own items and formats the total" do
      [spec] = Orders.specs(bake_sale())
      order = %{"lines" => [%{"item_id" => "i1", "qty" => 3, "name" => "whatever the device said"}, %{"item_id" => "i2", "qty" => 1}], "total" => 23.5, "pickup_window" => "10–11am"}
      state = %{"items" => [%{"id" => "i1", "name" => "Cider donuts"}, %{"id" => "i2", "name" => "Hand pie"}]}

      assert Orders.order_lines(order, spec, state, %{cost_currency: "USD"}) == [
               "Your order: 3 × Cider donuts, 1 × Hand pie – $23.50",
               "Pickup window: 10–11am"
             ]
    end

    test "the buyer is told what they ordered, at the address they gave themselves" do
      ast = bake_sale()
      b = event(user("host"), ast)
      token = "buyer-#{unique()}"
      {:ok, _} = Autogenesis.Participants.upsert(b.id, token, %{"name" => "Bo", "email" => "bo-#{unique()}@example.com"})
      # The template ships an empty table; one treat on it.
      item = %{"id" => "i1", "name" => "Cider donuts", "price_num" => 3.5, "qty_left" => 10}
      ast = put_in(ast, ["state", "items"], [item])
      order = %{"customer_token" => token, "lines" => [%{"item_id" => item["id"], "qty" => 2}], "total" => 7.0, "pickup_window" => "10–11am"}

      assert :ok = Orders.confirm(b.id, token, ast["actions"]["place_order"], order, ast["state"])

      assert_email_sent(fn email ->
        assert email.text_body =~ "Thanks for your order from The Night."
        assert email.text_body =~ "Your order: 2 × #{item["name"]} – 7"
        assert email.text_body =~ "Pickup window: 10–11am"
      end)
    end

    test "unpaid orders keep the shop on the host's desk, and harder once it's over" do
      state = %{"orders" => [%{"id" => "o1", "paid" => false}, %{"id" => "o2", "paid" => true}, %{"id" => "o3", "paid" => false, "status" => "cancelled"}]}
      assert Orders.unpaid(bake_sale(), state, nil) == 1

      during = Watchers.orders_unpaid(%{orders_unpaid: 1, days_to_go: 0}, %{}, nil)
      assert during.severity == :info and during.title == "One order not marked paid"
      after_it = Watchers.orders_unpaid(%{orders_unpaid: 3, days_to_go: -2, ended: true}, %{}, nil)
      assert after_it.severity == :attention and after_it.title == "3 orders not marked paid"
      # Before the sale opens there is nothing to chase.
      assert Watchers.orders_unpaid(%{orders_unpaid: 3, days_to_go: 2}, %{}, nil) == nil
      # A page that never asks whether an order was paid counts nothing.
      assert Orders.unpaid(%{"actions" => %{}}, state, nil) == nil
    end

    test "Run it again offers the people who ordered" do
      host = user("host")
      buyer = user("buyer")
      ast = put_in(bake_sale(), ["state", "orders"], [%{"id" => "o1", "customer_token" => to_string(buyer.id), "paid" => false}])
      b = event(host, ast)
      :ok = Sandbox.add_member(b, buyer.id, "invite")

      assert Orders.buyer_keys(b) == [to_string(buyer.id)]
      assert %{"ordered" => %{"count" => 1, "available" => true}} = Reuse.people_options(b)
      assert "ordered" in Reuse.people_choices()
    end
  end

  # ── §5 a surprise ─────────────────────────────────────────────────────────

  describe "it's a surprise for… (§5)" do
    @page %{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}, "state" => %{}, "actions" => %{}}

    test "keeps the address off at every door a ban does, says why to the host, and is never emailed" do
      host = user("host")
      elena = user("elena")
      b = event(host, @page)

      {:ok, %{"name" => "Elena"}} = Surprise.put(b, "Elena", String.upcase(elena.email))

      assert EventBans.banned?(b.id, {:email, elena.email})
      assert EventBans.banned?(b.id, elena.id)
      refute EventBans.banned?(b.id, {:email, "someone-else@example.com"})
      # Never on the host's "Not allowed back" list.
      assert EventBans.list(b.id) == []

      assert {:error, "That's Elena's address – the surprise is for Elena."} = Invites.send(b.id, host.id, elena.email)

      p = %Sandbox.Participant{email: elena.email, email_by: "self", build_id: b.id}
      refute EmailConsent.mailable?(p, [])
      assert EmailConsent.mailable?(%{p | email: "friend@example.com"}, [])
    end

    test "the person it is for can't be a host, a host is never kept off, and taking it off opens the door" do
      host = user("host")
      b = event(host, @page)

      assert {:error, _} = Surprise.put(b, "Me", host.email)
      assert {:error, _} = Surprise.put(b, "", nil)

      {:ok, _} = Surprise.put(b, "Elena", "elena-#{unique()}@example.com")
      refute Surprise.kept_off?(b.id, host.id)
      # A name alone keeps nobody off: nothing is matched on a name.
      {:ok, _} = Surprise.put(b, "Elena", nil)
      refute Surprise.kept_off?(b.id, {:guest, "tok", "elena@example.com"})

      Surprise.clear(b)
      assert Surprise.get(b.id) == nil
    end

    test "the event carries the name for the line above the page – never the address" do
      b = event(user("host"), @page)
      {:ok, _} = Surprise.put(b, "Elena", "elena-#{unique()}@example.com")

      detail = AutogenesisWeb.ChannelSerializers.build_detail(Sandbox.get_build!(b.id))
      assert detail["surprise"] == %{"name" => "Elena"}
    end
  end
end
