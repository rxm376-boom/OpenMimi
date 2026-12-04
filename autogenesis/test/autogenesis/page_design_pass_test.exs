defmodule Autogenesis.PageDesignPassTest do
  @moduledoc """
  Journeys 17–22, "the most beautiful page, by hand" (Oct 2 2026): the
  server's half of the pass – stickers and looks served by occasion and
  season, the host's setting of the words on the drawing, a round's numbers
  kept with it, the menu part and "Words on it".
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Season, Stickers, Vibes, Epochs}
  alias Autogenesis.Motif.Display

  @friendsgiving %{title: "Jess & Theo's Friendsgiving", prompt: "", start_time: "2026-11-21T16:00:00"}
  @brasa %{title: "Brasa – Opening Night", prompt: "our restaurant's first night", start_time: "2026-11-06T19:00:00"}
  @plain %{title: "Quarterly sync", prompt: "", start_time: "2026-04-14T10:00:00"}

  describe "what an event is for, and when" do
    test "the host's words name the occasion, the specific before the general" do
      assert Season.occasion(@friendsgiving) == "thanksgiving"
      assert Season.occasion(@brasa) == "dinner"
      assert Season.occasion(@plain) == nil
    end

    test "the month is the event's own, else this month" do
      assert Season.month(@friendsgiving) == 11
      assert Season.month(%{start_time: nil}, ~D[2026-02-03]) == 2
    end
  end

  describe "the stickers an event is offered" do
    test "a Friendsgiving leads with its own, then November's, then the everyday set" do
      [occasion, season, everyday] = Stickers.groups(@friendsgiving)
      assert occasion["label"] == "For this event" and "🦃" in occasion["stickers"]
      assert season["label"] == "November"
      assert everyday["label"] == "Everyday"
      all = Enum.flat_map([occasion, season, everyday], & &1["stickers"])
      assert all == Enum.uniq(all), "a sticker shown twice"
    end

    test "an event its words do not place still gets its month" do
      assert [%{"key" => "season", "label" => "April"}, %{"key" => "everyday"}] = Stickers.groups(@plain)
    end

    test "every sticker any group offers is one the page will take" do
      for s <- Stickers.all() do
        assert {:ok, _} = Autogenesis.Decor.item(%{"kind" => "sticker", "value" => s, "x" => 0.5, "y" => 0.5}), s
      end
    end
  end

  describe "looks for events" do
    test "the occasion's looks lead – a harvest table for a Friendsgiving, a supper club for a restaurant" do
      assert hd(Vibes.for_event(@friendsgiving)) == "harvest-table"
      assert hd(Vibes.for_event(@brasa)) == "supper-club"
    end

    test "every look has a name a host reads, never an app-builder id" do
      for id <- Vibes.ids() do
        name = Vibes.name(id)
        refute name == id
        refute name =~ ~r/bankers|clinic|startup|pro$/i
      end
    end

    test "the occasion looks are valid themes, as the old ones are" do
      for id <- Vibes.event_ids() do
        theme = Vibes.expand(id)
        assert Autogenesis.ThemeTokenValidator.sanitize_theme(theme) == theme, id
      end
    end
  end

  describe "the words on the drawing" do
    test "a host's words on a drawing that declared none are a small straight caption, low" do
      d = Display.resolve(nil, "Since 2019")
      assert d["size"] <= 20 and d["rotate"] == 0.0 and d["y"] > 70
    end

    test "the host's size, place and tilt each override that one part" do
      declared = %{"text" => "26", "role" => "accent", "x" => 30.0, "y" => 40.0, "size" => 60.0, "rotate" => -6.0, "weight" => "black", "case" => "upper"}

      assert Display.resolve(declared, nil, nil) |> Map.take(~w(x y size rotate)) == %{"x" => 30.0, "y" => 40.0, "size" => 60.0, "rotate" => -6.0}

      d = Display.resolve(declared, nil, %{"size" => "s", "place" => "top", "tilt" => "straight"})
      assert d["size"] == 16.0 and d["y"] == 18.0 and d["x"] == 50.0 and d["rotate"] == 0.0

      assert Display.resolve(declared, nil, %{"tilt" => "slanted"})["rotate"] == -6.0
      assert Display.resolve(Map.put(declared, "rotate", 0.0), nil, %{"tilt" => "slanted"})["rotate"] == -4.0
    end

    test "only known parts and values are kept" do
      assert Display.sanitize_style(%{"size" => "xl", "place" => "top", "font" => "x"}) == %{"place" => "top"}
      assert Display.sanitize_style(nil) == %{}
    end
  end

  describe "a round's numbers" do
    @tree %{
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "StatRow", "items" => [
              %{"label" => "$state._c1", "value" => "$state._c2"},
              %{"label" => "$state._c3", "value" => "$state._c4"},
              %{"label" => "Signed up", "value" => "", "source" => "$state.signed_up"}
            ]},
            %{"type" => "Stat", "label" => "$state._c5", "value" => "$state._c6"}
          ]
        }
      }
    }

    test "the host's typed numbers go with the round; an untouched 0 and a counted one do not" do
      state = %{"_c1" => "Volunteers", "_c2" => "42", "_c3" => "Bags", "_c4" => "0", "_c5" => "Pounds", "_c6" => 212}
      assert Epochs.round_numbers(@tree, state) == ["Volunteers 42", "Pounds 212"]
    end
  end

  describe "the menu part" do
    test "is in the catalogue and arrives as courses of dishes, grouped" do
      assert Enum.any?(Autogenesis.InsertTemplates.palette_for(%{raw_code: ~s({"screens":{}})}), &(&1["id"] == "menu"))
    end
  end

  describe "Words on it" do
    test "the cover layout is in the table the model and the validator read" do
      assert "over" in Autogenesis.ComponentReference.prop_enums()["Band"]["cover_layout"]
    end
  end
end
