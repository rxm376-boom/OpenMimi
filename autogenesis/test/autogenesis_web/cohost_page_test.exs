defmodule AutogenesisWeb.CohostPageTest do
  @moduledoc """
  CO-HOSTS CHANGE THE PAGE (owner, Sep 26 2026 – UX-AUDIT-12: "cohosts are
  basically cohost because the owner trusts them with that responsibility").
  Every door onto the page takes any host – edit mode and its draft, the
  look, Mimi's page card, an automation that changes the page, and the page's
  automations themselves – while the event itself stays the owner's: its
  co-hosts, handing it over, running it again, starting over.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Writes

  @raw Jason.encode!(%{
         "initial_screen" => "home",
         "theme" => %{"accent" => "#4F46E5", "font" => "geometric", "mode" => "light"},
         "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Heading", "text" => "Dinner"}]}},
         "state" => %{"count" => 0},
         "actions" => %{}
       })

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    cohost = user("cohost")
    guest = user("guest")
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: @raw, owner_id: owner.id, title: "Dinner"})
    :ok = Sandbox.add_member(build, cohost.id, "invite")
    :ok = Sandbox.add_member(build, guest.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{owner: owner, cohost: cohost, guest: guest, build: Sandbox.get_build!(build.id)}
  end

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "cohost-page-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
    u
  end

  defp build_socket(u, build) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp user_socket(u) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{u.id}", %{})

    socket
  end

  defp page_theme(build_id), do: Sandbox.get_build!(build_id).raw_code |> Jason.decode!() |> Map.fetch!("theme")

  test "the predicate: every host edits the page, a guest does not", %{owner: owner, cohost: cohost, guest: guest, build: build} do
    assert Writes.editor?(owner.id, build)
    assert Writes.editor?(cohost.id, build)
    refute Writes.editor?(guest.id, build)
    refute Writes.editor?(nil, build)
  end

  test "a co-host opens edit mode, changes the look and saves it", %{cohost: cohost, build: build} do
    socket = build_socket(cohost, build)

    assert_reply push(socket, "draft_start", %{}), :ok, _
    assert_reply push(socket, "draft_theme", %{"theme" => %{"accent" => "#DC2626"}}), :ok, _
    # Nothing is live until saved (the save rule), for a co-host as for the owner.
    assert page_theme(build.id)["accent"] == "#4F46E5"

    assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}
    assert page_theme(build.id)["accent"] == "#DC2626"
  end

  test "a guest is still refused at edit mode's doors", %{guest: guest, build: build} do
    socket = build_socket(guest, build)
    ref = push(socket, "draft_start", %{})
    refute_reply ref, :ok, _
    assert page_theme(build.id)["accent"] == "#4F46E5"
  end

  test "the event itself stays the owner's", %{cohost: cohost, guest: guest, build: build} do
    socket = build_socket(cohost, build)
    assert_reply push(socket, "set_cohost", %{"user_id" => to_string(guest.id), "on" => true}), :error, %{code: "forbidden"}
    refute Sandbox.cohost?(build.id, guest.id)
  end

  test "Mimi offers a co-host the page card", %{cohost: cohost, build: build} do
    ctx = %{build: build, owner?: false, today: Date.utc_today(), user_id: cohost.id}
    assert %{"kind" => "edit"} = BuildChannel.Editing.card_for("edit", "add a menu", ["edit"], ctx)
  end

  test "a co-host manages the page's own automations", %{cohost: cohost, guest: guest, build: build} do
    socket = user_socket(cohost)
    ref = push(socket, "delete_automation", %{"build_id" => build.id, "kind" => "scheduled", "id" => "nope"})
    # Past the host gate: the answer is about the automation, not about who asked.
    assert_reply ref, :error, %{"code" => "not_found"}

    ref = push(user_socket(guest), "delete_automation", %{"build_id" => build.id, "kind" => "scheduled", "id" => "nope"})
    assert_reply ref, :error, %{"message" => "Only a host can change that."}
  end

  # WHAT SHOULD BE A CO-HOST'S, IS (owner, Oct 2 2026). The event's name,
  # When, Where and Who are not on the owner's list, so Make it yours' chips
  # take any host; hosting it as a team stays the owner's.
  describe "the event's facts" do
    test "a co-host renames the event through Make it yours, held for Save", %{cohost: cohost, build: build} do
      socket = build_socket(cohost, build)
      assert_reply push(socket, "draft_start", %{}), :ok, _

      assert_reply push(socket, "stage_build_facts", %{"name" => "Dinner at Rosa's"}), :ok, %{"staged" => true}
      assert Sandbox.get_build!(build.id).title == "Dinner"

      assert_reply push(socket, "publish_draft", %{}), :ok, _, 2000
      assert Sandbox.get_build!(build.id).title == "Dinner at Rosa's"
    end

    test "a co-host's chip on the account channel renames it too", %{cohost: cohost, build: build} do
      socket = user_socket(cohost)
      assert_reply push(socket, "set_build_facts", %{"build_id" => build.id, "name" => "Rosa's dinner"}), :ok, %{build: %{"role" => "cohost"}}
      assert Sandbox.get_build!(build.id).title == "Rosa's dinner"
    end

    test "a guest's is refused on both doors", %{guest: guest, build: build} do
      assert_reply push(build_socket(guest, build), "stage_build_facts", %{"name" => "Mine"}), :error, %{message: "Only the hosts can change this"}
      assert_reply push(user_socket(guest), "set_build_facts", %{"build_id" => build.id, "name" => "Mine"}), :error, _
      assert Sandbox.get_build!(build.id).title == "Dinner"
    end

    test "hosting it as a team, the event's currency and naming co-hosts stay the owner's", %{owner: owner, cohost: cohost, build: build} do
      params = %{"name" => "x", "team_id" => 7, "device_locale" => "en-GB", "cohost_emails" => ["a@b.test"]}
      assert AutogenesisWeb.UserChannel.owner_only_facts(params, build, owner.id) == params
      assert AutogenesisWeb.UserChannel.owner_only_facts(params, build, cohost.id) == %{"name" => "x"}
    end

    test "a co-host sets the day, but the time shape stays the owner's", %{owner: owner, cohost: cohost, build: build} do
      day = Date.utc_today() |> Date.add(20) |> Date.to_iso8601()
      repeat = %{"time_shape" => %{"lifecycle" => "recurring", "param" => "weekly:sat"}}

      socket = build_socket(cohost, build)
      assert_reply push(socket, "draft_start", %{}), :ok, _
      assert_reply push(socket, "stage_build_facts", repeat), :error, %{message: "Changing how often it happens is the owner's – ask them."}
      assert_reply push(socket, "stage_build_facts", %{"time_shape" => %{"lifecycle" => "dated", "param" => day}}), :ok, %{"staged" => true}

      # The owner is never refused it here.
      assert AutogenesisWeb.UserChannel.owner_only_refusal(repeat, build, owner.id) == nil
    end
  end

  test "a co-host's row edit in edit mode waits for Save, as the owner's does", %{cohost: cohost, build: build} do
    socket = build_socket(cohost, build)
    assert_reply push(socket, "draft_start", %{}), :ok, _

    rows = [%{"id" => "d1", "course" => "Mains", "name" => "Ribeye"}]
    assert_reply push(socket, "update_owner_field", %{"key" => "menu", "value" => rows}), :ok, %{draft: %{"has_changes" => true}}
    refute (Writes.read_app_state(build.id, "internal") || %{})["menu"] == rows

    assert_reply push(socket, "publish_draft", %{}), :ok, _, 2000
    assert Writes.read_app_state(build.id, "internal")["menu"] == rows
  end
end
