defmodule Autogenesis.MediaSeedsTest do
  use ExUnit.Case, async: true

  alias Autogenesis.MediaSeeds

  @playlist "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"

  @ref %{
    "provider" => "spotify",
    "kind" => "playlist",
    "url" => @playlist,
    "embed_url" => "https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M",
    "title" => "Today's Top Hits"
  }

  # AT LEAST AS STRICT as MediaLink: it knows exactly one link and raises on
  # anything else, so a test cannot pass by resolving something it should not
  # have touched.
  defp resolver(test_pid) do
    fn
      @playlist, hint ->
        send(test_pid, {:resolved, @playlist, hint})
        {:ok, @ref}

      "https://example.com/nothing-here", _hint ->
        {:error, :unrecognized}

      other, _ ->
        raise "resolver called with #{inspect(other)}"
    end
  end

  defp page(state, card \\ %{"type" => "MediaCard", "bind" => "playlist", "variant" => "row"}) do
    %{
      "initial_screen" => "main",
      "state" => state,
      "screens" => %{"main" => %{"type" => "Page", "children" => [card]}}
    }
  end

  test "a pasted playlist link becomes the resolved card" do
    json = Jason.encode!(page(%{"playlist" => @playlist}))
    out = json |> MediaSeeds.resolve_json(resolver(self())) |> Jason.decode!()

    assert out["state"]["playlist"] == @ref
    assert_received {:resolved, @playlist, "music"}
  end

  test "an empty slot, a resolved card and a non-MediaCard key are left alone" do
    ast =
      page(%{"playlist" => %{}, "note" => @playlist})
      |> put_in(["screens", "main", "children"], [
        %{"type" => "MediaCard", "bind" => "playlist"},
        %{"type" => "Text", "content" => "$state.note"}
      ])

    assert MediaSeeds.resolve(ast, resolver(self())) == :unchanged
    assert MediaSeeds.resolve(page(%{"playlist" => @ref}), resolver(self())) == :unchanged
    refute_received {:resolved, _, _}
  end

  test "a link that does not resolve becomes the declared empty slot" do
    {:changed, out} = MediaSeeds.resolve(page(%{"playlist" => "https://example.com/nothing-here"}), resolver(self()))
    assert out["state"]["playlist"] == %{}
  end

  test "a string that is not a link stays exactly as written" do
    # Negative control for link?/1: the resolver raises on anything it does
    # not know, so reaching it here would fail the test loudly.
    assert MediaSeeds.resolve(page(%{"playlist" => "our summer playlist"}), resolver(self())) == :unchanged
    assert MediaSeeds.link?(@playlist)
    assert MediaSeeds.link?("open.spotify.com/playlist/abc")
    refute MediaSeeds.link?("our summer playlist")
    refute MediaSeeds.link?("")
  end

  test "a video slot asks for video, and a $state.-prefixed bind is read as its key" do
    card = %{"type" => "MediaCard", "bind" => "$state.playlist", "kind" => "video"}
    {:changed, _} = MediaSeeds.resolve(page(%{"playlist" => @playlist}, card), resolver(self()))
    assert_received {:resolved, @playlist, "video"}
  end

  test "fetches are capped per document" do
    cards = for i <- 1..5, do: %{"type" => "MediaCard", "bind" => "m#{i}"}
    state = Map.new(1..5, &{"m#{&1}", @playlist})
    ast = page(state) |> put_in(["screens", "main", "children"], cards)

    {:changed, out} = MediaSeeds.resolve(ast, resolver(self()))
    resolved = Enum.count(out["state"], fn {_k, v} -> v == @ref end)
    assert resolved == 3
    assert Enum.count(out["state"], fn {_k, v} -> v == @playlist end) == 2
  end

  test "fail-open: bad json and a crashing resolver return the input unchanged" do
    assert MediaSeeds.resolve_json("{not json", resolver(self())) == "{not json"

    json = Jason.encode!(page(%{"playlist" => @playlist}))
    boom = fn _, _ -> raise "network down" end
    out = json |> MediaSeeds.resolve_json(boom) |> Jason.decode!()
    # The per-slot rescue empties the slot rather than failing the build.
    assert out["state"]["playlist"] == %{}
  end
end
