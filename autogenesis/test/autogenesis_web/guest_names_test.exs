defmodule AutogenesisWeb.GuestNamesTest do
  @moduledoc """
  WHO SEES WHO DID IT (Sep 17 2026) — a QABox's and a StickerWall's
  `identity`, the promise stamped on each row, and the cut at egress.

  Before this, a question was anonymous to everyone (the host included) and a
  sticker's author was visible to the owner alone. The host now chooses on the
  block, and a row never becomes LESS private than the guest was told.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{GuestNames, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp host, do: %{owner?: false, roles: ["host"], caller_id: 1}
  defp guest(id \\ "guest:x"), do: %{owner?: false, roles: [], caller_id: id}

  defp q(extra), do: Map.merge(%{"id" => "q1", "question" => "Parking?", "answer" => "Yes", "answered" => true, "created_by" => "guest:a", "name" => "Ana"}, extra)

  describe "levels" do
    test "the sets are the component contract's, so the prompt and the cut cannot disagree" do
      enums = Autogenesis.ComponentReference.prop_enums()
      assert enums["QABox"]["identity"] == GuestNames.qa_levels()
      assert enums["StickerWall"]["identity"] == GuestNames.sticker_levels()
    end

    test "defaults, legacy promises, and a sticker wall read tolerantly" do
      assert GuestNames.normalize(:qa, nil) == "hosts"
      assert GuestNames.normalize(:sticker, nil) == "everyone"
      assert GuestNames.normalize(:sticker, "anonymous") == "hosts"
      assert GuestNames.normalize(:qa, "loud") == "hosts"
      # Rows from before rows were stamped keep what they were told.
      assert GuestNames.row_level(:qa, %{}) == "anonymous"
      assert GuestNames.row_level(:sticker, %{}) == "hosts"
    end

    test "two blocks on one collection hold it at the stricter level" do
      ast = %{"screens" => %{"a" => %{"children" => [
        %{"type" => "QABox", "identity" => "everyone"},
        %{"type" => "QABox", "identity" => "anonymous"},
        %{"type" => "StickerWall", "collection" => "wall"}
      ]}}}

      assert GuestNames.map(ast) == %{"questions" => {:qa, "anonymous"}, "wall" => {:sticker, "everyone"}}
    end
  end

  describe "the cut" do
    test "hosts: a host sees who asked, a guest does not" do
      names = %{"questions" => {:qa, "hosts"}}
      state = %{"questions" => [q(%{"identity" => "hosts"})]}

      [h] = GuestNames.scrub_state(state, names, host())["questions"]
      assert h["name"] == "Ana"

      [g] = GuestNames.scrub_state(state, names, guest())["questions"]
      refute Map.has_key?(g, "name")
      refute Map.has_key?(g, "created_by")
      assert g["mine"] == false
    end

    test "everyone: a guest sees the name, never the account id" do
      names = %{"questions" => {:qa, "everyone"}}
      [g] = GuestNames.scrub_state(%{"questions" => [q(%{"identity" => "everyone"})]}, names, guest())["questions"]
      assert g["name"] == "Ana"
      refute Map.has_key?(g, "created_by")
    end

    test "a promise is never loosened: an anonymous question stays anonymous after the box opens up" do
      names = %{"questions" => {:qa, "everyone"}}

      for row <- [q(%{"identity" => "anonymous"}), Map.delete(q(%{}), "identity")] do
        [h] = GuestNames.scrub_state(%{"questions" => [row]}, names, host())["questions"]
        refute Map.has_key?(h, "name")
        refute Map.has_key?(h, "created_by")
      end
    end

    test "but it is tightened at once: a box switched to hosts takes names back from guests" do
      names = %{"questions" => {:qa, "hosts"}}
      [g] = GuestNames.scrub_state(%{"questions" => [q(%{"identity" => "everyone"})]}, names, guest())["questions"]
      refute Map.has_key?(g, "name")
    end

    test "a guest never receives someone else's unanswered question, only their own" do
      names = %{"questions" => {:qa, "hosts"}}
      pending = q(%{"id" => "q2", "answer" => "", "answered" => false, "identity" => "hosts"})
      state = %{"questions" => [q(%{"identity" => "hosts"}), pending]}

      assert length(GuestNames.scrub_state(state, names, guest("guest:b"))["questions"]) == 1
      mine = GuestNames.scrub_state(state, names, guest("guest:a"))["questions"]
      assert length(mine) == 2
      assert Enum.all?(mine, & &1["mine"])
      assert length(GuestNames.scrub_state(state, names, host())["questions"]) == 2
    end

    test "a co-host counts as a host on a sticker wall (it used to be the owner alone)" do
      names = %{"wall" => {:sticker, "hosts"}}
      row = %{"id" => "s", "text" => "🎉", "name" => "Bo", "created_by" => "7", "identity" => "hosts"}
      [h] = GuestNames.scrub_state(%{"wall" => [row]}, names, host())["wall"]
      assert h["name"] == "Bo"
      [g] = GuestNames.scrub_state(%{"wall" => [row]}, names, guest())["wall"]
      refute Map.has_key?(g, "name")
    end
  end

  describe "the desk" do
    test "a page question names its asker when the box lets hosts see it, and no one when it does not" do
      build = %{id: 1, lifecycle: "dated", lifecycle_param: "2026-10-01", location: nil, start_time: nil}
      named = %{id: "r", collection: "questions", body: "Parking?", source: :page, at: "", from: "Ana"}
      row = Autogenesis.Watchers.questions(%{open_questions: [named]}, build, ~D[2026-09-11])
      assert row.title == "Ana's question on your page is waiting on you"
      assert row.detail == "Ana: “Parking?”"

      anon = Map.delete(named, :from)
      row = Autogenesis.Watchers.questions(%{open_questions: [anon]}, build, ~D[2026-09-11])
      assert row.title == "A question on your page is waiting on you"
      refute row.detail =~ "Ana"
    end
  end

  describe "the channel" do
    setup do
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "gn-#{stamp()}@example.com"})

      ast = %{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "QABox", "identity" => "hosts"}]}},
        "state" => %{"questions" => []},
        "actions" => %{}
      }

      {:ok, build} =
        Sandbox.create_build(%{prompt: "q", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Ask away"})

      %{owner: owner, build: build}
    end

    test "a question is stamped with its promise and its name, and only the host gets the name back", %{owner: owner, build: build} do
      {:ok, gsock} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      {:ok, _, gsock} = subscribe_and_join(gsock, "build:#{build.id}", %{"share_token" => build.share_token})
      # A NAME FIRST (owner, Sep 25 2026): a box that is not anonymous asks it.
      ref = push(gsock, "qa_submit", %{"collection" => "questions", "question" => "Is there parking?"})
      assert_reply ref, :error, %{code: "name_required"}, 2_000

      assert_reply push(gsock, "set_participant", %{"name" => "Ana"}), :ok, _, 2_000
      ref = push(gsock, "qa_submit", %{"collection" => "questions", "question" => "Is there parking?"})
      assert_reply ref, :ok, _, 2_000

      [row] = Autogenesis.Collections.list(build.id, "questions")
      assert row["identity"] == "hosts"
      assert row["name"] == "Ana"

      {:ok, reply, _} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
        |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

      owner_rows = get_in(reply, [:state, "questions"]) || []
      assert Enum.any?(owner_rows, &(&1["name"] == "Ana"))

      {:ok, g2} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      {:ok, reply2, _} = subscribe_and_join(g2, "build:#{build.id}", %{"share_token" => build.share_token})
      # Unanswered and not theirs: another guest receives nothing of it.
      assert (get_in(reply2, [:state, "questions"]) || []) == []
    end
  end
end
