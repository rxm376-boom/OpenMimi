defmodule Autogenesis.PhotoApprovalTest do
  @moduledoc """
  THE HOST'S GATE ON THE ALBUM, tested where it is actually enforced.

  Nothing here is a stub. `StateProjection.expand_media_gate/3` and
  `project/3` are the real functions the build channel, the community viewer
  and the export path all run, so a rule that passes here is the rule a guest
  is served. That matters more than usual: the cost of a lax verification on
  this feature is one guest seeing another guest's unapproved photograph, and
  a stub that was kinder than the real gate would have proved nothing — the
  `Claims` lesson, in the one place it would hurt most.

  The invariant under everything below: while the gate is on, a photograph
  reaches other guests IF AND ONLY IF it has an approval row. Whoever added it
  always sees their own, and hosts see everything.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Memories, MemoryApprovals}
  alias Autogenesis.StateProjection, as: SP

  @ast %{
    "memories" => %{"source" => "photos", "media" => "image_url", "caption" => "caption"},
    "derived_keys" => %{
      # A view of the wall leaks exactly as much as the wall.
      "recent_photos" => %{"from" => "array_top_n", "source" => "photos", "limit" => 3},
      "photo_count" => %{"from" => "array_count", "source" => "recent_photos"}
    }
  }

  @photos [
    %{"id" => "p1", "created_by" => "ana", "image_url" => "a.jpg"},
    %{"id" => "p2", "created_by" => "bo", "image_url" => "b.jpg"},
    %{"id" => "p3", "created_by" => "bo", "image_url" => "c.jpg"},
    # No id at all — nothing an approval could ever key on.
    %{"created_by" => "ana", "image_url" => "d.jpg"}
  ]

  @state %{"photos" => @photos}

  # p1 and p2 have been let through; p3 and the id-less row have not.
  @approved MapSet.new(["p1", "p2"])

  defp viewer(id, opts \\ []) do
    %{
      owner?: Keyword.get(opts, :owner?, false),
      roles: Keyword.get(opts, :roles, []),
      caller_id: id
    }
  end

  defp gated(base \\ %{}), do: SP.expand_media_gate(base, @ast, @approved)

  defp ids(state), do: state |> Map.get("photos", []) |> Enum.map(&Map.get(&1, "id"))

  describe "the rule the platform injects" do
    test "lands on the source the memories pointer declares" do
      assert %{"photos" => rule} = gated()
      assert rule["row_scope"] == "approved"
      assert rule["author_field"] == "created_by"
      assert MapSet.member?(rule["approved"], "p1")
    end

    test "a page that declares no memories pointer gets no rule at all" do
      assert SP.expand_media_gate(%{}, %{"state" => %{}}, @approved) == %{}
      assert SP.expand_media_gate(%{}, %{"memories" => %{}}, @approved) == %{}
    end

    test "NEVER loosens a row scope the page declared itself" do
      # author-only is strictly stricter than approved-or-author. Widening
      # somebody's declared privacy in order to add ours would be the worst
      # possible outcome of a privacy feature.
      own = %{"photos" => %{"row_scope" => "author", "author_field" => "posted_by"}}

      assert SP.expand_media_gate(own, @ast, @approved) == own
    end

    test "composes with the rest of an existing rule" do
      existing = %{
        "photos" => %{
          "read_roles" => ["member"],
          "hide_fields" => %{"uploader_email" => %{"read_roles" => ["owner"]}}
        }
      }

      %{"photos" => merged} = SP.expand_media_gate(existing, @ast, @approved)

      assert merged["row_scope"] == "approved"
      assert merged["read_roles"] == ["member"]
      assert Map.has_key?(merged, "hide_fields")
    end

    test "an empty approved set is a rule, not an absence" do
      # Nothing has been let through yet. Every guest sees only their own,
      # which is the gate working rather than the gate missing.
      %{"photos" => rule} = SP.expand_media_gate(%{}, @ast, [])

      assert rule["row_scope"] == "approved"
      assert MapSet.size(rule["approved"]) == 0
    end
  end

  describe "what each viewer receives" do
    test "a stranger sees only what has been approved" do
      assert ids(SP.project(@state, gated(), viewer("cass"))) == ["p1", "p2"]
    end

    test "whoever added it always sees their own, approved or not" do
      # bo added p2 (approved) and p3 (pending). Both are theirs.
      assert ids(SP.project(@state, gated(), viewer("bo"))) == ["p1", "p2", "p3"]
    end

    test "a pending photograph is in the author's album, not deleted from it" do
      state = SP.project(@state, gated(), viewer("ana"))

      # ana's id-less row survives for ana — it is hers.
      assert Enum.any?(Map.get(state, "photos"), &(Map.get(&1, "image_url") == "d.jpg"))
    end

    test "the owner sees everything" do
      assert length(Map.get(SP.project(@state, gated(), viewer("zed", owner?: true)), "photos")) == 4
    end

    test "a co-host sees everything" do
      assert length(Map.get(SP.project(@state, gated(), viewer("zed", roles: ["host"])), "photos")) == 4
    end

    test "a row with no id can never have been approved, so nobody else gets it" do
      photos = Map.get(SP.project(@state, gated(), viewer("cass")), "photos")

      refute Enum.any?(photos, &(Map.get(&1, "image_url") == "d.jpg"))
    end

    test "an anonymous viewer is not everybody's author" do
      # caller_id "" must not match rows whose created_by is missing, or a
      # signed-out reader would inherit every unattributed photograph.
      rows = [%{"id" => "x", "image_url" => "x.jpg"}]
      state = SP.project(%{"photos" => rows}, gated(), viewer(""))

      assert Map.get(state, "photos") == []
    end
  end

  describe "the derived cascade — a view of the wall leaks as much as the wall" do
    test "a derived list over the gated source inherits the rule AND the set" do
      scopes = gated() |> SP.expand_row_scopes(@ast)

      assert %{"recent_photos" => rule} = scopes
      assert rule["row_scope"] == "approved"
      # WITHOUT the set travelling, this rule would test against nothing and
      # every row would read as pending — fail-closed, but a wall that shows
      # zero to every guest is not the gate working.
      assert MapSet.member?(rule["approved"], "p1")
    end

    test "a stranger's derived view is filtered, not emptied" do
      scopes = gated() |> SP.expand_row_scopes(@ast)
      state = Map.put(@state, "recent_photos", @photos)

      assert ids(SP.project(state, scopes, viewer("cass"))) == ["p1", "p2"]

      assert SP.project(state, scopes, viewer("cass"))
             |> Map.get("recent_photos")
             |> Enum.map(&Map.get(&1, "id")) == ["p1", "p2"]
    end
  end

  describe "the gate being off costs nothing" do
    test "no rule, and no query, for an event that never turned it on" do
      # Memories.expand_gate/3 returns before it would read the table, which
      # is why this branch is testable with no database at all.
      assert Memories.expand_gate(%{}, @ast, %{photo_approval: false}) == %{}
      assert Memories.expand_gate(%{}, @ast, nil) == %{}
    end

    test "gated?/1 is true only when the switch is on" do
      assert MemoryApprovals.gated?(%{photo_approval: true})
      refute MemoryApprovals.gated?(%{photo_approval: false})
      refute MemoryApprovals.gated?(%{})
      refute MemoryApprovals.gated?(nil)
    end
  end

  describe "the desk row" do
    test "speaks only when something is actually waiting" do
      refute Autogenesis.Watchers.photos_waiting(%{pending_photos: 0}, %{}, nil)
      refute Autogenesis.Watchers.photos_waiting(%{}, %{}, nil)
    end

    test "counts what is waiting and says who can still see it" do
      concern = Autogenesis.Watchers.photos_waiting(%{pending_photos: 3}, %{}, nil)

      assert concern.family == "photos"
      assert concern.about == :hosts
      # A consequence of a switch the host threw themselves — informational,
      # never an alarm.
      assert concern.severity == :info
      assert concern.title =~ "3 photos"
      # The half a host needs in order not to panic: the person who added it
      # has not lost it.
      assert concern.detail =~ "still can"
    end

    test "reads as one picture, not \"1 photos\"" do
      concern = Autogenesis.Watchers.photos_waiting(%{pending_photos: 1}, %{}, nil)

      assert concern.title =~ "1 photo waiting"
      refute concern.title =~ "photos"
    end

    test "is never something Mimi can do by herself" do
      concern = Autogenesis.Watchers.photos_waiting(%{pending_photos: 2}, %{}, nil)

      # Deciding which photographs of somebody's party the rest of the party
      # may see is not a judgement the platform makes on a host's behalf —
      # wanting to look first is the whole reason the gate exists.
      # The row opens the pictures (Review), and the host decides each one.
      assert concern.proposal.kind == :review_photos
      refute "photos" in Autogenesis.Manager.act_families()
      refute Map.has_key?(concern.proposal, :verb)
    end
  end

  describe "partition — the one read both host surfaces use" do
    test "splits media into approved and waiting" do
      items = [
        %{"id" => "p1", "url" => "a.jpg"},
        %{"id" => "p3", "url" => "c.jpg"},
        %{"url" => "d.jpg"}
      ]

      {approved, pending} = MemoryApprovals.partition(items, @approved)

      assert Enum.map(approved, &Map.get(&1, "id")) == ["p1"]
      # The id-less row waits: there is nothing to key an approval on, and
      # private-to-its-author is the safe direction to fail.
      assert length(pending) == 2
    end

    test "an empty set means everything is waiting" do
      {approved, pending} = MemoryApprovals.partition([%{"id" => "p1"}], MapSet.new())

      assert approved == []
      assert length(pending) == 1
    end
  end
end
