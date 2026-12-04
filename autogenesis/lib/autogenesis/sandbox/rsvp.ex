defmodule Autogenesis.Sandbox.Rsvp do
  @moduledoc """
  HOST-PLAN §1a — one member's answer to one event. The RSVP is an AUDIENCE
  fact (server-owned, like the roster it decorates); pages READ it through
  the platform-backed `Rsvp` component and never compute or store it.

  `member_key` is the unified member id (account id as a string, or a
  participant token). `status` ∈ going | maybe | no.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(going maybe no)
  @approvals ~w(pending approved declined)
  @note_max 140
  @plus_ones_hard_cap 10

  schema "rsvps" do
    belongs_to :build, Autogenesis.Sandbox.Build
    field :member_key, :string
    field :status, :string
    field :plus_ones, :integer, default: 0
    field :note, :string
    field :set_by, :string
    field :approval, :string
    # CARE-PLAN §1: the per-EVENT copy of the guest's needs (dietary/access
    # + note) — what they confirmed for this event; the profile is the
    # prefill, this is the truth the host plans around.
    field :needs, :map, default: %{}
    # ROUNDS-PLAN (sessions): the SESSION this answer is for — a run, a
    # rehearsal, a class — when the page's Rsvp names one ("for"); "" is
    # the event itself. Session rows carry no capacity, needs or approval:
    # attendance for one occurrence, nothing more.
    field :item_key, :string, default: ""
    # PHASE-PLAN §2: how they are getting there (driving | need_ride |
    # own_way) and, for a driver, how many spare seats. Asked only when the
    # page's Rsvp declares "transport": true. Per-EVENT by design — this is
    # exactly the fact CARE-PLAN says must not migrate to the profile.
    field :transport, :string
    field :spare_seats, :integer, default: 0
    # P2P-PLAN §2: "let the others sorting lifts see my name", off by default.
    # `Transport.people/2` stays the host's read; this is the guest's own
    # consent, and a name crosses only between two people who have both given
    # it. Per-EVENT like transport itself, for the same CARE-PLAN reason: a
    # person may be happy to be seen needing a lift to a friend's dinner and
    # not to a work thing.
    field :share_transport, :boolean, default: false
    # VIRTUAL-PLAN §M4: which way they are coming to a HYBRID event
    # (in_person | online). Unlike transport, no page declares this — the
    # question follows the platform's own `channel` column, so a hybrid event
    # asks by being hybrid. nil on every event with one way in, and on every
    # row that has not said. Rides `going` only: a maybe has not committed to
    # a room, and asking a no which way they are not coming has no reader.
    field :mode, :string
    # ASKS-PLAN §1: this guest's answers to the questions the page's Rsvp
    # declares in "asks" — %{"shirt_size" => "M", "shuttle" => true}. Coerced
    # against the declaration before it gets here (Asks.normalize_answers/2),
    # so a value in this map is always one the platform can read back and
    # tally. Per EVENT, exactly like transport.
    field :answers, :map, default: %{}
    # GUESTS §1: the people this guest is bringing, BY NAME — a list of
    # %{"name" => "Ana"}, never longer than plus_ones. Asked only when the
    # page's Rsvp declares "guest_names" ("optional" | "required"); in
    # "required" the party size is derived FROM this list (Guests.seats/3).
    # A name here is a name and nothing else: no member key, no roster row,
    # unreachable and unaddressable, exactly as Claims refuses to match a
    # typed name back to a person. Per EVENT, like needs and answers.
    field :guests, {:array, :map}, default: []
    # MULTIDAY-PLAN §4: the days of a several-day event this guest is coming
    # to, as 1-based DAY NUMBERS (never dates, so moving the event keeps the
    # answer). [] = the whole event. Asked only when the page's Rsvp declares
    # "days": true and the event runs more than one day; read through
    # `Autogenesis.RsvpDays`, which drops numbers past the current span.
    field :days, {:array, :integer}, default: []

    # UX-AUDIT-3 M7: a HOST ticks who has paid, on an event with a price.
    # Deliberately NOT in `cast` – a guest's answer can never mark itself
    # paid; `Rsvps.set_paid/3` is the one writer.
    field :paid_at, :utc_datetime

    # UX-AUDIT-5 M2: when this person last SET their status (the guest, or a
    # host answering for them). Against the build's `day_moved_at` it says
    # whether a yes was given before the day moved (`Autogenesis.DayMove`).
    # Deliberately NOT in `cast`, like `paid_at` – `Rsvps.set/4` stamps it
    # with the server's clock whenever a status is sent, and no client
    # payload can claim an answer is newer than it is.
    field :status_at, :utc_datetime

    # UX-AUDIT-5 L4: on an event where the host lets people in one by one,
    # somebody already let in who asks to bring MORE people. `plus_ones` stays
    # at what the host let in (what the headcount counts); this is the bigger
    # party they asked for, until a host says yes or "just them". Nil when
    # nothing is waiting. Only ever written from `write_rsvp/6` and the
    # host's decision – never straight from a client payload.
    field :plus_ones_asked, :integer

    # THEY WENT THROUGH THE GOING STEP, and these are the questions it asked
    # them (audit review, Sep 19 2026). Without this, "has an unanswered
    # question" was the only test available, so SKIPPING an optional question
    # — a thing the step invites — looked the same as never having seen the
    # step, and one-tap Going was refused ever after. A question the host adds
    # later is not in `step_keys`, so it re-opens the step, which is what the
    # rule meant all along. Server-written, from the step's own payload.
    field :step_done_at, :utc_datetime
    field :step_keys, {:array, :string}
    # TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1): the team name this answer gave,
    # on an Rsvp declaring `teams`. Its people are the member and the named
    # guests they bring (`guests`); nil reads as those names.
    field :team, :string

    timestamps(type: :utc_datetime)
  end

  @doc "The closed status vocabulary."
  def statuses, do: @statuses

  @doc "The approval vocabulary (nil = the event doesn't gate)."
  def approvals, do: @approvals

  @doc "The hard ceiling on plus-ones regardless of the event's own cap."
  def plus_ones_hard_cap, do: @plus_ones_hard_cap

  def changeset(rsvp, attrs) do
    rsvp
    |> cast(attrs, [
      :build_id,
      :member_key,
      :status,
      :plus_ones,
      :note,
      :set_by,
      :approval,
      :needs,
      :item_key,
      :transport,
      :spare_seats,
      :share_transport,
      :mode,
      :answers,
      :guests,
      :days,
      :plus_ones_asked,
      :step_done_at,
      :step_keys,
      :team
    ])
    |> update_change(:item_key, &String.slice(&1 || "", 0, 80))
    |> update_change(:team, &clean_team/1)
    |> update_change(:note, &clean_note/1)
    |> update_change(:needs, &Autogenesis.Needs.normalize/1)
    # Belt to normalize_answers/2's braces: the coercion needs the page's
    # declaration and happens upstream, but nothing scalar-shaped and
    # over-long gets past here even if a future caller forgets.
    |> update_change(:answers, &cap_answers/1)
    |> trim_party()
    # Same belt for the guest list: Guests.normalize/2 has already run against
    # the page's declaration upstream, but nothing over-long or over-many gets
    # past here even if a future caller forgets.
    |> update_change(:guests, &cap_guests/1)
    # Same belt once more: RsvpDays.normalize/2 has already run against the
    # event's span upstream; nothing out of range or repeated gets past here.
    |> update_change(:days, &cap_days/1)
    |> validate_required([:build_id, :member_key, :status])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:approval, @approvals)
    |> validate_inclusion(:transport, Autogenesis.Transport.modes())
    |> validate_inclusion(:mode, Autogenesis.Cohort.modes())
    |> validate_number(:spare_seats,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: Autogenesis.Transport.seats_max()
    )
    |> validate_number(:plus_ones,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @plus_ones_hard_cap
    )
    |> validate_length(:note, max: @note_max)
    |> unique_constraint([:build_id, :member_key, :item_key])
  end

  # A last-ditch cap: at most one value per declared question, and only
  # scalars. Asks.normalize_answers/2 has already done the real work.
  #
  # …plus the party's answers (`Asks.party_key/0`): one map of scalars per
  # person a guest brings, capped the same way. F64 (Journey 60): this cap
  # kept scalars only, so a studio's "anything we should avoid for you?"
  # asked of each person kept the guest's own answer and silently dropped
  # their companion's – on the first Going and on every catch-up save.
  defp cap_answers(m) when is_map(m) do
    party = Autogenesis.Asks.party_key()

    own =
      m
      |> Map.delete(party)
      |> cap_scalars()

    case Map.get(m, party) do
      l when is_list(l) and l != [] ->
        Map.put(own, party, l |> Enum.take(@plus_ones_hard_cap) |> Enum.map(&if(is_map(&1), do: cap_scalars(&1), else: %{})))

      _ ->
        own
    end
  end

  defp cap_answers(_), do: %{}

  # The party's answers follow the party: Theo going from +1 to just himself
  # keeps no answer for a companion who is no longer coming. A party waiting
  # on a host for more seats (`plus_ones_asked`) keeps the answers it sent
  # for them – F71 (Journey 62): trimmed to the seats already let in, Noor's
  # answer was gone by the time the host said yes, and the question came back.
  defp trim_party(cs) do
    party = Autogenesis.Asks.party_key()

    case get_field(cs, :answers) do
      %{^party => l} = answers when is_list(l) ->
        n = max(get_field(cs, :plus_ones) || 0, get_field(cs, :plus_ones_asked) || 0)

        cond do
          length(l) <= n -> cs
          n == 0 -> put_change(cs, :answers, Map.delete(answers, party))
          true -> put_change(cs, :answers, Map.put(answers, party, Enum.take(l, n)))
        end

      _ ->
        cs
    end
  end

  defp cap_scalars(m) do
    m
    |> Enum.filter(fn {k, v} -> is_binary(k) and (is_binary(v) or is_number(v) or is_boolean(v)) end)
    |> Enum.take(Autogenesis.Asks.max_questions())
    |> Map.new(fn
      {k, v} when is_binary(v) -> {k, String.slice(v, 0, Autogenesis.Asks.text_max())}
      {k, v} -> {k, v}
    end)
  end

  defp cap_guests(l) when is_list(l), do: Autogenesis.Guests.normalize(l, @plus_ones_hard_cap)
  defp cap_guests(_), do: []

  defp cap_days(l) when is_list(l) do
    l
    |> Enum.filter(&(is_integer(&1) and &1 >= 1 and &1 <= Autogenesis.Sandbox.Build.max_span_days()))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp cap_days(_), do: []

  defp clean_note(nil), do: nil

  defp clean_note(s) when is_binary(s) do
    case s |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "") |> String.trim() do
      "" -> nil
      t -> String.slice(t, 0, @note_max)
    end
  end

  defp clean_note(other), do: other

  @team_max 40

  @doc "The longest team name kept."
  def team_max, do: @team_max

  defp clean_team(s) when is_binary(s) do
    case s |> String.replace(~r/[\x00-\x1F\x7F]/, "") |> String.trim() do
      "" -> nil
      t -> String.slice(t, 0, @team_max)
    end
  end

  defp clean_team(_), do: nil
end
