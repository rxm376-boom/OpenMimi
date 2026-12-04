defmodule Autogenesis.LeavingFollowupsTest do
  @moduledoc """
  FOLLOW-UPS TO PEOPLE SEARCH, LEAVING AND THE FILE LAYER (Sep 2026). Each
  test fails on the code before it:

    * the steward account that holds kept memories was written a delivery
      row by every door that tells "the hosts";
    * an invitee the host named nothing was named from the email's local
      part, shown to every other guest;
    * `memory_add` accepted any account's upload link under the prefix;
    * the cleanup job deleted a departed host's whole upload prefix, pictures
      in the page of the event they handed on included.
  """
  use ExUnit.Case, async: false

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Accounts, Collections, HostNotify, Memories, Participants, Repo, S3Stub, Sandbox, Uploads}
  alias Autogenesis.Sandbox.Collaborator
  alias Autogenesis.Workers.AccountCleanup
  alias AutogenesisWeb.BuildChannel

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    S3Stub.install()

    on_exit(fn ->
      S3Stub.uninstall()
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Accounts.register_user(%{email: "follow-#{tag}-#{unique()}@example.com"})
    u
  end

  defp key_for(u, name \\ "photo.jpg"), do: "prompt-uploads/#{u.id}/#{Ecto.UUID.generate()}-#{name}"
  defp url(key), do: Uploads.file_url(key)
  defp jpeg(size), do: <<0xFF, 0xD8, 0xFF, 0xE0>> <> :binary.copy(<<7>>, size - 4)

  defp raw(children \\ []) do
    Jason.encode!(%{
      "initial_screen" => "home",
      "screens" => %{"home" => %{"type" => "Page", "children" => children}},
      "state" => %{}
    })
  end

  defp drop_event(owner, children \\ []) do
    {:ok, build} = Sandbox.create_build(%{prompt: "A housewarming", raw_code: raw(children), owner_id: owner.id, title: "Housewarming"})
    {:ok, _} = Sandbox.set_event_details(build.id, %{"archetype" => "gathering"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-2) |> Date.to_iso8601())
    Sandbox.get_build!(build.id)
  end

  defp socket(build, user), do: %Phoenix.Socket{assigns: %{user_id: user && user.id, build_id: build.id}}
  defp reply({:reply, {status, body}, _socket}), do: {status, body}
  defp heads(key), do: for({:head, ^key, _} <- S3Stub.log(), do: :head)

  defp funnel_build(event, build_id),
    do: Repo.all(from f in "funnel_events", where: f.event == ^event and f.build_id == ^build_id, select: f.props)

  # ====================================================================
  describe "the steward's bell" do
    test "nothing addressed to the steward is written, and the drop is counted" do
      steward = Accounts.steward!()
      host = user("host")
      party = drop_event(host)
      line = "Three people are coming – #{unique()}"

      HostNotify.user(steward.id, party, line, %{"kind" => "concerns"})
      Autogenesis.Notifications.log_automation(party.id, steward.id, line)
      Autogenesis.Notifications.reach_out(steward.id, %{category: "event", title: "Housewarming", body: line, build_id: party.id})

      refute Repo.exists?(
               from d in Autogenesis.Notifications.Delivery, where: d.user_id == ^steward.id and d.message == ^line
             )

      doors = party.id |> then(&funnel_build("notification_suppressed", &1)) |> Enum.map(& &1["door"]) |> Enum.sort()
      assert doors == ["deliver", "deliver", "reach_out"]

      # Everybody else still hears it.
      HostNotify.user(host.id, party, line, %{"kind" => "concerns"})
      assert Repo.exists?(from d in Autogenesis.Notifications.Delivery, where: d.user_id == ^host.id and d.message == ^line)
    end

    test "the sweeps skip an event the steward holds" do
      steward = Accounts.steward!()
      kept = drop_event(steward)
      hosted = drop_event(user("host"))

      ids =
        from(b in Sandbox.Build, where: b.id in ^[kept.id, hosted.id], select: b.id)
        |> Autogenesis.Workers.LifecycleSweeper.unhosted_out(steward.id)
        |> Repo.all()

      assert ids == [hosted.id]
    end
  end

  # ====================================================================
  describe "an invitee the host named nothing" do
    test "is a Guest, never a name made from their address" do
      party = drop_event(user("host"))

      {:ok, bare} = Participants.invite_by_email(party.id, "rafael.molina#{System.unique_integer([:positive])}@example.com")
      assert bare.name == "Guest"

      {:ok, blank} = Participants.invite_by_email(party.id, "sam.o#{System.unique_integer([:positive])}@example.com", "   ")
      assert blank.name == "Guest"

      {:ok, named} = Participants.invite_by_email(party.id, "ana.b#{System.unique_integer([:positive])}@example.com", " Ana ")
      assert named.name == "Ana"
    end
  end

  # ====================================================================
  describe "memory_add takes only your own upload" do
    setup do
      Application.put_env(:autogenesis, :screening_sync, true)
      Application.put_env(:autogenesis, :screening_judge, fn _, _, _ ->
        {:ok, %{"okay" => true, "alt" => "Friends at the housewarming"}}
      end)

      on_exit(fn ->
        Application.delete_env(:autogenesis, :screening_judge)
        Application.delete_env(:autogenesis, :screening_sync)
      end)
    end

    test "another account's link is refused before anything is asked of storage" do
      host = user("host")
      guest = user("guest")
      stranger = user("stranger")
      party = drop_event(host)
      theirs = key_for(stranger)
      S3Stub.put(theirs, jpeg(1_000))

      assert {:error, %{code: "upload_refused", reason: "not_yours"}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => url(theirs)}, socket(party, guest)))

      assert heads(theirs) == []
      refute Repo.exists?(from r in "collection_records", where: r.build_id == ^party.id)
      assert [%{"reason" => "not_yours", "door" => "memory_add"}] = funnel_build("upload_refused", party.id)
    end

    test "a host may add a picture the event already shows; a guest may not" do
      host = user("host")
      guest = user("guest")
      designer = user("designer")
      page_key = key_for(designer)
      S3Stub.put(page_key, jpeg(1_000))
      party = drop_event(host, [%{"type" => "Image", "props" => %{"src" => url(page_key)}}])

      assert {:error, %{reason: "not_yours"}} =
               reply(BuildChannel.handle_in("memory_add", %{"url" => url(page_key)}, socket(party, guest)))

      assert {:ok, _} = reply(BuildChannel.handle_in("memory_add", %{"url" => url(page_key)}, socket(party, host)))
      assert Autogenesis.Screening.alts(party.id)[page_key] == "Friends at the housewarming"
    end

    test "your own upload still goes in" do
      host = user("host")
      guest = user("guest")
      party = drop_event(host)
      mine = key_for(guest)
      S3Stub.put(mine, jpeg(1_000))

      assert {:ok, _} = reply(BuildChannel.handle_in("memory_add", %{"url" => url(mine)}, socket(party, guest)))
      assert Autogenesis.Screening.alts(party.id)[mine] == "Friends at the housewarming"
    end
  end

  # ====================================================================
  describe "a departed host's files" do
    test "the page of the event they handed on keeps its pictures; their drop photos and the rest go" do
      host = user("host")
      cohost = user("cohost")

      page_key = key_for(host, "banner.jpg")
      drop_key = key_for(host, "drop.jpg")
      stray_key = key_for(host, "prompt.jpg")

      for k <- [page_key, drop_key, stray_key], do: S3Stub.put(k, jpeg(1_000))
      S3Stub.put(Uploads.thumb_key(page_key), "webp", "image/webp")
      S3Stub.put(Uploads.thumb_key(drop_key), "webp", "image/webp")

      party = drop_event(host, [%{"type" => "Image", "props" => %{"src" => url(page_key)}}])
      %Collaborator{} |> Collaborator.changeset(%{build_id: party.id, user_id: cohost.id, cohost: true}) |> Repo.insert!()

      :ok =
        Collections.insert(party.id, Memories.platform_source(), %{
          "id" => "drop-#{unique()}",
          "image_url" => url(drop_key),
          "created_by" => host.id
        })

      assert {:ok, _} = Accounts.delete_user_account(host)
      assert Sandbox.get_build(party.id).owner_id == cohost.id

      job =
        from(j in Oban.Job, where: j.worker == "Autogenesis.Workers.AccountCleanup")
        |> Repo.all()
        |> Enum.find(&(&1.args["user_id"] == host.id))

      assert party.id in job.args["page_build_ids"]
      assert drop_key in job.args["media_keys"]

      assert :ok = AccountCleanup.perform(%{job | attempt: 1})

      assert S3Stub.exists?(page_key)
      assert S3Stub.exists?(Uploads.thumb_key(page_key))
      refute S3Stub.exists?(drop_key)
      refute S3Stub.exists?(Uploads.thumb_key(drop_key))
      refute S3Stub.exists?(stray_key)

      [props | _] =
        Repo.all(
          from f in "funnel_events",
            where: f.event == "account_cleanup_finished",
            order_by: [desc: f.at],
            limit: 1,
            select: f.props
        )

      assert props["kept_for_events"] == 1
      assert props["kept_keys"] == 1
      assert props["result"] == "ok"
    end
  end
end
