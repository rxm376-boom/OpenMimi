defmodule Autogenesis.AgendaTest do
  @moduledoc """
  The itinerary is the Agenda (Sep 2026): the declared schedule pointer,
  its validator, and the three platform readers (d0 push suffix, the
  brief's line, the .ics). All pure — no DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Agenda, AgendaValidator, EventIcs}

  @spec_blocks %{source: "blocks", at: "at", title: "title", detail: "place"}

  defp rows do
    [
      %{"at" => "2026-11-20T14:00:00", "title" => "Judging", "place" => "the deck"},
      %{"at" => "2026-11-20T11:00:00", "title" => "Doors", "place" => ""},
      # the DatePicker writes UTC instants — owner at UTC-5 sees 9 AM
      %{"at" => "2026-11-20T14:30:00Z", "title" => "Pie table opens", "place" => nil},
      %{"at" => "", "title" => "no time, dropped"},
      %{"at" => "2026-11-20T18:00:00", "title" => ""}
    ]
  end

  test "spec/1 normalizes the pointer and defaults the field names" do
    # The whole normalized map, so the defaults are documented here: field
    # names fall back, and day_starts_at defaults to 0 — the plain calendar
    # day, which is what every page that does not declare it already gets.
    assert Agenda.spec(%{"agenda" => %{"source" => "stops"}}) ==
             %{source: "stops", at: "at", title: "title", detail: nil, day_starts_at: 0}
    assert Agenda.spec(%{"agenda" => %{"source" => "stops", "at" => "date", "title" => "name", "detail" => "address"}}).detail == "address"
    assert Agenda.spec(%{}) == nil
    assert Agenda.spec(%{"agenda" => %{"source" => ""}}) == nil
  end

  test "parse_items/3 sorts by time, shifts UTC instants to the owner's clock, and drops rows without a time or title" do
    items = Agenda.parse_items(rows(), @spec_blocks, -300)
    assert Enum.map(items, & &1.title) == ["Pie table opens", "Doors", "Judging"]
    assert Enum.map(items, &Agenda.clock/1) == ["9:30 AM", "11 AM", "2 PM"]
    assert Enum.map(items, & &1.detail) == [nil, nil, "the deck"]
    refute Enum.any?(items, & &1.all_day)
  end

  test "an ISO date is an all-day item and sorts first on its day" do
    items = Agenda.parse_items([%{"at" => "2026-11-20T09:00:00", "title" => "Setup"}, %{"at" => "2026-11-20", "title" => "Field day"}], %{@spec_blocks | detail: nil})
    assert Enum.map(items, & &1.title) == ["Field day", "Setup"]
    assert hd(items).all_day
    assert Agenda.phrase(hd(items)) == "Field day"
    assert Agenda.phrase(List.last(items)) == "Setup at 9 AM"
  end

  test "first_up_suffix / today_line read one day" do
    items = Agenda.parse_items(rows(), @spec_blocks, 0)
    day = ~D[2026-11-20]
    assert Agenda.first_up_suffix(items, day) == " – first up: Doors at 11 AM"
    assert Agenda.first_up_suffix(items, ~D[2026-11-21]) == ""
    assert Agenda.today_line(items, day) == "3 on today's schedule · first: Doors at 11 AM"
    assert Agenda.today_line(items, ~D[2026-11-21]) == nil
    assert Agenda.today_line([hd(items)], day) == "On today's schedule: Doors at 11 AM"
  end

  test "text_lines prefixes the day only when the schedule spans days" do
    one_day = Agenda.parse_items(rows(), @spec_blocks, 0)
    assert Agenda.text_lines(one_day) == ["11 AM Doors", "2 PM Judging (the deck)", "2:30 PM Pie table opens"]

    trip =
      Agenda.parse_items(
        [
          %{"date" => "2026-10-02T10:00:00", "name" => "Belém", "address" => "Tram 15"},
          %{"date" => "2026-10-03", "name" => "Sintra day", "address" => ""}
        ],
        %{source: "stops", at: "date", title: "name", detail: "address"}
      )

    assert Agenda.span_days(trip) == 2
    assert Agenda.text_lines(trip) == ["Fri Oct 2 · 10 AM Belém (Tram 15)", "Sat Oct 3 · Sintra day"]
  end

  describe "AgendaValidator" do
    defp ast(agenda, extra \\ %{}) do
      Map.merge(
        %{
          "state" => %{"blocks" => [], "title" => ""},
          "derived_keys" => %{"sorted" => %{"from" => "array_sort", "source" => "blocks", "key" => "at"}},
          "schemas" => %{"blocks" => %{"fields" => %{"at" => "datetime", "title" => "text", "place" => "text"}}},
          "agenda" => agenda
        },
        extra
      )
    end

    test "accepts a state key, a derived key and a collection as the source" do
      assert :ok = AgendaValidator.validate(ast(%{"source" => "blocks", "detail" => "place"}))
      assert :ok = AgendaValidator.validate(ast(%{"source" => "sorted"}))
      assert :ok = AgendaValidator.validate(ast(%{"source" => "stops", "at" => "date", "title" => "name"}, %{"collections" => %{"stops" => %{}}}))
      assert :ok = AgendaValidator.validate(%{"state" => %{}})
    end

    test "rejects a binding, an unknown source, a bad field, and a field the schema lacks" do
      assert {:error, [msg]} = AgendaValidator.validate(ast(%{"source" => "$state.blocks"}))
      assert msg =~ "BARE key"
      assert {:error, [msg]} = AgendaValidator.validate(ast(%{"source" => "nope"}))
      assert msg =~ "not a seeded state key"
      assert {:error, [msg]} = AgendaValidator.validate(ast(%{"source" => "blocks", "at" => ""}))
      assert msg =~ ~s("at" must be a non-empty field name)
      assert {:error, [msg]} = AgendaValidator.validate(ast(%{"source" => "blocks", "at" => "when"}))
      assert msg =~ ~s(names field "when")
      assert {:error, [msg]} = AgendaValidator.validate(ast("blocks"))
      assert msg =~ "must be a map"
    end
  end

  describe "EventIcs with an agenda" do
    @build %{id: 7, title: "Cook-Off", lifecycle: "dated", lifecycle_param: "2026-11-20", share_token: "tok", start_time: "11:00"}

    test "a single-day schedule rides in the description of the ONE entry" do
      items = Agenda.parse_items(rows(), @spec_blocks, 0)
      ics = EventIcs.render(@build, url: "https://mimi.example/e/tok", agenda: items, now: ~U[2026-11-01 12:00:00Z])
      assert length(Regex.scan(~r/BEGIN:VEVENT/, ics)) == 1
      assert ics =~ "Schedule:"
      assert ics =~ "11 AM Doors"
      assert ics =~ "2 PM Judging (the deck)"
    end

    test "a multi-day schedule becomes one entry per item after the event's own" do
      trip =
        Agenda.parse_items(
          [
            %{"date" => "2026-10-02T10:00:00", "name" => "Belém", "address" => "Tram 15"},
            %{"date" => "2026-10-03", "name" => "Sintra day", "address" => ""}
          ],
          %{source: "stops", at: "date", title: "name", detail: "address"}
        )

      build = %{id: 8, title: "Lisbon", lifecycle: "dated", lifecycle_param: "2026-10-01", share_token: "trip"}
      ics = EventIcs.render(build, url: "https://mimi.example/e/trip", agenda: trip, now: ~U[2026-09-01 12:00:00Z])
      assert length(Regex.scan(~r/BEGIN:VEVENT/, ics)) == 3
      assert ics =~ "UID:mimi-trip-agenda-0@mimi.example"
      assert ics =~ "SUMMARY:Belém"
      assert ics =~ "DTSTART:20261002T100000"
      assert ics =~ "DTEND:20261002T110000"
      assert ics =~ "LOCATION:Tram 15"
      assert ics =~ "SUMMARY:Sintra day"
      assert ics =~ "DTSTART;VALUE=DATE:20261003"
      refute ics =~ "Schedule:"
    end

    test "no agenda → the file is exactly what it was" do
      ics = EventIcs.render(@build, url: "https://mimi.example/e/tok", now: ~U[2026-11-01 12:00:00Z])
      assert length(Regex.scan(~r/BEGIN:VEVENT/, ics)) == 1
      refute ics =~ "Schedule"
    end
  end

  # A NIGHT THAT CROSSES MIDNIGHT. Every reader of this pointer counted
  # calendar dates, so a crawl running 19:30 to 01:00 was two days to the page,
  # two days to the .ics, and the corpus quietly compressed a real crawl into
  # six stops before midnight so it would not fracture.
  @night [
    %{"at" => "2026-09-14T19:30:00", "title" => "Meeting point"},
    %{"at" => "2026-09-14T23:30:00", "title" => "Last orders"},
    %{"at" => "2026-09-15T00:45:00", "title" => "Nightcap"}
  ]

  # MODULE LEVEL, not inside the describe below: ExUnit refuses a def there.
  defp night_spec(hour),
    do: %{source: "stops", at: "at", title: "title", detail: nil, day_starts_at: hour}

  describe "day_starts_at" do
    test "without it, one night is two days — the behaviour every page keeps" do
      assert Agenda.span_days(Agenda.parse_items(@night, night_spec(0))) == 2
    end

    test "with it, one night is one day" do
      items = Agenda.parse_items(@night, night_spec(4))
      assert Agenda.span_days(items) == 1
      assert length(Agenda.on_day(items, ~D[2026-09-14])) == 3
      assert Agenda.on_day(items, ~D[2026-09-15]) == []
    end

    test "it moves nothing and re-times nothing" do
      [_, _, nightcap] = Agenda.parse_items(@night, night_spec(4))

      assert nightcap.at == ~N[2026-09-15 00:45:00]
      assert Agenda.clock(nightcap) == "12:45 AM"
    end

    test "the order stays chronological across the boundary" do
      titles = Agenda.parse_items(@night, night_spec(4)) |> Enum.map(& &1.title)
      assert titles == ["Meeting point", "Last orders", "Nightcap"]
    end

    test "an item AT the boundary belongs to the new day" do
      rows = [%{"at" => "2026-09-15T04:00:00", "title" => "Breakfast"}]
      [item] = Agenda.parse_items(rows, night_spec(4))
      assert Agenda.on_day([item], ~D[2026-09-15]) == [item]
    end

    test "an all-day item is filed on the date it names, whatever the hour" do
      rows = [%{"at" => "2026-09-15", "title" => "Recovery day"}]
      [item] = Agenda.parse_items(rows, night_spec(4))
      assert Agenda.on_day([item], ~D[2026-09-15]) == [item]
    end

    test "the .ics stops splitting one night into an entry per stop" do
      build = %{id: 9, title: "Crawl", lifecycle: "dated", lifecycle_param: "2026-09-14", share_token: "crawl"}

      split =
        EventIcs.render(build,
          url: "https://mimi.example/e/crawl",
          agenda: Agenda.parse_items(@night, night_spec(0)),
          now: ~U[2026-09-01 12:00:00Z]
        )

      whole =
        EventIcs.render(build,
          url: "https://mimi.example/e/crawl",
          agenda: Agenda.parse_items(@night, night_spec(4)),
          now: ~U[2026-09-01 12:00:00Z]
        )

      # A multi-day schedule emits the EVENT's own VEVENT plus one per item, so
      # three stops read as four entries in a guest's calendar; read as one
      # night it is a single entry with the schedule in its notes.
      assert length(Regex.scan(~r/BEGIN:VEVENT/, split)) == 4
      assert length(Regex.scan(~r/BEGIN:VEVENT/, whole)) == 1
      assert whole =~ "Schedule:"
    end

    test "the hour is clamped, and anything unusable degrades to the calendar day" do
      for bad <- [24, -1, 13, "x", nil, %{}] do
        assert Agenda.spec(%{"agenda" => %{"source" => "s", "day_starts_at" => bad}}).day_starts_at == 0
      end

      assert Agenda.spec(%{"agenda" => %{"source" => "s", "day_starts_at" => "4"}}).day_starts_at == 4
      assert Agenda.spec(%{"agenda" => %{"source" => "s", "day_starts_at" => 12}}).day_starts_at == 12
    end

    test "the validator reports an hour the platform would silently ignore" do
      {:error, [msg]} =
        AgendaValidator.validate(%{
          "state" => %{"stops" => []},
          "agenda" => %{"source" => "stops", "day_starts_at" => 22}
        })

      assert msg =~ "day_starts_at"
      assert msg =~ "0-12"
    end

    test "a legal hour passes" do
      assert AgendaValidator.validate(%{
               "state" => %{"stops" => []},
               "agenda" => %{"source" => "stops", "day_starts_at" => 4}
             }) == :ok
    end
  end
end
