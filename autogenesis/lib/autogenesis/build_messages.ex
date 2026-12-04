defmodule Autogenesis.BuildMessages do
  @moduledoc """
  Community chat for shared builds: person-to-person messages between
  the humans collaborating on or viewing a build. Distinct from the runtime LLM
  assistant (which is read-only, private, and AI). These messages are real,
  persisted, multi-user, and broadcast live to everyone joined to the build.

  Anyone who may JOIN the build channel may READ (owner, collaborators,
  account holders on public builds, and — post-pivot — link guests, who are
  the majority audience of an event); POSTING needs an identity: an account,
  or a participant who gave a name. Authorization is enforced at the channel
  (join boundary + `send_message`), so this context trusts the caller.

  History is paginated newest-first with a `before_id` cursor, mirroring the
  notification list pattern already in the codebase.
  """

  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.BuildMessages.Message

  @default_limit 30
  @max_limit 100
  @max_body_len 2_000

  # ==========================================================================
  # WRITE
  # ==========================================================================

  @doc """
  Insert a chat message. Returns {:ok, message} | {:error, reason}.
  Body is trimmed and length-capped; empty bodies are rejected.
  """
  def create(build_id, user_id, body)
      when is_integer(build_id) and is_integer(user_id) and is_binary(body) do
    insert(build_id, %{user_id: user_id}, body)
  end

  # EVENTS PIVOT (guests have a voice): a NAMED participant posts under the
  # participant token and the name they gave. The channel resolves the
  # name; this context only requires that there is one.
  def create(build_id, {:participant, token, name}, body)
      when is_integer(build_id) and is_binary(token) and is_binary(name) and is_binary(body) do
    insert(build_id, %{actor_token: token, actor_name: String.trim(name)}, body)
  end

  def create(_, _, _), do: {:error, :invalid}

  @mimi_token "mimi"

  @doc "The reserved sender key Mimi's own posts carry."
  def mimi_token, do: @mimi_token

  @doc """
  CARE-PLAN §3d — Mimi speaks in the group chat in its OWN name (a weather
  heads-up the host handed to it). Stored as a participant-shaped message
  under the reserved token, broadcast like any post, and the audience's
  home badges bump like a guest spoke. Never in the host's voice.
  """
  def post_as_mimi(build_id, body, opts \\ [])

  def post_as_mimi(build_id, body, opts) when is_integer(build_id) and is_binary(body) do
    attrs = %{
      actor_token: @mimi_token,
      actor_name: "Mimi",
      # ALERTS-PLAN §2: nil kind = a sentence a host approved and asked Mimi
      # to post, which is every caller that predates the room.
      kind: opts[:kind],
      # WHO IS MIMI (Autogenesis.MimiIntro): the first Mimi post in this
      # event's chat carries the introduction as `meta["intro"]`, drawn under
      # the notice. Only for a post that will be made – an empty body never
      # reaches here with a line it would spend.
      meta:
        if(String.trim(body) == "",
          do: opts[:meta] || %{},
          else: Autogenesis.MimiIntro.chat_meta(build_id, opts[:meta] || %{})
        )
    }

    with {:ok, message} <- insert(build_id, attrs, body) do
      payload = payload(message)

      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:new_message, payload})

      build_id
      |> Autogenesis.Sandbox.audience_user_ids()
      |> Enum.each(&Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{&1}", {:build_message_unread, build_id}))

      # ONE DELIVERY RULE (owner, Sep 19 2026): everything Mimi says reaches
      # people the way a reminder does – a push for anyone with the app, an
      # email for anyone without, and the chat itself in-app. `ChatDelivery`
      # was written for exactly this (its REACH note) and nothing called it
      # from here: a guest's typed message reached devices, while "The date
      # is set", "One spot left" and "Round 3 is open" reached only whoever
      # had the event open. This is the one door every Mimi post leaves by
      # (Room, Care, Manager), so no poster can forget it. Backgrounded like
      # the guest path in `BuildChannel.Inputs`: a push is an HTTP call per
      # device and the caller is often a channel reply.
      deliver_in_background(build_id, message)

      {:ok, message}
    end
  end

  def post_as_mimi(_, _, _), do: {:error, :invalid}

  defp deliver_in_background(build_id, message) do
    Task.start(fn -> Autogenesis.ChatDelivery.posted(build_id, message) end)
    :ok
  end

  @doc """
  THE ONE PAYLOAD SHAPE for a message Mimi posted.

  It exists because there were two: this module built the map it broadcast by
  hand, and the channel's own serializer fell through to the participant
  clause, so the very same message arrived live as Mimi and came back on the
  next load as a guest called Mimi. Both paths read this now.
  """
  def payload(%Message{} = message) do
    %{
      id: message.id,
      body: message.body,
      inserted_at: wire_time(message.inserted_at),
      user_id: nil,
      sender_key: @mimi_token,
      kind: message.kind,
      meta: message.meta || %{},
      edited_at: wire_time(Map.get(message, :edited_at)),
      sender: %{
        id: nil,
        guest: true,
        mimi: true,
        username: "Mimi",
        signature_name: "Mimi",
        signature_font: nil
      }
    }
  end

  @doc """
  A message's time as the wire carries it: ISO 8601, MARKED UTC.

  The column is a naive timestamp, and a naive one serialises with no zone
  – "2026-09-23T04:26:00" – which every client reads as ITS OWN local time.
  The walk of Sep 22 caught a guest in Chicago shown 4:26 AM tomorrow for a
  message sent at 11:26 PM. Every payload of a message goes through here.
  """
  def wire_time(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()
  def wire_time(%DateTime{} = at), do: DateTime.to_iso8601(at)
  def wire_time(other), do: other

  defp insert(build_id, sender, body) do
    trimmed = body |> String.trim() |> String.slice(0, @max_body_len)

    if trimmed == "" do
      {:error, :empty}
    else
      %Message{}
      |> Message.changeset(Map.merge(sender, %{build_id: build_id, body: trimmed}))
      |> Repo.insert()
    end
  end

  # ==========================================================================
  # DELETE (soft) — the sender takes it back, or a host removes it
  # ==========================================================================

  @doc """
  Soft-delete a message. `actor` is `{:host, member_key}` for the owner or a
  co-host (the channel decides that, as it decides every host gate) or
  `{:member, member_key}` for anyone else.

    * a host may remove ANY message on their event — a guest's, another
      host's, and Mimi's or the room's own posts;
    * anyone else only their own: the account id (as a string) or the
      participant token the message was sent under. Nobody but a host can
      remove a Mimi post, because no member key is the reserved "mimi".

  Soft so a report keeps its evidence (see the migration). Returns
  `{:ok, message}` | `{:error, :not_found}` (no such live message on this
  build — including one already deleted) | `{:error, :forbidden}`.

  THE ROOM'S LEDGER IS UNTOUCHED ON PURPOSE. `room_said?/2` and
  `room_count_since/2` still count a removed room post: a host who took a
  line down does not want the room to say it again the next time the sweep
  looks, and a removed post was still spoken that day.
  """
  def delete(build_id, message_id, {role, key} = _actor)
      when is_integer(build_id) and is_integer(message_id) and role in [:host, :member] and
             is_binary(key) and key != "" do
    case get_live(build_id, message_id) do
      nil ->
        {:error, :not_found}

      %Message{} = message ->
        if role == :host or (Message.sender_key(message) == key and key != @mimi_token) do
          now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

          message
          |> Ecto.Changeset.change(deleted_at: now, deleted_by: key)
          |> Repo.update()
        else
          {:error, :forbidden}
        end
    end
  end

  def delete(_, _, _), do: {:error, :not_found}

  # ==========================================================================
  # EDIT — the sender corrects their own words
  # ==========================================================================

  @doc """
  The SENDER corrects a message they sent. `key` is their roster member key
  (account id string or participant token), exactly as `delete/3` reads it.

    * only the sender – a host may remove anyone's words, never rewrite them;
    * never a Mimi or room post (a `kind` is set): those are the platform's
      sentences, and a host who wants one different removes it;
    * nothing is sent again – the push went out once, the chat shows the new
      words with "edited" (`edited_at`). A report keeps the words as they were
      reported (`content_reports.excerpt`), so an edit erases no evidence.

  Returns `{:ok, message}` | `{:error, :not_found}` | `{:error, :forbidden}` |
  `{:error, :empty}` | `{:error, :unchanged}`.
  """
  def edit(build_id, message_id, key, body)
      when is_integer(build_id) and is_integer(message_id) and is_binary(key) and key != "" and
             is_binary(body) do
    text = body |> String.trim() |> String.slice(0, 2_000)

    case get_live(build_id, message_id) do
      nil ->
        {:error, :not_found}

      %Message{} = message ->
        cond do
          Message.sender_key(message) != key or key == @mimi_token or not is_nil(message.kind) ->
            {:error, :forbidden}

          text == "" ->
            {:error, :empty}

          text == message.body ->
            {:error, :unchanged}

          true ->
            now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

            message
            |> Ecto.Changeset.change(body: text, edited_at: now)
            |> Repo.update()
        end
    end
  end

  def edit(_, _, _, _), do: {:error, :not_found}

  # ==========================================================================
  # HOLD — out of the chat until someone puts it back (SCREENING)
  # ==========================================================================

  @doc """
  Take a message out of the chat without deleting it: Mimi said it is not okay
  and the host handed her the call (`Autogenesis.Screening`), or a host kept a
  flag. Nobody sees it in the chat any more, its sender included; the row,
  the words and any report of it stay. `by` is "mimi" or the host's member
  key. Idempotent.

  Returns `{:ok, message}` | `{:error, :not_found}`.
  """
  def hold(build_id, message_id, by) when is_integer(build_id) and is_integer(message_id) and is_binary(by) do
    case get_live(build_id, message_id) do
      nil ->
        {:error, :not_found}

      %Message{held_at: at} = message when not is_nil(at) ->
        {:ok, message}

      %Message{} = message ->
        now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

        message
        |> Ecto.Changeset.change(held_at: now, held_by: by)
        |> Repo.update()
    end
  end

  def hold(_, _, _), do: {:error, :not_found}

  @doc "Put a held message back in the chat. `{:ok, message}` | `{:error, :not_found}`."
  def release(build_id, message_id) when is_integer(build_id) and is_integer(message_id) do
    case get_live(build_id, message_id) do
      nil ->
        {:error, :not_found}

      %Message{} = message ->
        message
        |> Ecto.Changeset.change(held_at: nil, held_by: nil)
        |> Repo.update()
    end
  end

  def release(_, _), do: {:error, :not_found}

  @doc "A message on this build that has not been deleted, or nil."
  def get_live(build_id, message_id) when is_integer(build_id) and is_integer(message_id) do
    Repo.one(from(m in Message, where: m.id == ^message_id and m.build_id == ^build_id and is_nil(m.deleted_at)))
  end

  def get_live(_, _), do: nil

  # ==========================================================================
  # READ (paginated history, newest-first)
  # ==========================================================================

  @doc """
  List messages for a build, newest-first. Options:
    :limit      — page size (default 30, max 100)
    :before_id  — return messages with id < before_id (cursor for older pages)
    :viewer     — `{:account, user_id}` | `{:participant, token}`: also leave
                  out every message THIS viewer reported (a report hides the
                  message for its reporter at once; the report row is the hide)

  Deleted messages are never listed. Returns %{messages: [...], has_more:
  bool}. The list is newest-first; the client reverses for display and uses
  the smallest id as the next before_id.
  """
  def list(build_id, opts \\ []) when is_integer(build_id) do
    limit =
      (opts[:limit] || @default_limit)
      |> min(@max_limit)
      |> max(1)

    before_id = opts[:before_id]

    query =
      from(m in Message,
        where: m.build_id == ^build_id and is_nil(m.deleted_at),
        order_by: [desc: m.id],
        limit: ^(limit + 1)
      )

    query =
      if is_integer(before_id) do
        from(m in query, where: m.id < ^before_id)
      else
        query
      end

    # Filter both directions of a block before the page boundary. A full
    # page of blocked senders must not hide the next visible room message.
    query =
      case opts[:viewer] do
        {:account, user} ->
          blocked = Autogenesis.Social.blocked_either_way_ids(user)
          from(m in query, where: is_nil(m.user_id) or m.user_id not in ^blocked)
        _ -> query
      end

    query = query |> hide_reported(opts[:viewer]) |> hide_held(opts[:viewer])

    rows = Repo.all(query)
    has_more = length(rows) > limit
    messages = Enum.take(rows, limit)

    %{messages: messages, has_more: has_more}
  end

  # The reporter's own hide, read off their report rows (see
  # `Moderation.reported_ids_query/2` for why its NULL filter matters here).
  defp hide_reported(query, viewer) do
    case Autogenesis.Moderation.reported_ids_query(Autogenesis.Moderation.chat_kind(), viewer) do
      nil -> query
      ids -> from(m in query, where: m.id not in subquery(ids))
    end
  end

  # A HELD message (MODERATION) reaches nobody — its sender included, who is
  # told it wasn't shared (owner, Sep 18 2026: "as if it didn't exist"). The
  # hosts read it on the desk row, never in the chat.
  defp hide_held(query, _viewer), do: from(m in query, where: is_nil(m.held_at))

  @doc "Preload sender users for a list of messages in one query."
  def with_senders(messages) when is_list(messages) do
    Repo.preload(messages, :user)
  end

  # ==========================================================================
  # THE ROOM'S OWN MEMORY (ALERTS-PLAN §2)
  # ==========================================================================
  #
  # `Autogenesis.Room` needs two facts before it speaks: has this exact thing
  # already been announced, and has the room said too much today. Both are
  # questions about what is IN the room, so both are answered by the room
  # rather than by a Store row keeping a parallel count — which is the fifth
  # once-only mechanism this codebase would then own, and the four it already
  # has are on record as drifting.
  #
  # NEITHER READ FILTERS `deleted_at`, and that is the decision, not an
  # oversight: a room post a host removed was still said. Counting it keeps
  # the room from re-announcing the very line the host took down, and keeps
  # the daily cap honest about what guests were already shown that day.

  @room_prefix "room:"

  @doc "The `kind` column value for a platform fact of this kind."
  def room_kind(kind) when is_binary(kind), do: @room_prefix <> kind

  @doc """
  Has the room already announced this exact thing?

  The marker is the fact's identity, not its wording — "rsvp:going:10" is the
  tenth yes whatever sentence carried it, so re-wording a line later can never
  re-announce something a guest has already read.
  """
  def room_said?(build_id, marker) when is_integer(build_id) and is_binary(marker) do
    Repo.exists?(
      from(m in Message,
        where:
          m.build_id == ^build_id and like(m.kind, ^(@room_prefix <> "%")) and
            fragment("? ->> ? = ?", m.meta, "marker", ^marker)
      )
    )
  end

  def room_said?(_, _), do: false

  @doc "How many platform facts the room has posted since `at`. The daily cap reads this."
  def room_count_since(build_id, %DateTime{} = at) when is_integer(build_id) do
    Repo.aggregate(
      from(m in Message,
        where:
          m.build_id == ^build_id and like(m.kind, ^(@room_prefix <> "%")) and
            m.inserted_at >= ^DateTime.to_naive(at)
      ),
      :count
    )
  end

  def room_count_since(_, _), do: 0
end
