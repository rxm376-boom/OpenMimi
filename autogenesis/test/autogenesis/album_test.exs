defmodule Autogenesis.AlbumTest do
  @moduledoc """
  THE ALBUM — every picture from every event, newest first.

  The wall's question turned round. What is pinned here is what the pivot
  costs: the ORDER (newest, where every per-event read is oldest), the SORT
  KEY (the platform's own stamp, never the page-named `at`), the FALLBACK for
  a row nothing can date, the paging, and the one refusal this surface adds —
  a page that scopes its own media does not get aggregated across events.

  Against the database, because the merge reads real builds. The logic itself
  is exercised again in the container harness with a stubbed reader; this is
  the half that proves the reader is really wired to it.
  """
  use ExUnit.Case

  alias Autogenesis.{Archive, Sandbox}

  # A page with a memories pointer, and one without.
  @with_pointer "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {\"photos\": []}, \"schemas\": {\"photos\": {\"fields\": {\"image_url\": \"text\", \"caption\": \"text\"}}}, \"memories\": {\"source\": \"photos\", \"media\": \"image_url\", \"caption\": \"caption\"}}"
  @no_pointer "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {\"photos\": []}}"
  # The same page, with a per-viewer rule on the very rows the pointer names.
  @scoped "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {\"photos\": []}, \"schemas\": {\"photos\": {\"fields\": {\"image_url\": \"text\"}}}, \"scopes\": {\"photos\": {\"row_scope\": \"author\"}}, \"memories\": {\"source\": \"photos\", \"media\": \"image_url\"}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  # UNIQUE ACROSS RUNS, not just within one: these rows outlive the run in
  # :auto mode, and `unique_integer` restarts with the VM.
  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email:
          "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  defp event(owner, title, day, ast \\ @with_pointer) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: title,
        raw_code: ast,
        owner_id: owner.id,
        title: title
      })

    if day, do: {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", day)
    Sandbox.get_build!(build.id)
  end

  # `rows` is a list of {id, stamp_or_nil}.
  defp photos(build, rows) do
    put =
      Enum.map(rows, fn {id, stamp} ->
        %{"id" => id, "image_url" => "https://x/#{id}.jpg", "caption" => "about #{id}"}
        |> then(fn row -> if stamp, do: Map.put(row, "created_at", stamp), else: row end)
      end)

    Sandbox.Store.put_quiet(build.id, "app_state", %{"photos" => put})
    Sandbox.get_build!(build.id)
  end

  defp urls(album), do: Enum.map(album["items"], & &1["url"])

  describe "the merge" do
    test "every picture from every event, newest first" do
      owner = account("album-owner")

      may =
        owner
        |> event("May Picnic", "2026-05-01")
        |> photos([{"m1", "2026-05-01T18:00:00Z"}, {"m2", "2026-05-01T20:00:00Z"}])

      july =
        owner
        |> event("July Fourth", "2026-07-04")
        |> photos([{"j1", "2026-07-04T19:00:00Z"}])

      album = Archive.album([may, july], owner.id)

      assert urls(album) == [
               "https://x/j1.jpg",
               "https://x/m2.jpg",
               "https://x/m1.jpg"
             ]

      assert album["total"] == 3
      refute album["more"]
    end

    test "each picture names the event it came from, and the event is described once" do
      owner = account("album-names")

      build =
        owner
        |> event("Taco Night", "2026-06-06")
        |> photos([{"t1", "2026-06-06T21:00:00Z"}, {"t2", "2026-06-06T22:00:00Z"}])

      album = Archive.album([build], owner.id)
      [first | _] = album["items"]

      assert first["build_id"] == build.id
      assert album["events"] == %{
               to_string(build.id) => %{
                 "title" => "Taco Night",
                 "icon" => build.icon,
                 "when" => "2026-06-06",
                 "can_open" => true,
                 "pin" => nil,
                 "can_pin" => true
               }
             }
    end

    # Owner, Sep 16 2026: a picture with a heart in the memory and none in the
    # album read as broken. Same side table, read for the page.
    test "each picture carries its hearts, and the host can pin from here" do
      owner = account("album-likes")
      friend = account("album-likes-friend")

      build =
        owner
        |> event("Game Night", "2026-06-10")
        |> photos([{"g1", "2026-06-10T20:00:00Z"}, {"g2", "2026-06-10T21:00:00Z"}])

      :ok = Autogenesis.MemoryLikes.like(build.id, "g1", to_string(owner.id))
      :ok = Autogenesis.MemoryLikes.like(build.id, "g1", to_string(friend.id))

      album = Archive.album([build], owner.id)
      by_url = Map.new(album["items"], &{&1["url"], &1})

      assert by_url["https://x/g1.jpg"]["likes"] == 2
      assert by_url["https://x/g1.jpg"]["liked"] == true
      assert by_url["https://x/g2.jpg"]["likes"] == 0
      refute by_url["https://x/g2.jpg"]["liked"]

      # Somebody else's view of the same page: the count, not the owner's heart.
      other = Archive.album([build], friend.id)
      assert Enum.find(other["items"], &(&1["url"] == "https://x/g1.jpg"))["liked"] == true
      refute Enum.find(other["items"], &(&1["url"] == "https://x/g2.jpg"))["liked"]
      refute other["events"][to_string(build.id)]["can_pin"]
    end

    test "who added it never leaves, and the page's own caption does" do
      owner = account("album-by")

      build =
        owner
        |> event("Bonfire", "2026-11-05")
        |> photos([{"b1", "2026-11-05T20:00:00Z"}])

      [item] = Archive.album([build], owner.id)["items"]

      refute Map.has_key?(item, "by")
      assert item["caption"] == "about b1"
      assert item["on"] == "2026-11-05T20:00:00Z"
    end

    test "an event with no pointer contributes nothing and does not break the merge" do
      owner = account("album-nopointer")

      quiet = event(owner, "Just A Plan", "2026-03-03", @no_pointer)

      loud =
        owner
        |> event("Has Photos", "2026-03-04")
        |> photos([{"h1", "2026-03-04T12:00:00Z"}])

      album = Archive.album([quiet, loud], owner.id)

      assert album["total"] == 1
      assert urls(album) == ["https://x/h1.jpg"]
    end
  end

  describe "when a picture is from" do
    test "a row the platform cannot date takes its event's day rather than being dropped" do
      owner = account("album-undated")

      # No `created_at` on the row at all, which is what a seeded or
      # hand-written row looks like.
      june = owner |> event("June", "2026-06-15") |> photos([{"u1", nil}])
      july = owner |> event("July", "2026-07-04") |> photos([{"j1", "2026-07-04T19:00:00Z"}])
      may = owner |> event("May", "2026-05-01") |> photos([{"m1", "2026-05-01T18:00:00Z"}])

      album = Archive.album([june, july, may], owner.id)

      assert urls(album) == [
               "https://x/j1.jpg",
               "https://x/u1.jpg",
               "https://x/m1.jpg"
             ]
    end

    test "an undated row says so rather than reporting a stamp it does not have" do
      owner = account("album-noon")
      build = owner |> event("Undated", "2026-06-15") |> photos([{"u1", nil}])

      [item] = Archive.album([build], owner.id)["items"]

      assert item["on"] == nil
      # The EVENT's day is still on the payload, which is what the client
      # falls back to. A guess dressed as a fact is the thing being avoided.
      assert Archive.album([build], owner.id)["events"][to_string(build.id)]["when"] ==
               "2026-06-15"
    end
  end

  describe "paging" do
    test "the pages tile the list with no overlap and no gap" do
      owner = account("album-paging")

      build =
        owner
        |> event("Many", "2026-03-03")
        |> photos(
          for i <- 1..7 do
            {"p#{i}", "2026-03-03T#{String.pad_leading("#{i}", 2, "0")}:00:00Z"}
          end
        )

      one = Archive.album([build], owner.id, limit: 3, offset: 0)
      two = Archive.album([build], owner.id, limit: 3, offset: 3)
      three = Archive.album([build], owner.id, limit: 3, offset: 6)

      assert urls(one) ++ urls(two) ++ urls(three) ==
               Enum.map(7..1//-1, &"https://x/p#{&1}.jpg")

      assert one["more"] and two["more"]
      refute three["more"]
      # The count is of everything, on every page — it is what the surface
      # says out loud, and a per-page number would be a different claim.
      assert one["total"] == 7 and three["total"] == 7
    end

    test "the events map carries only what is on the page" do
      owner = account("album-eventsmap")

      a = owner |> event("A", "2026-01-01") |> photos([{"a1", "2026-01-01T10:00:00Z"}])
      b = owner |> event("B", "2026-02-02") |> photos([{"b1", "2026-02-02T10:00:00Z"}])

      album = Archive.album([a, b], owner.id, limit: 1)

      assert Map.keys(album["events"]) == [to_string(b.id)]
    end
  end

  describe "the refusal" do
    test "a page that scopes its own media is not aggregated across events" do
      owner = account("album-scoped")

      scoped = owner |> event("Scoped", "2026-04-04", @scoped) |> photos([{"s1", "2026-04-04T10:00:00Z"}])
      open = owner |> event("Open", "2026-04-05") |> photos([{"o1", "2026-04-05T10:00:00Z"}])

      album = Archive.album([scoped, open], owner.id)

      assert urls(album) == ["https://x/o1.jpg"]
      assert album["total"] == 1
    end

    test "the same event still reads normally on its own surface" do
      # The refusal is the ALBUM's, not a change to what an event shows. This
      # is the control that says so: `items_for/2` is untouched.
      owner = account("album-scoped-control")
      scoped = owner |> event("Scoped", "2026-04-04", @scoped) |> photos([{"s1", "2026-04-04T10:00:00Z"}])

      assert [%{"url" => "https://x/s1.jpg"}] =
               Autogenesis.Memories.items_for(scoped, to_string(owner.id))
    end
  end

  # ── the handler's batched read (list_album) ────────────────────────────

  describe "read for the whole album at once" do
    # The rows `list_album` reads, as {source, sql} for every query this
    # process runs while `fun` does.
    defp queries(fun) do
      me = self()
      ref = make_ref()
      id = "album-#{inspect(ref)}"

      :telemetry.attach(id, [:autogenesis, :repo, :query], fn _, _, meta, _ ->
        if self() == me, do: send(me, {ref, meta[:source]})
      end, nil)

      result =
        try do
          fun.()
        after
          :telemetry.detach(id)
        end

      {result, drain(ref, [])}
    end

    defp drain(ref, acc) do
      receive do
        {^ref, source} -> drain(ref, [source | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    # What the handler runs: prime, then the album, inside one scope.
    defp primed(builds, viewer_id) do
      Autogenesis.ReadScope.run(fn ->
        Autogenesis.Memories.prime_tiles(builds)
        Archive.album(builds, viewer_id)
      end)
    end

    # An event whose photos live in a COLLECTION rather than in state — the
    # read that costs two queries per event unprimed.
    defp collection_event(owner, title, day, ids) do
      build = event(owner, title, day)

      Enum.each(ids, fn id ->
        :ok =
          Autogenesis.Collections.insert(build.id, "photos", %{
            "id" => id,
            "image_url" => "https://x/#{id}.jpg",
            "created_at" => "#{day}T12:00:00Z"
          })
      end)

      Sandbox.get_build!(build.id)
    end

    test "the same album, scoped refusal included, with or without the prime" do
      owner = account("album-primed")

      builds = [
        collection_event(owner, "Quiz", "2026-03-01", ["q1", "q2"]),
        collection_event(owner, "Walk", "2026-03-08", ["w1"]),
        owner |> event("Picnic", "2026-03-15") |> photos([{"p1", "2026-03-15T10:00:00Z"}]),
        owner |> event("Scoped", "2026-03-22", @scoped) |> photos([{"s1", "2026-03-22T10:00:00Z"}]),
        event(owner, "Bare", nil, @no_pointer)
      ]

      plain = Archive.album(builds, owner.id)

      assert Enum.sort(urls(plain)) ==
               Enum.sort(["https://x/q1.jpg", "https://x/q2.jpg", "https://x/w1.jpg", "https://x/p1.jpg"])

      assert primed(builds, owner.id) == plain
    end

    test "state and rows are read once for the album, not once per event" do
      owner = account("album-cost")
      builds = for n <- 1..4, do: collection_event(owner, "Night #{n}", "2026-02-0#{n}", ["n#{n}"])

      {_, unprimed} = queries(fn -> Archive.album(builds, owner.id) end)
      {album, sources} = queries(fn -> primed(builds, owner.id) end)

      assert album["total"] == 4
      # unprimed: per event, app_state + the legacy blob (build_stores) and the rows
      assert Enum.count(unprimed, &(&1 == "collection_records")) == 4
      assert Enum.count(sources, &(&1 == "collection_records")) == 1
      assert Enum.count(sources, &(&1 == "build_stores")) == 2
    end
  end
end
