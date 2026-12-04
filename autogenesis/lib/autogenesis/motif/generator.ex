defmodule Autogenesis.Motif.Generator do
  @moduledoc """
  Asks the cheap model for an event's visual motif.

  ONE call returns ONE drawing (owner, Sep 25 2026). It used to return three,
  so "show me a different look" was a free swap – but the host keeps five
  saved drawings and each tap should add one tile to that strip, not three
  they mostly ignore. Every drawing is kept (`MotifRunner`), so a change of
  mind is still free: it is a pick from the strip.

  The call is deliberately starved of context. A motif needs the occasion, the
  title and the time shape — all of which exist at INTAKE, none of which come
  from the generated AST. That is what lets the motif and the build run
  concurrently.
  """

  alias Autogenesis.{AI, Motif, Vibes}
  alias Autogenesis.Motif.{Display, Frame, Palette}

  require Logger

  # One motif, with up to three fragments and a display declaration.
  # A fourth fragment is the difference between a hero that composes and one
  # that is cover-fitted to pieces, and output tokens are the cheap half of
  # this call.
  @max_tokens 5600
  @timeout 30_000

  @doc """
  Returns `{:ok, [spec]}` with the one valid spec, or `{:error, reason}`.

  Never raises. A motif is decorative: every failure here means the event
  renders exactly as it does today.
  """
  def generate(brief) when is_map(brief) do
    case AI.tool_call(system(), user_message(brief), tool(),
           max_tokens: @max_tokens,
           receive_timeout: @timeout,
           temperature: 1.0,
           cache: true
         ) do
      {:ok, %{"motifs" => raw}, _usage} when is_list(raw) ->
        specs =
          raw
          |> Enum.take(1)
          |> Enum.map(&Motif.parse/1)
          |> Enum.flat_map(fn
            {:ok, spec} -> [spec]
            {:error, reason} ->
              Logger.info("Motif spec rejected: #{reason}")
              []
          end)

        if specs == [], do: {:error, :none_valid}, else: {:ok, specs}

      {:ok, _other, _usage} ->
        {:error, :bad_shape}

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e ->
      Logger.warning("Motif.Generator raised: #{inspect(e)}")
      {:error, :exception}
  end

  def generate(_), do: {:error, :bad_brief}

  # ── the prompt ────────────────────────────────────────────────────────────

  # The system prompt. Public so a test can assert that it teaches exactly the
  # roles the validator accepts — see `roles_in_prompt/0`.
  @doc false
  def system_prompt, do: system()

  # Static, so it is worth caching. Everything event-specific is in the user
  # message.
  defp system do
    """
    You design a small decorative MOTIF for one event's page. The motif is
    background artwork: a ground texture, and optionally one focal figure. It is
    drawn behind the event's own words, on the event page, on the share card and
    in the invite email.

    You are drawing DECORATION, not information. There is no text, no icon that
    stands for a thing, no diagram. If the occasion is a birthday you might draw
    drifting confetti shapes, not a cake with "Happy Birthday" on it.

    ## Output

    Return ONE motif — your single best answer for this event.

    It has:

      * a "ground" layer — a REPEATING TILE, drawn once in its own box and
        repeated across the whole surface. This is the one required layer. Keep
        it quiet: it sits under body text at low opacity.
      * an optional "figure" layer — one focal composition for the SHARE CARD,
        which is close to landscape (1200×630). Cover-fitted and anchored.
      * an optional "figure_wide" layer — the SAME focal idea composed for the
        event page's hero, which is a wide band (draw it around 300×100). Give
        it this whenever you give it a figure: one drawing cannot fill both
        shapes, and the band would otherwise be a crop of the middle of the
        card's. Keep its subject in the MIDDLE THIRD — a bold event gets a
        taller band, and a taller band shows less of the width.

    A tile needs no second version — it repeats, so it fits every shape by
    construction. Only the focal drawing is worth composing twice.

    ## Colors: names only, never literals

    Every fill and stroke MUST be a NAME. A literal color ("#ff0000", "red",
    "rgb(…)") anywhere in the artwork is REJECTED and the motif is discarded.
    Use fill-opacity and stroke-opacity for shading.

    There are two kinds of name.

    THEME ROLES — use these by default:

      #{Enum.join(Palette.roles(), ", ")}

    They resolve from the event's own theme, so a motif built from roles follows
    a theme change and works in dark mode for free. `surface` and `surface-alt`
    are the page's ground tones, `ink` is the text color, `accent` and `accent2`
    are the event's two colors. A ground that is mostly surface-alt with a
    little accent reads well under text; a ground that is mostly accent does
    not.

    YOUR OWN PALETTE — only when the colors ARE the subject:

      #{Enum.join(Palette.slots(), ", ")}

    Declare real colors in "palette" ({"p1": "#e40303", …}, up to eight) and
    then paint with those names. Use this when the occasion names its colors and
    no theme could supply them — a rainbow or pride flag, a holiday's red and
    green, a country's flag, a team's colors, or a host who asked for a specific
    palette. Do NOT use it to get a look you could have got from the roles:
    palette colors deliberately do NOT follow a theme change, because a host who
    asked for a rainbow should still have a rainbow after a restyle.

    If you declare a palette, also give "palette_dark" with the same slot names
    adjusted for a dark ground, when the light values would be lost on one.

    ## How loud this event is

    Also choose a "variant":

      * "ground" — the artwork is texture. The page gets a quiet band above the
        title and a faint ground behind everything. Choose this for a working
        event: a chore rota, a book club, a standing five-a-side.
      * "subject" — the artwork is a picture. The page gets a tall hero and the
        figure runs at full strength. Choose this when the occasion has a look
        worth showing: a birthday, a party, a trip, a wedding, a launch.

    A "subject" motif MUST have a figure (and a figure_wide) — there is nothing
    to show otherwise.

    ## The one word you may put on it

    You may not draw text. Any letterform inside a fragment discards the whole
    motif, and that rule is not negotiable — the platform draws every glyph
    itself, in its own fonts.

    What you may do is DECLARE one short string in "display", and the platform
    draws it over the artwork:

      {"text": "26", "role": "accent", "x": 50, "y": 44, "size": 62,
       "rotate": -4, "weight": "black", "case": "upper"}

    "x", "y" and "size" are percentages of the surface, so one declaration
    works at every size. Use it ONLY when the event has an obvious short thing
    to say: a number ("26", "5K", "40th"), an initial, one word ("VOTE",
    "SOLD"). Twelve characters is the cap.

    Do NOT use it for the event's title, a date, a venue or a sentence — the
    platform already draws all of those, in their own place. Do NOT use it for
    anyone else's brand, wordmark or slogan. Most events should have no display
    at all; leave it out rather than reaching for something.

    On the share card the event's own words run across the middle of the face,
    so put a display above or below them, not behind them.

    ## SVG you may use

    Elements: g, path, circle, ellipse, rect, line, polyline, polygon, defs,
    linearGradient, radialGradient, stop, use, symbol, clipPath, mask.

    NOT ALLOWED, and any of them discards the motif: text, image, style, script,
    foreignObject, animation elements, comments, entities, external references
    of any kind, and the `style` attribute.

    Each fragment is a single <g>…</g> containing your shapes, drawn inside the
    box you declare. Keep it under 200 elements and a few kilobytes.

    ## Tiles must actually tile

    A ground tile is repeated edge to edge. Anything crossing an edge must be
    drawn again on the opposite edge, or the repeat will show hard seams.
    Shapes comfortably inside the box are the safe choice.

    ## The share card's frame

    The same motif is drawn on the event's share card — the image people see
    when the link is dropped into a chat. "card" chooses how that is composed:

      * {"panel": "card"} — the artwork sits behind a white rounded panel that
        carries the words. The safe default. Choose it unless you have a reason.
      * {"panel": "band"} — a strip behind the words; the artwork owns the rest
        of the face. Good for a bold ground you want seen.
      * {"panel": "none"} — full bleed. The artwork IS the card. Choose this
        when the whole point is one colour, one gradient, or a composition that
        a panel would cut a hole in.

    You may also set "base" (the name filling the whole canvas under the
    artwork) and, for card/band, "panel_color" (the name the panel is filled
    with — omit for white). Both take a role or one of your palette slots.

    You do NOT choose the text colour. The platform measures it against
    whatever it puts behind the words, so a card can never come back
    unreadable.

    ## The vibe

    Also pick the theme preset that suits the occasion, from the menu in the
    message. Your motif and that preset should read as one decision.
    """
  end

  # Public so a test can assert that a host's words actually reach the model —
  # the difference between the automatic motif and a requested one lives here,
  # and a request that silently never arrived would look exactly like a model
  # that ignored it.
  @doc false
  def user_message_for(brief), do: user_message(brief)

  defp user_message(brief) do
    """
    EVENT

    Title: #{value(brief[:title], "Untitled")}
    What the host asked for: #{value(brief[:prompt], "(not given)")}
    Time shape: #{value(brief[:lifecycle], "unknown")}#{param(brief[:lifecycle_param])}
    Kind of occasion: #{value(brief[:archetype], "unknown")}
    Setting: #{value(brief[:setting], "unknown")}
#{request_block(brief[:request])}
    THEME PRESETS

    #{Vibes.menu_block()}

    Design one motif for this event and pick the preset that fits it.
    """
  end

  # The host asked for something specific. Their words come LAST and are named
  # as an instruction, because everything above is context and this is a
  # request — and the whole reason a host is here is that the automatic answer
  # was not what they wanted.
  defp request_block(request) when is_binary(request) and request != "" do
    """

    WHAT THE HOST ASKED FOR

    #{request}

    Follow this. It outranks anything you would have inferred from the event
    above — including whether to use theme roles or your own palette: if they
    named colors, declare them; if they described a whole-surface look, choose
    the frame that gives it to them.
    """
  end

  defp request_block(_), do: ""

  defp value(nil, fallback), do: fallback
  defp value("", fallback), do: fallback
  defp value(v, _fallback), do: to_string(v)

  defp param(nil), do: ""
  defp param(""), do: ""
  defp param(v), do: " (#{v})"

  # ── the tool ──────────────────────────────────────────────────────────────

  # Public so a test can hold the tool's vocabulary against the platform's own
  # — a layer role the schema offers and the parser does not accept is a motif
  # silently dropped, which looks exactly like a model that ignored us.
  @doc false
  def tool_schema, do: tool()

  defp tool do
    layer = fn required_role, description ->
      %{
        "type" => "object",
        "properties" => %{
          "role" => %{"type" => "string", "enum" => [required_role]},
          "kind" => %{
            "type" => "string",
            "enum" => ["tile", "scale"],
            "description" => "tile repeats across the surface; scale is drawn once, cover-fitted"
          },
          "box" => %{
            "type" => "object",
            "description" => "the coordinate space your fragment is drawn in",
            "properties" => %{
              "w" => %{"type" => "number"},
              "h" => %{"type" => "number"}
            },
            "required" => ["w", "h"]
          },
          "weight" => %{
            "type" => "number",
            "description" =>
              "0..1 opacity you intend for this layer. The platform clamps it per surface."
          },
          "anchor" => %{
            "type" => "string",
            "enum" => ["corner", "edge", "center"],
            "description" => "scale layers only: where the artwork sits"
          },
          "svg" => %{
            "type" => "string",
            "description" => description
          }
        },
        "required" => ["role", "kind", "box", "weight", "svg"]
      }
    end

    %{
      name: "propose_motifs",
      description: "Propose one decorative motif and a theme preset for one event.",
      input_schema: %{
        "type" => "object",
        "properties" => %{
          "motifs" => %{
            "type" => "array",
            "minItems" => 1,
            "maxItems" => 1,
            "items" => %{
              "type" => "object",
              "properties" => %{
                "id" => %{
                  "type" => "string",
                  "description" => "a short lowercase name for this look, e.g. \"drifting-confetti\""
                },
                "palette" => %{
                  "type" => "object",
                  "description" =>
                    "OPTIONAL. Your own colors, only when the colors are the subject " <>
                      "(a rainbow, a flag, a holiday). Slot name => \"#rrggbb\". Omit " <>
                      "entirely for a motif built from theme roles.",
                  "additionalProperties" => %{"type" => "string"}
                },
                "palette_dark" => %{
                  "type" => "object",
                  "description" =>
                    "OPTIONAL. The same slot names adjusted for a dark ground.",
                  "additionalProperties" => %{"type" => "string"}
                },
                "card" => %{
                  "type" => "object",
                  "description" => "How the share card is composed.",
                  "properties" => %{
                    "panel" => %{"type" => "string", "enum" => Frame.panels()},
                    "base" => %{
                      "type" => "string",
                      "description" => "name filling the whole canvas under the artwork"
                    },
                    "panel_color" => %{
                      "type" => "string",
                      "description" => "name the panel/band is filled with; omit for white"
                    }
                  },
                  "required" => ["panel"]
                },
                "vibe" => %{
                  "type" => "string",
                  "enum" => Vibes.ids(),
                  "description" => "the theme preset this motif is designed against"
                },
                "variant" => %{
                  "type" => "string",
                  "enum" => Motif.model_variants(),
                  "description" =>
                    "ground = the artwork is texture; subject = the artwork is a picture " <>
                      "and the page gets a tall hero. subject requires a figure."
                },
                "display" => %{
                  "type" => "object",
                  "description" =>
                    "OPTIONAL and usually omitted. One short string the PLATFORM draws " <>
                      "over the artwork — a number, an initial, one word. Never the " <>
                      "event's title, a date or anyone else's brand.",
                  "properties" => %{
                    # The MODEL's cap, which is tighter than the host's: a generated
                    # display is an ornament on artwork, where three lines is a
                    # thing a person types over their own event.
                    "text" => %{"type" => "string", "maxLength" => Display.max_declared_length()},
                    "role" => %{
                      "type" => "string",
                      "description" => "the colour name it is drawn in: a role or one of your slots"
                    },
                    "x" => %{"type" => "number", "description" => "0..100, % across the surface"},
                    "y" => %{"type" => "number", "description" => "0..100, % down the surface"},
                    "size" => %{"type" => "number", "description" => "8..100, % of the surface height"},
                    "rotate" => %{"type" => "number", "description" => "-30..30 degrees"},
                    "weight" => %{"type" => "string", "enum" => ["black", "bold"]},
                    "case" => %{"type" => "string", "enum" => ["upper", "none"]}
                  },
                  "required" => ["text"]
                },
                "layers" => %{
                  "type" => "array",
                  "minItems" => 1,
                  "maxItems" => 3,
                  "items" => %{
                    "anyOf" => [
                      layer.("ground", "a single <g> holding the repeating tile artwork"),
                      layer.("figure", "a single <g> holding the focal artwork, composed for the share card"),
                      layer.(
                        "figure_wide",
                        "the same focal idea composed for the page's wide hero band"
                      )
                    ]
                  }
                }
              },
              "required" => ["id", "vibe", "variant", "layers"]
            }
          }
        },
        "required" => ["motifs"]
      }
    }
  end

  @doc """
  The roles the SYSTEM PROMPT actually teaches, read back out of the prompt
  text.

  Deliberately not `Palette.roles()` with a different name: drift between what
  the prompt teaches and what the validator accepts shows up as every motif
  being silently rejected, and a guard that reads the same source it is
  guarding cannot see that. The prompt interpolates the vocabulary, so this
  reads back what a model would actually be told.
  """
  def roles_in_prompt do
    Enum.filter(Palette.roles(), fn role ->
      String.contains?(system_prompt(), role)
    end)
  end
end
