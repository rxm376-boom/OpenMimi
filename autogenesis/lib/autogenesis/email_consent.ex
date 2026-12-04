defmodule Autogenesis.EmailConsent do
  @moduledoc """
  WHO MIMI MAY EMAIL (owner, Sep 29 2026).

  "I don't want email spam. I'd rather a user do SMS spam. But obviously
  same-domain users will hardly be spam and should be fine." And: "IF a user
  supplies the email themselves at rsvp, THEN they get email – but a host
  cannot just start putting emails in Mimi and start sending out invitations
  that way."

  Every event sends from the one address, so mail to people who never asked
  for it spends a reputation every host's invitations depend on. So Mimi
  emails an address when:

    * the person GAVE IT THEMSELVES – an account (they signed up with it), or
      a guest who typed it on their own device (RSVP, naming themselves on the
      link, a domain code: `Participant.email_by == "self"`); or
    * it is at one of the HOSTS' OWN SCHOOL OR WORKPLACE domains – a proven,
      non-free domain of the owner, a co-host or the sender, subdomains
      included (`DomainDoor.domains_for/1`, `DomainDoor.at?/2`): internal
      mail, people who expect it.

  An address a host typed or imported (an email invitation, a guest added by
  name, a walk-in) or a guest typed for somebody they bring gets nothing from
  Mimi otherwise – not an invitation, not a reminder, not a blast. The host
  still has their own ways: the event's link, and the hand-off that sends from
  their own mailbox or their own number (`Invites.invite_by_mail/3`,
  `invite_by_text/3`), which spends nobody's reputation but theirs. Text
  messages from Mimi are the channel for everyone else; they are not built
  yet (the composer shows them as coming soon).

  Two exceptions (owner, Sep 29 2026): a CHANGE OF PLAN – a change, a
  call-off, a back-on (the `critical` notices) – reaches every address on the
  event; and a CO-HOST ASK goes to whatever address the host typed, because
  it is one person asked to help run it, not a guest list.

  Push and in-app are untouched: somebody who installed the app asked for it.
  """

  alias Autogenesis.{DomainDoor, Participants, Sandbox}
  alias Autogenesis.Sandbox.Participant

  @doc """
  The domains a host-typed address may be at: every host's proven, non-free
  domain – the owner's, each co-host's, and the sender's when one is named.
  """
  def host_domains(build, sender_id \\ nil)

  def host_domains(%{id: id, owner_id: owner}, sender_id) do
    ([owner, sender_id] ++ Sandbox.cohost_user_ids(id))
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.flat_map(&DomainDoor.domains_for/1)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  def host_domains(_, _), do: []

  @doc "Is this address at one of these domains?"
  def at_domain?(email, domains) when is_binary(email) and is_list(domains),
    do: Enum.any?(domains, &DomainDoor.at?(email, &1))

  def at_domain?(_, _), do: false

  @doc """
  May Mimi email this guest record, given the hosts' domains? Never the
  address the event is a surprise for (WALKS-37-40-PLAN §5,
  `Autogenesis.Surprise`) – whoever typed it.
  """
  def mailable?(%Participant{email: email, email_by: by} = p, domains) when is_binary(email) and email != "",
    do: (by == "self" or at_domain?(email, domains)) and not Autogenesis.Surprise.address?(p.build_id, email)

  def mailable?(_, _), do: false

  @doc """
  What a blast to `audience` would reach, for the composer to say before it
  is sent: `%{"app", "email", "none", "domains"}`.

    * `app` – accounts: it is in their alerts, and it pushes where they have
      the app;
    * `email` – the accounts without the app, and the guests Mimi may email;
    * `none` – guests Mimi may not email (an address a host typed, or only a
      number): nothing reaches them until text messages do.

  The same audience, mutes and exclusion `notify_all` applies – read, never
  sent.
  """
  def reach(build, audience, sender_id) do
    domains = host_domains(build, sender_id)
    audience = if audience in [nil, "", "all"], do: "everyone", else: audience
    keys = Autogenesis.ActionExecutor.audience_keys(build.id, audience)
    muted = Autogenesis.EventMutes.keys(build.id)
    in? = fn key -> (keys == :all or MapSet.member?(keys, key)) and not MapSet.member?(muted, key) end

    accounts =
      if audience == "guests",
        do: [],
        else:
          build.id
          |> Sandbox.list_collaborator_users()
          |> Enum.reject(&(&1.id == sender_id))
          |> Enum.filter(&in?.(to_string(&1.id)))

    account_email =
      Enum.count(accounts, fn u ->
        is_binary(u.email) and u.email != "" and not Autogenesis.Notifications.has_app?(u.id)
      end)

    guests =
      if audience == "members",
        do: [],
        # Invited and not yet answered counts: the chase reaches them.
        else:
          build.id
          |> Participants.list()
          |> Enum.reject(&(&1.source in Participants.companion_sources()))
          |> Enum.filter(&in?.(&1.token))

    # The addresses the send itself will mail – the same function, so the two
    # cannot come apart (walk, Journey 33: "4 people", and six emails went).
    emailed =
      if audience == "members",
        do: [],
        else:
          Autogenesis.ActionExecutor.emailed_participants(
            build.id,
            keys,
            muted,
            nil,
            false,
            domains
          )

    emailed_tokens = MapSet.new(emailed, & &1.token)

    %{
      # EVERYBODY THE SEND REACHES, the headline the composer leads with: the
      # accounts on the event (co-hosts and guests who signed in) and every
      # guest record – the plus-ones and co-host asks it emails included. The
      # composer used to count the guest list alone, so "4 people" went to
      # six (walk, Journey 33): the two co-hosts were never in the count.
      "people" => length(accounts) + MapSet.size(MapSet.union(MapSet.new(guests, & &1.token), emailed_tokens)),
      "app" => length(accounts),
      "email" => account_email + length(emailed),
      "none" => Enum.count(guests, &(not MapSet.member?(emailed_tokens, &1.token))),
      "domains" => domains
    }
  rescue
    _ -> %{"people" => 0, "app" => 0, "email" => 0, "none" => 0, "domains" => []}
  end
end
