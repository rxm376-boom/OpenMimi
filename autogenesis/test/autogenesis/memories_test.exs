defmodule Autogenesis.MemoriesTest do
  @moduledoc """
  THE MEMORIES POINTER — what an event left behind, declared once.

  All pure. The two reads `items/1` makes (the synced state blob, then the
  collection) are `Agenda.items/1`'s arrangement exactly and are covered
  there; what is pinned here is the shape the platform reads THROUGH, the
  validator that stops it being wrong silently, and the one cross-block rule
  that matters: media is never per-round, because rollover clears what the
  epochs block declares.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{EpochValidator, Memories, MemoriesValidator}

  defp spec(map), do: Memories.spec(%{"memories" => map})

  defp ast(memories, extra \\ %{}) do
    Map.merge(
      %{
        "state" => %{},
        "schemas" => %{"photos" => %{"fields" => %{"image_url" => "text", "caption" => "text"}}},
        "memories" => memories
      },
      extra
    )
  end

  # The corpus on disk, as template_corpus_test reads it.
  @source_dir Path.expand("../../priv/templates", __DIR__)

  defp docs_on_disk do
    @source_dir
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".json"))
    |> Enum.map(fn name ->
      {Path.rootname(name), @source_dir |> Path.join(name) |> Autogenesis.SourceText.read!() |> Jason.decode!()}
    end)
  end

  describe "the declaration" do
    test "a bare source is all it takes" do
      s = spec(%{"source" => "photos"})

      assert s.source == "photos"
      # The corpus's own name for this field, four surfaces out of four.
      assert s.media == "image_url"
      assert s.caption == nil
      assert s.at == nil
    end

    test "the optional fields are taken when they are real strings" do
      s = spec(%{"source" => "photos", "media" => "url", "caption" => "note", "at" => "added", "kind" => "type"})

      assert {s.media, s.caption, s.at, s.kind} == {"url", "note", "added", "type"}
    end

    test "there is no pointer without one" do
      assert Memories.spec(%{}) == nil
      assert Memories.spec(%{"memories" => %{}}) == nil
      assert Memories.spec(%{"memories" => %{"source" => ""}}) == nil
    end
  end

  describe "reading the rows" do
    setup do
      %{spec: spec(%{"source" => "photos", "caption" => "caption"})}
    end

    test "a row with media is media; a row without is not", %{spec: s} do
      rows = [
        %{"image_url" => "https://x/1.jpg", "caption" => "the cake"},
        %{"caption" => "no picture"},
        # what a cleared FileInput leaves behind — never a broken image
        %{"image_url" => "   "},
        %{"image_url" => 42}
      ]

      assert [only] = Memories.parse_items(rows, s)
      assert only["url"] == "https://x/1.jpg"
      assert only["caption"] == "the cake"
    end

    test "the author rides for free", %{spec: s} do
      # created_by is stamped server-side on every insert, so the pointer
      # never declares it.
      [item] = Memories.parse_items([%{"image_url" => "u", "created_by" => 7}], s)
      assert item["by"] == 7
    end

    test "everything is an image unless the row says otherwise" do
      s = spec(%{"source" => "media", "kind" => "type"})

      assert [%{"kind" => "image"}] = Memories.parse_items([%{"image_url" => "u"}], s)
      assert [%{"kind" => "video"}] = Memories.parse_items([%{"image_url" => "u", "type" => "video"}], s)
      assert [%{"kind" => "image"}] = Memories.parse_items([%{"image_url" => "u", "type" => "nonsense"}], s)
    end

    test "a file is a third kind, and the row can say so" do
      # Not every event leaves photographs. A study session leaves slides and
      # notes, and before this there was no word for them — a PDF came back
      # labelled an image, rendered through Image.network as a broken frame,
      # and was eligible to become the archive tile's face.
      s = spec(%{"source" => "media", "kind" => "type"})

      assert [%{"kind" => "file"}] =
               Memories.parse_items([%{"image_url" => "u", "type" => "file"}], s)

      # ONE SOURCE, MIXED MEDIA — `kind` names a row FIELD, so a page that
      # collects both the handouts and the photographs declares one pointer.
      rows = [
        %{"image_url" => "a", "type" => "image"},
        %{"image_url" => "b", "type" => "file"},
        %{"image_url" => "c", "type" => "video"}
      ]

      assert ["image", "file", "video"] =
               rows |> Memories.parse_items(s) |> Enum.map(& &1["kind"])
    end

    test "an unrecognised or absent kind is read off the URL, not assumed" do
      # THE FALLBACK USED TO GUESS. "video" or else an image — fine while the
      # only thing an event left was pictures. It is not a refusal now either:
      # dropping the row would lose media, and defaulting to `file` would
      # reclassify every gallery that never declared a kind. Structural
      # evidence instead, the same move SchemaDateRepair makes.
      s = spec(%{"source" => "media"})

      assert [%{"kind" => "video"}] = Memories.parse_items([%{"image_url" => "clip.mp4"}], s)
      assert [%{"kind" => "file"}] = Memories.parse_items([%{"image_url" => "slides.pptx"}], s)
      assert [%{"kind" => "image"}] = Memories.parse_items([%{"image_url" => "shot.jpg"}], s)

      # An unknown extension, and no extension at all, stay images — which is
      # what every row in the corpus already is. Nothing that renders today
      # starts rendering differently.
      assert [%{"kind" => "image"}] = Memories.parse_items([%{"image_url" => "shot.heic"}], s)
      assert [%{"kind" => "image"}] = Memories.parse_items([%{"image_url" => "u"}], s)

      # A QUERY STRING IS NOT A FILE TYPE. A signed URL carries plenty of
      # dots, and the last one is rarely the interesting one.
      assert [%{"kind" => "file"}] =
               Memories.parse_items([%{"image_url" => "a.pdf?sig=abc.jpg"}], s)

      assert [%{"kind" => "video"}] = Memories.parse_items([%{"image_url" => "a.mp4#t=10"}], s)

      # A word the platform does not know still gets the right answer from
      # the evidence — which a closed vocabulary alone would not have reached.
      k = spec(%{"source" => "media", "kind" => "type"})

      assert [%{"kind" => "video"}] =
               Memories.parse_items([%{"image_url" => "a.mp4", "type" => "clip"}], k)

      # And an explicit declaration beats the extension, both directions.
      assert [%{"kind" => "file"}] =
               Memories.parse_items([%{"image_url" => "a.jpg", "type" => "file"}], k)

      assert [%{"kind" => "image"}] =
               Memories.parse_items([%{"image_url" => "a.pdf", "type" => "image"}], k)
    end

    test "oldest first, and undated rows go last", %{spec: s} do
      rows = [
        %{"image_url" => "c", "created_at" => "2026-09-03T10:00:00Z"},
        %{"image_url" => "a", "created_at" => "2026-09-01T10:00:00Z"},
        %{"image_url" => "undated"},
        %{"image_url" => "b", "created_at" => "2026-09-02T10:00:00Z"}
      ]

      # The tile takes the first one, and a face that changes every time
      # somebody uploads is not a face.
      assert Enum.map(Memories.parse_items(rows, s), & &1["url"]) == ["a", "b", "c", "undated"]
    end

    test "and rows that are ALL undated keep the order they came in", %{spec: s} do
      # THE ONE ABOVE CANNOT CATCH THIS: it has a single undated row, and one
      # row has nothing to be reversed against. `Enum.sort_by` reads the sorter
      # as "<=", so a pair answered `false` both ways gets swapped — two
      # undated rows did, and an all-undated source came back NEWEST FIRST,
      # the exact opposite of what this function promises.
      rows = for u <- ~w(a b c d), do: %{"image_url" => u}

      assert Enum.map(Memories.parse_items(rows, s), & &1["url"]) == ~w(a b c d)
    end

    test "a file can never become the event's face" do
      # `tile_items/1` takes a Build and is covered where the build fixtures
      # are, so what is pinned here is the LINE — images only. It reads as a
      # leftover and it is not: a tile is a face, a video has no still to show
      # and a file is not a picture at all. Now that `kind` can say `file`,
      # this filter is the only thing between a study session's PDF and the
      # archive wall.
      src = Autogenesis.SourceText.read!(Path.expand("../../lib/autogenesis/memories.ex", __DIR__))

      assert src =~ ~S|Enum.filter(&(&1["kind"] == "image"))|,
             "tile_items no longer restricts the event's face to images"
    end
  end

  describe "the validator" do
    test "a page with no pointer is not this validator's business" do
      assert MemoriesValidator.validate(%{}) == :ok
      assert MemoriesValidator.validate(%{"memories" => nil}) == :ok
    end

    test "a good declaration passes" do
      assert MemoriesValidator.validate(ast(%{"source" => "photos"})) == :ok
      assert MemoriesValidator.validate(ast(%{"source" => "photos", "caption" => "caption"})) == :ok
    end

    test "the source is a bare name, never a binding" do
      assert {:error, [msg]} = MemoriesValidator.validate(ast(%{"source" => "$state.photos"}))
      assert msg =~ "BARE"
    end

    test "the source has to exist" do
      assert {:error, [msg]} = MemoriesValidator.validate(ast(%{"source" => "pictures"}))
      assert msg =~ "not a seeded state key"
    end

    test "a field the schema does not have is the silent failure this exists to stop" do
      assert {:error, [msg]} = MemoriesValidator.validate(ast(%{"source" => "photos", "media" => "photo_url"}))
      assert msg =~ "photo_url"
    end

    test "…but the platform's own stamps are always on the row" do
      # created_at / created_by are stamped on every insert, so a pointer may
      # name one no schema declares.
      assert MemoriesValidator.validate(ast(%{"source" => "photos", "at" => "created_at"})) == :ok
    end

    test "a field name has to be a string" do
      assert {:error, [msg]} = MemoriesValidator.validate(ast(%{"source" => "photos", "caption" => 3}))
      assert msg =~ "non-empty string"
    end
  end

  describe "the memories source is everybody's" do
    test "a scopes rule on the declared source is rejected" do
      tree =
        ast(%{"source" => "photos"}, %{
          "scopes" => %{"photos" => %{"row_scope" => "author"}}
        })

      assert {:error, errs} = MemoriesValidator.validate(tree)
      assert Enum.any?(errs, &(&1 =~ "everybody's"))
    end

    test "ANY entry, not only row_scope" do
      # The three readers refuse on the KEY being present, so a rule that
      # withholds no rows would still cost an event its tile and its album.
      tree =
        ast(%{"source" => "photos"}, %{
          "scopes" => %{"photos" => %{"hide_fields" => %{"note" => %{"read_roles" => ["owner"]}}}}
        })

      assert {:error, _} = MemoriesValidator.validate(tree)
    end

    test "a scope on a DIFFERENT list is none of this rule's business" do
      tree =
        ast(%{"source" => "photos"}, %{
          "scopes" => %{"notes" => %{"row_scope" => "author"}}
        })

      assert MemoriesValidator.validate(tree) == :ok
    end

    test "and the ordinary declaration still passes" do
      assert MemoriesValidator.validate(ast(%{"source" => "photos"})) == :ok
    end
  end

  describe "media is never per-round" do
    test "declaring the memories source in epochs is rejected" do
      tree = %{
        "state" => %{"photos" => [], "votes" => []},
        "schemas" => %{"photos" => %{"fields" => %{"image_url" => "text"}}},
        "memories" => %{"source" => "photos"},
        "epochs" => %{"state" => ["votes"], "collections" => ["photos"]}
      }

      assert {:error, errors} = EpochValidator.validate(tree)
      assert Enum.any?(errors, &(&1 =~ "memories" and &1 =~ "photos"))
    end

    test "per-round state beside durable media is fine" do
      tree = %{
        "state" => %{"photos" => [], "votes" => []},
        "schemas" => %{"photos" => %{"fields" => %{"image_url" => "text"}}},
        "memories" => %{"source" => "photos"},
        "epochs" => %{"state" => ["votes"]}
      }

      assert EpochValidator.validate(tree) == :ok
    end
  end

  describe "the corpus" do
    test "every declared pointer resolves against its own page" do
      for {slug, doc} <- docs_on_disk(),
          is_map(doc["ast"]),
          doc["ast"]["memories"] != nil do
        assert MemoriesValidator.validate(doc["ast"]) == :ok, "#{slug} declares a memories pointer that does not resolve"
      end
    end

    test "a photo surface declares where its photos are" do
      # The point of the pointer: without it the platform can only ask whether
      # a page has any rows at all, so the archive wall wears generated
      # artwork on an event somebody photographed.
      declaring =
        for {slug, doc} <- docs_on_disk(), is_map(doc["ast"]), doc["ast"]["memories"] != nil, do: slug

      assert "photo-wall" in declaring
      assert length(declaring) >= 4
    end
  end
end
