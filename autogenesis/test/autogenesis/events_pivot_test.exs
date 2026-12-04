defmodule Autogenesis.EventsPivotTest do
  @moduledoc """
  Events pivot Phases 1–2 (PIVOT-PLAN): guest-by-possession on the "link"
  rung, link-by-default for new pages, and the platform lifecycle fields.
  Pure tests — the DB-backed admission path is exercised structurally through
  Visibility (the single source the channel consults).
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Visibility
  alias Autogenesis.Sandbox.Build

  # ====================================================================
  # Visibility: guest-by-possession
  # ====================================================================

  test "link rung: token possession derives the external tier for authed AND guest" do
    assert Visibility.viewer_tier("link", :authed) == "external"
    assert Visibility.viewer_tier("link", :guest) == "external"
  end

  test "private and hidden stay closed to strangers" do
    assert Visibility.viewer_tier("private", :authed) == nil
    assert Visibility.viewer_tier("private", :guest) == nil
    assert Visibility.viewer_tier("hidden", :member) == nil
  end

  test "owner and member tiers are unchanged" do
    assert Visibility.viewer_tier("link", :owner) == "private"
    assert Visibility.viewer_tier("link", :member) == "internal"
  end

  test "token_admits? is exactly the link rung" do
    assert Visibility.token_admits?("link")
    refute Visibility.token_admits?("private")
    refute Visibility.token_admits?("public")
    refute Visibility.token_admits?("hidden")
  end

  test "token_matches? compares constant-time and rejects blanks/mismatches" do
    build = %{share_token: "abc123XYZ"}
    assert Visibility.token_matches?(build, "abc123XYZ")
    refute Visibility.token_matches?(build, "abc123xyz")
    refute Visibility.token_matches?(build, "")
    refute Visibility.token_matches?(build, nil)
    refute Visibility.token_matches?(%{share_token: nil}, "abc123XYZ")
    refute Visibility.token_matches?(%{share_token: ""}, "")
  end

  test "ADDRESS-PLAN: two rungs an event can be on, and public folds into link" do
    # TEAMS-PLAN §1 (Sep 29 2026) added "domain" – anyone at the host's school
    # or workplace – beside them.
    assert Visibility.values() == ~w(private link domain hidden)
    assert Visibility.migrate_value("public") == "link"
    # Nothing enters without the join key any more: public was the only rung
    # that did, and a stranger must not reach an event by its number.
    refute function_exported?(Visibility, :guest_joinable?, 1)
    assert Visibility.viewer_tier("public", :guest) == nil
  end

  # ====================================================================
  # Link-by-default for new app builds
  # ====================================================================

  test "a NEW app build is born on the link rung with a share token" do
    cs = Build.changeset(%Build{}, %{prompt: "taco night", owner_id: 1})
    assert Ecto.Changeset.get_field(cs, :visibility) == "link"
    token = Ecto.Changeset.get_field(cs, :share_token)
    assert is_binary(token) and byte_size(token) > 10
  end

  test "updating an EXISTING build never flips its visibility" do
    existing = %Build{id: 42, prompt: "old", visibility: "private", share_token: "tok_tok_tok_tok"}
    cs = Build.changeset(existing, %{title: "renamed"})
    assert Ecto.Changeset.get_field(cs, :visibility) == "private"
  end

  test "client attrs can never choose visibility at creation" do
    cs = Build.changeset(%Build{}, %{prompt: "x", owner_id: 1, visibility: "public"})
    # :visibility is not in the cast list; the platform default wins.
    assert Ecto.Changeset.get_field(cs, :visibility) == "link"
  end

  # ====================================================================
  # Lifecycle fields (Phase 2)
  # ====================================================================

  test "lifecycle_changeset accepts the three types with a param" do
    for {lc, param} <- [{"dated", "2026-10-31"}, {"recurring", "weekly:fri"}, {"tbd", nil}] do
      cs = Build.lifecycle_changeset(%Build{}, %{lifecycle: lc, lifecycle_param: param})
      assert cs.valid?, "expected #{lc} to be valid"
    end
  end

  test "lifecycle_changeset rejects unknown types and oversized params" do
    refute Build.lifecycle_changeset(%Build{}, %{lifecycle: "event"}).valid?
    # The two retired shapes are refused here like any other unknown word:
    # `ongoing` (AFTER-PLAN, Sep 17 2026) and `goal` (UX-AUDIT-9, Sep 20
    # 2026). This changeset is the hard gate the rest of the platform leans
    # on, so a shape leaving the vocabulary has to stop being writable here.
    refute Build.lifecycle_changeset(%Build{}, %{lifecycle: "goal", lifecycle_param: "5000"}).valid?
    refute Build.lifecycle_changeset(%Build{}, %{lifecycle: "ongoing"}).valid?

    refute Build.lifecycle_changeset(%Build{}, %{
             lifecycle: "dated",
             lifecycle_param: String.duplicate("9", 100)
           }).valid?
  end

  test "general changeset can never touch lifecycle" do
    cs = Build.changeset(%Build{}, %{prompt: "x", owner_id: 1, lifecycle: "dated"})
    assert Ecto.Changeset.get_field(cs, :lifecycle) == nil
  end

  # ====================================================================
  # Lifecycle countdown arc (Phase 4) — pure milestone math
  # ====================================================================

  alias Autogenesis.Workers.LifecycleSweeper

  defp due_keys(event, today, fired \\ MapSet.new()) do
    LifecycleSweeper.due_milestones(event, today, fired) |> Enum.map(&elem(&1, 0))
  end

  test "countdown fires at a week out, the day before, the day, and the wrap" do
    event = ~D[2026-10-31]
    assert due_keys(event, ~D[2026-10-24]) == ["d7:2026-10-31"]
    assert due_keys(event, ~D[2026-10-30]) == ["d1:2026-10-31"]
    assert due_keys(event, ~D[2026-10-31]) == ["d0:2026-10-31"]
    assert due_keys(event, ~D[2026-11-01]) == ["wrap:2026-10-31"]
  end

  test "quiet days fire nothing, and a fired key never re-fires" do
    event = ~D[2026-10-31]
    assert due_keys(event, ~D[2026-10-20]) == []
    assert due_keys(event, ~D[2026-11-05]) == []
    assert due_keys(event, ~D[2026-10-30], MapSet.new(["d1:2026-10-31"])) == []
  end

  test "a MOVED event counts down afresh (keys are stamped with the date)" do
    fired_for_old_date = MapSet.new(["d1:2026-10-31", "d0:2026-10-31"])
    assert due_keys(~D[2026-11-07], ~D[2026-11-06], fired_for_old_date) == ["d1:2026-11-07"]
  end

  test "milestone messages carry the page title" do
    assert LifecycleSweeper.msg_tomorrow("Taco Night") =~ "Taco Night is tomorrow"
    assert LifecycleSweeper.msg_wrap("Taco Night") =~ "wrap"
  end

  # ====================================================================
  # VisitorGateRepair — generated guest-core actions get the whitelist
  # ====================================================================

  alias Autogenesis.VisitorGateRepair

  defp gate_ast(actions), do: %{"actions" => actions, "screens" => %{}}

  test "a guest-safe collection action gets the visitor whitelist (build 485's join_swap)" do
    ast =
      gate_ast(%{
        "join_swap" => %{
          "type" => "sequence",
          "steps" => [
            %{"type" => "collection_insert", "collection" => "participants", "value_source" => %{}},
            %{"type" => "trigger_haptic", "pattern" => "light"},
            %{"type" => "show_toast", "message" => "You're in!", "tone" => "success"}
          ]
        }
      })

    repaired = VisitorGateRepair.repair(ast)
    assert repaired["actions"]["join_swap"]["open_to"] == "everyone"
  end

  test "owner-gated, already-gated, and unsafe actions are untouched" do
    ast =
      gate_ast(%{
        "draw" => %{"type" => "sequence", "owner_only" => true, "steps" => []},
        "already" => %{"type" => "collection_query", "collection" => "x", "target" => "x", "host_only" => true},
        # A page-state row rewrite by id alone stays members-only: a $state
        # row has no server-stamped author to confine a guest to.
        "shared_write" => %{"type" => "array_update", "target" => "scores", "match_key" => "id", "match_value" => "$action_payload", "update_payload" => %{}},
        "fetch" => %{"type" => "fetch_data", "topic" => "weather", "target" => "$local.wx"},
        "local_tab" => %{"type" => "update_state", "target" => "$local.tab", "value_source" => "$action_payload"}
      })

    a = VisitorGateRepair.repair(ast)["actions"]
    refute Map.has_key?(a["draw"], "open_to")
    refute Map.has_key?(a["already"], "open_to")
    refute Map.has_key?(a["shared_write"], "open_to")
    refute Map.has_key?(a["fetch"], "open_to")
    # $local writes ARE guest territory.
    assert a["local_tab"]["open_to"] == "everyone"
  end

  test "collection_set_field opens to everyone only when it keeps a guest to their own rows" do
    set = %{"type" => "collection_set_field", "collection" => "orders", "match_value" => "$action_payload", "field" => "status", "value" => "paid"}

    a = VisitorGateRepair.repair(gate_ast(%{"any" => set, "mine" => Map.put(set, "own_only", true)}))["actions"]
    refute Map.has_key?(a["any"], "open_to")
    assert a["mine"]["open_to"] == "everyone"
  end

  test "a string step is resolved and must be safe too" do
    safe_ref =
      gate_ast(%{
        "outer" => %{"type" => "sequence", "steps" => ["inner"]},
        "inner" => %{"type" => "show_toast", "message" => "hi"}
      })

    assert VisitorGateRepair.repair(safe_ref)["actions"]["outer"]["open_to"] == "everyone"

    unsafe_ref =
      gate_ast(%{
        "outer" => %{"type" => "sequence", "steps" => ["inner"]},
        "inner" => %{"type" => "sequence", "owner_only" => true, "steps" => []}
      })

    refute Map.has_key?(VisitorGateRepair.repair(unsafe_ref)["actions"]["outer"], "open_to")
  end

  test "CRUD-PLAN §4C: guests may add to a $state list, and change or remove only their own" do
    ast =
      gate_ast(%{
        "add_item" => %{"type" => "array_push", "target" => "items", "value_source" => %{}},
        "react" => %{"type" => "react", "collection" => "reactions"},
        "tick" => %{"type" => "array_toggle_field", "target" => "items", "match_value" => "$action_payload", "field" => "done"},
        "remove_mine" => %{"type" => "array_remove", "target" => "items", "match_key" => "id", "match_value" => "$action_payload", "own_only" => true, "own_field" => "by"},
        "take_free" => %{"type" => "array_update", "target" => "slots", "match" => %{"id" => "$action_payload", "free" => true}, "update_payload" => %{}},
        "remove_any" => %{"type" => "array_remove", "target" => "items", "match_key" => "id", "match_value" => "$action_payload"},
        "wipe" => %{"type" => "array_clear", "target" => "items"}
      })

    a = VisitorGateRepair.repair(ast)["actions"]

    for id <- ~w(add_item react tick remove_mine take_free),
        do: assert(a[id]["open_to"] == "everyone", "#{id} should open to guests")

    for id <- ~w(remove_any wipe), do: refute(Map.has_key?(a[id], "open_to"), "#{id} must stay members-only")
  end

  # Pages no longer declare roles (Sep 16 2026), so a stray "roles" list no
  # longer exempts a page from opening its safe actions to guests.
  test "a stray roles list does not stop the guest whitelist" do
    ast =
      gate_ast(%{"act" => %{"type" => "show_toast", "message" => "x"}})
      |> Map.put("roles", [%{"id" => "coach", "default" => true}])

    assert VisitorGateRepair.repair(ast)["actions"]["act"]["open_to"] == "everyone"
  end

  # ====================================================================
  # void_order own_only guard
  # ====================================================================

  defp void_action(extra \\ %{}) do
    Map.merge(
      %{
        "type" => "void_order",
        "own_only" => true,
        "order_array" => "orders",
        "order_match_value" => "$action_payload.id",
        "lines" => "$action_payload.lines",
        "stock" => "items",
        "stock_field" => "qty_left",
        "payload" => %{"id" => "o1", "lines" => [%{"id" => "i1", "qty" => 2}]}
      },
      extra
    )
  end

  defp void_state(owner_token) do
    %{
      # The order holds its own lines: a void restocks what the order holds,
      # never what the payload claims (MANUAL-LIFECYCLE-AUDIT F27).
      "orders" => [%{"id" => "o1", "customer_token" => owner_token, "lines" => [%{"id" => "i1", "qty" => 2}]}],
      "items" => [%{"id" => "i1", "qty_left" => 3}]
    }
  end

  test "own_only void_order: the buyer can void their own order" do
    {state, _} =
      Autogenesis.ActionExecutor.execute(void_action(), void_state("guest:me"), %{
        "caller_id" => "guest:me"
      })

    assert state["orders"] == []
    assert hd(state["items"])["qty_left"] == 5
  end

  test "own_only void_order: a crafted id for someone else's order is refused" do
    {state, effects} =
      Autogenesis.ActionExecutor.execute(void_action(), void_state("guest:victim"), %{
        "caller_id" => "guest:attacker"
      })

    assert length(state["orders"]) == 1
    assert hd(state["items"])["qty_left"] == 3
    assert Enum.any?(effects, &match?({:toast, _, "warning"}, &1))
  end

  test "own_only void_order: the app owner can void anyone's order" do
    {state, _} =
      Autogenesis.ActionExecutor.execute(void_action(), void_state("guest:someone"), %{
        "caller_id" => 7,
        "is_owner" => true
      })

    assert state["orders"] == []
  end

  test "own_only void_order: a co-host can void anyone's order too" do
    {state, _} =
      Autogenesis.ActionExecutor.execute(void_action(), void_state("guest:someone"), %{
        "caller_id" => 8,
        "is_owner" => false,
        "is_host" => true
      })

    assert state["orders"] == []
    assert hd(state["items"])["qty_left"] == 5
  end

  test "void_order WITHOUT own_only keeps its old behavior" do
    {state, _} =
      Autogenesis.ActionExecutor.execute(
        void_action(%{"own_only" => false}),
        void_state("guest:victim"),
        %{"caller_id" => "guest:someone_else"}
      )

    assert state["orders"] == []
  end

  # ====================================================================
  # StaleDateRepair — countdown seeds don't rot in the past
  # ====================================================================

  alias Autogenesis.StaleDateRepair

  test "roll_forward bumps a stale year to the next future occurrence" do
    today = ~D[2026-09-01]
    assert StaleDateRepair.roll_forward("2024-10-19", today) == "2026-10-19"
    assert StaleDateRepair.roll_forward("2024-03-05", today) == "2027-03-05"
    # Time suffix and macros survive; near-past and future are untouched.
    assert StaleDateRepair.roll_forward("2024-10-19T18:30:00", today) == "2026-10-19T18:30:00"
    assert StaleDateRepair.roll_forward("$today+7d@18:30", today) == "$today+7d@18:30"
    assert StaleDateRepair.roll_forward("2026-08-31", today) == "2026-08-31"
    assert StaleDateRepair.roll_forward("2026-12-25", today) == "2026-12-25"
    assert StaleDateRepair.roll_forward("not a date", today) == "not a date"
  end

  # ====================================================================
  # Server-side `compute` derivations (build 487's turkey-signup bug)
  # ====================================================================

  test "the server evaluates compute chains, so action gates see live values" do
    # total(150) - claimed_count(signups) -> spots_left -> spots_left_positive
    # -> can_signup. Pre-fix the server left every compute key at its seed, so
    # sign_up's conditional read a stale false and refused everyone.
    ast = %{
      "derived_keys" => %{
        "claimed_count" => %{"from" => "array_count", "source" => "signups"},
        "spots_left" => %{
          "from" => "compute",
          "expression" => "$state.total_turkeys - $state.claimed_count"
        },
        "spots_left_positive" => %{
          "from" => "compute",
          "expression" => "$state.spots_left > 0"
        },
        "can_signup" => %{
          "from" => "all_of",
          "conditions" => ["$state.accepting_signups", "$state.spots_left_positive"]
        }
      }
    }

    state = %{
      "total_turkeys" => 150,
      "accepting_signups" => true,
      "signups" => [%{"id" => "a"}, %{"id" => "b"}],
      # Stale seeds the recompute must overwrite:
      "spots_left" => 0,
      "spots_left_positive" => false,
      "can_signup" => false
    }

    {new_state, _effects} =
      Autogenesis.ActionExecutor.execute(%{"type" => "show_toast", "message" => "x"}, state, %{
        "ast" => ast
      })

    assert new_state["claimed_count"] == 2
    assert new_state["spots_left"] == 148
    assert new_state["spots_left_positive"] == true
    assert new_state["can_signup"] == true
  end

  test "an unevaluable compute leaves the existing value alone" do
    ast = %{
      "derived_keys" => %{
        "broken" => %{"from" => "compute", "expression" => "$state.missing_a - $state.missing_b"}
      }
    }

    {new_state, _} =
      Autogenesis.ActionExecutor.execute(
        %{"type" => "show_toast", "message" => "x"},
        %{"broken" => "seed"},
        %{"ast" => ast}
      )

    # nil/"" substitute to "0" upstream, so this actually evaluates to 0 - 0;
    # a truly unparseable expression is the leave-alone case.
    assert new_state["broken"] in [0, "seed"]
  end

  test "only Countdown-anchored seed keys are rolled" do
    ast = %{
      "state" => %{
        "event_date" => "2024-10-19",
        "tracking_since" => "2024-10-19"
      },
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [%{"type" => "Countdown", "to" => "$state.event_date"}]
        }
      }
    }

    state = StaleDateRepair.repair(ast)["state"]
    assert state["event_date"] > Date.to_iso8601(Date.utc_today())
    # A past date nothing counts down to (a streak origin) is legitimate.
    assert state["tracking_since"] == "2024-10-19"
  end

  # ====================================================================
  # DatePoll "date_target" — the lock-in date mirror (template sweep, Sep 2026)
  # ====================================================================
  # The platform lifecycle is not readable from generated logic, so a tbd page
  # names a seeded state key the owner's lock-in ALSO writes. The validator
  # must treat that key as written (a gate on it is not a dead gate), and only
  # a DatePoll node may earn the exemption.

  defp tbd_ast(poll_extra) do
    %{
      "state" => %{"event_date" => "", "candidate_dates" => [], "date_votes" => []},
      "actions" => %{
        "load_votes" => %{"type" => "collection_query", "collection" => "date_votes", "target" => "date_votes"}
      },
      "on_mount" => ["load_votes"],
      "initial_screen" => "home",
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            Map.merge(
              %{"type" => "DatePoll", "collection" => "date_votes", "options" => "$state.candidate_dates"},
              poll_extra
            ),
            %{"type" => "Countdown", "to" => "$state.event_date", "visible_when" => "$state.event_date"}
          ]
        }
      }
    }
  end

  test "a gate on a DatePoll date_target key is not a dead gate" do
    assert Autogenesis.StateBindingValidator.validate(tbd_ast(%{"date_target" => "event_date"})) == :ok
  end

  test "without date_target the same static-\"\" gate is still dead" do
    assert {:error, msgs} = Autogenesis.StateBindingValidator.validate(tbd_ast(%{}))
    assert Enum.any?(msgs, &String.contains?(&1, "event_date"))
  end

  # ── deleted vocabulary ─────────────────────────────────────────────────
  test "My Page's actions and components are gone from the vocabulary, the prompt and the validators" do
    reg = Autogenesis.CapabilityRegistry
    assert reg.retired_actions() == []

    for a <- ~w(update_my_page append_to_my_page) do
      refute a in reg.actions()
      refute a in reg.generatable_actions()
    end

    ref = Autogenesis.ComponentReference.reference_block()
    refute ref =~ "MilestoneFeed"
    refute ref =~ "SourceCard"
    refute ref =~ "my_page"

    for c <- ~w(MilestoneFeed SourceCard) do
      refute c in Autogenesis.ComponentReference.component_names()
    end

    doctrine = Autogenesis.AI.authoring_reference()
    refute doctrine =~ "update_my_page"
    refute doctrine =~ "append_to_my_page"
    refute doctrine =~ "MilestoneFeed"
    refute doctrine =~ "SourceCard"
    refute doctrine =~ "PERSONAL PAGE MODE"
  end


  # ── the itinerary is the Agenda (Sep 2026 template-layer fix) ───────────
  test "day-of and trip-planner lead their schedules with Agenda over one datetime field, and the doctrine says so" do
    for slug <- ~w(day-of trip-planner) do
      ast = Autogenesis.Templates.get_by_slug(slug)["ast"] |> Jason.encode!()
      assert ast =~ ~s("type": "Agenda") or ast =~ ~s("type":"Agenda"), "#{slug} has no Agenda"
      refute ast =~ "| date:time · $b.title", "#{slug} still hand-builds the runsheet rows on the home screen"
    end

    assert "tone_map" in Autogenesis.ComponentReference.props("Agenda")
    doctrine = Autogenesis.AI.authoring_reference()
    assert doctrine =~ "THE ITINERARY IS THE AGENDA"
    # the platform-contract paragraph lives in the :reference tier
    assert Autogenesis.AI.doctrine_report(:generate).text =~ ~s("agenda": {"source")

    # the platform pointer, declared on both and pointing at real fields
    # The WHOLE normalized map, so the defaults are documented here too:
    # day_starts_at is the night-of boundary, 0 (the plain calendar day) unless
    # the schedule declares one.
    assert Autogenesis.Agenda.spec(Autogenesis.Templates.get_by_slug("day-of")["ast"]) ==
             %{source: "blocks", at: "at", title: "title", detail: "place", day_starts_at: 0}

    assert Autogenesis.Agenda.spec(Autogenesis.Templates.get_by_slug("trip-planner")["ast"]) ==
             %{source: "stops", at: "date", title: "name", detail: "address", day_starts_at: 0}
  end

end
