defmodule Autogenesis.Companions do
  @moduledoc """
  UX-AUDIT-6 M1 — THE PEOPLE ON THE EDGES OF AN EVENT GET THEIR OWN WAY IN.

  Ana brings Luis; at the door the host adds Priya. Until this, Luis was a
  name on Ana's answer and Priya a name on the door list – neither got the
  day-of message, the news that photos are up, the memory, or a way back, and
  neither could be invited next time. A plus-one or a walk-in is often exactly
  who a host most wants to keep: a new person meeting the host's event.

  Now either may leave an EMAIL, and then they are a guest record of their
  own (`Participants`, source `plus_one` / `walk_in`):

    * a PLUS-ONE rides their bringer's answer and takes no second seat – the
      bringer's `plus_ones` already holds it. They are "going" wherever Ana is
      (`Attendance.standing/1`), "came" wherever Ana came (`Attendance.keys/1`),
      and they are never chased or counted as outstanding (they are off the
      roster, `Participants.list_joined/1`). If Ana says no, clears her answer,
      leaves or is taken off, Luis's record goes with her answer.
    * a WALK-IN is checked in under their own key, so the door's rule counts
      them (`Attendance`), the photos news and the memory reach them, and the
      next event can invite them (`HostAudience.past_guests/2`).

  Each is told once, in the host's words ("companion.email.plus_one",
  "companion.email.walk_in"), with their own link back in. Nobody else's
  address is ever shown to them, and theirs is shown only to hosts.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Autogenesis.{Participants, Repo}
  alias Autogenesis.Sandbox.Participant

  @doc """
  Bring the plus-ones who left an email in line with `bringer_key`'s answer.
  `companions` is `[%{"name", "email"}]` from the Going step (only the ones
  with an address); `status` the answer just saved. A Going or Maybe keeps
  them (creating the new ones, telling each once); anything else drops them,
  as does an event only invited people can open.
  """
  def sync(build, bringer_key, companions, status) when is_binary(bringer_key) do
    cond do
      # WHO GETS IN IS THE HOST'S (UX-AUDIT-6, reviewing M1). On an event only
      # invited people can open, a guest typing an address must not hand out a
      # way in – and a record whose link would be refused is a promise of
      # photos nobody can collect. So on those events a plus-one stays what
      # they always were: a name on the bringer's answer. An event that goes
      # invite-only later takes the records with it, the same as a "no".
      not Autogenesis.Visibility.token_admits?(build.visibility) ->
        drop(build, bringer_key)

      status in ["going", "maybe"] ->
        wanted =
          companions
          |> List.wrap()
          |> Enum.flat_map(fn c ->
            email = c["email"] |> to_string() |> String.trim() |> String.downcase()
            name = c["name"] |> to_string() |> String.trim() |> String.slice(0, 80)
            if Autogenesis.CsvIngest.email?(email) and name != "", do: [{email, name}], else: []
          end)
          |> Enum.uniq_by(&elem(&1, 0))
          |> Enum.take(Autogenesis.Sandbox.Rsvp.plus_ones_hard_cap())

        mine = of(build.id, bringer_key)
        keep = MapSet.new(wanted, &elem(&1, 0))

        # Somebody Ana took off her list is no longer coming with her.
        mine |> Enum.reject(&MapSet.member?(keep, &1.email)) |> Enum.each(&Repo.delete/1)

        Enum.each(wanted, fn {email, name} -> ensure(build, bringer_key, email, name) end)

      true ->
        drop(build, bringer_key)
    end

    :ok
  rescue
    e ->
      Logger.warning("Companions.sync failed on build #{build.id}: #{Exception.message(e)}")
      :ok
  end

  def sync(_, _, _, _), do: :ok

  @doc "Their bringer is no longer coming: the plus-ones' records go too."
  def drop(build, bringer_key) when is_binary(bringer_key) do
    build.id |> of(bringer_key) |> Enum.each(&Repo.delete/1)
    :ok
  rescue
    _ -> :ok
  end

  def drop(_, _), do: :ok

  @doc "The plus-one records brought by `bringer_key`."
  def of(build_id, bringer_key) do
    from(p in Participant,
      where: p.build_id == ^build_id and p.source == "plus_one" and p.brought_by == ^bringer_key and is_nil(p.absorbed_at)
    )
    |> Repo.all()
  end

  @doc """
  The plus-ones who ride these keys' answers: the tokens of everybody brought
  by somebody in `keys`. One query. The one reader `Attendance` asks.
  """
  def riding(build_id, keys) when is_integer(build_id) do
    keys = keys |> Enum.map(&to_string/1) |> Enum.uniq()

    if keys == [] do
      []
    else
      from(p in Participant,
        where: p.build_id == ^build_id and p.source == "plus_one" and p.brought_by in ^keys and is_nil(p.absorbed_at),
        select: p.token
      )
      |> Repo.all()
    end
  rescue
    _ -> []
  end

  def riding(_, _), do: []

  @doc "Every plus-one and walk-in record on the event, as tokens (Run it again's 'came')."
  def tokens(build_id) when is_integer(build_id) do
    sources = Participants.companion_sources()

    from(p in Participant, where: p.build_id == ^build_id and p.source in ^sources and is_nil(p.absorbed_at), select: p.token)
    |> Repo.all()
  rescue
    _ -> []
  end

  @doc """
  A walk-in the host gave an email for: a record of their own, checked in
  under its key. Returns `{:ok, token}` so the door writes the check-in row
  against it, or `{:error, reason}` (the door then records the plain walk-in).
  """
  def walk_in(build, name, email) do
    email = email |> to_string() |> String.trim() |> String.downcase()

    cond do
      not Autogenesis.CsvIngest.email?(email) ->
        {:error, :bad_email}

      true ->
        case Participants.by_email(build.id, email) do
          # Already on this event by that address: that record is who arrived.
          %Participant{token: t} ->
            {:ok, t}

          nil ->
            with {:ok, p} <- insert(build, "walk_in", nil, email, name, "door:") do
              tell(build, p, "walk_in")
              {:ok, p.token}
            end
        end
    end
  rescue
    e ->
      Logger.warning("Companions.walk_in failed on build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  defp ensure(build, bringer_key, email, name) do
    case Participants.by_email(build.id, email) do
      # Already on the event in their own right (invited, or answered
      # themselves): they need nothing from Ana's answer.
      %Participant{source: s} when s not in ["plus_one"] ->
        :ok

      %Participant{} = p ->
        if p.name != name, do: p |> Ecto.Changeset.change(name: name) |> Repo.update()
        :ok

      nil ->
        cond do
          Autogenesis.EventBans.banned?(build.id, {:email, email}) ->
            :ok

          # A guest typed this address, not the host: somebody who asked to
          # stop hearing from this host is not mailed by the back door.
          Autogenesis.HostAudience.stopped?(Autogenesis.Teams.host_id(build), email) ->
            :ok

          # Plus-ones are a party, not a mailing list: a handful per bringer
          # per day, whatever they add and take off again.
          not Autogenesis.SpamGuard.allow?({:companions, build.id, bringer_key}, [{12, 86_400}]) ->
            :ok

          true ->
            with {:ok, p} <- insert(build, "plus_one", bringer_key, email, name, "with:") do
              # Told ONCE per address and event – taking somebody off and
              # adding them back is not a way to mail them again.
              if Autogenesis.SpamGuard.allow?({:companion_told, build.id, email}, [{1, 7 * 86_400}]),
                do: tell(build, p, "plus_one", bringer_key)
            end

            :ok
        end
    end
  end

  defp insert(build, source, bringer_key, email, name, prefix) do
    %Participant{}
    |> Participant.changeset(%{
      "build_id" => build.id,
      "token" => prefix <> Ecto.UUID.generate(),
      "name" => name,
      "email" => email,
      "claim_code" => Participants.gen_code()
    })
    |> Ecto.Changeset.put_change(:source, source)
    |> Ecto.Changeset.put_change(:brought_by, bringer_key)
    # Somebody else typed their address – the guest bringing them or a host at
    # the door (EmailConsent).
    |> Ecto.Changeset.put_change(:email_by, "host")
    |> Repo.insert()
    |> tap(fn
      {:ok, _} ->
        Autogenesis.Funnel.track("companion_added", %{build_id: build.id, props: %{"kind" => source}})

      _ ->
        :ok
    end)
  end

  # Once, in the host's words, with their own link back in.
  defp tell(build, %Participant{} = p, kind, bringer_key \\ nil) do
    # WHO MIMI MAY EMAIL (EmailConsent, owner Sep 29 2026): somebody else
    # typed this address – the guest bringing them, a host at the door – so it
    # hears from Mimi only at the hosts' own school or workplace.
    if Autogenesis.EmailConsent.mailable?(p, Autogenesis.EmailConsent.host_domains(build)),
      do: tell_now(build, p, kind, bringer_key),
      else: :ok
  end

  defp tell_now(build, p, kind, bringer_key) do
    host = Autogenesis.Attribution.host_name(build)

    bringer =
      case bringer_key && Map.get(Autogenesis.Rsvps.member_names(build.id, [bringer_key]), bringer_key) do
        n when is_binary(n) and n != "" -> n
        _ -> "A friend"
      end

    vars = %{
      "title" => build.title || "the event",
      "host" => host || "The host",
      "bringer" => bringer,
      "date_and_time" => Autogenesis.ShareCopy.when_phrase(build),
      "place" => Autogenesis.ShareCopy.place_phrase(build.location)
    }

    Task.start(fn ->
      Autogenesis.Accounts.UserNotifier.deliver_guest_confirmation(
        p.email,
        build.title || "Your event",
        Autogenesis.Words.text(build, "companion.email." <> kind, vars),
        Autogenesis.Invites.rejoin_url(build, p.claim_code),
        code: p.claim_code,
        build: build,
        from_name: host,
        header_image: safe(fn -> Autogenesis.ShareCard.email_image_url(build) end)
      )
    end)

    :ok
  rescue
    _ -> :ok
  end

  defp safe(fun) do
    fun.()
  rescue
    _ -> nil
  end
end
