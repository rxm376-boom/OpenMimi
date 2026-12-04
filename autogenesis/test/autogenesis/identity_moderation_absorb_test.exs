defmodule Autogenesis.IdentityModerationAbsorbTest do
  @moduledoc """
  A guest who signs up takes their moderation state with them: a ban on the
  device stays a ban on the person, and the chat messages they reported stay
  hidden for them (the report row is the hide).
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, BuildMessages, EventBans, Identity, Moderation, Participants, Repo, Sandbox}
  alias Autogenesis.Moderation.ContentReport

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    unique = fn p -> "#{p}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com" end
    {:ok, owner} = Accounts.register_user(%{email: unique.("owner")})
    {:ok, joiner} = Accounts.register_user(%{email: unique.("joiner")})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "taco night", raw_code: @ast, owner_id: owner.id, title: "Taco Night"})

    %{owner: owner, joiner: joiner, build: build, guest: "guest:" <> Ecto.UUID.generate()}
  end

  test "a guest's chat reports move to the account", %{owner: owner, joiner: joiner, build: build, guest: g} do
    {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Sam"})
    {:ok, msg} = BuildMessages.create(build.id, owner.id, "hello all")
    assert {:ok, _, :new} = Moderation.report_message(build.id, msg, {:participant, g}, reason: "spam", host_authored: true)

    {:ok, _} = Identity.absorb(joiner.id, g)

    row = Repo.get_by!(ContentReport, message_id: msg.id)
    assert row.reporter_id == joiner.id
    assert row.reporter_token == nil
  end

  test "a report both identities made keeps one row, the account's", %{owner: owner, joiner: joiner, build: build, guest: g} do
    {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Sam"})
    {:ok, msg} = BuildMessages.create(build.id, owner.id, "hello all")
    {:ok, _, :new} = Moderation.report_message(build.id, msg, {:participant, g}, host_authored: true)
    {:ok, _, :new} = Moderation.report_message(build.id, msg, {:account, joiner.id}, host_authored: true)

    {:ok, _} = Identity.absorb(joiner.id, g)

    import Ecto.Query, only: [from: 2]
    rows = Repo.all(from r in ContentReport, where: r.message_id == ^msg.id)
    assert [%{reporter_id: id, reporter_token: nil}] = rows
    assert id == joiner.id
  end

  test "a ban on the guest's device is a ban on the account", %{joiner: joiner, build: build, guest: g} do
    {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Sam"})
    {:ok, _} = EventBans.ban(build.id, g, name: "Sam")
    refute EventBans.banned?(build.id, joiner.id)

    {:ok, _} = Identity.absorb(joiner.id, g)
    assert EventBans.banned?(build.id, joiner.id)
  end
end
