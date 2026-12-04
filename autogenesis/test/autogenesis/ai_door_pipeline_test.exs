defmodule Autogenesis.AiDoorPipelineTest do
  @moduledoc """
  AI-DOOR-PLAN through the REAL edit pipeline: `Builds.run_evolution` with
  intake answered by its fixture and the add rung's model call answered by
  `:tool_call_fixture` – no network anywhere. Not async: both fixtures are
  application env.
  """
  use ExUnit.Case

  alias Autogenesis.{Builds, NodeIdentity, Repo, Sandbox}
  alias Autogenesis.Builds.Draft

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :intake_fixture)
      Application.delete_env(:autogenesis, :tool_call_fixture)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{email: "aidoor-#{System.os_time(:microsecond)}@example.com"})

    ast =
      NodeIdentity.stamp(%{
        "initial_screen" => "home",
        "state" => %{},
        "actions" => %{},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "Section", "title" => "Where", "children" => [%{"type" => "Text", "content" => "At Rosa's"}]}
            ]
          },
          "after" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "Section", "title" => "Thanks", "children" => [%{"type" => "Text", "content" => "What a night."}]}
            ]
          }
        }
      })

    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Dinner", icon: "🍝"})

    where_nid = hd(ast["screens"]["home"]["children"])["nid"]
    thanks_nid = hd(ast["screens"]["after"]["children"])["nid"]
    %{build: build, where_nid: where_nid, thanks_nid: thanks_nid}
  end

  defp scoped_fixture(where_nid, test_pid) do
    fn
      "scoped_addition", _system, user ->
        send(test_pid, {:scoped_user_message, user})

        {:ok,
         %{
           "decision" => "build",
           "anchor_nid" => where_nid,
           "position" => "after",
           "subtree" => %{
             "type" => "Section",
             "title" => "Photos",
             "children" => [%{"type" => "Text", "content" => "Photos land here."}]
           },
           "summary" => "Added a photos section"
         }, %{input_tokens: 10, output_tokens: 10}}

      _other, _system, _user ->
        {:error, :no_fixture}
    end
  end

  defp run_add(build, extra) do
    Application.put_env(:autogenesis, :intake_fixture, fn :evolve, _prompt, _opts ->
      %{"decision" => "proceed", "edit_scope" => "scoped"}
    end)

    Draft.start(build.id)
    Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")

    args =
      Map.merge(%{"build_id" => build.id, "prompt" => "add a photos section", "draft" => true, "audience" => "internal"}, extra)

    assert :ok = Builds.run_evolution(args, 1, 1)
    {:ok, ast} = Jason.decode(Draft.ast_json(Draft.get(build.id)))
    sections = ast["screens"]["home"]["children"] ++ ast["screens"]["after"]["children"]

    # Edit mode hoists copy into state ("title": "$state._c2"), so a section is
    # found by the words it shows, not by the literal in the tree.
    title = fn node ->
      case node["title"] do
        "$state." <> key -> ast["state"][key]
        t -> t
      end
    end

    photos = Enum.find(sections, &(title.(&1) == "Photos"))
    assert photos, "the add never landed"
    refute Map.has_key?(photos, "placement")
    page = if Enum.any?(ast["screens"]["after"]["children"], &(&1 == photos)), do: "after", else: "before"
    {photos, page}
  end

  # COMPONENT-CONTRACT-PLAN §1–§2: each page is its own screen. The model is
  # told which page the host is on and anchors the block there; the platform
  # places nothing and reports where it went.
  test "an add made from the Memories tab lands on the Memories page, and the reply says so",
       %{build: build, thanks_nid: nid} do
    Application.put_env(:autogenesis, :tool_call_fixture, scoped_fixture(nid, self()))

    assert {_photos, "after"} = run_add(build, %{"phase_tab" => "after"})

    assert_received {:scoped_user_message, msg}
    assert msg =~ "MEMORIES PAGE"
    assert_received {:draft_evolved, %{placed: %{"phase" => "after", "count" => 1}}}
  end

  test "an add from the whole page reports nothing", %{build: build, where_nid: nid} do
    Application.put_env(:autogenesis, :tool_call_fixture, scoped_fixture(nid, self()))

    assert {_photos, "before"} = run_add(build, %{})

    assert_received {:scoped_user_message, msg}
    refute msg =~ "THE HOST IS LOOKING AT"
    assert_received {:draft_evolved, %{placed: nil}}
  end
end
