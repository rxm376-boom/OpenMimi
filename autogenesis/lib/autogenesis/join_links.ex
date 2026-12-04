defmodule Autogenesis.JoinLinks do
  @moduledoc """
  CALLS-PLAN §2 — THE PERSONAL JOIN LINK (Sep 26 2026).

  Every guest who may read an event's call link gets their OWN address for it,
  `<api>/j/<build id>-<code>`, instead of the host's raw Zoom / Meet / Teams
  link. A tap on it records the join and sends the browser on to the call. The
  provider never knows Mimi was there, so this works for every service the
  join card names and for the ones it does not.

  ## What it buys

    * THE DOOR KEY STAYS ON THE SERVER. The raw link used to ride the page
      payload, the calendar file and every email to each answered guest. Now
      it leaves the server only at the moment of a tap.
    * WHO JOINED. A join is an ARRIVAL, the same fact a door scan is, so it is
      written as a check-in (method `"join"`) and inherits everything arrivals
      already mean: "who came" (`Attendance`, add-only — an arrival beats any
      answer), the round's record at rollover (`CheckIns.snapshot_and_clear/2`),
      a regular being seen (`LastSeen`), the host's list marking them. A hybrid
      guest scanned at the door and on the call is one arrival, not two (the
      unique index).

  ## Who gets through (owner, Sep 26 2026)

  Only a REMOVAL or a BAN closes somebody's door. A "no" never does: "why
  would you block someone just because their rsvp was no? what if they changed
  their mind?" Somebody who said they could not make it and taps the link from
  last week's email is welcome, and counts as having come. Their answer is not
  rewritten — it was about planning; the arrival is the fact.

  WHO IS HANDED A PERSONAL LINK is unchanged: `Channel.link_allowed?/2`, the
  VIRTUAL-PLAN floor — somebody who has answered. That keeps a forwarded event
  page from being a door key for strangers.

  ## The code

  Derived, never stored: an HMAC of (event, member key) under the app secret,
  the `CheckIns.code_for/2` pattern with its own domain so a check-in code and
  a join code are never the same string. Resolved by trying the event's
  candidates (`CheckIns.candidates/1` — the roster plus everyone with an
  answer), which is also the removal check: a removed person has no roster row
  and no answer, so their code resolves to nobody.

  ## A forwarded link: the first browser claims it (owner, Sep 26 2026)

  People drop links in group chats, a guest's own join link included. Nobody
  is asked anything ("Joining as Ana?" was tried and ruled out the same day:
  "people will for sure run into 'not x' so much"). Instead the FIRST browser
  that ever taps a person's link claims it (`join_claims`, a browser id in a
  long-lived cookie): that browser counts as the person from then on, round
  after round, and every other browser on the same link goes straight into
  the call and counts nobody. Opened from the event itself (`?me=1`, the app's
  join card) the person is known, so it counts whichever browser it is.

  So Ana on her phone and then her laptop is Ana; her book club tapping the
  link she dropped in the chat each Thursday is not Ana, every Thursday. The
  one miss: if Ana forwards her link and a friend taps it before Ana ever
  does, the friend's browser is the one that counts as her. Attendance gates
  nothing, so that is a wrong tick, never a wrong door.

  And a person is counted ONCE per event (per round on a series): an arrival
  is one row per person (the check-ins' unique index).

  A participant's member key is their DEVICE TOKEN — a credential — which is
  why the URL carries a code and never the key (the reason `MediaExport`
  encrypts its token).

  ## Mail scanners

  Link-checking mail servers open every link in an email the moment it lands.
  A join recorded on a GET would mark every recipient of "it's starting" as
  having come. So the GET is a page, and only a POST from it records and
  redirects: a scanner that fetches the page presses no button, records
  nothing and never sees the raw link either. (The app's `?me=1` has the
  page's script press "Join as …" – a link in an email never carries it.) A join also only
  counts on the event's own day (`counts_now?/2`) — somebody checking the link
  works a week early has not come to anything.
  """

  alias Autogenesis.{Channel, CheckIns, Occurrence, Zone}

  @alphabet ~c"23456789ABCDEFGHJKMNPQRSTUVWXYZ"
  @code_len 10

  # How long before the start a tap already counts as joining – people open
  # a call early to check their sound.
  @early_minutes 60

  # ══ the address ══════════════════════════════════════════════════════════

  @doc "This member's join code on this event."
  def code_for(build_id, member_key) when is_integer(build_id) do
    key = to_string(member_key)
    <<n::unsigned-50, _::bitstring>> = :crypto.mac(:hmac, :sha256, secret(), "join:v1:#{build_id}:#{key}")
    encode(n, @code_len, [])
  end

  @doc "This member's personal join address, or nil when there is nobody to name."
  def url_for(build, member_key) do
    id = Map.get(build || %{}, :id)
    key = member_key && to_string(member_key)

    if is_integer(id) and is_binary(key) and key != "",
      do: "#{AutogenesisWeb.Endpoint.url()}/j/#{id}-#{code_for(id, key)}"
  end

  @doc """
  Split a `/j/` path segment into `{build_id, code}`, or :error. Codes are
  case-folded, so a link retyped from a screen still works.
  """
  def parse(segment) when is_binary(segment) do
    with [id, code] <- String.split(segment, "-", parts: 2),
         {build_id, ""} <- Integer.parse(id),
         code = String.upcase(code),
         true <- byte_size(code) == @code_len do
      {:ok, build_id, code}
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  @doc """
  The person a code belongs to on this event: `{:ok, person}` (the
  `CheckIns.candidates/1` shape), or an error naming why nobody may pass —
  `:not_found` (never on it, or removed), `:banned`, `:turned_away` (the host
  declined their request to join).
  """
  def resolve(build, code) when is_binary(code) do
    case Enum.find(Map.values(CheckIns.candidates(build)), &(code_for(build.id, &1["key"]) == code)) do
      nil ->
        {:error, :not_found}

      person ->
        cond do
          banned?(build, person["key"]) -> {:error, :banned}
          turned_away?(build, person["key"]) -> {:error, :turned_away}
          true -> {:ok, person}
        end
    end
  end

  def resolve(_, _), do: {:error, :not_found}

  # ══ the tap ══════════════════════════════════════════════════════════════

  @doc """
  A real tap: where to send the browser, and the join recorded when it counts.
  `{:ok, target_url, :recorded | :early | :already | :not_them}` or
  `{:error, reason}` —
  `:no_link` (the host has no link on the event, or it is called off) beside
  `resolve/2`'s reasons.
  """
  def tap(build, code, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with {:ok, person} <- resolve(build, code),
         target when is_binary(target) <- target_for(build, person["key"]) do
      holder? = Keyword.get(opts, :known, false) or claim(build, person["key"], Keyword.get(opts, :browser))

      result =
        cond do
          # Somebody else's browser on this person's link: to the call all the
          # same, counted as nobody.
          not holder? -> :not_them
          counts_now?(build, now) -> record(build, person)
          true -> :early
        end

      Autogenesis.Funnel.track("join_tapped", %{
        build_id: build.id,
        props: %{
          "service" => service_key(Channel.join_url(build)),
          "result" => to_string(result),
          "rsvp" => person["status"] || "none"
        }
      })

      {:ok, target, result}
    else
      {:error, why} = err ->
        track_refused(build, why)
        err

      _ ->
        track_refused(build, :no_link)
        {:error, :no_link}
    end
  end

  # One arrival per person per event, whoever taps and however often.
  defp record(build, person) do
    case CheckIns.check_in(build, person, "join", "join_link") do
      {:ok, _row, :new} -> :recorded
      {:ok, _row, :already} -> :already
      _ -> :early
    end
  end

  # THE FIRST BROWSER CLAIMS THE LINK. True when `browser` is this person's
  # claimed browser, or claims it now because nobody has. A tap with no browser
  # id at all (cookies off) is taken as the person – it cannot be told apart,
  # and the count is capped at one either way.
  @claims "join_claims"

  defp claim(_build, _key, browser) when not is_binary(browser) or browser == "", do: true

  defp claim(build, key, browser) do
    claims = Autogenesis.Sandbox.Store.get_raw(build.id, @claims, nil) || %{}

    case Map.get(claims, key) do
      nil ->
        Autogenesis.Sandbox.Store.put_quiet(build.id, @claims, Map.put(claims, key, browser))
        true

      ^browser ->
        true

      _ ->
        false
    end
  rescue
    _ -> true
  end

  # Where this person's tap goes: their own registered Zoom link when Mimi made
  # the meeting and Zoom takes registration (CALLS-PLAN §3.4), else the
  # event's link.
  defp target_for(build, member_key) do
    cond do
      Map.get(build, :cancelled_at) -> nil
      is_nil(Channel.join_url(build)) -> nil
      true -> Autogenesis.Calls.target_for(build, member_key) || Channel.join_url(build)
    end
  end

  @doc """
  Does a join right now count as having come? On one of the event's days, and
  from an hour before a declared start. A floating time counts all day.
  """
  def counts_now?(build, now \\ DateTime.utc_now()) do
    today = Occurrence.event_today(build)

    on_day? =
      Occurrence.in_span?(build, today) or Occurrence.next(build, today) == today

    on_day? and
      case Zone.start_instant(build, today) do
        %DateTime{} = start -> DateTime.compare(now, DateTime.add(start, -@early_minutes * 60, :second)) != :lt
        _ -> true
      end
  rescue
    _ -> false
  end

  # ══ the service's name ═══════════════════════════════════════════════════

  # Moved here from the join card (`ast_renderer.dart` `_joinPlatforms`): a
  # personal link's host is always ours, so the card can no longer read the
  # service off the URL it holds. One table, on the server. Plain names, no
  # marks (VIRTUAL-PLAN M3's trademark note).
  @services [
    {"zoom.us", "zoom", "Zoom"},
    {"meet.google.com", "meet", "Google Meet"},
    {"teams.microsoft.com", "teams", "Microsoft Teams"},
    {"teams.live.com", "teams", "Microsoft Teams"},
    {"discord.gg", "discord", "Discord"},
    {"discord.com", "discord", "Discord"},
    {"twitch.tv", "twitch", "Twitch"},
    {"youtube.com", "youtube", "YouTube"},
    {"youtu.be", "youtube", "YouTube"},
    {"facetime.apple.com", "facetime", "FaceTime"},
    {"webex.com", "webex", "Webex"},
    {"whereby.com", "whereby", "Whereby"},
    {"meet.jit.si", "jitsi", "Jitsi"}
  ]

  @doc "The service a link is on, as people say it (\"Zoom\"), or \"\" for one nobody has heard of."
  def service_name(url), do: url |> service() |> elem(1)

  @doc "The service a link is on, as a telemetry key (\"zoom\"), or \"other\"."
  def service_key(url), do: url |> service() |> elem(0)

  defp service(url) when is_binary(url) do
    host =
      case URI.parse(String.trim(url)) do
        %URI{host: h} when is_binary(h) -> h
        _ -> url |> String.trim() |> String.split("/", parts: 2) |> hd()
      end
      |> String.downcase()
      |> String.replace_prefix("www.", "")

    case Enum.find(@services, fn {domain, _, _} -> host == domain or String.ends_with?(host, "." <> domain) end) do
      {_, key, name} -> {key, name}
      nil -> {"other", ""}
    end
  end

  defp service(_), do: {"other", ""}

  # ══ helpers ══════════════════════════════════════════════════════════════

  defp banned?(build, key) do
    subject =
      case Integer.parse(to_string(key)) do
        {n, ""} -> n
        _ -> to_string(key)
      end

    Autogenesis.EventBans.banned?(build.id, subject)
  rescue
    _ -> false
  end

  defp turned_away?(build, key) do
    case Autogenesis.Rsvps.get(build.id, to_string(key)) do
      %{approval: "declined"} -> true
      _ -> false
    end
  rescue
    _ -> false
  end

  defp track_refused(build, why) do
    Autogenesis.Funnel.track("join_refused", %{build_id: Map.get(build || %{}, :id), props: %{"reason" => to_string(why)}})
  end

  defp encode(_n, 0, acc), do: to_string(acc)

  defp encode(n, left, acc) do
    base = length(@alphabet)
    encode(div(n, base), left - 1, [Enum.at(@alphabet, rem(n, base)) | acc])
  end

  defp secret do
    base =
      Application.get_env(:autogenesis, AutogenesisWeb.Endpoint, [])
      |> Keyword.get(:secret_key_base, "")

    :crypto.hash(:sha256, "autogenesis.join_link.v1" <> (base || ""))
  end
end
