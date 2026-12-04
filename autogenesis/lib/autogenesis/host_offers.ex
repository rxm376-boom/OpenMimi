defmodule Autogenesis.HostOffers do
  @moduledoc """
  HAND THIS EVENT ON (UX-AUDIT-5 M5, owner ruling Sep 19 2026: enable).

  Recurring events outlive their organizers, and until this module the only
  thing that ever moved `builds.owner_id` was account deletion
  (`Accounts.Removal`). Now the owner can offer the event to one of its
  CO-HOSTS – only a co-host, somebody already running it with them – and it
  moves when that person says yes.

  ## The offer

  One per event, kept as the `"host_offer"` Store row:

      %{"to" => user_id, "from" => owner_id, "then" => "cohost" | "leave",
        "door" => "settings" | "ask_mimi", "at" => iso, "expires_at" => iso}

  `then` is what the OWNER becomes afterwards: a co-host (the default) or
  gone from the event. The co-host is told once (push + bell, one
  `HostNotify` delivery, no web address) and answers inside the event. The
  owner can withdraw it. It lapses after 14 days (`@days`) – read lazily: whoever
  reads a lapsed row clears it, and so does a row whose co-host is no longer
  one.

  ## Saying yes (`accept/2`), in one transaction

    * `owner_id` moves, and the event's handle path is cleared so it is
      minted again under the new host's handle. The old path is never
      deleted (`event_addresses` rows are history), so every link already
      sent still opens the event, and the app shows the new address
      (`Addresses.resolve/2` reads the old owner's history and lands on the
      same build). The custom address (`slug`) is the event's, not the
      owner's, and stays as it is. The public page follows `owner_id`, so
      the event leaves the old host's page and joins the new one's.
    * the new owner's collaborator row goes (the owner is never also a
      collaborator – every membership read asks `owner_id == id or row`),
      and the old owner gets one: a co-host, or a plain row released straight
      afterwards through `Memberships.release/3` exactly as a "leave" is.
    * THE APPROVALS RESET TO OFF: every "let Mimi act" family, "let Mimi shape
      the page", the co-host privilege, the chase and Mimi's care. Those were
      the old owner's consent, not the new one's. Approved WORDS are kept (the
      chase template, the coverage line), so switching one back on is a tap.
    * everything else stays with the event: rounds, Words, memories, RSVPs,
      the page, and every person's own alerts (`notification_rules` belong to
      whoever made them – the owner's ruling).

  After the commit: the old owner and the other hosts are told, every open
  page repaints, the two people whose role changed are told to reopen
  (`{:host_changed, …}` on the build topic), and both rails re-list.

  Mimi never suggests this on her own – no watcher, no desk row, no idea.
  Ask Mimi offers the same card only when the owner asks for it
  (`HostCard.card("hand_over", …)`), and the tap is this module's `offer/5`.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.{Accounts, HostNotify, Memberships, Repo, Sandbox}
  alias Autogenesis.Sandbox.{Build, Collaborator}

  @key "host_offer"
  @days 14
  @thens ~w(cohost leave)
  @doors ~w(settings ask_mimi)

  def store_key, do: @key
  def days, do: @days

  # ── reading ─────────────────────────────────────────────────────────────

  @doc """
  The live offer on this event, or nil. A lapsed offer – or one whose
  co-host is no longer a co-host, or whose owner is no longer the owner – is
  cleared here, so no reader ever acts on it.
  """
  def pending(%{id: id} = build) when is_integer(id) do
    case Sandbox.Store.get_raw(id, @key, nil) do
      %{"to" => to, "from" => from} = offer when is_integer(to) and is_integer(from) ->
        cond do
          expired?(offer) -> lapse(build, offer, "expired")
          from != Map.get(build, :owner_id) -> lapse(build, offer, "owner_changed")
          not Sandbox.cohost?(id, to) -> lapse(build, offer, "not_cohost")
          true -> offer
        end

      nil ->
        nil

      _other ->
        Sandbox.Store.delete(id, @key)
        nil
    end
  rescue
    e ->
      Logger.warning("HostOffers.pending failed for build #{inspect(Map.get(build, :id))}: #{Exception.message(e)}")
      nil
  end

  def pending(_), do: nil

  defp expired?(%{"expires_at" => at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> DateTime.compare(dt, DateTime.utc_now()) != :gt
      _ -> true
    end
  end

  defp expired?(_), do: true

  defp lapse(build, offer, why) do
    Sandbox.Store.delete(build.id, @key)

    track("host_offer_expired", build, offer["from"], %{
      "why" => why,
      "then" => offer["then"],
      "door" => offer["door"]
    })

    broadcast(build.id, {:host_offer_changed, build.id})
    nil
  end

  @doc """
  What THIS viewer is shown about the offer: the owner sees who it is waiting
  on, the co-host it is addressed to sees who is handing it over. Anybody
  else – other co-hosts, guests – sees nothing (nil).
  """
  def for_viewer(build, user_id) when is_integer(user_id) do
    case pending(build) do
      %{"to" => to, "from" => from} = offer when user_id in [to, from] ->
        names = names([to, from])

        %{
          "for_you" => user_id == to,
          "to_id" => to,
          "to_name" => Map.get(names, to, "Someone"),
          "from_name" => Map.get(names, from, "The host"),
          "then" => offer["then"],
          "expires_at" => offer["expires_at"],
          "title" => Map.get(build, :title)
        }

      _ ->
        nil
    end
  end

  def for_viewer(_build, _user_id), do: nil

  @doc "The co-hosts the owner may hand the event to, as `%{\"user_id\", \"name\"}`."
  def candidates(%{id: id} = build) when is_integer(id) do
    steward = Accounts.steward_email()
    owner = Map.get(build, :owner_id)

    ids =
      from(c in Collaborator,
        join: u in Accounts.User,
        on: u.id == c.user_id,
        where: c.build_id == ^id and c.cohost == true and c.user_id != ^owner and u.email != ^steward,
        order_by: [asc: c.inserted_at, asc: c.id],
        select: c.user_id
      )
      |> Repo.all()

    names = names(ids)
    Enum.map(ids, &%{"user_id" => &1, "name" => Map.get(names, &1, "Someone")})
  end

  def candidates(_), do: []

  @doc "The Settings sheet's read: the offer as this viewer sees it, and (owner only) who it can go to."
  def sheet(build, user_id) do
    owner? = is_integer(user_id) and Map.get(build, :owner_id) == user_id

    %{
      "host_offer" => for_viewer(build, user_id),
      "candidates" => if(owner?, do: candidates(build), else: []),
      "days" => @days
    }
  end

  # ── the owner ───────────────────────────────────────────────────────────

  @doc """
  The owner offers the event to a co-host. `then` is "cohost" (the default)
  or "leave"; `door` is telemetry. `{:ok, view}` | `{:error, code, words}`.
  """
  def offer(build, by_id, to, then, door \\ "settings")

  def offer(%Build{} = build, by_id, to, then, door) do
    door = if door in @doors, do: door, else: "settings"
    then = if then in @thens, do: then, else: "cohost"
    to = to_id(to)

    result =
      cond do
        not is_integer(by_id) or build.owner_id != by_id ->
          {:error, "forbidden", "Only the host who made the event can hand it on."}

        not is_integer(to) or to == by_id ->
          {:error, "invalid", "Pick one of your co-hosts."}

        not Sandbox.cohost?(build.id, to) ->
          {:error, "not_cohost", "You can only hand the event to a co-host – make them one first."}

        match?(%{}, pending(build)) ->
          {:error, "pending", "There's already an offer out – withdraw it first."}

        true ->
          now = DateTime.utc_now() |> DateTime.truncate(:second)

          offer = %{
            "to" => to,
            "from" => by_id,
            "then" => then,
            "door" => door,
            "at" => DateTime.to_iso8601(now),
            "expires_at" => now |> DateTime.add(@days * 86_400, :second) |> DateTime.to_iso8601()
          }

          Sandbox.Store.put_quiet(build.id, @key, offer)
          tell_offered(build, by_id, to)
          broadcast(build.id, {:host_offer_changed, build.id})
          track("host_offer_offered", build, by_id, %{"then" => then, "door" => door})
          {:ok, for_viewer(build, by_id)}
      end

    case result do
      {:error, code, _} ->
        track("host_offer_refused", build, by_id, %{"code" => code, "door" => door, "step" => "offer"})
        result

      ok ->
        ok
    end
  end

  def offer(_build, _by, _to, _then, _door), do: {:error, "invalid", "Couldn't send that."}

  defp tell_offered(build, by_id, to) do
    who = Map.get(names([by_id]), by_id, "The host")

    HostNotify.user(to, build, "#{who} wants to hand this event to you – open it to say yes or no.", %{
      "kind" => "host_offer",
      "open" => "event",
      "_from" => by_id
    })
  end

  @doc "The owner takes the offer back. `:ok` | `{:error, code, words}`."
  def withdraw(%Build{} = build, by_id) do
    case pending(build) do
      %{"from" => ^by_id} = offer when is_integer(by_id) ->
        Sandbox.Store.delete(build.id, @key)
        broadcast(build.id, {:host_offer_changed, build.id})
        track("host_offer_withdrawn", build, by_id, %{"then" => offer["then"], "door" => offer["door"], "days_open" => days_open(offer)})
        :ok

      %{} ->
        {:error, "forbidden", "Only the host who made the event can withdraw the offer."}

      nil ->
        {:error, "gone", "There's no offer out any more."}
    end
  end

  # ── the co-host ─────────────────────────────────────────────────────────

  @doc "The co-host says no. `:ok` | `{:error, code, words}`."
  def decline(%Build{} = build, by_id) do
    case pending(build) do
      %{"to" => ^by_id, "from" => from} = offer when is_integer(by_id) ->
        Sandbox.Store.delete(build.id, @key)
        broadcast(build.id, {:host_offer_changed, build.id})
        who = Map.get(names([by_id]), by_id, "Your co-host")
        HostNotify.user(from, build, "#{who} said no to hosting this event – it's still yours.", %{"kind" => "host_offer_declined", "open" => "event", "_from" => by_id})
        track("host_offer_declined", build, by_id, %{"then" => offer["then"], "door" => offer["door"], "days_open" => days_open(offer)})
        :ok

      _ ->
        {:error, "gone", "That offer isn't open any more."}
    end
  end

  @doc """
  The co-host says yes: the event is theirs. `{:ok, %{build, old_owner_id,
  then}}` | `{:error, code, words}`. See the moduledoc for what moves.
  """
  def accept(%Build{} = build, by_id) when is_integer(by_id) do
    case pending(build) do
      %{"to" => ^by_id} = offer ->
        case Repo.transaction(fn -> hand_on!(build.id, offer) end) do
          {:ok, {old_id, then}} ->
            fresh = Sandbox.get_build!(build.id)
            after_hand_on(fresh, old_id, by_id, then, offer)
            {:ok, %{build: Sandbox.get_build!(build.id), old_owner_id: old_id, then: then}}

          {:error, {code, words}} ->
            {:error, code, words}

          {:error, _} ->
            {:error, "failed", "Couldn't do that just now – try again."}
        end

      _ ->
        {:error, "gone", "That offer isn't open any more."}
    end
  rescue
    e ->
      Logger.warning("HostOffers.accept failed for build #{build.id}: #{Exception.message(e)}")
      {:error, "failed", "Couldn't do that just now – try again."}
  end

  def accept(_build, _by_id), do: {:error, "gone", "That offer isn't open any more."}

  @doc """
  TEAMS-PLAN §2 – HANDED ON WITHOUT AN OFFER, by the platform: an organizer
  left a team, and the team events they owned go to the team's owner, who
  already co-hosts every one of them. The same move a yes makes – the handle
  path re-minted, the approvals back to off, everybody told – with no offer
  to answer. `then` is what the old owner becomes: "guest" (on the event,
  running nothing), "cohost" or "leave". `{:ok, build}` | `{:error, code, words}`.
  """
  def hand_to(%Build{} = build, new_id, then, door) when is_integer(new_id) and then in ["guest", "cohost", "leave"] do
    case Repo.transaction(fn ->
           locked = Repo.one!(from(b in Build, where: b.id == ^build.id, lock: "FOR UPDATE"))

           unless Sandbox.cohost?(build.id, new_id) do
             Repo.rollback({"not_cohost", "They're not a co-host of this event."})
           end

           move!(build.id, locked.owner_id, new_id, then)
         end) do
      {:ok, {old_id, then}} ->
        fresh = Sandbox.get_build!(build.id)
        after_hand_on(fresh, old_id, new_id, then, %{"door" => door})
        {:ok, Sandbox.get_build!(build.id)}

      {:error, {code, words}} ->
        {:error, code, words}

      {:error, _} ->
        {:error, "failed", "Couldn't do that just now – try again."}
    end
  end

  # Inside the transaction. The build row is locked first, and the offer is
  # re-checked against it, so two taps (or a withdraw racing a yes) cannot
  # both win.
  defp hand_on!(build_id, offer) do
    locked = Repo.one!(from(b in Build, where: b.id == ^build_id, lock: "FOR UPDATE"))
    old_id = locked.owner_id
    new_id = offer["to"]
    then = if offer["then"] in @thens, do: offer["then"], else: "cohost"

    unless Sandbox.Store.get_raw(build_id, @key, nil) == offer and offer["from"] == old_id do
      Repo.rollback({"gone", "That offer isn't open any more."})
    end

    unless Sandbox.cohost?(build_id, new_id) do
      Repo.rollback({"not_cohost", "You're not a co-host of this event any more."})
    end

    move!(build_id, old_id, new_id, then)
  end

  # The move itself, shared by a yes and by `hand_to/4`.
  defp move!(build_id, old_id, new_id, then) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    # The handle path hangs off the owner's handle, so it is cleared and
    # minted again under the new one (after the commit). The old row in
    # `event_addresses` stays: old links keep opening this event.
    from(b in Build, where: b.id == ^build_id)
    |> Repo.update_all(set: [owner_id: new_id, address: nil, updated_at: now])

    from(c in Collaborator, where: c.build_id == ^build_id and c.user_id == ^new_id)
    |> Repo.delete_all()

    # The old owner joins the list: as a co-host, or as a plain member who is
    # released straight after the commit the way a "leave" is.
    naive = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    Repo.insert!(
      %Collaborator{
        build_id: build_id,
        user_id: old_id,
        cohost: then == "cohost",
        source: "approved",
        inserted_at: naive,
        updated_at: naive
      },
      on_conflict: [set: [cohost: then == "cohost"]],
      conflict_target: [:build_id, :user_id]
    )

    reset_switches!(build_id)
    Sandbox.Store.delete(build_id, @key)
    {old_id, then}
  end

  @doc """
  Every approval the owner gave Mimi, back to off: the manager row (every
  act family, "shape", the co-host privilege) goes back to a new event's,
  and Mimi's care switches off. Approved words are kept. (The asks to people
  who haven't answered are not an approval since ASKING-PLAN – on by
  default, like the countdown – so they are left as the host set them.)
  """
  def reset_switches!(build_id) when is_integer(build_id) do
    Sandbox.Store.put_quiet(build_id, "manager", %{"act" => %{}, "shape" => %{}, "cohosts" => false})

    case Sandbox.Store.get_raw(build_id, "auto_care", nil) do
      %{} = care -> Sandbox.Store.put_quiet(build_id, "auto_care", Map.merge(care, %{"weather" => false, "coverage" => false}))
      _ -> :ok
    end

    :ok
  end

  # After the commit. Each step stands alone: nothing here may undo a hand-on
  # that already happened.
  defp after_hand_on(fresh, old_id, new_id, then, offer) do
    if then == "leave" do
      safely("release", fn -> Memberships.release(fresh, old_id, "left") end)
      safely("headcount", fn -> Autogenesis.Rsvps.mirror_headcount(fresh) end)
    end

    # The address under the new host's handle.
    safely("address", fn -> Autogenesis.Addresses.event_path(fresh) end)

    names = names([old_id, new_id])
    new_name = Map.get(names, new_id, "Your co-host")

    # The old owner and the other co-hosts hear it; the new host tapped it.
    [old_id | Sandbox.cohost_user_ids(fresh.id)]
    |> Enum.uniq()
    |> Enum.reject(&(&1 == new_id))
    |> Enum.each(fn uid ->
      # TEAMS-PLAN §2: leaving a team is what moved it, not an offer.
      mine = if offer["door"] == "team", do: "#{new_name} is the host now – you left the team.", else: "#{new_name} is the host now – you handed the event on."
      line = if uid == old_id, do: mine, else: "#{new_name} is the host now."
      safely("tell", fn -> HostNotify.user(uid, fresh, line, %{"kind" => "host_changed", "open" => "event", "_from" => new_id}) end)
    end)

    broadcast(fresh.id, {:host_changed, old_id, new_id, then})
    broadcast(fresh.id, {:details_changed, fresh})
    broadcast(fresh.id, {:rsvp_changed, fresh.id})

    Enum.each([old_id, new_id], fn uid ->
      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{uid}", {:rail_changed, fresh})
    end)

    track("host_offer_accepted", fresh, new_id, %{"then" => then, "door" => offer["door"], "days_open" => days_open(offer)})
    :ok
  end

  defp safely(step, fun) do
    fun.()
  rescue
    e -> Logger.warning("HostOffers: #{step} after hand-on failed: #{Exception.message(e)}")
  end

  # ── helpers ─────────────────────────────────────────────────────────────

  defp to_id(v) when is_integer(v), do: v

  defp to_id(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_id(_), do: nil

  defp names(ids) do
    ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Accounts.get_users_map()
    |> Map.new(fn {id, u} -> {id, Accounts.User.signature_name(u)} end)
  rescue
    _ -> %{}
  end

  defp days_open(%{"at" => at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> DateTime.diff(DateTime.utc_now(), dt, :day)
      _ -> nil
    end
  end

  defp days_open(_), do: nil

  # Through the one door that also signals the event changed (a handover
  # changes who hosts it, which alerts and Mimi's lane both read).
  defp broadcast(build_id, msg), do: AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, msg)

  defp track(event, build, user_id, props) do
    Autogenesis.Funnel.track(event, %{
      user_id: if(is_integer(user_id), do: user_id),
      build_id: Map.get(build, :id),
      props: props |> Enum.reject(fn {_k, v} -> is_nil(v) end) |> Map.new()
    })
  rescue
    _ -> :ok
  end
end
