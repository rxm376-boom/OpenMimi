defmodule Autogenesis.Accounts.UserNotifier do
  import Swoosh.Email

  alias Autogenesis.Mailer
  alias Autogenesis.Accounts.User

  # The brand wordmark as styled text. Custom fonts don't render reliably in
  # email and hosted images can fail to load, so this is plain bold-italic text —
  # always readable. (Requests Montserrat with a system fallback for the few
  # clients that support web fonts.)
  @mimi_wordmark_style "font-family:'Montserrat',-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;font-weight:900;font-style:italic;color:inherit;letter-spacing:0;"

  # Delivers a multipart email: the HTML part shows a branded "button" (so the
  # raw token URL is the link TARGET, never the visible text), and the text part
  # is a plain-text fallback for clients that don't render HTML. Both are sent as
  # multipart/alternative; HTML-capable clients show the button, the rest show
  # the readable fallback.
  defp deliver(recipient, subject, text, html, opts \\ []) do
    email =
      new()
      |> to(recipient)
      |> from({sender_name(Keyword.get(opts, :from_name)), Mailer.sender_address()})
      |> subject(subject)
      |> text_body(text)
      |> html_body(html)
      |> maybe_attach_ics(Keyword.get(opts, :ics))
      |> maybe_unsubscribe_headers(Keyword.get(opts, :unsubscribe_url))
      |> maybe_reply_to(Keyword.get(opts, :reply_to))

    # The steward account's address is on the reserved `.invalid` TLD and no
    # inbox exists behind it (`Accounts.steward!/0`): never hand it to the
    # provider, where every try is a bounce on the sending domain's record.
    if steward_address?(recipient) do
      {:ok, email}
    else
      with {:ok, _metadata} <- Mailer.deliver(email) do
        {:ok, email}
      end
    end
  end

  # UX-AUDIT H4: an invitation from a stranger called "Mimi" reads as spam.
  # The host's name goes on the sender line ("Sam via Mimi"), the address stays
  # ours – deliverability and replies are the platform's, never the host's
  # own mailbox. Stripped to one short plain line: it is a mail header.
  defp sender_name(host) when is_binary(host) do
    case host |> String.replace(~r/[\r\n"<>]/, "") |> String.trim() |> String.slice(0, 40) do
      "" -> "Mimi"
      name -> name <> " via Mimi"
    end
  end

  defp sender_name(_), do: "Mimi"

  defp steward_address?(recipient) when is_binary(recipient),
    do: Autogenesis.Accounts.UserEmail.normalize(recipient) == Autogenesis.Accounts.steward_email()

  defp steward_address?(_), do: false

  # THE HEALTH OF THE SENDING DOMAIN (Sep 18 2026). Gmail and Yahoo require a
  # bulk sender to carry a one-click unsubscribe in the HEADERS (RFC 8058),
  # not just a link in the footer, and they read a missing one as a reason to
  # file the mail – ours, and every invitation after it – as spam. Every
  # email that goes to a list (blasts, reminders, chat digests, alerts) now
  # carries it; the POST lands on the same page the footer link opens.
  defp maybe_unsubscribe_headers(email, url) when is_binary(url) and url != "" do
    email
    |> header("List-Unsubscribe", "<#{url}>")
    |> header("List-Unsubscribe-Post", "List-Unsubscribe=One-Click")
  end

  defp maybe_unsubscribe_headers(email, _), do: email

  # UX-AUDIT M2: where a guest's Reply goes – into Mimi, or the host's own
  # inbox (`Autogenesis.EmailReplies.reply_to/2`). Absent, as before.
  defp maybe_reply_to(email, addr) when is_binary(addr) and addr != "", do: reply_to(email, addr)
  defp maybe_reply_to(email, _), do: email

  # GAP-PLAN E2: an invite carries the event as a calendar entry.
  defp maybe_attach_ics(email, {filename, ics}) when is_binary(ics) and ics != "" do
    attachment(
      email,
      Swoosh.Attachment.new({:data, ics}, filename: filename, content_type: "text/calendar")
    )
  rescue
    _ -> email
  end

  defp maybe_attach_ics(email, _), do: email

  # Same as deliver/4 but returns the PROVIDER metadata (Resend's message id)
  # so the auth attempt can be correlated with delivery webhooks. Only the
  # login path needs this; other mails keep the legacy return shape.
  defp deliver_returning_meta(recipient, subject, text, html) do
    email =
      new()
      |> to(recipient)
      |> from({"Mimi", Mailer.sender_address()})
      |> subject(subject)
      |> text_body(text)
      |> html_body(html)

    if steward_address?(recipient), do: {:error, :steward}, else: Mailer.deliver(email)
  end

  @doc """
  Deliver instructions to update a user email.
  """
  def deliver_update_email_instructions(user, url) do
    deliver(
      user.email,
      "Update your Mimi email",
      text_email("confirm the change to your account email", url),
      html_email(
        heading: "Update your email",
        intro: "Use the button below to confirm the change to your Mimi account email.",
        button: "Update email",
        url: url
      )
    )
  end

  @doc """
  Deliver a fired-notification alert by email (the "email" delivery channel).
  Reuses the branded HTML template; the alert text is the body and the button
  opens the app.
  """
  def deliver_notification(email, subject, message, unsubscribe_url \\ nil, opts \\ []) do
    has_unsub = is_binary(unsubscribe_url) and unsubscribe_url != ""

    # UX-AUDIT-2 H2: every account email went out as "an alert you set up",
    # with an "Open Mimi" button to the home screen and — in the HTML — the
    # sign-in email's "this link expires shortly and can only be used once".
    # An invitation, a countdown, a host's message and a call-off all wore it.
    # The email now says what it is about and why it came:
    #
    #   * `:build` – the event it is about. The button opens THAT event, not
    #     Mimi's front door (the web app is signed in, so the address lands).
    #   * `:why` – `:alert` (a rule this person wrote), `:host` (their own
    #     event talking to them), `:guest` (an event they are on), or nil.
    #   * `:reply_to`, `:ics` – as on the participant path.
    build = Keyword.get(opts, :build)
    # A caller may name its own button (a decision link, ASSISTANT-BLUEPRINT
    # §3.6); otherwise it opens the event.
    {label, url} = Keyword.get(opts, :button) || event_button(build)
    why = why_line(Keyword.get(opts, :why), build)

    html_opts = [
      heading: subject,
      intro: message,
      chat_line: Keyword.get(opts, :chat_line),
      button: label,
      url: url,
      # An alert ABOUT an event wears the event, not Mimi.
      header_image: Keyword.get(opts, :header_image),
      note: why,
      from_mimi: Keyword.get(opts, :from_mimi, false)
    ]

    html_opts = if has_unsub, do: html_opts ++ [unsubscribe_url: unsubscribe_url], else: html_opts

    deliver(
      email,
      subject,
      """
      #{message}
      #{chat_text(Keyword.get(opts, :chat_line))}
      #{label}: #{url}

      #{why}#{if has_unsub, do: "\nStop these emails: #{unsubscribe_url}", else: ""}
      """,
      html_email(html_opts),
      unsubscribe_url: unsubscribe_url,
      reply_to: Keyword.get(opts, :reply_to),
      ics: Keyword.get(opts, :ics) || notice_ics(email, :account)
    )
  end

  # UX-AUDIT-4 H2: a change, call-off or back-on notice's email carries this
  # recipient's updated calendar entry (`Announce.notice_ics/2`, nil outside
  # a notice). Never the reason an email fails.
  defp notice_ics(email, as) do
    Autogenesis.Announce.notice_ics(email, as)
  rescue
    _ -> nil
  end

  # Point at the WEB app (mimi.example), NOT the API endpoint
  # (api.mimi.example / the Phoenix Endpoint URL). Same config the in-app
  # share links use, so dev points at the local web origin too.
  defp event_button(%{title: t} = build) do
    url =
      case Autogenesis.Addresses.url_for(build) do
        u when is_binary(u) and u != "" -> u
        _ -> web_base_url()
      end

    title = if is_binary(t) and String.trim(t) != "", do: String.trim(t), else: "the event"
    {open_label(build, title), url}
  rescue
    _ -> {"Open Mimi", web_base_url()}
  end

  defp event_button(_), do: {"Open Mimi", web_base_url()}

  # "Open Friendsgiving" – in the host's words (UX-AUDIT-4 L3: `Words`
  # "email.open_button"); the event's name is cut to fit a button either way.
  defp open_label(build, title) do
    Autogenesis.Words.text(build, "email.open_button", %{"title" => String.slice(title, 0, 40)})
  rescue
    _ -> "Open #{String.slice(title, 0, 40)}"
  end

  defp why_line(:alert, _), do: "You're receiving this because you set up this alert in Mimi."
  defp why_line(:invited, %{title: t}) when is_binary(t), do: "You're receiving this because you were invited to #{t}."
  defp why_line(:host, %{title: t}) when is_binary(t), do: "You're receiving this because you're hosting #{t} on Mimi."
  defp why_line(:guest, %{title: t}) when is_binary(t), do: "You're receiving this because you're on the list for #{t}."
  defp why_line(_, %{title: t}) when is_binary(t), do: "You're receiving this about #{t} on Mimi."
  defp why_line(_, _), do: "You're receiving this because you have a Mimi account."

  @doc """
  Group announcement to an account-less PARTICIPANT. Same branded template, but
  with a working unsubscribe link in the footer (CAN-SPAM/CASL). `unsubscribe_url`
  suppresses that person's email when opened.
  """
  def deliver_participant_notification(email, subject, message, unsubscribe_url, opts \\ []) do
    # GAP-PLAN B3: when the caller knows the event, the button is the guest's
    # claim-code rejoin link into THAT event ("Open Friendsgiving"), not the
    # Mimi front door — every delivery is a re-entry point.
    {label, url} =
      case Keyword.get(opts, :rejoin) do
        {title, url} when is_binary(url) and url != "" ->
          t = if is_binary(title) and String.trim(title) != "", do: String.trim(title), else: "the event"
          {open_label(Keyword.get(opts, :build), t), url}

        _ ->
          {"Open Mimi", web_base_url()}
      end

    # UX-AUDIT-4 M3: the chase – to somebody who hasn't answered – carries the
    # same three answer buttons the invitation does (`:answers`, from
    # `Invites.answer_links/2`), in the host's words for `:build`.
    answers = answer_buttons(Keyword.get(opts, :build), Keyword.get(opts, :answers))

    deliver(
      email,
      subject,
      """
      #{message}
      #{chat_text(Keyword.get(opts, :chat_line))}#{answers_text(answers)}
      #{label}: #{url}

      #{Keyword.get(opts, :note) || "You're receiving this because you joined this event on Mimi."}
      Unsubscribe from these emails: #{unsubscribe_url}
      """,
      html_email(
        heading: subject,
        intro: message,
        chat_line: Keyword.get(opts, :chat_line),
        from_mimi: Keyword.get(opts, :from_mimi, false),
        button: label,
        answers: answers,
        url: url,
        unsubscribe_url: unsubscribe_url,
        header_image: Keyword.get(opts, :header_image),
        # A change of plan can reach somebody who unsubscribed (see
        # Participants.with_contact/2). When it does, the mail has to say so —
        # an unexplained email after unsubscribing reads as the unsubscribe
        # having failed, which costs more trust than the message buys.
        #
        # The fallback also retires a live wrongness: html_email's DEFAULT note
        # is a login link's disclaimer ("this link expires shortly and can only
        # be used once"), which was going out on the bottom of every blast and
        # is false of all of them. The invite path was fixed for this reason;
        # the participant path never was.
        note:
          Keyword.get(opts, :note) ||
            "You're receiving this because you joined this event on Mimi."
      ),
      unsubscribe_url: unsubscribe_url,
      reply_to: Keyword.get(opts, :reply_to),
      ics: Keyword.get(opts, :ics) || notice_ics(email, :participant)
    )
  end

  @doc """
  Invite an account-less person to a build by email. The button opens the app
  with their invite code so they can join without signing up.
  """
  def deliver_participant_invite(email, app_title, url, opts \\ []) do
    title = if is_binary(app_title) and app_title != "", do: app_title, else: "an event on Mimi"

    # PAST-PLAN §6: `past: true` when the event is a RECORD of something that
    # already happened. "You're invited to X" is the wrong sentence to send
    # somebody who was already there, and "Join now" is the wrong button.
    #
    # The copy deliberately does NOT promise a photo box: whether this event
    # has one is `Memories.home?/1`'s question, the page answers it by drawing
    # the drop or not, and threading it through the mailer would put the
    # promise somewhere that cannot check it.
    past? = Keyword.get(opts, :past, false) == true

    # IN THE HOST'S WORDS since Sep 17 2026 (`Autogenesis.Words`
    # "invite.email.*"): `:build` is the event, and without one these are
    # Mimi's defaults, the same sentences as before.
    # UX-AUDIT H4: who, when and where, as slots the host can move.
    host = Keyword.get(opts, :host)

    vars = %{
      "title" => title,
      "host" => if(is_binary(host) and String.trim(host) != "", do: host, else: "Your host"),
      "date_and_time" => Keyword.get(opts, :date_and_time),
      "place" => Keyword.get(opts, :place)
    }

    words = fn id -> Autogenesis.Words.text(Keyword.get(opts, :build), id, vars) end

    # UX-AUDIT-3 M3: a co-host invitation says so, and says how to take it –
    # the host tools need an account with THIS address.
    cohost? = Keyword.get(opts, :cohost, false) == true and not past?

    subject =
      words.(
        cond do
          cohost? -> "invite.cohost.subject"
          past? -> "invite.email.past.subject"
          true -> "invite.email.subject"
        end
      )

    intro =
      words.(
        cond do
          cohost? -> "invite.cohost.intro"
          past? -> "invite.email.past.intro"
          true -> "invite.email.intro"
        end
      )

    # UX-AUDIT-4 L3: the button and the small print are the host's words too.
    button =
      words.(
        cond do
          past? -> "invite.email.past.button"
          cohost? -> "invite.cohost.button"
          true -> "invite.email.button"
        end
      )

    # UX-AUDIT-4 M3: Going · Maybe · Can't make it, each opening the event
    # with that answer picked – never on a record (nothing to answer) or a
    # co-host ask (a different yes, taken by signing in).
    answers =
      if past? or cohost?,
        do: [],
        else: answer_buttons(Keyword.get(opts, :build), Keyword.get(opts, :answers))

    # UX-AUDIT-6 H1: every invitation carries the host-wide stop, in the
    # footer and as the one-click header a mail client offers.
    stop_url = Keyword.get(opts, :stop_url)
    stop_label = if is_binary(stop_url), do: "Stop hearing from #{vars["host"]}"

    # A co-host signs in to take the host tools (walk, Journey 14: the email
    # said "sign in with this email" over "no account needed").
    open_line = if cohost?, do: "Open it here: #{url}", else: "Open it here (no account needed): #{url}"

    text = """
    #{intro}
    #{answers_text(answers)}
    #{open_line}
    #{if stop_label, do: "\n#{stop_label}: #{stop_url}", else: ""}
    """

    deliver(
      email,
      subject,
      text,
      html_email(
        heading: subject,
        intro: intro,
        button: button,
        answers: answers,
        url: url,
        header_image: Keyword.get(opts, :header_image),
        note: esc(words.("invite.email.note")),
        unsubscribe_url: stop_url,
        unsubscribe_label: stop_label
      ),
      ics: Keyword.get(opts, :ics),
      from_name: host,
      reply_to: Keyword.get(opts, :reply_to),
      unsubscribe_url: stop_url
    )
  end

  @doc """
  UX-AUDIT-6 H1 – a host's new event, to somebody who follows them. `opts`:
  `:subject`, `:intro` (the event's words, `Words` "follow.news.*"), `:button`,
  `:url`, `:header_image`, `:host`, `:stop_url` (the host-wide stop, in the
  footer and the one-click header).
  """
  def deliver_follower_news(email, opts) do
    subject = Keyword.fetch!(opts, :subject)
    intro = Keyword.fetch!(opts, :intro)
    url = Keyword.fetch!(opts, :url)
    button = Keyword.get(opts, :button) || "Open it"
    host = Keyword.get(opts, :host)
    stop_url = Keyword.get(opts, :stop_url)
    stop_label = "Stop hearing from #{host || "this host"}"

    deliver(
      email,
      subject,
      """
      #{intro}

      #{button}: #{url}

      You're getting this because you asked to hear about #{host || "this host"}'s events on Mimi.
      #{stop_label}: #{stop_url}
      """,
      html_email(
        heading: subject,
        intro: esc(intro),
        button: button,
        url: url,
        header_image: Keyword.get(opts, :header_image),
        note: esc("You're getting this because you asked to hear about #{host || "this host"}'s events on Mimi."),
        unsubscribe_url: stop_url,
        unsubscribe_label: stop_label
      ),
      from_name: host,
      unsubscribe_url: stop_url
    )
  end

  @doc """
  UX-AUDIT-6 H1 – confirm a sign-up typed on a host's public page. Mimi
  speaking (like a sign-in email), because nobody has been told anything by
  the host yet: an address only follows once its owner taps this.
  """
  def deliver_follow_confirmation(email, opts) do
    host = Keyword.get(opts, :host) || "this host"
    url = Keyword.fetch!(opts, :url)
    stop_url = Keyword.get(opts, :stop_url)

    deliver(
      email,
      "Hear about #{host}'s next events?",
      """
      Somebody – hopefully you – asked to hear about #{host}'s events on Mimi.

      Yes, tell me: #{url}

      If it wasn't you, ignore this and nothing more will come.
      """,
      html_email(
        heading: "Hear about #{host}'s next events?",
        intro: esc("Somebody – hopefully you – asked to hear about #{host}'s events on Mimi. Tap to confirm."),
        button: "Yes, tell me",
        url: url,
        note: "If it wasn't you, ignore this and nothing more will come."
      ),
      unsubscribe_url: stop_url
    )
  end

  @doc """
  UX-AUDIT M1 — a guest's answer, confirmed (`Autogenesis.GuestConfirm`).

  Replaces the "You're in! 🎉 / rejoin code" email that went out the moment
  a guest typed their address, before their answer was even sent. `intro` is
  already the host's words for what actually happened; the button is the
  event's address WITH the claim code, so it opens their place on any device,
  signed in or not. The code also rides the note, typed-in form, for the one
  person who opens the event somewhere a link will not follow them.
  """
  def deliver_guest_confirmation(email, title, intro, url, opts \\ []) do
    code = Keyword.get(opts, :code)
    # UX-AUDIT-4 L3: in the host's words when the caller passes the event.
    button = Autogenesis.Words.text(Keyword.get(opts, :build), "rsvp.email.button")

    code_line =
      if is_binary(code) and code != "",
        do: "On another device, the link does it – or enter the code #{code}.",
        else: "The link brings you back on any device."

    # UX-AUDIT-7 H1 — THE DOOR CODE, WHERE IT SURVIVES.
    #
    # A guest's check-in code lived only in the live channel payload, drawn
    # from `svc.rsvp['check_in']`, so a guest who could not join the channel
    # had no QR and no short code to read out – at a basement bar, a barn, a
    # festival field, a hall with 300 people on one access point. The one place
    # in the whole product where the connection is least likely to be there is
    # the one place that cannot wait a minute for a better one.
    #
    # So it also goes in the email they already have, which is the guest's way
    # back in anyway. It is derived from the event and their member key, so
    # putting it here costs nothing to generate and nothing to store.
    door = Keyword.get(opts, :check_in_code)

    door_line =
      if is_binary(door) and door != "",
        do: "Your check-in code for the door: #{door}. Screenshot this – it works with no signal.",
        else: nil

    # The calendar file is said only when one rides: the host's words used to
    # promise it, and an event with no date yet attaches none (walk, Journey
    # 34: "You're going – Date to be picked … The calendar file is attached",
    # with nothing attached).
    calendar_line = if Keyword.get(opts, :ics), do: "The calendar file is attached."

    deliver(
      email,
      title,
      """
      #{intro}

      #{button}: #{url}

      #{Enum.join(Enum.reject([calendar_line, code_line], &is_nil/1), " ")}
      #{door_line || ""}
      """,
      html_email(
        heading: title,
        intro: intro,
        button: button,
        url: url,
        header_image: Keyword.get(opts, :header_image),
        door_code: door,
        accent: safe_accent(Keyword.get(opts, :build)),
        note: Enum.join(Enum.reject([calendar_line, code_line], &is_nil/1), " ")
      ),
      ics: Keyword.get(opts, :ics),
      from_name: Keyword.get(opts, :from_name),
      reply_to: Keyword.get(opts, :reply_to)
    )
  end

  # The event's own accent, "#rrggbb", or nil – an email about an event wears it.
  defp safe_accent(%{} = build) do
    case Autogenesis.ShareCard.accent_of(build) do
      "#" <> hex = a when byte_size(hex) == 6 -> a
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp safe_accent(_), do: nil

  @doc """
  Deliver sign-in instructions: a button (the magic link) AND a 6-digit code.

  The code is the reliability workhorse — it completes sign-in in whatever
  client the user is actually holding, no matter where (or whether) the link
  opens: scanner-eaten links, Gmail-on-iOS-opens-Chrome, cross-device reads.
  The code rides the SUBJECT line too, so it's readable from the notification
  shade without even opening the email.

  Returns the mailer's {:ok, provider_metadata} so the caller can store the
  provider message id for delivery webhooks.
  """
  def deliver_login_instructions(user, url, code \\ nil)

  def deliver_login_instructions(%User{confirmed_at: nil} = user, url, code),
    do: deliver_confirmation_instructions(user, url, code)

  def deliver_login_instructions(user, url, code),
    do: deliver_magic_link_instructions(user, url, code)

  defp deliver_magic_link_instructions(user, url, code) do
    subject = if code, do: "Your Mimi sign-in code: #{code}", else: "Log in to Mimi"

    deliver_returning_meta(
      user.email,
      subject,
      login_text_email(url, code),
      html_email(
        heading: "Log in to Mimi",
        intro:
          "Tap the button below to sign in – or, if you're already in the Mimi app, just enter this code there.",
        button: "Log in to Mimi",
        url: url,
        code: code
      )
    )
  end

  @doc """
  UX-AUDIT-3 (audit review, Sep 19 2026) — ADDING A SECOND ADDRESS TO AN
  ACCOUNT. The code goes to the address being ADDED, because arriving in that
  inbox is the whole proof; nothing here can sign anybody in, so there is no
  link, only a code the person types where they asked for it.
  """
  def deliver_add_email_code(email, code, name) do
    who = if is_binary(name) and name != "", do: name, else: "your Mimi account"

    deliver_returning_meta(
      email,
      "Your Mimi code: #{code}",
      """
      Add this address to #{who}?

      Enter this code in Mimi: #{code}

      It lasts 15 minutes. If you didn't ask for this, ignore this email –
      nothing changes and nobody is told your address.
      """,
      html_email(
        heading: "Add this address to Mimi",
        intro:
          "Enter this code in Mimi to add this address to #{esc(who)}. If you didn't ask for it, ignore this email – nothing changes.",
        code: code
      )
    )
  end

  @doc """
  TEAMS-PLAN §1 — THE DOMAIN DOOR'S CODE. Somebody with no account asked to
  come into an event open to everyone at their school or workplace; the code
  goes to the address they gave, because arriving in that inbox is the proof.
  Like adding an address, nothing here opens anything by itself – there is
  no button, only the code, typed where they asked for it. It rides the
  subject so it reads from the notification shade.
  """
  def deliver_door_code(email, code, title, domain) do
    event = if is_binary(title) and title != "", do: title, else: "the event"
    where = if is_binary(domain) and domain != "", do: domain, else: "your school or work"

    deliver_returning_meta(
      email,
      "Your code for #{event}: #{code}",
      """
      #{event} is open to everyone at #{where}.

      Enter this code where you asked for it: #{code}

      It lasts 30 minutes. If you didn't ask for this, ignore this email –
      nothing happens and nobody is told.
      """,
      html_email(
        heading: "Your code for #{esc(event)}",
        intro:
          "#{esc(event)} is open to everyone at #{esc(where)}. Enter this code where you asked for it. If you didn't ask for it, ignore this email – nothing happens.",
        code: code
      )
    )
  end

  defp deliver_confirmation_instructions(user, url, code) do
    subject =
      if code, do: "Welcome to Mimi – your code is #{code}", else: "Confirm your Mimi account"

    deliver_returning_meta(
      user.email,
      subject,
      login_text_email(url, code),
      html_email(
        heading: "Welcome to Mimi",
        intro:
          "Tap the button below to confirm your account and make your first event – or enter this code in the app.",
        button: "Confirm account",
        url: url,
        code: code
      )
    )
  end

  defp login_text_email(url, code) do
    code_block =
      if code do
        """

        Your 6-digit sign-in code (works right in the app):

            #{code}
        """
      else
        ""
      end

    """
    Hi,

    Thank you for using Mimi! Sign in using the link below:

    #{url}
    #{code_block}
    For your security, the link and code expire in 15 minutes.
    If you didn't request this email, you can safely ignore it.

    – The Mimi team
    """
  end

  # ---- bodies -------------------------------------------------------------

  # Plain-text fallback. Text clients can't hide a URL, so we keep it on its own
  # line where it's at least readable/clickable in most text clients.
  defp text_email(purpose, url) do
    """
    Hi,

    Thank you for using Mimi! You can #{purpose} using the link below:

    #{url}

    For your security, this link expires shortly and can only be used once.
    If you didn't request this email, you can safely ignore it.

    – The Mimi team
    """
  end

  # Branded HTML with a button. Table-based layout + inline styles for broad
  # email-client compatibility (Outlook/Gmail strip <style> blocks). The visible
  # text is the button label; the token URL only appears as the href and as a
  # small muted fallback for the minority of clients that block buttons.
  defp html_email(opts) do
    raw_heading = Keyword.fetch!(opts, :heading)

    code_html =
      case Keyword.get(opts, :code) do
        c when is_binary(c) and c != "" ->
          """
          <div style="margin:0 0 24px;padding:18px 0;background:#f4f7fa;border-radius:12px;text-align:center;">
            <div style="font-size:12px;letter-spacing:.08em;text-transform:uppercase;color:#71717a;margin-bottom:6px;">In the app? Enter this code</div>
            <div style="font-size:32px;font-weight:800;letter-spacing:.35em;color:#18181b;font-family:'SF Mono',Menlo,Consolas,monospace;padding-left:.35em;">#{c}</div>
          </div>
          """

        _ ->
          ""
      end

    # THE DOOR CODE AS THE THING IT IS (walk, Journey 35): it sat in grey
    # small print at the foot, where nobody finds it at the door.
    door_html =
      case Keyword.get(opts, :door_code) do
        c when is_binary(c) and c != "" ->
          """
          <div style="margin:0 0 24px;padding:16px 0;background:#f4f7fa;border-radius:12px;text-align:center;">
            <div style="font-size:12px;letter-spacing:.08em;text-transform:uppercase;color:#71717a;margin-bottom:6px;">Your code for the door</div>
            <div style="font-size:28px;font-weight:800;letter-spacing:.25em;color:#18181b;font-family:'SF Mono',Menlo,Consolas,monospace;padding-left:.25em;">#{esc(c)}</div>
            <div style="font-size:12px;color:#71717a;margin-top:6px;">Screenshot this – it works with no signal.</div>
          </div>
          """

        _ ->
          ""
      end

    # VISUAL-PLAN §2: an INVITE leads with the event, not with Mimi. When a
    # header image is passed, the event's own card takes the top of the email
    # and the sky-blue Mimi band steps aside — the recipient is being invited
    # to an occasion, not introduced to a product. Mimi is still named by the
    # sender address and the footer, which is where attribution belongs once
    # someone is actually reading.
    #
    # Every other email keeps the band: those really are Mimi speaking.
    header_row = header_html(Keyword.get(opts, :header_image))
    heading = with_mimi_wordmark(raw_heading)
    intro = opts |> Keyword.fetch!(:intro) |> with_mimi_wordmark() |> with_mimi_star(Keyword.get(opts, :from_mimi))
    # A CODE-ONLY email (adding an address, the domain door) has no button and
    # no link: nothing in it opens anything. It used to be required here, so
    # those emails raised before they were sent (found Sep 29 2026).
    button =
      case Keyword.get(opts, :button) do
        b when is_binary(b) and b != "" -> b |> esc() |> with_mimi_wordmark()
        _ -> nil
      end
    url = Keyword.get(opts, :url)

    # THE EVENT'S OWN COLOUR on an email about it (walk, Journey 35: a race's
    # "You're in" button was house sky-blue under an orange race), with the
    # ink that reads on it. No accent passed: the house button, as it was.
    {btn_bg, btn_ink} =
      case Keyword.get(opts, :accent) do
        "#" <> hex = a when byte_size(hex) == 6 -> {a, Autogenesis.Motif.Palette.ink_on(a)}
        _ -> {"#87CEEB", "#ffffff"}
      end

    # UX-AUDIT-4 M3: with answer buttons, THEY are the email's buttons and the
    # event's own link steps down to a line of text under them – one row of
    # three is a question, a fourth button beside it would be noise.
    button_html =
      case Keyword.get(opts, :answers) do
        _ when is_nil(button) or is_nil(url) ->
          ""

        [_ | _] = answers ->
          answers_html(answers) <>
            ~s(<p style="margin:14px 0 0;font-size:14px;"><a href="#{url}" target="_blank" rel="noopener" style="color:#3f97bd;font-weight:600;text-decoration:none;">#{button}</a></p>)

        _ ->
          """
          <table role="presentation" cellpadding="0" cellspacing="0">
            <tr>
              <td style="border-radius:10px;background-color:#{btn_bg};">
                <a href="#{url}" target="_blank" rel="noopener" style="display:inline-block;padding:13px 30px;font-size:15px;font-weight:700;color:#{btn_ink};text-decoration:none;border-radius:10px;">#{button}</a>
              </td>
            </tr>
          </table>
          """
      end

    # The link spelled out under the button – nothing to spell out without one.
    fallback_link_html =
      if button_html == "" do
        ""
      else
        """
        <tr>
          <td style="padding:24px 40px 0;">
            <p style="margin:0 0 6px;font-size:12px;color:#a1a1aa;">If the button doesn't work, paste this link into your browser:</p>
            <p style="margin:0;font-size:12px;word-break:break-all;"><a href="#{url}" style="color:#{btn_bg};">#{url}</a></p>
          </td>
        </tr>
        """
      end

    # The default is a LOGIN link's disclaimer and is simply false on an
    # invitation, whose link neither expires shortly nor works once. Callers
    # whose link behaves differently say so.
    note =
      Keyword.get(
        opts,
        :note,
        if(button_html == "",
          do: "If you didn't request it, you can safely ignore this email.",
          else:
            "For your security, this link expires shortly and can only be used once. " <>
              "If you didn't request it, you can safely ignore this email."
        )
      )

    unsubscribe_html =
      case {Keyword.get(opts, :unsubscribe_url), Keyword.get(opts, :unsubscribe_label)} do
        # UX-AUDIT-6 H1: a HOST-wide stop ("Stop hearing from Sam") says whose
        # mail it stops, because it is wider than one event.
        {u, label} when is_binary(u) and u != "" and is_binary(label) and label != "" ->
          ~s(<p style="margin:12px 0 0;font-size:12px;color:#a1a1aa;"><a href="#{u}" style="color:#87CEEB;">#{esc(label)}</a></p>)

        {u, _} when is_binary(u) and u != "" ->
          ~s(<p style="margin:12px 0 0;font-size:12px;color:#a1a1aa;">Don't want these emails? <a href="#{u}" style="color:#87CEEB;">Unsubscribe</a>.</p>)

        _ ->
          ""
      end

    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1.0" />
        <title>#{raw_heading}</title>
      </head>
      <body style="margin:0;padding:0;background-color:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background-color:#f4f4f7;padding:32px 12px;">
          <tr>
            <td align="center">
              <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background-color:#ffffff;border-radius:16px;box-shadow:0 1px 4px rgba(0,0,0,0.06);">
                #{header_row}
                <tr>
                  <td style="padding:28px 40px 0;">
                    <h1 style="margin:0 0 12px;font-size:20px;font-weight:700;color:#18181b;">#{heading}</h1>
                    <p style="margin:0 0 24px;font-size:15px;line-height:1.5;color:#52525b;white-space:pre-line;">#{String.trim(intro)}</p>
                    #{chat_html(Keyword.get(opts, :chat_line))}
                  </td>
                </tr>
                <tr>
                  <td style="padding:0 40px;">
                    #{door_html}
                    #{code_html}
                    #{button_html}
                  </td>
                </tr>
                #{fallback_link_html}
                <tr>
                  <td style="padding:28px 40px 36px;">
                    <hr style="border:none;border-top:1px solid #ececf1;margin:0 0 16px;" />
                    <p style="margin:0;font-size:12px;line-height:1.5;color:#a1a1aa;">#{note}</p>
                    #{unsubscribe_html}
                  </td>
                </tr>
              </table>
              <p style="margin:20px 0 0;font-size:11px;color:#c4c4cc;">© #{mimi_wordmark()} · mimi.example</p>
            </td>
          </tr>
        </table>
      </body>
    </html>
    """
  end

  # UX-AUDIT-4 M3 — the answer buttons, `[{answer, label, url}]` in button
  # order, labels in the host's words for `build` ("invite.email.going" …).
  # [] unless all three links are there: a row of two would be a different
  # question.
  defp answer_buttons(build, %{} = links) do
    buttons =
      Autogenesis.Invites.email_answers()
      |> Enum.map(&{&1, Map.get(links, &1)})
      |> Enum.filter(fn {_, url} -> is_binary(url) and url != "" end)
      |> Enum.map(fn {answer, url} -> {answer, Autogenesis.Words.text(build, "invite.email." <> answer), url} end)

    if length(buttons) == length(Autogenesis.Invites.email_answers()), do: buttons, else: []
  rescue
    _ -> []
  end

  defp answer_buttons(_, _), do: []

  # The plain-text part: one line per answer, each its own link.
  # WHAT'S NEW IN THE CHAT (Sep 29 2026): the chat no longer emails, so an
  # event's email says how much is new there (`ChatDelivery.chat_line/1`).
  defp chat_text(line) when is_binary(line) and line != "", do: "\n#{line}\n"
  defp chat_text(_), do: ""

  defp chat_html(line) when is_binary(line) and line != "",
    do: ~s(<p style="margin:-12px 0 24px;font-size:14px;line-height:1.5;color:#71717a;">#{esc(line)}</p>)

  defp chat_html(_), do: ""

  defp answers_text([]), do: ""

  defp answers_text(buttons) do
    "\n" <> Enum.map_join(buttons, "\n", fn {_, label, url} -> "#{label}: #{url}" end) <> "\n"
  end

  # Three buttons in one row. A table with a cell per button and `bgcolor`
  # beside the inline background is what Outlook's Word engine honours;
  # `display:block` on the link makes the whole cell the target in Gmail and
  # Apple Mail. Going is the filled one, the other two are outlined, and each
  # cell takes a third of the column so "Can't make it" wraps inside its own
  # cell on a narrow device instead of pushing the row wide.
  defp answers_html(buttons) do
    cells =
      buttons
      |> Enum.map(fn {answer, label, url} ->
        {bg, fg, border} =
          if answer == "going",
            do: {"#87CEEB", "#ffffff", "#87CEEB"},
            else: {"#ffffff", "#18181b", "#d4d4d8"}

        ~s(<td width="32%" align="center" valign="middle" bgcolor="#{bg}" style="border-radius:10px;background-color:#{bg};border:1px solid #{border};">) <>
          ~s(<a href="#{url}" target="_blank" rel="noopener" style="display:block;padding:12px 6px;font-size:15px;font-weight:700;line-height:1.25;color:#{fg};text-decoration:none;border-radius:10px;">#{label |> esc() |> with_mimi_wordmark()}</a>) <>
          "</td>"
      end)
      |> Enum.intersperse(~s(<td width="2%" style="font-size:0;line-height:0;">&nbsp;</td>))
      |> Enum.join("\n")

    """
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0">
      <tr>
    #{cells}
      </tr>
    </table>
    """
  end

  # Words a host may change reach the HTML escaped: a label is text, never markup.
  defp esc(s) when is_binary(s), do: s |> Plug.HTML.html_escape() |> IO.iodata_to_binary()
  defp esc(s), do: s

  # The event's own share card, full-bleed across the top of the email.
  #
  # Rasterized on the server and served from a signed URL, because SVG in email
  # is unreliable across clients and an inline (CID) attachment is not something
  # every provider forwards. `max-width:100%` and the explicit width attribute
  # are what keep it from overflowing the 480px column on a device.
  defp header_html(url) when is_binary(url) and url != "" do
    """
    <tr>
      <td style="padding:0;border-radius:16px 16px 0 0;overflow:hidden;line-height:0;">
        <img src="#{url}" width="480" alt=""
             style="display:block;width:100%;max-width:100%;height:auto;border:0;border-radius:16px 16px 0 0;" />
      </td>
    </tr>
    """
  end

  defp header_html(_) do
    """
    <tr>
      <td style="background-color:#87CEEB;padding:28px 40px;border-radius:16px 16px 0 0;">
        <div style="font-size:30px;#{@mimi_wordmark_style}color:#ffffff;">Mimi</div>
      </td>
    </tr>
    """
  end

  # THE MIMI STAR beside words she wrote (owner, Sep 24 2026): the calm star
  # in its disc, leading the intro that opens "Mimi, for Sam:". Only when the
  # caller says the words are hers (`Attribution.from_mimi?/1`) – never read
  # off the text, which a host or a guest could have typed.
  defp with_mimi_star(intro, true) do
    ~s(<img src="#{Autogenesis.Attribution.mimi_star_url()}" width="28" height="28" alt="" ) <>
      ~s(style="display:inline-block;width:28px;height:28px;border:0;border-radius:14px;vertical-align:middle;margin:0 8px 3px 0;" />) <>
      intro
  end

  defp with_mimi_star(intro, _), do: intro

  defp with_mimi_wordmark(value) when is_binary(value) do
    # The product's name, not a person's: "Mimi user" (an account with no name
    # yet) was set as "*Mimi* user" in every host email (walk, Journey 14).
    String.replace(value, ~r/\bMimi\b(?! user)/u, mimi_wordmark())
  end

  defp mimi_wordmark do
    ~s(<span style="#{@mimi_wordmark_style}">Mimi</span>)
  end

  # Base URL of the Flutter WEB app (where users actually land), not the API
  # endpoint. Same config the in-app share links use; dev points at the local
  # web origin.
  defp web_base_url do
    Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")
  end
end
