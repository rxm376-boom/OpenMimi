defmodule Autogenesis.OccasionsTest do
  @moduledoc """
  COLD-START-PLAN §1 — the occasion set a new rail is prefilled with.

  All pure: the table, the offsets, the country chain and the holiday read
  are exercised against fixture lists shaped like `Providers.Holidays`
  output, so none of this needs a network call, a clock or a database.

  The one thing these tests are really for is the NEGATIVE case. A curated,
  culturally lopsided table is only safe if a country it cannot speak to
  produces NO ROW rather than a fallback to somebody else's occasion, and
  that is asserted three ways below — an uncovered country, a locale with no
  region, and a regional holiday.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Accounts.User
  alias Autogenesis.{Occasions, Templates}

  @today ~D[2026-09-09]

  # Shaped like Providers.Holidays.fetch/1 output — only the keys the module
  # reads are filled in.
  defp holiday(name, date, opts \\ []) do
    %{
      "name" => name,
      "date" => date,
      "local_name" => Keyword.get(opts, :local_name, name),
      "country" => Keyword.get(opts, :country, "US"),
      "nationwide" => Keyword.get(opts, :nationwide, true)
    }
  end

  # Soonest-first, as the provider returns them.
  defp us_year do
    [
      holiday("Thanksgiving Day", "2026-11-26"),
      holiday("Christmas Day", "2026-12-25"),
      holiday("New Year's Day", "2027-01-01"),
      holiday("Independence Day", "2027-07-04")
    ]
  end

  defp de_year do
    [
      holiday("Christmas Day", "2026-12-25", country: "DE"),
      holiday("St. Stephen's Day", "2026-12-26", country: "DE"),
      holiday("Good Friday", "2027-03-26", country: "DE"),
      holiday("Easter Sunday", "2027-03-28", country: "DE"),
      holiday("Easter Monday", "2027-03-29", country: "DE")
    ]
  end

  # Real Indonesian public holidays, none of which the §1.4 table speaks to.
  defp id_year do
    [
      holiday("Christmas Day", "2026-12-25", country: "ID", nationwide: false),
      holiday("Nyepi", "2027-03-08", country: "ID"),
      holiday("Idul Fitri", "2027-03-20", country: "ID"),
      holiday("Waisak Day", "2027-05-20", country: "ID")
    ]
  end

  describe "the §1.4 table" do
    test "every slug is one routing can still reach" do
      # The compile-time guard in Occasions already refuses to build without
      # this; asserted again here so the failure arrives with a name rather
      # than as a compile error in an unrelated pass.
      for {key, {_label, slug, _offset}} <- Occasions.mapping() do
        assert slug in Templates.routable_slugs(),
               "#{key} points at #{slug}, which routing cannot reach"
      end
    end

    test "every entry is {label, slug, offset}" do
      for {key, entry} <- Occasions.mapping() do
        assert {label, slug, offset} = entry
        assert is_binary(label) and label != "", "#{key} has no label"
        assert is_binary(slug) and slug != "", "#{key} has no slug"
        assert is_integer(offset), "#{key}'s offset is not a whole number of days"
      end
    end

    test "the label is the occasion and never the template's own name" do
      labels = Occasions.mapping() |> Map.values() |> Enum.map(fn {l, _s, _o} -> l end)
      slugs = Occasions.mapping() |> Map.values() |> Enum.map(fn {_l, s, _o} -> s end)

      for label <- labels do
        refute String.downcase(label) in slugs
      end
    end
  end

  describe "the offsets — §1.4's load-bearing half" do
    test "Friendsgiving is the Saturday before Thanksgiving" do
      [row] = Enum.filter(Occasions.rows_from(us_year(), "US", @today), &(&1["slug"] == "potluck"))

      assert row["label"] == "Friendsgiving"
      assert row["date"] == "2026-11-21"
      assert Date.day_of_week(~D[2026-11-21]) == 6
    end

    test "a secret santa is the week before Christmas, not on it" do
      [row] =
        Enum.filter(Occasions.rows_from(us_year(), "US", @today), &(&1["slug"] == "gift-exchange"))

      assert row["date"] == "2026-12-20"
      refute row["date"] == "2026-12-25"
    end

    test "the egg hunt is on the day" do
      [row] = Enum.filter(Occasions.rows_from(de_year(), "DE", @today), &(&1["slug"] == "egg-hunt"))

      assert row["date"] == "2027-03-28"
    end
  end

  describe "the holiday read, three countries" do
    test "US — two occasions, soonest first" do
      rows = Occasions.rows_from(us_year(), "US", @today)

      assert Enum.map(rows, & &1["label"]) == ["Friendsgiving", "Secret Santa"]
      assert Enum.map(rows, & &1["date"]) == ["2026-11-21", "2026-12-20"]
    end

    test "DE — one christmas and one easter, not four" do
      rows = Occasions.rows_from(de_year(), "DE", @today)

      # Christmas Day and St. Stephen's Day are one occasion; Good Friday,
      # Easter Sunday and Easter Monday are one occasion. Earliest wins, so
      # the row is measured off Christmas Day and off Easter Sunday.
      assert length(rows) == 2
      assert Enum.map(rows, & &1["slug"]) == ["gift-exchange", "egg-hunt"]
      assert Enum.map(rows, & &1["date"]) == ["2026-12-20", "2027-03-28"]
    end

    test "ID — no mapping means NO ROW, never a fallback to somebody else's" do
      # The one assertion this whole file exists for. Indonesia's real public
      # holidays are not in the table, and its only listed Christmas is
      # regional — the correct answer is silence, not an egg hunt.
      assert Occasions.rows_from(id_year(), "ID", @today) == []
    end
  end

  describe "what is refused" do
    test "a regional holiday is not an occasion" do
      regional = [holiday("Thanksgiving Day", "2026-11-26", nationwide: false)]

      assert Occasions.rows_from(regional, "US", @today) == []
    end

    test "a row whose own day has already passed is not a row" do
      # Read on the 24th: Thanksgiving is still ahead, its Friendsgiving is
      # not. A row in the past is not a row.
      assert Occasions.rows_from(us_year(), "US", ~D[2026-11-24]) |> Enum.map(& &1["label"]) ==
               ["Secret Santa"]
    end

    test "a row on its own day still counts" do
      assert [%{"label" => "Friendsgiving"} | _] =
               Occasions.rows_from(us_year(), "US", ~D[2026-11-21])
    end

    test "a malformed date is dropped, not raised on" do
      assert Occasions.rows_from([holiday("Christmas Day", "not-a-date")], "US", @today) == []
      assert Occasions.rows_from([holiday("Christmas Day", nil)], "US", @today) == []
      assert Occasions.rows_from([%{}], "US", @today) == []
    end

    test "a whole word, never a substring" do
      # The Shape lesson, one rung down: nothing here contains "christmas",
      # "easter" or "thanksgiving" as a word, so nothing here is an occasion.
      names = ["Eastern Region Day", "Feast of the Ascension", "Giving Tuesday"]

      assert Occasions.rows_from(Enum.map(names, &holiday(&1, "2026-12-01")), "US", @today) == []
    end
  end

  describe "the row" do
    test "carries the key, the label, the slug, the icon and the day — nothing else" do
      [row | _] = Occasions.rows_from(us_year(), "US", @today)

      assert Map.keys(row) |> Enum.sort() == ["date", "icon", "key", "label", "slug"]
      assert row["key"] == "US-2026-11-21-thanksgiving"
    end

    test "wears the template's own face, so there is no second place to decide it" do
      [row | _] = Occasions.rows_from(us_year(), "US", @today)

      assert row["icon"] == Templates.get_by_slug("potluck")["icon"]
      refute row["icon"] == ""
    end

    test "the key is scoped to the country, so two countries never collide" do
      [us | _] = Occasions.rows_from(us_year(), "US", @today)
      [de | _] = Occasions.rows_from(de_year(), "DE", @today)

      refute us["key"] == de["key"]
    end
  end

  describe "the country chain — §1.2" do
    test "the stored locale wins" do
      user = %User{locale: "de-DE"}

      assert Occasions.country_for(user, "en-US") == "DE"
    end

    test "the device tag is the fallback, not the first answer" do
      assert Occasions.country_for(%User{locale: nil}, "en-GB") == "GB"
    end

    test "a locale with no region is no country — never \"US\"" do
      # Locale.derived_facets/2 would answer "US" here. That function must
      # never be in this path, and this is the test that says so.
      assert Occasions.country_for(%User{locale: "en"}, "en") == nil
      assert Occasions.country_for(%User{locale: nil}, nil) == nil
    end

    test "a stored locale with no region still falls through to the device" do
      assert Occasions.country_for(%User{locale: "en"}, "en-IE") == "IE"
    end

    # THE ZONE BEATS THE TAG, and this is the row that made it worth changing:
    # an English speaker in Berlin with the device set to English (United
    # States) sends `en-US`, which is what almost every such device sends. The
    # old chain stamped them US and offered Friendsgiving — §1.2's own example
    # of the miss that says the product is not for them — and the stamp being
    # once-only meant it never washed out.
    test "the device's zone outranks its language tag" do
      device = %{"locale" => "en-US", "timezone" => "Europe/Berlin"}

      assert Occasions.country_for(%User{}, device) == "DE"
    end

    test "the tag answers when the zone names no country the table knows" do
      assert Occasions.country_for(%User{}, %{"locale" => "en-GB", "timezone" => "Etc/UTC"}) == "GB"
    end

    test "a stored locale still wins over both — it is the one the person chose" do
      device = %{"locale" => "en-US", "timezone" => "America/Chicago"}

      assert Occasions.country_for(%User{locale: "de-DE"}, device) == "DE"
    end

    test "an abbreviation is not a zone and places nobody" do
      assert Occasions.country_for(%User{}, %{"timezone" => "EST"}) == nil
      assert Occasions.country_for(%User{}, %{}) == nil
      assert Occasions.zone_country("Mars/Olympus") == nil
    end

    test "the bare tag is still accepted, unchanged" do
      assert Occasions.country_for(%User{}, "en-GB") == "GB"
    end
  end

  describe "a dismissal on a person who was never stamped" do
    # Writing the empty set here settles somebody who was never stamped, with
    # a nil country, permanently — the feature is over for them and no read
    # can bring it back. They can only be holding rows at all if their stamp's
    # write was swallowed, so refusing costs one stale row until the next read.
    test "writes nothing rather than settling them empty for ever" do
      assert Occasions.dismiss(%User{home_occasions: nil}, "US-2026-11-21-thanksgiving", @today) ==
               []

      assert Occasions.dismiss(%User{home_occasions: %{"country" => "US"}}, "anything", @today) ==
               []
    end
  end

  describe "the stamped set" do
    test "a stamped user is read from the column, never re-derived" do
      user = %User{
        home_occasions: %{
          "country" => "US",
          "stamped_at" => "2026-09-09",
          "rows" => [
            %{
              "key" => "US-2026-11-21-thanksgiving",
              "label" => "Friendsgiving",
              "slug" => "potluck",
              "date" => "2026-11-21"
            }
          ]
        }
      }

      assert [%{"label" => "Friendsgiving"}] = Occasions.for_user(user, "de-DE", @today)
    end

    test "a stamped-empty user stays empty — silence is a settled answer" do
      user = %User{home_occasions: %{"country" => "ID", "stamped_at" => "2026-09-09", "rows" => []}}

      assert Occasions.for_user(user, "en-US", @today) == []
    end

    test "rows whose day has passed are not returned" do
      user = %User{
        home_occasions: %{
          "rows" => [
            %{"key" => "a", "label" => "Egg hunt", "slug" => "egg-hunt", "date" => "2026-04-05"},
            %{"key" => "b", "label" => "Secret Santa", "slug" => "gift-exchange", "date" => "2026-12-20"}
          ]
        }
      }

      assert Enum.map(Occasions.for_user(user, nil, @today), & &1["label"]) == ["Secret Santa"]
    end
  end
end
