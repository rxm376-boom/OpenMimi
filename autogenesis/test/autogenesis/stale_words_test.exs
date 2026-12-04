defmodule Autogenesis.StaleWordsTest do
  @moduledoc """
  WALK (Sep 23 2026): Taco Night moved to Wednesday September 23 and its pitch
  still read "Saturday October 10 at 7pm", above the new date. The pure
  rewrite first – every shape a date, a time and a place get written in, and
  the ones that must be left alone – then the offer against a real event:
  remembered on the move, shown on the save, written only on the host's tap,
  gone once they decide.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Sandbox, StaleWords}

  @was %{"date" => "2026-10-10", "start_time" => "19:00", "venue" => "my place"}
  @now %{"date" => "2026-09-23", "start_time" => "19:00", "venue" => "my place"}

  defp rw(text, was \\ @was, now \\ @now), do: StaleWords.rewrite(text, was, now)

  describe "the date, in the shape it was written" do
    test "the walk's own sentence" do
      assert rw("Taco night at my place, Saturday October 10 at 7pm. Say if you can make it!") ==
               "Taco night at my place, Wednesday September 23 at 7pm. Say if you can make it!"
    end

    test "short, dotted, ordinal, with a year, and lower case" do
      assert rw("Sat, Oct 10") == "Wed, Sep 23"
      assert rw("Sat. Oct. 10th, 2026") == "Wed. Sep. 23rd, 2026"
      assert rw("saturday october 10") == "wednesday september 23"
      assert rw("October 10") == "September 23"
    end

    test "day first" do
      assert rw("Saturday 10 October") == "Wednesday 23 September"
      assert rw("the 10th of October") == "the 23rd of September"
    end

    test "another date, another year, or a bare number is left alone" do
      assert rw("RSVP by October 1") == "RSVP by October 1"
      assert rw("October 10, 2025 was the last one") == "October 10, 2025 was the last one"
      assert rw("Bring 10 tacos") == "Bring 10 tacos"
    end

    test "nothing moved, nothing rewritten" do
      assert rw("Saturday October 10", @was, @was) == "Saturday October 10"
    end
  end

  describe "the time" do
    @later %{@now | "start_time" => "20:30"}

    test "every way 7 PM gets written, keeping its style" do
      assert rw("at 7pm", @now, @later) == "at 8:30pm"
      assert rw("at 7 PM", @now, @later) == "at 8:30 PM"
      assert rw("at 7:00 p.m.", @now, @later) == "at 8:30 p.m."
      assert rw("doors 19:00", @now, @later) == "doors 20:30"
    end

    test "a different time is left alone" do
      assert rw("dinner at 9pm", @now, @later) == "dinner at 9pm"
    end
  end

  describe "the place" do
    test "the old name becomes the new one, whole words only" do
      rosa = %{@now | "venue" => "Rosa's"}
      assert rw("Taco night at my place!", @now, rosa) == "Taco night at Rosa's!"
      assert rw("my placemat", @now, rosa) == "my placemat"
    end
  end

  # WALK-LOG journey 6: Pickup Basketball moved to Tuesdays and its page kept
  # "EVERY THURSDAY" and "Runs every Thursday".
  describe "a series' day" do
    @thu Map.put(@now, "weekday", "thu")
    @tue Map.put(@now, "weekday", "tue")

    test "the rhythm follows, in the shape it was written" do
      assert rw("EVERY THURSDAY", @thu, @tue) == "EVERY TUESDAY"
      assert rw("Runs every Thursday. Here's when we hit the court next.", @thu, @tue) ==
               "Runs every Tuesday. Here's when we hit the court next."
      assert rw("Thursdays at the rec center", @thu, @tue) == "Tuesdays at the rec center"
      assert rw("every other Thurs", @thu, @tue) == "every other Tuesday"
      assert rw("Thursday nights are for hoops", @thu, @tue) == "Tuesday nights are for hoops"
    end

    test "a bare day, another day, or no change is left alone" do
      assert rw("Last Thursday was a blast", @thu, @tue) == "Last Thursday was a blast"
      assert rw("every Friday", @thu, @tue) == "every Friday"
      assert rw("every Thursday", @thu, @thu) == "every Thursday"
    end
  end

  describe "the offer's lines" do
    test "only the lines that change, each with its rewrite" do
      words = %{"pitch" => "Saturday October 10 at 7pm", "_c1" => "What we still need", "n" => 3}

      assert StaleWords.lines(words, @was, @now) == [
               %{"key" => "pitch", "was" => "Saturday October 10 at 7pm", "now" => "Wednesday September 23 at 7pm"}
             ]
    end
  end

  describe "against a real event" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "stale-#{System.os_time(:microsecond)}@example.com"})

      ast = %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "$state.pitch"}]}},
        "state" => %{"pitch" => "Taco night at my place, Saturday October 10 at 7pm.", "_c1" => "The spread"}
      }

      {:ok, build} =
        Sandbox.create_build(%{prompt: "taco night", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Taco Night"})

      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", "2026-10-10")
      build = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(start_time: "19:00") |> Repo.update!()
      %{build: build}
    end

    test "a move offers the line; the host's tap writes exactly it, and the offer ends", %{build: build} do
      assert StaleWords.offer(build) == nil

      {:ok, moved} = Sandbox.set_when(build.id, %{"date" => "2026-09-23"})
      assert [%{"key" => "pitch", "now" => "Taco night at my place, Wednesday September 23 at 7pm."}] = StaleWords.offer(moved)

      # A second move keeps what the words were written for.
      {:ok, moved} = Sandbox.set_when(build.id, %{"date" => "2026-09-25"})
      assert [%{"now" => "Taco night at my place, Friday September 25 at 7pm."}] = StaleWords.offer(moved)

      assert {:ok, 1} = StaleWords.apply(moved)
      state = Sandbox.Store.get_raw(build.id, "app_state", %{})
      assert state["pitch"] == "Taco night at my place, Friday September 25 at 7pm."
      assert state["_c1"] == "The spread"
      assert StaleWords.offer(Sandbox.get_build!(build.id)) == nil
    end

    test "leaving them ends the offer and changes nothing", %{build: build} do
      {:ok, moved} = Sandbox.set_when(build.id, %{"date" => "2026-09-23"})
      assert [_] = StaleWords.offer(moved)
      StaleWords.dismiss(moved)
      assert StaleWords.offer(moved) == nil
    end

    test "moved and moved back offers nothing", %{build: build} do
      {:ok, _} = Sandbox.set_when(build.id, %{"date" => "2026-09-23"})
      {:ok, back} = Sandbox.set_when(build.id, %{"date" => "2026-10-10"})
      assert StaleWords.offer(back) == nil
    end

    test "the save's reply carries the lines only when it moved a fact", %{build: build} do
      {:ok, moved} = Sandbox.set_when(build.id, %{"date" => "2026-09-23"})
      assert %{"words" => [_]} = AutogenesisWeb.BuildChannel.Hosting.announce_reply(build, moved)
      assert AutogenesisWeb.BuildChannel.Hosting.announce_reply(moved, moved) == %{}
    end

    test "the desk waits with the lines", %{build: build} do
      {:ok, _} = Sandbox.set_when(build.id, %{"date" => "2026-09-23"})
      desk = Autogenesis.EventBrief.desk(build.id)
      row = Enum.find(desk["rows"], &(&1["id"] == "words"))
      assert row["title"] =~ "still name the old"
      assert [%{"key" => "pitch"}] = row["action"]["lines"]
    end
  end
end
