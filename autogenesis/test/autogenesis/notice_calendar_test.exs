defmodule Autogenesis.NoticeCalendarTest do
  @moduledoc """
  UX-AUDIT-4 H2 (owner, Sep 19 2026): "emails are a much natural place for
  calendar update inclusions." The change, call-off and back-on EMAILS carry
  the recipient's own updated calendar entry – same UID, raised SEQUENCE,
  METHOD:CANCEL on a call-off, their PARTSTAT, the street only when the
  address gate admits them – and the words say nothing about it.

  Swoosh's test adapter delivers to the calling process, so the emails land
  in this test's mailbox.
  """
  use ExUnit.Case

  import Swoosh.TestAssertions

  alias Autogenesis.{Announce, Participants, Repo, Rsvps, Sandbox}
  alias Autogenesis.Accounts.UserNotifier

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "nc-owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "notice calendar",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Lake Weekend"
      })

    first = Date.utc_today() |> Date.add(10)
    last = Date.add(first, 2)

    {:ok, _} =
      Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(first), last_day: Date.to_iso8601(last))

    build =
      build.id
      |> Sandbox.get_build!()
      |> Ecto.Changeset.change(
        location: %{"name" => "The cabin", "address" => "1 Shore Rd"},
        visibility: "link",
        # A material change already happened: the calendar has to hear it.
        revision: 2
      )
      |> Repo.update!()

    token = "nc-tok-#{System.unique_integer([:positive])}"
    email = "ana-#{token}@example.com"
    {:ok, p} = Participants.upsert(build.id, token, %{"name" => "Ana", "email" => email})
    {:ok, _} = Rsvps.set(build.id, token, %{"status" => "going"})

    {:ok, build: build, participant: p, email: email, first: first, last: last}
  end

  defp ics_of(email) do
    [%{data: data, filename: name}] = email.attachments
    assert String.ends_with?(name, ".ics")
    # Unfold RFC 5545's 75-octet continuation lines before reading it.
    String.replace(data, "\r\n ", "")
  end

  defp mail(to), do: UserNotifier.deliver_participant_notification(to, "Lake Weekend – change of plan", "Change of plan.", "https://mimi.test/u/x")

  test "the change email carries this guest's updated entry: same UID, raised SEQUENCE, their answer",
       %{build: build, email: email, first: first, last: last} do
    Announce.with_notice_calendar(build, "announce", fn -> mail(email) end)

    assert_email_sent(fn sent ->
      ics = ics_of(sent)
      assert ics =~ "UID:mimi-#{build.share_token || build.id}@mimi.example"
      assert ics =~ "SEQUENCE:2"
      assert ics =~ "METHOD:PUBLISH"
      assert ics =~ "PARTSTAT=ACCEPTED"
      assert ics =~ "mailto:" <> email
      # The span: Friday to the day after Sunday.
      assert ics =~ "DTSTART;VALUE=DATE:" <> Calendar.strftime(first, "%Y%m%d")
      assert ics =~ "DTEND;VALUE=DATE:" <> Calendar.strftime(Date.add(last, 1), "%Y%m%d")
      # An open event: the street is in the entry.
      assert ics =~ "1 Shore Rd"
      # And the words say nothing about it.
      refute sent.text_body =~ ~r/calendar/i
      true
    end)
  end

  test "a gated event keeps the street out of the entry of a guest the gate does not admit",
       %{build: build} do
    gated = build |> Ecto.Changeset.change(guest_privacy: "rsvp") |> Repo.update!()

    stranger = "nc-stranger-#{System.unique_integer([:positive])}"
    stranger_email = "bo-#{stranger}@example.com"
    {:ok, _} = Participants.upsert(gated.id, stranger, %{"name" => "Bo", "email" => stranger_email})

    Announce.with_notice_calendar(gated, "announce", fn -> mail(stranger_email) end)

    assert_email_sent(fn sent ->
      ics = ics_of(sent)
      assert ics =~ "The cabin"
      refute ics =~ "1 Shore Rd"
      assert ics =~ "PARTSTAT=NEEDS-ACTION"
    end)
  end

  test "a call-off's email cancels the entry, with the SEQUENCE the call-off raised",
       %{build: build, email: email} do
    {:ok, off} = Sandbox.set_cancelled(build.id, true)

    Announce.with_notice_calendar(off, "cancel", fn -> mail(email) end)

    assert_email_sent(fn sent ->
      ics = ics_of(sent)
      assert ics =~ "METHOD:CANCEL"
      assert ics =~ "STATUS:CANCELLED"
      assert ics =~ "SEQUENCE:#{off.revision}"
      assert off.revision > build.revision
    end)
  end

  test "outside a notice, an email carries no entry", %{email: email} do
    mail(email)
    assert_email_sent(fn sent -> assert sent.attachments == [] end)
  end

  test "only the three notices attach anything" do
    assert Announce.calendar_kind("announce") == "change"
    assert Announce.calendar_kind("cancel") == "cancel"
    assert Announce.calendar_kind("restore") == "back_on"
    assert Announce.calendar_kind("roundup") == nil
  end

  test "the scope is gone once the notice has been sent", %{build: build, email: email} do
    Announce.with_notice_calendar(build, "announce", fn -> :ok end)
    assert Announce.notice_ics(email, :participant) == nil
  end

  test "the whole send: a change notice reaches the guest's inbox with the entry attached",
       %{build: build, email: email} do
    # The audience was told the old facts; the time then moved.
    {:ok, told} = Announce.mark_told(build)
    moved = told |> Ecto.Changeset.change(start_time: "17:00") |> Repo.update!()
    {:ok, moved} = Announce.record_change(told, moved)

    assert {:ok, _} = Announce.send_notice(moved)

    # The host (an account with no app here) is mailed too; this is the guest's.
    assert_received {:email, %{to: [{_, ^email}]} = sent}
    assert sent.text_body =~ "Change of plan for Lake Weekend"
    refute sent.text_body =~ "/share/ics/"
    ics = ics_of(sent)
    assert ics =~ "SEQUENCE:#{moved.revision}"
    assert ics =~ "T170000"
    assert ics =~ "PARTSTAT=ACCEPTED"
  end
end
