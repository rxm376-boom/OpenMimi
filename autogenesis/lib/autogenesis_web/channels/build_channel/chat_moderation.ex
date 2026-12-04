defmodule AutogenesisWeb.BuildChannel.ChatModeration do
  @moduledoc """
  The event chat's DELETE and REPORT.

  Helpers for the `delete_message`, `report_message` and `resolve_report`
  handlers and the `{:message_deleted, id}` / `{:message_hidden, id, key}`
  messages, which stay in `AutogenesisWeb.BuildChannel` in clause order
  (CLEANUP-PLAN, section 7).

  ## Delete

  The sender takes their own message back (an account, or a named guest by
  their participant token); the owner and co-hosts may remove any message on
  their event, Mimi's and the room's own posts included. Soft (see
  `BuildMessages.delete/3`), and SILENT: every open chat is pushed
  `message_deleted` and simply loses the line — no "message deleted"
  placeholder, and nothing tells a guest a host removed it.

  ## Report

  Anyone who can read the chat and has a name on it may report somebody
  else's message, with an optional reason from `Moderation.reasons/0`. The
  message is hidden for the reporter at once (on every device they have open:
  `{:message_hidden, id, key}` reaches only the sockets whose identity is
  `key`). The report goes to the platform queue always, and to the event's
  HOSTS — a push, and a desk row — unless the message was a host's own or
  Mimi's, which a host moderating would be marking their own homework on.
  The hosts are never told who reported it. Metered by the spam guard's
  `:report` budget, bound once per request.

  ## The desk's decision

  `resolve_report` is a host's "Remove message" (a host delete, which also
  closes the reports) or "Keep it" (closes them for the desk; the platform
  queue stays pending).
  """

  require Logger

  alias Autogenesis.{BuildMessages, Moderation, Sandbox}
  alias Autogenesis.BuildMessages.Message
  alias AutogenesisWeb.BuildChannel.{Access, Components, Support, Writes}

  @doc "The `delete_message` handler body."
  def delete_message(socket, raw_id) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    with {:ok, id} <- parse_id(raw_id),
         {:ok, actor} <- deleter(socket, build) do
      case BuildMessages.delete(build.id, id, actor) do
        {:ok, message} ->
          after_delete(build, message, actor)
          {:reply, {:ok, %{"id" => id}}, socket}

        {:error, :forbidden} ->
          {:reply,
           {:error,
            %{"code" => "forbidden", "message" => "You can only delete your own messages."}},
           socket}

        {:error, _} ->
          {:reply,
           {:error, %{"code" => "not_found", "message" => "That message is already gone."}},
           socket}
      end
    else
      {:error, :bad_id} ->
        {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id"}}, socket}

      {:error, :no_identity} ->
        forbidden(socket)
    end
  end

  @doc """
  The `edit_message` handler body: the sender corrects their own message.
  Every open chat gets the new words through `{:message_edited, payload}`;
  nothing is pushed or emailed again.
  """
  def edit_message(socket, raw_id, body) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    with {:ok, id} <- parse_id(raw_id),
         {:ok, {role, key}} <- deleter(socket, build),
         :ok <- edit_open?(build, role),
         :ok <- edit_guard(socket, build) do
      case BuildMessages.edit(build.id, id, key, to_string(body || "")) do
        {:ok, message} ->
          payload = message |> Autogenesis.Repo.preload(:user) |> Support.serialize_message()
          Components.broadcast_build(build.id, {:message_edited, payload})

          Autogenesis.Funnel.track("chat_message_edited", %{
            user_id: account_id(key),
            build_id: build.id,
            props: %{"by" => to_string(role)}
          })

          {:reply, {:ok, %{"message" => payload}}, socket}

        {:error, :unchanged} ->
          {:reply, {:ok, %{"unchanged" => true}}, socket}

        {:error, :empty} ->
          {:reply, {:error, %{"code" => "empty", "message" => "A message can't be empty – delete it instead."}}, socket}

        {:error, :forbidden} ->
          {:reply, {:error, %{"code" => "forbidden", "message" => "You can only edit your own messages."}}, socket}

        {:error, _} ->
          {:reply, {:error, %{"code" => "not_found", "message" => "That message is already gone."}}, socket}
      end
    else
      {:error, :bad_id} ->
        {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id"}}, socket}

      {:error, :closed} ->
        {:reply, {:error, %{"code" => "chat_closed", "message" => "The chat is closed."}}, socket}

      {:error, :rate_limited, msg} ->
        {:reply, {:error, %{"code" => "rate_limited", "message" => msg}}, socket}

      {:error, :no_identity} ->
        forbidden(socket)
    end
  end

  # A closed chat takes no new words from guests, corrections included; the
  # hosts run it and are exempt, exactly as they are for posting.
  defp edit_open?(build, :member) do
    if Map.get(build, :chat_closed) == true, do: {:error, :closed}, else: :ok
  end

  defp edit_open?(_build, _role), do: :ok

  defp edit_guard(socket, build) do
    case Access.spam_guard(socket, build, :message_edit) do
      :ok -> :ok
      {:error, msg} -> {:error, :rate_limited, msg}
    end
  end

  @doc "The `report_message` handler body."
  def report_message(socket, raw_id, reason) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    with {:ok, id} <- parse_id(raw_id),
         {:ok, reporter} <- reporter(socket),
         :ok <- guard(socket, build),
         %Message{} = message <- BuildMessages.get_live(build.id, id) || {:error, :not_found} do
      case Moderation.report_message(build.id, message, reporter,
             reason: reason,
             host_authored: host_authored?(build, message)
           ) do
        {:ok, report, fresh} ->
          hide_for_reporter(build.id, id, reporter)
          if fresh == :new and is_nil(report.host_status), do: tell_hosts(build, reporter)

          # SCREENING: Mimi reads it too when she checks this event — on
          # "Handle it" she makes the desk's call herself. Never a host's or
          # Mimi's own words (those reach the platform only).
          if fresh == :new and is_nil(report.host_status),
            do: Autogenesis.Screening.review_report_async(build, message, report.reason)

          if fresh == :new do
            Autogenesis.Funnel.track("chat_message_reported", %{
              user_id: account_id(reporter),
              build_id: build.id,
              props: %{
                "reason" => report.reason || "none",
                "to_hosts" => is_nil(report.host_status),
                "reporter" => elem(reporter, 0) |> to_string(),
                "message_kind" => message_kind(message)
              }
            })
          end
          {:reply, {:ok, %{"id" => id}}, socket}

        {:error, :own_message} ->
          {:reply,
           {:error, %{"code" => "invalid", "message" => "You can't report your own message."}},
           socket}

        {:error, :invalid_reason} ->
          {:reply,
           {:error, %{"code" => "invalid", "message" => "Pick one of the reasons, or none."}},
           socket}

        {:error, _} ->
          {:reply,
           {:error, %{"code" => "failed", "message" => "Couldn't send that – try again."}},
           socket}
      end
    else
      {:error, :bad_id} ->
        {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id"}}, socket}

      {:error, :name_required} ->
        {:reply,
         {:error,
          %{"code" => "name_required", "message" => "Add your name to report a message."}},
         socket}

      {:error, :no_identity} ->
        forbidden(socket)

      {:error, :rate_limited, msg} ->
        {:reply, {:error, %{"code" => "rate_limited", "message" => msg}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "That message is already gone."}},
         socket}
    end
  end

  @doc """
  The `resolve_report` handler body — the desk row's two answers. Host-gated
  like every desk act. "remove" deletes the message as a host; "keep" closes
  the reports for the desk only.
  """
  def resolve_report(socket, raw_id, decision) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    with true <- Writes.host?(user_id, build) || {:error, :forbidden},
         {:ok, id} <- parse_id(raw_id) do
      if decision in ["remove", "keep"] do
        Autogenesis.Funnel.track("chat_report_resolved", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"decision" => decision, "by" => if(user_id == build.owner_id, do: "owner", else: "cohost")}
        })
      end

      case decision do
        "remove" ->
          case BuildMessages.delete(build.id, id, {:host, to_string(user_id)}) do
            {:ok, message} ->
              after_delete(build, message, {:host, to_string(user_id)})
              {:reply, {:ok, %{"id" => id, "decision" => "removed"}}, socket}

            {:error, _} ->
              # Already gone (its sender took it back, or another host got
              # there first) — the row's job is done either way.
              Moderation.resolve_for_hosts(build.id, id, "removed")
              {:reply, {:ok, %{"id" => id, "decision" => "removed"}}, socket}
          end

        "keep" ->
          Moderation.resolve_for_hosts(build.id, id, "kept")
          {:reply, {:ok, %{"id" => id, "decision" => "kept"}}, socket}

        _ ->
          {:reply, {:error, %{"code" => "invalid", "message" => "Remove it or keep it."}}, socket}
      end
    else
      {:error, :forbidden} ->
        {:reply, {:error, %{"code" => "forbidden", "message" => "Only a host can do that."}},
         socket}

      {:error, :bad_id} ->
        {:reply, {:error, %{"code" => "invalid", "message" => "Missing message id"}}, socket}
    end
  end

  @doc """
  The `screen_decide` handler body (SCREENING): a host's answer on something
  Mimi checked — a desk row's option, or the Undo on a call she made by
  herself. `Autogenesis.Screening.decide/4` does the work.
  """
  def screen_decide(socket, raw_id, decision) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    with true <- Writes.host?(user_id, build) || {:error, :forbidden},
         {:ok, id} <- parse_id(raw_id),
         {:ok, outcome} <- Autogenesis.Screening.decide(build, id, to_string(decision), user_id) do
      {:reply, {:ok, %{"id" => id, "outcome" => outcome}}, socket}
    else
      {:error, :forbidden} ->
        {:reply, {:error, %{"code" => "forbidden", "message" => "Only a host can do that."}}, socket}

      {:error, :not_found} ->
        {:reply, {:error, %{"code" => "not_found", "message" => "That's already gone."}}, socket}

      _ ->
        {:reply, {:error, %{"code" => "invalid", "message" => "Couldn't do that – try again."}}, socket}
    end
  end

  @doc """
  The chat viewer for `BuildMessages.list/2`'s `:viewer` — whose reports to
  hide. An account, else the guest token; nil for a socket with neither.
  """
  def viewer(socket) do
    case {socket.assigns[:user_id], socket.assigns[:guest_id]} do
      {uid, _} when is_integer(uid) -> {:account, uid}
      {_, gid} when is_binary(gid) and gid != "" -> {:participant, gid}
      _ -> nil
    end
  end

  @doc "Does a `{:message_hidden, id, key}` broadcast name THIS socket's person?"
  def hidden_for?(socket, key) when is_binary(key) and key != "" do
    key in ([socket.assigns[:user_id], socket.assigns[:guest_id]]
            |> Enum.reject(&is_nil/1)
            |> Enum.map(&to_string/1))
  end

  def hidden_for?(_socket, _key), do: false

  @doc """
  Whose words these are, for where a report goes: the owner's, a co-host's
  or Mimi's (the reserved token, which covers the room's own posts) count as
  the hosts' own.
  """
  def host_authored?(build, %Message{} = message) do
    cond do
      message.actor_token == BuildMessages.mimi_token() -> true
      is_integer(message.user_id) -> Sandbox.host?(build, message.user_id)
      true -> false
    end
  end

  # ── internals ─────────────────────────────────────────────────────────────

  defp after_delete(build, message, {role, key}) do
    Components.broadcast_build(build.id, {:message_deleted, message.id})

    Autogenesis.Funnel.track("chat_message_deleted", %{
      user_id: account_id(key),
      build_id: build.id,
      props: %{
        "own" => Message.sender_key(message) == to_string(key),
        "by" => to_string(role),
        "message_kind" => message_kind(message)
      }
    })

    if role == :host do
      Moderation.resolve_for_hosts(build.id, message.id, "removed")
    end

    # Never the key: a participant token is the guest's whole identity.
    Logger.info(
      "chat: message #{message.id} on build #{build.id} deleted by #{if(role == :host, do: "a host", else: "its sender")}"
    )

    # The home badge counted it; recount rather than guess.
    Support.maybe_fan_out_unread(build.id, nil)
  rescue
    e ->
      Logger.warning(
        "chat: after_delete failed for message #{message.id}: #{Exception.message(e)}"
      )
  end

  # Telemetry's user id: an account's, never a guest token.
  defp account_id({:account, uid}) when is_integer(uid), do: uid

  defp account_id(key) when is_binary(key) do
    case Integer.parse(key) do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp account_id(_), do: nil

  defp message_kind(%{kind: "mimi"}), do: "mimi"
  defp message_kind(%{kind: "room:" <> _}), do: "room"
  defp message_kind(_), do: "person"

  defp hide_for_reporter(build_id, id, {_, key}) do
    # Through the one door (event_push_test holds every build broadcast to it).
    Components.broadcast_build(build_id, {:message_hidden, id, to_string(key)})
  end

  # THE REPORTER IS NEVER NAMED. The sentence says what happened and where to
  # look; the push title is the event's name (HostNotify). A host who reported
  # something themselves is not told about their own report.
  defp tell_hosts(build, reporter) do
    reporter_uid =
      case reporter do
        {:account, uid} -> uid
        _ -> nil
      end

    Task.start(fn ->
      [build.owner_id | Sandbox.cohost_user_ids(build.id)]
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == reporter_uid))
      |> Enum.each(fn uid ->
        Autogenesis.HostNotify.user(
          uid,
          build,
          "Someone reported a message in the chat – it's on your desk",
          %{
            "kind" => "message_reported",
            "open" => "desk"
          }
        )
      end)
    end)
  end

  defp guard(socket, build) do
    case Access.spam_guard(socket, build, :report) do
      :ok -> :ok
      {:error, msg} -> {:error, :rate_limited, msg}
    end
  end

  defp deleter(socket, build) do
    case {socket.assigns[:user_id], socket.assigns[:guest_id]} do
      {uid, _} when is_integer(uid) ->
        {:ok, {if(Writes.host?(uid, build), do: :host, else: :member), Integer.to_string(uid)}}

      {_, gid} when is_binary(gid) and gid != "" ->
        {:ok, {:member, gid}}

      _ ->
        {:error, :no_identity}
    end
  end

  defp reporter(socket) do
    case {socket.assigns[:user_id], socket.assigns[:guest_id]} do
      {uid, _} when is_integer(uid) ->
        {:ok, {:account, uid}}

      {_, gid} when is_binary(gid) and gid != "" ->
        case Autogenesis.Participants.get(socket.assigns.build_id, gid) do
          %{name: name} when is_binary(name) and name != "" -> {:ok, {:participant, gid}}
          _ -> {:error, :name_required}
        end

      _ ->
        {:error, :no_identity}
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: {:ok, id}

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> {:error, :bad_id}
    end
  end

  defp parse_id(_), do: {:error, :bad_id}

  defp forbidden(socket),
    do:
      {:reply,
       {:error, %{"code" => "forbidden", "message" => "Join this event to use the chat."}},
       socket}
end
