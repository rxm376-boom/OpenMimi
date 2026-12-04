defmodule Autogenesis.Brand do
  @moduledoc """
  A HOST'S BRAND (owner, Sep 22 2026): their logo and their colours, kept on
  the account so every event they run can use them.

  ## What it holds

      %{
        "logo"       => "https://…",   # made for light backgrounds
        "logo_dark"  => "https://…",   # optional, made for dark ones
        "colors"     => ["#1E3A8A", "#F59E0B"],   # main, then second
        "new_events" => true           # new events start in these colours
      }

  Every key is optional and `normalize/1` is the only thing that decides what
  survives, so a client can send any subset and nothing else reaches the row.

  ## Why a logo is not a profile picture

  A profile picture stands for a PERSON and is cropped to a circle wherever it
  is drawn. A logo is often a wide wordmark, often drawn for one background
  colour, and appears ON events rather than beside a name. So it is stored
  uncropped, and it may come in two versions: the one for light pages and the
  one for dark pages. When an event has only the version that is wrong for its
  background, the renderer sets it on a plate rather than letting a black
  wordmark vanish into a dark page.

  ## Where it is read

    * `$profile.owner.logo` / `$profile.owner.logo_dark` – the owner-fill
      facets (`owner_facets/1`), public like the owner's name, so a logo block
      on any event shows the host's CURRENT logo and changing it once changes
      every event;
    * `wear/3` – a creation door's one call, next to the default saved look:
      when "new_events" is on, the brand colours are declared on the new event
      on top of whatever look it starts in;
    * `prompt_note/1` – what Mimi is told, so "put my logo at the top" and "use
      my brand colours" have something to point at.

  ## Uploads only

  A logo must be one of the platform's own uploads (`Uploads.our_url?/1`),
  the same rule as an event's cover picture: it is drawn on pages other people
  open, so an address a client typed is not something to embed.
  """

  require Logger

  alias Autogenesis.Accounts.User

  @max_colors 2
  @hex ~r/^#[0-9A-Fa-f]{6}$/

  @doc "The colours a brand may hold (main, then second)."
  def max_colors, do: @max_colors

  @doc """
  The sanitized brand map. Unknown keys go, a logo that is not one of our own
  uploads goes, colours are upper-cased `#RRGGBB`, de-duplicated and capped,
  and a blank anything is simply absent.
  """
  def normalize(raw) when is_map(raw) do
    raw = Map.new(raw, fn {k, v} -> {to_string(k), v} end)

    %{}
    |> put_logo("logo", raw["logo"])
    |> put_logo("logo_dark", raw["logo_dark"])
    |> put_colors(raw["colors"])
    |> put_new_events(raw["new_events"])
  end

  def normalize(_), do: %{}

  defp put_logo(acc, key, url) when is_binary(url) do
    url = String.trim(url)

    if url != "" and String.length(url) <= 500 and Autogenesis.Uploads.our_url?(url),
      do: Map.put(acc, key, url),
      else: acc
  end

  defp put_logo(acc, _key, _), do: acc

  defp put_colors(acc, colors) when is_list(colors) do
    clean =
      colors
      |> Enum.filter(&(is_binary(&1) and Regex.match?(@hex, String.trim(&1))))
      |> Enum.map(&(&1 |> String.trim() |> String.upcase()))
      |> Enum.uniq()
      |> Enum.take(@max_colors)

    if clean == [], do: acc, else: Map.put(acc, "colors", clean)
  end

  defp put_colors(acc, _), do: acc

  # Only meaningful with colours to wear; `false` is stored so the switch
  # reads back as off rather than as "never chosen".
  defp put_new_events(acc, v) when is_boolean(v),
    do: if(Map.has_key?(acc, "colors"), do: Map.put(acc, "new_events", v), else: acc)

  defp put_new_events(acc, _), do: acc

  @doc """
  Whether [url] is one of THIS user's own uploads. A logo saved from a card
  must be a picture the host put up themselves: every upload is keyed under
  its uploader, so an address from somebody else's event does not pass.
  """
  def own_upload?(url, user_id) when is_binary(url) and is_integer(user_id) do
    case Autogenesis.Uploads.key_for_url(String.trim(url)) do
      key when is_binary(key) -> String.starts_with?(key, "prompt-uploads/#{user_id}/")
      _ -> false
    end
  end

  def own_upload?(_, _), do: false

  @doc """
  Merge a PATCH into a user's brand and save it: keys present with a value
  replace, keys present as nil or "" are removed, keys absent are kept. The
  one write Ask Mimi's brand card makes (`set_brand`); Profile settings
  replaces the whole map through `update_profile`, and both land in
  `normalize/1`.
  """
  def merge(%User{} = user, patch) when is_map(patch) do
    patch = Map.new(patch, fn {k, v} -> {to_string(k), v} end)

    next =
      Enum.reduce(patch, get(user), fn
        {k, v}, acc when v in [nil, ""] -> Map.delete(acc, k)
        {k, v}, acc -> Map.put(acc, k, v)
      end)

    Autogenesis.Accounts.update_profile(user, %{"brand" => next})
  end

  @doc "A user's brand, sanitized (`%{}` when they have none)."
  def get(%User{brand: b}) when is_map(b), do: normalize(b)
  def get(_), do: %{}

  @doc """
  The owner-fill facets: `logo` and `logo_dark`, `""` when unset, which every
  binding reads as "nothing to show" (the renderer draws an empty logo block
  as nothing for a guest).
  """
  def owner_facets(user) do
    b = get(user)
    %{"logo" => b["logo"] || "", "logo_dark" => b["logo_dark"] || ""}
  end

  @doc """
  A creation door's one call, after `SavedLooks.wear_default/3`: when this
  host keeps brand colours and asked for new events to start in them, declare
  them on the new event. Declared beats generated token by token, so the page
  keeps its fonts and surface and takes the colours. Never raises into the
  create it rides on.
  """
  def wear(build_id, user_id, door) when is_integer(build_id) and is_integer(user_id) do
    with %User{} = user <- Autogenesis.Accounts.get_user(user_id),
         %{"colors" => [main | rest], "new_events" => true} <- get(user) do
      theme =
        case rest do
          [second | _] -> %{"accent" => main, "accent2" => second}
          [] -> %{"accent" => main}
        end

      {:ok, _} = Autogenesis.DeclaredTheme.declare(build_id, theme)

      Autogenesis.Funnel.track("brand_colors_applied", %{
        user_id: user_id,
        build_id: build_id,
        props: %{"door" => to_string(door)}
      })

      :applied
    else
      _ -> :none
    end
  rescue
    e ->
      Logger.error("Brand.wear failed for #{build_id}: #{Exception.message(e)}")
      :none
  end

  def wear(_build_id, _user_id, _door), do: :none

  @doc """
  What Mimi is told about the host's brand, or nil when there is none. Names
  the BINDING rather than the address, so a logo Mimi places follows the host
  when they change it.
  """
  def prompt_note(user) do
    b = get(user)
    lines =
      [
        if b["logo"] || b["logo_dark"] do
          ~S|- Their LOGO: an Image with "src":"$profile.owner.logo" and "src_dark":"$profile.owner.logo_dark", | <>
            ~S|"fit":"contain", "width":"small" (or "medium"), "align":"center". | <>
            "Use it when they ask for their logo; never an image search for it."
        end,
        case b["colors"] do
          [main, second | _] -> "- Their BRAND COLOURS: #{main} (main) and #{second} (second). When they ask for their brand colours, set the theme's accent to #{main} and accent2 to #{second}."
          [main] -> "- Their BRAND COLOUR: #{main}. When they ask for their brand colours, set the theme's accent to #{main}."
          _ -> nil
        end
      ]
      |> Enum.reject(&is_nil/1)

    if lines == [], do: nil, else: Enum.join(["THE HOST'S BRAND (from their profile):" | lines], "\n")
  end
end
