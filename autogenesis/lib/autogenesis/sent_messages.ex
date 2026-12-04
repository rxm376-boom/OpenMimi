defmodule Autogenesis.SentMessages do
  @moduledoc """
  EDITING A MESSAGE A HOST SENT OUT (Sep 17 2026).

  A host's message to the event's people (the composer, "Message people", a
  desk row's "Do it") leaves in three forms: a push and an email, sent once;
  one `notification_deliveries` row per account that got it, which is what
  their app shows (Alerts, Messages → Just you); and one `automation_events`
  "broadcast" row, the host's Sent list.

  An edit changes what the APP shows and nothing else. The push and the email
  are not sent again – that is the point of editing rather than deleting and
  sending anew, and it is said to the host where they edit. Every copy that
  changes carries `edited_at`, and the rows say "edited".

  THE SEND'S ID. Nothing used to tie the Sent row to its delivery rows, so a
  send now mints a `broadcast_id`, written into the Sent row's detail and into
  each delivery's `data`. A send from before this has none and is not
  editable; the Sent row simply offers nothing.

  WHO. The host who sent it, on this event – the Sent list is already scoped
  to its sender, and a co-host rewriting the owner's words under the owner's
  name would be the wrong thing to make easy.

  THE SAME WORDS PIPELINE AS THE SEND. A delivery row holds the sanitized
  text, stamped "Mimi, for …:" when Mimi drafted it (`Attribution.stamp/3`,
  keyed on the `written_by` the send recorded). The edit runs the new text
  through both, so a corrected row reads exactly as a fresh send would.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.AutomationLog.Event
  alias Autogenesis.Notifications.Delivery

  @max 500

  @doc "A fresh id for one send."
  def new_id, do: Ecto.UUID.generate()

  @doc """
  Edit a send. Returns `{:ok, %{"sent" => row, "updated" => n}}` (n = the
  in-app copies that changed) | `{:error, :not_found}` | `{:error, :empty}` |
  `{:error, :unchanged}`.
  """
  def edit(build_id, user_id, broadcast_id, text)
      when is_integer(build_id) and is_integer(user_id) and is_binary(broadcast_id) and
             broadcast_id != "" and is_binary(text) do
    new = text |> String.trim() |> String.slice(0, @max)

    case find(build_id, user_id, broadcast_id) do
      nil ->
        {:error, :not_found}

      %Event{detail: detail} = event ->
        cond do
          new == "" -> {:error, :empty}
          new == to_string(detail["message"]) -> {:error, :unchanged}
          true -> {:ok, apply_edit(event, build_id, broadcast_id, new)}
        end
    end
  end

  def edit(_, _, _, _), do: {:error, :not_found}

  defp find(build_id, user_id, broadcast_id) do
    Repo.one(
      from(e in Event,
        where:
          e.kind == "broadcast" and e.build_id == ^build_id and e.user_id == ^user_id and
            fragment("?->>'broadcast_id' = ?", e.detail, ^broadcast_id),
        limit: 1
      )
    )
  end

  @doc """
  FIX WHAT MIMI SENT (ASSISTANT-BLUEPRINT §3.3, Sep 21 2026). A send from
  Mimi's queue has no Sent row – nobody on the event wrote it – so this finds
  its in-app copies by the id the send minted and corrects them the same way
  a host's own edit does: stamped as Mimi's, marked edited, the push and the
  email not sent again. The queue row holds what it now says.

  `{:ok, n}` (copies changed) | `{:error, :empty}` | `{:error, :not_found}`.
  """
  def edit_sent_by_mimi(build_id, broadcast_id, text)
      when is_integer(build_id) and is_binary(broadcast_id) and broadcast_id != "" and is_binary(text) do
    new = text |> String.trim() |> String.slice(0, @max)

    if new == "" do
      {:error, :empty}
    else
      rows = delivery_rows(build_id, broadcast_id)
      if rows == [], do: {:error, :not_found}, else: {:ok, edit_deliveries(rows, build_id, new, "mimi")}
    end
  end

  def edit_sent_by_mimi(_, _, _), do: {:error, :not_found}

  defp delivery_rows(build_id, broadcast_id) do
    Repo.all(
      from(d in Delivery,
        where: d.build_id == ^build_id and fragment("?->>'broadcast_id' = ?", d.data, ^broadcast_id)
      )
    )
  end

  # Correct every in-app copy of one send. Returns how many changed.
  defp edit_deliveries(rows, build_id, new, written_by) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    delivered =
      new
      |> Autogenesis.ActionExecutor.sanitize_notify_message()
      |> Autogenesis.Attribution.stamp(written_by, build_id)

    intro_line = if Enum.any?(rows, &((&1.data || %{})["mimi_intro"] == true)), do: Autogenesis.MimiIntro.line(build_id)

    Enum.each(rows, fn d ->
      data = Map.put(d.data || %{}, "edited_at", now)

      text =
        if data["mimi_intro"] == true and is_binary(intro_line) and delivered != "",
          do: Autogenesis.MimiIntro.attach(delivered, intro_line),
          else: delivered

      case d |> Ecto.Changeset.change(message: text, data: data) |> Repo.update() do
        {:ok, updated} ->
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_notifications_#{updated.user_id}",
            {:notification_edited, %{"id" => updated.id, "message" => updated.message, "data" => updated.data}}
          )

        {:error, cs} ->
          Logger.warning("SentMessages: delivery #{d.id} not updated: #{inspect(cs.errors)}")
      end
    end)

    length(rows)
  end

  defp apply_edit(%Event{detail: detail} = event, build_id, broadcast_id, new) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    {:ok, event} =
      event
      |> Ecto.Changeset.change(detail: detail |> Map.put("message", new) |> Map.put("edited_at", now))
      |> Repo.update()

    delivered =
      new
      |> Autogenesis.ActionExecutor.sanitize_notify_message()
      |> Autogenesis.Attribution.stamp(detail["written_by"], build_id)

    rows =
      Repo.all(
        from(d in Delivery,
          where: d.build_id == ^build_id and fragment("?->>'broadcast_id' = ?", d.data, ^broadcast_id)
        )
      )

    # WHO IS MIMI: the one copy that introduced Mimi to its guest keeps the
    # introduction through a correction – the guest was not introduced twice,
    # and must not be left with the signature and no line saying who she is.
    intro_line = if Enum.any?(rows, &((&1.data || %{})["mimi_intro"] == true)), do: Autogenesis.MimiIntro.line(build_id)

    Enum.each(rows, fn d ->
      data = Map.put(d.data || %{}, "edited_at", now)

      text =
        if data["mimi_intro"] == true and is_binary(intro_line) and delivered != "",
          do: Autogenesis.MimiIntro.attach(delivered, intro_line),
          else: delivered

      case d |> Ecto.Changeset.change(message: text, data: data) |> Repo.update() do
        {:ok, updated} ->
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_notifications_#{updated.user_id}",
            {:notification_edited, %{"id" => updated.id, "message" => updated.message, "data" => updated.data}}
          )

        {:error, cs} ->
          Logger.warning("SentMessages: delivery #{d.id} not updated: #{inspect(cs.errors)}")
      end
    end)

    %{
      "sent" => %{"id" => event.id, "detail" => event.detail, "ok" => event.ok, "sent_at" => event.inserted_at},
      "updated" => length(rows)
    }
  end
end
