defmodule Autogenesis.WordsTest do
  @moduledoc """
  WORDS-PLAN — every sentence Mimi sends a guest by herself is in ONE table the
  host can read, change and test. Pinned here:

    * THE TABLE HOLDS ITSELF — every default uses only its own slots, sits on a
      row "Runs by itself" actually lists, and wears en dashes.
    * THE SENDERS READ IT — Mimi's defaults are what they always were, and a
      host's words reach the guest in their place.
    * A HOST'S TEXT CANNOT BECOME A READ — a `$binding` is refused, because
      `notify_all` resolves bindings in every message it sends.
    * A PAGE AUTOMATION'S WORDS round-trip through the tree with their
      bindings intact.
  """
  use ExUnit.Case

  # UX-AUDIT-2 M1: every send now waits for its slot on the owner's clock
  # (10 AM, 9 AM on the day, noon for the wrap), so a sweep run at the real
  # clock sends nothing before breakfast. The sweep is run at midday UTC –
  # the owner here has no zone and no offset, so that is their midday too.
  defp noon, do: DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")

  alias Autogenesis.{Repo, Room, Sandbox, Words}
  alias Autogenesis.Workers.LifecycleSweeper

  describe "the table (pure)" do
    test "every default uses only the slots it declares, in house style" do
      for {id, meta} <- Words.table(), Map.has_key?(meta, :default) do
        assert Words.check_braces(meta.default, meta.slots) == :ok, "#{id} uses a slot it does not declare"
        refute meta.default =~ "—", "#{id} carries an em dash"
        refute Words.binding?(meta.default), "#{id} carries a $binding"
      end
    end

    # Or one of the notice rows the desk lists under "Other messages guests
    # get" (Sep 17 2026: every message a guest can receive is in this table,
    # and some belong to no job).
    test "every row a message names is a row the desk can open" do
      rows =
        ["arc"] ++
          Enum.map(Room.kinds(), &("room:" <> &1)) ++
          Enum.map(Autogenesis.Running.families(), &("watch:" <> &1)) ++
          Words.notice_rows()

      for {id, meta} <- Words.table() do
        assert meta.row in rows, "#{id} belongs to #{meta.row}, which the desk cannot open"
      end
    end

    test "every notice row has something in it" do
      for row <- Words.notice_rows() do
        assert Enum.any?(Words.table(), fn {_, m} -> m.row == row end), "#{row} is empty"
      end
    end

    test "a missing slot leaves no stray space or punctuation" do
      assert Words.fill("Rain {day}. Bring a coat", %{}) == "Rain. Bring a coat"
      assert Words.fill("{count} photos landed.", %{count: 3}) == "3 photos landed."
      assert Words.fill("Wrap on {title} – {rounds}.", %{"title" => "Quiz"}) == "Wrap on Quiz."
    end

    test "Mimi's own words are unchanged for the pure callers" do
      assert LifecycleSweeper.msg_week("Game night") == "📅 Game night is a week away"
      assert LifecycleSweeper.msg_wrap("Game night") == "That's a wrap on Game night"
      assert LifecycleSweeper.msg_series_wrap("Run club", 12, "Week") == "That's a wrap on Run club – 12 weeks, and that's the lot"
      assert LifecycleSweeper.msg_series_wrap("Run club", 1, "Week") == "That's a wrap on Run club – that was the last one"
      assert Autogenesis.Commitments.own_line(%{lines: ["you're driving", "you're on ice"]}) ==
               "Quick reminder – you're driving and you're on ice."
    end

    test "the room says what it said, and no longer calls a mild day hot" do
      assert Room.line("rsvp", %{going: 10, spots_left: nil}) == {"rsvp:going:10", "10 people are coming."}
      assert Room.line("rsvp", %{going: 9, spots_left: 1}) == {"rsvp:spots:1", "One spot left."}
      assert Room.line("claims", %{open: 2, total: 5}) == {"claims:left:2", "2 still open on the list."}
      assert Room.line("epochs", %{round: 2}) == {"epochs:2", "Round 2 is open."}

      assert Room.line("conditions", %{high: 34, unit: "°C", day: "2026-09-20"}) ==
               {"conditions:heat:2026-09-20", "It's going to be hot – 34°C on the day."}

      assert Room.line("conditions", %{high: 21, unit: "°C", day: "2026-09-20"}) == nil
      assert Room.line("conditions", %{high: 80, unit: "°F", day: "2026-09-20"}) == nil
    end

    # `after_suffix` matched only the bare "wrap" while the sweep handed it
    # "wrap:<date>", so the day-after photo ask never went out once.
    #
    # The wrap's tail now carries a SECOND sentence (UX-AUDIT-9 L1): the
    # follow offer, which is the only mention the one delivery that reaches
    # everyone — the silent included — ever makes of "Hear about <host>'s next
    # events". Asserted as a prefix + a contains so the two halves are pinned
    # independently and neither can quietly absorb the other.
    test "the wrap's photo ask is attached, with or without its date" do
      gathering = %{archetype: "gathering", raw_code: nil, photo_drop: true}
      tail = LifecycleSweeper.tail_for(gathering, :after)

      assert String.starts_with?(tail, " – add the photos you took while they're fresh")
      assert tail =~ "next one? It's on the event."
    end

    test "a repeat's round has its own name in the room" do
      weekly = %{lifecycle: "recurring", lifecycle_param: "weekly:thu", id: nil}
      assert Room.line(weekly, "epochs", %{round: 3}) == {"epochs:3", "Week 3 is open."}
    end

    test "host overrides carried as a fact render in their place, and fall back when empty" do
      overrides = %{"weather.heat" => "Scorcher {day}: {high}. Hats on!"}
      vars = %{"day" => "Saturday", "high" => "35°C"}

      assert Words.render(overrides, "weather.heat", vars) == "Scorcher Saturday: 35°C. Hats on!"
      assert Words.render(%{"weather.heat" => "{day}"}, "weather.heat", %{}) =~ "It's going to be hot"
      assert Words.render(nil, "weather.heat", vars) =~ "It's going to be hot Saturday – high of 35°C."
    end

    test "an automation's bindings show as braces and keep distinct names" do
      assert Autogenesis.Automations.displayable("Hi $state.name – $state.count left, $action_payload.name") ==
               {"Hi {name} – {count} left, {name2}",
                [{"name", "$state.name"}, {"count", "$state.count"}, {"name2", "$action_payload.name"}]}
    end
  end

  describe "the host's side" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      register = fn tag ->
        {:ok, u} =
          Autogenesis.Accounts.register_user(%{
            email: "words-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
          })

        u
      end

      owner = register.("owner")

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "words",
          raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
          owner_id: owner.id,
          title: "Game night",
          icon: "🎲"
        })

      {:ok, build: Sandbox.get_build!(build.id), owner: owner, register: register}
    end

    test "set, read back, refuse, reset", %{build: build} do
      assert {:ok, m} = Words.set(build, "arc.d7", "  One week until {title}!  ")
      assert m["text"] == "One week until {title}!"
      assert m["custom"] == true
      assert m["preview"] =~ "One week until Game night!"
      # Stamped the way a guest sees it.
      assert m["preview"] =~ ~r/^Mimi(, for .+)?: /

      assert Words.text(build, "arc.d7", %{"title" => "Game night"}) == "One week until Game night!"

      assert {:error, msg} = Words.set(build, "arc.d7", "See you {when}")
      assert msg =~ "{when}"
      assert msg =~ "{title}"

      assert {:error, _} = Words.set(build, "arc.d7", "Hi $member.1.email")
      assert {:error, _} = Words.set(build, "arc.d7", String.duplicate("a", 400))

      assert {:ok, back} = Words.reset(build, "arc.d7")
      assert back["custom"] == false
      assert Words.text(build, "arc.d7", %{"title" => "Game night"}) == "📅 Game night is a week away"
    end

    test "typing Mimi's own words back stores nothing", %{build: build} do
      assert {:ok, _} = Words.set(build, "room.rsvp.full", "That was the last spot – we're full.")
      assert Words.overrides(build.id) == %{}
    end

    test "a row's sheet lists its messages with a real preview", %{build: build} do
      msgs = Words.for_row(build, "arc")
      assert Enum.map(msgs, & &1["id"]) |> Enum.take(2) == ["arc.d7", "arc.d1"]
      assert Enum.all?(msgs, &is_binary(&1["preview"]))
      # A job that tells only the host sends guests nothing to read.
      assert Words.for_row(build, "watch:access") == []
      # The change notice is in the table now (Sep 17 2026), previewed.
      # UX-AUDIT-4 L3: its email subject sits beside it, in the same row.
      # UX-AUDIT-5 M2: and the question a moved day asks, between the two.
      # ROUND-DAY-PLAN: and the announcement when the day ARRIVES, with its
      # own subject, before the change notice's.
      assert [
               %{"id" => "announce.change", "preview" => p},
               %{"id" => "announce.change.still_coming", "preview" => q},
               %{"id" => "announce.day", "preview" => d},
               %{"id" => "announce.day.subject"},
               %{"id" => "announce.change.subject", "preview" => s}
             ] = Words.for_row(build, "watch:announce")

      assert d =~ ~r/Game night is on .+\. Still coming on .+\?$/

      assert p =~ "Change of plan for"
      assert q =~ ~r/^Still coming on .+\?$/
      assert s == "Game night – change of plan"
    end

    test "the countdown sends the host's words", %{build: build, register: register} do
      member = register.("member")
      Repo.insert!(%Autogenesis.Sandbox.Collaborator{build_id: build.id, user_id: member.id, cohost: false})

      tomorrow = Date.add(Date.utc_today(), 1)
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(tomorrow))
      build = Sandbox.get_build!(build.id)
      Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(Date.utc_today())})

      {:ok, _} = Words.set(build, "arc.d1", "Tomorrow's the night – {title}!")
      LifecycleSweeper.sweep_dated([build], noon())

      import Ecto.Query

      messages =
        Repo.all(
          from d in "notification_deliveries",
            where: d.build_id == ^build.id and d.user_id == ^member.id,
            select: d.message
        )

      assert Enum.any?(messages, &(&1 =~ "Tomorrow's the night – Game night!"))
    end

    # Its reply always said "Everyone who answered has been told" and nothing
    # was sent: a call-off Mimi made herself left guests holding a live event.
    test "Mimi calling it off tells the guests", %{build: build, register: register} do
      member = register.("offmember")
      Repo.insert!(%Autogenesis.Sandbox.Collaborator{build_id: build.id, user_id: member.id, cohost: false})

      assert {:ok, summary} = Autogenesis.Manager.run(build, "call_off", %{"reason" => "Not enough of us could make it"}, auto: true)
      assert summary =~ "told"

      import Ecto.Query

      messages =
        Repo.all(from d in "notification_deliveries", where: d.build_id == ^build.id and d.user_id == ^member.id, select: d.message)

      assert Enum.any?(messages, &(&1 =~ "Game night is off."))
    end

    test "a test goes to the host alone, stamped as guests see it", %{build: build, owner: owner} do
      assert {:ok, line} = Words.test(build, "room.rsvp.going", owner.id, "{count} of us so far!")
      assert line =~ "of us so far!"
      assert {:error, _} = Words.test(build, "room.rsvp.going", owner.id, "{nope}")

      import Ecto.Query

      assert [%{"kind" => "words_test"}] =
               Repo.all(
                 from d in "notification_deliveries",
                   where: d.build_id == ^build.id and d.user_id == ^owner.id,
                   select: d.data
               )
    end

    test "a page automation's words round-trip through the tree", %{build: build} do
      ast = %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "state" => %{"name" => "Sam"},
        "scheduled_actions" => [%{"id" => "s1", "action_id" => "nudge", "every_minutes" => 1440}],
        "actions" => %{
          "nudge" => %{
            "type" => "sequence",
            "steps" => [%{"type" => "notify_all", "message" => "Hi $state.name, the quiz is on"}]
          }
        }
      }

      raw = Jason.encode!(ast)
      {:ok, _} = Sandbox.update_build(build, %{raw_code: raw})
      Autogenesis.Builds.sync_schedules(build.id, raw)

      assert [m] = Autogenesis.Automations.messages(build.id, "scheduled", "s1")
      assert m.text == "Hi {name}, the quiz is on"
      assert m.editable

      assert {:error, _} = Autogenesis.Automations.set_message(build.id, "scheduled", "s1", 0, "Hi $state.secret")
      assert {:error, _} = Autogenesis.Automations.set_message(build.id, "scheduled", "s1", 0, "Hi {who}")
      assert :ok = Autogenesis.Automations.set_message(build.id, "scheduled", "s1", 0, "Quiz tonight, {name}!")

      saved = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
      assert get_in(saved, ["actions", "nudge", "steps"]) == [%{"type" => "notify_all", "message" => "Quiz tonight, $state.name!"}]

      assert [%{"id" => "auto:scheduled:s1:0", "text" => "Quiz tonight, {name}!"}] =
               Words.for_row(Sandbox.get_build!(build.id), "auto:scheduled:s1")
    end

    # UX-AUDIT-10 M1. A sentence a guest reads after tapping something was in
    # no sheet anywhere: `message_root/4` knew a schedule's action, a
    # reminder's `do` and a trigger's `do`, and a notify hanging off an
    # ordinary button is in none of those. It went out under the host's
    # event's name and the first person to read it was the guest it landed on.
    test "the page's own sends are listed, and the host can rewrite them", %{build: build} do
      ast = %{
        "initial_screen" => "home",
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Button", "label" => "Turn it down", "action_id" => "decline_offer"}]
          }
        },
        "state" => %{"price" => 20},
        # A schedule's action is listed under `auto:scheduled:*` already – the
        # same sentence under two ids is two places to change it and one of
        # them wrong, so this one must NOT appear among the page's sends.
        "scheduled_actions" => [%{"id" => "s1", "action_id" => "nudge", "every_minutes" => 1440}],
        "actions" => %{
          "nudge" => %{"type" => "notify_all", "message" => "The sale is on"},
          "decline_offer" => %{
            "type" => "notify",
            "to" => "$action_payload.created_by",
            "message" => "Your offer wasn't accepted – it's still up at $state.price."
          },
          "tell_me" => %{"type" => "notify", "to" => "$owner", "message" => "Somebody made an offer"}
        }
      }

      raw = Jason.encode!(ast)
      {:ok, _} = Sandbox.update_build(build, %{raw_code: raw})
      Autogenesis.Builds.sync_schedules(build.id, raw)

      sends = Autogenesis.Automations.page_sends(build.id)
      ids = Enum.map(sends, & &1["id"])

      assert ids == ["auto:action:decline_offer"]
      # The control's own words, so the host reads the row as they built it.
      assert [%{"title" => "Turn it down", "detail" => detail}] = sends
      assert detail =~ "when somebody taps “Turn it down”"

      # And the sheet reads and rewrites it like any other automation's.
      build = Sandbox.get_build!(build.id)
      assert [m] = Words.for_row(build, "auto:action:decline_offer")
      assert m["text"] == "Your offer wasn't accepted – it's still up at {price}."

      assert {:ok, _} =
               Words.set(build, "auto:action:decline_offer:0", "I'm holding out for {price} for now – thanks for asking!")

      saved = Jason.decode!(Sandbox.get_build!(build.id).raw_code)

      assert get_in(saved, ["actions", "decline_offer", "message"]) ==
               "I'm holding out for $state.price for now – thanks for asking!"
    end

    # A conditional's `on_true` holds INLINE actions (silent-auction nests them
    # three deep), and the walk stopped at the conditional – so a message sent
    # from inside a branch was in no sheet and read as reaching nobody. The
    # corpus has exactly one such notify and it goes to the host, which is why
    # nothing surfaced it; a generated page is where it would have bitten.
    test "a message inside a conditional branch is found, listed and rewritable", %{build: build} do
      ast = %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "state" => %{"open" => true},
        "actions" => %{
          "place_bid" => %{
            "type" => "conditional",
            "condition" => "$state.open",
            "on_true" => [
              %{
                "type" => "conditional",
                "condition" => "$local.amount > $state.high_bid",
                "on_true" => [
                  %{"type" => "notify", "to" => "$state.high_bidder", "message" => "You've been outbid."}
                ],
                "on_false" => [
                  %{"type" => "notify", "to" => "$context.caller_id", "message" => "That's under the current bid."}
                ]
              }
            ]
          }
        }
      }

      raw = Jason.encode!(ast)
      {:ok, _} = Sandbox.update_build(build, %{raw_code: raw})

      assert [%{"count" => 2}] = Autogenesis.Automations.page_sends(build.id)

      build = Sandbox.get_build!(build.id)
      assert [a, b] = Words.for_row(build, "auto:action:place_bid")
      assert a["text"] == "You've been outbid."
      assert b["text"] == "That's under the current bid."

      # The path has to stay exact through the branches, or a rewrite lands on
      # the wrong string – which is the failure that matters here.
      assert {:ok, _} = Words.set(build, "auto:action:place_bid:1", "Someone's ahead of you – have another go?")
      saved = Jason.decode!(Sandbox.get_build!(build.id).raw_code)

      branch = fn side ->
        get_in(saved, ["actions", "place_bid", "on_true", Access.at(0), side, Access.at(0), "message"])
      end

      assert branch.("on_false") == "Someone's ahead of you – have another go?"
      assert branch.("on_true") == "You've been outbid."
    end

    # A forked audience surface is the view LINK GUESTS see, so its sends are
    # the last ones that should be missing from a list of what guests receive.
    # Read here, changed where that view is edited – the answer a forked
    # schedule already gives.
    test "a forked surface's sends are listed, readable, and point at their own view", %{build: build} do
      action = fn msg ->
        %{"type" => "notify", "to" => "$action_payload.member", "message" => msg}
      end

      base = %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "state" => %{},
        "actions" => %{"tell_them" => action.("You're on the list.")}
      }

      ast = Map.put(base, "audiences", %{"external" => Map.put(base, "actions", %{"tell_them" => action.("You're in!")})})

      {:ok, _} = Sandbox.update_build(build, %{raw_code: Jason.encode!(ast)})

      rows = Autogenesis.Automations.page_sends(build.id)
      assert Enum.map(rows, & &1["id"]) == ["auto:action:tell_them", "auto:action:tell_them@external"]

      assert [_, forked] = rows
      assert forked["surface"] == "external"
      assert forked["detail"] =~ "On the external view of your page."

      build = Sandbox.get_build!(build.id)
      assert [m] = Words.for_row(build, "auto:action:tell_them@external")
      assert m["text"] == "You're in!"
      refute m["editable"]
      assert m["reason"] =~ "another view of the page"

      # Refused rather than written to the wrong tree.
      assert {:error, _} = Words.set(build, "auto:action:tell_them@external:0", "Come on in!")
      # The base tree's own copy is still the host's to change.
      assert {:ok, _} = Words.set(build, "auto:action:tell_them:0", "You're on the list – see you there.")

      saved = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
      assert get_in(saved, ["actions", "tell_them", "message"]) == "You're on the list – see you there."
      assert get_in(saved, ["audiences", "external", "actions", "tell_them", "message"]) == "You're in!"
    end

    test "who hears it is read off the addressee, never off the message" do
      # UX-AUDIT-10 L1: the old rule looked for "remind" / "notify" / "tell" in
      # the summary, and for a notify the summary IS the message – so this
      # exact sentence was recorded as reaching nobody.
      swim = %{"type" => "notify", "to" => "$action_payload.member", "message" => "Bring your swimsuit tomorrow!"}
      owner = %{"type" => "notify", "to" => "$owner", "message" => "Tell them to remind everyone to send a message"}

      assert Autogenesis.Automations.audience_of(swim) == :guests
      assert Autogenesis.Automations.audience_of(owner) == :you
      assert Autogenesis.Automations.audience_of(%{"type" => "collection_clear", "collection" => "orders"}) == :nobody

      # An unaddressed notify goes to whoever acted: the owner when a worker
      # runs it, a guest when their own tap does.
      bare = %{"type" => "notify", "message" => "Logged."}
      assert Autogenesis.Automations.audience_of(bare, :you) == :you
      assert Autogenesis.Automations.audience_of(bare, :guests) == :guests

      # Widest answer wins – one guest-facing line makes the sequence so.
      assert Autogenesis.Automations.audience_of(%{"type" => "sequence", "steps" => [owner, swim]}) == :guests
    end
  end
end
