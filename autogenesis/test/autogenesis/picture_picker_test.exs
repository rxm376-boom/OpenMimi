defmodule Autogenesis.PicturePickerTest do
  @moduledoc """
  CREATE-PLAN §16 — the host's picture picker, the server half. No network:
  the normalizers are fed recorded provider shapes, and the pick door is
  exercised through `Cover.set/2`'s own validation.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.PicturePicker

  describe "a picked result is the only URL that gets through" do
    test "a token signed for this event verifies to its URL" do
      token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, "picture_pick", %{"u" => "https://images.pexels.com/p/1.jpg", "b" => 42})
      assert PicturePicker.verify_pick(token, 42) == {:ok, "https://images.pexels.com/p/1.jpg"}
    end

    test "the same token for another event does not" do
      token = Phoenix.Token.sign(AutogenesisWeb.Endpoint, "picture_pick", %{"u" => "https://x/1.jpg", "b" => 42})
      assert PicturePicker.verify_pick(token, 43) == :error
    end

    test "a token signed for anything else, or garbage, does not" do
      other = Phoenix.Token.sign(AutogenesisWeb.Endpoint, "something_else", %{"u" => "https://x/1.jpg", "b" => 42})
      assert PicturePicker.verify_pick(other, 42) == :error
      assert PicturePicker.verify_pick("not-a-token", 42) == :error
      assert PicturePicker.verify_pick(nil, 42) == :error
    end

    test "Cover.set refuses a bare URL and an expired or foreign pick" do
      build = %Autogenesis.Sandbox.Build{id: 7}
      assert {:error, _} = Autogenesis.Cover.set(build, %{"url" => "https://evil.example/x.jpg"})
      foreign = Phoenix.Token.sign(AutogenesisWeb.Endpoint, "picture_pick", %{"u" => "https://x/1.jpg", "b" => 8})
      assert {:error, "That picture has expired – search again."} = Autogenesis.Cover.set(build, %{"pick" => foreign})
    end
  end

  describe "the search's own refusals, before any provider" do
    test "an unknown tab" do
      assert {:error, _} = PicturePicker.search(%{id: 1}, 1, %{"tab" => "stickers", "query" => "cake"})
    end

    test "a named-thing tab with nothing named is an empty page, not a call" do
      assert {:ok, %{"results" => [], "more" => false}} =
               PicturePicker.search(%{id: 1}, 1, %{"tab" => "music", "query" => "  "})
    end

    test "nobody signed in cannot search" do
      assert {:error, _} = PicturePicker.search(%{id: 1}, nil, %{"tab" => "photos", "query" => "cake"})
    end
  end

  describe "providers normalize to one shape" do
    test "Pexels photographs" do
      body = %{
        "photos" => [
          %{"src" => %{"large" => "https://p/l.jpg", "medium" => "https://p/m.jpg"}, "photographer" => "Ana", "width" => 800, "height" => 600},
          %{"src" => %{}},
          %{"nope" => true}
        ]
      }

      assert [%{"url" => "https://p/l.jpg", "thumb" => "https://p/m.jpg", "credit" => "Ana", "provider" => "pexels"}] =
               PicturePicker.__normalize__("photos", body)
    end

    test "GIPHY gifs take the downsized cover and an animated thumbnail" do
      body = %{
        "data" => [
          %{
            "username" => "party",
            "images" => %{
              "downsized_medium" => %{"url" => "https://g/dm.gif"},
              "fixed_width_downsampled" => %{"url" => "https://g/fw.gif"},
              "fixed_width" => %{"url" => "https://g/fw2.gif", "width" => "200", "height" => "150"}
            }
          },
          %{"images" => %{}}
        ]
      }

      assert [%{"url" => "https://g/dm.gif", "thumb" => "https://g/fw.gif", "provider" => "giphy", "width" => 200, "height" => 150}] =
               PicturePicker.__normalize__("gifs", body)
    end
  end

  describe "the mood chips come from the event" do
    test "its own recognized words first, then its shape, then general moods" do
      moods = PicturePicker.moods(%{title: "Friendsgiving potluck", prompt: "dinner at mine", archetype: "gathering"})
      assert Enum.take(moods, 2) == ["potluck", "dinner"]
      assert "dinner party" in moods
      assert length(moods) <= 8
      assert moods == Enum.uniq(moods)
    end

    test "an event with nothing recognizable still gets chips" do
      assert PicturePicker.moods(%{title: "The usual", archetype: "series"}) |> length() > 0
    end
  end
end
