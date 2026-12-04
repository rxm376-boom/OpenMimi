defmodule Autogenesis.MessageEditTest do
  @moduledoc """
  EDIT (Sep 17 2026) – a sender corrects what they sent, in the event chat, in
  a direct message, and (a host) in a message sent out to the event's people.
  Nothing is sent again; the changed copy says "edited"; a report keeps the
  words as they were reported.
  """
  use ExUnit.Case

  alias Autogenesis.{BuildMessages, Messaging, Moderation, Repo, Sandbox, SentMessages}
  alias Autogenesis.Messaging.DirectMessage
  alias Autogenesis.Notifications.Delivery
  alias AutogenesisWeb.BuildChannel.ChatModeration

  import Ecto.Query

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])
  defp token(tag), do: "tok-#{tag}-#{uniq()}"

  defp user!(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "edit-#{tag}-#{uniq()}@example.com"})
    u
  end

  defp real_build! do
    owner = user!("owner")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "supper",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Supper Club"
      })

    %{build: build, owner: owner}
  end

  defp socket(build_id, assigns),
    do: %Phoenix.Socket{assigns: Map.merge(%{build_id: build_id}, assigns), transport_pid: self()}

  describe "the event chat" do
    test "only the sender edits; the words change, edited_at is set, and every open chat hears it" do
      %{build: build, owner: owner} = real_build!()
      tok = token("g")
      {:ok, _} = Autogenesis.Participants.upsert(build.id, tok, %{"name" => "Ana"})
      {:ok, m} = BuildMessages.create(build.id, {:participant, tok, "Ana"}, "see you at 7")

      # A host may remove anyone's words, never rewrite them.
      assert BuildMessages.edit(build.id, m.id, Integer.to_string(owner.id), "x") == {:error, :forbidden}
      assert BuildMessages.edit(build.id, m.id, token("other"), "x") == {:error, :forbidden}
      assert BuildMessages.edit(build.id, m.id, tok, "   ") == {:error, :empty}
      assert BuildMessages.edit(build.id, m.id, tok, "see you at 7") == {:error, :unchanged}

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")

      assert {:reply, {:ok, %{"message" => payload}}, _} =
               ChatModeration.edit_message(socket(build.id, %{guest_id: tok}), m.id, "see you at 8")

      assert payload.body == "see you at 8"
      assert payload.edited_at
      assert_receive {:message_edited, %{body: "see you at 8"}}

      [listed] = BuildMessages.list(build.id).messages
      assert listed.body == "see you at 8"
      assert listed.edited_at
    end

    test "Mimi's and the room's posts are nobody's to edit" do
      %{build: build} = real_build!()
      {:ok, m} = BuildMessages.post_as_mimi(build.id, "Doors at 7")
      assert BuildMessages.edit(build.id, m.id, BuildMessages.mimi_token(), "Doors at 8") == {:error, :forbidden}
    end

    test "a closed chat takes no correction from a guest" do
      %{build: build} = real_build!()
      tok = token("c")
      {:ok, m} = BuildMessages.create(build.id, {:participant, tok, "Bo"}, "hi")
      {:ok, _} = Sandbox.set_event_details(build.id, %{"chat_closed" => true})

      assert {:reply, {:error, %{"code" => "chat_closed"}}, _} =
               ChatModeration.edit_message(socket(build.id, %{guest_id: tok}), m.id, "hello")
    end

    test "a host deciding on a report reads the words that were reported, not the correction" do
      %{build: build} = real_build!()
      tok = token("r")
      {:ok, m} = BuildMessages.create(build.id, {:participant, tok, "Cy"}, "something rude")
      {:ok, _, :new} = Moderation.report_message(build.id, m, {:participant, token("rep")})
      {:ok, _} = BuildMessages.edit(build.id, m.id, tok, "something nice")

      [row] = Moderation.open_for_hosts(build.id)
      assert row.body == "something rude"
      assert row.edited == true
    end
  end

  describe "direct messages" do
    defp dm!(from, to, body) do
      %DirectMessage{}
      |> DirectMessage.changeset(%{"sender_id" => from, "recipient_id" => to, "body" => body})
      |> Repo.insert!()
    end

    test "only the sender edits, and both threads hear the new words" do
      a = -uniq()
      b = -uniq()
      m = dm!(a, b, "tomorow")
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_dm_#{b}")

      assert Messaging.edit_own(b, m.id, "x") == {:error, :not_found}
      assert Messaging.edit_own(a, m.id, "tomorow") == {:error, :unchanged}
      assert {:ok, %{"body" => "tomorrow", "edited_at" => at}} = Messaging.edit_own(a, m.id, "tomorrow")
      assert is_binary(at)
      assert_receive {:dm_edited, %{"body" => "tomorrow"}}
      assert [%{"body" => "tomorrow"}] = Messaging.list_thread(a, b)
    end
  end

  describe "a message a host sent out" do
    test "the send's id reaches every in-app copy, and an edit rewrites them without sending" do
      %{build: build, owner: owner} = real_build!()
      guest = user!("guest")
      :ok = Sandbox.add_member(build, guest.id, "invite")
      bid = SentMessages.new_id()

      AutogenesisWeb.BuildChannel.Writes.run_platform_notify(
        %{"type" => "notify_all", "message" => "Doors at 7", "broadcast_id" => bid, "written_by" => "mimi", "exclude_caller" => true},
        build,
        owner.id,
        "internal"
      )

      AutogenesisWeb.BuildChannel.Access.log_broadcast(build.id, owner.id, "Doors at 7", "everyone", nil, nil,
        broadcast_id: bid,
        written_by: "mimi"
      )

      [d] = Repo.all(from(x in Delivery, where: x.user_id == ^guest.id and x.build_id == ^build.id))
      assert d.data["broadcast_id"] == bid
      assert d.message =~ "Doors at 7"

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_notifications_#{guest.id}")
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_notifications_#{owner.id}")

      # Not the sender: nothing.
      assert SentMessages.edit(build.id, guest.id, bid, "Doors at 8") == {:error, :not_found}

      assert {:ok, %{"updated" => 1, "sent" => sent}} = SentMessages.edit(build.id, owner.id, bid, "Doors at 8")
      assert sent["detail"]["message"] == "Doors at 8"
      assert sent["detail"]["edited_at"]

      d = Repo.get!(Delivery, d.id)
      # The same words pipeline as a send: still Mimi's words, still stamped.
      # This was the guest's first Mimi delivery, so the copy also keeps the
      # introduction it carried (Autogenesis.MimiIntro).
      assert d.message ==
               Autogenesis.MimiIntro.attach(
                 Autogenesis.Attribution.stamp("Doors at 8", "mimi", build.id),
                 Autogenesis.MimiIntro.line(build.id)
               )
      assert d.data["edited_at"]
      assert_receive {:notification_edited, %{"message" => msg}}
      assert msg =~ "Doors at 8"

      # Nothing new was delivered: still exactly one copy for the guest.
      assert Repo.aggregate(from(x in Delivery, where: x.user_id == ^guest.id and x.build_id == ^build.id), :count) == 1
      refute_receive {:notification_delivered, _}
    end

    test "a send from before sends had ids is not editable" do
      %{build: build, owner: owner} = real_build!()
      AutogenesisWeb.BuildChannel.Access.log_broadcast(build.id, owner.id, "old", "everyone", nil, nil)
      assert SentMessages.edit(build.id, owner.id, "no-such-id", "new") == {:error, :not_found}
    end
  end
end
