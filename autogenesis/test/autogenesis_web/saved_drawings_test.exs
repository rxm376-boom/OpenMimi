defmodule AutogenesisWeb.SavedDrawingsTest do
  @moduledoc """
  THE HOST'S FIVE (owner, Sep 25 2026). Every drawing a host asks for was
  paid for, so it goes into the event's strip and stays there – up to five,
  the one the event wears included. The host removes one to make room; a full
  strip never drops one on its own. And one tap is one drawing.

  The strip is the host's own tooling, not page content: it is written at
  once, while the drawing going ON the event still waits for Save.
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.Motif
  alias Autogenesis.Sandbox
  alias Autogenesis.Builds.Draft
  alias Autogenesis.Workers.MotifRunner

  @endpoint AutogenesisWeb.Endpoint

  @raw ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","nid":"p1","children":[{"type":"Text","nid":"t1","content":"Hi"}]}}})
  @ground ~s|<g><circle cx="20" cy="20" r="6" fill="accent" fill-opacity="0.5"/></g>|

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    n = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "drawings-#{n}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @raw, owner_id: user.id, title: "Picnic"})

    %{build: build, user: user}
  end

  # A drawing as the model returns it: the source is "model" by default.
  defp drawing(id) do
    {:ok, spec} =
      Motif.parse(%{
        "id" => id,
        "vibe" => "citrus-startup",
        "layers" => [
          %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 40, "h" => 40}, "weight" => 0.9, "svg" => @ground}
        ]
      })

    spec
  end

  defp join_owner(user, build) do
    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp strip_ids(build), do: Enum.map(Sandbox.get_build!(build.id).motif_options, & &1["id"])

  defp fill(build, n) do
    Enum.reduce(1..n//1, Sandbox.get_build!(build.id), fn i, b ->
      MotifRunner.keep(b, drawing("look-#{i}"))
      Sandbox.get_build!(b.id)
    end)
  end

  test "one tap is one drawing: the model is asked for one" do
    schema = Motif.Generator.tool_schema().input_schema["properties"]["motifs"]
    assert schema["minItems"] == 1 and schema["maxItems"] == 1
    assert Motif.Generator.system_prompt() =~ "Return ONE motif"
  end

  test "a new drawing goes into the strip at once and onto the page in the draft", %{build: build} do
    MotifRunner.keep(build, drawing("confetti"))

    [kept] = Sandbox.get_build!(build.id).motif_options
    assert kept["id"] =~ ~r/^confetti-/
    assert Draft.look(Draft.get(build.id))["motif"]["id"] == kept["id"], "not on the page in the draft"
    refute (Sandbox.get_build!(build.id).motif || %{})["id"] == kept["id"], "went live before Save"
  end

  test "two drawings the model named alike stay two", %{build: build} do
    b = fill(build, 0)
    MotifRunner.keep(b, drawing("same"))
    MotifRunner.keep(Sandbox.get_build!(build.id), drawing("same"))

    assert [a, c] = strip_ids(build)
    refute a == c
  end

  test "the drawing a new one replaces stays in the strip, saved or waiting", %{build: build, user: user} do
    b = fill(build, 1)
    [first] = strip_ids(b)

    # Save it onto the event, then ask for another.
    socket = join_owner(user, b)
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000
    assert_reply push(socket, "publish_draft", %{}), :ok, _, 2000
    assert Sandbox.get_build!(build.id).motif["id"] == first

    MotifRunner.keep(Sandbox.get_build!(build.id), drawing("second"))
    # And one more before saving the second.
    MotifRunner.keep(Sandbox.get_build!(build.id), drawing("third"))

    ids = strip_ids(build)
    assert first in ids, "the live drawing was lost"
    assert Enum.any?(ids, &String.starts_with?(&1, "second-")), "the unsaved drawing was lost"
    assert Motif.drawn_count(Sandbox.get_build!(build.id)) == 3
  end

  test "picking an earlier drawing keeps the one it replaces", %{build: build, user: user} do
    b = fill(build, 2)
    [newest, older] = strip_ids(b)

    socket = join_owner(user, b)
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000
    assert_reply push(socket, "pick_motif", %{"id" => older}), :ok, %{"staged" => true}, 2000
    assert_reply push(socket, "publish_draft", %{}), :ok, _, 2000

    after_save = Sandbox.get_build!(build.id)
    assert after_save.motif["id"] == older
    assert Enum.sort(strip_ids(build)) == Enum.sort([newest, older]), "a pick dropped a saved drawing"
  end

  test "a full strip refuses Make new artwork until one is removed", %{build: build, user: user} do
    b = fill(build, 5)
    socket = join_owner(user, b)

    ref = push(socket, "regenerate_motif", %{})
    assert_reply ref, :error, %{code: "artwork_full", message: message}, 2000
    assert message =~ "remove one"

    ref = push(socket, "list_motif_options", %{})
    assert_reply ref, :ok, %{"drawn" => 5, "drawn_max" => 5, "options" => options}, 2000
    assert Enum.count(options, & &1["drawn"]) >= 4

    # The one in the draft is on the page: it stays.
    worn = Draft.look(Draft.get(build.id))["motif"]["id"]
    assert_reply push(socket, "dismiss_motif", %{"id" => worn}), :error, %{message: "That one is on the event" <> _}, 2000

    [gone | _] = strip_ids(build) -- [worn]
    assert_reply push(socket, "dismiss_motif", %{"id" => gone}), :ok, _, 2000
    refute gone in strip_ids(build)
    assert Motif.drawn_count(AutogenesisWeb.BuildChannel.Hosting.with_staged_look(Sandbox.get_build!(build.id))) == 4
  end

  test "the strip is not held back by the draft: a Save cannot put an older strip back", %{build: build, user: user} do
    b = fill(build, 1)
    socket = join_owner(user, b)
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000

    # A draft staged before the change still carries a strip of its own.
    Draft.put_look(build.id, %{"motif_options" => []})
    MotifRunner.keep(Sandbox.get_build!(build.id), drawing("later"))

    assert_reply push(socket, "publish_draft", %{}), :ok, _, 2000
    assert length(strip_ids(build)) == 2, "Save wrote the draft's strip over the saved drawings"
  end

  test "choose never trims saved drawings, and only a template leaves the pool when worn" do
    drawn = for i <- 1..4, do: drawing("d#{i}")
    template = Motif.from_template(drawing("t"))
    build = %{motif: hd(drawn), motif_options: tl(drawn) ++ [template]}

    {:ok, _, kept} = Motif.choose(build, template)
    assert Enum.map(kept, & &1["id"]) == Enum.map(drawn, & &1["id"]),
           "the worn drawing should go back, the template should leave"
  end

  describe "Ask Mimi's door onto the five (UX-AUDIT-12)" do
    test "a full strip is said before the tap; a saved drawing can go back on or be removed", %{build: build} do
      full = fill(build, 5)

      assert {:error, msg} = Autogenesis.HostCard.card("artwork", "new=autumn", full)
      assert msg =~ "5 drawings saved" and msg =~ "remove one"

      drawings = Autogenesis.HostCard.saved_drawings(full)
      assert length(drawings) == 5
      assert Enum.all?(drawings, &(&1.name =~ "look"))

      assert {:ok, %{"kind" => "artwork", "pick_id" => pick}} = Autogenesis.HostCard.card("artwork", "pick=2", full)
      assert pick == Enum.at(drawings, 1).id
      assert {:ok, %{"remove_id" => remove}} = Autogenesis.HostCard.card("artwork", "remove=1", full)
      assert remove == hd(drawings).id
      assert {:error, _} = Autogenesis.HostCard.card("artwork", "remove=9", full)

      sheet = Autogenesis.RuntimeLLM.drawings_sheet(full)
      assert sheet =~ "SAVED DRAWINGS (5 of 5)"
      # Newest first, as the strip keeps them.
      assert sheet =~ "1 · look 5"
    end
  end
end
