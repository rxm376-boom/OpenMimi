defmodule Autogenesis.GuestLineTest do
  @moduledoc """
  MESSAGES-PLAN (owner, Sep 25 2026): a guest's private line to the hosts.
  Only a guest starts one; it lives in Messages → Guests, not on the desk;
  Mimi answers it only when the host handed her the questions job, and only
  with a saved answer. Each rule is pinned beside the case it must leave
  alone, so a fix that switched the whole line off cannot pass.
  (Replaces host_started_thread_test.exs – a host writing first is retired.)
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{HostMessages, Participants, Repo, Sandbox}

  @ast Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :tool_call_fixture)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "gl-#{tag}-#{uniq()}@example.com"})
    u
  end

  defp event do
    owner = account("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "gl", raw_code: @ast, owner_id: owner.id, title: "Taco night", icon: "🌮"})
    {build, owner}
  end

  defp guest(build, name) do
    token = "guest:gl-#{uniq()}"
    {:ok, _} = Participants.upsert(build.id, token, %{"name" => name})
    token
  end

  defp funnel(build_id, event) do
    from(e in "funnel_events", where: e.build_id == ^build_id and e.event == ^event, select: e.props)
    |> Repo.all()
  end

  defp pushed_to(user_id, build_id) do
    from(d in Autogenesis.Notifications.Delivery, where: d.user_id == ^user_id and d.build_id == ^build_id, select: {d.message, d.data})
    |> Repo.all()
  end

  defp hand_questions_to_mimi(build) do
    Sandbox.Store.put_quiet(build.id, "manager", %{"act" => %{"on" => true, "questions" => true}})
  end

  defp run_match(build, msg) do
    Autogenesis.Workers.AnswerMatch.perform(%Oban.Job{
      args: %{"build_id" => build.id, "key" => "private:#{msg.id}", "text" => msg.body, "private_message_id" => msg.id}
    })
  end

  describe "only a guest starts one" do
    test "a host cannot write first; once the guest has written, the host answers (the pair)" do
      {build, owner} = event()
      token = guest(build, "Mo")

      assert {:error, words} = HostMessages.reply(build, owner.id, token, "See you there")
      assert words =~ "Only a guest can start"
      assert HostMessages.thread(build.id, token) == []
      assert [%{"reason" => "guest_first"}] = funnel(build.id, "host_thread_refused")

      assert {:ok, _} = HostMessages.ask(build, token, nil, "Can I bring my kid?")
      assert {:ok, _} = HostMessages.reply(build, owner.id, token, "Of course!")
      assert [%{"from" => "guest"}, %{"from" => "host"}] = HostMessages.thread(build.id, token)
    end

    test "the send-to-hand-picked-people path is gone from the channel" do
      src = File.read!("lib/autogenesis_web/channels/build_channel.ex")
      refute src =~ ~s(handle_in("notify_members")
      refute src =~ "put_private_line"
    end
  end

  describe "it lives in Messages, not on the desk" do
    test "the hosts are pushed, opening Messages → Guests; no desk row" do
      {build, owner} = event()
      token = guest(build, "Priya")

      assert {:ok, _} = HostMessages.ask(build, token, nil, "Is the paella shellfish-free?", "rsvp_note")

      assert [{line, data}] = pushed_to(owner.id, build.id)
      assert line =~ "Priya added a note for you"
      assert data["open"] == "messages" and data["tab"] == "guests" and data["member_key"] == token

      facts = Autogenesis.EventBrief.build(build.id)
      assert Enum.any?(facts.open_questions, &(&1[:source] == :private)), "the brief still carries it for Mimi"
      assert Autogenesis.Watchers.questions(facts, build, Date.utc_today()) == nil
    end

    test "Guests lists every guest who wrote, newest first, waiting until answered" do
      {build, owner} = event()
      a = guest(build, "Ana")
      b = guest(build, "Ben")

      {:ok, _} = HostMessages.ask(build, a, nil, "First")
      {:ok, _} = HostMessages.ask(build, b, nil, "Second")

      assert [%{"member_key" => ^b, "name" => "Ben", "waiting" => true}, %{"member_key" => ^a, "waiting" => true}] =
               HostMessages.threads(build.id)

      assert HostMessages.waiting_count(build.id) == 2
      {:ok, _} = HostMessages.reply(build, owner.id, a, "Answer")

      assert [%{"member_key" => ^a, "waiting" => false, "from" => "host"}, %{"member_key" => ^b}] = HostMessages.threads(build.id)
      assert HostMessages.waiting_count(build.id) == 1
    end
  end

  describe "Mimi answers only when the host said she may" do
    test "with the questions job off: the hosts are pushed at once and no pick is queued" do
      {build, owner} = event()
      {:ok, _} = Autogenesis.Answers.save(build, %{"q" => "Parking?", "a" => "Behind the hall."})
      token = guest(build, "Lee")

      {:ok, _} = HostMessages.ask(build, token, nil, "Where do I park?")
      assert [_] = pushed_to(owner.id, build.id)

      # And the desk's matching never runs either: no suggestion, no call.
      Autogenesis.Answers.ensure_matches(build, HostMessages.open(build.id))
      refute Repo.exists?(from(j in Oban.Job, where: j.worker == "Autogenesis.Workers.AnswerMatch" and fragment("?->>'build_id' = ?", j.args, ^to_string(build.id))))
    end

    test "with it on: a saved answer that fits goes to the guest in the host's words, and the hosts aren't pushed" do
      {build, owner} = event()
      {:ok, saved} = Autogenesis.Answers.save(build, %{"q" => "Parking?", "a" => "Behind the hall."})
      hand_questions_to_mimi(build)
      token = guest(build, "Lee")

      {:ok, msg} = HostMessages.ask(build, token, nil, "Where do I park?")
      assert pushed_to(owner.id, build.id) == [], "nothing for the hosts yet – Mimi is looking"

      Application.put_env(:autogenesis, :tool_call_fixture, fn "pick_answer", _s, _u -> {:ok, %{"answer_id" => saved["id"]}, %{}} end)
      run_match(build, msg)

      assert [%{"from" => "guest"}, %{"from" => "host", "body" => "Behind the hall.", "by_mimi" => true}] = HostMessages.thread(build.id, token)
      assert pushed_to(owner.id, build.id) == []
      assert HostMessages.waiting_count(build.id) == 0
    end

    test "with it on and nothing fits: the hosts hear about it then (the pair)" do
      {build, owner} = event()
      {:ok, _} = Autogenesis.Answers.save(build, %{"q" => "Parking?", "a" => "Behind the hall."})
      hand_questions_to_mimi(build)
      token = guest(build, "Lee")

      {:ok, msg} = HostMessages.ask(build, token, nil, "Can I bring a cake?")
      Application.put_env(:autogenesis, :tool_call_fixture, fn "pick_answer", _s, _u -> {:ok, %{"answer_id" => "none"}, %{}} end)
      run_match(build, msg)

      assert [{line, _}] = pushed_to(owner.id, build.id)
      assert line =~ "Lee asked you"
      assert [%{"from" => "guest"}] = HostMessages.thread(build.id, token)
    end
  end

  describe "a desk row's Nudge opens the composer with words in it" do
    test "each nudge row gets its written-out words; a row with words keeps them; other rows are left alone" do
      {build, _owner} = event()
      facts = %{when_line: "Sat 12 Oct"}

      rows = [
        %{"id" => "chase", "action" => %{"kind" => "nudge", "audience" => "not_responded", "count" => 5}},
        %{"id" => "vote", "action" => %{"kind" => "nudge", "audience" => "not_voted", "topic" => "chase"}},
        %{"id" => "unclaimed", "action" => %{"kind" => "nudge", "audience" => "everyone", "topic" => "unclaimed", "items" => ["chairs", "ice"]}},
        %{"id" => "mine", "action" => %{"kind" => "nudge", "audience" => "going", "draft" => "My own words"}},
        %{"id" => "other", "action" => %{"kind" => "act", "verb" => "admit_next"}}
      ]

      by_id = AutogenesisWeb.BuildChannel.Hosting.with_nudge_words(rows, build, facts) |> Map.new(&{&1["id"], &1["action"]})

      # ASKING-PLAN §2: an ask Mimi also sends opens on the event's own line
      # for it, so the desk and Mimi speak with one voice.
      assert by_id["chase"]["draft"] == Autogenesis.Words.text(build, "ask.halfway", %{"title" => "Taco night"})
      assert by_id["vote"]["draft"] =~ "picking a day", "a vote is asked for as a vote, not an RSVP"
      assert by_id["unclaimed"]["draft"] =~ "chairs"
      assert by_id["mine"]["draft"] == "My own words"
      refute Map.has_key?(by_id["other"], "draft")
    end
  end

  describe "a reply to a one-way message" do
    test "opens the guest's line with the message they got in it" do
      {build, owner} = event()
      ana = account("ana")
      Sandbox.add_member(build, ana.id, "invite")
      bid = Autogenesis.SentMessages.new_id()

      {:ok, _} =
        %Autogenesis.Notifications.Delivery{}
        |> Ecto.Changeset.change(%{
          user_id: ana.id,
          build_id: build.id,
          topic: "lifecycle",
          message: "Doors open at 7 – bring a chair.",
          data: %{"broadcast_id" => bid},
          inserted_at: DateTime.utc_now()
        })
        |> Repo.insert()

      AutogenesisWeb.BuildChannel.Access.log_broadcast(build.id, owner.id, "Doors open at 7 – bring a chair.", "going", nil, nil, broadcast_id: bid)

      assert {:ok, _} = HostMessages.ask_about(build, to_string(ana.id), "Can I come at 8?", bid)

      assert [
               %{"from" => "host", "source" => "broadcast", "body" => "Doors open at 7 – bring a chair."},
               %{"from" => "guest", "source" => "alert_reply", "body" => "Can I come at 8?"}
             ] = HostMessages.thread(build.id, to_string(ana.id))

      # Somebody else's send is not theirs to quote: only their own copy counts.
      {:ok, _} = HostMessages.ask_about(build, to_string(ana.id), "And another thing", "not-a-real-send")
      assert length(HostMessages.thread(build.id, to_string(ana.id))) == 3
    end
  end
end
