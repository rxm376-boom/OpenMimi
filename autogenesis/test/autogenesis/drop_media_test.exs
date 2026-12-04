defmodule Autogenesis.DropMediaTest do
  @moduledoc """
  THE EVENT'S OWN PHOTOS, finished (owner, Sep 16 2026): hearts and the cover
  pin where the pictures are, and videos in the drop.

  Through the real channel handlers and the real payload, against the database.
  """
  use ExUnit.Case

  alias Autogenesis.{Collections, Memories, MemoryApprovals, MemoryLikes, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Access

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    %{owner: user("host"), guest: user("guest")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "drop-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp key(u), do: to_string(u.id)

  defp drop_event(owner, adder, opts \\ []) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "A housewarming",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "Housewarming"
      })

    {:ok, _} =
      Sandbox.set_event_details(build.id, %{
        "archetype" => Keyword.get(opts, :archetype, "gathering"),
        "photo_approval" => Keyword.get(opts, :gated, false)
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-2) |> Date.to_iso8601())

    :ok =
      Collections.insert(build.id, Memories.platform_source(), %{
        "id" => "d1",
        "image_url" => "https://x/d1.jpg",
        "created_by" => key(adder)
      })

    :ok =
      Collections.insert(build.id, Memories.platform_source(), %{
        "id" => "v1",
        "image_url" => "https://iframe.videodelivery.net/0123456789abcdef0123456789abcdef",
        "kind" => "video",
        "created_by" => key(adder)
      })

    Sandbox.get_build!(build.id)
  end

  defp socket(build, user),
    do: %Phoenix.Socket{assigns: %{user_id: user && user.id, build_id: build.id}}

  defp reply({:reply, {status, body}, _socket}), do: {status, body}

  # AFTER-PLAN §4 (owner, Sep 17 2026): a series, a drive and a decision leave
  # notes, receipts and write-ups more often than pictures, so their drop takes
  # a DOCUMENT as well. A document is what the upload system can verify — a
  # PDF — and the platform asks at BOTH doors, so a client that skipped the
  # upload link cannot slip one past the add.
  describe "files in the drop" do
    test "the payload says which drops take files", %{owner: owner, guest: guest} do
      for {shape, files?} <- [{"gathering", false}, {"series", true}, {"trip", false}, {"decision", true}] do
        build = drop_event(owner, guest, archetype: shape)
        assert Access.memories_payload(build, socket(build, guest))["files"] == files?, shape
      end
    end

    test "a photos-only drop refuses a document at the add", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)

      assert {:error, %{message: "This event takes photos and videos."}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => "https://x/notes.pdf", "kind" => "file"}, socket(build, guest)))
    end

    test "a drop that takes files still refuses one that did not come from here", %{owner: owner, guest: guest} do
      # Same ownership rule as a photo, in the words for a file.
      build = drop_event(owner, guest, archetype: "series")

      assert {:error, %{message: "That file didn't come from here."}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => "https://elsewhere.example/notes.pdf", "kind" => "file"}, socket(build, guest)))
    end

    test "a photos-only drop will not sign a PDF", %{owner: owner, guest: guest} do
      # Refused on the image kind's own type check, before anything is signed.
      #
      # THE OTHER HALF — a files drop DOES sign one — is not asserted here: a
      # successful presign reaches ExAws for credentials and there are none in
      # the test environment, so it would time out rather than answer. The
      # branch is one `cond` clause in `request_memory_upload_url`, checked by
      # reading; the device walk exercises it for real.
      params = %{"filename" => "notes.pdf", "content_type" => "application/pdf", "size" => 2048}

      photos = drop_event(owner, guest)

      assert {:error, %{message: msg}} =
               reply(BuildChannel.handle_in("request_memory_upload_url", params, socket(photos, guest)))

      assert msg =~ "Unsupported file type for image"
    end
  end

  describe "videos in the drop" do
    test "a clip reads as a video with its still, and a photo has none", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)
      items = Map.new(Access.memories_payload(build, socket(build, guest))["items"], &{&1["id"], &1})

      assert items["v1"]["kind"] == "video"
      assert items["v1"]["poster"] == "https://videodelivery.net/0123456789abcdef0123456789abcdef/thumbnails/thumbnail.jpg"
      assert items["d1"]["kind"] == "image"
      assert items["d1"]["poster"] == nil
    end

    test "a clip is accepted only as one minted for this account", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)
      # Unique per run: rows outlive the run in :auto mode, and uid is unique.
      uid = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
      url = "https://iframe.videodelivery.net/#{uid}"

      assert {:error, %{message: "That video didn't come from here."}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => url, "kind" => "video"}, socket(build, guest)))

      {:ok, _} =
        %Autogenesis.Uploads.VideoUpload{}
        |> Autogenesis.Uploads.VideoUpload.changeset(%{uid: uid, user_id: owner.id})
        |> Repo.insert()

      assert {:error, %{message: "That video didn't come from here."}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => url, "kind" => "video"}, socket(build, guest))),
             "somebody else's clip must not be addable by its public URL"

      assert Autogenesis.Uploads.Stream.owned_by?(uid, owner.id)
      refute Autogenesis.Uploads.Stream.owned_by?(uid, guest.id)
    end
  end

  describe "hearts on the drop" do
    test "a like is one per person, and the payload carries it", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)

      assert {:ok, %{"likes" => 1, "liked" => true}} =
               reply(BuildChannel.handle_in("memory_like", %{"media" => "d1"}, socket(build, guest)))

      assert {:ok, %{"likes" => 1}} =
               reply(BuildChannel.handle_in("memory_like", %{"media" => "d1"}, socket(build, guest))),
             "a double tap stacked"

      assert {:ok, %{"likes" => 2}} =
               reply(BuildChannel.handle_in("memory_like", %{"media" => "d1"}, socket(build, owner)))

      mine = Enum.find(Access.memories_payload(build, socket(build, guest))["items"], &(&1["id"] == "d1"))
      assert mine["likes"] == 2
      assert mine["liked"] == true

      assert {:ok, %{"likes" => 1, "liked" => false}} =
               reply(BuildChannel.handle_in("memory_unlike", %{"media" => "d1"}, socket(build, guest)))

      # The same row the memory view reads — one count, not two.
      assert MemoryLikes.counts(build.id) == %{"d1" => 1}
    end

    test "a link guest cannot like, and nobody can like what is not in the drop", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)

      assert {:error, %{code: "sign_in"}} =
               reply(BuildChannel.handle_in("memory_like", %{"media" => "d1"}, socket(build, nil)))

      assert {:error, %{code: "not_found"}} =
               reply(BuildChannel.handle_in("memory_like", %{"media" => "nope"}, socket(build, guest)))
    end

    test "a photo the gate keeps from you cannot be liked", %{owner: owner, guest: guest} do
      other = user("other")
      build = drop_event(owner, guest, gated: true)
      :ok = MemoryApprovals.approve(build.id, "v1", key(owner))

      assert {:error, %{code: "not_found"}} =
               reply(BuildChannel.handle_in("memory_like", %{"media" => "d1"}, socket(build, other)))

      assert {:ok, _} = reply(BuildChannel.handle_in("memory_like", %{"media" => "v1"}, socket(build, other)))
    end
  end

  describe "the cover, from the drop" do
    test "a host pins and unpins; a guest cannot", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)

      assert {:error, %{code: "forbidden"}} =
               reply(BuildChannel.handle_in("memory_pin", %{"media" => "d1"}, socket(build, guest)))

      assert {:ok, %{"pin" => "d1"}} =
               reply(BuildChannel.handle_in("memory_pin", %{"media" => "d1"}, socket(build, owner)))

      payload = Access.memories_payload(Sandbox.get_build!(build.id), socket(build, owner))
      assert payload["pin"] == "d1"
      assert payload["can_pin"] == true
      refute Access.memories_payload(Sandbox.get_build!(build.id), socket(build, guest))["can_pin"]

      assert {:ok, %{"pin" => nil}} =
               reply(BuildChannel.handle_in("memory_pin", %{"media" => nil}, socket(build, owner)))
    end
  end

  describe "telemetry" do
    defp funnel(build, event) do
      import Ecto.Query, only: [from: 2]

      Repo.all(
        from f in "funnel_events",
          where: f.build_id == ^build.id and f.event == ^event,
          select: f.props
      )
    end

    test "a like, a cover, a video refusal and a save request are each recorded", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)

      BuildChannel.handle_in("memory_like", %{"media" => "d1"}, socket(build, guest))
      BuildChannel.handle_in("memory_pin", %{"media" => "d1"}, socket(build, owner))
      BuildChannel.handle_in("memory_add", %{"url" => "https://iframe.videodelivery.net/abcdefabcdefabcdefabcdef", "kind" => "video"}, socket(build, guest))
      BuildChannel.handle_in("media_download_url", %{"url" => "https://example.org/a.jpg"}, socket(build, guest))
      BuildChannel.handle_in("memory_zip_url", %{}, socket(build, guest))

      assert [%{"surface" => "drop", "liked" => true}] = funnel(build, "media_liked")
      assert [%{"surface" => "drop", "cleared" => false}] = funnel(build, "memory_cover_set")
      assert [%{"reason" => "not_ours"}] = funnel(build, "memory_video_refused")
      assert [%{"surface" => "event", "kind" => "external", "result" => "ok"}] = funnel(build, "media_download_requested")
      assert [%{"surface" => "event"}] = funnel(build, "media_zip_requested")
    end
  end

  describe "saving" do
    test "the zip link is this socket's, and a link guest gets one too", %{owner: owner, guest: guest} do
      build = drop_event(owner, guest)

      assert {:ok, %{"url" => url}} = reply(BuildChannel.handle_in("memory_zip_url", %{}, socket(build, guest)))
      t = url |> URI.parse() |> Map.get(:query) |> URI.decode_query() |> Map.fetch!("t")
      assert {:ok, id, viewer} = Autogenesis.MediaExport.verify(t)
      assert {id, viewer} == {build.id, key(guest)}

      link_guest = %Phoenix.Socket{assigns: %{user_id: nil, guest_id: "tok-1", build_id: build.id}}
      assert {:ok, %{"url" => _}} = reply(BuildChannel.handle_in("memory_zip_url", %{}, link_guest))
    end

    test "the zip holds what the viewer can see, numbered, videos as MP4", %{owner: owner, guest: guest} do
      other = user("zip-other")
      build = drop_event(owner, guest, gated: true)
      :ok = MemoryApprovals.approve(build.id, "v1", key(owner))

      # `d1` is not an upload of ours, so it is left out whoever asks; the
      # gate decides whether the clip is there at all.
      assert [%{name: "Housewarming 001.mp4", source: {:stream, _}}] =
               Autogenesis.MediaExport.entries(build, key(other))

      :ok = MemoryApprovals.hide(build.id, "v1", key(owner))
      assert [] = Autogenesis.MediaExport.entries(Sandbox.get_build!(build.id), key(other))
    end
  end
end
