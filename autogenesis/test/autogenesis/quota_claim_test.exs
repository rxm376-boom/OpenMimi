defmodule Autogenesis.QuotaClaimTest do
  @moduledoc """
  THE WRITE SIDE OF `needed` (NAV-PLAN §7.6).

  `Claims` has always READ the quota — parse_items computes have/needed and
  `claimed?: have >= needed` — and nothing enforced it. `unique_by` is
  one-row-per-VALUE and the compound `match` is one-row-per-(person, thing), so
  on the QUOTA shape a thirteenth bottle inserted, `have` passed `needed`, and a
  page's "still needed" went negative. A client-side `disabled_when` is not a
  guard: two people tapping at once both pass it.

  Most of these cases are the NARROWINGS. A guard that refused a fill it could
  not reason about would break working pages to punish a shape the validator
  owns.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Claims, Templates}

  defp ast(needed_field \\ "needed") do
    %{
      "claims" =>
        %{
          "source" => "courses",
          "item" => "label",
          "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name"}
        }
        |> then(fn c -> if needed_field, do: Map.put(c, "needed", needed_field), else: c end)
    }
  end

  defp courses,
    do: [
      %{"id" => "main", "label" => "Main", "needed" => 2},
      %{"id" => "pud", "label" => "Pudding", "needed" => 1},
      %{"id" => "loose", "label" => "Anything else"}
    ]

  defp fill(course, who \\ "Sam"), do: %{"course_id" => course, "name" => who}

  describe "the pointer decides whether a write is a fill at all" do
    test "quota_spec fires for the FILLS list and nothing else" do
      a = ast()
      assert Claims.quota_spec(a, "dishes")
      refute Claims.quota_spec(a, "courses")
      refute Claims.quota_spec(a, "something_else")
    end

    test "the one-holder shape has no quota — that is unique_by's job" do
      one_holder = %{
        "claims" => %{"source" => "jobs", "item" => "label", "holder" => "claimed_by"}
      }

      refute Claims.quota_spec(one_holder, "jobs")
      refute Claims.quota_reached?(%{via: nil}, [], [], %{"x" => 1})
    end

    test "no pointer, no guard" do
      refute Claims.quota_spec(%{}, "dishes")
      refute Claims.quota_spec(%{"claims" => "nonsense"}, "dishes")
    end
  end

  describe "the count against needed" do
    test "under the number is allowed, at the number is refused" do
      spec = Claims.quota_spec(ast(), "dishes")

      refute Claims.quota_reached?(spec, courses(), [], fill("main"))
      refute Claims.quota_reached?(spec, courses(), [fill("main")], fill("main"))
      assert Claims.quota_reached?(spec, courses(), [fill("main"), fill("main", "Bo")], fill("main"))
    end

    test "fills for OTHER rows never count against this one" do
      spec = Claims.quota_spec(ast(), "dishes")
      others = [fill("pud"), fill("pud", "Bo"), fill("loose")]

      refute Claims.quota_reached?(spec, courses(), others, fill("main"))
    end

    test "no needed field on the row means one" do
      spec = Claims.quota_spec(ast(), "dishes")

      refute Claims.quota_reached?(spec, courses(), [], fill("loose"))
      assert Claims.quota_reached?(spec, courses(), [fill("loose")], fill("loose"))
    end

    test "no needed field DECLARED means one per row" do
      spec = Claims.quota_spec(ast(nil), "dishes")

      assert Claims.quota_reached?(spec, courses(), [fill("main")], fill("main")),
             "with no `needed` declared, a row holds one — the 2 on the row must not be read"
    end

    test "a needed written as a string still counts" do
      spec = Claims.quota_spec(ast(), "dishes")
      rows = [%{"id" => "main", "label" => "Main", "needed" => "3"}]

      refute Claims.quota_reached?(spec, rows, [fill("main"), fill("main", "Bo")], fill("main"))
      assert Claims.quota_reached?(spec, rows, List.duplicate(fill("main"), 3), fill("main"))
    end

    test "a custom `match` names the row's own key field" do
      a = %{
        "claims" => %{
          "source" => "courses",
          "item" => "label",
          "needed" => "needed",
          "via" => %{
            "source" => "dishes",
            "key" => "course_id",
            "who" => "name",
            "match" => "slug"
          }
        }
      }

      spec = Claims.quota_spec(a, "dishes")
      rows = [%{"slug" => "pud", "label" => "Pudding", "needed" => 1}]

      assert Claims.quota_reached?(spec, rows, [fill("pud")], fill("pud"))
      refute Claims.quota_reached?(spec, rows, [fill("pud")], fill("main"))
    end
  end

  describe "it refuses to guess" do
    test "a fill with no key is not blocked" do
      spec = Claims.quota_spec(ast(), "dishes")

      refute Claims.quota_reached?(spec, courses(), List.duplicate(fill("main"), 9), %{
               "name" => "Sam"
             })

      refute Claims.quota_reached?(spec, courses(), [], %{"course_id" => "", "name" => "Sam"})
    end

    test "a key matching no row is not blocked — that is the validator's defect, not this one" do
      spec = Claims.quota_spec(ast(), "dishes")

      refute Claims.quota_reached?(spec, courses(), List.duplicate(fill("ghost"), 9), fill("ghost"))
    end

    test "junk in the lists is skipped rather than raising" do
      spec = Claims.quota_spec(ast(), "dishes")

      refute Claims.quota_reached?(spec, ["not a row", nil], [nil, "x"], fill("main"))
      assert Claims.quota_reached?(spec, courses(), [nil, fill("pud"), "x"], fill("pud"))
    end
  end

  test "the refusal can name the thing" do
    spec = Claims.quota_spec(ast(), "dishes")

    assert Claims.item_label(spec, courses(), fill("pud")) == "Pudding"
    assert Claims.item_label(spec, courses(), fill("ghost")) == ""
    assert Claims.item_label(spec, courses(), %{"name" => "Sam"}) == ""
  end

  describe "a matched upsert that MOVES a fill (doctrine test, Sep 30 2026)" do
    # One sign-up per person, switched by an upsert keyed on the caller: the
    # beach cleanup's shifts, the retreat's workshops. Only the insert branch
    # used to be checked, so switching into a full row overfilled it.
    defp switch(course, caller, dishes) do
      action = %{
        "type" => "array_upsert",
        "target" => "dishes",
        "match" => %{"member" => "$context.caller_id"},
        "value_source" => %{"course_id" => course, "member" => "$context.caller_id", "name" => "$context.caller_name"}
      }

      state = %{"courses" => courses(), "dishes" => dishes}
      Autogenesis.ActionExecutor.execute(action, state, %{"caller_id" => caller, "caller_name" => caller, "ast" => ast()})
    end

    defp mine(dishes, who), do: dishes |> Enum.find(&(&1["member"] == who)) |> Map.get("course_id")

    test "switching into a full row is refused and the old fill stays" do
      dishes = [%{"course_id" => "pud", "member" => "bo", "name" => "bo"}, %{"course_id" => "main", "member" => "sam", "name" => "sam"}]

      {state, _} = switch("pud", "sam", dishes)
      assert mine(state["dishes"], "sam") == "main"
    end

    test "switching into a row with room goes through" do
      dishes = [%{"course_id" => "pud", "member" => "sam", "name" => "sam"}]

      {state, _} = switch("main", "sam", dishes)
      assert mine(state["dishes"], "sam") == "main"
    end

    test "re-saving your own fill on a row you already fill is never refused" do
      dishes = [%{"course_id" => "pud", "member" => "sam", "name" => "sam"}]

      {state, _} = switch("pud", "sam", dishes)
      assert mine(state["dishes"], "sam") == "pud"
    end
  end

  describe "the gate is paired with its guard" do
    # THE FIRST VERSION OF THIS TEST WAS WRONG and her run said so: it flagged
    # every step that TOUCHES the fills list — collection_query,
    # collection_delete, array_remove — none of which can overfill anything. A
    # quota guards ADDING a row, so only the insert-capable steps are in scope.
    # Five of them exist, and each is anchored below by the function that does
    # the write.
    @adds %{
      "collection_insert" => ~s("type" => "collection_insert"),
      "collection_upsert" => "defp do_collection_upsert(",
      "array_push" => ~s("type" => "array_push"),
      "array_add" => ~s("type" => "array_add"),
      "array_upsert" => "defp do_array_upsert("
    }

    test "the executor checks the quota in every step that can add a row" do
      # Read the source, the way build_envelope_test reads ai.ex. This is the
      # claim that matters: a sixth insert step added later would declare a quota
      # the platform had silently stopped holding.
      src = Autogenesis.SourceText.read!(Path.expand("../../lib/autogenesis/action_executor.ex", __DIR__))

      unguarded =
        for {type, anchor} <- @adds,
            region = clause_after(src, anchor),
            not String.contains?(region, "quota_full?"),
            do: {type, String.length(region)}

      assert unguarded == [],
             "insert steps with no quota check: #{inspect(unguarded)}"
    end

    test "and every one of those anchors still finds its clause" do
      # The negative control for the test above: a regex that matches nothing
      # passes a broken file and a clean one alike.
      src = Autogenesis.SourceText.read!(Path.expand("../../lib/autogenesis/action_executor.ex", __DIR__))

      missing = for {type, anchor} <- @adds, clause_after(src, anchor) == "", do: type

      assert missing == [], "these anchors no longer match anything: #{inspect(missing)}"
    end

    test "every quota template fills its list through a guarded step" do
      unguarded =
        for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
            %{via: %{source: fills}} <- [Claims.spec(ast) || %{via: nil}],
            is_binary(fills),
            adds = adding_steps(ast, fills),
            adds == [],
            do: "#{slug}: nothing adds to #{fills} through a step the guard covers"

      assert unguarded == [], Enum.join(unguarded, "\n")
    end
  end

  # The declared fills list, and every step type that ADDS to it.
  defp adding_steps(ast, fills) do
    for {_name, action} <- ast["actions"] || %{},
        step <- steps_of(action),
        is_map(step),
        step["type"] in Map.keys(@adds),
        step["target"] == fills or step["collection"] == fills,
        uniq: true,
        do: step["type"]
  end

  # From an anchor to the start of the next clause — enough to see whether the
  # guard is called inside the one that writes.
  defp clause_after(src, anchor) do
    case String.split(src, anchor, parts: 2) do
      [_, rest] -> rest |> String.split(~r/\n  defp do_[a-z_]+\(/, parts: 2) |> hd()
      _ -> ""
    end
  end

  defp steps_of(node) when is_map(node),
    do: [node | Enum.flat_map(Map.values(node), &steps_of/1)]

  defp steps_of(list) when is_list(list), do: Enum.flat_map(list, &steps_of/1)
  defp steps_of(_), do: []
end
