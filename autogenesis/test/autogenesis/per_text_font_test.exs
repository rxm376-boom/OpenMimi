defmodule Autogenesis.PerTextFontTest do
  @moduledoc """
  PER-TEXT FONTS (owner, Sep 20 2026) — the server half.

  Fonts are one of the few levers that make an event page feel like the host's
  rather than like ours, so the platform stopped capping them at ten. Two
  things had to be true at once, and they pull against each other:

    * a host can have ANY font, on the page or on one piece of text; and
    * a model cannot scatter a different face over every heading, because each
      distinct family is a download and a decode on every guest's device, and
      a page in five faces reads as an accident.

  The answer is a cap on DISTINCT FAMILIES rather than on the prop, repaired
  rather than refused — over the cap, the first families win and the rest of
  the props are dropped so those nodes inherit the page's own face.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ThemeTokenValidator, as: V

  defp text(content, font \\ nil) do
    base = %{"type" => "Text", "content" => content}
    if font, do: Map.put(base, "font", font), else: base
  end

  defp page(children, theme \\ %{}) do
    %{
      "theme" => theme,
      "screens" => %{"home" => %{"type" => "Page", "children" => children}}
    }
  end

  defp fonts_of(ast) do
    ast
    |> get_in(["screens", "home", "children"])
    |> Enum.map(&Map.get(&1, "font"))
  end

  describe "the theme's font is open; every other token is still closed" do
    test "a real family is kept, with its case and spacing" do
      assert V.repair(page([], %{"font" => "Dancing Script"}))["theme"]["font"] == "Dancing Script"
      assert V.repair(page([], %{"font" => "  Pacifico  "}))["theme"]["font"] == "Pacifico"
    end

    test "a pairing still beats a family name we curated" do
      # "fraunces" is a real family AND an editorial pairing. At theme level the
      # pairing is the better page: Fraunces headings over an IBM Plex body.
      assert V.repair(page([], %{"font" => "fraunces"}))["theme"]["font"] == "editorial"
      assert V.repair(page([], %{"font" => "serif"}))["theme"]["font"] == "editorial"
    end

    test "something that is not a family name at all still hits the default" do
      for junk <- ["<script>x", "", "   ", "a\"b", "font: 12px"] do
        assert V.repair(page([], %{"font" => junk}))["theme"]["font"] == "geometric",
               "#{inspect(junk)} should not have survived as a family"
      end
    end

    test "the other theme keys did NOT become open with it" do
      assert V.repair(page([], %{"surface" => "Dancing Script"}))["theme"]["surface"] == "slate"
      assert V.repair(page([], %{"radius" => "Pacifico"}))["theme"]["radius"] == "soft"
      assert V.repair(page([], %{"style" => "Lobster"}))["theme"]["style"] == "clean"
    end
  end

  describe "a font on one piece of text" do
    test "two families are within the cap and both survive" do
      ast = V.repair(page([text("a", "Pacifico"), text("b", "Lobster"), text("c")]))
      assert fonts_of(ast) == ["Pacifico", "Lobster", nil]
    end

    test "the same family on many nodes is ONE family, however many nodes" do
      # The cap counts fetches, not props. A page entirely in Pacifico is one
      # download and looks deliberate.
      ast = V.repair(page(Enum.map(1..30, &text("row #{&1}", "Pacifico"))))
      assert fonts_of(ast) |> Enum.uniq() == ["Pacifico"]
    end

    test "a third family is dropped, and the first two are the ones kept" do
      ast =
        V.repair(
          page([
            text("a", "Pacifico"),
            text("b", "Lobster"),
            text("c", "Caveat"),
            text("d", "Pacifico")
          ])
        )

      # Document order decides, so the page keeps the faces it opened with
      # rather than whichever the walk happened to reach last.
      assert fonts_of(ast) == ["Pacifico", "Lobster", nil, "Pacifico"]
    end

    test "a junk family is dropped even when the page is well under the cap" do
      ast = V.repair(page([text("a", "<script>"), text("b", "Pacifico")]))
      assert fonts_of(ast) == [nil, "Pacifico"]
    end

    test "a pairing token is free and never spends the cap" do
      ast =
        V.repair(
          page([
            text("a", "editorial"),
            text("b", "mono"),
            text("c", "playful"),
            text("d", "Pacifico"),
            text("e", "Lobster")
          ])
        )

      # All three pairings survive AND both real families do: the renderer
      # resolves a pairing to a face the page already loads, so it costs
      # nothing to fetch and nothing to the page's coherence.
      assert fonts_of(ast) == ["editorial", "mono", "playful", "Pacifico", "Lobster"]
    end

    # LLM-CALLS-PLAN E (Sep 26 2026): EVERY block that shows text takes a
    # font now – a Button's is its label's face – so a Button's font is
    # repaired like a Heading's. What is still left alone is a block that
    # shows no text (`ComponentReference.no_font_blocks/0`): the prop means
    # nothing there, and repair must not start deleting props it does not own.
    test "a block that shows text takes a font; one that shows none is left completely alone" do
      ast = V.repair(page([%{"type" => "Button", "label" => "Go", "font" => "playfair display"}]))
      assert fonts_of(ast) == ["Playfair Display"]

      ast = V.repair(page([%{"type" => "Button", "label" => "Go", "font" => "Whatever Sans"}]))
      assert fonts_of(ast) == [nil]

      ast = V.repair(page([%{"type" => "Divider", "font" => "Whatever Sans"}]))
      assert fonts_of(ast) == ["Whatever Sans"]
    end

    test "a page with no fonts at all comes back unchanged, byte for byte" do
      original = page([text("a"), text("b")], %{"font" => "editorial"})
      assert V.repair(original) == original
    end
  end

  describe "the two halves do not interfere" do
    test "the theme's family does not spend the node cap" do
      ast =
        V.repair(
          page(
            [text("a", "Pacifico"), text("b", "Lobster")],
            %{"font" => "Dancing Script"}
          )
        )

      assert ast["theme"]["font"] == "Dancing Script"
      assert fonts_of(ast) == ["Pacifico", "Lobster"]
    end

    test "repair is idempotent — running it twice changes nothing more" do
      once = V.repair(page([text("a", "Pacifico"), text("b", "Lobster"), text("c", "Caveat")]))
      assert V.repair(once) == once
    end
  end

  describe "the host's door writes the same prop as the model's" do
    alias Autogenesis.Builds.Draft

    defp restyle(ast, props) do
      {:ok, out} = Draft.apply_node_op(ast, "set_style", ["screens", "home", "children", 0], "Text", props)
      out
    end

    test "a host picking a font sets the prop the renderer already reads" do
      ast = page([text("a")])
      assert restyle(ast, %{"font" => "Dancing Script"}) |> fonts_of() == ["Dancing Script"]
    end

    test "clearing goes back to the page's font rather than to a named default" do
      # "" is the shared clear across every style prop, and inherit must be the
      # ABSENCE of the key — a node left saying "geometric" would stop
      # following the page the next time the host changes the theme.
      styled = restyle(page([text("a")]), %{"font" => "Pacifico"})
      cleared = restyle(styled, %{"font" => ""})

      assert fonts_of(cleared) == [nil]
      refute Map.has_key?(hd(get_in(cleared, ["screens", "home", "children"])), "font")
    end

    test "a host cannot smuggle something that is not a font through it" do
      for junk <- ["<script>x", "url(evil)", "a\"b", 42, %{"x" => 1}] do
        assert restyle(page([text("a")]), %{"font" => junk}) |> fonts_of() == [nil],
               "#{inspect(junk)} should not have been written"
      end
    end

    test "and the two doors admit exactly the same values" do
      # The host's test and the model's test are one function; this is what
      # says so out loud, so a change to either door has to keep them equal.
      for v <- ["Pacifico", "Dancing Script", "editorial", "MONO", "<script>", "", "  "] do
        host = restyle(page([text("a")]), %{"font" => v}) |> fonts_of() |> hd()
        model = Autogenesis.ThemeTokenValidator.family_value(v)
        assert host == model, "the doors disagree about #{inspect(v)}"
      end
    end
  end

  describe "validate/1 agrees with what repair produces" do
    test "a family repair kept does not then fail validation" do
      # These two disagreeing would bounce every page using a custom font to
      # fix_code — a loud version of the silent wrongness this module exists
      # to prevent.
      assert :ok = V.validate(V.repair(page([], %{"font" => "Dancing Script"})))
      assert :ok = V.validate(V.repair(page([text("a", "Pacifico")])))
    end

    test "and a junk family is reported rather than passed" do
      assert {:error, [msg]} = V.validate(page([], %{"font" => "<script>x"}))
      assert msg =~ "font family name"
    end
  end
end
