defmodule AutogenesisWeb.EighthFollowupWalksTest do
  @moduledoc """
  The seventh and eighth follow-up walks (Oct 11–12 2026, Journeys 54–57 –
  Loom & Light's auction, Paper & Pine's shop, Sable Studio's awards and
  Northline Café's prediction club; MANUAL-LIFECYCLE-AUDIT-2026-10-09's last
  two sections): the server's half.

    * F47 – withdrawing a paid lot deleted the only record of who to refund.
    * F49 – the host's own device received every sealed vote before the reveal.
    * F50 – a voter's own count was sealed with the tally, so a reload read
      as no ballot cast.
    * F51 – a voter who had not answered stored a blank name for the person
      they picked, and the blanks merged into one nameless winner.
    * F53/F54/F55 – the pool's choices read `.value` off plain strings, blanks
      scored, a round scored with no results, "Who called it" counted picks.
    * A series' last meeting sat on its plans page until midnight.
    * A voter who never answered met the closed door after the event.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, CapabilityPolicy, Lots, PagePhase, Participants, PublicMemories, Repo, Sandbox, StateProjection}
  alias Autogenesis.ActionExecutor.{Derivations, Values}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(prefix) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{prefix}-#{unique()}@example.com"})
    u
  end

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  defp run(ast, id, state, ctx, payload \\ nil) do
    action = ast["actions"][id] |> Map.put("payload", payload)
    ActionExecutor.execute(action, Values.recompute_derived_keys(state, ast), Map.put(ctx, "ast", ast))
  end

  @host %{"caller_id" => 1, "is_owner" => true, "is_host" => true}

  # ── the sealed ballot ──────────────────────────────────────────────────────

  describe "F49/F50 – a sealed ballot is sealed for everyone, and yours is still yours" do
    setup do
      ast = template("secret-ballot")

      votes = [
        %{"id" => "1", "category" => "Funniest", "nominee_id" => "p:mira", "nominee_name" => "Mira", "voter_id" => "g:ana"},
        %{"id" => "2", "category" => "MVP", "nominee_id" => "p:theo", "nominee_name" => "Theo", "voter_id" => "g:ana"},
        %{"id" => "3", "category" => "Funniest", "nominee_id" => "p:theo", "nominee_name" => "Theo", "voter_id" => "g:ben"}
      ]

      scopes =
        ast["scopes"]
        |> StateProjection.expand_seals(ast)
        |> StateProjection.expand_viewer_derived(ast)

      stored = fn revealed ->
        %{"revealed" => revealed, "votes" => votes}
        |> Values.recompute_derived_keys(ast)
        |> StateProjection.drop_viewer_derived(ast)
      end

      {:ok, scopes: scopes, stored: stored}
    end

    test "the host's device gets the count, never a vote, before the reveal", %{scopes: scopes, stored: stored} do
      host = %{owner?: true, roles: ["owner", "host"], caller_id: 1}
      seen = StateProjection.project(stored.(false), scopes, host)

      assert seen["votes"] == []
      assert (seen["votes_by_category"] || []) == []
      assert seen["ballot_count"] == 2
    end

    test "a voter's reload keeps their own ballot and its count", %{scopes: scopes, stored: stored} do
      ana = %{owner?: false, roles: ["participant"], caller_id: "g:ana"}
      seen = StateProjection.project(stored.(false), scopes, ana)

      assert length(seen["votes"]) == 2
      assert seen["my_vote_count"] == 2
      assert Enum.map(seen["my_votes"], & &1["nominee_name"]) |> Enum.sort() == ["Mira", "Theo"]
      assert seen["ballot_count"] == 2
    end

    test "after the reveal the picks open, never who cast them", %{scopes: scopes, stored: stored} do
      ben = %{owner?: false, roles: ["participant"], caller_id: "g:ben"}
      seen = StateProjection.project(stored.(true), scopes, ben)

      assert length(seen["votes"]) == 3
      assert Enum.map(seen["votes"], & &1["voter_id"]) |> Enum.reject(&is_nil/1) == ["g:ben"]

      inside = Enum.flat_map(seen["votes_by_category"], & &1["items"])
      assert length(inside) == 3
      refute Enum.any?(inside, &(&1["voter_id"] == "g:ana"))

      host = %{owner?: true, roles: ["owner", "host"], caller_id: 1}
      refute Enum.any?(StateProjection.project(stored.(true), scopes, host)["votes"], &Map.has_key?(&1, "voter_id"))
    end

    test "a seal without anonymous still opens whole, and a tally stays sealed" do
      ast = %{
        "derived_keys" => %{
          "fun_count" => %{"from" => "array_count_where", "source" => "votes", "match_key" => "category", "match_value" => "Funniest"},
          "all" => %{"from" => "array_count", "source" => "votes"}
        }
      }

      scopes = StateProjection.expand_seals(%{"votes" => %{"sealed_until" => "revealed", "author_field" => "voter_id"}}, ast)
      assert Map.has_key?(scopes, "fun_count")
      refute Map.has_key?(scopes, "all")

      host = %{owner?: true, roles: ["owner"], caller_id: 1}
      open = StateProjection.project(%{"revealed" => true, "votes" => [%{"voter_id" => "g:ana"}]}, scopes, host)
      assert open["votes"] == [%{"voter_id" => "g:ana"}]
    end

    test "the ballot saves only the awards picked, so one pick can change alone" do
      steps = template("secret-ballot")["actions"]["cast_votes"]["steps"]
      guarded = for %{"type" => "conditional", "condition" => c, "on_true" => [%{"type" => "collection_upsert"}]} <- steps, do: c
      assert guarded == ["$local.funniest_pick", "$local.helpful_pick", "$local.mvp_pick"]
    end

    test "results group by the person picked and are named by the name stored" do
      ast = template("secret-ballot") |> Jason.encode!()
      assert ast =~ ~s("group_by":"nominee_id")
      assert ast =~ ~s("label_by":"nominee_name")
      refute ast =~ ~s("group_by":"nominee_name")
    end
  end

  # ── F51: the name on the event ─────────────────────────────────────────────

  describe "F51 – a name on the event follows the event's guest list" do
    setup do
      owner = user("studio")
      {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: "{}", owner_id: owner.id, title: "Makers' Honors"})
      {:ok, _} = Participants.upsert(build.id, "nominee-#{unique()}", %{"name" => "Mira Vale"})
      [mira] = Participants.list_joined(build.id)
      {:ok, build: build, mira: mira.token, rowan: user("rowan")}
    end

    test "a signed-in visitor who has not answered reads the name the people list shows them",
         %{build: build, mira: mira, rowan: rowan} do
      viewer = %{"caller_id" => rowan.id, "build_id" => build.id}
      assert CapabilityPolicy.can_view?(viewer, mira, "name")
      assert Autogenesis.Accounts.MemberProfile.project(viewer, mira, "name") == "Mira Vale"
      # A name and a face – never a handle.
      refute CapabilityPolicy.can_view?(viewer, mira, "instagram")
    end

    test "a guest list kept to those who answered keeps the name too", %{build: build, mira: mira, rowan: rowan} do
      {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_list" => "rsvp"})
      refute CapabilityPolicy.can_view?(%{"caller_id" => rowan.id, "build_id" => build.id}, mira, "name")
    end

    test "a nameless visitor on the link is still not told names", %{build: build, mira: mira} do
      refute CapabilityPolicy.can_view?(%{"caller_id" => "guest:" <> unique(), "build_id" => build.id}, mira, "name")
    end

    test "nobody off the event is named", %{build: build, rowan: rowan} do
      stranger = user("stranger")
      refute CapabilityPolicy.can_view?(%{"caller_id" => rowan.id, "build_id" => build.id}, stranger.id, "name")
    end
  end

  # ── F47: the paid lot ──────────────────────────────────────────────────────

  describe "F47 – withdrawing a paid lot keeps the record of whom to refund" do
    setup do
      paid = %{"id" => "wheel", "title" => "Two seats at the wheel", "min_bid" => 160, "high_bid" => 200,
               "high_bidder_id" => "g:avery", "high_bidder_name" => "Avery", "status" => "sold",
               "paid" => true, "paid_by" => "Avery", "paid_amount" => 200}
      open = %{"id" => "scarf", "title" => "Indigo river", "min_bid" => 40, "high_bid" => 60,
               "high_bidder_id" => "g:luis", "high_bidder_name" => "Luis", "status" => "open", "paid" => false}
      bids = [%{"id" => "b1", "lot_id" => "wheel", "amount" => 200}, %{"id" => "b2", "lot_id" => "scarf", "amount" => 60}]
      {:ok, ast: template("silent-auction"), state: %{"lots" => [paid, open], "bids" => bids, "bidding_open" => true}}
    end

    defp withdraw_payload(lot),
      do: %{"id" => lot["id"], "title" => lot["title"], "status" => lot["status"], "paid" => lot["paid"],
            "paid_by" => lot["paid_by"], "winner_id" => lot["high_bidder_id"]}

    test "a paid lot stays, withdrawn, with its payer, amount and bids; the winner is told",
         %{ast: ast, state: state} do
      [paid, _] = state["lots"]
      {state, effects} = run(ast, "withdraw_lot", state, @host, withdraw_payload(paid))

      assert %{"status" => "withdrawn", "refund_due" => true, "refund_state" => "Refund owed",
               "paid_by" => "Avery", "paid_amount" => 200} = Enum.find(state["lots"], &(&1["id"] == "wheel"))
      assert length(state["bids"]) == 2
      assert inspect(effects) =~ "Avery had paid"
      assert Jason.encode!(ast["actions"]["withdraw_lot"]) =~ "was withdrawn. The host will refund"

      # A second Withdraw changes nothing.
      {again, _} = run(ast, "withdraw_lot", state, @host, withdraw_payload(Enum.find(state["lots"], &(&1["id"] == "wheel"))))
      assert again["lots"] == state["lots"]

      {state, _} = run(ast, "refund_lot", state, @host, %{"id" => "wheel", "title" => "Two seats at the wheel", "winner_id" => "g:avery"})
      assert %{"refund_due" => false, "refund_state" => "Refunded", "paid_by" => "Avery"} = Enum.find(state["lots"], &(&1["id"] == "wheel"))
    end

    test "an unpaid lot still goes, with its bids", %{ast: ast, state: state} do
      [_, open] = state["lots"]
      {state, _} = run(ast, "withdraw_lot", state, @host, withdraw_payload(open))
      assert Enum.map(state["lots"], & &1["id"]) == ["wheel"]
    end

    test "a withdrawn lot owes nothing, raises nothing, and never comes to a copy", %{ast: ast, state: state} do
      [paid, _] = state["lots"]
      {state, _} = run(ast, "withdraw_lot", state, @host, withdraw_payload(paid))
      state = Values.recompute_derived_keys(state, ast)
      assert state["raised"] == 0

      carried = Lots.carry_unsold(%{"lots" => state["lots"]}, ast)["lots"]
      assert Enum.map(carried, & &1["id"]) == ["scarf"]
      assert Lots.unsold_count(ast, state) == 1
    end
  end

  # ── the pool ───────────────────────────────────────────────────────────────

  describe "F53/F54/F55 – the prediction pool's choices and scores" do
    setup do
      q = fn id, round, answer -> %{"id" => id, "round_id" => round, "text" => id, "options" => ["Home", "Draw", "Away"], "answer" => answer} end

      state = %{
        "current_round_id" => "r1",
        "rounds" => [%{"id" => "r1", "name" => "Round 1", "status" => "open"}],
        "questions" => [q.("q1", "r1", ""), q.("q2", "r1", "")],
        "picks" => []
      }

      {:ok, ast: template("prediction-pool"), state: state}
    end

    defp pick(ast, state, who, q, choice),
      do: run(ast, "make_pick", state, %{"caller_id" => who, "caller_name" => who}, %{"question_id" => q, "choice" => choice})

    test "the choices are the strings themselves" do
      pool = template("prediction-pool") |> Jason.encode!()
      refute pool =~ "$opt.value"
      refute pool =~ "$ro.value"
      assert pool =~ ~s("choice":"$opt")
    end

    test "a blank choice is refused, and an open round scores nobody", %{ast: ast, state: state} do
      {_, effects} = pick(ast, state, "aria", "q1", nil)
      assert inspect(effects) =~ "Tap one of the choices"

      state = %{state | "picks" => [%{"question_id" => "q1", "choice" => "Home", "player_id" => "aria", "player_name" => "Aria", "round_id" => "r1"}]}
      assert Values.recompute_derived_keys(state, ast)["season_standings"] == []
    end

    test "Score refuses a round with a result missing, then scores correct calls only", %{ast: ast, state: state} do
      state = %{state | "picks" => [
        %{"question_id" => "q1", "choice" => "Home", "player_id" => "aria", "player_name" => "Aria", "round_id" => "r1"},
        %{"question_id" => "q1", "choice" => "Away", "player_id" => "rowan", "player_name" => "Rowan", "round_id" => "r1"}
      ]}
      {state, _} = run(ast, "lock_round", state, @host)
      {state, _} = run(ast, "set_result", state, @host, %{"question_id" => "q1", "choice" => "Home"})

      {refused, _} = run(ast, "score_round", state, @host)
      assert hd(refused["rounds"])["status"] == "locked"

      {state, _} = run(ast, "set_result", state, @host, %{"question_id" => "q2", "choice" => nil})
      assert Enum.find(state["questions"], &(&1["id"] == "q2"))["answer"] == ""

      {state, _} = run(ast, "set_result", state, @host, %{"question_id" => "q2", "choice" => "Draw"})
      {state, _} = run(ast, "score_round", state, @host)
      assert hd(state["rounds"])["status"] == "scored"

      standings = Values.recompute_derived_keys(state, ast)["season_standings"]
      assert %{"key" => "aria", "score" => 1, "total" => 1} = Enum.find(standings, &(&1["key"] == "aria"))
      assert %{"key" => "rowan", "score" => 0, "total" => 1} = Enum.find(standings, &(&1["key"] == "rowan"))
    end

    test "Who called it reads the graded standings, not a count of picks" do
      pool = template("prediction-pool")
      after_page = get_in(pool, ["screens", "after"]) |> inspect()
      assert after_page =~ ~s("data_source" => "$state.season_standings")
      refute inspect(pool) =~ ~s("group_by" => "player_name")
    end
  end

  describe "score_picks – blanks never score, and a pick without an answer is not counted" do
    @pick_spec %{"from" => "score_picks", "source" => "picks", "answer_source" => "questions"}

    test "blank against blank is not a hit; a removed question's pick drops out" do
      state = %{
        "questions" => [%{"id" => "q1", "answer" => ""}, %{"id" => "q2", "answer" => "Home"}],
        "picks" => [
          %{"question_id" => "q1", "choice" => nil, "player_id" => "a", "player_name" => "Aria"},
          %{"question_id" => "q2", "choice" => nil, "player_id" => "a", "player_name" => "Aria"},
          %{"question_id" => "gone", "choice" => "Home", "player_id" => "a", "player_name" => "Aria"},
          %{"question_id" => "q2", "choice" => "Home", "player_id" => "r", "player_name" => "Rowan"}
        ]
      }

      {:ok, rows} = Derivations.compute_derivation(@pick_spec, state)
      assert [%{"key" => "r", "score" => 1, "total" => 1}, %{"key" => "a", "score" => 0, "total" => 1}] = rows
    end
  end

  # ── the last meeting ───────────────────────────────────────────────────────

  describe "a series' last meeting ends at its end time" do
    defp series(attrs),
      do: Map.merge(%{lifecycle: "recurring", lifecycle_param: "weekly:mon", archetype: "series", next_date: nil,
                      start_time: "13:00", end_time: "18:00", lifecycle_end: "2026-10-12"}, attrs)

    test "the last Monday is after once 6 PM has passed; an ordinary Monday is not" do
      last = series(%{})
      assert PagePhase.for_build(last, today: ~D[2026-10-12], now: ~N[2026-10-12 17:59:00]) == "during"
      assert PagePhase.for_build(last, today: ~D[2026-10-12], now: ~N[2026-10-12 18:00:00]) == "after"

      ongoing = series(%{lifecycle_end: "2026-12-28"})
      assert PagePhase.for_build(ongoing, today: ~D[2026-10-12], now: ~N[2026-10-12 19:00:00]) == "during"
    end
  end

  # ── the door after the event ───────────────────────────────────────────────

  describe "a voter who never answered still gets back in" do
    test "a record of theirs on the event counts as being there" do
      owner = user("studio")
      voter = user("voter")
      {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: "{}", owner_id: owner.id, title: "Awards"})
      refute PublicMemories.was_there?(build.id, voter.id)

      Repo.insert!(%Autogenesis.Sandbox.CollectionRecord{
        build_id: build.id, collection: "votes", record_id: unique(), data: %{"category" => "MVP"}, created_by: voter.id
      })

      assert PublicMemories.was_there?(build.id, voter.id)
    end
  end

  # ── the owner's two answers (Oct 12 2026) ──────────────────────────────────

  describe "a shop holds stock only for a real name and an email" do
    setup do
      ast = template("yard-sale")
      items = [%{"id" => "journal", "name" => "Forest journal", "price" => 32, "qty_left" => 1, "qty_start" => 1}]
      cart = [%{"item_id" => "journal", "name" => "Forest journal", "price" => 32, "qty" => 1}]
      {:ok, ast: ast, state: %{"items" => items, "claims" => [], "taking_orders" => true}, cart: cart}
    end

    defp reserve(ast, state, cart, name, email, caller_name \\ "Guest") do
      ctx = %{"caller_id" => "guest:eden", "caller_name" => caller_name,
              "local_state" => %{"cart" => cart, "buyer_name" => name, "buyer_contact" => email}}
      run(ast, "reserve_cart", state, ctx)
    end

    test "\"Guest\" with no email holds nothing", %{ast: ast, state: state, cart: cart} do
      {after_, effects} = reserve(ast, state, cart, "Guest", "")
      assert after_["claims"] == []
      assert hd(after_["items"])["qty_left"] == 1
      assert inspect(effects) =~ "Add your name and email first"
    end

    test "a name with a phone number instead of an email holds nothing", %{ast: ast, state: state, cart: cart} do
      {after_, _} = reserve(ast, state, cart, "Eden Quinn", "555 0100")
      assert after_["claims"] == []
    end

    test "a real name and an email hold it", %{ast: ast, state: state, cart: cart} do
      {after_, _} = reserve(ast, state, cart, "Eden Quinn", "eden@example.com")
      assert [%{"buyer_name" => "Eden Quinn", "buyer_contact" => "eden@example.com"}] = after_["claims"]
      assert hd(after_["items"])["qty_left"] == 0
    end

    test "the order forms ask for an email, and Reserve waits for it" do
      shop = Jason.encode!(template("yard-sale"))
      assert shop =~ ~s("visible_when":"$local.buyer_name && $local.buyer_contact")
      refute shop =~ "Phone or email"
      refute Jason.encode!(template("bake-sale")) =~ "Email or phone"
    end
  end

  describe "a weekly pool's round is the series' round" do
    test "the pool declares its close-out, and the validator takes a block with only that" do
      pool = template("prediction-pool")
      assert %{"on_rollover" => "open_next_round", "label" => "round"} = Autogenesis.Epochs.declared(pool)
      assert Autogenesis.EpochValidator.validate(pool) == :ok
      # A block naming only the round's word is a declaration (F78, Journey
      # 63: a run club resets none of its own state); one naming nothing is not.
      assert Autogenesis.EpochValidator.validate(%{"epochs" => %{"label" => "round"}, "state" => %{}}) == :ok
      assert {:error, _} = Autogenesis.EpochValidator.validate(%{"epochs" => %{}, "state" => %{}})
    end

    test "the week turning locks this round and opens the next" do
      ast = template("prediction-pool")
      state = %{"current_round_id" => "r1", "rounds" => [%{"id" => "r1", "name" => "Round 1", "status" => "open"}],
                "questions" => [], "picks" => [], "next_round_name" => "", "next_round_id" => ""}

      {state, _} = run(ast, "open_next_round", state, @host, %{"date" => "2026-10-19"})
      assert [%{"id" => "r1", "status" => "locked"}, %{"id" => "r2-2026-10-19", "name" => "Round 2", "status" => "open"}] = state["rounds"]
      assert state["current_round_id"] == "r2-2026-10-19"

      # A scored round stays scored.
      state = put_in(state, ["rounds"], Enum.map(state["rounds"], &Map.put(&1, "status", "scored")))
      {state, _} = run(ast, "open_next_round", state, @host, %{"date" => "2026-10-26"})
      assert Enum.map(state["rounds"], & &1["status"]) == ["scored", "scored", "open"]
      assert List.last(state["rounds"])["name"] == "Round 3"
    end
  end
end
