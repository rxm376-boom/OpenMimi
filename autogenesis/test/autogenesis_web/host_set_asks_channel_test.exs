defmodule AutogenesisWeb.HostSetAsksChannelTest do
  @moduledoc """
  A QUESTION THE HOST ANSWERS, through the real channel handlers (owner, Sep
  30 2026): the host fills in a race number, the guest sees their own and no
  one else's, a guest's own write cannot touch it, "Number everyone in order"
  numbers only the people without one, and a private answer never reaches the
  guest it is about.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Rsvps, Sandbox}
  alias AutogenesisWeb.BuildChannel

  @asks ~s([{"key":"shirt","label":"Shirt size","kind":"choice","options":["S","M","L"]},) <>
          ~s({"key":"bib","label":"Race number","kind":"number","answered_by":"host"},) <>
          ~s({"key":"paid","label":"Paid","kind":"yes_no","answered_by":"host","private":true}])

  @raw ~s({"initial_screen":"home","state":{},"actions":{},) <>
         ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","needs":false,"asks":#{@asks}}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = account("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "5k", raw_code: @raw, owner_id: owner.id, title: "Charity 5K"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
    %{build: Sandbox.get_build!(build.id), owner: owner}
  end

  defp account(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{email: "hostset-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    u
  end

  defp runner(build, tag) do
    u = account(tag)
    :ok = Sandbox.add_member(build, u.id, "invite")
    {:ok, _} = Rsvps.set(build.id, to_string(u.id), %{"status" => "going"})
    u
  end

  defp sock(build, assigns), do: %Phoenix.Socket{assigns: Map.merge(%{build_id: build.id}, assigns), transport_pid: self()}
  defp reply({:reply, {status, body}, _socket}), do: {status, body}
  defp answers(build, u), do: Rsvps.get(build.id, to_string(u.id)).answers

  test "the host sets a race number and the guest's own write cannot change it", %{build: build, owner: owner} do
    ana = runner(build, "ana")

    assert {:ok, _} =
             reply(BuildChannel.handle_in("rsvp_answer_for", %{"member_key" => to_string(ana.id), "answers" => %{"bib" => 142, "paid" => true}}, sock(build, %{user_id: owner.id})))

    assert {:ok, _} = reply(BuildChannel.handle_in("rsvp_answer", %{"answers" => %{"shirt" => "M", "bib" => 1, "paid" => false}}, sock(build, %{user_id: ana.id})))

    assert answers(build, ana) == %{"shirt" => "M", "bib" => 142, "paid" => true}
  end

  test "the guest sees their own number and nothing private", %{build: build, owner: owner} do
    ana = runner(build, "ana")
    bo = runner(build, "bo")

    for {u, n} <- [{ana, 142}, {bo, 143}] do
      {:ok, _} = reply(BuildChannel.handle_in("rsvp_answer_for", %{"member_key" => to_string(u.id), "answers" => %{"bib" => n, "paid" => true}}, sock(build, %{user_id: owner.id})))
    end

    asks = AutogenesisWeb.BuildChannel.Components.rsvp_payload(Sandbox.get_build!(build.id), ana.id) |> Map.fetch!("asks")

    assert asks["yours"] == [%{"key" => "bib", "label" => "Race number", "value" => "142"}]
    refute Map.has_key?(asks["mine"], "paid")
    # The private question is gone whole – its label as well as its answers.
    refute Enum.any?(asks["questions"], &(&1["key"] == "paid"))
    assert asks["people"] == []
    # The Going step asks only the guest's own question.
    assert asks["asked"] == true
  end

  test "number everyone in order numbers only the people without one", %{build: build, owner: owner} do
    ana = runner(build, "ana")
    bo = runner(build, "bo")
    cass = runner(build, "cass")
    {:ok, _} = Rsvps.set(build.id, to_string(bo.id), %{"answers" => %{"bib" => 10}}, to_string(owner.id))

    assert {:ok, %{"numbered" => 2}} =
             reply(BuildChannel.handle_in("rsvp_number_in_order", %{"key" => "bib"}, sock(build, %{user_id: owner.id})))

    assert answers(build, bo)["bib"] == 10
    assert Enum.sort([answers(build, ana)["bib"], answers(build, cass)["bib"]]) == [11, 12]
  end

  # The client half: a reserved intent with no case is a dead tap.
  @intents Path.expand("../../../autogenesis_frontend/lib/ui/platform_intents.dart", __DIR__)
  @service Path.expand("../../../autogenesis_frontend/lib/services/build_channel_service.dart", __DIR__)

  if File.exists?(@intents) and File.exists?(@service) do
    test "the client names, routes and pushes Number everyone in order" do
      intents = Autogenesis.SourceText.read!(@intents)
      service = Autogenesis.SourceText.read!(@service)

      assert intents =~ "'__rsvp_number_in_order__',"
      assert intents =~ ~r/case\s+'__rsvp_number_in_order__'\s*:/
      assert service =~ "'rsvp_number_in_order'"
    end
  end

  test "only a host numbers people", %{build: build} do
    ana = runner(build, "ana")

    assert {:error, %{code: "forbidden"}} =
             reply(BuildChannel.handle_in("rsvp_number_in_order", %{"key" => "bib"}, sock(build, %{user_id: ana.id})))
  end
end
