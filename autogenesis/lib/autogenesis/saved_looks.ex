defmodule Autogenesis.SavedLooks do
  @moduledoc """
  SAVED LOOKS (Sep 17 2026, owner): a host saves an event's look under a name
  and quick-selects it on their other events – branding across everything they
  run. One look may be marked "Use on new events", and every event they create
  after that starts wearing it.

  ## A saved look is COMPLETE

  Applying a look has to REPLACE the look, not merge a few tokens over whatever
  the event wore before – a look saved from an event with no photo must take
  the photo off the event it is applied to. So `save/3` sanitizes through
  `ThemeTokenValidator.sanitize_theme/1` (the same gate as edit mode and the
  wait screen) and then fills every key the map is missing, decided per key:

    * `accent accent2 mode font density radius surface style` – from the
      platform's default preset (`Vibes.expand(Vibes.default_id())`), the look
      an event wears when nothing else was chosen;
    * `background_image` – `""`, which the validator keeps and both engines
      read as "no picture", so applying clears a photo;
    * `background_treatment` – `"vivid"`, what `Ground.for_build/1` (the
      server's one answer to the page ground) already reads an absent
      treatment as;
    * `motion` – `"on"`, what the renderer and the ground read absence as;
    * `background_source`, `background_strength`, `background_blur` – `""`
      (COVER-PLAN §2), back to the ground's own order, strength and blur;
    * `cover_tint`, `cover_motion` – `""` (COVER-PLAN §5), no tint and a
      still cover.

  ## Where it is applied

  Through the doors that already exist, never a second writer:
  `DeclaredTheme.declare/2` for a live event and a new one (declared beats
  generated, token by token), and edit mode's draft staging when an edit
  session is open (`AutogenesisWeb.BuildChannel.Editing.stage_theme/4`).
  """

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.{Repo, ThemeTokenValidator, Vibes}
  alias Autogenesis.SavedLooks.SavedLook

  @default_name "My look"

  @doc "The name a blank or missing one becomes."
  def default_name, do: @default_name

  # ── reads ────────────────────────────────────────────────────────────────

  @doc "A host's looks: the default first, then newest first."
  def list(user_id) when is_integer(user_id) do
    from(l in SavedLook,
      where: l.user_id == ^user_id,
      order_by: [desc: l.is_default, desc: l.inserted_at, desc: l.id]
    )
    |> Repo.all()
  end

  def list(_), do: []

  @doc "One of this host's own looks, or nil (someone else's is nil too)."
  def get_owned(user_id, id) when is_integer(user_id) and is_integer(id) do
    Repo.get_by(SavedLook, id: id, user_id: user_id)
  end

  def get_owned(_user_id, _id), do: nil

  @doc "The look this host marked \"Use on new events\", or nil."
  def default_for(user_id) when is_integer(user_id) do
    Repo.get_by(SavedLook, user_id: user_id, is_default: true)
  end

  def default_for(_), do: nil

  @doc """
  The host's looks whose name is this one, ignoring case and surrounding
  spaces – what an Ask Mimi `[[look: <name>]]` marker is matched against.
  """
  def named(user_id, name) when is_integer(user_id) and is_binary(name) do
    want = normalize_name(name)

    if want == "" do
      []
    else
      user_id |> list() |> Enum.filter(&(normalize_name(&1.name) == want))
    end
  end

  def named(_user_id, _name), do: []

  @doc "The wire shape: `%{\"id\", \"name\", \"theme\", \"default\"}`."
  def to_json(%SavedLook{} = l) do
    %{
      "id" => l.id,
      "name" => l.name,
      "theme" => l.theme || %{},
      "default" => l.is_default == true
    }
  end

  # ── writes ───────────────────────────────────────────────────────────────

  @doc """
  Save a look. `{:ok, look}` | `{:error, :invalid}` when the theme sanitizes
  to nothing. A blank or missing name is `"My look"`; a long one is cut to 40.
  """
  def save(user_id, name, theme) when is_integer(user_id) do
    clean = if is_map(theme), do: ThemeTokenValidator.sanitize_theme(theme), else: %{}

    if map_size(clean) == 0 do
      {:error, :invalid}
    else
      %SavedLook{}
      |> SavedLook.changeset(%{user_id: user_id, name: clean_name(name), theme: complete(clean)})
      |> Repo.insert()
    end
  end

  @doc "Rename one of your own looks. `{:ok, look}` | `{:error, :not_found | :invalid}`."
  def rename(user_id, id, name) do
    case {get_owned(user_id, id), name |> to_string_or_empty() |> String.trim()} do
      {nil, _} -> {:error, :not_found}
      {_look, ""} -> {:error, :invalid}
      {look, _} -> look |> SavedLook.changeset(%{name: clean_name(name)}) |> Repo.update()
    end
  end

  @doc "Delete one of your own looks. `:ok` | `{:error, :not_found}`."
  def delete(user_id, id) do
    case get_owned(user_id, id) do
      nil ->
        {:error, :not_found}

      look ->
        Repo.delete!(look)
        :ok
    end
  end

  @doc """
  Mark one of your own looks "Use on new events" (nil clears). The previous
  default is cleared in the same transaction. `{:ok, looks}` |
  `{:error, :not_found}`.
  """
  def set_default(user_id, nil) when is_integer(user_id) do
    clear_default(user_id)
    {:ok, list(user_id)}
  end

  def set_default(user_id, id) when is_integer(user_id) and is_integer(id) do
    Repo.transaction(fn ->
      case get_owned(user_id, id) do
        nil ->
          Repo.rollback(:not_found)

        look ->
          clear_default(user_id)
          look |> SavedLook.changeset(%{is_default: true}) |> Repo.update!()
      end
    end)
    |> case do
      {:ok, _} -> {:ok, list(user_id)}
      {:error, reason} -> {:error, reason}
    end
  end

  def set_default(_user_id, _id), do: {:error, :not_found}

  defp clear_default(user_id) do
    from(l in SavedLook, where: l.user_id == ^user_id and l.is_default == true)
    |> Repo.update_all(set: [is_default: false, updated_at: DateTime.utc_now(:second)])
  end

  # ── new events wear the default ──────────────────────────────────────────

  @doc """
  A creation door's one call: when this host has a default look, DECLARE it
  on the new event (before generation, so the page lands wearing it; on a
  clone, straight into the page). Tracks `look_default_applied` with the door.
  Never raises into the create it rides on.
  """
  def wear_default(build_id, user_id, door) when is_integer(build_id) and is_integer(user_id) do
    # TEAMS-PLAN §2: a team event starts in the TEAM's look and colours. The
    # team was declared before this runs (`Teams.declare_on_create/3`).
    host = Autogenesis.Teams.host_for_new(build_id, user_id)
    result = wear_default_look(build_id, host, door)
    # BRAND (owner, Sep 22 2026): the host's brand colours go on AFTER the
    # look, so an event starts in their look and wears their colours. Here
    # rather than at each door, so no creation door can forget it.
    Autogenesis.Brand.wear(build_id, host, door)
    result
  end

  def wear_default(_build_id, _user_id, _door), do: :none

  defp wear_default_look(build_id, user_id, door) do
    case default_for(user_id) do
      %SavedLook{theme: %{} = theme} when map_size(theme) > 0 ->
        {:ok, _} = Autogenesis.DeclaredTheme.declare(build_id, theme)

        Autogenesis.Funnel.track("look_default_applied", %{
          user_id: user_id,
          build_id: build_id,
          props: %{"door" => to_string(door)}
        })

        :applied

      _ ->
        :none
    end
  rescue
    e ->
      Logger.error("SavedLooks.wear_default failed for #{build_id}: #{Exception.message(e)}")
      :none
  end

  # ── completion ───────────────────────────────────────────────────────────

  @doc "Fill every key a sanitized theme is missing (see the moduledoc, per key)."
  def complete(clean) when is_map(clean) do
    preset = Vibes.expand(Vibes.default_id()) || %{}

    fills =
      preset
      |> Map.take(~w(accent accent2 mode font density radius surface style))
      |> Map.merge(%{
        "background_image" => "",
        "background_treatment" => "vivid",
        "motion" => "on",
        "background_source" => "",
        "background_strength" => "",
        "background_blur" => "",
        "cover_tint" => "",
        "cover_motion" => "",
        # LLM-CALLS-PLAN E: a look with no heading or body font of its own
        # means the pairing's, so it clears any the event had.
        "heading_font" => "",
        "body_font" => ""
      })

    Map.merge(fills, clean)
  end

  defp clean_name(name) do
    case name |> to_string_or_empty() |> String.trim() do
      "" -> @default_name
      n -> n |> String.slice(0, SavedLook.name_max()) |> String.trim_trailing()
    end
  end

  defp normalize_name(name),
    do: name |> String.trim() |> String.downcase() |> String.replace(~r/\s+/, " ")

  defp to_string_or_empty(v) when is_binary(v), do: v
  defp to_string_or_empty(_), do: ""
end
