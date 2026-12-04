defmodule Autogenesis.EventDayRepairTest do
  @moduledoc """
  MASTHEAD §4 — the build side of "bind, don't seed".

  The corpus half is `priv/dev/lint_template.py`; this is the same rule where
  the platform can see it. Most of these cases are the NARROWINGS: a repair
  that silently deleted a key an action writes, or that ate a shorter key's
  prefix, would be worse than the defect it fixes.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AstRepair, EventDayRepair, Templates}

  @source_dir Path.expand("../../priv/templates", __DIR__)

  defp seeded do
    %{
      "state" => %{"party_day" => "$event_date", "note" => "hi"},
      "screens" => %{
        "home" => %{
          "children" => [
            %{"type" => "Text", "content" => "$state.party_day | date:long"},
            %{"type" => "Countdown", "to" => "$state.party_day"},
            %{"type" => "Text", "content" => "$state.note"}
          ]
        }
      },
      "actions" => %{"noop" => %{"type" => "sequence", "steps" => []}}
    }
  end

  defp kids(ast), do: get_in(ast, ["screens", "home", "children"])

  # Read from DISK, not from the compiled corpus: this is a claim about the
  # files, and a slug is not always its filename.
  defp corpus do
    @source_dir
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".json"))
    |> Enum.map(&(@source_dir |> Path.join(&1) |> Autogenesis.SourceText.read!() |> Jason.decode!()))
    |> Enum.map(&{&1["slug"], &1["ast"]})
  end

  # Put the copy BACK the way a generated build would have it.
  defp revert(ast, key) do
    ast
    |> Map.put("screens", swap(ast["screens"], "$state." <> key))
    |> Map.put("state", Map.put(ast["state"], key, "$event_date"))
  end

  defp mentions?(s, needle) when is_binary(s), do: String.contains?(s, needle)
  defp mentions?(m, needle) when is_map(m), do: Enum.any?(m, fn {_k, v} -> mentions?(v, needle) end)
  defp mentions?(l, needle) when is_list(l), do: Enum.any?(l, &mentions?(&1, needle))
  defp mentions?(_, _), do: false

  defp swap(s, to) when is_binary(s), do: String.replace(s, "$context.event.date", to)
  defp swap(m, to) when is_map(m), do: Map.new(m, fn {k, v} -> {k, swap(v, to)} end)
  defp swap(l, to) when is_list(l), do: Enum.map(l, &swap(&1, to))
  defp swap(v, _to), do: v

  describe "the case the rule is for" do
    test "every read is rebound and the seed goes" do
      r = EventDayRepair.repair(seeded())

      refute Map.has_key?(r["state"], "party_day")
      assert Enum.at(kids(r), 0)["content"] == "$context.event.date | date:long"
      assert Enum.at(kids(r), 1)["to"] == "$context.event.date"

      # Only the copy. Everything else the page owns is untouched.
      assert r["state"]["note"] == "hi"
      assert Enum.at(kids(r), 2)["content"] == "$state.note"
    end

    test "idempotent, because the seed it keys off is gone afterwards" do
      once = EventDayRepair.repair(seeded())
      assert EventDayRepair.repair(once) == once
    end

    test "and the pipeline actually runs it" do
      repaired = AstRepair.repair_all(seeded())
      refute Map.has_key?(repaired["state"], "party_day")
    end
  end

  describe "what it refuses to touch, which is most of it" do
    test "a key an action WRITES — the page owns it as data" do
      # Repointing the display alone would leave the editor writing something
      # nothing reads. That is the half-fix the corpus sweep refused; deleting
      # a control is a functional change, not a rebind.
      ast =
        put_in(seeded()["actions"], %{
          "set_day" => %{
            "steps" => [
              %{"type" => "update_state", "target" => "party_day", "value_source" => "$local.d"}
            ]
          }
        })

      assert EventDayRepair.repair(ast) == ast
    end

    test "a key a DERIVED key names" do
      ast = Map.put(seeded(), "derived_keys", %{"days" => %{"source" => "party_day"}})
      assert EventDayRepair.repair(ast) == ast
    end

    test "a declared date_target, because the platform writes it" do
      # A mirror, not a copy: DatePoll lock-in is the one bridge from the page
      # to the lifecycle field, and this is its landing site.
      ast = put_in(seeded()["screens"]["home"]["poll"], %{"date_target" => "party_day"})
      assert EventDayRepair.repair(ast)["state"] == ast["state"]
    end

    test "every macro form but the bare anchor" do
      for macro <- ["$event_date+2d", "$event_date-1d", "$event_date@19:30", "$today+7d"] do
        ast = put_in(seeded()["state"]["party_day"], macro)

        assert EventDayRepair.repair(ast) == ast,
               "#{macro} is a page-owned moment, which is what the offset macro is for"
      end
    end

    test "a dotted read, which is not this shape at all" do
      ast =
        put_in(seeded()["screens"]["home"]["children"], [
          %{"type" => "Text", "content" => "$state.party_day.iso"}
        ])

      assert EventDayRepair.repair(ast) == ast
    end

    test "a seed nothing renders" do
      ast =
        put_in(seeded()["screens"]["home"]["children"], [
          %{"type" => "Text", "content" => "$state.note"}
        ])

      assert EventDayRepair.repair(ast) == ast
    end

    test "and a shorter key never eats a longer one's prefix" do
      # The longest-token trap, hit for real in the venue sweep: replacing
      # $state.venue first turned $state.venue_marker into a path resolving to
      # nothing, i.e. a map with no pin.
      ast =
        seeded()
        |> Map.put("state", %{"party" => "$event_date", "party_day" => "keep me"})
        |> put_in(["screens", "home", "children"], [
          %{"type" => "Text", "content" => "$state.party | date:long"},
          %{"type" => "Text", "content" => "$state.party_day"}
        ])

      r = EventDayRepair.repair(ast)

      assert Map.keys(r["state"]) == ["party_day"]
      assert Enum.at(kids(r), 0)["content"] == "$context.event.date | date:long"
      assert Enum.at(kids(r), 1)["content"] == "$state.party_day"
    end
  end

  describe "against the real corpus" do
    test "silent on every shipped template" do
      changed = for {slug, ast} <- corpus(), EventDayRepair.repair(ast) != ast, do: slug

      assert changed == [],
             "the corpus was swept to bind $context.event.date, so the repair has " <>
               "nothing to do here — it changed #{inspect(changed)}"
    end

    test "and it restores a reverted one exactly" do
      # The strongest form of the test: take a template that already binds the
      # event's date, put the copy BACK the way a build would have it, and
      # require the repair to reproduce the shipped file.
      restored =
        for {slug, ast} <- corpus(),
            is_map(ast["screens"]),
            # A WALKER, not inspect/1: inspect defaults to limit: 50 and prints
            # "..." past it, so a scan built on it silently misses whatever sits
            # deep in a big screen. It found 30 templates either way, which is
            # exactly how a truncating scan passes for a real one.
            mentions?(ast["screens"], "$context.event.date"),
            not mentions?(Map.drop(ast, ["screens", "state"]), "$context.event.date") do
          {slug, EventDayRepair.repair(revert(ast, "event_day_x")) == ast}
        end

      assert restored != [], "no template binds the event's date — the scan has drifted"

      failed = for {slug, false} <- restored, do: slug
      assert failed == [], "not restored: #{inspect(failed)}"
    end

  end

  describe "the template corpus and this repair agree with the linter" do
    test "the corpus is the linter's job and this is the build's, on the same rule" do
      # Named so the two are found together: if the linter's signature is ever
      # widened (the @-form, say), this module is the other half to widen.
      assert Autogenesis.SourceText.read!(Path.expand("../../priv/dev/lint_template.py", __DIR__)) =~
               "seeds a COPY of the event's own day"
    end
  end

  test "every template on disk still parses, so the two scans above mean something" do
    assert length(corpus()) > 60
    assert Enum.all?(corpus(), fn {slug, ast} -> is_binary(slug) and is_map(ast) end)
    assert Templates.get_by_slug(elem(hd(corpus()), 0))
  end
end
