defmodule Autogenesis.Helping do
  @moduledoc """
  WALKS-37-40-PLAN §3 — SOMEBODY WHO TOOK SOMETHING ON IS HELPING.

  At the PTA 5K (WALK-LOG Journey 38) Ellen took a marshal post without
  answering "Are you running?" – she isn't running. She sat under "No answer"
  with a Nudge beside her name and got no race-day email, and answering Can't
  would have freed her post. At a potluck the same person brings a dish
  without answering, and the dish is what the host needs to know.

  So holding something on one of the event's lists – a post, a dish, a job, a
  slot – is an answer of its own. It is READ FROM THE CLAIMS, never stored as
  an RSVP status:

    * nobody chases them: `Rsvps.responded_keys/1`, `Rsvps.outstanding_people/3`
      and the home rail's "to answer" (`unanswered_counts/1`) count them as
      answered, the way the waitlist already is;
    * People lists them as Helping, with what they took on, instead of
      "No answer";
    * the day-before and day-of lines reach them beside the people going
      (`Attendance.standing/1`), with the address where the event shows it
      once you answer (`GuestPrivacy`).

  Capacity and the headcount are unchanged: helping is not a seat. A no
  frees what they held (`ClaimRelease`), so a helper who says no is simply a
  no. Only rows that carry a member key count (`Claims.holders_from/3`) –
  never a typed name matched back to a person.

  Cost: nothing at all for a page with no list (a string test on the stored
  tree, `possible?/1`); otherwise one decode and the state read the caller
  usually already paid for.
  """

  import Ecto.Query

  alias Autogenesis.{Claims, Repo, Rsvps, Sandbox}

  @doc """
  Could this event's page hold anything people take on? A string test on the
  stored tree – a declared `claims` pointer or an appointment board – so the
  events with no list never decode anything.
  """
  def possible?(%{raw_code: raw}) when is_binary(raw),
    do: String.contains?(raw, "\"claims\"") or String.contains?(raw, "SlotBoard")

  def possible?(_), do: false

  @doc "`%{member_key => [what they took on]}` for everyone holding something, answered or not."
  def holders(%{id: id, raw_code: raw} = build) when is_integer(id) do
    if possible?(build) do
      ast = decode(raw)
      state = Sandbox.Store.get_raw(id, "app_state", nil) || Map.get(ast, "state") || %{}
      Claims.holders_from(ast, state, id)
    else
      %{}
    end
  rescue
    _ -> %{}
  end

  def holders(build_id) when is_integer(build_id) do
    case Sandbox.get_build(build_id) do
      %Sandbox.Build{} = build -> holders(build)
      _ -> %{}
    end
  end

  def holders(_), do: %{}

  @doc "The member keys holding something, as a set."
  def keys(build), do: build |> holders() |> Map.keys() |> MapSet.new()

  @doc """
  Holding something and nothing else: `%{member_key => [labels]}` for the
  holders with no answer of their own – no RSVP row, not waiting, not a host.
  These are the people the guest list calls Helping.
  """
  def unanswered(%Sandbox.Build{} = build) do
    case holders(build) do
      empty when map_size(empty) == 0 ->
        %{}

      held ->
        answered =
          from(r in Autogenesis.Sandbox.Rsvp,
            where: r.build_id == ^build.id and r.member_key in ^Map.keys(held),
            select: r.member_key
          )
          |> Repo.all()

        Map.drop(held, answered ++ Rsvps.host_keys(build) ++ Rsvps.waiting_keys(build))
    end
  rescue
    _ -> %{}
  end

  def unanswered(_), do: %{}

  @doc """
  THE HOME RAIL'S SHARE: how many on each event are helping without having
  answered – `%{build_id => n}`, absent when none. Batched like everything on
  the rail: the events with no list cost nothing, the rest one grouped state
  read and one grouped answer read between them; hosts and the waitlist are
  read only for an event that has a helper to subtract them from.
  """
  def unanswered_counts(builds) when is_list(builds) do
    candidates = Enum.filter(builds, &(is_integer(Map.get(&1, :id)) and possible?(&1)))

    if candidates == [] do
      %{}
    else
      states = Sandbox.Store.get_raw_many(Enum.map(candidates, & &1.id), "app_state")

      held =
        for b <- candidates,
            ast = decode(b.raw_code),
            state = Map.get(states, b.id) || Map.get(ast, "state") || %{},
            keys = Map.keys(Claims.holders_from(ast, state, b.id)),
            keys != [],
            into: %{},
            do: {b.id, keys}

      if held == %{} do
        %{}
      else
        answered =
          from(r in Autogenesis.Sandbox.Rsvp,
            where: r.build_id in ^Map.keys(held) and r.member_key in ^Enum.uniq(List.flatten(Map.values(held))),
            select: {r.build_id, r.member_key}
          )
          |> Repo.all()
          |> MapSet.new()

        by_id = Map.new(candidates, &{&1.id, &1})

        for {id, keys} <- held,
            left = Enum.reject(keys, &MapSet.member?(answered, {id, &1})),
            left != [],
            rest = left -- (Rsvps.host_keys(by_id[id]) ++ Rsvps.waiting_keys(by_id[id])),
            rest != [],
            into: %{},
            do: {id, length(rest)}
      end
    end
  rescue
    _ -> %{}
  end

  def unanswered_counts(_), do: %{}

  defp decode(raw) when is_binary(raw) and raw != "" do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}
end
