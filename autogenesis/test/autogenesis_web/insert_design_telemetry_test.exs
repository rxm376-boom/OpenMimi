defmodule AutogenesisWeb.InsertDesignTelemetryTest do
  @moduledoc """
  READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026), through the
  channel the app uses: a host adds a design by its own template id, the add
  is counted with the part and the look they picked, and a second bring list
  is refused whichever look it comes in.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Accounts, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Accounts.register_user(%{email: "designs-#{unique}@example.com"})

    page = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: page, owner_id: owner.id, title: "Dinner"})

    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    %{socket: socket, build: build}
  end

  defp add(socket, id) do
    ref = push(socket, "draft_node_op", %{"op" => "insert", "path" => ["screens", "home", "children", 1], "type" => id})
    assert_reply ref, status, reply, 2_000
    {status, reply}
  end

  defp counted(build_id) do
    Repo.all(from f in "funnel_events", where: f.event == "block_added" and f.build_id == ^build_id, select: f.props)
  end

  test "an add is counted with the part and the look", %{socket: socket, build: build} do
    assert {:ok, %{ast: ast}} = add(socket, "hero.photo")
    assert Enum.at(ast["screens"]["home"]["children"], 1)["type"] == "Flex"

    assert {:ok, _} = add(socket, "text")

    props = counted(build.id)
    # …and the page it went on (COMPONENT-CONTRACT-PLAN §9): "home" is Plans.
    assert %{"part" => "hero", "design" => "hero.photo", "page" => "before"} in props
    assert %{"part" => "text", "design" => "text", "page" => "before"} in props
  end

  # DAYS-AND-SLOTS-PLAN §B7 (Sep 29 2026): a second bring list JOINS the
  # page's lists (shifts and a potluck) – it used to be refused.
  test "a second bring list is its own list, and the palette keeps offering one", %{socket: socket, build: build} do
    assert {:ok, %{ast: ast}} = add(socket, "bring_list.progress")
    assert %{"source" => _} = ast["claims"]

    assert {:ok, %{ast: two}} = add(socket, "bring_list")
    assert [_, _] = two["claims"]

    ref = push(socket, "list_insert_templates", %{})
    assert_reply ref, :ok, %{templates: templates}
    assert Enum.any?(templates, &(&1["id"] == "bring_list"))
    assert Enum.any?(templates, &(&1["id"] == "poll" and length(&1["designs"]) == 3))

    assert %{"part" => "bring_list", "design" => "bring_list.progress", "page" => "before"} in counted(build.id)

    lists =
      Repo.all(from f in "funnel_events", where: f.event == "claims_list_added" and f.build_id == ^build.id, select: f.props)

    assert lists == [%{"lists" => 2}]
  end

  # COMPONENT-CONTRACT-PLAN §3b: several votes on one event. A second poll
  # lands beside the first, and the funnel says a page now carries two.
  test "a second poll is its own vote, counted as one", %{socket: socket, build: build} do
    assert {:ok, _} = add(socket, "poll")
    assert {:ok, %{ast: ast}} = add(socket, "poll.chips")
    assert [_, _] = ast["poll"]

    votes =
      Repo.all(from f in "funnel_events", where: f.event == "vote_added" and f.build_id == ^build.id, select: f.props)

    assert %{"door" => "host", "votes" => 1, "settles" => ""} in votes
    assert %{"door" => "host", "votes" => 2, "settles" => ""} in votes
  end

  # §9: a part's look and slots changed by Mimi reach the same funnel names
  # the host's door fires, with the door that did it.
  test "Mimi changing a part's look and filling a slot is counted with its door", %{build: build} do
    page = fn next_up -> %{"screens" => %{"home" => %{"type" => "Page", "children" => [Map.put(next_up, "nid", "n_next")]}}} end
    before = page.(%{"type" => "NextUp"})
    after_ast = page.(%{"type" => "NextUp", "preset" => "banner", "slots" => %{"footer" => [%{"type" => "Text", "content" => "Bring a chair"}]}})

    :ok = Autogenesis.PartLooks.track_changes(build.id, build.owner_id, Jason.encode!(before), Jason.encode!(after_ast), "mimi")

    rows = fn event -> Repo.all(from f in "funnel_events", where: f.event == ^event and f.build_id == ^build.id, select: f.props) end
    assert rows.("part_preset_set") == [%{"part" => "NextUp", "preset" => "banner", "door" => "mimi"}]
    assert rows.("part_slot_filled") == [%{"part" => "NextUp", "slot" => "footer", "block" => "Text", "door" => "mimi"}]

    # Nothing changed, nothing counted.
    :ok = Autogenesis.PartLooks.track_changes(build.id, build.owner_id, after_ast, after_ast, "mimi")
    assert length(rows.("part_preset_set")) == 1
  end
end
