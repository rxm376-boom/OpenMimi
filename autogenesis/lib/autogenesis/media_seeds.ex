defmodule Autogenesis.MediaSeeds do
  @moduledoc """
  A link the host PASTED INTO THEIR REQUEST, turned into the card it names.

  A MediaCard's bound key holds a resolved ref — cover art, title, the embed
  and open-out urls — which `Providers.MediaLink` builds server-side from a
  link. The owner's paste flow on the page already does that. What had no
  route was the other door: "…and here's our playlist
  https://open.spotify.com/playlist/…" typed into the create sheet. The model
  can place the card, and it can copy the link, but it cannot know the art or
  the title, and the doctrine forbids it from inventing them.

  So the model seeds the bound key with the link as a plain STRING, and this
  runs once after generation (and after an evolve), in the build job, beside
  `Builds.inject_location_into_json/2` — the same shape of fix: a fact the
  model cannot know, filled in by the platform after the model has spoken.

  ## Rules

    * Only keys a MediaCard `bind`s, and only while their seed is a string
      that looks like a link. A resolved map is left alone, so a re-run is a
      no-op and an evolve never re-fetches a card the page already has.
    * A link that does not resolve becomes `%{}` — the declared empty slot —
      so the OWNER gets the paste flow instead of a dead link card.
    * At most `@max_resolutions` fetches per document. This is network inside
      a build job; a page with a dozen media slots gets the first few.
    * FAIL-OPEN everywhere: bad JSON, a crash in the resolver, or anything
      unexpected returns the input unchanged. A playlist must never be the
      reason a build fails.
  """

  require Logger

  alias Autogenesis.Audiences

  @max_resolutions 3

  @doc """
  Resolve pasted media links in a generated AST JSON string. `resolver` is
  `(input, hint) -> {:ok, ref} | {:error, _}`; defaults to MediaLink.
  """
  def resolve_json(raw_json, resolver \\ &Autogenesis.Providers.MediaLink.resolve/2)

  def resolve_json(raw_json, resolver) when is_binary(raw_json) do
    with {:ok, ast} when is_map(ast) <- Jason.decode(raw_json),
         {:changed, next} <- resolve(ast, resolver),
         {:ok, encoded} <- Jason.encode(next) do
      encoded
    else
      _ -> raw_json
    end
  rescue
    e ->
      Logger.warning("MediaSeeds.resolve_json failed: #{Exception.message(e)}")
      raw_json
  end

  def resolve_json(raw_json, _), do: raw_json

  @doc """
  The decoded-AST half. Returns `{:changed, ast}` or `:unchanged`.
  """
  def resolve(ast, resolver) when is_map(ast) do
    slots = media_slots(ast)

    if slots == %{} do
      :unchanged
    else
      {base_state, budget} = resolve_state(Map.get(ast, "state"), slots, resolver, @max_resolutions)

      {forks, _budget} =
        Enum.reduce(Audiences.forks(ast), {%{}, budget}, fn {ns, tree}, {acc, left} ->
          if is_map(tree) do
            {state, left} = resolve_state(Map.get(tree, "state"), slots, resolver, left)
            {Map.put(acc, ns, put_state(tree, state)), left}
          else
            {Map.put(acc, ns, tree), left}
          end
        end)

      next =
        ast
        |> put_state(base_state)
        |> then(fn a -> if forks == %{}, do: a, else: Map.put(a, "audiences", forks) end)

      if next == ast, do: :unchanged, else: {:changed, next}
    end
  end

  def resolve(_, _), do: :unchanged

  @doc """
  Every MediaCard bind in the document, key => hint ("music" | "video").
  Walks the whole document, forks included, because a slot declared in one
  tree may be seeded in another.
  """
  def media_slots(doc) do
    doc
    |> collect([])
    |> Map.new()
  end

  defp collect(%{"type" => "MediaCard", "bind" => bind} = node, acc) when is_binary(bind) do
    key = bind |> String.trim() |> String.replace_prefix("$state.", "")
    hint = if node["kind"] == "video", do: "video", else: "music"
    acc = if key == "", do: acc, else: [{key, hint} | acc]
    node |> Map.values() |> Enum.reduce(acc, &collect/2)
  end

  defp collect(map, acc) when is_map(map), do: map |> Map.values() |> Enum.reduce(acc, &collect/2)
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_, acc), do: acc

  defp resolve_state(state, slots, resolver, budget) when is_map(state) do
    Enum.reduce(slots, {state, budget}, fn {key, hint}, {st, left} ->
      case Map.get(st, key) do
        link when is_binary(link) and left > 0 ->
          if link?(link) do
            {Map.put(st, key, fetch(resolver, String.trim(link), hint)), left - 1}
          else
            {st, left}
          end

        _ ->
          {st, left}
      end
    end)
  end

  defp resolve_state(state, _slots, _resolver, budget), do: {state, budget}

  defp put_state(tree, state) when is_map(state), do: Map.put(tree, "state", state)
  defp put_state(tree, _), do: tree

  defp fetch(resolver, link, hint) do
    case resolver.(link, hint) do
      {:ok, %{} = ref} -> ref
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # A link, not a sentence or a stray placeholder: an http(s) url, or a bare
  # host with a path (the shape people copy out of a share sheet). Anything
  # else stays as the model wrote it.
  @doc false
  def link?(s) when is_binary(s) do
    t = String.trim(s)

    not String.contains?(t, " ") and
      (String.match?(t, ~r{^https?://[^\s/]+\.[^\s/]+}i) or
         String.match?(t, ~r{^(open\.spotify\.com|music\.apple\.com|(www\.|m\.)?youtube\.com|youtu\.be|soundcloud\.com|vimeo\.com)/}i))
  end

  def link?(_), do: false
end
