defmodule Autogenesis.CallRecordings do
  @moduledoc """
  CALLS-PLAN §4 — THE CALL'S RECORDING ON THE MEMORIES PAGE (owner, Sep 26
  2026: "genius… yes", a premium feature).

  For a virtual event the recording IS the memory: the class, the book club's
  discussion, the family call. When the host's Zoom finishes a cloud
  recording of the meeting Mimi made, `recording.completed` arrives, Mimi has
  Cloudflare Stream copy the MP4 (`Uploads.Stream.copy_from_url/3`, the
  webhook's download token on the URL), and the clip lands in the event's
  memories as the host's own upload.

  COPY, NOT LINK. Zoom's copy is deleted by its retention and asks for a
  passcode; guests without a Zoom login cannot play it. A copy costs Mimi
  storage and minutes watched – which is why it sits behind the premium door.

  ## The rules

    * THE PREMIUM DOOR, `available?/1` – `Screening.available?/1`'s pattern:
      true for every event today, config `:call_recordings_available` false
      turns it off platform-wide, and a plan check replaces it when paid plans
      exist. An event that cannot have it is not shown the switch.
    * THE HOST'S SWITCH, `on?/1` – "Add Zoom recordings to Memories", on by
      default for the meeting Mimi made; stored on the call row.
    * MEMBERS ONLY. The row carries `"from" => "zoom"`, and
      `PublicMemories.public_items/1` drops it: never a public memory, a
      profile or a friend's alert – it shows faces and voices.
    * The host can take it down like any upload (the album's own remove).
    * Photo approval and screening do not apply: it is the host's own upload.
    * Once per recorded instance (the meeting UUID), so Zoom's webhook retries
      never add it twice.

  Mimi pays Zoom nothing: cloud recording is part of the HOST's Zoom plan.
  """

  require Logger

  alias Autogenesis.{Calls, Collections, Memories}
  alias Autogenesis.Sandbox.Store

  # Zoom names the views; the first present wins.
  @preferred ~w(shared_screen_with_speaker_view speaker_view active_speaker shared_screen_with_gallery_view gallery_view shared_screen)

  @doc "The premium door. True for every event until paid plans exist."
  def available?(_build), do: Application.get_env(:autogenesis, :call_recordings_available, true) != false

  @doc "Will the next recording of this event's meeting land in Memories?"
  def on?(build) do
    available?(build) and
      case Calls.get(Map.get(build, :id)) do
        %{} = row -> Map.get(row, "recordings", true) != false
        _ -> false
      end
  end

  @doc "The host's switch."
  def set(build, on?) when is_boolean(on?) do
    case Calls.get(build.id) do
      %{} = row -> Store.put_quiet(build.id, "call", Map.put(row, "recordings", on?))
      _ -> {:error, :no_call}
    end
  end

  @doc """
  One `recording.completed`: `{:ok, :added}` or `{:ok, reason}` when it was
  rightly skipped (not Mimi's meeting, switched off, already added, nothing
  playable), `{:error, _}` for the job to retry.
  """
  def completed(%{} = object, download_token) do
    with %{} = build <- Calls.build_for_meeting(object["id"]) || :not_ours,
         true <- Calls.managed?(build) || :not_ours,
         true <- on?(build) || :switched_off,
         %{} = row <- Calls.get(build.id),
         uuid = to_string(object["uuid"] || ""),
         false <- uuid in List.wrap(row["recordings_done"]) and :already,
         %{} = file <- pick(object["recording_files"]) || :nothing_playable do
      Autogenesis.Funnel.track("recording_received", %{build_id: build.id, props: %{"provider" => "zoom"}})
      copy(build, row, uuid, object, file, download_token)
    else
      reason when is_atom(reason) -> {:ok, reason}
      other -> {:ok, other}
    end
  end

  defp copy(build, row, uuid, object, file, token) do
    url = file["download_url"] <> if(is_binary(token) and token != "", do: "?access_token=" <> token, else: "")
    name = "#{Map.get(build, :title) || "Event"} – #{String.slice(to_string(object["start_time"] || ""), 0, 10)}"

    case Autogenesis.Uploads.Stream.copy_from_url(url, row["host_user_id"], name) do
      {:ok, %{playback_url: playback}} ->
        add(build, row, playback, object)
        done = Enum.uniq([uuid | List.wrap(row["recordings_done"])])
        Store.put_quiet(build.id, "call", Map.put(Calls.get(build.id) || row, "recordings_done", done))

        Autogenesis.Funnel.track("recording_copied", %{
          build_id: build.id,
          props: %{"provider" => "zoom", "seconds" => (object["duration"] || 0) * 60}
        })

        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:memories_changed, build.id})
        {:ok, :added}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Into the event's memories: its own gallery when the page declares one in a
  # collection (the platform's drop is off there), the platform's drop
  # otherwise. Field names follow the declaration.
  defp add(build, row, url, object) do
    ast = decode(build.raw_code)
    spec = Memories.spec_for(ast, build) || %{source: Memories.platform_source(), media: "image_url", caption: "caption", kind: "kind"}
    minutes = object["duration"] || 0
    caption = if minutes > 0, do: "Recorded on Zoom · #{minutes} min", else: "Recorded on Zoom"

    record =
      %{
        "id" => Ecto.UUID.generate(),
        spec.media => url,
        "from" => "zoom",
        "created_by" => row["host_user_id"],
        "created_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      }
      |> then(&if(spec[:kind], do: Map.put(&1, spec.kind, "video"), else: &1))
      |> then(&if(spec[:caption], do: Map.put(&1, spec.caption, caption), else: &1))

    Collections.insert(build.id, spec.source, record)
  end

  @doc false
  def pick(files) when is_list(files) do
    mp4s =
      Enum.filter(files, fn f ->
        String.upcase(to_string(f["file_type"])) == "MP4" and to_string(f["status"] || "completed") == "completed" and
          is_binary(f["download_url"])
      end)

    Enum.find_value(@preferred, fn view -> Enum.find(mp4s, &(&1["recording_type"] == view)) end) || List.first(mp4s)
  end

  def pick(_), do: nil

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  @doc "Is this build's meeting still somebody's to record? For the settings sheet."
  def status(build) do
    %{"available" => available?(build) and Calls.managed?(build), "on" => on?(build)}
  rescue
    _ -> %{"available" => false, "on" => false}
  end
end
