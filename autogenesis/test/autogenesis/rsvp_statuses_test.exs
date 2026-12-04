defmodule Autogenesis.RsvpStatusesTest do
  @moduledoc """
  What each roster row says about its person's answer, per viewer. The rule
  that matters is the pending one: an answer waiting on the host is the
  host's to see, and to anyone else that person has not answered.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Rsvps
  alias Autogenesis.Sandbox.Rsvp

  defp row(key, status, opts \\ []) do
    %Rsvp{
      member_key: key,
      status: status,
      plus_ones: Keyword.get(opts, :plus_ones, 0),
      approval: Keyword.get(opts, :approval),
      item_key: Keyword.get(opts, :item_key, "")
    }
  end

  test "admitted answers show as themselves, with plus-ones" do
    rows = [row("1", "going", plus_ones: 2), row("tok-a", "maybe"), row("2", "no", approval: "approved")]

    assert Rsvps.statuses(rows, false) == %{
             "1" => %{"rsvp" => "going", "plus_ones" => 2},
             "tok-a" => %{"rsvp" => "maybe", "plus_ones" => 0},
             "2" => %{"rsvp" => "no", "plus_ones" => 0}
           }
  end

  test "a pending answer is 'pending' to a host and absent to everyone else" do
    rows = [row("3", "going", approval: "pending")]

    assert Rsvps.statuses(rows, true) == %{"3" => %{"rsvp" => "pending", "plus_ones" => 0}}
    assert Rsvps.statuses(rows, false) == %{}
  end

  test "a declined answer shows to nobody, host included" do
    rows = [row("4", "going", approval: "declined")]

    assert Rsvps.statuses(rows, true) == %{}
    assert Rsvps.statuses(rows, false) == %{}
  end

  test "session rows are not the event's answer" do
    assert Rsvps.statuses([row("5", "going", item_key: "run-1")], true) == %{}
  end
end
