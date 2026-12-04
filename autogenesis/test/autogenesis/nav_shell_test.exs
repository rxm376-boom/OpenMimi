defmodule Autogenesis.NavShellTest do
  @moduledoc """
  NAV-PLAN §3 — a nav bar the GUESTS cannot use.

  An event is one page by default. The shape that never earns a shell is a nav
  whose only real destination is the host's own admin tab: the guest gets a tab
  strip that cannot take them anywhere. `collapse_host_only_nav/1` drops that
  bar and puts the host's room behind a door, because dropping the nav alone
  would orphan the screen and an unreachable screen is an AstIntegrity error —
  a fix_code pass (a model call) spent on an edge the platform can wire.

  COMPONENT-CONTRACT-PLAN §3 (owner, Sep 24 2026) widened it: an event has no
  tab bar at all, so every nav goes, however many destinations it had. The
  narrowings that remain: no second door beside one the page already has, no
  door to the entry screen, and none to the Memories page, which the platform
  shows by itself.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AstRepair, Templates}

  @source_dir Path.expand("../../priv/templates", __DIR__)

  defp ast(nav, opts \\ []) do
    %{
      "initial_screen" => "home",
      "actions" => Keyword.get(opts, :actions, %{}),
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Band", "children" => [%{"type" => "Heading", "content" => "The sale"}]},
            %{"type" => "Section", "title" => "Up for grabs",
              "children" => [%{"type" => "Text", "content" => "Everything must go."}]}
          ]
        },
        # REAL CONTENT ON PURPOSE: a config home holding nothing but a header is
        # PRUNED (screen + nav item) by the CONFIG HOME repair, which is correct
        # and which silently emptied this fixture's nav on the first run.
        "manage" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "PageHeader", "title" => "Run the sale"},
            %{"type" => "Section", "title" => "Pricing",
              "children" => [%{"type" => "Stepper", "bind" => "$state.price", "label" => "Price"}]}
          ]
        },
        "wall" => %{
          "type" => "Page",
          "children" => [%{"type" => "PageHeader", "title" => "The wall"}]
        }
      },
      "nav" => %{"items" => nav}
    }
  end

  defp guest, do: %{"label" => "Sale", "screen" => "home", "icon" => "cart"}
  defp second, do: %{"label" => "Wall", "screen" => "wall", "icon" => "image"}
  defp host, do: %{"label" => "Manage", "screen" => "manage", "icon" => "settings", "roles" => ["owner"]}

  defp doors(out) do
    for {_name, %{"children" => kids}} <- out["screens"],
        %{"action_id" => id} = node <- kids,
        is_binary(id),
        String.starts_with?(id, "nav_to_"),
        do: node
  end

  test "one public tab plus a gated Manage tab is not navigation: the bar goes, a door arrives" do
    out = AstRepair.repair_all(ast([guest(), host()]))

    refute Map.has_key?(out, "nav")

    assert [door] = doors(out)
    assert door["label"] == "Manage"
    assert door["visible_when"] == "$context.is_host"
    assert door["action_id"] == "nav_to_manage"
    # The SHAPE, not the whole map: a later repair stamps `open_to` on
    # actions, and a test that compares a repaired map whole breaks on every
    # unrelated widening.
    assert out["actions"]["nav_to_manage"]["type"] == "navigate"
    assert out["actions"]["nav_to_manage"]["screen"] == "manage"

    # AFTER the opener, not before it — the host's door is not the first thing
    # anybody reads on their own event.
    assert Enum.find_index(out["screens"]["home"]["children"], &(&1 == door)) == 1
  end

  # COMPONENT-CONTRACT-PLAN §3 (owner, Sep 24 2026): no tab bar at all. Two
  # guest destinations used to keep the bar; now every bar goes and each
  # screen it was the only way into gets a door, host-gated when its item was.
  test "two guest destinations lose the bar too, and each gets a door" do
    out = AstRepair.repair_all(ast([guest(), second(), host()]))

    refute Map.has_key?(out, "nav")
    assert Enum.map(doors(out), & &1["action_id"]) == ["nav_to_wall", "nav_to_manage"]
    assert Enum.find(doors(out), &(&1["action_id"] == "nav_to_manage"))["visible_when"] == "$context.is_host"
    refute Map.has_key?(Enum.find(doors(out), &(&1["action_id"] == "nav_to_wall")), "visible_when")
  end

  test "the Memories page never gets a door" do
    base = ast([guest(), %{"label" => "Memories", "screen" => "after"}])
    base = put_in(base, ["screens", "after"], %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "How it went"}]})
    out = AstRepair.repair_all(base)

    refute Map.has_key?(out, "nav")
    assert doors(out) == []
    assert Map.has_key?(out["screens"], "after")
  end

  test "a host screen the page already reaches gets no second door" do
    out =
      AstRepair.repair_all(
        ast([guest(), host()], actions: %{"open_shop" => %{"type" => "navigate", "screen" => "manage"}})
      )

    refute Map.has_key?(out, "nav")
    assert doors(out) == []
    refute Map.has_key?(out["actions"], "nav_to_manage")
  end

  test "an item pointing at the entry screen needs no door at all" do
    out = AstRepair.repair_all(ast([guest(), %{"label" => "Tools", "screen" => "home", "roles" => ["owner"]}]))

    refute Map.has_key?(out, "nav")
    assert doors(out) == []
  end

  test "a nav of nothing but host tabs collapses, and the doors keep the bar's order" do
    out =
      AstRepair.repair_all(
        ast([
          host(),
          %{"label" => "Stock", "screen" => "wall", "icon" => "inventory", "roles" => ["owner"]}
        ])
      )

    refute Map.has_key?(out, "nav")
    assert Enum.map(doors(out), & &1["label"]) == ["Manage", "Stock"]
    assert Enum.all?(doors(out), &(&1["visible_when"] == "$context.is_host"))
  end

  test "an unlabelled item takes the room's own title, so the door and the room agree" do
    out = AstRepair.repair_all(ast([guest(), %{"screen" => "manage", "roles" => ["owner"]}]))

    assert [%{"label" => "Run the sale"}] = doors(out)
  end

  test "the repair is idempotent" do
    once = AstRepair.repair_all(ast([guest(), host()]))
    assert AstRepair.repair_all(once) == once
  end

  test "no offerable template can leave a guest a bar with one tab on it" do
    # THE GREEN HALF, stated as the invariant rather than as "nothing moved" —
    # a presence check would fail for reasons that have nothing to do with this
    # rule.
    offerable = Templates.list_summaries() |> Enum.map(& &1["slug"]) |> MapSet.new()

    for %{"slug" => slug, "ast" => ast} <- Templates.corpus(), slug in offerable do
      out = AstRepair.repair_all(ast)

      assert guest_tabs(out) != 1,
             "#{slug}: ships a nav whose guests have exactly one destination"

      assert guest_tabs(ast) != 1,
             "#{slug}: the FILE ships that nav, and the repair should not be what hides it"
    end
  end

  defp guest_tabs(ast) do
    case ast["nav"] do
      %{"items" => items} when is_list(items) ->
        Enum.count(items, fn it ->
          roles = it["roles"]
          vis = "#{it["visible_when"]}"

          not ((is_list(roles) and roles != []) or String.contains?(vis, "is_host") or
                 String.contains?(vis, "is_owner"))
        end)

      _ ->
        0
    end
  end

  test "and it fires on the shape the corpus used to ship" do
    # THE RED HALF. Reconstruct what bake-sale looked like before NAV-PLAN §2 —
    # one public tab, one owner-gated Manage tab — from the file itself, so this
    # cannot pass by agreeing with a fixture nobody maintains.
    doc =
      @source_dir |> Path.join("bake-sale.json") |> Autogenesis.SourceText.read!() |> Jason.decode!()

    before =
      doc["ast"]
      |> Map.put("nav", %{
        "items" => [
          %{"label" => "Table", "icon" => "cart", "screen" => "shop"},
          %{"label" => "Manage", "icon" => "settings", "screen" => "manage", "roles" => ["owner"]}
        ]
      })

    out = AstRepair.repair_all(before)

    refute Map.has_key?(out, "nav")
  end
end
