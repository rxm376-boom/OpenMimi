defmodule Autogenesis.MemoryLikesTest do
  @moduledoc """
  LIKES, AND THE FACE THEY CHOOSE — MEMORIES-PLAN §2 and §4.

  Two things are pinned here. First that a like is keyed by WHO: the mistake
  DOCTRINE-AUDIT §9c records is a counter addressed by what, so the test that
  matters is that tapping twice does not count twice. Second that the six-link
  cover precedence runs in the order §4 wrote it — through the REAL
  `Archive.art/1`, because the whole point of the ordering is what somebody
  sees on the wall, and a unit test of the picker would not have caught the
  link that used to sit in the wrong place.
  """
  use ExUnit.Case

  alias Autogenesis.{Archive, MemoryLikes, Repo, Sandbox}

  @photos [
    %{"id" => "p1", "image_url" => "https://x/1.jpg", "created_at" => "2026-09-01T10:00:00Z"},
    %{"id" => "p2", "image_url" => "https://x/2.jpg", "created_at" => "2026-09-01T11:00:00Z"},
    %{"id" => "p3", "image_url" => "https://x/3.jpg", "created_at" => "2026-09-01T12:00:00Z"}
  ]

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    %{owner: user("host"), guest: user("guest"), other: user("other")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email:
          "memlikes-#{tag}-#{System.os_time(:microsecond)}-" <>
            "#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp ast(photos) do
    Jason.encode!(%{
      "initial_screen" => "home",
      "screens" => %{"home" => %{"type" => "Page", "children" => []}},
      "state" => %{"photos" => photos},
      "memories" => %{"source" => "photos", "media" => "image_url", "at" => "created_at"}
    })
  end

  defp event(owner, photos \\ @photos) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: ast(photos),
        owner_id: owner.id,
        title: "Taco Night"
      })

    {:ok, _} =
      Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-7) |> Date.to_iso8601())

    Sandbox.get_build!(build.id)
  end

  defp key(u), do: to_string(u.id)

  # ══ the like itself ═══════════════════════════════════════════════════════

  describe "one person, one photograph, one like" do
    test "a second tap does not count twice", %{owner: owner, guest: guest} do
      build = event(owner)

      :ok = MemoryLikes.like(build.id, "p1", key(guest))
      :ok = MemoryLikes.like(build.id, "p1", key(guest))

      assert MemoryLikes.counts(build.id) == %{"p1" => 1},
             "a like is keyed by who — this is the whole difference from a counter"
    end

    test "two people are two likes", %{owner: owner, guest: guest, other: other} do
      build = event(owner)

      :ok = MemoryLikes.like(build.id, "p1", key(guest))
      :ok = MemoryLikes.like(build.id, "p1", key(other))

      assert MemoryLikes.counts(build.id) == %{"p1" => 2}
    end

    test "the same tap withdraws it, and withdrawing nothing is silent", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner)

      :ok = MemoryLikes.like(build.id, "p1", key(guest))
      :ok = MemoryLikes.unlike(build.id, "p1", key(guest))
      assert MemoryLikes.counts(build.id) == %{}

      assert :ok = MemoryLikes.unlike(build.id, "p1", key(guest))
      assert MemoryLikes.counts(build.id) == %{}
    end

    test "mine is only mine", %{owner: owner, guest: guest, other: other} do
      build = event(owner)

      :ok = MemoryLikes.like(build.id, "p1", key(guest))
      :ok = MemoryLikes.like(build.id, "p2", key(other))

      assert MemoryLikes.mine(build.id, key(guest)) == MapSet.new(["p1"])
      assert MemoryLikes.mine(build.id, key(other)) == MapSet.new(["p2"])
    end

    test "likes belong to one event", %{owner: owner, guest: guest} do
      a = event(owner)
      b = event(owner)

      :ok = MemoryLikes.like(a.id, "p1", key(guest))

      assert MemoryLikes.counts(b.id) == %{}
    end
  end

  # ══ the ranking ═══════════════════════════════════════════════════════════

  describe "top/2" do
    test "nobody has liked anything, so there is no winner" do
      assert MemoryLikes.top(["p1", "p2"], %{}) == nil
    end

    test "the most-liked wins" do
      assert MemoryLikes.top(["p1", "p2", "p3"], %{"p2" => 3, "p3" => 1}) == "p2"
    end

    test "a tie breaks to the EARLIEST, which is what stops the face wandering" do
      assert MemoryLikes.top(["p1", "p2", "p3"], %{"p3" => 2, "p2" => 2}) == "p2"
    end

    test "a count of zero is not a like" do
      assert MemoryLikes.top(["p1", "p2"], %{"p1" => 0}) == nil
    end

    test "a ref nobody declared is ignored" do
      assert MemoryLikes.top(["p1"], %{"gone" => 9}) == nil
    end
  end

  # ══ the cover precedence, through the real Archive ═════════════════════════

  # Re-read from the database each time: every link below is a stored fact, and
  # asserting against the struct the test happens to be holding would pass on a
  # write that never landed.
  defp photo_of(build), do: Archive.art(Sandbox.get_build!(build.id))["photo"]

  describe "the six-link cover (§4)" do
    test "with nothing else, the FIRST photo is the face", %{owner: owner} do
      build = event(owner)
      assert photo_of(build) == "https://x/1.jpg"
    end

    test "a top-liked photo beats the first one", %{owner: owner, guest: guest, other: other} do
      build = event(owner)
      :ok = MemoryLikes.like(build.id, "p3", key(guest))
      :ok = MemoryLikes.like(build.id, "p3", key(other))

      assert photo_of(build) == "https://x/3.jpg"
    end

    test "the host's pin beats the likes", %{owner: owner, guest: guest} do
      build = event(owner)
      :ok = MemoryLikes.like(build.id, "p3", key(guest))

      {:ok, _} =
        build |> Sandbox.Build.memory_pin_changeset(%{memory_pin: "p2"}) |> Repo.update()

      assert photo_of(build) == "https://x/2.jpg"
    end

    test "a pin that no longer resolves falls through rather than failing", %{owner: owner} do
      build = event(owner)

      {:ok, _} =
        build |> Sandbox.Build.memory_pin_changeset(%{memory_pin: "deleted"}) |> Repo.update()

      assert photo_of(build) == "https://x/1.jpg",
             "a stale pin is a picture somebody removed, not an error"
    end

    test "unpinning restores the automatic order", %{owner: owner} do
      build = event(owner)

      {:ok, pinned} =
        build |> Sandbox.Build.memory_pin_changeset(%{memory_pin: "p2"}) |> Repo.update()

      {:ok, _} =
        pinned |> Sandbox.Build.memory_pin_changeset(%{memory_pin: nil}) |> Repo.update()

      assert photo_of(build) == "https://x/1.jpg"
    end

    test "an event with no pictures falls to the host's cover_image", %{owner: owner} do
      build = event(owner, [])

      {:ok, _} =
        build
        |> Sandbox.Build.motif_changeset(%{cover_image: "https://x/poster.jpg"})
        |> Repo.update()

      assert photo_of(build) == "https://x/poster.jpg"
    end

    test "a photograph from the night beats the poster of the occasion", %{owner: owner} do
      build = event(owner)

      {:ok, _} =
        build
        |> Sandbox.Build.motif_changeset(%{cover_image: "https://x/poster.jpg"})
        |> Repo.update()

      assert photo_of(build) == "https://x/1.jpg",
             "MEMORIES §4 reorders this deliberately — the pin is the host's channel now"
    end
  end

  # ══ what the memory view is handed ════════════════════════════════════════

  describe "Archive.memory/2" do
    test "each picture carries its ref, its count and whether this viewer liked it", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner)
      :ok = Sandbox.add_member(build, guest.id, "invite")
      :ok = MemoryLikes.like(build.id, "p2", key(guest))

      memory = Archive.memory(Sandbox.get_build!(build.id), guest.id)
      by_ref = Map.new(memory["media"], &{&1["id"], &1})

      assert by_ref["p2"]["likes"] == 1
      assert by_ref["p2"]["liked"] == true
      assert by_ref["p1"]["likes"] == 0
      assert by_ref["p1"]["liked"] == false
    end

    test "the pin and who may set it ride the payload", %{owner: owner, guest: guest} do
      build = event(owner)
      :ok = Sandbox.add_member(build, guest.id, "invite")

      {:ok, _} =
        build |> Sandbox.Build.memory_pin_changeset(%{memory_pin: "p2"}) |> Repo.update()

      built = Sandbox.get_build!(build.id)

      assert Archive.memory(built, owner.id)["can_pin"] == true
      assert Archive.memory(built, guest.id)["can_pin"] == false,
             "the cover is SHARED, so a guest changing it changes what everybody sees"

      assert Archive.memory(built, guest.id)["pin"] == "p2"
    end

    test "no identity of the person who added a picture reaches the client", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner)
      :ok = Sandbox.add_member(build, guest.id, "invite")

      memory = Archive.memory(Sandbox.get_build!(build.id), guest.id)

      refute Enum.any?(memory["media"], &Map.has_key?(&1, "by")),
             "an identity the view does not draw is one the payload should not carry"
    end
  end

  # ══ the approval gate, on the surface that draws the pictures ══════════════
  #
  # THE MEMORY VIEW IS A READ HANDED TO ONE PERSON, composed server-side and
  # never passed through a scope config — so the gate the page's own gallery
  # gets from `StateProjection` has to be applied here in its own right. It
  # was not, and this describe block is why the rest of `photo_approval_test`
  # could be green while the one full-screen surface showed everything.

  describe "Archive.memory/2 under the approval gate" do
    test "a member who did not add it sees only what the host let through", %{
      owner: owner,
      guest: guest,
      other: other
    } do
      photos = [
        %{"id" => "p1", "image_url" => "https://x/1.jpg", "created_by" => to_string(guest.id)},
        %{"id" => "p2", "image_url" => "https://x/2.jpg", "created_by" => to_string(guest.id)}
      ]

      build = event(owner, photos)
      :ok = Sandbox.add_member(build, guest.id, "invite")
      :ok = Sandbox.add_member(build, other.id, "invite")
      {:ok, _} = Sandbox.set_event_details(build.id, %{"photo_approval" => true})
      :ok = Autogenesis.MemoryApprovals.approve(build.id, "p1", to_string(owner.id))

      built = Sandbox.get_build!(build.id)
      refs = fn viewer -> Archive.memory(built, viewer)["media"] |> Enum.map(& &1["id"]) end

      assert refs.(other.id) == ["p1"],
             "a pending photograph reached somebody who neither took it nor approved it"

      assert Enum.sort(refs.(guest.id)) == ["p1", "p2"],
             "whoever added it always sees their own — a gate is not a deletion"

      assert Enum.sort(refs.(owner.id)) == ["p1", "p2"], "the host is the one approving"
    end

    test "with the gate off nothing is withheld", %{owner: owner, other: other} do
      photos = [
        %{"id" => "p1", "image_url" => "https://x/1.jpg", "created_by" => to_string(owner.id)},
        %{"id" => "p2", "image_url" => "https://x/2.jpg", "created_by" => to_string(owner.id)}
      ]

      build = event(owner, photos)
      :ok = Sandbox.add_member(build, other.id, "invite")

      media = Archive.memory(Sandbox.get_build!(build.id), other.id)["media"]
      assert Enum.map(media, & &1["id"]) |> Enum.sort() == ["p1", "p2"]
    end
  end
end
