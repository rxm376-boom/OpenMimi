defmodule Autogenesis.GroundTest do
  use ExUnit.Case, async: true

  alias Autogenesis.Ground
  alias Autogenesis.Motif
  alias Autogenesis.Motif.Palette
  alias Autogenesis.ThemeTokenValidator
  alias Autogenesis.Vibes

  # MOTION-PLAN §11. Two kinds of test in here and they are not the same kind:
  # the ORDER (which of three grounds an event gets) is a product decision, and
  # the GUARANTEES (the lightness envelope, the band's contrast, the effect
  # layer's weight) are the reason the platform is allowed to draw behind
  # somebody's words at all.

  defp build(opts) do
    theme = Keyword.get(opts, :theme, %{"accent" => "#E11D74", "accent2" => "#F59E0B", "surface" => "warm", "mode" => "light"})

    %{id: Keyword.get(opts, :id, "evt_ground_one"), raw_code: Jason.encode!(%{"theme" => theme})}
    |> Map.merge(Map.new(Keyword.drop(opts, [:theme, :id])))
  end

  defp lightness("#" <> <<rr::binary-2, gg::binary-2, bb::binary-2>>) do
    [r, g, b] = Enum.map([rr, gg, bb], &(String.to_integer(&1, 16) / 255))
    (Enum.max([r, g, b]) + Enum.min([r, g, b])) / 2
  end

  defp stop_colors(svg) do
    ~r/stop-color="(#[0-9a-fA-F]{6})"/
    |> Regex.scan(svg)
    |> Enum.map(&Enum.at(&1, 1))
    |> Enum.uniq()
  end

  # The 50% stop of the core gradient is what sits behind the display word: the
  # page's own surface colour at a declared opacity, composited over the deepest
  # thing it could be sitting on, which is the worst case. At module level and
  # not inside a `describe`, where a defp does not belong.
  defp core_color(band, surface) do
    opacity =
      case Regex.run(~r/<stop offset="50%" stop-color="#[0-9a-fA-F]{6}" stop-opacity="([0-9.]+)"/, band) do
        [_, o] -> String.to_float(o)
        _ -> flunk("the band has no core stop - the word's legibility rests on it")
      end

    under =
      band
      |> stop_colors()
      |> Enum.min_by(&Palette.relative_luminance/1)

    Palette.mix(under, surface, opacity)
  end

  defp contrast(a, b) do
    la = Palette.relative_luminance(a)
    lb = Palette.relative_luminance(b)
    {hi, lo} = {max(la, lb), min(la, lb)}
    (hi + 0.05) / (lo + 0.05)
  end

  describe "which ground an event gets" do
    test "an explicit backdrop image outranks everything and is not blurred" do
      theme = %{"accent" => "#E11D74", "surface" => "warm", "mode" => "light", "background_image" => "https://x.test/a.jpg"}
      g = Ground.for_build(build(theme: theme, cover_image: "https://cdn.test/cover.jpg"))

      assert g["kind"] == "image"
      assert g["url"] == "https://x.test/a.jpg"
      assert g["blur"] == false
      assert g["treatment"] == "vivid"
    end

    test "a declared treatment survives" do
      theme = %{"surface" => "warm", "background_image" => "https://x.test/a.jpg", "background_treatment" => "tint"}
      assert Ground.for_build(build(theme: theme))["treatment"] == "tint"
    end

    test "treatment none is a flat page - no ground at all" do
      theme = %{"surface" => "warm", "background_treatment" => "none", "background_image" => "https://x.test/a.jpg"}
      assert Ground.for_build(build(theme: theme)) == nil
    end

    test "a still cover becomes the ground, blurred - one picture in two roles" do
      g = Ground.for_build(build(cover_image: "https://cdn.test/cover.jpg"))

      assert g["kind"] == "image"
      assert g["url"] == "https://cdn.test/cover.jpg"
      assert g["blur"] == true
    end

    test "an ANIMATED cover does not - it stays the hero and the ground is art" do
      assert Ground.for_build(build(cover_image: "https://cdn.test/party.gif"))["kind"] == "art"
      assert Ground.for_build(build(cover_image: "https://media.giphy.com/media/abc/200"))["kind"] == "art"
    end

    test "no picture at all is art, with its band" do
      g = Ground.for_build(build([]))

      assert g["kind"] == "art"
      assert is_binary(g["svg"]) and g["svg"] != ""
      assert is_binary(g["band"]) and g["band"] != ""
    end

    test "an image ground carries no band - there the picture IS the band" do
      refute Map.has_key?(Ground.for_build(build(cover_image: "https://cdn.test/c.jpg")), "band")
    end

    test "animated? is about the host, not a filename that happens to say giphy" do
      assert Ground.animated?("https://x.test/y.gif?w=400")
      assert Ground.animated?("https://media.giphy.com/media/a/b")
      refute Ground.animated?("https://cdn.test/giphy-lookalike.jpg")
      refute Ground.animated?(nil)
    end

    test "the ground is stable per event and different between events" do
      assert Ground.for_build(build(id: "evt_a"))["svg"] == Ground.for_build(build(id: "evt_a"))["svg"]
      refute Ground.for_build(build(id: "evt_a"))["svg"] == Ground.for_build(build(id: "evt_b"))["svg"]
    end
  end

  describe "the band is composed at the box the client draws it into" do
    # Same lesson as the hero: a composition whose proportions disagree with its
    # box is cropped by BoxFit and nobody can see why. ONE table.
    test "the variant moves the band's box" do
      {gw, gh, _} = Autogenesis.Motif.hero_geometry("ground")
      {sw, sh, _} = Autogenesis.Motif.hero_geometry("subject")

      assert Ground.for_build(build([]))["band"] =~ ~s|width="#{gw}" height="#{gh}"|
      assert Ground.for_build(build(motif_variant: "subject"))["band"] =~ ~s|width="#{sw}" height="#{sh}"|
    end
  end

  describe "the guarantees" do
    test "every art ground stays inside the neutral ramp's lightness band, for every vibe" do
      for id <- Vibes.ids() do
        theme = Vibes.expand(id)
        {lo, hi} = if theme["mode"] == "dark", do: {0.05, 0.19}, else: {0.912, 1.0}

        for color <- stop_colors(Ground.art(theme, 7)) do
          l = lightness(color)

          assert l >= lo - 0.002 and l <= hi + 0.002,
                 "#{id}: #{color} at L #{Float.round(l, 3)} is outside #{lo}..#{hi}. " <>
                   "The envelope is what lets the platform draw behind body text at all."
        end
      end
    end

    test "the band never costs the display word its legibility, for every vibe" do
      # The word is set across the MIDDLE of the band in the event's own accent,
      # and the band's colours come from that same accent - so the band opens
      # out to the page's surface colour exactly where the word sits. The claim
      # is that the word is no worse off than it was on the flat page.
      for id <- Vibes.ids() do
        theme = Vibes.expand(id)
        roles = Palette.resolve(theme)

        flat = contrast(roles["accent"], roles["surface"])
        core = contrast(roles["accent"], core_color(Ground.band(theme, 7), roles["surface"]))

        assert core >= flat - 0.35,
               "#{id}: accent-on-band #{Float.round(core, 2)} against accent-on-page " <>
                 "#{Float.round(flat, 2)} - the band's core is not opening out enough."
      end
    end
    test "a drifting effect object never costs the body copy its legibility, for every vibe" do
      # THE THIRD GUARANTEE, and the one that was missing. The art ground has an
      # envelope and the band has its core opening; the EFFECT layer had a
      # comment claiming it "is drawn where no text is", which was simply not
      # true - a sprite drifts across the whole viewport and the event's body
      # copy sits directly on the page ground, so an object passing under a line
      # replaces the surface that line is read against.
      #
      # At the old full weight that took body text from 17.2:1 to 1.38:1 on
      # gallery-white. `Motif.effect_weight/0` is now the tightest vibe's own
      # answer, and this is what stops a later edit toward "a bit bolder".
      weight = Motif.effect_weight()

      for id <- Vibes.ids() do
        roles = id |> Vibes.expand() |> Palette.resolve()

        for role <- ["accent", "accent2"] do
          under = Palette.mix(roles["surface"], roles[role], weight)
          ratio = contrast(roles["ink"], under)

          assert ratio >= 4.5,
                 "#{id}: body ink over a #{role} sprite at #{weight} is " <>
                   "#{Float.round(ratio, 2)}:1, under AA's 4.5. The effect layer is " <>
                   "drawn BEHIND text, not away from it."
        end
      end
    end

    test "no filters - flutter_svg implements a subset and an unsupported one takes the document down" do
      theme = Vibes.expand("bubblegum-pop")
      both = Ground.art(theme, 3) <> Ground.band(theme, 3)

      refute both =~ "<filter"
      refute both =~ "feGaussianBlur"
      refute both =~ "feTurbulence"
      refute both =~ "<pattern"
    end
  end

  # COVER-PLAN §2 (owner, Sep 28 2026): the host says WHICH ground, and how
  # much of it shows and how soft – the slider values ride to the client.
  describe "the host's background choices" do
    test "the cover even with a photo of their own kept" do
      theme = %{"surface" => "warm", "background_image" => "https://x.test/a.jpg", "background_source" => "cover"}
      g = Ground.for_build(build(theme: theme, cover_image: "https://cdn.test/cover.jpg"))
      assert g["url"] == "https://cdn.test/cover.jpg"
      assert g["blur"] == true
    end

    test "the drawing even with a cover" do
      theme = %{"surface" => "warm", "background_source" => "art"}
      assert Ground.for_build(build(theme: theme, cover_image: "https://cdn.test/cover.jpg"))["kind"] == "art"
    end

    test "asking for the cover with none to give falls back to the usual order" do
      theme = %{"surface" => "warm", "background_image" => "https://x.test/a.jpg", "background_source" => "cover"}
      assert Ground.for_build(build(theme: theme))["url"] == "https://x.test/a.jpg"
    end

    test "a flat page still wins over any source" do
      theme = %{"surface" => "warm", "background_source" => "art", "background_treatment" => "none"}
      assert Ground.for_build(build(theme: theme)) == nil
    end

    test "strength and blur ride along, clamped; unset they are nil and the client keeps today's look" do
      theme = %{"surface" => "warm", "background_strength" => 1.7, "background_blur" => 0.25}
      g = Ground.for_build(build(theme: theme, cover_image: "https://cdn.test/cover.jpg"))
      assert g["strength"] == 1.0
      assert g["blur_level"] == 0.25

      plain = Ground.for_build(build(cover_image: "https://cdn.test/cover.jpg"))
      assert plain["strength"] == nil and plain["blur_level"] == nil
    end

    test "a drawing takes strength but has no blur to set" do
      g = Ground.for_build(build(theme: %{"surface" => "warm", "background_strength" => 0.3, "background_blur" => 0.9}))
      assert g["kind"] == "art"
      assert g["strength"] == 0.3
      assert g["blur_level"] == nil
    end

    test "the validator keeps the host's values and drops anything else" do
      clean =
        ThemeTokenValidator.sanitize_theme(%{
          "background_source" => "cover",
          "background_strength" => 0.456,
          "background_blur" => -2,
          "mode_by" => "host"
        })

      assert clean == %{"background_source" => "cover", "background_strength" => 0.46, "background_blur" => 0.0, "mode_by" => "host"}

      junk =
        ThemeTokenValidator.sanitize_theme(%{
          "background_source" => "poster",
          "background_strength" => "lots",
          "mode_by" => "mimi"
        })

      assert junk == %{}

      # "" is "back to the default" – how a complete saved look clears them.
      assert ThemeTokenValidator.sanitize_theme(%{"background_source" => "", "background_strength" => "", "mode_by" => ""}) ==
               %{"background_source" => "", "background_strength" => "", "mode_by" => ""}
    end

    test "every source Ground accepts, the validator accepts" do
      for src <- Ground.sources() do
        assert ThemeTokenValidator.sanitize_theme(%{"background_source" => src})["background_source"] == src
      end
    end
  end

  describe "the treatments are one closed set" do
    # A table keyed by a closed set has exactly one failure mode: somebody adds
    # to the set and never finds the other file.
    test "everything Ground accepts, the theme validator accepts" do
      for t <- Ground.treatments() do
        assert ThemeTokenValidator.sanitize_theme(%{"background_treatment" => t})["background_treatment"] == t,
               "#{t} is a treatment Ground knows and the validator strips"
      end
    end

    test "and nothing else gets through" do
      refute Map.has_key?(
               ThemeTokenValidator.sanitize_theme(%{"background_treatment" => "poster"}),
               "background_treatment"
             )
    end
  end
end
