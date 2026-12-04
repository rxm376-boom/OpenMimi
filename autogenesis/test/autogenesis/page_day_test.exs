defmodule Autogenesis.PageDayTest do
  @moduledoc """
  THE PAGE SAYS ANOTHER DAY (walk, Sep 28 2026): Pickup Basketball read
  "EVERY THURSDAY · Runs every Thursday" above a correct "Every Tuesday ·
  7 PM". The when-line is bound; the words around it stayed when the host
  moved the day. Pinned: what counts as naming a day, what the event's day
  is, and the desk row – which only ever opens the page for the host.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{PageDays, Watchers}

  describe "which day the words name" do
    test "schedule phrases, not every weekday" do
      assert PageDays.days_in("Runs every Thursday. Here's when we hit the court next.") == ["thursday"]
      assert PageDays.days_in("Every other Friday, rain or shine") == ["friday"]
      assert PageDays.days_in("Tuesdays at the rec center") == ["tuesday"]
      assert PageDays.days_in("See you this Saturday!") == ["saturday"]
      assert PageDays.days_in("NEXT MONDAY") == ["monday"]
      # A deadline or an aside is not the event's day.
      assert PageDays.days_in("RSVP by Friday") == []
      assert PageDays.days_in("Sunday best encouraged") == []
    end

    test "the page's text and its current state, never a binding" do
      ast = %{
        "state" => %{"pitch" => "Runs every Wednesday"},
        "screens" => %{"home" => %{"children" => [%{"type" => "Overline", "content" => "Every Thursday"}, %{"type" => "Text", "content" => "$context.event.when"}]}}
      }

      # The current state stands in for the tree's seed.
      assert PageDays.scheduled(ast, %{"pitch" => "Runs every Thursday"}) == ["thursday"]
    end
  end

  describe "which day the event is on" do
    test "a weekly or every-other-week series, or one dated day" do
      assert PageDays.expected(%{lifecycle: "recurring", lifecycle_param: "weekly:tue"}) == "tuesday"
      assert PageDays.expected(%{lifecycle: "recurring", lifecycle_param: "biweekly:fri:2026-10-02"}) == "friday"
      assert PageDays.expected(%{lifecycle: "dated", lifecycle_param: "2026-10-16"}) == "friday"
    end

    test "no single day: nothing to compare" do
      assert PageDays.expected(%{lifecycle: "recurring", lifecycle_param: "monthly:last"}) == nil
      assert PageDays.expected(%{lifecycle: "recurring", lifecycle_param: "weekly:any"}) == nil
      assert PageDays.expected(%{lifecycle: "tbd", lifecycle_param: nil}) == nil
    end
  end

  describe "the desk row" do
    @build %{lifecycle: "recurring", lifecycle_param: "weekly:tue"}

    test "the page names another day: the host is told, and it opens the page" do
      c = Watchers.page_day(%{page_days: ["thursday"]}, @build, Date.utc_today())
      assert c.id == "page_day:thursday"
      assert c.family == "page_words"
      assert c.title == "Your event still says Thursday"
      assert c.detail =~ "It's on Tuesdays now"
      # Never a send, never a rewrite: the words are the host's.
      assert c.proposal.kind == :edit_page
    end

    test "the page's day is right, or it names none: nothing" do
      assert Watchers.page_day(%{page_days: ["tuesday"]}, @build, Date.utc_today()) == nil
      assert Watchers.page_day(%{page_days: []}, @build, Date.utc_today()) == nil
    end

    test "a called-off event has nothing to fix" do
      assert Watchers.page_day(%{page_days: ["thursday"], cancelled: true}, @build, Date.utc_today()) == nil
    end
  end
end
