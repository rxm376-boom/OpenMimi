defmodule Autogenesis.IdeasFitTest do
  @moduledoc """
  IDEAS THAT FIT THE EVENT (owner, Sep 23 2026, after the create walk).

  The walk offered "Cap the spots with a waitlist" to twelve friends at a
  potluck and a scoreboard to an office Secret Santa, and nothing themed to a
  themed event. Now a new event is READ (`IdeasPass`) and its Ideas are what
  fits it – themed media first – and an estimated headcount is no longer a cap.
  No model anywhere: the pass runs on a `:tool_call_fixture`.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{AI, IdeasPass, Intake, Repo, Sandbox, Shape}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "ideas-#{unique}@example.com"})
    {:ok, owner: owner}
  end

  # A composed gathering page, the way a new event starts.
  defp event(owner, prompt, fields \\ %{}) do
    raw = Autogenesis.Templates.shell_for("gathering")["ast"] |> Autogenesis.Templates.materialize_ast() |> Jason.encode!()
    {:ok, b} = Sandbox.create_build(%{prompt: prompt, owner_id: owner.id, title: prompt, raw_code: raw})
    {:ok, b} = Sandbox.set_lifecycle(b.id, "dated", "2026-12-18")

    from(x in Sandbox.Build, where: x.id == ^b.id)
    |> Repo.update_all(set: [archetype: "gathering"] ++ Map.to_list(fields))

    Sandbox.get_build!(b.id)
  end

  defp ids(build), do: build |> Shape.additions_for(wants_only: true) |> Enum.map(& &1["card"])

  # Every idea the event would ever offer: the list is capped, and a host's
  # "not for this event" brings the next one up – so skip until it runs dry.
  defp all_offered(build, seen \\ []) do
    case build |> Shape.additions_for(wants_only: true, skip: seen) |> Enum.map(& &1["card"]) do
      [] -> seen
      more -> all_offered(build, seen ++ more)
    end
  end

  @themed %{
    "cards" => ["photo_wall", "scoreboard", "no_such_card", "photo_wall", "event_playlist"],
    "theme" => "Studio Ghibli",
    "media" => [
      %{
        "card" => "event_playlist",
        "title" => "A Studio Ghibli soundtrack — for the night",
        "blurb" => "Joe Hisaishi while everyone arrives.",
        "request" => "Add a playlist section for a Studio Ghibli soundtrack; I'll paste a Spotify link."
      },
      %{"card" => "scoreboard", "title" => "x", "blurb" => "y", "request" => "z"},
      %{"card" => "must_watch", "title" => "A trailer", "blurb" => ""}
    ]
  }

  describe "the pass's answer is made safe to store" do
    test "only catalog cards, once each; media only from the media cards and only whole" do
      out = IdeasPass.normalize(@themed)

      assert out["theme"] == "Studio Ghibli"
      # The themed card is offered once – as the themed idea, not again as a pick.
      assert out["cards"] == ["photo_wall", "scoreboard"]
      assert [%{"card" => "event_playlist"} = m] = out["media"]
      # House style: an en dash, never an em dash.
      assert m["title"] == "A Studio Ghibli soundtrack – for the night"
    end

    test "no theme, no media" do
      out = IdeasPass.normalize(%{@themed | "theme" => ""})
      assert out["theme"] == nil
      assert out["media"] == []
    end

    test "the lists are capped" do
      cards = Enum.map(Autogenesis.CapabilityCards.all(), & &1.id)
      assert length(IdeasPass.normalize(%{"cards" => cards})["cards"]) == IdeasPass.max_cards()
    end
  end

  describe "the Ideas are what fits the event" do
    test "themed media first, wearing its own words, then the picks – and nothing else", %{owner: owner} do
      b = event(owner, "ghibli movie marathon at mine")
      {:ok, _} = Sandbox.set_ideas(b.id, IdeasPass.normalize(@themed))
      ideas = b.id |> Sandbox.get_build!() |> Shape.additions_for(wants_only: true)

      assert hd(ideas)["card"] == "event_playlist"
      assert hd(ideas)["title"] == "A Studio Ghibli soundtrack – for the night"
      # Its own group, named for the theme, so it leads rather than falling to
      # "any time" (the walk, Sep 23 2026).
      assert hd(ideas)["phase"] == "theme"
      assert hd(ideas)["theme"] == "Studio Ghibli"
      assert Enum.map(ideas, & &1["card"]) -- ["event_playlist", "photo_wall", "scoreboard"] == []
    end

    test "the page's own rules still apply to what the pass picked", %{owner: owner} do
      b = event(owner, "potluck with friends")
      {:ok, _} = Sandbox.set_ideas(b.id, %{"cards" => ["waitlist_cap", "photo_wall"], "theme" => nil, "media" => []})

      # No limit and not public: a waitlist has nothing to do.
      refute "waitlist_cap" in ids(Sandbox.get_build!(b.id))
    end

    test "an older event, never read, keeps the catalog – minus the walk's misfits", %{owner: owner} do
      swap = event(owner, "office secret santa gift swap")
      game = event(owner, "board game night and a trivia tournament")

      refute "scoreboard" in all_offered(swap)
      refute "quiz" in all_offered(swap)
      refute "waitlist_cap" in all_offered(swap)
      assert "scoreboard" in all_offered(game)

      # Walk, Journey 35: with a limit set the waitlist is already there – the
      # platform's own takes the next person past the cap – so it is not an
      # idea any more. It is one for a public event with no limit yet.
      capped = event(owner, "supper club", %{capacity: 10})
      refute "waitlist_cap" in all_offered(capped)

      open = event(owner, "open studio night", %{share_with: "everyone"})
      assert "waitlist_cap" in all_offered(open)
    end
  end

  describe "accepting a themed idea" do
    test "builds the theme's own request under the title the host tapped", %{owner: owner} do
      b = event(owner, "ghibli movie marathon at mine")
      {:ok, _} = Sandbox.set_ideas(b.id, IdeasPass.normalize(@themed))
      b = Sandbox.get_build!(b.id)

      {:ok, record} = Autogenesis.Workers.AdditionRunner.start(b, "event_playlist", owner.id)
      assert record["label"] == "A Studio Ghibli soundtrack – for the night"

      job =
        from(j in Oban.Job,
          where: fragment("?->>'pending_id' = ?", j.args, ^record["id"]),
          select: j.args
        )
        |> Repo.one()

      assert job["prompt"] =~ "Studio Ghibli"
    end

    test "any other card builds exactly as before", %{owner: owner} do
      b = event(owner, "ghibli movie marathon at mine")
      {:ok, _} = Sandbox.set_ideas(b.id, IdeasPass.normalize(@themed))
      {:ok, record} = Autogenesis.Workers.AdditionRunner.start(Sandbox.get_build!(b.id), "photo_wall", owner.id)
      assert record["label"] == Shape.card("photo_wall").title
    end
  end

  describe "a new event is read beside its build" do
    setup do
      keys = [:intake_enabled, :copy_pass, :ideas_pass, :tool_call_fixture]
      saved = Map.new(keys, &{&1, Application.get_env(:autogenesis, &1)})
      Application.put_env(:autogenesis, :intake_enabled, false)
      Application.put_env(:autogenesis, :copy_pass, false)
      Application.put_env(:autogenesis, :ideas_pass, true)

      Application.put_env(:autogenesis, :tool_call_fixture, fn
        "event_ideas", _system, message ->
          assert message =~ "ghibli movie marathon"
          {:ok, @themed, %{input_tokens: 900, output_tokens: 120}}

        _other, _system, _message ->
          {:error, :no_model}
      end)

      on_exit(fn ->
        Enum.each(saved, fn
          {k, nil} -> Application.delete_env(:autogenesis, k)
          {k, v} -> Application.put_env(:autogenesis, k, v)
        end)
      end)

      :ok
    end

    test "the ideas are stored and their cost lands on the build's row", %{owner: owner} do
      {:ok, b} = Sandbox.create_build(%{prompt: "ghibli movie marathon", owner_id: owner.id, title: "Building…"})

      json = AI.build_app("ghibli movie marathon", b.id, %{}, [], owner_id: owner.id, declared_lifecycle: {"dated", "2026-12-18"})
      assert is_binary(json)

      ideas = Sandbox.get_build!(b.id).ideas
      assert ideas["theme"] == "Studio Ghibli"
      assert ideas["cards"] == ["photo_wall", "scoreboard"]

      row =
        from(c in Autogenesis.GenerationCost, where: c.build_id == ^b.id and c.kind == "build")
        |> Repo.one()

      assert row.ideas_calls == 1
      assert row.ideas_input_tokens == 900
      # LLM-CALLS-PLAN B: how long each pass took, beside each other – the
      # page waits for both. The copy pass was off here, so it has no time.
      assert is_integer(row.ideas_ms) and row.ideas_ms >= 0
      assert row.copy_ms == nil
    end

    test "with the copy pass on, its time lands beside the ideas pass's", %{owner: owner} do
      Application.put_env(:autogenesis, :copy_pass, true)
      {:ok, b} = Sandbox.create_build(%{prompt: "ghibli movie marathon", owner_id: owner.id, title: "Building…"})

      AI.build_app("ghibli movie marathon", b.id, %{}, [], owner_id: owner.id, declared_lifecycle: {"dated", "2026-12-18"})

      row =
        from(c in Autogenesis.GenerationCost, where: c.build_id == ^b.id and c.kind == "build")
        |> Repo.one()

      # The page_copy fixture answers {:error, :no_model}: the pass fails
      # open and is still timed.
      assert is_integer(row.copy_ms) and row.copy_ms >= 0
      assert is_integer(row.ideas_ms)
    end
  end

  describe "a centred header is centred all the way down" do
    # Every shell's hero centres its label and date and carries its title and
    # pitch as EditInlines; without their own align those read left (the
    # create walk). A new template, or a new line in a hero, is held here.
    test "an EditInline or a Countdown beside centred text is centred too" do
      text = ~w(Text Overline Heading)

      offenders =
        for path <- Path.wildcard(Path.expand("../../priv/templates/*.json", __DIR__)),
            node <- nodes(Jason.decode!(File.read!(path))),
            children = List.wrap(node["children"]),
            Enum.any?(children, &(is_map(&1) and &1["type"] in text and &1["align"] == "center")),
            child <- children,
            is_map(child) and child["type"] in ~w(EditInline Countdown) and child["align"] != "center",
            do: "#{Path.basename(path)}: #{child["type"]} #{child["value"] || child["label"]}"

      assert offenders == []
    end
  end

  defp nodes(%{} = m), do: [m | Enum.flat_map(Map.values(m), &nodes/1)]
  defp nodes(l) when is_list(l), do: Enum.flat_map(l, &nodes/1)
  defp nodes(_), do: []

  describe "an estimate is not a limit" do
    test "hedged numbers with no limit word" do
      assert Intake.estimated_headcount?("friendsgiving potluck for about 12 friends", 12)
      assert Intake.estimated_headcount?("around 30 people, backyard", 30)
      assert Intake.estimated_headcount?("20ish of us", 20)
      assert Intake.estimated_headcount?("~15 folks", 15)
    end

    test "a stated limit stays a limit" do
      refute Intake.estimated_headcount?("supper club, 12 max", 12)
      refute Intake.estimated_headcount?("about 12 of us but only 10 spots", 10)
      refute Intake.estimated_headcount?("room for about 20", 20)
      refute Intake.estimated_headcount?("dinner for 8", 8)
      refute Intake.estimated_headcount?("about 12 friends", nil)
    end
  end
end
