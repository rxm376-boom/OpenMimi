defmodule Autogenesis.AdditionRunnerTest do
  @moduledoc """
  ONE-PASS — the addition lane's GUARDS.

  What is covered here is everything the job decides BEFORE it would call a
  model: a record that is already gone, a missing prompt, a page it cannot add
  to, and that every exit leaves the registry in a state the host's badge can
  render.

  A platform-transport fixture runs the approved background addition through
  the same worker and persisted page as an unattended event.
  """
  use ExUnit.Case

  alias Autogenesis.{PendingAdds, Sandbox}
  alias Autogenesis.Workers.AdditionRunner

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "addrun-#{unique}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "p",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night"
      })

    {:ok, build: build, owner: owner}
  end

  defp job(args), do: %Oban.Job{args: args}

  test "Mimi lands a host-approved automatic addition after the host leaves", %{build: build, owner: owner} do
    ast = Autogenesis.NodeIdentity.stamp(%{"initial_screen" => "home", "state" => %{}, "actions" => %{},
      "screens" => %{"home" => %{"type" => "Page", "children" => [
        %{"type" => "Section", "title" => "Plan", "children" => []}
      ]}}})
    anchor = hd(ast["screens"]["home"]["children"])["nid"]
    {:ok, build} = Sandbox.update_build(build, %{raw_code: Jason.encode!(ast)})
    Autogenesis.Manager.set(build, %{"shape" => %{"on" => true, "add" => true}})
    Application.put_env(:autogenesis, :model_http_fixture, fn _url, opts ->
      payload = Keyword.fetch!(opts, :json)
      assert get_in(payload, ["tool_choice", "name"]) == "scoped_addition"
      input = %{"decision" => "build", "anchor_nid" => anchor, "position" => "after",
        "subtree" => %{"type" => "Section", "title" => "Photos",
          "children" => [%{"type" => "Text", "content" => "Photos land here."}]},
        "summary" => "Added photos"}
      {:ok, %{status: 200, body: %{"content" => [%{"type" => "tool_use", "name" => "scoped_addition", "input" => input}]}}}
    end)
    on_exit(fn -> Application.delete_env(:autogenesis, :model_http_fixture) end)
    {:ok, record} = PendingAdds.claim(build.id, "Photos", "photo_wall", auto: true)
    AdditionRunner.perform(job(%{"build_id" => build.id, "pending_id" => record["id"],
      "prompt" => "Add a photos section", "owner_id" => owner.id}))
    assert Sandbox.get_build!(build.id).raw_code =~ "Photos land here."
  end

  describe "it drops out before spending anything" do
    test "a dismissed record means there is nothing to do", %{build: build, owner: owner} do
      # No claim at all: the id the job carries was dismissed while it queued.
      assert :ok =
               AdditionRunner.perform(
                 job(%{
                   "build_id" => build.id,
                   "pending_id" => "pa_gone",
                   "prompt" => "Add a bring list",
                   "owner_id" => owner.id
                 })
               )

      assert PendingAdds.list(build.id) == []
    end

    test "a missing prompt fails the record rather than raising",
         %{build: build, owner: owner} do
      {:ok, rec} = PendingAdds.claim(build.id, "A bring list")

      assert :ok =
               AdditionRunner.perform(
                 job(%{
                   "build_id" => build.id,
                   "pending_id" => rec["id"],
                   "prompt" => "   ",
                   "owner_id" => owner.id
                 })
               )

      assert [failed] = PendingAdds.list(build.id)
      assert failed["status"] == "failed"
      # The host still sees the words they tapped, not the reason.
      assert failed["label"] == "A bring list"
    end

    test "a page it cannot add to fails before any model call", %{build: build, owner: owner} do
      {:ok, broken} = Sandbox.update_build(build, %{raw_code: "bad_code"})
      {:ok, rec} = PendingAdds.claim(broken.id, "A photo wall")

      assert :ok =
               AdditionRunner.perform(
                 job(%{
                   "build_id" => broken.id,
                   "pending_id" => rec["id"],
                   "prompt" => "Add a photo wall",
                   "owner_id" => owner.id
                 })
               )

      assert [failed] = PendingAdds.list(broken.id)
      assert failed["status"] == "failed"
      assert failed["reason"] =~ "usable page"
    end

    test "unusable args are dropped, not raised" do
      assert :ok = AdditionRunner.perform(job(%{"nothing" => "useful"}))
    end
  end

  describe "a failure frees what it reserved" do
    test "a failed addition stops reserving names for its siblings",
         %{build: build, owner: owner} do
      {:ok, rec} = PendingAdds.claim(build.id, "A scoreboard")
      {:ok, _} = PendingAdds.record_names(build.id, rec["id"], %{state: ["scores"]})
      assert PendingAdds.taken(build.id).state == ["scores"]

      {:ok, broken} = Sandbox.update_build(build, %{raw_code: "bad_code"})

      AdditionRunner.perform(
        job(%{
          "build_id" => broken.id,
          "pending_id" => rec["id"],
          "prompt" => "Add a scoreboard",
          "owner_id" => owner.id
        })
      )

      # Otherwise a dead addition would keep a key hostage for the life of the
      # event, and every later planner would route around a name nothing uses.
      assert PendingAdds.taken(build.id).state == []
    end
  end

  describe "the open page is told" do
    test "broadcast_pending carries the current list to the build topic",
         %{build: build} do
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
      {:ok, rec} = PendingAdds.claim(build.id, "A bring list")

      AdditionRunner.broadcast_pending(build.id)

      assert_receive {:pending_adds, build_id, [record]}, 1_000
      assert build_id == build.id
      assert record["id"] == rec["id"]
      assert record["label"] == "A bring list"
    end

    test "every exit path broadcasts, so a badge can never outlive the record",
         %{build: build, owner: owner} do
      {:ok, rec} = PendingAdds.claim(build.id, "A photo wall")
      {:ok, broken} = Sandbox.update_build(build, %{raw_code: "bad_code"})

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")

      AdditionRunner.perform(
        job(%{
          "build_id" => broken.id,
          "pending_id" => rec["id"],
          "prompt" => "Add a photo wall",
          "owner_id" => owner.id
        })
      )

      assert_receive {:pending_adds, _, [%{"status" => "failed"}]}, 1_000
    end
  end

  # Mimi's own add ("let Mimi shape the page") runs the background lane too
  # (owner, Sep 17 2026) – it used to be a full evolve.
  describe "Mimi's automatic add" do
    test "Care's add starts the lane, marked as Mimi's, and spends the day", %{build: build} do
      proposal = %{kind: :add, card: "photo_wall", prompt: "Add a photo wall"}
      assert :ok = Autogenesis.Care.act(build, %{proposal: proposal}, %{}, %{days_to_go: 5})

      assert [rec] = PendingAdds.list(build.id)
      assert rec["card"] == "photo_wall"
      assert rec["auto"] == true
      assert %{"for" => _} = Sandbox.Store.get_raw(build.id, "shape_day", nil)
    end

    test "a host's tap is not marked as Mimi's", %{build: build, owner: owner} do
      assert {:ok, rec} = AdditionRunner.start(build, "photo_wall", owner.id)
      assert rec["auto"] == false
    end

    test "an unknown card starts nothing", %{build: build, owner: owner} do
      assert {:error, :unknown_card} = AdditionRunner.start(build, "no_such_card", owner.id)
      assert PendingAdds.list(build.id) == []
    end
  end

  # The "Added … · Undo" notice (Sep 17 2026).
  describe "undo" do
    test "an addition it has no record of cannot be undone", %{build: build, owner: owner} do
      assert AdditionRunner.undo(build.id, "pa_never", owner.id) == {:error, :gone}
    end

    test "a quick addition comes back out, and the open page is told", %{build: build, owner: owner} do
      ast =
        "event-rsvp"
        |> Autogenesis.Templates.get_by_slug()
        |> Map.fetch!("ast")
        |> Autogenesis.Templates.materialize_ast()

      anchor = ast |> Autogenesis.StructuralEdit.node_index() |> hd() |> Map.fetch!("nid")
      before = Jason.encode!(ast)

      {:ok, landed, _} =
        Autogenesis.ScopedEdit.apply_fragment(before, %{
          "anchor_nid" => anchor,
          "position" => "after",
          "subtree" => %{"type" => "Text", "content" => "$state.undo_me"},
          "new_state" => %{"undo_me" => "seed"},
          "new_actions" => %{},
          "new_derived" => %{},
          "summary" => "Added it"
        })

      {:ok, build} = Sandbox.update_build(build, %{raw_code: landed})
      nid = Autogenesis.ScopedEdit.added_root_nid(before, landed)

      PendingAdds.remember_landed(build.id, %{
        "id" => "pa_undo",
        "label" => "A test block",
        "nid" => nid,
        "names" => %{"state" => ["undo_me"]},
        "lane" => "quick"
      })

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
      assert {:ok, _} = AdditionRunner.undo(build.id, "pa_undo", owner.id)

      code = Sandbox.get_build!(build.id).raw_code
      refute String.contains?(code, "undo_me")
      assert_receive {:build_evolved, _}, 5_000
      # Spent: a second tap has nothing to take out.
      assert AdditionRunner.undo(build.id, "pa_undo", owner.id) == {:error, :gone}
    end

    test "a full-builder addition is not rolled back once something else landed on top",
         %{build: build, owner: owner} do
      # Remembered at version 3; the event has none, so the page has moved on.
      PendingAdds.remember_landed(build.id, %{"id" => "pa_full", "nid" => nil, "versions" => 3, "lane" => "full"})
      assert AdditionRunner.undo(build.id, "pa_full", owner.id) == {:error, :changed}
      assert Sandbox.get_build!(build.id).raw_code == build.raw_code
    end
  end

  describe "tap-to-edit parity (the hoist)" do
    # A fragment whose subtree carries literal copy, applied to a
    # document that is ALREADY hoisted. What must not happen is the new keys
    # landing on top of the page's own.
    test "a fragment's literals become fresh _cN keys above the document's highest",
         %{build: build} do
      # A page already using _c0 and _c7, bound from the tree.
      ast = %{
        "initial_screen" => "home",
        "state" => %{"_c0" => "Who\'s coming", "_c7" => "The crew"},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "nid" => "aaaaaaaa",
            "children" => [
              %{"type" => "Text", "nid" => "bbbbbbbb", "content" => "$state._c0"},
              %{"type" => "Text", "nid" => "cccccccc", "content" => "$state._c7"}
            ]
          }
        }
      }

      {:ok, seeded} = Sandbox.update_build(build, %{raw_code: Jason.encode!(ast)})
      {:ok, rec} = PendingAdds.claim(seeded.id, "A bring list")

      # Stand in for the planner: the fragment a real plan would return, with
      # its copy as literals the way the model writes it.
      fragment = %{
        "anchor_nid" => "bbbbbbbb",
        "position" => "after",
        "subtree" => %{
          "type" => "Section",
          "title" => "What to bring",
          "children" => [%{"type" => "Text", "content" => "Claim a dish below"}]
        },
        "new_state" => %{},
        "new_actions" => %{},
        "new_derived" => %{},
        "summary" => "Added a bring list"
      }

      # The runner hoists before it splices, so drive it the way the job does.
      hoisted = AdditionRunner.hoist_fragment(fragment, seeded.raw_code)
      keys = Map.keys(hoisted["new_state"])

      refute "_c0" in keys, "re-issued a key the page is already bound to"
      refute "_c7" in keys, "re-issued a key the page is already bound to"
      assert keys != [], "nothing was hoisted - the copy would not be tap-to-editable"

      # Every new key is above the document's highest, so nothing can collide.
      for k <- keys do
        n = k |> String.replace_prefix("_c", "") |> String.to_integer()
        assert n > 7, "#{k} is not above the document's highest key"
      end

      # And the words moved OUT of the tree into the seeds.
      encoded = Jason.encode!(hoisted["subtree"])
      assert String.contains?(encoded, "$state._c")
      refute String.contains?(encoded, "What to bring")
      assert "What to bring" in Map.values(hoisted["new_state"])

      # The page's own seeds are untouched by any of it.
      assert PendingAdds.get(seeded.id, rec["id"])["status"] == "planning"

      assert Jason.decode!(Sandbox.get_build!(seeded.id).raw_code)["state"]["_c0"] ==
               "Who\'s coming"
    end

    test "a fragment with no subtree is handed back unchanged", %{build: build} do
      frag = %{"summary" => "nothing", "new_state" => %{}}
      assert AdditionRunner.hoist_fragment(frag, build.raw_code) == frag
    end
  end

  describe "the cost row" do
    # THE LANE USED TO WRITE NOTHING. It calls ScopedEdit directly rather than
    # through AI.evolve_code, which is where every other record_generation_cost
    # lives — so an accepted addition's spend was invisible in the one table
    # ONE-PASS's own argument was built by querying.
    #
    # Reachable without a model: a build whose page cannot be added to fails
    # inside the lane, before anything is spent, so the whole of run/5 runs.

    defp costs_for(build_id) do
      import Ecto.Query
      Autogenesis.Repo.all(from c in Autogenesis.GenerationCost, where: c.build_id == ^build_id)
    end

    test "an addition that entered the lane writes one row, and says it failed",
         %{build: build, owner: owner} do
      {:ok, dead} = Sandbox.update_build(build, %{raw_code: "bad_code"})
      {:ok, rec} = PendingAdds.claim(dead.id, "A bring list")

      assert :ok =
               AdditionRunner.perform(
                 job(%{
                   "build_id" => dead.id,
                   "pending_id" => rec["id"],
                   "prompt" => "Add a bring list",
                   "owner_id" => owner.id
                 })
               )

      assert [cost] = costs_for(dead.id)
      assert cost.kind == "addition"
      refute cost.success
      # The same key, and so the same words, every other lane's failures use.
      assert cost.fail_stage == "addition"
      assert cost.fail_reason =~ "no usable page"
      # WHICH RUNG: an addition ships through ScopedEdit, so it is rung 3 and
      # groups with the rest of the ladder rather than needing its own query.
      assert cost.rung == "scoped"
      assert cost.prompt == "Add a bring list"
      assert is_integer(cost.duration_ms)
    end

    test "a request that never entered the lane writes nothing",
         %{build: build, owner: owner} do
      # No prompt, and a dismissed record: neither reaches a model or a page,
      # and a row of zeros for each would be noise in the table that answers
      # "what does an addition cost".
      {:ok, rec} = PendingAdds.claim(build.id, "A bring list")

      AdditionRunner.perform(
        job(%{"build_id" => build.id, "pending_id" => rec["id"], "owner_id" => owner.id})
      )

      AdditionRunner.perform(
        job(%{
          "build_id" => build.id,
          "pending_id" => "pa_gone",
          "prompt" => "Add a bring list",
          "owner_id" => owner.id
        })
      )

      assert costs_for(build.id) == []
    end
  end

  describe "the voice gap (the revoice step)" do
    # THE MODEL CALL IS NOT EXERCISED, same rule as the rest of this file.
    # What is: that the step cannot damage a fragment on any path where it
    # does not make one — which is every path a test can reach, and the
    # property that matters, since this runs against a LIVE page.

    setup do
      copy = Application.get_env(:autogenesis, :copy_pass, true)
      Application.put_env(:autogenesis, :copy_pass, false)
      on_exit(fn -> Application.put_env(:autogenesis, :copy_pass, copy) end)
      :ok
    end

    test "with the pass off, the hoisted fragment is handed on byte-identical",
         %{build: build} do
      hoisted =
        AdditionRunner.hoist_fragment(
          %{
            "anchor_nid" => "bbbbbbbb",
            "position" => "after",
            "subtree" => %{
              "type" => "Section",
              "title" => "What to bring",
              "children" => [%{"type" => "Text", "content" => "Claim a dish below"}]
            },
            "new_state" => %{},
            "summary" => "Added a bring list"
          },
          build.raw_code
        )

      # It really did have words to rewrite, or this proves nothing.
      assert "What to bring" in Map.values(hoisted["new_state"])

      assert AdditionRunner.revoice_fragment(hoisted, build) == hoisted
    end

    test "a fragment with nothing hoisted never reaches the pass", %{build: build} do
      for frag <- [
            %{"summary" => "nothing"},
            %{"summary" => "nothing", "new_state" => %{}},
            %{"summary" => "nothing", "new_state" => "not a map"}
          ] do
        assert AdditionRunner.revoice_fragment(frag, build) == frag
      end
    end

    # A build whose page will not decode has no voice to match, and the step
    # has to survive being handed one — the runner already guards the splice
    # against unusable code, but this runs BEFORE that.
    test "an unreadable page costs the words, not the block", %{build: build} do
      frag = %{"new_state" => %{"_c9" => "What to bring"}, "summary" => "s"}

      assert AdditionRunner.revoice_fragment(frag, %{build | raw_code: "bad_code"}) == frag
      assert AdditionRunner.revoice_fragment(frag, %{build | raw_code: nil}) == frag
    end
  end
end
