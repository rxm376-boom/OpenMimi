defmodule Autogenesis.Fonts do
  @moduledoc """
  THE REAL FONTS (LLM-CALLS-PLAN E, owner Sep 26 2026) – every Google font the
  app can draw, with its kind, most popular first. `priv/fonts/google_fonts.json`,
  written by `priv/dev/build_font_list.py` (Google's list, cut to what the
  app's font package can load and to fonts with ordinary Latin letters).

  WHAT IT IS FOR, AND WHAT IT IS NOT. It is not a menu: nothing here is shown
  to the model, which names any font it likes ("why in the freaking world
  would we waste tokens or time building this stupid menu" – the owner). It is
  the check after the fact, for both doors:

    * a name that is a real font is kept, in the loader's own spelling
      ("playfair display" → "Playfair Display": the loader is case-sensitive,
      and a near-spelling fetches nothing and falls back without a word);
    * a name that is ALMOST one is the one it was reaching for ("Playfair" →
      "Playfair Display", "Roboto Slab Bold" → "Roboto Slab");
    * otherwise, when the caller knows what KIND of font was meant (the model
      says so beside every font it picks), a real font of that kind – random
      among the popular ones, but the same one every time for the same event,
      so a page never changes face between two renders ("if the llm got it
      wrong then we pick a random one in the same family").

  A host typing a name gets the first two and never the third: a font a host
  did not choose is not theirs to be given.
  """

  @path Path.join([__DIR__, "..", "..", "priv", "fonts", "google_fonts.json"]) |> Path.expand()
  @external_resource @path

  @fonts @path |> File.read!() |> Jason.decode!() |> Enum.map(&{&1["family"], &1["kind"]})

  @kinds ~w(sans-serif serif display handwriting monospace)

  # How many of the most popular of a kind a fallback draws from. Popular is a
  # proxy for "finished and well made"; the long tail holds experiments.
  @fallback_pool 30

  @by_key Map.new(@fonts, fn {family, kind} -> {family |> String.downcase() |> String.replace(~r/[\s_-]+/, ""), {family, kind}} end)

  @doc "Every real font, `[{family, kind}]`, most popular first."
  def all, do: @fonts

  @doc "The kinds, as the platform names them."
  def kinds, do: @kinds

  @doc "The kinds a BODY font may be: faces that stay readable at paragraph size."
  def body_kinds, do: ~w(sans-serif serif)

  defp key(name) when is_binary(name), do: name |> String.downcase() |> String.replace(~r/[\s_-]+/, "")

  @doc "The font's own spelling when `name` is a real font, else nil."
  def real(name) when is_binary(name) do
    case Map.get(@by_key, key(name)) do
      {family, _} -> family
      _ -> nil
    end
  end

  def real(_), do: nil

  @doc "A real font's kind, or nil."
  def kind_of(name) when is_binary(name) do
    case Map.get(@by_key, key(name)) do
      {_, kind} -> kind
      _ -> nil
    end
  end

  def kind_of(_), do: nil

  @doc """
  The real font `name` was reaching for, or nil. Either the name stops short
  of a real font ("Cinzel Decor" → the most popular such, "Cinzel
  Decorative"), or, failing that, it runs past one ("Roboto Slab Bold" → the
  longest such, "Roboto Slab"). Four letters at least, so "Pla" is nobody's
  font.
  """
  def closest(name) when is_binary(name) do
    k = key(name)

    cond do
      real(name) ->
        real(name)

      String.length(k) < 4 ->
        nil

      # A font that CONTINUES the name first: it shares every letter typed,
      # which beats a shorter font the name merely starts with ("Cinzel
      # Decor" is Cinzel Decorative, not Cinzel).
      short_of_a_font = Enum.find_value(@fonts, fn {f, _} -> if String.starts_with?(key(f), k), do: f end) ->
        short_of_a_font

      true ->
        @fonts
        |> Enum.filter(fn {f, _} -> String.starts_with?(k, key(f)) and String.length(key(f)) >= 4 end)
        |> Enum.max_by(fn {f, _} -> String.length(key(f)) end, fn -> {nil, nil} end)
        |> elem(0)
    end
  end

  def closest(_), do: nil

  @doc "A kind as the model or a host might say it, as the platform names it; nil when it is none."
  def kind(k) when is_binary(k) do
    case k |> String.downcase() |> String.trim() |> String.replace(~r/[\s_]+/, "-") do
      k when k in @kinds -> k
      k when k in ~w(sans sans-serif-font grotesk grotesque) -> "sans-serif"
      k when k in ~w(slab serif-font) -> "serif"
      k when k in ~w(script handwritten cursive hand) -> "handwriting"
      k when k in ~w(mono code) -> "monospace"
      k when k in ~w(decorative headline) -> "display"
      _ -> nil
    end
  end

  def kind(_), do: nil

  @doc """
  A real font of `kind`, the same one every time for the same `seed`. Drawn
  from the most popular of the kind; nil for a kind that is not one.
  """
  def fallback(kind, seed) do
    case kind(kind) do
      nil ->
        nil

      k ->
        pool = for {f, ^k} <- @fonts, do: f
        pool = Enum.take(pool, @fallback_pool)
        Enum.at(pool, :erlang.phash2(seed, length(pool)))
    end
  end

  @doc """
  THE MODEL'S DOOR: a font it named, as a real one. `{family, how}` with `how`
  "exact" | "closest" | "fallback", or nil when nothing fits.

  `kind` is what the model said it meant; `seed` keeps a fallback stable for
  the event. `allowed:` limits the kinds (a body font must be readable): a
  real font of another kind is replaced by one of the kind meant, or the first
  allowed kind when the one meant is not allowed either.
  """
  def resolve(name, kind, seed, opts \\ []) do
    allowed = Keyword.get(opts, :allowed, @kinds)
    meant = kind(kind)

    found =
      case {real(name), closest(name)} do
        {f, _} when is_binary(f) -> {f, "exact"}
        {_, f} when is_binary(f) -> {f, "closest"}
        _ -> nil
      end

    case found do
      {f, how} ->
        if kind_of(f) in allowed, do: {f, how}, else: fallback_in(meant, allowed, seed)

      nil ->
        fallback_in(meant, allowed, seed)
    end
  end

  @doc """
  One `font_picked` funnel row per font put on a page. `picks` are
  `%{"slot" => heading | body | text, "family", "kind", "how"}`; `door` is who
  picked it – words_pass (the model, at create) | edit (the host).
  """
  def track_picks(build_id, picks, door) when is_integer(build_id) and is_list(picks) do
    owner = Autogenesis.Sandbox.get_build(build_id)

    for p <- picks do
      Autogenesis.Funnel.track("font_picked", %{
        user_id: owner && owner.owner_id,
        build_id: build_id,
        props: Map.merge(%{"door" => door, "how" => "exact"}, Map.take(p, ~w(slot family kind how)))
      })
    end

    :ok
  rescue
    _ -> :ok
  end

  def track_picks(_, _, _), do: :ok

  defp fallback_in(meant, allowed, seed) do
    k = if meant in allowed, do: meant, else: List.first(allowed)

    case fallback(k, seed) do
      nil -> nil
      f -> {f, "fallback"}
    end
  end
end
