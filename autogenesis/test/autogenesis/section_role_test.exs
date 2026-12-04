defmodule Autogenesis.SectionRoleTest do
  use ExUnit.Case, async: true

  alias Autogenesis.SectionRole, as: SR

  defp sec(nid, props, kids),
    do: Map.merge(%{"type" => "Section", "nid" => nid, "children" => kids}, props)

  defp comp(type), do: %{"type" => type}

  defp page(kids), do: %{"screens" => %{"home" => %{"type" => "Page", "children" => kids}}}

  describe "declaration" do
    test "a declared role wins over what the section contains" do
      assert SR.classify(page([sec("s1", %{"role" => "food"}, [comp("Map")])])) == %{"s1" => "food"}
    end

    test "a role outside the vocabulary reads exactly like no role at all" do
      # Deliberate: there is no validator lane for this (same as `phase`), so
      # an unknown string must degrade to inference rather than to silence.
      assert SR.classify(page([sec("s1", %{"role" => "vibes"}, [comp("Map")])])) == %{"s1" => "location"}
    end

    test "the style sheet and the reader cannot list different roles" do
      assert Autogenesis.Builds.Draft.style_props() |> Enum.member?("role")
      assert length(SR.roles()) == 9
      assert Enum.all?(SR.roles(), &is_binary(SR.label(&1)))
    end
  end

  describe "inference (back-compat for pages built before any of this)" do
    test "a unique component match resolves" do
      for {type, role} <- [
            {"Map", "location"},
            {"Agenda", "schedule"},
            {"PayButton", "money"},
            {"Rsvp", "people"},
            {"PhotoGallery", "memories"},
            {"QABox", "updates"}
          ] do
        assert SR.classify(page([sec("s1", %{}, [comp(type)])])) == %{"s1" => role},
               "#{type} should infer #{role}"
      end
    end

    test "a section about two things is about neither" do
      # The whole discipline: a confident wrong answer is worse than silence,
      # because the manager now believes it.
      assert SR.classify(page([sec("s1", %{}, [comp("Map"), comp("Rsvp")])])) == %{}
    end

    test "the bring list is found through the claims pointer, not a component type" do
      # A REAL pointer: `Claims.spec/1` returns nil unless exactly one of
      # `holder` / `via` is declared, so a bare source is not a bring list and
      # must not read as one.
      ast =
        page([sec("s1", %{}, [%{"type" => "List", "data_source" => "kit"}])])
        |> Map.put("claims", %{"source" => "kit", "item" => "item", "holder" => "claimed_by"})

      assert SR.classify(ast) == %{"s1" => "stuff"}
    end

    test "a claims pointer that declares neither holder nor via is not a bring list" do
      ast =
        page([sec("s1", %{}, [%{"type" => "List", "data_source" => "kit"}])])
        |> Map.put("claims", %{"source" => "kit"})

      assert SR.classify(ast) == %{}
    end

    test "claims plus an RSVP in one section is ambiguous too" do
      ast =
        page([sec("s1", %{}, [%{"type" => "List", "data_source" => "kit"}, comp("Rsvp")])])
        |> Map.put("claims", %{"source" => "kit", "item" => "item", "holder" => "claimed_by"})

      assert SR.classify(ast) == %{}
    end

    test "transport and food are declared or they are nothing" do
      # Nothing in the component vocabulary means "this is about getting
      # there", and there is deliberately no inference from a section title.
      assert SR.classify(page([sec("s1", %{"title" => "Getting there"}, [comp("Text")])])) == %{}
      assert SR.classify(page([sec("s1", %{"title" => "The menu"}, [comp("Text")])])) == %{}
    end

    test "a role component nested inside the section still counts" do
      ast = page([sec("s1", %{}, [%{"type" => "Card", "children" => [comp("PhotoGallery")]}])])
      assert SR.classify(ast) == %{"s1" => "memories"}
    end
  end

  describe "the walk" do
    test "a section with no nid cannot be addressed, so it is not classified" do
      assert SR.classify(page([%{"type" => "Section", "children" => [comp("Map")]}])) == %{}
    end

    test "every screen contributes" do
      ast = %{
        "screens" => %{
          "home" => %{"children" => [sec("s1", %{}, [comp("Rsvp")])]},
          "manage" => %{"children" => [sec("s2", %{}, [comp("Map")])]}
        }
      }

      assert SR.classify(ast) == %{"s1" => "people", "s2" => "location"}
      assert SR.roles_in(ast) == MapSet.new(["people", "location"])
      assert SR.has?(ast, "location")
      refute SR.has?(ast, "memories")
    end

    test "two sections may hold the same role, and that is normal" do
      # bake-sale's "Your bag" and "Your orders" are both `money` today.
      # Anything keyed per-section must key on the nid: keying on the role
      # would make one of them unreachable.
      ast =
        page([
          sec("s1", %{"role" => "money"}, [comp("Text")]),
          sec("s2", %{"role" => "money"}, [comp("Text")])
        ])

      assert SR.classify(ast) == %{"s1" => "money", "s2" => "money"}
    end

    test "page chrome never carries a role, and never infers one from what it holds" do
      # Two rules in one case. The nested Section is not top-level, so its
      # declared role does nothing — tabs are already navigation. And the
      # TabView itself must not infer `location` from the Map inside it,
      # which is what bake-sale's manage screen would have done.
      ast =
        page([
          %{
            "type" => "TabView",
            "nid" => "tabs",
            "children" => [sec("inner", %{"role" => "location"}, [comp("Map")])]
          }
        ])

      assert SR.classify(ast) == %{}
    end

    test "a declared role on chrome is ignored too" do
      ast = page([%{"type" => "PageHeader", "nid" => "h", "role" => "people"}])
      assert SR.classify(ast) == %{}
    end

    test "garbage in, empty map out" do
      assert SR.classify("nope") == %{}
      assert SR.classify(%{}) == %{}
    end
  end

  describe "the projection the client reads" do
    test "section_roles rides the same call as the page" do
      ast = page([sec("s1", %{"role" => "location"}, [comp("Text")])])
      build = %{raw_code: Jason.encode!(ast), lifecycle: "dated"}
      projection = Autogenesis.PagePhase.project(build)

      assert projection.section_roles == %{"s1" => "location"}
      assert projection.page in ~w(before after)
    end
  end
end
