defmodule Autogenesis.CreationRequirements do
  @moduledoc "Apply a host's explicit extra requirements to the chosen starting occasion."
  alias Autogenesis.{Asks, AsksValidator, AstWalker, Rsvps, ScopedEdit}

  def question_schema do
    %{
      "type" => "array",
      "description" =>
        "Extra questions the host explicitly wants attendees to answer at RSVP. Keep the host's language. For shoe or clothing sizes use text unless specific options were given. Use each for answers from each person including plus-ones. Do not guess questions.",
      "maxItems" => Asks.max_questions(),
      "items" => %{
        "type" => "object",
        "required" => ~w(key label kind),
        "properties" => %{
          "key" => %{"type" => "string"},
          "label" => %{"type" => "string"},
          "kind" => %{"enum" => Asks.kinds()},
          "options" => %{"type" => "array", "items" => %{"type" => "string"}},
          "required" => %{"type" => "boolean"},
          "each" => %{"type" => "boolean"}
        }
      }
    }
  end

  def questions(list) when is_list(list),
    do: for(q when is_map(q) <- list, do: Map.take(q, ~w(key label kind options required each)))

  def questions(_), do: []

  def apply(ast, intake, opts) do
    questions = Map.get(intake, :guest_questions, [])
    addition = Map.get(intake, :starter_addition)

    case add_questions(ast, questions) do
      {:ok, ast} ->
        add_section(ast, addition, opts)

      :unresolved ->
        request = [
          "Add the requested guest RSVP questions: " <> Jason.encode!(questions),
          addition
        ]

        {:unresolved, Jason.encode!(ast), Enum.reject(request, &is_nil/1) |> Enum.join("\n")}
    end
  end

  # A broad fallback may only add functionality to the chosen starting event.
  # Keep its contract (including deposits, collection visibility and per-guest asks)
  # if the model times out, emits the generic error page, or rewrites those controls.
  def extends_starter?(original, revised) when is_binary(original) and is_binary(revised) do
    with {:ok, before} when is_map(before) <- Jason.decode(original),
         {:ok, changed} when is_map(changed) and changed != before <- Jason.decode(revised) do
      # A broad answer can add screens, controls and wiring. The original
      # controls must still be reachable under the same audience/phase gates,
      # in the same parent and order, with the same actions and stored values.
      surface_keys = ~w(screens ui)
      original_surface = Map.take(before, surface_keys)
      new_surface = Map.take(changed, surface_keys)
      declarations = Map.drop(before, surface_keys)

      # A cosmetic rewrite or an orphan state seed cannot fulfill an explicit
      # request for a mechanic. There must be a new reachable UI or automation.
      visible_or_automatic =
        original_surface != new_surface or
          before["triggers"] != changed["triggers"] or
          before["scheduled_actions"] != changed["scheduled_actions"]

      visible_or_automatic and contains_surface?(original_surface, new_surface) and
        Enum.all?(declarations, fn {key, value} -> preserves?(value, changed[key]) end)
    else
      _ -> false
    end
  end

  def extends_starter?(_, _), do: false

  defp preserves?(before, changed) when is_map(before) and is_map(changed),
    do: Map.take(changed, Map.keys(before)) == before

  defp preserves?(before, changed) when is_list(before) and is_list(changed),
    do: ordered_subset?(before, changed, &Kernel.==/2)

  defp preserves?(before, changed), do: before == changed

  defp contains_surface?(before, changed) when is_map(before) and is_map(changed) do
    # Additional node properties such as visible_when, disabled or roles could
    # disconnect an existing button while leaving its handler in the document.
    # A new RSVP question or a new children list is an additive change.
    permitted_keys = if before["type"] == "Rsvp", do: ~w(asks children), else: ["children"]

    node_props_safe =
      not Map.has_key?(before, "type") or
        Map.keys(Map.drop(changed, ["nid" | permitted_keys])) -- Map.keys(before) == []

    node_props_safe and
      Enum.all?(Map.delete(before, "nid"), fn {key, value} ->
        Map.has_key?(changed, key) and contains_surface?(value, changed[key])
      end)
  end

  defp contains_surface?(before, changed) when is_list(before) and is_list(changed),
    do: ordered_subset?(before, changed, &contains_surface?/2)

  defp contains_surface?(before, changed), do: before == changed

  defp ordered_subset?([], _, _), do: true
  defp ordered_subset?([_ | _], [], _), do: false

  defp ordered_subset?([first | rest] = all, [candidate | remaining], compare) do
    if compare.(first, candidate),
      do: ordered_subset?(rest, remaining, compare),
      else: ordered_subset?(all, remaining, compare)
  end

  defp add_questions(ast, []), do: {:ok, ast}

  defp add_questions(ast, questions) do
    with %{"nid" => id} = node <- Rsvps.event_rsvp_node(ast) do
      existing = Map.get(node, "asks", [])
      # Preserve the original declaration and fail open if the same key would
      # acquire a different meaning, validation policy or privacy setting.
      merged = Enum.uniq(existing ++ questions)

      next =
        AstWalker.map_ast(ast, fn
          %{"nid" => ^id} = rsvp -> Map.put(rsvp, "asks", merged)
          other -> other
        end)

      if AsksValidator.validate(next) == :ok &&
           length(Asks.normalize_questions(merged)) == length(merged),
         do: {:ok, next},
         else: :unresolved
    else
      _ -> :unresolved
    end
  end

  defp add_section(ast, nil, _), do: {:ok, Jason.encode!(ast)}

  defp add_section(ast, addition, opts) do
    json = Jason.encode!(ast)
    # The subtree planner only accepts text. Attached source material must
    # reach the multimodal author who can actually inspect it.
    result =
      if opts[:attachments] in [nil, []], do: ScopedEdit.attempt_evolve(json, addition, opts)

    case result do
      {:ok, updated, _} -> {:ok, updated}
      _ -> {:unresolved, json, addition}
    end
  end
end
