defmodule Autogenesis.Motif.Validator do
  @moduledoc """
  Structural validation for a generated motif fragment.

  This is the ONLY thing standing between model output and `resvg` (server) or
  `flutter_svg` (client), so it is a STRICT WHITELIST SCANNER, not a lenient
  parser. Anything it does not completely understand is rejected.

  That choice is deliberate. A forgiving HTML/XML parser answers "what did they
  probably mean", which is the wrong question for a security boundary; a strict
  scanner answers "is this exactly one of the shapes we allow", and everything
  else — an unknown element, an unknown attribute, a stray `<`, an entity, a
  comment, a CDATA section, a processing instruction — is a rejection.

  What it guarantees about anything that passes:

    * only whitelisted SVG elements, correctly nested and balanced, under a
      single `<g>` root;
    * only whitelisted attributes, none of them event handlers, none of them
      `style` (which could smuggle a literal color or a url);
    * NO text content anywhere — whitespace only between tags — so the font
      pipeline and the locale system cannot be bypassed;
    * every `fill` / `stroke` / `stop-color` is a ROLE NAME, a PALETTE SLOT, or
      `none` — never a literal color. Roles follow the event's theme; slots are
      the motif's own declared colors, for artwork whose colors ARE the subject
      (a rainbow, a flag, a holiday). Both arrive through a named vocabulary,
      which is what keeps substitution total and makes every color in a motif
      something a host can edit rather than regenerate;
    * every reference (`href`, `url(...)`) is a local fragment reference, so
      resvg is never asked to resolve a remote resource — that would be an SSRF
      surface and a render-time dependency on someone else's uptime;
    * bounded size: bytes, element count, and id length.

  Failure is never fatal to the event. An invalid motif is dropped and the event
  renders exactly as it does without one.
  """

  alias Autogenesis.Motif.Palette

  # SVG element names are case-sensitive; these are exact.
  @elements ~w(
    g path circle ellipse rect line polyline polygon
    defs linearGradient radialGradient stop
    use symbol clipPath mask
  )

  @attributes ~w(
    d cx cy r rx ry x y x1 y1 x2 y2 width height points
    transform gradientTransform gradientUnits spreadMethod offset
    fill stroke stop-color
    fill-opacity stroke-opacity stop-opacity opacity
    fill-rule stroke-width stroke-linecap stroke-linejoin stroke-dasharray
    id clip-path mask href xlink:href
    viewBox preserveAspectRatio clipPathUnits maskUnits
    pathLength vector-effect
  )

  # Attributes whose value must be a role name (or "none").
  @color_attributes ~w(fill stroke stop-color)

  # Attributes that may carry a reference, and must only carry a local one.
  @reference_attributes ~w(clip-path mask href xlink:href)

  @max_bytes 12_000
  @max_elements 240
  @max_id 40

  @doc """
  Validate one motif layer fragment.

  Returns `{:ok, fragment}` with the fragment trimmed, or `{:error, reason}`
  where reason is a short atom-ish binary suitable for a log line. The reason is
  never shown to a user — a motif that fails simply does not exist.
  """
  def fragment(svg) when is_binary(svg) do
    svg = String.trim(svg)

    with :ok <- check_size(svg),
         :ok <- check_forbidden(svg),
         {:ok, count} <- scan(svg) do
      if count == 0, do: {:error, "empty"}, else: {:ok, svg}
    end
  end

  def fragment(_), do: {:error, "not a string"}

  defp check_size(svg) do
    cond do
      svg == "" -> {:error, "empty"}
      byte_size(svg) > @max_bytes -> {:error, "too large"}
      true -> :ok
    end
  end

  # Constructs that must never appear at all. Checked before scanning so the
  # scanner never has to reason about them.
  defp check_forbidden(svg) do
    cond do
      String.contains?(svg, "<!") -> {:error, "doctype or comment"}
      String.contains?(svg, "<?") -> {:error, "processing instruction"}
      String.contains?(svg, "]]>") -> {:error, "cdata"}
      String.contains?(svg, "&#") -> {:error, "numeric entity"}
      bad_entity?(svg) -> {:error, "entity"}
      true -> :ok
    end
  end

  # Only the five predefined XML entities, and nothing that looks like an
  # entity but is not one.
  defp bad_entity?(svg) do
    Regex.scan(~r/&([^;\s]{0,20});?/, svg)
    |> Enum.any?(fn
      [_, name] -> name not in ~w(amp lt gt quot apos)
      _ -> true
    end)
  end

  # ── the scanner ───────────────────────────────────────────────────────────

  defp scan(svg), do: scan(svg, [], 0)

  # End of input: the stack must be empty and we must have seen something.
  defp scan("", [], count), do: {:ok, count}
  defp scan("", _stack, _count), do: {:error, "unclosed element"}

  defp scan("</" <> rest, stack, count) do
    case String.split(rest, ">", parts: 2) do
      [name, tail] ->
        name = String.trim(name)

        case stack do
          [^name | popped] ->
            # The root must close last: nothing may follow it but whitespace.
            if popped == [] and String.trim(tail) != "" do
              {:error, "content after root"}
            else
              scan(tail, popped, count)
            end

          _ ->
            {:error, "mismatched close"}
        end

      _ ->
        {:error, "malformed close"}
    end
  end

  defp scan("<" <> rest, stack, count) do
    # A non-root element is only legal inside the root.
    with {:ok, name, attrs, self_closing?, tail} <- tag(rest),
         :ok <- check_root(name, stack),
         :ok <- check_element(name),
         :ok <- check_attributes(attrs) do
      count = count + 1

      cond do
        count > @max_elements -> {:error, "too many elements"}
        self_closing? and stack == [] -> {:error, "empty root"}
        self_closing? -> scan(tail, stack, count)
        true -> scan(tail, [name | stack], count)
      end
    end
  end

  defp scan(other, stack, count) do
    # Text between tags. Whitespace is fine; anything else is content, and this
    # fragment is not allowed to carry content.
    case String.split(other, "<", parts: 2) do
      [text] ->
        if String.trim(text) == "", do: scan("", stack, count), else: {:error, "text content"}

      [text, rest] ->
        if String.trim(text) == "",
          do: scan("<" <> rest, stack, count),
          else: {:error, "text content"}
    end
  end

  # The first element must be `g`, and there is exactly one root.
  defp check_root(name, []), do: if(name == "g", do: :ok, else: {:error, "root must be g"})
  defp check_root(_name, _stack), do: :ok

  defp check_element(name) do
    if name in @elements, do: :ok, else: {:error, "element #{name}"}
  end

  # Split "<" off: returns the name, the raw attribute list, whether it is
  # self-closing, and the remaining input after ">".
  defp tag(rest) do
    case String.split(rest, ">", parts: 2) do
      [inner, tail] ->
        {inner, self_closing?} =
          if String.ends_with?(inner, "/"),
            do: {String.slice(inner, 0..-2//1), true},
            else: {inner, false}

        case String.split(String.trim(inner), ~r/\s+/, parts: 2) do
          [""] ->
            {:error, "empty tag"}

          [name] ->
            {:ok, name, "", self_closing?, tail}

          [name, attrs] ->
            {:ok, name, attrs, self_closing?, tail}
        end

      _ ->
        {:error, "unterminated tag"}
    end
  end

  # Attributes are parsed strictly: name="value" or name='value', separated by
  # whitespace. Anything left over after consuming them is a rejection, which
  # is what stops a malformed attribute list from being read as "no attributes".
  defp check_attributes(""), do: :ok

  defp check_attributes(attrs) do
    pairs = Regex.scan(~r/([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*"([^"<]*)"|([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*'([^'<]*)'/, attrs)

    consumed =
      Regex.replace(~r/([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*("([^"<]*)"|'([^'<]*)')/, attrs, "")

    if String.trim(consumed) != "" do
      {:error, "malformed attributes"}
    else
      Enum.reduce_while(pairs, :ok, fn match, _acc ->
        {name, value} =
          case match do
            [_, n, v] -> {n, v}
            [_, "", "", n, v] -> {n, v}
            [_, n, v, _, _] -> {n, v}
            _ -> {"", ""}
          end

        case check_attribute(name, value) do
          :ok -> {:cont, :ok}
          err -> {:halt, err}
        end
      end)
    end
  end

  defp check_attribute(name, value) do
    cond do
      name == "" ->
        {:error, "empty attribute"}

      String.starts_with?(String.downcase(name), "on") ->
        {:error, "event handler"}

      name not in @attributes ->
        {:error, "attribute #{name}"}

      # A color attribute is a ROLE NAME, `none`, or a LOCAL reference to a
      # gradient defined in this same fragment — whose stops are themselves
      # role names, so `fill="url(#a)"` still resolves entirely from the theme.
      name in @color_attributes and
          value not in ["none" | Palette.roles() ++ Palette.slots()] and
          not gradient_reference?(value) ->
        {:error, "literal color in #{name}"}

      name == "id" and not Regex.match?(~r/^[A-Za-z][A-Za-z0-9_-]{0,#{@max_id}}$/, value) ->
        {:error, "bad id"}

      name in @reference_attributes and not local_reference?(value) ->
        {:error, "remote reference"}

      # Any other attribute is numeric/geometric, but a url() smuggled into
      # (say) `transform` still has to be local.
      String.contains?(value, "url(") and not local_reference?(value) ->
        {:error, "remote reference"}

      String.contains?(String.downcase(value), "javascript:") ->
        {:error, "script url"}

      true ->
        :ok
    end
  end

  @doc """
  The palette slots a validated fragment references.

  `Motif.parse/1` uses this to refuse a layer that paints with a slot the spec
  never declared — otherwise the slot name would survive substitution as a
  literal word in a fill attribute, and every renderer draws that black.
  """
  def slots_used(fragment) when is_binary(fragment) do
    ~r/(?:fill|stroke|stop-color)="([a-z0-9-]+)"/
    |> Regex.scan(fragment)
    |> Enum.map(fn [_, v] -> v end)
    |> Enum.filter(&(&1 in Palette.slots()))
    |> Enum.uniq()
  end

  def slots_used(_), do: []

  # A paint server reference: `url(#id)` and nothing else. A bare "#id" is NOT
  # accepted here — as a fill it is not valid SVG anyway, and keeping this
  # narrow means one shape to reason about.
  defp gradient_reference?(value) do
    Regex.match?(~r/^url\(\s*['"]?#[A-Za-z][A-Za-z0-9_-]*['"]?\s*\)$/, String.trim(value))
  end

  # "#id" or "url(#id)" only. Never "http…", never "//…", never a bare path.
  defp local_reference?(value) do
    v = String.trim(value)

    cond do
      v == "none" -> true
      String.starts_with?(v, "#") -> not String.contains?(v, "(")
      Regex.match?(~r/^url\(\s*['"]?#[A-Za-z][A-Za-z0-9_-]*['"]?\s*\)$/, v) -> true
      true -> false
    end
  end
end
