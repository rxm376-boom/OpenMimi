defmodule Autogenesis.CoverReplacedTest do
  @moduledoc """
  MEDIA-AUDIT S5 (Sep 28 2026). A cover upload the host replaced or cleared
  stayed in storage for good – only a takedown ever scheduled a file's
  deletion. Now it is scheduled too, still served, and deleted only once
  nothing uses it. A stock photo is not ours and is never scheduled.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Accounts, Cover, Repo, Sandbox, Uploads}
  alias Autogenesis.Uploads.Removal

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  @raw ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp event_with_cover(cover) do
    {:ok, u} = Accounts.register_user(%{email: "cover-#{unique()}@example.com"})
    {:ok, b} = Sandbox.create_build(%{prompt: "Picnic", raw_code: @raw, owner_id: u.id, title: "Picnic"})
    {1, _} = Repo.update_all(from(x in Sandbox.Build, where: x.id == ^b.id), set: [cover_image: cover])
    {Sandbox.get_build(b.id), u}
  end

  defp removal(key), do: Repo.one(from r in Removal, where: r.key == ^key)

  test "clearing an uploaded cover schedules its file, still served" do
    key = "prompt-uploads/1/#{Ecto.UUID.generate()}-cake.jpg"
    {build, _} = event_with_cover(Uploads.file_url(key))

    {:ok, _} = Cover.set(build, %{"url" => ""})

    r = removal(key)
    assert r, "a cleared upload must be scheduled for the reclaimer"
    assert r.reason == "cover_replaced"
    refute r.blocks_serving, "it may still be on a saved look or an email – never blanked at once"
    refute Uploads.removed?(key)
  end

  test "a stock photo is never scheduled" do
    {build, _} = event_with_cover("https://images.pexels.com/photos/1/pexels-photo-1.jpeg?auto=compress")
    {:ok, _} = Cover.set(build, %{"url" => ""})
    refute Repo.exists?(from r in Removal, where: like(r.key, "%pexels%"))
  end

  test "the reclaimer keeps a replaced cover another event still wears, and lifts the mark" do
    key = "prompt-uploads/1/#{Ecto.UUID.generate()}-shared.jpg"
    {build, _} = event_with_cover(Uploads.file_url(key))
    {_other, _} = event_with_cover(Uploads.file_url(key))

    {:ok, _} = Cover.set(build, %{"url" => ""})
    r = removal(key)
    assert r

    now = DateTime.add(r.delete_after, 1, :second)
    assert Autogenesis.Workers.UploadReclaimer.reclaim(r, now) == :kept
    refute removal(key)
  end
end
