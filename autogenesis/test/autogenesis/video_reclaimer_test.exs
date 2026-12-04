defmodule Autogenesis.VideoReclaimerTest do
  @moduledoc """
  MEDIA-AUDIT D1 (Sep 28 2026). The nightly sweep took the OLDEST rows every
  run and a video still in use keeps its row, so kept videos piled up at the
  front and an abandoned upload behind them was never reached. These pin the
  rotation (every row comes round) and the one-scan reference read.

  Rows are dated in the year 2000 and the sweep runs at a fixed 2000 `now`, so
  whatever else the shared test database holds is never a candidate.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Repo, Sandbox}
  alias Autogenesis.Uploads.VideoUpload
  alias Autogenesis.Workers.VideoReclaimer

  import Ecto.Query

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  @now ~U[2000-01-10 12:00:00Z]

  defp unique, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"
  defp uid, do: "abcdef0123456789" <> unique()

  defp video!(uid, day) do
    at = DateTime.new!(Date.new!(2000, 1, day), ~T[00:00:00], "Etc/UTC")
    Repo.insert_all("video_uploads", [%{uid: uid, inserted_at: at, updated_at: at}])
    uid
  end

  defp in_page!(uid) do
    {:ok, u} = Accounts.register_user(%{email: "vid-#{unique()}@example.com"})

    raw =
      ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[{"type":"VideoEmbed","props":{"src":"https://videodelivery.net/#{uid}/manifest/video.m3u8"}}]}},"state":{},"actions":{}})

    {:ok, _} = Sandbox.create_build(%{prompt: "Film night", raw_code: raw, owner_id: u.id, title: "Film night"})
  end

  defp row(uid), do: Repo.one(from v in VideoUpload, where: v.uid == ^uid)

  test "every row comes round: kept videos at the front no longer hide the ones behind them" do
    kept_a = video!(uid(), 1)
    kept_b = video!(uid(), 2)
    behind = video!(uid(), 3)
    in_page!(kept_a)
    in_page!(kept_b)

    # A batch of two takes the two oldest, finds both in use and stamps them.
    :ok = VideoReclaimer.sweep(@now, 2)
    assert row(kept_a).checked_at
    assert row(kept_b).checked_at
    refute row(behind).checked_at

    # The next run starts with the never-checked row instead of the same two.
    # (No Stream credentials in test, so its delete fails and it is stamped
    # and kept, never dropped.)
    :ok = VideoReclaimer.sweep(@now, 2)
    assert row(behind).checked_at
  end

  test "the reference read finds only the uids a page actually holds" do
    used = uid()
    unused = uid()
    in_page!(used)

    found = VideoReclaimer.referenced([used, unused])
    assert MapSet.member?(found, used)
    refute MapSet.member?(found, unused)
  end

  test "a uid that is not plain letters and digits is never put in a pattern, and counts as in use" do
    odd = "abc|.*"
    assert MapSet.member?(VideoReclaimer.referenced([odd]), odd)
  end
end
