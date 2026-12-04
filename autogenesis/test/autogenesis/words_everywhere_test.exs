defmodule Autogenesis.WordsEverywhereTest do
  @moduledoc """
  THE RULE (owner, Sep 17 2026): if a guest can receive it, the host can read
  and edit it. These are the messages that used to be assembled in their own
  modules and are in `Autogenesis.Words` now – each test changes the words and
  checks the sender uses them, with the facts still filled in by the platform.
  """
  use ExUnit.Case

  alias Autogenesis.{Announce, Commitments, MimiIntro, Sandbox, Words}

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "wordsall-#{unique}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "p",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night",
        lifecycle: "dated",
        lifecycle_param: Date.to_iso8601(Date.add(Date.utc_today(), 10))
      })

    {:ok, build: build}
  end

  test "the change notice", %{build: build} do
    {:ok, _} = Words.set(build, "announce.change", "Heads up, friends – {changes}.")
    draft = Announce.draft(build, %{}, ["time"])
    assert draft =~ "Heads up, friends –"
    refute draft =~ "{changes}"
  end

  test "calling it off keeps the host's reason word for word", %{build: build} do
    {:ok, _} = Words.set(build, "announce.cancel", "Bad news: {title} is off. {reason}")
    assert Announce.cancel_draft(build, "the venue flooded") == "Bad news: Taco Night is off. the venue flooded."
  end

  test "back on", %{build: build} do
    {:ok, _} = Words.set(build, "announce.restore", "We're back! {title} is on.")
    assert Announce.restore_draft(build) =~ "We're back! Taco Night is on."
  end

  test "the reminder to someone who took something on (pure, from the brief)" do
    person = %{key: "7", name: "Ana", lines: ["you're bringing the ice"]}
    facts = %{when_line: "It's tomorrow at 7 PM", words: %{"nudge.reminder" => "Ana! Don't forget – {commitments}. {when}"}}

    assert Commitments.message(person, facts) == "Ana! Don't forget – you're bringing the ice. It's tomorrow at 7 PM."
    # Without the host's words, Mimi's.
    assert Commitments.message(person, %{when_line: "It's tomorrow at 7 PM"}) =~ "Quick reminder – you're bringing the ice."
  end

  # WALK-LOG journey 3: "You hit the number" is a job Mimi may do by herself,
  # and it was the one guest message on the jobs screen the host could not
  # read or change first.
  test "the target reached, both kinds, and the job opens its words", %{build: build} do
    today = Date.utc_today()
    people = %{build | outcome_kind: "headcount", outcome_target: 10}
    facts = %{outcome: %{met?: true, line: "12 of 10 coming"}, words: %{"met.headcount" => "{title} is happening! Thank you all."}}

    assert [%{proposal: %{draft: "Taco Night is happening! Thank you all."}}] = Autogenesis.Watchers.met(facts, people, today)
    assert [%{proposal: %{draft: mimi}}] = Autogenesis.Watchers.met(Map.delete(facts, :words), people, today)
    assert mimi == "Taco Night is on – we have the numbers. Thanks for saying yes, see you there."

    money = %{build | outcome_kind: "amount", outcome_target: 500}
    facts = %{outcome: %{met?: true, line: "$520 of $500"}, words: %{"met.amount" => "{total}! Thank you."}}
    assert [%{proposal: %{draft: "$520 of $500! Thank you."}}] = Autogenesis.Watchers.met(facts, money, today)

    assert Words.speaks?("watch:met")
  end

  test "Mimi's hello", %{build: build} do
    {:ok, _} = Words.set(build, "mimi.hello", "Hey! Mimi here, helping out with {event}.")
    assert MimiIntro.line(build) == "Hey! Mimi here, helping out with Taco Night."
  end

  test "the invitation, you're in, and the waitlist all read the table", %{build: build} do
    {:ok, _} = Words.set(build, "invite.email.subject", "Come to {title}!")
    assert Words.text(build, "invite.email.subject", %{"title" => "Taco Night"}) == "Come to Taco Night!"

    for id <- ~w(invite.email.intro invite.account joining.approved waitlist.admitted) do
      assert Words.entry(id), "#{id} is not in the table"
    end
  end

  test "every message previews with this event's details, and none is empty", %{build: build} do
    for row <- ["watch:announce", "watch:roundup", "watch:nudge"] ++ Words.notice_rows() do
      msgs = Words.for_row(build, row)
      assert msgs != [], "#{row} has nothing to show"

      for m <- msgs do
        assert is_binary(m["preview"]) and m["preview"] != "", "#{m["id"]} previews nothing"
        refute m["preview"] =~ ~r/\{[a-z_]+\}/, "#{m["id"]} left a slot unfilled"
        refute m["preview"] =~ "—", "#{m["id"]} has an em dash"
      end
    end
  end
end
