defmodule Autogenesis.EmailAnswerTest do
  @moduledoc """
  UX-AUDIT-4 M3 — a guest answers from the email. The invitation and the
  chase carry Going · Maybe · Can't make it, each the guest's OWN link with
  that answer picked. Opening a link records nothing: mail scanners follow
  every link in an email, and a link that answered by being opened would say
  "Going" for everyone. The answer is saved on the guest's tap in the event.

  UX-AUDIT-4 L3 — the words around it (the buttons, the small print, the
  three notice subjects) are the host's, in `Autogenesis.Words`, with today's
  text as the default.

  Swoosh's test adapter delivers to the calling process, so the emails land
  in this test's mailbox.
  """
  use ExUnit.Case

  import Phoenix.ConnTest

  alias Autogenesis.{Announce, AutoChase, Invites, Participants, Repo, Rsvps, Sandbox, Words}
  alias Autogenesis.Accounts.UserNotifier

  @endpoint AutogenesisWeb.Endpoint
  @url "https://mimi.example/sam/30th?invite=ABC123"
  @links %{
    "going" => @url <> "&answer=going",
    "maybe" => @url <> "&answer=maybe",
    "no" => @url <> "&answer=no"
  }

  describe "the email (no database)" do
    defp invite(opts) do
      {:ok, email} = UserNotifier.deliver_participant_invite("guest@example.com", "Sam's 30th", @url, opts)
      email
    end

    test "the invitation carries the three answers, each the guest's own link" do
      email = invite(answers: @links)

      for {answer, label} <- [{"going", "Going"}, {"maybe", "Maybe"}, {"no", "Can&#39;t make it"}] do
        assert email.html_body =~ ~s(href="#{@url}&answer=#{answer}"), answer
        assert email.html_body =~ ">#{label}</a>", answer
      end

      # The plain-text part, one line each.
      assert email.text_body =~ "Going: #{@url}&answer=going"
      assert email.text_body =~ "Maybe: #{@url}&answer=maybe"
      assert email.text_body =~ "Can't make it: #{@url}&answer=no"

      # The event's own link steps down to text under them, still there.
      assert email.html_body =~ ~s(href="#{@url}")
      assert email.html_body =~ ">Join now</a>"
      # A table row of cells, the shape Outlook draws.
      assert email.html_body =~ ~s(bgcolor="#87CEEB")
    end

    test "a record's invitation and a co-host ask carry no answers" do
      for opts <- [[past: true], [cohost: true]] do
        html = invite([answers: @links] ++ opts).html_body
        refute html =~ "&answer=", inspect(opts)
      end

      assert invite(answers: @links, past: true).html_body =~ ">Take a look</a>"
      assert invite(answers: @links, cohost: true).html_body =~ ">Open it</a>"
    end

    test "without all three links it is the one button it always was" do
      html = invite(answers: Map.delete(@links, "no")).html_body
      refute html =~ "&answer="
      assert html =~ "padding:13px 30px"
      assert html =~ ">Join now</a>"
    end

    test "the chase carries them too, and an ordinary blast does not" do
      {:ok, chase} =
        UserNotifier.deliver_participant_notification("g@example.com", "Sam's 30th – a nudge", "Are you coming?", "https://x/u/t",
          rejoin: {"Sam's 30th", @url},
          answers: @links
        )

      assert chase.html_body =~ "&answer=going"
      assert chase.html_body =~ "&answer=no"
      assert chase.text_body =~ "Going: #{@url}&answer=going"

      {:ok, blast} =
        UserNotifier.deliver_participant_notification("g@example.com", "Sam's 30th", "Bring a dish.", "https://x/u/t", rejoin: {"Sam's 30th", @url})

      refute blast.html_body =~ "&answer="
    end

    test "today's words are the defaults" do
      assert invite([]).html_body =~ "This link is yours to keep – open it any time to see where things stand."

      {:ok, c} = UserNotifier.deliver_guest_confirmation("g@example.com", "Sam's 30th", "You're going.", @url)
      assert c.html_body =~ ">Open the event</a>"
      assert c.text_body =~ "Open the event: #{@url}"

      assert Words.entry("invite.email.button").default == "Join now"
      assert Words.entry("invite.email.past.button").default == "Take a look"
      assert Words.entry("invite.cohost.button").default == "Open it"
      assert Words.entry("rsvp.email.button").default == "Open the event"
      assert Words.entry("invite.email.going").default == "Going"
      assert Words.entry("invite.email.maybe").default == "Maybe"
      assert Words.entry("invite.email.no").default == "Can't make it"

      assert Words.entry("invite.email.note").default ==
               "This link is yours to keep – open it any time to see where things stand. If you weren't expecting it, you can safely ignore this email."

      assert Words.fill(Words.entry("announce.change.subject").default, %{"title" => "Dinner"}) == "Dinner – change of plan"
      assert Words.fill(Words.entry("announce.cancel.subject").default, %{"title" => "Dinner"}) == "Dinner – it's off"
      assert Words.fill(Words.entry("announce.restore.subject").default, %{"title" => "Dinner"}) == "Dinner – back on"
    end

    test "each sits in its message's own row" do
      rows = %{
        "announce.change.subject" => "watch:announce",
        "announce.cancel.subject" => "notice:off",
        "announce.restore.subject" => "notice:off",
        "invite.email.button" => "notice:invite",
        "invite.email.past.button" => "notice:invite",
        "invite.cohost.button" => "notice:invite",
        "invite.email.note" => "notice:invite",
        "invite.email.going" => "notice:invite",
        "invite.email.maybe" => "notice:invite",
        "invite.email.no" => "notice:invite",
        "rsvp.email.button" => "notice:joining"
      }

      for {id, row} <- rows, do: assert(Words.entry(id).row == row, id)
    end
  end

  describe "with an event" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "ea-owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      # EmailConsent (Sep 29 2026): Mimi emails an invitation only at the
      # host's own proven workplace domain – example.com, like the guests'.
      owner = owner |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "email answers",
          raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
          owner_id: owner.id,
          title: "Wine dinner",
          visibility: "link"
        })

      {:ok, build: Sandbox.get_build!(build.id), owner: owner}
    end

    defp guest_email, do: "ana-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"

    test "the invitation Invites sends carries this guest's code with each answer", %{build: build, owner: owner} do
      email = guest_email()
      assert {:ok, _} = Invites.send(build.id, owner.id, email)

      assert_received {:email, %{to: [{_, ^email}]} = sent}
      p = Participants.by_email(build.id, email)
      assert is_binary(p.claim_code)

      for answer <- ~w(going maybe no) do
        url = Invites.answer_url(build, p.claim_code, answer)
        assert url == Invites.rejoin_url(build, p.claim_code) <> "&answer=" <> answer
        assert url =~ "invite=#{p.claim_code}"
        assert sent.html_body =~ ~s(href="#{url}"), answer
      end
    end

    test "no code, no answer links", %{build: build} do
      assert Invites.answer_url(build, nil, "going") == nil
      assert Invites.answer_url(build, "ABC", "yes please") == nil
      assert Invites.answer_links(build, "") == nil
    end

    test "a GET of the answer link – what a mail scanner does – records nothing", %{build: build, owner: owner} do
      email = guest_email()
      {:ok, _} = Invites.send(build.id, owner.id, email)
      p = Participants.by_email(build.id, email)

      for answer <- ~w(going maybe no) do
        query = "invite=#{p.claim_code}&answer=#{answer}"

        # The crawler-facing door every event address reaches (the edge sends
        # anything that looks like a bot here), by token and by address.
        build_conn() |> get("/share/e/#{build.share_token}?#{query}") |> html_response(200)

        uri = URI.parse(Invites.answer_url(build, p.claim_code, answer))

        case String.split(uri.path || "", "/", trim: true) do
          [handle, path] -> build_conn() |> get("/share/a/#{handle}/#{path}?#{query}") |> html_response(200)
          _ -> :ok
        end
      end

      assert Rsvps.get(build.id, p.token) == nil
      assert Rsvps.responded_keys(build.id) == []
    end

    test "the chase to the people who haven't answered carries their answers", %{build: build} do
      token = "ea-tok-#{System.unique_integer([:positive])}"
      email = guest_email()
      {:ok, p} = Participants.upsert(build.id, token, %{"name" => "Ana", "email" => email})

      assert {:ok, _} = AutoChase.send(build, %{moment: "early", kind: :rsvp}, "Quick one – are you coming?")

      assert_received {:email, %{to: [{_, ^email}]} = sent}
      p = Participants.get(build.id, p.token)

      for answer <- ~w(going maybe no) do
        assert sent.html_body =~ ~s(href="#{Invites.answer_url(build, p.claim_code, answer)}"), answer
      end
    end

    test "a blast to everyone carries no answers", %{build: build} do
      email = guest_email()
      {:ok, _} = Participants.upsert(build.id, "ea-all-#{System.unique_integer([:positive])}", %{"name" => "Bo", "email" => email})

      Autogenesis.ActionExecutor.execute(
        %{"type" => "notify_all", "message" => "Bring a dish.", "audience" => "everyone"},
        %{},
        %{"caller_id" => build.owner_id, "build_id" => build.id, "is_owner" => true, "automation" => true, "suppress_triggers" => true}
      )

      assert_received {:email, %{to: [{_, ^email}]} = sent}
      refute sent.html_body =~ "&answer="
    end

    test "a host's words reach the email: buttons, small print, labels", %{build: build} do
      {:ok, _} = Words.set(build, "invite.email.going", "Count me in")
      {:ok, _} = Words.set(build, "invite.email.no", "Can't – sorry!")
      {:ok, _} = Words.set(build, "invite.email.button", "See the details")
      {:ok, _} = Words.set(build, "invite.email.note", "Keep this – it's your way back in.")

      {:ok, sent} = UserNotifier.deliver_participant_invite("g@example.com", build.title, @url, build: build, answers: @links)

      assert sent.html_body =~ ">Count me in</a>"
      assert sent.html_body =~ ">Can&#39;t – sorry!</a>"
      assert sent.html_body =~ ">Maybe</a>"
      assert sent.html_body =~ ">See the details</a>"
      assert sent.html_body =~ "Keep this – it&#39;s your way back in."
      assert sent.text_body =~ "Count me in: #{@url}&answer=going"

      {:ok, _} = Words.set(build, "rsvp.email.button", "Back to the dinner")
      {:ok, c} = UserNotifier.deliver_guest_confirmation("g@example.com", build.title, "You're going.", @url, build: build)
      assert c.html_body =~ ">Back to the dinner</a>"
    end

    test "a label is text, never markup", %{build: build} do
      {:ok, _} = Words.set(build, "invite.email.going", "<b>Yes</b>")
      {:ok, sent} = UserNotifier.deliver_participant_invite("g@example.com", build.title, @url, build: build, answers: @links)
      refute sent.html_body =~ "<b>Yes</b>"
      assert sent.html_body =~ "&lt;b&gt;Yes&lt;/b&gt;"
    end

    test "a call-off's subject is the host's words", %{build: build} do
      email = guest_email()
      {:ok, _} = Participants.upsert(build.id, "ea-off-#{System.unique_integer([:positive])}", %{"name" => "Cy", "email" => email})

      {:ok, _} = Words.set(build, "announce.cancel.subject", "{title} is cancelled – we're so sorry")
      assert {:ok, _} = Announce.send_cancelled(build)

      assert_received {:email, %{to: [{_, ^email}], subject: subject}}
      assert subject == "Wine dinner is cancelled – we're so sorry"
    end

    test "untouched, the three subjects read as they always did", %{build: build} do
      email = guest_email()
      {:ok, _} = Participants.upsert(build.id, "ea-back-#{System.unique_integer([:positive])}", %{"name" => "Di", "email" => email})

      assert {:ok, _} = Announce.send_restored(build)
      assert_received {:email, %{to: [{_, ^email}], subject: "Wine dinner – back on"}}

      assert {:ok, _} = Announce.send_cancelled(build)
      assert_received {:email, %{to: [{_, ^email}], subject: "Wine dinner – it's off"}}

      assert {:ok, _} = Announce.send_notice(build, "The time moved.")
      assert_received {:email, %{to: [{_, ^email}], subject: "Wine dinner – change of plan"}}
    end
  end
end
