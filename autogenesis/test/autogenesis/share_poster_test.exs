defmodule Autogenesis.SharePosterTest do
  use ExUnit.Case, async: true

  alias Autogenesis.Motif
  alias Autogenesis.SharePoster
  alias Autogenesis.SharePoster.Svg
  alias Autogenesis.Templates

  # Module level, never inside a describe — ExUnit refuses a def there.
  defp layers do
    [
      %{
        "role" => "ground",
        "kind" => "tile",
        "box" => %{"w" => 120, "h" => 120},
        "weight" => 0.9,
        "svg" => ~s|<g><circle cx="30" cy="30" r="3" fill="accent"/></g>|
      },
      %{
        "role" => "figure",
        "kind" => "scale",
        "box" => %{"w" => 100, "h" => 100},
        "weight" => 1.0,
        "anchor" => "center",
        "svg" => ~s|<g><circle cx="50" cy="50" r="40" fill="accent2"/></g>|
      },
      %{
        "role" => "figure_wide",
        "kind" => "scale",
        "box" => %{"w" => 300, "h" => 100},
        "weight" => 1.0,
        "anchor" => "center",
        "svg" => ~s|<g><rect x="0" y="0" width="300" height="100" fill="ink"/></g>|
      }
    ]
  end

  defp spec do
    {:ok, spec} = Motif.parse(%{"id" => "poster-test", "layers" => layers()})
    spec
  end

  defp render(overrides \\ %{}) do
    base = %{
      title: "Sunshine Class Bake Sale",
      title_family: "Poppins",
      kicker: "Fri 11 Sep",
      details: ["Friday 11 September", "9:00 AM · at the school front lawn"],
      pulse: "12 going",
      url: "https://mimi.example/#/e/abc123",
      accent: "#EC4899",
      base: "#F9F6F3",
      icon_spec: {:initial, "S"},
      frame: Motif.Frame.photo(),
      ground: nil,
      figure: nil,
      display: nil,
      cover: nil
    }

    Svg.render(Map.merge(base, overrides))
  end

  describe "the poster's own surfaces" do
    test "the ground fills the face and the figure is composed square" do
      # The two are separate surfaces because they are placed differently: a
      # square figure cover-fitted to 9:16 is a ~19x blow-up of one corner.
      ground = Motif.body_for(spec(), :poster_ground, 1080, 1920, "subject")
      figure = Motif.body_for(spec(), :poster_figure, 1080, 1080, "subject")

      assert is_binary(ground)
      assert is_binary(figure)
      refute ground =~ "figure"
      assert figure =~ "circle"
    end

    test "neither is clamped — the words sit on a plate, not on the artwork" do
      ground = Motif.body_for(spec(), :poster_ground, 1080, 1920, "ground")
      # The page background clamps its ground to 0.10 because body text sits on
      # it. A poster's does not, and that difference is the whole surface.
      background = Motif.body_for(spec(), :background, 1080, 1920, "ground")

      assert ground =~ ~s|opacity="0.9"|
      assert background =~ ~s|opacity="0.1"|
    end

    test "a host's photo takes the poster, exactly as it takes the hero" do
      assert Motif.body_for(spec(), :poster_ground, 1080, 1920, "photo") == nil
      assert Motif.body_for(spec(), :poster_figure, 1080, 1080, "photo") == nil
      # ...while the page ground still draws, which is what the photo sits on.
      assert Motif.body_for(spec(), :background, 1200, 1200, "photo")
    end

    test "artwork put away draws nothing on the poster either" do
      assert Motif.body_for(spec(), :poster_ground, 1080, 1920, "none") == nil
      assert Motif.body_for(spec(), :poster_figure, 1080, 1080, "none") == nil
    end
  end

  describe "the rendered poster" do
    test "one root, the story crop, nothing unsubstituted" do
      svg = render()

      assert svg =~ ~s|viewBox="0 0 1080 1920"|
      assert length(String.split(svg, "<svg")) == 2

      for role <- Motif.Palette.roles() do
        refute svg =~ ~s|"#{role}"|
      end
    end

    test "the words the platform owns are all on it" do
      svg = render()

      assert svg =~ "Sunshine"
      assert svg =~ "FRI 11 SEP"
      assert svg =~ "Friday 11 September"
      assert svg =~ "12 going"
      assert svg =~ "mimi.example"
      # The scheme is dropped: it is noise on a poster somebody reads.
      refute svg =~ "https://mimi.example"
    end

    test "the face takes the EVENT's ground, not the plate's" do
      # The defect rendering caught: Frame.photo/0's base IS the dark plate, so
      # taking the canvas fill from it painted every light-vibe event on black.
      svg = render()
      # Lowercase because Svg.valid_hex normalises — assert what is emitted,
      # not what was passed in.
      assert svg =~ ~s|<rect width="1080" height="1920" fill="#f9f6f3"/>|
    end

    # Walk, Journey 35: a moss and orange race's poster, flyer and email header
    # stood on the house navy in Poppins, under a page whose name was Teko.
    test "the plate is dark in the event's own hue, and the name is in its heading font" do
      moss = %{"accent" => "#E8622A", "surface" => "#1F2A1C", "mode" => "dark"}
      plate = Motif.Frame.photo(moss).panel
      house = Motif.Frame.photo().panel

      refute plate == house
      assert Motif.Palette.relative_luminance(plate) < 0.03, "still a dark plate – the contrast guarantee stands"
      assert Motif.Frame.photo(%{"accent" => "#E8622A", "mode" => "light"}).panel |> Motif.Palette.relative_luminance() < 0.03

      build = %{raw_code: Jason.encode!(%{"theme" => %{"heading_font" => "Teko"}}), title_font: nil}
      assert Autogenesis.ShareCard.heading_font(build) == "Teko"
      assert Autogenesis.ShareCard.heading_font(%{raw_code: "{}", title_font: "Lora"}) == "Lora"
    end

    test "a poster with nothing to say still renders" do
      svg = render(%{kicker: nil, details: [], pulse: nil, url: nil, icon_spec: nil})

      assert svg =~ "Sunshine"
      assert length(String.split(svg, "<svg")) == 2
      refute svg =~ "mimi-apps"
    end

    test "the plate is drawn under every word and above the artwork" do
      svg = render()
      plate = Motif.Frame.photo()[:panel]

      # Order matters: artwork, then the plate, then the type.
      [_, after_plate] = String.split(svg, ~s|fill="#{plate}"|, parts: 2)
      assert after_plate =~ "Sunshine"
    end
  end

  describe "fitting a title" do
    test "a short title takes the largest size and one line" do
      assert {112, ["Bake Sale"]} = Svg.fit_title("Bake Sale")
    end

    test "a long title steps down rather than overflowing" do
      {size, lines} =
        Svg.fit_title("A Very Long Event Title That Definitely Wraps Over Several Lines")

      assert size < 112
      assert length(lines) <= 3
    end

    test "a title too long for three lines is ellipsized, never clipped" do
      {_size, lines} = Svg.fit_title(String.duplicate("Interminable ", 24))

      assert length(lines) == 3
      assert List.last(lines) =~ "…"
    end

    test "an empty title is a poster, not a crash" do
      assert {_, [""]} = Svg.fit_title("")
    end
  end

  describe "the poster URL" do
    test "signs a build id and reads it back" do
      url = SharePoster.poster_url(4242)
      assert url =~ "/share/poster/"

      token =
        url |> String.split("/share/poster/") |> List.last() |> String.replace_suffix(".png", "")

      assert {:ok, 4242} = SharePoster.poster_build_id(token)
    end

    test "is DETERMINISTIC, so the same event always has the same picture URL" do
      # signed_at: 0 on purpose. Phoenix.Token stamps the current time by
      # default, which would mint a new URL on every read and defeat every
      # cache between here and whatever the host posts it to.
      assert SharePoster.poster_url(7) == SharePoster.poster_url(7)
    end

    test "takes a build or a bare id, and returns nil for neither" do
      assert SharePoster.poster_url(%{id: 9}) == SharePoster.poster_url(9)
      assert SharePoster.poster_url(nil) == nil
      assert SharePoster.poster_url("9") == nil
    end

    test "anything that is not a real token is refused" do
      assert {:error, _} = SharePoster.poster_build_id("nonsense")
      assert {:error, :invalid} = SharePoster.poster_build_id(nil)
    end
  end

  describe "the filename" do
    test "names the event, so a camera roll is not full of poster.png" do
      assert SharePoster.filename(%{id: 1, title: "Sunshine Class Bake Sale"}) ==
               "sunshine-class-bake-sale-poster.png"
    end

    test "falls back to the id when the title has no letters in it" do
      assert SharePoster.filename(%{id: 12, title: "!!!"}) == "event-12-poster.png"
      assert SharePoster.filename(%{id: 13, title: nil}) == "event-poster.png"
    end
  end

  describe "the gallery's artwork" do
    test "every offerable template that declares a motif has a painted card" do
      # The gallery drew an emoji on a brand tile while 67 hand-authored
      # drawings sat unused two fields away. This is the guard that a template
      # cannot ship artwork the shelf then fails to show.
      art = Templates.gallery_art()

      missing =
        for %{"slug" => slug} <- Templates.list_summaries(),
            template = Templates.get_by_slug(slug),
            is_map(template["motif"]),
            not Map.has_key?(art, slug),
            do: slug

      assert missing == [],
             "offerable templates with a motif and no gallery card: #{inspect(missing)}"
    end

    test "a card is painted, not left carrying role names" do
      art = Templates.gallery_art()
      {_slug, entry} = Enum.at(art, 0)

      assert entry["card"] =~ "<svg"
      assert entry["accent"] =~ ~r/^#[0-9A-Fa-f]{6}$/

      for role <- Motif.Palette.roles() do
        refute entry["card"] =~ ~s|"#{role}"|
      end
    end

    test "no gallery card uses an SVG pattern" do
      # flutter_svg does not implement <pattern>, and a rect referencing one
      # takes the WHOLE document down rather than that one rect. These are
      # drawn by the CLIENT, so this is the surface where it matters.
      for {slug, entry} <- Templates.gallery_art() do
        refute entry["card"] =~ "<pattern", "#{slug}'s gallery card carries a pattern"
      end
    end

    test "is memoized, and the memo is the same bytes" do
      assert Templates.gallery_art() == Templates.gallery_art()
    end
  end
end
