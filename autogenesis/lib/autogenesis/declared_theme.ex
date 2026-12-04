defmodule Autogenesis.DeclaredTheme do
  @moduledoc """
  THE HOST'S OWN THEME, chosen on the wait screen (2026-09-13, owner).

  The create sheet's "Pick a look" steered generation with a style FAMILY
  before the host had seen anything. It is gone: Mimi chooses, and the host
  restyles on the wait screen instead — fonts, colours, surface, mode — with
  the event's own artwork and name repainting under their thumb.

  The awkward fact is timing. For most of the wait there is no page, and
  therefore no `ast["theme"]` to edit; and when the page lands, generation
  writes a whole theme of its own (`Vibes.expand_ast/…`). So the host's picks
  are a DECLARATION, the same shape as the details: stored with the build the
  moment they are made, and applied ON TOP of Mimi's theme at the one write
  every generated page passes (`Builds.persist_generated/3`). Declared beats
  inferred, token by token — a host who only picked a font gets Mimi's colours
  around it.

  After the page exists, a pick writes straight into the page's theme as well,
  so the event the host opens is the one they styled.

  Every token goes through `ThemeTokenValidator.sanitize_theme/1`, the same
  gate edit mode's `draft_theme` uses: closed sets and hex-checked accents,
  never a value a model or a client made up.
  """

  require Logger

  alias Autogenesis.{Sandbox, ThemeTokenValidator}
  alias Autogenesis.Builds.Draft
  alias Autogenesis.Sandbox.Store

  @store_key "declared_theme"

  @doc "The host's declared tokens so far (possibly empty)."
  def get(build_id) when is_integer(build_id) do
    case Store.get_raw(build_id, @store_key) do
      %{} = m -> m
      _ -> %{}
    end
  end

  @doc """
  The theme the event wears right now: the page's own theme with the host's
  declaration over it, or the declaration alone while there is no page.
  """
  def effective(%{id: id, raw_code: raw}) when is_integer(id) do
    Map.merge(page_theme(raw), get(id))
  end

  @doc """
  Declare tokens. Sanitized, merged over what was declared before, and — when
  the page already exists — written into it. Returns `{:ok, effective_theme}`.
  """
  def declare(build_id, partial) when is_integer(build_id) and is_map(partial) do
    clean = partial |> ThemeTokenValidator.sanitize_theme() |> ThemeTokenValidator.reset_page_fonts()
    declared = Map.merge(get(build_id), clean)
    Store.put_quiet(build_id, @store_key, declared)

    build = Sandbox.get_build!(build_id)

    with raw when is_binary(raw) and raw not in ["", "bad_code"] <- build.raw_code,
         {:ok, next} <- overlay(raw, clean) do
      {:ok, _} = Sandbox.update_build(build, %{raw_code: next})
      carry_into_draft(build_id, clean)
    end

    {:ok, effective(Sandbox.get_build!(build_id))}
  end

  @doc """
  The generation door: the host's declaration over the theme generation just
  chose. Returns the JSON unchanged when nothing was declared.
  """
  def apply_generated(build_id, raw_json) when is_integer(build_id) and is_binary(raw_json) do
    case get(build_id) do
      d when map_size(d) == 0 ->
        raw_json

      d ->
        case overlay(raw_json, d) do
          {:ok, next} -> next
          _ -> raw_json
        end
    end
  rescue
    e ->
      Logger.error("DeclaredTheme.apply_generated failed for #{build_id}: #{Exception.message(e)}")
      raw_json
  end

  defp overlay(raw_json, tokens) do
    with {:ok, ast} when is_map(ast) <- Jason.decode(raw_json) do
      theme = Map.merge(Map.get(ast, "theme") || %{}, tokens)
      Jason.encode(Map.put(ast, "theme", theme))
    else
      _ -> :error
    end
  end

  # An owner mid-edit keeps their draft, with the same tokens laid over it.
  defp carry_into_draft(build_id, tokens) do
    with true <- Draft.active?(build_id),
         json when is_binary(json) <- Draft.ast_json(Draft.get(build_id)),
         {:ok, next} <- overlay(json, tokens) do
      Draft.put_ast(build_id, next, "theme")
    end

    :ok
  end

  defp page_theme(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{"theme" => %{} = t}} -> t
      _ -> %{}
    end
  end

  defp page_theme(_), do: %{}
end
