defmodule Autogenesis.ReportMailTest do
  @moduledoc """
  MODERATION-PLAN: every new report reaches the platform's reviewer by email,
  once, with enough in it to judge the report without opening the database.
  """
  use ExUnit.Case
  import Swoosh.TestAssertions

  alias Autogenesis.{Accounts, BuildMessages, Moderation, Participants, Repo, Sandbox}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    unique = fn p -> "#{p}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com" end
    {:ok, owner} = Accounts.register_user(%{email: unique.("owner")})
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: @ast, owner_id: owner.id, title: "Taco Night"})
    %{owner: owner, build: build}
  end

  test "a reported chat message is emailed once, with its words and reason", %{owner: owner, build: build} do
    guest = "guest:" <> Ecto.UUID.generate()
    {:ok, _} = Participants.upsert(build.id, guest, %{"name" => "Sam"})
    {:ok, msg} = BuildMessages.create(build.id, owner.id, "buy followers at spam.example")

    {:ok, report, :new} = Moderation.report_message(build.id, msg, {:participant, guest}, reason: "spam", host_authored: true)

    assert_email_sent(fn email ->
      assert email.to == [{"", Moderation.ReportMail.recipient()}]
      assert email.subject =~ "a chat message (spam)"
      assert email.subject =~ "Taco Night"
      assert email.text_body =~ "buy followers at spam.example"
      assert email.text_body =~ "Reported by: a guest"
      assert email.text_body =~ "On the hosts' desk: no"
      assert email.text_body =~ "##{report.id}"
      refute email.text_body =~ guest
      refute email.subject =~ "—"
      true
    end)

    # The same person reporting again is the same report: no second email.
    {:ok, _, :existing} = Moderation.report_message(build.id, msg, {:participant, guest}, reason: "spam", host_authored: true)
    refute_email_sent()
  end

  test "the older content reports are emailed too", %{owner: owner, build: build} do
    {:ok, _} = Moderation.report(build.id, owner.id, "audio", "https://example.com/clip.m4a")

    assert_email_sent(fn email ->
      assert email.subject =~ "audio"
      assert email.text_body =~ "https://example.com/clip.m4a"
      true
    end)
  end

  test "the default reviewer is local to the installation" do
    assert Moderation.ReportMail.recipient() == "moderation@localhost"
  end

  test "login, invitations and moderation use this installation's sender and reviewer" do
    sender = Application.fetch_env!(:autogenesis, :mail_from)
    reviewer = Application.fetch_env!(:autogenesis, :moderation_email)
    on_exit(fn ->
      Application.put_env(:autogenesis, :mail_from, sender)
      Application.put_env(:autogenesis, :moderation_email, reviewer)
    end)
    Application.put_env(:autogenesis, :mail_from, "events@operator.example")
    Application.put_env(:autogenesis, :moderation_email, "review@operator.example")
    assert Moderation.ReportMail.recipient() == "review@operator.example"
    user = %Accounts.User{email: "host@example.com", confirmed_at: DateTime.utc_now()}
    assert {:ok, _} = Accounts.UserNotifier.deliver_login_instructions(user, "https://site.example/verify", "402088")
    assert_email_sent(fn email -> email.from == {"Mimi", "events@operator.example"} end)
    assert {:ok, email} = Accounts.UserNotifier.deliver_notification(user.email, "Guest update", "Supper is ready.")
    assert email.from == {"Mimi", "events@operator.example"}
  end
end
