defmodule Autogenesis.HostCard do
  @moduledoc """
  TWO DOORS, ONE WRITE (owner ruling, Sep 17 2026): "even if something is
  platform controlled – the AI assistant is a door users will inevitably use,
  and some will hope to rely on a chat mechanism for their control, and we
  should enable it."

  Every host control that has a static door (Settings, People, the desk, the
  artwork sheet) and is not one of the event's FACTS (`Autogenesis.FactChange`
  owns those) gets a second door here: Ask Mimi proposes it as a marker, the
  channel checks the marker against the build with this module, and the host
  sees ONE card – before → after in plain words, one button. Nothing applies
  without that tap, and the tap calls the SAME channel event the static door
  calls (`set_event_details`, `cancel_event`, `restore_event`, `set_cohost`,
  `regenerate_motif`, `set_motif_variant`, `set_slug`, `fork_event`), so the
  validation, the notices and the permission check are the static door's own.

  What is checked here is only what makes a card honest: a value that would
  not save, a person who is not on the list, a change that is already true.
  Those come back as `{:error, words}` / `:same` and the channel says them in
  the answer instead of drawing a card that would fail on the tap.

  DELIBERATELY NOT HERE: deleting the event and "Start it over". Both destroy
  what guests left on it and cannot be undone; a one-tap card under a chat
  answer is the wrong weight for that, so Ask Mimi says where they are instead.
  """

  require Logger

  alias Autogenesis.ShareCopy
  alias Autogenesis.Sandbox.Build

  # The settings a [[details:]] marker may carry, in the order a card lists
  # them. Every one is a `set_event_details` column; the facts (when, where,
  # cost, spots) are FactChange's and never ride here.
  # SETTINGS-PLAN §4: chip-in and its gate ride here too – the amount is the
  # cost, a fact, so it stays [[change:]]'s.
  @settings_keys ~w(guest_privacy guest_list reveal_at list_reveal_at invite_policy chat_closed photo_drop photo_approval rsvp_deadline plus_ones_max check_in check_in_public setting round_reset share_with memory_public arrival_note channel join_url outcome_target outcome_floor payment payment_required)

  # The cards beyond settings. The owner-only ones mirror their static doors'
  # own gates: co-hosts (`set_cohost`), the artwork (`with_motif_owner`,
  # `regenerate_motif`), the custom address (`Sandbox.set_slug`) and running it
  # again (`fork_event`).
  # `look` (SAVED LOOKS, Sep 17 2026) is a host's own saved look, applied by
  # the build channel's owner-only `apply_look`.
  # `page` (PUBLIC-PAGE-PLAN part 2): the owner's public page – its look,
  # words, layout and pins – which is account-level, so it is the owner's.
  # `add_guest` (UX-AUDIT-4 M4): somebody on the list by name – any host.
  # `hand_over` (UX-AUDIT-5 M5): hand the event to a co-host – the owner's,
  # offered ONLY when the owner asks for it; the tap is `offer_host`.
  # `round_off` (ROUND-DAY-PLAN §1): one round of a series – any host. The
  # tap is `round_off`, Event details' own door.
  # `rules` (owner, Sep 25 2026): the host's own moderation rules ("no red
  # shirts in any photo") – any host, the second door beside the moderation
  # job's "Add your own rules". The tap is `set_screen_rules`.
  # `message` (UX-AUDIT-12, Sep 26 2026): one of Mimi's messages – its words,
  # on or off, when it goes – any host; the taps are the words sheet's, the
  # "When Mimi asks" sheet's, the countdown's switch and `set_message_time`.
  # `zoom` (CALLS-PLAN §3.2, Sep 26 2026): Mimi makes the event's Zoom meeting
  # on the ASKING host's Zoom – any host. The tap is `call_create`, Event
  # details' own door, which refuses in words when that host has no Zoom.
  # `team` (TEAMS-PLAN §2): who hosts the event – the owner or one of their
  # teams. The owner's; the tap is `set_event_team`, Event settings' own door.
  @card_kinds ~w(call_off round_off back_on cohost artwork custom_address again look page add_guest hand_over brand rules lock_place message zoom team)
  # UX-AUDIT-12 (Sep 26 2026): `artwork` and `look` left this list – the page
  # is every host's, and a look is the asking host's own saved one.
  @owner_kinds ~w(cohost custom_address again page hand_over brand)

  @booleans ~w(chat_closed photo_drop photo_approval check_in check_in_public memory_public payment_required)

  # `approval` is a valid guest_list value and deliberately not offered, as
  # on the Settings page; `people` for share_with needs names ticked one by
  # one and is not offered either.
  @enums %{
    "guest_privacy" => ~w(open rsvp approval),
    "guest_list" => ~w(same open rsvp hosts),
    "invite_policy" => ~w(members hosts),
    "setting" => ~w(outdoor indoor mixed unknown),
    "round_reset" => ~w(next_day manual),
    "share_with" => ~w(none friends mutuals everyone),
    "channel" => ~w(in_person virtual hybrid)
  }

  @privacy_keys ~w(guest_privacy guest_list reveal_at list_reveal_at)
  @photo_keys ~w(photo_drop photo_approval)

  def settings_keys, do: @settings_keys
  def card_kinds, do: @card_kinds
  def owner_kinds, do: @owner_kinds

  # ── settings ([[details:]]) ─────────────────────────────────────────────

  @doc """
  A settings marker as a card: `{:ok, %{"kind" => "details", "fields",
  "confirm"}}`, `:same`, `{:error, words}`, or nil when it carried nothing.
  `fields` are exactly what `set_event_details` takes, and only the ones that
  change.

  CHIP-IN WITH NOWHERE TO SEND IT (Sep 30 2026). The settings sheet asks for
  the owner's Venmo, Cash App or PayPal right beside the switch; this card
  used to refuse instead ("add one in Settings first"). Now, for the OWNER,
  it comes back with `"needs_handle" => true` and whatever handle the ask
  named (`venmo=` / `cashapp=` / `paypal=`, as `"handles"`), and the desk
  asks where chip-ins go before it turns chip-in on. Handles are the owner's
  account's, so a co-host is told the owner adds one. `opts`: `owner?:`.
  """
  def settings_card(build, raw, today \\ nil, opts \\ [])

  def settings_card(%{} = build, raw, today, opts) when is_map(raw) do
    handles = typed_handles(raw)
    raw = Map.take(raw, @settings_keys)

    if raw == %{} do
      nil
    else
      case settings(build, raw, today) do
        {:ok, fields} -> settings_card_for(build, fields, handles, Keyword.get(opts, :owner?, false))
        other -> other
      end
    end
  end

  def settings_card(_build, _raw, _today, _opts), do: nil

  defp settings_card_for(build, fields, handles, owner?) do
    card = %{"kind" => "details", "fields" => fields, "confirm" => settings_confirm(build, fields, handles)}

    cond do
      fields["payment"] != "chip_in" or Autogenesis.Payment.handles(build) != %{} ->
        {:ok, card}

      owner? ->
        {:ok, card |> Map.put("needs_handle", true) |> Map.put("handles", handles) |> put_in(["confirm", "ok"], "Add it and turn on")}

      true ->
        {:error, "Chip-ins go to the owner's own Venmo, Cash App or PayPal, and they haven't added one yet – ask them to add it."}
    end
  end

  # The handles an ask named ("my venmo is @maya-r" → venmo=maya-r), cleaned
  # the way the profile cleans them (trim, no leading @, capped).
  defp typed_handles(raw) do
    for key <- Autogenesis.Accounts.User.payment_fields(),
        v = raw[key],
        is_binary(v),
        h = v |> String.trim() |> String.trim_leading("@") |> String.slice(0, 40),
        h != "",
        into: %{},
        do: {key, h}
  end

  @doc "Normalize and check a settings map: `{:ok, changed}` | `:same` | `{:error, words}`."
  def settings(build, raw, today \\ nil) do
    today = today || Autogenesis.FactChange.owner_today(build)

    parsed =
      raw
      |> Map.take(@settings_keys)
      |> Enum.map(fn {k, v} -> {k, value(k, String.trim(to_string(v)), build, today)} end)

    case Enum.find(parsed, &match?({_, {:error, _}}, &1)) do
      {_key, {:error, msg}} ->
        {:error, msg}

      nil ->
        attrs = Map.new(parsed, fn {k, {:ok, v}} -> {k, v} end)

        with :ok <- guard(build, attrs) do
          cs = Build.details_changeset(build, attrs)

          cond do
            not cs.valid? -> {:error, changeset_words(cs)}
            true -> changed(build, cs, attrs)
          end
        end
    end
  end

  defp changed(build, cs, attrs) do
    fields = attrs |> Enum.filter(&differs?(build, cs, &1)) |> Map.new()
    if fields == %{}, do: :same, else: {:ok, fields}
  end

  # The stored reveal compared as an instant, so "…:00.000Z" from the
  # Settings door and "…:00Z" from here are the same moment.
  defp differs?(build, _cs, {"reveal_at", v}), do: instant(Map.get(build, :reveal_at)) != instant(v)
  defp differs?(build, _cs, {"list_reveal_at", v}), do: instant(Map.get(build, :list_reveal_at)) != instant(v)

  # PUBLIC-MEMORIES-PLAN: the switch has a DEFAULT (NULL follows who the
  # event is shown to), so "already true" is asked of the effective answer –
  # "make the memory public" on an event whose memory is already public is
  # nothing to confirm.
  defp differs?(build, _cs, {"memory_public", v}), do: Autogenesis.PublicMemories.public?(build) != v

  defp differs?(build, cs, {key, _v}) do
    field = String.to_existing_atom(key)
    Map.get(build, field) != Ecto.Changeset.get_field(cs, field)
  end

  defp instant(v) when is_binary(v) and v != "" do
    case DateTime.from_iso8601(v) do
      {:ok, dt, _} -> DateTime.truncate(dt, :second)
      _ -> nil
    end
  end

  defp instant(_), do: nil

  defp value(key, v, build, today) do
    cond do
      key in @booleans -> boolean(v)
      Map.has_key?(@enums, key) -> enum(key, String.downcase(v))
      key == "rsvp_deadline" -> deadline(v, today)
      key == "plus_ones_max" -> plus_ones(v)
      key in ["reveal_at", "list_reveal_at"] -> reveal(v, build)
      key in ~w(outcome_target outcome_floor) -> whole(v)
      key == "join_url" -> join_link(v)
      key == "arrival_note" -> {:ok, String.slice(v, 0, 400)}
      key == "payment" -> payment(String.downcase(v))
      true -> {:error, "I couldn't read that setting."}
    end
  end

  defp boolean(v) do
    case String.downcase(v) do
      t when t in ["true", "on", "yes"] -> {:ok, true}
      f when f in ["false", "off", "no"] -> {:ok, false}
      _ -> {:error, "That setting is either on or off."}
    end
  end

  defp enum("guest_list", "same"), do: {:ok, ""}

  defp enum(key, v) do
    if v in Map.fetch!(@enums, key), do: {:ok, v}, else: {:error, "That isn't one of the choices for #{label(key) |> String.downcase()}."}
  end

  defp deadline(v, _today) when v in ["", "none"], do: {:ok, ""}

  defp deadline(v, today) do
    case Date.from_iso8601(String.slice(v, 0, 10)) do
      {:ok, d} ->
        if Date.compare(d, today) == :lt, do: {:error, "That day has already passed."}, else: {:ok, Date.to_iso8601(d)}

      _ ->
        {:error, "That isn't a date."}
    end
  end

  defp plus_ones(v) when v in ["", "any"], do: {:ok, ""}

  defp plus_ones(v) do
    case Integer.parse(v) do
      {n, ""} when n >= 0 and n <= 10 -> {:ok, n}
      _ -> {:error, "Plus-ones go from none up to 10."}
    end
  end

  defp whole(v) when v in ["", "none"], do: {:ok, ""}

  defp whole(v) do
    case Integer.parse(v) do
      {n, ""} when n > 0 -> {:ok, Integer.to_string(n)}
      _ -> {:error, "That needs a whole number."}
    end
  end

  # SETTINGS-PLAN §4: chip-in on or off. Tickets and memberships are named in
  # Settings as coming later, and said so here rather than refused blankly.
  defp payment(v) when v in ["chip_in", "chip-in", "on", "true", "yes"], do: {:ok, "chip_in"}
  defp payment(v) when v in ["", "none", "off", "false", "no"], do: {:ok, ""}

  defp payment(v) when v in ["tickets", "ticket", "membership", "memberships"],
    do: {:error, "Tickets and memberships are coming later – chip-in is the way to collect money for now."}

  defp payment(_), do: {:error, "Chip-in is either on or off."}

  defp join_link(""), do: {:ok, ""}

  defp join_link(v) do
    if Regex.match?(~r/^(https?:\/\/)?[^\s\/.]+(\.[^\s\/.]+)+(\/\S*)?$/i, v),
      do: {:ok, v},
      else: {:error, "That isn't a link."}
  end

  # The host's clock, written as the organizer keeps it (FactChange's
  # owner_tz), stored as the UTC instant the Settings door stores.
  defp reveal(v, _build) when v in ["", "none"], do: {:ok, ""}

  defp reveal(v, build) do
    text = v |> String.replace(" ", "T") |> String.slice(0, 16)

    case NaiveDateTime.from_iso8601(text <> ":00") do
      {:ok, local} ->
        at = local |> NaiveDateTime.add(-owner_minutes(build) * 60, :second) |> DateTime.from_naive!("Etc/UTC")

        if DateTime.compare(at, DateTime.utc_now()) == :gt do
          {:ok, DateTime.to_iso8601(at)}
        else
          {:error, "That moment has already passed."}
        end

      _ ->
        {:error, "That isn't a day and a time."}
    end
  end

  defp owner_minutes(%{id: id}) when is_integer(id) do
    case Autogenesis.Sandbox.Store.get_raw(id, "owner_tz", %{}) do
      %{"minutes" => m} when is_integer(m) and abs(m) <= 900 -> m
      _ -> 0
    end
  rescue
    _ -> 0
  end

  defp owner_minutes(_), do: 0

  # What the static door already refuses or hides, refused here in its words.
  defp guard(build, attrs) do
    cond do
      attrs["guest_privacy"] in ["rsvp", "approval"] and not has_rsvp?(build) ->
        {:error, "This event has no RSVP for guests to answer, so nobody could get past that – it needs one first."}

      Map.has_key?(attrs, "photo_drop") and not photo_drop_offered?(build) ->
        {:error, "This event has no photo drop to switch."}

      Map.has_key?(attrs, "round_reset") and
          Map.get(build, :lifecycle) != "recurring" ->
        {:error, "Only a regular event that keeps rounds ends one by itself."}

      # SETTINGS-PLAN §4: the static door's own rules – the gate needs
      # chip-in. (Chip-in with nowhere to send it is asked, not refused:
      # `settings_card_for/4`.)
      attrs["payment_required"] == true and Map.get(attrs, "payment", Map.get(build, :payment)) != "chip_in" ->
        {:error, "Holding spots for a chip-in needs chip-in on first."}

      true ->
        :ok
    end
  end

  defp has_rsvp?(build) do
    build |> AutogenesisWeb.BuildChannel.Support.decode_ast() |> AutogenesisWeb.BuildChannel.Editing.has_rsvp?()
  rescue
    _ -> true
  end

  defp photo_drop_offered?(build) do
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)

    AutogenesisWeb.BuildChannel.Access.platform_memories?(ast, build) or
      (is_nil(Autogenesis.Memories.spec(ast)) and Autogenesis.Memories.offers_home?(build))
  rescue
    _ -> false
  end

  defp changeset_words(cs) do
    case cs.errors do
      [{_field, {msg, _}} | _] -> "That wouldn't save – #{msg}."
      _ -> "That wouldn't save."
    end
  end

  @doc "The card's confirm for a settings change, in the Settings page's words."
  def settings_confirm(build, fields, handles \\ %{}) do
    lines =
      fields
      |> Enum.sort_by(fn {k, _} -> Enum.find_index(@settings_keys, &(&1 == k)) end)
      |> Enum.map(fn {k, v} -> row(k, label(k), word(build, k, current(build, k)), word(build, k, v)) end)

    body =
      [
        fields["guest_privacy"] == "approval" and Map.get(build, :guest_privacy) != "approval" &&
          "Each new RSVP waits for your yes.",
        Map.has_key?(fields, "guest_privacy") and fields["guest_privacy"] != "approval" and
          Map.get(build, :guest_privacy) == "approval" && "Everyone waiting is let in.",
        fields["reveal_at"] not in [nil, ""] && "Until then guests see the place name and when the address shows.",
        fields["list_reveal_at"] not in [nil, ""] && "Until then guests see how many are coming, not who, and when the names show.",
        fields["invite_policy"] == "hosts" && "Guests can still come – only you and your co-hosts invite.",
        fields["chat_closed"] == true && "Guests still read the chat, and you and Mimi can still post.",
        fields["photo_approval"] == true && "Photos already there stay; new ones wait for you.",
        fields["photo_drop"] == false && "Photos already added stay.",
        fields["memory_public"] == true &&
          "Once it has happened, people who went can put it on their profile. Guests' photos stay private unless they share them.",
        fields["memory_public"] == false && "It comes off every profile it is on.",
        fields["payment"] == "chip_in" &&
          "Once they say Going, guests get a Chip in button to your #{handle_names(build, handles)}. Mimi never touches the money – you tick who's paid.",
        fields["payment_required"] == true && "Each new Going waits until you mark their chip-in as arrived.",
        fields["payment_required"] == false and Autogenesis.Payment.required?(build) &&
          "Everyone waiting on their chip-in is let in.",
        fields["share_with"] == "everyone" && "Anyone can find it on your public page and your website.",
        fields["share_with"] in Build.shown_to_friends() and Map.get(build, :visibility) == "private" &&
          "Only while anyone with the link can get in – this event is invite-only.",
        fields["share_with"] in Build.shown_to_friends() and Map.get(build, :visibility) == "domain" &&
          "Only while anyone with the link can get in – this event is for #{Autogenesis.DomainDoor.label(Map.get(build, :door_domain)) |> String.replace_prefix("Anyone at ", "people at ")}."
      ]
      |> Enum.filter(&is_binary/1)

    %{
      "title" => settings_title(fields),
      "body" => if(body == [], do: nil, else: Enum.join(body, " ")),
      "ok" => "Change it",
      "lines" => lines
    }
  end

  # "Venmo or Cash App" – the owner's handles (saved, else the ones the ask
  # named), named as the button names them.
  defp handle_names(build, typed) do
    names = %{"venmo" => "Venmo", "cashapp" => "Cash App", "paypal" => "PayPal"}
    saved = Autogenesis.Payment.handles(build)
    held = if saved == %{}, do: typed, else: saved

    case Autogenesis.Accounts.User.payment_fields() |> Enum.filter(&Map.has_key?(held, &1)) |> Enum.map(&names[&1]) |> Enum.reject(&is_nil/1) do
      [] -> "Venmo, Cash App or PayPal"
      [one] -> one
      many -> Enum.join(Enum.drop(many, -1), ", ") <> " or " <> List.last(many)
    end
  end

  defp settings_title(fields) do
    keys = Map.keys(fields)

    cond do
      Enum.all?(keys, &(&1 in ~w(payment payment_required))) and fields["payment"] == "chip_in" -> "Turn on chip-in?"
      keys == ["payment"] -> "Turn off chip-in?"
      Enum.all?(keys, &(&1 in @privacy_keys)) -> "Change who sees what?"
      keys == ["invite_policy"] -> "Change who can invite?"
      keys == ["chat_closed"] and fields["chat_closed"] == true -> "Turn off replies in the chat?"
      keys == ["chat_closed"] -> "Turn replies back on?"
      keys == ["memory_public"] and fields["memory_public"] == true -> "Make the memory public?"
      keys == ["memory_public"] -> "Keep the memory private?"
      Enum.all?(keys, &(&1 in @photo_keys)) -> "Change the photos?"
      true -> "Change the settings?"
    end
  end

  defp current(build, "memory_public"), do: Autogenesis.PublicMemories.public?(build)
  defp current(build, key), do: Map.get(build, String.to_existing_atom(key))

  defp label("guest_privacy"), do: "Who sees the address"
  defp label("guest_list"), do: "Who sees who's coming"
  defp label("reveal_at"), do: "Address hidden until"
  defp label("list_reveal_at"), do: "Guest list hidden until"
  defp label("invite_policy"), do: "Who can invite"
  defp label("chat_closed"), do: "Replies in the group chat"
  defp label("photo_drop"), do: "People can add photos"
  defp label("photo_approval"), do: "You check photos first"
  defp label("rsvp_deadline"), do: "RSVPs close"
  defp label("plus_ones_max"), do: "Plus-ones"
  defp label("check_in"), do: "Check-in at the door"
  defp label("check_in_public"), do: "Guests see who's here"
  defp label("setting"), do: "Indoors or out"
  defp label("round_reset"), do: "A round ends"
  defp label("share_with"), do: "Shown to people you know"
  defp label("memory_public"), do: "Memory on profiles"
  defp label("arrival_note"), do: "Getting in"
  defp label("channel"), do: "Where people are"
  defp label("join_url"), do: "Join link"
  defp label("outcome_target"), do: "Hoping for"
  defp label("outcome_floor"), do: "Off if fewer than"
  defp label("payment"), do: "Chip-in"
  defp label("payment_required"), do: "Spot waits for the chip-in"
  defp label(key), do: key

  defp word(_b, "guest_privacy", "rsvp"), do: "After they RSVP"
  defp word(_b, "guest_privacy", "approval"), do: "After you approve them"
  defp word(_b, "guest_privacy", _), do: "Anyone who opens it"
  defp word(_b, "guest_list", "open"), do: "Anyone who opens it"
  defp word(_b, "guest_list", "rsvp"), do: "After they RSVP"
  defp word(_b, "guest_list", "approval"), do: "After you approve them"
  defp word(_b, "guest_list", "hosts"), do: "Only you and your co-hosts"
  defp word(_b, "guest_list", _), do: "Same as the address"
  defp word(b, key, v) when key in ["reveal_at", "list_reveal_at"], do: reveal_word(b, v)
  defp word(_b, "invite_policy", "hosts"), do: "Only hosts invite"
  defp word(_b, "invite_policy", _), do: "Guests can invite others"
  defp word(_b, "chat_closed", true), do: "Off – guests read only"
  defp word(_b, "chat_closed", _), do: "On"
  defp word(_b, "photo_drop", false), do: "Off"
  defp word(_b, "photo_drop", _), do: "On"
  defp word(_b, key, true) when key in ["photo_approval", "check_in", "check_in_public"], do: "On"
  defp word(_b, key, _) when key in ["photo_approval", "check_in", "check_in_public"], do: "Off"
  defp word(_b, "rsvp_deadline", v) when is_binary(v) and v != "", do: ShareCopy.day_phrase(v) || v
  defp word(_b, "rsvp_deadline", _), do: "No deadline"
  defp word(_b, "plus_ones_max", v) when v in [nil, ""], do: "Any +1s"
  defp word(_b, "plus_ones_max", v) when v in [0, "0"], do: "No +1s"
  defp word(_b, "plus_ones_max", v), do: "Up to #{v}"
  defp word(_b, "setting", "outdoor"), do: "Outdoors"
  defp word(_b, "setting", "indoor"), do: "Indoors"
  defp word(_b, "setting", "mixed"), do: "Indoors and out"
  defp word(_b, "setting", _), do: "Not said"
  defp word(_b, "round_reset", "manual"), do: "When you start the next one"
  defp word(_b, "round_reset", _), do: "The next day"
  defp word(_b, "share_with", "friends"), do: "Your friends"
  defp word(_b, "share_with", "mutuals"), do: "Friends of friends"
  defp word(_b, "share_with", "people"), do: "People you picked"
  defp word(_b, "share_with", "everyone"), do: "Everyone – on your public page"
  defp word(_b, "share_with", _), do: "Nobody"
  defp word(_b, "memory_public", true), do: "Public – on the profiles of people who went"
  defp word(_b, "memory_public", _), do: "Private – only for people who went"
  defp word(_b, "channel", "in_person"), do: "In person"
  defp word(_b, "channel", "virtual"), do: "Online"
  defp word(_b, "channel", "hybrid"), do: "In person and online"
  defp word(_b, "channel", _), do: "Not said"
  defp word(_b, "arrival_note", v) when is_binary(v) and v != "", do: v
  defp word(_b, "arrival_note", _), do: "Nothing"
  defp word(_b, "join_url", v) when is_binary(v) and v != "", do: v
  defp word(_b, "join_url", _), do: "No link"
  defp word(_b, "payment", "chip_in"), do: "On"
  defp word(_b, "payment", _), do: "Off"
  defp word(_b, "payment_required", true), do: "Yes"
  defp word(_b, "payment_required", _), do: "No"
  defp word(_b, _key, v) when v in [nil, ""], do: "Not set"
  defp word(_b, _key, v), do: to_string(v)

  defp reveal_word(build, v) do
    case instant(v) do
      nil ->
        "No reveal"

      at ->
        local = DateTime.add(at, owner_minutes(build) * 60, :second)
        hhmm = local |> DateTime.to_time() |> Time.to_string() |> String.slice(0, 5)
        "#{ShareCopy.day_phrase(DateTime.to_date(local))} at #{ShareCopy.time_phrase(hhmm)}"
    end
  end

  defp rules_card(arg, build) do
    # A rule is prose and may hold ";" or "=", so only the leading key is read
    # and everything after it is the rule – not the k=v; k=v split the other
    # cards use.
    pairs =
      case Regex.run(~r/^\s*(add|set)\s*=(.*)$/si, to_string(arg)) do
        [_, key, value] -> %{String.downcase(key) => String.trim(value)}
        _ -> %{"add" => String.trim(to_string(arg))}
      end

    now = Autogenesis.Screening.rules(build) || ""
    add = pairs |> Map.get("add", "") |> String.trim()

    next =
      cond do
        Map.has_key?(pairs, "set") -> String.trim(pairs["set"])
        add == "" -> now
        now == "" -> add
        true -> String.trim_trailing(now) <> "\n" <> add
      end
      |> String.slice(0, Autogenesis.Screening.rules_max())

    off? = Autogenesis.Screening.mode(build) == :off

    cond do
      not Autogenesis.Screening.available?(build) ->
        {:error, "Checking what guests add isn't available on this event."}

      not Map.has_key?(pairs, "set") and add == "" ->
        {:error, nil}

      next == now and not (off? and next != "") ->
        :same

      true ->
        lines =
          [row("rules", "Your rules", if(now == "", do: "None", else: now), if(next == "", do: "None", else: next))] ++
            if(off? and next != "", do: [row("screen", "Checking what guests add", "Off", "On – Mimi asks you first")], else: [])

        {:ok,
         %{
           "kind" => "rules",
           "text" => next,
           "turn_on" => off? and next != "",
           "confirm" => %{
             "title" => if(next == "", do: "Clear your rules?", else: "Change what Mimi keeps out?"),
             "body" =>
               if(off? and next != "",
                 do: "Mimi starts checking photos, videos, messages and entries guests add. She flags anything against your rules and you decide – nothing is hidden without you.",
                 else: "From the next thing a guest adds. Mimi still keeps out what's never okay, whatever the rules say."
               ),
             "ok" => if(next == "", do: "Clear them", else: "Save them"),
             "lines" => lines
           }
         }}
    end
  end

  defp blur_card(on, build) do
    now = Autogenesis.Screening.blur_on?(build)
    off? = Autogenesis.Screening.mode(build) == :off
    word = fn v -> if v, do: "Blur that part", else: "Keep it out" end

    cond do
      not Autogenesis.Screening.available?(build) ->
        {:error, "Checking what guests add isn't available on this event."}

      on == now and not (off? and on) ->
        :same

      true ->
        lines =
          [row("blur", "When a picture breaks a rule", word.(now), word.(on))] ++
            if(off? and on, do: [row("screen", "Checking what guests add", "Off", "On – Mimi asks you first")], else: [])

        {:ok,
         %{
           "kind" => "rules",
           "blur" => on,
           "turn_on" => off? and on,
           "confirm" => %{
             "title" => if(on, do: "Blur instead of keeping out?", else: "Keep pictures out whole?"),
             "body" =>
               if(on,
                 do: "When a guest's picture breaks one of your rules – a logo, a car plate – Mimi blurs that part and checks it again. What's never okay is still kept out whole.",
                 else: "A picture that breaks one of your rules is kept out, as it was."
               ),
             "ok" => if(on, do: "Blur them", else: "Keep them out"),
             "lines" => lines
           }
         }}
    end
  end

  defp row(key, label, from, to), do: %{"key" => key, "label" => label, "from" => from, "to" => to}

  # ── the other cards ─────────────────────────────────────────────────────

  @doc """
  One non-settings card from its marker argument: `{:ok, card}` | `:same` |
  `{:error, words}` | `{:error, nil}` (nothing worth saying) . Permission is
  the caller's (the channel drops owner kinds for a co-host before this).
  """
  def card(kind, arg, build)

  def card("call_off", arg, build) do
    reason = arg |> to_string() |> String.trim() |> String.slice(0, 300)

    if is_nil(Map.get(build, :cancelled_at)) do
      told =
        if reason == "",
          do: "Everyone on it is told straight away",
          else: "Everyone on it is told straight away, with your words: “#{reason}”"

      {:ok,
       %{
         "kind" => "call_off",
         "reason" => reason,
         "confirm" => %{
           "title" => "Call it off?",
           "body" =>
             told <>
               ". Their calendars strike it through. The answers, the chat and the guest list all stay – you can put it back on any time.",
           "ok" => "Call it off",
           "lines" => [row("status", "The event", "On", "Called off")]
         }
       }}
    else
      {:error, "It's already called off."}
    end
  end

  # `[[round_off: Rained out]]`, or `[[round_off: date=2026-10-09; note=…]]`
  # for a later one. The card carries the exact words guests will get, which
  # the tap sends – checked here against the event, so a day it does not have
  # is said in the answer rather than drawn as a card that would fail.
  def card("round_off", arg, build) do
    pairs = pairs_or(arg, "note")
    note = pairs |> Map.get("note", "") |> String.trim() |> String.slice(0, 300)
    note = if note == "", do: nil, else: note

    case Autogenesis.RoundOff.preview(build, Map.get(pairs, "date"), note) do
      {:ok, p} ->
        {:ok,
         %{
           "kind" => "round_off",
           "date" => p["day"],
           "note" => note,
           "text" => p["text"],
           "confirm" => p["confirm"]
         }}

      {:error, words} ->
        {:error, words}
    end
  end

  def card("back_on", _arg, build) do
    if is_nil(Map.get(build, :cancelled_at)) do
      {:error, "It's already on."}
    else
      {:ok,
       %{
         "kind" => "back_on",
         "confirm" => %{
           "title" => "Put it back on?",
           "body" => "Everyone gets told it's back on, with the date and time as they stand now.",
           "ok" => "Put it back on",
           "lines" => [row("status", "The event", "Called off", "On")]
         }
       }}
    end
  end

  def card("cohost", arg, build) do
    pairs = pairs_or(arg, "name")
    name = pairs |> Map.get("name", "") |> String.trim()
    on? = String.downcase(Map.get(pairs, "on", "true")) not in ["false", "off", "no"]

    if name == "", do: {:error, nil}, else: cohost_card(build, name, on?)
  end

  def card("artwork", arg, build) do
    pairs = pairs_or(arg, "new")

    cond do
      Map.has_key?(pairs, "look") -> look_card(build, pairs |> Map.get("look") |> String.downcase())
      Map.has_key?(pairs, "height") -> height_card(build, pairs |> Map.get("height") |> String.downcase() |> String.trim())
      # COVER-PLAN §5 (owner, Sep 28 2026): the photo's framing and zoom, in
      # the words a host uses – the Ask Mimi door onto `set_cover_focus`.
      Map.has_key?(pairs, "frame") or Map.has_key?(pairs, "zoom") -> frame_card(build, pairs["frame"], pairs["zoom"])
      # UX-AUDIT-12 (owner, Sep 26 2026): the host's five saved drawings by
      # Ask Mimi too – put an earlier one back on, or remove one for good.
      Map.has_key?(pairs, "pick") -> drawing_card(build, :pick, pairs["pick"])
      Map.has_key?(pairs, "remove") -> drawing_card(build, :remove, pairs["remove"])
      # A full strip is said now, not by a refused tap: the host removes one
      # to keep drawing (owner, Sep 26 2026).
      Map.has_key?(pairs, "new") and Autogenesis.Motif.drawn_count(build) >= Autogenesis.Motif.max_drawn() ->
        {:error, "You have #{Autogenesis.Motif.max_drawn()} drawings saved – remove one to make room for a new one (say which)."}

      Map.has_key?(pairs, "new") -> new_artwork_card(pairs |> Map.get("new") |> String.slice(0, 300))
      true -> {:error, nil}
    end
  end

  def card("custom_address", arg, build) do
    slug =
      arg
      |> to_string()
      |> String.trim()
      |> String.downcase()
      |> String.replace(~r/^https?:\/\//, "")
      |> String.replace(~r/\.mimi\.example.*$/, "")

    slug = if slug == "none", do: "", else: slug
    address_card(build, slug)
  end

  # SAVED LOOKS: `[[look: Brand]]` – one of the asking HOST's saved looks,
  # matched by name ignoring case (Ask Mimi calls `saved_look_card/2` with
  # the asker; this clause reads the owner's). The tap is `apply_look` with
  # door ask_mimi, which checks the host and the look again.
  def card("look", arg, build), do: saved_look_card(arg, Map.get(build, :owner_id))

  # PUBLIC-PAGE-PLAN part 2: `[[page: pin=on; button=Book a table; accent=#16A34A]]`
  # – the owner's public page, the second door beside Profile settings ›
  # Customize. Checked by `PublicPages.plan/2`, the same write the tap makes
  # (`set_public_page`), so the card never offers what the tap would refuse.
  def card("page", arg, build) do
    owner = Map.get(build, :owner_id)

    with {:ok, params, lines} <- page_params(pairs_or(arg, "look"), build, owner),
         {:ok, _current, _next, what} when what != [] <- Autogenesis.PublicPages.plan(owner, params) do
      {:ok,
       %{
         "kind" => "page",
         "params" => params,
         "confirm" => %{
           "title" =>
             case params["enabled"] do
               true -> "Turn on your public page?"
               false -> "Turn off your public page?"
               _ -> "Change your public page?"
             end,
           "body" => Enum.join(lines, " · ") <> ". Your page and your website show it straight away.",
           "ok" =>
             case params["enabled"] do
               true -> "Turn it on"
               false -> "Turn it off"
               _ -> "Change it"
             end
         }
       }}
    else
      {:ok, _current, _next, []} -> :same
      {:error, _} = error -> error
      _ -> {:error, nil}
    end
  end

  # BRAND (owner, Sep 22 2026) — the second door onto Profile settings' "Your
  # brand": colours the host names, and a picture they attached as their logo.
  # Account-level like the public page, so the owner's alone. Checked here
  # against what the brand holds NOW, so a card that would change nothing is
  # never offered, and a logo that is not the host's own upload is said, not
  # carded.
  def card("brand", arg, build) do
    pairs = pairs_or(arg, "colors")
    owner = Autogenesis.Accounts.get_user(Map.get(build, :owner_id))
    now = Autogenesis.Brand.get(owner)

    colors =
      pairs
      |> Map.get("colors", "")
      |> String.split(~r/[\s,]+/, trim: true)
      |> then(&Autogenesis.Brand.normalize(%{"colors" => &1}))
      |> Map.get("colors", [])

    logo = pairs |> Map.get("logo", "") |> String.trim()

    cond do
      is_nil(owner) ->
        {:error, nil}

      logo != "" and not Autogenesis.Brand.own_upload?(logo, owner.id) ->
        {:error, "Attach the logo here, or add it in Profile settings › Your brand."}

      colors == [] and logo == "" ->
        {:error, "Tell me the colours as #RRGGBB codes, or attach your logo."}

      (colors == [] or colors == now["colors"]) and (logo == "" or logo == now["logo"]) ->
        :same

      true ->
        lines =
          [
            if(colors != [] and colors != now["colors"],
              do: row("colors", "Brand colours", Enum.join(now["colors"] || ["None"], " · "), Enum.join(colors, " · "))
            ),
            if(logo != "" and logo != now["logo"],
              do: row("logo", "Logo", if(now["logo"], do: "Your logo", else: "None"), "The picture you attached")
            )
          ]
          |> Enum.reject(&is_nil/1)

        {:ok,
         %{
           "kind" => "brand",
           "colors" => colors,
           "logo" => if(logo == "", do: nil, else: logo),
           "confirm" => %{
             "title" => "Save to your brand?",
             "body" => "Your brand is on your profile – every event you run can use it.",
             "ok" => "Save it",
             "lines" => lines
           }
         }}
    end
  end

  # MODERATION RULES (owner, Sep 25 2026: the rules had one door, the text box
  # under the moderation job – "good catch on it breaking the two-door rule").
  # `[[rules: add=No red shirts in any photo]]` puts a line on the rules
  # already there; `[[rules: set=<the whole text>]]` rewrites them (set= with
  # nothing clears them). Checked against what the rules say NOW, so a card
  # that changes nothing is never drawn. A rule does nothing while nobody is
  # checking, so on an event where the job is off the same card turns checking
  # on – in Ask me, where Mimi only flags and the host decides – and says so.
  # UX-AUDIT-12 M3: "lock in the brewery" – the place vote's lock-in, beside
  # `lock_date`. Any host; the tap is the vote's own `place_vote_lock`, which
  # writes the venue through `set_event_details`, so the change notice is owed
  # like any change of place (the desk's announce row, or Mimi if handed over).
  # The model names a place as the vote shows it; with no name, the one in
  # front. A name that is not on the vote is said, never guessed.
  def card("lock_place", arg, build) do
    wanted = arg |> to_string() |> String.trim()

    case Autogenesis.PlaceVote.open?(build) && Autogenesis.PlaceVote.standings(build) do
      %{options: [_ | _] = options, collection: collection} = s ->
        pick =
          if wanted == "",
            do: s.leader,
            else: Enum.find(options, &(Autogenesis.PlaceVote.slug(&1.place) == Autogenesis.PlaceVote.slug(wanted)))

        case pick do
          %{id: id, place: place} = o ->
            votes = if o.votes == 1, do: "1 vote", else: "#{o.votes} votes"

            {:ok,
             %{
               "kind" => "lock_place",
               "collection" => collection,
               "option" => id,
               "place" => place,
               "confirm" => %{
                 "title" => "Lock in #{place}?",
                 "body" => "It becomes the event's place (#{votes}) and the vote closes. Then you choose whether to tell everyone.",
                 "ok" => "Lock it in",
                 "lines" => [row("place", "Place", "Being voted on", place)]
               }
             }}

          nil when wanted == "" ->
            {:error, "Nobody has voted on the place yet – say which one to lock in."}

          nil ->
            {:error, "“#{wanted}” isn't on the place vote. It has " <> Enum.map_join(options, ", ", & &1.place) <> "."}
        end

      %{options: []} ->
        {:error, "Nobody has put a place up on the vote yet."}

      _ ->
        {:error, "This event has no place vote open."}
    end
  end

  # UX-AUDIT-12 (owner, Sep 26 2026): EVERY MESSAGE MIMI SENDS, BY ASK MIMI TOO
  # – the second door beside the words sheet, "When Mimi asks" and Coming
  # up's "Change the time". `line=` is a message's id (the event section lists
  # them), or `countdown` (the whole countdown) or `asks` (every ask to people
  # who haven't answered). Then ONE of: `words=` (the rest of the argument –
  # words may hold ";"), `off` / `on`, `reset` (Mimi's words), `at=` (a day
  # and time, the event's clock), `time=` (a time only, every time),
  # `time=mimi` (Mimi's day and time back).
  def card("message", arg, build) do
    arg = to_string(arg)
    {head, words} =
      case Regex.run(~r/^(.*?)(?:;\s*)?words\s*=(.*)$/s, arg) do
        [_, h, w] -> {h, String.trim(w)}
        _ -> {arg, nil}
      end

    pairs =
      head
      |> String.split(";")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Map.new(fn part ->
        case String.split(part, "=", parts: 2) do
          [k, v] -> {k |> String.trim() |> String.downcase(), String.trim(v)}
          [flag] -> {String.downcase(flag), true}
        end
      end)

    line = pairs |> Map.get("line", "") |> to_string() |> String.trim()

    cond do
      line == "" -> {:error, "Say which message – Mimi reads them off the event's list."}
      is_binary(words) -> message_words(build, line, words)
      pairs["off"] == true -> message_switch(build, line, false)
      pairs["on"] == true -> message_switch(build, line, true)
      pairs["reset"] == true -> message_reset(build, line)
      # DAYS-AND-SLOTS-PLAN §B9: how long before each person's own time.
      is_binary(pairs["before"]) -> message_lead(build, line, pairs["before"])
      is_binary(pairs["at"]) -> message_time(build, line, {:at, pairs["at"]})
      is_binary(pairs["time"]) -> message_time(build, line, {:time, pairs["time"]})
      true -> {:error, nil}
    end
  end

  # BLUR (Sep 27 2026): `[[rules: blur=on]]` lets Mimi blur the part of a
  # picture that breaks a rule instead of keeping it out; `blur=off` keeps it
  # out whole. The same card, the second door beside the job's own switch.
  def card("rules", arg, build) do
    case Regex.run(~r/^\s*blur\s*=\s*(on|off|true|false|yes|no)\s*$/i, to_string(arg)) do
      [_, v] -> blur_card(String.downcase(v) in ~w(on true yes), build)
      _ -> rules_card(arg, build)
    end
  end

  def card("zoom", _arg, build) do
    cond do
      not Autogenesis.Channel.online?(build) ->
        {:error, "It's an in-person event – make it online in Event details first, then Mimi can make the Zoom meeting."}

      Autogenesis.Calls.managed?(build) ->
        {:error, "It already has its Zoom meeting – Mimi keeps it in step with the event."}

      Autogenesis.Channel.has_link?(build) ->
        {:error, "It already has a joining link. Clear it in Event details first if you want Mimi to make a Zoom meeting instead."}

      true ->
        {:ok,
         %{
           "kind" => "zoom",
           "confirm" => %{
             "title" => "Create the Zoom meeting?",
             "body" => "Mimi makes it on your Zoom and puts its link on the event. It moves with the event, and recordings land in Memories.",
             "ok" => "Create it"
           }
         }}
    end
  end

  def card("again", _arg, _build) do
    {:ok,
     %{
       "kind" => "again",
       "shape" => nil,
       "confirm" => %{
         "title" => "Run it again?",
         "body" => "A fresh copy lands on your home – the same event and details, and you pick who's invited. This one stays as it was.",
         "ok" => "Run it again"
       }
     }}
  end

  # UX-AUDIT M6: the guest list as a file – the one card that only READS.
  def card("guest_list", _arg, build) do
    n = length(Autogenesis.Rsvps.list(Map.get(build, :id)))

    if n == 0 do
      {:error, "Nobody has answered yet, so there's no list to download."}
    else
      {:ok,
       %{
         "kind" => "guest_list",
         "confirm" => %{
           "title" => "Download the guest list?",
           "body" => "A spreadsheet of #{n} #{if n == 1, do: "answer", else: "answers"} – names, party size, dietary and access needs, how they're getting there and their answers to your questions.",
           "ok" => "Download"
         }
       }}
    end
  end

  # UX-AUDIT-4 M4: "add the Jones party of 4 to the wine dinner" –
  # `[[add_guest: name=The Jones party; party=4; answer=going]]`, with
  # `contact=` only when the host gave one. Checked exactly as People's form
  # is (`AddByName.check/2`: a party the plus-ones limit refuses, a full event,
  # a contact that is neither an address nor a number are said, never drawn),
  # and the tap is the form's own `add_by_name`. Any host.
  def card("add_guest", arg, build) do
    pairs = pairs_or(arg, "name")

    case Autogenesis.AddByName.check(build, pairs) do
      {:ok, checked} ->
        {:ok,
         %{
           "kind" => "add_guest",
           "name" => checked.name,
           "party" => checked.party,
           "answer" => checked.answer,
           "contact" => Map.get(pairs, "contact", ""),
           "confirm" => Autogenesis.AddByName.confirm(checked)
         }}

      {:error, "invalid", "Add their name."} ->
        {:error, nil}

      {:error, _code, words} ->
        {:error, words}
    end
  end

  # UX-AUDIT-5 M5: `[[hand_over: name=Maya; then=cohost|leave]]` – the event
  # to one of its co-hosts, by name, checked the way `HostOffers.offer/5`
  # will check it on the tap (a co-host, no offer already out).
  def card("hand_over", arg, build) do
    pairs = pairs_or(arg, "name")
    name = pairs |> Map.get("name", "") |> String.trim()
    then = if String.downcase(Map.get(pairs, "then", "cohost")) == "leave", do: "leave", else: "cohost"
    if name == "", do: {:error, nil}, else: hand_over_card(build, name, then)
  end

  # TEAMS-PLAN §2: `[[team: Lincoln Robotics]]` / `[[team: me]]` – one of the
  # OWNER's teams by name (the only person who may move it), or back to them.
  def card("team", arg, build) do
    owner_id = Map.get(build, :owner_id)
    name = arg |> to_string() |> String.trim()
    teams = for {t, %{state: "active"}} <- Autogenesis.Teams.for_user(owner_id), do: t
    now = Map.get(build, :team_id)
    now_word = team_word(now, teams)

    cond do
      name == "" ->
        {:error, nil}

      String.downcase(name) in ["me", "myself", "you", "mine", "none", "nobody"] ->
        if is_nil(now),
          do: :same,
          else: {:ok, team_payload(nil, "Host it yourself?", now_word, "You", "Links already sent keep working.")}

      true ->
        case Enum.filter(teams, &(String.downcase(Autogenesis.Accounts.User.signature_name(&1)) |> String.contains?(String.downcase(name)))) do
          [] ->
            {:error, "#{name} isn't one of your teams – make it, or ask to be added, in Profile settings."}

          [t] ->
            if t.id == now,
              do: :same,
              else:
                {:ok,
                 team_payload(
                   t.id,
                   "Host it as #{Autogenesis.Accounts.User.signature_name(t)}?",
                   now_word,
                   Autogenesis.Accounts.User.signature_name(t),
                   "Its organizers run it with you and guests see the team. Links already sent keep working."
                 )}

          many ->
            {:error, "More than one of your teams matches #{name} – which one? " <> Enum.map_join(many, ", ", &Autogenesis.Accounts.User.signature_name/1) <> "."}
        end
    end
  end

  def card(_kind, _arg, _build), do: {:error, nil}

  defp team_payload(team_id, title, from, to, body) do
    %{
      "kind" => "team",
      "team_id" => team_id,
      "confirm" => %{
        "title" => title,
        "body" => body,
        "ok" => if(team_id, do: "Host it as the team", else: "Host it yourself"),
        "lines" => [row("team", "Hosted by", from, to)]
      }
    }
  end

  defp team_word(nil, _teams), do: "You"

  defp team_word(id, teams) do
    case Enum.find(teams, &(&1.id == id)) || Autogenesis.Teams.get(id) do
      %{} = t -> Autogenesis.Accounts.User.signature_name(t)
      _ -> "A team"
    end
  end

  defp hand_over_card(build, name, then) do
    cohosts = Autogenesis.HostOffers.candidates(build)
    matches = match_people(Enum.map(cohosts, &%{"signature_name" => &1["name"], "user_id" => &1["user_id"]}), name)
    pending = Autogenesis.HostOffers.pending(build)

    cond do
      is_map(pending) ->
        {:error, "There's already an offer out to hand this event on – withdraw it in Settings first."}

      cohosts == [] ->
        {:error, "You can only hand the event to a co-host, and it has none yet – make them one first."}

      matches == [] ->
        {:error, "#{name} isn't a co-host – you can only hand the event to one of them. Make them a co-host first."}

      length(matches) > 1 ->
        {:error, "More than one co-host matches #{name} – which one? #{Enum.map_join(matches, ", ", &shown/1)}."}

      true ->
        [person] = matches
        who = shown(person)
        me = AutogenesisWeb.BuildChannel.Hosting.host_display_name(build) || "You"

        {:ok,
         %{
           "kind" => "hand_over",
           "user_id" => person["user_id"],
           "name" => who,
           "then" => then,
           "confirm" => %{
             "title" => "Hand this event to #{who}?",
             "body" =>
               "They're asked first, and it's theirs once they say yes – the page, the guests, the rounds and the memories all go with it. " <>
                 if(then == "leave", do: "You leave the event then.", else: "You stay on as a co-host.") <>
                 " Anything you handed to Mimi switches off, for them to decide.",
             "ok" => "Send the offer",
             "lines" => [row("host", "Host", me, who)]
           }
         }}
    end
  end

  @page_theme ~w(accent accent2 font surface radius mode)
  @page_words ~w(tagline button events_title memories_title empty)

  # The marker's pairs as `PublicPages.update/3` params, and the card's words.
  defp page_params(pairs, build, owner) do
    title = Map.get(build, :title) || "this event"

    look =
      case Map.get(pairs, "look") do
        nil -> {:ok, %{}, []}
        v when v in ["mimi", "Mimi", "none"] -> {:ok, %{"theme" => "mimi"}, ["Mimi's own look"]}
        name ->
          case Autogenesis.SavedLooks.named(owner, name) do
            [l] -> {:ok, %{"look_id" => l.id}, ["Your look “#{l.name}”"]}
            [] -> {:error, "You haven't saved a look called that."}
            _ -> {:error, "You have more than one look called “#{name}” – give one a different name first."}
          end
      end

    with {:ok, params, lines} <- look do
      theme = Map.take(pairs, @page_theme)
      words = Map.take(pairs, @page_words)

      layout =
        %{}
        |> put_if(pairs, "layout", "style", & &1)
        |> put_if(pairs, "background", "background", & &1)
        |> put_if(pairs, "pictures", "pictures", &(&1 in ["on", "true", "yes"]))
        |> put_if(pairs, "memories", "memories", &(&1 in ["on", "true", "yes"]))
        |> put_if(pairs, "count", "count", fn c ->
          case Integer.parse(c) do
            {n, _} -> n
            _ -> nil
          end
        end)

      params =
        params
        |> then(&if(theme == %{}, do: &1, else: Map.put(&1, "theme", theme)))
        |> then(&if(words == %{}, do: &1, else: Map.put(&1, "words", words)))
        |> then(&if(layout == %{}, do: &1, else: Map.put(&1, "layout", layout)))

      params =
        case Map.get(pairs, "pin") do
          nil -> params
          v -> Map.put(params, "pin", %{"id" => Map.get(build, :id), "on" => v not in ["off", "false", "no"]})
        end

      # THE SWITCH (Sep 27 2026): `page=on|off` – the page itself. Off keeps
      # everything, so on again puts it back as it was.
      params =
        case Map.get(pairs, "page") do
          nil -> params
          v -> Map.put(params, "enabled", String.downcase(v) not in ["off", "false", "no"])
        end

      lines =
        case params["enabled"] do
          true -> ["Your public page on – your link opens it and your website shows your events"]
          false -> ["Your public page off – your link and your website list show nothing; everything is kept"]
          _ -> []
        end ++
          lines ++
          for({k, v} <- theme, do: "#{page_label(k)}: #{v}") ++
          for({k, v} <- words, do: if(v == "", do: "#{page_label(k)} back to Mimi's", else: "#{page_label(k)}: “#{v}”")) ++
          for({k, v} <- layout, do: "#{page_label(k)}: #{page_value(v)}") ++
          case params["pin"] do
            %{"on" => true} -> ["#{title} pinned to the top"]
            %{"on" => false} -> ["#{title} unpinned"]
            _ -> []
          end

      if params == %{}, do: {:error, nil}, else: {:ok, params, lines}
    end
  end

  defp put_if(acc, pairs, key, to, fun) do
    case Map.get(pairs, key) do
      nil -> acc
      v -> Map.put(acc, to, fun.(String.downcase(v)))
    end
  end

  defp page_label("accent"), do: "Colour"
  defp page_label("accent2"), do: "Second colour"
  defp page_label("font"), do: "Font"
  defp page_label("surface"), do: "Background"
  defp page_label("radius"), do: "Corners"
  defp page_label("mode"), do: "Light or dark"
  defp page_label("tagline"), do: "The line under your name"
  defp page_label("button"), do: "The button"
  defp page_label("events_title"), do: "The events heading"
  defp page_label("memories_title"), do: "The memories heading"
  defp page_label("empty"), do: "When nothing's coming up"
  defp page_label("style"), do: "Layout"
  defp page_label("background"), do: "Website background"
  defp page_label("pictures"), do: "Pictures"
  defp page_label("memories"), do: "Memories"
  defp page_label("count"), do: "Events shown"
  defp page_label(k), do: k

  defp page_value(true), do: "on"
  defp page_value(false), do: "off"
  defp page_value(nil), do: "all"
  defp page_value("list"), do: "a compact list"
  defp page_value("cards"), do: "cards"
  defp page_value("clear"), do: "see-through"
  defp page_value("card"), do: "your page colour"
  defp page_value(v), do: to_string(v)

  # `[[cohost: Priya]]` and `[[cohost: name=Priya]]` are the same marker.
  defp pairs_or(arg, bare_key) do
    arg = to_string(arg)

    if String.contains?(arg, "=") do
      arg
      |> String.split(";")
      |> Enum.map(&String.split(&1, "=", parts: 2))
      |> Enum.flat_map(fn
        [k, v] -> [{k |> String.trim() |> String.downcase(), String.trim(v)}]
        _ -> []
      end)
      |> Map.new()
    else
      %{bare_key => String.trim(arg)}
    end
  end

  # BY NAME, FROM THE ROSTER. The model only ever has the name the host said;
  # the account it means is resolved here against who is actually on the
  # event, and anything but exactly one account is said rather than guessed.
  defp cohost_card(build, name, on?) do
    roster =
      build
      |> AutogenesisWeb.BuildChannel.Access.roster_members()
      |> Enum.reject(&(&1["is_owner"] == true))

    matches = match_people(roster, name)
    accounts = Enum.filter(matches, &(&1["kind"] == "account"))

    cond do
      accounts == [] and matches != [] ->
        {:error, "#{shown(hd(matches))} joined without a Mimi account, and co-hosts need one – invite them by email as a co-host."}

      accounts == [] ->
        {:error, "I can't find #{name} on the guest list – co-hosts have to be on it first."}

      length(accounts) > 1 ->
        {:error, "More than one person here matches #{name} – which one? #{Enum.map_join(accounts, ", ", &shown/1)}."}

      true ->
        [person] = accounts
        who = shown(person)

        cond do
          on? and person["is_cohost"] == true ->
            {:error, "#{who} is already a co-host."}

          not on? and person["is_cohost"] != true ->
            {:error, "#{who} isn't a co-host."}

          on? ->
            {:ok,
             %{
               "kind" => "cohost",
               "user_id" => person["user_id"],
               "name" => who,
               "on" => true,
               "confirm" => %{
                 "title" => "Make #{who} a co-host?",
                 "body" => "They run the event with you – details, messages, approvals and the desk – but not how it looks. They're told.",
                 "ok" => "Make them a co-host",
                 "lines" => [row("cohost", who, "Guest", "Co-host")]
               }
             }}

          true ->
            {:ok,
             %{
               "kind" => "cohost",
               "user_id" => person["user_id"],
               "name" => who,
               "on" => false,
               "confirm" => %{
                 "title" => "Take #{who} off as co-host?",
                 "body" => "They stay on the guest list; the host tools go away.",
                 "ok" => "Take it away",
                 "lines" => [row("cohost", who, "Co-host", "Guest")]
               }
             }}
        end
    end
  end

  defp match_people(roster, name) do
    q = name |> String.downcase() |> String.trim()
    down = fn m -> m["signature_name"] |> to_string() |> String.downcase() |> String.trim() end

    case Enum.filter(roster, &(down.(&1) == q)) do
      [] ->
        words = String.split(q)

        Enum.filter(roster, fn m ->
          have = String.split(down.(m))
          words != [] and Enum.all?(words, fn w -> Enum.any?(have, &String.starts_with?(&1, w)) end)
        end)

      exact ->
        exact
    end
  end

  defp shown(m), do: m["signature_name"] |> to_string() |> String.trim() |> then(&if(&1 == "", do: "Someone", else: &1))

  @looks %{"quiet" => "ground", "ground" => "ground", "bold" => "subject", "subject" => "subject", "none" => "none"}

  defp look_card(build, look) do
    to = Map.get(@looks, look)
    now = Autogenesis.Motif.variant_for(build)

    cond do
      is_nil(to) ->
        {:error, "The artwork can be quiet, bold or none."}

      to != "none" and is_nil(Map.get(build, :motif)) ->
        {:error, "This event has no artwork yet – I can make some first."}

      to == now ->
        :same

      true ->
        {:ok,
         %{
           "kind" => "artwork",
           "look" => to,
           "confirm" => %{
             "title" => "Change how the artwork shows?",
             "body" => if(to == "none", do: "Nothing is thrown away – switching back brings it back."),
             "ok" => "Change it",
             "lines" => [row("look", "Artwork", look_word(now), look_word(to))]
           }
         }}
    end
  end

  # COVER HEIGHT (owner, Sep 22 2026) — how tall the host's own photo is
  # drawn; the Ask Mimi door onto `set_cover_height`. The photo only, so an
  # event drawn in its artwork is told what the height is for.
  defp height_card(build, height) do
    now = Autogenesis.Motif.cover_height_choice(build)

    cond do
      height not in ["auto" | Autogenesis.Motif.cover_heights()] ->
        {:error, "The photo can be short, medium, tall, square, or auto to follow its own shape."}

      Autogenesis.Motif.variant_for(build) != "photo" ->
        {:error, "The height is for your own photo at the top – add one first."}

      height == now ->
        :same

      true ->
        {:ok,
         %{
           "kind" => "artwork",
           "height" => height,
           "confirm" => %{
             "title" => "Change the photo's height?",
             "ok" => "Change it",
             "lines" => [row("height", "Photo height", String.capitalize(now), String.capitalize(height))]
           }
         }}
    end
  end

  # FRAMING AND ZOOM (COVER-PLAN §5). Mimi cannot see the photo, so she
  # moves the frame the way a host asks: toward an edge ("show more of the
  # top"), back to the middle, or back to Mimi's own look ("auto"); and zooms
  # in or out a step, to a number (1–3), or not at all. The card works the
  # new point out from the current one, and the host's tap writes it through
  # the same door as their own drag.
  defp frame_card(build, frame, zoom) do
    frame = frame |> to_string() |> String.downcase() |> String.trim()
    zoom = zoom |> to_string() |> String.downcase() |> String.trim()
    now = Autogenesis.CoverFocus.for_build(build) || %{"x" => 0.5, "y" => 0.5}
    {x, y} = {now["x"], now["y"]}
    z = Map.get(now, "zoom", 1.0) * 1.0

    point =
      case frame do
        "" -> {x, y}
        "top" -> {x, 0.0}
        "bottom" -> {x, 1.0}
        "left" -> {0.0, y}
        "right" -> {1.0, y}
        c when c in ["centre", "center", "middle"] -> {0.5, 0.5}
        a when a in ["auto", "mimi"] -> :auto
        _ -> :bad
      end

    new_zoom =
      case zoom do
        "" -> z
        "in" -> min(z + 0.5, 3.0)
        "out" -> max(z - 0.5, 1.0)
        n when n in ["none", "off", "no"] -> 1.0
        n ->
          case Float.parse(n) do
            {v, _} -> v |> max(1.0) |> min(3.0)
            :error -> :bad
          end
      end

    cond do
      Autogenesis.Motif.variant_for(build) != "photo" ->
        {:error, "Framing is for your own photo at the top – add one first."}

      point == :bad or new_zoom == :bad ->
        {:error, "I can show more of the top, bottom, left or right, centre it, or zoom in or out (up to 3 times)."}

      point == :auto ->
        if Autogenesis.CoverFocus.set_by(build) != "host",
          do: :same,
          else:
            {:ok,
             %{
               "kind" => "artwork",
               "focus" => "auto",
               "confirm" => %{
                 "title" => "Let Mimi frame the photo?",
                 "ok" => "Let Mimi",
                 "lines" => [row("frame", "Framing", frame_words({x, y}, z), "Mimi's choice")]
               }
             }}

      point == {x, y} and new_zoom == z ->
        :same

      true ->
        {nx, ny} = point

        {:ok,
         %{
           "kind" => "artwork",
           "focus" => %{"x" => nx, "y" => ny, "zoom" => Float.round(new_zoom, 2)},
           "confirm" => %{
             "title" => "Change how the photo is framed?",
             "ok" => "Change it",
             "lines" => [row("frame", "Framing", frame_words({x, y}, z), frame_words(point, new_zoom))]
           }
         }}
    end
  end

  defp frame_words({x, y}, z) do
    across = cond do
      x <= 0.2 -> "left"
      x >= 0.8 -> "right"
      true -> nil
    end

    down = cond do
      y <= 0.2 -> "top"
      y >= 0.8 -> "bottom"
      true -> nil
    end

    place =
      case {down, across} do
        {nil, nil} -> "Centred"
        {d, nil} -> "The " <> d
        {nil, a} -> "The " <> a
        {d, a} -> "The " <> d <> " " <> a
      end

    if z > 1.01, do: "#{place}, zoomed #{:erlang.float_to_binary(z * 1.0, decimals: 1)}×", else: place
  end

  defp look_word("subject"), do: "Bold"
  defp look_word("none"), do: "None"
  defp look_word("photo"), do: "Your photo"
  defp look_word(_), do: "Quiet"

  defp new_artwork_card(prompt) do
    prompt = String.trim(prompt)

    {:ok,
     %{
       "kind" => "artwork",
       "prompt" => prompt,
       "confirm" => %{
         "title" => "Make new artwork?",
         "body" =>
           if(prompt == "", do: "A fresh drawing for the event.", else: "Drawn from your words: “#{prompt}”.") <>
             " It takes a moment, and the artwork you have stays until the new one lands.",
         "ok" => "Make it"
       }
     }}
  end

  defp address_card(build, "") do
    if Map.get(build, :slug) in [nil, ""] do
      :same
    else
      {:ok, address_payload(build, "", "Take its own address off?", "Take it off")}
    end
  end

  defp address_card(build, slug) do
    cs = Build.slug_changeset(build, %{slug: slug})
    holder = if cs.valid?, do: Autogenesis.Sandbox.get_build_by_slug(slug)

    cond do
      not cs.valid? ->
        case cs.errors do
          [{_f, {msg, _}} | _] -> {:error, "That address won't work – #{msg}."}
          _ -> {:error, "That address won't work."}
        end

      Map.get(build, :slug) == slug ->
        :same

      is_map(holder) and holder.id != build.id ->
        {:error, "#{address_word(slug)} is taken – try another name."}

      Map.get(build, :slug) in [nil, ""] ->
        {:ok, address_payload(build, slug, "Give it its own address?", "Use it")}

      true ->
        {:ok, address_payload(build, slug, "Change its address?", "Use it")}
    end
  end

  defp address_payload(build, slug, title, ok) do
    %{
      "kind" => "custom_address",
      "slug" => slug,
      "confirm" => %{
        "title" => title,
        "body" => "Links already sent keep working.",
        "ok" => ok,
        "lines" => [row("slug", "Address", address_word(Map.get(build, :slug)), address_word(slug))]
      }
    }
  end

  defp address_word(slug) when is_binary(slug) and slug != "" do
    slug |> Autogenesis.Addresses.custom_url() |> String.replace(~r/^https?:\/\//, "")
  end

  defp address_word(_), do: "The usual link"

  # ── what Ask Mimi is written against ──────────────────────────────────────

  @doc """
  The settings as the marker writes them, for the manager prompt. Raw values,
  because the model copies them into [[details:]]; co-hosts, the artwork and
  the address only for the owner, who is the only one offered those cards.
  """
  def settings_sheet(%{} = build, is_owner) do
    v = fn key, blank -> build |> Map.get(key) |> then(&if(&1 in [nil, ""], do: blank, else: to_string(&1))) end

    lines =
      [
        "guest_privacy=#{v.(:guest_privacy, "open")} · guest_list=#{v.(:guest_list, "same")} · reveal_at=#{reveal_sheet(build)} · list_reveal_at=#{reveal_sheet(build, :list_reveal_at)}",
        "invite_policy=#{v.(:invite_policy, "members")} · chat_closed=#{v.(:chat_closed, "false")} · photo_drop=#{v.(:photo_drop, "true")} · photo_approval=#{v.(:photo_approval, "false")}",
        "rsvp_deadline=#{v.(:rsvp_deadline, "none")} · plus_ones_max=#{v.(:plus_ones_max, "any")} · check_in=#{v.(:check_in, "false")} · check_in_public=#{v.(:check_in_public, "false")}",
        "setting=#{v.(:setting, "unknown")} · share_with=#{v.(:share_with, "none")} · channel=#{v.(:channel, "not said")}",
        "memory_public=#{Autogenesis.PublicMemories.public?(build)}",
        "payment=#{v.(:payment, "off")} · payment_required=#{Autogenesis.Payment.required?(build)} · the host's handles: #{handles_sheet(build)}",
        "Called off: #{if is_nil(Map.get(build, :cancelled_at)), do: "no", else: "yes"}",
        # What a [[rules:]] card is written against.
        "Checking what guests add: #{screen_word(build)} · the host's rules: #{rules_sheet(build)} · blur=#{if Autogenesis.Screening.blur_on?(build), do: "on", else: "off"}",
        is_owner && "Co-hosts: #{cohost_names(build)}",
        is_owner && "Artwork look: #{look_word(Autogenesis.Motif.variant_for(build)) |> String.downcase()} · custom_address=#{v.(:slug, "none")}"
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.map_join("\n", &("- " <> &1))

    "── CURRENT SETTINGS (what a [[details:]] is written against) ──\n" <> lines <> "\n"
  rescue
    e ->
      Logger.warning("settings sheet skipped: #{Exception.message(e)}")
      ""
  end

  def settings_sheet(_build, _is_owner), do: ""

  defp handles_sheet(build) do
    case build |> Autogenesis.Payment.handles() |> Map.keys() do
      [] -> "none set"
      keys -> Enum.join(keys, ", ")
    end
  end

  defp screen_word(build) do
    case Autogenesis.Screening.mode(build) do
      :handle -> "on, Mimi handles it"
      :tell -> "on, Mimi asks first"
      _ -> "off"
    end
  end

  defp rules_sheet(build) do
    case Autogenesis.Screening.rules(build) do
      r when is_binary(r) and r != "" -> "“" <> String.replace(r, "\n", " / ") <> "”"
      _ -> "none"
    end
  end

  # In the organizer's own clock, the way the marker writes it.
  defp reveal_sheet(build, key \\ :reveal_at) do
    case instant(Map.get(build, key)) do
      nil -> "none"
      at -> at |> DateTime.add(owner_minutes(build) * 60, :second) |> DateTime.to_naive() |> NaiveDateTime.to_iso8601() |> String.slice(0, 16)
    end
  end

  defp cohost_names(build) do
    case Autogenesis.Sandbox.cohost_user_ids(build.id) do
      [] ->
        "none"

      ids ->
        Enum.map_join(ids, ", ", fn id ->
          {name, _, _, _} = AutogenesisWeb.BuildChannel.Writes.member_identity(id)
          name
        end)
    end
  end

  # ── telemetry ────────────────────────────────────────────────────────────
  #
  # FactChange.track's shape (keys, lifecycle, door, code, step) under this
  # family's own names, so a settings card and a fact card can be counted
  # apart and side by side.

  @doc "Record a card event: host_card_offered | host_card_applied | host_card_refused."
  def track(event, build, user_id, kind, keys, props \\ %{}) do
    Autogenesis.Funnel.track(event, %{
      user_id: if(is_integer(user_id), do: user_id),
      build_id: Map.get(build || %{}, :id),
      props:
        props
        |> Map.merge(%{
          "kind" => kind,
          "keys" => keys |> List.wrap() |> Enum.map(&to_string/1) |> Enum.sort() |> Enum.join(","),
          "lifecycle" => Map.get(build || %{}, :lifecycle)
        })
        |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
        |> Map.new()
    })
  end

  @doc """
  An offer's result as what the answer carries, tracked with door ask_mimi: a
  card, `{:note, words}`, or nil.
  """
  def offered(result, build, user_id, kind, keys) do
    track = fn event, props -> track(event, build, user_id, kind, keys, Map.merge(%{"door" => "ask_mimi", "step" => "offer"}, props)) end

    case result do
      {:ok, %{} = card} ->
        keys = if is_map(card["fields"]), do: Map.keys(card["fields"]), else: keys
        track(event_name(:offered), build, user_id, kind, keys, %{"door" => "ask_mimi", "step" => "offer"})
        card

      :same ->
        track.(event_name(:refused), %{"code" => "same"})
        {:note, "That's already how it is."}

      {:error, msg} when is_binary(msg) ->
        track.(event_name(:refused), %{"code" => "invalid"})
        {:note, msg}

      _ ->
        nil
    end
  end

  defp event_name(:offered), do: "host_card_offered"
  defp event_name(:refused), do: "host_card_refused"

  @doc """
  The APPLY half, from inside the static door's own handler: when the tap came
  from an Ask Mimi card (`"door" => "ask_mimi"` on the push), record whether
  the handler wrote or refused. Returns the reply untouched, so a handler can
  pipe its reply through it. Any other door is not recorded here.
  """
  def track_reply(reply, build, user_id, kind, keys, params)

  def track_reply({:reply, {status, body}, _socket} = reply, build, user_id, kind, keys, %{"door" => "ask_mimi"}) do
    case status do
      :ok ->
        track("host_card_applied", build, user_id, kind, keys, %{"door" => "ask_mimi", "step" => "apply"})

      _ ->
        code = if is_map(body), do: body[:code] || body["code"] || "failed", else: "failed"
        track("host_card_refused", build, user_id, kind, keys, %{"door" => "ask_mimi", "step" => "apply", "code" => to_string(code)})
    end

    reply
  rescue
    _ -> reply
  end

  def track_reply(reply, _build, _user_id, _kind, _keys, _params), do: reply

  @doc "A look card from THIS host's own saved looks (`card/3` reads the owner's)."
  def saved_look_card(arg, user_id) do
    name = arg |> to_string() |> String.trim()

    case Autogenesis.SavedLooks.named(user_id, name) do
      _ when name == "" ->
        {:error, nil}

      [] ->
        {:error, "You haven't saved a look called that – save one from A look or the style sheet."}

      [look] ->
        {:ok,
         %{
           "kind" => "look",
           "look_id" => look.id,
           "name" => look.name,
           "confirm" => %{
             "title" => "Use your look?",
             "body" => "“#{look.name}” – colours, font and style. The artwork follows.",
             "ok" => "Use it"
           }
         }}

      several ->
        {:error, "You have #{length(several)} looks called “#{name}” – which one did you mean? Give one a different name first."}
    end
  end

  # ── the message card's pieces ──────────────────────────────────────────────

  defp message_label(build, "countdown", _), do: {:ok, "The countdown", build}
  defp message_label(build, "asks", _), do: {:ok, "Asking people who haven't answered", build}

  defp message_label(build, line, _) do
    case Autogenesis.Words.entry(line) do
      %{label: label} -> {:ok, label, build}
      _ -> {:error, "That isn't one of this event's messages."}
    end
  end

  defp message_confirm(kind_line, title, body, ok, rows, extra) do
    {:ok,
     Map.merge(
       %{
         "kind" => "message",
         "line" => kind_line,
         "confirm" => %{"title" => title, "body" => body, "ok" => ok, "lines" => rows}
       },
       extra
     )}
  end

  defp message_words(_build, line, _words) when line in ["countdown", "asks"],
    do: {:error, "Say which one message – each has its own words."}

  defp message_words(build, line, words) do
    with {:ok, label, _} <- message_label(build, line, nil),
         :ok <- Autogenesis.Words.valid_words(line, words) do
      now = Autogenesis.Words.current(build, line) || ""

      if String.trim(now) == String.trim(words) do
        :same
      else
        message_confirm(line, "Change what Mimi says?", "#{label}. Guests get exactly these words from the next time it goes.", "Save the words",
          [row("words", label, now, words)], %{"op" => "words", "text" => words})
      end
    end
  end

  defp message_switch(build, "countdown", on?) do
    now = Autogenesis.Running.arc_on?(build.id)

    if now == on? do
      :same
    else
      message_confirm("countdown", if(on?, do: "Turn the countdown back on?", else: "Turn the countdown off?"),
        if(on?, do: "Mimi's messages as the day gets closer go again, asks included.", else: "None of Mimi's messages as the day gets closer go – the asks to people who haven't answered included."),
        if(on?, do: "Turn it on", else: "Turn it off"),
        [row("countdown", "The countdown", if(now, do: "On", else: "Off"), if(on?, do: "On", else: "Off"))], %{"op" => if(on?, do: "on", else: "off")})
    end
  end

  defp message_switch(build, "asks", on?) do
    sheet = Autogenesis.AskSchedule.sheet(build, Autogenesis.Occurrence.event_today(build))

    case sheet do
      %{"moments" => moments} ->
        now_on = Enum.any?(moments, &(&1["on"] == true))

        if now_on == on? do
          :same
        else
          message_confirm("asks", if(on?, do: "Ask people who haven't answered again?", else: "Stop asking people who haven't answered?"),
            if(on?, do: "Mimi asks them again at the moments that fit the event.", else: "Mimi stops asking them. The desk still offers you a nudge by hand."),
            if(on?, do: "Ask them", else: "Stop asking"),
            [row("asks", "Asking people who haven't answered", if(now_on, do: "On", else: "Off"), if(on?, do: "On", else: "Off"))],
            %{"op" => if(on?, do: "on", else: "off")})
        end

      _ ->
        {:error, "This event isn't asking anybody right now."}
    end
  end

  defp message_switch(build, line, on?) do
    with {:ok, label, _} <- message_label(build, line, nil) do
      cond do
        not Autogenesis.Words.switchable?(line) ->
          {:error, "That message goes with its job – switch the job instead."}

        Autogenesis.Words.on?(build, line) == on? ->
          :same

        true ->
          message_confirm(line, if(on?, do: "Turn this message back on?", else: "Turn this message off?"), label <> ".",
            if(on?, do: "Turn it on", else: "Turn it off"),
            [row("on", label, if(on?, do: "Off", else: "On"), if(on?, do: "On", else: "Off"))], %{"op" => if(on?, do: "on", else: "off")})
      end
    end
  end

  defp message_reset(_build, line) when line in ["countdown", "asks"],
    do: {:error, "Say which one message – each has its own words."}

  defp message_reset(build, line) do
    with {:ok, label, _} <- message_label(build, line, nil) do
      now = Autogenesis.Words.current(build, line) || ""
      mimi = Autogenesis.Words.mimi_words(build, line)

      if now == mimi do
        :same
      else
        message_confirm(line, "Put Mimi's words back?", label <> ".", "Put them back", [row("words", label, now, mimi)], %{"op" => "reset"})
      end
    end
  end

  # "before=30" (minutes) – the one message timed by a LEAD, not a clock.
  defp message_lead(build, line, before) do
    minutes =
      case Integer.parse(String.trim(before)) do
        {m, rest} when rest in ["", "m", "min", " min", " minutes"] -> m
        _ -> nil
      end

    with {:ok, label, _} <- message_label(build, line, nil),
         {:lead, _} <- Autogenesis.MessageTimes.timed(line),
         true <- (is_integer(minutes) and minutes >= 15 and minutes <= 720) or {:error, "Say how many minutes before – between 15 minutes and 12 hours."} do
      message_confirm(line, "Change how long before?", label <> ".", "Change it",
        [row("when", label, Autogenesis.MessageTimes.when_label(build, line) || "", Autogenesis.MessageTimes.lead_words(minutes) <> " their own time")],
        %{"op" => "lead", "lead" => minutes})
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "That message goes at a time of day – give it a time instead."}
    end
  end

  defp message_time(build, line, {:time, "mimi"}) do
    with {:ok, label, _} <- message_label(build, line, nil),
         true <- Autogenesis.MessageTimes.timed(line) != :none or {:error, "That message goes at its own time."} do
      message_confirm(line, "Back to Mimi's time?", label <> ".", "Put it back",
        [row("when", label, Autogenesis.MessageTimes.when_label(build, line) || "Your time", "Mimi's own day and time")], %{"op" => "time_reset"})
    end
  end

  defp message_time(build, line, {:time, hhmm}) do
    with {:ok, label, _} <- message_label(build, line, nil),
         true <- Autogenesis.MessageTimes.timed(line) != :none or {:error, "That message goes at its own time."},
         {:ok, minute} <- parse_hhmm(hhmm) do
      message_confirm(line, "Change when it goes?", label <> ". The day stays; every time it goes, it goes at this time.", "Change it",
        [row("when", label, Autogenesis.MessageTimes.when_label(build, line) || "", "at " <> Autogenesis.MessageTimes.clock(minute))],
        %{"op" => "time", "minute" => minute})
    end
  end

  defp message_time(build, line, {:at, at}) do
    with {:ok, label, _} <- message_label(build, line, nil),
         kind when kind not in [:none, :asks] <- Autogenesis.MessageTimes.timed(line) || {:error, "That message goes at its own time."},
         {:ok, %NaiveDateTime{} = n} <- NaiveDateTime.from_iso8601(String.slice(String.replace(at, " ", "T"), 0, 16) <> ":00"),
         :ok <- future_local(build, n) do
      message_confirm(line, "Change when it goes?", label <> ". Kept to the event – if the event moves, this moves with it.", "Change it",
        [row("when", label, Autogenesis.MessageTimes.when_label(build, line) || "", Calendar.strftime(n, "%a %b %-d") <> ", " <> Autogenesis.MessageTimes.clock(n.hour * 60 + n.minute))],
        %{"op" => "at", "at" => Calendar.strftime(n, "%Y-%m-%dT%H:%M")})
    else
      :none -> {:error, "That message goes at its own time."}
      :asks -> {:error, "Say which ask – each has its own day. For all of them, give a time only."}
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "That isn't a day and a time Mimi can read."}
    end
  end

  defp parse_hhmm(hhmm) do
    case Regex.run(~r/^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$/i, String.trim(to_string(hhmm))) do
      [_, h | rest] ->
        h = String.to_integer(h)
        m = case rest do [mm | _] when mm != "" -> String.to_integer(mm); _ -> 0 end
        ampm = rest |> Enum.at(1) |> to_string() |> String.downcase()
        h = cond do ampm == "pm" and h < 12 -> h + 12; ampm == "am" and h == 12 -> 0; true -> h end
        if h in 0..23 and m in 0..59, do: {:ok, h * 60 + m}, else: {:error, "That isn't a time Mimi can read."}

      _ ->
        {:error, "That isn't a time Mimi can read."}
    end
  end

  defp future_local(build, %NaiveDateTime{} = n) do
    if NaiveDateTime.compare(n, Autogenesis.OwnerClock.now_local(build)) == :gt,
      do: :ok,
      else: {:error, "That time has already passed."}
  end

  # ── the saved drawings (UX-AUDIT-12) ────────────────────────────────────────

  @doc """
  The event's saved drawings as Ask Mimi numbers them: `[%{n:, id:, name:,
  worn:}]` – the one it wears and the strip's, each once.
  """
  def saved_drawings(build) do
    worn = Map.get(build, :motif)
    worn_id = is_map(worn) && worn["id"]

    [worn | Map.get(build, :motif_options) || []]
    |> Enum.filter(&Autogenesis.Motif.drawn?/1)
    |> Enum.uniq_by(& &1["id"])
    |> Enum.with_index(1)
    |> Enum.map(fn {d, n} -> %{n: n, id: d["id"], name: drawing_name(d["id"]), worn: d["id"] == worn_id} end)
  end

  defp drawing_name(id) when is_binary(id) do
    id |> String.replace(~r/-[A-Za-z0-9_]{6}$/, "") |> String.replace(~r/[-_]+/, " ") |> String.trim()
  end

  defp drawing_name(_), do: "a drawing"

  defp drawing_card(build, op, which) do
    drawings = saved_drawings(build)
    which = which |> to_string() |> String.trim() |> String.downcase()

    pick =
      cond do
        which in ["previous", "last", "back"] -> Enum.find(drawings, &(not &1.worn))
        match?({_, ""}, Integer.parse(which)) -> Enum.find(drawings, &(&1.n == elem(Integer.parse(which), 0)))
        true -> Enum.find(drawings, &(String.downcase(&1.name) == which))
      end

    case {op, pick} do
      {_, nil} when drawings == [] ->
        {:error, "This event has no saved drawings yet."}

      {_, nil} ->
        {:error, "That isn't one of the saved drawings. There are #{length(drawings)}: " <> Enum.map_join(drawings, ", ", &"#{&1.n} (#{&1.name})") <> "."}

      {:pick, %{worn: true}} ->
        :same

      {:pick, d} ->
        {:ok,
         %{
           "kind" => "artwork",
           "pick_id" => d.id,
           "confirm" => %{
             "title" => "Put that drawing back on?",
             "body" => "“#{d.name}” – it waits for Save like any change to how the event looks. The one on now stays saved.",
             "ok" => "Put it on",
             "lines" => [row("artwork", "Artwork", "The one on now", d.name)]
           }
         }}

      {:remove, %{worn: true}} ->
        {:error, "That one is on the event – put another on first."}

      {:remove, d} ->
        {:ok,
         %{
           "kind" => "artwork",
           "remove_id" => d.id,
           "confirm" => %{
             "title" => "Remove that drawing?",
             "body" => "“#{d.name}” – it makes room for a new one, and it can't be made again.",
             "ok" => "Remove it",
             "lines" => [row("artwork", "Saved drawings", "#{length(drawings)} of #{Autogenesis.Motif.max_drawn()}", "#{length(drawings) - 1} of #{Autogenesis.Motif.max_drawn()}")]
           }
         }}
    end
  end
end
