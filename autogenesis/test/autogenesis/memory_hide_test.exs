defmodule Autogenesis.MemoryHideTest do
  @moduledoc """
  HIDE FROM MY MEMORIES (owner, Sep 25 2026): one person takes one past event
  out of their OWN memories gallery and photo album. Pinned here:

    * the builds list tells THAT viewer the event is hidden, and nobody else;
    * the photo album leaves it out for them;
    * hiding also takes it off their public profile;
    * bringing it back undoes the gallery, not the profile choice;
    * REMOVE FOR GOOD (Sep 27 2026): only a hidden memory, never back, off the
      Hidden list (`memory_removed`), and the event stops reaching them.
  """
  use ExUnit.Case

  alias Autogenesis.{PublicMemories, Repo, Sandbox}
  alias AutogenesisWeb.ChannelSerializers, as: S
  alias AutogenesisWeb.UserChannel.Helpers

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    stamp = System.os_time(:microsecond)
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "hide-owner-#{stamp}@example.com"})
    {:ok, other} = Autogenesis.Accounts.register_user(%{email: "hide-other-#{stamp}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "dinner",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "Dinner at Rosa's"
      })

    %{owner: owner, other: other, build: build}
  end

  defp flag(build, viewer_id),
    do: [build] |> S.build_summaries(fn _ -> "owner" end, viewer: viewer_id) |> hd() |> Map.get("memory_hidden")

  test "hidden for the person who hid it, and nobody else", %{owner: owner, other: other, build: build} do
    refute flag(build, owner.id)

    assert :ok = PublicMemories.set_hidden(owner.id, build.id, true)
    assert MapSet.member?(PublicMemories.hidden_ids(owner.id), build.id)
    assert flag(build, owner.id)
    refute flag(build, other.id)
  end

  # ONE MEMORY'S FILES (owner, Sep 29 2026): the tile's preview asks the album
  # for one event, narrowed from the viewer's own authorized set.
  test "the album for one memory: the viewer's own, and nothing for one they cannot see", %{owner: owner, other: other, build: build} do
    album = fn uid, id ->
      socket = %Phoenix.Socket{assigns: %{user_id: uid}}
      {:reply, {:ok, reply}, _} = AutogenesisWeb.UserChannel.handle_in("list_album", %{"build_id" => id}, socket)
      reply
    end

    assert Enum.any?(Helpers.album_builds(owner.id), &(&1.id == build.id))
    assert %{"items" => items, "total" => total} = album.(owner.id, build.id)
    assert is_list(items) and total == length(items)

    # Not one of theirs: an empty album, never another event's pictures.
    refute Enum.any?(Helpers.album_builds(other.id), &(&1.id == build.id))
    assert %{"items" => [], "total" => 0} = album.(other.id, build.id)
  end

  # CALLED OFF FIRST (owner, Sep 29 2026): the home's trash deletes an event
  # only once it has been called off.
  test "an event is deleted only once it is called off", %{owner: owner, build: build} do
    delete = fn ->
      socket = %Phoenix.Socket{assigns: %{user_id: owner.id}}
      AutogenesisWeb.UserChannel.handle_in("delete_build", %{"build_id" => build.id}, socket)
    end

    assert {:reply, {:error, %{code: "not_called_off"}}, _} = delete.()
    assert Sandbox.get_build(build.id)

    {:ok, _} =
      build
      |> Ecto.Changeset.change(cancelled_at: DateTime.utc_now() |> DateTime.truncate(:second))
      |> Repo.update()

    assert {:reply, {:ok, %{builds: _}}, _} = delete.()
    refute Sandbox.get_build(build.id)
  end

  test "the photo album leaves it out for them", %{owner: owner, build: build} do
    assert Enum.any?(Helpers.album_builds(owner.id), &(&1.id == build.id))

    :ok = PublicMemories.set_hidden(owner.id, build.id, true)
    refute Enum.any?(Helpers.album_builds(owner.id), &(&1.id == build.id))
  end

  test "hiding takes it off their profile; bringing it back leaves the profile as it is", %{owner: owner, build: build} do
    {:ok, _} = %Autogenesis.Sandbox.ProfileMemory{} |> Autogenesis.Sandbox.ProfileMemory.changeset(%{user_id: owner.id, build_id: build.id, shown: true}) |> Repo.insert()
    :ok = PublicMemories.set_hidden(owner.id, build.id, true)
    row = PublicMemories.row(owner.id, build.id)
    assert row.hidden
    assert row.shown == false

    :ok = PublicMemories.set_hidden(owner.id, build.id, false)
    row = PublicMemories.row(owner.id, build.id)
    refute row.hidden
    assert row.shown == false
    refute flag(build, owner.id)
  end

  defp removed_flag(build, viewer_id),
    do: [build] |> S.build_summaries(fn _ -> "owner" end, viewer: viewer_id) |> hd() |> Map.get("memory_removed")

  test "remove for good takes only a hidden memory", %{owner: owner, build: build} do
    assert {:error, "Hide it first."} = PublicMemories.remove(owner.id, build.id)

    :ok = PublicMemories.set_hidden(owner.id, build.id, false)
    assert {:error, "Hide it first."} = PublicMemories.remove(owner.id, build.id)
    refute removed_flag(build, owner.id)
  end

  test "removed for good: off the Hidden list, never back, and the event goes quiet for them", %{owner: owner, other: other, build: build} do
    :ok = PublicMemories.set_hidden(owner.id, build.id, true)
    assert :ok = PublicMemories.remove(owner.id, build.id)

    assert removed_flag(build, owner.id)
    assert flag(build, owner.id), "still hidden everywhere the gallery reads"
    refute removed_flag(build, other.id)
    refute Enum.any?(Helpers.album_builds(owner.id), &(&1.id == build.id))

    assert {:error, "That one was removed for good."} = PublicMemories.set_hidden(owner.id, build.id, false)
    assert PublicMemories.row(owner.id, build.id).hidden

    assert Autogenesis.EventMutes.muted?(build.id, Integer.to_string(owner.id))
    refute Autogenesis.EventMutes.muted?(build.id, Integer.to_string(other.id))
  end
end
