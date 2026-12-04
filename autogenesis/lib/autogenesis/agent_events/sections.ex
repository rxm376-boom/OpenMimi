defmodule Autogenesis.AgentEvents.Sections do
  @moduledoc "Read the current audience's declared agenda and commitments from its projected event data."
  alias Autogenesis.{
    ActionExecutor,
    Agenda,
    AgentEvents,
    Audiences,
    Claims,
    Collections,
    GuestNames,
    Occurrence,
    Screening,
    SeedDates
  }

  alias Autogenesis.AgentEvents.Privacy
  alias AutogenesisWeb.BuildChannel.Writes

  def read(c, args) do
    {tree, namespace} = AgentEvents.surface(c)
    section = args["section"]
    base_policy = Writes.scopes_for(c.build)

    policies =
      if namespace == "external",
        do: [base_policy, Writes.scopes_for(%{c.build | raw_code: Jason.encode!(tree)})],
        else: [base_policy]

    agenda = safe_agenda(Agenda.spec(tree), policies)

    claims =
      Enum.filter(Claims.specs(tree), fn spec ->
        public_field?(policies, spec.source, spec.item) and
          public_field?(policies, spec.source, spec.holder) and
          (is_nil(spec.via) or public_field?(policies, spec.via.source, spec.via.who))
      end)

    sources =
      case section do
        "agenda" ->
          if agenda, do: [agenda.source], else: []

        "commitments" ->
          Enum.flat_map(claims, fn s ->
            if s.via, do: [s.source, s.via.source], else: [s.source]
          end)
      end

    state = projected(c, tree, namespace, sources, policies)
    offset = Agenda.owner_offset(c.build.id)

    rows =
      case section do
        "agenda" when not is_nil(agenda) ->
          List.wrap(state[agenda.source])
          |> Agenda.parse_items(agenda, offset)
          |> Enum.map(fn item ->
            %{
              "title" => item.title,
              "at" => iso(item.at),
              "day" => Date.to_iso8601(item.day),
              "all_day" => item.all_day,
              "detail" => item.detail
            }
          end)

        "agenda" ->
          []

        "commitments" ->
          Enum.flat_map(claims, fn spec ->
            rows = List.wrap(state[spec.source])
            holders = if spec.via, do: List.wrap(state[spec.via.source]), else: []

            for item <- Claims.parse_items(rows, holders, spec, offset),
                person <- item.people,
                c.role in ["owner", "cohost"] or person.key == to_string(c.identity),
                do: %{
                  "item" => item.item,
                  "holder" => person.name,
                  "mine" => person.key == to_string(c.identity),
                  "at" => iso(item[:at])
                }
          end)
      end

    rows = Privacy.redact(rows)
    cursor = Map.get(args, "offset", 0)
    limit = Map.get(args, "limit", 15)

    %{
      "section" => section,
      "supported" => sources != [],
      "total" => length(rows),
      "rows" => Enum.slice(rows, cursor, limit),
      "next_offset" => if(cursor + limit < length(rows), do: cursor + limit)
    }
  end

  defp iso(%Date{} = day), do: Date.to_iso8601(day)
  defp iso(%NaiveDateTime{} = time), do: NaiveDateTime.to_iso8601(time)
  defp iso(_), do: nil

  defp public_field?(policies, source, field),
    do: Enum.all?(policies, &Privacy.display_field?(source, field, &1))

  defp safe_agenda(nil, _), do: nil

  defp safe_agenda(spec, policies) do
    if public_field?(policies, spec.source, spec.title) and
         public_field?(policies, spec.source, spec.at) do
      if public_field?(policies, spec.source, spec.detail), do: spec, else: %{spec | detail: nil}
    end
  end

  # Fill the native pointer's collection fallback BEFORE projecting. A forbidden
  # or sealed source dropped during projection can never trigger a raw fallback.
  defp projected(c, ast, namespace, sources, policies) do
    socket = %Phoenix.Socket{
      assigns: %{
        scope_viewer: Writes.scope_viewer(c.identity, c.build),
        external_read_keys: if(c.tier == "external", do: Audiences.referenced_state_keys(ast)),
        guest_names: GuestNames.egress(ast),
        screen_held: Screening.held_needles(c.build.id)
      }
    }

    seeds = SeedDates.expand(ast["state"] || %{}, Occurrence.next(c.build))
    state = Map.merge(seeds, Writes.read_app_state(c.build.id, namespace) || %{})

    sources
    |> Enum.uniq()
    |> Enum.reduce(state, fn name, acc ->
      collection? =
        is_map((ast["schemas"] || %{})[name]) or is_map((ast["collections"] || %{})[name])

      if collection? and acc[name] in [nil, []],
        do: Map.put(acc, name, Collections.list(c.build.id, name, namespace)),
        else: acc
    end)
    |> materialize_missing(sources, ast, policies, socket)
    |> project(policies, socket)
  end

  defp materialize_missing(state, sources, ast, policies, socket) do
    derived = ast["derived_keys"] || %{}

    if Enum.any?(sources, &(Map.has_key?(derived, &1) and not Map.has_key?(state, &1))) do
      # A detached agent may read a computed agenda before any native mount has
      # persisted it. Derive only from rows visible to this viewer, and apply
      # the external surface's narrower output cut after the calculation.
      state
      |> project(policies, Phoenix.Socket.assign(socket, :external_read_keys, nil))
      |> ActionExecutor.recompute_derived(ast)
    else
      state
    end
  end

  defp project(state, policies, socket) do
    Enum.reduce(policies, state, fn policy, projected ->
      Writes.project_for_socket(projected, Phoenix.Socket.assign(socket, :scope_config, policy))
    end)
  end
end
