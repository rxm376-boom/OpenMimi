defmodule Autogenesis.Messaging do
  @moduledoc """
  1:1 private messages between connected (community) users.

  A conversation is implicit: the set of `direct_messages` rows whose
  (sender, recipient) pair matches in either direction. Sends are gated to
  accepted community connections and broadcast to both users' DM topics so open
  clients update live.
  """

  import Ecto.Query, warn: false

  alias Autogenesis.Repo
  alias Autogenesis.Social
  alias Autogenesis.Messaging.DirectMessage

  @doc """
  Send a message from `from_id` to `to_id`. Both must be connected community
  members. Returns {:ok, map} and broadcasts {:new_dm, map} to both users.
  """
  def send_message(from_id, to_id, body)
      when is_integer(from_id) and is_integer(to_id) and is_binary(body) do
    cond do
      from_id == to_id ->
        {:error, "You can't message yourself."}

      not can_message?(from_id, to_id) ->
        {:error, "You can only message people in your community."}

      true ->
        %DirectMessage{}
        |> DirectMessage.changeset(%{
          "sender_id" => from_id,
          "recipient_id" => to_id,
          "body" => body
        })
        |> Repo.insert()
        |> case do
          {:ok, msg} ->
            payload = to_map(msg)
            Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_dm_#{to_id}", {:new_dm, payload})
            Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_dm_#{from_id}", {:new_dm, payload})
            reach(from_id, to_id, msg.body)
            {:ok, payload}

          {:error, changeset} ->
            {:error, changeset_message(changeset)}
        end
    end
  end

  def send_message(_, _, _), do: {:error, "Invalid message."}

  @doc """
  THE ONE RULE a direct message is sent by: two different accounts with an
  accepted community connection. `send_message/3` refuses on it, and the
  person card's Message button exists on it (`PersonCard.can_message?/2`), so
  the button can never offer a message this function would refuse. Anything
  that is not two account ids – a link guest's token, nil – is false.
  """
  def can_message?(from_id, to_id)
      when is_integer(from_id) and is_integer(to_id) and from_id != to_id do
    Social.connected?(from_id, to_id)
  end

  def can_message?(_from_id, _to_id), do: false

  @doc """
  Messages between two users, oldest first. `limit` caps the page.

  `user_a` is the VIEWER: a message they reported is left out for them (the
  report row is the hide, as in the event chat), and a deleted message is
  left out for both.
  """
  def list_thread(user_a, user_b, opts \\ []) do
    limit = Keyword.get(opts, :limit, 200)

    query =
      from(m in DirectMessage,
        where:
          ((m.sender_id == ^user_a and m.recipient_id == ^user_b) or
             (m.sender_id == ^user_b and m.recipient_id == ^user_a)) and is_nil(m.deleted_at),
        order_by: [asc: m.inserted_at, asc: m.id],
        limit: ^limit
      )

    query =
      case Autogenesis.Moderation.reported_ids_query(Autogenesis.Moderation.dm_kind(), {:account, user_a}) do
        nil -> query
        ids -> from(m in query, where: m.id not in subquery(ids))
      end

    query
    |> Repo.all()
    |> Enum.map(&to_map/1)
  end

  @doc """
  The SENDER takes a direct message back. Soft (a report about it keeps its
  evidence), and both people's open threads lose it through `{:dm_deleted,
  id}`. Only the sender: a recipient who does not want to read something
  reports it, which hides it for them.

  Returns `{:ok, id}` | `{:error, :not_found}`.
  """
  def delete_own(user_id, message_id) when is_integer(user_id) and is_integer(message_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    case Repo.get(DirectMessage, message_id) do
      %DirectMessage{sender_id: ^user_id, deleted_at: nil} = m ->
        {:ok, _} = m |> Ecto.Changeset.change(deleted_at: now) |> Repo.update()
        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_dm_#{m.recipient_id}", {:dm_deleted, m.id})
        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_dm_#{m.sender_id}", {:dm_deleted, m.id})
        {:ok, m.id}

      _ ->
        {:error, :not_found}
    end
  end

  def delete_own(_, _), do: {:error, :not_found}

  @doc """
  The SENDER corrects a direct message. Nothing is sent again: both people's
  open threads get the new words and an "edited" note through `{:dm_edited,
  map}`. A report keeps the words as reported (`content_reports.excerpt`).

  Returns `{:ok, map}` | `{:error, :not_found}` | `{:error, :empty}` |
  `{:error, :unchanged}`.
  """
  def edit_own(user_id, message_id, body)
      when is_integer(user_id) and is_integer(message_id) and is_binary(body) do
    text = String.trim(body)

    case Repo.get(DirectMessage, message_id) do
      %DirectMessage{sender_id: ^user_id, deleted_at: nil} = m ->
        cond do
          text == "" ->
            {:error, :empty}

          text == m.body ->
            {:error, :unchanged}

          true ->
            now = DateTime.utc_now() |> DateTime.truncate(:second)

            {:ok, updated} =
              m
              |> Ecto.Changeset.change(body: String.slice(text, 0, 4_000), edited_at: now)
              |> Repo.update()

            map = to_map(updated)
            Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_dm_#{m.recipient_id}", {:dm_edited, map})
            Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_dm_#{m.sender_id}", {:dm_edited, map})
            {:ok, map}
        end

      _ ->
        {:error, :not_found}
    end
  end

  def edit_own(_, _, _), do: {:error, :not_found}

  @doc """
  The RECIPIENT reports a direct message: platform queue only (a DM has no
  hosts), hidden from them at once. Idempotent per reporter.
  Returns `{:ok, id}` | `{:error, :not_found | :invalid_reason | :failed}`.
  """
  def report(user_id, message_id, reason) when is_integer(user_id) and is_integer(message_id) do
    with %DirectMessage{} = m <- Repo.get(DirectMessage, message_id),
         {:ok, _report, _fresh} <- Autogenesis.Moderation.report_direct_message(m, user_id, reason) do
      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_dm_#{user_id}", {:dm_deleted, m.id})
      {:ok, m.id}
    else
      nil -> {:error, :not_found}
      {:error, _} = e -> e
    end
  end

  def report(_, _, _), do: {:error, :not_found}

  @doc "Mark every message FROM `other_id` TO `reader_id` as read."
  def mark_read(reader_id, other_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {count, _} =
      from(m in DirectMessage,
        where: m.recipient_id == ^reader_id and m.sender_id == ^other_id and is_nil(m.read_at)
      )
      |> Repo.update_all(set: [read_at: now])

    {:ok, count}
  end

  @doc "Total unread messages for a user, across all threads. A deleted message is not waiting."
  def unread_count(user_id) do
    from(m in DirectMessage, where: m.recipient_id == ^user_id and is_nil(m.read_at) and is_nil(m.deleted_at))
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Unread DM summary for a user: a total plus a per-sender map. Lets clients show
  a community badge and per-person badges even for messages received while the
  app was closed. Shape: %{"total" => n, "by_user" => %{"<sender_id>" => count}}.
  """
  def unread_summary(user_id) do
    rows =
      from(m in DirectMessage,
        where: m.recipient_id == ^user_id and is_nil(m.read_at) and is_nil(m.deleted_at),
        group_by: m.sender_id,
        select: {m.sender_id, count(m.id)}
      )
      |> Repo.all()

    by_user = Map.new(rows, fn {sid, c} -> {Integer.to_string(sid), c} end)
    total = Enum.reduce(rows, 0, fn {_sid, c}, acc -> acc + c end)
    %{"total" => total, "by_user" => by_user}
  end

  # REACH (Sep 2026): a direct message reached only an open socket — no push,
  # no email — so anyone not staring at the app never knew it arrived. Now a
  # push titled with the sender, collapsed per conversation so a burst is one
  # lock-screen line, and an email instead when there is no app — held per
  # conversation so a back-and-forth is not an inbox full. In the background:
  # a slow mailer must never hold up the send.
  defp reach(from_id, to_id, body) do
    Task.start(fn ->
      name =
        case Autogenesis.Repo.get(Autogenesis.Accounts.User, from_id) do
          %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
          _ -> "Someone"
        end

      text = body |> String.replace(~r/\s+/, " ") |> String.trim() |> String.slice(0, 140)

      Autogenesis.Notifications.reach_out(to_id, %{
        # Direct messages have their own switch; "messages" is group chat, and a
        # person who had muted it keeps DMs muted too (Accounts inherits it).
        category: "direct_messages",
        title: name,
        body: text,
        subject: "#{name} sent you a message",
        tag: "dm-#{from_id}",
        data: %{"kind" => "dm", "from_id" => to_string(from_id)},
        # PERSON-MUTE: the thread fills in; nothing pushes.
        from_user_id: from_id,
        throttle: {:dm_email, to_id, from_id}
      })
    end)
  end

  defp to_map(%DirectMessage{} = m) do
    %{
      "id" => m.id,
      "sender_id" => m.sender_id,
      "recipient_id" => m.recipient_id,
      "body" => m.body,
      "read" => not is_nil(m.read_at),
      "inserted_at" => m.inserted_at && DateTime.to_iso8601(m.inserted_at),
      "edited_at" => m.edited_at && DateTime.to_iso8601(m.edited_at)
    }
  end

  defp changeset_message(changeset) do
    Enum.map_join(changeset.errors, " ", fn {field, {msg, _}} -> "#{field} #{msg}" end)
  end
end
