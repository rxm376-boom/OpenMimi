defmodule Autogenesis.EventAlertTest do
  @moduledoc """
  EVENT-ALERTS-PLAN §3.2–§3.3 and §7 — the event alert shapes, their clock
  facts, and the sentences the platform writes. Pure: no model, no database.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{EventAlert, EventFacts}
  alias Autogenesis.Notifications.{Rule, Trigger}

  # Saturday 19 Sep 2026, 7 PM to 11 PM.
  @dated %{lifecycle: "dated", lifecycle_param: "2026-09-19", start_time: "19:00", end_time: "23:00"}

  defp at(iso), do: NaiveDateTime.from_iso8601!(iso)

  defp ctx(build \\ @dated, now \\ "2026-09-14T12:00:00", extra \\ %{}) do
    now = at(now)

    facts =
      %{
        "going" => 23,
        "not_responded" => 4,
        "capacity" => 40,
        "spots_left" => 17,
        "rain_chance" => nil,
        "answered_names" => ["Sam", "Priya"],
        "going_names" => ["Sam"],
        "open_item_names" => ["Turkey", "Pie"],
        "claimed_item_names" => ["Ice"]
      }
      |> Map.merge(EventFacts.time_facts(build, now))
      |> Map.merge(Map.get(extra, :facts, %{}))

    %{
      facts: facts,
      people: ["Sam", "Priya", "Jo"],
      items: ["Turkey", "Pie", "Ice"],
      lifecycle: build.lifecycle,
      next_date: Autogenesis.Occurrence.next(build, NaiveDateTime.to_date(now)),
      start_time: Map.get(build, :start_time),
      end_time: Map.get(build, :end_time),
      now: now,
      title: "Potluck"
    }
    |> Map.merge(Map.drop(extra, [:facts]))
  end

  defp ok(shape, c \\ ctx()) do
    assert {:ok, p} = EventAlert.preview(shape, c)
    p
  end

  defp refused(shape, c \\ ctx()) do
    assert {:error, msg} = EventAlert.preview(shape, c)
    refute msg =~ "—"
    msg
  end

  describe "clock facts" do
    test "a dated event counts down to its start, its end and its day" do
      f = EventFacts.time_facts(@dated, at("2026-09-19T17:00:00"))
      assert f["hours_to_start"] == 2.0
      assert f["hours_to_end"] == 6.0
      assert f["hours_to_day"] == -17.0
      assert f["hours_since_end"] == nil
    end

    test "and counts up once it is over" do
      f = EventFacts.time_facts(@dated, at("2026-09-20T09:00:00"))
      assert f["hours_since_end"] == 10.0
      assert f["hours_since_day"] == 9.0
    end

    test "no start time counts from the start of the day, and the end is the day's end" do
      f = EventFacts.time_facts(%{@dated | start_time: nil, end_time: nil}, at("2026-09-18T18:00:00"))
      assert f["hours_to_start"] == 6.0
      assert f["hours_to_end"] == 30.0
    end

    test "an evening that runs past midnight ends the next day" do
      late = %{@dated | start_time: "22:00", end_time: "02:00"}
      f = EventFacts.time_facts(late, at("2026-09-19T23:00:00"))
      assert f["hours_to_end"] == 3.0
    end

    test "a recurring event rolls forward, and the last meeting is still reachable" do
      # Thursdays, 7 to 9 PM. Friday morning: the next is six days out, and
      # last night is twelve hours gone — the morning after is expressible.
      weekly = %{lifecycle: "recurring", lifecycle_param: "weekly:thu", start_time: "19:00", end_time: "21:00"}
      f = EventFacts.time_facts(weekly, at("2026-09-18T09:00:00"))
      assert f["hours_to_start"] == 154.0
      assert f["hours_since_end"] == 12.0
      assert f["hours_since_day"] == 9.0
    end

    test "no date, no clock facts — but the local day is always there" do
      f = EventFacts.time_facts(%{lifecycle: "ongoing", lifecycle_param: nil}, at("2026-09-14T09:00:00"))
      assert f["hours_to_start"] == nil
      assert f["hours_since_end"] == nil
      assert f["local_day"] == Date.diff(~D[2026-09-14], ~D[1970-01-01]) + 0.375
    end
  end

  describe "count" do
    test "a number already past its line is said, and stored as matched" do
      p = ok(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 20})
      assert p.sentence == "When 20 people are going"
      assert p.matched_now and p.last_matched
      assert p.detail == "23 people are going now – Mimi tells you the next time it happens."
      assert p.attrs["poll_interval_minutes"] == 15
    end

    # Stress set 5 (Sep 30 2026): "if anyone says maybe, add a line to the
    # lunch description" read "1 people say maybe now – Mimi tells you the
    # next time it happens" – a page change promised as a message to the host.
    test "already true: one is singular, and the line says what the automation does" do
      one = ctx(@dated, "2026-09-14T12:00:00", %{facts: %{"maybe" => 1}})
      maybe = %{"kind" => "count", "fact" => "maybe", "op" => "gte", "value" => 1}

      assert ok(maybe, one).detail == "1 person says maybe now – Mimi tells you the next time it happens."
      assert ok(Map.put(maybe, "edit", "add a line to the lunch description"), one).detail ==
               "1 person says maybe now – the page changes the next time it happens."

      eleven = ctx(@dated, "2026-09-14T12:00:00", %{facts: %{"maybe" => 11}})
      assert ok(maybe, eleven).detail =~ "11 people say maybe now"
    end

    test "the table's wording" do
      say = fn fact, op, v -> ok(%{"kind" => "count", "fact" => fact, "op" => op, "value" => v}).sentence end

      assert say.("spots_left", "lte", 3) == "When only 3 spots are left"
      assert say.("not_responded", "eq", 0) == "When everyone has answered"
      assert say.("going", "lt", 25) == "If fewer than 25 are going"
      assert say.("going", "gt", 29) == "When 30 people are going"
      assert say.("rain_chance", "gt", "60") == "If the chance of rain goes over 60%"
    end

    test "a forecast nobody has yet is told as such" do
      p = ok(%{"kind" => "count", "fact" => "rain_chance", "op" => "gt", "value" => 60})
      assert p.detail == "No forecast yet – Mimi checks once there is one."
      refute p.matched_now
    end

    test "closing RSVPs rides along, and nothing else can" do
      p = ok(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 30, "then" => "rsvp_close"})
      assert p.sentence == "When 30 people are going, close RSVPs"
      assert p.can_act
      assert p.attrs["on_fire_actions"] == [%{"type" => "event_action", "verb" => "rsvp_close"}]

      q = ok(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 30, "then" => "send_blast"})
      assert q.attrs["on_fire_actions"] == []
    end

    test "a fact outside the table is refused" do
      assert refused(%{"kind" => "count", "fact" => "page_views", "op" => "gte", "value" => 1}) =~ "can't watch"
    end

    test "no capacity, no spots to count" do
      c = ctx(@dated, "2026-09-14T12:00:00", %{facts: %{"capacity" => nil, "spots_left" => nil}})
      assert refused(%{"kind" => "count", "fact" => "spots_left", "op" => "lte", "value" => 3}, c) =~ "no limit on spots"
    end
  end

  describe "time" do
    test "the night before, whatever time it starts" do
      p = ok(%{"kind" => "time", "anchor" => "day", "offset_days" => -1, "at" => "18:00"})
      assert p.sentence == "The night before"
      assert p.detail == "Fri 18 Sep, 6 PM"
      assert p.attrs["poll_interval_minutes"] == 5

      assert p.attrs["trigger_clauses"] == [
               %{"op" => "lte", "left" => "$state.event.hours_to_day", "right" => 6},
               %{"op" => "gt", "left" => "$state.event.hours_to_day", "right" => 3}
             ]
    end

    test "it matches at its moment and not before or long after" do
      p = ok(%{"kind" => "time", "anchor" => "day", "offset_days" => -1, "at" => "18:00"})
      clauses = p.attrs["trigger_clauses"]
      matches? = fn iso -> Trigger.fires?(clauses, "and", %{"event" => EventFacts.time_facts(@dated, at(iso))}) end

      refute matches?.("2026-09-18T17:50:00")
      assert matches?.("2026-09-18T18:05:00")
      refute matches?.("2026-09-18T21:30:00")
    end

    test "hours around the start and the end" do
      assert ok(%{"kind" => "time", "anchor" => "start", "offset_hours" => -2}).sentence == "2 hours before it starts"
      assert ok(%{"kind" => "time", "anchor" => "start", "offset_hours" => -2}).detail == "Sat 19 Sep, 5 PM"
      assert ok(%{"kind" => "time", "anchor" => "end", "offset_hours" => 1}).sentence == "An hour after it ends"
    end

    test "the morning after carries the host's own words" do
      p = ok(%{"kind" => "time", "anchor" => "day", "offset_days" => 1, "at" => "09:00", "note" => "send the photos."})
      assert p.sentence == "The morning after – send the photos"
      assert p.attrs["message_template"] == "send the photos"

      clauses = p.attrs["trigger_clauses"]
      assert Trigger.fires?(clauses, "and", %{"event" => EventFacts.time_facts(@dated, at("2026-09-20T09:10:00"))})
    end

    test "no date, no start time, a moment gone — each refused in words" do
      undated = %{lifecycle: "tbd", lifecycle_param: nil, start_time: nil, end_time: nil}

      assert refused(%{"kind" => "time", "anchor" => "day", "offset_days" => -1, "at" => "18:00"}, ctx(undated)) =~
               "no date yet"

      assert refused(%{"kind" => "time", "anchor" => "start", "offset_hours" => -2}, ctx(%{@dated | start_time: nil})) =~
               "no start time"

      assert refused(
               %{"kind" => "time", "anchor" => "day", "offset_days" => -1, "at" => "18:00"},
               ctx(@dated, "2026-09-19T12:00:00")
             ) == "The night before has already passed."
    end

    test "a recurring event's moment comes round again, so it is accepted" do
      weekly = %{lifecycle: "recurring", lifecycle_param: "weekly:thu", start_time: "19:00", end_time: "21:00"}
      p = ok(%{"kind" => "time", "anchor" => "day", "offset_days" => -1, "at" => "18:00"}, ctx(weekly, "2026-09-17T12:00:00"))
      assert p.sentence == "The night before, each time"
      assert p.detail =~ "Next: "
    end
  end

  describe "still" do
    test "an item still unclaimed by a weekday" do
      p =
        ok(%{
          "kind" => "still",
          "by" => %{"weekday" => "friday"},
          "condition" => %{"kind" => "named", "list" => "open_item_names", "value" => "turkey"}
        })

      assert p.sentence == "If “Turkey” is still unclaimed on Fri 18 Sep"
      assert p.shape["condition"]["value"] == "Turkey"

      clauses = p.attrs["trigger_clauses"]
      facts = fn iso -> Map.merge(ctx().facts, EventFacts.time_facts(@dated, at(iso))) end
      refute Trigger.fires?(clauses, "and", %{"event" => facts.("2026-09-18T08:00:00")})
      assert Trigger.fires?(clauses, "and", %{"event" => facts.("2026-09-18T09:30:00")})
    end

    test "a count, days before" do
      p =
        ok(%{
          "kind" => "still",
          "by" => %{"days_before" => 3},
          "condition" => %{"kind" => "count", "fact" => "going", "op" => "lt", "value" => 10}
        })

      assert p.sentence == "If fewer than 10 are going 3 days before"
      assert p.detail == "Wed 16 Sep"
    end

    test "by Friday, said on a Friday after its hour, means next Friday" do
      # Read as today, it would be stored already true and never fire.
      later = %{@dated | lifecycle_param: "2026-09-30"}
      shape = %{
        "kind" => "still",
        "by" => %{"weekday" => "friday"},
        "condition" => %{"kind" => "count", "fact" => "going", "op" => "lt", "value" => 10}
      }

      assert ok(shape, ctx(later, "2026-09-18T08:00:00")).shape["by"] == %{"date" => "2026-09-18"}
      assert ok(shape, ctx(later, "2026-09-18T14:00:00")).shape["by"] == %{"date" => "2026-09-25"}
    end

    test "a day after the event, or no date to count back from, is refused" do
      after_it = %{
        "kind" => "still",
        "by" => %{"date" => "2026-09-25"},
        "condition" => %{"kind" => "count", "fact" => "going", "op" => "lt", "value" => 10}
      }

      assert refused(after_it) =~ "after the event"

      undated = %{lifecycle: "ongoing", lifecycle_param: nil, start_time: nil, end_time: nil}

      assert refused(%{after_it | "by" => %{"days_before" => 3}}, ctx(undated)) =~ "no date yet"
    end
  end

  describe "named" do
    test "a name snaps to the roster's spelling, and one already true is said" do
      p = ok(%{"kind" => "named", "list" => "answered_names", "value" => "sam"})
      assert p.sentence == "When Sam answers"
      assert p.matched_now
      assert p.detail == "Sam has already answered."
    end

    test "an item, taken by anyone" do
      p = ok(%{"kind" => "named", "list" => "claimed_item_names", "value" => "the pie"})
      assert p.sentence == "When someone takes “Pie”"
      refute p.matched_now
    end

    test "someone who is not here is refused, naming who is" do
      msg = refused(%{"kind" => "named", "list" => "answered_names", "value" => "Zed"})
      assert msg =~ "Zed"
      assert msg =~ "Sam, Priya, Jo"
    end
  end

  describe "the edges of the vocabulary" do
    test "anything that speaks to guests is refused" do
      assert refused(%{"kind" => "count", "speaks_to_guests" => true}) =~ "only ever tells you"
    end

    test "a trigger that needs judging on every fire is refused in plain words, whatever else is filled in" do
      for shape <- [
            %{"kind" => "none", "needs_judgment" => true},
            %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 1, "needs_judgment" => true},
            %{"kind" => "count", "speaks_to_guests" => true, "needs_judgment" => true}
          ] do
        assert refused(shape) == EventAlert.too_complex()
      end

      # The flag survives the model's loose output: string or atom keys.
      assert refused(%{kind: "none", needs_judgment: true}) == EventAlert.too_complex()
      assert EventAlert.too_complex() == "That's a complex request Mimi can't set up yet."
    end

    test "a need guests pick on the RSVP is watched by its label, and anything else is refused with the list" do
      p = ok(%{"kind" => "named", "list" => "need_names", "value" => "nut allergy"})
      assert p.sentence == "When anyone picks “Nut allergy”"
      assert [%{"left" => "$state.event.need_names", "op" => "has", "right" => "Nut allergy"}] = p.attrs["trigger_clauses"]

      msg = refused(%{"kind" => "named", "list" => "need_names", "value" => "loves jazz"})
      assert msg =~ "Vegetarian"

      assert ok(%{"kind" => "count", "fact" => "dietary_needs", "op" => "gte", "value" => 3}).sentence == "When 3 people have a food need"
      assert ok(%{"kind" => "count", "fact" => "access_needs", "op" => "gte", "value" => 1}).sentence == "When 1 person has an access need"
    end

    test "the needs on the event are labels, never people, and \"other\" is not one" do
      assert Autogenesis.EventFacts.need_names(%{"nut_allergy" => 1, "vegetarian" => 0, "other" => 2, "step_free" => 1}) ==
               ["Nut allergy", "Step-free access"]
    end

    test "it can do more than tell: a page value, a page change, words for everyone" do
      c = Map.put(ctx(), :ast, %{"state" => %{"mood" => "calm", "_c0" => "x"}, "actions" => %{}})

      p =
        ok(
          %{
            "kind" => "count",
            "fact" => "going",
            "op" => "gte",
            "value" => 30,
            "change" => %{"effect" => "set_value", "target" => "mood", "value" => "party"},
            "edit" => "change the header to We're full!",
            "tell_everyone" => "We're full – see you there!"
          },
          c
        )

      assert p.sentence == "When 30 people are going, set mood, change the page, tell everyone"
      assert p.can_act
      refute p.rsvp_act
      assert p.words == "We're full – see you there!"
      assert p.edit == "change the header to We're full!"

      types = Enum.map(p.attrs["on_fire_actions"], & &1["type"])
      assert types == ["update_state", "notify_all", "page_edit"]
      assert Enum.find(p.attrs["on_fire_actions"], &(&1["type"] == "notify_all"))["written_by"] == "mimi"

      # A page value the page does not have is refused, in the router's words.
      assert refused(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 30, "change" => %{"effect" => "set_value", "target" => "zzz"}}, c) =~ "couldn't find"

      # Only the RSVP act answers to the event's switch.
      assert ok(%{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 30, "then" => "rsvp_close"}).rsvp_act
    end

    test "the reader is told what a judgment request looks like" do
      assert EventAlert.system_prompt() =~ "needs_judgment"
      assert Map.has_key?(EventAlert.tool().input_schema.properties, :needs_judgment)
    end

    test "not an event pattern goes to the general route" do
      assert EventAlert.preview(%{"kind" => "none"}, ctx()) == :none
    end

    test "every kind compiles to a rule the engine and the schema accept" do
      shapes = [
        %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 20},
        %{"kind" => "time", "anchor" => "day", "offset_days" => -1, "at" => "18:00"},
        %{"kind" => "time", "anchor" => "end", "offset_hours" => 2},
        %{"kind" => "still", "by" => %{"days_before" => 2}, "condition" => %{"kind" => "named", "list" => "open_item_names", "value" => "pie"}},
        %{"kind" => "named", "list" => "going_names", "value" => "Jo"}
      ]

      for shape <- shapes do
        p = ok(shape)
        assert :ok = Trigger.validate_clauses(p.attrs["trigger_clauses"])

        cs = Rule.changeset(%Rule{}, Map.merge(p.attrs, %{"user_id" => 1, "build_id" => 1}))
        assert cs.valid?, inspect(cs.errors)
        refute p.sentence =~ "—"
        refute to_string(p.detail) =~ "—"
        refute p.attrs["message_template"] =~ "—"
      end
    end

    test "every fact a shape reads is one EventFacts publishes" do
      missing = EventAlert.facts_read() -- EventFacts.keys()
      assert missing == [], "compiles against facts nothing publishes: #{inspect(missing)}"
    end

    test "the model is behind a function, so a test never reaches one" do
      stub = fn _system, user, tool, _opts ->
        assert tool.name == "event_alert"
        assert user =~ "REQUEST: tell me when 20 people RSVP"
        {:ok, %{"kind" => "count", "fact" => "going", "op" => "gte", "value" => 20}, %{}}
      end

      assert {:ok, shape} = EventAlert.read("tell me when 20 people RSVP", ctx(), tool_call: stub)
      assert ok(shape).sentence == "When 20 people are going"
    end
  end
end
