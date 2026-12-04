defmodule Autogenesis.Invites do
  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.{Build, Collaborator, Invite, Participant}

  @doc "Which of these events have yet to receive an invite, a member, or an outside visit?"
  def awaiting_first_invite([]), do: MapSet.new()

  def awaiting_first_invite(ids) do
    from(b in Build,
      as: :event,
      where: b.id in ^ids and b.visibility in ["private", "link"],
      where: b.share_with == "none" and b.open_to_ids == [] and is_nil(b.team_id),
      where: is_nil(b.first_outside_open_at) and is_nil(b.cancelled_at),
      where: not exists(from i in Invite, where: i.build_id == parent_as(:event).id, select: 1),
      where: not exists(from p in Participant, where: p.build_id == parent_as(:event).id, select: 1),
      where: not exists(from c in Collaborator,
        where: c.build_id == parent_as(:event).id and c.user_id != parent_as(:event).owner_id,
        select: 1
      ),
      select: b.id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  OCCASION-PLAN §3 — THE ONE PLACE the question "may this person invite
  somebody" is answered.

  Three handlers each carried the same inline rule (`build.owner_id ==
  user_id or Sandbox.collaborator?(...)`), so the host could not tighten it
  and there was nowhere to put a policy. `invite_policy` on the build:

    * `"members"` (the app's "guests can invite") — the hosts and everyone
      ON THE LIST (`Sandbox.admitted_member?/2`): invited, approved, a
      redeemed code, and – since Sep 16 2026, the owner's call – a signed-in
      guest who came by the link and took part, while the link is open. The
      risk the Sep 2026 hardening closed (one vote through a forwarded link,
      then invitations in the event's name) is held by a DAILY CAP on what a
      link guest sends (`@link_guest_daily`, in `send/4`), and a host who
      does not want it sets `"hosts"`.
    * `"hosts"` — the owner and co-hosts only.

  An account id is required either way: `Invite.sender_id` is an integer FK,
  so a token participant cannot be the sender of an invite. That is a
  schema fact, not a policy — worth knowing before promising a guest they
  can bring someone.
  """
  def may_invite?(build, user_id)

  def may_invite?(%{} = build, user_id) when is_integer(user_id) do
    cond do
      build.owner_id == user_id -> true
      Autogenesis.Sandbox.cohost?(build.id, user_id) -> true
      Map.get(build, :invite_policy) == "hosts" -> false
      true -> Autogenesis.Sandbox.admitted_member?(build, user_id)
    end
  rescue
    _ -> false
  end

  def may_invite?(_, _), do: false

  @doc """
  Invite every friend at once — the quick-add, not a new capability: each one
  goes through `send/4` and is refused there for the same reasons a single
  invite would be (already invited, already a member, themselves).

  Returns `{:ok, %{sent:, skipped:}}`. Skips rather than fails, because the
  common case for a bulk invite is that some of them are already in, and an
  error for that would make the button useless the second time it is
  pressed. Capped, so one tap can never turn into an unbounded mail run.
  """
  @friend_invite_cap 100

  def invite_friends(build, user_id) when is_integer(user_id) do
    if may_invite?(build, user_id) do
      friends =
        user_id
        |> Autogenesis.Social.friend_ids()
        |> Enum.take(@friend_invite_cap)

      {sent, skipped} =
        Enum.reduce(friends, {0, 0}, fn fid, {ok, no} ->
          case Autogenesis.Accounts.get_user(fid) do
            %{email: email} when is_binary(email) ->
              case send(build.id, user_id, email) do
                {:ok, _} -> {ok + 1, no}
                _ -> {ok, no + 1}
              end

            _ ->
              {ok, no + 1}
          end
        end)

      {:ok, %{sent: sent, skipped: skipped}}
    else
      {:error, "Only the host can invite people to this event."}
    end
  end

  def invite_friends(_, _), do: {:error, "Sign in to invite your friends."}

  # UX-AUDIT M7 (owner, Sep 18 2026: "putting a limit of 20 seems wrong").
  # A small business's guest list IS its customer list, and 20 per file meant
  # a 150-name list was eight uploads over a quarter of an hour. What the cap
  # was really protecting is the SENDING DOMAIN, so that is what is limited
  # now: a whole list per file, sent in the background at a steady rate
  # (`Workers.InviteQueue`), under a daily ceiling per account.
  @import_cap 500

  # Sent the moment the file lands – a short list behaves exactly as it always
  # did – and then this many a minute from the queue.
  @send_now 25

  # How many invitations one account may send in a day, across every event and
  # every door that sends a list. The spam brake: generous for a real guest
  # list, a wall for anybody using the platform to mail strangers.
  @daily_ceiling 2_000

  @doc "How many addresses one import may carry."
  def import_cap, do: @import_cap

  @doc "The daily ceiling itself, so a surface can say the number."
  def daily_ceiling, do: @daily_ceiling

  @doc """
  HOW MANY INVITATIONS THIS ACCOUNT HAS LEFT TODAY (SEND-PLAN §7).

  The ceiling has always been here and has always been invisible: a host who
  imported a long list was told "daily_limit" AFTER the send stopped, with no
  number in front of it. This reads the counter without spending it, so a
  surface can say "412 left today" before the tap.

  It is still the SPAM BRAKE and not a plan allowance – there is no
  subscription concept on this platform yet. When there is, the number comes
  from the plan and every caller of this keeps working.
  """
  def daily_left(user_id) when is_integer(user_id),
    do: Autogenesis.SpamGuard.left({:invite_daily, user_id}, @daily_ceiling, 86_400)

  def daily_left(_), do: nil

  @doc "How many a queued import sends per minute."
  def send_rate, do: @send_now

  @doc """
  INVITE-IMPORT §2 — invite a LIST of people at once, from a guest list the
  host already keeps somewhere else.

  Each `contacts` entry is `%{email:, name:}`. Every one goes through `send/4`
  and is refused there for exactly the reasons a single invite would be, and
  a refusal SKIPS rather than fails: the common case for importing the same
  list twice is that half of them are already in.

  UX-AUDIT M7: THE ALREADY-INVITED ARE LEFT OUT BEFORE ANYTHING IS COUNTED.
  The list used to be cut to the cap first and de-duplicated by `send/4`
  after, so uploading the same file again retried the same first twenty – all
  of them skipped – forever, while the dialog said "import the rest in a
  minute". Now the first #{@send_now} fresh addresses go at once and the rest
  are queued at #{@send_now} a minute, with the host told as it goes.

  Returns `{:ok, %{sent:, skipped:, invalid:, over_cap:, queued:, already:}}`.
  """
  def send_many(build, user_id, contacts) when is_list(contacts) and is_integer(user_id) do
    if may_invite?(build, user_id) do
      list =
        contacts
        |> Enum.map(&normalize_contact/1)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq_by(& &1.email)

      # ONE READ FOR THE WHOLE FILE. This used to run `invited?/2` – up to
      # three queries – for every row of an upload BEFORE the cap cut it, so a
      # 1,000-line file cost thousands of queries in the channel process while
      # the host waited (audit review, Sep 19 2026).
      known = already_invited(build.id, Enum.map(list, & &1.email))
      {already, fresh} = Enum.split_with(list, &MapSet.member?(known, &1.email))
      # EmailConsent: an address nobody on Mimi owns, outside the hosts' own
      # school or workplace, is left out before anything is counted or queued.
      may? = invitable(build, user_id, Enum.map(fresh, & &1.email))
      {fresh, not_ours} = Enum.split_with(fresh, &may?.(&1.email))
      {take, over} = Enum.split(fresh, @import_cap)
      {now, later} = Enum.split(take, @send_now)

      {sent, skipped, stopped?} = send_batch(build.id, user_id, now)

      queued =
        if later != [] and not stopped? do
          import_id = Ecto.UUID.generate()
          put_progress(build.id, %{"id" => import_id, "total" => length(take), "sent" => sent, "skipped" => skipped, "left" => length(later)})
          Autogenesis.Workers.InviteQueue.schedule(build.id, user_id, later, import_id)
          length(later)
        else
          0
        end

      {:ok,
       %{
         sent: sent,
         skipped: skipped + if(stopped?, do: length(later), else: 0),
         invalid: length(contacts) - length(list),
         over_cap: length(over),
         queued: queued,
         already: length(already),
         not_ours: length(not_ours),
         daily_limit: stopped?
       }}
    else
      {:error, "Only the owner or members can invite"}
    end
  end

  def send_many(_, _, _), do: {:error, "Sign in to invite people to this event."}

  @doc """
  UX-AUDIT-2 M6 — INVITE SOMEBODY WHO HAS ONLY A NUMBER.

  Half an address book has no email on it, and the contacts picker greyed
  every such row out: "Mimi can't text invitations yet". No SMS provider is
  needed to fix that – the host has one in their pocket. Each contact gets
  the same pending invitee an email invitation makes (name, claim code), and
  this returns, per person, the text to send and THEIR link in it. The app
  opens the device's own Messages with it; the host presses send, from their
  own number, which is also the number the guest recognises. Their answer
  lands on their own row, so the host's list, the chase and the desk count
  them.

  `contacts`: `[%{name:, phone:}]`. Returns `{:ok, [%{"name", "phone", "text"}]}`.
  """
  def invite_by_text(build, sender_id, contacts) when is_list(contacts) and is_integer(sender_id) do
    if may_invite?(build, sender_id) do
      vars = %{
        "host" => inviter_name(sender_id, build) || "Your host",
        "title" => build.title || "an event",
        "date_and_time" => presence(Autogenesis.ShareCopy.when_phrase(build)),
        "place" => Autogenesis.ShareCopy.place_phrase(build.location)
      }

      line = Autogenesis.Words.text(build, "invite.text", vars)

      out =
        contacts
        |> Enum.take(@import_cap)
        |> Enum.flat_map(fn c ->
          phone = c[:phone] || c["phone"]
          name = c[:name] || c["name"]

          case is_binary(phone) && Autogenesis.Participants.invite_by_phone(build.id, phone, name, sender_id) do
            {:ok, p} ->
              [%{"name" => p.name, "phone" => p.phone, "text" => line <> " " <> rejoin_url(build, p.claim_code)}]

            _ ->
              []
          end
        end)

      Autogenesis.Funnel.track("invite_by_text", %{
        user_id: sender_id,
        build_id: build.id,
        props: %{"asked" => length(contacts), "ready" => length(out)}
      })

      {:ok, out}
    else
      {:error, "Only the host can invite people to this event."}
    end
  end

  def invite_by_text(_, _, _), do: {:error, "Sign in to invite people to this event."}

  @doc """
  SEND-PLAN §4 — THE SAME HAND-OFF, BY EMAIL.

  `invite_by_text/3` above exists because the host has a texting device in
  their pocket and the platform has no SMS provider. The email side had the
  opposite shape and the same gap: Mimi sends every event email from her own
  domain wearing the host's name, and sending FROM the host's own mailbox was
  considered and rejected (UX-AUDIT M2, owner Sep 18 2026) – OAuth covers only
  hosts whose address is not a custom domain, and deliverability and domain
  reputation are the platform's job.

  What that decision left out is this: the host can send it themselves from
  whatever mail client they already use, if we just hand them the words. Custom
  domains work, no OAuth, no deliverability exposure for us, nothing to send,
  and their own address is on the From line.

  Each contact gets the same pending invitee an emailed invitation makes – a
  name and a claim code – so their answer lands on THEIR OWN ROW and the host's
  list, the chase and the desk count them exactly as if Mimi had sent it.

  `contacts`: `[%{name:, email:}]`.
  Returns `{:ok, [%{"name", "email", "subject", "body"}]}`.

  WHAT THE HOST GIVES UP by sending it themselves is the same thing they give
  up on a text: there is no delivery row, so `Reach` cannot say who opened it,
  the unopened-invitation chase cannot see them, and a dead address is never
  reported. The caller says so before the tap.
  """
  def invite_by_mail(build, sender_id, contacts) when is_list(contacts) and is_integer(sender_id) do
    if may_invite?(build, sender_id) do
      host = inviter_name(sender_id, build) || "Your host"

      vars = %{
        "host" => host,
        "title" => build.title || "an event",
        "date_and_time" => presence(Autogenesis.ShareCopy.when_phrase(build)),
        "place" => Autogenesis.ShareCopy.place_phrase(build.location)
      }

      # THE HOST'S OWN WORDS, the same line the texted hand-off uses. A host who
      # rewrote "invite.text" rewrote both, which is what they meant.
      line = Autogenesis.Words.text(build, "invite.text", vars)
      subject = "#{host} invited you to #{build.title || "an event"}"

      out =
        contacts
        |> Enum.take(@import_cap)
        |> Enum.flat_map(fn c ->
          email = c[:email] || c["email"]
          name = c[:name] || c["name"]

          case is_binary(email) && Autogenesis.Participants.invite_by_email(build.id, email, name, sender_id) do
            {:ok, p} ->
              [
                %{
                  "name" => p.name,
                  "email" => p.email,
                  "subject" => subject,
                  "body" => line <> "\n\n" <> rejoin_url(build, p.claim_code)
                }
              ]

            _ ->
              []
          end
        end)

      Autogenesis.Funnel.track("invite_by_mail", %{
        user_id: sender_id,
        build_id: build.id,
        props: %{"asked" => length(contacts), "ready" => length(out)}
      })

      {:ok, out}
    else
      {:error, "Only the host can invite people to this event."}
    end
  end

  def invite_by_mail(_, _, _), do: {:error, "Sign in to invite people to this event."}

  @doc false
  # One batch through `send/4`, under the account's daily ceiling:
  # `{sent, skipped, stopped?}` – stopped when the ceiling is reached, and
  # nothing more goes out today.
  def send_batch(build_id, user_id, contacts) do
    Enum.reduce_while(contacts, {0, 0, false}, fn c, {ok, no, _} ->
      if Autogenesis.SpamGuard.allow?({:invite_daily, user_id}, [{@daily_ceiling, 86_400}]) do
        case send(build_id, user_id, c.email, name: c.name) do
          {:ok, _} -> {:cont, {ok + 1, no, false}}
          _ -> {:cont, {ok, no + 1, false}}
        end
      else
        {:halt, {ok, no, true}}
      end
    end)
  end

  # Already on this event by this address: invited as a guest, holding an
  # invitation as an account, or already in. Asked before anything is counted
  # (see `send_many/3`).
  # Which of `emails` this event already holds, as a set: the guest records it
  # has, plus every address belonging to an account that is already a
  # collaborator or has a pending invitation. Four queries, whatever the
  # file's size. The same question `invited?/2` answers one row at a time.
  defp already_invited(build_id, emails) do
    emails = emails |> Enum.map(&to_string/1) |> Enum.uniq()

    participants =
      from(p in Autogenesis.Sandbox.Participant,
        where: p.build_id == ^build_id and p.email in ^emails and is_nil(p.absorbed_at),
        select: p.email
      )
      |> Repo.all()

    user_ids =
      Repo.all(from(c in Collaborator, where: c.build_id == ^build_id, select: c.user_id)) ++
        Repo.all(from(i in Invite, where: i.build_id == ^build_id, select: i.receiver_id))

    user_ids = user_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    taken =
      if user_ids == [] do
        []
      else
        Repo.all(from(u in Autogenesis.Accounts.User, where: u.id in ^user_ids and u.email in ^emails, select: u.email)) ++
          Repo.all(
            from(e in Autogenesis.Accounts.UserEmail,
              where: e.user_id in ^user_ids and e.email in ^emails,
              select: e.email
            )
          )
      end

    MapSet.new(participants ++ taken)
  rescue
    _ -> MapSet.new()
  end

  @progress_key "invite_import"

  @doc "The latest import's progress for this event, or nil."
  def import_progress(build_id), do: Autogenesis.Sandbox.Store.get_raw(build_id, @progress_key, nil)

  @doc false
  def put_progress(build_id, progress) do
    Autogenesis.Sandbox.Store.put_quiet(build_id, @progress_key, progress)
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:invite_import_progress, progress})
    :ok
  end

  # An address this accepts and the participant changeset then rejects would
  # import as a silent skip, so the check is CsvIngest's — one shape, used by
  # the parser and by this door, whatever the caller typed.
  defp normalize_contact(%{email: e} = c),
    do: if(Autogenesis.CsvIngest.email?(e), do: %{email: String.downcase(String.trim(e)), name: clean_name(c[:name])}, else: nil)

  defp normalize_contact(%{"email" => e} = c),
    do: normalize_contact(%{email: e, name: c["name"]})

  defp normalize_contact(e) when is_binary(e), do: normalize_contact(%{email: e, name: nil})
  defp normalize_contact(_), do: nil

  defp clean_name(n) when is_binary(n) do
    case String.trim(n) do
      "" -> nil
      t -> String.slice(t, 0, 80)
    end
  end

  defp clean_name(_), do: nil

  # EmailConsent: why an invitation Mimi would have emailed was not sent.
  @not_ours "Mimi only emails invitations to people already on Mimi, or at your school or work. Share the event's link with them, or send it from your own email."

  @doc "The refusal an invitation to an address Mimi may not email gets."
  def not_ours, do: @not_ours

  # May Mimi email an invitation to this address, which nobody on Mimi owns?
  defp mimi_may_invite?(build_id, sender_id, email) do
    build = Autogenesis.Sandbox.get_build!(build_id)
    e = String.downcase(String.trim(email))
    invitable(build, sender_id, [e]).(e)
  rescue
    _ -> false
  end

  # WHICH ADDRESSES MIMI MAY INVITE (EmailConsent, owner Sep 29 2026): those
  # whose owner gave them – to Mimi or to THIS host – themselves, and those at
  # the hosts' own school or workplace:
  #
  #   * an account's (the invitation lands in their app);
  #   * one a guest typed themselves on one of this host's own events (the
  #     past guests Invite offers);
  #   * a confirmed follower of this host ("tell me about their next events");
  #   * one at a host's proven, non-free domain.
  #
  # A pasted list of strangers is none of these. A handful of queries for the
  # whole file.
  defp invitable(build, user_id, emails) do
    domains = Autogenesis.EmailConsent.host_domains(build, user_id)
    host = Autogenesis.Teams.host_id(build) || build.owner_id

    given =
      if emails == [] do
        MapSet.new()
      else
        accounts =
          Repo.all(from(u in Autogenesis.Accounts.User, where: u.email in ^emails, select: u.email)) ++
            Repo.all(
              from(e in Autogenesis.Accounts.UserEmail,
                where: e.email in ^emails and not is_nil(e.verified_at),
                select: e.email
              )
            )

        own_guests =
          Repo.all(
            from(p in Autogenesis.Sandbox.Participant,
              join: b in Autogenesis.Sandbox.Build,
              on: b.id == p.build_id,
              where: p.email in ^emails and p.email_by == "self" and (b.owner_id == ^build.owner_id or b.owner_id == ^host),
              select: p.email
            )
          )

        followers =
          host
          |> Autogenesis.HostAudience.follower_contacts()
          |> Enum.map(& &1.email)
          |> Enum.filter(&(&1 in emails))

        (accounts ++ own_guests ++ followers)
        |> Enum.filter(&is_binary/1)
        |> Enum.map(&String.downcase/1)
        |> MapSet.new()
      end

    fn email -> MapSet.member?(given, email) or Autogenesis.EmailConsent.at_domain?(email, domains) end
  end

  # How many invitations one person who came by the link may send a day, per
  # event, across every door (email, list, contacts, friends). A host is never
  # counted; neither is an invited member.
  @link_guest_daily 20

  @doc "A link guest's daily invitation allowance."
  def link_guest_daily, do: @link_guest_daily

  def send(build_id, sender_id, receiver_email, opts \\ []) do
    if link_guest_over_cap?(build_id, sender_id),
      do: {:error, "That's today's invitations from you – share the link to bring more people."},
      else: do_send(build_id, sender_id, receiver_email, opts)
  end

  # Counts an ATTEMPT, like every SpamGuard key: a refused duplicate spends
  # one too, which keeps the cap a cap.
  defp link_guest_over_cap?(build_id, sender_id) when is_integer(sender_id) do
    Autogenesis.Sandbox.member_source(build_id, sender_id) == "link" and
      not Autogenesis.Sandbox.cohost?(build_id, sender_id) and
      not Autogenesis.SpamGuard.allow?({:link_guest_invites, build_id, sender_id}, [{@link_guest_daily, 86_400}])
  end

  defp link_guest_over_cap?(_build_id, _sender_id), do: false

  defp do_send(build_id, sender_id, receiver_email, opts) do
    # HOST-PLAN §2: an invite "as co-host" elevates the receiver on accept.
    # Only account holders can be co-hosts (a participant token is a device,
    # not a verified person — the trust note in Participants). On the
    # account-less path the flag used to be DROPPED while the host was told
    # it went; now it is kept against the address and lands when they sign
    # in with it (UX-AUDIT-3 M3, `Participants.elevate_if_asked/3`).
    as_cohost = Keyword.get(opts, :as_cohost, false) == true
    # INVITE-IMPORT §2: a name, when the caller has one. `invite_by_email/3`
    # has always taken it and nothing has ever passed it — a CSV with a name
    # column is the first caller that can.
    name = Keyword.get(opts, :name)

    # 1. Look up the user across EVERY address they have proven control of,
    # not the one column (IDENTITY-PLAN §1). `Repo.get_by(User, email: ...)`
    # is one exact match, and a miss here is what mints a token participant
    # beside an account the same person already has — the invitee then holds
    # two identities on this platform and neither knows about the other.
    receiver = Autogenesis.Accounts.user_by_any_email(receiver_email)

    # NOT ALLOWED BACK (Autogenesis.EventBans): an invitation is a door, so a
    # banned account or address gets none until a host lets them back in.
    # Refused before anything is written or mailed; `send_many/3` and
    # `invite_friends/2` count it as a skip.
    # WALKS-37-40-PLAN §5: the address the event is a surprise for, said as
    # such to the host at the tap ("That's Elena's address – …").
    surprise? =
      Autogenesis.Surprise.kept_off?(build_id, {:email, receiver_email}) or
        (not is_nil(receiver) and Autogenesis.Surprise.kept_off?(build_id, receiver.id))

    banned? =
      Autogenesis.EventBans.banned?(build_id, {:email, receiver_email}) or
        (not is_nil(receiver) and Autogenesis.EventBans.banned?(build_id, receiver.id))

    # UX-AUDIT-6 H1: "Stop hearing from <host>" is a promise about every
    # event that host runs, whichever door the invitation came from.
    stopped? = Autogenesis.HostAudience.stopped?(owner_of(build_id), receiver_email)

    case receiver do
      _ when surprise? ->
        AutogenesisWeb.BuildChannel.Access.track_surprise_refused(build_id, "invite")
        {:error, Autogenesis.Surprise.invite_refusal(build_id)}

      _ when banned? -> {:error, "That person can't be invited to this event."}
      # A SILENT SKIP, and deliberately indistinguishable from a send (owner,
      # Sep 19 2026). This used to answer "They asked not to hear from you, so
      # Mimi won't send them invitations" – which tells the host, by name, that
      # this specific person opted out of hearing from them. That is the
      # guest's decision about the guest's inbox, and a host is a third party
      # to it (SEND-PLAN §1).
      #
      # Nothing is written and nothing is mailed; the caller is told `:ok` so
      # the tally a host reads is the tally they expected, and no bucket
      # anywhere differs by one when somebody has stopped. The host being
      # mildly misinformed is the accepted cost, and it is the smaller harm:
      # the alternative is a surface that reports on people behind their backs.
      #
      # THE TRUTH IS KEPT, just not there – the funnel row below is ours, and
      # `HostAudience.stopped?/2` remains the real gate on every send.
      _ when stopped? ->
        Autogenesis.Funnel.track("invite_stopped", %{
          build_id: build_id,
          user_id: sender_id,
          props: %{"door" => "invite"}
        })

        {:ok, :skipped_quietly}

      # No account: invite them as an account-less PARTICIPANT — pre-provision a
      # claimable record and email a join link with the code, so they can join a
      # private (allowlist) build without signing up.
      #
      # WHO MIMI MAY EMAIL (EmailConsent, owner Sep 29 2026): "a host cannot
      # just start putting emails in Mimi and start sending out invitations
      # that way." An address somebody typed for someone else is mailed only
      # at the hosts' own school or workplace; everyone else gets the link, or
      # the invitation from the host's own mailbox (`invite_by_mail/3`).
      #
      # A CO-HOST ASK IS EXEMPT (owner, Sep 29 2026): one person, asked to
      # help run it – not a guest list. (An account holder is reached above,
      # by push where they have the app and email only where they do not.)
      nil ->
        if as_cohost or mimi_may_invite?(build_id, sender_id, receiver_email),
          do: invite_participant(build_id, receiver_email, name, sender_id, as_cohost),
          else: {:error, @not_ours}

      receiver ->
        if receiver.id == sender_id do
          {:error, "You cannot invite yourself."}
        else
          # 2. STATUS-AWARE send. There's one invite row per (build, receiver)
          # (unique_invite_per_build), so a blind insert dead-ends on any
          # existing row: a pending or accepted invite should say WHY, and a
          # DECLINED one must reset to pending so the owner can ask again.
          case Repo.get_by(Invite, build_id: build_id, receiver_id: receiver.id) do
            %Invite{status: "pending"} ->
              {:error, "Already invited – waiting on their response."}

            %Invite{status: "accepted"} ->
              {:error, "They're already a member of this event."}

            %Invite{status: "declined"} = declined ->
              declined
              |> Invite.changeset(%{status: "pending", as_cohost: as_cohost})
              |> Repo.update()
              |> case do
                {:ok, invite} ->
                  deliver_invite(invite, receiver.id)

                {:error, _} ->
                  {:error, "Could not re-send the invite."}
              end

            nil ->
              attrs = %{
                build_id: build_id,
                sender_id: sender_id,
                receiver_id: receiver.id,
                status: "pending",
                as_cohost: as_cohost
              }

              case Repo.insert(Invite.changeset(%Invite{}, attrs)) do
                {:ok, invite} ->
                  deliver_invite(invite, receiver.id)

                {:error, _} ->
                  {:error, "User is already invited or a collaborator."}
              end
          end
        end
    end
  end

  # Preload, format, and broadcast an invite to the receiver's personal
  # dashboard channel. Shared by the fresh-insert and declined-reset paths.
  defp deliver_invite(invite, receiver_id) do
    formatted =
      invite
      |> Repo.preload([:sender, :receiver, build: build_label()])
      |> format_invite()

    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "user_notifications_#{receiver_id}",
      {:new_invite_received, formatted}
    )

    # REACH (Sep 2026): an invitation to an account holder reached an open
    # socket and nothing else. Push, or email when there is no app. No delivery
    # row — the alerts feed already lists invites from their own table.
    reach_invitee(invite, receiver_id)

    {:ok, formatted}
  end

  # VISUAL-PLAN §2: the event's own card at the top of the invitation — the
  # same asset the share link unfurls with, so a guest who saw the link in a
  # group chat and then got the email is looking at one event, not two.
  #
  # Best-effort by construction: nil simply leaves the ordinary Mimi header in
  # place, and an image is never worth failing an invite over.
  defp invite_header(build) do
    Autogenesis.ShareCard.email_image_url(build)
  rescue
    _ -> nil
  end

  # Invite someone who has no Mimi account: create/reuse a claimable participant
  # and email them a join link carrying the claim code. They join the shared
  # build and become a first-class member without ever signing up.
  defp invite_participant(build_id, email, name, sender_id, as_cohost) do
    case Autogenesis.Participants.invite_by_email(build_id, email, name, sender_id) do
      {:ok, participant} ->
        build = Autogenesis.Sandbox.get_build!(build_id)
        url = invite_url(build, participant.claim_code)
        if as_cohost, do: Autogenesis.Participants.mark_cohost_intent(build_id, email)

        # Best-effort email; a mail failure shouldn't fail the invite (the code
        # still exists and the link can be reshared).
        try do
          # PAST-PLAN §6: a record's invitation says what it is, and carries no
          # calendar entry — an .ics for last Saturday lands in somebody's
          # calendar in the past, which reads as a mistake rather than as a
          # record. The page is where a record lives.
          retro? = Autogenesis.Attendance.retro?(build)

          Autogenesis.Accounts.UserNotifier.deliver_participant_invite(email, build.title, url,
            # The event, so the email is in the host's words (Sep 17 2026).
            build: build,
            ics: if(retro?, do: nil, else: invite_ics(build, participant)),
            header_image: invite_header(build),
            past: retro?,
            # UX-AUDIT H4: who is asking, when it is and where – the three
            # things an invitation is for. The place by NAME only: an invitee
            # has not answered yet, and the street waits behind the page's gate.
            host: inviter_name(sender_id, build),
            date_and_time: presence(Autogenesis.ShareCopy.when_phrase(build)),
            place: Autogenesis.ShareCopy.place_phrase(build.location),
            # UX-AUDIT M2: "Can I bring my kid?" reaches the host.
            reply_to: Autogenesis.EmailReplies.reply_to(build, participant.token),
            # UX-AUDIT-3 M3: asked to help run it, and told how to take it.
            cohost: as_cohost,
            # UX-AUDIT-4 M3: Going · Maybe · Can't make it, each the guest's
            # own link with that answer picked (the mailer leaves them off a
            # record's invitation and a co-host ask).
            answers: answer_links(build, participant.claim_code),
            # UX-AUDIT-6 H1: one tap stops every invitation from this host.
            stop_url: Autogenesis.HostAudience.stop_url(Autogenesis.Teams.host_id(build), email)
          )
        rescue
          _ -> :ok
        end

        # `cohost_pending`: the host's snackbar says the true thing – they
        # become a co-host once they sign in with this address.
        {:ok, %{"invited_participant" => true, "email" => email, "cohost_pending" => as_cohost}}

      {:error, _cs} ->
        {:error, "Could not create the invite."}
    end
  end

  # TEAMS-PLAN §2: the HOST – the team, for a team event – whose "stop
  # hearing from" list an invitation answers to.
  defp owner_of(build_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{} = b -> Autogenesis.Teams.host_id(b)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # The person who sent it, by the name they sign with; the host when a guest
  # who may invite sent it without an account behind the name.
  defp inviter_name(sender_id, build) do
    sender = is_integer(sender_id) && Repo.get(Autogenesis.Accounts.User, sender_id)

    case sender do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> Autogenesis.Attribution.host_name(build)
    end
  rescue
    _ -> nil
  end

  defp presence(s) when is_binary(s) and s != "", do: s
  defp presence(_), do: nil

  # GAP-PLAN E2: the event as a calendar entry, attached to the invite —
  # {filename, ics} or nil when the event has no calendar shape.
  @doc false
  # Public since UX-AUDIT M1: the "you're going" confirmation carries the same
  # calendar entry the invitation does (`GuestConfirm`).
  def invite_ics(build, participant \\ nil) do
    # HOST-PLAN §1d: the invitee's own ATTENDEE line, PARTSTAT from their
    # RSVP (NEEDS-ACTION until they answer).
    attendee =
      case participant do
        %{email: email, token: token} when is_binary(email) ->
          status =
            case Autogenesis.Rsvps.get(build.id, token) do
              %{status: st} -> st
              _ -> nil
            end

          %{email: email, name: participant.name || "Guest", status: status}

        _ ->
          nil
      end

    # UX-AUDIT-7 H1: the guest's own door code rides their own copy of the
    # calendar entry – on the device, open at the door, and needing no signal.
    # Only here, where the file is made FOR one person: the public .ics has no
    # attendee and must never carry anybody's code.
    check_in_code =
      case participant do
        %{token: token} when is_binary(token) ->
          if Autogenesis.CheckIns.enabled?(build) do
            build.id |> Autogenesis.CheckIns.code_for(token) |> Autogenesis.CheckIns.display()
          end

        _ ->
          nil
      end

    case Autogenesis.EventIcs.render(build,
           url: Autogenesis.Addresses.url_for(build),
           attendee: attendee,
           check_in_code: check_in_code,
           agenda: Autogenesis.Agenda.items(build)
         ) do
      nil -> nil
      ics -> {Autogenesis.EventIcs.filename(build), ics}
    end
  rescue
    _ -> nil
  end

  # The event's address with the code on it (ADDRESS-PLAN).
  defp invite_url(build, code), do: rejoin_url(build, code)

  @doc """
  The link that puts an account-less participant back INTO the event on any
  device: the event's address carrying their claim code (GAP-PLAN B3 — every
  guest delivery is a re-entry point). The address is the event's own
  (`Addresses.url_for/1`: its custom address, else /<handle>/<event>), on any
  rung — an invite-only event's address lands on its invite, and the claim
  code re-attaches their identity. The /e/ form is the fallback for a row with
  no address (a hidden build, or one loaded without its owner). nil code → the
  plain event link.
  """
  def rejoin_url(build, code) do
    query = if is_binary(code) and code != "", do: "?invite=#{code}", else: ""

    case Autogenesis.Addresses.url_for(build) do
      url when is_binary(url) and url != "" and query != "" ->
        # Every address is a path now (the /e/ fallback included), so the
        # query rides on the path, where the edge and the app both read it.
        url <> query

      url when is_binary(url) and url != "" ->
        url

      _ ->
        base = Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")
        key = Map.get(build, :share_token) || Map.get(build, :id)
        "#{base}/e/#{key}#{query}"
    end
  end

  # The answers an email button may carry – the RSVP's own three statuses.
  @email_answers ~w(going maybe no)

  @doc "The answers an email's buttons carry, in button order."
  def email_answers, do: @email_answers

  @doc """
  UX-AUDIT-4 M3 — ANSWER FROM THE EMAIL. The guest's own link (`rejoin_url/2`,
  their code on it) with the answer they tapped in the email:
  `…?invite=<code>&answer=going|maybe|no`. The event opens with that answer
  PICKED and nothing saved – a mail scanner follows every link in an email,
  and a link that answered by being opened would say "Going" for everyone.
  The guest's tap on the event is the answer.

  nil without a code: the answer has to land on somebody's own place.
  """
  def answer_url(build, code, answer) when answer in @email_answers do
    if is_binary(code) and code != "", do: rejoin_url(build, code) <> "&answer=" <> answer
  rescue
    _ -> nil
  end

  def answer_url(_, _, _), do: nil

  @doc """
  The three answer links for one guest, `%{"going" => url, …}` – or nil when
  they have no code, so the email falls back to its one button.
  """
  def answer_links(build, code) do
    links = Map.new(@email_answers, &{&1, answer_url(build, code, &1)})
    if Enum.all?(links, fn {_, u} -> is_binary(u) end), do: links
  end

  def respond(invite_id, receiver_id, response) when response in ["accepted", "declined"] do
    invite = Repo.get!(Invite, invite_id)

    cond do
      invite.receiver_id != receiver_id ->
        {:error, "Unauthorized"}

      # NOT ALLOWED BACK (Autogenesis.EventBans). A ban deletes the invite
      # row, so this is the race, not the common path — and it answers with
      # the same calm line the join does.
      response == "accepted" and Autogenesis.EventBans.banned?(invite.build_id, receiver_id) ->
        {:error, Autogenesis.EventBans.refusal()}

      true ->
        respond_as_receiver(invite, receiver_id, response)
    end
  end

  @doc """
  UX-AUDIT-2 H2 — ANSWER AN INVITATION IN ONE TAP.

  An account holder answered in two steps: Accept (which only made them a
  member and recorded no answer), then Going on the page. Decline recorded
  nothing the host's counts read. A guest invitation now answers the RSVP
  itself: Going or Maybe accepts and joins; Can't marks the invitation
  declined AND puts the "no" on the list, so the host's count says it and the
  countdown and Memories leave them alone (`Attendance.declined_keys/1`).

  A co-host invitation is a different question ("run this with me?") and
  keeps its accept/decline.

  This is the membership half only; the RSVP itself goes through the one RSVP
  write (`BuildChannel.write_rsvp/6`), which the caller runs. Returns
  `{:ok, invite}` or `{:error, message}`.
  """
  def answer(invite_id, receiver_id, status) when status in ~w(going maybe no) do
    # NOT `get!`: an invitation card can outlive its row (an event ban deletes
    # it), and the three answer taps this round put on every pending card then
    # raised inside the channel handler and took the socket down with them.
    case Repo.get(Invite, invite_id) do
      nil -> {:error, "That invitation is no longer there."}
      invite -> do_answer(invite, receiver_id, status)
    end
  end

  defp do_answer(%Invite{id: invite_id} = invite, receiver_id, status) do
    cond do
      invite.receiver_id != receiver_id ->
        {:error, "Unauthorized"}

      invite.as_cohost == true ->
        respond(invite_id, receiver_id, if(status == "no", do: "declined", else: "accepted"))

      status == "no" ->
        with {:ok, updated} <- respond(invite_id, receiver_id, "declined") do
          case Autogenesis.Sandbox.get_build(invite.build_id) do
            %{} = build -> Autogenesis.Sandbox.add_member(build, receiver_id, "invite")
            _ -> :ok
          end

          {:ok, updated}
        end

      true ->
        respond(invite_id, receiver_id, "accepted")
    end
  end

  defp respond_as_receiver(invite, receiver_id, response) do
    invite
    |> Invite.changeset(%{status: response})
    |> Repo.update()
    |> case do
      {:ok, updated_invite} ->
        if response == "accepted" do
          # Make them an official collaborator so they can join the build_channel
          # — elevated to co-host when the owner invited them as one.
          %Collaborator{}
          |> Collaborator.changeset(%{
            build_id: updated_invite.build_id,
            user_id: receiver_id,
            cohost: updated_invite.as_cohost == true
          })
          |> Ecto.Changeset.put_change(:source, "invite")
          |> Repo.insert()
          |> case do
            {:ok, _} ->
              Autogenesis.Funnel.track("member_joined", %{
                user_id: receiver_id,
                build_id: updated_invite.build_id,
                props: %{"source" => "invite", "subject" => "account"}
              })

              :ok

            # Already on the list (e.g. took part by the link first): the
            # invitation is the host's decision, so their standing becomes
            # "invite" — and the elevation the owner asked for still lands.
            {:error, _} ->
              if Autogenesis.Sandbox.member_source(updated_invite.build_id, receiver_id) == "link",
                do: Autogenesis.Sandbox.set_member_source(updated_invite.build_id, receiver_id, "invite")

              if updated_invite.as_cohost == true,
                do: Autogenesis.Sandbox.set_cohost(updated_invite.build_id, receiver_id, true)

              :ok
          end

          # The inviter was never told. A host who asked someone to co-host
          # learned they said yes only by noticing a new name on the desk.
          Autogenesis.HostNews.invite_accepted(updated_invite)
        end
        {:ok, updated_invite}
        
      error -> error
    end
  end

  @doc """
  ALL invites received by a user — pending AND resolved. The timeline renders
  resolved ones as historical rows ("You joined …") instead of vanishing them
  the moment they're answered; only pending ones are actionable/badged.
  """
  def list_received_for_user(user_id) do
    Invite
    |> where([i], i.receiver_id == ^user_id)
    |> order_by([i], desc: i.updated_at)
    |> preload([:sender, build: ^build_label()])
    |> Repo.all()
    |> Enum.map(&format_invite/1)
  end

  def list_sent_by_user(user_id) do
    Invite
    |> where([i], i.sender_id == ^user_id and i.status == "pending")
    |> preload([:receiver, build: ^build_label()])
    |> Repo.all()
    |> Enum.map(&format_invite/1)
  end

  @doc """
  UX-AUDIT-2 H3: the host's Resend, for an account holder who has not
  answered an invitation – the same invitation reaching them again, pushed,
  or emailed when they have no app (`Unopened.resend/2` holds the pace).
  """
  def remind_invitee(%Invite{status: "pending", receiver_id: rid} = invite) when is_integer(rid),
    do: reach_invitee(invite, rid)

  def remind_invitee(_), do: :ok

  defp reach_invitee(invite, receiver_id) do
    invite = Repo.preload(invite, [:sender, :build])
    title = (invite.build && invite.build.title) || "an event"

    who =
      case invite.sender do
        %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
        _ -> "Someone"
      end

    # A guest's invitation is in the host's words since Sep 17 2026
    # ("invite.account"); a co-host ask is between hosts and stays as it was.
    # UX-AUDIT-2 H2: the same who, when and where the email invitation to a
    # guest without an account carries, and – when this reaches them as an
    # email because they have no app – the same calendar file.
    build = invite.build

    line =
      if invite.as_cohost == true,
        do: "#{who} asked you to co-host #{title}",
        else:
          Autogenesis.Words.text(build, "invite.account", %{
            "host" => who,
            "title" => title,
            "date_and_time" => build && presence(Autogenesis.ShareCopy.when_phrase(build)),
            "place" => build && Autogenesis.ShareCopy.place_phrase(build.location)
          })

    ics = if build && not Autogenesis.Attendance.retro?(build), do: invite_ics(build)

    Task.start(fn ->
      Autogenesis.Notifications.reach_out(receiver_id, %{
        category: "app_activity",
        title: title,
        body: line,
        # A co-host ask is titled as one (walk, Journey 14: "invited you" over
        # "asked you to co-host").
        subject: if(invite.as_cohost == true, do: "#{who} asked you to co-host #{title}", else: "#{who} invited you to #{title}"),
        build_id: invite.build_id,
        # The invite's own id rides the push, so a tap opens THIS invitation
        # (H1) – its answer buttons – rather than the home screen.
        data: %{"kind" => "invite", "build_id" => to_string(invite.build_id), "invite_id" => to_string(invite.id)},
        throttle: {:invite_email, receiver_id, invite.build_id},
        ics: ics,
        why: :invited,
        # PERSON-MUTE: it is in their invites list; nothing pushes.
        from_user_id: invite.sender_id
      })
    end)
  rescue
    _ -> :ok
  end

  defp format_invite(invite) do
    payload = %{
      id: invite.id,
      status: invite.status,
      build_id: invite.build_id,
      as_cohost: invite.as_cohost == true,
      build_title: invite.build.title || "Untitled App",
      build_icon: invite.build.icon,
      # For feed ordering client-side (the timeline sorts by time). A resolved
      # invite sorts by WHEN it was answered (updated_at), not when it was sent.
      inserted_at: invite.inserted_at,
      updated_at: invite.updated_at,
      # NEVER the sender's address (Sep 17 2026). It rode every invite to the
      # person invited — the host's private email in a stranger's feed — and
      # every client reader falls back to it only after the `sender` public
      # user below, which always carries the name. The key stays so old
      # clients read nil rather than a missing field.
      sender_email: nil,
      receiver_email: if(Ecto.assoc_loaded?(invite.receiver), do: invite.receiver.email, else: nil)
    }

    payload
    |> maybe_put_public_user(:sender, invite.sender)
    |> maybe_put_public_user(:receiver, invite.receiver)
    |> put_when(invite)
  end

  # UX-AUDIT-2 H2: an invitation waiting for an answer says when and where,
  # so the person can answer from the card – the place by NAME, as in the
  # email: the street waits behind the page's gate.
  defp put_when(payload, %{status: "pending", build: %Autogenesis.Sandbox.Build{} = b}) do
    payload
    |> Map.put(:when, presence(Autogenesis.ShareCopy.when_phrase(b)))
    |> Map.put(:place, Autogenesis.ShareCopy.place_phrase(b.location))
  rescue
    _ -> payload
  end

  defp put_when(payload, _), do: payload

  defp maybe_put_public_user(payload, _key, %Ecto.Association.NotLoaded{}), do: payload
  defp maybe_put_public_user(payload, _key, nil), do: payload

  defp maybe_put_public_user(payload, key, user) do
    Map.put(payload, key, AutogenesisWeb.ChannelSerializers.public_user(user))
  end

  @doc """
  Drop the invite row for a receiver on this build. Called when a member is
  REMOVED from the roster: the row (usually "accepted") would otherwise keep
  presenting them as a member on invite surfaces AND block a fresh re-invite
  (unique_invite_per_build). After this, a re-invite is an ordinary new invite.
  """
  def delete_for_receiver(build_id, receiver_id) do
    Invite
    |> where([i], i.build_id == ^build_id and i.receiver_id == ^receiver_id)
    |> Repo.delete_all()

    :ok
  end

  def list_for_build(build_id) do
    Invite
    |> where([i], i.build_id == ^build_id)
    |> preload([:sender, :receiver, build: ^build_label()])
    |> Repo.all()
    |> Enum.map(&format_invite/1)
  end

  # An invite names its event and nothing more (format_invite/1 reads the
  # title and icon), so the preload loads those — not the whole row with the
  # page's generated tree, once per invite on every invite list.
  defp build_label do
    # UX-AUDIT-2 H2: plus what the invitation's "when and where" line needs –
    # still no page tree.
    from(b in Autogenesis.Sandbox.Build,
      select:
        struct(b, [:id, :title, :icon, :lifecycle, :lifecycle_param, :lifecycle_end, :start_time, :end_time, :location])
    )
  end
end
