defmodule AutogenesisWeb.BuildChannel.Audience do
  @moduledoc """
  UX-AUDIT-6 H1 – a host's people across their events, in the event.

  Helpers for the `past_guests`, `invite_past_guests`, `invite_followers`,
  `host_follow` and `set_host_follow` handlers, which stay in
  `AutogenesisWeb.BuildChannel` in clause order (CLEANUP-PLAN, section 7).

  THE OWNER'S, NOT A CO-HOST'S. The people from the host's OTHER events are
  the owner's list: a co-host of this one event was never shown who came to
  the owner's others, and Invite must not become the way they are. Following
  is anybody's who is on the event with an address.
  """

  alias Autogenesis.{HostAudience, Invites, Sandbox}
  alias AutogenesisWeb.BuildChannel.Writes

  @max 500

  @doc "Invite's two sources, counted, for the owner."
  def sources(socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if Writes.owner?(user_id, build) do
      events = HostAudience.past_guests(Autogenesis.Teams.host_id(build), build.id)

      Autogenesis.Funnel.track("past_guests_opened", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"events" => length(events), "people" => events |> Enum.flat_map(& &1["people"]) |> Enum.uniq_by(& &1["email"]) |> length()}
      })

      {:ok, %{"events" => events, "followers" => HostAudience.follower_count(Autogenesis.Teams.host_id(build))}}
    else
      {:error, %{code: "forbidden", message: "Only the host who made this event can invite from their other events."}}
    end
  end

  @doc """
  Invite people the owner picked from their other events. Only addresses the
  source actually lists are sent – the client names people, it does not get
  to add strangers through this door (`invite_contacts` is that door, with
  its own caps).
  """
  def invite_past(socket, emails) when is_list(emails) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if Writes.owner?(user_id, build) do
      listed =
        build
        |> Autogenesis.Teams.host_id()
        |> HostAudience.past_guests(build.id)
        |> Enum.flat_map(& &1["people"])
        |> Map.new(&{&1["email"], &1["name"]})

      picked = emails |> Enum.take(@max) |> Enum.map(&HostAudience.normalize/1) |> Enum.uniq()
      contacts = for e <- picked, Map.has_key?(listed, e), do: %{email: e, name: listed[e]}

      deliver(build, user_id, contacts, "past_guests", length(picked))
    else
      {:error, %{code: "forbidden", message: "Only the host who made this event can invite from their other events."}}
    end
  end

  def invite_past(_socket, _), do: {:error, %{code: "bad_request", message: "Pick who to invite."}}

  @doc "Invite everybody who follows the owner."
  def invite_followers(socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if Writes.owner?(user_id, build) do
      contacts = HostAudience.follower_contacts(Autogenesis.Teams.host_id(build))
      deliver(build, user_id, contacts, "followers", length(contacts))
    else
      {:error, %{code: "forbidden", message: "Only the host who made this event can invite the people who follow them."}}
    end
  end

  defp deliver(build, user_id, contacts, door, asked) do
    case Invites.send_many(build, user_id, contacts) do
      {:ok, result} ->
        Autogenesis.Funnel.track("past_guests_invited", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"door" => door, "asked" => asked, "sent" => result.sent, "queued" => result.queued, "already" => result.already}
        })

        {:ok,
         %{
           "sent" => result.sent,
           "skipped" => result.skipped,
           "invalid" => result.invalid,
           "over_cap" => result.over_cap,
           "cap" => Invites.import_cap(),
           "queued" => result.queued,
           "already" => result.already,
           "not_ours" => Map.get(result, :not_ours, 0),
           "daily_limit" => result.daily_limit,
           "rate" => Invites.send_rate(),
           "found" => length(contacts)
         }}

      {:error, msg} ->
        {:error, %{code: "invalid", message: to_string(msg)}}
    end
  end

  # ── the viewer's side: "Hear about <host>'s next events" ──────────────────

  @doc """
  Whether this viewer follows the event's host, and whether they could:
  `%{"available", "following", "host"}`. Not available to a host, or to
  somebody the event has no address for.
  """
  def follow_state(socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    case viewer_email(socket, build) do
      nil ->
        %{"available" => false, "following" => false, "host" => HostAudience.host_name(Autogenesis.Teams.host_id(build))}

      email ->
        following? = HostAudience.following?(Autogenesis.Teams.host_id(build), email)

        %{
          "available" => true,
          "following" => following?,
          # Asked from an address the guest typed themselves: waiting on the
          # confirmation email.
          "pending" => not following? and HostAudience.pending?(Autogenesis.Teams.host_id(build), email),
          "host" => HostAudience.host_name(Autogenesis.Teams.host_id(build))
        }
    end
  end

  @doc "Follow or stop following the event's host, as this viewer."
  def set_follow(socket, on?, door) when is_boolean(on?) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    door = if door in HostAudience.doors(), do: door, else: "event"

    case viewer_email(socket, build) do
      nil ->
        {:error, %{code: "no_email", message: "Add your email on the event first, so there's somewhere to tell you."}}

      email ->
        opts = [user_id: socket.assigns[:user_id], source_build_id: build.id, door: door, name: viewer_name(socket, build)]

        # An account's address is its own. A link guest's is one they TYPED,
        # never checked – so, like the public page's form, it follows only
        # once its owner confirms from the email (and only that lifts a stop).
        result =
          cond do
            not on? -> HostAudience.unfollow(Autogenesis.Teams.host_id(build), email)
            self_typed?(socket, build) ->
              HostAudience.request_follow(Autogenesis.Teams.host_id(build), email, opts)
              {:ok, :pending}

            true ->
              HostAudience.follow(Autogenesis.Teams.host_id(build), email, opts)
          end

        case result do
          {:ok, done} ->
            Autogenesis.Funnel.track(if(on?, do: "host_followed", else: "host_unfollowed"), %{
              user_id: socket.assigns[:user_id],
              build_id: build.id,
              props: %{"door" => door, "confirmed" => done != :pending, "subject" => if(socket.assigns[:user_id], do: "account", else: "guest")}
            })

            {:ok, follow_state(socket)}

          _ ->
            {:error, %{code: "failed", message: "Couldn't do that – try again."}}
        end
    end
  end

  def set_follow(_socket, _on, _door), do: {:error, %{code: "bad_request", message: "on is required"}}

  # The address this event already holds for the viewer: an account's own, or
  # the one a link guest gave. Never a host's – a host does not follow
  # themselves.
  defp viewer_email(socket, build) do
    user_id = socket.assigns[:user_id]

    cond do
      is_integer(user_id) and Writes.host?(user_id, build) ->
        nil

      is_integer(user_id) ->
        case Autogenesis.Accounts.get_user(user_id) do
          %{email: e} when is_binary(e) and e != "" -> e
          _ -> nil
        end

      is_binary(socket.assigns[:guest_id]) ->
        case Autogenesis.Participants.get(build.id, socket.assigns[:guest_id]) do
          %{email: e} when is_binary(e) and e != "" -> e
          _ -> nil
        end

      true ->
        nil
    end
  end

  # A guest record whose address nobody has shown belongs to them: typed by
  # the guest (link, kept link guests), by whoever brought them, or at the
  # door. Only an invitation the host sent TO that address is taken as its
  # owner – everyone else confirms from the email, which is one tap.
  defp self_typed?(socket, build) do
    is_nil(socket.assigns[:user_id]) and
      not match?(%{source: "invite"}, Autogenesis.Participants.get(build.id, socket.assigns[:guest_id]))
  rescue
    _ -> true
  end

  defp viewer_name(socket, build) do
    case socket.assigns[:guest_id] do
      token when is_binary(token) ->
        case Autogenesis.Participants.get(build.id, token) do
          %{name: n} -> n
          _ -> nil
        end

      _ ->
        case Autogenesis.Accounts.get_user(socket.assigns[:user_id]) do
          %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
          _ -> nil
        end
    end
  rescue
    _ -> nil
  end
end
