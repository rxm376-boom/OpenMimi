defmodule Autogenesis.AI.ContentPasses do
  @moduledoc """
  Post-generation content passes: hoisting literal UI content into $state, auto-resolving static images, and lowering content for evolve.

  Split out of `Autogenesis.AI` (CLEANUP-PLAN, section 7). Plumbing only: the
  doctrine, every note and every other text the model receives stay in `ai.ex`.
  """

  require Logger

  # ====================================================================
  # CONTENT EDITING — hoist literal UI content into $state so the renderer makes
  # it editable DETERMINISTICALLY (not an LLM decision). Store the hoisted
  # ("render") AST; LOWER it back to clean literals just before an evolve so the
  # LLM only ever sees the natural content it authored. This is the default path:
  # do the work on the backend, keep the fast/simple model's job as small as we can.
  # ====================================================================
  @content_props %{
    "Accordion" => ["title"],
    "Alert" => ["content"],
    "Badge" => ["content"],
    "Banner" => ["content", "title", "action_label"],
    "Button" => ["label"],
    "Callout" => ["content", "title"],
    "Checkbox" => ["label"],
    "CodeBlock" => ["content"],
    "Countdown" => ["label"],
    "EmptyState" => ["title", "subtitle"],
    "Form" => ["submit_label"],
    "Gauge" => ["label", "unit"],
    # The guestbook's title is words every guest reads, and a template's
    # ("Sign the guestbook") stacked over the host's own heading with no way
    # to change it (WALK-LOG Journeys 37 and 39).
    "Guestbook" => ["title"],
    "Heading" => ["content"],
    "Link" => ["label"],
    "Markdown" => ["content"],
    "Overline" => ["content"],
    # PageHeader was the one heading component MISSING here — its overline/
    # title/subtitle stayed literal, so the page's own title was the one text
    # the owner couldn't tap-to-edit. All spelling aliases hoisted (only the
    # keys actually present on the node are touched).
    "PageHeader" => ["overline", "eyebrow", "title", "subtitle", "text", "description"],
    "ProfileHeader" => ["tagline"],
    "Chip" => ["label"],
    "RadioGroup" => ["label"],
    "Section" => ["title", "eyebrow"],
    "Stat" => ["label", "caption", "delta"],
    "StatCard" => ["title", "trend"],
    "Stepper" => ["label"],
    "Counter" => ["label"],
    "Text" => ["content"],
    # Toolbar was the PageHeader bug again, one component over: a screen's
    # Toolbar title/subtitle stayed literal while every Heading and Text around
    # it hoisted, so the one string naming the screen was the one string the
    # owner could not tap to edit — and a subtitle like "Life: 40 / Poison: 10"
    # is exactly the copy an owner wants to change first.
    "Toolbar" => ["title", "subtitle"],
    "Toggle" => ["label"],
    "VideoEmbed" => ["caption", "title", "label"]
  }

  @nested_content_props %{
    "DefinitionList" => [{"items", ["label", "value"]}],
    "Form" => [{"fields", ["label", "title"]}],
    "KeyValue" => [{"items", ["label", "value"]}],
    "StatRow" => [{"items", ["label", "value", "trend"]}]
  }

  # A JS-DEFAULT is `$path || <literal>` — the model reaching for optional
  # chaining's cousin ("$state.title || 'Untitled'"). The AST has no such
  # operator, so the fallback has to come out.
  #
  # The old scrubber for this was `~r/\s*\|\|.*?"/ → "` applied to the whole raw
  # JSON, which deleted from the FIRST `||` to the next quote — anywhere, in any
  # string. Two things fell into it:
  #
  #   1. A LEGAL OR GATE. `"visible_when": "$state.a || $state.b"` became
  #      "$state.a". Single-level `||` is explicitly permitted by the gate
  #      grammar (UiExpressionValidator) and by StateResolver.tryGate — the
  #      scrubber predates the OR grammar and silently halved every gate that
  #      used it. Nothing logged; the app just quietly under-gated.
  #   2. ORDINARY COPY. "Buy one || get one" lost its tail.
  #
  # Two anchors make it precise instead. The left side must be a `$path` (so
  # prose containing `||` is untouched), and the right side must be a LITERAL —
  # a quoted string, number, or bare word — never another `$path` (so a real OR
  # gate is untouched). That is exactly the difference between a JS default and
  # a gate, which is why the distinction is decidable at all.
  @js_default_re ~r/(\$[A-Za-z_][A-Za-z0-9_.]*)\s*\|\|\s*(?:"(?:[^"\\]|\\.)*"|'[^']*'|[A-Za-z0-9_.\-]+)\s*(?=")/

  @doc "First unused editable text slot above the page's existing word keys."
  def next_word_index(tree) do
    Enum.reduce(Map.keys(tree["state"] || %{}), 0, fn
      "_c" <> n, max ->
        case Integer.parse(n) do
          {v, ""} -> max(max, v + 1)
          _ -> max
        end

      _, max ->
        max
    end)
  end

  def hoist_node(node, seeds, n, in_tmpl) when is_map(node) do
    {node, seeds, n} = if in_tmpl, do: {node, seeds, n}, else: hoist_props(node, seeds, n)

    Enum.reduce(node, {%{}, seeds, n}, fn {k, v}, {acc, s, cnt} ->
      {v2, s2, cnt2} = hoist_node(v, s, cnt, in_tmpl or k == "template")
      {Map.put(acc, k, v2), s2, cnt2}
    end)
  end

  def hoist_node(list, seeds, n, in_tmpl) when is_list(list) do
    {rev, seeds, n} =
      Enum.reduce(list, {[], seeds, n}, fn item, {acc, s, cnt} ->
        {v2, s2, cnt2} = hoist_node(item, s, cnt, in_tmpl)
        {[v2 | acc], s2, cnt2}
      end)

    {Enum.reverse(rev), seeds, n}
  end

  def hoist_node(other, seeds, n, _in_tmpl), do: {other, seeds, n}

  defp hoist_props(%{"type" => type} = node, seeds, n) when is_binary(type) do
    {node, seeds, n} =
      Enum.reduce(Map.get(@content_props, type, []), {node, seeds, n}, fn prop, {nd, s, cnt} ->
        hoist_literal_prop(nd, prop, s, cnt)
      end)

    Enum.reduce(Map.get(@nested_content_props, type, []), {node, seeds, n}, fn {list_prop, props},
                                                                               {nd, s, cnt} ->
      hoist_nested_content(nd, list_prop, props, s, cnt)
    end)
  end

  defp hoist_props(node, seeds, n), do: {node, seeds, n}

  defp hoist_literal_prop(node, prop, seeds, n) do
    v = node[prop]

    if hoistable_literal?(v) do
      key = "_c#{n}"
      {Map.put(node, prop, "$state.#{key}"), Map.put(seeds, key, v), n + 1}
    else
      {node, seeds, n}
    end
  end

  defp hoist_nested_content(node, list_prop, props, seeds, n) do
    case node[list_prop] do
      list when is_list(list) ->
        {items, seeds, n} =
          Enum.reduce(list, {[], seeds, n}, fn
            item, {acc, s, cnt} when is_map(item) ->
              {item, s, cnt} =
                Enum.reduce(props, {item, s, cnt}, fn prop, {it, s2, cnt2} ->
                  hoist_literal_prop(it, prop, s2, cnt2)
                end)

              {[item | acc], s, cnt}

            item, {acc, s, cnt} ->
              {[item | acc], s, cnt}
          end)

        {Map.put(node, list_prop, Enum.reverse(items)), seeds, n}

      _ ->
        {node, seeds, n}
    end
  end

  defp hoistable_literal?(v) when is_binary(v) do
    trimmed = String.trim(v)
    # Skip empties AND any string carrying an interpolation token — not just ones
    # that START with "$". Hoisting "Logging as $context.caller_name" froze it
    # into a state seed as "$state._cN"; the renderer resolves that WHOLE-PATH
    # binding to the stored string but never re-scans the RESULT for embedded
    # tokens (by design — re-interpolating resolved state would resolve tokens
    # inside USER data too), so the token leaked verbatim. Left inline, the
    # renderer's inline-interpolation path resolves it. Pattern matches the
    # renderer's own token shape: "$" followed by a letter/underscore.
    trimmed != "" and not Regex.match?(~r/\$[a-zA-Z_]/, v)
  end

  defp hoistable_literal?(_), do: false

  # A resolvable static Image → {:ok, query, kind}; anything else → :skip. Kept
  # IDENTICAL between the collect and apply passes so the ordered url list lines up.
  defp img_request(%{"type" => "Image"} = node) do
    cond do
      is_binary(node["query"]) and String.trim(node["query"]) != "" ->
        {:ok, String.trim(node["query"]), to_string(node["kind"] || "photo")}

      img_phrase?(node["src"]) ->
        {:ok, String.trim(node["src"]), to_string(node["kind"] || "photo")}

      true ->
        :skip
    end
  end

  defp img_request(_), do: :skip

  # A plain search phrase: non-empty, and neither a $binding, a real URL/path, nor a
  # junk placeholder host (those get blanked, not resolved). Picsum is allowed for
  # decorative/non-specific imagery, so it is treated as a real URL, not junk.
  defp img_phrase?(v) when is_binary(v) do
    s = String.trim(v)
    s != "" and not String.starts_with?(s, "$") and not img_url?(s) and not junk_img?(s)
  end

  defp img_phrase?(_), do: false

  defp img_url?(s) do
    String.starts_with?(s, "http://") or String.starts_with?(s, "https://") or
      String.starts_with?(s, "data:") or String.starts_with?(s, "/")
  end

  defp junk_img?(s) do
    s = String.downcase(s)

    String.contains?(s, "placeholder.com") or
      String.contains?(s, "placehold.") or String.contains?(s, "lorempix") or
      String.contains?(s, "via.placeholder") or String.contains?(s, "example.com")
  end

  def collect_img_reqs(ast) do
    Enum.reduce(["screens", "ui"], [], fn root, acc ->
      case Map.get(ast, root) do
        nil -> acc
        sub -> acc ++ collect_img_node(sub, false)
      end
    end)
  end

  defp collect_img_node(node, in_tmpl) when is_map(node) do
    mine =
      if in_tmpl do
        []
      else
        case img_request(node) do
          {:ok, q, k} -> [{q, k}]
          :skip -> []
        end
      end

    Enum.reduce(node, mine, fn {k, v}, acc ->
      acc ++ collect_img_node(v, in_tmpl or k == "template")
    end)
  end

  defp collect_img_node(list, in_tmpl) when is_list(list) do
    Enum.reduce(list, [], fn item, acc -> acc ++ collect_img_node(item, in_tmpl) end)
  end

  defp collect_img_node(_, _), do: []

  def resolve_reqs(reqs) do
    reqs
    |> Task.async_stream(fn {q, k} -> resolve_query(q, k) end,
      max_concurrency: 8,
      timeout: 8_000,
      on_timeout: :kill_task,
      ordered: true
    )
    |> Enum.map(fn
      {:ok, url} when is_binary(url) -> url
      _ -> ""
    end)
  end

  # Media kinds (album/poster/cover/badge art) go to the catalog providers; a
  # generic/unknown kind falls back to Pexels stock. "" on any miss/error, so the
  # renderer shows its designed placeholder.
  defp resolve_query(query, kind) do
    q = String.trim(to_string(query))

    cond do
      q == "" ->
        ""

      kind in ~w(music movie tv book logo) ->
        Autogenesis.Providers.Media.resolve_one(q, kind)

      true ->
        case Autogenesis.Providers.Images.fetch(%{"query" => q}) do
          {:ok, %{"url" => url}} when is_binary(url) -> url
          _ -> ""
        end
    end
  end

  def apply_img_urls(node, urls, in_tmpl, i) when is_map(node) do
    {node, i} =
      if in_tmpl do
        {node, i}
      else
        case img_request(node) do
          {:ok, _q, _k} ->
            {node |> Map.put("src", Enum.at(urls, i, "")) |> Map.drop(["query", "kind"]), i + 1}

          :skip ->
            # Not a resolvable phrase — but still blank a junk placeholder src.
            if is_binary(node["src"]) and junk_img?(String.trim(node["src"])) do
              {Map.put(node, "src", ""), i}
            else
              {node, i}
            end
        end
      end

    Enum.reduce(node, {%{}, i}, fn {k, v}, {acc, cnt} ->
      {v2, cnt2} = apply_img_urls(v, urls, in_tmpl or k == "template", cnt)
      {Map.put(acc, k, v2), cnt2}
    end)
  end

  def apply_img_urls(list, urls, in_tmpl, i) when is_list(list) do
    {rev, i} =
      Enum.reduce(list, {[], i}, fn item, {acc, cnt} ->
        {v2, cnt2} = apply_img_urls(item, urls, in_tmpl, cnt)
        {[v2 | acc], cnt2}
      end)

    {Enum.reverse(rev), i}
  end

  def apply_img_urls(other, _urls, _in_tmpl, i), do: {other, i}

  def lower_content(ast, runtime_state) when is_map(ast) do
    merged = Map.merge(Map.get(ast, "state", %{}), runtime_state || %{})
    lowered = lower_node(ast, merged)

    st =
      lowered
      |> Map.get("state", %{})
      |> Enum.reject(fn {k, _} -> is_binary(k) and String.starts_with?(k, "_c") end)
      |> Map.new()

    Map.put(lowered, "state", st)
  end

  defp lower_node(node, merged) when is_map(node),
    do: Map.new(node, fn {k, v} -> {k, lower_node(v, merged)} end)

  defp lower_node(list, merged) when is_list(list),
    do: Enum.map(list, &lower_node(&1, merged))

  defp lower_node(s, merged) when is_binary(s) do
    case Regex.run(~r/^\$state\.(_c\d+)$/, s) do
      [_, key] -> if Map.has_key?(merged, key), do: to_string(Map.get(merged, key)), else: s
      _ -> s
    end
  end

  defp lower_node(other, _merged), do: other

  def strip_js_defaults(json) when is_binary(json) do
    case Regex.replace(@js_default_re, json, "\\1") do
      ^json ->
        json

      stripped ->
        Logger.info("[ast] stripped JS-style `|| default` fallback(s) from model output")
        stripped
    end
  end

  def strip_js_defaults(other), do: other
end
