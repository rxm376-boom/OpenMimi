defmodule Autogenesis.EmailRepliesTest do
  @moduledoc """
  UX-AUDIT M2 — a guest's Reply reaches the host.

  The address is the whole security of the route, so most of this is about it:
  it round-trips, it fits in a mailbox's 64-character local part, and a
  changed or guessed one is refused. Plus the reply text without the email it
  quotes, and the host's own-inbox switch.
  """
  use ExUnit.Case

  alias Autogenesis.{EmailReplies, Participants, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    prev = Application.get_env(:autogenesis, :reply_domain)
    Application.put_env(:autogenesis, :reply_domain, "reply.example.com")

    on_exit(fn ->
      Application.put_env(:autogenesis, :reply_domain, prev)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "er-owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "replies",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Book club",
        icon: "📚"
      })

    token = "er-tok-#{System.unique_integer([:positive])}"
    {:ok, p} = Participants.upsert(build.id, token, %{"name" => "Ana", "email" => "ana-#{token}@example.com"})
    {:ok, build: Sandbox.get_build!(build.id), owner: owner, p: p}
  end

  test "a guest's reply address round-trips and fits a mailbox", %{build: build, p: p} do
    addr = EmailReplies.reply_to(build, p.token)
    [local, "reply.example.com"] = String.split(addr, "@")

    assert String.length(local) <= 64
    assert EmailReplies.ours([addr]) == {build.id, "p#{p.id}"}
    # A display-name form, as some providers hand the recipient over.
    assert EmailReplies.ours(["Mimi <#{addr}>"]) == {build.id, "p#{p.id}"}
  end

  test "a changed or guessed address is refused", %{build: build, p: p} do
    addr = EmailReplies.reply_to(build, p.token)
    [local, domain] = String.split(addr, "@")
    [b, w, sig] = String.split(local, ".")

    other_event = "r#{String.to_integer(String.trim_leading(b, "r")) + 1}.#{w}.#{sig}@#{domain}"
    other_person = "#{b}.p999999.#{sig}@#{domain}"

    assert EmailReplies.ours([other_event]) == nil
    assert EmailReplies.ours([other_person]) == nil
    assert EmailReplies.ours(["hello@#{domain}"]) == nil
  end

  test "nothing changes until the reply domain is set", %{build: build, p: p} do
    Application.put_env(:autogenesis, :reply_domain, nil)
    assert EmailReplies.reply_to(build, p.token) == nil
  end

  test "the host's switch sends replies to the owner's own inbox", %{build: build, owner: owner, p: p} do
    EmailReplies.set_to_host(build.id, true)
    assert EmailReplies.reply_to(build, p.token) == owner.email
    EmailReplies.set_to_host(build.id, false)
    assert EmailReplies.reply_to(build, p.token) =~ "@reply.example.com"
  end

  test "the reply is the new words, not the email it quotes" do
    text = "Can I bring my kid?\n\nOn Sat, Oct 12, 2026 at 9:00 AM Sam via Mimi <r1.p2.x@reply.example.com> wrote:\n> You're going to Book club"
    assert EmailReplies.clean(text) == "Can I bring my kid?"
    assert EmailReplies.clean("Yes!\r\n> quoted") == "Yes!"
  end
end