defmodule Autogenesis.MotifBankNeutralTest do
  @moduledoc """
  When nothing the event said matches a drawing, a drawing of no particular
  thing leads (owner, Oct 1 2026) – the walk's Friendsgiving drew a book.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Motif.Bank

  @neutral ~w(confetti-fall star-drift terrazzo-chip)

  test "no keyword anywhere: a neutral drawing, for every seed" do
    for seed <- 1..40 do
      {chosen, _} = Bank.pick(%{title: "Quarterly sync", prompt: "the team sync, room 4", archetype: "gathering", seed: seed})
      assert chosen["id"] in @neutral, "seed #{seed} chose #{chosen["id"]}"
    end
  end

  test "a keyword still chooses its own drawing" do
    {chosen, _} = Bank.pick(%{title: "Book club", prompt: "book club on thursday", archetype: "series", seed: 7})
    assert chosen["id"] == "page-turn"

    {chosen, _} = Bank.pick(%{title: "Friendsgiving", prompt: "everyone brings a dish", archetype: "gathering", seed: 622})
    assert chosen["id"] == "terrazzo-chip"
  end
end
