defmodule Autogenesis.AgentEvents.Votes do
  @moduledoc "Choices from the visible Poll and PlaceVote widgets, using their native write paths."
  alias Autogenesis.{ActionExecutor, AgentEvents, AgentEvents.Privacy, PlaceVote}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Writes

  @empty %{"type" => "object", "properties" => %{}, "additionalProperties" => false}
  @confirm Map.merge(@empty, %{
             "properties" => %{"confirm" => %{"enum" => [true]}},
             "required" => ["confirm"]
           })
  @suggest Map.merge(@empty, %{
             "properties" => %{
               "name" => %{"type" => "string", "minLength" => 1, "maxLength" => 120},
               "address" => %{"type" => "string", "maxLength" => 240},
               "lat" => %{"type" => "number", "minimum" => -90, "maximum" => 90},
               "lon" => %{"type" => "number", "minimum" => -180, "maximum" => 180}
             },
             "required" => ["name"]
           })

  def choices(%{"type" => "Poll", "action_id" => id} = n, e, allowed?) when is_binary(id) do
    action = get_in(e.ast, ["actions", id])

    cond do
      not is_map(action) or not allowed?.(action) ->
        []

      (action["owner_only"] == true or action["host_only"] == true) and not host_writer?(e) ->
        []

      not poll_action?(action) ->
        [{"device", "Open poll in Mimi", @empty, :device}]

      true ->
        {source, options} = rows(n["data_source"], e)

        for row <- options,
            {label_field, label} <- first(row, ~w(label text name option)),
            {id_field, option} <- first(row, ~w(id value label)),
            visible_field?(source, label_field, e) and visible_field?(source, id_field, e),
            Privacy.safe_text(label, label_field),
            do:
              {"poll_vote", poll_label(label, action), @empty,
               {:native_button, id, %{"id" => option, "option" => label}}}
    end
  end

  def choices(%{"type" => "PlaceVote"} = n, e, _) do
    collection = n["collection"] || PlaceVote.default_collection()

    if is_binary(collection) and PlaceVote.open?(e.ctx.build) do
      {source, rows} = rows(n["data_source"] || "$state.#{collection}", e)

      suggest =
        {"place_suggest", "Suggest a place", @suggest,
         {:place_vote, "place_vote_suggest", collection, %{}}}

      {options, votes} = PlaceVote.split(rows)

      [suggest | Enum.flat_map(options, &place_option(&1, votes, source, collection, e))]
    else
      []
    end
  end

  def choices(_, _, _), do: []

  # Two poll designs use a List with one authored vote per chip or card. A
  # pointer on its own does not make an arbitrary collection writable.
  def list_choices(
        %{"template" => %{"type" => type} = template} = list,
        %{reachable: true} = e,
        visible?,
        allowed?
      )
      when type in ["Chip", "Card"] do
    view = list["data_source"]

    if list["iterator"] in [nil, "item"] and
         Autogenesis.AgentEvents.DeclaredControls.unfiltered?(list) and
         has_vote_button?(template, e.ast["actions"] || %{}) do
      {source, options} = rows(view, e)

      for row <- options,
          id = row["id"],
          is_binary(id) or is_integer(id),
          label when is_binary(label) and label != "" <- [
            Privacy.safe_text(row["label"], "label")
          ],
          visible_field?(source, "id", e) and visible_field?(source, "label", e),
          nodes = row_nodes(template, row, visible?),
          Enum.any?(nodes, &row_label?/1),
          %{
            "type" => kind,
            "action_id" => action_id,
            "action_payload" => %{"id" => "$item.id"} = payload
          } = control <- nodes,
          kind in ["Button", "Chip"] and map_size(payload) == 1 and
            control["requires"] in [nil, []],
          %{"type" => "vote", "choice" => "$action_payload.id"} = action <- [
            get_in(e.ast, ["actions", action_id])
          ],
          poll_action?(action) and allowed?.(action),
          (action["host_only"] != true and action["owner_only"] != true) or host_writer?(e),
          do:
            {"poll_vote", poll_label(label, action), @empty,
             {:native_button, action_id, %{"id" => id}}}
    else
      []
    end
  end

  def list_choices(_, _, _, _), do: []

  defp has_vote_button?(%{"type" => type, "action_id" => id}, actions)
       when type in ["Button", "Chip"],
       do: match?(%{"type" => "vote"}, actions[id])

  defp has_vote_button?(node, actions) when is_map(node),
    do: Enum.any?(Map.values(node), &has_vote_button?(&1, actions))

  defp has_vote_button?(nodes, actions) when is_list(nodes),
    do: Enum.any?(nodes, &has_vote_button?(&1, actions))

  defp has_vote_button?(_, _), do: false

  defp row_label?(%{"type" => "Text", "content" => "$item.label"}), do: true

  defp row_label?(%{"type" => "Chip", "label" => label}),
    do: label in ["$item.label", "$item.label ($item.votes)"]

  defp row_label?(_), do: false

  defp row_nodes(%{} = node, row, visible?) do
    if visible?.(node) do
      case node do
        %{"type" => type, "children" => children}
        when type in ["Card", "Flex", "Container"] and is_list(children) ->
          Enum.flat_map(children, &row_nodes(&1, row, visible?))

        %{"type" => "Match", "value" => "$item.my_pick", "cases" => cases} when is_map(cases) ->
          case row["my_pick"] do
            value when is_boolean(value) or is_binary(value) or is_nil(value) ->
              key = to_string(value)
              row_nodes(cases[key] || cases[String.trim(key)] || node["default"], row, visible?)

            _ ->
              []
          end

        _ ->
          [node]
      end
    else
      []
    end
  end

  defp row_nodes(_, _, _), do: []

  defp place_option(row, votes, source, collection, e) do
    with id when is_binary(id) or is_integer(id) <- row["id"],
         true <- visible_field?(source, "place", e),
         place when is_binary(place) and place != "" <- Privacy.safe_text(row["place"], "place") do
      option = to_string(id)
      ballots = Enum.filter(votes, &(&1["option"] in [id, option]))
      mine? = Enum.any?(ballots, &mine?(&1, e))
      host? = host_writer?(e)

      remove? =
        host? or
          (e.role not in ~w(owner cohost) and mine?(row, e) and Enum.all?(ballots, &mine?(&1, e)))

      fixed = %{"option" => option}
      vote_label = if mine?, do: "Withdraw vote for ", else: "Vote for "

      vote =
        {"place_vote", vote_label <> place, @empty,
         {:place_vote, "place_vote_vote", collection, Map.put(fixed, "on", not mine?)}}

      remove =
        {"place_remove", "Remove " <> place, @confirm,
         {:place_vote, "place_vote_remove", collection, fixed}}

      lock =
        {"place_lock", "Set " <> place <> " as the event venue", @confirm,
         {:place_vote, "place_vote_lock", collection, fixed}}

      [vote] ++ if(remove?, do: [remove], else: []) ++ if host?, do: [lock], else: []
    else
      _ -> []
    end
  end

  def run(event, collection, fixed, socket, input) do
    params = Map.put(fixed, "collection", collection)

    params =
      if event == "place_vote_suggest",
        do: Map.put(params, "place", Map.take(input, ~w(name address lat lon))),
        else: params

    case BuildChannel.handle_in(event, params, socket) do
      {:reply, {:ok, _}, _} ->
        {:ok, %{"outcome" => "accepted"}}

      {:reply, {:error, %{message: message} = error}, _} ->
        AgentEvents.error(to_string(error[:code] || "interaction_refused"), message)

      _ ->
        AgentEvents.error("interaction_refused", "Mimi refused this place vote.")
    end
  end

  # Both shapes have shipped in the Poll doctrine. Pass the whole renderer
  # payload to the authored action; the legacy counter has no withdrawal.
  defp poll_action?(action) do
    binding =
      case action do
        %{"type" => "vote", "choice" => choice} -> choice
        %{"type" => "array_increment_field", "match_value" => choice} -> choice
        _ -> nil
      end

    binding in ["$action_payload.id", "$action_payload.option"] and
      not String.contains?(Jason.encode!(action), "$local.")
  end

  defp poll_label(label, %{"type" => "vote"}),
    do: "Choose " <> label <> " (select again to withdraw)"

  defp poll_label(label, _), do: "Vote for " <> label

  defp host_writer?(e), do: e.role in ["owner", "cohost"] and "events:write" in e.ctx.scopes

  defp mine?(%{"mine" => mine}, _) when is_boolean(mine), do: mine
  defp mine?(row, e), do: PlaceVote.member_of(row) == to_string(e.ctx.identity)

  defp visible_field?(source, field, e),
    do: Privacy.display_field?(source, field, e.socket.assigns.scope_config)

  defp rows("$state." <> source, e) do
    state =
      if not Map.has_key?(e.state, source) and is_map(get_in(e.ast, ["derived_keys", source])) do
        # A detached guest can arrive before the first device materializes the
        # page's tallies. Use only audience-projected inputs and output.
        e.state |> ActionExecutor.recompute_derived(e.ast) |> Writes.project_for_socket(e.socket)
      else
        e.state
      end

    {source, maps(state[source])}
  end

  defp rows(rows, _) when is_list(rows), do: {nil, maps(rows)}
  defp rows(_, _), do: {nil, []}
  defp maps(rows) when is_list(rows), do: Enum.filter(rows, &is_map/1)
  defp maps(_), do: []

  defp first(row, fields) do
    Enum.find_value(fields, [], fn key ->
      case row[key] do
        value when is_number(value) ->
          [{key, to_string(value)}]

        value when is_binary(value) and value != "" ->
          if Regex.match?(~r/\$[a-zA-Z_]/, value), do: [], else: [{key, value}]

        _ ->
          nil
      end
    end)
  end
end
