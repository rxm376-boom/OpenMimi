# Local-call arity check — `elixir priv/dev/arity_check.exs $(find lib -name "*.ex")`
#
# WHY THIS EXISTS. `Code.string_to_quoted` says whether a file PARSES, and a
# file can parse perfectly while calling `row/6` when only `row/7` exists. That
# is a compile error, not a syntax error, and it is the single most likely
# mistake when editing Elixir without a compiler — which is how work reaches
# this repo when the toolchain is not available.
#
# It reads definitions (expanding `\\` defaults into the range of arities they
# really define) and every LOCAL call, and flags a call whose arity no
# definition covers. Remote calls (`Mod.fun/n`) are not checked — a local
# checker cannot know another module's shape.
#
# It also flags a MODULE ATTRIBUTE whose value calls a function of the same
# module. Attributes are evaluated at compile time, before any function in the
# module exists, so `@sat rows([...])` is `undefined function rows/1` — and the
# file parses perfectly, exactly like the arity class above. Third time this
# shape has cost a run (row/6, Kernel.node/1, now this), so it is checked here
# rather than remembered.
#
# Not a substitute for `mix compile`. It catches two classes, deterministically,
# in about a second.

# Static local-call arity check: for every module in the given files, collect the
# arities each local function is DEFINED with (expanding \\ defaults), then walk
# every local call and flag any arity that has no definition. Catches the class
# Code.string_to_quoted cannot: `row/6` when only `row/7` exists.
defmodule ArityCheck do
  def run(files) do
    Enum.flat_map(files, &check/1)
  end

  def run_attrs(files), do: Enum.flat_map(files, &check_attrs/1)

  # Attributes that hold TYPES or PROSE, not values: `@type t :: map()` parses
  # as a local `map/0` call and is not one.
  @non_value_attrs [
    :doc, :moduledoc, :typedoc, :shortdoc, :spec, :type, :typep, :opaque,
    :callback, :macrocallback, :behaviour, :impl, :deprecated, :since
  ]

  defp check_attrs(file) do
    {:ok, raw} = Code.string_to_quoted(File.read!(file), file: file)
    names = raw |> collect_defs() |> Enum.map(&elem(&1, 0)) |> MapSet.new()

    {_, acc} =
      Macro.prewalk(raw, [], fn
        {:@, m, [{attr, _, [value]}]} = node, acc when is_atom(attr) ->
          if attr in @non_value_attrs do
            {node, acc}
          else
            {node, local_calls_in(value, names, attr, m[:line]) ++ acc}
          end

        node, acc ->
          {node, acc}
      end)

    Enum.uniq(acc)
  end

  defp local_calls_in(value, names, attr, line) do
    {_, acc} =
      Macro.prewalk(value, [], fn
        {name, _, args} = node, acc when is_atom(name) and is_list(args) ->
          if MapSet.member?(names, name), do: {node, [{attr, name, length(args)} | acc]}, else: {node, acc}

        node, acc ->
          {node, acc}
      end)

    Enum.map(acc, fn {a, n, ar} -> {line, a, n, ar} end)
  end

  defp check(file) do
    {:ok, raw} = Code.string_to_quoted(File.read!(file), file: file)
    # Expand pipes BEFORE counting: `x |> foo(a)` is {:|>, _, [x, {:foo, _, [a]}]}
    # in the AST, so a naive walk reads foo/1 where the call is really foo/2.
    # That single omission produced 80 false positives and buried the one real
    # mismatch, which is exactly how a checker stops being read.
    ast =
      Macro.prewalk(raw, fn
        {:|>, _, [lhs, {name, m, args}]} when is_atom(name) and is_list(args) -> {name, m, [lhs | args]}
        # A module attribute DEFINITION is structurally a one-argument local
        # call: `@person_fields ~w(who person)` is
        # {:@, _, [{:person_fields, _, [value]}]}. So an attribute named after a
        # function of the same module reported a phantom `person_fields/1` —
        # the second false-positive class this checker has had, and the reason
        # the first one mattered: a checker nobody trusts is one nobody runs.
        # Rewritten to the attribute-READ shape, with the value kept beside it
        # so genuine calls inside an attribute's value are still walked.
        {:@, m, [{name, am, [value]}]} when is_atom(name) ->
          {:__block__, m, [{:@, m, [{name, am, nil}]}, value]}

        other -> other
      end)
    defs = collect_defs(ast)
    calls = collect_calls(ast)
    names = defs |> Enum.map(&elem(&1, 0)) |> MapSet.new()

    for {name, arity, line} <- calls,
        MapSet.member?(names, name),
        not Enum.member?(defs, {name, arity}) do
      {file, line, name, arity, defs |> Enum.filter(&(elem(&1, 0) == name)) |> Enum.map(&elem(&1, 1)) |> Enum.sort()}
    end
  end

  defp collect_defs(ast) do
    {_, acc} =
      Macro.prewalk(ast, [], fn
        {kind, _, [{:when, _, [{name, _, args} | _]} | _]} = node, acc when kind in [:def, :defp] and is_list(args) ->
          {node, arities(name, args) ++ acc}

        {kind, _, [{name, _, args} | _]} = node, acc when kind in [:def, :defp] and is_list(args) ->
          {node, arities(name, args) ++ acc}

        {kind, _, [{name, _, args}]} = node, acc when kind in [:def, :defp] and is_atom(args) ->
          {node, [{name, 0} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.uniq(acc)
  end

  # `a, b \\ 1, c \\ 2` defines arities 1..3
  defp arities(name, args) do
    total = length(args)
    defaults = Enum.count(args, &match?({:\\, _, _}, &1))
    for n <- (total - defaults)..total, do: {name, n}
  end

  defp collect_calls(ast) do
    {_, acc} =
      Macro.prewalk(ast, [], fn
        {name, meta, args} = node, acc when is_atom(name) and is_list(args) ->
          if Atom.to_string(name) |> String.starts_with?("_") or
               name in [:def, :defp, :defmacro, :defmodule, :when, :__block__, :->, :{}, :%{}, :%, :<-, :\\, :"::"] do
            {node, acc}
          else
            {node, [{name, length(args), meta[:line]} | acc]}
          end

        node, acc ->
          {node, acc}
      end)

    acc
  end
end

files = System.argv()

arity_bad = ArityCheck.run(files)

attr_bad =
  Enum.flat_map(files, fn f ->
    Enum.map(ArityCheck.run_attrs([f]), fn {line, attr, name, arity} -> {f, line, attr, name, arity} end)
  end)

Enum.each(arity_bad, fn {f, line, name, arity, defined} ->
  IO.puts("MISMATCH #{f}:#{line}  #{name}/#{arity} called, defined as #{name}/#{Enum.join(defined, ",")}")
end)

Enum.each(attr_bad, fn {f, line, attr, name, arity} ->
  IO.puts(
    "COMPILE-TIME #{f}:#{line}  @#{attr} calls #{name}/#{arity}, a function of this " <>
      "module — attributes are evaluated before any function exists"
  )
end)

case arity_bad ++ attr_bad do
  [] -> IO.puts("arity check: clean across #{length(files)} files")
  bad -> IO.puts("\n#{length(bad)} problems")
end
