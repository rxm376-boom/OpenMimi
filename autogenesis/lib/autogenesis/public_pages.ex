defmodule Autogenesis.PublicPages do
  @moduledoc """
  WHAT A HOST HAS MADE OF THEIR PUBLIC PAGE (PUBLIC-PAGE-PLAN part 2, Sep 18
  2026).

  The owner: "as with everything on the platform, i love to lean
  customizability for the host." The website embed is pasted ONCE – but the
  pasted code is only a window onto a page the server draws on every visit,
  so everything inside it can change whenever the host likes and their website
  follows without anyone touching it. This module is that "everything":

    * ON OR OFF (owner, Sep 27 2026) – the page exists only when the host
      switched it on (`on?/1`). It is mostly for businesses and clubs; most
      hosts want only the in-app profile. Off by default, and switching it off
      keeps everything below, so switching it back on restores the page as it
      was;
    * the LOOK – the same theme tokens an event wears (accent, second accent,
      font, surface, corners, mode, a background photo), for the page, the
      all-events embed and the host's person card. Any look: a host with a
      saved look can put that on in one tap, and a host without one picks the
      tokens directly. No row, or an empty theme, is Mimi's own look;
    * the WORDS – every label the platform writes on the page (the line under
      their name, the section titles, the button, the empty line). An empty
      word is the default, never a blank;
    * the LAYOUT – cards or a compact list, pictures on or off, how many, a
      see-through or card background for the embed, and whether Memories show;
    * the ORDER – events pinned to the top in the host's order, the rest
      soonest first. Deliberately not a hand-sorted list of everything: the list
      fills itself as the host creates events, and a hand order would leave
      every new one with nowhere obvious to go.

  One write (`update/3`) for both doors – Profile settings and Ask Mimi – and
  every value checked here, not at the door.
  """

  use Ecto.Schema
  import Ecto.Query, warn: false

  alias Autogenesis.{Repo, SavedLooks, ThemeTokenValidator}
  alias Autogenesis.Motif.Palette
  alias Autogenesis.Sandbox.Build

  @primary_key {:user_id, :id, autogenerate: false}
  schema "public_pages" do
    field :enabled, :boolean, default: false
    field :theme, :map, default: %{}
    field :words, :map, default: %{}
    field :layout, :map, default: %{}
    field :pins, {:array, :integer}, default: []
    timestamps(type: :utc_datetime)
  end

  # The labels the platform writes, with their defaults and their limits.
  @words %{
    "tagline" => {"", 140},
    "events_title" => {"Coming up", 40},
    "memories_title" => {"Memories", 40},
    "button" => {"RSVP", 24},
    "empty" => {"Nothing coming up right now.", 140}
  }

  @layout_defaults %{"style" => "cards", "pictures" => true, "count" => nil, "background" => "card", "memories" => true}
  @styles ~w(cards list)
  @backgrounds ~w(card clear)
  @max_pins 12
  @max_count 24

  @doc "The words a host may change, and what each says until they do."
  def word_defaults, do: Map.new(@words, fn {k, {d, _}} -> {k, d} end)

  @doc "The layout defaults."
  def layout_defaults, do: @layout_defaults

  # ── reads ──────────────────────────────────────────────────────────────────

  @doc """
  A host's settings, every key present: `%{"theme", "words", "layout",
  "pins"}`. `theme` is `%{}` for Mimi's look; `words` holds only what the host
  wrote (see `word/2` for the default).
  """
  def get(user_id) when is_integer(user_id) do
    case Repo.get(__MODULE__, user_id) do
      %__MODULE__{} = row -> to_map(row)
      _ -> to_map(%__MODULE__{})
    end
  rescue
    _ -> to_map(%__MODULE__{})
  end

  def get(_), do: to_map(%__MODULE__{})

  defp to_map(row) do
    %{
      "enabled" => row.enabled == true,
      "theme" => row.theme || %{},
      "words" => row.words || %{},
      "layout" => Map.merge(@layout_defaults, row.layout || %{}),
      "pins" => row.pins || []
    }
  end

  @doc """
  Has this host switched their public page on? Everything that shows the page,
  the all-events embed, the follow sign-up, the page link on their in-app card
  or an "Everyone" event to strangers asks this. One read, no row = off.
  """
  def on?(user_id) when is_integer(user_id) do
    Repo.exists?(from(p in __MODULE__, where: p.user_id == ^user_id and p.enabled == true))
  rescue
    _ -> false
  end

  def on?(_), do: false

  @doc "One word as the page says it: the host's, else the default."
  def word(settings, key) do
    case get_in(settings, ["words", key]) do
      w when is_binary(w) and w != "" -> w
      _ -> elem(Map.fetch!(@words, key), 0)
    end
  end

  @doc """
  `builds` in the host's order: the pinned ones first, in pin order, then the
  rest as they came (soonest first, from the listing).
  """
  def order(builds, %{"pins" => pins}) when is_list(builds) and is_list(pins) and pins != [] do
    rank = pins |> Enum.with_index() |> Map.new()
    {pinned, rest} = Enum.split_with(builds, &Map.has_key?(rank, id_of(&1)))
    Enum.sort_by(pinned, &Map.fetch!(rank, id_of(&1))) ++ rest
  end

  def order(builds, _), do: builds

  defp id_of(%{id: id}) when is_integer(id), do: id
  defp id_of(%{"id" => id}) when is_integer(id), do: id

  defp id_of(%{"id" => id}) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp id_of(_), do: nil

  # ── the one write ──────────────────────────────────────────────────────────

  @doc """
  Change what the host changed. `params` may carry any of:

    * `"enabled"` – the page on (true) or off (false); nothing else is
      touched either way;
    * `"theme"` – a PARTIAL theme merged over the current one (`%{}` or
      `"mimi"` puts Mimi's look back);
    * `"look_id"` – one of the host's own saved looks, copied in whole;
    * `"words"` – partial; `""` for a key puts its default back;
    * `"layout"` – partial;
    * `"pins"` – the whole pinned list, in order (the host's own events only);
    * `"pin"` – `%{"id" => build_id, "on" => bool}`, one event on or off the
      top (a new pin goes last).

  `{:ok, settings, what}` where `what` is the list of parts that changed, or
  `{:error, words}` in the host's language.
  """
  def update(user_id, params, door \\ "settings")

  def update(user_id, params, door) when is_integer(user_id) and is_map(params) do
    case plan(user_id, params) do
      {:ok, current, _next, []} ->
        {:ok, current, []}

      {:ok, _current, next, what} ->
        write(user_id, next)
        track(user_id, what, door)
        {:ok, get(user_id), what}

      {:error, _} = error ->
        error
    end
  end

  def update(_, _, _), do: {:error, "Couldn't change that just now."}

  @doc """
  What `update/3` WOULD write, without writing it: `{:ok, current, next,
  what}` or `{:error, words}`. Ask Mimi's card is built from this, so the card
  never offers a change the tap would refuse.
  """
  def plan(user_id, params) when is_integer(user_id) and is_map(params) do
    current = get(user_id)

    with {:ok, enabled} <- enabled_from(current["enabled"], params),
         {:ok, theme} <- theme_from(user_id, current["theme"], params),
         {:ok, words} <- words_from(current["words"], params["words"]),
         {:ok, layout} <- layout_from(current["layout"], params["layout"]),
         {:ok, pins} <- pins_from(user_id, current["pins"], params) do
      next = %{"enabled" => enabled, "theme" => theme, "words" => words, "layout" => layout, "pins" => pins}
      {:ok, current, next, for(k <- ~w(enabled theme words layout pins), next[k] != current[k], do: k)}
    end
  end

  def plan(_, _), do: {:error, "Couldn't change that just now."}

  defp enabled_from(_current, %{"enabled" => v}) when is_boolean(v), do: {:ok, v}
  defp enabled_from(current, _), do: {:ok, current == true}

  defp write(user_id, next) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.insert_all(
      __MODULE__,
      [
        %{
          user_id: user_id,
          enabled: next["enabled"] == true,
          theme: next["theme"],
          words: next["words"],
          layout: next["layout"],
          pins: next["pins"],
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: {:replace, [:enabled, :theme, :words, :layout, :pins, :updated_at]},
      conflict_target: :user_id
    )
  end

  defp theme_from(user_id, _current, %{"look_id" => id}) when not is_nil(id) do
    id = if is_binary(id), do: String.to_integer(id), else: id

    case SavedLooks.get_owned(user_id, id) do
      %{theme: theme} when is_map(theme) -> {:ok, SavedLooks.complete(ThemeTokenValidator.sanitize_theme(theme))}
      _ -> {:error, "That look isn't one of yours."}
    end
  rescue
    _ -> {:error, "That look isn't one of yours."}
  end

  defp theme_from(_user_id, _current, %{"theme" => reset}) when reset in [nil, "mimi", "", %{}], do: {:ok, %{}}

  defp theme_from(_user_id, current, %{"theme" => partial}) when is_map(partial) do
    clean = ThemeTokenValidator.sanitize_theme(partial)

    if clean == %{} do
      {:error, "That isn't a look Mimi can draw."}
    else
      # A first change starts from Mimi's own look, so changing only the
      # accent does not leave every other token undecided.
      base = if current in [nil, %{}], do: SavedLooks.complete(%{}), else: current
      {:ok, SavedLooks.complete(Map.merge(base, clean))}
    end
  end

  defp theme_from(_user_id, current, _), do: {:ok, current || %{}}

  defp words_from(current, nil), do: {:ok, current || %{}}

  defp words_from(current, partial) when is_map(partial) do
    Enum.reduce_while(partial, {:ok, current || %{}}, fn {k, v}, {:ok, acc} ->
      k = to_string(k)

      case {Map.fetch(@words, k), v} do
        {:error, _} ->
          {:cont, {:ok, acc}}

        {{:ok, _}, v} when v in [nil, ""] ->
          {:cont, {:ok, Map.delete(acc, k)}}

        {{:ok, {_default, max}}, v} when is_binary(v) ->
          v = v |> String.replace(~r/[\r\n]+/, " ") |> String.trim()

          cond do
            v == "" -> {:cont, {:ok, Map.delete(acc, k)}}
            String.length(v) > max -> {:halt, {:error, "Keep that one to #{max} characters."}}
            true -> {:cont, {:ok, Map.put(acc, k, v)}}
          end

        _ ->
          {:cont, {:ok, acc}}
      end
    end)
  end

  defp words_from(current, _), do: {:ok, current || %{}}

  defp layout_from(current, nil), do: {:ok, current}

  defp layout_from(current, partial) when is_map(partial) do
    next =
      Enum.reduce(partial, current, fn {k, v}, acc ->
        case {to_string(k), v} do
          {"style", s} when s in @styles -> Map.put(acc, "style", s)
          {"background", b} when b in @backgrounds -> Map.put(acc, "background", b)
          {"pictures", p} when is_boolean(p) -> Map.put(acc, "pictures", p)
          {"memories", m} when is_boolean(m) -> Map.put(acc, "memories", m)
          {"count", nil} -> Map.put(acc, "count", nil)
          {"count", n} when is_integer(n) and n >= 1 -> Map.put(acc, "count", min(n, @max_count))
          _ -> acc
        end
      end)

    {:ok, next}
  end

  defp layout_from(current, _), do: {:ok, current}

  defp pins_from(user_id, _current, %{"pins" => ids}) when is_list(ids) do
    ids = ids |> Enum.map(&to_int/1) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.take(@max_pins)
    owned = owned(user_id, ids)
    {:ok, Enum.filter(ids, &(&1 in owned))}
  end

  defp pins_from(user_id, current, %{"pin" => %{"id" => id} = p}) do
    id = to_int(id)
    on? = Map.get(p, "on", true) != false

    cond do
      is_nil(id) or owned(user_id, [id]) == [] -> {:error, "That event isn't one of yours."}
      on? and id in current -> {:ok, current}
      on? and length(current) >= @max_pins -> {:error, "You can pin up to #{@max_pins} events."}
      on? -> {:ok, current ++ [id]}
      true -> {:ok, List.delete(current, id)}
    end
  end

  defp pins_from(_user_id, current, _), do: {:ok, current}

  defp owned(_user_id, []), do: []

  defp owned(user_id, ids) do
    from(b in Build, where: b.id in ^ids, select: b.id) |> Autogenesis.Teams.hosted_by(user_id) |> Repo.all()
  end

  defp to_int(n) when is_integer(n), do: n

  defp to_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_int(_), do: nil

  # The switch is its own event: how many hosts turn the page on, and whether
  # they keep it, is the question this feature answers.
  defp track(user_id, what, door) do
    if "enabled" in what do
      Autogenesis.Funnel.track("public_page_switched", %{
        user_id: user_id,
        props: %{"on" => on?(user_id), "door" => door}
      })
    end

    case what -- ["enabled"] do
      [] ->
        :ok

      rest ->
        Autogenesis.Funnel.track("public_page_customized", %{
          user_id: user_id,
          props: %{"what" => Enum.join(rest, ","), "door" => door}
        })
    end
  rescue
    _ -> :ok
  end

  # ── the look as CSS ────────────────────────────────────────────────────────
  #
  # Mirrors `DesignTokens` (design_tokens.dart) for the one surface the SERVER
  # draws with a whole theme: the same bounded duplication `Motif.Palette`
  # already carries, and for the same reason – the colours come from
  # `Palette.resolve/1` (accent and accent2 are literal hex, so they cannot
  # drift), and only the font FAMILIES are a second copy. If a pairing's
  # family changes there, change `@display` / `@body` here.

  @display %{
    "editorial" => "Fraunces",
    "geometric" => "Sora",
    "refined" => "Cormorant",
    "technical" => "Space Grotesk",
    "humanist" => "Nunito",
    "bold" => "Anton",
    "elegant" => "Playfair Display",
    "playful" => "Fredoka",
    "classic" => "Libre Baskerville",
    "mono" => "JetBrains Mono"
  }

  @body %{
    "editorial" => "IBM Plex Sans",
    "geometric" => "Inter",
    "refined" => "Cormorant",
    "technical" => "Inter",
    "humanist" => "Nunito",
    "bold" => "Inter",
    "elegant" => "Inter",
    "playful" => "Nunito",
    "classic" => "Lato",
    "mono" => "Inter"
  }

  @radius %{"sharp" => 4, "rounded" => 12, "soft" => 18, "pill" => 24}

  @doc """
  The look as `%{vars: css custom properties, fonts: [google families],
  image: background photo url | nil, dark?: bool}`. `%{}` (Mimi's look) is the
  house palette: neutral since HOUSE-PALETTE-PLAN (Sep 28 2026) – white cards
  on a grey page, no sky wash, so the event covers are the only colour. A
  visitor has no account, so it is always the light look.
  """
  def css(theme) when theme in [nil, %{}] do
    %{
      vars: %{
        "--sky" => "#87CEEB",
        "--onsky" => "#0B1220",
        "--ink" => "#2E7FA6",
        "--text" => "#14171B",
        "--muted" => "#666D74",
        "--hair" => "#E5E7EA",
        "--ground" => "#F0F1F3",
        "--card" => "#FFFFFF",
        "--page" => "#F3F4F6",
        "--wash" => "#F3F4F6",
        "--radius" => "18px",
        "--display" => "Montserrat, system-ui, sans-serif",
        "--bodyfont" => "system-ui, -apple-system, \"Segoe UI\", Roboto, sans-serif"
      },
      fonts: ["Montserrat:wght@700;800"],
      image: nil,
      dark?: false
    }
  end

  def css(theme) when is_map(theme) do
    roles = Palette.resolve(theme)
    dark? = theme["mode"] == "dark"
    accent = roles["accent"]
    surface = roles["surface"]
    text = roles["ink"]
    card = if dark?, do: Palette.mix(surface, "#ffffff", 0.07), else: "#FFFFFF"

    # The accent is chosen for FILLS; a pale one is not a text colour, so the
    # link ink falls back to the text colour when the accent would not read on
    # the card (the same rule as `eventPanelInk`).
    ink = if contrast(accent, card) >= 3.0, do: accent, else: text

    {display, body} = families(theme["font"])

    %{
      vars: %{
        "--sky" => accent,
        "--onsky" => Palette.ink_on(accent),
        "--ink" => ink,
        "--text" => text,
        "--muted" => Palette.mix(text, surface, 0.38),
        "--hair" => Palette.mix(text, card, 0.86),
        "--ground" => roles["surface-alt"],
        "--card" => card,
        "--page" => surface,
        "--wash" => Palette.mix(roles["accent2"], surface, 0.82),
        "--radius" => "#{Map.get(@radius, theme["radius"], 18)}px",
        "--display" => ~s|"#{display}", system-ui, sans-serif|,
        "--bodyfont" => ~s|"#{body}", system-ui, sans-serif|
      },
      fonts: Enum.uniq(["#{display}:wght@400;700;800", "#{body}:wght@400;600;700"]),
      image:
        case theme["background_image"] do
          "https://" <> _ = url -> if theme["background_treatment"] == "none", do: nil, else: url
          _ -> nil
        end,
      dark?: dark?
    }
  end

  defp families(font) when is_binary(font) do
    case Map.fetch(@display, font) do
      {:ok, d} -> {d, Map.fetch!(@body, font)}
      # Any Google family by name (what `DesignTokens.customFont` reads), kept
      # to the characters a family name has so it cannot break out of CSS.
      :error -> if Regex.match?(~r/^[A-Za-z0-9 ]{2,40}$/, font), do: {font, font}, else: {"Inter", "Inter"}
    end
  end

  defp families(_), do: {"Sora", "Inter"}

  defp contrast(a, b) do
    {la, lb} = {Palette.relative_luminance(a), Palette.relative_luminance(b)}
    {hi, lo} = if la > lb, do: {la, lb}, else: {lb, la}
    (hi + 0.05) / (lo + 0.05)
  end
end
