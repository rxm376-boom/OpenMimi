defmodule Autogenesis.MultidayCreateTest do
  @moduledoc """
  MULTIDAY-PLAN (Sep 19 2026) – the create door, the wait screen, intake and
  the builder's note, for an event that runs several days.

  The contract under test: the create sheet sends the dated declaration with
  its last day on the SAME key a series uses –
  `{"lifecycle": "dated", "param": first, "ends_on": last}` – and it lands on
  the row in one write. A declared value beats anything intake reads from the
  sentence; intake fills the last day only into a gap.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, AI, Builds, Intake, Occurrence, Repo, Sandbox}
  alias AutogenesisWeb.UserChannel.Helpers

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  defp owner do
    {:ok, user} = Accounts.register_user(%{email: "multi-#{unique()}@example.com"})
    user
  end

  defp event(user) do
    {:ok, build} = Sandbox.create_build(%{prompt: "a weekend away", raw_code: nil, owner_id: user.id, title: "Lake Weekend"})
    build
  end

  # The socket boundary's reading of a time shape, then the one writer – the
  # same two steps `declared_facts/1` and `apply_creation_declarations/3` take.
  defp declare(build, user, shape) do
    Builds.apply_creation_declarations(build.id, user.id,
      declared_lifecycle: Helpers.declared_lifecycle(shape),
      declared_lifecycle_param: Helpers.declared_lifecycle_param(shape),
      declared_series_end: Helpers.declared_series_end(shape)
    )

    Sandbox.get_build!(build.id)
  end

  describe "the socket boundary" do
    test "a dated declaration's ends_on is read, on the key a series uses" do
      assert Helpers.declared_series_end(%{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-03"}) ==
               "2027-10-03"
    end

    test "a past last day is allowed for a dated event – a recorded trip ran on days that have gone" do
      assert Helpers.declared_series_end(%{"lifecycle" => "dated", "ends_on" => "2020-06-07"}) == "2020-06-07"
      # …and still refused for a series, which it would end on the spot.
      assert Helpers.declared_series_end(%{"lifecycle" => "recurring", "ends_on" => "2020-06-07"}) == nil
    end

    test "junk is not a day" do
      assert Helpers.declared_series_end(%{"lifecycle" => "dated", "ends_on" => "Sunday"}) == nil
      assert Helpers.declared_series_end(%{"lifecycle" => "goal", "ends_on" => "2027-10-03"}) == nil
    end

    test "the create funnel's days prop counts the span, 1 for everything else" do
      assert Helpers.declared_days(%{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-03"}) == 3
      assert Helpers.declared_days(%{"lifecycle" => "dated", "param" => "2027-10-01"}) == 1
      assert Helpers.declared_days(%{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-01"}) == 1
      assert Helpers.declared_days(%{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2028-10-01"}) == 1
      assert Helpers.declared_days(%{"lifecycle" => "recurring", "param" => "weekly:wed", "ends_on" => "2027-12-01"}) == 1
      assert Helpers.declared_days(nil) == 1
    end
  end

  describe "the create declaration" do
    test "Several days lands the first and the last day on the row" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-03"})

      assert b.lifecycle == "dated"
      assert b.lifecycle_param == "2027-10-01"
      assert b.lifecycle_end == "2027-10-03"
      assert Occurrence.span_length(b) == 3
    end

    test "One day is one day" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01"})

      assert b.lifecycle_param == "2027-10-01"
      assert b.lifecycle_end == nil
    end

    test "an end too far out is dropped and the first day still lands" do
      # The changeset REFUSES a span over max_span_days with an error; in the
      # same write as the first day, that error would lose the date too.
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2028-01-30"})

      assert b.lifecycle_param == "2027-10-01"
      assert b.lifecycle_end == nil
    end

    test "an end on or before the first day is one day" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-03", "ends_on" => "2027-10-01"})

      assert b.lifecycle_param == "2027-10-03"
      assert b.lifecycle_end == nil
    end

    test "a series' end still works exactly as before" do
      u = owner()
      future = Date.utc_today() |> Date.add(120) |> Date.to_iso8601()
      b = declare(event(u), u, %{"lifecycle" => "recurring", "param" => "weekly:wed", "ends_on" => future})

      assert b.lifecycle == "recurring"
      assert b.lifecycle_end == future
    end
  end

  describe "the wait screen's Last day" do
    test "a last day sent without the first day keeps the date the event has" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01"})

      b = declare(b, u, %{"lifecycle" => "dated", "ends_on" => "2027-10-04"})

      assert b.lifecycle_param == "2027-10-01", "the Last day row blanked the first day"
      assert b.lifecycle_end == "2027-10-04"
    end

    test "moving the first day carries the last one, so a weekend stays a weekend" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-03"})

      b = declare(b, u, %{"lifecycle" => "dated", "param" => "2027-10-08"})

      assert b.lifecycle_param == "2027-10-08"
      assert b.lifecycle_end == "2027-10-10"
    end

    test "taking the last day back makes it one day again and keeps the date" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-03"})

      Builds.clear_declared_facts(b.id, ["last_day"])
      b = Sandbox.get_build!(b.id)

      assert b.lifecycle_param == "2027-10-01"
      assert b.lifecycle_end == nil
    end

    test "the form offers the row once the event is dated, and reads the span back" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-03"})

      row = Enum.find(Autogenesis.SetupFacts.form(b), &(&1["key"] == "last_day"))

      assert row["name"] == "Last day"
      assert row["group"] == "when"
      assert row["value"] == "2027-10-03"
      assert row["label"] =~ "3 days"
    end
  end

  describe "intake fills only a gap" do
    defp row(l, p \\ nil), do: %{lifecycle: l, lifecycle_param: p}
    @read %{lifecycle: "dated", lifecycle_param: "2027-10-01", lifecycle_end: "2027-10-03"}

    test "nothing declared: the sentence's run of days is written" do
      assert AI.intake_last_day(row(nil), nil, @read) == "2027-10-03"
      assert AI.intake_last_day(row(""), nil, @read) == "2027-10-03"
    end

    test "a declared shape beats it – One day is one day, whatever the sentence said" do
      assert AI.intake_last_day(row(nil), {"dated", "2027-10-01"}, @read) == nil
      assert AI.intake_last_day(row("dated", "2027-10-01"), nil, @read) == nil
    end

    test "only a dated read counts, and only an end after its first day" do
      assert AI.intake_last_day(row(nil), nil, %{@read | lifecycle: "tbd"}) == nil
      assert AI.intake_last_day(row(nil), nil, %{@read | lifecycle_end: "2027-10-01"}) == nil
      assert AI.intake_last_day(row(nil), nil, %{@read | lifecycle_end: nil}) == nil
      assert AI.intake_last_day(row(nil), nil, nil) == nil
    end
  end

  describe "intake reads a run of days" do
    setup do
      on_exit(fn -> Application.delete_env(:autogenesis, :intake_fixture) end)
      :ok
    end

    defp read(input) do
      Application.put_env(:autogenesis, :intake_fixture, fn _mode, _prompt, _opts -> input end)
      {:ok, out} = Intake.run(:generate, "Lake weekend Fri to Sun")
      out
    end

    test "the last day comes through beside the first" do
      out = read(%{"lifecycle" => "dated", "lifecycle_param" => "2027-10-01", "lifecycle_end" => "2027-10-03"})

      assert out.lifecycle_param == "2027-10-01"
      assert out.lifecycle_end == "2027-10-03"
    end

    test "an invented past year moves both ends together" do
      # The stale-year guard rolls the first day forward; the end keeps its
      # distance from it instead of staying behind in the invented year.
      out = read(%{"lifecycle" => "dated", "lifecycle_param" => "2024-12-30", "lifecycle_end" => "2025-01-02"})

      first = Occurrence.date_of(out.lifecycle_param)
      last = Occurrence.date_of(out.lifecycle_end)

      assert Date.compare(first, Date.utc_today()) != :lt
      assert Date.diff(last, first) == 3
    end

    test "no end, a backwards end, a span past the limit and a non-dated shape all read as nil" do
      assert read(%{"lifecycle" => "dated", "lifecycle_param" => "2027-10-01"}).lifecycle_end == nil
      assert read(%{"lifecycle" => "dated", "lifecycle_param" => "2027-10-03", "lifecycle_end" => "2027-10-01"}).lifecycle_end == nil
      assert read(%{"lifecycle" => "dated", "lifecycle_param" => "2027-10-01", "lifecycle_end" => "2028-03-01"}).lifecycle_end == nil
      assert read(%{"lifecycle" => "goal", "lifecycle_param" => "2027-10-01", "lifecycle_end" => "2027-10-03"}).lifecycle_end == nil
    end

    test "the classifier is asked for it, and told a trip's return day is the end" do
      prompt = Intake.__system_prompt__(:generate)

      assert prompt =~ "lifecycle_end"
      assert prompt =~ "the departure day is the date and the"
      assert prompt =~ "return day is the end"
    end
  end

  describe "the builder's lifecycle note" do
    setup do
      on_exit(fn -> Process.delete(:gen_self_build_id) end)
      :ok
    end

    test "a several-day event is told THE DAYS, the bindings and the rule against a page copy" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01", "ends_on" => "2027-10-03"})
      Process.put(:gen_self_build_id, b.id)

      note = AI.__lifecycle_note__({"dated", "2027-10-01"})

      assert note =~ "THE DAYS: #{Occurrence.range_words(b)} (3 days"
      assert note =~ "$context.event.end_date"
      assert note =~ "$context.event.days"
      assert note =~ "NEVER seed a page-owned copy of the end day"
      # THE DATE is still taught first; THE DAYS adds to it.
      assert note =~ "THE DATE: 2027-10-01"
    end

    test "a group picking a weekend is told a candidate can be a range" do
      note = AI.__lifecycle_note__({"tbd", "dated"})

      assert note =~ ~s("YYYY-MM-DD/YYYY-MM-DD")
      assert note =~ "a weekend is one candidate"
    end

    test "a one-day event is not told about a span it does not have" do
      u = owner()
      b = declare(event(u), u, %{"lifecycle" => "dated", "param" => "2027-10-01"})
      Process.put(:gen_self_build_id, b.id)

      note = AI.__lifecycle_note__({"dated", "2027-10-01"})

      assert note =~ "THE DATE: 2027-10-01"
      refute note =~ "THE DAYS"
    end
  end
end
