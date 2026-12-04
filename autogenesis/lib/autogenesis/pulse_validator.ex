defmodule Autogenesis.PulseValidator do
  @moduledoc """
  Checks the optional top-level `"pulse"` declaration — the one headline stat
  a page projects into platform chrome (see `Autogenesis.Pulse` for the
  contract and the server-side resolution).

  WHY. The pulse renders on the HOME RAIL, outside the page, where a broken
  binding has no error boundary and no edit affordance — it just reads as a
  glitchy row in the user's daily view. And because the template resolves
  server-side against internal state, the only roots that can ever produce a
  value are `$state` paths; a `$local`/`$context`/`$item` token would resolve
  to "" forever, and an expression would print itself.

  Checks (base tree only — the pulse is indexed from the base, matching the
  internal-surface-only resolution):

    * `"pulse"` is a non-empty string;
    * every `$` token is a `$state.<path>` whose ROOT is a seeded state key
      or a derived key (deep paths are checked at the root — row fields are
      runtime data);
    * no expression shapes: ternaries and formatter pipes would render as
      their own punctuation (the same garbage class UiExpressionValidator
      exists for, enforced here because pulse is not a UI prop it scans).
  """

  def validate(%{} = ast) do
    case Map.get(ast, "pulse") do
      nil ->
        :ok

      t when is_binary(t) ->
        check_template(String.trim(t), ast)

      other ->
        {:error,
         [
           "pulse: must be a single template string like " <>
             ~s("$state.claimed of $state.total claimed") <> ", got #{inspect(other)}"
         ]}
    end
  end

  def validate(_), do: :ok

  # ---- internals -----------------------------------------------------------

  defp check_template("", _ast),
    do: {:error, ["pulse: empty string — remove the key or write the headline"]}

  defp check_template(t, ast) do
    known =
      map_keys(ast, "state") ++ map_keys(ast, "derived_keys")

    token_errors =
      Regex.scan(~r/\$[A-Za-z_][A-Za-z0-9_.]*/, t)
      |> List.flatten()
      |> Enum.uniq()
      |> Enum.flat_map(fn token ->
        case token do
          "$state." <> path ->
            root = path |> String.split(".") |> hd()

            if root in known,
              do: [],
              else: [
                "pulse: \"$state.#{root}\" is not a seeded state key or derived key — the rail would render a blank"
              ]

          _ ->
            [
              "pulse: \"#{token}\" — only $state.<path> tokens resolve here (the pulse is computed server-side against shared state; $local/$context never reach it)"
            ]
        end
      end)

    shape_errors =
      cond do
        String.contains?(t, " ? ") ->
          ["pulse: no ternaries — the template prints literally; compute a derived key instead"]

        String.contains?(t, "|") ->
          ["pulse: no formatter pipes — write the words around plain $state tokens"]

        true ->
          []
      end

    case token_errors ++ shape_errors do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  defp map_keys(ast, key) do
    case Map.get(ast, key) do
      %{} = m -> Map.keys(m)
      _ -> []
    end
  end
end
