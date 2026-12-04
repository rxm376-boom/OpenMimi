defmodule Autogenesis.ContextKeys do
  @moduledoc """
  THE `$context` VOCABULARY — DOCTRINE-AUDIT §4.4, and the last of the tables.

  The rule from `ComponentReference`'s moduledoc: a contract lives in a table
  that renders into the prompt and is read by a guard; prose is not a contract.
  Before this, the doctrine named FIVE `$context` keys by hand — caller_id,
  caller_name, caller_avatar, is_owner, is_member — against a vocabulary
  assembled by five producers (the mount context in `Builds`, the dispatch and
  join maps in `BuildChannel`, `capability_context/1`, `Locale.display_facets/1`
  and `EventContext`). Same defect class as the `empty` hand list and the
  five hand-typed identity facets: the builder is told a dozen live keys do not
  exist, and finds out by binding one that silently resolves to nothing.

  WHAT MADE THIS ITEM BIGGER THAN A TABLE. `$context` was also assembled FOUR
  times on the client and no two copies agreed — the derivation merge and the
  value resolver carried eleven keys with no `event` and no capability
  booleans, while the two screens carried the full set (and differed from each
  other). So `$context.event.capacity` resolved in a page BINDING and null in a
  DERIVED KEY. A table cannot publish a vocabulary that depends on which
  resolver happens to read it, so `BuildChannelService.contextMap` is now the
  one client producer and this is the one published list.

  NOTHING HERE IS RETYPED WHERE IT CAN BE DERIVED. The social stamps come from
  `Accounts.User.social_fields/0`, the locale facets from
  `Locale.display_facets/1`'s own key set, and the event subtree from
  `EventContext.declared_keys/0` + `gated_keys/0` — so a key added to any of
  those three reaches the doctrine without an edit here, and
  `context_keys_test` fails on anything added elsewhere.
  """

  alias Autogenesis.Accounts.User
  alias Autogenesis.{EventContext, Locale}

  # {key, note}. The note is what the builder needs in order to choose the key,
  # not a description of the value.
  @identity [
    {"caller_id",
     "the viewer's stable id (an account id OR a guest token). THE value to stamp on a row they own"},
    {"caller_name", "display name; \"Guest\" for a guest who has not given one (never \"\", so a claim stamped with it still reads as taken)"},
    {"caller_email",
     "the viewer's OWN account email; \"\" for a guest. What ContactCapture's \"from\" pre-seeds, so a signed-in buyer never retypes it"},
    {"caller_party",
     "how many the viewer's going answer brings – 1 + their plus-ones, 1 when they have not said going. Stamp it on a seat that holds the whole party (\"party\": \"$context.caller_party\")"},
    {"caller_avatar", "emoji or image url"},
    {"caller_pronouns", "\"\" when unset"},
    {"caller_language", "the viewer's content language, ISO 639-1, \"en\" default"},
    {"caller_signature_font", "the viewer's signature face"}
  ]

  @permissions [
    {"is_owner", "the one person who owns the event"},
    {"is_host", "owner OR co-host; the right gate for host controls"},
    {"is_member", "has joined; FALSE for an anonymous visitor who came by the link"},
    {"is_connection", "an accepted connection of the owner"},
    {"shares_build", "a member of this event"},
    {"role", "the viewer's built-in role NAME (owner/participant/guest/visitor); gate on is_owner / is_host, not on this"},
    {"viewer_tier", "which audience surface they resolved to"}
  ]

  @page [
    {"public_url",
     "the event's own link. DO NOT bind it: the platform already ships Share/QR"},
    {"owner_name", "the organizer's signature name"},
    {"owner_avatar", nil},
    {"owner_icon", nil},
    {"owner_socials", "the organizer's handles, for owner-fill"},
    {"connected_spotify",
     "the organizer has connected Spotify; the gate for a MediaCard source:\"now_playing\""},
    {"now_playing", "what is playing, read by that MediaCard; absent unless the page uses it"},
    # UX-AUDIT-9 H2. READ IT, NEVER BUILD IT — the same rule `$context.event.floor`
    # carries. The platform draws the called-off banner, closes the RSVP, stands
    # the manager down and refuses a guest's actions; a page that paints its own
    # call-off state on top of that is a second answer to "is this happening".
    {"called_off",
     "the organizer called this event off. Gate anything that takes a COMMITMENT on it – a price, an order, a sign-up. The platform already draws the banner and closes the RSVP, so never build your own notice and never write this"}
  ]

  @doc "Group name => [{key, note}] for the hand-authored groups."
  def groups, do: [{"IDENTITY", @identity}, {"PERMISSIONS", @permissions}, {"THE PAGE", @page}]

  @doc "The `caller_<social>` stamps, from the social registry."
  def social_keys, do: Enum.map(User.social_fields(), &("caller_" <> &1))

  @doc """
  The `caller_<facet>` locale stamps. Read out of `display_facets/1`'s own
  result rather than listed, plus the device-reported offset the mount context
  adds beside them.
  """
  def locale_keys do
    Locale.display_facets([])
    |> Map.keys()
    |> Enum.map(&("caller_" <> &1))
    |> Kernel.++(["caller_tz_offset"])
    |> Enum.sort()
  end

  @doc "Every published `$context.<key>` (the event subtree is addressed separately)."
  def published do
    Enum.flat_map(groups(), fn {_g, entries} -> Enum.map(entries, &elem(&1, 0)) end) ++
      social_keys() ++ locale_keys()
  end

  @doc """
  The block rendered into the doctrine. Deterministic, so it stays byte-stable
  inside the cached prefix.
  """
  def block do
    body =
      groups()
      |> Enum.map(fn {group, entries} -> group <> "\n" <> Enum.map_join(entries, "\n", &line/1) end)
      |> Enum.join("\n\n")

    """
    $context — WHAT THE PLATFORM ALREADY KNOWS ABOUT THE VIEWER. One vocabulary,
    resolved the same way in an action value, a derived spec, a binding and a
    gate. It is FIRST-PERSON ONLY: every key is about the person looking, and
    there is no way to read another person's context — for somebody else's
    facts, stamp their id and read $member.<idField>.<facet>.

    #{body}

    #{Enum.map_join(social_keys(), " ", & &1)}
      the viewer's own handles, "" when unset

    #{Enum.map_join(locale_keys(), " ", & &1)}
      the viewer's formatting facts — currency, timezone, date/time shapes and
      the device's UTC offset in minutes. The formatter pipe already applies
      these; bind one only to SAY something about the viewer's locale.

    $context.event.<key> — THE ORGANIZER'S DECLARATIONS, never measured state.
    A number that HAPPENED (a headcount, a total, answers in) is not here: it
    reaches the page through a target key on the component that owns it.
      #{Enum.join(EventContext.declared_keys(), " ")}
      #{Enum.join(EventContext.gated_keys(), " ")}
        GATED: a viewer the guest-privacy gate does not admit keeps the venue
        NAME and gets "" / null for these, with `locked` naming the level
        (rsvp | approval | reveal) and `locked_line` saying it as a sentence
        ("The address shows once you answer."). So never write your own
        "address after you RSVP" gate — bind `locked_line` beside the venue.
        `when` is the date, time and cadence as ONE line ("Saturday, Oct 12 ·
        7 PM") — bind it wherever the page says when, instead of the bare date.
        `phase` is where the event is in its own life: before | during |
        after. An act that ends with the event (a bid on a lot) refuses when
        it is "after"; photos and thanks stay open.
    """
  end

  defp line({key, nil}), do: "  " <> key
  defp line({key, note}), do: "  " <> key <> " — " <> note
end
