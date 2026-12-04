defmodule Autogenesis.RunningTest do
  @moduledoc """
  RUNNING-PLAN — the one list, the one log, and the one control.

  These are the pure halves: the family registry, the row shape, the log's
  row-labelling and the id grammar `set_enabled/4` dispatches on. The DB-backed
  reads (a build's alerts, its automations) are exercised through the desk.
  """
  use ExUnit.Case

  alias Autogenesis.{AutomationSuggestions, Manager, Repo, Running, Sandbox, Watchers}

  # `Running.list/2` reads four subsystems, two of which are DB-backed (the
  # host's own alerts, the automations the model baked in). Same setup as
  # ManagerTest: a build id that does not exist reads as empty everywhere,
  # which is what these assertions want.
  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # Module level, not inside a describe — ExUnit refuses a def inside one.
  defp build(overrides \\ %{}) do
    Map.merge(
      %{id: -1, lifecycle: "dated", lifecycle_param: "2026-10-01", setting: "outdoor", owner_id: -1},
      overrides
    )
  end

  defp rows(b \\ build()), do: Running.list(b)
  defp row(b, id), do: b |> rows() |> Enum.find(&(&1.id == id))

  describe "the family registry" do
    test "covers every family the watchers actually emit" do
      # A watcher whose family has no row is a thing that acts on the event
      # and cannot be seen or paused — the exact hole this plan closes. This
      # is the test that fails when someone adds a watcher and stops there.
      emitted =
        Autogenesis.SourceText.read!("lib/autogenesis/watchers.ex")
        |> then(&Regex.scan(~r/family: "([a-z_]+)"/, &1))
        |> Enum.map(fn [_, f] -> f end)
        |> Enum.uniq()

      shape =
        Autogenesis.SourceText.read!("lib/autogenesis/shape.ex")
        |> then(&Regex.scan(~r/family: "([a-z_]+)"/, &1))
        |> Enum.map(fn [_, f] -> f end)

      # "yours" is the one family with no registry row, on purpose: it renders
      # the host's OWN alerts as concerns, and each of those already has its
      # own `alert:<id>` row. Giving the family a row too would list every
      # custom alert twice.
      missing = Enum.uniq(emitted ++ shape) -- (Running.families() ++ ["yours"])

      assert missing == [],
             "these watcher families have no row in Running: #{inspect(missing)}"
    end

    test "the photos row appears only once the gate is actually holding something" do
      # Not a paused state — with the gate off there is no queue and the
      # watcher can never fire, so listing it would answer "what runs by
      # itself on my event" with something that does not.
      refute row(build(), "watch:photos")
      assert row(build(%{photo_approval: true}), "watch:photos")
    end

    test "the photos row cannot be silenced, and never acts by itself" do
      r = row(build(%{photo_approval: true}), "watch:photos")

      # Pausing it would leave the gate holding photographs with nothing left
      # to say so. The way to stop it is to turn the gate off.
      assert r.enabled
      refute r.pausable
      # Deciding which photographs of somebody's party the rest of the party
      # may see is not a judgement the platform makes on a host's behalf.
      refute r.acts?
      assert r.audience == :you
    end

    test "every act family is a family the list knows about" do
      # "alerts" is the one act family with no watcher row, on purpose. The
      # others are permissions over Mimi's OWN watchers, so the watcher's row is
      # where the handover belongs. This one is a permission over the HOST'S
      # alerts, and each of those already has its own `alert:<id>` row whose
      # `acts?` reports the handover — a family row would say the same thing a
      # second time, about rows that are already in the list.
      assert Manager.act_families() -- (Running.families() ++ ["alerts"]) == []
    end

    test "an alert only claims to act while the switch that lets it is on" do
      # A list that says something runs by itself when it cannot is the exact
      # defect the old reminders row was.
      door = [%{"type" => "event_action", "verb" => "rsvp_close"}]
      page = [%{"type" => "set_value", "target" => "mood", "value" => "sad"}]

      refute Running.alert_acts?(door, false)
      assert Running.alert_acts?(door, true)

      # A page change needs no permission and always counts.
      assert Running.alert_acts?(page, false)
      refute Running.alert_acts?([], true)
    end
  end

  describe "rows" do
    test "a watcher family reads as one row, not one per concern" do
      r = row(build(), "watch:weather")

      assert r.kind == :watch
      assert r.author == :platform
      assert r.audience == :guests
      assert r.enabled
      assert r.pausable
    end

    test "the two guards are not pausable, and say so rather than lying" do
      for id <- ["watch:announce", "watch:hello"] do
        r = row(build(), id)
        assert r.enabled, "#{id} should always be on"
        refute r.pausable, "#{id} must not offer a switch it will not honour"
      end
    end

    test "the countdown is finally a row, and pausable on a dated event" do
      r = row(build(), "arc")

      assert r.kind == :arc
      assert r.audience == :guests
      assert r.acts?
      assert r.pausable
      assert r.enabled
    end

    test "a day the host will announce: no countdown, nothing to count to" do
      r = row(build(%{lifecycle: "tbd", lifecycle_param: nil, day_by: "host"}), "arc")

      refute r.enabled
      refute r.pausable
    end

    # ASKING-PLAN: the asks are part of the countdown, and a day the group is
    # voting on is asked about – so the row is on there.
    test "a day the group is voting on: the countdown's asks are on, and can be paused" do
      r = row(build(%{lifecycle: "tbd", lifecycle_param: nil}), "arc")

      assert r.enabled
      assert r.pausable
      assert r.detail =~ "hasn't voted"
    end

    test "a family with nothing to watch on this event is not a row to read past" do
      indoor = rows(build(%{setting: "indoor"}))
      refute Enum.any?(indoor, &(&1.id == "watch:weather"))
      refute Enum.any?(indoor, &(&1.id == "watch:conditions"))

      undecided = rows(build(%{lifecycle: "tbd"}))
      refute Enum.any?(undecided, &(&1.id == "watch:roundup"))
      refute Enum.any?(undecided, &(&1.id == "watch:nudge"))
    end

    test "audience is on every row, because it is the reason to read the list" do
      for r <- rows() do
        assert r.audience in [:you, :guests, :nobody], "#{r.id} has no audience"
        assert is_binary(r.title) and r.title != ""
        assert is_binary(r.detail) and r.detail != ""
      end
    end

    test "list_json is JSON-shaped all the way down" do
      json = Running.list_json(build())

      for r <- json do
        assert is_binary(r["id"]) and is_binary(r["kind"]) and is_binary(r["author"])
        assert is_binary(r["audience"])
        assert is_boolean(r["enabled"]) and is_boolean(r["pausable"]) and is_boolean(r["acts"])
      end
    end
  end

  describe "the composer's empty state" do
    test "is what Mimi already watches, minus the two nobody would ask for" do
      watched = Running.already_watched(build())
      families = Enum.map(watched, & &1["family"])

      assert "weather" in families
      assert "coverage" in families
      # `hello` fires once and `shape` is about the page, not the event — a
      # host reading "what else should Mimi watch" is not helped by either.
      refute "hello" in families
      refute "shape" in families

      for w <- watched, do: assert(is_binary(w["title"]) and is_binary(w["detail"]))
    end
  end

  describe "set_enabled dispatch" do
    test "refuses a row id it does not own" do
      assert {:error, :unknown_row} = Running.set_enabled(build(), "nonsense", false)
      assert {:error, :unknown_row} = Running.set_enabled(build(), "watch:not_a_family", false)
      assert {:error, :unknown_row} = Running.set_enabled(build(), "auto:bogus:1", false)
    end

    test "refuses to pause a guard" do
      assert {:error, :not_pausable} = Running.set_enabled(build(), "watch:announce", false)
      assert {:error, :not_pausable} = Running.set_enabled(build(), "watch:hello", false)
    end

    test "an alert with no acting user is refused rather than applied as nobody" do
      # A rule belongs to ONE person. Without a user there is nothing to check
      # ownership against, and a co-host must not be able to pause the owner's
      # subscription by asking nicely.
      assert {:error, :forbidden} = Running.set_enabled(build(), "alert:1", false, nil)
    end

    test "bad arguments are an error, not a crash" do
      assert {:error, :bad_args} = Running.set_enabled(build(), :not_a_string, false, nil)
    end
  end

  # ── UX-AUDIT-10 H1: the two kinds the list never had ──────────────────────
  #
  # `Automations.list/1` returns four kinds and this read two of them, so a
  # `when` / `becomes` / `on_change` trigger — which fires with nobody in the
  # app and, on the shipped exemplars, pushes the guest whose order is ready —
  # was in no surface in the product. The pause path had been wired for
  # conditions the whole time; nothing ever emitted a row for it to act on.
  describe "what the model baked into the page" do
    setup do
      unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "running-#{unique}@example.com"})

      ast = %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "state" => %{},
        "triggers" => [
          %{
            "collection" => "orders",
            "field" => "status",
            "becomes" => "ready",
            "do" => [
              %{"type" => "notify", "to" => "$action_payload.created_by", "message" => "Your order is up – come to the window!"}
            ]
          },
          %{
            "when" => "$state.is_funded",
            "do" => [%{"type" => "notify", "to" => "$owner", "message" => "Goal reached – you're covered."}]
          }
        ],
        "actions" => %{}
      }

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "p",
          raw_code: Jason.encode!(ast),
          owner_id: owner.id,
          title: "Food truck",
          lifecycle: "dated",
          lifecycle_param: Date.to_iso8601(Date.add(Date.utc_today(), 5))
        })

      {:ok, build: build}
    end

    test "a trigger is a row, with a switch and the words behind it", %{build: build} do
      r = row(build, "auto:condition:0")

      assert r, "a becomes trigger has no row – it fires with nobody in the app"
      assert r.author == :mimi
      assert r.pausable
      assert r.enabled
      # Read off the addressee: this one pushes the person who ordered.
      assert r.audience == :guests
      # Plain words, not the tree's path: a host reads this line as a sentence
      # about their event, and "orders.status" is the shape of the data.
      assert r.cadence == "when orders status becomes ready"
      # Every `auto:*` row opens "What guests get", and this one now has words
      # behind that link rather than an empty sheet.
      assert Autogenesis.Words.speaks?(r.id)
      assert [%{"text" => "Your order is up – come to the window!"}] = Autogenesis.Words.for_row(build, r.id)
    end

    test "a trigger that only tells the host says so", %{build: build} do
      assert row(build, "auto:condition:1").audience == :you
    end

    test "the switch is real – pausing it stops it firing", %{build: build} do
      assert {:ok, _} = Running.set_enabled(build, "auto:condition:0", false)
      refute row(build, "auto:condition:0").enabled

      # `ActionExecutor.Triggers` asks the same override before it fires.
      src = Autogenesis.SourceText.read!("lib/autogenesis/action_executor/triggers.ex")
      assert String.contains?(src, ~s|if Map.get(override, "enabled", true) != false do|)
    end

    test "a queued one-off is listed, and called off rather than paused", %{build: build} do
      fire_at = DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()

      Autogenesis.Sandbox.Store.put(build.id, "deferred", %{
        "entries" => [
          %{
            "id" => "d1",
            "fire_at" => fire_at,
            "do" => [%{"type" => "notify", "to" => "$owner", "message" => "Time to close the poll"}]
          }
        ]
      })

      r = row(build, "auto:once:d1")
      assert r, "a queued reminder is in no surface at all"
      refute r.pausable
      assert r.cadence =~ "in "

      json = Enum.find(Running.list_json(build), &(&1["id"] == "auto:once:d1"))
      assert json["cancellable"]
      # A one-off's words are not editable from here – the row says what it
      # will send and offers the one honest control.
      refute json["words"]

      assert {:error, :not_pausable} = Running.set_enabled(build, "auto:once:d1", false)
      assert {:ok, %{"cancelled" => true}} = Running.cancel(build, "auto:once:d1")
      refute row(build, "auto:once:d1")
      assert {:error, :gone} = Running.cancel(build, "auto:once:d1")
    end

    test "only a one-off is cancellable, and cancelling anything else is refused", %{build: build} do
      assert Running.cancellable?("auto:once:d1")
      refute Running.cancellable?("auto:condition:0")
      refute Running.cancellable?("watch:weather")
      assert {:error, :unknown_row} = Running.cancel(build, "auto:condition:0")
      assert {:error, :unknown_row} = Running.cancel(build, "watch:weather")
    end
  end

  describe "the log" do
    test "a trigger's run is labelled with the row that did it" do
      # The list and the history are meant to be the same object seen twice.
      # `trigger_run` carried a selector and no index, so every trigger fire
      # showed under no row at all.
      src = Autogenesis.SourceText.read!("lib/autogenesis/action_executor/triggers.ex")
      assert String.contains?(src, ~s|"idx" => idx|)
    end

    test "reads every kind, not the three the desk used to ask for" do
      # RUNNING-PLAN §1b. The old `Manager.recent_log/1` queried manager, care
      # and manager_shape and called the result "What Mimi did", so every
      # scheduled action, rule fire, due-date reminder and the countdown itself
      # were missing from the panel that claimed to list them.
      src = Autogenesis.SourceText.read!("lib/autogenesis/manager.ex")
      assert String.contains?(src, "Autogenesis.Running.log(build_id, 8)")
      refute String.contains?(src, ~s|AutomationLog.recent(build_id, "manager", 6)|)
    end

    test "an empty build has an empty history rather than an error" do
      assert Running.log(-1) == []
    end

    # WALK-LOG journey 4: a weekly message to everyone was listed by its id
    # ("Auto act 918") – `notify_all` had no phrasing, only `notify` did.
    test "a message the page sends to everyone is named by its words" do
      alias Autogenesis.Automations

      assert Automations.describe_action(%{"type" => "notify_all", "message" => "Buy your gift"}) == "Buy your gift"

      assert Automations.describe_action(%{
               "type" => "sequence",
               "steps" => [%{"type" => "update_state", "target" => "x"}, %{"type" => "notify_all", "message" => "Buy your gift"}]
             }) == "Buy your gift"

      assert Automations.time_label(540, [1]) == "Mondays at 9:00 AM"
    end

    # WALK-LOG journey 4: a fired alert read "One of your alerts fired" and a
    # Test read "run now" – the host could not tell which alert either was.
    test "an alert's fire and its test read as the alert's own sentence" do
      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{email: "run-log-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

      raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[]}}})
      {:ok, b} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party", icon: "🎉"})

      rec = fn kind, detail ->
        Autogenesis.AutomationLog.record(kind, %{build_id: b.id, user_id: owner.id, detail: detail})
      end

      rec.("rule_fire", %{"topic" => "event", "display_text" => "When 5 people are going"})
      rec.("run_now", %{"topic" => "event", "display_text" => "The night before"})
      rec.("run_now", %{"kind" => "reminder", "id" => "0", "test" => true})

      summaries = b.id |> Running.log(10) |> Enum.map(& &1["summary"])
      assert "When 5 people are going" in summaries
      assert "Test – The night before" in summaries
      assert "Sent a test" in summaries
      refute "run now" in summaries
    end
  end

  describe "the countdown's new switch" do
    test "defaults on, so nothing changes for an event nobody has touched" do
      assert Running.arc_on?(-1)
    end

    test "the sweeper honours it" do
      # The filter belongs in the sweeper and not in `sweep_build/3`: a build
      # that opted out should not be walked at all. The sweeper reads "arc"
      # for the whole batch, so it asks the row-level predicate `arc_on?/1`
      # itself uses. The behaviour is pinned in LifecycleSweeperBatchTest
      # ("a host who turned the arc off hears nothing").
      src = Autogenesis.SourceText.read!("lib/autogenesis/workers/lifecycle_sweeper.ex")
      assert String.contains?(src, "Autogenesis.Running.arc_setting_on?")
    end
  end

  describe "a paused family is silent everywhere" do
    test "through the ONE shared suppression rule, not a second filter" do
      # `EventBrief.visible_concerns/4` is what `Care.sweep/2` applies too. The
      # desk and the sweep diverged once before, and the symptom — a push about
      # something the desk refuses to show — is worse than either alone.
      src = Autogenesis.SourceText.read!("lib/autogenesis/event_brief.ex")
      assert String.contains?(src, "def unpaused(concerns, build_id)")
      assert String.contains?(src, "|> unpaused(Map.get(build, :id))")
    end

    test "nothing is paused on a fresh event but the one default-off job" do
      # SCREENING (Sep 18 2026) is off until a host turns it on – a model call
      # per thing a guest adds. Every other family watches from the start.
      assert Running.paused_families(-1) == ["screen"]
    end
  end

  # ── RUNNING-PLAN §3: one list, two authors ────────────────────────────────

  defp fired(overrides \\ %{}) do
    Map.merge(
      %{id: 7, text: "20 people have said yes", asked: "tell me when 20 people rsvp", at: ~U[2026-09-05 10:00:00Z], ok: true},
      overrides
    )
  end

  defp own(alerts), do: Watchers.own_alert(%{own_alerts: alerts}, %{}, ~D[2026-09-05])

  describe "a host's own alert on the desk" do
    test "renders as a concern marked as theirs" do
      assert [c] = own([fired()])

      assert c.family == "yours"
      assert c.title == "20 people have said yes"
      assert c.about == :hosts
      assert String.contains?(c.detail, "You asked Mimi to watch this")
      assert String.contains?(c.detail, "tell me when 20 people rsvp")
    end

    test "proposes nothing – the host asked to be told, and they have been" do
      [c] = own([fired()])

      assert c.proposal.kind == :none
      assert c.proposal.voice == :mimi
    end

    test "the fire time is in the id, so a re-fire is a new row" do
      [a] = own([fired()])
      [b] = own([fired()])
      [c] = own([fired(%{at: ~U[2026-09-06 10:00:00Z]})])

      assert a.id == b.id
      refute c.id == a.id
    end

    test "an alert that errored says so rather than reading as good news" do
      [c] = own([fired(%{ok: false})])
      assert String.contains?(c.detail, "errored")
    end

    # WALK-LOG journey 6: "When 5 people are going" the day after.
    test "once the event is over, what fired before it is not on the desk" do
      assert [_] = Watchers.own_alert(%{own_alerts: [fired()], days_to_go: 0}, %{}, ~D[2026-09-05])
      assert [] = Watchers.own_alert(%{own_alerts: [fired()], days_to_go: -1}, %{}, ~D[2026-09-05])
    end

    test "no alerts, no rows" do
      assert own([]) == []
      assert Watchers.own_alert(%{}, %{}, ~D[2026-09-05]) == []
    end

    test "it never joins the urgent set, and a phase never silences it" do
      # The platform cannot know whether a host's alert is good news or bad —
      # "20 said yes" and "attendance dropped below 10" are the same object
      # here — so badging every one would be wrong more often than right.
      src = Autogenesis.SourceText.read!("lib/autogenesis/event_brief.ex")
      assert String.contains?(src, ~s|["hello", "roundup", "nudge", "yours"]|)
      # And it rides through the just_created / always_on filter, because it is
      # the one family the host explicitly asked for.
      assert String.contains?(src, ~s|["shape", "hello", "announce", "yours", "reports", "join"]|)
    end
  end

  describe "an unsubscribe is from chatter, not from the event itself" do
    test "only announce marks a send critical" do
      # A guest who muted this event's emails must still be told it moved or
      # was called off. Everything else — a roundup, a chase, a blast — stays
      # opt-outable.
      announce = Autogenesis.SourceText.read!("lib/autogenesis/announce.ex")
      assert String.contains?(announce, ~s|"critical" => true|)

      # notify_all is platform-only, so no generated AST can set the flag.
      # (Asked of the registry, not its source text: `page_edit` joined the
      # list on Sep 25 2026 and the claim is about notify_all's place in it.)
      assert "notify_all" in Autogenesis.CapabilityRegistry.platform_only_actions()

      # And nothing else in lib sets it.
      setters =
        Path.wildcard("lib/**/*.ex")
        |> Enum.filter(&String.contains?(Autogenesis.SourceText.read!(&1), ~s|"critical" => true|))

      assert setters == ["lib/autogenesis/announce.ex"],
             "critical should be set by Announce alone, got #{inspect(setters)}"
    end

    test "the participant read honours the flag and nothing else changes" do
      src = Autogenesis.SourceText.read!("lib/autogenesis/participants.ex")
      assert String.contains?(src, "Keyword.get(opts, :critical, false)")
      # The default path still filters opt-outs.
      assert String.contains?(src, "where: p.email_opt_out == false")
    end

    test "a mail that arrives despite an opt-out says why" do
      src = Autogenesis.SourceText.read!("lib/autogenesis/action_executor.ex")
      assert String.contains?(src, "You unsubscribed from this event's emails")
    end
  end

  # ── the suggestion box stops offering what Mimi already does ──────────────

  @empty_ast ~s({"screens":{},"actions":{}})

  defp suggest(lifecycle) do
    AutomationSuggestions.for_build(%{
      id: -1,
      lifecycle: lifecycle,
      setting: "outdoor",
      owner_id: -1,
      raw_code: @empty_ast
    })
  end

  describe "AutomationSuggestions vs the watcher families" do
    test "a dated event is not offered the roundup Mimi already drafts" do
      # "Remind everyone the day before" IS Watchers.roundup/3. Offering it
      # taught a host that Mimi does not already do it, and a host who took it
      # up got the message twice.
      refute "Remind everyone the day before" in suggest("dated")
    end

    test "a recurring event is offered neither the countdown nor the chase" do
      s = suggest("recurring")
      refute "Remind everyone the morning of each one" in s
      refute "Tell me who hasn't responded by the night before" in s
    end

    test "what Mimi does NOT do is still offered" do
      # `coverage` reports what is missing and never that nothing is, so the
      # complement is a real gap; `tbd` has no family for the vote closing.
      assert "Tell me when everyone has voted on a date" in suggest("tbd")

      # "Blast the group when we hit the goal" was the second case here, on
      # the `goal` shape. Both went on Sep 20 2026 (UX-AUDIT-9) — and this one
      # is not a gap any more but a family: `met/3` watches the target from
      # every shape that has one, which is why it is no longer something the
      # suggestions have to offer to cover.
      assert "met" in Autogenesis.Running.families()
    end

    test "pausing a family brings its chip back" do
      # The behaviour you want: turn Mimi's roundup off and it should offer to
      # help you write your own. Needs a REAL build — build_stores has a
      # foreign key, so the pause cannot be written against a fake id.
      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "run-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, b} =
        Sandbox.create_build(%{prompt: "party", raw_code: @empty_ast, owner_id: owner.id, title: "Party", icon: "🎉"})

      {:ok, b} = Sandbox.set_lifecycle(b.id, "dated", Date.utc_today() |> Date.add(5) |> Date.to_iso8601())

      refute "Remind everyone the day before" in AutomationSuggestions.for_build(b)

      assert {:ok, _} = Running.set_enabled(b, "watch:roundup", false)
      assert "Remind everyone the day before" in AutomationSuggestions.for_build(b)

      # And the pause is what the shared suppression rule reads, so it is the
      # same "off" the desk and the sweep honour.
      # (`screen` is paused from the start – the one default-off job.)
      assert Running.paused_families(b.id) == ["roundup", "screen"]
    end
  end

  describe "areas (RUN-IT-PLAN part 2)" do
    test "every family, room kind and news kind is placed on purpose, not by the fallback" do
      table = Running.area_table()

      ids =
        Enum.map(Running.families(), &("watch:" <> &1)) ++
          Enum.map(Autogenesis.Room.kinds(), &("room:" <> &1)) ++
          Enum.map(Autogenesis.HostNews.kinds(), &("news:" <> &1)) ++ ["arc"]

      unplaced = Enum.reject(ids, &Map.has_key?(table, &1))
      assert unplaced == [], "no area for: #{inspect(unplaced)}"
    end

    test "every area named in the table is an area the list shows" do
      known = MapSet.new(Running.areas(), & &1["id"])
      assert Enum.all?(Map.values(Running.area_table()), &MapSet.member?(known, &1))
    end

    test "alerts and automations are placed by prefix, and nothing is ever lost" do
      assert Running.area_of("alert:12") == "yours"
      assert Running.area_of("auto:scheduled:abc") == "built"
      assert Running.area_of("watch:nonsense") == "built"
      assert Running.area_of(nil) == "built"
    end

    test "every row the list produces carries its area" do
      rows = Running.list_json(build(), nil)
      assert rows != []
      assert Enum.all?(rows, &is_binary(&1["area"]))
    end
  end
end
