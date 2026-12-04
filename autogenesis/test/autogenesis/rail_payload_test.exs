defmodule Autogenesis.RailPayloadTest do
  @moduledoc """
  THE HOME RAIL'S PAYLOAD — SHELL-PLAN §2.

  Every card promises the same four facts, and two of them are new here: the
  place line and how many people have not answered. Against the database,
  because the second one is a subtraction over two grouped queries and the
  only interesting failures are about which rows those queries count.

  THE PIN THAT MATTERS is `roster_sizes/1` against `roster_size/1`. They
  answer the same question two ways — one in SQL for a list, one in two list
  reads for a single build — and the batch exists only so the rail does not
  fire eighteen queries to paint nine rows. The moment they disagree, the
  desk chases people the card says have answered.

  `outstanding` NULL IS NOT ZERO, and that is asserted too: a single-build
  payload (a rename, a visibility change) does not measure a roster, and a
  card that read that as "All set" would announce something nobody checked.
  """
  use ExUnit.Case

  alias Autogenesis.{Participants, Rsvps, Sandbox}
  alias AutogenesisWeb.ChannelSerializers, as: S

  # A page with its RSVP – one without asks nobody anything, so nobody is
  # "to answer" (WALK-LOG Journey 40; tested beside the outstanding count).
  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": [{\"type\": \"Rsvp\"}]}}, \"state\": {}}"
  @shop_ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  # These rows OUTLIVE the run (`:auto`), and `unique_integer/1` restarts with
  # the VM — so the clock goes in the key too, which is this repo's own
  # convention for every DB-backed test.
  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email:
          "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  # MODULE LEVEL, never inside a describe — ExUnit rejects a def in a describe
  # block, and a 4-space one also hides from the scan that looks for the
  # 2-space kind.
  @poll_ast Jason.encode!(%{
              "initial_screen" => "home",
              "screens" => %{
                "home" => %{"type" => "Page", "children" => [%{"type" => "DatePoll"}]}
              },
              "state" => %{}
            })

  defp deciding(owner, ast \\ @poll_ast) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "which night",
        raw_code: ast,
        owner_id: owner.id,
        title: "Deciding"
      })

    {:ok, build} = Sandbox.set_lifecycle(build.id, "tbd", "dated")
    build
  end

  defp vote(build, member, date) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    Autogenesis.Repo.insert_all(Autogenesis.Sandbox.CollectionRecord, [
      %{
        build_id: build.id,
        surface: "internal",
        collection: "date_votes",
        record_id: "#{member}-#{date}-#{System.unique_integer([:positive])}",
        data: %{"voter_key" => "#{member}:#{date}", "date" => date},
        inserted_at: now,
        updated_at: now
      }
    ])
  end

  # The detail columns go on with a bare changeset rather than through
  # `set_event_details/3`: that path geocodes a location it has no coordinates
  # for, and a fixture has no business reaching the network.
  defp event(owner, details \\ %{}) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night"
      })

    if details == %{} do
      Sandbox.get_build!(build.id)
    else
      build
      |> Ecto.Changeset.change(details)
      |> Autogenesis.Repo.update!()
    end
  end

  defp guest(build, name) do
    token = "guest:#{name}-#{System.os_time(:microsecond)}"
    {:ok, _} = Participants.upsert(build.id, token, %{"name" => name, "signature_name" => name})
    token
  end

  describe "roster_sizes/1 counts what roster_size/1 counts" do
    test "for an owner alone, with collaborators, and with joined guests" do
      owner = account("owner")
      collab = account("collab")
      other = account("other")

      alone = event(owner)
      shared = event(owner)
      mixed = event(owner)

      :ok = Sandbox.add_member(shared, collab.id, "invite")
      :ok = Sandbox.add_member(mixed, collab.id, "invite")
      :ok = Sandbox.add_member(mixed, other.id, "invite")
      guest(mixed, "ana")
      guest(mixed, "bo")

      builds = [alone, shared, mixed]
      batch = Rsvps.roster_sizes(builds)

      for b <- builds do
        assert Map.get(batch, b.id) == Rsvps.roster_size(b.id),
               "batch and single disagree for build #{b.id}"
      end

      assert Map.get(batch, alone.id) == 1
      assert Map.get(batch, shared.id) == 2
      assert Map.get(batch, mixed.id) == 5
    end

    test "a pre-provisioned invitee nobody has claimed is not on the roster" do
      owner = account("owner")
      build = event(owner)

      # invite_by_email pre-provisions these; an invitee who never opened the
      # link is not a member, and counting them would make the card say people
      # are outstanding who do not exist.
      {:ok, _} =
        Participants.upsert(build.id, "pending:someone@example.com", %{"name" => "Someone"})

      assert Rsvps.roster_sizes([build]) |> Map.get(build.id) == 1
      assert Rsvps.roster_size(build.id) == 1
    end

    test "the empty list, and a build the batches never saw" do
      assert Rsvps.roster_sizes([]) == %{}
      assert Rsvps.roster_sizes([%{id: -1, owner_id: 7}]) == %{-1 => 1}
    end
  end

  describe "outstanding/2" do
    test "is the roster minus the answers, floored at zero" do
      counts = fn n -> %{going: 0, maybe: 0, no: 0, headcount: 0, responded: n, pending: 0} end

      assert Rsvps.outstanding(5, counts.(2)) == 3
      assert Rsvps.outstanding(5, counts.(5)) == 0
      assert Rsvps.outstanding(2, counts.(9)) == 0
      assert Rsvps.outstanding(0, counts.(0)) == 0
    end

    test "and answers zero rather than raising on a shape it does not know" do
      assert Rsvps.outstanding(5, nil) == 0
      assert Rsvps.outstanding(nil, %{responded: 1}) == 0
      assert Rsvps.outstanding(5, %{going: 1}) == 0
    end
  end

  describe "the card's facts on the list payload" do
    test "place, the outstanding count, and the album stamp" do
      owner = account("owner")
      collab = account("collab")

      build =
        event(owner, %{
          archetype: "gathering",
          location: %{"name" => "The Bell", "address" => "1 Damen Ave"}
        })

      :ok = Sandbox.add_member(build, collab.id, "invite")
      {:ok, _} = Rsvps.set(build.id, Integer.to_string(owner.id), %{"status" => "going"})

      [row] =
        S.build_summaries([Sandbox.get_build!(build.id)], fn _ -> "owner" end, viewer: owner.id)

      assert row["place"] == "The Bell"
      # THE STREET IS NOT ON THE RAIL. It has no viewer gate of its own.
      refute String.contains?(row["place"], "Damen")

      # Two on the roster, one has answered.
      assert row["outstanding"] == 1
      assert row["rsvp_counts"]["going"] == 1

      # No album has changed on this build, so there is nothing to badge.
      assert row["memories_at"] == nil
      # …and nothing in it: the memory tile's count is 0, measured.
      assert row["memories_count"] == 0
    end

    # THE MEMORY TILE'S COUNT (owner, Sep 29 2026): the photos and files in
    # the album everybody sees, from the album stamp the list already reads.
    test "the album stamp carries the memory tile's count" do
      owner = account("owner")
      build = event(owner, %{archetype: "gathering"})

      Sandbox.Store.put_quiet(build.id, "archive_media_seen", %{
        "count" => 7,
        "at" => "2026-09-20T18:00:00Z",
        "refs" => ["a", "b", "c", "d", "e", "f", "g"]
      })

      [row] = S.build_summaries([Sandbox.get_build!(build.id)], fn _ -> "owner" end, viewer: owner.id)
      assert row["memories_count"] == 7
      assert row["memories_at"] == "2026-09-20T18:00:00Z"

      # A single-build payload does not measure it, and says so with nil.
      assert S.build_summary(Sandbox.get_build!(build.id), "owner")["memories_count"] == nil
    end

    test "a page that asks nobody anything has nobody to answer (WALK-LOG Journey 40)" do
      owner = account("owner")
      buyer = account("buyer")

      {:ok, shop} = Sandbox.create_build(%{prompt: "bake sale", raw_code: @shop_ast, owner_id: owner.id, title: "Bake Sale"})
      :ok = Sandbox.add_member(shop, buyer.id, "invite")

      [row] = S.build_summaries([Sandbox.get_build!(shop.id)], fn _ -> "owner" end, viewer: owner.id)
      assert row["outstanding"] == 0
    end

    test "the host is not someone to answer on their own card until they answer (the walk, Sep 23)" do
      owner = account("owner")
      guest = account("guest")

      fresh = event(owner, %{archetype: "gathering"})
      invited = event(owner, %{archetype: "gathering"})
      :ok = Sandbox.add_member(invited, guest.id, "invite")

      rows =
        [fresh, invited]
        |> Enum.map(&Sandbox.get_build!(&1.id))
        |> S.build_summaries(fn _ -> "owner" end, viewer: owner.id)
        |> Map.new(&{&1["id"], &1})

      # A brand-new event said "1 to answer", and the one was the host.
      assert rows[fresh.id]["outstanding"] == 0
      assert rows[invited.id]["outstanding"] == 1

      # The desk's roster still has the host on it.
      assert Rsvps.roster_size(fresh.id) == 1
    end

    test "a single-build payload measures no roster, and says so with nil" do
      owner = account("owner")
      build = event(owner, %{archetype: "gathering"})

      row = S.build_summary(Sandbox.get_build!(build.id), "owner")

      # NOT ZERO. Zero is a claim that nobody is outstanding; this payload did
      # not look, and a card must be able to tell the difference.
      assert row["outstanding"] == nil
      assert row["memories_at"] == nil
      # The facts that ride every payload because they are columns.
      assert row["place"] == "Place not set"
      assert Map.has_key?(row, "start_time")
    end

    test "a shape that gathers nobody carries no place line at all" do
      owner = account("owner")
      build = event(owner, %{archetype: "log"})

      row = S.build_summary(Sandbox.get_build!(build.id), "owner")
      assert row["place"] == nil
    end
  end

  describe "the scheduling line on an event with no date yet" do
    # SHELL-PLAN §5. `Autogenesis.Scheduling` is tested on its own; what is
    # pinned HERE is the composition — that the number reaches the card, that
    # the ROSTER travelling beside it is the one the rail already measured,
    # and that a payload which measured nothing says so rather than zeroing.

    test "the list payload carries the count and the roster beside it" do
      owner = account("owner")
      build = deciding(owner)
      vote(build, "7", "2026-10-01")
      vote(build, "7", "2026-10-02")

      build = Sandbox.get_build!(build.id)
      [row] = S.build_summaries([build], fn _ -> "owner" end)

      assert row["scheduling"]["instrument"] == "date_poll"
      # ONE person, two dates. The rows are not the answer.
      assert row["scheduling"]["answered"] == 1

      # THE SAME ROSTER THE RAIL ALREADY MEASURED, not a second read of the
      # same question. `outstanding` is a SUBTRACTION over this number, so it
      # is not the thing to compare against — the pin is against the batch
      # itself, which is the one owner of "how many are there".
      expected = Rsvps.roster_sizes([build]) |> Map.get(build.id)
      assert row["scheduling"]["roster"] == expected
    end

    test "a tbd page carrying no instrument reports one, with a null shape" do
      owner = account("owner")
      build = deciding(owner, @ast)

      [row] = S.build_summaries([Sandbox.get_build!(build.id)], fn _ -> "owner" end)

      # PRESENT but with no instrument — the state where nobody CAN answer,
      # which the card says out loud. Absent would be indistinguishable from
      # an event that is not deciding anything.
      assert row["scheduling"]["instrument"] == nil
      assert row["scheduling"]["answered"] == 0
    end

    test "an event that is not deciding a date carries no scheduling at all" do
      owner = account("owner")
      build = event(owner, %{archetype: "gathering"})

      [row] = S.build_summaries([Sandbox.get_build!(build.id)], fn _ -> "owner" end)
      assert row["scheduling"] == nil
    end

    test "a single-build payload measures none of it — null, never zero" do
      # Same rule as `outstanding` above, and the same reason: two dozen call
      # sites refresh one row after a rename, and none of them is drawing a
      # card. A zero here would read as "nobody has answered".
      owner = account("owner")
      build = deciding(owner)
      vote(build, "7", "2026-10-01")

      row = S.build_summary(Sandbox.get_build!(build.id), "owner")
      assert row["scheduling"] == nil
    end
  end
end
