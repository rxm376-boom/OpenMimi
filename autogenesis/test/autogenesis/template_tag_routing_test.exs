defmodule Autogenesis.TemplateTagRoutingTest do
  @moduledoc """
  Exemplar ROUTING is part of exemplar quality: a perfect template the router
  can't reach teaches nothing.

  `nearest_with_source/2` tokenises the prompt on non-alphanumerics into single
  words. `template_score/2` used to put each tag into the match set as ONE
  whole downcased string, so a multi-word tag could never intersect the token
  set — 67 tags across 30 templates ("secret santa", "garage sale", "spaced
  repetition", "food truck", "pass-and-play"...) matched nothing, ever. They
  are the highest-signal tags in the corpus and precisely the case the tag
  field exists for, since a title cannot carry them.

  These tests pin the split, and the stopword guard that keeps it from turning
  filler words inside a tag into 3x-weighted title hits.
  """

  use ExUnit.Case, async: true

  alias Autogenesis.Templates

  defp slugs(prompt, n \\ 3) do
    prompt |> Templates.nearest(n) |> Enum.map(& &1["slug"])
  end

  describe "multi-word tags are reachable" do
    test "a two-word tag routes to its template" do
      # gift-exchange carries the tag "secret santa"; neither word is in its
      # slug, title, or description.
      assert "gift-exchange" in slugs("secret santa for the office")
    end

    test "spin the bottle reaches truth-or-dare" do
      # Was "spaced repetition reaches recall" — recall left the routable set
      # in the events-pivot template sweep (hidden, not deleted), and nearest/2
      # only ranks routable templates. truth-or-dare carries "spin the bottle".
      assert "truth-or-dare" in slugs("spin the bottle party game")
    end

    test "hyphenated tags split too" do
      # score-keeper carries "pass-and-play".
      assert "score-keeper" in slugs("pass and play scoring on one phone")
    end
  end

  describe "the split does not degrade existing routing" do
    test "single-word tags still match" do
      assert "shift-board" in slugs("staff scheduling and shift swaps")
    end

    test "a strong exact match still wins outright" do
      assert hd(slugs("food truck menu and today's location")) == "food-truck"
    end

    test "stopwords inside a tag do not become title hits" do
      # event-rsvp carries "guest list" and "bring list". If "list" leaked in
      # as a 3x title word, every list-shaped prompt would pull event-rsvp
      # ahead of the actual list templates.
      top = hd(slugs("shared grocery list for the house"))
      assert top in ["family-grocery-list", "gear-locker"],
             "got #{top} — a filler word inside a tag is outranking the real match"
    end
  end

  describe "shift-board is routable as what it now is" do
    test "volunteer vocabulary reaches it outright" do
      # This test used to assert that "an app with roles and permissions for
      # two groups" reached shift-board, which was then the corpus's sole roles
      # exemplar and carried six tags – roles, permissions, role based, access,
      # admin, supervisor – put there so that prompt would land.
      #
      # Sep 2026, her call: an occasion has ONE axis, the people running it and
      # the people coming to it, so no page declares roles of its own and
      # shift-board was re-founded on hosts and guests. The six tags went with
      # the roles list.
      #
      # The ROUTING worry the old test encoded is still live, just in the other
      # direction: a template whose tags speak one dialect is unreachable from
      # the other, and volunteer-day sits right beside this one. So the
      # assertion moves onto the vocabulary the template actually has, and it
      # is pinned to FIRST place rather than membership because a tie would be
      # broken by corpus order, which is not a thing to assert on. It wins on a
      # margin: 16 to volunteer-day's 8.
      assert hd(slugs("volunteer shift sign ups for a festival")) == "shift-board"
    end
  end

  # corpus/0, NOT list_summaries/0: the gallery set excludes hidden templates,
  # and a hidden template is precisely the one nobody would notice rotting.
  describe "corpus invariants" do
    # REMOVED Sep 2026: "every template that declares roles declares at least
    # two". No template declares roles at all any more, so it could never fail
    # again, and a test that cannot fail reads as coverage while providing
    # none. `template_corpus_test`'s "no template declares roles of its own"
    # is the strictly stronger guard that replaced it.

    test "every template that declares a vibe names a real preset" do
      # Vibes.expand_ast snaps an unknown id to the NEAREST preset, so a typo
      # ships a working page — and an exemplar that quietly teaches an id off
      # the menu (silent-auction shipped "bold-editorial"). Templates are
      # prompt exemplars: their vibe must be a menu id, verbatim.
      ids = Autogenesis.Vibes.ids()

      for template <- Templates.corpus(),
          vibe = get_in(template, ["ast", "vibe"]),
          is_binary(vibe) do
        assert vibe in ids, "#{template["slug"]} declares vibe #{inspect(vibe)}, not a preset id"
      end
    end

    test "every routable template carries a working mechanic beyond RSVP (GAP-PLAN E1)" do
      # Apple Invites owns pretty-RSVP at OS distribution. A routable
      # template is a prompt exemplar, a gallery card and a clone target —
      # one that an Invite could replicate teaches the wrong floor. See
      # Autogenesis.TemplateMechanics for what counts.
      for slug <- Templates.routable_slugs(),
          template = Templates.get_by_slug(slug) do
        found = Autogenesis.TemplateMechanics.detect(template["ast"])

        assert found != [],
               "#{slug} carries no mechanic beyond RSVP — add a claim, split, score, poll, progress, waitlist or order before routing it"
      end
    end

    test "the mechanics detector ignores plain RSVP shapes" do
      rsvp_only = %{
        "state" => %{"rsvps" => []},
        "actions" => %{
          "rsvp" => %{
            "type" => "collection_upsert",
            "collection" => "rsvps",
            "match" => %{"user_id" => "$context.caller_id"},
            "value_source" => %{"user_id" => "$context.caller_id", "going" => true}
          }
        },
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "Button", "label" => "I'm in", "action_id" => "rsvp"},
              %{"type" => "Chart", "data_source" => "$state.rsvps"}
            ]
          }
        }
      }

      assert Autogenesis.TemplateMechanics.detect(rsvp_only) == []

      with_claim =
        put_in(rsvp_only, ["actions", "claim"], %{
          "type" => "array_push",
          "target" => "dishes",
          "unique_by" => "course",
          "value_source" => %{"course" => "$action_payload"}
        })

      assert Autogenesis.TemplateMechanics.detect(with_claim) == ["claim:array_push"]
    end
  end
end
