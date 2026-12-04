defmodule Autogenesis.CoverFocusTest do
  @moduledoc """
  THE POINT OF THE HOST'S PHOTO EVERY CROP KEEPS (owner, Sep 27 2026: "build
  both" – automatic, and the host's own drag). Pinned: the automatic look
  writes a point for the cover it read; it never overwrites the host's; a new
  picture never wears the old one's point; the host's point is clamped and
  can be handed back; the app is sent the point with the artwork and the home
  card.

  The finder (`:cover_focus_finder`) and the download (`:cover_focus_fetch`)
  are the stubs – libvips runs in production only.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{CoverFocus, Motif, Repo, Sandbox}

  import Ecto.Query

  @pexels "https://images.pexels.com/photos/1/p.jpeg?auto=compress&cs=tinysrgb&h=650&w=940"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    test = self()

    Application.put_env(:autogenesis, :cover_focus_fetch, fn url ->
      send(test, {:fetched, url})
      {:ok, "PIXELS"}
    end)

    Application.put_env(:autogenesis, :cover_focus_finder, fn "PIXELS" -> {:ok, {0.5, 0.82}} end)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :cover_focus_fetch)
      Application.delete_env(:autogenesis, :cover_focus_finder)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    :ok
  end

  defp build!(cover \\ @pexels) do
    # The rows outlive the run (auto sandbox), so the counter alone repeats.
    uniq = rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "focus-#{uniq}@example.com"})

    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "hoops",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "Pickup Basketball"
      })

    {:ok, b} = b |> Sandbox.Build.motif_changeset(%{cover_image: cover, motif_variant: "photo"}) |> Repo.update()
    b
  end

  defp fresh(b), do: Sandbox.get_build!(b.id)

  test "the automatic look finds a point for the cover it read" do
    b = build!()
    assert CoverFocus.for_build(b) == nil

    assert :ok = CoverFocus.run(b.id)
    assert_received {:fetched, url}
    assert url == Motif.cover_for(b)

    assert CoverFocus.for_build(fresh(b)) == %{"x" => 0.5, "y" => 0.82}
    assert CoverFocus.set_by(fresh(b)) == "auto"
    assert Motif.artwork(fresh(b))["cover_focus"] == %{"x" => 0.5, "y" => 0.82}
  end

  test "the host's point is never overwritten by the automatic look" do
    b = build!()
    {:ok, attrs} = CoverFocus.host_attrs(b, {0.2, 0.3})
    {:ok, _} = b |> Sandbox.Build.motif_changeset(attrs) |> Repo.update()

    CoverFocus.run(b.id)
    refute_received {:fetched, _}
    assert CoverFocus.for_build(fresh(b)) == %{"x" => 0.2, "y" => 0.3}
    assert CoverFocus.set_by(fresh(b)) == "host"
  end

  test "a new picture never wears the old one's point" do
    b = build!()
    CoverFocus.run(b.id)
    {:ok, b2} = fresh(b) |> Sandbox.Build.motif_changeset(%{cover_image: "https://images.pexels.com/photos/2/q.jpeg?w=940"}) |> Repo.update()

    assert CoverFocus.for_build(b2) == nil
    assert CoverFocus.set_by(b2) == nil
  end

  test "the host's point is clamped to the picture, and can be handed back" do
    b = build!()
    assert {:ok, %{cover_focus: %{"x" => x, "y" => y, "by" => "host"}}} = CoverFocus.host_attrs(b, {3, -1})
    assert {x, y} == {1.0, 0.0}
    assert {:ok, %{cover_focus: nil}} = CoverFocus.host_attrs(b, :auto)
    assert {:error, _} = CoverFocus.host_attrs(b, nil)

    {:ok, bare} = fresh(b) |> Sandbox.Build.motif_changeset(%{cover_image: ""}) |> Repo.update()
    assert {:error, _} = CoverFocus.host_attrs(bare, {0.5, 0.5})
  end

  test "without a finder nothing is written and the crop stays centred" do
    Application.put_env(:autogenesis, :cover_focus_finder, fn _ -> :error end)
    b = build!()
    CoverFocus.run(b.id)
    assert CoverFocus.for_build(fresh(b)) == nil
  end

  test "the home card carries the point when its face is the cover" do
    b = build!()
    CoverFocus.run(b.id)
    art = Autogenesis.Archive.art(fresh(b))
    assert art["photo"] == Motif.cover_for(b)
    assert art["focus"] == %{"x" => 0.5, "y" => 0.82}
    assert art["aspect"] == 2.0
  end

  # The share card, the poster and the email image (Sep 27 2026): the same
  # crop the app makes – placed by hand, because an SVG slice anchors to nine
  # spots only.
  describe "the shareables" do
    test "a picture's size is read from its own header" do
      png = <<0x89, "PNG", 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", 1733::32, 1300::32, 8, 2, 0, 0, 0>>
      gif = <<"GIF89a", 640::little-16, 480::little-16, 0>>
      jpeg = <<0xFF, 0xD8, 0xFF, 0xE0, 0, 16, "JFIF", 0, 1, 1, 0, 0, 1, 0, 1, 0, 0, 0xFF, 0xC0, 0, 17, 8, 1300::16, 1733::16, 3>>
      vp8x = <<"RIFF", 0::32, "WEBP", "VP8X", 10::little-32, 0::32, 1732::little-24, 1299::little-24>>

      assert Autogenesis.ImageSize.of(png) == {:ok, {1733, 1300}}
      assert Autogenesis.ImageSize.of(gif) == {:ok, {640, 480}}
      assert Autogenesis.ImageSize.of(jpeg) == {:ok, {1733, 1300}}
      assert Autogenesis.ImageSize.of(vp8x) == {:ok, {1733, 1300}}
      assert Autogenesis.ImageSize.of("not a picture") == :error
    end

    test "the crop splits the overflow at the point, as the app's alignment does" do
      # A 4:3 picture on a 1200x630 card: it overflows only down.
      place = %{x: 0.5, y: 0.0, w: 1200, h: 900}
      assert CoverFocus.cover_rect(place, 1200, 630) == {0.0, 0.0, 1200.0, 900.0}
      {_, y, _, h} = CoverFocus.cover_rect(%{place | y: 1.0}, 1200, 630)
      assert y == 630 - h, "the bottom of the picture on the card"
      {_, y, _, _} = CoverFocus.cover_rect(%{place | y: 0.5}, 1200, 630)
      assert y == (630 - 900) / 2, "the centre, as before"
    end

    test "a card with a pointed cover places it; without a point it stays centred" do
      b = build!()
      png = <<0x89, "PNG", 13, 10, 26, 10, 0, 0, 0, 13, "IHDR", 800::32, 600::32, 8, 2, 0, 0, 0>>
      spec = {:image_cover, "data:image/png;base64," <> Base.encode64(png)}

      assert CoverFocus.placement(spec, b) == nil
      CoverFocus.run(b.id)
      assert CoverFocus.placement(spec, fresh(b)) == %{x: 0.5, y: 0.82, w: 800, h: 600, zoom: 1.0}

      svg = Autogenesis.ShareCard.Svg.render(%{
        title: "Pickup Basketball", signature: nil, title_family: "Inter", sig_family: "Inter",
        icon_spec: nil, kicker: nil, chip: nil, pulse: nil, progress: nil, accent: "#B7520A",
        wordmark: false, motif: nil, frame: Autogenesis.Motif.Frame.photo(), display: nil,
        cover: spec, cover_place: CoverFocus.placement(spec, fresh(b)), attribution: nil
      })

      assert svg =~ ~s|preserveAspectRatio="none"|
      refute svg =~ ~s|<image x="0" y="0"|
    end
  end

  test "setting a cover asks for its point" do
    b = build!("")
    assert {:ok, _} = Autogenesis.Cover.set(b, %{"url" => ""})
    refute CoverFocus.for_build(fresh(b))
    # Queued, not run, in tests (queues are off): the job is there.
    b = build!()
    CoverFocus.ensure(b)
    assert Repo.exists?(from(j in Oban.Job, where: j.worker == "Autogenesis.Workers.CoverFocus" and fragment("?->>'build_id' = ?", j.args, ^to_string(b.id))))
  end
end
