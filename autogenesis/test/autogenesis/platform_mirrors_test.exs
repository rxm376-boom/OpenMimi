defmodule Autogenesis.PlatformMirrorsTest do
  @moduledoc """
  A PAGE READS THE EVENT'S OWN FACTS AND NEVER KEEPS A SECOND COPY OF THEM.

  (Was `GoalDeadlineTest`. The `goal` time shape and the `drive` archetype
  were removed on Sep 20 2026 — UX-AUDIT-9 — so the four tests here about
  setting and reading a drive's optional deadline went with them: there is no
  such fact any more, and a fundraiser has an ordinary event date. What the
  file was really holding is the CORPUS RULE underneath those tests, which is
  not about drives at all and is the reason it is still here.)

  THE RULE, in two halves:

    * NO PAGE WRITES A KEY THE PLATFORM MIRRORS INTO IT. A `*_target`
      declaration names a MIRROR, not a copy: whatever the page writes there
      is overwritten on the next mount, so an in-page editor for one is a
      control that looks like it works and silently loses the host's edit.
    * EVERY COUNTDOWN ON THE PLATFORM'S DATE IS GATED ON IT. `daysUntil/1`
      answers 0 for an unparseable target, so an ungated countdown reads
      "Today" on every page whose date is absent — a tbd page before the
      lock, a series past its declared end.

  EIGHT PAGES HAD BROKEN THE FIRST HALF. A corpus sweep found the shape in
  fundraiser, silent-auction, star-bank, project-tracker, momentum-habits,
  dog-care and tutor-schedule – and worst, in gift-exchange, which kept an
  `event` COLLECTION carrying the title, the date and the budget, written by a
  second create form and read back through an array_first, with a page trigger
  nudging the host off its own copy of the date. Two more, fundraiser and
  bake-sale, shipped an in-page editor for the TARGET, which is a mirror: the
  next mount reverted the host's edit without a word.

  WHAT IS NOT THE SHAPE, and is left alone: band-practice counting down to the
  GIG it is rehearsing for, recall to the exam it is revising for,
  buddy-workout-tracker to the race – facts about the world. bowling-night's
  deposit and move-day's van are sub-moments on the day. date-poll and
  reunion's `event_date` is a DatePoll `date_target`, which the platform
  writes: a mirror, not a copy. So the guard that generalizes is not "no page
  counts down to a date it also has a picker for" – that one cannot tell these
  apart – but the two below: no page WRITES a key the platform mirrors, and
  every countdown on the platform's date is GATED on it.
  """
  use ExUnit.Case, async: true

  @source_dir Path.expand("../../priv/templates", __DIR__)

  # The pages that kept a second copy of the event's own moment, with
  # what each one kept: {template, its key, its $local drafts, the actions
  # that wrote it}. gift-exchange kept a whole record and gets its own test.
  @rebound [
    {"fundraiser.json", "deadline", ["deadline_draft"], ~w(set_deadline clear_deadline)},
    {"silent-auction.json", "closes_at", ["closes_draft"], ~w(set_closing_time)},
    {"star-bank.json", "end_date", ["end_draft"], ~w(set_end_date clear_end_date)},
    {"project-tracker.json", "event_date", [], ~w(set_event_date)},
    {"tutor-schedule.json", "day", [], []}
  ]

  # Helpers at MODULE level: a defp inside a describe hides from a 2-space
  # scan and ExUnit has its own opinion about them.
  defp template(name) do
    @source_dir |> Path.join(name) |> Autogenesis.SourceText.read!() |> Jason.decode!()
  end

  # Every string anywhere in a decoded template, so a scan cannot be dodged by
  # nesting.
  defp strings(node) when is_map(node), do: Enum.flat_map(node, fn {k, v} -> [k | strings(v)] end)
  defp strings(node) when is_list(node), do: Enum.flat_map(node, &strings/1)
  defp strings(node) when is_binary(node), do: [node]
  defp strings(_), do: []

  describe "the pages that kept their own" do
    test "not one of them carries a second copy of the event's moment" do
      for {name, key, drafts, actions} <- @rebound do
        ast = template(name)["ast"]

        refute Map.has_key?(ast["state"], key),
               "#{name} seeds $state.#{key} again – the event's own moment belongs to the platform"

        for d <- drafts do
          refute Map.has_key?(ast["local"] || %{}, d), "#{name} left an orphaned draft: $local.#{d}"
        end

        for a <- actions do
          refute Map.has_key?(ast["actions"] || %{}, a), "#{name} brought back #{a}"
        end

        refute Enum.any?(strings(ast), &String.contains?(&1, "$state." <> key)),
               "#{name} still reads $state.#{key} somewhere"
      end
    end

    test "gift-exchange stopped keeping a whole second event record" do
      # The worst of them: an `event` COLLECTION carrying the title, the date
      # and the budget, written by a second create form, read back through an
      # array_first, and a page trigger firing off its copy of the date.
      #
      # THE BUDGET WENT THE SAME WAY (the create walk, Sep 23 2026). It was
      # ruled the page's own and kept – until intake learned to read "$30
      # budget" into the event's cost per person. Then there were two: the
      # host's $30 on the event, and the page's `budget`, still 0, which is
      # what guests saw ("Budget $0.00 per gift"). The page reads the event's
      # cost now, and a host sets it where every other event's cost is set.
      ast = template("gift-exchange.json")["ast"]

      refute Map.has_key?(ast["state"], "event")
      refute Map.has_key?(ast["derived_keys"], "event_row")
      refute Map.has_key?(ast["schemas"], "event")
      refute Map.has_key?(ast["state"], "budget")
      refute Map.has_key?(ast["actions"], "set_budget")
      refute Enum.any?(strings(ast), &String.contains?(&1, "$state.budget"))
      assert Enum.any?(strings(ast), &String.contains?(&1, "$context.event.cost"))

      for a <- ~w(set_event clear_event load_event) do
        refute Map.has_key?(ast["actions"], a), "gift-exchange brought back #{a}"
      end

      refute Enum.any?(strings(ast), &String.contains?(&1, "event_row"))

      refute Enum.any?(ast["triggers"] || [], &(get_in(&1, ["due", "collection"]) == "event")),
             "a page trigger is still counting down off the page's own copy of the date"
    end

    test "a drive's target is the host's, not the page's" do
      # `outcome_target` in Settings is the number; the page's declared
      # goal_target key is where the platform MIRRORS it. Both templates also
      # shipped an in-page editor writing that key directly – an edit the very
      # next mount silently reverted, because apply_goal_target runs there.
      for {name, draft, actions} <- [
            {"fundraiser.json", "goal_draft", ~w(set_goal)},
            {"bake-sale.json", "goal_draft", []}
          ] do
        ast = template(name)["ast"]
        refute Map.has_key?(ast["local"] || %{}, draft), "#{name} left $local.#{draft}"

        for a <- actions do
          refute Map.has_key?(ast["actions"] || %{}, a), "#{name} brought back #{a}"
        end
      end
    end

    test "no page writes a key the platform mirrors into it" do
      # THE GENERAL RULE, and the one worth keeping: a *_target declaration
      # NAMES A MIRROR, not a copy. Whatever the page writes there is
      # overwritten by the platform on the next mount, so an in-page editor
      # for one is a control that looks like it works and silently loses.
      # Three templates had one; none does. No allowlist.
      bad =
        for {name, doc} <- docs_on_disk(),
            ast = doc["ast"],
            is_map(ast),
            keys = mirror_keys(ast),
            keys != [],
            {action, target} <- state_writes(ast, keys) do
          "#{name}: #{action} writes #{target}, which the platform mirrors"
        end

      assert bad == [],
             "pages fighting a platform mirror (the host edits these in " <>
               "Settings; the page only reads them):\n" <> Enum.join(bad, "\n")
    end

    test "every countdown on the platform's date is gated on it" do
      # daysUntil/1 answers 0 for an unparseable target, so an ungated
      # countdown reads "Today" on every page whose date is absent – a drive
      # with no deadline, a tbd page before the lock, a series past its
      # declared end. The gate costs nothing on a dated event, where the
      # binding is never empty.
      bad =
        for {name, doc} <- docs_on_disk(),
            is_map(doc["ast"]),
            node <- nodes(doc["ast"]),
            node["type"] == "Countdown",
            node["to"] == "$context.event.date",
            (node["visible_when"] || node["show"]) != "$context.event.date" do
          "#{name}: a countdown on the event's date with no gate on it"
        end

      assert bad == [], Enum.join(bad, "\n")
    end
  end

  # ── corpus helpers ─────────────────────────────────────────────────────

  defp docs_on_disk do
    @source_dir
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".json"))
    |> Enum.map(&{&1, @source_dir |> Path.join(&1) |> Autogenesis.SourceText.read!() |> Jason.decode!()})
  end

  defp nodes(node) when is_map(node) do
    [node | Enum.flat_map(node, fn {_k, v} -> nodes(v) end)]
  end

  defp nodes(list) when is_list(list), do: Enum.flat_map(list, &nodes/1)
  defp nodes(_), do: []

  # Every state key this page has declared as a PLATFORM MIRROR — the three
  # top-level ones and the two a component names on itself.
  defp mirror_keys(ast) do
    top =
      for k <- ~w(goal_target headcount_target sessions_target),
          v = ast[k],
          is_binary(v) and v != "",
          do: String.replace_prefix(v, "$state.", "")

    inner =
      for node <- nodes(ast),
          k <- ~w(date_target slot_target),
          v = node[k],
          is_binary(v) and v != "",
          do: String.replace_prefix(v, "$state.", "")

    Enum.uniq(top ++ inner)
  end

  defp state_writes(ast, keys) do
    for {name, action} <- ast["actions"] || %{},
        step <- [action | List.wrap(is_map(action) && action["steps"])],
        is_map(step),
        step["type"] in ~w(update_state clear_state),
        step["target"] in keys do
      {name, step["target"]}
    end
  end
end
