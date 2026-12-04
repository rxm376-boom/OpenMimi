defmodule Autogenesis.GuestConfirm do
  @moduledoc """
  UX-AUDIT M1 — THE ANSWER, CONFIRMED BY EMAIL, ONCE IT IS SETTLED.

  A guest with no account gives their name and email on the way to answering.
  The server used to email "You're in! 🎉 / Your spot on X" the moment that
  email landed — BEFORE the answer was even sent — so the same message reached
  somebody who then went onto a waitlist, waited on the host's approval, or was
  refused because the event was full. It was the one message every link guest
  got, and it was not in the host's words, carried no day, time, place or
  calendar file, and its button was the bare address with no code on it.

  Now the confirmation follows the ANSWER, worded by what actually happened:

      going     "You're going to X – Sat, Oct 12 · 7 PM at Rosa's" + .ics
      maybe     "You said maybe to X – …"
      pending   "Thanks for answering – Sam lets people in one by one…"
      approved  "Sam let you in – you're going to X…" + .ics (the host's act)
      waitlist  "You're on the waitlist for X…"
      link      the guest left an email and has not answered anything — just
                their way back in (sent later by `Workers.GuestLink`, and only
                if nothing above went out first)

  Every sentence is a `Words` entry the host can read and change, the button
  is the event's address WITH the claim code (so it works on any device,
  signed in or not), and the sender line wears the host's name.

  An account WITH the app is not emailed here: the rail and the bell already
  say what happened. One without it (no registered device, or no push on this
  server) gets the same email as a link guest (UX-AUDIT-2 H2). A participant
  who opted out of this event's email is left alone.
  """

  require Logger

  alias Autogenesis.{Attribution, Invites, Participants, Sandbox, ShareCopy, Words}
  alias Autogenesis.Accounts.UserNotifier

  # `admitted` (UX-AUDIT-2 L3): a spot opened and they are in off the
  # waitlist – the host's "waitlist.admitted" words, with the facts and the
  # calendar file the approval email always carried.
  # `photos` (Sep 19 2026): pictures landed after the event – always sent
  # with the line `ArchiveActivity` built (`opts[:text]`), which is the
  # host's "arc.photos_added" words with the count in it.
  # `round` (UX-AUDIT-3 M6): a series opened a new round and they had been
  # waiting for a spot – always sent with the "round.waitlist" line.
  # `turned_down` (UX-AUDIT-5 M6): a host turned the request down and chose
  # "Turn down and tell them" – "rsvp.email.turned_down", no calendar file.
  # `removed` (UX-AUDIT-6 L1): a host took them off and chose "Remove and
  # tell them" – "rsvp.email.removed", no calendar file. Delivered while their
  # record still exists (`Members`), so never through the async `send/4`.
  # `late` (UX-AUDIT-6 M4): RSVPs had closed, so a Going (or a first Maybe)
  # went to the host as a request – "rsvp.email.late".
  # `chip_in` (SETTINGS-PLAN §5): their spot waits for their chip-in – what
  # to send and that the host lets them in when it arrives, no calendar file.
  # `assigned` (owner, Sep 30 2026): a host set something this guest sees – a
  # race number, a table – always sent with the "asks.set" line(s) as
  # `opts[:text]`, no calendar file.
  # `picked` (WALK-LOG Journey 30): the host locked in the date a guest voted
  # on – the day (and the place, once settled), the one email a vote asked for.
  # `answered` (WALK-LOG Journey 37): the host answered the question they
  # asked – always sent with the "qa.answered" line as `opts[:text]`.
  # `order` (WALKS-37-40-PLAN §4): a buyer's order, always sent with the
  # "order.email" line and the order itself as `opts[:text]`
  # (`Orders.placed/5`), no calendar file.
  @kinds ~w(going maybe pending approved waitlist link admitted photos round turned_down removed late chip_in assigned picked answered order)

  @doc """
  Which confirmation an answer earns: `"going" | "maybe" | "pending" | nil`.
  Pure. A "no" and a cleared answer earn none — nobody needs an email to be
  told they are not coming.
  """
  def kind_for(status, approval) do
    cond do
      status in ["going", "maybe"] and approval == "pending" -> "pending"
      status == "going" -> "going"
      status == "maybe" -> "maybe"
      true -> nil
    end
  end

  @doc """
  Send the confirmation of `kind` to the participant behind `token`, if they
  left an email. Best-effort and asynchronous: a mail failure never fails the
  answer it confirms. Returns `:ok` whether or not anything was sent.
  """
  def send(build, token, kind, opts \\ [])

  def send(build, token, kind, opts) when kind in @kinds and is_binary(token) do
    Task.start(fn -> deliver(build, token, kind, opts) end)
    :ok
  end

  def send(_build, _token, _kind, _opts), do: :ok

  @doc """
  The facts every confirmation's words may use – title, host, when, where –
  for this event. Public so the waitlist's own line (`waitlist.admitted`,
  sent by the host's "Let them in" and by Mimi's `admit_next`) fills the
  same slots from the same place.
  """
  def fact_vars(build) do
    host = Attribution.host_name(build)
    vars(build, host, present(build.title) || "the event")
  end

  # The Words entry each kind speaks in. `admitted` is the waitlist's own
  # line, which the host already edits under "To the next person waiting".
  defp words_id("admitted"), do: "waitlist.admitted"
  defp words_id("photos"), do: "arc.photos_added.many"
  defp words_id("round"), do: "round.waitlist"
  defp words_id("assigned"), do: "asks.set"
  defp words_id("answered"), do: "qa.answered"
  defp words_id("order"), do: "order.email"
  defp words_id(kind), do: "rsvp.email." <> kind

  # The kinds that put a place in somebody's calendar.
  defp attach?(kind, build), do: kind in ["going", "approved", "admitted"] and not Autogenesis.Attendance.retro?(build)

  @doc false
  # Synchronous, for the worker and the tests. `{:ok, :sent}` | `:skip`.
  # `opts[:text]`: the sentence to send instead of the kind's own words – the
  # waitlist line as Mimi stamped it, when she admitted them.
  def deliver(build, token, kind, opts \\ [])

  def deliver(%Sandbox.Build{} = build, token, kind, opts) when kind in @kinds do
    case Integer.parse(token) do
      {uid, ""} -> deliver_account(build, uid, kind, opts)
      _ -> deliver_participant(build, token, kind, opts)
    end
  end

  def deliver(build_id, token, kind, opts) when is_integer(build_id),
    do: deliver(Sandbox.get_build!(build_id), token, kind, opts)

  # UX-AUDIT-2 H2: "Accounts are not emailed here: they have the app" was
  # true only of accounts with a registered device on a server that can push.
  # Everybody else — signed up on the web, never allowed notifications — got
  # no confirmation, no calendar file, nothing, while the guest beside them
  # with no account got all three. An account WITHOUT the app now gets the
  # same email, in the same host's words; one with the app keeps the rail and
  # the bell, which already say what happened.
  defp deliver_account(build, uid, kind, opts) do
    with false <- Autogenesis.Notifications.has_app?(uid),
         %{email: email} = user when is_binary(email) and email != "" <- Autogenesis.Accounts.get_user(uid),
         true <- Autogenesis.Reach.email?(user),
         false <- Autogenesis.Accounts.notification_channel_muted?(user, "event", "email") do
      host = Attribution.host_name(build)
      title = present(build.title) || "the event"
      attach? = attach?(kind, build)

      attendee = %{email: email, name: Autogenesis.Accounts.User.signature_name(user), token: to_string(uid)}

      UserNotifier.deliver_guest_confirmation(
        email,
        title,
        (opts[:text] || Words.text(build, words_id(kind), vars(build, host, title))) |> with_taken(build, to_string(uid), kind) |> with_answers(build, to_string(uid), kind),
        Invites.rejoin_url(build, nil),
        # UX-AUDIT-4 L3: its button in the host's words.
        build: build,
        from_name: host,
        header_image: safe(fn -> Autogenesis.ShareCard.email_image_url(build) end),
        ics: if(attach?, do: Invites.invite_ics(build, attendee)),
        # UX-AUDIT-7 H1: the door code, in something that works with no signal.
        check_in_code: door_code(build, attach?, to_string(uid)),
        reply_to: Autogenesis.EmailReplies.reply_to(build, to_string(uid))
      )

      Autogenesis.Funnel.track("guest_confirmation_sent", %{
        build_id: build.id,
        user_id: uid,
        props: %{"kind" => kind, "subject" => "account"}
      })

      {:ok, :sent}
    else
      _ -> :skip
    end
  rescue
    e ->
      Logger.warning("GuestConfirm: account #{kind} for build #{build.id} failed: #{Exception.message(e)}")
      :skip
  end

  # UX-AUDIT-7 H1: the eight characters that get them through the door, for
  # the confirmations that mean somebody is actually coming – the same kinds
  # that earn a calendar file (`attach?/2`). A "can't" or a cleared answer
  # carries no code, because there is no door for them to reach.
  #
  # Nil when check-in is off, which is most events: a code nobody will be
  # asked for is a line of noise on every confirmation the platform sends.
  defp door_code(build, true, member_key) do
    if Autogenesis.CheckIns.enabled?(build) do
      build.id |> Autogenesis.CheckIns.code_for(member_key) |> Autogenesis.CheckIns.display()
    end
  rescue
    _ -> nil
  end

  defp door_code(_build, _attach?, _member_key), do: nil

  defp vars(build, host, title) do
    %{
      "title" => title,
      "host" => present(host) || "The host",
      "date_and_time" => present(ShareCopy.when_phrase(build)),
      "place" => ShareCopy.place_phrase(build.location),
      # SETTINGS-PLAN §5: what a chip-in asks for, "$10", or "your chip-in"
      # when the host left the amount to each guest.
      "amount" => Autogenesis.PaidBack.price(build) || "your chip-in"
    }
  end

  defp deliver_participant(build, token, kind, opts) do
    case build.id |> Participants.get(token) |> consented(build) do
      %{email: email, email_opt_out: false} = p when is_binary(email) and email != "" ->
        host = Attribution.host_name(build)
        title = present(build.title) || "the event"

        vars = %{
          "title" => title,
          "host" => present(host) || "The host",
          "date_and_time" => present(ShareCopy.when_phrase(build)),
          "place" => ShareCopy.place_phrase(build.location)
        }

        attach? = attach?(kind, build)

        UserNotifier.deliver_guest_confirmation(
          email,
          title,
          (opts[:text] || Words.text(build, words_id(kind), vars)) |> with_taken(build, token, kind) |> with_answers(build, token, kind),
          Invites.rejoin_url(build, p.claim_code),
          code: p.claim_code,
          # UX-AUDIT-4 L3: its button in the host's words.
          build: build,
          from_name: host,
          header_image: safe(fn -> Autogenesis.ShareCard.email_image_url(build) end),
          ics: if(attach?, do: Invites.invite_ics(build, p)),
          # UX-AUDIT-7 H1: the door code, in something that works with no signal.
          check_in_code: door_code(build, attach?, token),
          reply_to: Autogenesis.EmailReplies.reply_to(build, token)
        )

        mark_sent(build.id, token)
        Autogenesis.Funnel.track("guest_confirmation_sent", %{build_id: build.id, props: %{"kind" => kind}})
        {:ok, :sent}

      _ ->
        :skip
    end
  rescue
    e ->
      Logger.warning("GuestConfirm: #{kind} for build #{build.id} failed: #{Exception.message(e)}")
      :skip
  end

  # WHAT THEY TOOK ON, in their own confirmation (walk, Journey 36): the
  # kinds that mean they are in – and the link back, which is all a meal
  # train's cook ever gets – say the night they took ("You're on Wed, Oct 7
  # at 6 PM."). Their own items only (`Commitments.taken_line/2`).
  defp with_taken(text, build, key, kind) when kind in ["link", "going", "approved", "admitted"] and is_binary(text) do
    case Autogenesis.Commitments.taken_line(build, key) do
      line when is_binary(line) -> text <> "\n\n" <> line
      _ -> text
    end
  end

  defp with_taken(text, _build, _key, _kind), do: text

  # WHAT THEY SAID, and how to get in (WALK-LOG Journey 37, Found broken 9):
  # "You're going to Elena at Sixty – Saturday at Mamma Maria" and nothing
  # else – not the main they chose, not the +1, not the parking note that
  # kept the surprise. Their own answers to the questions they were asked
  # (or a host gave them), their party, and – once they are in – the getting-in
  # note, which rides the same gate as the street.
  defp with_answers(text, build, key, kind) when kind in ["going", "maybe", "approved", "admitted"] and is_binary(text) do
    lines = answer_lines(build, key) ++ if(kind == "maybe", do: [], else: arrival_lines(build))
    if lines == [], do: text, else: text <> "\n\n" <> Enum.join(lines, "\n")
  rescue
    _ -> text
  end

  defp with_answers(text, _build, _key, _kind), do: text

  defp answer_lines(build, key) do
    case Autogenesis.Rsvps.get(build.id, key) do
      %{} = rsvp ->
        questions =
          case Jason.decode(build.raw_code || "") do
            {:ok, %{} = ast} -> then(Autogenesis.Asks.questions(ast), &(Autogenesis.Asks.for_guest(&1) ++ Autogenesis.Asks.shown_to_guest(&1)))
            _ -> []
          end

        answers = rsvp.answers || %{}

        party =
          case rsvp.plus_ones do
            n when is_integer(n) and n == 1 -> ["You're bringing one more."]
            n when is_integer(n) and n > 1 -> ["You're bringing #{n} more."]
            _ -> []
          end

        party ++
          for q <- questions,
              v = Map.get(answers, q["key"]),
              v not in [nil, ""],
              do: "#{q["label"]}: #{Autogenesis.Asks.display(v, q)}"

      _ ->
        []
    end
  end

  defp arrival_lines(build) do
    case present(Map.get(build, :arrival_note)) do
      nil -> []
      note -> ["Getting in: " <> note]
    end
  end

  # WHO MIMI MAY EMAIL (EmailConsent, owner Sep 29 2026): the guest's own
  # address, or one at the hosts' school or workplace – never one a host typed
  # for somebody they answered for.
  defp consented(%{} = p, build),
    do: if(Autogenesis.EmailConsent.mailable?(p, Autogenesis.EmailConsent.host_domains(build)), do: p)

  defp consented(_, _), do: nil

  @doc """
  Has this guest already had a confirmation for this event? What the delayed
  "link back" asks before sending, so an answer's confirmation is never
  followed by a second, vaguer email.
  """
  def sent?(build_id, token) when is_integer(build_id) and is_binary(token),
    do: is_map(Sandbox.Store.get_raw(build_id, store_key(token), nil))

  def sent?(_, _), do: false

  defp mark_sent(build_id, token),
    do: Sandbox.Store.put_quiet(build_id, store_key(token), %{"at" => DateTime.to_iso8601(DateTime.utc_now())})

  defp store_key(token), do: "guest_confirmed:" <> token

  defp present(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> t
    end
  end

  defp present(_), do: nil

  defp safe(fun) do
    fun.()
  rescue
    _ -> nil
  end
end
