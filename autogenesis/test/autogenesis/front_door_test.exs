defmodule Autogenesis.FrontDoorTest do
  @moduledoc """
  ONE-PASS — the front door. A fresh event is COMPOSED from its archetype's
  shell, not generated.

  This runs `AI.build_app/5` for real, end to end, with NO model anywhere:
  intake disabled (so it fails open to the declared time shape, which is the
  fallback the branch is written for) and the copy pass off. What is left is
  exactly the path that must not need an LLM — and proving it needs none is
  most of the point of the front door.

  The kill switch is exercised too, because a lane you cannot turn off is not a
  lane you can ship.
  """
  use ExUnit.Case

  alias Autogenesis.{AI, Claims, Sandbox, Templates}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)

    # No model calls from anywhere on this path.
    intake = Application.get_env(:autogenesis, :intake_enabled, true)
    copy = Application.get_env(:autogenesis, :copy_pass, true)
    door = Application.get_env(:autogenesis, :shell_front_door, true)
    Application.put_env(:autogenesis, :intake_enabled, false)
    Application.put_env(:autogenesis, :copy_pass, false)

    on_exit(fn ->
      Application.put_env(:autogenesis, :intake_enabled, intake)
      Application.put_env(:autogenesis, :copy_pass, copy)
      Application.put_env(:autogenesis, :shell_front_door, door)
      Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual)
    end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "door-#{unique}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "taco night friday", owner_id: owner.id, title: "Building…"})

    {:ok, owner: owner, build: build}
  end

  defp compose(build, owner, lifecycle) do
    AI.build_app("taco night friday", build.id, %{}, [],
      owner_id: owner.id,
      declared_lifecycle: lifecycle
    )
  end

  describe "a fresh event is composed, with no model" do
    test "a dated event gets the gathering shell", %{build: build, owner: owner} do
      json = compose(build, owner, {"dated", "2026-10-02"})

      assert is_binary(json)
      ast = Jason.decode!(json)

      # The shell's own shape, not a generated one.
      shell = Templates.shell_for("gathering")

      assert Map.keys(ast["screens"]) |> Enum.sort() ==
               Map.keys(shell["ast"]["screens"]) |> Enum.sort()

      assert Claims.declared?(ast), "a gathering shell declares its claim pointer"
    end

    test "each declared time shape lands on the archetype it implies",
         %{owner: owner} do
      for {lifecycle, archetype} <- [
            {"dated", "gathering"},
            {"recurring", "series"},
            {"tbd", "decision"}
          ] do
        {:ok, b} = Sandbox.create_build(%{prompt: "p", owner_id: owner.id, title: "Building…"})
        ast = compose(b, owner, {lifecycle, nil}) |> Jason.decode!()

        expected = Templates.shell_for(archetype)["ast"]

        assert Map.keys(ast["screens"]) |> Enum.sort() ==
                 Map.keys(expected["screens"]) |> Enum.sort(),
               "#{lifecycle} did not compose the #{archetype} shell"
      end
    end

    test "the page is materialized, not the raw template file", %{build: build, owner: owner} do
      ast = compose(build, owner, {"dated", "2026-10-02"}) |> Jason.decode!()

      # materialize_ast's four jobs, each observable.
      refute Map.has_key?(ast, "vibe"), "the vibe should have expanded into a theme"
      assert is_map(ast["theme"]), "no concrete theme"

      assert Enum.any?(Map.keys(ast["state"]), &String.starts_with?(&1, "_c")),
             "no hoisted content keys - the copy would not be tap-to-editable"

      assert ast["screens"]["home"]["nid"], "no node identity"
    end

    test "participation opens empty and the skeleton opens full", %{build: build, owner: owner} do
      ast = compose(build, owner, {"dated", "2026-10-02"}) |> Jason.decode!()
      %{source: source, via: %{source: via}} = Claims.spec(ast)

      assert get_in(ast, ["state", source]) != [], "the skeleton should clone FULL"
      assert get_in(ast, ["state", via]) == [], "participation should clone EMPTY"
    end
  end

  describe "the cost row" do
    test "records a success and names the shell it used", %{build: build, owner: owner} do
      compose(build, owner, {"dated", "2026-10-02"})

      row =
        Autogenesis.Repo.query!(
          "SELECT kind, success, clone_slug, calls FROM generation_costs WHERE build_id = $1 ORDER BY id DESC LIMIT 1",
          [build.id]
        )

      assert [[kind, success, clone_slug, calls]] = row.rows
      assert kind == "build"
      assert success == true
      assert clone_slug == "shell-gathering"
      # The whole claim of the front door: no model ran.
      assert calls == 0
    end
  end

  describe "the branch decides without running either lane" do
    # Driven through `front_door_shell/2` rather than `build_app/5`: the only
    # other way to prove a build did NOT compose is to let it reach the real
    # generate path, which spends a model call to say so (and timed out at 60s
    # when this test did that).
    test "a declared time shape picks the shell its archetype implies" do
      for {lifecycle, archetype} <- [
            {"dated", "gathering"},
            {"recurring", "series"},
            {"tbd", "decision"}
          ] do
        doc = AI.front_door_shell(nil, declared_lifecycle: {lifecycle, nil})
        assert doc["slug"] == Templates.shell_slug(archetype)
      end
    end

    test "intake's archetype beats the declared time shape" do
      # A dated event that intake read as a trip: `from_lifecycle("dated")`
      # says gathering, and intake is the one that read the request.
      doc = AI.front_door_shell(%{archetype: "trip"}, declared_lifecycle: {"dated", nil})
      assert doc["slug"] == Templates.shell_slug("trip")
    end

    test "the kill switch shuts it" do
      Application.put_env(:autogenesis, :shell_front_door, false)
      assert AI.front_door_shell(%{archetype: "gathering"}, []) == nil
    end

    test "no shell, no compose" do
      # `log` is the one shape with no shell - it went with `ongoing`.
      refute Templates.shell_for("log")
      assert AI.front_door_shell(%{archetype: "log"}, []) == nil
      assert AI.front_door_shell(%{archetype: "not_a_shape"}, []) == nil
      assert AI.front_door_shell(nil, []) == nil
      assert AI.front_door_shell(nil, declared_lifecycle: {"nonsense", nil}) == nil
    end

    test "an audience SURFACE generates, it does not compose" do
      # A forked guest view is not the event: it has its own tree and a shell
      # would overwrite the surface with the platform's generic page.
      assert AI.front_door_shell(%{archetype: "gathering"}, audience: "external") == nil
      assert is_map(AI.front_door_shell(%{archetype: "gathering"}, audience: "internal"))
    end
  end
end
