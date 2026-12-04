defmodule Autogenesis.MediaPeopleTest do
  @moduledoc """
  Photos show who added them (owner, Sep 19 2026: "a little avatar of the
  person, what can tap into their profile") – by the event's own guest-list
  rule. Pinned as a mirrored pair: the same photo, the same adder; flip only
  the guest-list setting and only the viewer's right to the face changes.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{MediaPeople, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(name) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "mp-#{uniq()}@example.com"})
    u |> Ecto.Changeset.change(signature_name: name) |> Repo.update!()
  end

  defp event(guest_list) do
    owner = account("Olive")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "party",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Party"
      })

    build = build |> Ecto.Changeset.change(guest_list: guest_list) |> Repo.update!()
    {build, owner}
  end

  # Somebody who added a photo is on the event – as they always are for real.
  defp member(build, name) do
    u = account(name)
    :ok = Sandbox.add_member(build, u.id, "invite")
    u
  end

  test "an open guest list shows who added it to another guest, by name" do
    {build, _} = event("open")
    ana = member(build, "Ana Lima")
    ben = member(build, "Ben")
    items = [%{"id" => "p1", "url" => "https://x/1.jpg", "by" => to_string(ana.id)}]

    people = MediaPeople.people(build, items, to_string(ben.id))
    assert %{"key" => key, "name" => "Ana Lima"} = people[to_string(ana.id)]
    assert key == to_string(ana.id)

    out = MediaPeople.put_by(%{"id" => "p1"}, hd(items), people)
    assert out["by"]["name"] == "Ana Lima"
  end

  test "a visitor who isn't on the event sees the face, not the name (the profile rule)" do
    {build, _} = event("open")
    ana = member(build, "Ana Lima")
    items = [%{"id" => "p1", "url" => "https://x/1.jpg", "by" => to_string(ana.id)}]
    assert %{"name" => "Guest"} = MediaPeople.people(build, items, "guest:" <> Ecto.UUID.generate())[to_string(ana.id)]
  end

  test "a guest list the host keeps to hosts shows the stranger nobody – the host still sees them" do
    {build, owner} = event("hosts")
    ana = member(build, "Ana Lima")
    items = [%{"id" => "p1", "url" => "https://x/1.jpg", "by" => to_string(ana.id)}]

    assert MediaPeople.people(build, items, "guest:" <> Ecto.UUID.generate()) == %{}
    refute Map.has_key?(MediaPeople.put_by(%{"id" => "p1"}, hd(items), %{}), "by")

    assert %{"name" => "Ana Lima"} = MediaPeople.people(build, items, to_string(owner.id))[to_string(ana.id)]
  end

  test "a row with no adder carries none" do
    {build, owner} = event("open")
    assert MediaPeople.people(build, [%{"id" => "p1", "url" => "u"}], to_string(owner.id)) == %{}
  end
end
