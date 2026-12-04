defmodule Autogenesis.SourceText do
  @moduledoc """
  Read a SOURCE file the way the tests that grep source mean it: the file
  plus every piece it was split into.

  Several tests assert (or refute) that a string is present in a source file
  — a channel handler, a renderer `case`, a doctrine sentence. When a large
  file is split, the text moves to a sibling file, and a plain `File.read!/1`
  quietly stops seeing it: an `assert` then fails loudly, but a `refute`
  passes for the wrong reason. Every source-reading test goes through here, so
  a split never changes what a test can see.

    * Dart — a library's `part 'x.dart';` files, resolved next to it.
    * Elixir — the files a module names on its own `# SPLIT: <glob>` lines
      (relative to the project root). Declared, not inferred: `builds.ex`
      already has an unrelated `builds/` directory, and silently widening what
      an existing test reads would be its own wrong reason.

  Anything else (a template JSON, a Python script) reads exactly as
  `File.read!/1` would.
  """

  @spec read!(Path.t()) :: String.t()
  def read!(path) do
    main = File.read!(path)
    Enum.join([main | Enum.map(pieces(path, main), &File.read!/1)], "\n")
  end

  @doc "The piece files a source was split into, in a stable order."
  def pieces(path, main \\ nil) do
    case Path.extname(path) do
      ".dart" ->
        main = main || File.read!(path)

        ~r/^part\s+['"]([^'"]+)['"]\s*;/m
        |> Regex.scan(main)
        |> Enum.map(fn [_, rel] -> Path.join(Path.dirname(path), rel) end)

      ".ex" ->
        main = main || File.read!(path)
        # Globs are relative to the project root; resolve them against the
        # root this path sits under, whether the caller passed it relative or
        # expanded.
        root = path |> Path.expand() |> String.split("/lib/") |> hd()

        ~r/^\s*#\s*SPLIT:\s*(\S+)\s*$/m
        |> Regex.scan(main)
        |> Enum.flat_map(fn [_, glob] -> root |> Path.join(glob) |> Path.wildcard() |> Enum.sort() end)

      _ ->
        []
    end
  end
end
