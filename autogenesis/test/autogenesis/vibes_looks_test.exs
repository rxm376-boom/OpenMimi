defmodule Autogenesis.VibesLooksTest do
  use ExUnit.Case, async: true

  alias Autogenesis.Vibes

  # The host-picked LOOKS (six families behind "Pick a look", with a fence in
  # expand_ast) were removed with the picker – CLEANUP-PLAN §9 row 5. What
  # these guarded that still matters: the model is shown the whole registry,
  # and the vibe pass lands where it always did.

  describe "the menu the model is shown" do
    test "is the whole registry, one line per preset" do
      assert length(String.split(Vibes.menu_block(), "\n")) == length(Vibes.ids())
    end
  end

  describe "expand_ast" do
    setup do
      Process.put(:gen_mode, :generate)
      :ok
    end

    test "the model's pick and the default are exactly what they were" do
      assert Vibes.expand_ast(%{"vibe" => "neon-arcade"})["theme"] == Vibes.expand("neon-arcade")
      assert Vibes.expand_ast(%{})["theme"] == Vibes.expand(Vibes.default_id())
    end
  end
end
