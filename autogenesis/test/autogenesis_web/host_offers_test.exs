defmodule AutogenesisWeb.HostOffersTest do
  @moduledoc """
  UX-AUDIT-5 M5 – HAND THIS EVENT ON. The owner offers the event to a
  co-host; the co-host says yes inside the event and it is theirs: the owner
  moves, the old owner stays on as a co-host or leaves (their choice), what
  the old owner handed to Mimi switches off, and every link already sent still
  opens the event. Only the owner offers, only to a co-host, one offer at a
  time; the owner can withdraw it and it lapses.

  Real sockets against the real channel, in :auto mode like the other channel
  suites.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Addresses, HostOffers, Repo, Sandbox}
  alias Autogenesis.Notifications.Delivery
  alias AutogenesisWeb.BuildChannel

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner", "Olive Owner")
    cohost = user("cohost", "Maya Cohost")
    guest = user("guest", "Gus Guest")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "book club", raw_code: @ast, owner_id: owner.id, title: "Book Club"})

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    :ok = Sandbox.add_member(build, guest.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{owner: owner, cohost: cohost, guest: guest, build: Sandbox.get_build!(build.id)}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag, name) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "handon-#{tag}-#{stamp()}@example.com"})
    u |> Ecto.Changeset.change(signature_name: name) |> Repo.update!()
  end

  defp build_socket(user, build) do
    {:ok, reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    {reply, socket}
  end

  defp funnel(build, event) do
    Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props)
  end

  defp delivered(user_id, build_id, kind) do
    from(d in Delivery,
      where: d.user_id == ^user_id and d.build_id == ^build_id,
      where: fragment("(?->>'kind') = ?", d.data, ^kind)
    )
    |> Repo.all()
  end

  defp collaborator(build_id, user_id) do
    Repo.one(from c in Sandbox.Collaborator, where: c.build_id == ^build_id and c.user_id == ^user_id)
  end

  defp path_of(url), do: url |> URI.parse() |> Map.get(:path) |> String.split("/", trim: true)

  # Everything the old owner can hand to Mimi, on.
  defp hand_everything_to_mimi(build) do
    {:ok, _} =
      Autogenesis.Manager.set(build, %{
        "act" => %{"on" => true, "alerts" => true, "announce" => true, "screen" => true},
        "shape" => %{"on" => true},
        "cohosts" => true
      })

    {:ok, _} = Autogenesis.Care.set(build, %{"weather" => true, "coverage" => true})
    {:ok, _} = Autogenesis.Words.set(build, "ask.last", "Coming to book club?")

    settings = Autogenesis.Manager.settings_for(build)
    # The premise: every switch the reset is about really is on first.
    assert settings["act"]["on"] and settings["act"]["alerts"] and settings["shape"]["on"] and settings["cohosts"]
    assert settings["act"]["weather"] and settings["act"]["coverage"]
  end

  describe "offer and accept" do
    test "the co-host says yes: the event is theirs, the old owner co-hosts, Mimi's jobs are off, old links still open it",
         %{owner: owner, cohost: cohost, build: build} do
      hand_everything_to_mimi(build)
      [old_handle, old_path] = path_of(Addresses.url_for(Sandbox.get_build!(build.id)))
      assert Addresses.resolve(old_handle, old_path).id == build.id

      {_, owner_socket} = build_socket(owner, build)
      {_, cohost_socket} = build_socket(cohost, build)

      assert_reply push(owner_socket, "offer_host", %{"user_id" => to_string(cohost.id)}), :ok, %{"host_offer" => view}
      assert view["to_id"] == cohost.id and view["to_name"] == "Maya Cohost" and view["then"] == "cohost"
      assert view["for_you"] == false

      # The co-host is told once, in-app and push, and it opens the event.
      assert [%{data: %{"kind" => "host_offer", "open" => "event"}} = d] = delivered(cohost.id, build.id, "host_offer")
      refute d.data |> inspect() =~ "http"
      assert_push "host_offer_changed", %{"host_offer" => %{"for_you" => true, "from_name" => "Olive Owner"}}

      assert_reply push(cohost_socket, "answer_host_offer", %{"accept" => true}), :ok, %{"accepted" => true}

      fresh = Sandbox.get_build!(build.id)
      assert fresh.owner_id == cohost.id
      # The new owner is not also a collaborator; the old one is a co-host.
      assert collaborator(build.id, cohost.id) == nil
      assert %{cohost: true} = collaborator(build.id, owner.id)
      assert Sandbox.host?(fresh, owner.id)

      # The two whose role changed are told to reopen.
      assert_push "host_changed", %{"role" => "owner"}
      assert_push "host_changed", %{"role" => "cohost"}

      # The old owner's consent does not carry over.
      settings = Autogenesis.Manager.settings_for(fresh)
      refute settings["act"]["on"]
      refute settings["act"]["alerts"]
      refute settings["shape"]["on"]
      refute settings["cohosts"]
      refute settings["act"]["weather"]
      refute settings["act"]["coverage"]
      # …but the approved words stay, so switching back on is a tap.
      assert Autogenesis.Words.host_texts(build.id)["ask.last"] == "Coming to book club?"

      # The old link opens the same event; the address today is the new host's.
      assert Addresses.resolve(old_handle, old_path).id == build.id
      [new_handle, new_path] = path_of(Addresses.url_for(Sandbox.get_build!(build.id)))
      assert new_handle == Addresses.handle_for(cohost.id)
      refute new_handle == old_handle
      assert Addresses.resolve(new_handle, new_path).id == build.id

      # The old owner hears it; the offer is gone; telemetry says what happened.
      assert [_] = delivered(owner.id, build.id, "host_changed")
      assert HostOffers.pending(fresh) == nil
      assert Enum.any?(funnel(build, "host_offer_offered"), &(&1["door"] == "settings" and &1["then"] == "cohost"))
      assert Enum.any?(funnel(build, "host_offer_accepted"), &(&1["then"] == "cohost" and &1["door"] == "settings"))
    end

    test "an owner who chose to leave is off the event afterwards, and their open page closes",
         %{owner: owner, cohost: cohost, build: build} do
      {_, owner_socket} = build_socket(owner, build)
      {_, cohost_socket} = build_socket(cohost, build)
      Process.unlink(owner_socket.channel_pid)
      ref = Process.monitor(owner_socket.channel_pid)

      assert_reply push(owner_socket, "offer_host", %{"user_id" => cohost.id, "then" => "leave"}), :ok, _
      assert_reply push(cohost_socket, "answer_host_offer", %{"accept" => true}), :ok, _

      fresh = Sandbox.get_build!(build.id)
      assert fresh.owner_id == cohost.id
      assert collaborator(build.id, owner.id) == nil
      refute Sandbox.host?(fresh, owner.id)

      assert_push "removed", %{"message" => "You handed this event on and left it."}
      assert_receive {:DOWN, ^ref, :process, _, :normal}
      assert Enum.any?(funnel(build, "host_offer_accepted"), &(&1["then"] == "leave"))
    end
  end

  describe "who may" do
    test "only the owner offers, only to a co-host, one offer at a time",
         %{owner: owner, cohost: cohost, guest: guest, build: build} do
      {_, owner_socket} = build_socket(owner, build)
      {_, cohost_socket} = build_socket(cohost, build)

      # A co-host cannot hand someone else's event on.
      assert_reply push(cohost_socket, "offer_host", %{"user_id" => guest.id}), :error, %{code: "forbidden"}

      # A member who is not a co-host is not somebody it can go to.
      assert_reply push(owner_socket, "offer_host", %{"user_id" => guest.id}), :error, %{code: "not_cohost", message: msg}
      assert msg =~ "make them one first"
      refute msg =~ "—"

      assert_reply push(owner_socket, "offer_host", %{"user_id" => cohost.id}), :ok, _
      assert_reply push(owner_socket, "offer_host", %{"user_id" => cohost.id}), :error, %{code: "pending"}

      # Only the co-host it went to can answer it.
      {_, guest_socket} = build_socket(guest, build)
      assert_reply push(guest_socket, "answer_host_offer", %{"accept" => true}), :error, %{code: "gone"}
      assert Sandbox.get_build!(build.id).owner_id == owner.id
      assert Enum.any?(funnel(build, "host_offer_refused"), &(&1["code"] == "not_cohost"))
    end

    test "the Settings read: the owner sees the co-hosts, nobody else does", %{owner: owner, cohost: cohost, build: build} do
      {_, owner_socket} = build_socket(owner, build)
      assert_reply push(owner_socket, "host_offer", %{}), :ok, %{"candidates" => [%{"user_id" => id, "name" => "Maya Cohost"}], "host_offer" => nil}
      assert id == cohost.id

      {_, cohost_socket} = build_socket(cohost, build)
      assert_reply push(cohost_socket, "host_offer", %{}), :ok, %{"candidates" => []}
    end
  end

  describe "withdraw, decline, lapse" do
    test "the owner withdraws it and the co-host can no longer take it", %{owner: owner, cohost: cohost, build: build} do
      {_, owner_socket} = build_socket(owner, build)
      {_, cohost_socket} = build_socket(cohost, build)

      assert_reply push(owner_socket, "offer_host", %{"user_id" => cohost.id}), :ok, _
      assert_reply push(owner_socket, "withdraw_host_offer", %{}), :ok, %{"host_offer" => nil}
      assert HostOffers.pending(Sandbox.get_build!(build.id)) == nil

      assert_reply push(cohost_socket, "answer_host_offer", %{"accept" => true}), :error, %{code: "gone"}
      assert Sandbox.get_build!(build.id).owner_id == owner.id
      assert [_] = funnel(build, "host_offer_withdrawn")
    end

    test "the co-host says no: the owner is told and nothing moves", %{owner: owner, cohost: cohost, build: build} do
      {_, owner_socket} = build_socket(owner, build)
      {_, cohost_socket} = build_socket(cohost, build)

      assert_reply push(owner_socket, "offer_host", %{"user_id" => cohost.id}), :ok, _
      assert_reply push(cohost_socket, "answer_host_offer", %{"accept" => false}), :ok, %{"accepted" => false}

      fresh = Sandbox.get_build!(build.id)
      assert fresh.owner_id == owner.id
      assert %{cohost: true} = collaborator(build.id, cohost.id)
      assert [_] = delivered(owner.id, build.id, "host_offer_declined")
      assert [_] = funnel(build, "host_offer_declined")
    end

    test "an offer past its days lapses and cannot be taken", %{owner: owner, cohost: cohost, build: build} do
      assert {:ok, _} = HostOffers.offer(build, owner.id, cohost.id, "cohost", "settings")
      offer = Sandbox.Store.get_raw(build.id, HostOffers.store_key(), nil)
      Sandbox.Store.put_quiet(build.id, HostOffers.store_key(), Map.put(offer, "expires_at", "2020-01-01T00:00:00Z"))

      assert HostOffers.pending(build) == nil
      assert HostOffers.accept(build, cohost.id) == {:error, "gone", "That offer isn't open any more."}
      assert Sandbox.get_build!(build.id).owner_id == owner.id
      assert Enum.any?(funnel(build, "host_offer_expired"), &(&1["why"] == "expired"))
    end

    test "an offer to somebody who stopped being a co-host is void", %{owner: owner, cohost: cohost, build: build} do
      assert {:ok, _} = HostOffers.offer(build, owner.id, cohost.id, "cohost", "settings")
      {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, false)

      assert HostOffers.accept(Sandbox.get_build!(build.id), cohost.id) == {:error, "gone", "That offer isn't open any more."}
      assert Sandbox.get_build!(build.id).owner_id == owner.id
    end
  end

  describe "the Ask Mimi door" do
    test "only the owner's ask becomes the card, only for a co-host, and the tap records the door",
         %{owner: owner, cohost: cohost, guest: guest, build: build} do
      ctx = %{build: build, owner?: true, today: Date.utc_today(), user_id: owner.id}
      allowed = ~w(hand_over)

      {_, [card]} = AutogenesisWeb.BuildChannel.Editing.extract_assistant_actions("[[hand_over: name=Maya]]", allowed, ctx)
      assert card["kind"] == "hand_over" and card["user_id"] == cohost.id and card["then"] == "cohost"
      assert card["confirm"]["title"] == "Hand this event to Maya Cohost?"
      assert card["confirm"]["body"] =~ "You stay on as a co-host."
      refute inspect(card) =~ "—"

      # Somebody on the list who is not a co-host is said, never drawn.
      {clean, []} = AutogenesisWeb.BuildChannel.Editing.extract_assistant_actions("Sure.\n[[hand_over: name=Gus]]", allowed, ctx)
      assert clean =~ "isn't a co-host"
      _ = guest

      # A co-host is never offered the owner's card, even if the model emits it.
      {_, []} =
        AutogenesisWeb.BuildChannel.Editing.extract_assistant_actions("[[hand_over: name=Maya]]", allowed, %{ctx | owner?: false})

      {_, owner_socket} = build_socket(owner, build)

      assert_reply push(owner_socket, "offer_host", %{"user_id" => card["user_id"], "then" => card["then"], "door" => "ask_mimi"}),
                   :ok,
                   _

      assert Enum.any?(funnel(build, "host_offer_offered"), &(&1["door"] == "ask_mimi"))
      assert Enum.any?(funnel(build, "host_card_applied"), &(&1["kind"] == "hand_over"))
    end

    test "the join tells the co-host there is an offer waiting, and nobody else", %{owner: owner, cohost: cohost, guest: guest, build: build} do
      assert {:ok, _} = HostOffers.offer(build, owner.id, cohost.id, "cohost", "settings")

      {reply, _} = build_socket(cohost, build)
      assert %{"for_you" => true, "from_name" => "Olive Owner"} = reply["host_offer"]

      {reply, _} = build_socket(guest, build)
      assert reply["host_offer"] == nil
    end
  end
end
