defmodule Autogenesis.Language do
  @moduledoc """
  One place for content-language handling. Users carry a `content_language`
  (their platform language, exposed to pages as the `language` primitive),
  stored as an ISO 639-1 code; this module is the single normalizer/allowlist so
  the generator and the user changeset agree on the shape.

  `normalize/1` accepts either a code ("es") or an English/native name the model
  might emit ("Spanish", "Español") and returns a supported code, defaulting to
  `@default` for anything unrecognized — so a stray value never breaks filtering.
  """

  @default "en"

  # The supported set. `label` is the English name; `native` drives the settings
  # dropdown. Keep codes lowercase ISO 639-1. Growable — adding a row here is the
  # whole registration (generator normalizes into it, settings offers it).
  @languages [
    %{code: "en", label: "English", native: "English"},
    %{code: "es", label: "Spanish", native: "Español"},
    %{code: "fr", label: "French", native: "Français"},
    %{code: "de", label: "German", native: "Deutsch"},
    %{code: "pt", label: "Portuguese", native: "Português"},
    %{code: "it", label: "Italian", native: "Italiano"},
    %{code: "nl", label: "Dutch", native: "Nederlands"},
    %{code: "ja", label: "Japanese", native: "日本語"},
    %{code: "ko", label: "Korean", native: "한국어"},
    %{code: "zh", label: "Chinese", native: "中文"},
    %{code: "hi", label: "Hindi", native: "हिन्दी"},
    %{code: "ar", label: "Arabic", native: "العربية"},
    %{code: "ru", label: "Russian", native: "Русский"},
    %{code: "tr", label: "Turkish", native: "Türkçe"},
    %{code: "pl", label: "Polish", native: "Polski"},
    %{code: "vi", label: "Vietnamese", native: "Tiếng Việt"}
  ]

  @codes Enum.map(@languages, & &1.code)

  # name (english + native) -> code, plus code -> code, all downcased.
  @by_name @languages
           |> Enum.flat_map(fn %{code: c, label: l, native: n} ->
             [{String.downcase(l), c}, {String.downcase(n), c}, {c, c}]
           end)
           |> Map.new()

  @doc "The default content language code."
  def default, do: @default

  @doc "Supported languages as `[%{code, label, native}]` (for the settings UI)."
  def all, do: @languages

  @doc "Supported ISO 639-1 codes."
  def codes, do: @codes


  @doc """
  Coerce a code or language name into a supported ISO 639-1 code. Unknown /
  blank / non-string input falls back to the default so downstream filtering
  is always given a real code. A code with a region tag ("en-US") is truncated
  to its base ("en") before lookup.
  """
  def normalize(value) when is_binary(value) do
    key =
      value
      |> String.trim()
      |> String.downcase()
      |> String.split(~r/[-_]/, parts: 2)
      |> hd()

    # Try the region-stripped key first, then the full original (a native name
    # like "日本語" has no region tag but also must match verbatim).
    Map.get(@by_name, key) || Map.get(@by_name, String.downcase(String.trim(value))) || @default
  end

  def normalize(_), do: @default
end
