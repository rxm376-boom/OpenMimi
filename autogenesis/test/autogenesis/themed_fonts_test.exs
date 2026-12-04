defmodule Autogenesis.ThemedFontsTest do
  @moduledoc """
  LLM-CALLS-PLAN E – THEMED FONTS (owner, Sep 26 2026).

    * the page has TWO fonts, a heading font and a body font, each overriding
      its half of `theme.font`;
    * the words pass picks them for every event – any font it thinks fits,
      no menu – and, rarely, a font for one piece of text it writes;
    * a name that is not a real font is the one it nearly was, or a real font
      of the kind the model said, the same one every time for the event; a
      body font is always a readable one;
    * a host's typed name must be real – no invented font gets stored;
    * every block that shows text takes a font; the model is held to two
      beyond the page's, the host is not;
    * a block added later brings no new font;
    * a whole-page font clears the two halves.

  Not async: the model stand-in is application env.
  """
  use ExUnit.Case

  alias Autogenesis.{ComponentReference, CopyPass, Fonts, Templates}
  alias Autogenesis.ThemeTokenValidator, as: V
  alias Autogenesis.Workers.AdditionRunner

  # ── the real list ─────────────────────────────────────────────────────────

  describe "the real fonts" do
    test "a real name comes back in the loader's spelling; a near miss is the font it meant" do
      assert Fonts.real("playfair display") == "Playfair Display"
      assert Fonts.real("Rye") == "Rye"
      assert Fonts.closest("Roboto Slab Bold") == "Roboto Slab"
      assert Fonts.closest("Cinzel Decor") == "Cinzel Decorative"
      assert Fonts.real("Hogwarts Magic") == nil
      assert Fonts.closest("Hogwarts Magic") == nil
      assert Fonts.closest("Pla") == nil
    end

    # Walk, Journey 35: Google folded "Big Shoulders Display" and its cuts into
    # "Big Shoulders"; the app's font package keeps the old names and its
    # picker offers them, so a host's pick was dropped here without a word.
    test "a family Google renamed is still the app's font under the name the picker offers" do
      for name <- ["Big Shoulders Display", "Big Shoulders Stencil Display", "Big Shoulders Text"] do
        assert Fonts.real(name) == name
        assert V.sanitize_theme(%{"heading_font" => name}) == %{"heading_font" => name}
      end

      assert Fonts.kind_of("Big Shoulders Stencil Display") == "display"
    end

    # The review of Journey 35: the walk's cut slotted renamed families in
    # beside their base ("Open Sans Condensed" third), and the fallback pool is
    # the top 30 of a kind BY POSITION – 28 of 30 sans picks moved, and
    # "Noto Sans Phags Pa" became a face a model's unknown font could land on.
    test "a renamed family never becomes a fallback face" do
      renamed = ["Big Shoulders Display", "Open Sans Condensed", "Montserrat Subrayada", "Noto Sans Phags Pa", "Saira Stencil One"]

      for k <- Fonts.kinds(), seed <- 1..400 do
        refute Fonts.fallback(k, seed) in renamed
      end

      assert "Mulish" == Fonts.real("Mulish")
      assert Enum.any?(1..400, &(Fonts.fallback("sans-serif", &1) == "Mulish"))
    end

    test "every font on the list has a kind, and the list is the app's own size" do
      assert length(Fonts.all()) > 1_500
      assert Enum.all?(Fonts.all(), fn {_f, k} -> k in Fonts.kinds() end)
      assert Fonts.kind_of("Creepster") == "display"
      assert Fonts.kind_of("Lora") == "serif"
    end

    test "a made-up name becomes a real font of the kind meant – the same one for the same event" do
      {a, "fallback"} = Fonts.resolve("Hogwarts Magic", "display", "reunion|p")
      assert Fonts.kind_of(a) == "display"
      assert Fonts.resolve("Hogwarts Magic", "display", "reunion|p") == {a, "fallback"}
      assert {b, "fallback"} = Fonts.resolve("Wizardly Script", "script", "x")
      assert Fonts.kind_of(b) == "handwriting"
    end

    test "a body font is always readable: another kind is replaced by a sans-serif or a serif" do
      assert {f, "fallback"} = Fonts.resolve("Creepster", "display", "x", allowed: Fonts.body_kinds())
      assert Fonts.kind_of(f) in Fonts.body_kinds()
      assert Fonts.resolve("Lora", "serif", "x", allowed: Fonts.body_kinds()) == {"Lora", "exact"}
    end
  end

  # ── the two page fonts, and the doors ─────────────────────────────────────

  describe "the page's two fonts" do
    test "repair keeps a real one in its spelling and drops one that is not a font" do
      theme = V.repair(%{"theme" => %{"heading_font" => "rye", "body_font" => "Nope Font Pro", "font" => "Hogwarts Magic"}})["theme"]
      assert theme["heading_font"] == "Rye"
      refute Map.has_key?(theme, "body_font")
      # The page font takes the default for a name that is no font, as for any typo.
      assert theme["font"] == "geometric"
    end

    test "the host's door: a real name is stored, an invented one is not" do
      assert V.family_value("dancing script") == "Dancing Script"
      assert V.family_value("editorial") == "editorial"
      assert V.family_value("Hogwarts Magic") == nil
      assert V.sanitize_theme(%{"heading_font" => "Rye", "body_font" => "Made Up Face"}) == %{"heading_font" => "Rye"}
      # "" clears a half on the host's door.
      assert V.sanitize_theme(%{"heading_font" => ""}) == %{"heading_font" => ""}
    end

    test "choosing the whole-page font clears the two halves; a half chosen with it stays" do
      assert V.reset_page_fonts(%{"font" => "playful"}) == %{"font" => "playful", "heading_font" => "", "body_font" => ""}
      assert V.reset_page_fonts(%{"font" => "playful", "heading_font" => "Rye"}) == %{"font" => "playful", "heading_font" => "Rye", "body_font" => ""}
      assert V.reset_page_fonts(%{"accent" => "#112233"}) == %{"accent" => "#112233"}
    end

    test "a preset look keeps the model's two fonts on top of it" do
      ast = Autogenesis.Vibes.expand_ast(%{"vibe" => "clean-slate", "theme" => %{"heading_font" => "Rye", "body_font" => "Lora", "accent" => "#FF0000"}})
      assert ast["theme"]["heading_font"] == "Rye"
      assert ast["theme"]["body_font"] == "Lora"
      refute ast["theme"]["accent"] == "#FF0000"
    end
  end

  # ── the host's own look beats the model's fonts ───────────────────────────

  describe "a host's look for new events" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "fonts-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      {:ok, build} = Autogenesis.Sandbox.create_build(%{prompt: "p", owner_id: owner.id, title: "Hoedown"})
      %{build: build}
    end

    # The words pass picks fonts; the host's saved look lands over the page
    # after it, and its font – the look's pairing – is what the page wears.
    # A look saved before the two fonts existed (no heading or body key at
    # all) behaves the same as one saved after.
    for {name, look} <- [
          {"saved before the two fonts existed", %{"font" => "classic", "accent" => "#112233"}},
          {"saved after", %{"font" => "classic", "accent" => "#112233", "heading_font" => "", "body_font" => ""}}
        ] do
      test "wins over the words pass's fonts – #{name}", %{build: build} do
        {:ok, _} = Autogenesis.DeclaredTheme.declare(build.id, unquote(Macro.escape(look)))
        picked = Jason.encode!(%{"theme" => %{"font" => "geometric", "heading_font" => "Rye", "body_font" => "Lora"}})
        theme = build.id |> Autogenesis.DeclaredTheme.apply_generated(picked) |> Jason.decode!() |> Map.get("theme")

        assert theme["font"] == "classic"
        assert theme["heading_font"] == ""
        assert theme["body_font"] == ""
      end
    end
  end

  # ── a font on any block ───────────────────────────────────────────────────

  describe "a font on any block that shows text" do
    defp page(children), do: %{"screens" => %{"home" => %{"type" => "Page", "children" => children}}}
    defp fonts_of(ast), do: ast |> get_in(["screens", "home", "children"]) |> Enum.map(&Map.get(&1, "font"))

    test "every block but the ones that show no text" do
      assert ComponentReference.font_block?("StatCard")
      assert ComponentReference.font_block?("Section")
      assert ComponentReference.font_block?("Button")
      refute ComponentReference.font_block?("Divider")
      refute ComponentReference.font_block?("Image")
      assert Enum.all?(ComponentReference.no_font_blocks(), &(&1 in ComponentReference.component_names()))
    end

    test "the model is held to two fonts across its blocks, counted over every kind of block" do
      ast =
        V.repair(
          page([
            %{"type" => "StatCard", "label" => "a", "font" => "Rye"},
            %{"type" => "Button", "label" => "b", "font" => "lobster"},
            %{"type" => "Section", "title" => "c", "children" => [], "font" => "Creepster"}
          ])
        )

      assert fonts_of(ast) == ["Rye", "Lobster", nil]
    end

    test "the prompt teaches it once, as a prop every text block shares, and the page's two fonts" do
      assert ComponentReference.reference_block() =~ ~s("font": "<any Google font>")
      doctrine = Autogenesis.AI.__prompt_catalog__(:generate)
      assert doctrine =~ "THE PAGE'S TWO FONTS"
      assert doctrine =~ "heading_font"
      assert doctrine =~ "body_font"
    end
  end

  # ── the words pass ────────────────────────────────────────────────────────

  describe "the words pass picks the fonts" do
    defp shell do
      doc = Templates.shell_for("gathering")
      {Templates.materialize_ast(doc["ast"]), doc}
    end

    defp with_model(answer, fun) do
      Application.put_env(:autogenesis, :tool_call_fixture, fn "page_copy", _system, _user -> {:ok, answer, %{}} end)

      try do
        fun.()
      after
        Application.delete_env(:autogenesis, :tool_call_fixture)
      end
    end

    test "the heading and body fonts land on the page, checked, with the words" do
      {ast, doc} = shell()

      out =
        with_model(
          %{"copy" => %{}, "fonts" => %{"heading" => %{"family" => "rye", "kind" => "display"}, "body" => %{"family" => "Source Sans 3", "kind" => "sans-serif"}}},
          fn -> CopyPass.rewrite(ast, doc, %{title: "Hoedown", prompt: "a western night"}) end
        )

      assert out["theme"]["heading_font"] == "Rye"
      assert out["theme"]["body_font"] == "Source Sans 3"
      assert [%{"slot" => "heading", "how" => "exact"}, %{"slot" => "body"}] = Process.delete(:copy_pass_fonts)
    end

    test "a made-up heading becomes a real one of its kind; a display body becomes a readable one" do
      {ast, _doc} = shell()

      {out, picks} =
        CopyPass.apply_fonts(
          ast,
          %{"heading" => %{"family" => "Hogwarts Magic", "kind" => "display"}, "body" => %{"family" => "Creepster", "kind" => "display"}},
          "seed"
        )

      assert Fonts.kind_of(out["theme"]["heading_font"]) == "display"
      assert Fonts.kind_of(out["theme"]["body_font"]) in Fonts.body_kinds()
      assert Enum.map(picks, & &1["how"]) == ["fallback", "fallback"]
    end

    test "a font for one piece of text goes on the block that shows it – two at most" do
      {ast, _doc} = shell()
      [c1, c2, c3 | _] = ast["state"] |> Map.keys() |> Enum.filter(&String.match?(&1, ~r/^_c\d+$/)) |> Enum.sort_by(&String.to_integer(String.trim_leading(&1, "_c")))

      {out, picks} =
        CopyPass.apply_fonts(
          ast,
          %{
            "text" => %{
              c1 => %{"family" => "Bebas Neue", "kind" => "display"},
              c2 => %{"family" => "Pacifico", "kind" => "handwriting"},
              c3 => %{"family" => "Monoton", "kind" => "display"}
            }
          },
          "seed"
        )

      placed = picks |> Enum.filter(&(&1["slot"] == "text")) |> Enum.map(& &1["family"]) |> Enum.uniq()
      assert length(placed) <= 2
      json = Jason.encode!(out)
      for f <- placed, do: assert(json =~ ~s("font":"#{f}"))
      refute json =~ "Monoton"
    end

    test "it picks the page's look from the presets, with the fonts on top – the host still wins after" do
      {ast, doc} = shell()
      refute ast["theme"] == Autogenesis.Vibes.expand("coastal-air")
      me = self()

      Application.put_env(:autogenesis, :tool_call_fixture, fn "page_copy", system, _user ->
        send(me, {:system, system})
        {:ok, %{"copy" => %{}, "look" => "coastal-air", "fonts" => %{"heading" => %{"family" => "Rye", "kind" => "display"}}}, %{}}
      end)

      out =
        try do
          CopyPass.rewrite(ast, doc, %{title: "Beach cleanup", prompt: "a beach cleanup"})
        after
          Application.delete_env(:autogenesis, :tool_call_fixture)
        end

      preset = Autogenesis.Vibes.expand("coastal-air")
      shell_fonts = Map.take(ast["theme"], ["body_font"])
      assert Map.delete(out["theme"], "heading_font") == Map.merge(preset, shell_fonts)
      assert out["theme"]["heading_font"] == "Rye"
      assert Process.delete(:copy_pass_look) == "coastal-air"
      Process.delete(:copy_pass_fonts)

      # The model is shown the presets by name.
      assert_received {:system, system}
      assert system =~ "THE PAGE'S LOOK"
      assert system =~ ~s("coastal-air")
    end

    test "a look that is no preset goes to the nearest one; none keeps the shell's look" do
      {ast, _doc} = shell()
      assert {_, "coastal-air"} = CopyPass.apply_look(ast, "Coastal Air")
      assert CopyPass.apply_look(ast, nil) == {ast, nil}
      assert CopyPass.apply_look(ast, "") == {ast, nil}
    end

    test "no fonts in the answer leaves the shell's fonts alone" do
      {ast, _doc} = shell()
      assert CopyPass.apply_fonts(ast, %{}, "seed") == {ast, []}
    end
  end

  # ── the gallery ───────────────────────────────────────────────────────────

  describe "the gallery templates" do
    test "every template but the starting pages has its own pair – real, and a readable body" do
      for t <- Templates.corpus(), not String.starts_with?(t["slug"], "shell-") do
        assert %{"heading_font" => h, "body_font" => b} = get_in(t, ["ast", "theme"]), t["slug"]
        assert Fonts.real(h) == h, "#{t["slug"]}: #{h}"
        assert Fonts.real(b) == b, "#{t["slug"]}: #{b}"
        assert Fonts.kind_of(b) in Fonts.body_kinds(), "#{t["slug"]}: body #{b}"
      end
    end

    test "a copy of one wears its named look with its own pair on top" do
      t = Templates.get_by_slug("potluck")
      theme = Templates.materialize_ast(t["ast"])["theme"]
      assert Map.drop(theme, ["heading_font", "body_font"]) == Autogenesis.Vibes.expand(t["ast"]["vibe"])
      assert theme["heading_font"] == "Shrikhand"
      assert theme["body_font"] == "Nunito"
    end
  end

  # ── a block added later ───────────────────────────────────────────────────

  describe "a block added later" do
    test "keeps a font the page already shows and loses one it would bring" do
      raw = Jason.encode!(%{"theme" => %{"heading_font" => "Rye"}, "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Heading", "content" => "x", "font" => "Lobster"}]}}})
      fragment = %{"node" => %{"type" => "Section", "children" => [%{"type" => "Heading", "content" => "a", "font" => "rye"}, %{"type" => "StatCard", "label" => "b", "font" => "Creepster"}, %{"type" => "Button", "label" => "c", "font" => "Lobster"}]}}

      out = AdditionRunner.page_fonts_only(fragment, %{raw_code: raw})
      [h, s, b] = out["node"]["children"]
      assert h["font"] == "Rye"
      refute Map.has_key?(s, "font")
      assert b["font"] == "Lobster"
    end
  end
end
