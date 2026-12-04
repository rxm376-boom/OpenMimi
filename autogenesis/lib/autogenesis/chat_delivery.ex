defmodule Autogenesis.ChatDelivery do
  @moduledoc """
  A MESSAGE IN AN EVENT'S CHAT REACHES THE PEOPLE WHO ARE NOT LOOKING.

  The chat used to be a room you had to be standing in: a post went out on the
  build channel to whoever had the event open, and everyone else got a badge
  on a home screen they might not open for a week. Link guests — most of any
  event's audience — got nothing at all. That is why "Notify others" existed
  as a second composer: it was the only way a host could reach anybody.

  So a chat message now does what a message in any group app does:

    * **the app is installed** (an account with a registered device) → a push,
      right away, titled with the event's name and collapsed per event so a
      lively thread is one notification on the lock screen, not forty;
    * **it is not** (a link guest with an email, or an account with no device)
      → NO EMAIL (owner, Sep 29 2026: the chat stays in the app). They read
      it on the event, and every email the event sends them anyway says how
      much is new there (`unseen_counts/2`, `chat_line/1`). The batched
      digest that used to go (`digest/1`) is kept, unreached.

  ## What never triggers it

    * **Mimi's change-of-plan notice** in the chat — `Announce` already sent
      it to everyone through `notify_all`, so pushing the chat copy would say
      it twice. (Until Sep 2026 EVERY Mimi post was skipped here, which left
      the rest of what she says in the chat reaching nobody; see
      `told_elsewhere?/1`.)
    * **The sender**, on any device.
    * **Someone who muted the event** (`EventMutes`). A mute is the one switch
      a guest has on an event; it silences the chatter, chat included.
    * **Someone who said no** (`quiet_keys/1`, owner Sep 25 2026) – still in
      the chat, reading along, just not buzzed; answering yes or maybe brings
      it back by itself.
    * **An explicit "off"** for the Messages category in a person's own
      notification settings, per channel, and their quiet hours for the push.

  ## A crowd is quieter

  Past 100 people (owner, Sep 29 2026 – it was 40, far too few) a guest's
  message stops notifying anyone — a 200-person
  public event where every "same!" buzzes 199 devices is a room everybody
  mutes by lunchtime. A HOST's message still reaches everyone, because in a
  crowd that is exactly the message people are waiting for.

  The decisions are pure functions over plain data (`push_targets/1`,
  `unseen/3`, `email_due?/3`) so the rules can be pinned without a mailer.
  """

  import Ecto.Query
  require Logger

  alias Autogenesis.{BuildMessages, Repo, Sandbox}
  alias Autogenesis.BuildMessages.Message
  alias Autogenesis.Sandbox.Participant

  @category "messages"
  @crowd 100
  @email_cooldown_seconds 3 * 3600
  @marks_key "chat_email_marks"
  @email_lines 4
  @push_body_len 140

  def category, do: @category
  def crowd, do: @crowd
  def email_cooldown_seconds, do: @email_cooldown_seconds

  # ==========================================================================
  # THE WRITE PATH HOOK
  # ==========================================================================

  @doc """
  A message was posted. Pushes now, queues the email pass. Best-effort by
  construction — a failed delivery costs a notification, never the post.
  """
  def posted(build_id, %Message{} = message) when is_integer(build_id) do
    unless told_elsewhere?(message) do
      push_now(build_id, message)
      # GROUP CHAT NEVER EMAILS (owner, Sep 29 2026): push is free and wanted
      # by anyone who installed the app; email costs every host's sending
      # reputation, and a chat by email reads as a mailing list nobody joined.
      # Someone without the app reads the chat on the event, and every email
      # the event sends anyway says what is new there (`chat_line/2`). The
      # digest below (`digest/1`, `Workers.ChatDigest`) is no longer signalled
      # – kept, unreached.
    end

    :ok
  rescue
    e ->
      Logger.warning("ChatDelivery: posted failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def posted(_, _), do: :ok

  # REACH (Sep 2026, owner's rule: every message from Mimi reaches push too).
  # Mimi's chat posts used to be skipped wholesale, on the grounds that the
  # ones that matter reach everyone through `notify_all` anyway. That is true of
  # exactly ONE kind — the change-of-plan notice, which `Announce` sends to
  # everyone and then posts here. Every other thing Mimi says in the chat (the
  # last spot going, rain on the day, an answer to a guest's question) reached
  # nobody who was not looking. The room caps itself at six a day and the push
  # collapses per event, so this stays one lock-screen line.
  @doc false
  # Sep 19 2026: no longer only the change notice – `Room.sent_elsewhere?/1`
  # names every kind whose news already went out by its own route (the photo
  # notice, the weather heads-up), so the table that defines a kind also says
  # whether its chat copy notifies.
  def told_elsewhere?(%{actor_token: token, kind: "room:" <> kind}),
    do: token == BuildMessages.mimi_token() and Autogenesis.Room.sent_elsewhere?(kind)

  def told_elsewhere?(_), do: false

  # ==========================================================================
  # PUSH
  # ==========================================================================

  defp push_now(build_id, message) do
    build = Sandbox.get_build!(build_id)
    hosts = host_ids(build)
    accounts = Sandbox.audience_user_ids(build_id)

    targets =
      push_targets(%{
        accounts: accounts,
        sender_key: sender_key(message),
        sender_host?: speaks_for_event?(message, hosts),
        # PERSON-MUTE: and anyone who muted the SENDER. Their post is still
        # in the chat; it just does not buzz a device. And anyone who said
        # no (`quiet_keys/1`).
        muted: build_id |> quiet_keys() |> MapSet.union(muter_keys(message.user_id)),
        crowd?: crowd?(build_id, accounts)
      })

    if targets != [] do
      title = event_name(build)
      body = push_body(message)
      # UX-AUDIT-2 M3: the lock screen follows the guest-list gate too. A
      # host's words and Mimi's are signed; a guest's are "A guest: …" for a
      # reader the gate does not admit.
      signed? = is_integer(message.user_id) and message.user_id in hosts
      signed? = signed? or sender_key(message) == BuildMessages.mimi_token()

      Enum.each(targets, fn uid ->
        if push_allowed?(uid) do
          line =
            if signed? or Autogenesis.GuestPrivacy.list_allowed?(build, to_string(uid)),
              do: body,
              else: anonymous_body(message)

          Autogenesis.Push.notify(uid, title, line,
            tag: "chat-#{build_id}",
            data: chat_push_data(build_id, message)
          )
        end
      end)
    end
  end

  @doc """
  What a chat push carries. A post Mimi made says so (`"sender" => "mimi"`),
  so a web push of it wears her star (`Attribution.from_mimi?/1`) – keyed on the
  reserved sender, never on a name, so a guest called Mimi is just a guest.
  """
  def chat_push_data(build_id, message) do
    base = %{"kind" => "chat", "build_id" => to_string(build_id)}
    if sender_key(message) == BuildMessages.mimi_token(), do: Map.put(base, "sender", "mimi"), else: base
  end

  @doc """
  WHO THE CHAT IS QUIET FOR, whoever is posting: everyone who muted the
  event, and everyone who SAID NO (owner, Sep 25 2026). On an invite-only
  event the chat is everyone invited, and somebody who said no stays in it –
  they can still read along, and seeing it may even change their mind – but
  it stops buzzing them. They are not told and nothing is stored: the moment
  their answer changes, it reaches them again. (On an open event the chat is
  already the people who answered, so this is the same rule there.)
  """
  def quiet_keys(build_id) do
    MapSet.union(Autogenesis.EventMutes.keys(build_id), Autogenesis.Rsvps.declined_keys(build_id))
  end

  # Everybody who muted this account, as member keys. A guest token mutes
  # nobody and nobody can mute a token (a mute is between accounts).
  defp muter_keys(user_id) when is_integer(user_id),
    do: user_id |> Autogenesis.PersonMutes.muters_of() |> MapSet.new(&to_string/1)

  defp muter_keys(_), do: MapSet.new()

  defp muted_sender?(%{user_id: sender}, reader_key) when is_integer(sender) do
    case Integer.parse(to_string(reader_key)) do
      {reader, ""} -> Autogenesis.PersonMutes.muted?(reader, sender)
      _ -> false
    end
  end

  defp muted_sender?(_, _), do: false

  @doc """
  Which accounts a message pushes to. Everyone in the account audience except
  the sender and anyone who muted the event; nobody at all when the event is a
  crowd and the sender is not a host.
  """
  def push_targets(%{accounts: accounts, sender_key: sender_key, sender_host?: sender_host?, muted: muted, crowd?: crowd?}) do
    if crowd? and not sender_host? do
      []
    else
      accounts
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()
      |> Enum.reject(fn uid -> to_string(uid) == sender_key or MapSet.member?(muted, to_string(uid)) end)
    end
  end

  # A crowd still hears the EVENT: a host's words, and Mimi's – which are the
  # platform's facts ("The date is set", "We're full") or words a host
  # approved. Treating Mimi as a guest here would silence exactly the lines a
  # 200-person event is waiting for.
  @doc false
  def speaks_for_event?(message, hosts) do
    (is_integer(message.user_id) and message.user_id in hosts) or
      sender_key(message) == BuildMessages.mimi_token()
  end

  @doc """
  May a message push reach this account right now – Messages not turned off
  for push, and not in their quiet hours. Public for the co-hosts chat
  (`HostChat.deliver/4`), which follows the same rules.
  """
  def push_allowed?(uid) do
    user = Autogenesis.Accounts.get_user!(uid)
    not explicitly_off?(user, "push") and not Autogenesis.Notifications.quiet_hours_now?(user)
  rescue
    _ -> false
  end

  # Messages are ON by default on every channel — unlike an alert, a message
  # somebody sent you is the thing a notification is for. Only an explicit
  # `false` the person set themselves turns a channel off.
  defp explicitly_off?(%{notification_prefs: prefs}, channel) when is_map(prefs) do
    case Map.get(prefs, @category) do
      %{} = m -> Map.get(m, channel) == false
      _ -> false
    end
  end

  defp explicitly_off?(_, _), do: false

  defp anonymous_body(message) do
    text = message.body |> String.replace(~r/\s+/, " ") |> String.trim()
    line = "A guest: #{text}"

    if String.length(line) > @push_body_len,
      do: String.slice(line, 0, @push_body_len - 1) <> "…",
      else: line
  end

  defp push_body(message) do
    text = message.body |> String.replace(~r/\s+/, " ") |> String.trim()
    line = "#{sender_name(message)}: #{text}"

    if String.length(line) > @push_body_len,
      do: String.slice(line, 0, @push_body_len - 1) <> "…",
      else: line
  end

  # ==========================================================================
  # WHAT'S NEW IN THE CHAT, ON THE EMAILS THE EVENT SENDS ANYWAY
  # ==========================================================================

  # How many recent messages are read to count. Past it the line says "60+".
  @count_window 60

  @doc """
  Sep 29 2026: the chat stopped emailing, so somebody without the app would
  never hear that people are talking. Every email the event sends them
  anyway – a host's blast, a reminder, a change of plan – carries one line
  saying how much is new, at no extra send.

  `%{member_key => count}` for `[{member_key, joined_at | nil}]`: messages
  that are not theirs, since the later of what they last read (accounts,
  `MessageReads`), when they last opened the event (`LastSeen` – the guest's
  own fact, told back only to them), and when they joined.

  `except_body`: the words this email itself carries. A host's "Blast this"
  sends a chat line beyond the chat, and that line is not news in the email
  that quotes it (walk, Journey 35: every Blast said "1 new message in the
  chat" about itself).
  """
  def unseen_counts(build_id, recipients, opts \\ [])

  def unseen_counts(build_id, recipients, opts) when is_integer(build_id) and is_list(recipients) do
    keys = Enum.map(recipients, &elem(&1, 0))
    quoted = opts |> Keyword.get(:except_body) |> to_string() |> String.trim()

    messages =
      build_id
      |> recent_messages(@count_window)
      |> Enum.reject(&told_elsewhere?/1)
      |> Enum.reject(&quoted?(&1, quoted))

    if messages == [] or keys == [] do
      Map.new(keys, &{&1, 0})
    else
      seen = Autogenesis.LastSeen.map(build_id, keys)
      reads = read_ids(build_id, keys)

      Map.new(recipients, fn {key, joined} ->
        since = later(Map.get(seen, key), to_utc(joined))
        read = Map.get(reads, key, 0)

        n =
          Enum.count(messages, fn m ->
            sender_key(m) != key and m.id > read and (is_nil(since) or newer?(m.inserted_at, since))
          end)

        {key, n}
      end)
    end
  rescue
    _ -> Map.new(recipients, &{elem(&1, 0), 0})
  end

  def unseen_counts(_, recipients, _opts), do: Map.new(List.wrap(recipients), &{elem(&1, 0), 0})

  # The email carries this chat line: the whole of it, or inside it (a send
  # signed "Mimi, for Priya: …"). A short line ("yes") only when it is the
  # whole email, so a word that happens to appear in a long one still counts.
  defp quoted?(_m, ""), do: false

  defp quoted?(m, quoted) do
    line = m.body |> to_string() |> String.trim()
    line != "" and (line == quoted or (String.length(line) >= 12 and String.contains?(quoted, line)))
  end

  @doc "The email's line for `count` new messages, or nil for none."
  def chat_line(n) when is_integer(n) and n >= @count_window, do: "#{@count_window}+ new messages in the chat since you last looked."
  def chat_line(1), do: "1 new message in the chat since you last looked."
  def chat_line(n) when is_integer(n) and n > 1, do: "#{n} new messages in the chat since you last looked."
  def chat_line(_), do: nil

  @doc "One person's line (an account's email): `chat_line/1` of their count."
  def chat_line(build_id, key, opts \\ [])

  def chat_line(build_id, key, opts) when is_integer(build_id) and is_binary(key) do
    build_id |> unseen_counts([{key, nil}], opts) |> Map.get(key, 0) |> chat_line()
  end

  def chat_line(_, _, _), do: nil

  defp read_ids(build_id, keys) do
    ids = for k <- keys, {n, ""} <- [Integer.parse(to_string(k))], do: n

    if ids == [] do
      %{}
    else
      from(r in Autogenesis.MessageReads.Read,
        where: r.build_id == ^build_id and r.user_id in ^ids,
        select: {r.user_id, r.last_read_message_id}
      )
      |> Repo.all()
      |> Map.new(fn {uid, id} -> {to_string(uid), id || 0} end)
    end
  end

  defp to_utc(%DateTime{} = d), do: d
  defp to_utc(%NaiveDateTime{} = n), do: DateTime.from_naive!(n, "Etc/UTC")
  defp to_utc(_), do: nil

  defp later(nil, b), do: b
  defp later(a, nil), do: a
  defp later(a, b), do: if(DateTime.compare(a, b) == :gt, do: a, else: b)

  # Times are kept to the second, so a message in the same second as the join
  # or the last open counts: better one line too many than one never told.
  defp newer?(at, since) do
    case to_utc(at) do
      nil -> true
      t -> DateTime.compare(t, since) != :lt
    end
  end

  # ==========================================================================
  # EMAIL (the Workers.ChatDigest pass) – UNREACHED since Sep 29 2026: the
  # chat no longer emails (`posted/2`). Kept, per the house rule.
  # ==========================================================================

  @doc """
  One email pass for a build. Returns `{:ok, sent}`. Anyone skipped only
  because their cooldown has not run out gets the pass re-queued for when it
  does, so a conversation that goes quiet is still told.
  """
  def digest(build_id) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    messages = recent_messages(build_id)

    if messages == [] do
      {:ok, 0}
    else
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      hosts = host_ids(build)
      accounts = Sandbox.audience_user_ids(build_id)
      crowd? = crowd?(build_id, accounts)
      # UX-AUDIT M9: the whole-event mute, plus the people who turned off
      # just THIS event's chat emails (the unsubscribe page's narrower door),
      # plus anyone who said no.
      muted = MapSet.union(quiet_keys(build_id), chat_mail_off_keys(build_id))
      marks = Sandbox.Store.get_raw(build_id, @marks_key, %{}) || %{}

      # In a crowd only a host's words are worth an email, same as the push.
      eligible = if crowd?, do: Enum.filter(messages, &speaks_for_event?(&1, hosts)), else: messages

      recipients = account_recipients(build_id, accounts, muted) ++ participant_recipients(build_id, muted)

      {sent, marks, wait} =
        Enum.reduce(recipients, {0, marks, nil}, fn r, {n, marks, wait} ->
          mark = Map.get(marks, r.key, %{})
          baseline = max(r.read_upto, mark_id(mark))
          pending =
            unseen(eligible, r.key, baseline)
            |> Enum.filter(&after_joined?(&1, r.joined_at))
            # PERSON-MUTE: a person this reader muted is not what the email
            # is for; their lines are still in the chat.
            |> Enum.reject(&muted_sender?(&1, r.key))

          cond do
            pending == [] ->
              {n, marks, wait}

            not email_due?(mark, now, @email_cooldown_seconds) ->
              {n, marks, min_wait(wait, seconds_left(mark, now))}

            true ->
              case send_email(build, r, pending) do
                :ok ->
                  stamp = %{"id" => List.last(pending).id, "at" => DateTime.to_iso8601(now)}
                  {n + 1, Map.put(marks, r.key, stamp), wait}

                _ ->
                  {n, marks, wait}
              end
          end
        end)

      if sent > 0, do: Sandbox.Store.put(build_id, @marks_key, marks)
      if is_integer(wait), do: Autogenesis.Workers.ChatDigest.signal(build_id, wait + 5)

      {:ok, sent}
    end
  rescue
    e ->
      Logger.warning("ChatDelivery: digest failed for build #{build_id}: #{Exception.message(e)}")
      {:ok, 0}
  end

  def digest(_), do: {:ok, 0}

  @doc """
  The messages one person has not seen: newer than `baseline` (the later of
  what they read and what they were last emailed about), not their own, and
  not a change notice that already reached them on its own. Oldest first.
  """
  def unseen(messages, key, baseline) when is_list(messages) do
    messages
    |> Enum.filter(fn m ->
      m.id > baseline and sender_key(m) != key and not told_elsewhere?(m)
    end)
    |> Enum.sort_by(& &1.id)
  end

  @doc "Has this person's email cooldown run out? A person never emailed always has."
  def email_due?(mark, %DateTime{} = now, cooldown) do
    case mark_at(mark) do
      nil -> true
      at -> DateTime.diff(now, at) >= cooldown
    end
  end

  # ---- this event's chat, by email, off ------------------------------------
  #
  # UX-AUDIT M9: a guest escaping a busy chat could only unsubscribe from
  # EVERYTHING the event sends – and so also lost "it's tomorrow at 7". This
  # is the narrower door: this event's chat digests stop for this person, and
  # every other message still reaches them. Keyed by member key (an account
  # id as a string, or a participant token), the key the digest already uses.
  @chat_off_key "chat_mail_off"

  @doc "The member keys who turned this event's chat emails off."
  def chat_mail_off_keys(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @chat_off_key, nil) do
      %{"keys" => keys} when is_list(keys) -> MapSet.new(keys, &to_string/1)
      _ -> MapSet.new()
    end
  rescue
    _ -> MapSet.new()
  end

  def chat_mail_off_keys(_), do: MapSet.new()

  @doc "Stop this event's chat emails for one person."
  def turn_chat_mail_off(build_id, key) when is_integer(build_id) and is_binary(key) do
    keys = build_id |> chat_mail_off_keys() |> MapSet.put(key) |> MapSet.to_list()
    Sandbox.Store.put_quiet(build_id, @chat_off_key, %{"keys" => keys})
    :ok
  end

  @doc "Turn this event's chat emails back on for one person."
  def turn_chat_mail_on(build_id, key) when is_integer(build_id) and is_binary(key) do
    keys = build_id |> chat_mail_off_keys() |> MapSet.delete(key) |> MapSet.to_list()
    Sandbox.Store.put_quiet(build_id, @chat_off_key, %{"keys" => keys})
    :ok
  end

  # ---- recipients -----------------------------------------------------------

  # Accounts WITHOUT the app. With push configured, an account that has a
  # registered device is reached by the push and never emailed; without it,
  # nobody has the app as far as delivery is concerned. Read state is what
  # keeps an account actually using the web app from being mailed what it read.
  defp account_recipients(build_id, accounts, muted) do
    ids =
      accounts
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(muted, to_string(&1)))

    with_devices = if Autogenesis.Push.configured?(), do: device_owners(ids), else: MapSet.new()

    ids
    |> Enum.reject(&MapSet.member?(with_devices, &1))
    |> Enum.flat_map(fn uid ->
      user = Autogenesis.Accounts.get_user!(uid)

      if is_binary(user.email) and user.email != "" and not explicitly_off?(user, "email") do
        [%{kind: :account, key: to_string(uid), user: user, read_upto: last_read(uid, build_id), joined_at: nil}]
      else
        []
      end
    end)
  rescue
    _ -> []
  end

  defp participant_recipients(build_id, muted) do
    build_id
    |> Autogenesis.Participants.with_contact()
    |> Enum.reject(&MapSet.member?(muted, &1.token))
    |> Enum.map(fn p -> %{kind: :participant, key: p.token, participant: p, read_upto: 0, joined_at: p.inserted_at} end)
  rescue
    _ -> []
  end

  defp device_owners([]), do: MapSet.new()

  defp device_owners(ids) do
    from(t in "device_tokens", where: t.user_id in ^ids, select: t.user_id, distinct: true)
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  defp last_read(uid, build_id) do
    from(r in Autogenesis.MessageReads.Read,
      where: r.user_id == ^uid and r.build_id == ^build_id,
      select: r.last_read_message_id
    )
    |> Repo.one() || 0
  rescue
    _ -> 0
  end

  # ---- the email -------------------------------------------------------------

  defp send_email(build, recipient, pending) do
    name = event_name(build)
    count = length(pending)
    subject = "#{name}: #{count} new #{if count == 1, do: "message", else: "messages"}"

    # UX-AUDIT-2 M3: the digest follows the guest-list gate like the chat
    # itself – a reader it does not admit reads guests' lines as "A guest".
    body =
      if Autogenesis.GuestPrivacy.list_allowed?(build, recipient.key) do
        digest_body(pending)
      else
        hosts = host_ids(build)
        mimi = BuildMessages.mimi_token()

        digest_body(pending, fn m ->
          signed? = (is_integer(m.user_id) and m.user_id in hosts) or sender_key(m) == mimi
          if signed?, do: sender_name(m), else: "A guest"
        end)
      end

    # UX-AUDIT-7 M5: WHERE THEIR REPLY GOES. Round one built the per-guest
    # signed Reply-To so a reply reaches the host, and this is the one
    # guest-facing send that never got it – while being the send most likely to
    # BE replied to, because its whole body is other people talking. A guest
    # hit Reply, wrote "Can I bring my sister?", and it went to an address
    # nobody reads, with nothing telling anyone it had gone nowhere.
    #
    # Not for a HOST reading their own event's chat by email: their reply would
    # be routed back to themselves. Same exemption `Notifications` makes.
    reply_to =
      if recipient.key in Enum.map(host_ids(build), &to_string/1),
        do: nil,
        else: Autogenesis.EmailReplies.reply_to(build, recipient.key)

    result =
      case recipient do
        %{kind: :account, user: user} ->
          # UX-AUDIT M9: the link names THIS event, so the page can offer
          # "just this chat" before "every event's chat".
          unsub =
            AutogenesisWeb.Endpoint.url() <>
              "/eu/" <> Autogenesis.Accounts.email_unsubscribe_token(user, @category, build.id)

          Autogenesis.Accounts.UserNotifier.deliver_participant_notification(
            user.email,
            subject,
            body,
            unsub,
            rejoin: {build.title, Autogenesis.Invites.rejoin_url(build, nil)},
            header_image: Autogenesis.ShareCard.email_image_url(build.id),
            note: "You're getting this because you're in this event's chat and don't have the Mimi app.",
            reply_to: reply_to
          )

        %{kind: :participant, participant: p} ->
          Autogenesis.Accounts.UserNotifier.deliver_participant_notification(
            p.email,
            subject,
            body,
            # `?c=chat`: the page offers "just the chat" first, and a
            # one-click unsubscribe from a mail client stops only the chat –
            # never "it's tomorrow at 7" (UX-AUDIT M9).
            AutogenesisWeb.Endpoint.url() <> "/u/" <> Autogenesis.Participants.unsubscribe_token(p) <> "?c=chat",
            rejoin: {build.title, Autogenesis.Invites.rejoin_url(build, p.claim_code)},
            header_image: Autogenesis.ShareCard.email_image_url(build.id),
            note: "You're getting this because you joined this event on Mimi.",
            reply_to: reply_to
          )
      end

    case result do
      {:error, reason} ->
        Logger.warning("ChatDelivery: email rejected for #{recipient.key}: #{inspect(reason)}")
        :error

      _ ->
        :ok
    end
  rescue
    e ->
      Logger.warning("ChatDelivery: email failed for #{recipient.key}: #{Exception.message(e)}")
      :error
  end

  @doc "The email's text: the last few lines said, and how many more."
  def digest_body(pending, name_of \\ &sender_name/1) do
    shown = Enum.take(pending, -@email_lines)
    hidden = length(pending) - length(shown)

    lines = Enum.map(shown, fn m -> "#{name_of.(m)}: #{String.slice(String.trim(m.body), 0, 300)}" end)

    lines = if hidden > 0, do: ["…and #{hidden} earlier" | lines], else: lines
    Enum.join(lines, "\n\n")
  end

  # ==========================================================================
  # SHARED
  # ==========================================================================

  defp recent_messages(build_id, limit \\ 60) do
    # A removed message is not news: the digest email never quotes a line a
    # host took down or its sender took back.
    #
    # SCREENING: nor a line Mimi took out of the chat (`held_at`), nor one she
    # flagged that is still waiting on a host — its email waits with its push.
    from(m in Message,
      where:
        m.build_id == ^build_id and is_nil(m.deleted_at) and is_nil(m.held_at) and
          m.id not in subquery(Autogenesis.Screening.waiting_message_ids_query(build_id)),
      order_by: [desc: m.id],
      limit: ^limit
    )
    |> Repo.all()
    |> BuildMessages.with_senders()
    |> Enum.reverse()
  end

  @doc "The roster key a message was sent under: an account id string or a participant token."
  def sender_key(%{user_id: uid}) when is_integer(uid), do: to_string(uid)
  def sender_key(%{actor_token: token}) when is_binary(token), do: token
  def sender_key(_), do: nil

  defp sender_name(%{user: %{signature_name: s}}) when is_binary(s) and s != "", do: s
  defp sender_name(%{user: %{username: u}}) when is_binary(u) and u != "", do: u
  defp sender_name(%{actor_name: n}) when is_binary(n) and n != "", do: n
  defp sender_name(_), do: "Someone"

  defp event_name(%{title: t}) when is_binary(t) do
    case String.trim(t) do
      "" -> "Your event"
      name -> String.slice(name, 0, 60)
    end
  end

  defp event_name(_), do: "Your event"

  defp host_ids(build) do
    [build.owner_id | Sandbox.cohost_user_ids(build.id)]
    |> Enum.filter(&is_integer/1)
  rescue
    _ -> [build.owner_id]
  end

  defp crowd?(build_id, accounts) do
    guests =
      from(p in Participant, where: p.build_id == ^build_id and is_nil(p.absorbed_at))
      |> Repo.aggregate(:count)

    length(accounts) + guests > @crowd
  rescue
    _ -> false
  end

  defp after_joined?(_message, nil), do: true

  defp after_joined?(%{inserted_at: %NaiveDateTime{} = at}, %DateTime{} = joined),
    do: NaiveDateTime.compare(at, DateTime.to_naive(joined)) != :lt

  defp after_joined?(_, _), do: true

  defp mark_id(%{"id" => id}) when is_integer(id), do: id
  defp mark_id(_), do: 0

  defp mark_at(%{"at" => at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp mark_at(_), do: nil

  defp seconds_left(mark, now) do
    case mark_at(mark) do
      nil -> 0
      at -> max(@email_cooldown_seconds - DateTime.diff(now, at), 0)
    end
  end

  defp min_wait(nil, s), do: s
  defp min_wait(w, s), do: min(w, s)
end
