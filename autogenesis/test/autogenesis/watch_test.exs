defmodule Autogenesis.WatchTest do
  @moduledoc """
  EVENT-ALERTS-PLAN §3.4 — preview holds, commit saves exactly what was held —
  and the new list facts, read from a real bring list.

  The model is always a stub here: `Watch.preview/4` takes `:tool_call`, and
  `Watch.commit/5` has no way to reach one at all, which is the point.
  """
  use ExUnit.Case

  alias Autogenesis.{EventFacts, Repo, Sandbox, Templates, Watch}
  alias Autogenesis.Notifications.Rule

  import Ecto.Query, only: [from: 2]

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  @potluck_state %{
    "courses" => [
      %{"id" => "mains", "label" => "Mains", "needed" => 2},
      %{"id" => "dessert", "label" => "Dessert", "needed" => 1}
    ],
    "dishes" => [%{"course_id" => "dessert", "name" => "Ben", "dish" => "Tart", "dietary" => ""}]
  }

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account do
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "watch-#{unique()}@example.com"})
    user
  end

  defp potluck(owner) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "potluck",
        raw_code: Jason.encode!(Templates.get_by_slug("potluck")["ast"]),
        owner_id: owner.id,
        title: "Potluck"
      })

    Sandbox.Store.put(build.id, "app_state", @potluck_state)
    build
  end

  defp stub(shape), do: fn _s, _u, _t, _o -> {:ok, shape, %{}} end

  # The general router's classifier, stubbed the same way (AI.tool_call/3).
  defp router(spec), do: fn _s, _u, _t -> {:ok, spec, %{}} end

  @going [%{"op" => "gte", "left" => "$state.event.going", "right" => 0}]

  test "a host previews an event condition in the manual form and saves it without model inference" do
    owner = account()
    build = potluck(owner)
    input = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 10}
    assert {:ok, %{"token" => token, "sentence" => sentence}} = Watch.preview(build, owner.id, input)
    assert sentence =~ "10"
    assert {:ok, %{"rule_id" => id}} = Watch.commit(build, owner.id, token, [])
    assert Repo.get!(Autogenesis.Notifications.Rule, id).shape["value"] == 10
    assert {:error, _} = Watch.preview(build, account().id, input)
  end

  describe "list facts" do
    test "the bring list's open and taken items, by name" do
      owner = account()
      build = potluck(owner)

      assert {:ok, facts} = EventFacts.fetch(build.id, owner.id)
      assert facts["open_item_names"] == ["Mains"]
      assert facts["claimed_item_names"] == ["Dessert"]
      assert facts["answered_names"] == []
      assert Map.has_key?(facts, "hours_to_start")
    end

    test "a guest still gets nothing" do
      owner = account()
      build = potluck(owner)
      assert {:error, _} = EventFacts.fetch(build.id, account().id)
      assert {:error, _} = EventFacts.preview_context(build.id, account().id)
    end
  end

  describe "preview, then commit" do
    test "commit saves exactly what the preview held" do
      owner = account()
      build = potluck(owner)
      shape = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 0}

      assert {:ok, reply} = Watch.preview(build, owner.id, "tell me when anyone's going", tool_call: stub(shape))
      assert reply["sentence"] == "When 0 people are going"
      assert reply["already"] == true
      assert is_binary(reply["token"])

      # Nothing exists until the tap.
      assert Repo.all(from(r in Rule, where: r.build_id == ^build.id)) == []

      assert {:ok, saved} = Watch.commit(build, owner.id, reply["token"], ["email"])
      rule = Repo.get!(Rule, saved["rule_id"])

      assert rule.trigger_clauses == @going
      assert rule.display_text == reply["sentence"]
      assert rule.shape["fact"] == "going"
      assert rule.params == %{"build_id" => build.id, "viewer_id" => owner.id}
      assert rule.channels == ["in_app", "email"]
      assert rule.source_prompt == "tell me when anyone's going"
      # Already true at preview, so it is stored matched and does not fire the
      # moment it is saved about something the host just read.
      assert rule.last_matched == true
    end

    test "a token is single use, and dies after thirty minutes" do
      owner = account()
      build = potluck(owner)
      shape = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 5}

      {:ok, first} = Watch.preview(build, owner.id, "when 5 are going", tool_call: stub(shape))
      assert {:ok, _} = Watch.commit(build, owner.id, first["token"], [])
      assert {:error, :expired} = Watch.commit(build, owner.id, first["token"], [])

      {:ok, second} = Watch.preview(build, owner.id, "when 5 are going", tool_call: stub(shape))
      later = DateTime.add(DateTime.utc_now(), 31 * 60, :second)
      assert {:error, :expired} = Watch.commit(build, owner.id, second["token"], [], now: later)
    end

    test "someone else's token, or another event's, is refused" do
      owner = account()
      build = potluck(owner)
      other_build = potluck(owner)
      shape = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 5}

      {:ok, a} = Watch.preview(build, owner.id, "when 5 are going", tool_call: stub(shape))
      assert {:error, msg} = Watch.commit(build, account().id, a["token"], [])
      assert is_binary(msg)

      {:ok, b} = Watch.preview(build, owner.id, "when 5 are going", tool_call: stub(shape))
      assert {:error, :expired} = Watch.commit(other_build, owner.id, b["token"], [])
    end

    test "not an event pattern is read by the general route NOW, and saves nothing" do
      owner = account()
      build = potluck(owner)

      assert {:ok, reply} =
               Watch.preview(build, owner.id, "tell me when the Lakers win",
                 tool_call: stub(%{"kind" => "none"}),
                 router_call: router(%{"kind" => "monitor"})
               )

      assert reply["kind"] == "none"
      # The row names what it watches – the host's own words when the router
      # wrote none – never "Mimi keeps an eye on this" (stress pass, Sep 30 2026).
      assert reply["sentence"] == "Tells you when this happens: “tell me when the Lakers win”"
      assert reply["words"] == nil
      assert is_binary(reply["token"])
      assert Repo.all(from(r in Rule, where: r.build_id == ^build.id)) == []

      assert {:ok, %{"sentence" => said}} =
               Watch.preview(build, owner.id, "tell me every time someone new joins",
                 tool_call: stub(%{"kind" => "none"}),
                 router_call: router(%{"kind" => "monitor", "effect" => "notify", "message" => "Someone new has joined."})
               )

      assert said == "Tells you “Someone new has joined.” when it happens"
    end

    # Stress set 4 (Sep 30 2026): "When questions changes: notify \"…\"" – a
    # state key and a verb from the code, on the row a host approves.
    test "a change-watch row reads as a host would say it", _ do
      owner = account()
      build = potluck(owner)

      assert {:ok, %{"sentence" => said}} =
               Watch.preview(build, owner.id, "tell me when the menu changes",
                 tool_call: stub(%{"kind" => "none"}),
                 router_call: router(%{"kind" => "on_change", "change_field" => "courses", "effect" => "notify", "message" => "The menu changed."})
               )

      assert said == "When anything in courses changes: tell you “The menu changed.”"
    end

    # PRODUCT-FLOW "What we found": a model-written message could reach guests
    # unread. The words are on the row before the tap, and the tap saves them.
    @chair %{"kind" => "scheduled", "effect" => "notify_all", "message" => "Bring a folding chair", "at" => "18:00"}

    test "a message to everyone shows its words before the tap, and the tap saves exactly those" do
      owner = account()
      build = potluck(owner)
      calls = :counters.new(1, [])

      counted = fn s, u, t ->
        :counters.add(calls, 1, 1)
        router(@chair).(s, u, t)
      end

      {:ok, reply} =
        Watch.preview(build, owner.id, "every day at 6 tell everyone to bring a chair",
          tool_call: stub(%{"kind" => "none"}),
          router_call: counted
        )

      assert reply["words"] == "Bring a folding chair"
      assert reply["sentence"] =~ "Bring a folding chair"
      assert reply["detail"] =~ "Everyone on the event"

      # The preview wrote nothing to the page.
      assert Sandbox.get_build!(build.id).raw_code == build.raw_code

      assert {:ok, _} = Watch.commit(build, owner.id, reply["token"], [])
      ast = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
      sent = ast["actions"] |> Map.values() |> Enum.filter(&(&1["type"] == "notify_all"))
      assert Enum.map(sent, & &1["message"]) == ["Bring a folding chair"]

      # One model call, on the preview. The commit had no way to reach one.
      assert :counters.get(calls, 1) == 1
    end

    # WALK-LOG journey 4: "You asked" quoted Mimi's rewording.
    test "the alert keeps what the host typed as what they asked" do
      owner = account()
      build = potluck(owner)
      shape = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 20}

      {:ok, reply} =
        Watch.preview(build, owner.id, "tell me when 20 people are going",
          tool_call: stub(shape),
          said: "when 20 say yes let me know"
        )

      assert {:ok, %{"rule_id" => id}} = Watch.commit(build, owner.id, reply["token"], [])
      assert Autogenesis.Repo.get!(Autogenesis.Notifications.Rule, id).source_prompt == "when 20 say yes let me know"
    end

    # WALK-LOG journey 4: "every Monday" previewed as "selected days".
    test "a weekly send names its day before the tap" do
      owner = account()
      build = potluck(owner)
      monday = Map.put(@chair, "days", [1])

      {:ok, reply} =
        Watch.preview(build, owner.id, "every Monday at 6 tell everyone to bring a chair",
          tool_call: stub(%{"kind" => "none"}),
          router_call: router(monday)
        )

      assert reply["sentence"] =~ "Mondays at 6:00 PM"
      refute reply["sentence"] =~ "selected days"
    end

    test "the direct door never saves a message to everyone nobody read" do
      owner = account()
      build = potluck(owner)

      assert {:error, msg} =
               Autogenesis.AutomationRouter.route(build, owner.id, "every day at 6 tell everyone to bring a chair", 0,
                 router_call: router(@chair)
               )

      assert msg =~ "read the words"
      assert Sandbox.get_build!(build.id).raw_code == build.raw_code

      # Positive control: the same door still saves a note to the host alone.
      mine = %{@chair | "effect" => "notify"}
      assert {:ok, %{"status" => "created"}} =
               Autogenesis.AutomationRouter.route(build, owner.id, "every day at 6 remind me", 0, router_call: router(mine))
    end

    # Owner, Sep 25: a trigger that needs a fresh judgment on every fire costs
    # a model call per look, so neither reader offers one.
    test "a trigger that needs judging every time is refused by both readers, and nothing is held or saved" do
      owner = account()
      build = potluck(owner)
      complex = Autogenesis.EventAlert.too_complex()

      # Caught by the event reader.
      assert {:error, ^complex} =
               Watch.preview(build, owner.id, "tell me if anyone mentions an allergy",
                 tool_call: stub(%{"kind" => "none", "needs_judgment" => true})
               )

      # Passed on as not an event pattern, caught by the general reader – even
      # beside a kind it could otherwise have saved.
      assert {:error, ^complex} =
               Watch.preview(build, owner.id, "when a dish sounds nut-free, add it to the menu",
                 tool_call: stub(%{"kind" => "none"}),
                 router_call: router(%{"kind" => "becomes", "needs_judgment" => true, "collection" => "dishes", "becomes_field" => "dietary", "becomes_value" => "nut-free"})
               )

      assert {:error, ^complex} =
               Autogenesis.AutomationRouter.route(build, owner.id, "if a guest sounds upset, tell me", 0,
                 router_call: router(%{"kind" => "monitor", "needs_judgment" => true})
               )

      assert Repo.all(from(r in Rule, where: r.build_id == ^build.id)) == []
      assert Sandbox.get_build!(build.id).raw_code == build.raw_code
      assert Sandbox.Store.get_raw(build.id, "watch_drafts", %{}) |> Map.get("drafts", %{}) == %{}
    end

    # AUTOMATIONS: a page change is worked out before the tap, shown on the
    # row, and the tap files exactly that plan – no model call after it.
    test "an alert that changes the page shows the change, and the tap files the plan it showed" do
      owner = account()
      build = potluck(owner)
      shape = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 20, "edit" => "change the header to We're full!"}
      plan = %{"lane" => "targeted", "edits" => [%{"nid" => "n1", "type" => "Heading", "set" => %{"text" => "We're full!"}}], "summary" => "Header now reads We're full!"}
      planned = :counters.new(1, [])

      planner = fn _json, intent ->
        :counters.add(planned, 1, 1)
        assert intent == "change the header to We're full!"
        {:ok, plan}
      end

      {:ok, reply} = Watch.preview(build, owner.id, "when 20 are going change the header", tool_call: stub(shape), edit_planner: planner)
      assert reply["sentence"] == "When 20 people are going, change the page"
      assert reply["edit"] == "Changes the page: Header now reads We're full!"
      assert reply["acts"] == true
      assert reply["warning"] == nil

      assert {:ok, %{"rule_id" => id}} = Watch.commit(build, owner.id, reply["token"], [])
      [%{"type" => "page_edit", "edit_id" => edit_id}] = Repo.get!(Rule, id).on_fire_actions
      assert Autogenesis.AutomationEdit.get(build.id, edit_id)["edits"] == plan["edits"]
      assert :counters.get(planned, 1) == 1
    end

    test "a page change the edit lanes cannot express is refused on the row, and nothing is held" do
      owner = account()
      build = potluck(owner)
      shape = %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 20, "edit" => "make it feel festive"}

      assert {:error, msg} =
               Watch.preview(build, owner.id, "when 20 are going make it festive", tool_call: stub(shape), edit_planner: fn _, _ -> :escalate end)

      assert msg =~ "Say exactly what should change"
      assert Sandbox.Store.get_raw(build.id, "watch_drafts", %{}) |> Map.get("drafts", %{}) == %{}
    end

    test "closing RSVPs warns while the event's switch is off, and only that act does" do
      owner = account()
      build = potluck(owner)

      {:ok, closing} = Watch.preview(build, owner.id, "at 30 close rsvps", tool_call: stub(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 30, "then" => "rsvp_close"}))
      assert closing["warning"] == Watch.acts_off_line()

      {:ok, plain} = Watch.preview(build, owner.id, "at 30 tell me", tool_call: stub(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 30}))
      assert plain["warning"] == nil
    end

    test "a scheduled page change is planned on the row and filed on the tap, marked as the host's" do
      owner = account()
      build = potluck(owner)
      spec = %{"kind" => "scheduled", "effect" => "page_edit", "edit" => "put the header back to Potluck", "at" => "09:00", "days" => [1]}
      plan = %{"lane" => "targeted", "edits" => [%{"nid" => "n1", "type" => "Heading", "set" => %{"text" => "Potluck"}}], "summary" => "Header back to Potluck"}

      {:ok, reply} =
        Watch.preview(build, owner.id, "every monday put the header back",
          tool_call: stub(%{"kind" => "none"}),
          router_call: router(spec),
          edit_planner: fn _, _ -> {:ok, plan} end
        )

      assert reply["edit"] == "Changes the page: Header back to Potluck"
      assert reply["acts"] == true
      assert Sandbox.get_build!(build.id).raw_code == build.raw_code

      assert {:ok, _} = Watch.commit(build, owner.id, reply["token"], [])
      ast = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
      [entry] = Enum.filter(ast["scheduled_actions"] || [], &(&1["by"] == "host"))
      assert entry["asked"] == "every monday put the header back"
      assert %{"type" => "page_edit", "edit_id" => edit_id} = ast["actions"][entry["action_id"]]
      assert Autogenesis.AutomationEdit.get(build.id, edit_id)["summary"] == "Header back to Potluck"

      # Listed as the host's, with their words.
      row = Enum.find(Autogenesis.Running.list_json(build, owner.id), &(&1["id"] == "auto:scheduled:#{entry["id"]}"))
      assert row["author"] == "you"
      assert row["area"] == "yours"
      assert row["asked"] == "every monday put the header back"
    end

    test "the direct door never saves a page change nobody saw" do
      owner = account()
      build = potluck(owner)
      spec = %{"kind" => "scheduled", "effect" => "page_edit", "edit" => "hide the list", "at" => "09:00"}

      assert {:error, msg} = Autogenesis.AutomationRouter.route(build, owner.id, "every day hide the list", 0, router_call: router(spec))
      assert msg =~ "see the change"
      assert Sandbox.get_build!(build.id).raw_code == build.raw_code
    end

    test "\"tell me\" on a page trigger tells the host, not the guest whose tap tripped it" do
      owner = account()
      build = potluck(owner)
      spec = %{"kind" => "on_change", "change_field" => "dishes", "effect" => "notify", "message" => "Someone added a dish"}

      assert {:ok, _} = Autogenesis.AutomationRouter.route(build, owner.id, "tell me when dishes change", 0, router_call: router(spec))
      ast = Jason.decode!(Sandbox.get_build!(build.id).raw_code)
      trig = Enum.find(ast["triggers"] || [], &(&1["by"] == "host"))
      assert [%{"type" => "notify", "to" => "$owner"}] = trig["do"]
      assert Autogenesis.Automations.audience_of(trig["do"], :guests) == :you
    end

    test "Change it on a page automation replaces it once the new one is saved" do
      owner = account()
      build = potluck(owner)
      monday = %{"kind" => "scheduled", "effect" => "notify", "message" => "Plan the week", "at" => "09:00", "days" => [1]}
      assert {:ok, _} = Autogenesis.AutomationRouter.route(build, owner.id, "every monday remind me", 0, router_call: router(monday))
      [old] = Autogenesis.Automations.list(build.id)["scheduled"] |> Enum.filter(&(&1["by"] == "host"))

      tuesday = %{monday | "days" => [2]}

      {:ok, reply} =
        Watch.preview(Sandbox.get_build!(build.id), owner.id, "make it tuesday",
          tool_call: stub(%{"kind" => "none"}),
          router_call: router(tuesday),
          replaces: "auto:scheduled:#{old["id"]}"
        )

      assert {:ok, _} = Watch.commit(Sandbox.get_build!(build.id), owner.id, reply["token"], [])
      mine = Autogenesis.Automations.list(build.id)["scheduled"] |> Enum.filter(&(&1["by"] == "host"))
      assert [%{"days" => [2]}] = mine
    end

    test "a refusal is words, and holds nothing" do
      owner = account()
      build = potluck(owner)
      shape = %{"kind" => "named", "list" => "claimed_item_names", "value" => "Ice"}

      assert {:error, msg} = Watch.preview(build, owner.id, "when someone takes the ice", tool_call: stub(shape))
      assert msg =~ "no \"Ice\" on the bring list"
      assert msg =~ "Mains"
    end

    test "an alert made before shapes existed can still be changed through a preview" do
      owner = account()
      build = potluck(owner)

      {:ok, legacy, :created} =
        Autogenesis.Notifications.find_or_create_rule(%{
          "user_id" => owner.id,
          "build_id" => build.id,
          "topic" => "event",
          "params" => %{"build_id" => build.id, "viewer_id" => owner.id},
          "trigger_clauses" => [%{"op" => "gte", "left" => "$state.event.going", "right" => 20}],
          "trigger_combinator" => "and",
          "target_state_key" => "event",
          "display_text" => "Alert when 20 are going"
        })

      assert Watch.previewable?(legacy)

      read_against =
        fn _s, user, _t, _o ->
          assert user =~ "AN ALERT THAT SAYS: Alert when 20 are going"
          {:ok, %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 25}, %{}}
        end

      {:ok, changed} = Watch.preview(build, owner.id, "make it 25", rule_id: legacy.id, tool_call: read_against)
      assert {:ok, %{"rule_id" => id}} = Watch.commit(build, owner.id, changed["token"], nil)
      assert id == legacy.id
      assert Repo.get!(Rule, id).shape["value"] == 25

      # One that also changes the PAGE keeps the old path, so nothing it does
      # is dropped by a preview that can only close or reopen RSVPs.
      refute Watch.previewable?(%{legacy | shape: nil, on_fire_actions: [%{"type" => "set_value"}]})
    end

    test "a change keeps the same rule, with the new line" do
      owner = account()
      build = potluck(owner)

      {:ok, made} =
        Watch.preview(build, owner.id, "when 20 are going",
          tool_call: stub(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 20})
        )

      {:ok, %{"rule_id" => id}} = Watch.commit(build, owner.id, made["token"], [])

      {:ok, changed} =
        Watch.preview(build, owner.id, "make it 25",
          rule_id: id,
          tool_call: stub(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 25})
        )

      assert changed["sentence"] == "When 25 people are going"
      assert {:ok, %{"rule_id" => ^id, "status" => "changed"}} = Watch.commit(build, owner.id, changed["token"], nil)
      assert Repo.get!(Rule, id).display_text == "When 25 people are going"
    end
  end
end
