defmodule Autogenesis.CoverTintTest do
  @moduledoc """
  COVER-PLAN §5 (owner, Sep 28 2026): the cover's zoom about its point, and
  its tint in the event's colours – one answer for every surface. The app's
  `cover_plan_test.dart` pins the same colours for the same accent, so the two
  sides cannot drift apart.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{CoverFocus, CoverTint, Motif, Repo, Sandbox, ThemeTokenValidator}

  @cover "https://images.pexels.com/photos/1/p.jpeg?auto=compress&cs=tinysrgb&h=650&w=940"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp build!(theme \\ %{"accent" => "#D9620E", "accent2" => "#D6337A"}) do
    uniq = rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "tint-#{uniq}@example.com"})

    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "hoops",
        raw_code: Jason.encode!(%{"theme" => theme, "screens" => %{}}),
        owner_id: owner.id,
        title: "Pickup Basketball"
      })

    {:ok, b} = b |> Sandbox.Build.motif_changeset(%{cover_image: @cover, motif_variant: "photo"}) |> Repo.update()
    b
  end

  defp fresh(b), do: Sandbox.get_build!(b.id)

  describe "the tint" do
    test "off unless the theme asks, and its colours are the event's own – the app pins the same" do
      assert CoverTint.colours(%{"accent" => "#D9620E"}) == nil
      assert CoverTint.colours(%{"accent" => "#D9620E", "cover_tint" => ""}) == nil
      assert CoverTint.colours(%{"accent" => "#D9620E", "cover_tint" => 0}) == nil

      assert CoverTint.colours(%{"accent" => "#D9620E", "accent2" => "#D6337A", "cover_tint" => 0.8}) ==
               %{"strength" => 0.8, "shadow" => "#361804", "highlight" => "#e47aa9"}
    end

    test "at no strength the matrix is the picture itself" do
      m = CoverTint.matrix(%{"strength" => 0.0, "shadow" => "#000000", "highlight" => "#ffffff"})
      assert m == [1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0]
    end

    test "all the way, black goes to the shadow and white to the highlight" do
      tint = %{"strength" => 1.0, "shadow" => "#000000", "highlight" => "#ffffff"}
      [r1, r2, r3, _, r0 | _] = CoverTint.matrix(tint)
      # white (1, 1, 1) → 1; black (0, 0, 0) → the shadow's 0
      assert_in_delta r1 + r2 + r3 + r0, 1.0, 1.0e-9
      assert r0 == 0.0
    end

    test "the share card, the poster and the email draw the cover through it" do
      markup = Autogenesis.ShareCard.Svg.tinted(~s|<image href="x"/>|, CoverTint.colours(%{"accent" => "#D9620E", "cover_tint" => 1}))
      assert markup =~ ~s|<feColorMatrix type="matrix"|
      assert markup =~ ~s|<g filter="url(#cover_tint)"><image href="x"/></g>|
      assert Autogenesis.ShareCard.Svg.tinted(~s|<image href="x"/>|, nil) == ~s|<image href="x"/>|
      assert Autogenesis.ShareCard.Svg.tinted("", CoverTint.colours(%{"accent" => "#D9620E", "cover_tint" => 1})) == ""
    end

    test "the cover's blur behind the page, the home card and the loading screen are tinted alike" do
      b = build!(%{"accent" => "#D9620E", "accent2" => "#D6337A", "cover_tint" => 0.8})
      tint = %{"strength" => 0.8, "shadow" => "#361804", "highlight" => "#e47aa9"}
      assert Autogenesis.Ground.for_build(b)["tint"] == tint
      assert Autogenesis.Archive.art(b)["tint"] == tint
    end

    test "the theme keys are validated, and a complete saved look clears them" do
      assert ThemeTokenValidator.sanitize_theme(%{"cover_tint" => 1.4, "cover_motion" => "on"}) ==
               %{"cover_tint" => 1.0, "cover_motion" => "on"}

      assert ThemeTokenValidator.sanitize_theme(%{"cover_tint" => "loads", "cover_motion" => "wobble"}) == %{}
      assert Autogenesis.SavedLooks.complete(%{})["cover_tint"] == ""
      assert Autogenesis.SavedLooks.complete(%{})["cover_motion"] == ""
    end
  end

  describe "the zoom" do
    test "the host zooms in about the point, 1 to 3, and every surface is told" do
      b = build!()
      {:ok, attrs} = CoverFocus.host_attrs(b, {0.3, 0.6, 4.2})
      {:ok, _} = b |> Sandbox.Build.motif_changeset(attrs) |> Repo.update()

      assert CoverFocus.for_build(fresh(b)) == %{"x" => 0.3, "y" => 0.6, "zoom" => 3.0}
      assert Motif.artwork(fresh(b))["cover_focus"]["zoom"] == 3.0
      assert Autogenesis.Archive.art(fresh(b))["focus"]["zoom"] == 3.0
    end

    test "not zoomed is simply the point" do
      b = build!()
      {:ok, attrs} = CoverFocus.host_attrs(b, {0.3, 0.6, 1})
      {:ok, _} = b |> Sandbox.Build.motif_changeset(attrs) |> Repo.update()
      assert CoverFocus.for_build(fresh(b)) == %{"x" => 0.3, "y" => 0.6}
    end

    test "the cards zoom about the point, which stays where it was" do
      place = %{x: 0.25, y: 0.5, w: 1200, h: 900}
      {x1, y1, w1, h1} = CoverFocus.cover_rect(place, 1200, 630)
      {x2, y2, w2, h2} = CoverFocus.cover_rect(Map.put(place, :zoom, 2.0), 1200, 630)

      assert_in_delta w2, w1 * 2, 1.0e-9
      assert_in_delta h2, h1 * 2, 1.0e-9
      # The point's place on the card is the same, zoomed or not.
      assert_in_delta x1 + 0.25 * w1, x2 + 0.25 * w2, 1.0e-9
      assert_in_delta y1 + 0.5 * h1, y2 + 0.5 * h2, 1.0e-9
    end
  end

  defp framed!(x, y, zoom \\ nil) do
    b = build!()
    {:ok, attrs} = CoverFocus.host_attrs(b, {x, y, zoom})
    {:ok, _} = b |> Sandbox.Build.motif_changeset(attrs) |> Repo.update()
    fresh(b)
  end

  describe "Mimi frames the photo in the host's words (Ask Mimi)" do
    test "toward an edge, from where it is" do
      b = framed!(0.3, 0.6)
      assert {:ok, card} = Autogenesis.HostCard.card("artwork", "frame=top", b)
      assert card["focus"] == %{"x" => 0.3, "y" => 0.0, "zoom" => 1.0}
      assert [%{"from" => "Centred", "to" => "The top"}] = card["confirm"]["lines"]
    end

    test "zoom in a step, out a step, to a number, or not at all – capped at 3" do
      b = framed!(0.5, 0.5, 2.8)
      assert {:ok, %{"focus" => %{"zoom" => 3.0}}} = Autogenesis.HostCard.card("artwork", "zoom=in", b)
      assert {:ok, %{"focus" => %{"zoom" => 2.3}}} = Autogenesis.HostCard.card("artwork", "zoom=out", b)
      assert {:ok, %{"focus" => %{"zoom" => 1.0}}} = Autogenesis.HostCard.card("artwork", "zoom=none", b)
      assert {:ok, %{"focus" => %{"x" => 0.0, "zoom" => 1.5}}} = Autogenesis.HostCard.card("artwork", "frame=left; zoom=1.5", b)
    end

    test "back to Mimi's own look, only when the host had framed it" do
      assert {:ok, %{"focus" => "auto"}} = Autogenesis.HostCard.card("artwork", "frame=auto", framed!(0.2, 0.2))
      assert :same = Autogenesis.HostCard.card("artwork", "frame=auto", build!())
    end

    test "nothing to change is said, and anything else is refused in words" do
      b = framed!(0.5, 0.5)
      assert :same = Autogenesis.HostCard.card("artwork", "frame=centre", b)
      assert {:error, words} = Autogenesis.HostCard.card("artwork", "frame=diagonal", b)
      assert words =~ "top, bottom, left or right"
    end

    test "only for the host's own photo" do
      b = build!()
      {:ok, quiet} = b |> Sandbox.Build.motif_changeset(%{motif_variant: "none"}) |> Repo.update()
      assert {:error, words} = Autogenesis.HostCard.card("artwork", "frame=top", quiet)
      assert words =~ "your own photo"
    end
  end

  test "Mimi changing the tint or a moving cover is counted, with its door" do
    b = build!()
    before = %{"theme" => %{"accent" => "#D9620E"}}
    after_ast = %{"theme" => %{"accent" => "#D9620E", "cover_tint" => 0.6, "cover_motion" => "on"}}
    Autogenesis.PartLooks.track_changes(b.id, nil, before, after_ast, "mimi")

    import Ecto.Query

    events =
      Repo.all(
        from(e in "funnel_events",
          where: e.build_id == ^b.id and e.event in ["cover_tint_set", "cover_motion_set"],
          select: {e.event, e.props}
        )
      )
      |> Enum.sort()

    assert events == [
             {"cover_motion_set", %{"on" => "on", "door" => "mimi"}},
             {"cover_tint_set", %{"strength" => 0.6, "door" => "mimi"}}
           ]
  end
end
