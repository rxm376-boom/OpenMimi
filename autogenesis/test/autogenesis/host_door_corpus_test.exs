defmodule Autogenesis.HostDoorCorpusTest do
  @moduledoc """
  CRUD-PLAN §4B — A CONTROL BEHIND A HOST DOOR FIRES A HOST ACTION.

  A co-host passes a `"roles":["owner"]` nav item and a
  `"visible_when":"$context.is_host"` section — that is what running the event
  means — so an `owner_only` action behind either is a button they are shown
  and then refused. The audit found 56 of them across 12 templates
  (match-day's whole "Run the match" screen among them). `owner_only` is for
  what is the owner's ALONE; everything the hosting team does is `host_only`.

  Pinned over the corpus: no action reachable ONLY from behind a host door
  carries `owner_only` anywhere in its tree.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Templates

  # Only the doors a co-host PASSES. An `is_owner` section with an owner_only
  # action is consistent (both say "the owner alone"); the corpus sweep moved
  # every event-running one of those to is_host + host_only as well, and the
  # rest — a personal blog's own delete — are the owner's by design.
  @host_gates ["$context.is_host"]

  defp host_screens(ast) do
    items = get_in(ast, ["nav", "items"]) || []

    for %{"screen" => s, "roles" => roles} <- items,
        is_list(roles),
        "owner" in roles,
        into: MapSet.new(),
        do: s
  end

  # {action_name => [behind_host_door?]} for every reference in the tree.
  defp refs(node, names, door?, acc) when is_map(node) do
    door? = door? or node["visible_when"] in @host_gates

    acc =
      Enum.reduce(node, acc, fn
        {k, v}, acc when is_binary(v) ->
          if (String.ends_with?(k, "action") or String.ends_with?(k, "action_id")) and
               MapSet.member?(names, v),
             do: Map.update(acc, v, [door?], &[door? | &1]),
             else: acc

        _, acc ->
          acc
      end)

    node |> Map.values() |> Enum.reduce(acc, &refs(&1, names, door?, &2))
  end

  defp refs(list, names, door?, acc) when is_list(list),
    do: Enum.reduce(list, acc, &refs(&1, names, door?, &2))

  defp refs(_, _, _, acc), do: acc

  defp owner_only?(x) when is_map(x),
    do: x["owner_only"] == true or Enum.any?(Map.values(x), &owner_only?/1)

  defp owner_only?(x) when is_list(x), do: Enum.any?(x, &owner_only?/1)
  defp owner_only?(_), do: false

  def offenders(ast) do
    actions = Map.get(ast, "actions") || %{}
    names = actions |> Map.keys() |> MapSet.new()
    locked = host_screens(ast)

    found =
      Enum.reduce(Map.get(ast, "screens") || %{}, %{}, fn {screen, tree}, acc ->
        refs(tree, names, MapSet.member?(locked, screen), acc)
      end)

    for {name, doors} <- found,
        doors != [],
        Enum.all?(doors, & &1),
        owner_only?(actions[name]),
        do: name
  end

  test "no template puts an owner_only action behind a host door" do
    found =
      for t <- Templates.corpus(),
          names = offenders(t["ast"]),
          names != [],
          do: {t["slug"], Enum.sort(names)}

    assert found == [], "owner_only behind a host door: #{inspect(found)}"
  end

  test "negative control: both door shapes are caught, and a shared control is not" do
    ast = fn action_gate, door ->
      %{
        "nav" => %{"items" => [%{"screen" => "manage", "roles" => if(door == :nav, do: ["owner"], else: nil)}]},
        "screens" => %{
          "manage" => %{
            "type" => "Page",
            "children" => [
              %{
                "type" => "Section",
                "visible_when" => if(door == :section, do: "$context.is_host", else: nil),
                "children" => [%{"type" => "Button", "action_id" => "kick_off"}]
              }
            ]
          }
        },
        "actions" => %{"kick_off" => Map.merge(%{"type" => "update_state"}, action_gate)}
      }
    end

    assert offenders(ast.(%{"owner_only" => true}, :nav)) == ["kick_off"]
    assert offenders(ast.(%{"owner_only" => true}, :section)) == ["kick_off"]
    assert offenders(ast.(%{"host_only" => true}, :nav)) == []
    assert offenders(ast.(%{"owner_only" => true}, :none)) == []
  end
end
