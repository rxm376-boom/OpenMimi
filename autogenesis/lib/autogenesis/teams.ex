defmodule Autogenesis.Teams do
  @moduledoc """
  TEAMS (TEAMS-PLAN §2, owner Sep 29 2026) – A HOST THAT IS A GROUP.

  A restaurant whose manager and owner both make events, a school club whose
  president graduates, a volunteer program run by three coordinators: until
  this, everything a host builds up – the address, the public page, the logo,
  the looks, the places, the followers, the past guests – belonged to ONE
  person, so it split between people and left with them. A team keeps it.

  A team is a host and nothing more (owner): an OWNER and ORGANIZERS. No
  members, no roster – a book club's organizers are people with Gmail
  accounts, and "anyone at the school" is a door of its own
  (`Autogenesis.DomainDoor`), not a team.

  ## Kept as a host account nobody signs in to

  The team is a `users` row with `kind: "team"`: no password, no identity, no
  device, and an address on a domain that receives no mail. So everything
  keyed on a host – the handle and its history (`Addresses`), the public page
  (`PublicPages`), the brand (`Brand`), saved looks and places, followers and
  past guests (`HostAudience`) – works for a team by being handed the team's
  id, and cannot drift from what a person gets. People search skips it
  (`Social`); nothing else lists accounts.

  `host_id/1` is the one question every "who is the host" reader asks of an
  event: its team when it has one, else its owner.

  ## Events

  `builds.team_id` says an event is the team's. OWNERSHIP NEVER MOVES WITH
  IT: the person who made it owns it, so every owner-only act is unchanged.
  Every organizer is a co-host of every team event – a SEAT the team gives
  (`collaborators.team_seat`), added when they join the team or the event
  joins it, taken away when either leaves, and never touching a co-host seat
  somebody was given by hand. Seats are silent: nobody gets a co-host
  invitation per event.

  An organizer who leaves hands the team events they OWN to the team's owner
  (`HostOffers.hand_to/4`, the hand-over that already exists); they stay on
  those events as a guest. The events stay with the team.

  ## Deleting a team

  Its events go back to their owners, the seats go, the followers go, and
  the account is RETIRED rather than removed: the address stays reserved, so
  every link sent under it keeps opening its event (links never rot).
  """

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.{Accounts, Repo, Sandbox}
  alias Autogenesis.Accounts.User
  alias Autogenesis.Sandbox.{Build, Collaborator}
  alias Autogenesis.Teams.Member

  @name_max 60
  # A domain that receives no mail (RFC 2606 reserves .invalid): nothing is
  # ever sent to, or signed in with, a team's address.
  @mail_domain "teams.mimi-apps.invalid"

  # ── the host behind an event ─────────────────────────────────────────────

  @doc "The account that hosts `build`: its team when it has one, else its owner."
  def host_id(%{team_id: t}) when is_integer(t), do: t
  def host_id(%{owner_id: o}) when is_integer(o), do: o
  def host_id(_), do: nil

  @doc "The host account itself (a team or the owner), or nil."
  def host_user(build) do
    case host_id(build) do
      id when is_integer(id) -> Repo.get(User, id)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  At a creation door: whose look, brand and starting place a new event wears –
  its team's when it was just declared one, else its maker's.
  """
  def host_for_new(build_id, user_id) when is_integer(build_id) do
    case Repo.one(from(b in Build, where: b.id == ^build_id, select: b.team_id)) do
      t when is_integer(t) -> t
      _ -> user_id
    end
  rescue
    _ -> user_id
  end

  @doc "Is this account a team?"
  def team?(%User{kind: "team"}), do: true
  def team?(_), do: false

  @doc "Is this account id a team's (retired ones included – their events still point at them)?"
  def team_id?(id) when is_integer(id), do: Repo.exists?(from(u in User, where: u.id == ^id and u.kind == "team"))
  def team_id?(_), do: false

  @doc """
  Narrow a builds query to the events `host_id` HOSTS: a team's are the ones
  it hosts; a person's are the ones they own that no team hosts. Every
  "this host's events" reader (the public page, followers' news, past guests,
  "what else I'm running") asks this, so a person's page never lists their
  team's events and a team's lists only its own.
  """
  def hosted_by(query, host_id) when is_integer(host_id) do
    if team_id?(host_id),
      do: from(b in query, where: b.team_id == ^host_id),
      else: from(b in query, where: b.owner_id == ^host_id and is_nil(b.team_id))
  end

  def hosted_by(query, _), do: from(b in query, where: false)

  @doc "A live team by id (never a retired one, never a person), or nil."
  def get(team_id) when is_integer(team_id) do
    case Repo.get(User, team_id) do
      %User{kind: "team", retired_at: nil} = t -> t
      _ -> nil
    end
  end

  def get(_), do: nil

  # ── who is on it ─────────────────────────────────────────────────────────

  @doc "This person's role on the team – \"owner\" | \"organizer\" – or nil (invited counts as nil)."
  def role(team_id, user_id) when is_integer(team_id) and is_integer(user_id) do
    Repo.one(
      from(m in Member,
        where: m.team_id == ^team_id and m.user_id == ^user_id and m.state == "active",
        select: m.role
      )
    )
  end

  def role(_, _), do: nil

  @doc "May this person host as the team (owner or organizer)?"
  def organizer?(team_id, user_id), do: not is_nil(role(team_id, user_id)) and not is_nil(get(team_id))

  @doc "Is this person the team's owner?"
  def owner?(team_id, user_id), do: role(team_id, user_id) == "owner" and not is_nil(get(team_id))

  @doc "The owner's account id."
  def owner_id(team_id) when is_integer(team_id) do
    Repo.one(from(m in Member, where: m.team_id == ^team_id and m.role == "owner" and m.state == "active", select: m.user_id, limit: 1))
  end

  def owner_id(_), do: nil

  @doc "Every active organizer's account id, the owner included."
  def organizer_ids(team_id) when is_integer(team_id) do
    Repo.all(from(m in Member, where: m.team_id == ^team_id and m.state == "active" and not is_nil(m.user_id), select: m.user_id))
  end

  def organizer_ids(_), do: []

  @doc """
  The teams this person is on or invited to, oldest first, as
  `[{team, member}]`. An invitation sent to an address this account has
  proven, before the account existed, becomes the account's here – the first
  time it looks.
  """
  def for_user(%User{} = user) do
    claim_invitations(user)

    from(m in Member,
      join: t in User,
      on: t.id == m.team_id,
      where: m.user_id == ^user.id and t.kind == "team" and is_nil(t.retired_at),
      order_by: [asc: m.inserted_at],
      select: {t, m}
    )
    |> Repo.all()
  end

  def for_user(user_id) when is_integer(user_id) do
    case Repo.get(User, user_id) do
      %User{} = u -> for_user(u)
      _ -> []
    end
  end

  def for_user(_), do: []

  defp claim_invitations(user) do
    emails = Autogenesis.DomainDoor.proven_emails(user)

    if emails != [] do
      from(m in Member, where: is_nil(m.user_id) and fragment("lower(?)", m.email) in ^emails)
      |> Repo.all()
      |> Enum.each(fn m ->
        # A team this account is already on (an earlier invitation to another
        # of its addresses) keeps the one row.
        if Repo.exists?(from(x in Member, where: x.team_id == ^m.team_id and x.user_id == ^user.id)),
          do: Repo.delete(m),
          else: m |> Ecto.Changeset.change(user_id: user.id) |> Repo.update()
      end)
    end

    :ok
  rescue
    _ -> :ok
  end

  # ── what the app draws ───────────────────────────────────────────────────

  @doc """
  The short form of every team this person is on or invited to – Profile
  settings' rows, the create sheet's "Host as", Event settings' "Hosted by".
  """
  def summaries(user) do
    user
    |> for_user()
    |> Enum.map(fn {t, m} ->
      count = Repo.aggregate(from(x in Member, where: x.team_id == ^t.id and x.state == "active"), :count)

      %{
        "id" => t.id,
        "name" => User.signature_name(t),
        "handle" => t.username,
        "logo" => logo(t),
        "role" => m.role,
        "state" => m.state,
        "organizers" => count
      }
      # An invitation waiting in Alerts says who asked, and when.
      |> then(fn row ->
        if m.state == "invited",
          do: Map.merge(row, %{"invited_by" => sender_name(m.invited_by_id), "invited_at" => DateTime.to_iso8601(m.inserted_at)}),
          else: row
      end)
    end)
  end

  @doc """
  One team, whole, for somebody on it: the card, the organizers (and who is
  still invited – their addresses to the owner only), and whether its page is
  on. nil for somebody not on it.
  """
  def detail(team_id, viewer_id) do
    with %User{} = t <- get(team_id),
         viewer_role when is_binary(viewer_role) <- role(team_id, viewer_id) || invited_role(team_id, viewer_id) do
      rows = Repo.all(from(m in Member, where: m.team_id == ^team_id, order_by: [asc: m.inserted_at]))
      users = rows |> Enum.map(& &1.user_id) |> Enum.filter(&is_integer/1) |> Accounts.get_users_map()
      owner? = viewer_role == "owner"

      people =
        Enum.flat_map(rows, fn m ->
          u = m.user_id && Map.get(users, m.user_id)

          cond do
            u ->
              [
                %{
                  "member_id" => m.id,
                  "user_id" => m.user_id,
                  "name" => User.signature_name(u),
                  "avatar" => u.profile_icon_url,
                  "role" => m.role,
                  "state" => m.state,
                  "you" => m.user_id == viewer_id
                }
              ]

            owner? and is_binary(m.email) ->
              [%{"member_id" => m.id, "user_id" => nil, "name" => m.email, "email" => m.email, "role" => m.role, "state" => m.state, "you" => false}]

            true ->
              []
          end
        end)

      handle = t.username && String.downcase(t.username)

      %{
        "id" => t.id,
        "name" => User.signature_name(t),
        "handle" => handle,
        "url" => Autogenesis.Addresses.page_url(handle),
        "logo" => logo(t),
        "brand" => Autogenesis.Brand.get(t),
        "role" => viewer_role,
        "state" => if(role(team_id, viewer_id), do: "active", else: "invited"),
        "people" => people,
        "events" => Repo.aggregate(from(b in Build, where: b.team_id == ^team_id), :count),
        "public_page" => Autogenesis.PublicPages.on?(t.id)
      }
    else
      _ -> nil
    end
  end

  defp invited_role(team_id, user_id) when is_integer(user_id) do
    Repo.one(from(m in Member, where: m.team_id == ^team_id and m.user_id == ^user_id and m.state == "invited", select: m.role))
  end

  defp invited_role(_, _), do: nil

  defp logo(%User{} = t) do
    b = Autogenesis.Brand.get(t)
    [b["logo"], b["logo_dark"], t.profile_icon_url] |> Enum.find(&(is_binary(&1) and &1 != ""))
  end

  # ── making and running a team ────────────────────────────────────────────

  @doc """
  A new team with `creator` as its owner. Its address is minted from its name
  (`Addresses.handle_for/1`), and can be changed. `{:ok, team}` |
  `{:error, words}`.
  """
  def create(%User{kind: "person"} = creator, name) do
    with {:ok, name} <- clean_name(name) do
      Repo.transaction(fn ->
        team =
          %User{}
          |> Ecto.Changeset.change(
            email: "team-#{Ecto.UUID.generate()}@#{@mail_domain}",
            kind: "team",
            signature_name: name
          )
          |> Repo.insert!()

        Repo.insert!(%Member{team_id: team.id, user_id: creator.id, role: "owner", state: "active", invited_by_id: creator.id})
        team
      end)
      |> case do
        {:ok, team} ->
          # The address, from the name – after the commit, through the one
          # minting path people's addresses take.
          Autogenesis.Addresses.handle_for(team.id)
          track("team_created", creator.id, team.id)
          {:ok, Repo.get!(User, team.id)}

        _ ->
          {:error, "Couldn't make the team just now – try again."}
      end
    end
  end

  def create(_, _), do: {:error, "Only a person can make a team."}

  @doc "The owner renames it."
  def rename(team_id, actor_id, name) do
    with :ok <- must_own(team_id, actor_id),
         {:ok, name} <- clean_name(name),
         {:ok, _} <- Accounts.update_profile(get(team_id), %{"signature_name" => name}) do
      track("team_renamed", actor_id, team_id)
      {:ok, get(team_id)}
    else
      {:error, %Ecto.Changeset{}} -> {:error, "That name can't be used."}
      other -> other
    end
  end

  @doc """
  The owner changes its address. Its old address keeps opening everything
  (the handle history people's addresses have).
  """
  def set_handle(team_id, actor_id, handle) when is_binary(handle) do
    with :ok <- must_own(team_id, actor_id) do
      h = handle |> String.trim() |> String.trim_leading("@")

      cond do
        not Accounts.username_available?(h, team_id) ->
          {:error, "That address is taken."}

        true ->
          case Accounts.update_profile(get(team_id), %{"username" => h}) do
            {:ok, _} ->
              # Its events' addresses hang off the handle.
              refresh_addresses(team_id)
              track("team_handle_set", actor_id, team_id)
              {:ok, get(team_id)}

            {:error, %Ecto.Changeset{} = cs} ->
              {:error, changeset_words(cs, "That address can't be used – letters, numbers and _ only.")}
          end
      end
    end
  end

  def set_handle(_, _, _), do: {:error, "Which address?"}

  @doc """
  The owner asks somebody to organize, by address. An account holding that
  address is asked in the app (push, or email without the app); an address
  with no account gets an email, and the invitation waits for the account
  made with it. `{:ok, member}` | `{:error, words}`.
  """
  def invite(team_id, actor_id, email) when is_binary(email) do
    email = email |> String.trim() |> String.downcase()

    with :ok <- must_own(team_id, actor_id),
         true <- (Autogenesis.DomainDoor.domain_of(email) != nil) || {:error, "That doesn't look like an email address."},
         true <- Autogenesis.SpamGuard.allow?({:team_invite, actor_id}, [{20, 3_600}, {60, 86_400}]) || {:error, "That's a lot of invitations – try again later."} do
      team = get(team_id)

      case Accounts.user_by_any_email(email) do
        %User{kind: "person"} = u ->
          cond do
            role(team_id, u.id) -> {:error, "#{User.signature_name(u)} is already on the team."}
            true -> invite_account(team, actor_id, u)
          end

        _ ->
          invite_address(team, actor_id, email)
      end
    end
  end

  def invite(_, _, _), do: {:error, "Which address?"}

  defp invite_account(team, actor_id, u) do
    row =
      case Repo.get_by(Member, team_id: team.id, user_id: u.id) do
        %Member{} = m -> m
        nil -> Repo.insert!(%Member{team_id: team.id, user_id: u.id, role: "organizer", state: "invited", invited_by_id: actor_id})
      end

    who = sender_name(actor_id)

    Task.start(fn ->
      Autogenesis.Notifications.reach_out(u.id, %{
        category: "app_activity",
        title: "Mimi",
        body: "#{who} asked you to organize events for #{User.signature_name(team)}.",
        subject: "#{who} asked you to organize events for #{User.signature_name(team)}",
        data: %{"kind" => "team_invite", "team_id" => to_string(team.id)},
        throttle: {:team_invite, u.id, team.id},
        from_user_id: actor_id
      })
    end)

    track("organizer_invited", actor_id, team.id, %{"has_account" => true})
    {:ok, row}
  end

  defp invite_address(team, actor_id, email) do
    row =
      case Repo.one(from(m in Member, where: m.team_id == ^team.id and is_nil(m.user_id) and fragment("lower(?)", m.email) == ^email)) do
        %Member{} = m -> m
        nil -> Repo.insert!(%Member{team_id: team.id, email: email, role: "organizer", state: "invited", invited_by_id: actor_id})
      end

    who = sender_name(actor_id)
    name = User.signature_name(team)
    base = Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")

    Task.start(fn ->
      Accounts.UserNotifier.deliver_notification(
        email,
        "#{who} asked you to organize events for #{name}",
        "#{who} uses Mimi to plan #{name}'s events and asked you to help run them. Make a Mimi account with this address and the invitation is waiting in Profile settings.",
        nil,
        button: {"Open Mimi", base}
      )
    end)

    track("organizer_invited", actor_id, team.id, %{"has_account" => false})
    {:ok, row}
  end

  @doc "Yes or no to an invitation. Yes seats them on every team event."
  def respond(team_id, %User{} = user, accept?) when is_boolean(accept?) do
    claim_invitations(user)

    case Repo.get_by(Member, team_id: team_id, user_id: user.id, state: "invited") do
      nil ->
        {:error, "That invitation isn't open any more."}

      m ->
        # What they did, kept in their own Alerts (owner, Sep 29 2026).
        from = sender_name(m.invited_by_id)

        if accept? and get(team_id) do
          {:ok, _} = m |> Ecto.Changeset.change(state: "active") |> Repo.update()
          seat_member(team_id, user.id)
          tell_team(team_id, user.id, "#{User.signature_name(user)} is organizing #{team_name(team_id)}'s events with you now.")
          track("organizer_joined", user.id, team_id)

          Autogenesis.Notifications.record_history(user.id, "You joined #{team_name(team_id)} – invited by #{from}.", %{
            "kind" => "team",
            "team_id" => to_string(team_id)
          })
        else
          Repo.delete(m)
          track("organizer_declined", user.id, team_id)

          Autogenesis.Notifications.record_history(user.id, "You said no to organizing events for #{team_name(team_id)} – asked by #{from}.", %{
            "kind" => "team_declined",
            "team_id" => to_string(team_id)
          })
        end

        :ok
    end
  end

  def respond(_, _, _), do: {:error, "That invitation isn't open any more."}

  @doc "The owner takes somebody off (or withdraws an invitation) by their row id."
  def remove(team_id, actor_id, member_id) when is_integer(member_id) do
    with :ok <- must_own(team_id, actor_id) do
      case Repo.get_by(Member, id: member_id, team_id: team_id) do
        %Member{role: "owner"} ->
          {:error, "Hand the team to someone else first."}

        %Member{} = m ->
          Repo.delete(m)
          if m.state == "active" and is_integer(m.user_id), do: step_down(team_id, m.user_id)
          track("organizer_removed", actor_id, team_id, %{"was" => m.state})
          :ok

        nil ->
          {:error, "They're not on the team any more."}
      end
    end
  end

  def remove(_, _, _), do: {:error, "Who?"}

  @doc "An organizer leaves. The owner hands the team on first."
  def leave(team_id, user_id) do
    case Repo.get_by(Member, team_id: team_id, user_id: user_id) do
      %Member{role: "owner"} ->
        {:error, "Hand the team to another organizer before you leave."}

      %Member{state: "active"} = m ->
        Repo.delete(m)
        step_down(team_id, user_id)
        track("organizer_left", user_id, team_id)
        :ok

      %Member{} = m ->
        Repo.delete(m)
        :ok

      nil ->
        {:error, "You're not on this team."}
    end
  end

  @doc "The owner makes an organizer the owner; they stay on as an organizer."
  def hand_over(team_id, actor_id, to_user_id) when is_integer(to_user_id) do
    with :ok <- must_own(team_id, actor_id),
         %Member{state: "active", role: "organizer"} = to <- Repo.get_by(Member, team_id: team_id, user_id: to_user_id) || {:error, "Only an organizer can take it on."} do
      Repo.transaction(fn ->
        from(m in Member, where: m.team_id == ^team_id and m.user_id == ^actor_id) |> Repo.update_all(set: [role: "organizer"])
        to |> Ecto.Changeset.change(role: "owner") |> Repo.update!()
      end)

      tell_team(team_id, actor_id, "#{sender_name(to_user_id)} runs #{team_name(team_id)} now.")
      track("team_handed_over", actor_id, team_id)
      :ok
    else
      {:error, _} = e -> e
      _ -> {:error, "Only an organizer can take it on."}
    end
  end

  def hand_over(_, _, _), do: {:error, "Who?"}

  @doc """
  The owner deletes it: its events go back to their owners, the seats go, the
  followers go, and the address is retired – reserved, still opening the
  events sent under it – rather than freed.
  """
  def delete(team_id, actor_id) do
    with :ok <- must_own(team_id, actor_id) do
      builds = Repo.all(from(b in Build, where: b.team_id == ^team_id))
      Enum.each(builds, fn b -> set_team!(b, nil) end)

      Repo.delete_all(from(m in Member, where: m.team_id == ^team_id))
      Repo.delete_all(from(a in Autogenesis.HostAudience, where: a.host_id == ^team_id))

      Repo.get!(User, team_id)
      |> Ecto.Changeset.change(retired_at: DateTime.utc_now() |> DateTime.truncate(:second))
      |> Repo.update!()

      Autogenesis.PublicPages.update(team_id, %{"enabled" => false}, "settings")
      track("team_deleted", actor_id, team_id, %{"events" => length(builds)})
      :ok
    end
  end

  @doc """
  An account is being deleted (inside its transaction, before the row goes):
  every team it OWNS passes to its longest-standing organizer, or is retired
  when nobody else runs it. Its organizer rows go with the account.
  """
  def account_removed(user_id) when is_integer(user_id) do
    from(m in Member, where: m.user_id == ^user_id and m.role == "owner" and m.state == "active", select: m.team_id)
    |> Repo.all()
    |> Enum.each(fn team_id ->
      next =
        Repo.one(
          from(m in Member,
            where: m.team_id == ^team_id and m.state == "active" and m.user_id != ^user_id and not is_nil(m.user_id),
            order_by: [asc: m.inserted_at],
            limit: 1
          )
        )

      case next do
        %Member{} = m ->
          m |> Ecto.Changeset.change(role: "owner") |> Repo.update!()

        nil ->
          from(b in Build, where: b.team_id == ^team_id) |> Repo.update_all(set: [team_id: nil, address: nil])
          Repo.delete_all(from(a in Autogenesis.HostAudience, where: a.host_id == ^team_id))
          from(u in User, where: u.id == ^team_id) |> Repo.update_all(set: [retired_at: DateTime.utc_now() |> DateTime.truncate(:second)])
      end
    end)
  end

  def account_removed(_), do: :ok

  # ── events ───────────────────────────────────────────────────────────────

  @doc """
  Who hosts this event: a team the ACTOR organizes for, or nil for its owner.
  Only the event's owner decides (it is their event), and only onto a team
  they are on. The address moves under the team's handle; the old one keeps
  opening it. `{:ok, build}` | `{:error, words}`.
  """
  def set_event_team(%Build{} = build, actor_id, team_id) do
    cond do
      build.owner_id != actor_id ->
        {:error, "Only the event's owner can change who hosts it."}

      build.team_id == team_id ->
        {:ok, build}

      is_integer(team_id) and not organizer?(team_id, actor_id) ->
        {:error, "You're not an organizer of that team."}

      true ->
        {:ok, fresh} = set_team!(build, team_id)
        track("event_hosted_as", actor_id, team_id || build.team_id, %{"door" => "move", "to" => if(team_id, do: "team", else: "person")})
        {:ok, fresh}
    end
  end

  @doc """
  A creation door's one call: a new event starts as the team's when its maker
  asked and is on the team. Before the look and the place are worn, so those
  come from the team.
  """
  def declare_on_create(build_id, user_id, team_id) when is_integer(build_id) and is_integer(team_id) do
    with true <- organizer?(team_id, user_id),
         %Build{} = build <- Sandbox.get_build(build_id) do
      set_team!(build, team_id)
      track("event_hosted_as", user_id, team_id, %{"door" => "create", "to" => "team"})
      :ok
    else
      _ -> :none
    end
  rescue
    e ->
      Logger.warning("Teams.declare_on_create failed for #{build_id}: #{Exception.message(e)}")
      :none
  end

  def declare_on_create(_, _, _), do: :none

  # The one write: the column, the seats, and the address under the new host.
  defp set_team!(%Build{} = build, team_id) do
    old = build.team_id

    {1, _} =
      from(b in Build, where: b.id == ^build.id)
      |> Repo.update_all(set: [team_id: team_id, address: nil, updated_at: DateTime.utc_now() |> DateTime.truncate(:second)])

    fresh = Sandbox.get_build!(build.id)
    if is_integer(old), do: unseat_event(fresh, old)
    if is_integer(team_id), do: seat_event(fresh, team_id)
    safely(fn -> Autogenesis.Addresses.event_path(fresh) end)
    safely(fn -> AutogenesisWeb.BuildChannel.Components.broadcast_build(fresh.id, {:details_changed, fresh}) end)
    {:ok, Sandbox.get_build!(build.id)}
  end

  # ── seats ────────────────────────────────────────────────────────────────

  defp seat_event(%Build{} = build, team_id) do
    team_id |> organizer_ids() |> Enum.each(&seat(build, &1))
  end

  defp unseat_event(%Build{} = build, team_id) do
    team_id |> organizer_ids() |> Enum.each(&unseat(build, &1))
  end

  # A new organizer on every event the team hosts.
  defp seat_member(team_id, user_id) do
    from(b in Build, where: b.team_id == ^team_id) |> Repo.all() |> Enum.each(&seat(&1, user_id))
  end

  # Somebody off the team: off its events' co-host seats, and the team events
  # they OWN pass to the team's owner – they stay on those as a guest.
  defp step_down(team_id, user_id) do
    builds = Repo.all(from(b in Build, where: b.team_id == ^team_id))
    Enum.each(builds, &unseat(&1, user_id))

    new_owner = owner_id(team_id)

    builds
    |> Enum.filter(&(&1.owner_id == user_id))
    |> Enum.each(fn b ->
      if is_integer(new_owner) and new_owner != user_id do
        safely(fn -> Autogenesis.HostOffers.hand_to(b, new_owner, "guest", "team") end)
      end
    end)
  end

  defp seat(%Build{owner_id: owner}, owner), do: :ok

  defp seat(%Build{} = build, user_id) when is_integer(user_id) do
    naive = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    case Repo.get_by(Collaborator, build_id: build.id, user_id: user_id) do
      # Already a co-host by hand: theirs, and leaving the team won't touch it.
      %Collaborator{cohost: true} ->
        :ok

      %Collaborator{} = c ->
        c |> Ecto.Changeset.change(cohost: true, team_seat: true) |> Repo.update()
        seated(build, user_id)

      nil ->
        Repo.insert(
          %Collaborator{build_id: build.id, user_id: user_id, cohost: true, team_seat: true, source: "team", inserted_at: naive, updated_at: naive},
          on_conflict: :nothing
        )

        seated(build, user_id)
    end
  end

  defp seat(_, _), do: :ok

  defp unseat(%Build{} = build, user_id) do
    case Repo.get_by(Collaborator, build_id: build.id, user_id: user_id) do
      %Collaborator{team_seat: true, source: "team"} = c ->
        Repo.delete(c)
        unseated(build, user_id)

      # A guest the team made a co-host goes back to being a guest.
      %Collaborator{team_seat: true} = c ->
        c |> Ecto.Changeset.change(cohost: false, team_seat: false) |> Repo.update()
        unseated(build, user_id)

      _ ->
        :ok
    end
  end

  defp seated(build, user_id) do
    safely(fn -> Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", :host_chat_team) end)
    safely(fn -> Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{user_id}", {:build_joined, build}) end)
  end

  defp unseated(build, user_id) do
    safely(fn -> Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", :host_chat_team) end)
    safely(fn -> Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{user_id}", {:rail_changed, build}) end)
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  @doc """
  The account a host-scoped write acts on: the team, when `team_id` names one
  the actor may act for at `level` (`:organizer` – look, places, public page –
  or `:owner`), else the actor themselves when `team_id` is nil.
  `{:ok, id}` | `{:error, words}`.
  """
  def acting_as(actor_id, nil, _level), do: {:ok, actor_id}

  def acting_as(actor_id, team_id, level) do
    team_id = to_int(team_id)

    cond do
      not is_integer(team_id) -> {:error, "Which team?"}
      level == :owner and owner?(team_id, actor_id) -> {:ok, team_id}
      level == :organizer and organizer?(team_id, actor_id) -> {:ok, team_id}
      true -> {:error, "You're not an organizer of that team."}
    end
  end

  defp must_own(team_id, actor_id) do
    cond do
      is_nil(get(team_id)) -> {:error, "That team isn't here any more."}
      owner?(team_id, actor_id) -> :ok
      true -> {:error, "Only the team's owner can do that."}
    end
  end

  defp clean_name(name) when is_binary(name) do
    case name |> String.trim() |> String.replace(~r/\s+/, " ") do
      "" -> {:error, "Give the team a name."}
      n -> {:ok, String.slice(n, 0, @name_max)}
    end
  end

  defp clean_name(_), do: {:error, "Give the team a name."}

  defp refresh_addresses(team_id) do
    from(b in Build, where: b.team_id == ^team_id)
    |> Repo.all()
    |> Enum.each(fn b -> safely(fn -> Autogenesis.Addresses.event_path(b) end) end)
  end

  defp tell_team(team_id, except_id, line) do
    team_id
    |> organizer_ids()
    |> Enum.reject(&(&1 == except_id))
    |> Enum.each(fn uid ->
      safely(fn ->
        Autogenesis.Notifications.reach_out(uid, %{
          category: "app_activity",
          title: "Mimi",
          body: line,
          data: %{"kind" => "team", "team_id" => to_string(team_id)},
          throttle: {:team_news, uid, team_id}
        })
      end)
    end)
  end

  defp team_name(team_id) do
    case get(team_id) do
      %User{} = t -> User.signature_name(t)
      _ -> "the team"
    end
  end

  defp sender_name(user_id) do
    case user_id && Repo.get(User, user_id) do
      %User{} = u -> User.signature_name(u)
      _ -> "Someone"
    end
  end

  defp changeset_words(%Ecto.Changeset{errors: [{_f, {msg, _}} | _]}, _fallback) when is_binary(msg), do: "That address " <> msg <> "."
  defp changeset_words(_, fallback), do: fallback

  defp to_int(v) when is_integer(v), do: v

  defp to_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_int(_), do: nil

  defp safely(fun) do
    fun.()
  rescue
    e -> Logger.warning("Teams: #{Exception.message(e)}")
  end

  defp track(event, user_id, team_id, props \\ %{}) do
    Autogenesis.Funnel.track(event, %{user_id: user_id, props: Map.put(props, "team_id", team_id)})
  rescue
    _ -> :ok
  end
end
