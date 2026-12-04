defmodule Autogenesis.ChatTimeWireTest do
  @moduledoc """
  A CHAT MESSAGE'S TIME LEAVES THE SERVER MARKED UTC.

  The column is a naive timestamp, and a naive one serialises with no zone,
  which every client reads as its own local time. The walk of Sep 22 caught a
  guest in Chicago shown "Wed, Sep 23 · 4:26 AM" for a message sent at 11:26
  PM on the 22nd – every chat, for every viewer outside UTC.

  All three payload shapes: a guest's, an account's and Mimi's, plus the time
  an edit stamps.
  """
  use ExUnit.Case

  alias Autogenesis.{BuildMessages, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel.Support

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])

  defp build! do
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "wire-#{uniq()}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Taco Night"
      })

    {build, owner}
  end

  # The same instant as the stored naive time, and it says so.
  defp assert_utc!(wire, %NaiveDateTime{} = stored) do
    assert is_binary(wire), "expected an ISO string, got #{inspect(wire)}"
    assert {:ok, at, 0} = DateTime.from_iso8601(wire), "no UTC marker on #{inspect(wire)}"
    assert DateTime.to_naive(at) == stored
  end

  test "a guest's, an account's and Mimi's message all carry a UTC time" do
    {build, owner} = build!()
    tok = "tok-wire-#{uniq()}"
    {:ok, _} = Autogenesis.Participants.upsert(build.id, tok, %{"name" => "Ann"})

    {:ok, guest} = BuildMessages.create(build.id, {:participant, tok, "Ann"}, "what time?")
    {:ok, host} = BuildMessages.create(build.id, owner.id, "seven")
    {:ok, mimi} = BuildMessages.post_as_mimi(build.id, "Doors at 7.")

    for m <- [guest, Repo.preload(host, :user), mimi] do
      payload = Support.serialize_message(m)
      assert_utc!(payload.inserted_at, m.inserted_at)
    end
  end

  test "an edit's time is UTC too" do
    {build, _owner} = build!()
    tok = "tok-wire-#{uniq()}"
    {:ok, _} = Autogenesis.Participants.upsert(build.id, tok, %{"name" => "Ann"})
    {:ok, m} = BuildMessages.create(build.id, {:participant, tok, "Ann"}, "what time")
    {:ok, edited} = BuildMessages.edit(build.id, m.id, tok, "what time?")

    payload = Support.serialize_message(edited)
    assert_utc!(payload.edited_at, edited.edited_at)
  end
end
