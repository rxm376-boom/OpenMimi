defmodule AutogenesisWeb.SixthFollowupWalksTest do
  @moduledoc """
  The sixth follow-up walks (Oct 11 2026, Journeys 52–53 – Juniper's art
  auction and Moss & Morrow's nursery; MANUAL-LIFECYCLE-AUDIT-2026-10-09's
  sixth section): the server's half.

    * F45 – Run it again's "Keep what's left" and "Start with none" were
      dropped by the channel's fork_event, so the defaults always won. Tested
      here through a real socket, which is the path the walk took.
    * F44 – an auction lot's form left open across the end of the event took
      a bid after it was over; and a bid sent while the host had paused
      bidding was accepted too.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{ActionExecutor, Repo, Sandbox}
  alias Autogenesis.Builds.StateServer
  alias AutogenesisWeb.BuildChannel.Writes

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

  defp event(owner, ast, state) do
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "The Day"})
    StateServer.update(build.id, fn _ -> {state, state} end)
    build
  end

  defp host(build, owner) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp fork(build, owner, params) do
    socket = host(build, owner)
    ref = push(socket, "fork_event", Map.put(params, "people", "none"))
    assert_reply ref, :ok, %{"build" => %{"id" => id}}, 5_000
    Writes.read_app_state(id, "internal") || %{}
  end

  describe "F45 – the host's Run it again choices reach the copy" do
    @lots [
      %{"id" => "a", "title" => "Ink & tide", "min_bid" => 80, "high_bid" => 150, "high_bidder_id" => "guest:noor",
        "high_bidder_name" => "Noor", "status" => "sold", "paid" => false},
      %{"id" => "b", "title" => "Field notes", "min_bid" => 35, "high_bid" => 60, "high_bidder_id" => "guest:noor",
        "high_bidder_name" => "Noor", "status" => "open", "paid" => false}
    ]

    test "Start with none: the auction's copy has no lots" do
      owner = user("gallery")
      b = event(owner, template("silent-auction"), %{"lots" => @lots, "bids" => [], "bidding_open" => true})
      assert (fork(b, owner, %{"lots" => "none"})["lots"] || []) == []
    end

    test "the default still brings the unsold lot, as posted" do
      owner = user("gallery")
      b = event(owner, template("silent-auction"), %{"lots" => @lots, "bids" => [], "bidding_open" => true})
      assert [%{"id" => "b", "high_bid" => 0, "status" => "open"}] = fork(b, owner, %{})["lots"]
    end

    test "Keep what's left: the shop's copy keeps each count; the default starts full" do
      owner = user("nursery")
      items = [
        %{"id" => "m", "name" => "Monstera", "price" => 38, "qty_left" => 0, "qty_start" => 1},
        %{"id" => "f", "name" => "Fern trio", "price" => 24, "qty_left" => 2, "qty_start" => 3}
      ]

      b = event(owner, template("yard-sale"), %{"items" => items, "claims" => []})
      assert Enum.map(fork(b, owner, %{"stock" => "left"})["items"], & &1["qty_left"]) == [0, 2]
      assert Enum.map(fork(b, owner, %{})["items"], & &1["qty_left"]) == [1, 3]
    end

    test "both doors pass the same options" do
      assert ~w(stock lots) -- Autogenesis.Reuse.fork_options() == []
    end
  end

  describe "F44 – a bid needs the auction to be running" do
    setup do
      ast = template("silent-auction")
      lot = %{"id" => "p", "title" => "Field notes", "min_bid" => 35, "high_bid" => 60, "high_bidder_id" => "guest:noor",
              "high_bidder_name" => "Noor", "status" => "open", "paid" => false}
      {:ok, ast: ast, state: %{"lots" => [lot], "bids" => [], "bidding_open" => true}}
    end

    defp bid(ast, state, phase) do
      ctx = %{
        "ast" => ast,
        "caller_id" => "guest:noor",
        "caller_name" => "Noor",
        "event" => %{"phase" => phase},
        "local_state" => %{"selected_lot_id" => "p", "bid_amount" => 90}
      }

      ActionExecutor.execute(Map.put(ast["actions"]["place_bid"], "payload", nil), state, ctx)
    end

    test "after the event: refused, nothing written", %{ast: ast, state: state} do
      {after_state, effects} = bid(ast, state, "after")
      assert hd(after_state["lots"])["high_bid"] == 60 and after_state["bids"] == []
      assert Enum.any?(effects, &match?({:toast, "Bidding has ended" <> _, _}, &1))
    end

    test "while the host has paused bidding: refused", %{ast: ast, state: state} do
      {after_state, effects} = bid(ast, %{state | "bidding_open" => false}, "during")
      assert hd(after_state["lots"])["high_bid"] == 60
      assert Enum.any?(effects, &match?({:toast, "Bidding is paused" <> _, _}, &1))
    end

    test "before or during, running: the bid lands", %{ast: ast, state: state} do
      for phase <- ~w(before during) do
        {after_state, _} = bid(ast, state, phase)
        assert hd(after_state["lots"])["high_bid"] == 90, phase
      end
    end

    test "the platform tells an action the event's phase" do
      owner = user("phase")
      b = event(owner, %{"screens" => %{"main" => %{"type" => "Page", "children" => []}}}, %{})
      assert Autogenesis.EventContext.for_build(Sandbox.get_build!(b.id))["phase"] in ~w(before during after)
    end
  end
end
