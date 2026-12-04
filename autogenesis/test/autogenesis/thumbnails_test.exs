defmodule Autogenesis.ThumbnailsTest do
  @moduledoc """
  GRID THUMBNAILS (Sep 2026) — the half that runs without libvips or S3.

  libvips is a :prod-only dependency (no Windows build), so what is pinned
  here is the contract around it: which keys get a thumbnail and where it
  lives, that the ONE width is the only one the proxy honours, and that
  without libvips every door is a quiet no-op — which is what keeps
  development serving originals exactly as before. The render itself (the
  libvips call) cannot run on this machine and is not exercised here.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Thumbnails, Uploads}
  alias Autogenesis.Workers.Thumbnail

  @photo "prompt-uploads/7/1e1cc375-0cc0-4578-89d5-b2f99b2f98cd-Screenshot.png"

  describe "which uploads get one, and where it lives" do
    test "the thumbnail sits beside its original, named for the one width" do
      assert Uploads.thumb_width() == 640
      assert Uploads.thumb_key(@photo) == @photo <> ".w640.webp"
    end

    test "every image type the presign admits is a source" do
      for ext <- ~w(.png .jpg .jpeg .webp .gif .JPG) do
        assert Uploads.thumbable?("prompt-uploads/7/abc-photo" <> ext), ext
      end
    end

    test "a file that is not a picture is not" do
      for ext <- ~w(.pdf .csv .m4a .webm) do
        refute Uploads.thumbable?("prompt-uploads/7/abc-file" <> ext), ext
      end
    end

    test "a thumbnail is never a source for another thumbnail" do
      refute Uploads.thumbable?(Uploads.thumb_key(@photo))
    end

    test "outside the upload prefix, or climbing out of it, is refused" do
      refute Uploads.thumbable?("share-cards/7/card.png")
      refute Uploads.thumbable?("prompt-uploads/../secrets/photo.png")
      refute Uploads.thumbable?(nil)
    end
  end

  describe "without libvips (development and test)" do
    test "it says so" do
      refute Thumbnails.available?()
    end

    test "asking for a thumbnail is a no-op, not a queued job that can only fail" do
      assert Thumbnails.schedule(@photo, delay: 20) == :ok
    end

    test "render refuses rather than raising" do
      assert Thumbnails.render("not an image") == {:error, :unavailable}
    end

    test "a job that does run anyway cancels itself instead of retrying" do
      assert Thumbnail.perform(%Oban.Job{args: %{"key" => @photo}}) == {:cancel, :no_libvips}
      assert Thumbnail.perform(%Oban.Job{args: %{}}) == {:cancel, :bad_args}
    end

    test "the retry schedule is the wait for the client's upload" do
      assert Enum.map(1..4, &Thumbnail.backoff(%Oban.Job{attempt: &1})) == [30, 120, 600, 600]
    end
  end

  describe "the proxy honours exactly one width" do
    alias AutogenesisWeb.FileController

    test "?w=640 on an uploaded image is a thumbnail request" do
      assert FileController.thumbnail_request?(%{"w" => "640"}, @photo)
    end

    test "any other width, or none, is the original's route" do
      for params <- [%{}, %{"w" => "320"}, %{"w" => "641"}, %{"w" => "999999"}, %{"w" => "640px"}, %{"w" => ""}] do
        refute FileController.thumbnail_request?(params, @photo), inspect(params)
      end
    end

    test "the right width on something that is not an uploaded image is the original's route" do
      refute FileController.thumbnail_request?(%{"w" => "640"}, "prompt-uploads/7/abc-notes.pdf")
      refute FileController.thumbnail_request?(%{"w" => "640"}, Uploads.thumb_key(@photo))
      refute FileController.thumbnail_request?(%{"w" => "640"}, "share-cards/7/card.png")
    end
  end
end
