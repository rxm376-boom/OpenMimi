defmodule AutogenesisWeb.Walks3740ChannelTest do
  @moduledoc """
  WALKS-37-40-PLAN (Oct 7 2026), through the real channel: rows changed in
  Make it yours wait for Save and land row by row – a guest's write in
  between survives (§1); a seat taken for a party holds the whole party
  (§2); and the person an event is a surprise for meets a closed door (§5).
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Rsvps, Sandbox, Surprise}
  alias Autogenesis.Builds.{Draft, StateServer}
  alias AutogenesisWeb.BuildChannel.Writes

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    %{owner: user("host")}
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(prefix) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{prefix}-#{unique()}@example.com"})
    u
  end

  defp event(owner, ast) do
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "The Night"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    build
  end

  defp host(build, owner) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp guest(build, name) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    assert_reply push(socket, "set_participant", %{"name" => name}), :ok, _, 2_000
    socket
  end

  defp state(build), do: Writes.read_app_state(build.id, "internal") || %{}

  defp nid(build, type) do
    build.id |> Sandbox.get_build!() |> Map.get(:raw_code) |> Jason.decode!() |> find(type) |> Map.fetch!("nid")
  end

  defp find(%{"type" => t} = n, t), do: n
  defp find(m, t) when is_map(m), do: Enum.find_value(Map.values(m), &find(&1, t))
  defp find(l, t) when is_list(l), do: Enum.find_value(l, &find(&1, t))
  defp find(_, _), do: nil

  describe "rows in Make it yours (§1)" do
    @list %{
      "initial_screen" => "home",
      "state" => %{
        "items" => [
          %{"id" => "r1", "label" => "Chairs", "done" => false},
          %{"id" => "r2", "label" => "Ice", "done" => false},
          %{"id" => "r3", "label" => "Cups", "done" => false}
        ]
      },
      "actions" => %{},
      "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Checklist", "nid" => "chk-1", "data_source" => "$state.items"}]}}
    }

    test "an add, a change and a remove wait for Save, and a guest's tick in between survives", %{owner: owner} do
      b = event(owner, @list)
      socket = host(b, owner)
      assert_reply push(socket, "draft_start", %{}), :ok, _, 2_000
      checklist = nid(b, "Checklist")

      assert_reply push(socket, "host_list_op", %{"nid" => checklist, "op" => "add", "fields" => %{"label" => "Napkins"}}), :ok, %{staged: true}, 2_000
      assert_reply push(socket, "host_list_op", %{"nid" => checklist, "op" => "update", "id" => "r1", "fields" => %{"label" => "Folding chairs"}}), :ok, _, 2_000
      assert_reply push(socket, "host_list_op", %{"nid" => checklist, "op" => "remove", "id" => "r3"}), :ok, _, 2_000

      # Nothing went live: guests still see the three rows as they were.
      live = state(b)["items"] || @list["state"]["items"]
      assert Enum.map(live, & &1["label"]) == ["Chairs", "Ice", "Cups"]
      assert length(Draft.list_ops(Draft.get(b.id))) == 3

      # A guest ticks the chairs and the ice meanwhile – the chairs being the
      # row the host renamed.
      {:ok, _} =
        StateServer.update_on(b.id, "internal", fn stored ->
          base = if map_size(stored) > 0, do: stored, else: @list["state"]
          ns = Map.update!(base, "items", fn rows -> Enum.map(rows, &if(&1["id"] in ["r1", "r2"], do: Map.put(&1, "done", true), else: &1)) end)
          {ns, :ok}
        end)

      assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}, 5_000

      rows = state(b)["items"]
      assert Enum.map(rows, & &1["label"]) == ["Folding chairs", "Ice", "Napkins"]
      assert Enum.find(rows, &(&1["id"] == "r1"))["done"] == true, "the host's rename threw away the guest's tick"
      assert Enum.find(rows, &(&1["id"] == "r2"))["done"] == true
      assert Draft.list_ops(Draft.get(b.id)) == []
    end

    test "Discard drops the staged rows", %{owner: owner} do
      b = event(owner, @list)
      socket = host(b, owner)
      assert_reply push(socket, "draft_start", %{}), :ok, _, 2_000

      assert_reply push(socket, "host_list_op", %{"nid" => nid(b, "Checklist"), "op" => "add", "fields" => %{"label" => "Napkins"}}), :ok, _, 2_000
      assert_reply push(socket, "discard_draft", %{}), :ok, _, 2_000

      assert Enum.map(state(b)["items"] || @list["state"]["items"], & &1["label"]) == ["Chairs", "Ice", "Cups"]
    end
  end

  describe "a seat for every head (§2)" do
    @dinner %{
      "initial_screen" => "home",
      "claims" => %{
        "source" => "tables",
        "item" => "name",
        "needed" => "seats",
        "via" => %{"source" => "seats", "key" => "table_id", "who" => "name", "who_key" => "user_id", "qty" => "party"}
      },
      "state" => %{
        "tables" => [%{"id" => "t1", "name" => "Table 1", "seats" => 4}],
        "seats" => [%{"id" => "s0", "table_id" => "t1", "name" => "Ana", "user_id" => "ana", "party" => 1}]
      },
      "actions" => %{
        "take_seat" => %{
          "type" => "array_push",
          "open_to" => "everyone",
          "target" => "seats",
          "value_source" => %{
            "id" => "$generate_id",
            "table_id" => "$action_payload.table_id",
            "name" => "$context.caller_name",
            "user_id" => "$context.caller_id",
            "party" => "$context.caller_party"
          }
        }
      },
      "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}}
    }

    test "Marta +1 takes two chairs; a party of three is refused where only one is left", %{owner: owner} do
      b = event(owner, @dinner)
      marta = guest(b, "Marta")
      {:ok, _} = Rsvps.set(b.id, marta.assigns.guest_id, %{"status" => "going", "plus_ones" => 1})

      assert_reply push(marta, "dispatch_action", %{"action_id" => "take_seat", "payload" => %{"table_id" => "t1"}, "local_state" => %{}}), _, _, 5_000
      mine = Enum.find(state(b)["seats"], &(&1["user_id"] == marta.assigns.guest_id))
      assert mine["party"] == 2

      # Three of four are taken now (Ana, Marta and Joe). A family of three
      # does not fit – the old count let them in as one, and seated six.
      fam = guest(b, "The Lees")
      {:ok, _} = Rsvps.set(b.id, fam.assigns.guest_id, %{"status" => "going", "plus_ones" => 2})
      assert_reply push(fam, "dispatch_action", %{"action_id" => "take_seat", "payload" => %{"table_id" => "t1"}, "local_state" => %{}}), _, _, 5_000
      refute Enum.any?(state(b)["seats"], &(&1["user_id"] == fam.assigns.guest_id))
    end
  end

  describe "a surprise (§5)" do
    @page %{"initial_screen" => "home", "state" => %{}, "actions" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => []}}}

    test "a host sets it at once; the person it's for meets a closed door, by account or by naming themselves", %{owner: owner} do
      b = event(owner, @page)
      elena = user("elena")
      socket = host(b, owner)

      assert_reply push(socket, "set_surprise", %{"name" => "Elena", "email" => elena.email}), :ok, %{"surprise" => %{"name" => "Elena"}, "already_on" => false}, 2_000
      assert_reply push(socket, "get_surprise", %{}), :ok, %{"surprise" => %{"email" => email}}, 2_000
      assert email == String.downcase(elena.email)

      # Signed in as Elena: the plain closed door, never the event.
      assert {:error, %{reason: "removed", message: "This event is private."}} =
               AutogenesisWeb.UserSocket
               |> socket("user_socket:#{elena.id}", %{user_id: elena.id})
               |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{b.id}", %{"share_token" => b.share_token})

      # Somebody else on the link is in, and naming yourself with her address
      # closes the page with the same line.
      {:ok, g} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      {:ok, _, g} = subscribe_and_join(g, "build:#{b.id}", %{"share_token" => b.share_token})
      ref = push(g, "set_participant", %{"name" => "E", "email" => elena.email})
      assert_reply ref, :error, %{"message" => "This event is private."}, 2_000
      assert Autogenesis.Participants.get(b.id, g.assigns.guest_id) == nil

      # Taken off, the door opens again.
      assert_reply push(socket, "set_surprise", %{"name" => ""}), :ok, %{"surprise" => nil}, 2_000
      assert Surprise.get(b.id) == nil
    end

    test "only a host may set it", %{owner: owner} do
      b = event(owner, @page)
      g = guest(b, "Pat")
      assert_reply push(g, "set_surprise", %{"name" => "Elena"}), :error, %{"code" => "forbidden"}, 2_000
    end
  end
end
