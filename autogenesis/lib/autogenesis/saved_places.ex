defmodule Autogenesis.SavedPlaces do
  @moduledoc """
  SAVED PLACES (owner, Sep 26 2026). A host keeps the places they run events
  at – the café they host trivia in, the studio, the campus hall – each with a
  name, the street and its pin, and how to get in (wifi, gate code, parking).
  Any event takes one in a tap.

  ## Three ways a place reaches a new event

    * THE SENTENCE NAMES ONE ("trivia at The Rail"): `settle_new_event/3`,
      run right after intake and before intake's own place is written, so the
      saved place – street, pin, getting-in note – is what lands. When the
      sentence could mean two of them, NEITHER is written: the likelier one is
      offered as the ONE one-tap suggestion on the Where chip in What Mimi read
      (`suggestion/1`, owner: "only one suggestion").
    * "START EVENTS WITH THIS ADDRESS": at most one place per host (a database
      rule), off unless the host turns it on. A new event starts there when
      the sentence named no place at all – a sentence that names a place,
      saved or not, is never overruled by the default.
    * THE HOST PICKS ONE in the Where editor (`set_build_facts` with a
      `place_id`), or taps the suggestion.

  None of them touches an event that already has a place, is online only, has
  the group picking the place, or is a record of something past.

  ## Recent addresses

  `recent/2` offers the streets the host's own events have used, newest
  first, minus the ones already saved – read off their events, so there is
  nothing to keep in step.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.SavedPlaces.SavedPlace

  @suggest_key "place_suggestion"
  @recent_limit 5
  @address_max 240
  @note_max 400

  # ── reads ────────────────────────────────────────────────────────────────

  @doc "A host's places: the one events start with first, then the most recently used."
  def list(user_id) when is_integer(user_id) do
    from(p in SavedPlace,
      where: p.user_id == ^user_id,
      order_by: [desc: p.starts_events, desc_nulls_last: p.last_used_at, asc: p.name, asc: p.id]
    )
    |> Repo.all()
  end

  def list(_), do: []

  @doc "One of this host's own places, or nil (someone else's is nil too)."
  def get_owned(user_id, id) when is_integer(user_id) and is_integer(id),
    do: Repo.get_by(SavedPlace, id: id, user_id: user_id)

  def get_owned(_user_id, _id), do: nil

  @doc "The place this host's new events start with, or nil."
  def starts_events_place(user_id) when is_integer(user_id),
    do: Repo.get_by(SavedPlace, user_id: user_id, starts_events: true)

  def starts_events_place(_), do: nil

  @doc "The wire shape."
  def to_json(%SavedPlace{} = p) do
    %{
      "id" => p.id,
      "name" => p.name,
      "address" => p.address || "",
      "lat" => p.lat,
      "lon" => p.lon,
      "arrival_note" => p.arrival_note || "",
      "starts_events" => p.starts_events == true
    }
  end

  @doc """
  The streets this host's own events have used, newest first, one each, minus
  the ones already saved. `[%{"name", "address", "lat", "lon"}]`.
  """
  def recent(user_id, limit \\ @recent_limit)

  def recent(user_id, limit) when is_integer(user_id) do
    saved = user_id |> list() |> Enum.map(&norm(&1.address)) |> MapSet.new()

    from(b in Sandbox.Build,
      where: b.owner_id == ^user_id and not is_nil(b.location),
      order_by: [desc: b.updated_at],
      limit: 60,
      select: b.location
    )
    |> Repo.all()
    |> Enum.flat_map(fn
      %{"address" => a} = loc when is_binary(a) and a != "" ->
        [%{"name" => loc["name"] || a, "address" => a, "lat" => loc["lat"], "lon" => loc["lon"]}]

      _ ->
        []
    end)
    |> Enum.uniq_by(&norm(&1["address"]))
    |> Enum.reject(&MapSet.member?(saved, norm(&1["address"])))
    |> Enum.take(limit)
  rescue
    _ -> []
  end

  def recent(_, _), do: []

  @doc "The event's location a place writes: its name, street and pin."
  def location_of(%SavedPlace{} = p) do
    %{"name" => p.name, "address" => p.address, "lat" => p.lat, "lon" => p.lon}
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
    |> Map.new()
  end

  # ── writes ───────────────────────────────────────────────────────────────

  @doc """
  Save a place: `"name"` (required), `"address"`, `"lat"`/`"lon"` (from a
  picked search result), `"arrival_note"`. A street with no pin is looked up
  here, once. `{:ok, place}` | `{:error, :invalid | changeset}`.
  """
  def save(user_id, attrs) when is_integer(user_id) and is_map(attrs) do
    case clean(attrs) do
      %{name: name} = c when is_binary(name) ->
        %SavedPlace{}
        |> SavedPlace.changeset(c |> pin(nil) |> Map.put(:user_id, user_id))
        |> Repo.insert()

      _ ->
        {:error, :invalid}
    end
  end

  def save(_, _), do: {:error, :invalid}

  @doc """
  Edit one of your own places with the whole form. A changed street without a
  new pin is looked up again; an unchanged one keeps its pin; an emptied one
  takes the pin with it. `{:ok, place}` | `{:error, :not_found | :invalid}`.
  """
  def update(user_id, id, attrs) when is_map(attrs) do
    case {get_owned(user_id, id), clean(attrs)} do
      {nil, _} -> {:error, :not_found}
      {_place, %{name: nil}} -> {:error, :invalid}
      {place, c} -> place |> SavedPlace.changeset(pin(c, place)) |> Repo.update()
    end
  end

  def update(_, _, _), do: {:error, :invalid}

  @doc "Delete one of your own places. `:ok` | `{:error, :not_found}`."
  def delete(user_id, id) do
    case get_owned(user_id, id) do
      nil ->
        {:error, :not_found}

      place ->
        Repo.delete!(place)
        :ok
    end
  end

  @doc """
  Turn "Start events with this address" on for one of your places (the one
  that had it loses it, in the same transaction), or off for all with nil.
  `{:ok, places}` | `{:error, :not_found}`.
  """
  def set_starts_events(user_id, nil) when is_integer(user_id) do
    clear_starts_events(user_id)
    {:ok, list(user_id)}
  end

  def set_starts_events(user_id, id) when is_integer(user_id) and is_integer(id) do
    Repo.transaction(fn ->
      case get_owned(user_id, id) do
        nil ->
          Repo.rollback(:not_found)

        place ->
          clear_starts_events(user_id)
          place |> SavedPlace.changeset(%{starts_events: true}) |> Repo.update!()
      end
    end)
    |> case do
      {:ok, _} -> {:ok, list(user_id)}
      {:error, reason} -> {:error, reason}
    end
  end

  def set_starts_events(_user_id, _id), do: {:error, :not_found}

  defp clear_starts_events(user_id) do
    from(p in SavedPlace, where: p.user_id == ^user_id and p.starts_events == true)
    |> Repo.update_all(set: [starts_events: false, updated_at: DateTime.utc_now(:second)])
  end

  # ── putting a place on an event ──────────────────────────────────────────

  @doc """
  Write a saved place onto an event: its location (name, street, pin) and its
  getting-in note when it has one (an event's own note is never blanked by a
  place without one). Clears the event's suggestion, marks the place used, and
  tracks how (`sentence | start | saved | suggested`). `{:ok, build}` |
  `{:error, _}`.
  """
  def apply_to_event(build_id, %SavedPlace{} = p, how, user_id) when is_integer(build_id) do
    details =
      %{"location" => location_of(p)}
      |> then(fn d -> if present?(p.arrival_note), do: Map.put(d, "arrival_note", p.arrival_note), else: d end)

    case Sandbox.set_event_details(build_id, details) do
      {:ok, updated} ->
        clear_suggestion(build_id)
        touch(p)
        track_set(build_id, user_id, how)
        {:ok, updated}

      other ->
        other
    end
  rescue
    e ->
      Logger.warning("SavedPlaces.apply_to_event failed for #{build_id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  @doc """
  A new event, just read by intake: the saved place its sentence names, the
  one suggestion when it could mean two, or the host's "start events" place
  when it names none. Before intake's own place is written, whose gap rule
  then leaves a written place standing. Never raises into the build.
  """
  def settle_new_event(build_id, prompt, intake_place) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    # TEAMS-PLAN §2: a team event reads the TEAM's places.
    user_id = Autogenesis.Teams.host_id(build) || build.owner_id

    if open_for_place?(build) do
      case match(user_id, prompt, intake_place) do
        {:one, place} ->
          apply_to_event(build.id, place, "sentence", user_id)

        {:several, best} ->
          suggest(build.id, best, user_id)

        :none ->
          if present?(intake_place), do: :none, else: start_events(build, user_id)
      end
    else
      :none
    end
  rescue
    e ->
      Logger.warning("SavedPlaces.settle_new_event failed for #{build_id}: #{Exception.message(e)}")
      :none
  end

  def settle_new_event(_, _, _), do: :none

  @doc """
  The gallery door: a new event cloned from an occasion takes the host's
  "start events" place when it has none of its own. Never raises.
  """
  def start_new_event(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    build = Sandbox.get_build!(build_id)
    # TEAMS-PLAN §2: the team's starting place, on a team event.
    host = if is_integer(build.team_id), do: build.team_id, else: user_id
    if open_for_place?(build), do: start_events(build, host), else: :none
  rescue
    _ -> :none
  end

  def start_new_event(_, _), do: :none

  defp start_events(build, user_id) do
    case starts_events_place(user_id) do
      %SavedPlace{} = p -> apply_to_event(build.id, p, "start", user_id)
      _ -> :none
    end
  end

  # A place can land: none yet, somewhere people turn up, nobody voting on it,
  # and not a record of a night already past.
  defp open_for_place?(build) do
    not match?(%{"name" => n} when is_binary(n) and n != "", build.location) and
      Autogenesis.Channel.in_person?(build) and
      not Autogenesis.GroupPicks.place_vote?(build) and
      Map.get(build, :retro) != true
  end

  @doc """
  Which of this host's places a sentence names: `{:one, place}`,
  `{:several, likeliest}` or `:none`.

  A place's name must appear in the sentence as whole words (case, spacing
  and punctuation aside), or be exactly the place intake read. A shorter name
  inside a longer one that also matched is the same place said in full ("The
  Rail" and "The Rail Downtown" on "at The Rail Downtown" is one). Two left
  are a real doubt: the likelier is the longer name, then the one used last.
  """
  def match(user_id, prompt, intake_place) when is_integer(user_id) do
    text = " " <> norm(prompt) <> " "
    said = norm(intake_place)

    hits =
      user_id
      |> list()
      |> Enum.filter(fn p ->
        n = norm(p.name)
        String.length(n) >= 3 and (String.contains?(text, " " <> n <> " ") or n == said)
      end)

    hits =
      Enum.reject(hits, fn p ->
        n = norm(p.name)
        Enum.any?(hits, fn q -> (m = norm(q.name)) != n and String.contains?(" #{m} ", " #{n} ") end)
      end)

    case hits do
      [] -> :none
      [one] -> {:one, one}
      several -> {:several, Enum.max_by(several, &{String.length(norm(&1.name)), used_at(&1)})}
    end
  end

  def match(_, _, _), do: :none

  # ── the one suggestion ───────────────────────────────────────────────────

  defp suggest(build_id, %SavedPlace{} = p, user_id) do
    Sandbox.Store.put_quiet(build_id, @suggest_key, %{"id" => p.id})

    Autogenesis.Funnel.track("place_suggested", %{user_id: user_id, build_id: build_id})
    :suggested
  end

  @doc """
  The one saved place offered on an event's Where chip, or nil: only while
  the event still has no place, and only a place the owner still has.
  """
  def suggestion(build) do
    with true <- open_for_place?(build),
         %{"id" => id} when is_integer(id) <- Sandbox.Store.get_raw(build.id, @suggest_key, nil),
         %SavedPlace{} = p <- get_owned(build.owner_id, id) do
      p
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc "Forget an event's suggestion (a place was set, whichever way)."
  def clear_suggestion(build_id) when is_integer(build_id) do
    Sandbox.Store.delete(build_id, @suggest_key)
  rescue
    _ -> :ok
  end

  def clear_suggestion(_), do: :ok

  @doc """
  How an event's place was set, for the funnel: `sentence | start | saved |
  suggested | recent | search | typed`.
  """
  def track_set(build_id, user_id, how) do
    Autogenesis.Funnel.track("event_place_set", %{
      user_id: user_id,
      build_id: build_id,
      props: %{"how" => to_string(how)}
    })
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  defp touch(%SavedPlace{} = p) do
    p |> SavedPlace.changeset(%{last_used_at: DateTime.utc_now(:second)}) |> Repo.update()
  rescue
    _ -> :ok
  end

  defp used_at(%SavedPlace{last_used_at: %DateTime{} = at}), do: DateTime.to_unix(at)
  defp used_at(_), do: 0

  defp clean(attrs) do
    %{
      name: str(attrs["name"], SavedPlace.name_max()),
      address: str(attrs["address"], @address_max),
      lat: num(attrs["lat"]),
      lon: num(attrs["lon"]),
      arrival_note: str(attrs["arrival_note"], @note_max)
    }
  end

  # THE PIN: a picked search result brings its own; a street typed by hand is
  # looked up once, here; a street left as it was keeps the pin it had; no
  # street, no pin. A failed lookup leaves no pin rather than a guessed one.
  defp pin(%{address: nil} = c, _existing), do: %{c | lat: nil, lon: nil}

  defp pin(%{lat: lat, lon: lon} = c, _existing) when is_number(lat) and is_number(lon), do: c

  defp pin(%{address: address} = c, %SavedPlace{address: address, lat: lat, lon: lon}),
    do: %{c | lat: lat, lon: lon}

  # The same switch the event's own street lookup reads (off in the test
  # suite: no geocoder round-trips from tests).
  defp pin(%{address: address} = c, _existing) do
    with true <- Autogenesis.Geoapify.configured?(),
         true <- Application.get_env(:autogenesis, :geocode_event_details, true),
         {:ok, %{"lat" => lat, "lon" => lon}} when is_number(lat) and is_number(lon) <-
           Autogenesis.Geoapify.geocode(address) do
      %{c | lat: lat, lon: lon}
    else
      _ -> %{c | lat: nil, lon: nil}
    end
  rescue
    _ -> %{c | lat: nil, lon: nil}
  end

  defp str(v, max) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      s -> s |> String.slice(0, max) |> String.trim_trailing()
    end
  end

  defp str(_, _), do: nil

  defp num(v) when is_number(v), do: v / 1
  defp num(_), do: nil

  defp present?(v) when is_binary(v), do: String.trim(v) != ""
  defp present?(_), do: false

  # Case, spacing and punctuation aside – "The Rail!" is "the rail".
  defp norm(v) when is_binary(v) do
    v
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
  end

  defp norm(_), do: ""
end
