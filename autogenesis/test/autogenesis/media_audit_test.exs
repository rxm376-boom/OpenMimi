defmodule Autogenesis.MediaAuditTest do
  @moduledoc """
  MEDIA-AUDIT (Sep 28 2026) – the pieces with no older test file to live in:
  a stock photo's credit (U6), the picture in a push (U8), and the thumbnail
  address a push uses.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Accounts, Cover, Motif, Push, Repo, Sandbox, Uploads}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  @raw ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp event do
    {:ok, u} = Accounts.register_user(%{email: "media-#{unique()}@example.com"})
    {:ok, b} = Sandbox.create_build(%{prompt: "Picnic", raw_code: @raw, owner_id: u.id, title: "Picnic"})
    b
  end

  # The picker's own token, as `PicturePicker.search/3` signs it.
  defp pick_token(build, url, provider, credit) do
    Phoenix.Token.sign(AutogenesisWeb.Endpoint, "picture_pick", %{
      "u" => url,
      "b" => build.id,
      "p" => provider,
      "c" => credit
    })
  end

  describe "a stock photo's photographer (U6)" do
    test "a picked Pexels photo keeps its photographer, and the event names them" do
      build = event()
      url = "https://images.pexels.com/photos/2/pexels-photo-2.jpeg?auto=compress&w=1880"

      {:ok, updated} = Cover.set(build, %{"pick" => pick_token(build, url, "pexels", "Ana Lima")})

      assert updated.cover_credit == %{"name" => "Ana Lima", "provider" => "pexels"}
      assert Motif.artwork(updated)["cover_credit"] == %{"name" => "Ana Lima", "provider" => "pexels"}
    end

    test "a GIF owes no photographer (GIPHY's own mark covers it), and a new cover drops the old credit" do
      build = event()
      photo = "https://images.pexels.com/photos/3/pexels-photo-3.jpeg"
      {:ok, build} = Cover.set(build, %{"pick" => pick_token(build, photo, "pexels", "Ana Lima")})
      assert build.cover_credit

      gif = "https://media.giphy.com/media/abc/giphy.gif"
      {:ok, build} = Cover.set(build, %{"pick" => pick_token(build, gif, "giphy", "someone")})
      assert build.cover_credit == nil
      assert Motif.artwork(build)["cover_credit"] == nil
    end

    test "a token signed for another event is refused" do
      build = event()
      other = event()
      token = pick_token(other, "https://images.pexels.com/photos/4/x.jpeg", "pexels", "Ana")
      assert {:error, _} = Cover.set(build, %{"pick" => token})
      refute Repo.one(from b in Sandbox.Build, where: b.id == ^build.id, select: b.cover_credit)
    end
  end

  describe "a picture in the notification (U8)" do
    test "an image goes to Android and the web, and APNs is told it may change the payload" do
      m = Push.message("tok", "Picnic", "Sam added 3 photos", image: "https://api.example.com/files/k.jpg?w=640")

      assert m.notification.image == "https://api.example.com/files/k.jpg?w=640"
      assert m.apns.payload.aps[:"mutable-content"] == 1
      assert m.apns.fcm_options.image == "https://api.example.com/files/k.jpg?w=640"
      assert m.webpush.notification.image == "https://api.example.com/files/k.jpg?w=640"
    end

    test "a collapse tag and an image live side by side" do
      m = Push.message("tok", "Picnic", "line", tag: "chat:1", image: "https://x.test/a.png")
      assert m.apns.headers["apns-collapse-id"] == "chat:1"
      assert m.apns.fcm_options.image == "https://x.test/a.png"
    end

    test "no image, or anything that is not https, sends the words alone" do
      refute Map.has_key?(Push.message("tok", "t", "b").notification, :image)
      refute Map.has_key?(Push.message("tok", "t", "b", image: "http://x.test/a.png").notification, :image)
    end
  end

  test "an upload's thumbnail address is the one width the proxy serves" do
    url = Uploads.file_url("prompt-uploads/1/abc-cake.jpg")
    assert Uploads.thumb_url(url) == url <> "?w=#{Uploads.thumb_width()}"
  end

  describe "the viewing size (S1)" do
    test "two made sizes, neither of them a source for another" do
      key = "prompt-uploads/1/abc-cake.jpg"
      assert Uploads.thumb_widths() == [640, 1280]
      assert Uploads.thumbable?(key)
      refute Uploads.thumbable?(Uploads.thumb_key(key, 640))
      refute Uploads.thumbable?(Uploads.thumb_key(key, 1280))
      assert Uploads.original_key(Uploads.thumb_key(key, 1280)) == key
      assert Uploads.original_key(Uploads.thumb_key(key, 640)) == key
    end

    test "the proxy answers the closed list of widths and no other" do
      key = "prompt-uploads/1/abc-cake.jpg"
      assert AutogenesisWeb.FileController.thumbnail_request?(%{"w" => "640"}, key)
      assert AutogenesisWeb.FileController.thumbnail_request?(%{"w" => "1280"}, key)
      refute AutogenesisWeb.FileController.thumbnail_request?(%{"w" => "900"}, key)
      refute AutogenesisWeb.FileController.thumbnail_request?(%{}, key)
    end

    test "direct media is off unless switched on" do
      assert Uploads.direct_thumb_url("prompt-uploads/1/abc-cake.jpg", 640) == :off
    end
  end

  describe "Bold by default for a party (V1)" do
    @drawing %{"id" => "x", "layers" => []}

    test "a gathering or a day-of event with a drawing opens Bold" do
      assert Motif.variant_for(%{motif: @drawing, archetype: "gathering"}) == "subject"
      assert Motif.variant_for(%{motif: @drawing, archetype: "day_of"}) == "subject"
    end

    test "a series, a trip and a vote keep the drawing's own suggestion" do
      assert Motif.variant_for(%{motif: @drawing, archetype: "series"}) == "ground"
      assert Motif.variant_for(%{motif: @drawing, archetype: "trip"}) == "ground"
      assert Motif.variant_for(%{motif: @drawing, archetype: "decision"}) == "ground"
    end

    test "the host's choice wins, and there is nothing to be bold with without a drawing" do
      assert Motif.variant_for(%{motif: @drawing, archetype: "gathering", motif_variant: "ground"}) == "ground"
      assert Motif.variant_for(%{archetype: "gathering"}) == "ground"
    end
  end

  describe "the drawing, not its frame (V2)" do
    @fig ~s|<g><rect x="100" y="30" width="100" height="40" fill="accent"/></g>|
    @tile ~s|<g><rect width="8" height="8" fill="surface-alt"/></g>|

    defp spec(fit) do
      layer = %{"role" => "figure_wide", "kind" => "scale", "box" => %{"w" => 300, "h" => 100}, "svg" => @fig}
      layer = if fit, do: Map.put(layer, "fit", fit), else: layer
      ground = %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 160, "h" => 160}, "svg" => @tile}
      {:ok, spec} = Motif.parse(%{"id" => "t", "vibe" => "citrus-startup", "layers" => [ground, layer]})
      spec
    end

    test "a measured figure is composed from its bounds, so it fills its banner" do
      [%{"aspect" => framed}] = Motif.hero_figures(spec(nil), "subject") |> Enum.filter(&(&1["aspect"] > 2))
      [%{"aspect" => drawn}] = Motif.hero_figures(spec(%{"x" => 100, "y" => 30, "w" => 100, "h" => 40}), "subject")
      assert framed == 3.0
      # 100x40 plus air all round: the drawing's own shape, not the frame's.
      assert_in_delta drawn, (100 + 12) / (40 + 12), 0.01
    end

    test "bounds outside the box are dropped, never trusted" do
      refute Enum.any?(spec(%{"x" => 250, "y" => 0, "w" => 200, "h" => 40})["layers"], &Map.has_key?(&1, "fit"))
    end

    test "resvg's query line is read" do
      assert {:ok, %{"x" => 77.44, "w" => 147.04}} = Autogenesis.Motif.Bounds.parse("mimi-fig,77.44,26.08,147.04,47.84\n")
      assert :error = Autogenesis.Motif.Bounds.parse("other,1,2,3,4")
    end
  end

  test "a square photo is drawn square everywhere (V3)" do
    assert "square" in Motif.cover_heights()
    assert Motif.cover_aspect(%{cover_height: "square"}) == 1.0
  end

  describe "the photo's own shape (owner, Sep 28 2026)" do
    test "each kind of picture gets the step nearest its proportions" do
      assert Motif.nearest_step(0.75) == "square"
      assert Motif.nearest_step(1.0) == "square"
      assert Motif.nearest_step(4 / 3) == "tall"
      assert Motif.nearest_step(1.5) == "tall"
      assert Motif.nearest_step(16 / 9) == "medium"
      assert Motif.nearest_step(2.4) == "medium"
      assert Motif.nearest_step(3.5) == "short"
      assert Motif.nearest_step(nil) == "medium"
    end

    test "unchosen follows the photo; the host's choice wins; auto is what the sheet lights" do
      portrait = %{cover_ratio: 0.75, cover_image: "https://x.test/p.jpg", motif_variant: "photo"}
      assert Motif.cover_aspect(portrait) == 1.0
      assert Motif.artwork(portrait)["cover_height"] == "auto"
      assert Motif.artwork(portrait)["cover_aspect"] == 1.0

      chosen = Map.put(portrait, :cover_height, "medium")
      assert Motif.cover_aspect(chosen) == 2.0
      assert Motif.artwork(chosen)["cover_height"] == "medium"

      # A cover from before the shape was read: 2:1, as every photo was.
      assert Motif.cover_aspect(%{cover_image: "https://x.test/p.jpg"}) == 2.0
    end

    test "setting a picture reads its shape from its header" do
      Application.put_env(:autogenesis, :cover_shape_fetch, fn _ ->
        {:ok, <<0x89, "PNG", 0::96, 300::32, 400::32, 0, 0, 0, 0>>}
      end)

      on_exit(fn -> Application.put_env(:autogenesis, :cover_shape_fetch, :off) end)

      build = event()
      url = "https://media.giphy.com/media/abc/giphy.gif"
      {:ok, updated} = Cover.set(build, %{"pick" => pick_token(build, url, "giphy", "")})

      assert updated.cover_ratio == 0.75
      assert Motif.cover_aspect(updated) == 1.0

      {:ok, cleared} = Cover.set(updated, %{"url" => ""})
      assert cleared.cover_ratio == nil
    end

    test "Ask Mimi can hand the shape back to the photo" do
      build = %{event() | cover_image: "https://x.test/p.jpg", motif_variant: "photo", cover_height: "tall"}
      assert {:ok, %{"height" => "auto"}} = Autogenesis.HostCard.card("artwork", "height=auto", build)
    end
  end

  describe "the QR code and the flyer (U3)" do
    test "a code is drawn on a light tile, as one path" do
      m = Autogenesis.QrCode.markup("https://mimi.example/rosas/taco-tuesday", 10, 20, 216)
      assert m =~ "translate(10,20)"
      assert m =~ ~s(fill="#FFFFFF")
      assert length(Regex.scan(~r/<path /, m)) == 1
    end

    test "the poster carries the code, the flyer a bigger one on its own paper" do
      base = %{title: "Taco Tuesday", url: "https://mimi.example/r/t", qr: "https://mimi.example/r/t"}
      poster = Autogenesis.SharePoster.Svg.render(base)
      flyer = Autogenesis.SharePoster.Svg.render(Map.merge(base, %{width: 1240, height: 1754, print: true}))
      assert poster =~ ~s(viewBox="0 0 1080 1920")
      assert poster =~ "Scan to open"
      assert flyer =~ ~s(viewBox="0 0 1240 1754")
      assert flyer =~ ~s(<rect width="300" height="300")
    end

    test "the flyer's address is the poster's token with the paper named" do
      assert Autogenesis.SharePoster.flyer_url(42, :a4) =~ ~r{/share/flyer/.+-a4\.png$}
      assert Autogenesis.SharePoster.flyer_url(42, :letter) =~ ~r{/share/flyer/.+-letter\.png$}
      assert Autogenesis.SharePoster.flyer_url(42, :poster) == nil
    end
  end

  describe "one render per picture (S2)" do
    test "callers asking for the same picture at once share one render" do
      parent = self()
      key = "share-cards/test/#{unique()}.png"

      render = fn ->
        send(parent, :rendered)
        Process.sleep(150)
        {:ok, "png"}
      end

      results =
        1..5
        |> Enum.map(fn _ -> Task.async(fn -> Autogenesis.ShareArt.cached(key, render) end) end)
        |> Enum.map(&Task.await(&1, 5_000))

      assert Enum.all?(results, &(&1 == {:ok, "png"}))
      assert_received :rendered
      refute_received :rendered
    end
  end

  test "the effect is kept in the theme, from its closed list (U5)" do
    assert Autogenesis.ThemeTokenValidator.sanitize_theme(%{"effect" => "confetti", "effect_emoji" => "🎉"}) ==
             %{"effect" => "confetti", "effect_emoji" => "🎉"}

    assert Autogenesis.ThemeTokenValidator.sanitize_theme(%{"effect" => "fireworks"}) == %{}
  end
end
