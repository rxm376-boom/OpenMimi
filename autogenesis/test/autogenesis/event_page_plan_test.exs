defmodule Autogenesis.EventPagePlanTest do
  @moduledoc """
  EVENT-PAGE-PLAN §2 and §3 (Sep 21 2026): the shells' openings, the page's
  big title following the event's name, Bold moving by default, and the RSVP's
  compact look as a prop the host can change. (§1, the event's head, is
  `AutogenesisWeb.EventHeadTest`.)
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Builds, ComponentReference, Headline, Motif, Repo, Sandbox, Templates}
  alias Autogenesis.Builds.Draft
  alias Autogenesis.Sandbox.Store

  @shells ~w(gathering day_of decision series trip)

  defp home(archetype), do: Templates.shell_for(archetype)["ast"]["screens"]["home"]

  defp walk(%{} = node, acc), do: Enum.reduce(Map.values(node), [node | acc], &walk/2)
  defp walk(list, acc) when is_list(list), do: Enum.reduce(list, acc, &walk/2)
  defp walk(_, acc), do: acc

  defp nodes(tree, type), do: tree |> walk([]) |> Enum.filter(&(&1["type"] == type))

  # ══ §3 the shells ══════════════════════════════════════════════════════════

  describe "every shell's opening" do
    for archetype <- @shells do
      @archetype archetype

      test "#{archetype}: the ONE Rsvp is in the opening banner, compact" do
        page = home(@archetype)
        [band | _] = page["children"]
        assert band["type"] == "Band"

        # One Rsvp on the page (the doctrine's rule, and the one the platform
        # reads the RSVP's questions from) – and it is the banner's.
        assert [rsvp] = nodes(page, "Rsvp")
        assert [^rsvp] = nodes(band, "Rsvp")
        # COMPONENT-CONTRACT-PLAN §4: the compact look is a preset now.
        assert rsvp["preset"] == "compact"
        refute Map.has_key?(rsvp, "layout")
        refute Enum.any?(page["children"], &(&1["role"] == "people"))
      end

      test "#{archetype}: the eyebrow follows the phase, and the host is named" do
        [band | _] = home(@archetype)["children"]
        phase_aware = nodes(band, "Match") |> Enum.map(& &1["value"])
        assert "$context.event.phase" in phase_aware

        assert Enum.any?(nodes(band, "Text"), &(&1["content"] == "Hosted by $context.owner_name"))
      end

      test "#{archetype}: no empty line reports the host's unfinished work to a guest" do
        text = home(@archetype) |> Jason.encode!()
        refute text =~ "The host has not"
      end
    end

    test "a list the host fills stays off a guest's page until it has something in it" do
      page = home("gathering")
      need = Enum.find(page["children"], &(&1["title"] == "What we still need"))
      assert need["visible_when"] == "$state.items || $context.is_host"

      claim = Enum.find(page["children"], &(&1["title"] == "I can bring this"))
      # A claim form with nothing to claim is no use to anybody, host included.
      assert claim["visible_when"] == "$state.items"

      [stat] = nodes(page, "StatRow")
      assert stat["visible_when"] == "$state.bring_count"
    end

    test "the decision shell says it is still deciding only while it is" do
      [band | _] = home("decision")["children"]
      [outer | _] = nodes(band, "Match") |> Enum.filter(&(&1["value"] == "$context.event.lifecycle"))
      assert outer["cases"]["tbd"]["content"] == "Picking a day"
      assert outer["default"]["value"] == "$context.event.phase"
    end
  end

  # ══ §3 the compact look is a real, host-editable prop ═════════════════════

  describe "the Rsvp's look" do
    test "is in the contract the prompt and the validator both read" do
      assert "preset" in ComponentReference.props("Rsvp")
      assert ComponentReference.prop_enums()["Rsvp"]["preset"] == ~w(card compact poster list)
    end

    defp ast(props \\ %{}) do
      %{"ui" => %{"type" => "Page", "nid" => "n_page", "children" => [Map.merge(%{"type" => "Rsvp", "nid" => "n_rsvp"}, props)]}}
    end

    defp set(ast, props), do: Draft.apply_node_op(ast, "set_style", ["ui", "children", 0], "Rsvp", Map.put(props, "nid", "n_rsvp"))
    defp prop(ast, k), do: get_in(ast, ["ui", "children", Access.at(0), k])

    test "the host can switch it, and nothing else gets through" do
      {:ok, out} = set(ast(), %{"preset" => "poster"})
      assert prop(out, "preset") == "poster"

      {:ok, out} = set(out, %{"preset" => "sideways"})
      assert prop(out, "preset") == "poster"

      {:ok, out} = set(out, %{"preset" => ""})
      assert prop(out, "preset") == nil
    end

    # An older app still sends the old spelling; it still lands.
    test "the old layout switch still works for an older app" do
      {:ok, out} = set(ast(), %{"layout" => "compact"})
      assert prop(out, "layout") == "compact"
    end
  end

  # ══ §2 Bold moves by default ═══════════════════════════════════════════════

  describe "the artwork's motion" do
    test "Bold floats the drawing's own figure when it declares no motion" do
      assert %{"effect" => "float"} = Motif.motion_for(%{"layers" => []}, "subject")
    end

    # Mirrored: the same still drawing in any other variant stays still.
    test "Quiet, Photo and None stay still" do
      for v <- ~w(ground photo none), do: assert(Motif.motion_for(%{"layers" => []}, v) == nil, v)
    end

    test "a drawing's own declared motion always wins" do
      declared = %{"effect" => "fall", "seconds" => 12.0, "count" => 3}
      assert Motif.motion_for(%{"motion" => declared}, "subject") == declared
      assert Motif.motion_for(%{"motion" => declared}, "ground") == declared
    end
  end

  # ══ §3 the page's big title follows the event's name ══════════════════════

  describe "the headline" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Accounts.register_user(%{email: "headline-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

      %{owner: owner}
    end

    defp event(owner, title, headline) do
      ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => []}}, "state" => %{"event_name" => headline}}
      {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: Jason.encode!(ast), owner_id: owner.id, title: title})
      b
    end

    defp headline(b), do: (Store.get_raw(b.id, "app_state") || %{})["event_name"]

    defp rename(b, owner, title) do
      {:ok, _} = Builds.save_title(b.id, title, nil, owner.id)
    end

    test "a headline that is still the event's name follows a rename", %{owner: owner} do
      b = event(owner, "Friendsgiving", "Friendsgiving")
      rename(b, owner, "Friendsgiving at Ana's")
      assert headline(b) == "Friendsgiving at Ana's"
    end

    # Mirrored: the same rename over a headline the host wrote leaves it be.
    test "a headline the host typed is theirs, and stays", %{owner: owner} do
      b = event(owner, "Friendsgiving", "The big one 🦃")
      rename(b, owner, "Friendsgiving at Ana's")
      assert Sandbox.get_build!(b.id).title == "Friendsgiving at Ana's"
      refute headline(b) == "Friendsgiving at Ana's"
    end

    test "the platform's own words follow too – what create wrote, and later renames", %{owner: owner} do
      b = event(owner, "Potluck", "Potluck – bring a dish")
      # What the copy pass wrote at create is the platform's, not the host's.
      _ = Headline.settle(%{"state" => %{"event_name" => "Potluck – bring a dish"}}, b.id, "Potluck")
      rename(b, owner, "Autumn potluck")
      assert headline(b) == "Autumn potluck"
      # …and the name it just took is remembered, so the next rename follows.
      rename(b, owner, "Autumn potluck at Sam's")
      assert headline(b) == "Autumn potluck at Sam's"
    end

    test "a shell still on its placeholder takes the name at create" do
      ast = Headline.settle(%{"state" => %{"event_name" => "Your event"}}, nil, "Game night")
      assert ast["state"]["event_name"] == "Game night"

      kept = Headline.settle(%{"state" => %{"event_name" => "Tuesday Trivia"}}, nil, "Game night")
      assert kept["state"]["event_name"] == "Tuesday Trivia"
    end

    test "a page with no headline is left alone", %{owner: owner} do
      ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => []}}, "state" => %{"club" => "x"}}
      {:ok, b} = Sandbox.create_build(%{prompt: "x", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Club"})
      rename(b, owner, "Club night")
      assert Store.get_raw(b.id, "app_state") == nil
    end
  end
end
