defmodule Autogenesis.ReachTest do
  @moduledoc """
  CAN WE REACH THIS PERSON, AND DID THEY SEE IT.

  Every count the manager acts on mixes "they are ignoring you" with "they
  never heard you", and those want opposite things done about them. These are
  the facts that separate the two, and each is deliberately one the platform
  can actually know: a pruned push token, a hard email failure, and our own
  read state. Nothing here asks whether a push was delivered or an email
  opened, because neither is knowable.
  """
  use ExUnit.Case

  alias Autogenesis.{Reach, Repo}
  alias Autogenesis.Notifications.Delivery

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email:
          "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  defp delivery(build_id, user_id, read_at) do
    %Delivery{}
    |> Delivery.insert_changeset(%{
      user_id: user_id,
      build_id: build_id,
      message: "an update",
      read_at: read_at,
      inserted_at: DateTime.utc_now()
    })
    |> Repo.insert!()
  end

  describe "push" do
    test "a registered device can be reached; nobody without one can" do
      u = account("reach")
      refute Reach.push?(u.id)

      Autogenesis.Push.register_token(u.id, "tok-#{System.unique_integer([:positive])}", "ios")
      assert Reach.push?(u.id)
    end

    test "a nonsense id is false rather than a crash" do
      refute Reach.push?(nil)
      refute Reach.push?("7")
    end
  end

  describe "email" do
    test "an ordinary address is reachable" do
      assert Reach.email?(account("reach"))
    end

    test "a recorded hard failure makes it unreachable" do
      u = account("reach")
      Reach.note_email_failure(u.id, "550 mailbox unavailable")

      refute Reach.email?(u.id)
      assert %{email_failed_reason: "550 mailbox unavailable"} = Repo.get(Autogenesis.Accounts.User, u.id)
    end

    test "CHANGING THE ADDRESS CLEARS IT — a failure belongs to one address" do
      # Otherwise somebody who fixes a typo stays marked unreachable for ever
      # and the manager quietly stops writing to them.
      u = account("reach")
      Reach.note_email_failure(u.id, "550")
      u = Repo.get(Autogenesis.Accounts.User, u.id)
      refute Reach.email?(u)

      changed =
        u
        |> Autogenesis.Accounts.User.email_changeset(%{
          email: "fixed-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })
        |> Repo.update!()

      assert Reach.email?(changed)
      assert changed.email_failed_at == nil
      assert changed.email_failed_reason == nil
    end

    test "a failure is never written by a cast" do
      # Platform-write only: no user-supplied map can mark somebody unreachable.
      u = account("reach")

      changed =
        u
        |> Autogenesis.Accounts.User.email_changeset(%{
          "email" => "x-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com",
          "email_failed_at" => DateTime.utc_now(),
          "email_failed_reason" => "forged"
        })
        |> Repo.update!()

      assert changed.email_failed_at == nil
    end
  end

  describe "a bounce, from the provider webhook" do
    test "marks whoever owns the address" do
      u = account("reach")
      assert Reach.email?(u)

      Reach.note_bounce(u.email)
      refute Reach.email?(u.id)
    end

    test "a list is one message's recipients, and each is resolved" do
      a = account("reach")
      b = account("reach")

      Reach.note_bounce([a.email, b.email])

      refute Reach.email?(a.id)
      refute Reach.email?(b.id)
    end

    test "an address SECOND to the account still finds the person" do
      # A bounce is a fact about the ADDRESS, and user_by_any_email/1 looks
      # across users.email AND every verified address in user_emails — so a
      # bounce on somebody's other address must still mark them.
      u = account("reach")
      second = "second-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      assert {:ok, _} = Autogenesis.Accounts.add_verified_email(u, second, "invite_claim")

      Reach.note_bounce(second)
      refute Reach.email?(u.id)
    end

    test "an address nobody owns is quiet, not a crash" do
      # The platform mails participants with no account; there is nothing to
      # record against them.
      assert Reach.note_bounce("nobody-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com") == :ok
      assert Reach.note_bounce(nil) == :ok
      assert Reach.note_bounce("") == :ok
      assert Reach.note_bounce([]) == :ok
      assert Reach.note_bounce([nil, 7]) == :ok
    end
  end

  describe "reachable?/1 and channels/1" do
    test "in-app alone is not being reached" do
      u = account("reach")
      Reach.note_email_failure(u.id, "550")
      u = Repo.get(Autogenesis.Accounts.User, u.id)

      assert Reach.channels(u).in_app == true
      refute Reach.reachable?(u)
    end

    test "either channel is enough" do
      u = account("reach")
      assert Reach.reachable?(u)
    end
  end

  describe "unreachable_of/1 — one pass, not one per head" do
    test "names only the people no channel can reach" do
      fine = account("reach")
      no_email = account("reach")
      pushable = account("reach")

      Reach.note_email_failure(no_email.id, "550")
      Reach.note_email_failure(pushable.id, "550")
      Autogenesis.Push.register_token(pushable.id, "tok-#{System.unique_integer([:positive])}", "ios")

      ids = [fine.id, no_email.id, pushable.id]
      assert Reach.unreachable_of(ids) == [no_email.id]
    end

    test "an empty or junk list is empty, never a crash" do
      assert Reach.unreachable_of([]) == []
      assert Reach.unreachable_of(nil) == []
      assert Reach.unreachable_of(["7", nil]) == []
    end
  end

  # "TOLD, AND STILL HOLDING THE OLD ANSWER" WAS TESTED HERE AND IS GONE
  # (owner, Sep 19 2026). The row named guests to a host on the strength of
  # what they had done with a MESSAGE - opened it, or not - and SEND-PLAN
  # section 1 rules that out. Scoped, not absolute: what a guest ANSWERED
  # still reaches the host, which is why every chase test below stands.
  #
  # `Reach` itself is untouched and still tested here: `unseen_since/3` and
  # `unreachable_of/1` have live callers in AutoChase, where they SUPPRESS -
  # do not nag somebody who already looked, do not spend the cap on somebody
  # nobody can reach. Reading a guest to send them LESS is the legitimate
  # use; reading them to tell a host about it is not.


  describe "what auto-chase does with it" do
    test "the store keeps the moment beside the counts, so 'since' is exact" do
      # The chase asks "has anybody looked SINCE the last one", which needs the
      # moment. It rides the row that already holds the counts.
      src = Autogenesis.SourceText.read!("lib/autogenesis/auto_chase.ex")

      assert src =~ "\"at\" => stamp", "the send no longer stamps when it went"
      assert src =~ "defp last_sent_at(", "nothing reads the stamp back"
      assert src =~ "Autogenesis.Reach.unreachable_of()", "the cap is still spent on people nobody can reach"
      assert src =~ "Autogenesis.Reach.unseen_since(", "a repeat still nags whoever already looked"
    end

    test "a row written before the weekly window still reads" do
      # Rows from before the window hold "counts" beside "at"; the reader keeps
      # them rather than dropping everybody's cap on the day it shipped.
      assert Autogenesis.SourceText.read!("lib/autogenesis/auto_chase.ex") =~ "%{\"counts\" => %{} = c} = r ->"
    end
  end

  describe "did they see it" do
    test "a read since the moment counts; one before it does not" do
      u = account("reach")
      build_id = System.unique_integer([:positive])
      since = DateTime.utc_now()

      delivery(build_id, u.id, DateTime.add(since, -600))
      refute Reach.seen_since?(build_id, u.id, since)

      delivery(build_id, u.id, DateTime.add(since, 60))
      assert Reach.seen_since?(build_id, u.id, since)
    end

    test "an unread delivery is not a read one" do
      u = account("reach")
      build_id = System.unique_integer([:positive])
      delivery(build_id, u.id, nil)

      refute Reach.seen_since?(build_id, u.id, DateTime.add(DateTime.utc_now(), -600))
    end

    test "another event's read does not answer for this one" do
      u = account("reach")
      mine = System.unique_integer([:positive])
      theirs = System.unique_integer([:positive])
      delivery(theirs, u.id, DateTime.utc_now())

      refute Reach.seen_since?(mine, u.id, DateTime.add(DateTime.utc_now(), -600))
    end

    test "unseen_since/3 returns the ones who have not, in one pass" do
      read = account("reach")
      unread = account("reach")
      build_id = System.unique_integer([:positive])
      since = DateTime.add(DateTime.utc_now(), -600)

      delivery(build_id, read.id, DateTime.utc_now())
      delivery(build_id, unread.id, nil)

      assert Reach.unseen_since(build_id, [read.id, unread.id], since) == [unread.id]
      assert Reach.unseen_since(build_id, [], since) == []
      assert Reach.unseen_since(build_id, [read.id, unread.id], :not_a_datetime) == []
    end
  end
end
