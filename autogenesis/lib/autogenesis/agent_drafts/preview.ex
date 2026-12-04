defmodule Autogenesis.AgentDrafts.Preview do
  @moduledoc "A static, role-projected draft canvas. No joins, runtime rows, mounts or actions are run."
  alias Autogenesis.{
    ActionExecutor,
    Audiences,
    GuestNames,
    GuestPrivacy,
    Occurrence,
    SeedDates,
    StateProjection
  }

  alias AutogenesisWeb.BuildChannel.Preview, as: Guest

  def render(document, build, facts, actor, "host", surface) do
    tree = document |> Audiences.resolve(surface) |> expand_seeds(build)
    owner = actor.user_id == build.owner_id
    role = if owner, do: "owner", else: "participant"
    ctx = context(facts, build, actor.user_id, role, true, owner)

    viewer = %{
      owner?: owner,
      roles: [role, "host"],
      role: role,
      caller_id: actor.user_id,
      list_allowed?: true
    }

    scopes =
      AutogenesisWeb.BuildChannel.Writes.scopes_for(%{build | raw_code: Jason.encode!(tree)})

    state =
      (tree["state"] || %{})
      |> ActionExecutor.recompute_derived(tree)
      |> StateProjection.project(scopes, viewer)

    %{
      "document" => tree,
      "facts" => facts,
      "surface" => surface,
      "context" => ctx,
      "state" => state,
      "rsvp" => %{"mine" => nil},
      "mode" => "host",
      "read_only" => true
    }
  end

  def render(document, build, facts, _actor, mode, _) when mode in ~w(new going) do
    # Always resolve the link viewer's fork, even when a caller supplies surface=internal.
    tree = document |> Audiences.resolve("external") |> expand_seeds(build)
    id = Guest.viewer_key(mode)
    role = "guest"

    viewer = %{
      owner?: false,
      roles: [role],
      role: role,
      caller_id: id,
      list_allowed?: GuestPrivacy.list_allowed?(build, id)
    }

    facts = GuestPrivacy.gate_detail(%{"details" => facts}, build, id)["details"]
    rsvp = %{"mine" => if(mode == "going", do: %{"status" => "going"})}
    ctx = context(facts, build, id, role, false, false)

    policies =
      if Audiences.forked?(document, "external"),
        do: [Audiences.base(document), tree],
        else: [tree]

    initial_state = ActionExecutor.recompute_derived(tree["state"] || %{}, tree)

    state =
      Enum.reduce(policies, initial_state, fn policy, visible ->
        scopes =
          AutogenesisWeb.BuildChannel.Writes.scopes_for(%{
            build
            | raw_code: Jason.encode!(policy)
          })

        visible
        |> StateProjection.project(scopes, viewer)
        |> GuestNames.scrub_state(GuestNames.egress(policy), viewer)
      end)
      |> Audiences.narrow_state(Audiences.referenced_state_keys(tree))
      |> Autogenesis.Screening.scrub_for(Autogenesis.Screening.held_needles(build.id), viewer)

    # Return presentation only. The authoring tree (including actions and raw seeds)
    # is available to the host separately. Redact gated literal copy on the server.
    canvas = tree |> Map.take(~w(screens ui theme initial_screen)) |> redact(ctx, state, rsvp)

    %{
      "document" => canvas,
      "facts" => facts,
      "context" => ctx,
      "rsvp" => rsvp,
      "state" => state,
      "surface" => "external",
      "mode" => mode,
      "read_only" => true
    }
  end

  # Match Builds.load_state before computing the running order or other derived
  # fields. The stored author document keeps its relative expressions.
  defp expand_seeds(tree, build) do
    event_day = Occurrence.next(build)

    for {key, value} <- tree, into: %{} do
      {key, if(key in ["state", "local"], do: SeedDates.expand(value, event_day), else: value)}
    end
  end

  defp context(facts, build, id, role, host?, owner?) do
    event =
      facts
      |> Map.merge(Autogenesis.EventContext.for_build(build, id))
      |> Map.put("title", build.title)

    %{
      "event" => event,
      "role" => role,
      "roles" => [role],
      "user_id" => id,
      "member_id" => id,
      "is_host" => host?,
      "is_owner" => owner?
    }
  end

  defp redact(map, context, state, rsvp) when is_map(map) do
    roles = map["visible_roles"]
    gate = Map.get(map, "show", Map.get(map, "visible_when", true))

    if map["host_only"] == true or map["owner_only"] == true or
         (is_list(roles) and roles != [] and context["role"] not in roles) or
         not allows?(gate, context, state, rsvp) or
         allows?(map["hidden_when"], context, state, rsvp) do
      nil
    else
      for {k, v} <- map,
          k not in ~w(actions action triggers schedules),
          not String.starts_with?(k, "on_"),
          value = redact(v, context, state, rsvp),
          not is_nil(value),
          into: %{},
          do: {k, value}
    end
  end

  defp redact(list, context, state, rsvp) when is_list(list),
    do: Enum.map(list, &redact(&1, context, state, rsvp)) |> Enum.reject(&is_nil/1)

  defp redact(value, _, _, _), do: value

  defp allows?(expr, context, state, rsvp) when is_binary(expr) and expr != "" do
    expr = String.replace(expr, "$rsvp.", "$context.rsvp.")
    ActionExecutor.condition_true?(expr, state, Map.put(context, "rsvp", rsvp))
  end

  defp allows?(value, _, _, _), do: value == true
end
