defmodule Autogenesis.ShellsTest do
  @moduledoc """
  ONE-PASS N4 — the archetype shells.

  A shell is the page a NEW event of its shape starts as. `validate_templates.exs`
  already runs the full ValidatorSuite over every template file, so correctness
  is covered there; what it deliberately does NOT do is check a shell against
  its own archetype, because that forcing function is scoped to ROUTABLE
  exemplars and a shell is unroutable on purpose.

  So it is checked here, using the same public readers `Shape.missing?/3` uses,
  which is what keeps this from being a laxer mirror of the real rule:
  `Claims.declared?`, `Agenda.spec`, `Epochs.declared` and component presence.

  Also pinned: that a shell can never leak into the gallery or onto a prompt.
  Those are the two ways a generic page does damage — a card nobody wants to
  pick, and an exemplar that teaches generation to be generic.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, Claims, Templates}

  defp shells, do: Templates.shell_slugs()

  defp ast_of(slug) do
    Templates.get_by_slug(slug) |> Map.fetch!("ast")
  end

  defp types(ast) do
    ast |> Autogenesis.AstRoots.roots() |> collect() |> Enum.uniq()
  end

  defp collect(%{"type" => t} = m) when is_binary(t),
    do: [t | Enum.flat_map(Map.values(m), &collect/1)]

  defp collect(%{} = m), do: Enum.flat_map(Map.values(m), &collect/1)
  defp collect(l) when is_list(l), do: Enum.flat_map(l, &collect/1)
  defp collect(_), do: []

  # The same readers Shape consults. Deliberately not a looser test of the
  # same thing: a lax stub here would green-light a shell the platform reads
  # as empty.
  defp satisfied?("claims", ast, _types), do: Claims.declared?(ast)
  defp satisfied?("agenda", ast, _types), do: Autogenesis.Agenda.spec(ast) != nil
  defp satisfied?("epochs", ast, _types), do: Autogenesis.Epochs.declared(ast) != nil

  defp satisfied?("pulse", ast, _types) do
    case Map.get(ast, "pulse") do
      s when is_binary(s) -> String.trim(s) != ""
      _ -> false
    end
  end

  defp satisfied?("role:" <> role, ast, _types), do: Autogenesis.SectionRole.has?(ast, role)
  defp satisfied?(type, _ast, types), do: type in types

  describe "the registry" do
    test "every registered shell is on disk and resolves by archetype" do
      refute shells() == %{}

      for {archetype, slug} <- shells() do
        assert Archetype.valid?(archetype), "#{archetype} is not an archetype"
        assert Templates.shell_slug(archetype) == slug
        assert is_map(Templates.shell_for(archetype)), "#{slug} is not on disk"

        assert Templates.get_by_slug(slug)["category"] == archetype,
               "#{slug} declares a category that is not the archetype it is the shell for"
      end
    end

    test "shell_slug/1 answers nil rather than raising for anything else" do
      assert Templates.shell_slug("log") == nil
      assert Templates.shell_slug("not_a_shape") == nil
      assert Templates.shell_slug(nil) == nil
      assert Templates.shell_for("log") == nil
    end

    test "no shell for log, which went with ongoing" do
      refute Map.has_key?(shells(), "log")
    end
  end

  describe "a shell cannot leak" do
    test "never in the gallery" do
      listed = Templates.list_summaries() |> Enum.map(& &1["slug"]) |> MapSet.new()

      for {_a, slug} <- shells() do
        refute MapSet.member?(listed, slug),
               "#{slug} is offered in the gallery - a shell is not an occasion anybody picks"
      end
    end

    test "never routable, so it can never ride a prompt as an exemplar" do
      for {_a, slug} <- shells() do
        refute slug in Templates.routable_slugs(),
               "#{slug} is routable - a deliberately GENERIC page is the last thing that should teach a generation"
      end
    end

    test "still reachable by slug, which is the whole contract" do
      for {_a, slug} <- shells() do
        assert is_map(Templates.get_by_slug(slug))
        assert is_map(Templates.materialize_ast(ast_of(slug)))
      end
    end
  end

  describe "a shell satisfies its own archetype" do
    test "every :always expectation is declared" do
      for {archetype, slug} <- shells() do
        ast = ast_of(slug)
        t = types(ast)

        for {key, :always} <- Archetype.expects(archetype) do
          assert satisfied?(key, ast, t),
                 "#{slug} is a #{archetype} and does not declare #{key}, " <>
                   "so the page the platform hands a new host is missing what its own shape expects"
        end
      end
    end
  end

  describe "generic but present (owner, Sep 15 2026)" do
    test "a shell's claimable list opens with rows, not empty" do
      for {_a, slug} <- shells() do
        ast = ast_of(slug)

        case Claims.spec(ast) do
          nil ->
            :ok

          %{source: source} ->
            rows = get_in(ast, ["state", source])

            assert is_list(rows) and rows != [],
                   "#{slug}'s claim list opens empty - the owner's call was generic BUT PRESENT"
        end
      end
    end

    test "participation opens empty, so nobody else's name is on it" do
      # The other half of the same rule, and the one SeedStrip enforces on the
      # clone: the SKELETON clones full, PARTICIPATION does not.
      for {_a, slug} <- shells() do
        ast = ast_of(slug)

        case Claims.spec(ast) do
          %{via: %{source: via_source}} when is_binary(via_source) ->
            assert get_in(ast, ["state", via_source]) == [],
                   "#{slug} ships claimed rows - a host would open it and delete strangers"

          _ ->
            :ok
        end
      end
    end
  end
end
