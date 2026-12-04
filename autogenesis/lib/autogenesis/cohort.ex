defmodule Autogenesis.Cohort do
  @moduledoc """
  VIRTUAL-PLAN §M4 — WHICH WAY a guest is coming to a hybrid event.

      "in_person"   they are in the room
      "online"      they are on the link
      nil           they have not said, or the event has only one way in

  ## Why this exists, stated once

  `channel: "hybrid"` says the event has a room AND a link. On its own that is
  a LABEL. The planning question a hybrid host actually has is "how many are
  coming to the house" — the catering count, the chairs, the room booking —
  and an event that cannot answer it has been sold the label instead of the
  feature. This is the answer.

  ## The one structural difference from `Autogenesis.Transport`

  Transport is a PAGE declaration: the page writes `"transport": true` on its
  Rsvp and the platform asks. This is not. **A hybrid event asks by being
  hybrid** — `channel` is a platform-owned column and the question follows it,
  so no page can turn it off and no page has to remember to turn it on.
  `asked?/1` therefore takes a BUILD where `Transport.asked?/1` takes an AST,
  and that asymmetry is the whole design rather than an oversight.

  ## It is not a fourth status

  `options` on `Rsvp` only NARROWS the answer set, and `going | maybe | no` is
  load-bearing — `Rsvps.counts/1` drives the blast, the rail subtitle and the
  share card. So the client draws FOUR buttons over the existing three facts:

      In person  ->  %{status: "going", mode: "in_person"}
      Online     ->  %{status: "going", mode: "online"}
      Maybe      ->  %{status: "maybe"}
      Can't      ->  %{status: "no"}

  One tap, not a second question, and `mode` rides along exactly as
  `plus_ones` and `transport` already do.

  ## Counts are SEATS, not answers

  A cohort count is a headcount — `1 + plus_ones` per going row — for the same
  reason `Rsvps.counts/1` counts headcount that way: the host is booking a
  room, not counting logins. So `in_person + online + unsaid == headcount`,
  always, which is what lets the split be shown anywhere a headcount is.

  Mode rides `going` only. A maybe has not committed to a room, and asking a
  no which way they are not coming is a question with no reader.
  """

  @modes ~w(in_person online)

  @labels %{
    "in_person" => "In the room",
    "online" => "On the link"
  }

  # First person, for the guest's own buttons.
  @mine %{
    "in_person" => "In person",
    "online" => "Online"
  }

  @doc "The closed vocabulary. nil — unsaid — is not in it."
  def modes, do: @modes

  @doc "True when the string is one of the two."
  def valid?(m), do: m in @modes

  @doc "Third-person label (host lists, the desk)."
  def label(m), do: Map.get(@labels, to_string(m), to_string(m))

  @doc "First-person label (the guest's own buttons)."
  def mine_label(m), do: Map.get(@mine, to_string(m), to_string(m))

  @doc "The vocabulary as the client renders it: [%{key, label}]."
  def vocabulary, do: Enum.map(@modes, &%{"key" => &1, "label" => mine_label(&1)})

  @doc """
  Does this event ask? Only a HYBRID one does — an event with one way in has
  nothing to split, and asking would be a question whose answer is already
  known. Takes the build, not the AST: see the moduledoc.
  """
  def asked?(build), do: Autogenesis.Channel.hybrid?(build)

  @doc """
  What the platform owns, as counts:

      %{in_person:, online:, unsaid:, headcount:, answered:, split?:}

  `rows` are the RSVP rows. Only ADMITTED GOING rows hold a seat, which is the
  same population `Rsvps.counts/1` builds `headcount` from — so the three
  cohort numbers always sum to it.
  """
  def summary(rows) when is_list(rows) do
    going = Enum.filter(rows, &going_seat?/1)

    seats = fn mode ->
      going
      |> Enum.filter(&(mode_of(&1) == mode))
      |> Enum.map(&(1 + (Map.get(&1, :plus_ones) || 0)))
      |> Enum.sum()
    end

    in_person = seats.("in_person")
    online = seats.("online")

    unsaid =
      going
      |> Enum.reject(&valid?(mode_of(&1)))
      |> Enum.map(&(1 + (Map.get(&1, :plus_ones) || 0)))
      |> Enum.sum()

    %{
      in_person: in_person,
      online: online,
      unsaid: unsaid,
      headcount: in_person + online + unsaid,
      answered: Enum.count(going, &valid?(mode_of(&1))),
      split?: in_person > 0 and online > 0
    }
  end

  def summary(_),
    do: %{in_person: 0, online: 0, unsaid: 0, headcount: 0, answered: 0, split?: false}

  @doc """
  Names against cohorts, for the host: `[%{key:, name:, mode:}]`. Only rows
  that answered. HOSTS ONLY — nothing that reaches a guest calls this, exactly
  as for needs and transport.
  """
  def people(rows, names) when is_list(rows) and is_map(names) do
    rows
    |> Enum.filter(&(going_seat?(&1) and valid?(mode_of(&1))))
    |> Enum.map(fn r ->
      key = to_string(Map.get(r, :member_key))
      %{key: key, name: Map.get(names, key, "Guest"), mode: mode_of(r)}
    end)
  end

  def people(_, _), do: []

  @doc """
  The host-facing line: `"18 in the room · 40 on the link"`. nil when nobody
  has said, so the desk shows no row rather than an empty one.
  """
  def line(%{answered: 0}), do: nil

  def line(%{in_person: in_person, online: online}) do
    [
      in_person > 0 && "#{in_person} in the room",
      online > 0 && "#{online} on the link"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
    |> case do
      "" -> nil
      s -> s
    end
  end

  def line(_), do: nil

  @doc """
  The counts as the page's `mode_target` key receives them — string keys,
  because this lands in shared state and is read by the same declarative
  bindings every other target is.
  """
  def target_value(%{} = summary) do
    %{
      "in_person" => summary.in_person,
      "online" => summary.online,
      "unsaid" => summary.unsaid,
      "headcount" => summary.headcount,
      "answered" => summary.answered
    }
  end

  def target_value(_), do: %{}

  # A seat: admitted (not pending, not declined) and going. Kept private and
  # spelled out rather than reaching for Rsvps.admitted?/1 — this module is
  # read by the serializer and the desk, and a cycle back into Rsvps for one
  # predicate is not worth it.
  defp going_seat?(r) do
    Map.get(r, :status) == "going" and Map.get(r, :approval) in [nil, "approved"]
  end

  defp mode_of(r), do: to_string(Map.get(r, :mode) || "")
end
