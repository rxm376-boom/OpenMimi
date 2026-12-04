defmodule Autogenesis.HostMessages do
  @moduledoc """
  UX-AUDIT-2 M5 — A GUEST'S PRIVATE LINE TO THE HOST.

  The going step asks "Anything else the host should know?", and a guest wrote
  "I'm allergic to shellfish – is the paella safe?". Nobody was told: the note
  was not in the "answers coming in" message, not a desk row, not in the bell;
  it sat in one truncated line on the host's list until somebody happened to
  read it. The guest's only other voice was the public chat, and direct
  messages are for mutual community members. "Can I bring my kid?", "is there
  a step at the door?", "running late" – the ordinary private questions of
  hosting – had nowhere to go.

  ONE DOOR, EVENT-SCOPED. A thread per guest per event, between that guest and
  the event's hosts:

    * IN – "Message the host" on the RSVP card, the RSVP note when it says
      something, a reply to an event email (`EmailReplies`), and a reply to a
      one-way message from Alerts (`ask_about/4`) all land here as the
      guest's words. Each one pushes the hosts at once and opens in Messages,
      under Guests (`threads/1`).
    * OUT – the host's answer, in the host's own words and nobody else's
      (a guest never gets an interlocutor). It reaches the guest in the app
      (and by push) when they have an account, by email when they left one
      (Reply-To set, so their answer comes back into the same thread), and on
      the event page's own thread in every case.

  This is not a DM and does not touch the DM rule: it exists only inside one
  event, only between a guest and that event's hosts.

  ONLY A GUEST STARTS ONE (owner, Sep 25 2026 – MESSAGES-PLAN). A host could
  write first to anybody on the list (UX-AUDIT-5 M4, "Message privately" on a
  guest's row and card). That is messaging people by name, and "that's how we
  keep this an events platform and not a CRM": a host reaches people by
  audience, from the one composer, and private talk between two people who
  know each other is the community's DM. So `reply/5` answers a thread the
  guest opened and refuses anything else. Rows a host started before this
  (`source` "start") still read; nothing writes one now.

  NO DESK ROW. A guest writing reaches the hosts through the push and the
  Guests tab in Messages; a desk row as well was the same news twice (owner,
  Sep 25 2026). `open/2` still feeds the brief, because Mimi reads it to
  answer from the host's saved answers.

  MIMI ANSWERS ONLY WHEN THE HOST SAID SHE MAY (the "questions" job on Handle
  it). Then a question one of the host's SAVED answers answers gets those
  words, verbatim and in the host's name (`answer_saved/3` – every word was
  the host's, the model only picked which); a question none answers is pushed
  to the hosts as usual, and it is only then that they hear about it. With the
  job off there is no pick and no model call at all – a suggested answer the
  host did not ask for cannot match their tone and costs a call.
  """

  import Ecto.Query

  require Logger

  alias Autogenesis.{Repo, Sandbox}

  defmodule Message do
    @moduledoc false
    use Ecto.Schema
    import Ecto.Changeset

    schema "host_messages" do
      field :build_id, :id
      field :member_key, :string
      field :name, :string
      field :direction, :string
      field :source, :string, default: "ask"
      field :body, :string
      field :author_id, :id
      field :answered_at, :utc_datetime
      field :read_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    # "start" is a host's opening message from before only a guest could start
    # one (UX-AUDIT-5 M4, retired Sep 25 2026) – kept so those rows still read.
    # "broadcast" is the one-way message a guest answered from Alerts, copied
    # in so the hosts read the reply against it; "alert_reply" is that answer;
    # "saved_answer" is Mimi answering with one of the host's saved answers.
    @sources ~w(ask rsvp_note email_reply alert_reply reply start broadcast saved_answer)

    def changeset(msg, attrs) do
      msg
      |> cast(attrs, [:build_id, :member_key, :name, :direction, :source, :body, :author_id])
      |> validate_required([:build_id, :member_key, :direction, :body])
      |> validate_inclusion(:direction, ~w(in out))
      |> validate_inclusion(:source, @sources)
      |> validate_length(:body, min: 1, max: 2_000)
    end
  end

  @max_body 2_000
  # A guest asking, per event: generous for a real conversation, a wall for a
  # loop.
  @asks_per_hour 12

  # ── in: the guest's words ────────────────────────────────────────────────

  @doc """
  A guest's words to the hosts. `source` is "ask" | "rsvp_note" |
  "email_reply" | "alert_reply". `{:ok, message}` | `{:error, message_text}`.
  """
  def ask(build, member_key, name, body, source \\ "ask")

  def ask(%Sandbox.Build{} = build, member_key, name, body, source)
      when is_binary(member_key) and member_key != "" and is_binary(body) do
    text = body |> String.trim() |> String.slice(0, @max_body)

    cond do
      text == "" ->
        {:error, "Write something first."}

      not Autogenesis.SpamGuard.allow?({:host_message, build.id, member_key}, [{@asks_per_hour, 3_600}]) ->
        {:error, "That's a lot of messages – give the host a moment to catch up."}

      true ->
        name = present(name) || name_for(build.id, member_key) || "A guest"

        %Message{}
        |> Message.changeset(%{
          build_id: build.id,
          member_key: member_key,
          name: name,
          direction: "in",
          source: source,
          body: text
        })
        |> Repo.insert()
        |> case do
          {:ok, msg} ->
            # Mimi may answer this from the host's saved answers: the hosts
            # hear about it only if she can't (`Workers.AnswerMatch`).
            if mimi_answers?(build),
              do: Autogenesis.Workers.AnswerMatch.enqueue(build.id, "private:#{msg.id}", text, %{"private_message_id" => msg.id}),
              else: notify_hosts(build, msg)

            broadcast(build.id, member_key)
            Autogenesis.Funnel.track("host_message_in", %{build_id: build.id, props: %{"source" => source}})
            {:ok, msg}

          {:error, _} ->
            {:error, "That didn't send – try again."}
        end
    end
  rescue
    e ->
      Logger.warning("HostMessages.ask failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "That didn't send – try again."}
  end

  def ask(_, _, _, _, _), do: {:error, "Join the event to message the host."}

  @doc """
  A guest's reply to a one-way message that reached them in Alerts. The
  message goes into their thread first – the words they actually got, read
  off their own copy of the send, never off anything the client says – so
  the hosts read the reply against it. Only an account holds an Alerts copy;
  anybody else answers by email (`EmailReplies`) or "Message the host".
  """
  def ask_about(%Sandbox.Build{} = build, member_key, body, broadcast_id)
      when is_binary(member_key) and is_binary(broadcast_id) and broadcast_id != "" do
    with {uid, ""} <- Integer.parse(member_key),
         %{} = copy <- own_copy(build.id, uid, broadcast_id) do
      unless Repo.exists?(
               from(m in Message,
                 where: m.build_id == ^build.id and m.member_key == ^member_key and m.source == "broadcast" and m.body == ^copy.body
               )
             ) do
        %Message{}
        |> Message.changeset(%{
          build_id: build.id,
          member_key: member_key,
          direction: "out",
          source: "broadcast",
          body: copy.body,
          author_id: copy.sender
        })
        |> Repo.insert()
      end

      ask(build, member_key, nil, body, "alert_reply")
    else
      _ -> ask(build, member_key, nil, body, "alert_reply")
    end
  rescue
    e ->
      Logger.warning("HostMessages.ask_about failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "That didn't send – try again."}
  end

  def ask_about(build, member_key, body, _), do: ask(build, member_key, nil, body, "alert_reply")

  defp own_copy(build_id, uid, broadcast_id) do
    alias Autogenesis.Notifications.Delivery

    case Repo.one(
           from(d in Delivery,
             where: d.build_id == ^build_id and d.user_id == ^uid and fragment("?->>'broadcast_id' = ?", d.data, ^broadcast_id),
             limit: 1
           )
         ) do
      %Delivery{message: text} when is_binary(text) and text != "" ->
        sender =
          Repo.one(
            from(e in Autogenesis.AutomationLog.Event,
              where: e.kind == "broadcast" and e.build_id == ^build_id and fragment("?->>'broadcast_id' = ?", e.detail, ^broadcast_id),
              select: e.user_id,
              limit: 1
            )
          )

        %{body: String.slice(text, 0, @max_body), sender: sender}

      _ ->
        nil
    end
  end

  # The hosts' push for one guest message. Opens the thread in Messages.
  defp notify_hosts(build, %Message{} = msg) do
    said = if String.length(msg.body) > 140, do: String.slice(msg.body, 0, 139) <> "…", else: msg.body

    lead =
      case msg.source do
        "rsvp_note" -> "#{msg.name} added a note for you"
        "alert_reply" -> "#{msg.name} replied to your message"
        _ -> "#{msg.name} asked you"
      end

    Autogenesis.HostNotify.hosts(build, "#{lead} about #{build.title || "your event"}: “#{said}”", %{
      "kind" => "host_message",
      "open" => "messages",
      "tab" => "guests",
      "member_key" => msg.member_key,
      "name" => msg.name
    })
  end

  @doc """
  `Workers.AnswerMatch` found no saved answer for a private question (or
  could not look): the hosts hear about it now, exactly as they would have
  with the job off.
  """
  def unanswered(build, msg_id) when is_integer(msg_id) do
    case Repo.get(Message, msg_id) do
      %Message{build_id: bid, direction: "in", answered_at: nil} = msg when bid == build.id -> notify_hosts(build, msg)
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  def unanswered(_, _), do: :ok

  defp mimi_answers?(build),
    do: Autogenesis.Manager.handed_over?(build, "questions") and Autogenesis.Answers.approved(build) != []

  # ── out: a host's answer ─────────────────────────────────────────────────

  @doc """
  A host's words to one guest, in the host's words, on a thread the guest
  started. There is no other kind: a host cannot open one (MESSAGES-PLAN).
  `entry` says which door the host used (telemetry). `{:ok, message}` |
  `{:error, text}`.
  """
  def reply(build, host_id, member_key, body, entry \\ "thread")

  def reply(%Sandbox.Build{} = build, host_id, member_key, body, entry)
      when is_binary(member_key) and is_binary(body) do
    text = body |> String.trim() |> String.slice(0, @max_body)

    cond do
      text == "" ->
        {:error, "Write your answer first."}

      not wrote_first?(build.id, member_key) ->
        Autogenesis.Funnel.track("host_thread_refused", %{
          user_id: if(is_integer(host_id), do: host_id),
          build_id: build.id,
          props: %{"reason" => "guest_first", "entry" => to_string(entry || "thread")}
        })

        {:error, "Only a guest can start a private message – you can answer once they write."}

      true ->
        {:ok, msg} = insert_out(build, member_key, text, host_id, "reply")
        deliver_out(build, host_id, member_key, text)
        after_answer(build, member_key)
        Autogenesis.Funnel.track("host_message_out", %{user_id: host_id, build_id: build.id, props: %{"entry" => to_string(entry || "thread")}})
        {:ok, msg}
    end
  rescue
    e ->
      Logger.warning("HostMessages.reply failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "That didn't send – try again."}
  end

  def reply(_, _, _, _, _), do: {:error, "That didn't send."}

  @doc """
  Mimi answers one private question with one of the host's SAVED answers –
  the host's words exactly, in the host's name, because they are the host's.
  Only while the questions job is Handle it, and only when nobody answered in
  the meantime. `:ok` | `:skip`.
  """
  def answer_saved(%Sandbox.Build{} = build, msg_id, text) when is_integer(msg_id) and is_binary(text) do
    with true <- Autogenesis.Manager.handed_over?(build, "questions"),
         %Message{build_id: bid, direction: "in", answered_at: nil, member_key: key} when bid == build.id <- Repo.get(Message, msg_id),
         words when words != "" <- String.trim(text) do
      {:ok, _} = insert_out(build, key, String.slice(words, 0, @max_body), nil, "saved_answer")
      deliver_out(build, nil, key, words)
      after_answer(build, key)
      Autogenesis.Funnel.track("answer_used", %{user_id: build.owner_id, build_id: build.id, props: %{"surface" => "private"}})
      :ok
    else
      _ -> :skip
    end
  rescue
    e ->
      Logger.warning("HostMessages.answer_saved failed for build #{build.id}: #{Exception.message(e)}")
      :skip
  end

  def answer_saved(_, _, _), do: :skip

  defp insert_out(build, member_key, text, author_id, source) do
    %Message{}
    |> Message.changeset(%{
      build_id: build.id,
      member_key: member_key,
      direction: "out",
      source: source,
      body: text,
      author_id: author_id
    })
    |> Repo.insert()
  end

  defp after_answer(build, member_key) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(m in Message,
      where: m.build_id == ^build.id and m.member_key == ^member_key and m.direction == "in" and is_nil(m.answered_at)
    )
    |> Repo.update_all(set: [answered_at: now])

    broadcast(build.id, member_key)
    # The guest's RSVP card says "The host answered you" – every open page
    # re-reads its own RSVP payload (each is per viewer, so nobody else's
    # card changes).
    AutogenesisWeb.BuildChannel.Components.broadcast_rsvp_changed(build.id)
  end

  defp wrote_first?(build_id, member_key) do
    Repo.exists?(from(m in Message, where: m.build_id == ^build_id and m.member_key == ^member_key and m.direction == "in"))
  end

  # An address that takes this event's ordinary email: present, not
  # unsubscribed, not bounced (UX-AUDIT-4 M2 – a bounced address is never
  # mailed again).
  defp emailable?(%{email: email, email_opt_out: false} = p) when is_binary(email) and email != "",
    do: not Autogenesis.Sandbox.Participant.bounced?(p)

  defp emailable?(_), do: false

  # ONE PATH OUT: an account through the ordinary notification pipeline
  # (in-app + push, email when there is no app), opening their thread in
  # Messages; a guest who left an address that takes this event's email by
  # email, with Reply-To so their answer comes back here; and everybody on the
  # event page's own thread. PERSON-MUTE: it is sent on the host's behalf, so a
  # guest who muted this host still gets it, silently.
  defp deliver_out(build, host_id, member_key, text) do
    host = host_name(build, host_id)
    title = build.title || "your event"
    said = if String.length(text) > 160, do: String.slice(text, 0, 159) <> "…", else: text

    case Integer.parse(member_key) do
      {uid, ""} ->
        Autogenesis.Notifications.deliver(
          %{id: nil, user_id: uid, build_id: build.id, channels: ["push"], display_text: title},
          %{
            rule_id: nil,
            origin: :mine,
            user_id: uid,
            build_id: build.id,
            topic: "lifecycle",
            message: "#{host} answered you: “#{said}”",
            data: %{"kind" => "host_reply", "open" => "host_thread"},
            from_user_ids: Enum.filter([host_id || build.owner_id], &is_integer/1)
          }
        )

      _ ->
        case Autogenesis.Participants.get(build.id, member_key) do
          %{} = p ->
            # And one Mimi may email at all (EmailConsent).
            if emailable?(p) and Autogenesis.EmailConsent.mailable?(p, Autogenesis.EmailConsent.host_domains(build)) do
              Autogenesis.Accounts.UserNotifier.deliver_participant_notification(
                p.email,
                "#{host} answered you about #{title}",
                text,
                AutogenesisWeb.Endpoint.url() <> "/u/" <> Autogenesis.Participants.unsubscribe_token(p),
                rejoin: {build.title, Autogenesis.Invites.rejoin_url(build, p.claim_code)},
                header_image: Autogenesis.ShareCard.email_image_url(build.id),
                reply_to: Autogenesis.EmailReplies.reply_to(build, member_key),
                note: "You're getting this because you wrote to the host of #{title} on Mimi."
              )
            end

          _ ->
            :ok
        end
    end
  rescue
    e -> Logger.warning("HostMessages: delivery failed: #{Exception.message(e)}")
  end

  # ── reads ────────────────────────────────────────────────────────────────

  @doc "One guest's thread with the hosts, oldest first, as the client draws it."
  def thread(build_id, member_key) when is_integer(build_id) and is_binary(member_key) do
    from(m in Message,
      where: m.build_id == ^build_id and m.member_key == ^member_key,
      order_by: [asc: m.id],
      limit: 200
    )
    |> Repo.all()
    |> Enum.map(&json/1)
  rescue
    _ -> []
  end

  def thread(_, _), do: []

  @doc """
  Messages → Guests, for the hosts: one row per guest who has written,
  newest first – `%{"member_key", "name", "last", "from", "at", "waiting"}`,
  `waiting` when the guest's newest words are not answered yet. Capped: a
  host with more than a hundred private lines on one event has a different
  problem, and the newest are the ones to show.
  """
  def threads(build_id, cap \\ 100)

  def threads(build_id, cap) when is_integer(build_id) do
    rows =
      from(m in Message,
        where: m.build_id == ^build_id,
        order_by: [desc: m.id],
        limit: 2_000
      )
      |> Repo.all()

    rows
    |> Enum.group_by(& &1.member_key)
    |> Enum.filter(fn {_k, msgs} -> Enum.any?(msgs, &(&1.direction == "in")) end)
    |> Enum.map(fn {key, [newest | _] = msgs} ->
      name = Enum.find_value(msgs, &(&1.direction == "in" && present(&1.name))) || "A guest"

      %{
        "member_key" => key,
        "name" => name,
        "last" => String.slice(newest.body || "", 0, 160),
        "from" => if(newest.direction == "in", do: "guest", else: "host"),
        "at" => newest.inserted_at && DateTime.to_iso8601(newest.inserted_at),
        "waiting" => Enum.any?(msgs, &(&1.direction == "in" and is_nil(&1.answered_at))),
        "_id" => newest.id
      }
    end)
    |> Enum.sort_by(& &1["_id"], :desc)
    |> Enum.take(cap)
    |> Enum.map(&Map.delete(&1, "_id"))
  rescue
    _ -> []
  end

  def threads(_, _), do: []

  @doc "How many guests are waiting on an answer – the Guests tab's badge."
  def waiting_count(build_id) when is_integer(build_id) do
    from(m in Message,
      where: m.build_id == ^build_id and m.direction == "in" and is_nil(m.answered_at),
      select: count(m.member_key, :distinct)
    )
    |> Repo.one()
  rescue
    _ -> 0
  end

  def waiting_count(_), do: 0

  @doc """
  The guest's own summary for their RSVP card and their Host tab: how many
  messages, and whether the newest is a host's answer. Nil when there is none.
  """
  def summary(build_id, member_key) when is_integer(build_id) and is_binary(member_key) do
    case thread(build_id, member_key) do
      [] ->
        nil

      msgs ->
        last = List.last(msgs)

        # A thread only a host wrote on (a host-started one from before
        # MESSAGES-PLAN) is not a line the guest opened: no Host tab for it.
        %{
          "count" => length(msgs),
          "host_replied" => last["from"] == "host",
          "started" => Enum.any?(msgs, &(&1["from"] == "guest"))
        }
    end
  end

  def summary(_, _), do: nil

  @doc """
  What waits on the hosts: per guest, their newest unanswered words, oldest
  first – read into the brief's `open_questions` (source `:private`) so Mimi
  can answer from the host's saved answers. Not a desk row (MESSAGES-PLAN).
  """
  def open(build_id, cap \\ 20) when is_integer(build_id) do
    from(m in Message,
      where: m.build_id == ^build_id and m.direction == "in" and is_nil(m.answered_at),
      order_by: [asc: m.id]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.member_key)
    |> Enum.map(fn {_key, msgs} -> List.last(msgs) end)
    |> Enum.sort_by(& &1.id)
    |> Enum.take(cap)
    |> Enum.map(fn m ->
      %{id: m.id, key: m.member_key, from: m.name || "A guest", body: m.body, at: m.inserted_at, source: :private, via: m.source}
    end)
  rescue
    _ -> []
  end

  defp json(%Message{} = m) do
    %{
      "id" => m.id,
      "from" => if(m.direction == "in", do: "guest", else: "host"),
      "name" => m.name,
      "body" => m.body,
      "source" => m.source,
      # The hosts see which answers Mimi gave from their saved answers; to the
      # guest it is the host's answer, which is what it is.
      "by_mimi" => m.source == "saved_answer",
      "at" => m.inserted_at && DateTime.to_iso8601(m.inserted_at)
    }
  end

  # Every open page of this event re-reads its thread (the guest's own and
  # the hosts' Guests tab); the payload names whose thread moved, nothing else.
  defp broadcast(build_id, member_key) do
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:host_thread_changed, member_key})
  rescue
    _ -> :ok
  end

  defp name_for(build_id, key) do
    Autogenesis.Rsvps.member_names(build_id, [key]) |> Map.get(key)
  rescue
    _ -> nil
  end

  defp host_name(build, host_id) do
    case is_integer(host_id) && Repo.get(Autogenesis.Accounts.User, host_id) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> Autogenesis.Attribution.host_name(build) || "The host"
    end
  rescue
    _ -> "The host"
  end

  defp present(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> t
    end
  end

  defp present(_), do: nil
end
