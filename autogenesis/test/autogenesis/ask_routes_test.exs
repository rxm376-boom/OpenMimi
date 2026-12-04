defmodule Autogenesis.AskRoutesTest do
  @moduledoc """
  THE ASK BOX'S ROUTES (AI-DOOR audit, owner Sep 29 2026), through the REAL
  edit pipeline: `Builds.run_evolution` with intake answered by its fixture
  and every lane's model call answered by `:tool_call_fixture` – no network
  anywhere. Every test keeps the ask on a fixtured lane; none may reach the
  full rewrite, which would be a real paid call.

  What is pinned here: a tweak's patch written by intake lands with no
  second call; the event's name is a fact, never page words; a look is the
  theme alone; the words lane rewrites strings and nothing else; artwork and
  the desk's part never become page content; a pinned ask reads facts and
  tells intake which block; a small lane whose page moved runs again on the
  page as it is; one reply reaches the host who asked, and its Undo undoes
  exactly that landing; a whole-page rewrite locks hand edits; co-hosts ask.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Builds, NodeIdentity, Repo, Sandbox, TargetedEdit}
  alias Autogenesis.Builds.Draft

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :intake_fixture)
      Application.delete_env(:autogenesis, :tool_call_fixture)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    owner = user("owner")
    cohost = user("cohost")

    ast =
      NodeIdentity.stamp(%{
        "initial_screen" => "home",
        "theme" => %{"accent" => "#4F46E5", "font" => "geometric", "mode" => "light"},
        "state" => %{},
        "actions" => %{},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "Heading", "content" => "$context.event.title"},
              %{"type" => "Section", "title" => "Where", "children" => [%{"type" => "Text", "content" => "At Rosa's"}]}
            ]
          }
        }
      })

    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Dinner", icon: "🍝"})

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    [heading, section] = ast["screens"]["home"]["children"]

    %{
      owner: owner,
      cohost: cohost,
      build: Sandbox.get_build!(build.id),
      heading_nid: heading["nid"],
      section_nid: section["nid"],
      text_nid: hd(section["children"])["nid"]
    }
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "ask-routes-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp intake(answer) do
    test_pid = self()

    Application.put_env(:autogenesis, :intake_fixture, fn :evolve, prompt, opts ->
      send(test_pid, {:intake_saw, prompt, opts})
      Map.merge(%{"decision" => "proceed"}, answer)
    end)
  end

  # Any lane's model call. Unanswered names fail loudly instead of reaching a
  # model.
  defp tools(answers) do
    test_pid = self()

    Application.put_env(:autogenesis, :tool_call_fixture, fn name, _system, user ->
      send(test_pid, {:tool_called, name, user})

      case Map.fetch(answers, name) do
        {:ok, f} when is_function(f, 1) -> f.(user)
        {:ok, answer} -> {:ok, answer, %{input_tokens: 5, output_tokens: 5}}
        :error -> {:error, :no_fixture}
      end
    end)
  end

  defp ask(build, actor, prompt, extra \\ %{}) do
    Draft.start(build.id)
    Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
    token = "tok-#{stamp()}"

    args =
      Map.merge(
        %{
          "build_id" => build.id,
          "prompt" => prompt,
          "draft" => true,
          "audience" => "internal",
          "actor_id" => actor.id,
          "ask" => token
        },
        extra
      )

    assert :ok = Builds.run_evolution(args, 1, 1)
    token
  end

  defp draft_ast(build), do: Jason.decode!(Draft.ast_json(Draft.get(build.id)))

  # A node's words as the page shows them – edit mode hoists copy into state.
  defp words(ast, nid) do
    node =
      Autogenesis.AstWalker.reduce_nodes(ast, nil, fn
        %{"nid" => ^nid} = n, nil -> n
        _n, acc -> acc
      end)

    case node["content"] || node["title"] do
      "$state." <> key -> ast["state"][key]
      w -> w
    end
  end

  defp reply_for(token) do
    receive do
      {:ask_reply, _actor, %{"ask" => ^token} = payload} -> payload
    after
      500 -> flunk("no reply for the ask")
    end
  end

  describe "a tweak" do
    test "intake's own patch lands with no second call, and the reply can undo exactly it", ctx do
      intake(%{
        "edit_scope" => "targeted",
        "edits" => [%{"nid" => ctx.text_nid, "set" => %{"content" => "At Rosa's, upstairs"}}],
        "edit_summary" => "Said it's upstairs"
      })

      tools(%{})
      token = ask(ctx.build, ctx.owner, "say it's upstairs")

      assert_received {:intake_saw, _, opts}
      assert opts[:index] =~ ctx.text_nid
      refute_received {:tool_called, _, _}

      assert words(draft_ast(ctx.build), ctx.text_nid) == "At Rosa's, upstairs"
      reply = reply_for(token)
      assert reply["undo"] == true
      assert "Said it's upstairs" in reply["lines"]
      assert Draft.ask_on_top?(ctx.build.id, token)

      # Anything else on the page since, and the reply's Undo stands down.
      Draft.put_ast(ctx.build.id, Draft.ast_json(Draft.get(ctx.build.id)), "node_op")
      refute Draft.ask_on_top?(ctx.build.id, token)
      assert {:error, :moved} = Draft.undo_ask(ctx.build.id, token)
    end

    test "a patch never types over the event's own name", ctx do
      json = Sandbox.get_build!(ctx.build.id).raw_code
      assert :escalate = TargetedEdit.apply_planned(json, [%{"nid" => ctx.heading_nid, "set" => %{"content" => "Autumn Supper"}}])
      assert {:ok, _} = TargetedEdit.apply_planned(json, [%{"nid" => ctx.text_nid, "set" => %{"content" => "Upstairs"}}])
      # Pinned to the section: a patch outside it does not land.
      assert :escalate = TargetedEdit.apply_planned(json, [%{"nid" => ctx.heading_nid, "set" => %{"level" => 2}}], ctx.section_nid)
      assert {:ok, _} = TargetedEdit.apply_planned(json, [%{"nid" => ctx.text_nid, "set" => %{"content" => "Up"}}], ctx.section_nid)
    end

    test "the page moved while the patch lane worked: it runs again on the page as it is", ctx do
      intake(%{"edit_scope" => "targeted"})
      build_id = ctx.build.id
      text_nid = ctx.text_nid

      tools(%{
        "targeted_edits" => fn _user ->
          # The host restyles the page by hand while the first call runs.
          if Process.put(:called_once, true) == nil do
            ast = Jason.decode!(Draft.ast_json(Draft.get(build_id)) || Sandbox.get_build!(build_id).raw_code)
            Draft.put_ast(build_id, Jason.encode!(put_in(ast, ["theme", "radius"], "pill")), "theme")
          end

          {:ok, %{"decision" => "edit", "edits" => [%{"nid" => text_nid, "set" => %{"content" => "Upstairs"}}], "summary" => "Upstairs"},
           %{input_tokens: 5, output_tokens: 5}}
        end
      })

      token = ask(ctx.build, ctx.owner, "say upstairs")

      assert_received {:tool_called, "targeted_edits", _}
      assert_received {:tool_called, "targeted_edits", _}
      ast = draft_ast(ctx.build)
      assert ast["theme"]["radius"] == "pill", "the landing undid the host's own edit"
      assert words(ast, ctx.text_nid) == "Upstairs"
      assert reply_for(token)["status"] == "done"
    end
  end

  describe "not the page" do
    test "renaming is a fact – the event's name changes, the page is not typed on", ctx do
      intake(%{"edit_scope" => "targeted", "fact_change" => %{"title" => "Autumn Supper"}, "page_request" => ""})
      tools(%{})
      token = ask(ctx.build, ctx.owner, "call it Autumn Supper")

      refute_received {:tool_called, _, _}
      assert Sandbox.get_build!(ctx.build.id).title == "Autumn Supper"
      assert Enum.any?(reply_for(token)["lines"], &(&1 =~ "Autumn Supper"))
    end

    test "artwork goes to the artwork door, and people go to the desk", ctx do
      intake(%{"edit_scope" => "full", "artwork" => "pumpkins", "elsewhere" => "invite my sister", "page_request" => ""})
      tools(%{})
      token = ask(ctx.build, ctx.owner, "draw pumpkins and invite my sister")

      refute_received {:tool_called, _, _}
      reply = reply_for(token)
      assert reply["desk"] == "invite my sister"
      assert Enum.any?(reply["lines"], &(&1 =~ "artwork"))

      jobs =
        Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.MotifRunner")
        |> Enum.filter(&(&1.args["build_id"] == ctx.build.id))

      assert [_ | _] = jobs
      # Nothing about the page changed.
      assert Draft.ast_json(Draft.get(ctx.build.id)) == nil
    end

    test "a platform source's words are never read for side asks", ctx do
      opts = [detect_facts: false]
      assert {:page, "x"} = Autogenesis.AI.fact_split(%{artwork: "pumpkins", page_request: ""}, "x", opts)
      assert :facts_only = Autogenesis.AI.fact_split(%{artwork: "pumpkins", page_request: ""}, "x", detect_facts: true)
      # A reference intake spelled out from the recent asks is what the page lanes read.
      assert {:page, "make the photo wall bigger"} =
               Autogenesis.AI.fact_split(%{page_request: "make the photo wall bigger"}, "bigger again", detect_facts: true)

      _ = ctx
    end
  end

  describe "the look and the words" do
    test "a look is the theme alone, staged as one undoable step", ctx do
      intake(%{"edit_scope" => "look"})
      tools(%{"page_look" => %{"decision" => "look", "theme" => %{"accent" => "#7A3E1D", "mode" => "dark"}, "summary" => "Autumn colours"}})
      token = ask(ctx.build, ctx.owner, "make it autumnal")

      ast = draft_ast(ctx.build)
      assert ast["theme"]["accent"] == "#7A3E1D"
      assert ast["theme"]["font"] == "geometric", "a look request kept nothing it did not name"
      assert ast["screens"] == Jason.decode!(Sandbox.get_build!(ctx.build.id).raw_code)["screens"]
      reply = reply_for(token)
      assert reply["undo"] == true
      assert Draft.ask_on_top?(ctx.build.id, token)
    end

    # Stress set 4 (Sep 30 2026): "make it look like a pub and add a
    # playlist" took the look lane with the playlist listed beside it – and
    # the playlist was dropped.
    test "a look beside an addition: the look lands, the addition goes on the add queue", ctx do
      intake(%{
        "edit_scope" => "look",
        "page_request" => "make it look like a pub",
        "additions" => [%{"request" => "add a playlist", "label" => "A playlist"}]
      })

      tools(%{"page_look" => %{"decision" => "look", "theme" => %{"accent" => "#5C3A21"}, "summary" => "Dark wood and brass"}})
      token = ask(ctx.build, ctx.owner, "make it look like a pub and add a playlist")

      assert draft_ast(ctx.build)["theme"]["accent"] == "#5C3A21"

      assert Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.AdditionRunner")
             |> Enum.any?(&(&1.args["build_id"] == ctx.build.id and Jason.encode!(&1.args) =~ "playlist"))

      assert Enum.any?(reply_for(token)["lines"], &(&1 =~ "Adding a playlist – it appears when it's ready."))
    end

    # Stress set 4: with the add queue full, the change landed and the add
    # vanished without a word.
    test "a look beside an addition, add queue full: the look lands, the addition is said", ctx do
      for n <- 1..Autogenesis.PendingAdds.max_in_flight(), do: {:ok, _} = Autogenesis.PendingAdds.claim(ctx.build.id, "busy #{n}")

      intake(%{
        "edit_scope" => "look",
        "page_request" => "make it look like a pub",
        "additions" => [%{"request" => "add a playlist", "label" => "A playlist"}]
      })

      tools(%{"page_look" => %{"decision" => "look", "theme" => %{"accent" => "#5C3A21"}, "summary" => "Dark wood and brass"}})
      token = ask(ctx.build, ctx.owner, "make it look like a pub and add a playlist")

      assert draft_ast(ctx.build)["theme"]["accent"] == "#5C3A21"
      lines = reply_for(token)["lines"]
      assert "Mimi is busy adding other things – ask for a playlist again in a moment." in lines
    end

    # Stress set 5 (Sep 30 2026): "rename the menu to On the table and make
    # it feel like a harvest festival" went to the whole-page rewrite. The
    # rename takes its own lane, the look lands after it, one Undo.
    test "a look beside a small change: both land, and one Undo takes back both", ctx do
      intake(%{
        "edit_scope" => "targeted",
        "page_request" => "say it's upstairs",
        "look_request" => "make it feel like a harvest festival",
        "edits" => [%{"nid" => ctx.text_nid, "set" => %{"content" => "At Rosa's, upstairs"}}],
        "edit_summary" => "Said it's upstairs"
      })

      tools(%{"page_look" => %{"decision" => "look", "theme" => %{"accent" => "#B5651D"}, "summary" => "Harvest colours"}})
      token = ask(ctx.build, ctx.owner, "say it's upstairs and make it feel like a harvest festival")

      ast = draft_ast(ctx.build)
      assert words(ast, ctx.text_nid) == "At Rosa's, upstairs"
      assert ast["theme"]["accent"] == "#B5651D"
      assert_received {:tool_called, "page_look", look_user}
      assert look_user =~ "harvest festival"
      refute look_user =~ "upstairs", "the look lane was handed the rename too"

      reply = reply_for(token)
      assert "Said it's upstairs" in reply["lines"]
      assert "Harvest colours" in reply["lines"]
      assert reply["undo"] == true

      # Both steps undone: the draft holds no page of its own again – the live
      # one shows.
      assert {:ok, _, _} = Draft.undo_ask(ctx.build.id, token)
      ast = Jason.decode!(Draft.ast_json(Draft.get(ctx.build.id)) || Sandbox.get_build!(ctx.build.id).raw_code)
      assert ast["theme"]["accent"] == "#4F46E5"
      assert words(ast, ctx.text_nid) == "At Rosa's"
    end

    # SEVERAL SMALL CHANGES IN ONE ASK (Sep 30 2026): one rule for every pair
    # the stress sets kept finding. Each part takes its own lane on the page
    # the one before left; they land as one edit; a look rides after.
    test "several changes: each in its own lane, one landing, the look after, one Undo", ctx do
      intake(%{
        "edit_scope" => "targeted",
        "parts" => [
          %{"lane" => "targeted", "request" => "say it's upstairs"},
          %{"lane" => "structural", "request" => "hide the Where section"},
          %{"lane" => "look", "request" => "make it autumnal"}
        ],
        "edits" => [%{"nid" => ctx.text_nid, "set" => %{"content" => "At Rosa's, upstairs"}}],
        "edit_summary" => "Said it's upstairs"
      })

      tools(%{
        "structural_ops" => fn user ->
          assert user =~ "hide the Where section"
          # The page it sees has the first part's words on it; the REQUEST
          # it is handed must not.
          refute user =~ "say it's upstairs", "the hide lane was handed the other part"
          {:ok, %{"decision" => "edit", "ops" => [%{"op" => "set_style", "nid" => ctx.section_nid, "props" => %{"hidden" => true}}], "summary" => "Hid the Where section."}, %{input_tokens: 5, output_tokens: 5}}
        end,
        "page_look" => %{"decision" => "look", "theme" => %{"accent" => "#B5651D"}, "summary" => "Autumn colours"}
      })

      token = ask(ctx.build, ctx.owner, "say it's upstairs, hide the Where section and make it autumnal")

      ast = draft_ast(ctx.build)
      assert words(ast, ctx.text_nid) == "At Rosa's, upstairs"
      assert Enum.find(get_in(ast, ["screens", "home", "children"]), &(&1["nid"] == ctx.section_nid))["hidden"] == true
      assert ast["theme"]["accent"] == "#B5651D"

      reply = reply_for(token)
      assert Enum.take(reply["lines"], 3) == ["Said it's upstairs", "Hid the Where section.", "Autumn colours"]
      assert reply["undo"] == true

      assert {:ok, _, _} = Draft.undo_ask(ctx.build.id, token)
      ast = Jason.decode!(Draft.ast_json(Draft.get(ctx.build.id)) || Sandbox.get_build!(ctx.build.id).raw_code)
      assert words(ast, ctx.text_nid) == "At Rosa's"
      refute Enum.find(get_in(ast, ["screens", "home", "children"]), &(&1["nid"] == ctx.section_nid))["hidden"]
      assert ast["theme"]["accent"] == "#4F46E5"
    end

    test "a part that asks which one is said, and the others still land", ctx do
      intake(%{
        "parts" => [
          %{"lane" => "targeted", "request" => "say it's upstairs"},
          %{"lane" => "structural", "request" => "move the list up"}
        ],
        "edits" => [%{"nid" => ctx.text_nid, "set" => %{"content" => "At Rosa's, upstairs"}}],
        "edit_summary" => "Said it's upstairs"
      })

      tools(%{"structural_ops" => %{"decision" => "ask", "question" => "Which list?", "summary" => "Which list?"}})
      token = ask(ctx.build, ctx.owner, "say it's upstairs and move the list up")

      assert words(draft_ast(ctx.build), ctx.text_nid) == "At Rosa's, upstairs"
      reply = reply_for(token)
      assert "Said it's upstairs" in reply["lines"]
      assert Enum.any?(reply["lines"], &(&1 =~ "Which list?"))
    end

    # The rewrite itself is a real call, so the decision is pinned here: a part
    # its lane cannot do sends the whole ask up, never half of it landed.
    test "a part no lane can do sends the whole ask up", ctx do
      tools(%{"structural_ops" => %{"decision" => "escalate", "summary" => "needs new wiring"}})
      json = Sandbox.get_build!(ctx.build.id).raw_code

      {:ok, i} =
        Autogenesis.Intake.__normalize__(
          %{"decision" => "proceed", "edit_scope" => "targeted",
            "parts" => [%{"lane" => "targeted", "request" => "say it's upstairs"}, %{"lane" => "structural", "request" => "turn the list into a game"}],
            "edits" => [%{"nid" => ctx.text_nid, "set" => %{"content" => "Upstairs"}}]},
          :evolve
        )

      assert Autogenesis.AI.__small_parts__(i, json, []) == :escalate
    end

    test "the shapes of parts: merged by lane, one is no list, a look rides after, two blocks are the whole page" do
      n = fn input -> {:ok, i} = Autogenesis.Intake.__normalize__(Map.merge(%{"decision" => "proceed", "edit_scope" => "targeted"}, input), :evolve); i end

      i = n.(%{"parts" => [%{"lane" => "targeted", "request" => "rename the menu"}, %{"lane" => "targeted", "request" => "rename the RSVP"}, %{"lane" => "look", "request" => "darker"}]})
      assert {i.edit_scope, i.page_request, i.parts, i.look_request} == {"targeted", "rename the menu; rename the RSVP", [], "darker"}

      i = n.(%{"parts" => [%{"lane" => "structural", "request" => "hide the map"}, %{"lane" => "words", "request" => "in Spanish"}]})
      assert {i.edit_scope, Enum.map(i.parts, & &1["lane"])} == {"structural", ["structural", "words"]}

      i = n.(%{"parts" => [%{"lane" => "look", "request" => "darker"}]})
      assert {i.edit_scope, i.page_request, i.look_request} == {"look", "darker", nil}

      i = n.(%{"parts" => [%{"lane" => "block", "request" => "a table", "block_nid" => "a"}, %{"lane" => "block", "request" => "a grid", "block_nid" => "b"}]})
      assert {i.edit_scope, i.parts} == {"full", []}

      i = n.(%{"edit_scope" => "full", "parts" => [%{"lane" => "targeted", "request" => "x"}, %{"lane" => "structural", "request" => "y"}]})
      assert {i.edit_scope, i.parts} == {"full", []}
    end

    test "a look_request with nothing beside it is the look lane itself" do
      {:ok, i} = Autogenesis.Intake.__normalize__(%{"decision" => "proceed", "edit_scope" => "targeted", "look_request" => "darker"}, :evolve)
      assert {i.edit_scope, i.page_request, i.look_request} == {"look", "darker", nil}

      {:ok, i} = Autogenesis.Intake.__normalize__(%{"decision" => "proceed", "edit_scope" => "look", "page_request" => "darker", "look_request" => "darker"}, :evolve)
      assert {i.edit_scope, i.look_request} == {"look", nil}
    end

    test "a saved look by its name", ctx do
      {:ok, look} = Autogenesis.SavedLooks.save(ctx.owner.id, "Garden", %{"accent" => "#2F6B3A", "font" => "elegant"})
      intake(%{"edit_scope" => "look"})
      tools(%{"page_look" => %{"decision" => "look", "saved_look" => "Garden", "summary" => "Put on Garden"}})
      _ = ask(ctx.build, ctx.owner, "put on my Garden look")

      assert_received {:tool_called, "page_look", user}
      assert user =~ "Garden"
      assert draft_ast(ctx.build)["theme"]["accent"] == look.theme["accent"]
    end

    test "the words lane rewrites the page's strings and nothing else", ctx do
      intake(%{"edit_scope" => "words"})

      tools(%{
        "page_words" => fn user ->
          copy =
            Regex.scan(~r/^(_c\d+): (.+)$/m, user)
            |> Map.new(fn [_, id, text] -> {id, String.upcase(text)} end)

          {:ok, %{"copy" => copy, "summary" => "Louder"}, %{input_tokens: 5, output_tokens: 5}}
        end
      })

      _ = ask(ctx.build, ctx.owner, "make it louder")
      ast = draft_ast(ctx.build)
      assert words(ast, ctx.text_nid) == "AT ROSA'S"
      # The event's own name is the platform's, not a word slot.
      heading = Enum.at(ast["screens"]["home"]["children"], 0)
      assert heading["content"] == "$context.event.title"
    end

    # Sep 30 2026: "remove every emoji" on a page with none escalated to the
    # full rewrite – a real paid call (with no fixture here, this test would
    # fail on it) for an ask whose answer is "nothing to do".
    test "nothing for the words lane to change: said in the reply, the page untouched, no rewrite", ctx do
      intake(%{"edit_scope" => "words"})
      tools(%{"page_words" => %{"copy" => %{}, "summary" => "There are no emoji on the page."}})
      before = draft_ast_or_live(ctx.build)

      token = ask(ctx.build, ctx.owner, "remove every emoji")
      reply = reply_for(token)
      assert "There are no emoji on the page." in reply["lines"]
      refute reply["undo"]
      assert words(draft_ast_or_live(ctx.build), ctx.text_nid) == words(before, ctx.text_nid)
      assert tools_called() == ["page_words"], "the words lane's call and nothing after it"
    end

    test "mirror: an empty answer with no sentence is a failed call, not \"nothing to do\"" do
      Application.put_env(:autogenesis, :tool_call_fixture, fn "page_words", _s, _u ->
        {:ok, %{"copy" => %{}}, %{input_tokens: 5, output_tokens: 5}}
      end)

      page = Jason.encode!(%{"screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "Hi there"}]}}})
      assert Autogenesis.WordsEdit.attempt(page, "remove every emoji") == :escalate
    end
  end

  # Every lane call this test process has been told about, in order.
  defp tools_called(acc \\ []) do
    receive do
      {:tool_called, name, _} -> tools_called(acc ++ [name])
    after
      0 -> acc
    end
  end

  defp draft_ast_or_live(build) do
    # A draft that nothing has written to yet has no tree of its own.
    case Draft.get(build.id) && Draft.ast_json(Draft.get(build.id)) do
      json when is_binary(json) -> Jason.decode!(json)
      _ -> Jason.decode!(Sandbox.get_build!(build.id).raw_code)
    end
  end

  describe "pointing at a block" do
    test "intake is told which block, and a date said while pointing is still a date", ctx do
      intake(%{"edit_scope" => "targeted", "fact_change" => %{"date" => "2030-10-12"}, "page_request" => ""})
      tools(%{})
      _ = ask(ctx.build, ctx.owner, "move it to the 12th", %{"target_nid" => ctx.section_nid})

      assert_received {:intake_saw, _, opts}
      assert opts[:pin]["nid"] == ctx.section_nid
      assert opts[:pin]["type"] == "Section"
      refute_received {:tool_called, _, _}
    end

    test "the lanes below intake read the block in the request's own words" do
      note = Autogenesis.AI.with_pin_note("make this a carousel", %{"nid" => "n1", "type" => "Section", "label" => "Photos"})
      assert note =~ "make this a carousel"
      assert note =~ "the Section \"Photos\", nid n1"
      assert Autogenesis.AI.with_pin_note("x", nil) == "x"
    end
  end

  describe "the rewrite lock" do
    test "a hand edit to the page waits while a whole-page rewrite runs", ctx do
      socket = build_socket(ctx.owner, ctx.build)
      Draft.start(ctx.build.id)
      Draft.mark_rewriting(ctx.build.id, ctx.owner.id)
      assert Draft.rewriting?(ctx.build.id)

      ref = push(socket, "draft_theme", %{"theme" => %{"accent" => "#000000"}})
      assert_reply ref, :error, %{code: "page_locked"}
      ref = push(socket, "draft_undo", %{})
      assert_reply ref, :error, %{code: "page_locked"}

      Draft.clear_rewriting(ctx.build.id)
      refute Draft.rewriting?(ctx.build.id)
      ref = push(socket, "draft_theme", %{"theme" => %{"accent" => "#000000"}})
      assert_reply ref, :ok, _
    end
  end

  describe "one block rebuilt in place" do
    defp rebuilt_section do
      %{
        "type" => "Section",
        "title" => "Where we meet",
        "children" => [%{"type" => "Text", "content" => "Upstairs at Rosa's"}]
      }
    end

    test "a pointed-at block is rebuilt where it stands; nothing else on the page moves", ctx do
      intake(%{"edit_scope" => "block"})
      tools(%{"block_rebuild" => %{"decision" => "build", "subtree" => rebuilt_section(), "summary" => "Redid the where block"}})
      token = ask(ctx.build, ctx.owner, "redo this", %{"target_nid" => ctx.section_nid})

      assert_received {:tool_called, "block_rebuild", user}
      assert user =~ "At Rosa's", "the model is shown the block it rebuilds"
      ast = draft_ast(ctx.build)
      [heading, section] = ast["screens"]["home"]["children"]
      assert heading["content"] == "$context.event.title"
      assert heading["nid"] == ctx.heading_nid
      assert words(ast, section["nid"]) == "Where we meet"
      refute section["nid"] == ctx.section_nid
      reply = reply_for(token)
      assert "Redid the where block" in reply["lines"]
      assert reply["undo"] == true
    end

    # Sep 30 2026: "make this simpler" on a schedule took its hand-made add
    # row away for the schedule's own editor, left the row's action with
    # nothing firing it, and the integrity gate refused the whole edit.
    test "an action only the old block used goes with it; one still named elsewhere stays" do
      ast =
        NodeIdentity.stamp(%{
          "initial_screen" => "home",
          "state" => %{"shifts" => [%{"id" => "s1", "title" => "Set up", "at" => "2026-10-10T09:00"}]},
          "actions" => %{
            "add_block" => %{"type" => "array_push", "target" => "shifts", "host_only" => true, "value_source" => %{"id" => "$generate_id", "title" => "$local.draft"}},
            "clear_all" => %{"type" => "set_state", "target" => "shifts", "value" => [], "host_only" => true}
          },
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [
                %{
                  "type" => "Section",
                  "title" => "The day",
                  "children" => [
                    %{"type" => "Agenda", "data_source" => "$state.shifts", "title" => "title", "date_field" => "at"},
                    %{"type" => "Flex", "children" => [
                      %{"type" => "TextInput", "bind" => "$local.draft"},
                      %{"type" => "Button", "label" => "Add", "action_id" => "add_block"},
                      %{"type" => "Button", "label" => "Clear", "action_id" => "clear_all"}
                    ]}
                  ]
                },
                %{"type" => "Button", "label" => "Start over", "action_id" => "clear_all"}
              ]
            }
          }
        })

      nid = hd(ast["screens"]["home"]["children"])["nid"]
      simpler = %{"type" => "Section", "title" => "The day", "children" => [%{"type" => "Agenda", "data_source" => "$state.shifts", "title" => "title", "date_field" => "at"}]}

      assert {:ok, json, _} = Autogenesis.ScopedEdit.apply_replace(ast, %{"target_nid" => nid, "subtree" => simpler, "summary" => "Simpler"})
      out = Jason.decode!(json)
      refute Map.has_key?(out["actions"], "add_block")
      assert Map.has_key?(out["actions"], "clear_all"), "another block still fires it"
      assert out["state"]["shifts"] == ast["state"]["shifts"], "the event's data is never dropped"
    end

    test "intake names the block when nothing is pointed at", ctx do
      intake(%{"edit_scope" => "block", "block_nid" => ctx.section_nid})
      tools(%{"block_rebuild" => %{"decision" => "build", "subtree" => rebuilt_section(), "summary" => "Redid it"}})
      _ = ask(ctx.build, ctx.owner, "redo the where section")
      [_heading, section] = draft_ast(ctx.build)["screens"]["home"]["children"]
      assert words(draft_ast(ctx.build), section["nid"]) == "Where we meet"
    end

    test "the page moved meanwhile: the planned block lands on it with no second call", ctx do
      intake(%{"edit_scope" => "block", "block_nid" => ctx.section_nid})
      build_id = ctx.build.id

      tools(%{
        "block_rebuild" => fn _user ->
          ast = Jason.decode!(Draft.ast_json(Draft.get(build_id)) || Sandbox.get_build!(build_id).raw_code)
          Draft.put_ast(build_id, Jason.encode!(put_in(ast, ["theme", "radius"], "pill")), "theme")
          {:ok, %{"decision" => "build", "subtree" => rebuilt_section(), "summary" => "Redid it"}, %{input_tokens: 5, output_tokens: 5}}
        end
      })

      _ = ask(ctx.build, ctx.owner, "redo the where section")
      assert_received {:tool_called, "block_rebuild", _}
      refute_received {:tool_called, "block_rebuild", _}
      ast = draft_ast(ctx.build)
      assert ast["theme"]["radius"] == "pill"
      [_heading, section] = ast["screens"]["home"]["children"]
      assert words(ast, section["nid"]) == "Where we meet"
    end

    # Stress pass, Sep 30 2026: a block holding a platform part used to be
    # refused outright – "make this simpler" on a section with a map climbed to
    # the whole-page rewrite, and that was a quarter of every template's
    # sections. The part is shown as a stand-in and goes back untouched.
    test "a block holding a platform part is rebuilt around it; the part goes back untouched", ctx do
      ast =
        NodeIdentity.stamp(%{
          "initial_screen" => "home",
          "state" => %{},
          "actions" => %{},
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [
                %{"type" => "Section", "title" => "Where to collect", "children" => [
                  %{"type" => "Text", "content" => "Gym, back door"},
                  %{"type" => "Map", "height" => 180, "markers" => "$context.event.markers"}
                ]}
              ]
            }
          }
        })

      [section] = ast["screens"]["home"]["children"]
      [_text, map] = section["children"]

      tools(%{
        "block_rebuild" => fn user ->
          assert user =~ ~s({"keep":"p1","part":"Map","type":"Keep"})
          # Named, never shown: none of the part's own props reach the model.
          refute user =~ "markers"
          sub = %{"type" => "Card", "children" => [%{"type" => "Text", "content" => "Gym, back door"}, %{"type" => "Keep", "keep" => "p1"}]}
          {:ok, %{"decision" => "build", "subtree" => sub, "summary" => "Simpler."}, %{input_tokens: 5, output_tokens: 5}}
        end
      })

      assert {:ok, plan} = Autogenesis.ScopedEdit.plan_replace(Jason.encode!(ast), "make this simpler", section["nid"])
      assert {:ok, json, "Simpler."} = Autogenesis.ScopedEdit.apply_replace(Jason.encode!(ast), plan)

      kept =
        Autogenesis.AstWalker.reduce_nodes(Jason.decode!(json), nil, fn
          %{"type" => "Map"} = n, nil -> n
          _n, acc -> acc
        end)

      assert kept["nid"] == map["nid"]
      assert kept["markers"] == "$context.event.markers"
      refute json =~ "\"Keep\""

      # A stand-in dropped, doubled, or a part of the model's own: never lands.
      drop = put_in(plan, ["subtree", "children"], [%{"type" => "Text", "content" => "Gym"}])
      assert :escalate = Autogenesis.ScopedEdit.apply_replace(Jason.encode!(ast), drop)
      twice = update_in(plan, ["subtree", "children"], &(&1 ++ [%{"type" => "Keep", "keep" => "p1"}]))
      assert :escalate = Autogenesis.ScopedEdit.apply_replace(Jason.encode!(ast), twice)
      own = update_in(plan, ["subtree", "children"], &(&1 ++ [%{"type" => "Map", "height" => 100}]))
      assert :escalate = Autogenesis.ScopedEdit.apply_replace(Jason.encode!(ast), own)
      _ = ctx
    end

    # Stress set 4 (Sep 30 2026): the add lane could not reach the palette's
    # ready designs and was never taught the vote action, so "add a poll"
    # escalated to the whole-page rewrite.
    test "\"add a poll\": the add lane places the palette's ready design, with the request's words", ctx do
      json = Sandbox.get_build!(ctx.build.id).raw_code
      offered = Autogenesis.ScopedEdit.ready_designs(json)
      assert "poll.chips" in Enum.map(offered, & &1["id"])

      tools(%{
        "scoped_addition" => fn user ->
          assert user =~ "READY DESIGNS"
          assert user =~ "poll.chips – Quick chips"
          {:ok, %{"decision" => "design", "design_id" => "poll.chips", "anchor_nid" => ctx.section_nid, "position" => "after", "summary" => "Added a vote on the first album – add the choices on it."}, %{input_tokens: 5, output_tokens: 5}}
        end,
        "new_block_words" => fn user ->
          slots = Regex.scan(~r/^(new\d+): /m, user) |> Enum.map(fn [_, id] -> id end)
          copy = Map.new(slots, &{&1, "Which album first? (#{&1})"})
          {:ok, %{"copy" => copy, "summary" => "Wrote it."}, %{input_tokens: 5, output_tokens: 5}}
        end
      })

      assert {:ok, fragment} = Autogenesis.ScopedEdit.attempt_fragment(json, "add a poll for which album we play first")
      assert fragment["design_id"] == "poll.chips"
      assert map_size(fragment["fill"]) > 0

      assert {:ok, landed, summary} = Autogenesis.ScopedEdit.apply_fragment(json, fragment)
      assert summary =~ "vote"
      page = Jason.decode!(landed)

      poll_list =
        Autogenesis.AstWalker.reduce_nodes(page, nil, fn
          %{"type" => "List", "direction" => "horizontal"} = n, nil -> n
          _n, acc -> acc
        end)

      assert poll_list["template"]["type"] == "Chip", "the design's own vote wiring landed"
      refute landed =~ "Write something here."
      assert landed =~ "Which album first?"
    end

    test "a ready design lands through the add queue like any add", ctx do
      tools(%{
        "scoped_addition" => {:ok, %{"decision" => "design", "design_id" => "faq.cards", "anchor_nid" => ctx.section_nid, "position" => "after", "summary" => "Added questions and answers."}, %{input_tokens: 5, output_tokens: 5}} |> elem(1),
        "new_block_words" => fn user ->
          slots = Regex.scan(~r/^(new\d+): /m, user) |> Enum.map(fn [_, id] -> id end)
          {:ok, %{"copy" => Map.new(slots, &{&1, "Parking is behind the hall (#{&1})"}), "summary" => "Wrote it."}, %{input_tokens: 5, output_tokens: 5}}
        end
      })

      Draft.start(ctx.build.id)
      assert 1 == Autogenesis.Workers.AdditionRunner.start_requests(ctx.build, [%{"request" => "add an FAQ about parking", "label" => "An FAQ"}], ctx.owner.id)

      [job] =
        Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.AdditionRunner")
        |> Enum.filter(&(&1.args["build_id"] == ctx.build.id))

      Autogenesis.Workers.AdditionRunner.perform(%Oban.Job{id: job.id, args: job.args, attempt: 1, max_attempts: 1})

      page = Draft.ast_json(Draft.get(ctx.build.id)) || Sandbox.get_build!(ctx.build.id).raw_code
      assert page =~ "Parking is behind the hall"
      refute page =~ "Add the answer here."
      # A landed add leaves the pending list; a failed one would stay on it.
      assert Autogenesis.PendingAdds.list(ctx.build.id) == []
    end

    test "a platform part itself is never rebuilt this way", ctx do
      tools(%{})
      ast = %{
        "initial_screen" => "home",
        "state" => %{},
        "actions" => %{},
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Section", "title" => "Come", "children" => [%{"type" => "Rsvp"}]}]}}
      }

      ast = NodeIdentity.stamp(ast)
      rsvp_nid = hd(hd(ast["screens"]["home"]["children"])["children"])["nid"]
      assert :escalate = Autogenesis.ScopedEdit.plan_replace(Jason.encode!(ast), "make this a card", rsvp_nid)
      refute_received {:tool_called, _, _}
      _ = ctx
    end
  end

  describe "when it goes wrong, and asks in a row" do
    test "a crash reaches the ask's reply", ctx do
      Application.put_env(:autogenesis, :intake_fixture, fn :evolve, _prompt, _opts -> raise "boom" end)
      tools(%{})
      token = ask(ctx.build, ctx.owner, "anything")
      reply = reply_for(token)
      assert reply["status"] == "failed"
      assert Enum.any?(reply["lines"], &(&1 =~ "Something went wrong"))
    end

    test "one event's asks run oldest first, and a waiting one can be withdrawn", ctx do
      job = fn ask ->
        {:ok, j} =
          %{"kind" => "evolve", "build_id" => ctx.build.id, "prompt" => "x", "ask" => ask}
          |> Autogenesis.Workers.BuildRunner.new()
          |> Oban.insert()

        j
      end

      first = job.("a-#{stamp()}")
      second = job.("b-#{stamp()}")
      third = job.("c-#{stamp()}")

      refute Autogenesis.Workers.BuildRunner.older_ask_waiting?(first)
      assert Autogenesis.Workers.BuildRunner.older_ask_waiting?(second)
      assert Autogenesis.Workers.BuildRunner.older_ask_waiting?(third)
      # The platform's own evolves carry no token and never wait in line.
      refute Autogenesis.Workers.BuildRunner.older_ask_waiting?(%{third | args: Map.delete(third.args, "ask")})

      socket = build_socket(ctx.owner, ctx.build)
      ref = push(socket, "ask_cancel", %{"ask" => second.args["ask"]})
      assert_reply ref, :ok, %{"withdrawn" => true}
      Repo.update_all(from(j in Oban.Job, where: j.id == ^first.id), set: [state: "completed"])
      refute Autogenesis.Workers.BuildRunner.older_ask_waiting?(third), "withdrawn and finished asks stop holding the line"
    end
  end

  describe "who asks, and who hears" do
    test "a co-host asks like the owner; a guest cannot", ctx do
      socket = build_socket(ctx.cohost, ctx.build)
      ref = push(socket, "evolve", %{"prompt" => "make it autumnal"})
      assert_reply ref, :ok, %{status: "evolving", ask: token}
      assert is_binary(token)

      [job] =
        Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.BuildRunner")
        |> Enum.filter(&(&1.args["build_id"] == ctx.build.id and &1.args["ask"] == token))

      assert job.args["actor_id"] == ctx.cohost.id

      guest = user("guest")
      :ok = Sandbox.add_member(ctx.build, guest.id, "invite")
      gsocket = build_socket(guest, ctx.build)
      ref = push(gsocket, "evolve", %{"prompt" => "make it autumnal"})
      assert_reply ref, :error, %{code: "forbidden"}
    end

    test "a block from the catalogue goes straight onto the add queue", ctx do
      socket = build_socket(ctx.owner, ctx.build)
      ref = push(socket, "evolve", %{"prompt" => "Add a bring list", "as_add" => "Bring list"})
      assert_reply ref, :ok, %{status: "adding", started: true}

      assert Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.AdditionRunner")
             |> Enum.any?(&(&1.args["build_id"] == ctx.build.id))

      refute Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.BuildRunner")
             |> Enum.any?(&(&1.args["build_id"] == ctx.build.id))
    end

    # Stress pass, Sep 30 2026: "remove the countdown and add a playlist
    # section" went to the whole-page rewrite – a real $0.83, 52 s, the page
    # locked – because it mixed a change with an add.
    test "a removal beside an addition: its own lane, and the addition on the add queue", ctx do
      intake(%{
        "edit_scope" => "structural",
        "page_request" => "remove the Where section",
        "additions" => [%{"request" => "add a playlist section at the end", "label" => "A playlist"}]
      })

      tools(%{
        "structural_ops" => fn user ->
          assert user =~ "remove the Where section"
          # The request, not the word: the lane's insert palette always lists
          # "Song, playlist or video" – a bare "playlist" failed here, the lane
          # escalated, and the test passed on a real paid rewrite every run.
          refute user =~ "add a playlist"
          {:ok, %{"decision" => "edit", "ops" => [%{"op" => "delete", "nid" => ctx.section_nid}], "summary" => "Took out the Where section."}, %{input_tokens: 5, output_tokens: 5}}
        end
      })

      token = ask(ctx.build, ctx.owner, "remove the Where section and add a playlist section at the end")

      refute Jason.encode!(draft_ast(ctx.build)) =~ ctx.section_nid

      assert [job] =
               Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.AdditionRunner")
               |> Enum.filter(&(&1.args["build_id"] == ctx.build.id))

      assert Jason.encode!(job.args) =~ "playlist"

      reply = reply_for(token)
      assert Enum.any?(reply["lines"], &(&1 =~ "Adding a playlist"))
    end

    # Stress pass, Sep 30 2026: typed, it went to the model, which sent it to
    # the look lane to guess at a look it could not know.
    test "\"undo that\", typed, is the history's Undo – no model, no quota", ctx do
      intake(%{
        "edit_scope" => "targeted",
        "edits" => [%{"nid" => ctx.text_nid, "set" => %{"content" => "At Rosa's, upstairs"}}],
        "edit_summary" => "Said it's upstairs"
      })

      tools(%{})
      token = ask(ctx.build, ctx.owner, "say it's upstairs")
      assert words(draft_ast(ctx.build), ctx.text_nid) == "At Rosa's, upstairs"
      assert_receive {:ask_reply, _, %{"ask" => ^token}}
      assert_received {:intake_saw, _, _}

      socket = build_socket(ctx.owner, ctx.build)
      ref = push(socket, "evolve", %{"prompt" => "Undo that please"})
      assert_reply ref, :ok, %{status: "evolving", ask: undo_token}
      assert_push "ask_reply", %{"ask" => ^undo_token, "status" => "done", "lines" => ["Undid the last change."]} = reply
      refute Map.has_key?(reply, "undo")

      # Back to a pristine session: the draft holds no page of its own.
      page = Draft.ast_json(Draft.get(ctx.build.id)) || Sandbox.get_build!(ctx.build.id).raw_code
      assert words(Jason.decode!(page), ctx.text_nid) == "At Rosa's"
      refute_received {:intake_saw, _, _}

      refute Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.BuildRunner")
             |> Enum.any?(&(&1.args["build_id"] == ctx.build.id))

      # Only a bare undo: anything more is an ordinary ask.
      refute AutogenesisWeb.BuildChannel.typed_undo?("undo that and make it red")
      assert AutogenesisWeb.BuildChannel.typed_undo?("revert the last change!")
    end

    test "the reply reaches the host who asked, not every host", ctx do
      owner_socket = build_socket(ctx.owner, ctx.build)
      cohost_socket = build_socket(ctx.cohost, ctx.build)
      _ = cohost_socket

      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{ctx.build.id}", {:ask_reply, ctx.owner.id, %{"ask" => "t1", "lines" => ["Done"]}})
      assert_push "ask_reply", %{"ask" => "t1"}
      refute_push "ask_reply", %{"ask" => "t1"}
      _ = owner_socket
    end
  end

  defp build_socket(u, build) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    socket
  end
end
