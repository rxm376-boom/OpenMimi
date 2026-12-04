defmodule AutogenesisWeb.JoinRequestsDeskTest do
  @moduledoc """
  REQUESTS GO ON THE DESK (walk, Journey 67). Somebody asking to join an
  event they can't open reached the hosts only as an Alert on home; the
  event's own desk never showed them. A Needs-you row now names who is
  asking, Let them in / Not this time answer it from the event, and the
  answer settles every host's Alert.

  Real sockets against the real channels, in :auto mode like the other
  channel suites.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{EventBrief, Notifications, Repo, Sandbox, Watchers}
  alias Autogenesis.Notifications.Delivery
  alias AutogenesisWeb.BuildChannel

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    cohost = user("cohost")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "a getaway", raw_code: @ast, owner_id: owner.id, title: "Lodge weekend"})

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{owner: owner, cohost: cohost, build: build}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag, name \\ nil) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "joinreq-#{tag}-#{stamp()}@example.com"})
    if name, do: u |> Ecto.Changeset.change(signature_name: name) |> Repo.update!(), else: u
  end

  defp user_socket(u) do
    {:ok, _, s} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{u.id}", %{})

    s
  end

  defp build_socket(u, build) do
    {:ok, _reply, s} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    s
  end

  defp ask(asker, build), do: assert_reply(push(user_socket(asker), "request_join", %{"build_id" => build.id}), :ok, _)

  defp row(build) do
    facts = %{join_requests: Notifications.pending_join_requests(build.id)}
    Watchers.join_requests(facts, build, Date.utc_today())
  end

  test "a request is a Needs-you row on the event, one per person, newest first", %{build: build} do
    avery = user("avery", "Avery Stone")
    blair = user("blair", "Blair Reyes")
    ask(avery, build)
    ask(blair, build)

    # Two hosts got the request each; the desk counts people, not copies.
    assert [%{name: "Blair Reyes"}, %{name: "Avery Stone"}] = Notifications.pending_join_requests(build.id)

    r = row(build)
    assert r.title == "Blair Reyes asked to join · 1 more asking"
    assert r.severity == :attention
    assert r.proposal.kind == :join_request
    assert r.proposal.requester_id == blair.id
    assert Enum.map(r.proposal.options, & &1["label"]) == ["Let them in", "Not this time"]

    # The real brief carries it, so the desk's watchers raise it.
    facts = EventBrief.build(build.id)
    assert Enum.map(facts.join_requests, & &1.requester_id) == [blair.id, avery.id]
    assert Enum.any?(Watchers.concerns(facts, build), &(&1.id == "join:#{blair.id}"))
  end

  test "a co-host lets them in from the desk: a member, every Alert settled, the row gone",
       %{owner: owner, cohost: cohost, build: build} do
    avery = user("avery", "Avery Stone")
    ask(avery, build)

    ref = push(build_socket(cohost, build), "join_request_answer", %{"requester_id" => avery.id, "approve" => true})
    assert_reply ref, :ok, %{"handled" => "approved"}

    assert Sandbox.collaborator?(build.id, avery.id)

    copies =
      from(d in Delivery, where: d.build_id == ^build.id and d.topic == "join_request") |> Repo.all()

    assert length(copies) == 2
    assert Enum.all?(copies, &(&1.data["handled"] == "approved"))
    assert row(build) == nil

    # The owner's row was already on screen: a stale answer is told so.
    ref = push(build_socket(owner, build), "join_request_answer", %{"requester_id" => avery.id, "approve" => false})
    assert_reply ref, :error, %{code: "settled"}
    assert Sandbox.collaborator?(build.id, avery.id)
  end

  test "Not this time settles it without letting them in", %{owner: owner, build: build} do
    avery = user("avery", "Avery Stone")
    ask(avery, build)

    ref = push(build_socket(owner, build), "join_request_answer", %{"requester_id" => avery.id, "approve" => false})
    assert_reply ref, :ok, %{"handled" => "declined"}
    refute Sandbox.collaborator?(build.id, avery.id)
    assert row(build) == nil
  end

  test "only a host answers, and only a request that is waiting", %{owner: owner, build: build} do
    avery = user("avery", "Avery Stone")
    guest = user("guest")
    :ok = Sandbox.add_member(build, guest.id, "invite")
    ask(avery, build)

    ref = push(build_socket(guest, build), "join_request_answer", %{"requester_id" => avery.id, "approve" => true})
    assert_reply ref, :error, %{code: "forbidden"}
    refute Sandbox.collaborator?(build.id, avery.id)

    # Nobody asked: the client cannot name anybody into the event.
    stranger = user("stranger")
    ref = push(build_socket(owner, build), "join_request_answer", %{"requester_id" => stranger.id, "approve" => true})
    assert_reply ref, :error, %{code: "settled"}
    refute Sandbox.collaborator?(build.id, stranger.id)
  end

  test "somebody not allowed back never shows as asking", %{owner: owner, build: build} do
    avery = user("avery", "Avery Stone")
    ask(avery, build)
    assert [_] = Notifications.pending_join_requests(build.id)

    Autogenesis.EventBans.ban(build.id, avery.id, by: owner.id)
    assert Notifications.pending_join_requests(build.id) == []
  end
end
