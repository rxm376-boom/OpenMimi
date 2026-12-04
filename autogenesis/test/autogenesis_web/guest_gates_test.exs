defmodule AutogenesisWeb.GuestGatesTest do
  @moduledoc """
  GUEST GATES (owner, Sep 25 2026) – what a link guest (no account) must give
  at each door, beside the case each gate must leave alone:

    * the question box asks a NAME – but an anonymous box asks nothing;
    * a private question to the host asks a NAME AND AN EMAIL, so the answer
      reaches them;
    * the date vote asks a NAME AND AN EMAIL, like "going" – and taking a vote
      back asks nothing;
    * a sticker still asks nothing (only guestbook ENTRIES take an account –
      named_words_test holds that half);
    * every refusal is counted by door and need.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  import Ecto.Query, only: [from: 2]
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{email: "gates-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    %{owner: owner}
  end

  defp event(owner, children, state \\ %{}) do
    raw = Jason.encode!(%{"initial_screen" => "home", "state" => state, "actions" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => children}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: raw, owner_id: owner.id, title: "Picnic"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    build
  end

  defp join_guest(build) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    socket
  end

  defp refusals(build_id) do
    Repo.all(from(f in "funnel_events", where: f.event == "guest_gate_refused" and f.build_id == ^build_id, select: f.props))
  end

  test "the question box asks a name; an anonymous box asks nothing", %{owner: owner} do
    build = event(owner, [%{"type" => "QABox", "collection" => "questions", "identity" => "hosts"}], %{"questions" => []})
    guest = join_guest(build)
    ask = %{"collection" => "questions", "question" => "Parking?"}

    assert_reply push(guest, "qa_submit", ask), :error, %{code: "name_required"}, 2_000
    assert_reply push(guest, "set_participant", %{"name" => "Ana"}), :ok, _, 2_000
    assert_reply push(guest, "qa_submit", ask), :ok, _, 2_000

    anon = event(owner, [%{"type" => "QABox", "collection" => "questions", "identity" => "anonymous"}], %{"questions" => []})
    assert_reply push(join_guest(anon), "qa_submit", ask), :ok, _, 2_000

    assert [%{"action" => "question", "need" => "name"}] = refusals(build.id)
    assert refusals(anon.id) == []
  end

  test "a private question to the host asks a name, then an email", %{owner: owner} do
    build = event(owner, [%{"type" => "Text", "content" => "Hi"}])
    guest = join_guest(build)

    assert_reply push(guest, "host_ask", %{"text" => "Can I bring my dog?"}), :error, %{code: "name_required"}, 2_000
    assert_reply push(guest, "set_participant", %{"name" => "Ana"}), :ok, _, 2_000
    assert_reply push(guest, "host_ask", %{"text" => "Can I bring my dog?"}), :error, %{code: "email_required"}, 2_000

    assert_reply push(guest, "set_participant", %{"name" => "Ana", "email" => "ana@example.com"}), :ok, _, 2_000
    assert_reply push(guest, "host_ask", %{"text" => "Can I bring my dog?"}), :ok, %{"messages" => [_ | _]}, 2_000

    assert Enum.map(refusals(build.id), & &1["need"]) |> Enum.sort() == ["email", "name"]
  end

  test "the date vote asks a name and an email; taking a vote back asks nothing", %{owner: owner} do
    build =
      event(owner, [%{"type" => "DatePoll", "collection" => "date_votes", "options" => [], "date_target" => "picked"}], %{
        "picked" => "",
        "date_votes" => []
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "tbd", nil)
    guest = join_guest(build)
    vote = %{"collection" => "date_votes", "date" => "2031-10-03"}

    assert_reply push(guest, "date_poll_vote", vote), :error, %{code: "name_required"}, 2_000
    # Taking back is not voting: nothing is asked of it.
    refute match?(%{code: "name_required"}, reply_payload(push(guest, "date_poll_vote", Map.put(vote, "on", false))))

    assert_reply push(guest, "set_participant", %{"name" => "Ana"}), :ok, _, 2_000
    assert_reply push(guest, "date_poll_vote", vote), :error, %{code: "email_required"}, 2_000
    assert_reply push(guest, "set_participant", %{"name" => "Ana", "email" => "ana@example.com"}), :ok, _, 2_000
    assert_reply push(guest, "date_poll_vote", vote), :ok, _, 2_000

    assert [_] = Autogenesis.Collections.list(build.id, "date_votes")
  end

  test "a sticker still asks nothing", %{owner: owner} do
    build = event(owner, [%{"type" => "StickerWall", "collection" => "wall"}], %{"wall" => []})
    guest = join_guest(build)

    assert_reply push(guest, "guestbook_sign", %{"collection" => "wall", "text" => "🎉"}), :ok, _, 2_000
    assert refusals(build.id) == []
  end

  defp reply_payload(ref) do
    assert_reply ref, _status, payload, 2_000
    payload
  end
end
