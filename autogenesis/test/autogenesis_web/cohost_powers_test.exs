defmodule AutogenesisWeb.CohostPowersTest do
  @moduledoc """
  CO-HOSTS RUN THE EVENT (owner ruling, Sep 16 2026: "there is a reason they
  were invited to be cohosts"). Any host may call it off and put it back on,
  answer a join request and fix the event's words. Handing jobs to Mimi is a
  co-host's only while the owner allows co-hosts (one privilege for all of
  them, Sep 16 2026); taking one back is any host's. The owner keeps "let Mimi
  shape the page", Run it again, and who the co-hosts are.

  Real sockets against the real channels, in :auto mode like the other channel
  suites.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Notifications.Delivery
  alias AutogenesisWeb.BuildChannel

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    cohost = user("cohost")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "taco night", raw_code: @ast, owner_id: owner.id, title: "Taco Night"})

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{owner: owner, cohost: cohost, build: build}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "cohost-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp build_socket(user, build) do
    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp host_acted_for(user_id, build_id) do
    from(d in Delivery,
      where: d.user_id == ^user_id and d.build_id == ^build_id,
      where: fragment("(?->>'kind') = 'host_acted'", d.data)
    )
    |> Repo.all()
  end

  defp eventually(check, tries \\ 50) do
    cond do
      check.() -> true
      tries == 0 -> false
      true ->
        Process.sleep(40)
        eventually(check, tries - 1)
    end
  end

  # The news goes out behind the tap; let it finish before the test's
  # database goes away (the same lock Announce.send_in_background/3 takes).
  defp settle_notices(build_id) do
    Process.sleep(60)
    :global.trans({{Autogenesis.Announce, :notice}, build_id}, fn -> :ok end, [node()], :infinity)
  end

  describe "calling it off" do
    test "a co-host calls it off and puts it back on, and the owner is told who did", %{owner: owner, cohost: cohost, build: build} do
      socket = build_socket(cohost, build)

      # The host's tap returns at once (UX-AUDIT-11 L1) – the news goes out
      # behind it, and the desk says so meanwhile.
      assert_reply push(socket, "cancel_event", %{}), :ok, _, 1_000
      assert Sandbox.get_build!(build.id).cancelled_at
      # What the desk's called-off row may claim is what the notice did.
      assert eventually(fn -> Autogenesis.Announce.cancel_told(build.id) == true end)

      assert_reply push(socket, "restore_event", %{}), :ok, _, 1_000
      assert is_nil(Sandbox.get_build!(build.id).cancelled_at)

      settle_notices(build.id)
      told = host_acted_for(owner.id, build.id)
      assert length(told) == 2
      # The one who did it is not told what they just did.
      assert host_acted_for(cohost.id, build.id) == []
    end
  end

  describe "Mimi's jobs" do
    test "a co-host hands a job to Mimi only once the owner allows co-hosts, never the page",
         %{owner: owner, cohost: cohost, build: build} do
      socket = build_socket(cohost, build)

      # Off by default: the owner controls co-hosts, for all of them at once.
      ref = push(socket, "set_manager", %{"act" => %{"on" => true}})
      assert_reply ref, :error, %{code: "cohost_not_allowed"}
      ref = push(socket, "set_care", %{"weather" => true})
      assert_reply ref, :error, %{code: "cohost_not_allowed"}
      # ASKING-PLAN: WHEN Mimi asks is any host's – it moves a message, it
      # hands nothing to Mimi.
      assert_reply push(socket, "set_asking", %{"off" => ["early"]}), :ok, %{"asking" => _}
      refute Autogenesis.Manager.settings_for(build)["act"]["on"]

      # Only the owner flips the privilege.
      ref = push(socket, "set_manager", %{"cohosts" => true})
      assert_reply ref, :error, %{code: "forbidden"}
      assert_reply push(build_socket(owner, build), "set_manager", %{"cohosts" => true}), :ok, %{"manager" => %{"cohosts" => true}}

      assert_reply push(socket, "set_manager", %{"act" => %{"on" => true}}), :ok, %{"manager" => manager}
      assert manager["act"]["on"] == true
      assert_reply push(socket, "set_care", %{"weather" => true}), :ok, _

      ref = push(socket, "set_manager", %{"shape" => %{"on" => true}})
      assert_reply ref, :error, %{code: "forbidden"}
      assert Autogenesis.Manager.settings_for(build)["shape"]["on"] == false
    end

    test "a co-host can always take a job back from Mimi", %{owner: owner, cohost: cohost, build: build} do
      assert_reply push(build_socket(owner, build), "set_manager", %{"act" => %{"on" => true}}), :ok, _

      socket = build_socket(cohost, build)
      assert_reply push(socket, "set_manager", %{"act" => %{"on" => false}}), :ok, %{"manager" => manager}
      refute manager["act"]["on"]
      assert_reply push(socket, "set_care", %{"weather" => false}), :ok, _
      assert_reply push(socket, "set_asking", %{"off" => []}), :ok, _
    end
  end

  describe "guest-only buttons" do
    # The old role list exempted only the owner, so a button opened to link
    # visitors alone refused co-hosts (owner ruling, Sep 16 2026: the hosting
    # team passes every one). open_to widens and never narrows.
    test "an action opened to everyone runs for the hosting team, the guest list and the link", %{owner: owner, cohost: cohost, build: build} do
      member = user("member")
      :ok = Sandbox.add_member(build, member.id, "invite")
      open = %{"type" => "show_toast", "open_to" => "everyone"}
      closed = %{"type" => "show_toast"}
      writes = AutogenesisWeb.BuildChannel.Writes

      for who <- [owner.id, cohost.id, member.id],
          do: assert(writes.authorize_action(open, who, build, "internal") == :ok)

      link = %Phoenix.Socket{assigns: %{viewer_tier: "external"}}
      assert writes.authorize_tier(link, open) == :ok
      assert writes.authorize_tier(link, closed) == {:error, :visitor_not_allowed}
    end
  end

  describe "who can get in" do
    # Any host (owner ruling, Sep 16 2026); a plain member still can't.
    test "a co-host switches the event between invite-only and anyone with the link", %{cohost: cohost, build: build} do
      member = user("member")
      :ok = Sandbox.add_member(build, member.id, "invite")

      assert {:error, _} = Sandbox.set_visibility(build.id, "link", member.id)
      assert {:ok, %{visibility: "link"}} = Sandbox.set_visibility(build.id, "link", cohost.id)
      assert {:ok, %{visibility: "private"}} = Sandbox.set_visibility(build.id, "private", cohost.id)
    end

    test "the rail tells a co-host which events they co-host", %{cohost: cohost, build: build} do
      assert [%{cohost: true}] = Enum.filter(Sandbox.list_builds(cohost.id), &(&1.id == build.id))
    end
  end

  describe "who the co-hosts are" do
    test "a co-host cannot remove another co-host; the owner can", %{owner: owner, cohost: cohost, build: build} do
      other = user("other")
      :ok = Sandbox.add_member(build, other.id, "invite")
      {:ok, _} = Sandbox.set_cohost(build.id, other.id, true)

      ref = push(build_socket(cohost, build), "remove_member", %{"user_id" => to_string(other.id)})
      assert_reply ref, :error, %{"code" => "forbidden"}
      assert Sandbox.collaborator?(build.id, other.id)

      ref = push(build_socket(owner, build), "remove_member", %{"user_id" => to_string(other.id)})
      assert_reply ref, :ok, _
    end
  end

  describe "join requests" do
    test "reach every host, and the first answer settles all of them", %{owner: owner, cohost: cohost, build: build} do
      asker = user("asker")

      {:ok, _, asker_socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{asker.id}", %{user_id: asker.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{asker.id}", %{})

      assert_reply push(asker_socket, "request_join", %{"build_id" => build.id}), :ok, _

      requests = fn uid ->
        from(d in Delivery, where: d.user_id == ^uid and d.build_id == ^build.id and d.topic == "join_request")
        |> Repo.all()
      end

      assert [owner_copy] = requests.(owner.id)
      assert [cohost_copy] = requests.(cohost.id)

      {:ok, _, cohost_user} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{cohost.id}", %{user_id: cohost.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{cohost.id}", %{})

      ref = push(cohost_user, "respond_join_request", %{"delivery_id" => cohost_copy.id, "approve" => true})
      assert_reply ref, :ok, %{"handled" => "approved"}

      assert Sandbox.collaborator?(build.id, asker.id)
      assert Repo.get!(Delivery, owner_copy.id).data["handled"] == "approved"

      # The owner's alert was already on screen: a stale Decline hears what
      # happened instead of an error, and changes nothing.
      {:ok, _, owner_user} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{owner.id}", %{})

      ref = push(owner_user, "respond_join_request", %{"delivery_id" => owner_copy.id, "approve" => false})
      assert_reply ref, :ok, %{"handled" => "approved"}
      assert Sandbox.collaborator?(build.id, asker.id)
    end
  end

  describe "the event's words" do
    test "an EditInline's owner-only save is a host save; other owner-only actions keep their gate" do
      ast = %{
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "EditInline", "action_id" => "edit_title"}]}},
        "actions" => %{
          "edit_title" => %{"type" => "update_state", "target" => "title", "owner_only" => true},
          "wipe" => %{"type" => "update_state", "target" => "title", "owner_only" => true}
        }
      }

      gated = AutogenesisWeb.BuildChannel.Writes.word_save_gate(ast, "edit_title", ast["actions"]["edit_title"])
      assert gated["host_only"] == true
      refute Map.has_key?(gated, "owner_only")

      assert AutogenesisWeb.BuildChannel.Writes.word_save_gate(ast, "wipe", ast["actions"]["wipe"]) == ast["actions"]["wipe"]
    end
  end
end
