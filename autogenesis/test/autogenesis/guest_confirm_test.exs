defmodule Autogenesis.GuestConfirmTest do
  @moduledoc """
  UX-AUDIT M1 — a link guest's answer is confirmed by email ONCE IT IS
  SETTLED, in the host's words, with the claim code on the button.

  `deliver/3` is the synchronous half `send/3` runs in a task, so the email
  lands in THIS process's mailbox (Swoosh's test adapter sends to the caller).
  """
  use ExUnit.Case

  import Swoosh.TestAssertions

  alias Autogenesis.{GuestConfirm, Participants, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "gc-owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "guest confirm",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Taco night",
        icon: "🌮"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(10) |> Date.to_iso8601())

    build =
      build.id
      |> Sandbox.get_build!()
      |> Ecto.Changeset.change(start_time: "19:00", location: %{"name" => "Rosa's", "address" => "1 Main St"})
      |> Repo.update!()

    token = "gc-tok-#{System.unique_integer([:positive])}"
    {:ok, p} = Participants.upsert(build.id, token, %{"name" => "Ana", "email" => "ana-#{token}@example.com"})

    {:ok, build: build, token: token, participant: p}
  end

  test "which answer earns which confirmation" do
    assert GuestConfirm.kind_for("going", nil) == "going"
    assert GuestConfirm.kind_for("going", "approved") == "going"
    assert GuestConfirm.kind_for("maybe", nil) == "maybe"
    # Waiting on the host is not a seat, whatever they answered.
    assert GuestConfirm.kind_for("going", "pending") == "pending"
    assert GuestConfirm.kind_for("no", nil) == nil
    assert GuestConfirm.kind_for("clear", nil) == nil
  end

  test "going: the facts, the calendar file, the code on the button, the host on the sender",
       %{build: build, token: token, participant: p} do
    assert {:ok, :sent} = GuestConfirm.deliver(build, token, "going")

    assert_email_sent(fn email ->
      assert email.subject == "Taco night"
      assert email.text_body =~ "You're going to Taco night"
      assert email.text_body =~ "7 PM"
      assert email.text_body =~ "at Rosa's"
      refute email.text_body =~ "1 Main St", "the street does not travel in mail"
      assert email.html_body =~ "invite=#{p.claim_code}"
      assert match?([_ | _], email.attachments), "a going guest gets the calendar file"
      assert email.text_body =~ "The calendar file is attached."
      {name, _} = email.from
      assert name =~ "via Mimi"
    end)

    assert GuestConfirm.sent?(build.id, token)
  end

  # Walk, Journey 34 (Oct 3 2026): a trip whose dates the group was still
  # voting on sent "You're going – Date to be picked … The calendar file is
  # attached" with nothing attached. The sentence rides only with the file.
  test "going with no date yet: no file, and no word of one", %{build: build, token: token} do
    build = build |> Ecto.Changeset.change(next_date: nil, lifecycle_param: nil, start_time: nil) |> Repo.update!()
    assert {:ok, :sent} = GuestConfirm.deliver(build, token, "going")

    assert_email_sent(fn email ->
      assert email.attachments == []
      refute email.text_body =~ "calendar file"
      refute email.html_body =~ "calendar file"
      true
    end)
  end

  test "pending says it is waiting on the host, and carries no calendar file", %{build: build, token: token} do
    assert {:ok, :sent} = GuestConfirm.deliver(build, token, "pending")

    assert_email_sent(fn email ->
      assert email.text_body =~ "one by one"
      refute email.text_body =~ "You're going"
      assert email.attachments == []
    end)
  end

  # WALK-LOG Journey 30: a voter gave an email "so you hear which day is
  # picked" – the lock-in's one line to them, the day in it, no calendar file.
  test "picked tells a voter the day the host locked in", %{build: build, token: token} do
    assert {:ok, :sent} = GuestConfirm.deliver(build, token, "picked")

    assert_email_sent(fn email ->
      assert email.text_body =~ "picked the day"
      assert email.attachments == []
    end)
  end

  test "the host's own words win", %{build: build, token: token} do
    Autogenesis.Words.set(build, "rsvp.email.going", "See you at {title}, {date_and_time}!")
    assert {:ok, :sent} = GuestConfirm.deliver(build, token, "going")
    assert_email_sent(fn email -> assert email.text_body =~ "See you at Taco night" end)
  end

  # UX-AUDIT-2 H2: an account WITHOUT the app got nothing while the link guest
  # beside them got the facts and the calendar file. Push is not configured
  # in this suite, so nobody here "has the app" – which is exactly the
  # account the fix is for.
  test "an account without the app gets the same confirmation, calendar file included", %{build: build} do
    {:ok, guest} =
      Autogenesis.Accounts.register_user(%{
        email: "gc-acct-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    assert {:ok, :sent} = GuestConfirm.deliver(build, to_string(guest.id), "going")

    assert_email_sent(fn email ->
      assert email.to == [{"", guest.email}]
      assert email.text_body =~ "You're going to Taco night"
      assert email.text_body =~ "7 PM"
      refute email.text_body =~ "invite=", "an account opens its own event, no claim code"
      assert match?([_ | _], email.attachments), "the calendar file travels to accounts too"
    end)
  end

  test "an account that muted event emails, a guest with no email, and one who opted out get nothing",
       %{build: build} do
    {:ok, muted} =
      Autogenesis.Accounts.register_user(%{
        email: "gc-muted-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    muted
    |> Ecto.Changeset.change(notification_prefs: %{"event" => %{"email" => false}})
    |> Repo.update!()

    assert GuestConfirm.deliver(build, to_string(muted.id), "going") == :skip

    {:ok, _} = Participants.upsert(build.id, "no-email", %{"name" => "Bo"})
    assert GuestConfirm.deliver(build, "no-email", "going") == :skip

    {:ok, p} = Participants.upsert(build.id, "opted-out", %{"name" => "Cy", "email" => "cy@example.com"})
    p |> Ecto.Changeset.change(email_opt_out: true) |> Repo.update!()
    assert GuestConfirm.deliver(build, "opted-out", "going") == :skip

    assert_no_email_sent()
  end

  # Walk, Journey 36: a neighbour took a night on the meal train and her email
  # said only "your link back" – not which night was hers.
  test "the link back says what they took on – theirs only, the day as people say it", %{build: build, token: token} do
    day = Date.utc_today() |> Date.add(5)
    iso = Date.to_iso8601(day)

    ast = %{
      "initial_screen" => "home",
      "state" => %{
        "nights" => [
          %{"id" => "n1", "on" => iso, "at" => iso <> "T18:00:00", "cook" => "Ana", "cook_key" => token},
          %{"id" => "n2", "on" => Date.to_iso8601(Date.add(day, 1)), "at" => "", "cook" => "Ben", "cook_key" => "someone-else"}
        ]
      },
      "claims" => %{"source" => "nights", "item" => "on", "holder" => "cook", "holder_key" => "cook_key", "at" => "at"},
      "screens" => %{"home" => %{"type" => "Page", "children" => []}}
    }

    build = build |> Ecto.Changeset.change(raw_code: Jason.encode!(ast)) |> Repo.update!()
    assert {:ok, :sent} = GuestConfirm.deliver(build, token, "link")

    assert_email_sent(fn email ->
      assert email.text_body =~ "You're on #{Autogenesis.Announce.long_date(day)} at 6 PM."
      refute email.text_body =~ iso
      refute email.text_body =~ Autogenesis.Announce.long_date(Date.add(day, 1)), "never somebody else's night"
      true
    end)
  end

  test "a date in a sentence is said like one" do
    s = %{"day" => "2026-10-07", "night" => "2026-10-07T18:30:00", "zoned" => "2026-10-07T18:00:00Z"}
    assert Autogenesis.ActionExecutor.inject_text("On $state.day", s) == "On Wed, Oct 7"
    assert Autogenesis.ActionExecutor.inject_text("On $state.night", s) == "On Wed, Oct 7 at 6:30 PM"
    assert Autogenesis.ActionExecutor.inject_text("At $state.zoned", s) == "At 2026-10-07T18:00:00Z"
    assert Autogenesis.Claims.label_text("2026-10-07") == "Wed, Oct 7"
    assert Autogenesis.Claims.label_text("Lasagne") == "Lasagne"
  end

  test "the link-back stands down once a confirmation went, and sends when none did",
       %{build: build, token: token} do
    job = %Oban.Job{args: %{"build_id" => build.id, "token" => token}}

    # Nothing sent yet: the link-back goes out.
    assert :ok = Autogenesis.Workers.GuestLink.perform(job)
    assert_email_sent(fn email -> assert email.text_body =~ "your link back to Taco night" end)

    # And now one has, so a second run is silent.
    assert :ok = Autogenesis.Workers.GuestLink.perform(job)
    assert_no_email_sent()
  end
end
