defmodule Autogenesis.AgentEvents.MessageQuota do
  @moduledoc """
  Reserve each actual recipient's two asks in any rolling seven days, across
  overlapping delegated audiences on the same event. Intents carry only hashes
  of recipient identities. A stopped, skipped or definitively failed attempt
  releases its reservation. An interrupted delivery still counts.
  """
  import Ecto.Query

  alias Autogenesis.{
    ActionExecutor,
    AutoChase,
    EmailConsent,
    EventMutes,
    Intents.Intent,
    Repo,
    Sandbox
  }

  @week 7 * 86_400
  @active ~w(held queued delivering delivery_unknown sent)

  def lock(build_id) do
    Repo.one!(from b in Sandbox.Build, where: b.id == ^build_id, select: b.id, lock: "FOR UPDATE")
  end

  def reserve(build, audience, user_id, at, excluded_id \\ nil) do
    recipients = targets(build, audience, user_id)
    hashes = Map.new(recipients, &{&1, key(&1)})
    history = reservations(build.id, at, excluded_id)

    native =
      Sandbox.Store.get_raw(build.id, "auto_chase_sent", nil) |> AutoChase.sends_in_window(at)

    candidate = DateTime.to_unix(at)

    over? =
      Enum.any?(hashes, fn {person, hash} ->
        at_limit?(candidate, native[person] || [], Map.get(history, hash, []))
      end)

    if over?,
      do: {:error, :weekly_cap},
      else:
        {:ok, %{"quota_at" => DateTime.to_iso8601(at), "quota_recipients" => Map.values(hashes)},
         recipients}
  end

  defp reservations(build_id, at, excluded_id) do
    lower = at |> DateTime.add(-@week) |> DateTime.to_iso8601()
    upper = at |> DateTime.add(@week) |> DateTime.to_iso8601()

    query =
      from i in Intent,
        where:
          i.build_id == ^build_id and i.verb == "agent_message" and i.state in ^@active and
            fragment(
              "(?->>'quota_at') > ? AND (?->>'quota_at') < ?",
              i.args,
              ^lower,
              i.args,
              ^upper
            ),
        select: i.args

    query = if excluded_id, do: from(i in query, where: i.id != ^excluded_id), else: query

    Enum.reduce(Repo.all(query), %{}, fn args, acc ->
      {:ok, instant, _} = DateTime.from_iso8601(args["quota_at"])
      timestamp = DateTime.to_unix(instant)

      Enum.reduce(args["quota_recipients"] || [], acc, fn id, counts ->
        Map.update(counts, id, [timestamp], &[timestamp | &1])
      end)
    end)
  end

  # Native chases include delegated sends to the same person in their own cap.
  def remaining_for_chase?(history, person, native_times) do
    not at_limit?(
      DateTime.to_unix(DateTime.utc_now()),
      native_times,
      Map.get(history, key(person), [])
    )
  end

  defp at_limit?(candidate, native_times, delegated_times) do
    native =
      Enum.map(native_times, fn iso ->
        {:ok, time, _} = DateTime.from_iso8601(iso)
        DateTime.to_unix(time)
      end)

    (native ++ delegated_times ++ [candidate])
    |> Enum.sort()
    |> Enum.chunk_every(AutoChase.per_person_cap() + 1, 1, :discard)
    |> Enum.any?(fn window -> List.last(window) - hd(window) < @week end)
  end

  def chase_history(build_id), do: reservations(build_id, DateTime.utc_now(:second), nil)

  defp key(person),
    do: :crypto.hash(:sha256, to_string(person)) |> Base.url_encode64(padding: false)

  defp targets(build, audience, sender) do
    keys = ActionExecutor.audience_keys(build.id, audience)
    muted = EventMutes.keys(build.id)

    accounts =
      if audience == "guests",
        do: [],
        else:
          build.id
          |> Sandbox.list_collaborator_users()
          |> Enum.reject(&(&1.id == sender))
          |> Enum.map(&to_string(&1.id))
          |> Enum.filter(
            &((keys == :all or MapSet.member?(keys, &1)) and not MapSet.member?(muted, &1))
          )

    guests =
      if audience == "members",
        do: [],
        else:
          ActionExecutor.emailed_participants(
            build.id,
            keys,
            muted,
            nil,
            false,
            EmailConsent.host_domains(build, sender)
          )
          |> Enum.map(& &1.token)

    Enum.uniq(accounts ++ guests)
  end
end
