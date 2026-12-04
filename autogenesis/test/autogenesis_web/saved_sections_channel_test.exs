defmodule AutogenesisWeb.SavedSectionsChannelTest do
  use ExUnit.Case
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint
  alias Autogenesis.{Accounts, Builds.Draft, NodeIdentity, Repo, Sandbox, SavedSections}
  alias AutogenesisWeb.{BuildChannel, UserSocket}

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    :ok
  end

  defp user do
    {:ok, actor} =
      Accounts.register_user(%{
        email: "section-#{System.unique_integer([:positive])}@example.com"
      })

    actor
  end

  defp editor(user, build) do
    {:ok, _, socket} =
      UserSocket
      |> socket("section:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  test "only one editor stages against an empty draft snapshot, with exactly one undo step" do
    owner = user()
    base = %{"ui" => %{"type" => "Page", "children" => []}}
    raw = Jason.encode!(base)
    {:ok, build} = Sandbox.create_build(%{owner_id: owner.id, raw_code: raw, prompt: "Meeting"})

    results =
      ["A", "B"]
      |> Task.async_stream(fn label ->
        updated = put_in(base, ["ui", "children"], [%{"type" => "Text", "content" => label}])
        SavedSections.stage_install(build.id, nil, raw, updated)
      end)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &match?({:error, _}, &1)) == 1
    draft = Draft.get(build.id)
    assert length(draft["undo"]) == 1
    assert {:ok, restored, _} = Draft.undo(build.id)
    assert is_nil(Draft.ast_json(restored))
  end

  test "cohost saves a guest-page section privately, stages it on that same page, and undoes it" do
    owner = user()
    cohost = user()

    base =
      NodeIdentity.stamp(%{
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "initial_screen" => "home",
        "state" => %{"s1_limit" => 999}
      })

    fork =
      NodeIdentity.stamp(%{
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{
                "type" => "Section",
                "children" => [%{"type" => "Text", "content" => "$state.limit"}]
              }
            ]
          }
        },
        "initial_screen" => "home",
        "state" => %{"limit" => 3},
        "scopes" => %{"limit" => %{"read_roles" => ["host"]}}
      })

    ast = Map.put(base, "audiences", %{"external" => fork})

    {:ok, build} =
      Sandbox.create_build(%{
        owner_id: owner.id,
        raw_code: Jason.encode!(ast),
        prompt: "A club night",
        title: "Club"
      })

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)
    socket = editor(cohost, build)
    nid = hd(fork["screens"]["home"]["children"])["nid"]
    path = ["audiences", "external", "screens", "home", "children"]

    save =
      push(socket, "save_section", %{
        "path" => path ++ [0],
        "nid" => nid,
        "name" => "Guest page score"
      })

    assert_reply save, :ok, %{section: %{"id" => id}}
    assert SavedSections.list(owner.id) == []
    list = push(socket, "list_saved_sections", %{})
    assert_reply list, :ok, %{sections: [%{"id" => ^id}]}

    install =
      push(socket, "install_saved_section", %{
        "id" => id,
        "path" => path ++ [1],
        "after_nid" => nid
      })

    assert_reply install, :ok, %{ast: installed}, 3_000
    assert Map.delete(installed, "audiences") == base
    [key] = Map.keys(installed["audiences"]["external"]["scopes"]) -- ["limit"]
    refute Map.has_key?(installed["state"], key)
    assert installed["audiences"]["external"]["state"][key] == 3
    assert installed["audiences"]["external"]["scopes"][key] == fork["scopes"]["limit"]
    assert length(installed["audiences"]["external"]["screens"]["home"]["children"]) == 2
    assert Jason.decode!(Sandbox.get_build!(build.id).raw_code) == ast
    undo = push(socket, "draft_undo", %{})
    assert_reply undo, :ok, _
    assert (Draft.ast_json(Draft.get(build.id)) || build.raw_code) |> Jason.decode!() == ast
  end
end
