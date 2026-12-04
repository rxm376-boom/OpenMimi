defmodule Autogenesis.HostOptionsTest do
  @moduledoc """
  THE HOST GETS THE OPTION (owner, Oct 10 2026): every rule the platform used
  to fix for an event, and every block setting only the model could write, is
  now the host's – the platform picks only the default. The server's half.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Asks, ClaimRelease, Participants, Repo, Sandbox, Stock}
  alias Autogenesis.Builds.Draft

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp page(node), do: %{"screens" => %{"main" => %{"type" => "Page", "children" => [Map.put(node, "nid", "n1")]}}}

  defp set(node, props) do
    {:ok, ast} = Draft.apply_node_op(page(node), "set_style", ["screens", "main", "children", 0], node["type"], Map.put(props, "nid", "n1"))
    hd(ast["screens"]["main"]["children"])
  end

  describe "a block's settings and words, through the one block writer" do
    test "words: set, capped, cleared back to the block's own" do
      n = set(%{"type" => "Waitlist"}, %{"title" => "  The  line ", "cta_label" => "Get in line"})
      assert n["title"] == "The line" and n["cta_label"] == "Get in line"
      refute Map.has_key?(set(n, %{"title" => ""}), "title")
      assert String.length(set(n, %{"book_label" => String.duplicate("x", 99)})["book_label"]) == 30
    end

    test "empty words merge over what the block says" do
      n = set(%{"type" => "SlotBoard", "empty" => %{"icon" => "calendar", "title" => "None"}}, %{"empty" => %{"title" => "All booked"}})
      assert n["empty"] == %{"icon" => "calendar", "title" => "All booked"}
    end

    test "the RSVP's answers: Going always stays" do
      assert set(%{"type" => "Rsvp"}, %{"options" => ["no", "going"]})["options"] == ["going", "no"]
      refute Map.has_key?(set(%{"type" => "Rsvp"}, %{"options" => ["maybe"]}), "options")
    end

    test "options, mode and sort mean something else elsewhere, so they hold only where the host sets them" do
      poll = %{"type" => "DatePoll", "options" => ["2026-10-01"]}
      assert set(poll, %{"options" => ["going"]})["options"] == ["2026-10-01"]
      refute Map.has_key?(set(%{"type" => "DatePicker"}, %{"mode" => "book"}), "mode")
      assert set(%{"type" => "SlotBoard"}, %{"mode" => "book"})["mode"] == "book"
      assert set(%{"type" => "List"}, %{"sort" => %{"by" => "name", "order" => "desc"}})["sort"] == %{"by" => "name", "order" => "desc"}
      refute Map.has_key?(set(%{"type" => "List"}, %{"sort" => %{"by" => "x; drop"}}), "sort")
      assert set(%{"type" => "Leaderboard", "sort" => "asc"}, %{"sort" => %{"by" => "a"}})["sort"] == "asc"
    end

    test "the rest take their closed values" do
      n =
        set(%{"type" => "Rsvp"}, %{"when_full" => "closed"})
        |> Map.put("type", "SlotBoard")
        |> set(%{"going_only" => true, "keep_on_no" => true})

      assert n["when_full"] == "closed" and n["going_only"] == true and n["keep_on_no"] == true
      assert set(%{"type" => "Cart"}, %{"low_at" => 5})["low_at"] == 5
      assert set(%{"type" => "Agenda"}, %{"day_starts_at" => 4})["day_starts_at"] == 4
      refute Map.has_key?(set(%{"type" => "Agenda"}, %{"day_starts_at" => 30}), "day_starts_at")
    end
  end

  describe "a slot board for people going" do
    @take %{
      "type" => "array_update",
      "target" => "slots",
      "match" => %{"id" => "$action_payload.id", "available" => true},
      "update_payload" => %{"available" => false, "who" => "$context.caller_id"},
      "payload" => %{"id" => "s1"}
    }

    defp board(extra) do
      %{"screens" => %{"main" => %{"type" => "Page", "children" => [Map.merge(%{"type" => "SlotBoard", "data_source" => "$state.slots", "who_key" => "who"}, extra)]}}}
    end

    defp take(ast, ctx), do: ActionExecutor.execute(@take, %{"slots" => [%{"id" => "s1", "available" => true, "who" => ""}]}, Map.put(ctx, "ast", ast))

    test "someone not going is told, and nothing is booked; with it off, they book" do
      {state, effects} = take(board(%{"going_only" => true}), %{"caller_id" => "guest:casey", "build_id" => -1})
      assert [%{"available" => true}] = state["slots"]
      assert Enum.any?(effects, &match?({:toast, "Booking is for people who are going" <> _, "warning"}, &1))

      {state, _} = take(board(%{}), %{"caller_id" => "guest:casey", "build_id" => -1})
      assert [%{"available" => false}] = state["slots"]

      {state, _} = take(board(%{"going_only" => true}), %{"caller_id" => 1, "is_host" => true})
      assert [%{"available" => false}] = state["slots"]
    end
  end

  describe "a piece on hold, and a price that changed" do
    # The yard sale's own checkout (`reserve_cart`).
    @checkout %{
      "type" => "checkout",
      "cart" => "$local.cart",
      "line_match_field" => "item_id",
      "line_qty_field" => "qty",
      "line_price_field" => "price",
      "stock" => "items",
      "stock_match_key" => "id",
      "stock_field" => "qty_left",
      "stock_price_field" => "price",
      "record_to" => "claims",
      "total_field" => "total"
    }

    defp shop(held_for, cart_price) do
      state = %{"items" => [%{"id" => "chair", "name" => "Walnut chair", "price" => 65, "qty_left" => 1, "held_for" => held_for}], "claims" => []}
      # A shop holds stock only for a real name and an email (owner, Oct 12 2026).
      ctx = %{"caller_name" => "Maya", "caller_email" => "maya@example.com",
              "local_state" => %{"cart" => [%{"id" => "l1", "item_id" => "chair", "name" => "Walnut chair", "price" => cart_price, "qty" => 1}]}}
      {state, ctx}
    end

    test "held for someone else: refused by name, nothing recorded" do
      {state, ctx} = shop("guest:maya", 65)
      {after_state, effects} = ActionExecutor.execute(@checkout, state, Map.put(ctx, "caller_id", "guest:riley"))
      assert after_state["claims"] == []
      assert Enum.any?(effects, &match?({:toast, "Walnut chair is on hold" <> _, "warning"}, &1))
    end

    test "the buyer it's held for buys it, and the hold is done; a changed price is said" do
      {state, ctx} = shop("guest:maya", 80)
      {after_state, effects} = ActionExecutor.execute(@checkout, state, Map.put(ctx, "caller_id", "guest:maya"))
      assert [%{"total" => 65.0}] = after_state["claims"]
      assert [%{"qty_left" => 0, "held_for" => ""}] = after_state["items"]
      assert Enum.any?(effects, &match?({:toast, "Prices changed since you added them – your order came to " <> _, "info"}, &1))
    end

    test "the yard sale's accept holds the piece only when the host's switch is on" do
      ast = "priv/templates/yard-sale.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")
      assert ast["state"]["offer_holds"] == false
      accept = ast["actions"]["accept_offer"]
      offer = %{"id" => "o1", "item_id" => "chair", "amount" => 65, "customer_token" => "guest:maya", "created_by" => "guest:maya"}
      items = [%{"id" => "chair", "price" => 80, "qty_left" => 1}]
      host = %{"caller_id" => 1, "is_owner" => true, "is_host" => true, "ast" => ast}

      {off, _} = ActionExecutor.execute(Map.put(accept, "payload", offer), %{"items" => items, "offer_holds" => false}, host)
      refute Map.get(hd(off["items"]), "held_for")
      {on, _} = ActionExecutor.execute(Map.put(accept, "payload", offer), %{"items" => items, "offer_holds" => true}, host)
      assert hd(on["items"])["held_for"] == "guest:maya"
    end
  end

  describe "running low, Can't and the cap on questions" do
    test "the host's number says when the desk calls it running low" do
      ast = %{
        "actions" => %{"buy" => %{"type" => "checkout", "stock" => "items", "stock_field" => "qty_left", "record_to" => "orders"}},
        "screens" => %{"main" => %{"type" => "Page", "children" => [%{"type" => "Cart", "low_at" => 5}]}}
      }

      state = %{"items" => [%{"id" => "a", "name" => "Scones", "qty_left" => 4}], "orders" => []}
      assert [%{item: "Scones"}] = Stock.summary(ast, state, nil).low
      default = put_in(ast, ["screens", "main", "children"], [%{"type" => "Cart"}])
      assert Stock.summary(default, state, nil).low == []
    end

    test "a list that keeps what somebody took when they say Can't – and frees it when they leave" do
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "keep-#{stamp()}@example.com"})

      ast =
        Jason.encode!(%{
          "claims" => %{"source" => "jobs", "item" => "title", "holder" => "claimed_by_name", "holder_key" => "claimed_by"},
          "state" => %{"jobs" => []},
          "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}, %{"type" => "List", "data_source" => "$state.jobs", "keep_on_no" => true}]}}
        })

      {:ok, b} = Sandbox.create_build(%{prompt: "potluck", raw_code: ast, owner_id: owner.id, title: "Potluck"})
      {:ok, _} = Sandbox.set_lifecycle(b.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
      token = "guest:priya-#{stamp()}"
      {:ok, _} = Participants.upsert(b.id, token, %{"name" => "Priya"})
      Sandbox.Store.put_quiet(b.id, "app_state", %{"jobs" => [%{"id" => "j1", "title" => "Dessert", "claimed_by_name" => "Priya", "claimed_by" => token}]})
      build = Sandbox.get_build!(b.id)

      assert {:ok, []} = ClaimRelease.free(build, token, "no")
      assert {:ok, ["Dessert"]} = ClaimRelease.free(build, token, "left")
    end

    test "Run it again starts a shop full again, or keeps what was left – the host's pick" do
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "bakery-#{stamp()}@example.com"})
      ast = "priv/templates/bake-sale.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")
      {:ok, b} = Sandbox.create_build(%{prompt: "bake sale", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Honey & Hearth"})
      loaf = %{"id" => "loaf", "name" => "Sourdough", "price" => 8, "qty_start" => 3, "qty_left" => 1}
      {:ok, _} = Autogenesis.Builds.StateServer.update_on(b.id, "internal", fn s -> s = Map.put(s || %{}, "items", [loaf]); {s, s} end)
      source = Sandbox.get_build!(b.id)

      assert Autogenesis.Reuse.people_options(source)["restock"]["available"] == true

      left = fn opts ->
        {:ok, copy, _} = Autogenesis.Reuse.fork_with(source, owner.id, opts)
        {:ok, s} = Autogenesis.Builds.StateServer.update_on(copy.id, "internal", fn s -> {s, s} end)
        hd(s["items"])["qty_left"]
      end

      assert left.(%{"people" => "none"}) == 3
      assert left.(%{"people" => "none", "stock" => "left"}) == 1
    end

    test "a guest's photo folder is theirs, for this event, and no account's" do
      seg = Autogenesis.Uploads.guest_segment(42, "guest:abc")
      assert seg =~ ~r/^g42x[0-9a-f]{16}$/
      assert Autogenesis.Uploads.guest_owner("prompt-uploads/#{seg}/u-photo.jpg") == seg
      assert Autogenesis.Uploads.upload_owner("prompt-uploads/#{seg}/u-photo.jpg") == nil
      assert Autogenesis.Uploads.guest_owner("prompt-uploads/7/u-photo.jpg") == nil
      refute seg == Autogenesis.Uploads.guest_segment(43, "guest:abc")
      refute seg == Autogenesis.Uploads.guest_segment(42, "guest:abd")
      assert {:error, _} = Autogenesis.Uploads.presign_guest(42, "guest:abc", "notes.pdf", "application/pdf", size: 100)
    end

    test "a guest with no account adds photos only where the host said so, and only once named" do
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "photos-#{stamp()}@example.com"})
      {:ok, b} = Sandbox.create_build(%{prompt: "party", raw_code: "{}", owner_id: owner.id, title: "Party"})
      named = "guest:named-#{stamp()}"
      unnamed = "guest:anon-#{stamp()}"
      {:ok, _} = Participants.upsert(b.id, named, %{"name" => "Casey"})
      socket = fn guest, user -> %Phoenix.Socket{assigns: %{guest_id: guest, user_id: user}} end
      adds? = &AutogenesisWeb.BuildChannel.Access.guest_adds?/2

      off = Sandbox.get_build!(b.id)
      refute adds?.(off, socket.(named, nil))

      {:ok, _} = Sandbox.set_event_details(b.id, %{"guest_photos" => true})
      on = Sandbox.get_build!(b.id)
      assert on.guest_photos == true
      assert adds?.(on, socket.(named, nil))
      refute adds?.(on, socket.(unnamed, nil))
      refute adds?.(on, socket.(nil, owner.id)), "an account adds the way it always has"
    end

    test "how many questions is the host's, up to twelve" do
      assert Asks.max_questions() == 12
    end
  end
end
