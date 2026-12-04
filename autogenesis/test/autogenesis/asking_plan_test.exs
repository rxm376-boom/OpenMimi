defmodule Autogenesis.AskingPlanTest do
  @moduledoc """
  ASKING-PLAN (owner, Sep 25 2026) — asking who hasn't answered, and Mimi's
  words, fitted to the event.

    * ONE schedule asks (`AskSchedule`), worked out from the event's own dates
      – no model: early, halfway and the last call, spaced, shrinking on a
      short runway, once a round on a series, for the vote while one is open;
    * the countdown no longer asks the same people the same question;
    * the words are the event's own lines, voiced once per event in the
      background (`VoicePass`), never dropping a fill-in, the host's always
      winning;
    * one message per person per moment on the eve.

  Not async: the model stub is application env.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{AskSchedule, AutoChase, Care, EventBrief, Manager, Repo, Rsvps, Sandbox, VoicePass, Words}
  alias Autogenesis.Workers.LifecycleSweeper

  # ── the schedule (pure) ───────────────────────────────────────────────────

  @start ~D[2026-11-01]

  defp days(inputs, row \\ %{}) do
    inputs |> AskSchedule.plan(row) |> Enum.map(&{&1.moment, Date.diff(&1.date, @start)})
  end

  defp rsvp(runway, extra \\ %{}), do: Map.merge(%{start: @start, answer_by: Date.add(@start, runway), kind: :rsvp, series?: false}, extra)

  describe "the schedule" do
    test "the worked examples: a quarter in (2 to 7 days), halfway, the day before – spaced two days apart" do
      assert days(rsvp(56)) == [{"early", 7}, {"halfway", 28}, {"last", 55}]
      assert days(rsvp(21)) == [{"early", 5}, {"halfway", 10}, {"last", 20}]
      assert days(rsvp(14)) == [{"early", 3}, {"halfway", 7}, {"last", 13}]
      assert days(rsvp(10)) == [{"early", 2}, {"halfway", 5}, {"last", 9}]
      assert days(rsvp(5)) == [{"halfway", 2}, {"last", 4}]
      assert days(rsvp(3)) == [{"last", 2}]
      assert days(rsvp(2)) == [{"last", 1}]
    end

    test "a runway of a day or less asks nobody – the invitation was the ask" do
      assert days(rsvp(1)) == []
      assert days(rsvp(0)) == []
    end

    test "a series round asks the last call, and halfway only on a round two weeks or longer" do
      assert days(rsvp(6, %{series?: true})) == [{"last", 5}]
      assert days(rsvp(13, %{series?: true})) == [{"last", 12}]
      assert days(rsvp(29, %{series?: true})) == [{"halfway", 14}, {"last", 28}]
    end

    test "an open vote with no decide-by asks 3 and 7 days in, then stops" do
      assert days(%{start: @start, answer_by: nil, kind: :vote, series?: false}) == [{"early", 3}, {"last", 7}]
      # With a decide-by, the ordinary runway.
      assert days(%{start: @start, answer_by: Date.add(@start, 10), kind: :vote, series?: false}) == [{"early", 2}, {"halfway", 5}, {"last", 9}]
    end

    test "the host's hand: a moment off, a moment moved – kept relative to answer-by and inside the runway" do
      assert days(rsvp(21), %{"off" => ["halfway"]}) == [{"early", 5}, {"last", 20}]
      assert days(rsvp(21), %{"shift" => %{"last" => %{"before" => 3}}}) == [{"early", 5}, {"halfway", 10}, {"last", 18}]
      # A moved moment is the host's: the spacing rule does not drop it…
      assert days(rsvp(21), %{"shift" => %{"early" => %{"before" => 11}}}) == [{"early", 10}, {"last", 20}]
      # …and a day outside the runway is brought back inside it.
      assert days(rsvp(21), %{"shift" => %{"last" => %{"before" => 400}}}) |> List.last() == {"last", 20}
      assert days(rsvp(21), %{"shift" => %{"early" => %{"before" => 30}}}) |> hd() == {"early", 1}
    end

    test "the same stored row follows a moved event" do
      row = %{"shift" => %{"last" => %{"before" => 3}}}
      assert {"last", 18} = days(rsvp(21), row) |> List.last()
      assert {"last", 27} = days(rsvp(30), row) |> List.last()
    end

    test "answer-by: the deadline inside the runway, a week before a trip leaves, else the day" do
      day = ~D[2026-11-30]
      assert AskSchedule.answer_by(%{rsvp_deadline: "2026-11-20"}, day, @start) == ~D[2026-11-20]
      assert AskSchedule.answer_by(%{rsvp_deadline: "2026-12-05"}, day, @start) == day
      assert AskSchedule.answer_by(%{archetype: "trip"}, day, @start) == ~D[2026-11-23]
      # No room for a week's lead: the day itself.
      assert AskSchedule.answer_by(%{archetype: "trip"}, ~D[2026-11-06], @start) == ~D[2026-11-06]
      assert AskSchedule.answer_by(%{archetype: "gathering"}, day, @start) == day
    end

    test "stamps name the moment, the kind and the day being counted to" do
      inputs = rsvp(21)
      assert AutoChase.stamp(%{moment: "last", kind: :rsvp}, inputs) == "chase:last:2026-11-22"
      assert AutoChase.stamp(%{moment: "early", kind: :vote}, %{start: @start, answer_by: nil}) == "chase:vote_early:2026-11-01"
      assert AutoChase.parse_stamp("chase:vote_early:2026-11-01") == {"early", :vote}
      assert AutoChase.parse_stamp("chase:last:2026-11-22") == {"last", :rsvp}
    end
  end

  # ── the words ─────────────────────────────────────────────────────────────

  describe "the words" do
    test "every ask is a voiced, switchable line of the countdown, in house style, with help for each fill-in" do
      for id <- ~w(ask.early ask.halfway ask.last ask.vote.early ask.vote.halfway ask.vote.last) do
        entry = Words.entry(id)
        assert entry, id
        assert entry.row == "arc"
        assert Words.switchable?(id)
        assert Words.voiced?(id)
        assert Words.check_braces(entry.default, entry.slots) == :ok
        refute entry.default =~ "—"
        refute entry.default =~ ~r/phone|\bapp\b|\bpage\b/i
        for s <- entry.slots, do: assert(Map.has_key?(Words.slot_help(), s), "#{id}: no help for {#{s}}")
      end
    end

    test "the chase's single line and the countdown's asks are gone from the table" do
      for id <- ~w(chase.nudge arc.d7.unsure arc.d1.unsure), do: refute(Words.entry(id), id)
    end

    test "delicate, factual and money lines are never voiced" do
      for id <- ~w(announce.cancel announce.change announce.cancel.paid rsvp.email.removed joining.removed
                   arc.d1.waitlist rsvp.email.going invite.email.subject chase.subject email.open_button room.rsvp.full) do
        refute Words.voiced?(id), id
      end
    end

    test "the last call says why it is the last" do
      t = fn vars -> Words.text(nil, "ask.last", Map.put(vars, "title", "Quiz night")) end
      assert t.(%{"closes" => "it's tomorrow"}) == "Last call for Quiz night – it's tomorrow. Are you coming?"
      assert t.(%{}) == "Last call for Quiz night. Are you coming?"
      assert Words.text(nil, "ask.vote.last", %{"title" => "Quiz night"}) == "Last call to pick a day for Quiz night."
    end

    test "the voice pass's lines are kept only when they keep every fill-in, fit, and are voiced" do
      kept =
        Words.keep_voiced(%{
          "ask.last" => "Final call for {title} — {closes}! You in?",
          "ask.early" => "Coming to the party? Let us know.",
          "announce.cancel" => "{title} is off, boo.",
          "arc.d7" => "📅 {title} is a week out – {secret}",
          "ask.halfway" => String.duplicate("x", 400) <> " {title}",
          "arc.d1" => "⏰ {title} is {how_soon}, friends",
          # How soon it is is a fill-in since UX-AUDIT-12 M2 (a moved line
          # says "in 3 days"), so a line that writes "today" into itself goes.
          "arc.d0" => "🎉 {title} is today!"
        })

      assert kept == %{"ask.last" => "Final call for {title} – {closes}! You in?", "arc.d1" => "⏰ {title} is {how_soon}, friends"}
    end
  end

  # ── against the database ──────────────────────────────────────────────────

  describe "the asks go out" do
    setup :event

    test "the last call reaches the unanswered and the maybes, in the event's line, never with the street", ctx do
      build = ctx.make.(1, 20)
      LifecycleSweeper.sweep_dated([build], noon())

      for who <- [ctx.silent, ctx.maybe] do
        assert [line] = messages(build, who)
        assert line =~ "Last call for Quiz night – it's tomorrow. Are you coming?"
        refute line =~ "Harbour Street"
      end

      # The people coming hear the countdown, not the ask.
      assert [going] = messages(build, ctx.going)
      assert going =~ "Quiz night is tomorrow"
      refute going =~ "Last call"

      # Never the hosts; never the no's.
      refute Enum.any?(messages(build, ctx.owner), &(&1 =~ "Last call for"))
      assert messages(build, ctx.no) == []

      assert [%{"moment" => "last", "kind" => "rsvp", "reached" => 2, "runway" => 21}] = funnel(build, "ask_sent")
      assert "chase:last:#{Date.add(Date.utc_today(), 1)}" in fired(build)

      # Once: a second sweep sends nothing new.
      LifecycleSweeper.sweep_dated([build], noon())
      assert length(messages(build, ctx.silent)) == 1
    end

    test "an early ask is for the unanswered only", ctx do
      # 20-day runway, today is day 5: the early ask.
      build = ctx.make.(15, 5)
      LifecycleSweeper.sweep_dated([build], noon())

      assert [line] = messages(build, ctx.silent)
      assert line =~ "Are you coming to Quiz night?"
      assert messages(build, ctx.maybe) == []
    end

    test "nothing is due, nothing goes – and switched off, nothing goes either", ctx do
      quiet = ctx.make.(15, 6)
      LifecycleSweeper.sweep_dated([quiet], noon())
      assert messages(quiet, ctx.silent) == []

      off = ctx.make.(1, 20)
      {:ok, _} = Autogenesis.Running.set_enabled(off, "arc", false)
      LifecycleSweeper.sweep_dated([off], noon())
      assert messages(off, ctx.silent) == []
    end

    test "an ask switched off in the countdown's words does not go – and the sheet says so", ctx do
      build = ctx.make.(1, 20)
      {:ok, _} = Words.set_on(build, "ask.last", false)
      refute Enum.find(AskSchedule.sheet(build, Date.utc_today())["moments"], &(&1["moment"] == "last"))["on"]

      LifecycleSweeper.sweep_dated([build], noon())
      assert messages(build, ctx.silent) == []

      # The sheet's switch is the same switch, for the RSVP's line and the vote's.
      {:ok, _} = AutoChase.set(build, %{"off" => ["early"]})
      refute Words.on?(build, "ask.early") or Words.on?(build, "ask.vote.early")
      assert Words.on?(build, "ask.last") and Words.on?(build, "ask.vote.last")
    end

    test "the countdown's words sheet titles who each line reaches", ctx do
      build = ctx.make.(15, 3)
      groups = Words.for_row(build, "arc") |> Map.new(&{&1["id"], &1["group"]})

      assert groups["arc.d7"] == "To people coming"
      assert groups["ask.early"] == "To people who haven't answered"
      assert groups["arc.d1.waitlist"] == "To people waiting for a spot"
      assert groups["chase.subject"] == "On Mimi's emails"
      refute Map.has_key?(groups, "ask.vote.early"), "a dated event shows the vote's asks"
      refute Words.switchable?("chase.subject")
    end

    test "the host's words for the ask are the ones that go", ctx do
      build = ctx.make.(1, 20)
      {:ok, _} = Words.set(build, "ask.last", "Last chance for {title} – {closes}!")
      LifecycleSweeper.sweep_dated([build], noon())
      assert [line] = messages(build, ctx.silent)
      assert line =~ "Last chance for Quiz night – it's tomorrow!"
    end

    test "the desk says when Mimi asks next, instead of urging a second message", ctx do
      build = ctx.make.(15, 3)
      asking = EventBrief.asking(build, Date.utc_today())
      assert asking["on"] == true
      assert %{"moments" => [%{"moment" => "early"} | _]} = asking["sheet"]

      facts = EventBrief.build(build.id)
      desk = EventBrief.desk_from(build, facts, 5, %{}, asking, Date.utc_today())

      case Enum.find(desk["rows"], &(&1["id"] == "chase")) do
        nil -> :ok
        row -> assert row["detail"] =~ "Mimi asks them next on" and row["urgent"] == false
      end
    end

    test "an answer given within two days of an ask is counted", ctx do
      build = ctx.make.(1, 20)
      LifecycleSweeper.sweep_dated([build], noon())
      {:ok, _} = Rsvps.set(build.id, to_string(ctx.silent.id), %{"status" => "going"})
      assert [%{"status" => "going", "hours_after" => 0}] = funnel(build, "ask_answered")
    end

    test "a date that locks restarts the runway from that day", ctx do
      build = ctx.make.(10, 20)
      {:ok, _} = Sandbox.set_lifecycle(build.id, "tbd", nil)
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), 10)))
      assert AutoChase.get(build.id)["since"] == Date.to_iso8601(Date.utc_today())
    end
  end

  describe "the host's hand, through the channel" do
    setup :event

    test "a moved day is stored before answer-by, and Back puts it where it fits", ctx do
      build = ctx.make.(15, 3)
      today = Date.utc_today()
      move_to = Date.add(today, 10)

      {:ok, _} = AutoChase.set(build, %{"shift" => %{"last" => %{"before" => Date.diff(Date.add(today, 15), move_to)}}})
      sheet = AskSchedule.sheet(build, today)
      last = Enum.find(sheet["moments"], &(&1["moment"] == "last"))
      assert last["date"] == Date.to_iso8601(move_to)
      assert last["placed"]

      {:ok, _} = AutoChase.set(build, %{"shift" => %{}})
      last = AskSchedule.sheet(build, today)["moments"] |> Enum.find(&(&1["moment"] == "last"))
      assert last["date"] == Date.to_iso8601(Date.add(today, 14))
      refute last["placed"]
    end
  end

  # ── the voice pass ────────────────────────────────────────────────────────

  describe "the voice pass" do
    setup :event

    test "stores what it keeps; a guest gets it; the host's words still win; reset comes back to it", ctx do
      build = ctx.make.(15, 3)

      # The pass asks in three calls at once (LLM-CALLS-PLAN D), each in its
      # own process – so the stub reports to the TEST.
      me = self()

      Application.put_env(:autogenesis, :tool_call_fixture, fn "event_messages", _system, user ->
        send(me, {:voice_asked, user})

        {:ok,
         %{
           "lines" => %{
             "ask.early" => "Pub quiz crew assemble – you in for {title}?",
             "ask.last" => "No {title} fill-in dropped here",
             "announce.cancel" => "Sneaky"
           }
         }, %{input_tokens: 900, output_tokens: 120}}
      end)

      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

      assert {:ok, %{kept: 1}} = VoicePass.run(build, ["Quiz night at The Bell"])
      asked = for _ <- 1..3, do: assert_receive({:voice_asked, user}, 1000) |> elem(1)
      assert Enum.count(asked, &(&1 =~ "ask.early")) == 1
      refute Enum.any?(asked, &(&1 =~ "announce.cancel")), "a plain line was offered to the pass"

      assert Words.text(build, "ask.early", %{"title" => "Quiz night"}) == "Pub quiz crew assemble – you in for Quiz night?"
      assert Words.voiced_already?(build.id)
      # Not the host's: "make this my usual" and Run it again do not count it.
      assert Words.host_texts(build.id) == %{}

      {:ok, _} = Words.set(build, "ask.early", "Coming, {title}-ers?")
      assert Words.text(build, "ask.early", %{"title" => "Quiz"}) == "Coming, Quiz-ers?"
      {:ok, m} = Words.reset(build, "ask.early")
      assert m["text"] == "Pub quiz crew assemble – you in for {title}?"
    end

    # LLM-CALLS-PLAN D (owner, Sep 25 2026): three calls at once instead of
    # one ~30-second call, and the desk waits over the messages until it ends.
    test "three calls, each writing only its own third – every voiced line in exactly one" do
      groups = VoicePass.groups(VoicePass.offer())
      assert length(groups) == 3

      ids = groups |> Enum.flat_map(&Map.keys/1)
      assert Enum.sort(ids) == Enum.sort(Words.voiced_ids())
      assert length(ids) == length(Enum.uniq(ids))

      [countdown, asks, _rest] = groups
      assert Enum.all?(Map.keys(countdown), &String.starts_with?(&1, "arc."))
      assert "ask.early" in Map.keys(asks) and "maybes.ask" in Map.keys(asks)
    end

    test "a line one call wrote for another call's message is not kept; a call that failed keeps its lines", ctx do
      build = ctx.make.(15, 3)

      Application.put_env(:autogenesis, :tool_call_fixture, fn "event_messages", _system, user ->
        cond do
          # The countdown's call fails outright.
          user =~ "arc.d7" ->
            {:error, :timeout}

          # The asks' call answers its own line – and one of the countdown's.
          user =~ "ask.early" ->
            {:ok, %{"lines" => %{"ask.early" => "Quiz crew – you in for {title}?", "arc.d1" => "Tomorrow, {title}!"}}, %{input_tokens: 10, output_tokens: 5}}

          true ->
            {:ok, %{"lines" => %{}}, %{input_tokens: 10, output_tokens: 1}}
        end
      end)

      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

      assert {:ok, %{kept: 1, usage: usage}} = VoicePass.run(build, [])
      assert usage[:input_tokens] == 20
      assert Words.text(build, "ask.early", %{"title" => "Quiz"}) == "Quiz crew – you in for Quiz?"
      refute Words.text(build, "arc.d1", %{"title" => "Quiz"}) =~ "Tomorrow, Quiz!"
    end

    # The Halloween walk (Sep 26 2026): 4 of the 21 lines it "kept" were the
    # platform's own words handed back, and the rest were the platform's line
    # with a costume tacked on. An unchanged line is not a voiced one; and the
    # call is told what each fill-in reads as, so a real rewrite keeps the
    # grammar.
    test "a line handed back unchanged is not kept, and each message says what its fill-ins read as", ctx do
      build = ctx.make.(15, 3)
      me = self()
      unchanged = Words.entry("ask.halfway").default

      Application.put_env(:autogenesis, :tool_call_fixture, fn "event_messages", system, user ->
        send(me, {:voice_asked, system, user})

        if user =~ "ask.early",
          do: {:ok, %{"lines" => %{"ask.early" => "Will we see you at {title}?", "ask.halfway" => "  " <> unchanged}}, %{input_tokens: 10, output_tokens: 5}},
          else: {:ok, %{"lines" => %{}}, %{input_tokens: 10, output_tokens: 1}}
      end)

      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

      assert {:ok, %{kept: 1}} = VoicePass.run(build, [])
      asked = for _ <- 1..3, do: assert_receive({:voice_asked, _, _}, 1000)
      {_, system, countdown} = Enum.find(asked, fn {_, _, u} -> u =~ "arc.d7" end)
      assert countdown =~ "{how_soon} = how soon it is"
      assert system =~ "REWRITE THE WHOLE MESSAGE"
      assert system =~ "never pushy"

      assert Words.text(build, "ask.early", %{"title" => "Quiz"}) == "Will we see you at Quiz?"
      voiced = Sandbox.Store.get_raw(build.id, "words", %{})["voiced"]
      assert Map.keys(voiced) == ["ask.early"]
    end

    test "the desk waits from the queueing until the pass ends, and is told when it does", ctx do
      build = ctx.make.(15, 3)
      Application.put_env(:autogenesis, :tool_call_fixture, fn _, _, _ -> {:error, :timeout} end)
      # Off in the test config; this test is about the queueing itself.
      Application.put_env(:autogenesis, :voice_pass, true)

      on_exit(fn ->
        Application.delete_env(:autogenesis, :tool_call_fixture)
        Application.put_env(:autogenesis, :voice_pass, false)
      end)

      refute VoicePass.writing?(build.id)
      Autogenesis.Workers.VoiceRunner.enqueue(build.id, ["Quiz night"])
      assert VoicePass.writing?(build.id)

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
      :ok = Autogenesis.Workers.VoiceRunner.perform(%Oban.Job{args: %{"build_id" => build.id, "page" => []}})

      refute VoicePass.writing?(build.id)
      assert_receive {:host_chat, "words_voiced", %{}, _team}, 1000
    end

    test "a pass that never reports back stops counting as writing", ctx do
      build = ctx.make.(15, 3)
      old = DateTime.utc_now() |> DateTime.add(-600, :second) |> DateTime.to_iso8601()
      Sandbox.Store.put_quiet(build.id, "voice_writing_since", %{"since" => old})
      refute VoicePass.writing?(build.id)
    end

    test "a pass that did not answer keeps the platform's lines", ctx do
      build = ctx.make.(15, 3)
      Application.put_env(:autogenesis, :tool_call_fixture, fn _, _, _ -> {:error, :timeout} end)
      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

      assert :error = VoicePass.run(build, [])
      refute Words.voiced_already?(build.id)
      assert Words.text(build, "ask.early", %{"title" => "Quiz night"}) =~ "Are you coming to Quiz night?"
    end
  end

  # ── carried over ──────────────────────────────────────────────────────────

  describe "words a host wrote before" do
    setup :event

    test "the chase's one line becomes their words for the asks; the countdown's ask carries to the last call", ctx do
      build = ctx.make.(15, 3)
      Sandbox.Store.put_quiet(build.id, "auto_chase", %{"on" => true, "template" => "Oi – coming or not?", "had" => Date.to_iso8601(Date.utc_today())})
      Sandbox.Store.put_quiet(build.id, "words", %{"texts" => %{"arc.d1.unsure" => "{title} is tomorrow – still in?"}})

      assert Words.text(build, "ask.early", %{"title" => "Quiz night"}) == "Oi – coming or not?"
      assert Words.text(build, "ask.last", %{"title" => "Quiz night"}) == "Quiz night is tomorrow – still in?"

      # Adopted once: a reset really goes back to Mimi's words.
      {:ok, _} = Words.reset(build, "ask.early")
      assert Words.text(build, "ask.early", %{"title" => "Quiz night"}) =~ "Are you coming to Quiz night?"
    end

    test "Mimi's old default is not mistaken for words the host wrote" do
      assert AutoChase.legacy_words(%{"template" => "Quick one – are you coming? Tap to answer, so we know who to expect."}) == nil
      assert AutoChase.legacy_words(%{"template" => "Coming?"}) == "Coming?"
    end
  end

  # ── one message per moment ────────────────────────────────────────────────

  describe "the eve" do
    setup :event

    test "with the plan for tomorrow handed over, the day-before line waits until after it", ctx do
      build = ctx.make.(1, 20)
      assert LifecycleSweeper.slot_minute("d1", build) == 10 * 60
      {:ok, _} = Manager.set(build, %{"act" => %{"on" => true, "roundup" => true}})
      assert LifecycleSweeper.slot_minute("d1", build) == 17 * 60 + 15
    end

    test "when the plan went, the people coming hear nothing twice", ctx do
      build = ctx.make.(1, 20)
      tomorrow = Date.add(Date.utc_today(), 1)
      Sandbox.Store.put_quiet(build.id, "eve_carried", %{"date" => Date.to_iso8601(tomorrow)})
      assert Care.carried_eve?(build.id, tomorrow)

      LifecycleSweeper.sweep_dated([build], DateTime.new!(Date.utc_today(), ~T[18:00:00], "Etc/UTC"))

      refute Enum.any?(messages(build, ctx.going), &(&1 =~ "is tomorrow"))
      assert [%{"kind" => "plan_carried_day_before"}] = funnel(build, "message_merged")
    end

    test "the new sends are allowed funnel events" do
      for e <- ~w(ask_sent ask_answered asking_set voice_pass message_merged), do: assert(e in Autogenesis.Funnel.events(), e)
    end
  end

  # ── helpers ───────────────────────────────────────────────────────────────

  defp noon, do: DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")

  # A quiz night with a crowd in every standing. `make.(days_out, days_had)`
  # opens a fresh one `days_out` days from today, which its guests have had
  # for `days_had` days.
  defp event(_ctx) do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    user = fn tag ->
      {:ok, u} = Autogenesis.Accounts.register_user(%{email: "asking-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      u
    end

    owner = user.("owner")
    going = user.("going")
    maybe = user.("maybe")
    silent = user.("silent")
    no = user.("no")

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

    make = fn days_out, days_had ->
      {:ok, build} = Sandbox.create_build(%{prompt: "quiz", raw_code: raw, owner_id: owner.id, title: "Quiz night", icon: "🎈"})
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(days_out) |> Date.to_iso8601())
      Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(Date.utc_today())})
      Sandbox.Store.put_quiet(build.id, "auto_chase", %{"had" => Date.to_iso8601(Date.add(Date.utc_today(), -days_had))})

      build =
        build.id
        |> Sandbox.get_build!()
        |> Ecto.Changeset.change(
          guest_privacy: "rsvp",
          start_time: "19:00",
          location: %{"name" => "The Bell", "address" => "12 Harbour Street"}
        )
        |> Repo.update!()

      for u <- [going, maybe, silent, no], do: Repo.insert!(%Sandbox.Collaborator{build_id: build.id, user_id: u.id, cohost: false})
      {:ok, _} = Rsvps.set(build.id, to_string(going.id), %{"status" => "going"})
      {:ok, _} = Rsvps.set(build.id, to_string(maybe.id), %{"status" => "maybe"})
      {:ok, _} = Rsvps.set(build.id, to_string(no.id), %{"status" => "no"})
      build
    end

    {:ok, make: make, owner: owner, going: going, maybe: maybe, silent: silent, no: no}
  end

  defp messages(build, user) do
    Repo.all(from d in "notification_deliveries", where: d.build_id == ^build.id and d.user_id == ^user.id and d.topic == "app", select: d.message)
  end

  defp funnel(build, event) do
    Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props)
  end

  defp fired(build) do
    case Sandbox.Store.get_raw(build.id, "lifecycle_fired", nil) do
      %{"keys" => keys} -> keys
      _ -> []
    end
  end
end
