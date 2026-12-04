defmodule Autogenesis.PollTest do
  @moduledoc """
  SKELETON §4: the declared vote pointer — narrow on purpose, and read-only
  on purpose. Pure — no DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Poll, PollValidator, Templates}

  defp spec(map), do: Poll.entry_spec(map)

  @spec_bc %{"source" => "suggestions", "votes" => "votes", "vote_key" => "post_id", "label" => "title"}

  describe "spec/1" do
    test "normalizes, defaulting label, match and place_field" do
      assert spec(%{"source" => "o", "votes" => "v", "vote_key" => "option_id"}) ==
               %{
                 source: "o",
                 votes: "v",
                 vote_key: "option_id",
                 label: "label",
                 match: "id",
                 # A poll settles nothing unless it says so, and place_field
                 # follows the display label — see poll_lock_test for the
                 # bridge these two carry.
                 settles: nil,
                 place_field: "label"
               }
    end

    test "needs all three of source, votes and vote_key" do
      assert spec(%{"source" => "o", "votes" => "v"}) == nil
      assert spec(%{"source" => "o", "vote_key" => "k"}) == nil
      assert spec(%{"votes" => "v", "vote_key" => "k"}) == nil
      assert Poll.spec(%{}) == nil
    end
  end

  # COMPONENT-CONTRACT-PLAN §3b: an event carries SEVERAL votes, so the
  # pointer is a list and every reader walks all of it.
  describe "several votes" do
    @film %{"source" => "films", "votes" => "film_votes", "vote_key" => "film_id"}
    @place %{"source" => "places", "votes" => "place_votes", "vote_key" => "place_id", "settles" => "place"}

    test "specs/1 reads every entry, in order, and skips a malformed one" do
      ast = %{"poll" => [@film, %{"source" => "x"}, @place]}
      assert Enum.map(Poll.specs(ast), & &1.source) == ["films", "places"]
      assert Poll.find(ast, "places").settles == :place
      assert Poll.find(ast, "ghost") == nil
      assert Poll.place_spec(ast).source == "places"
      assert Poll.settles_place?(ast)
      refute Poll.settles_place?(%{"poll" => [@film]})
    end

    test "the old single-map spelling declares nothing to a reader" do
      # No shim: the repair pass turns a model's map into a list before any
      # reader sees it (below); a map that reached a reader is not a vote.
      assert Poll.specs(%{"poll" => @film}) == []
      refute Poll.declared?(%{"poll" => @film})
    end

    test "standings come back per vote, the place vote named as such" do
      ast = %{"poll" => [@film, @place]}

      state = %{
        "films" => [%{"id" => "a", "label" => "Alien"}, %{"id" => "b", "label" => "Heat"}],
        "film_votes" => [%{"film_id" => "a"}, %{"film_id" => "a"}, %{"film_id" => "b"}],
        "places" => [%{"id" => "p", "label" => "The Anchor"}],
        "place_votes" => [%{"place_id" => "p"}]
      }

      all = Poll.standings_from(ast, state, nil)
      assert Enum.map(all, & &1.source) == ["films", "places"]
      assert Poll.lines(all) == ["Vote: Alien leads 2–1", "Place vote: The Anchor leads on 1"]
      assert Poll.lead(all).source == "places"
    end

    test "the repair lists a map and names the lock, and leaves a good page alone" do
      lock = %{"type" => "Button", "action_id" => "__poll_lock__", "action_payload" => %{"option" => "$item.id"}}
      bare = %{"type" => "Button", "action_id" => "__poll_lock__", "action_payload" => "$item.id"}
      ast = %{"poll" => @place, "screens" => %{"home" => %{"type" => "Page", "children" => [lock, bare]}}}

      fixed = Poll.repair(ast)
      assert fixed["poll"] == [@place]

      assert [%{"action_payload" => %{"option" => "$item.id", "poll" => "places"}},
              %{"action_payload" => %{"option" => "$item.id", "poll" => "places"}}] =
               fixed["screens"]["home"]["children"]

      assert Poll.repair(fixed) == fixed

      # Two votes, neither settling: nothing to name, so nothing is guessed.
      two = %{"poll" => [@film, Map.delete(@place, "settles")], "screens" => %{"home" => %{"children" => [lock]}}}
      assert Poll.repair(two) == two
    end
  end

  describe "tally/3" do
    setup do
      options = [
        %{"id" => "a", "title" => "Piranesi"},
        %{"id" => "b", "title" => "Trust"},
        %{"id" => "c", "title" => "Sea of Tranquility"}
      ]

      votes =
        List.duplicate(%{"post_id" => "a"}, 5) ++
          List.duplicate(%{"post_id" => "b"}, 3) ++ [%{"post_id" => ""}, %{"post_id" => nil}]

      %{standings: Poll.tally(options, votes, spec(@spec_bc)), options: options}
    end

    test "ranks by count, ignoring blank vote keys", %{standings: st} do
      assert Enum.map(st.options, &{&1.label, &1.count}) == [
               {"Piranesi", 5},
               {"Trust", 3},
               {"Sea of Tranquility", 0}
             ]

      assert st.total == 8
      assert st.leader.label == "Piranesi"
      refute st.tie?
    end

    test "the line reads as the manager would say it", %{standings: st} do
      assert Poll.line(st) == "Vote: Piranesi leads 5–3"
    end

    test "reports a tie rather than breaking it", %{options: options} do
      votes = List.duplicate(%{"post_id" => "a"}, 4) ++ List.duplicate(%{"post_id" => "b"}, 4)
      st = Poll.tally(options, votes, spec(@spec_bc))
      assert st.tie?
      assert Poll.line(st) == "Vote: 2 level on 4"
    end

    test "says nothing at all before anyone votes", %{options: options} do
      st = Poll.tally(options, [], spec(@spec_bc))
      assert st.leader == nil
      assert Poll.line(st) == nil
    end

    test "a single option with votes still reads" do
      st = Poll.tally([%{"id" => "a", "title" => "Only"}], [%{"post_id" => "a"}], spec(@spec_bc))
      assert Poll.line(st) == "Vote: Only leads on 1"
    end
  end

  describe "PollValidator" do
    defp ast(poll), do: %{"state" => %{"opts" => [], "votes" => []}, "poll" => [poll]}

    test "a well-formed pointer passes, and no pointer is fine" do
      assert PollValidator.validate(ast(%{"source" => "opts", "votes" => "votes", "vote_key" => "option_id"})) == :ok
      assert PollValidator.validate(%{"state" => %{}}) == :ok
    end

    test "refuses a binding, an unknown list and a missing vote_key" do
      {:error, [a]} = PollValidator.validate(ast(%{"source" => "$state.opts", "votes" => "votes", "vote_key" => "k"}))
      assert a =~ "BARE key"
      # Each error says which vote it is about.
      assert a =~ "poll[0]:"

      {:error, [b]} = PollValidator.validate(ast(%{"source" => "ghost", "votes" => "votes", "vote_key" => "k"}))
      assert b =~ "not a seeded state key"

      {:error, [c]} = PollValidator.validate(ast(%{"source" => "opts", "votes" => "votes"}))
      assert c =~ "vote_key"
    end

    test "checks vote_key and label against the schemas when declared" do
      tree = %{
        "schemas" => %{
          "poll_options" => %{"fields" => %{"label" => "text"}},
          "votes" => %{"fields" => %{"option_id" => "text"}}
        },
        "poll" => [%{"source" => "poll_options", "votes" => "votes", "vote_key" => "nope"}]
      }

      {:error, [msg]} = PollValidator.validate(tree)
      assert msg =~ ~s(names field "nope")
    end

    test "the pointer is a list; a single map is refused with the list shape" do
      {:error, [msg]} =
        PollValidator.validate(%{"state" => %{"opts" => [], "votes" => []}, "poll" => %{"source" => "opts", "votes" => "votes", "vote_key" => "k"}})

      assert msg =~ "must be a LIST"
    end

    test "two votes pass; two over one options list, or two settling the place, do not" do
      state = %{"a" => [], "av" => [], "b" => [], "bv" => []}
      a = %{"source" => "a", "votes" => "av", "vote_key" => "k"}
      b = %{"source" => "b", "votes" => "bv", "vote_key" => "k"}
      assert PollValidator.validate(%{"state" => state, "poll" => [a, b]}) == :ok

      {:error, errs} = PollValidator.validate(%{"state" => state, "poll" => [a, Map.put(b, "source", "a")]})
      assert Enum.any?(errs, &(&1 =~ ~s(two votes read the same options list "a")))

      lock = fn s -> %{"type" => "Button", "action_id" => "__poll_lock__", "action_payload" => %{"option" => "$item.id", "poll" => s}} end
      both = %{
        "state" => state,
        "poll" => [Map.put(a, "settles", "place"), Map.put(b, "settles", "place")],
        "screens" => %{"home" => %{"type" => "Page", "children" => [lock.("a"), lock.("b")]}}
      }

      {:error, errs} = PollValidator.validate(both)
      assert Enum.any?(errs, &(&1 =~ "at most one vote settles it"))
    end
  end

  describe "the templates that declare it" do
    test "book-club and group-vote carry a pointer that validates" do
      for slug <- ~w(book-club group-vote) do
        ast = Templates.get_by_slug(slug)["ast"]
        assert Poll.declared?(ast), "#{slug} declares no poll"
        assert PollValidator.validate(ast) == :ok
      end
    end

    test "no template declares a poll over DatePoll's platform-owned rows" do
      # DatePoll's votes are written server-side and it already declares its
      # winner through date_target; a second AST-side reader of those rows is
      # exactly what its component doc forbids.
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus() do
        for spec <- Poll.specs(ast) do
          refute spec.votes == "date_votes", "#{slug} declares a poll over DatePoll's rows"
        end
      end
    end

    test "book-club's standings read straight off its own state shape" do
      ast = Templates.get_by_slug("book-club")["ast"]

      state = %{
        "suggestions" => [%{"id" => "s1", "title" => "Piranesi"}, %{"id" => "s2", "title" => "Trust"}],
        "votes" => [%{"post_id" => "s1"}, %{"post_id" => "s1"}, %{"post_id" => "s2"}]
      }

      [st] = Poll.standings_from(ast, state, nil)
      assert Poll.line(st) == "Vote: Piranesi leads 2–1"
    end
  end
end
