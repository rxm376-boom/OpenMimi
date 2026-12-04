defmodule Autogenesis.BlastAudienceTest do
  @moduledoc """
  PRODUCT-FLOW "What we found" – "the plan for tomorrow" went to everyone.
  The roundup proposes `coming`; the composer and the executor each kept their
  own audience list without it and turned it into everyone.

  End to end against the database like EventMutesTest: a delivery row is what
  actually reaches somebody. Every narrowing assertion sits beside a positive
  control, so a send that reached nobody cannot pass for a narrow one.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{ActionExecutor, Repo, Rsvps, Sandbox}
  alias Autogenesis.Notifications.Delivery

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email: "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  # An event with one guest going, one maybe, one who said no and one who never
  # answered – every group the audiences carve up.
  defp event do
    owner = account("owner")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "friendsgiving", raw_code: @ast, owner_id: owner.id, title: "Friendsgiving"})

    build = Sandbox.get_build!(build.id)
    people = for who <- ~w(going maybe no silent)a, into: %{}, do: {who, account(to_string(who))}

    for {_, user} <- people, do: Sandbox.add_member(build, user.id, "invite")

    for who <- ~w(going maybe no)a do
      {:ok, _} = Rsvps.set(build.id, Integer.to_string(people[who].id), %{"status" => to_string(who)})
    end

    {build, people}
  end

  defp blast(build, audience) do
    action =
      %{"type" => "notify_all", "message" => "6pm at Maya's"}
      |> then(fn a -> if audience == :absent, do: a, else: Map.put(a, "audience", audience) end)

    ActionExecutor.execute(action, %{}, %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "test"
    })
  end

  defp reached(build), do: Repo.all(from(d in Delivery, where: d.build_id == ^build.id, select: d.user_id))

  test "coming reaches going and maybe, never the no or the silent" do
    {build, p} = event()
    blast(build, "coming")
    got = reached(build)

    assert p.going.id in got
    assert p.maybe.id in got
    refute p.no.id in got
    refute p.silent.id in got
  end

  test "an audience off the list reaches nobody, where it used to reach everyone" do
    {build, p} = event()
    blast(build, "the_cool_ones")
    assert reached(build) == []

    # Positive control on the same event: an absent audience is still everyone.
    blast(build, :absent)
    got = reached(build)
    assert p.silent.id in got
    assert p.going.id in got
  end

  test "one list, and it names coming" do
    assert "coming" in Rsvps.blast_audiences()
    assert {:ok, "coming"} = Rsvps.blast_audience("coming")
    assert {:ok, "everyone"} = Rsvps.blast_audience(nil)
    assert {:ok, "everyone"} = Rsvps.blast_audience("")
    assert :unknown = Rsvps.blast_audience("the_cool_ones")
    assert :unknown = Rsvps.blast_audience(:coming)

    for a <- Rsvps.audiences(), do: assert(a in Rsvps.blast_audiences())
  end

  test "the composer and the Manager decide through the same function" do
    # No list literal of their own may come back: that copy is how "coming" was
    # lost. Read through SourceText so a split file is still followed.
    bc = Autogenesis.SourceText.read!("lib/autogenesis_web/channels/build_channel.ex")
    mgr = File.read!("lib/autogenesis/manager.ex")

    assert bc =~ "Autogenesis.Rsvps.blast_audience(params[\"audience\"]) == :unknown"
    assert mgr =~ "Rsvps.blast_audience(args[\"audience\"])"
    refute bc =~ ~s(["members", "guests", "going", "maybe", "not_responded"])
    refute mgr =~ "Rsvps.audiences() ++"
  end
end
