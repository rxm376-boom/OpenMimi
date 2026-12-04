defmodule Autogenesis.HostChat do
  @moduledoc """
  THE CO-HOSTS CHAT (owner, Sep 25 2026) – a room for the event's HOSTING
  TEAM, beside the event's group chat.

  WHO. The owner and the co-hosts (`Sandbox.cohost_user_ids/1`) – accounts,
  every one. The room exists once the team is at least two people, the owner
  included (owner, Sep 25: "at least two people, including owner"); below
  that there is nobody to talk to. Membership is read LIVE on every read and
  write, so a co-host who is demoted or removed loses the room at once, and a
  team that shrinks back to one keeps its history for when it grows again.

  PRIVATE BY CONSTRUCTION. Its own tables (see the migration's note): nothing
  that reads the event chat – Mimi's screening and answers, her room posts,
  the desk, Run it again, the guests' unread counts – ever sees a word of it.
  Its delivery is its own too: never the event-wide broadcast a group-chat
  message rides, only the team's open sockets (`{:host_chat, …}`, filtered
  per socket against the team named in the message) and a push to the other
  hosts, under the same mute, "Messages off" and quiet hours as the chat.

  WHAT IT DELIBERATELY IS NOT. No Mimi in it (her host-facing voice is the
  desk), no screening, no "To" picker, no replies-off switch, no reports –
  hosts are peers here, and each edits or deletes only their own words.
  """

  import Ecto.Query

  require Logger

  alias Autogenesis.{Repo, Sandbox}

  defmodule Message do
    @moduledoc false
    use Ecto.Schema
    import Ecto.Changeset

    schema "host_chat_messages" do
      field :build_id, :id
      belongs_to :user, Autogenesis.Accounts.User
      field :body, :string
      field :edited_at, :naive_datetime
      field :deleted_at, :naive_datetime

      timestamps(updated_at: false)
    end

    def changeset(message, attrs) do
      message
      |> cast(attrs, [:build_id, :user_id, :body])
      |> validate_required([:build_id, :user_id, :body])
      |> validate_length(:body, min: 1, max: 2_000)
    end
  end

  defmodule Read do
    @moduledoc false
    use Ecto.Schema

    schema "host_chat_reads" do
      field :user_id, :id
      field :build_id, :id
      field :last_read_id, :integer, default: 0
    end
  end

  @max_body 2_000
  @history 200

  # ── who ──────────────────────────────────────────────────────────────────

  @doc "The hosting team's account ids: the owner first, then the co-hosts."
  def team_ids(%{id: id, owner_id: owner}) when is_integer(id) do
    [owner | Sandbox.cohost_user_ids(id)]
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  def team_ids(_), do: []

  @doc "Is the room there at all – a team of at least two, the owner included?"
  def open?(build), do: length(team_ids(build)) >= 2

  @doc "May this account read and write the room now?"
  def member?(build, user_id) when is_integer(user_id) do
    team = team_ids(build)
    length(team) >= 2 and user_id in team
  end

  def member?(_, _), do: false

  # ── the room ─────────────────────────────────────────────────────────────

  @doc """
  Post to the room. `{:ok, payload, team}` – the team is who hears it, read
  in the same breath as the gate – or `{:error, :forbidden | :empty |
  :too_long}`.
  """
  def post(build, user_id, body) do
    body = String.trim(to_string(body || ""))
    team = team_ids(build)

    cond do
      not (is_integer(user_id) and length(team) >= 2 and user_id in team) -> {:error, :forbidden}
      body == "" -> {:error, :empty}
      String.length(body) > @max_body -> {:error, :too_long}
      true ->
        case %Message{} |> Message.changeset(%{build_id: build.id, user_id: user_id, body: body}) |> Repo.insert() do
          {:ok, m} -> {:ok, m |> Repo.preload(:user) |> payload(), team}
          {:error, _} -> {:error, :invalid}
        end
    end
  end

  @doc "The room's last #{@history} messages, oldest first, for a member; [] otherwise."
  def list(build, user_id) do
    if member?(build, user_id) do
      from(m in Message,
        where: m.build_id == ^build.id and is_nil(m.deleted_at),
        order_by: [desc: m.id],
        limit: @history,
        preload: [:user]
      )
      |> Repo.all()
      |> Enum.reverse()
      |> Enum.map(&payload/1)
    else
      []
    end
  end

  @doc "Correct one of your OWN messages. `{:ok, payload, team}` or `{:error, reason}`."
  def edit(build, user_id, id, body) do
    body = String.trim(to_string(body || ""))

    with true <- member?(build, user_id) || {:error, :forbidden},
         true <- body != "" || {:error, :empty},
         true <- String.length(body) <= @max_body || {:error, :too_long},
         %Message{user_id: ^user_id, deleted_at: nil} = m <- own(build, id) || {:error, :not_found} do
      m
      |> Ecto.Changeset.change(body: body, edited_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second))
      |> Repo.update()
      |> case do
        {:ok, m} -> {:ok, m |> Repo.preload(:user) |> payload(), team_ids(build)}
        {:error, _} -> {:error, :invalid}
      end
    else
      {:error, _} = e -> e
      _ -> {:error, :not_found}
    end
  end

  @doc "Take back one of your OWN messages. `{:ok, id, team}` or `{:error, reason}`."
  def delete(build, user_id, id) do
    with true <- member?(build, user_id) || {:error, :forbidden},
         %Message{user_id: ^user_id, deleted_at: nil} = m <- own(build, id) || {:error, :not_found},
         {:ok, _} <-
           m |> Ecto.Changeset.change(deleted_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)) |> Repo.update() do
      {:ok, m.id, team_ids(build)}
    else
      {:error, _} = e -> e
      _ -> {:error, :not_found}
    end
  end

  defp own(build, id) do
    case normalize_id(id) do
      nil -> nil
      id -> Repo.get_by(Message, id: id, build_id: build.id)
    end
  end

  defp normalize_id(id) when is_integer(id), do: id

  defp normalize_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp normalize_id(_), do: nil

  @doc "What a message looks like on the wire."
  def payload(%Message{} = m) do
    %{
      "id" => m.id,
      "body" => m.body,
      "user_id" => m.user_id,
      "name" => sender_name(m.user),
      "at" => Autogenesis.BuildMessages.wire_time(m.inserted_at),
      "edited_at" => Autogenesis.BuildMessages.wire_time(m.edited_at)
    }
  end

  defp sender_name(%Autogenesis.Accounts.User{} = u), do: Autogenesis.Accounts.User.signature_name(u)
  defp sender_name(_), do: "A former host"

  # ── read state ──────────────────────────────────────────────────────────

  @doc "Read up to the newest message, on every device this person has."
  def mark_read(build, user_id) do
    if member?(build, user_id) do
      max_id = from(m in Message, where: m.build_id == ^build.id, select: max(m.id)) |> Repo.one() || 0

      Repo.insert(%Read{user_id: user_id, build_id: build.id, last_read_id: max_id},
        on_conflict: [set: [last_read_id: max_id]],
        conflict_target: [:user_id, :build_id]
      )
    end

    :ok
  end

  @doc "Messages from the rest of the team this person has not read."
  def unread(build, user_id) when is_integer(user_id) do
    last =
      from(r in Read, where: r.user_id == ^user_id and r.build_id == ^build.id, select: r.last_read_id)
      |> Repo.one() || 0

    from(m in Message,
      where: m.build_id == ^build.id and m.id > ^last and is_nil(m.deleted_at) and m.user_id != ^user_id,
      select: count(m.id)
    )
    |> Repo.one() || 0
  end

  def unread(_, _), do: 0

  @doc """
  The room as one viewer sees it, for the join payload and every team change:
  `%{"open" => true, "unread" => n, "team" => size}` for a member, nil for
  everyone else – a guest's payload never says the room exists.
  """
  def summary(build, user_id) do
    if member?(build, user_id) do
      %{"open" => true, "unread" => unread(build, user_id), "team" => length(team_ids(build))}
    end
  rescue
    _ -> nil
  end

  # ── delivery ────────────────────────────────────────────────────────────

  @doc """
  The rest of the team hears a new message: a push to each host who is not
  the sender, has not muted the event, has not turned Messages off and is not
  in quiet hours. Collapsed per event like the chat's own push.
  """
  def deliver(build, payload, team, sender_id) do
    muted = Autogenesis.EventMutes.keys(build.id)
    title = "#{event_title(build)} · Co-hosts"
    line = "#{payload["name"]}: #{String.slice(payload["body"] || "", 0, 140)}"

    for uid <- team,
        uid != sender_id,
        not MapSet.member?(muted, to_string(uid)),
        Autogenesis.ChatDelivery.push_allowed?(uid) do
      Autogenesis.Push.notify(uid, title, line,
        tag: "host-chat-#{build.id}",
        data: %{"kind" => "host_chat", "build_id" => to_string(build.id)}
      )
    end

    :ok
  rescue
    e ->
      Logger.warning("HostChat: delivery failed for build #{build.id}: #{Exception.message(e)}")
      :ok
  end

  defp event_title(build) do
    case Map.get(build, :title) do
      t when is_binary(t) and t != "" -> t
      _ -> "Your event"
    end
  end
end
