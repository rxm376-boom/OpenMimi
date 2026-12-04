defmodule Autogenesis.MultidayIntegrationTest do
  @moduledoc """
  MULTIDAY-PLAN – the seams between the pass's parts: the group picking a
  WEEKEND end to end (the tbd "several" shape, the platform's vote asking for
  ranges, the host editor taking one, the seed macro that writes one, the
  room saying the weekend that won), the desk's per-day count, and the one
  push door refusing a web address.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{GroupPicks, HostEditors, Room, SeedDates}
  alias Autogenesis.Sandbox.Build

  describe "several days, the group picks which" do
    test "tbd \"several\" is a valid param and chooses the same day instrument" do
      cs = Build.lifecycle_changeset(%Build{}, %{lifecycle: "tbd", lifecycle_param: "several"})
      assert cs.valid?
      b = %{lifecycle: "tbd", lifecycle_param: "several"}
      assert Build.tbd_target(b) == "dated"
      assert Build.tbd_several?(b)
      refute Build.tbd_several?(%{lifecycle: "tbd", lifecycle_param: "dated"})
      assert GroupPicks.wanted(b) == ["day"]
    end

    test "an unknown tbd param is still refused" do
      refute Build.lifecycle_changeset(%Build{}, %{lifecycle: "tbd", lifecycle_param: "weekendish"}).valid?
    end

    defp page(children),
      do: %{"state" => %{}, "initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => children}}}

    defp poll_in(ast) do
      [section] = Enum.filter(ast["screens"]["home"]["children"], &String.starts_with?(to_string(&1["nid"]), "gp_day_"))
      Enum.find(section["children"], &(&1["type"] == "DatePoll"))
    end

    test "the platform's vote asks for runs of days" do
      {ast, _} = GroupPicks.ensure(page([]), ["day"], several: true)
      poll = poll_in(ast)
      assert poll["ranges"] == true
      assert poll["title"] == "Which days work?"
    end

    test "and an ordinary day vote is unchanged" do
      {ast, _} = GroupPicks.ensure(page([]), ["day"])
      poll = poll_in(ast)
      refute Map.has_key?(poll, "ranges")
    end

    test "the ranges vote still reads as the platform's by its old signature" do
      {ast, _} = GroupPicks.ensure(page([]), ["day"], several: true)
      assert [{"day", _}] = GroupPicks.platform_votes(ast)
    end
  end

  describe "the host's Edit dates takes a weekend" do
    defp add(list, v), do: HostEditors.apply_to_list(list, %{scalar: true, op: "add", fields: %{"value" => v}})

    test "a range is added like a day" do
      assert add(["2026-10-01"], "2026-10-02/2026-10-04") == {:ok, ["2026-10-01", "2026-10-02/2026-10-04"]}
    end

    test "what the poll could never hold is refused with a reason" do
      assert {:error, _} = add([], "next weekend")
      assert {:error, _} = add([], "2026-10-04/2026-10-02")
      assert {:error, _} = add([], "2026-10-01/2026-12-31")
    end
  end

  describe "a seeded weekend" do
    test "two day macros joined by / expand to a range" do
      [a, b] = String.split(SeedDates.expand("$today+12d/$today+14d"), "/")
      assert Date.diff(Date.from_iso8601!(b), Date.from_iso8601!(a)) == 2
      assert Date.from_iso8601!(a) == Date.add(Date.utc_today(), 12)
      assert SeedDates.macro?("$today+12d/$today+14d")
    end

    test "a clock on either half is not a range macro" do
      refute SeedDates.macro?("$today+1d@10:00/$today+2d")
      assert SeedDates.expand("$today+1d@10:00/$today+2d") == "$today+1d@10:00/$today+2d"
    end

    test "the reunion exemplar votes on weekends, each a valid range" do
      tpl = "priv/templates/reunion.json" |> File.read!() |> Jason.decode!()
      seeded = SeedDates.expand(tpl["ast"]["state"]["candidate_dates"])
      assert length(seeded) == 4

      for v <- seeded,
          do: assert({:ok, {:range, _, _}} = Autogenesis.ComponentReference.date_poll_option(v))

      refute Jason.encode!(tpl) =~ "add_date"
    end
  end

  describe "the room says the weekend that won" do
    test "a locked-in range is named as the range" do
      b = %{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-04"}
      assert {_marker, text} = Room.line(b, "poll", %{date: "2026-10-02"})
      assert text =~ "Fri, Oct 2 – Sun, Oct 4"
    end

    test "a single day as before" do
      b = %{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: nil}
      assert {_marker, text} = Room.line(b, "poll", %{date: "2026-10-02"})
      assert text =~ "Fri, Oct 2"
      refute text =~ "Sun, Oct"
    end
  end

  describe "the push door" do
    test "strips a web address wherever the push came from" do
      assert Autogenesis.Notifications.push_text("Look: https://mimi.example/x now") =~ "Look"
      refute Autogenesis.Notifications.push_text("Look: https://mimi.example/x now") =~ "http"
      # Push.notify runs every title and body through it (source-level pin, as
      # sending needs FCM configured).
      src = File.read!("lib/autogenesis/push.ex")
      assert src =~ "Autogenesis.Notifications.push_text(title)"
      assert src =~ "Autogenesis.Notifications.push_text(body)"
    end
  end
end
