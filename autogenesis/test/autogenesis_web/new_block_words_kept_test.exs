defmodule AutogenesisWeb.NewBlockWordsKeptTest do
  @moduledoc """
  A NEW BLOCK'S WORDS SURVIVE ITS FIRST EDIT (Journeys 12 and 19). A Numbers
  row added in edit mode arrives with six starting words in the DRAFT's
  state; renaming its first label answered with the live state plus that one
  override, so the other two labels went to "Tap to edit" and the numbers
  vanished. Every draft write now answers with the owner's draft view
  (`Support.draft_view_state/3`), the draft's new keys included.
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.Sandbox

  @endpoint AutogenesisWeb.Endpoint

  @raw ~s({"initial_screen":"home","state":{"song":"old.mp3"},"actions":{},"screens":{"home":{"type":"Page","nid":"p1","children":[{"type":"Text","nid":"t1","content":"Hi"}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    n = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "newwords-#{n}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @raw, owner_id: user.id, title: "Cleanup"})

    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    %{socket: socket}
  end

  test "renaming one label of a new Numbers row keeps the other words and the numbers", %{socket: socket} do
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000

    ref = push(socket, "draft_node_op", %{"op" => "insert", "path" => ["screens", "home", "children", 1], "type" => "stat_row"})
    assert_reply ref, :ok, %{ast: ast}, 4000

    [row] = for %{"type" => "StatRow"} = n <- get_in(ast, ["screens", "home", "children"]), do: n
    keys = for item <- row["items"], b <- [item["label"], item["value"]], do: String.replace_prefix(b, "$state.", "")
    [first_label | others] = keys

    ref = push(socket, "update_owner_field", %{"key" => first_label, "value" => "VOLUNTEERS"})
    assert_reply ref, :ok, %{state: state}, 2000

    assert state[first_label] == "VOLUNTEERS"

    for k <- others do
      assert is_binary(state[k]) and state[k] != "", "#{k} lost its starting words on the first edit"
    end
  end
end
