defmodule Autogenesis.DerivationKindValidator do
  @moduledoc """
  Every `derived_keys` entry must declare a `from` that the platform actually
  computes.

  This was the last completely unguarded vocabulary in the AST. Actions are
  checked against `CapabilityRegistry.actions/0`, component types against
  `ComponentTypeValidator`, topics against `TopicValidator` — but a derivation
  kind was checked by nobody, and both engines fail SOFT on an unknown one:
  `compute_derivation/2` ends in `defp compute_derivation(_unknown, _state), do:
  :error`, and `recompute_derived_keys` deliberately leaves the previous value
  alone on `:error` so a transient failure can't blank good data. The Dart
  switch likewise falls through to `default` and returns `existing`.

  The result is a derived key that is simply never written, with no error
  anywhere. Real example: `{"from":"array_map_to","key":"id","label":"name"}` —
  `array_map_to` is an ACTION type, not a derivation (the derivation is
  `array_map_field`), so the key stayed null and the Select that read it had no
  options.

  This is a hard error rather than a repair on purpose: the near-miss names are
  real capabilities with different semantics (`array_map_to` builds
  `{label,value}` option rows; `array_map_field` projects one field), so
  snapping by string distance would silently produce the wrong shape. fix_code
  is given the closed list and re-picks with the surrounding AST in view.

  Walks the base tree and every `audiences` fork, since a fork is a complete AST
  with its own derived_keys.
  """

  def validate(ast) when is_map(ast) do
    valid = MapSet.new(Autogenesis.CapabilityRegistry.derivations())

    errors =
      ast
      |> trees()
      |> Enum.flat_map(fn {label, tree} -> check_tree(tree, label, valid) end)
      |> Enum.uniq()

    case errors do
      [] -> :ok
      list -> {:error, list}
    end
  end

  def validate(_), do: :ok

  # ------------------------------------------------------------------

  defp trees(ast) do
    forks =
      case Map.get(ast, "audiences") do
        %{} = a ->
          a
          |> Enum.filter(fn {_tier, tree} -> is_map(tree) end)
          |> Enum.map(fn {tier, tree} -> {"audiences.#{tier} ", tree} end)

        _ ->
          []
      end

    [{"", ast} | forks]
  end

  defp check_tree(tree, label, valid) do
    case Map.get(tree, "derived_keys") do
      %{} = derived ->
        Enum.flat_map(derived, fn {name, spec} -> check_one(name, spec, label, valid) end)

      _ ->
        []
    end
  end

  # date_diff's unit vocabulary. An unknown unit does not error at runtime — it
  # silently computes DAYS (the engine's catch-all), so "unit":"secs" ships a
  # stopwatch that reads 0 forever. Same silent-miss class as the kind check.
  @date_diff_units ~w(seconds minutes hours days weeks)

  defp check_one(name, %{"from" => from} = spec, label, valid) when is_binary(from) do
    if MapSet.member?(valid, from) do
      unit_errors(name, spec, label) ++ clock_errors(name, spec, label)
    else
      [
        "#{label}derived_key '#{name}' uses from: '#{from}', which is not a derivation the " <>
          "platform computes (it may be an ACTION type — actions and derivations are separate " <>
          "vocabularies). The key will never be written. Valid derivations: " <>
          Enum.join(Enum.sort(Autogenesis.CapabilityRegistry.derivations()), ", ")
      ]
    end
  end

  defp check_one(name, %{} = spec, label, _valid) when not is_map_key(spec, "from") do
    ["#{label}derived_key '#{name}' has no 'from' — every derived key declares its derivation kind."]
  end

  defp check_one(name, spec, label, _valid) when not is_map(spec) do
    ["#{label}derived_key '#{name}' must be an object describing a derivation, got: #{inspect(spec)}"]
  end

  defp check_one(_name, _spec, _label, _valid), do: []

  defp unit_errors(name, %{"from" => "date_diff", "unit" => unit}, label)
       when is_binary(unit) do
    if unit in @date_diff_units do
      []
    else
      [
        "#{label}derived_key '#{name}' uses date_diff with unit: '#{unit}', which the engine " <>
          "does not compute — an unknown unit silently falls through to DAYS, so the value " <>
          "would be wrong with no error anywhere. Valid units: " <>
          Enum.join(@date_diff_units, ", ")
      ]
    end
  end

  defp unit_errors(_name, _spec, _label), do: []

  # The DERIVED CLOCK trap. A date_diff with no "to" measures against NOW —
  # but derivations recompute per dispatch / state change, never on a clock
  # tick, so the value is frozen between them. In coarse units (days, weeks —
  # countdowns, streaks, "due in N days") that staleness is invisible and the
  # pattern is exactly what date_diff is for. In seconds or minutes the ONLY
  # reason to want the value is a live readout, and a frozen live readout is
  # a broken app: the stopwatch that showed 0 forever, and the action that
  # then recorded that 0 (an action reading a derived key sees the PREVIOUS
  # dispatch's value — recompute runs after). Both explicit endpoints
  # (from_date AND to) in fine units is legitimate: that is a duration
  # between two recorded stamps, computed once per change, not a clock.
  @clock_units ~w(seconds minutes)

  defp clock_errors(name, %{"from" => "date_diff", "unit" => unit} = spec, label)
       when is_binary(unit) do
    if unit in @clock_units and not is_map_key(spec, "to") do
      [
        "#{label}derived_key '#{name}' is date_diff in #{unit} against an implicit NOW — a " <>
          "derived clock. Derivations recompute per dispatch, never per second, so this value " <>
          "is frozen between dispatches: displayed, it is a stopwatch stuck at its last " <>
          "dispatch; read by an action, it is the PREVIOUS dispatch's value (recompute runs " <>
          "after the action). For a live elapsed/remaining display, bind a Timer with " <>
          "since: <the start timestamp>. For a durable duration, run the date_diff ACTION at " <>
          "the moment the thing ends, inside the sequence that records it. A date_diff " <>
          "between two RECORDED stamps (explicit \"to\") is fine in any unit."
      ]
    else
      []
    end
  end

  defp clock_errors(_name, _spec, _label), do: []
end
