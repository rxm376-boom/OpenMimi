defmodule Autogenesis.PhotoTakebackTest do
  @moduledoc """
  PHOTO APPROVAL, THE MISSING HALF (Sep 16 2026) — a host can keep a waiting
  photograph hidden, and take an approval back.

  The invariant did not move: visible to other guests IF AND ONLY IF the
  approval row says `approved`. So the thing worth pinning is that EVERY
  reader obeys a take-back at once — the page's own gallery (through the
  scope config), the platform drop's payload, the memory view, the album and
  the tile — while whoever added the photograph keeps it, the desk stops
  counting it as waiting, showing it again works, deleting it forgets its
  decision, and the archive never announces the same photograph twice.

  End to end against the database, through the real reads.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{ActionExecutor, Archive, ArchiveActivity, Collections, Memories, MemoryApprovals, Repo, Sandbox}
  alias Autogenesis.Notifications.Delivery
  alias Autogenesis.StateProjection, as: SP

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    %{owner: user("host"), guest: user("guest"), other: user("other")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email:
          "takeback-#{tag}-#{System.os_time(:microsecond)}-" <>
            "#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp key(u), do: to_string(u.id)

  defp photos(adder) do
    [
      %{"id" => "p1", "image_url" => "https://x/1.jpg", "created_by" => key(adder), "created_at" => "2026-09-01T10:00:00Z"},
      %{"id" => "p2", "image_url" => "https://x/2.jpg", "created_by" => key(adder), "created_at" => "2026-09-01T11:00:00Z"}
    ]
  end

  # A page that built its own gallery and declared it — the §1 pointer.
  defp declared_event(owner, rows) do
    ast =
      Jason.encode!(%{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "state" => %{"photos" => rows},
        "memories" => %{"source" => "photos", "media" => "image_url", "at" => "created_at"}
      })

    {:ok, build} = Sandbox.create_build(%{prompt: "taco night", raw_code: ast, owner_id: owner.id, title: "Taco Night"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-7) |> Date.to_iso8601())
    Sandbox.get_build!(build.id)
  end

  defp gate_on(build) do
    {:ok, _} = Sandbox.set_event_details(build.id, %{"photo_approval" => true})
    Sandbox.get_build!(build.id)
  end

  defp refs(items), do: items |> Enum.map(& &1["id"]) |> Enum.sort()

  # The page's own gallery, the way BuildChannel projects it: the platform's
  # rule from the real `expand_gate/3`, applied by the real `project/3`.
  defp gallery(build, viewer_key, opts \\ []) do
    ast = Jason.decode!(build.raw_code)
    scopes = Memories.expand_gate(%{}, ast, build)
    viewer = %{owner?: Keyword.get(opts, :owner?, false), roles: [], caller_id: viewer_key}

    ast["state"]
    |> SP.project(scopes, viewer)
    |> Map.get("photos", [])
    |> refs()
  end

  describe "taking an approval back" do
    # Owner, Sep 18 2026: a photo kept hidden is "as if it didn't exist" for
    # every guest – its adder included, who is told it wasn't shared. Hiding
    # is still not deleting: the hosts keep it, and Show everyone brings it
    # back (next test).
    test "hides it on every surface at once, from its adder too; the hosts keep it", %{
      owner: owner,
      guest: guest,
      other: other
    } do
      build = owner |> declared_event(photos(guest)) |> gate_on()
      :ok = Sandbox.add_member(build, guest.id, "invite")
      :ok = Sandbox.add_member(build, other.id, "invite")
      :ok = MemoryApprovals.approve_many(build.id, ["p1", "p2"], key(owner))

      assert gallery(build, key(other)) == ["p1", "p2"], "control: both approved, both visible"

      :ok = MemoryApprovals.hide(build.id, "p1", key(owner))
      build = Sandbox.get_build!(build.id)

      # The page's own gallery.
      assert gallery(build, key(other)) == ["p2"], "a taken-back photo stayed on the page gallery"
      assert gallery(build, key(guest)) == ["p2"], "a hidden photo still reached the guest who added it"
      assert gallery(build, key(owner), owner?: true) == ["p1", "p2"]

      # The memory view.
      assert refs(Archive.memory(build, other.id)["media"]) == ["p2"]
      assert refs(Archive.memory(build, guest.id)["media"]) == ["p2"]

      # The album.
      assert refs(Archive.album([build], other.id)["items"]) == ["p2"]
      assert refs(Archive.album([build], guest.id)["items"]) == ["p2"]

      # The tile — composed once for everybody, so it wears approved only.
      assert refs(Memories.tile_items(build)) == ["p2"]
    end

    test "showing it again puts it back everywhere", %{owner: owner, guest: guest, other: other} do
      build = owner |> declared_event(photos(guest)) |> gate_on()
      :ok = MemoryApprovals.approve_many(build.id, ["p1", "p2"], key(owner))
      :ok = MemoryApprovals.hide(build.id, "p1", key(owner))
      :ok = MemoryApprovals.approve(build.id, "p1", key(owner))
      build = Sandbox.get_build!(build.id)

      assert gallery(build, key(other)) == ["p1", "p2"]
      assert refs(Memories.items_for(build, key(other))) == ["p1", "p2"]
      assert refs(Memories.tile_items(build)) == ["p1", "p2"]
      assert {approved, hidden} = MemoryApprovals.decisions(build.id)
      assert MapSet.to_list(approved) |> Enum.sort() == ["p1", "p2"]
      assert MapSet.size(hidden) == 0
    end

    test "approving an approved photo keeps who approved it first", %{owner: owner, guest: guest} do
      build = owner |> declared_event(photos(guest)) |> gate_on()
      :ok = MemoryApprovals.approve(build.id, "p1", "first")
      :ok = MemoryApprovals.approve(build.id, "p1", "second")
      # The switch-on batch over it too.
      :ok = MemoryApprovals.approve_many(build.id, ["p1"], "batch")

      row = Repo.one(from(a in Autogenesis.Sandbox.MemoryApproval, where: a.build_id == ^build.id and a.media_ref == "p1"))
      assert row.approved_by == "first"
      assert row.state == "approved"
    end

    test "the hide is recorded, and hiding twice is one hide", %{owner: owner, guest: guest} do
      build = owner |> declared_event(photos(guest)) |> gate_on()
      :ok = MemoryApprovals.hide(build.id, "p2", "first")
      :ok = MemoryApprovals.hide(build.id, "p2", "second")

      row = Repo.one(from(a in Autogenesis.Sandbox.MemoryApproval, where: a.build_id == ^build.id and a.media_ref == "p2"))
      assert row.state == "hidden"
      assert row.hidden_by == "first"
      assert %DateTime{} = row.hidden_at
    end
  end

  describe "turning approval on keeps the wall, whichever door" do
    test "Mimi's details verb approves what was already there, like Settings", %{owner: owner, guest: guest} do
      # Control: the bare column write hides every photo that was visible.
      bare = owner |> declared_event(photos(guest)) |> gate_on()
      assert Memories.counts(bare) == %{count: 2, pending: 2}

      build = declared_event(owner, photos(guest))

      assert {:ok, _} =
               Autogenesis.Manager.run(build, "set_event_details", %{"details" => %{"photo_approval" => true}})

      build = Sandbox.get_build!(build.id)
      assert build.photo_approval == true
      assert Memories.counts(build) == %{count: 2, pending: 0}, "the verb hid the wall the host could already see"
    end
  end

  describe "keeping a waiting photo hidden — the desk" do
    test "a hidden photo is not waiting, and is neither half of partitioned/1", %{owner: owner, guest: guest} do
      build = owner |> declared_event(photos(guest)) |> gate_on()

      assert Memories.counts(build) == %{count: 2, pending: 2}, "control: nothing decided, both wait"

      :ok = MemoryApprovals.hide(build.id, "p1", key(owner))
      build = Sandbox.get_build!(build.id)

      assert Memories.counts(build) == %{count: 2, pending: 1},
             "a declined photo would sit on the desk as waiting for ever"

      assert refs(Memories.pending(build)) == ["p2"]
      assert {[], [%{"id" => "p2"}]} = Memories.partitioned(build)
      assert {[], [%{"id" => "p2"}], [%{"id" => "p1"}]} = Memories.decided(build)

      # And the desk's own read of the brief.
      refute Autogenesis.Watchers.photos_waiting(%{pending_photos: 0}, build, nil)
    end

    test "the host's markers carry what is hidden and what is approved", %{owner: owner, guest: guest} do
      build = owner |> declared_event(photos(guest)) |> gate_on()
      :ok = MemoryApprovals.approve(build.id, "p2", key(owner))
      :ok = MemoryApprovals.hide(build.id, "p1", key(owner))

      payload = AutogenesisWeb.BuildChannel.Writes.pending_payload(Sandbox.get_build!(build.id))

      assert payload["pending"] == []
      assert refs(payload["hidden"]) == ["p1"]
      assert payload["approved_refs"] == ["p2"]
      assert payload["approved_count"] == 1
    end

    test "ungated, the markers are empty — there is nothing to hide from", %{owner: owner, guest: guest} do
      build = declared_event(owner, photos(guest))
      payload = AutogenesisWeb.BuildChannel.Writes.pending_payload(build)

      assert payload["hidden"] == []
      assert payload["approved_refs"] == [], "\"Hide from everyone\" must not appear on an ungated event"
      assert payload["approved_count"] == 2
    end
  end

  describe "the platform's own drop" do
    defp drop_event(owner, adder) do
      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "A housewarming",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id,
          title: "Housewarming"
        })

      {:ok, _} = Sandbox.set_event_details(build.id, %{"archetype" => "gathering", "photo_approval" => true})
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-3) |> Date.to_iso8601())

      for id <- ["d1", "d2"] do
        :ok =
          Collections.insert(build.id, Memories.platform_source(), %{
            "id" => id,
            "image_url" => "https://x/#{id}.jpg",
            "created_by" => key(adder)
          })
      end

      Sandbox.get_build!(build.id)
    end

    defp drop(build, user) do
      socket = %Phoenix.Socket{assigns: %{user_id: user.id}}
      AutogenesisWeb.BuildChannel.Access.memories_payload(build, socket)
    end

    # Owner, Sep 18 2026: the adder loses it from the drop too (they are told);
    # the hosts' drop still carries it, marked hidden.
    test "a taken-back photo leaves every guest's drop, its adder's included; a host still sees it marked", %{
      owner: owner,
      guest: guest,
      other: other
    } do
      build = drop_event(owner, guest)
      :ok = MemoryApprovals.approve_many(build.id, ["d1", "d2"], key(owner))

      assert drop(build, other)["on"] == true, "control: the drop is open on this event"
      assert refs(drop(build, other)["items"]) == ["d1", "d2"]

      :ok = MemoryApprovals.hide(build.id, "d1", key(owner))
      build = Sandbox.get_build!(build.id)

      assert refs(drop(build, other)["items"]) == ["d2"]
      assert refs(drop(build, guest)["items"]) == ["d2"]

      held = drop(build, owner)["items"] |> Enum.find(&(&1["id"] == "d1"))
      assert held["hidden"] == true
      assert held["pending"] == true

      shown = drop(build, guest)["items"] |> Enum.find(&(&1["id"] == "d2"))
      assert shown["hidden"] == false
      assert shown["pending"] == false
    end
  end

  describe "deleting a photograph forgets its decision" do
    test "through the executor, so an undo restoring the same id waits again", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)
      :ok = MemoryApprovals.approve_many(build.id, ["d1", "d2"], key(owner))

      remove = %{
        "type" => "collection_delete",
        "collection" => Memories.platform_source(),
        "match_key" => "id",
        "match_value" => "d1"
      }

      ActionExecutor.execute(remove, %{}, %{"build_id" => build.id, "caller_id" => key(owner), "is_host" => true})

      {approved, hidden} = MemoryApprovals.decisions(build.id)
      assert MapSet.to_list(approved) == ["d2"], "the approval row outlived the photograph"
      assert MapSet.size(hidden) == 0

      # The undo: the same row id comes back, and it has to wait for a host.
      :ok = Collections.insert(build.id, Memories.platform_source(), %{"id" => "d1", "image_url" => "https://x/d1.jpg", "created_by" => key(guest)})
      assert refs(Memories.pending(Sandbox.get_build!(build.id))) == ["d1"]
    end

    test "a refused own_only delete forgets nothing", %{owner: owner, guest: guest, other: other} do
      build = drop_event(owner, guest)
      :ok = MemoryApprovals.approve(build.id, "d1", key(owner))

      remove = %{
        "type" => "collection_delete",
        "collection" => Memories.platform_source(),
        "match_key" => "id",
        "match_value" => "d1",
        "own_only" => true
      }

      ActionExecutor.execute(remove, %{}, %{"build_id" => build.id, "caller_id" => key(other)})

      assert MapSet.member?(MemoryApprovals.approved_refs(build.id), "d1")
    end
  end

  describe "the archive announces a photograph at most once" do
    defp told(build), do: Repo.all(from(d in Delivery, where: d.build_id == ^build.id))

    defp put_photos(build, ids) do
      rows = for id <- ids, do: %{"id" => id, "image_url" => "https://x/#{id}.jpg"}
      Sandbox.Store.put_quiet(build.id, "app_state", %{"photos" => rows})
    end

    test "taking one back and showing it again is not news", %{owner: owner} do
      build = owner |> declared_event([]) |> gate_on()
      put_photos(build, ["p1", "p2"])
      :ok = MemoryApprovals.approve_many(build.id, ["p1", "p2"], key(owner))

      assert {:ok, _} = ArchiveActivity.sweep(build.id)
      assert [first] = told(build)
      assert first.message == "2 photos were added to Taco Night."

      :ok = MemoryApprovals.hide(build.id, "p1", key(owner))
      assert ArchiveActivity.sweep(build.id) == :ok

      :ok = MemoryApprovals.approve(build.id, "p1", key(owner))
      assert ArchiveActivity.sweep(build.id) == :ok
      assert length(told(build)) == 1, "the same photograph was announced a second time"

      # And a genuinely new one still is.
      put_photos(build, ["p1", "p2", "p3"])
      :ok = MemoryApprovals.approve(build.id, "p3", key(owner))
      assert {:ok, _} = ArchiveActivity.sweep(build.id)
      assert [_, second] = told(build) |> Enum.sort_by(& &1.id)
      assert second.message == "A photo was added to Taco Night."
    end

    test "a hide keeps the album's changed-at time", %{owner: owner} do
      build = owner |> declared_event([]) |> gate_on()
      put_photos(build, ["p1", "p2"])
      :ok = MemoryApprovals.approve_many(build.id, ["p1", "p2"], key(owner))
      {:ok, _} = ArchiveActivity.sweep(build.id)
      at = ArchiveActivity.changed_at(build.id)

      Process.sleep(1_050)
      :ok = MemoryApprovals.hide(build.id, "p2", key(owner))
      ArchiveActivity.sweep(build.id)

      assert ArchiveActivity.changed_at(build.id) == at, "a photograph disappearing is not something arriving"
    end

    test "a deletion followed by a new upload announces the new one", %{owner: owner} do
      build = declared_event(owner, [])
      put_photos(build, ["p1", "p2"])
      {:ok, _} = ArchiveActivity.sweep(build.id)

      # Same count, different photograph — the bare count used to miss this.
      put_photos(build, ["p1", "p3"])
      assert {:ok, _} = ArchiveActivity.sweep(build.id)
      assert length(told(build)) == 2
    end

    test "a stamp from before the told set converts without re-announcing history", %{owner: owner} do
      build = declared_event(owner, [])
      put_photos(build, ["p1", "p2", "p3"])
      Sandbox.Store.put_quiet(build.id, "archive_media_seen", %{"count" => 2, "at" => "2026-09-01T00:00:00Z"})

      assert {:ok, _} = ArchiveActivity.sweep(build.id)
      assert [only] = told(build)
      assert only.message == "A photo was added to Taco Night."

      assert %{"refs" => ["p1", "p2", "p3"], "count" => 3} =
               Sandbox.Store.get_raw(build.id, "archive_media_seen", nil)

      assert ArchiveActivity.sweep(build.id) == :ok
      assert length(told(build)) == 1
    end
  end
end
