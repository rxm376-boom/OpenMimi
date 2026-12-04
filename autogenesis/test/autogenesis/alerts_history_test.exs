defmodule Autogenesis.AlertsHistoryTest do
  @moduledoc """
  WHAT YOU DID, KEPT (owner, Sep 29 2026). An invitation to organize for a
  team, and a friend request, wait in Alerts from their own lists and leave
  them once answered; the answer stays as a line in the person's own Alerts –
  written already read (a record, not a message: no badge, no push, no email)
  and never told to anybody else.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Repo, Social, Teams}
  alias Autogenesis.Accounts.User
  alias Autogenesis.Notifications.Delivery

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  defp account(name) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "hist-#{uniq()}@example.com"})
    {:ok, u} = Autogenesis.Accounts.update_profile(u, %{"signature_name" => name})
    u |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
  end

  defp lines(user_id),
    do: Repo.all(from(d in Delivery, where: d.user_id == ^user_id, order_by: [asc: d.id]))

  test "a team invitation says who asked while it waits, and what you did once answered" do
    sam = account("Sam")
    ana = account("Ana")
    zed = account("Zed")
    {:ok, t} = Teams.create(sam, "Lincoln Robotics")

    {:ok, _} = Teams.invite(t.id, sam.id, ana.email)
    assert [%{"state" => "invited", "invited_by" => "Sam", "invited_at" => at}] = Teams.summaries(Repo.get!(User, ana.id))
    assert is_binary(at)

    :ok = Teams.respond(t.id, Repo.get!(User, ana.id), true)
    assert [%{message: "You joined Lincoln Robotics – invited by Sam.", read_at: %DateTime{}, data: %{"kind" => "team", "history" => true}}] = lines(ana.id)
    # Once answered, nothing about who asked.
    refute Map.has_key?(hd(Teams.summaries(Repo.get!(User, ana.id))), "invited_by")

    {:ok, _} = Teams.invite(t.id, sam.id, zed.email)
    :ok = Teams.respond(t.id, Repo.get!(User, zed.id), false)
    assert [%{message: "You said no to organizing events for Lincoln Robotics – asked by Sam."}] = lines(zed.id)
    # The asker is told only of a yes (the team's news), never of a no.
    refute Enum.any?(lines(sam.id), &(&1.message =~ "Zed"))
  end

  test "a friend request answered leaves what you did, and the sender is not told of an ignore" do
    sam = account("Sam")
    ana = account("Ana")

    {:ok, req} = Social.send_friend_request_to(sam, ana)
    {:ok, _} = Social.respond_to_request(Repo.get!(User, ana.id), req.id, "accept")
    assert [%{message: "You're friends with Sam now.", read_at: %DateTime{}}] = lines(ana.id)

    zed = account("Zed")
    {:ok, req2} = Social.send_friend_request_to(zed, ana)
    {:ok, :declined} = Social.respond_to_request(Repo.get!(User, ana.id), req2.id, "decline")
    assert Enum.any?(lines(ana.id), &(&1.message == "You ignored Zed's friend request."))
    refute Enum.any?(lines(zed.id), &(&1.message =~ "ignored"))
  end
end
