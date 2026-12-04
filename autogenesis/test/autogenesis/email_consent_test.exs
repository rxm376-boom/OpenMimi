defmodule Autogenesis.EmailConsentTest do
  @moduledoc """
  WHO MIMI MAY EMAIL (owner, Sep 29 2026), against the database and the test
  mailer: an address the person gave themselves, or one at the hosts' own
  school or workplace – never one a host typed or imported otherwise. And
  THE CHAT NEVER EMAILS: what is new there rides the emails that go anyway.

  Pinned here:

    * who typed an address is recorded where it is written (`email_by`);
    * a blast – and every other send – emails the guest's own address and the
      school's, not the gmail address a host typed;
    * an invitation Mimi would email goes only to an account, a past guest of
      this host who gave their address themselves, or the school's domain; a
      list says how many it left out and why;
    * what the composer is told a blast reaches;
    * a chat message emails nobody, and the next email says what is new.
  """
  use ExUnit.Case

  alias Autogenesis.{BuildMessages, ChatDelivery, EmailConsent, Invites, Participants, Repo, Sandbox}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    d = "lincoln#{uniq()}.edu"
    teacher = account("ms.rivera.#{uniq()}@#{d}")
    build = event(teacher)

    # The guests' own addresses, typed on their own devices.
    student = "stu#{uniq()}@students.#{d}"
    parent = "parent#{uniq()}@gmail.com"
    {:ok, _} = Participants.upsert(build.id, "tok-stu-#{uniq()}", %{"name" => "Stu", "email" => student})
    {:ok, _} = Participants.upsert(build.id, "tok-par-#{uniq()}", %{"name" => "Pat", "email" => parent})

    # Addresses the host typed for people they put on the list.
    typed = "aunt#{uniq()}@gmail.com"
    colleague = "mr.kim#{uniq()}@#{d}"
    {:ok, _} = Participants.add_named(build.id, "Aunt Ann", {:email, typed})
    {:ok, _} = Participants.add_named(build.id, "Mr Kim", {:email, colleague})

    flush_emails()
    %{d: d, teacher: teacher, build: build, student: student, parent: parent, typed: typed, colleague: colleague}
  end

  defp uniq, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  defp account(email) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: email})
    u |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
  end

  defp event(owner) do
    {:ok, b} = Sandbox.create_build(%{prompt: "a school fair", raw_code: @ast, owner_id: owner.id, title: "Spring fair"})
    Sandbox.get_build!(b.id)
  end

  defp flush_emails do
    receive do
      {:email, _} -> flush_emails()
    after
      0 -> :ok
    end
  end

  defp emailed do
    Stream.repeatedly(fn ->
      receive do
        {:email, %{to: [{_, to}]}} -> to
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(& &1)
  end

  defp blast(build, sender_id) do
    action = %{"type" => "notify_all", "message" => "Doors open at 6.", "audience" => "everyone", "exclude_caller" => true}
    AutogenesisWeb.BuildChannel.Writes.run_platform_notify(action, build, sender_id, "internal")
  end

  test "who typed an address is recorded where it is written", %{build: build, student: student, typed: typed} do
    assert Participants.by_email(build.id, student).email_by == "self"
    assert Participants.by_email(build.id, typed).email_by == "host"

    # A host correcting it keeps it the host's; the guest correcting it makes it theirs.
    p = Participants.by_email(build.id, typed)
    {:ok, p} = Participants.change_email(p, "aunt.new#{uniq()}@gmail.com")
    assert p.email_by == "host"
    {:ok, p} = Participants.change_email(p, "aunt.own#{uniq()}@gmail.com", "self")
    assert p.email_by == "self"
  end

  test "a send emails the guests' own addresses and the school's, never one a host typed elsewhere",
       %{build: build, teacher: teacher, student: student, parent: parent, typed: typed, colleague: colleague} do
    blast(build, teacher.id)
    sent = emailed()
    assert student in sent
    assert parent in sent
    assert colleague in sent
    refute typed in sent
  end

  test "a change of plan reaches every address, the one a host typed included",
       %{build: build, teacher: teacher, typed: typed, parent: parent} do
    action = %{"type" => "notify_all", "message" => "Spring fair is off.", "audience" => "everyone", "critical" => true, "exclude_caller" => true}
    AutogenesisWeb.BuildChannel.Writes.run_platform_notify(action, build, teacher.id, "internal")
    sent = emailed()
    assert typed in sent
    assert parent in sent
  end

  test "a co-host ask is exempt: it goes to whatever address the host typed", %{build: build, teacher: teacher} do
    friend = "friend#{uniq()}@gmail.com"
    assert {:error, _} = Invites.send(build.id, teacher.id, friend)
    assert emailed() == []

    assert {:ok, %{"cohost_pending" => true}} = Invites.send(build.id, teacher.id, friend, as_cohost: true)
    assert friend in emailed()
  end

  test "the composer is told who a blast reaches", %{build: build, teacher: teacher, d: d} do
    assert EmailConsent.reach(build, "everyone", teacher.id) == %{"people" => 4, "app" => 0, "email" => 3, "none" => 1, "domains" => [d]}
  end

  # Walk, Journey 33 (Oct 3 2026): the composer said 4 and the blast went to
  # 6. The count and the send now read ONE list of guests to email, so the
  # number before Send is the number that goes – whoever is on the event: a
  # plus-one with their own address, a co-host asked by email, a guest who
  # muted the event.
  test "the composer's email count is the number of emails the send makes",
       %{build: build, teacher: teacher} do
    bringer = Participants.by_email(build.id, Participants.list(build.id) |> hd() |> Map.get(:email))
    Autogenesis.Companions.sync(build, bringer.token, [%{"name" => "Kit", "email" => "kit#{uniq()}@gmail.com"}], "going")
    {:ok, _} = Invites.send(build.id, teacher.id, "dev#{uniq()}@gmail.com", as_cohost: true)
    muted = "muted#{uniq()}@gmail.com"
    {:ok, m} = Participants.upsert(build.id, "tok-mute-#{uniq()}", %{"name" => "Mo", "email" => muted})
    Autogenesis.EventMutes.set(build.id, m.token, true)
    flush_emails()

    %{"email" => count} = EmailConsent.reach(build, "everyone", teacher.id)
    blast(build, teacher.id)
    sent = emailed()
    assert length(sent) == count
    refute muted in sent
  end

  test "the headline counts the co-hosts and signed-in guests the send reaches", %{build: build, teacher: teacher} do
    cohost = account("cohost#{uniq()}@gmail.com")
    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{"people" => people, "app" => app} = EmailConsent.reach(build, "everyone", teacher.id)
    assert app == 1
    # The four guests set up above, and the co-host.
    assert people == 5
  end

  test "an invitation goes to the school's domain, not to an address a host typed", %{build: build, teacher: teacher, d: d} do
    stranger = "stranger#{uniq()}@gmail.com"
    assert {:error, msg} = Invites.send(build.id, teacher.id, stranger)
    assert msg == Invites.not_ours()
    assert emailed() == []

    friend = "friend#{uniq()}@#{d}"
    assert {:ok, _} = Invites.send(build.id, teacher.id, friend)
    assert friend in emailed()
  end

  test "a list is sent where Mimi may, and says how many it left out", %{build: build, teacher: teacher, d: d} do
    # A past guest of this host who gave their address themselves may be asked again.
    other = event(teacher)
    past = "past#{uniq()}@gmail.com"
    {:ok, _} = Participants.upsert(other.id, "tok-past-#{uniq()}", %{"name" => "Pia", "email" => past})
    flush_emails()

    list = [
      %{email: "a#{uniq()}@#{d}", name: "A"},
      %{email: past, name: "Pia"},
      %{email: "b#{uniq()}@gmail.com", name: "B"},
      %{email: "c#{uniq()}@yahoo.com", name: "C"}
    ]

    assert {:ok, r} = Invites.send_many(build, teacher.id, list)
    assert r.sent == 2
    assert r.not_ours == 2
    assert past in emailed()
  end

  test "a chat message emails nobody, and the next email says what is new in the chat",
       %{build: build, teacher: teacher, student: student} do
    {:ok, m} = BuildMessages.create(build.id, teacher.id, "Who's bringing the tables?")
    ChatDelivery.posted(build.id, m)
    Process.sleep(50)
    assert emailed() == []

    blast(build, teacher.id)
    assert_received {:email, %{to: [{_, ^student}]} = mail}
    assert mail.text_body =~ "1 new message in the chat since you last looked."
    assert mail.html_body =~ "1 new message in the chat"
  end

  # Walk, Journey 35: "Blast this" on a chat line, and the email said "1 new
  # message in the chat" – the very line it carried.
  test "a Blast of a chat line does not count that line as new", %{build: build, teacher: teacher, student: student} do
    {:ok, m} = BuildMessages.create(build.id, teacher.id, "Doors open at 6.")
    ChatDelivery.posted(build.id, m)
    {:ok, other} = BuildMessages.create(build.id, teacher.id, "Who's bringing the tables?")
    ChatDelivery.posted(build.id, other)
    Process.sleep(50)

    blast(build, teacher.id)
    assert_received {:email, %{to: [{_, ^student}]} = mail}
    assert mail.text_body =~ "1 new message in the chat since you last looked."

    assert ChatDelivery.unseen_counts(build.id, [{"nobody-yet", nil}], except_body: "Mimi, for Ms Lee: Doors open at 6.")["nobody-yet"] == 1
  end

  test "the chat line's words" do
    assert ChatDelivery.chat_line(0) == nil
    assert ChatDelivery.chat_line(1) == "1 new message in the chat since you last looked."
    assert ChatDelivery.chat_line(4) == "4 new messages in the chat since you last looked."
    assert ChatDelivery.chat_line(60) == "60+ new messages in the chat since you last looked."
  end
end
