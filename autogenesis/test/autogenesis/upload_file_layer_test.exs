defmodule Autogenesis.UploadFileLayerTest do
  @moduledoc """
  THE FILE LAYER (Sep 17 2026): an upload link carries its size, nothing is
  ever read whole, and taking a photo down takes the file down.

  Storage is `Autogenesis.S3Stub` behind ExAws's own HTTP-client seam, so
  every call runs the real ExAws signing and error mapping. Each test here
  failed against the code before this pass: the presign signed only `host`
  for ten minutes, `fetch_original` and `download_key` GET the whole object
  before comparing its size, `memory_add` accepted any URL under the prefix,
  a removed photo kept serving with a public one-year cache header, and
  neither removal nor event deletion scheduled anything.
  """
  use ExUnit.Case, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2]

  alias Autogenesis.{Collections, Memories, Repo, S3Stub, Sandbox, Uploads}
  alias Autogenesis.Uploads.Removal
  alias Autogenesis.Workers.UploadReclaimer
  alias AutogenesisWeb.BuildChannel

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    S3Stub.install()

    # THE RECLAIMER SEES ONLY THIS TEST'S ROWS (Oct 20 2026). Tests here run in
    # :auto mode, so every file that takes a photo down leaves a removal row
    # behind, and its grace passes while it sits in the test database. The
    # first `UploadReclaimer.perform/1` in a run then reclaimed all of them –
    # 26 once, each `Uploads.reference/1` (nine full-text scans of a test
    # database that only grows) taking 1.5–2.8 s – so one test ran 73 s and,
    # past the test timeout, the reclaimer tests failed together. A due row
    # nobody stamped before this test began is another file's residue.
    now = DateTime.utc_now()
    Repo.delete_all(from r in Removal, where: is_nil(r.deleted_at) and r.delete_after <= ^now)

    on_exit(fn ->
      S3Stub.uninstall()
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    %{owner: user("host"), guest: user("guest")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "files-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp key_for(u, name \\ "photo.jpg"), do: "prompt-uploads/#{u.id}/#{Ecto.UUID.generate()}-#{name}"
  defp url(key), do: Uploads.file_url(key)

  defp jpeg(size), do: <<0xFF, 0xD8, 0xFF, 0xE0>> <> :binary.copy(<<7>>, size - 4)

  defp drop_event(owner) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "A housewarming",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "Housewarming"
      })

    {:ok, _} = Sandbox.set_event_details(build.id, %{"archetype" => "gathering"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-2) |> Date.to_iso8601())
    Sandbox.get_build!(build.id)
  end

  defp add_drop_row(build, adder, id, key) do
    :ok =
      Collections.insert(build.id, Memories.platform_source(), %{
        "id" => id,
        "image_url" => url(key),
        "created_by" => to_string(adder.id)
      })
  end

  defp socket(build, user), do: %Phoenix.Socket{assigns: %{user_id: user && user.id, build_id: build.id}}

  defp reply({:reply, {status, body}, _socket}), do: {status, body}

  defp funnel(event, user_id) do
    Repo.all(from f in "funnel_events", where: f.event == ^event and f.user_id == ^user_id, select: f.props)
  end

  defp funnel_build(event, build_id) do
    Repo.all(from f in "funnel_events", where: f.event == ^event and f.build_id == ^build_id, select: f.props)
  end

  defp gets(key), do: for({:get, ^key, range} <- S3Stub.log(), do: range)
  defp heads(key), do: for({:head, ^key, _} <- S3Stub.log(), do: :head)

  # ====================================================================
  test "the installation selects the bucket used to sign an upload" do
    original = Application.fetch_env!(:autogenesis, :upload_bucket)
    on_exit(fn -> Application.put_env(:autogenesis, :upload_bucket, original) end)
    Application.put_env(:autogenesis, :upload_bucket, "community-media")
    assert {:ok, %{upload_url: url}} = Uploads.presign(42, "cover.png", "image/png", "image", size: 100)
    assert URI.parse(url).path =~ "/community-media/prompt-uploads/42/"
  end

  describe "the upload link carries its size" do
    test "size and type are SIGNED headers, and the link lives two minutes", %{guest: u} do
      assert {:ok, %{upload_url: link, max_bytes: 15_000_000}} =
               Uploads.presign(u.id, "IMG_1.jpg", "image/jpeg", "image", size: 812_345)

      q = link |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert q["X-Amz-SignedHeaders"] == "content-length;content-type;host"
      assert q["X-Amz-Expires"] == "120"
    end

    test "the signature binds the declared length: another length is another signature", %{guest: u} do
      {:ok, %{upload_url: a}} = Uploads.presign(u.id, "a.png", "image/png", "image", size: 1_000)

      # Re-sign the same key at the same second with a different length; the
      # signatures must differ, or S3 would accept either body.
      %URI{path: "/test-uploads/" <> key, query: query} = URI.parse(a)
      q = URI.decode_query(query)
      [y, mo, d, h, mi, s] =
        ~r/^(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z$/
        |> Regex.run(q["X-Amz-Date"], capture: :all_but_first)
        |> Enum.map(&String.to_integer/1)

      {:ok, dt} = NaiveDateTime.new(y, mo, d, h, mi, s)

      sign = fn len ->
        {:ok, u} =
          ExAws.Config.new(:s3)
          |> ExAws.S3.presigned_url(:put, "test-uploads", URI.decode(key),
            expires_in: 120,
            start_datetime: dt,
            headers: [{"content-length", Integer.to_string(len)}, {"content-type", "image/png"}]
          )

        u |> URI.parse() |> Map.get(:query) |> URI.decode_query() |> Map.fetch!("X-Amz-Signature")
      end

      assert sign.(1_000) == q["X-Amz-Signature"]
      refute sign.(1_001) == q["X-Amz-Signature"]
    end

    test "no size (an app from before) is refused with words, and counted", %{guest: u} do
      assert {:error, "Update Mimi to add files – this version can't upload any more."} =
               Uploads.presign(u.id, "a.jpg", "image/jpeg", "image", door: "prompt")

      assert [%{"reason" => "outdated_client", "kind" => "image", "door" => "prompt"}] = funnel("upload_refused", u.id)
    end

    test "over the kind's cap is refused before anything is signed", %{guest: u} do
      assert {:error, "That file is too big – the limit is 15MB."} =
               Uploads.presign(u.id, "a.gif", "image/gif", "image", size: 15_000_001)

      assert {:error, _} = Uploads.presign(u.id, "a.csv", "text/csv", "csv", size: 2_000_001)
      assert {:error, _} = Uploads.presign(u.id, "a.exe", "application/x-msdownload", "image", size: 10)
      assert {:ok, _} = Uploads.presign(u.id, "a.csv", "text/csv", "csv", size: 2_000_000)

      reasons = u.id |> then(&funnel("upload_refused", &1)) |> Enum.map(& &1["reason"]) |> Enum.sort()
      assert reasons == ["bad_type", "too_large", "too_large"]
    end

    test "an account's daily bytes are a quota", %{guest: u} do
      assert Autogenesis.SpamGuard.allow_amount?({:upload_bytes_day, u.id}, 2_999_999_990, [{3_000_000_000, 86_400}])

      assert {:error, "You've added a lot of files today – try again tomorrow."} =
               Uploads.presign(u.id, "a.jpg", "image/jpeg", "image", size: 100)

      assert [%{"reason" => "quota"}] = funnel("upload_refused", u.id)
    end

    test "the prompt door is rate-limited", %{guest: u} do
      socket = %Phoenix.Socket{assigns: %{user_id: u.id}}
      params = %{"filename" => "a.jpg", "content_type" => "image/jpeg", "kind" => "image", "size" => 10}

      replies = for _ <- 1..21, do: reply(AutogenesisWeb.UserChannel.handle_in("request_prompt_upload_url", params, socket))

      assert Enum.count(replies, &match?({:ok, _}, &1)) == 20
      assert {:error, %{"code" => "rate_limited"}} = List.last(replies)
    end
  end

  # ====================================================================
  describe "nothing is read whole" do
    test "an oversize original is refused from its HEAD; no byte is downloaded", %{guest: u} do
      key = key_for(u)
      S3Stub.put(key, jpeg(15_000_001))

      assert Uploads.fetch_original(key) == {:error, :too_large}
      assert heads(key) == [:head]
      assert gets(key) == []
    end

    test "an attachment over the AI's cap is refused from its HEAD", %{guest: u} do
      key = key_for(u)
      S3Stub.put(key, jpeg(4_600_000))

      assert {:error, "file too large (max 4MB)"} = Uploads.fetch_attachment(url(key), "image")
      assert gets(key) == []
    end

    test "a read that fits asks for a bounded Range, never the whole object", %{guest: u} do
      key = key_for(u)
      S3Stub.put(key, jpeg(50_000))

      assert {:ok, %{bytes: bytes, media_type: "image/jpeg"}} = Uploads.fetch_attachment(url(key), "image")
      assert byte_size(bytes) == 50_000
      assert gets(key) == ["bytes=0-4500000"]
    end

    test "the proxy streams a large object in chunks, private and nosniff", %{guest: u} do
      key = key_for(u, "scan.pdf")
      body = :crypto.strong_rand_bytes(5_000_000)
      S3Stub.put(key, body, "application/pdf")

      conn = get(build_conn(), "/files/" <> key)

      assert conn.status == 200
      assert conn.resp_body == body
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "cache-control") == ["private, max-age=86400"]
      assert gets(key) == ["bytes=0-1999999", "bytes=2000000-3999999", "bytes=4000000-4999999"]
    end

    test "memory_add refuses a picture that never landed, or is not a picture", %{owner: owner, guest: guest} do
      build = drop_event(owner)
      missing = key_for(guest)

      assert {:error, %{message: "That photo didn't finish uploading – try adding it again."}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => url(missing)}, socket(build, guest)))

      html = key_for(guest)
      S3Stub.put(html, "<html>", "text/html")

      assert {:error, %{message: "That file isn't a photo."}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => url(html)}, socket(build, guest)))

      assert Enum.sort(Enum.map(funnel_build("upload_refused", build.id), & &1["reason"])) == ["bad_type", "not_uploaded"]
    end
  end

  # ====================================================================
  describe "taking a photo down takes the file down" do
    test "the key 404s at once, its thumbnail too, and the file is scheduled", %{owner: owner, guest: guest} do
      build = drop_event(owner)
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))
      add_drop_row(build, guest, "p1", key)

      assert get(build_conn(), "/files/" <> key).status == 200

      assert {:ok, _} = reply(BuildChannel.handle_in("memory_remove", %{"id" => "p1"}, socket(build, guest)))

      assert Uploads.serve(key) == {:error, :removed}
      conn = get(build_conn(), "/files/" <> key)
      assert conn.status == 404
      assert get(build_conn(), "/files/" <> Uploads.thumb_key(key)).status == 404
      assert get(build_conn(), "/files/" <> key <> "?w=640").status == 404

      assert %Removal{reason: "memory_removed", blocks_serving: true, deleted_at: nil} = Repo.get_by(Removal, key: key)
      assert [%{"reason" => "memory_removed", "count" => 1}] = funnel_build("upload_delete_scheduled", build.id)
      assert Repo.exists?(from f in "funnel_events", where: f.event == "upload_removed_served")
    end

    test "a refused removal marks nothing", %{owner: owner, guest: guest} do
      other = user("other")
      build = drop_event(owner)
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))
      add_drop_row(build, guest, "p2", key)

      BuildChannel.handle_in("memory_remove", %{"id" => "p2"}, socket(build, other))

      refute Repo.get_by(Removal, key: key)
      assert Uploads.serve(key) |> elem(0) == :ok
    end

    test "undo lifts the mark and the picture serves again", %{guest: guest} do
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))

      assert Uploads.mark_removed([url(key)]) == 1
      assert Uploads.serve(key) == {:error, :removed}

      assert Uploads.unmark_removed(Uploads.keys_in([%{"image_url" => url(key) <> "?w=640"}])) == 1
      assert {:ok, _, "image/jpeg"} = Uploads.serve(key)
    end

    test "after the grace an unreferenced file and its thumbnail are deleted", %{owner: owner, guest: guest} do
      build = drop_event(owner)
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))
      S3Stub.put(Uploads.thumb_key(key), "webp", "image/webp")
      add_drop_row(build, guest, "p3", key)

      {:ok, _} = reply(BuildChannel.handle_in("memory_remove", %{"id" => "p3"}, socket(build, guest)))

      # Not yet due: nothing is touched.
      UploadReclaimer.perform(%Oban.Job{})
      assert S3Stub.exists?(key)

      due(key)
      UploadReclaimer.perform(%Oban.Job{})

      refute S3Stub.exists?(key)
      refute S3Stub.exists?(Uploads.thumb_key(key))
      assert %Removal{deleted_at: %DateTime{}} = Repo.get_by(Removal, key: key)
      assert [%{"reason" => "memory_removed"}] = funnel_build("upload_file_deleted", build.id)
    end

    test "a key another event still shows is kept, and serves again", %{owner: owner, guest: guest} do
      build = drop_event(owner)
      elsewhere = drop_event(owner)
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))
      add_drop_row(build, guest, "p4", key)
      add_drop_row(elsewhere, guest, "p4-copy", key)

      {:ok, _} = reply(BuildChannel.handle_in("memory_remove", %{"id" => "p4"}, socket(build, guest)))
      due(key)
      UploadReclaimer.perform(%Oban.Job{})

      assert S3Stub.exists?(key)
      refute Repo.get_by(Removal, key: key)
      assert {:ok, _, _} = Uploads.serve(key)
    end

    test "a reported photo is kept as evidence, still unserved", %{guest: guest} do
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))

      {:ok, _} =
        %Autogenesis.Moderation.ContentReport{}
        |> Autogenesis.Moderation.ContentReport.changeset(%{kind: "photo", target_url: url(key), reporter_id: guest.id})
        |> Repo.insert()
      Uploads.mark_removed([key])
      due(key)
      UploadReclaimer.perform(%Oban.Job{})

      assert S3Stub.exists?(key)
      assert %Removal{blocks_serving: true, deleted_at: nil} = Repo.get_by(Removal, key: key)
      assert Uploads.serve(key) == {:error, :removed}
    end

    test "a hidden photo keeps its file", %{owner: owner, guest: guest} do
      build = drop_event(owner)
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))
      add_drop_row(build, guest, "p5", key)

      BuildChannel.handle_in("hide_memory", %{"media_ref" => "p5"}, socket(build, owner))

      refute Repo.get_by(Removal, key: key)
      assert {:ok, _, _} = Uploads.serve(key)
    end
  end

  # ====================================================================
  describe "deleting an event" do
    test "schedules its files without blanking them, and the reclaimer deletes them", %{owner: owner, guest: guest} do
      build = drop_event(owner)
      key = key_for(guest)
      S3Stub.put(key, jpeg(1_000))
      add_drop_row(build, guest, "e1", key)

      assert {:ok, _} = Sandbox.delete_build(build)

      assert %Removal{reason: "event_deleted", blocks_serving: false} = Repo.get_by(Removal, key: key)
      assert {:ok, _, _} = Uploads.serve(key)

      due(key)
      UploadReclaimer.perform(%Oban.Job{})
      refute S3Stub.exists?(key)
      assert Uploads.serve(key) == {:error, :removed}
    end
  end

  describe "what still uses a key, asked for a whole batch at once" do
    test "the batch's answer is each key's own answer, in every place", %{owner: owner, guest: guest} do
      [in_page, in_cover, in_state, in_row, reported, unused] = for _ <- 1..6, do: key_for(guest)
      thumb_of_page = Uploads.thumb_key(in_page)

      {:ok, page} =
        Sandbox.create_build(%{
          prompt: "p",
          raw_code: ~s({"screens":{"home":{"type":"Page","children":[{"type":"Image","src":"#{url(in_page)}"}]}},"state":{}}),
          owner_id: owner.id,
          title: "Pictures"
        })

      page |> Ecto.Changeset.change(%{cover_image: url(in_cover)}) |> Repo.update!()
      Autogenesis.Builds.StateServer.update(page.id, fn _ -> {%{"hero" => url(in_state)}, %{"hero" => url(in_state)}} end)
      add_drop_row(drop_event(owner), guest, "b1", in_row)

      {:ok, _} =
        %Autogenesis.Moderation.ContentReport{}
        |> Autogenesis.Moderation.ContentReport.changeset(%{kind: "photo", target_url: url(reported), reporter_id: guest.id})
        |> Repo.insert()

      keys = [in_page, in_cover, in_state, in_row, reported, unused, thumb_of_page, "prompt-uploads/legacy-no-id.jpg"]
      batch = Uploads.references(keys)

      assert batch == Map.new(keys, &{&1, Uploads.reference(&1)})
      assert batch[in_page] == :live
      assert batch[thumb_of_page] == :live
      assert batch[in_cover] == :live
      assert batch[in_state] == :live
      assert batch[in_row] == :live
      assert batch[reported] == :evidence
      assert batch[unused] == :none
    end
  end

  defp due(key) do
    past = DateTime.utc_now() |> DateTime.add(-1, :second) |> DateTime.truncate(:second)
    Repo.update_all(from(r in Removal, where: r.key == ^key), set: [delete_after: past])
  end
end
