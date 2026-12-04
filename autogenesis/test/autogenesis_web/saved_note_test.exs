defmodule AutogenesisWeb.SavedNoteTest do
  @moduledoc """
  WALK-LOG journey 7: Save after an AI edit publishes in the background, and
  when it landed the owner was told "App evolved successfully!" – the wrong
  word, and without the Play it through the quick Save's note offers
  (PLAY-IT-THROUGH-PLAN's "after a save" door). The owner's Save reads the
  same whichever way it shipped.
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.Sandbox

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  @ast %{
    "initial_screen" => "home",
    "state" => %{},
    "actions" => %{},
    "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "Hi"}]}}
  }

  defp join_owner do
    n = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "saved-#{n}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(@ast), owner_id: user.id, title: "Picnic"})

    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    {build, socket}
  end

  defp evolved(build, extra), do: Map.merge(%{build: build, ast: @ast, versions: [], latest_index: 0}, extra)

  test "the owner's Save that shipped in the background ends on the Saved note, with Play it through" do
    {build, socket} = join_owner()
    send(socket.channel_pid, {:build_evolved, evolved(build, %{saved: true})})

    # "Preview" – the owner renamed Play it through (Sep 24 2026).
    assert_push "toast", %{message: "Saved – your changes are live.", open: "play_run", open_label: "Preview"}, 2000
  end

  test "any other evolve says the event was updated, never the app" do
    {build, socket} = join_owner()
    send(socket.channel_pid, {:build_evolved, evolved(build, %{})})

    assert_push "toast", %{message: message}, 2000
    assert message == "The event was updated."
  end

  # WALK-LOG journey 7: an AI add's reply was the model's own sentence in the
  # what-changed bubble; the line saying where it went was never seen. The
  # line names the page in the tab's own word (COMPONENT-CONTRACT-PLAN §1).
  test "an AI add from a tab answers with where it went – in the bubble, once" do
    {build, socket} = join_owner()
    model_says = %{"added" => ["Added a guestbook where guests can leave notes"], "changed" => [], "removed" => []}
    placed = %{"phase" => "after", "count" => 1}

    send(socket.channel_pid, {:build_evolved, evolved(build, %{changes: model_says, placed: placed})})
    assert_push "build_updated", %{changes: %{"added" => [line]}}, 2000
    assert line == "Added to Memories – it's live."
    refute_push "toast", _, 300

    # In edit mode (UX-AUDIT-11: only an edit-session screen takes the draft).
    ref = push(socket, "draft_start", %{})
    assert_reply ref, :ok, _, 2000
    send(socket.channel_pid, {:draft_evolved, %{build: build, ast: @ast, changes: model_says, placed: placed}})
    assert_push "draft_updated", %{changes: %{"added" => [draft_line]}}, 2000
    assert draft_line == "Added to Memories – save when you're done."
    refute_push "toast", _, 300

    # Without a placement the model's words stand.
    send(socket.channel_pid, {:draft_evolved, %{build: build, ast: @ast, changes: model_says, placed: nil}})
    assert_push "draft_updated", %{changes: ^model_says}, 2000
  end
end
