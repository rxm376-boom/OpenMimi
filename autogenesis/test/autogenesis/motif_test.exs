defmodule Autogenesis.MotifTest do
  use ExUnit.Case, async: true

  alias Autogenesis.Motif
  alias Autogenesis.Motif.{Frame, Generator, Palette, Validator}

  @ground ~s|<g><circle cx="20" cy="20" r="6" fill="accent" fill-opacity="0.5"/><rect width="8" height="8" fill="surface-alt"/></g>|
  @figure ~s|<g><defs><linearGradient id="a"><stop offset="0" stop-color="accent"/><stop offset="1" stop-color="surface"/></linearGradient></defs><path d="M0 0 L100 0 L100 100 Z" fill="url(#a)"/></g>|

  defp spec(overrides \\ %{}) do
    raw =
      Map.merge(
        %{
          "id" => "drifting-dots",
          "vibe" => "citrus-startup",
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 160, "h" => 160},
              "weight" => 0.9, "svg" => @ground},
            %{"role" => "figure", "kind" => "scale", "box" => %{"w" => 100, "h" => 100},
              "weight" => 1.0, "anchor" => "corner", "svg" => @figure}
          ]
        },
        overrides
      )

    {:ok, parsed} = Motif.parse(raw)
    parsed
  end

  # The composed layer opacity — the one on the <rect fill="url(#mp0)"> a tile
  # becomes, or on the <g> a scale layer becomes. NOT the fill-opacity inside
  # the artwork, which is the model's business and must survive untouched.
  defp layer_opacities(svg) do
    ~r/<(?:rect[^>]*fill="url\(#mp\d+\)"|g)[^>]*opacity="([0-9.]+)"/
    |> Regex.scan(svg)
    |> Enum.map(fn [_, v] -> elem(Float.parse(v), 0) end)
  end

  # How many copies of a tiled layer the compositor laid down.
  defp tile_copies(svg), do: length(String.split(svg, ~s|<g transform="translate(|)) - 1

  describe "Palette" do
    test "resolves every role and passes the accents through untouched" do
      p = Palette.resolve(%{"accent" => "#EA580C", "accent2" => "#FACC15", "mode" => "light", "surface" => "warm"})

      assert Enum.sort(Map.keys(p)) == Enum.sort(Palette.roles())
      assert p["accent"] == "#ea580c"
      assert p["accent2"] == "#facc15"
    end

    test "dark mode flips the ground tones and the ink" do
      light = Palette.resolve(%{"accent" => "#4F46E5", "surface" => "slate", "mode" => "light"})
      dark = Palette.resolve(%{"accent" => "#4F46E5", "surface" => "slate", "mode" => "dark"})

      refute light["surface"] == dark["surface"]
      assert light["ink"] == "#0B1220"
      assert dark["ink"] == "#F8FAFC"
    end

    test "the slate family keys its hue off the accent, as design_tokens does" do
      indigo = Palette.resolve(%{"accent" => "#4F46E5", "surface" => "slate"})
      orange = Palette.resolve(%{"accent" => "#EA580C", "surface" => "slate"})

      refute indigo["surface"] == orange["surface"]
    end

    test "a malformed theme still resolves — a motif never fails a render" do
      p = Palette.resolve(%{"accent" => "not a color", "mode" => nil})

      assert Enum.sort(Map.keys(p)) == Enum.sort(Palette.roles())
      assert String.starts_with?(p["accent"], "#")
    end
  end

  describe "Validator rejects" do
    # Each of these is a way model output could reach resvg or flutter_svg with
    # something the platform did not intend. None of them may pass.
    for {name, fragment} <- [
          {"script", ~s|<g><script>alert(1)</script></g>|},
          {"foreignObject", ~s|<g><foreignObject width="10" height="10"/></g>|},
          {"a text element", ~s|<g><text x="1" y="1">hi</text></g>|},
          {"an image element", ~s|<g><image href="http://x/y.png"/></g>|},
          {"a literal hex color", ~s|<g><rect width="4" height="4" fill="#ff0000"/></g>|},
          {"a named color", ~s|<g><rect width="4" height="4" fill="red"/></g>|},
          {"a style attribute", ~s|<g><rect width="4" height="4" style="fill:red"/></g>|},
          {"an event handler", ~s|<g><rect width="4" height="4" onload="x()" fill="accent"/></g>|},
          {"a remote href", ~s|<g><use href="https://evil/x#a"/></g>|},
          {"a remote url()", ~s|<g><rect width="4" height="4" fill="accent" clip-path="url(https://evil/#c)"/></g>|},
          {"a javascript: url", ~s|<g><use href="#a" clip-path="javascript:alert(1)"/></g>|},
          {"a comment", ~s|<g><!-- hi --><rect width="4" height="4" fill="accent"/></g>|},
          {"a doctype", ~s|<!DOCTYPE svg><g><rect width="4" height="4" fill="accent"/></g>|},
          {"an entity", ~s|<g><rect width="4" height="4" fill="accent"/>&xxe;</g>|},
          {"a numeric entity", ~s|<g><rect width="4" height="4" fill="accent"/>&#64;</g>|},
          {"a CDATA section", ~s|<g><![CDATA[x]]></g>|},
          {"text content", ~s|<g>hello<rect width="4" height="4" fill="accent"/></g>|},
          {"an unclosed element", ~s|<g><rect width="4" height="4" fill="accent">|},
          {"a mismatched close", ~s|<g><rect width="4" height="4" fill="accent"/></svg>|},
          {"a root that is not g", ~s|<svg><rect width="4" height="4" fill="accent"/></svg>|},
          {"content after the root", ~s|<g><rect width="4" height="4" fill="accent"/></g><g/>|},
          {"an unknown element", ~s|<g><blink fill="accent"/></g>|},
          {"an unknown attribute", ~s|<g><rect width="4" height="4" fill="accent" xlink:evil="1"/></g>|},
          {"unquoted attributes", ~s|<g><rect width=4 height="4" fill="accent"/></g>|},
          {"nothing at all", ""}
        ] do
      test name do
        assert {:error, _} = Validator.fragment(unquote(fragment))
      end
    end

    test "more elements than the cap" do
      big = "<g>" <> String.duplicate(~s|<rect width="1" height="1" fill="accent"/>|, 400) <> "</g>"
      assert {:error, _} = Validator.fragment(big)
    end

    test "more bytes than the cap" do
      assert {:error, _} = Validator.fragment("<g>" <> String.duplicate(" ", 13_000) <> "</g>")
    end

    test "anything that is not a string" do
      assert {:error, _} = Validator.fragment(42)
      assert {:error, _} = Validator.fragment(nil)
    end
  end

  describe "Validator accepts" do
    for {name, fragment} <- [
          {"a plain role-colored shape", ~s|<g><circle cx="8" cy="8" r="4" fill="accent"/></g>|},
          {"none, and a stroke", ~s|<g><rect width="4" height="4" fill="none" stroke="ink" stroke-width="0.5"/></g>|},
          {"every role", ~s|<g><rect width="4" height="4" fill="surface"/><rect width="2" height="2" fill="surface-alt"/><circle cx="1" cy="1" r="1" fill="accent2"/></g>|},
          {"a local gradient", ~s|<g><defs><linearGradient id="a"><stop offset="0" stop-color="accent"/></linearGradient></defs><rect width="9" height="9" fill="url(#a)"/></g>|},
          {"a transform and opacities", ~s|<g transform="rotate(45)"><path d="M0 0 L4 4" stroke="ink" stroke-opacity="0.3" fill="none"/></g>|},
          {"single-quoted attributes", ~s|<g><circle cx='2' cy='2' r='1' fill='accent'/></g>|},
          {"a local clip path", ~s|<g><defs><clipPath id="c"><rect width="4" height="4"/></clipPath></defs><rect width="9" height="9" fill="accent" clip-path="url(#c)"/></g>|}
        ] do
      test name do
        assert {:ok, _} = Validator.fragment(unquote(fragment))
      end
    end

    test "whitespace and newlines between tags" do
      assert {:ok, _} = Validator.fragment("<g>\n  <circle cx=\"2\" cy=\"2\" r=\"1\" fill=\"accent\"/>\n</g>")
    end
  end

  describe "parse" do
    test "keeps a well-formed spec and stamps the version" do
      s = spec()

      assert length(s["layers"]) == 2
      assert s["id"] == "drifting-dots"
      assert s["vibe"] == "citrus-startup"
      assert s["v"] == Motif.version()
    end

    test "a ground layer is required" do
      assert {:error, _} =
               Motif.parse(%{
                 "layers" => [
                   %{"role" => "figure", "kind" => "scale", "box" => %{"w" => 10, "h" => 10},
                     "weight" => 1, "svg" => @figure}
                 ]
               })
    end

    test "drops an invalid layer without losing the rest of the spec" do
      {:ok, s} =
        Motif.parse(%{
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 16, "h" => 16},
              "weight" => 1, "svg" => @ground},
            %{"role" => "figure", "kind" => "scale", "box" => %{"w" => 10, "h" => 10},
              "weight" => 1, "svg" => "<g><text>x</text></g>"}
          ]
        })

      assert length(s["layers"]) == 1
      assert hd(s["layers"])["role"] == "ground"
    end

    test "one layer per role" do
      layer = %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 16, "h" => 16},
                "weight" => 1, "svg" => @ground}

      {:ok, s} = Motif.parse(%{"layers" => [layer, layer]})
      assert length(s["layers"]) == 1
    end

    test "an out-of-range box is not a motif" do
      assert {:error, _} =
               Motif.parse(%{
                 "layers" => [
                   %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 99_999, "h" => 1},
                     "weight" => 1, "svg" => @ground}
                 ]
               })
    end

    test "garbage in, error out" do
      assert {:error, _} = Motif.parse("not a spec")
      assert {:error, _} = Motif.parse(%{"layers" => "nope"})
    end
  end

  describe "composition" do
    test "the background carries the ground alone — a figure would fight the text" do
      bg = Motif.svg_for(spec(), :background, 1200, 1200)

      refute bg =~ "linearGradient"
      assert tile_copies(bg) > 1
    end

    # THE BUG THIS PINS: a tile shipped as an SVG `<pattern>`, which flutter_svg
    # does not implement — so the rect referencing it resolved to a paint server
    # that was not there and took the WHOLE document down. Every surface carries
    # the ground, so nothing painted anywhere in the app, while every
    # server-rendered card (resvg, which does implement pattern) looked perfect.
    test "a tile is drawn as repeats, with nothing to resolve" do
      bg = Motif.svg_for(spec(), :background, 1200, 1200)

      refute bg =~ "<pattern"
      refute bg =~ "url(#mp"
      assert bg =~ ~s|<g transform="translate(|
    end

    test "the grid is capped, so the markup does not grow with the surface" do
      small = tile_copies(Motif.svg_for(spec(), :background, 800, 800))
      huge = tile_copies(Motif.svg_for(spec(), :background, 6000, 6000))

      assert small > 0
      assert huge <= 64
      assert byte_size(Motif.svg_for(spec(), :background, 6000, 6000)) < 40_000
    end

    # A gradient inside a TILE is defined once per copy, and duplicate ids in one
    # document is the collision namespace_ids/2 exists to prevent — so a repeated
    # fragment carrying one is re-namespaced per copy.
    test "an id inside a tile stays unique once the tile repeats" do
      tiled =
        spec(%{
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 300, "h" => 300},
              "weight" => 0.9, "svg" => @figure}
          ]
        })

      svg = Motif.svg_for(tiled, :background, 1200, 1200)
      ids = Regex.scan(~r/id="([^"]+)"/, svg) |> Enum.map(&Enum.at(&1, 1))
      refs = Regex.scan(~r/url\(#([^)]+)\)/, svg) |> Enum.map(&Enum.at(&1, 1))

      assert length(ids) > 1
      assert ids == Enum.uniq(ids)
      assert Enum.all?(refs, &(&1 in ids))
    end

    test "the hero and the card carry both layers" do
      assert Motif.svg_for(spec(), :hero, 1200, 360) =~ "linearGradient"
      assert Motif.svg_for(spec(), :card, 1200, 630) =~ "linearGradient"
    end

    test "loudness is the platform's call: each surface clamps the model's weight" do
      s = spec()

      assert layer_opacities(Motif.svg_for(s, :background, 1200, 1200)) == [0.1]
      assert layer_opacities(Motif.svg_for(s, :hero, 1200, 360)) == [0.4, 0.75]
      # The card is the one surface that lets the motif be as loud as it asked.
      assert layer_opacities(Motif.svg_for(s, :card, 1200, 630)) == [0.9, 1.0]
    end

    test "opacity inside the artwork is the model's, and survives untouched" do
      assert Motif.svg_for(spec(), :background, 100, 100) =~ ~s|fill-opacity="0.5"|
    end

    test "ids are namespaced per layer, references follow, and no bare id is left" do
      hero = Motif.svg_for(spec(), :hero, 1200, 360)

      assert hero =~ ~s|id="m1_a"|
      assert hero =~ "url(#m1_a)"
      refute hero =~ ~s|id="a"|
    end

    test "an absent motif composes to nil rather than to an error" do
      assert is_nil(Motif.svg_for(nil, :card, 100, 100))
      assert is_nil(Motif.svg_for(%{"layers" => []}, :card, 100, 100))
    end

    test "body_for is svg_for without the root, and the two agree" do
      body = Motif.body_for(spec(), :card, 1200, 630)
      doc = Motif.svg_for(spec(), :card, 1200, 630)

      refute body =~ "<svg"
      assert String.contains?(doc, body)
      assert String.starts_with?(doc, "<svg xmlns=")
      assert String.ends_with?(doc, "</svg>")
    end
  end

  describe "paint" do
    test "no role name survives, and surface does not eat surface-alt" do
      palette = Palette.resolve(%{"accent" => "#EA580C", "accent2" => "#FACC15",
                                  "mode" => "light", "surface" => "warm"})

      painted = Motif.paint(Motif.svg_for(spec(), :card, 1200, 630), palette)

      refute painted =~ ~r/(fill|stroke|stop-color)="(accent2?|surface(-alt)?|ink)"/
      assert painted =~ "#ea580c"
      assert painted =~ palette["surface-alt"]
      # The gradient reference is a paint server, not a color — leave it alone.
      assert painted =~ "url(#m1_a)"
    end

    test "the same motif paints differently in dark mode, with no regeneration" do
      s = spec()
      theme = %{"accent" => "#4F46E5", "accent2" => "#06B6D4", "surface" => "slate"}

      light = Motif.render(s, Map.put(theme, "mode", "light"), :background, 400, 400)
      dark = Motif.render(s, Map.put(theme, "mode", "dark"), :background, 400, 400)

      refute light == dark
    end

    test "nil in, nil out" do
      assert is_nil(Motif.paint(nil, %{}))
    end
  end

  describe "the motif's own palette" do
    @rainbow ~s|<g><rect width="10" height="60" fill="p1"/><rect x="10" width="10" height="60" fill="p2"/><rect x="20" width="10" height="60" fill="p3"/></g>|

    defp rainbow_spec(extra \\ %{}) do
      {:ok, s} =
        Motif.parse(
          Map.merge(
            %{
              "id" => "pride",
              "palette" => %{"p1" => "#E40303", "p2" => "#FF8C00", "p3" => "#FFED00"},
              "layers" => [
                %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 30, "h" => 60},
                  "weight" => 1, "svg" => @rainbow}
              ]
            },
            extra
          )
        )

      s
    end

    test "slots are a legal color, so artwork the theme cannot express is possible" do
      assert {:ok, _} = Validator.fragment(@rainbow)
    end

    test "a declared palette is kept and normalized" do
      assert rainbow_spec()["palette"] == %{"p1" => "#e40303", "p2" => "#ff8c00", "p3" => "#ffed00"}
    end

    test "a slot the spec never declared takes the layer down with it" do
      # Otherwise "p4" survives substitution as a literal word in a fill
      # attribute, and every renderer draws that black.
      assert {:error, _} =
               Motif.parse(%{
                 "palette" => %{"p1" => "#E40303"},
                 "layers" => [
                   %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 30, "h" => 60},
                     "weight" => 1, "svg" => ~s|<g><rect width="4" height="4" fill="p4"/></g>|}
                 ]
               })
    end

    test "a malformed color is dropped from the palette, not stored" do
      {:ok, s} =
        Motif.parse(%{
          "palette" => %{"p1" => "#E40303", "p2" => "chartreuse", "p9" => "#000000"},
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 10, "h" => 10},
              "weight" => 1, "svg" => ~s|<g><rect width="4" height="4" fill="p1"/></g>|}
          ]
        })

      assert s["palette"] == %{"p1" => "#e40303"}
    end

    test "slot colors are painted, and do NOT follow a theme swap" do
      s = rainbow_spec()

      indigo = Motif.render(s, %{"accent" => "#4F46E5", "surface" => "slate", "mode" => "light"}, :card, 100, 100)
      citrus = Motif.render(s, %{"accent" => "#EA580C", "surface" => "warm", "mode" => "light"}, :card, 100, 100)

      # The point of a slot: a host who asked for a rainbow still has one.
      for hex <- ["#e40303", "#ff8c00", "#ffed00"] do
        assert indigo =~ hex
        assert citrus =~ hex
      end
    end

    test "palette_dark is used only in dark mode, and only when it exists" do
      s = rainbow_spec(%{"palette_dark" => %{"p1" => "#111111"}})

      light = Motif.render(s, %{"accent" => "#4F46E5", "mode" => "light"}, :card, 100, 100)
      dark = Motif.render(s, %{"accent" => "#4F46E5", "mode" => "dark"}, :card, 100, 100)

      assert light =~ "#e40303"
      assert dark =~ "#111111"
      refute dark =~ "#e40303"
    end

    test "a slot can never shadow a role" do
      s =
        rainbow_spec(%{
          "palette" => %{
            "p1" => "#E40303",
            "p2" => "#FF8C00",
            "p3" => "#FFED00",
            "accent" => "#000000"
          }
        })

      # "accent" is not a slot name, so it never entered the palette at all —
      # a motif does not get to redefine what the platform's roles mean.
      refute Map.has_key?(s["palette"], "accent")
      assert Motif.render(s, %{"accent" => "#EA580C"}, :card, 100, 100) =~ "#e40303"
    end

    test "no palette is the ordinary case and changes nothing" do
      {:ok, s} =
        Motif.parse(%{
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 10, "h" => 10},
              "weight" => 1, "svg" => ~s|<g><rect width="4" height="4" fill="accent"/></g>|}
          ]
        })

      assert s["palette"] == %{}
      assert Motif.render(s, %{"accent" => "#EA580C"}, :card, 100, 100) =~ "#ea580c"
    end
  end

  describe "the card frame" do
    test "an event that asks for nothing gets the panel it always had" do
      assert Frame.default()["panel"] == "card"
    end

    test "the three variants are the whole vocabulary" do
      assert Enum.sort(Frame.panels()) == ["band", "card", "none"]
      assert Frame.parse(%{"panel" => "collage"}, %{})["panel"] == "card"
    end

    test "base and panel_color accept a role or a declared slot, and nothing else" do
      f = Frame.parse(%{"panel" => "none", "base" => "p1", "panel_color" => "nope"}, %{"p1" => "#123456"})

      assert f["base"] == "p1"
      assert f["panel_color"] == nil
    end

    test "full bleed means no panel and a scrim the platform owns" do
      subs = %{"p1" => "#0b1b3a", "surface" => "#ffffff"}
      r = Frame.resolve(Frame.parse(%{"panel" => "none", "base" => "p1"}, %{"p1" => "#0b1b3a"}), subs)

      assert r.panel == nil
      assert r.scrim? == true
      assert r.base == "#0b1b3a"
    end

    test "the ink is measured against what the words land on, not against the artwork" do
      dark_ground = Frame.resolve(Frame.parse(%{"panel" => "none", "base" => "p1"}, %{"p1" => "#0b1b3a"}),
                                  %{"p1" => "#0b1b3a"})
      light_panel = Frame.resolve(Frame.parse(%{"panel" => "card"}, %{}), %{"surface" => "#ffffff"})

      # A deep navy card gets light words; a white panel gets dark ones. Neither
      # is declared by the model.
      assert Palette.relative_luminance(dark_ground.ink) > 0.5
      assert Palette.relative_luminance(light_panel.ink) < 0.5
    end

    test "ink_on picks the better contrast at both ends of the range" do
      assert Palette.relative_luminance(Palette.ink_on("#000000")) > 0.5
      assert Palette.relative_luminance(Palette.ink_on("#ffffff")) < 0.5
    end
  end

  describe "the card, actually rendered" do
    alias Autogenesis.ShareCard.Svg

    @navy ~s|<g><rect width="100" height="100" fill="p1"/></g>|

    defp card(panel_block) do
      {:ok, s} =
        Motif.parse(%{
          "id" => "deep",
          "palette" => %{"p1" => "#0B1B3A", "p2" => "#7B2CBF"},
          "card" => panel_block,
          "layers" => [
            %{"role" => "ground", "kind" => "scale", "box" => %{"w" => 100, "h" => 100},
              "weight" => 1, "svg" => @navy}
          ]
        })

      subs = Motif.substitutions(s, %{"accent" => "#EA580C", "surface" => "warm", "mode" => "light"})

      Svg.render(%{
        title: "Sam's 30th",
        signature: "— sam",
        title_family: "Poppins",
        sig_family: "Dancing Script",
        icon_spec: {:initial, "S"},
        kicker: "SAT · NOV 20",
        accent: "#EA580C",
        wordmark: false,
        motif: s |> Motif.body_for(:card, 1200, 630) |> Motif.paint(subs),
        frame: Frame.resolve(s["card"], subs)
      })
    end

    # The title is the text in the card's own column; the icon's letter is also
    # bold, which is why this anchors on x.
    defp title_ink(svg) do
      [_, hex] =
        Regex.run(~r/<text x="342"[^>]*font-weight="bold" font-size="\d+" fill="(#[0-9a-fA-F]{6})"/, svg)

      hex
    end

    test "every variant renders a well-formed document with nothing unsubstituted" do
      for block <- [%{"panel" => "card"}, %{"panel" => "band"}, %{"panel" => "none", "base" => "p1"}] do
        svg = card(block)

        assert String.starts_with?(svg, "<svg")
        assert String.ends_with?(String.trim(svg), "</svg>")
        refute svg =~ "nil"
        refute svg =~ ~r/fill="(p\d|accent2?|surface(-alt)?|ink)"/
      end
    end

    test "a full-bleed card on a deep ground gets LIGHT words, with no panel" do
      svg = card(%{"panel" => "none", "base" => "p1"})

      assert Palette.relative_luminance(title_ink(svg)) > 0.5
      assert svg =~ "url(#scrim)"
      refute svg =~ ~r/width="1032" height="491"/
    end

    test "the panel card is unchanged: white panel, dark words" do
      svg = card(%{"panel" => "card"})

      assert Palette.relative_luminance(title_ink(svg)) < 0.5
      assert svg =~ ~r/width="1032" height="491" rx="30"/
    end

    test "band draws a full-bleed strip instead of the panel" do
      assert card(%{"panel" => "band"}) =~ ~r/<rect x="0" y="\d+" width="1200"/
    end

    test "the icon tile follows the frame rather than the brand" do
      [_, fill] = Regex.run(~r/<rect x="160[^>]*rx="30" fill="(#[0-9a-fA-F]{6})"/, card(%{"panel" => "none", "base" => "p1"}))

      # It used to be a fixed pale blue with a brand-blue glyph — the last piece
      # of Mimi on an event card, and a light blob on a navy one.
      refute String.downcase(fill) == "#eaf6fc"
      assert Palette.relative_luminance(fill) < 0.2
    end

    test "an event with no motif renders the card this product shipped with" do
      svg =
        Svg.render(%{
          title: "Book club",
          signature: "— mimi",
          title_family: "Poppins",
          sig_family: "Dancing Script",
          icon_spec: {:initial, "B"},
          accent: "#EA580C",
          wordmark: false
        })

      assert svg =~ ~r/width="1032" height="491" rx="30"/
      refute svg =~ ">mimi</text>"
    end

    test "the profile card keeps the wordmark the event card dropped" do
      profile =
        Svg.render(%{
          title: "Mimi",
          signature: "@mimi",
          title_family: "Poppins",
          sig_family: "Dancing Script",
          icon_spec: {:initial, "M"},
          wordmark: true
        })

      assert profile =~ ">mimi</text>"
    end
  end

  describe "swapping to a held alternate" do
    defp held(chosen, options), do: %{motif: chosen, motif_options: options}

    test "picking an alternate returns it, and puts the old look back in the pool" do
      a = %{"id" => "a"}
      b = %{"id" => "b"}
      c = %{"id" => "c"}

      assert {:ok, ^b, rest} = Motif.swap(held(a, [b, c]), 0)
      # Reversible on purpose: a host can change their mind twice without
      # spending a model call.
      assert rest == [c, a]
    end

    test "an index that names nothing changes nothing" do
      assert :error = Motif.swap(held(%{"id" => "a"}, []), 0)
      assert :error = Motif.swap(held(%{"id" => "a"}, [%{"id" => "b"}]), 4)
      assert :error = Motif.swap(held(%{"id" => "a"}, [%{"id" => "b"}]), -1)
    end

    test "an event with no motif yet can still take one from the pool" do
      assert {:ok, %{"id" => "b"}, []} = Motif.swap(%{motif: nil, motif_options: [%{"id" => "b"}]}, 0)
    end
  end

  describe "recoloring what the host already has" do
    defp painted_spec do
      {:ok, s} =
        Motif.parse(%{
          "palette" => %{"p1" => "#E40303", "p2" => "#FF8C00"},
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 20, "h" => 20},
              "weight" => 1,
              "svg" => ~s|<g><rect width="10" height="10" fill="p1"/><rect x="10" width="10" height="10" fill="p2"/></g>|}
          ]
        })

      s
    end

    test "a color well writes one slot and leaves the rest alone" do
      {:ok, recolored} = Motif.with_palette(painted_spec(), %{"p1" => "#00FF00"})

      assert recolored["palette"] == %{"p1" => "#00ff00", "p2" => "#ff8c00"}
      assert Motif.render(recolored, %{"accent" => "#111111"}, :card, 50, 50) =~ "#00ff00"
    end

    test "an edit that would orphan a color the artwork paints with is refused" do
      # Dropping p2 would leave the word "p2" in a fill attribute, which every
      # renderer draws black. Refuse rather than half-apply.
      assert :error = Motif.with_palette(painted_spec(), %{"p2" => "not a color"})
    end

    test "only the slots the artwork actually uses get a control" do
      {:ok, spare} =
        Motif.parse(%{
          "palette" => %{"p1" => "#E40303", "p5" => "#123456"},
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 10, "h" => 10},
              "weight" => 1, "svg" => ~s|<g><rect width="4" height="4" fill="p1"/></g>|}
          ]
        })

      # p5 was declared and never painted with — a well for it would be a knob
      # that changes nothing.
      assert Motif.live_slots(spare) == ["p1"]
      assert Motif.live_slots(painted_spec()) == ["p1", "p2"]
    end

    test "artwork with no palette of its own offers no wells" do
      {:ok, s} =
        Motif.parse(%{
          "layers" => [
            %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 10, "h" => 10},
              "weight" => 1, "svg" => ~s|<g><rect width="4" height="4" fill="accent"/></g>|}
          ]
        })

      assert Motif.live_slots(s) == []
    end
  end

  describe "prompt / validator drift" do
    # A role the prompt teaches but the validator does not know (or the reverse)
    # shows up as EVERY motif being rejected, which is silent — the event simply
    # never gets artwork. This is the cheap guard against that.
    test "the prompt teaches exactly the roles the validator accepts" do
      assert Enum.sort(Generator.roles_in_prompt()) == Enum.sort(Palette.roles())
    end

    test "the prompt names each role literally, so a model can copy it" do
      prompt = Generator.system_prompt()

      for role <- Palette.roles() do
        assert prompt =~ role, "the system prompt never mentions the role #{role}"
      end
    end

    test "the prompt teaches every palette slot the validator accepts" do
      prompt = Generator.system_prompt()

      for slot <- Palette.slots() do
        assert prompt =~ slot, "the system prompt never mentions the slot #{slot}"
      end
    end

    test "a host's own words reach the prompt, and outrank the inferred answer" do
      # The whole difference between the automatic motif and a requested one.
      message = Generator.user_message_for(%{title: "Pride picnic", request: "rainbow confetti"})

      assert message =~ "rainbow confetti"
      assert message =~ "WHAT THE HOST ASKED FOR"
    end

    test "no request means no instruction block at all" do
      refute Generator.user_message_for(%{title: "Book club"}) =~ "WHAT THE HOST ASKED FOR"
    end

    test "the prompt teaches the frame variants the platform can draw" do
      prompt = Generator.system_prompt()

      for panel <- Frame.panels() do
        assert prompt =~ ~s|"#{panel}"|, "the system prompt never offers the #{panel} frame"
      end
    end

    test "the role line teaches the roles and nothing else" do
      # Every bare word on the vocabulary line has to be a real role — a word
      # that is not one would be copied into a fill and rejected on arrival.
      [_, line] =
        Regex.run(~r/THEME ROLES[^:]*:\n\n\s*(.+)/, Generator.system_prompt())

      taught = line |> String.split(",") |> Enum.map(&String.trim/1)
      assert Enum.sort(taught) == Enum.sort(Palette.roles())
    end

    test "the slot line teaches the slots and nothing else" do
      [_, line] =
        Regex.run(~r/YOUR OWN PALETTE[^:]*:\n\n\s*(.+)/, Generator.system_prompt())

      taught = line |> String.split(",") |> Enum.map(&String.trim/1)
      assert Enum.sort(taught) == Enum.sort(Palette.slots())
    end
  end

  # ══ EVENT-IMAGE-PLAN ══════════════════════════════════════════════════════

  describe "the variant" do
    test "an event that has never chosen one is quiet, exactly as before" do
      assert Motif.variant_for(%{}) == "ground"
      assert Motif.variant_for(%{motif: %{"id" => "x"}}) == "ground"
      assert Motif.hero_geometry("ground") == {1200, 360, 132}
    end

    test "the model's suggestion is used when the host has not chosen" do
      assert Motif.variant_for(%{motif: %{"variant" => "subject"}}) == "subject"
    end

    test "the host's choice outranks the model's suggestion, both ways" do
      build = %{motif: %{"variant" => "subject"}, motif_variant: "ground"}
      assert Motif.variant_for(build) == "ground"

      assert Motif.variant_for(%{motif: %{"variant" => "ground"}, motif_variant: "subject"}) ==
               "subject"
    end

    test "a variant neither side is allowed to name falls back rather than raising" do
      assert Motif.variant_for(%{motif_variant: "enormous"}) == "ground"
      assert Motif.variant_for(%{motif: %{"variant" => "none"}}) == "ground"
    end

    test "parse keeps only a variant a model is allowed to suggest" do
      assert spec(%{"variant" => "subject"})["variant"] == "subject"
      assert spec(%{"variant" => "none"})["variant"] == "ground"
      assert spec()["variant"] == "ground"
    end

    test "none draws nothing anywhere — the artwork is put away, not discarded" do
      s = spec()

      for surface <- Motif.surfaces() do
        assert Motif.svg_for(s, surface, 1200, 630, "none") == nil
      end

      assert s["layers"] != []
    end

    test "subject raises the hero and leaves the page background alone" do
      s = spec()

      quiet = Motif.svg_for(s, :hero, 1200, 360, "ground") |> layer_opacities()
      loud = Motif.svg_for(s, :hero, 1200, 720, "subject") |> layer_opacities()

      assert Enum.max(loud) > Enum.max(quiet)

      # Body text sits on the background in every variant, so no variant may
      # make the page harder to read.
      assert Motif.svg_for(s, :background, 1200, 1200, "ground") ==
               Motif.svg_for(s, :background, 1200, 1200, "subject")
    end

    test "the loud hero is taller, and the geometry travels as one tuple" do
      {qw, qh, qdrawn} = Motif.hero_geometry("ground")
      {lw, lh, ldrawn} = Motif.hero_geometry("subject")

      assert ldrawn > qdrawn
      # The composed proportions have to move with the drawn height or the
      # client's BoxFit.cover crops the difference away.
      assert lw / lh < qw / qh
    end
  end

  describe "the wide figure" do
    @wide ~s|<g><path d="M0 0 L300 0 L300 100 Z" fill="accent2"/></g>|

    defp three_layer do
      spec(%{
        "layers" => [
          %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 160, "h" => 160},
            "weight" => 0.9, "svg" => @ground},
          %{"role" => "figure", "kind" => "scale", "box" => %{"w" => 100, "h" => 100},
            "weight" => 1.0, "svg" => @figure},
          %{"role" => "figure_wide", "kind" => "scale", "box" => %{"w" => 300, "h" => 100},
            "weight" => 1.0, "svg" => @wide}
        ]
      })
    end

    test "all three layers survive parse" do
      assert Enum.map(three_layer()["layers"], & &1["role"]) ==
               ~w(ground figure figure_wide)
    end

    test "the hero draws the wide composition and NOT the square one" do
      svg = Motif.svg_for(three_layer(), :hero, 1200, 720, "subject")

      assert svg =~ "accent2"
      refute svg =~ "linearGradient"
    end

    # Sep 27 2026 (owner: "why is it not consistent"): the photo has ONE shape,
    # from the host's height step, sent to every surface that draws it.
    test "the photo's one shape follows the host's height step" do
      assert Motif.cover_aspect(%{cover_height: "short"}) == 3.0
      assert Motif.cover_aspect(%{cover_height: "medium"}) == 2.0
      assert Motif.cover_aspect(%{cover_height: "tall"}) == 1.5
      assert Motif.cover_aspect(%{}) == 2.0
      assert Motif.artwork(%{cover_height: "tall"})["cover_aspect"] == 1.5
    end

    # Sep 27 2026 (owner): the banner's figure travels on its own, WHOLE – its
    # own proportions, no tile – so a wide banner no longer keeps a slice of
    # it over rows of the tile.
    test "the banner's figures come whole, at their own proportions, with no tile" do
      [wide, square] = Motif.hero_figures(three_layer(), "subject")

      assert wide["aspect"] == 3.0
      assert wide["svg"] =~ ~s|viewBox="0 0 1200 400"|
      assert wide["svg"] =~ "accent2"
      refute wide["svg"] =~ "surface-alt", "the tile is not behind it"

      assert square["aspect"] == 1.0
      assert square["svg"] =~ ~s|viewBox="0 0 1200 1200"|
      assert square["svg"] =~ "linearGradient"
      refute square["svg"] =~ "surface-alt"
    end

    test "a quiet event's figure is as quiet as its banner was" do
      [wide | _] = Motif.hero_figures(three_layer(), "ground")
      assert wide["svg"] =~ ~s|opacity="0.75"|
    end

    test "no figures for a photo, for none, or for a motif with only a tile" do
      assert Motif.hero_figures(three_layer(), "photo") == []
      assert Motif.hero_figures(three_layer(), "none") == []
      assert Motif.hero_figures(spec(%{"layers" => [hd(three_layer()["layers"])]}), "subject") == []
    end

    test "the card never draws the wide composition — it is the wrong crop" do
      svg = Motif.svg_for(three_layer(), :card, 1200, 630)

      assert svg =~ "linearGradient"
      refute svg =~ "accent2"
    end

    test "a spec with no wide figure falls back to the square one, as it always did" do
      svg = Motif.svg_for(spec(), :hero, 1200, 360)

      assert svg =~ "linearGradient"
    end
  end

  describe "the declared display" do
    alias Autogenesis.Motif.Display

    test "a bounded string is kept, and a long one is cut rather than refused" do
      d = Display.parse(%{"text" => "26"}, %{})
      assert d["text"] == "26"

      # A DECLARED display is the model's, so it is cut to the MODEL's cap, which
      # is tighter than the host's. The fixture is 29 characters and still long
      # against 18, so this tests the same thing it was written to test.
      long = Display.parse(%{"text" => "a birthday party for everyone"}, %{})
      assert String.length(long["text"]) == Display.max_declared_length()

      # And the point of that cap: a model's display is always ONE line. Three
      # is a thing a host types over their own event.
      assert length(Display.wrap(long["text"])) == 1
    end

    test "an empty or unusable string is no display at all" do
      assert Display.parse(%{"text" => "   "}, %{}) == nil
      assert Display.parse(%{"text" => 26}, %{}) == nil
      assert Display.parse(%{}, %{}) == nil
    end

    test "the colour is a NAME, and an unknown one falls back to a real role" do
      assert Display.parse(%{"text" => "26", "role" => "p1"}, %{"p1" => "#e40303"})["role"] == "p1"
      assert Display.parse(%{"text" => "26", "role" => "p1"}, %{})["role"] == "accent"
      assert Display.parse(%{"text" => "26", "role" => "#ff0000"}, %{})["role"] == "accent"
    end

    test "position and size are clamped into the surface" do
      d = Display.parse(%{"text" => "5K", "x" => 400, "y" => -9, "size" => 900, "rotate" => 88}, %{})

      assert d["x"] == 100.0
      assert d["y"] == 0.0
      assert d["size"] == 100.0
      assert d["rotate"] == 30.0
    end

    test "the host owns what it says; the artwork owns where it sits" do
      declared = Display.parse(%{"text" => "26", "x" => 20, "size" => 70}, %{})

      # Untouched: the model's own words stand.
      assert Display.resolve(declared, nil)["text"] == "26"

      # Typed over: the host's words, the artwork's placement.
      swapped = Display.resolve(declared, "40th")
      assert swapped["text"] == "40th"
      assert swapped["x"] == 20.0
      assert swapped["size"] == 70.0

      # Emptied: SILENCE, not a fallback to what the model suggested — the
      # difference between "" and nil is the whole reason this is stored on
      # the build.
      assert Display.resolve(declared, "") == nil
    end

    test "a host can put a word on artwork that never declared one" do
      placed = Display.resolve(nil, "SOLD")

      assert placed["text"] == "SOLD"
      assert placed["x"] == Display.default()["x"]
    end

    test "sanitize separates a clear from a value from something undrawable" do
      assert Display.sanitize("26") == {:ok, "26"}
      assert Display.sanitize("  ") == :clear
      assert Display.sanitize(nil) == :clear
      assert Display.sanitize(26) == :error
    end

    test "control characters never reach a renderer" do
      {:ok, text} = Display.sanitize("2\u00006\n")
      assert text == "26"

      # A NEWLINE IS NO LONGER ONE — it is a host's own line break. The case
      # above only still passes because its newline is trailing and trimmed;
      # an interior one has to survive, or the host cannot place a break.
      assert Display.sanitize("SAVE\nTHE DATE") == {:ok, "SAVE\nTHE DATE"}
      assert Display.wrap("SAVE\nTHE DATE") == ["SAVE", "THE DATE"]

      # Every other control character still goes.
      assert Display.sanitize("A\u0007B\u001fC") == {:ok, "ABC"}
    end

    test "casing is applied at draw time, so the stored string stays the host's" do
      d = Display.parse(%{"text" => "sold"}, %{})
      assert d["text"] == "sold"
      assert Display.shown(d) == "SOLD"
      assert Display.shown(Map.put(d, "case", "none")) == "sold"
    end

    test "an event set to none says nothing either" do
      s = spec(%{"display" => %{"text" => "26"}})

      assert Motif.display_for(s, %{})["text"] == "26"
      assert Motif.display_for(s, %{motif_variant: "none"}) == nil
    end

    test "THE BAN HOLDS: a glyph inside the artwork still discards the fragment" do
      assert {:error, _} = Validator.fragment(~s|<g><text x="0" y="0">26</text></g>|)
      layers = spec(%{"display" => %{"text" => "26"}})["layers"]
      refute Enum.any?(layers, &(&1["svg"] =~ "<text"))
    end
  end

  describe "a display and the card frame" do
    alias Autogenesis.Motif.Display
    alias Autogenesis.ShareCard.Svg

    defp display_card(display, opts \\ %{}) do
      {:ok, s} =
        Motif.parse(
          Map.merge(
            %{
              "id" => "poster",
              "display" => display,
              "layers" => [
                %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 100, "h" => 100},
                  "weight" => 1, "svg" => @ground}
              ]
            },
            opts
          )
        )

      subs = Motif.substitutions(s, %{"accent" => "#EA580C", "surface" => "warm", "mode" => "light"})

      svg =
        Svg.render(%{
          title: "Sam's 26th",
          signature: "— sam",
          title_family: "Poppins",
          sig_family: "Dancing Script",
          icon_spec: {:initial, "S"},
          kicker: "SAT · NOV 20",
          chip: "3 days to go",
          accent: "#EA580C",
          wordmark: false,
          motif: s |> Motif.body_for(:card, 1200, 630) |> Motif.paint(subs),
          frame: Frame.resolve(s["card"], subs, Svg.wash("#EA580C")),
          display:
            s["display"] &&
              Map.put(s["display"], "color", Display.color(s["display"], subs, nil))
        })

      {s, svg}
    end

    test "a declared display moves the default panel out of its way" do
      # Drawn UNDER the panel, so on the white-panel card it would simply never
      # be seen. The panel is the platform's chrome, so the platform moves it.
      {s, _} = display_card(%{"text" => "26"})
      assert s["card"]["panel"] == "band"

      # And a frame the model chose on purpose is left alone.
      {none, _} = display_card(%{"text" => "26"}, %{"card" => %{"panel" => "none"}})
      assert none["card"]["panel"] == "none"

      # No display, no change: the safe card is still the default.
      {plain, _} = display_card(nil)
      assert plain["card"]["panel"] == "card"
    end

    test "the platform draws the glyph, in the event's own face" do
      {_, svg} = display_card(%{"text" => "26", "x" => 50, "y" => 20})

      assert svg =~ ~r/<text[^>]*font-size="[0-9.]+"[^>]*>26<\/text>/
      assert svg =~ "Poppins"
      assert String.starts_with?(svg, "<svg")
      refute svg =~ ~r/fill="(p\d|accent2?|surface(-alt)?|ink)"/
    end

    test "the string is escaped, never injected" do
      {_, svg} = display_card(%{"text" => "<b>&", "case" => "none"})

      assert svg =~ "&lt;b&gt;&amp;"
      refute svg =~ "<b>"
    end

    test "the glyph is never drawn behind the words" do
      # The model's obvious choice is dead centre, which is exactly where the
      # platform puts the event's own words. Rendering caught this; assertions
      # on fragments did not.
      {_, svg} = display_card(%{"text" => "26", "y" => 50, "size" => 90})

      # Anchored on the band's own FILL: the tile layer is also a full-width
      # rect at x="0", and matching that instead is how a looser version of
      # this regex passed while the glyph sat squarely behind the words.
      [_, band_y, band_h] =
        Regex.run(~r/<rect x="0" y="(\d+)" width="1200" height="(\d+)" fill="#ffffff"\/>/, svg)

      [_, text_y, size] =
        Regex.run(~r/<text x="[0-9.]+" y="([0-9.]+)"[^>]*font-size="([0-9.]+)"[^>]*>26</, svg)

      band_top = String.to_integer(band_y)
      band_bottom = band_top + String.to_integer(band_h)
      {baseline, _} = Float.parse(text_y)
      {size, _} = Float.parse(size)

      # The glyph's whole box clears the band, top or bottom.
      assert baseline - size < band_top or baseline - size * 0.35 > band_bottom
    end

    test "the chip row counts as the platform's words too" do
      # The band is drawn around the TEXT block, but the pulse, the goal bar
      # and the chip sit below it and are just as much the card's own. The
      # first version of this drove a 190px numeral straight through the chip,
      # and only rendering it showed that.
      {_, svg} = display_card(%{"text" => "26", "y" => 95})

      [_, chip_y] = Regex.run(~r/<rect x="\d+" y="(\d+)" width="\d+" height="54" rx="27"/, svg)
      [_, text_y] = Regex.run(~r/<text x="[0-9.]+" y="([0-9.]+)"[^>]*>26</, svg)

      {baseline, _} = Float.parse(text_y)
      assert baseline < String.to_integer(chip_y)
    end

    test "the glyph is fitted to the strip it lands in" do
      # 100% of the canvas was asked for; the clear strip below the words is a
      # third of that, and the strip is the fact.
      {_, svg} = display_card(%{"text" => "26", "y" => 90, "size" => 100})

      [_, size] = Regex.run(~r/font-size="([0-9.]+)"[^>]*>26</, svg)
      {size, _} = Float.parse(size)

      assert size < 200
    end

    test "no room means no glyph, rather than one over the words" do
      # Everything the platform owns comes first; the ornament gives way. The
      # panel card leaves no clear strip, so nothing is drawn.
      svg =
        Svg.render(%{
          title: "Sam's 26th",
          signature: "— sam",
          title_family: "Poppins",
          sig_family: "Dancing Script",
          icon_spec: {:initial, "S"},
          accent: "#EA580C",
          frame: Frame.resolve(Frame.default(), Palette.resolve(%{}), Svg.wash("#EA580C")),
          display: %{"text" => "26", "color" => "#0B1220"}
        })

      refute svg =~ ">26</text>"
    end

    test "a display nobody could read falls back to the card's own ink" do
      # An accent-coloured glyph on a wash made FROM that accent is the case
      # the legibility check exists for.
      {_, svg} = display_card(%{"text" => "26", "role" => "surface"})

      assert svg =~ ">26</text>"
    end
  end

  describe "an exemplar's artwork standing in" do
    test "a stored motif knows whether it is the event's own" do
      assert spec()["source"] == "model"
      refute Motif.from_template?(spec())

      stand_in = Motif.from_template(spec())
      assert stand_in["source"] == "template"
      assert Motif.from_template?(stand_in)
    end

    test "the mark survives a round trip through storage" do
      # It is a field ON the spec rather than a column, so it travels with the
      # artwork: a fork carries it and a swap between alternates keeps it.
      {:ok, reparsed} = Motif.parse(Motif.from_template(spec()))
      assert Motif.from_template?(reparsed)
    end

    test "an unknown source is the event's own, not something invented" do
      assert spec(%{"source" => "borrowed"})["source"] == "model"
      assert spec(%{"source" => 7})["source"] == "model"
    end
  end

  describe "the host's own picture" do
    test "photo is a host choice, never something a model suggests" do
      assert "photo" in Motif.variants()
      refute "photo" in Motif.model_variants()
    end

    test "a picture that is gone does not leave the event with an empty hero" do
      # The CHOICE stays stored, so putting the picture back restores it.
      with_pic = %{motif_variant: "photo", cover_image: "https://x/y.jpg"}
      assert Motif.variant_for(with_pic) == "photo"

      assert Motif.variant_for(%{motif_variant: "photo"}) == "ground"
      assert Motif.variant_for(%{motif_variant: "photo", cover_image: "  "}) == "ground"

      assert Motif.variant_for(%{motif_variant: "photo", motif: %{"variant" => "subject"}}) ==
               "subject"
    end

    test "the picture takes the hero and the card, and the artwork keeps the ground" do
      s = spec()

      assert Motif.svg_for(s, :hero, 1200, 720, "photo") == nil
      assert Motif.svg_for(s, :card, 1200, 630, "photo") == nil
      assert Motif.svg_for(s, :email, 1200, 630, "photo") == nil

      # The page ground is unchanged: it is the quiet texture in every variant.
      assert Motif.svg_for(s, :background, 1200, 1200, "photo") ==
               Motif.svg_for(s, :background, 1200, 1200, "ground")
    end

    # EVENT-PAGE-PLAN §2: a picture is the tallest top of all – taller than
    # Bold, which is taller than Quiet – so a host's photo is looked at first.
    test "a picture is drawn taller than the bold artwork" do
      {_, _, photo} = Motif.hero_geometry("photo")
      {_, _, bold} = Motif.hero_geometry("subject")
      {_, _, quiet} = Motif.hero_geometry("ground")
      assert photo == 300
      assert photo > bold and bold > quiet
    end

    test "no declared word over somebody's photograph" do
      # The platform guarantees the glyph's legibility by measuring it against
      # a colour IT chose, and it cannot make that promise about a photo.
      s = spec(%{"display" => %{"text" => "26"}})

      assert Motif.display_for(s, %{})["text"] == "26"
      assert Motif.display_for(s, %{motif_variant: "photo", cover_image: "https://x/y.jpg"}) == nil
    end

    test "the artwork block is one answer, and it only carries a picture in use" do
      build = %{motif_variant: "photo", cover_image: "https://x/y.jpg"}
      art = Motif.artwork(build)

      assert art["variant"] == "photo"
      assert art["cover_image"] == "https://x/y.jpg"
      assert art["hero_height"] == 300

      # Stored but not in force: the block reports what is DRAWN.
      quiet = Motif.artwork(%{motif_variant: "ground", cover_image: "https://x/y.jpg"})
      assert quiet["cover_image"] == nil
      assert quiet["hero_height"] == 132
    end

    test "a blank picture is no picture, not a picture with no address" do
      assert Motif.cover_for(%{cover_image: "   "}) == nil
      assert Motif.cover_for(%{cover_image: nil}) == nil
      assert Motif.cover_for(%{}) == nil
      assert Motif.cover_for(%{cover_image: " https://x/y.jpg "}) == "https://x/y.jpg"
    end
  end

  describe "the card with a picture on it" do
    alias Autogenesis.ShareCard.Svg

    defp photo_card do
      Svg.render(%{
        title: "Sam's 26th",
        signature: "— sam",
        title_family: "Poppins",
        sig_family: "Dancing Script",
        icon_spec: {:initial, "S"},
        kicker: "SAT · NOV 20",
        accent: "#EA580C",
        pulse: "18 going · 2 spots left",
        frame: Frame.photo(),
        cover: {:image_cover, "data:image/png;base64,AAAA"}
      })
    end

    test "the picture keeps the top of the face, and the words get a plate" do
      svg = photo_card()

      assert svg =~ ~s|preserveAspectRatio="xMidYMid slice"|
      assert svg =~ ~s|<image x="0" y="0" width="1200" height="630"|

      # NOT a scrim: rendering one showed that guaranteeing contrast against a
      # photo that might be white takes 0.88 opacity, and at 0.88 the picture
      # the host chose is gone.
      refute svg =~ "url(#scrim)"
      assert svg =~ "url(#plate)"

      # The plate runs to the bottom edge, so EVERY platform-drawn line sits on
      # it — including the pulse, which on a scrimless photo would have been
      # the one number on the card, unreadable.
      [_, plate_y, plate_h] =
        Regex.run(~r/<rect x="0" y="(\d+)" width="1200" height="(\d+)" fill="#[0-9a-fA-F]{6}"\/>/, svg)

      assert String.to_integer(plate_y) + String.to_integer(plate_h) == 630
      assert Palette.relative_luminance(title_ink(svg)) > 0.5
    end

    test "the picture is above the plate, not behind the words" do
      svg = photo_card()

      [_, plate_y, _] =
        Regex.run(~r/<rect x="0" y="(\d+)" width="1200" height="(\d+)" fill="#[0-9a-fA-F]{6}"\/>/, svg)

      [_, title_y] = Regex.run(~r/<text x="342" y="(\d+)"[^>]*font-weight="bold"/, svg)

      assert String.to_integer(title_y) > String.to_integer(plate_y)
    end

    test "no picture, no image element" do
      refute card(%{"panel" => "none", "base" => "p1"}) =~ "<image"
    end
  end

  describe "tool schema drift" do
    alias Autogenesis.Motif.Display

    defp motif_props do
      Generator.tool_schema()
      |> get_in([:input_schema, "properties", "motifs", "items", "properties"])
    end

    test "every layer role the tool offers is one the parser accepts" do
      offered =
        motif_props()["layers"]["items"]["anyOf"]
        |> Enum.map(& &1["properties"]["role"]["enum"])
        |> List.flatten()

      # Composed on the hero and the card between them, which is what makes a
      # layer worth generating at all.
      assert offered == ~w(ground figure figure_wide)

      for role <- offered do
        parsed =
          spec(%{
            "layers" => [
              %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 100, "h" => 100},
                "weight" => 1, "svg" => @ground},
              %{"role" => role, "kind" => "scale", "box" => %{"w" => 100, "h" => 100},
                "weight" => 1, "svg" => @figure}
            ]
          })

        assert Enum.any?(parsed["layers"], &(&1["role"] == role)),
               "the tool offers #{role} and the parser drops it"
      end
    end

    test "the tool offers exactly the variants a model may suggest" do
      assert motif_props()["variant"]["enum"] == Motif.model_variants()
      refute "none" in Motif.model_variants()
      assert "none" in Motif.variants()
    end

    test "the tool caps the display string where the platform does" do
      assert motif_props()["display"]["properties"]["text"]["maxLength"] ==
               Display.max_declared_length()

      # The tool advertises the model's cap and `Display.parse/2` enforces the
      # same number, so the schema is not a gate with nothing behind it.
      assert String.length(Display.parse(%{"text" => String.duplicate("x", 80)}, %{})["text"]) ==
               Display.max_declared_length()

      # And the model can never be offered more than the platform will store.
      assert Display.max_declared_length() <= Display.max_length()
    end

    test "the prompt teaches the variants and the wide figure" do
      prompt = Generator.system_prompt()

      for variant <- Motif.model_variants() do
        assert prompt =~ ~s|"#{variant}"|, "the prompt never offers the #{variant} variant"
      end

      assert prompt =~ "figure_wide"
      assert prompt =~ "display"
    end
  end
end
