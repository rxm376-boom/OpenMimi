defmodule AutogenesisWeb.LookWaitsForSaveTest do
  @moduledoc """
  WALK-LOG journey 7: "Use a different photo" put the new cover on the live
  event at once, while the Look sheet says "save to make it live" – on an
  event guests already had. With a draft open, the artwork is staged: the
  owner sees it, guests do not, Save writes it, Discard drops it.

  UX-AUDIT-11 (owner, Sep 24 2026): NOTHING ON THE PAGE IS LIVE UNTIL SAVED,
  whichever door – so outside edit mode the artwork waits too, and the
  owner's screen keeps the live event (the desk's row names what waits). The
  one exception is the cover picture, which a host pins and backs out to see
  on their home.
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.Sandbox
  alias Autogenesis.Builds.Draft

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    n = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "look-#{n}@example.com"})
    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Text","content":"Hi"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: raw, owner_id: user.id, title: "Picnic"})

    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    %{build: build, socket: socket}
  end

  # Edit mode: the app opens the session with `draft_start`.
  defp edit_mode(socket) do
    ref = push(socket, "draft_start", %{})
    assert_reply ref, :ok, _, 2000
  end

  test "in edit mode the height waits for Save; the owner sees it, the event does not", %{build: build, socket: socket} do
    edit_mode(socket)
    ref = push(socket, "set_cover_height", %{"height" => "tall"})
    assert_reply ref, :ok, %{"build" => detail, "staged" => true, "waiting" => false}, 2000

    assert detail["artwork"]["cover_height"] == "tall"
    assert Sandbox.get_build!(build.id).cover_height != "tall", "went live before Save"
    assert Draft.has_changes?(Draft.get(build.id))

    ref = push(socket, "publish_draft", %{})
    assert_reply ref, :ok, %{published: true}, 2000
    assert Sandbox.get_build!(build.id).cover_height == "tall"
  end

  test "Undo takes a staged change back off the owner's screen", %{socket: socket} do
    edit_mode(socket)
    ref = push(socket, "set_cover_height", %{"height" => "tall"})
    assert_reply ref, :ok, %{"staged" => true}, 2000

    ref = push(socket, "draft_undo", %{})
    assert_reply ref, :ok, %{build: detail, has_changes: false}, 2000
    refute detail["artwork"]["cover_height"] == "tall"
  end

  test "Discard drops it", %{build: build, socket: socket} do
    edit_mode(socket)
    ref = push(socket, "set_motif_variant", %{"variant" => "none"})
    assert_reply ref, :ok, _, 2000

    ref = push(socket, "discard_draft", %{})
    # The owner gets the saved event back, without the staged variant.
    assert_reply ref, :ok, %{build: detail}, 2000
    refute detail["artwork"]["variant"] == "none"
    assert Sandbox.get_build!(build.id).motif_variant != "none"
  end

  test "outside edit mode it waits too – the owner's screen stays live and the desk names it", %{build: build, socket: socket} do
    ref = push(socket, "set_cover_height", %{"height" => "short"})
    assert_reply ref, :ok, %{"build" => detail, "staged" => true, "waiting" => true}, 2000

    refute Sandbox.get_build!(build.id).cover_height == "short", "went live before Save"
    refute detail["artwork"]["cover_height"] == "short", "the owner's screen showed a change guests do not have"
    assert Draft.waiting(Draft.get(build.id)) == ["The picture's height"]

    # Opening edit mode shows it; Save writes it.
    edit_mode(socket)
    ref = push(socket, "publish_draft", %{})
    assert_reply ref, :ok, %{published: true}, 2000
    assert Sandbox.get_build!(build.id).cover_height == "short"
  end

  test "the cover picture is live at once, in edit mode or not, and nothing staged for it comes back", %{build: build, socket: socket} do
    {:ok, _} =
      build
      |> Ecto.Changeset.change(cover_image: "https://example.com/old.jpg", motif_variant: "photo")
      |> Autogenesis.Repo.update()

    edit_mode(socket)
    ref = push(socket, "set_motif_variant", %{"variant" => "none"})
    assert_reply ref, :ok, %{"staged" => true}, 2000

    # Taking the picture off: live now, and the held style leaves the draft
    # so Save cannot put a stale one back over it.
    ref = push(socket, "set_cover_image", %{"url" => ""})
    assert_reply ref, :ok, %{"staged" => false}, 2000
    assert Sandbox.get_build!(build.id).cover_image == ""
    refute Map.has_key?(Draft.look(Draft.get(build.id)), "motif_variant")
  end
end
