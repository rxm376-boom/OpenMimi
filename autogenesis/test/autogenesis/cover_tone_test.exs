defmodule Autogenesis.CoverToneTest do
  @moduledoc """
  LIGHT OR DARK, BY THE PICTURE (COVER-PLAN §3, owner Sep 28 2026). Pinned:
  a host's app stores the cover's tone only for the live cover or the one
  waiting in the draft; it applies only while that picture is the cover (a
  new cover has none, and nothing had to be cleared); the app is sent it with
  the artwork; running the event again carries it with the cover.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{CoverTone, Motif, Repo, Sandbox}

  @cover "https://images.pexels.com/photos/1/p.jpeg?auto=compress&cs=tinysrgb&h=650&w=940"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp build!(cover \\ @cover) do
    uniq = rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "tone-#{uniq}@example.com"})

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

  test "the cover's tone is stored and sent with the artwork" do
    b = build!()
    assert CoverTone.tone_for(b) == nil
    assert Motif.artwork(b)["cover_tone"] == nil

    assert :ok = CoverTone.record(b.id, Motif.cover_for(b), "dark", [Motif.cover_for(b)])
    assert CoverTone.tone_for(fresh(b)) == "dark"
    assert Motif.artwork(fresh(b))["cover_tone"] == "dark"
  end

  test "only for a picture that is the cover, and only a real tone" do
    b = build!()
    assert {:error, "not_the_cover"} = CoverTone.record(b.id, "https://elsewhere.test/x.jpg", "dark", [Motif.cover_for(b)])
    assert {:error, "not_a_tone"} = CoverTone.record(b.id, Motif.cover_for(b), "grey", [Motif.cover_for(b)])
    assert CoverTone.tone_for(fresh(b)) == nil
  end

  test "a new cover has no tone until it is read – nothing had to be cleared" do
    b = build!()
    :ok = CoverTone.record(b.id, Motif.cover_for(b), "light", [Motif.cover_for(b)])

    {:ok, _} =
      fresh(b)
      |> Sandbox.Build.motif_changeset(%{cover_image: "https://images.pexels.com/photos/2/q.jpeg"})
      |> Repo.update()

    assert CoverTone.tone_for(fresh(b)) == nil
  end

  test "running the event again carries the tone with the cover" do
    b = build!()
    :ok = CoverTone.record(b.id, Motif.cover_for(b), "dark", [Motif.cover_for(b)])
    copy = build!(nil)

    {:ok, copied} =
      copy
      |> Sandbox.Build.motif_changeset(%{cover_image: fresh(b).cover_image, cover_tone: fresh(b).cover_tone, motif_variant: "photo"})
      |> Repo.update()

    assert CoverTone.tone_for(copied) == "dark"
  end

  defp with_theme(b, theme) do
    {:ok, b} = b |> Ecto.Changeset.change(%{raw_code: Jason.encode!(%{"theme" => theme})}) |> Repo.update()
    b
  end

  describe "every surface draws the event the way its page does" do
    test "a host who never chose gets the cover's tone; the host's own Mode wins" do
      b = build!() |> with_theme(%{"accent" => "#D9620E", "mode" => "light"})
      assert Autogenesis.ShareCard.theme_of(b)["mode"] == "light"

      :ok = CoverTone.record(b.id, Motif.cover_for(b), "dark", [Motif.cover_for(b)])
      assert Autogenesis.ShareCard.theme_of(fresh(b))["mode"] == "dark"

      hosts = fresh(b) |> with_theme(%{"accent" => "#D9620E", "mode" => "light", "mode_by" => "host"})
      assert Autogenesis.ShareCard.theme_of(hosts)["mode"] == "light"
    end

    test "not when the photo is not what the event opens on" do
      b = build!() |> with_theme(%{"mode" => "light"})
      :ok = CoverTone.record(b.id, Motif.cover_for(b), "dark", [Motif.cover_for(b)])
      {:ok, quiet} = fresh(b) |> Sandbox.Build.motif_changeset(%{motif_variant: "none"}) |> Repo.update()
      assert Autogenesis.ShareCard.theme_of(quiet)["mode"] == "light"
    end

    test "the home's artwork carries the tone for the opening screen" do
      b = build!()
      :ok = CoverTone.record(b.id, Motif.cover_for(b), "light", [Motif.cover_for(b)])
      assert Autogenesis.Archive.art(fresh(b))["tone"] == "light"
    end

    test "a draft's page background is worked out from the draft's tree" do
      b = build!()
      ast = %{"theme" => %{"background_source" => "art", "background_strength" => 0.4}}
      g = AutogenesisWeb.BuildChannel.Editing.draft_ground(fresh(b), ast)
      assert g["kind"] == "art"
      assert g["strength"] == 0.4
    end
  end

  test "Mimi setting a banner's colour is counted, with its door" do
    b = build!()
    band = fn fill -> %{"screens" => %{"home" => %{"type" => "Page", "children" => [Map.merge(%{"type" => "Band", "nid" => "n1"}, fill)]}}} end

    Autogenesis.PartLooks.track_changes(b.id, nil, band.(%{}), band.(%{"fill" => "own"}), "mimi")

    import Ecto.Query

    rows =
      Repo.all(
        from(e in "funnel_events",
          where: e.event == "banner_fill_set" and e.build_id == ^b.id,
          select: e.props
        )
      )

    assert [%{"fill" => "own", "door" => "mimi"}] = rows
  end
end
