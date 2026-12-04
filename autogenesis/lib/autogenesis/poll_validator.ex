defmodule Autogenesis.PollValidator do
  @moduledoc """
  Checks the optional top-level `"poll"` pointer — the page's declared votes,
  read by the manager for "Vote: X leads 5–3" and by the assistant when a
  host asks what is winning (see `Autogenesis.Poll` for the contract, and
  for why the pointer is read-only and covers one vote shape only).

  The pointer is a LIST, one entry per vote (COMPONENT-CONTRACT-PLAN §3b).
  Each entry is checked on its own, and the list as a whole holds two rules:
  each vote has its own options list (its `source` is what names it), and at
  most one vote settles the place, because the event has one.
  """

  def validate(%{} = ast) do
    case Map.get(ast, "poll") do
      nil ->
        :ok

      entries when is_list(entries) ->
        errors =
          entries
          |> Enum.with_index()
          |> Enum.flat_map(fn {p, i} -> entry_errors(p, i, ast) end)

        case errors ++ list_errors(entries) ++ lock_errors(entries, ast) do
          [] -> :ok
          errs -> {:error, errs}
        end

      other ->
        {:error,
         [
           ~s(poll: must be a LIST of votes, one entry per vote, like ) <>
             ~s([{"source":"options","votes":"votes","vote_key":"option_id"}], got #{inspect(other)})
         ]}
    end
  end

  def validate(_), do: :ok

  defp entry_errors(%{} = p, i, ast) do
    case check(p, ast) do
      :ok -> []
      {:error, errs} -> Enum.map(errs, &String.replace_prefix(&1, "poll:", "poll[#{i}]:"))
    end
  end

  defp entry_errors(other, i, _ast),
    do: [~s|poll[#{i}]: each vote is a map like {"source":"options","votes":"votes","vote_key":"option_id"}, got #{inspect(other)}|]

  # A vote is named by its options list: the lock-in says which vote it
  # settles by that name, and two entries over one list would be one vote
  # counted twice on the desk.
  defp list_errors(entries) do
    sources = for %{"source" => s} <- entries, is_binary(s) and s != "", do: s
    dupes = sources |> Enum.frequencies() |> Enum.filter(fn {_s, n} -> n > 1 end) |> Enum.map(&elem(&1, 0))

    settling = Enum.count(entries, &match?(%{"settles" => "place"}, &1))

    Enum.map(dupes, &~s|poll: two votes read the same options list "#{&1}". Each vote has its own list – it is what names the vote.|) ++
      if(settling > 1,
        do: [~s|poll: #{settling} votes say "settles": "place". The event has one place, so at most one vote settles it.|],
        else: []
      )
  end

  defp check(p, ast) do
    known = known_lists(ast)

    source_errors =
      Enum.flat_map(~w(source votes), fn k ->
        case Map.get(p, k) do
          v when is_binary(v) and v != "" ->
            cond do
              String.starts_with?(v, "$") ->
                [~s|poll: "#{k}" is a BARE key ("options"), not a binding ("#{v}") — same rule as a derived key's source|]

              v not in known ->
                [~s|poll: "#{k}" "#{v}" is not a seeded state key, derived key or collection on this page|]

              true ->
                []
            end

          other ->
            [~s|poll: "#{k}" is required and must be a non-empty list name, got #{inspect(other)}|]
        end
      end)

    key_errors =
      case Map.get(p, "vote_key") do
        v when is_binary(v) and v != "" -> []
        other -> [~s|poll: "vote_key" is required — the field on a VOTE row naming the option it is for, got #{inspect(other)}|]
      end

    settles_errors = settles_errors(p) ++ place_field_errors(p)

    field_errors =
      Enum.flat_map(~w(label match place_field), fn k ->
        case Map.fetch(p, k) do
          :error -> []
          {:ok, v} when is_binary(v) and v != "" -> []
          {:ok, v} -> [~s|poll: "#{k}" must be a non-empty field name, got #{inspect(v)}|]
        end
      end)

    schema_errors =
      if source_errors == [] and key_errors == [] and field_errors == [] do
        spec = Autogenesis.Poll.entry_spec(p)
        vote_key_errors(ast, spec) ++ option_field_errors(ast, spec)
      else
        []
      end

    case source_errors ++ key_errors ++ settles_errors ++ field_errors ++ schema_errors do
      [] -> :ok
      errs -> {:error, errs}
    end
  end

  # "settles" is the one thing this pointer WRITES through, so it is the one
  # place a typo costs more than a missing read: a page declaring
  # "settles": "venue" would silently get no lock-in and the host would go on
  # retyping the address, which is the exact double-entry the bridge exists to
  # remove. A closed vocabulary of one, checked.
  defp settles_errors(p) do
    case Map.fetch(p, "settles") do
      :error ->
        []

      {:ok, "place"} ->
        []

      {:ok, other} ->
        [
          ~s|poll: "settles" is "place" or absent — the only platform fact a page vote may settle | <>
            ~s|is the event's venue. Got #{inspect(other)}.|
        ]
    end
  end

  # A VOTE THE HOST CANNOT SETTLE IS A VOTE THAT NEVER ENDS.
  #
  # `__poll_lock__` is the one reserved intent a generated page may fire as an
  # action_id, and that is deliberate: unlike DatePoll and AvailabilityGrid —
  # which the platform DRAWS, and can therefore hang their own lock-in under —
  # this pointer sits over a list the PAGE draws, so there is nowhere
  # platform-owned to put the button. The page has to author it.
  #
  # Which means a page can declare that its vote settles the venue and then
  # never give anybody a way to do it: the guests vote, the leader is obvious,
  # and the host goes on retyping the address into Event details — the exact
  # double-entry the bridge was built to remove. Structurally checkable, so
  # checked here rather than hoped for in prose.
  #
  # AND THE LOCK SAYS WHICH VOTE. A page may carry several votes now, so the
  # lock's payload names the vote it settles by its options list
  # ({"option":"$item.id","poll":"places"}), and the name must be the vote
  # that settles the place – a lock on a film poll would try to make the
  # film the venue.
  defp lock_errors(entries, ast) do
    fires = lock_fires(ast, [])

    settling =
      Enum.find_value(entries, fn
        %{"settles" => "place", "source" => s} when is_binary(s) -> s
        _ -> nil
      end)

    missing =
      if settling && not Enum.any?(fires, &(lock_poll(&1) == settling)) do
        [
          ~s|poll: "settles": "place" but nothing on the page fires "__poll_lock__" for it. | <>
            ~s|Give the host an owner-gated control on the winning option | <>
            ~s|({"type":"Button","label":"Lock it in","action_id":"__poll_lock__",| <>
            ~s|"action_payload":{"option":"$item.id","poll":"#{settling}"},"visible_when":"$context.is_host"}) | <>
            ~s|— a vote that settles nothing leaves the host retyping the venue.|
        ]
      else
        []
      end

    wrong =
      fires
      |> Enum.map(&lock_poll/1)
      |> Enum.reject(&(settling != nil and &1 == settling))
      |> Enum.uniq()
      |> Enum.map(fn
        nil ->
          ~s|poll: a "__poll_lock__" does not say which vote it settles. Its payload names the vote by its | <>
            ~s|options list: {"option":"$item.id","poll":"#{settling || "places"}"}.|

        named ->
          ~s|poll: a "__poll_lock__" names the vote "#{named}", which does not settle the place. | <>
            ~s|Only the vote declared with "settles": "place" can be locked in as the event's place.|
      end)

    missing ++ wrong
  end

  defp lock_fires(%{} = node, acc) do
    acc = if Map.get(node, "action_id") == "__poll_lock__", do: [Map.get(node, "action_payload") | acc], else: acc
    Enum.reduce(node, acc, fn {_k, v}, a -> lock_fires(v, a) end)
  end

  defp lock_fires(list, acc) when is_list(list), do: Enum.reduce(list, acc, &lock_fires/2)
  defp lock_fires(_, acc), do: acc

  defp lock_poll(%{"poll" => p}) when is_binary(p) and p != "", do: p
  defp lock_poll(_), do: nil

  # place_field only means something on a poll that settles; declaring it
  # otherwise is a knob wired to nothing, which reads to the next author as a
  # capability that exists.
  defp place_field_errors(p) do
    case {Map.get(p, "settles"), Map.get(p, "place_field")} do
      {"place", _} ->
        []

      {_, f} when is_binary(f) and f != "" ->
        [
          ~s|poll: "place_field" is declared without "settles": "place", so nothing reads it. | <>
            ~s|Add the settles declaration, or drop the field.|
        ]

      _ ->
        []
    end
  end

  defp vote_key_errors(ast, %{votes: votes, vote_key: key}) do
    case schema_fields(ast, votes) do
      nil -> []
      fields -> if key in fields, do: [], else: [~s|poll: "vote_key" names field "#{key}" but the "#{votes}" schema has #{inspect(fields)}|]
    end
  end

  defp vote_key_errors(_, _), do: []

  defp option_field_errors(ast, %{source: source, label: label}) do
    case schema_fields(ast, source) do
      nil -> []
      fields -> if label in fields, do: [], else: [~s|poll: "label" names field "#{label}" but the "#{source}" schema has #{inspect(fields)}|]
    end
  end

  defp option_field_errors(_, _), do: []

  defp known_lists(ast) do
    map_keys(ast, "state") ++ map_keys(ast, "derived_keys") ++ map_keys(ast, "collections") ++ map_keys(ast, "schemas")
  end

  defp schema_fields(ast, source) do
    case get_in(ast, ["schemas", source, "fields"]) do
      %{} = f -> Map.keys(f)
      _ -> nil
    end
  end

  defp map_keys(ast, key) do
    case Map.get(ast, key) do
      %{} = m -> Map.keys(m)
      _ -> []
    end
  end
end
