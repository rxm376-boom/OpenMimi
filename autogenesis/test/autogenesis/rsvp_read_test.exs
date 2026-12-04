defmodule Autogenesis.RsvpReadTest do
  @moduledoc """
  THE PLATFORM ROSTER, READ IN EXACTLY ONE PLACE.

  `Settlement` needs a list of people. `$members` is not a list, and the RSVP
  doctrine forbids a page keeping a roster of its own — so on an event whose
  people are GUESTS the intersection was empty and the component was
  unbuildable. Two route-test agents in two different rounds found that
  independently, which is the strongest signal a gap is real.

  `$rsvp` is the gated RSVP payload the renderer already mounts for the Rsvp
  block, and it resolves like any other present namespace — so the capability
  was there and only the permission and the teaching were missing. It is opened
  for `members_source` and nothing else: a List over it would be the guest list
  drawn by hand, an action value slot does not resolve it at all (the literal
  text gets written into a record), and a derived key would compute one
  viewer's gated list once and share it with everybody.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.StateBindingValidator

  defp screens(children),
    do: %{"state" => %{}, "screens" => %{"k" => %{"type" => "Page", "children" => children}}}

  defp rsvp_errors(ast) do
    case StateBindingValidator.validate(ast) do
      :ok -> []
      {:error, errs} -> Enum.filter(errs, &String.contains?(&1, "$rsvp."))
    end
  end

  describe "the one legal read" do
    test "Settlement may take its members from the platform's own list" do
      ast =
        screens([
          %{
            "type" => "Settlement",
            "members_source" => "$rsvp.going",
            "member_id_field" => "key",
            "expenses_source" => "$state.costs"
          }
        ])

      assert rsvp_errors(ast) == []
    end

    test "and a picker may offer the same people, for who shares an expense (Sep 30 2026)" do
      ast =
        screens([
          %{
            "type" => "MultiSelect",
            "bind" => "$local.split",
            "options_source" => "$rsvp.going",
            "option_value" => "key",
            "option_label" => "name"
          },
          %{
            "type" => "FormCard",
            "submit" => "add_cost",
            "fields" => [%{"key" => "split_among", "type" => "multiselect", "options_source" => "$rsvp.going"}]
          }
        ])

      assert rsvp_errors(ast) == []
    end

    test "and it is not reported as an undeclared state key either" do
      ast = screens([%{"type" => "Settlement", "bind" => "$rsvp.going"}])

      refute Enum.any?(rsvp_errors(ast), &String.contains?(&1, "neither initialized"))
    end
  end

  describe "everywhere else is an error" do
    test "a List drawing the guest list by hand" do
      ast = screens([%{"type" => "List", "data_source" => "$rsvp.going"}])
      [msg] = rsvp_errors(ast)

      assert msg =~ "data_source"
      assert msg =~ "show_list"
    end

    test "an action value slot, where it resolves to the literal text" do
      ast = %{
        "state" => %{},
        "screens" => %{"k" => %{"children" => []}},
        "actions" => %{
          "a" => %{"type" => "array_push", "target" => "x", "value_source" => %{"crew" => "$rsvp.going"}}
        }
      }

      [msg] = rsvp_errors(ast)
      assert msg =~ "LITERAL"
    end

    test "a derived key, which would share one viewer's gated list" do
      ast = %{
        "state" => %{},
        "screens" => %{"k" => %{"children" => []}},
        "derived_keys" => %{"n" => %{"from" => "array_count", "source" => "$rsvp.going"}}
      }

      [msg] = rsvp_errors(ast)
      assert msg =~ "gated"
    end

    test "even under the allowed prop NAME, if it is inside an action" do
      ast = %{
        "state" => %{},
        "screens" => %{"k" => %{"children" => []}},
        "actions" => %{"a" => %{"members_source" => "$rsvp.going"}}
      }

      assert rsvp_errors(ast) != []
    end
  end

  describe "the corpus" do
    @dir Path.expand("../../priv/templates", __DIR__)

    if File.dir?(@dir) do
      test "the exemplar reads the roster, and nothing else reads it at all" do
        readers =
          for path <- Path.wildcard(Path.join(@dir, "*.json")),
              body = Autogenesis.SourceText.read!(path),
              String.contains?(body, "$rsvp."),
              do: Path.basename(path, ".json")

        # The Trip Planner joined on Oct 3 2026: its budget is split over
        # everyone going (TOURNAMENT-AND-MONEY-RULINGS §3). Each reader is
        # named here and must read it the allowed way.
        assert Enum.sort(readers) == ["camping-weekend", "trip-planner"],
               "expected the two exemplars of the platform roster read, got #{inspect(readers)}"

        for slug <- readers do
          ast = Path.join(@dir, slug <> ".json") |> Autogenesis.SourceText.read!() |> Jason.decode!() |> Map.get("ast")
          assert rsvp_errors(ast) == [], slug
        end
      end

      test "no shipped template keeps a second roster beside its own Rsvp" do
        # The doctrine forbids it, and camping-weekend did it anyway: a
        # `members` array self-registered by an upsert, seeded with five demo
        # people who then owed money in every real host's split forever.
        offenders =
          for path <- Path.wildcard(Path.join(@dir, "*.json")),
              d = Jason.decode!(Autogenesis.SourceText.read!(path)),
              ast = Map.get(d, "ast") || %{},
              String.contains?(Jason.encode!(ast), ~s|"type":"Rsvp"|),
              is_list(get_in(ast, ["state", "members"])),
              do: Path.basename(path, ".json")

        assert offenders == []
      end
    end
  end
end
