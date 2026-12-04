defmodule Autogenesis.HostAudience do
  @moduledoc """
  UX-AUDIT-6 H1 — A HOST'S PEOPLE, ACROSS THEIR EVENTS.

  For the hosts Mimi is built for (a restaurant, a teacher, an estate agent
  running open houses) the next event's crowd is the last event's crowd. Until
  this, each event's list stayed inside the event it came from: a host could
  not invite October's tasting to November's trivia night without downloading
  one list and uploading it again, a guest who loved it had no "tell me about
  their next one", and the waitlist was promised a next one that nothing
  delivered.

  Three things live here, all keyed by (host, email) in ONE table:

    * PAST GUESTS (`past_guests/2`) – everyone who has been on any of the
      host's events and left an address, grouped by event, marked came / said
      yes / waited. A SOURCE for Invite, sent through `Invites.send_many/3`
      like a file import: the same rate, the same daily ceiling, the same
      per-invitation refusals. Account holders and link guests alike – the
      open-house sign-in sheet is exactly the case (owner, Sep 19 2026).
    * FOLLOWING – "Tell me about their next one". From a past event, from the
      waitlist's last message, and from the host's public page (where an
      address has to CONFIRM before it follows, because anybody can type
      anybody's). A follower hears once when the host puts a new event on
      their public page (`maybe_tell_followers/1`), and whenever the host
      picks "People who follow you" in Invite.
    * STOPPED – "Stop hearing from <host>", one tap from any email this host's
      events send a list (invitations, follower news). It is the condition on
      the whole feature: a person who gave an address to one open house did
      not sign up for a mailing list, so every invitation from ANY of this
      host's events refuses a stopped address (`Invites.send/4`). Without it, a
      host who over-invites gets Mimi's mail filed as spam, which costs every
      host's invitations.

      THE REFUSAL IS SILENT, AND THE LIST DOES NOT HIDE THEM (owner, Sep 19
      2026). Both used to be the other way round, and together they told a host
      exactly who had stopped: the send answered "They asked not to hear from
      you", and `past_guests/2` quietly dropped them, so 150 invitations showed
      148 people and the missing two were a subtraction away. Who a guest will
      hear from is the guest's, and a host is a third party to it (SEND-PLAN
      §1). They are listed like anybody else, the send skips them without
      saying so, and no count anywhere moves when somebody stops.

  NOT A CROSS-EVENT READ BY AN EVENT. No page, no generated tree and no model
  reads this: it is the host's own tooling, asked for by the host's own tap,
  the same standing as the downloaded guest list.
  """

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query

  require Logger

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Accounts.User
  alias Autogenesis.Sandbox.Build

  schema "host_audience" do
    field :host_id, :integer
    field :email, :string
    # SEND-PLAN §7: a second way to reach the same person. The ADDRESS still
    # keys this table – the stop token and the confirm token are both built on
    # it – so this is never an identity, only a channel.
    field :phone, :string
    field :user_id, :integer
    field :name, :string
    field :following, :boolean, default: false
    field :confirmed, :boolean, default: true
    field :followed_at, :utc_datetime
    field :stopped_at, :utc_datetime
    field :source_build_id, :integer
    field :door, :string

    timestamps(type: :utc_datetime)
  end

  @stop_salt "host audience stop v1"
  @confirm_salt "host audience confirm v1"
  @doors ~w(event waitlist public_page app)
  # How many of the host's events the Invite source reads, newest first.
  @events_cap 40

  def doors, do: @doors

  defp changeset(row, attrs) do
    row
    |> cast(attrs, [:host_id, :email, :phone, :user_id, :name, :following, :confirmed, :followed_at, :stopped_at, :source_build_id, :door])
    |> validate_required([:host_id, :email])
    |> update_change(:email, &normalize/1)
    # Through the one reader, so "(555) 010-2030" and "555-010-2030" are the
    # same number here as everywhere else. Too short to be a number is none.
    |> update_change(:phone, &Autogenesis.Participants.normalize_phone/1)
    |> validate_length(:email, max: 254)
    |> validate_length(:phone, max: 32)
    |> unique_constraint([:host_id, :email])
  end

  @doc "An address the way this table keys it."
  def normalize(email) when is_binary(email), do: email |> String.trim() |> String.downcase()
  def normalize(_), do: nil

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp get(host_id, email) when is_integer(host_id) and is_binary(email),
    do: Repo.get_by(__MODULE__, host_id: host_id, email: normalize(email))

  defp get(_, _), do: nil

  # ── following ──────────────────────────────────────────────────────────────

  @doc """
  Follow a host. `opts`: `:user_id`, `:name`, `:source_build_id`, `:door`
  (#{Enum.join(@doors, " | ")}), `:confirmed` (default true – false only for
  an address typed on the public page, which `request_follow/3` sends a
  confirmation to). Following again after a stop starts hearing again: the
  person asked. Returns `{:ok, row}`.
  """
  def follow(host_id, email, opts \\ []) when is_integer(host_id) do
    email = normalize(email)
    confirmed? = Keyword.get(opts, :confirmed, true)

    cond do
      not is_binary(email) or not Autogenesis.CsvIngest.email?(email) ->
        {:error, :no_email}

      host_email?(host_id, email) ->
        {:error, :self}

      true ->
        row = get(host_id, email) || %__MODULE__{host_id: host_id, email: email}

        # An address that already follows, confirmed, stays confirmed – a
        # second sign-up on the public page must not un-confirm somebody.
        confirmed? = confirmed? or (row.id != nil and row.following and row.confirmed)

        row
        |> changeset(%{
          host_id: host_id,
          email: email,
          user_id: Keyword.get(opts, :user_id) || row.user_id,
          name: Keyword.get(opts, :name) || row.name,
          following: true,
          confirmed: confirmed?,
          followed_at: now(),
          # Only the person can lift their own stop. An UNCONFIRMED follow is
          # an address somebody typed – possibly not its owner – so it leaves
          # a stop exactly where it is; confirming (`confirm/1`) lifts it.
          stopped_at: if(confirmed?, do: nil, else: row.stopped_at),
          source_build_id: Keyword.get(opts, :source_build_id) || row.source_build_id,
          door: Keyword.get(opts, :door) || row.door
        })
        |> Repo.insert_or_update()
    end
  end

  @doc """
  The public page's sign-up: an address somebody TYPED, so it follows only
  once it confirms. Sends the confirmation and returns `:ok` whatever
  happened, so the form never tells a stranger whether an address was
  already on the host's list.
  """
  def request_follow(host_id, email, opts \\ []) when is_integer(host_id) do
    opts = [door: "public_page"] |> Keyword.merge(opts) |> Keyword.put(:confirmed, false)

    case follow(host_id, email, opts) do
      # One confirmation a day per address and host: the form is open to
      # anybody, and typing somebody else's address must not become a way to
      # fill their inbox.
      {:ok, %{confirmed: false} = row} ->
        if Autogenesis.SpamGuard.allow?({:follow_confirm, host_id, row.email}, [{1, 86_400}]),
          do: send_confirmation(row)

      _ ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc "Confirm a public-page sign-up from its emailed link."
  def confirm(token) do
    with {:ok, [host_id, email]} <- read(token, @confirm_salt),
         %__MODULE__{} = row <- get(host_id, email),
         # The owner of the address said yes from their own inbox: this, and
         # only this, lifts an earlier "Stop hearing from <host>".
         {:ok, row} <- row |> change(confirmed: true, following: true, stopped_at: nil) |> Repo.update() do
      track("host_follow_confirmed", host_id, row.source_build_id, %{"door" => row.door || "public_page"})
      {:ok, row}
    else
      _ -> :error
    end
  end

  @doc "Asked to follow and not yet confirmed from the email."
  def pending?(host_id, email) do
    match?(%__MODULE__{following: true, confirmed: false}, get(host_id, email))
  rescue
    _ -> false
  end

  @doc "Stop following, without stopping everything (the in-app switch)."
  def unfollow(host_id, email) do
    case get(host_id, email) do
      %__MODULE__{} = row -> row |> change(following: false) |> Repo.update()
      nil -> {:ok, nil}
    end
  end

  @doc "Does this address follow this host (confirmed, not stopped)?"
  def following?(host_id, email) do
    match?(%__MODULE__{following: true, confirmed: true, stopped_at: nil}, get(host_id, email))
  rescue
    _ -> false
  end

  @doc "Everybody who follows this host and can be written to."
  def followers(host_id) when is_integer(host_id) do
    from(r in __MODULE__,
      where: r.host_id == ^host_id and r.following == true and r.confirmed == true and is_nil(r.stopped_at),
      order_by: [desc: r.followed_at]
    )
    |> Repo.all()
  end

  def followers(_), do: []

  @doc "How many follow this host."
  def follower_count(host_id) when is_integer(host_id) do
    from(r in __MODULE__,
      where: r.host_id == ^host_id and r.following == true and r.confirmed == true and is_nil(r.stopped_at),
      select: count(r.id)
    )
    |> Repo.one()
  rescue
    _ -> 0
  end

  def follower_count(_), do: 0

  # ── stopping ───────────────────────────────────────────────────────────────

  @doc """
  "Stop hearing from <host>": no invitation from any of this host's events,
  and no follower news. Recorded whether or not the address was ever on the
  table – it is a promise about the future, not a row that has to exist.
  """
  def stop(host_id, email, door \\ "email") when is_integer(host_id) do
    email = normalize(email)

    if is_binary(email) and email != "" do
      row = get(host_id, email) || %__MODULE__{host_id: host_id, email: email}

      result =
        row
        |> changeset(%{host_id: host_id, email: email, following: false, stopped_at: now()})
        |> Repo.insert_or_update()

      track("host_audience_stopped", host_id, nil, %{"door" => door, "was_following" => row.following == true})
      result
    else
      {:error, :no_email}
    end
  end

  @doc "Has this address asked to stop hearing from this host?"
  def stopped?(host_id, email) when is_integer(host_id) and is_binary(email) do
    Repo.exists?(
      from(r in __MODULE__, where: r.host_id == ^host_id and r.email == ^normalize(email) and not is_nil(r.stopped_at))
    )
  rescue
    _ -> false
  end

  def stopped?(_, _), do: false

  @doc "The set of stopped addresses for a host – one query for a whole list."
  def stopped_set(host_id) when is_integer(host_id) do
    from(r in __MODULE__, where: r.host_id == ^host_id and not is_nil(r.stopped_at), select: r.email)
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def stopped_set(_), do: MapSet.new()

  # ── links ──────────────────────────────────────────────────────────────────

  @doc "The one-tap \"Stop hearing from <host>\" link for this address."
  def stop_url(host_id, email) when is_integer(host_id) and is_binary(email),
    do: AutogenesisWeb.Endpoint.url() <> "/h/" <> sign([host_id, normalize(email)], @stop_salt)

  def stop_url(_, _), do: nil

  @doc "Read a stop link's token: `{:ok, [host_id, email]}` or `:error`."
  def read_stop(token), do: read(token, @stop_salt)

  defp confirm_url(host_id, email),
    do: AutogenesisWeb.Endpoint.url() <> "/hf/" <> sign([host_id, normalize(email)], @confirm_salt)

  defp sign(data, salt), do: Phoenix.Token.sign(AutogenesisWeb.Endpoint, salt, data)

  # A stop link must keep working for as long as the email it rode in can be
  # opened; a confirmation, a week.
  defp read(token, @stop_salt = salt) when is_binary(token),
    do: Phoenix.Token.verify(AutogenesisWeb.Endpoint, salt, token, max_age: :infinity)

  defp read(token, salt) when is_binary(token),
    do: Phoenix.Token.verify(AutogenesisWeb.Endpoint, salt, token, max_age: 7 * 86_400)

  defp read(_, _), do: :error

  # ── the host's name ────────────────────────────────────────────────────────

  @doc "What a follower calls this host: the name they sign with."
  def host_name(host_id) when is_integer(host_id) do
    case Repo.get(User, host_id) do
      %User{} = u -> User.signature_name(u)
      _ -> "the host"
    end
  rescue
    _ -> "the host"
  end

  def host_name(_), do: "the host"

  defp host_email?(host_id, email) do
    case Repo.get(User, host_id) do
      %User{email: e} when is_binary(e) -> normalize(e) == email
      _ -> false
    end
  end

  # ── past guests: Invite's source ───────────────────────────────────────────

  @doc """
  Everyone who has been on the host's events and left an address, grouped by
  event, newest first: `[%{"build_id", "title", "date", "people" =>
  [%{"email", "name", "came", "yes", "waited"}]}]`. `except` is the event
  being invited to (its own people are not "past").

  Left out: the host, and a guest record whose address BOUNCED (breakage the
  host fixes in People, not a decision anybody made).

  Nobody is left out for a choice THEY made – not an address that stopped
  hearing from this host, not one that unsubscribed from an event's emails.
  A list the host reads that shrinks when a guest opts out tells the host who
  opted out, by subtraction. Those choices are honoured at the SEND
  (`Invites.send/4`, silently), which is where they cannot be read off.
  """
  def past_guests(host_id, except \\ nil)

  def past_guests(host_id, except) when is_integer(host_id) do
    host_email = host_id |> then(&Repo.get(User, &1)) |> then(&(&1 && normalize(&1.email)))

    # TEAMS-PLAN §2: a team's events for a team; a person's own (not their
    # teams') for a person.
    builds =
      from(b in Build,
        order_by: [desc: b.updated_at],
        limit: @events_cap
      )
      |> Autogenesis.Teams.hosted_by(host_id)
      |> Repo.all()
      |> Enum.reject(&(&1.id == except))

    groups = Enum.map(builds, &people_of/1)

    # One query for every account named anywhere in these events.
    account_ids =
      groups
      |> Enum.flat_map(fn {_b, keys, _p} -> Map.keys(keys) end)
      |> Enum.flat_map(fn k ->
        case Integer.parse(k) do
          {id, ""} -> [id]
          _ -> []
        end
      end)
      |> Enum.uniq()

    users = if account_ids == [], do: %{}, else: from(u in User, where: u.id in ^account_ids) |> Repo.all() |> Map.new(&{to_string(&1.id), &1})

    groups
    |> Enum.map(fn {b, keys, participants} ->
      people =
        keys
        |> Enum.flat_map(fn {key, marks} ->
          case contact(key, users, participants, marks) do
            # SEND-PLAN §7: the number rides along when the record has one, so
            # a host inviting their past guests can reach the ones they only
            # have a number for. Absent rather than nil when there is none –
            # the picker asks "has a phone", and a key that is always there
            # with a null in it is the shape that makes that read wrong.
            {email, name, phone} when is_binary(phone) ->
              [Map.merge(marks, %{"email" => email, "name" => name, "phone" => phone})]

            {email, name, _} ->
              [Map.merge(marks, %{"email" => email, "name" => name})]

            nil ->
              []
          end
        end)
        # THE HOST'S OWN PAST GUESTS, INCLUDING THE ONES WHO STOPPED (owner,
        # Sep 19 2026). They used to be filtered out here, which read as
        # discretion and was the opposite: a host who invited 150 people and
        # saw 148 of them in this list had learned, by subtraction, that two
        # of them asked not to hear from them. The same leak as any other
        # count that moves.
        #
        # They are listed, and `Invites.send/4` skips them SILENTLY – so the
        # list is the truth, the send is the guest's choice, and neither one
        # reports the other. Nothing here can be subtracted from anything.
        |> Enum.reject(&(&1["email"] == host_email))
        |> Enum.uniq_by(& &1["email"])
        |> Enum.sort_by(&String.downcase(&1["name"] || &1["email"]))

      %{
        "build_id" => b.id,
        "title" => b.title,
        "date" => Autogenesis.Occurrence.next_iso(b) || b.lifecycle_param,
        "people" => people
      }
    end)
    |> Enum.reject(&(&1["people"] == []))
  rescue
    e ->
      Logger.warning("HostAudience.past_guests failed: #{Exception.message(e)}")
      []
  end

  def past_guests(_, _), do: []

  # `{build, %{key => marks}, %{token => participant}}` for one event.
  defp people_of(%Build{} = b) do
    came =
      if Autogenesis.Attendance.retro?(b) or Autogenesis.PagePhase.past?(b),
        do: b |> Autogenesis.Attendance.keys() |> MapSet.new(&to_string/1),
        else: MapSet.new()

    yes = b.id |> Autogenesis.Rsvps.member_keys("going") |> MapSet.new(&to_string/1)
    {waited, loose} = waitlist_keys(b)

    keys =
      [came, yes, waited]
      |> Enum.reduce(MapSet.new(), &MapSet.union/2)
      |> Map.new(fn k ->
        {k, %{"came" => MapSet.member?(came, k), "yes" => MapSet.member?(yes, k), "waited" => MapSet.member?(waited, k)}}
      end)

    # A line row with no person behind it but an address it was left with.
    keys =
      Enum.reduce(loose, keys, fn email, acc ->
        Map.put_new(acc, "email:" <> email, %{"came" => false, "yes" => false, "waited" => true})
      end)

    participants = b.id |> Autogenesis.Participants.list() |> Map.new(&{&1.token, &1})
    {b, keys, participants}
  rescue
    _ -> {b, %{}, %{}}
  end

  defp waitlist_keys(%Build{} = b) do
    ast =
      case Jason.decode(b.raw_code || "") do
        {:ok, %{} = a} -> a
        _ -> %{}
      end

    case Autogenesis.Rsvps.waitlist_collection(ast) do
      nil ->
        {MapSet.new(), []}

      coll ->
        rows = Autogenesis.Rsvps.waitlist_rows(b.id, coll)

        keys =
          rows
          |> Enum.map(&to_string(&1["customer_token"] || &1["created_by"] || ""))
          |> Enum.reject(&(&1 == ""))
          |> MapSet.new()

        loose =
          rows
          |> Enum.filter(&(to_string(&1["customer_token"] || &1["created_by"] || "") == ""))
          |> Enum.map(&normalize(&1["email"]))
          |> Enum.filter(&(is_binary(&1) and String.contains?(&1, "@")))

        {keys, loose}
    end
  rescue
    _ -> {MapSet.new(), []}
  end

  # `{email, name, phone}` – the phone is nil for an account, because accounts
  # have no number on them (SEND-PLAN §7). Which is the right way round for the
  # host this list is for: an open-house sign-in sheet produces GUEST RECORDS,
  # and those carry a number.
  defp contact("email:" <> email, _users, _participants, _marks), do: {email, nil, nil}

  defp contact(key, users, participants, _marks) do
    case Map.get(users, key) do
      %User{email: e} = u when is_binary(e) and e != "" ->
        {normalize(e), User.signature_name(u), nil}

      _ ->
        case Map.get(participants, key) do
          # AND THE UNSUBSCRIBED ARE IN IT (owner, Sep 19 2026). The `stopped`
          # filter came off this list in the pass below; this one stayed, and
          # it leaks the same way for the same reason – 150 invited, 148
          # listed, and the host has learned something about the other two.
          #
          # It was also wrong on its own terms. `email_opt_out` is a column on
          # the PARTICIPANT, so it means "not this event's email" – and this
          # list exists to invite somebody to a DIFFERENT event. A guest who
          # muted last month's standing dinner has not declined next month's
          # party. The host-level "stop hearing from this host" is the setting
          # that would mean that, it is honoured in `Invites.send/4`, and it is
          # honoured there SILENTLY.
          %{email: e} = p when is_binary(e) and e != "" ->
            # A BOUNCE IS NOT A DECISION, and it is dropped for a different
            # reason: the address is broken, People's "invitations bounced" row
            # is where the host is told so they can fix it, and re-offering a
            # dead address here would only send the invitation into the ground.
            if Autogenesis.Sandbox.Participant.bounced?(p),
              do: nil,
              else: {normalize(e), p.name, Autogenesis.Participants.normalize_phone(p.phone)}

          _ ->
            nil
        end
    end
  end

  @doc """
  The followers as Invite contacts (`%{email:, name:}`) – "People who follow
  you". Stopped addresses are never followers (`followers/1`).
  """
  def follower_contacts(host_id) do
    host_id
    |> followers()
    |> Enum.map(fn f ->
      # SEND-PLAN §7: the number when the row holds one, absent when it does
      # not – the same shape `past_guests/2` uses, so one picker reads both.
      base = %{email: f.email, name: f.name}
      if is_binary(f.phone) and f.phone != "", do: Map.put(base, :phone, f.phone), else: base
    end)
  end

  # ── follower news: a new event on the public page ──────────────────────────

  @told_key "followers_told"

  @doc """
  An event just went on the host's public page, or got the date that puts it
  there: tell the host's followers, ONCE per event. Called from every writer
  that can make an event listed (`Sandbox.set_event_details/3`,
  `set_lifecycle/3`, `set_visibility/3`); a cheap no-op for everything else,
  because the listing test reads fields the caller already holds and only a
  listed event reaches the Store.
  """
  def maybe_tell_followers(%Build{} = b) do
    if listed?(b) and Sandbox.Store.get_raw(b.id, @told_key, nil) == nil do
      Sandbox.Store.put_quiet(b.id, @told_key, %{"at" => DateTime.to_iso8601(now())})
      contacts = followers(Autogenesis.Teams.host_id(b))

      if contacts != [] do
        Autogenesis.Workers.FollowerNews.schedule(b.id, Enum.map(contacts, & &1.email), 0)
      end
    end

    :ok
  rescue
    e ->
      Logger.warning("HostAudience.maybe_tell_followers failed for #{inspect(Map.get(b, :id))}: #{Exception.message(e)}")
      :ok
  end

  def maybe_tell_followers({:ok, %Build{} = b} = result) do
    maybe_tell_followers(b)
    result
  end

  def maybe_tell_followers(other), do: other

  # The public page's own rule (`Sandbox.list_public_events/2`): anyone with
  # the link, shown to everyone, not called off, not over, with a next date
  # today or later – and the page switched ON (owner, Sep 27 2026), read last
  # so every other event stays a no-op. Nothing is marked told while the page
  # is off; switching it back on sends nothing by itself (the events were not
  # new), and an event's next listing write tells followers as usual.
  defp listed?(%Build{} = b) do
    b.visibility == "link" and b.share_with == "everyone" and is_nil(b.cancelled_at) and
      not Autogenesis.Occurrence.ended?(b) and
      case Autogenesis.Occurrence.next_iso(b) do
        iso when is_binary(iso) -> iso >= Date.to_iso8601(Date.utc_today())
        _ -> false
      end and Autogenesis.PublicPages.on?(Autogenesis.Teams.host_id(b))
  end

  @doc """
  One follower-news email: the new event, in the event's own words (`Words`
  "follow.news.*", so the host can read and change them), with the event's
  button and the one-tap stop. Returns `:sent`, `:skipped` or `:failed`.
  """
  def send_news(%Build{} = b, email) when is_binary(email) do
    host_id = Autogenesis.Teams.host_id(b)

    if stopped?(host_id, email) or not following?(host_id, email) do
      :skipped
    else
      host = host_name(host_id)

      vars = %{
        "host" => host,
        "title" => b.title || "a new event",
        "date_and_time" => Autogenesis.ShareCopy.when_phrase(b),
        "place" => Autogenesis.ShareCopy.place_phrase(b.location)
      }

      case Autogenesis.Accounts.UserNotifier.deliver_follower_news(email,
             subject: Autogenesis.Words.text(b, "follow.news.subject", vars),
             intro: Autogenesis.Words.text(b, "follow.news.intro", vars),
             button: Autogenesis.Words.text(b, "email.open_button", %{"title" => String.slice(b.title || "it", 0, 40)}),
             url: Autogenesis.Addresses.url_for(b),
             header_image: Autogenesis.ShareCard.email_image_url(b),
             host: host,
             stop_url: stop_url(host_id, email)
           ) do
        {:ok, _} -> :sent
        _ -> :failed
      end
    end
  rescue
    _ -> :failed
  end

  defp send_confirmation(%__MODULE__{} = row) do
    host = host_name(row.host_id)

    Autogenesis.Accounts.UserNotifier.deliver_follow_confirmation(row.email,
      host: host,
      url: confirm_url(row.host_id, row.email),
      stop_url: stop_url(row.host_id, row.email)
    )

    :ok
  rescue
    _ -> :ok
  end

  defp track(event, host_id, build_id, props) do
    Autogenesis.Funnel.track(event, %{user_id: host_id, build_id: build_id, props: props})
  rescue
    _ -> :ok
  end
end
