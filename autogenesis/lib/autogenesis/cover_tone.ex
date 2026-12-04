defmodule Autogenesis.CoverTone do
  @moduledoc """
  LIGHT OR DARK, BY THE PICTURE (COVER-PLAN §3, owner Sep 28 2026).

  An event whose host has not chosen Light, Dark or Auto themselves takes its
  cover's tone: a dark picture gives a dark page (the blurred cover dimmed,
  white words), a light one a light page. Every look sets a mode, so a look's
  mode does not count as the host's choice – only the host tapping Mode does
  (`theme.mode_by = "host"`, read by the app).

  ## Who reads the picture

  The platform has no picture decoder outside production, so the tone is read
  where the picture already is: a HOST's app, the moment it has the cover (the
  same 8×8 read the opening screen makes), reports it once
  (`report_cover_tone`). Stored with the picture's address, so it applies only
  while that picture is the cover – a new cover has no tone until a host's app
  reads it, and nothing ever has to be cleared. A cover still waiting for Save
  in the host's draft is read and stored the same way, so the draft preview
  and, after Save, the live page both have it.

  Every surface then reads the stored tone: no guest's device works it out,
  and the page never flips after it opens.
  """

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Motif, Repo}

  @tones ~w(light dark)

  @doc "The tones a picture can have."
  def tones, do: @tones

  @doc "The cover's tone – \"light\" | \"dark\" – or nil when it has not been read."
  def tone_for(build) when is_map(build) do
    with %{"url" => url, "tone" => tone} when tone in @tones <- Map.get(build, :cover_tone),
         cover when is_binary(cover) <- Motif.cover_for(build),
         true <- cover == url do
      tone
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def tone_for(_), do: nil

  @doc """
  The theme with the page's light or dark in force: the cover's tone when the
  event opens on its photo and the host has not chosen Light or Dark
  themselves (`mode_by`), else the theme as it is. Applied by
  `ShareCard.theme_of/1`, the one reader of an event's theme, so the share
  card, the poster, the email, the web opening screen and the home card all
  draw the event the way its page does. The app applies the same rule
  (`eventBrightness`).
  """
  def effective_theme(theme, build) when is_map(theme) and is_map(build) do
    with true <- theme["mode_by"] != "host",
         "photo" <- Motif.variant_for(build),
         tone when tone in @tones <- tone_for(build) do
      Map.put(theme, "mode", tone)
    else
      _ -> theme
    end
  rescue
    _ -> theme
  end

  def effective_theme(theme, _), do: theme

  @doc """
  Store `tone` for `url` when `url` is one of `covers` (the live cover, and
  the one waiting in the host's draft). `:ok`, or `{:error, reason}`.
  """
  def record(build_id, url, tone, covers) when is_integer(build_id) do
    cond do
      tone not in @tones ->
        {:error, "not_a_tone"}

      not is_binary(url) or url == "" or url not in Enum.filter(covers, &is_binary/1) ->
        {:error, "not_the_cover"}

      true ->
        # A plain column write: a fact about a picture, not a page change, so
        # it never waits in the draft and never counts as an edit.
        {1, _} =
          Repo.update_all(from(b in Autogenesis.Sandbox.Build, where: b.id == ^build_id),
            set: [cover_tone: %{"url" => url, "tone" => tone}]
          )

        :ok
    end
  end
end
