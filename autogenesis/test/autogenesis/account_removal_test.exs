defmodule Autogenesis.AccountRemovalTest do
  @moduledoc """
  LEAVING TAKES YOUR OWN THINGS, NOT EVERYONE ELSE'S (Sep 2026,
  `Accounts.Removal`). Each test fails on the deletion before it: owned events
  cascaded away with every guest's photos and answers, a guest's photos and
  RSVP stayed behind in other people's events, and file cleanup was one
  inline attempt with no record of the videos.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Accounts, Collections, Repo, Rsvps, Sandbox}
  alias Autogenesis.Sandbox.Collaborator

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  @raw ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Accounts.register_user(%{email: "#{tag}-#{unique()}@example.com"})
    u
  end

  defp event(owner, title \\ "Garden party") do
    {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: @raw, owner_id: owner.id, title: title})
    b
  end

  defp join!(build, user, cohost \\ false) do
    %Collaborator{}
    |> Collaborator.changeset(%{build_id: build.id, user_id: user.id, cohost: cohost})
    |> Repo.insert!()
  end

  defp photo!(build, user) do
    id = "p-#{unique()}"

    Collections.insert(build.id, "photos", %{
      "id" => id,
      "image_url" => "https://example.com/#{id}.jpg",
      "created_by" => user.id
    })

    id
  end

  defp going!(build, user_or_key) do
    key = if is_binary(user_or_key), do: user_or_key, else: to_string(user_or_key.id)
    {:ok, _} = Rsvps.set(build.id, key, %{"status" => "going"})
  end

  defp row?(build, record_id),
    do: Repo.exists?(from(r in "collection_records", where: r.build_id == ^build.id and r.record_id == ^record_id))

  test "a host's event with a co-host passes to the co-host, and every other guest's photos and answers stay" do
    host = user("host")
    cohost = user("cohost")
    guest = user("guest")
    party = event(host)

    join!(party, cohost, true)
    join!(party, guest)
    guest_photo = photo!(party, guest)
    going!(party, guest)
    going!(party, host)

    assert {:ok, _} = Accounts.delete_user_account(host)

    kept = Sandbox.get_build(party.id)
    assert kept, "the event was deleted with its host"
    assert kept.owner_id == cohost.id
    refute Sandbox.collaborator?(party.id, cohost.id)
    assert Sandbox.collaborator?(party.id, guest.id)
    assert row?(party, guest_photo)
    assert Rsvps.get(party.id, to_string(guest.id))
    refute Rsvps.get(party.id, to_string(host.id))
  end

  test "with no co-host the earliest member takes over" do
    host = user("host")
    first = user("first")
    second = user("second")
    party = event(host)

    # Same-second timestamps are tie-broken by row id, which is join order.
    join!(party, first)
    join!(party, second)

    {:ok, _} = Accounts.delete_user_account(host)
    assert Sandbox.get_build(party.id).owner_id == first.id
  end

  test "leaving removes your photos and your answer from someone else's event, and the headcount drops" do
    host = user("host")
    guest = user("guest")
    other = user("other")
    party = event(host)

    join!(party, guest)
    join!(party, other)
    theirs = photo!(party, guest)
    others = photo!(party, other)
    going!(party, guest)
    going!(party, other)
    assert Rsvps.counts(party.id).headcount == 2

    {:ok, _} = Accounts.delete_user_account(guest)

    refute row?(party, theirs)
    assert row?(party, others)
    refute Rsvps.get(party.id, to_string(guest.id))
    assert Rsvps.counts(party.id).headcount == 1
    assert Sandbox.get_build(party.id).owner_id == host.id
  end

  test "an event nobody else was on is deleted with the account" do
    host = user("solo")
    alone = event(host, "Just me")

    {:ok, _} = Accounts.delete_user_account(host)
    refute Sandbox.get_build(alone.id)
  end

  test "an event only link guests took part in is kept by the steward, closed, and called off if it had not happened" do
    host = user("host")
    party = event(host)
    going!(party, "guest:#{unique()}")

    {:ok, _} = Accounts.delete_user_account(host)

    kept = Sandbox.get_build(party.id)
    assert kept
    assert kept.owner_id == Accounts.steward!().id
    assert kept.rsvp_closed
    assert kept.chat_closed
    assert kept.cancelled_at
    refute Accounts.steward?(user("someone-else"))
  end

  test "the warning previews the same plan the deletion carries out" do
    host = user("host")
    cohost = user("cohost")
    party = event(host, "Handed on")
    alone = event(host, "Alone")
    join!(party, cohost, true)

    elsewhere = event(user("friend"), "Elsewhere")
    photo!(elsewhere, host)
    going!(elsewhere, host)

    preview = Accounts.Removal.preview(host)
    assert preview["hosting"] == 2
    assert preview["to_cohost"] == 1
    assert preview["deleted"] == 1
    assert preview["answers_elsewhere"] == 1
    assert preview["media_elsewhere"] + preview["other_additions_elsewhere"] == 1
    assert Enum.find(preview["events"], &(&1["id"] == party.id))["outcome"] == "to_cohost"
    assert Enum.find(preview["events"], &(&1["id"] == alone.id))["outcome"] == "deleted"
  end

  test "file cleanup is a queued job carrying the videos read before the account went" do
    host = user("videos")
    uid = "abcdef0123456789abcdef" <> String.replace(unique(), "-", "")

    Repo.insert_all("video_uploads", [
      %{
        uid: uid,
        user_id: host.id,
        inserted_at: DateTime.utc_now() |> DateTime.truncate(:second),
        updated_at: DateTime.utc_now() |> DateTime.truncate(:second)
      }
    ])

    {:ok, _} = Accounts.delete_user_account(host)

    job =
      from(j in Oban.Job, where: j.worker == "Autogenesis.Workers.AccountCleanup")
      |> Repo.all()
      |> Enum.find(&(&1.args["user_id"] == host.id))

    assert job
    assert job.args["video_uids"] == [uid]
    assert job.max_attempts > 1
  end
end
