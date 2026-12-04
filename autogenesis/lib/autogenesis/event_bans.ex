defmodule Autogenesis.EventBans do
  @moduledoc """
  NOT ALLOWED BACK IN — the host's ban from ONE event (owner, Sep 16 2026).

  "Remove" tidies a list: the person comes off the roster and can be invited
  again tomorrow. A ban is removal plus a door that stays shut: the link, the
  public page, the slug, an invite, a join request, a claim code and a page
  they still have open all refuse them, until a host lets them back in.

  This module holds the FACT and answers the question. The act of taking
  somebody off (roster, RSVP, invites, open sockets) lives with the channel
  that does it, `AutogenesisWeb.BuildChannel.Members`, because remove and ban
  share it.

  ## Who a row names

    * An ACCOUNT, by `user_id`. The account's address rides along so an email
      invite to it is refused too.
    * A GUEST, by the device `guest_token` they were using AND the email they
      gave, when they gave one.

  THE GUEST HALF IS BEST EFFORT, and nothing should promise more. A token
  identifies a device, not a person (the trust note in `Participants`): a
  guest who clears their browser gets a fresh token, and one who never gave an
  email, or gives a different one, is a stranger again. The address is the
  only durable handle the platform holds on somebody with no account, so it is
  checked everywhere an address enters (naming yourself, an email invite, a
  claim code's invitation) — and that is as far as it goes.

  ## What a ban never does

  Tell the person. Every refusal reads `refusal/0`, the same calm line a plain
  removal shows, so nobody learns which of the two happened to them. And it
  does not delete the past: their chat messages and photos stay (hosts have
  their own tools for those), and on an event that already happened
  `Memberships.release/3` still keeps the fact that they were there.

  The owner can never be banned; `AutogenesisWeb.BuildChannel.Members` refuses
  before a row is written.
  """

  import Ecto.Query, warn: false

  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.EventBan

  @refusal "You're no longer on this event."

  @doc "The one line anybody who was taken off an event is ever shown."
  def refusal, do: @refusal

  @doc """
  Ban `subject` from `build`. `subject` is an account id (integer) or a guest
  token (binary). `opts`: `:email` and `:name` (a guest's contact and the name
  they gave — the channel reads them off the participant row before removing
  it), `:banned_by` (an account id or nil).

  Idempotent: banning somebody already banned returns the existing row, with
  a newly learned email filled in.
  """
  def ban(build_id, subject, opts \\ [])

  def ban(build_id, user_id, opts) when is_integer(build_id) and is_integer(user_id) do
    user = Autogenesis.Accounts.get_user(user_id)

    attrs = %{
      build_id: build_id,
      user_id: user_id,
      email: Keyword.get(opts, :email) || (user && user.email),
      name: Keyword.get(opts, :name) || (user && Autogenesis.Accounts.User.signature_name(user)),
      banned_by: banner(opts)
    }

    upsert(Repo.get_by(EventBan, build_id: build_id, user_id: user_id), attrs)
  end

  def ban(build_id, token, opts) when is_integer(build_id) and is_binary(token) and token != "" do
    attrs = %{
      build_id: build_id,
      guest_token: token,
      email: Keyword.get(opts, :email),
      name: Keyword.get(opts, :name),
      banned_by: banner(opts)
    }

    upsert(Repo.get_by(EventBan, build_id: build_id, guest_token: token), attrs)
  end

  def ban(_build_id, _subject, _opts), do: {:error, :invalid}

  defp banner(opts) do
    case Keyword.get(opts, :banned_by) do
      id when is_integer(id) -> id
      _ -> nil
    end
  end

  defp upsert(nil, attrs), do: %EventBan{} |> EventBan.changeset(attrs) |> Repo.insert()

  defp upsert(%EventBan{} = existing, attrs) do
    # Only fill what the row did not know; never forget an address.
    fill =
      attrs
      |> Map.take([:email, :name])
      |> Enum.reject(fn {k, v} -> is_nil(v) or not is_nil(Map.get(existing, k)) end)
      |> Map.new()

    if fill == %{}, do: {:ok, existing}, else: existing |> EventBan.changeset(fill) |> Repo.update()
  end

  @doc """
  Let them back in. `ban_id` is the row id the host's list carries, scoped to
  the build so an id from another event cannot be lifted from here.
  """
  def unban(build_id, ban_id) when is_integer(build_id) and is_integer(ban_id) do
    case Repo.get_by(EventBan, id: ban_id, build_id: build_id) do
      nil -> {:error, :not_found}
      %EventBan{} = ban -> Repo.delete(ban)
    end
  end

  def unban(build_id, ban_id) when is_integer(build_id) and is_binary(ban_id) do
    case Integer.parse(ban_id) do
      {id, ""} -> unban(build_id, id)
      _ -> {:error, :not_found}
    end
  end

  def unban(_, _), do: {:error, :not_found}

  @doc """
  Is this subject banned from the event?

    * an integer — an account, by id
    * a binary — a guest token; also matched by the address on that token's
      participant row, when it still has one
    * `{:guest, token, email}` — a guest, by token OR address (either may be nil)
    * `{:email, email}` — an address alone (an email invite, naming yourself)

  AND THE PERSON THE EVENT IS A SURPRISE FOR (WALKS-37-40-PLAN §5,
  `Autogenesis.Surprise`): kept off at every door a ban keeps somebody off,
  by the same subjects – it is the same question, "may this person be on
  this event?". They are never on the "Not allowed back" list; the surprise
  is its own row.
  """
  def banned?(build_id, subject),
    do: listed?(build_id, subject) or Autogenesis.Surprise.kept_off?(build_id, subject)

  # A ban row names them.
  defp listed?(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    Repo.exists?(from b in EventBan, where: b.build_id == ^build_id and b.user_id == ^user_id)
  end

  defp listed?(build_id, token) when is_integer(build_id) and is_binary(token) and token != "" do
    email =
      case Autogenesis.Participants.get(build_id, token) do
        %{email: e} -> e
        _ -> nil
      end

    listed?(build_id, {:guest, token, email})
  end

  defp listed?(build_id, {:guest, token, email}) when is_integer(build_id) do
    token = if is_binary(token) and token != "", do: token
    email = EventBan.normalize_email(email)

    cond do
      is_nil(token) and is_nil(email) ->
        false

      is_nil(email) ->
        Repo.exists?(from b in EventBan, where: b.build_id == ^build_id and b.guest_token == ^token)

      is_nil(token) ->
        Repo.exists?(from b in EventBan, where: b.build_id == ^build_id and b.email == ^email)

      true ->
        Repo.exists?(
          from b in EventBan,
            where: b.build_id == ^build_id and (b.guest_token == ^token or b.email == ^email)
        )
    end
  end

  defp listed?(build_id, {:email, email}) when is_integer(build_id),
    do: listed?(build_id, {:guest, nil, email})

  defp listed?(_build_id, _subject), do: false

  @doc """
  The host's "Not allowed back" list, newest first:
  `%{"id", "name", "kind" ("account" | "participant"), "user_id"}`.

  An account shows the name it has now; a guest shows the name they gave,
  snapshotted at the ban because their participant row went with it. The
  address is NOT on the row — the host's own roster already showed it to
  them, and this list has no reason to become a second place it lives.
  """
  def list(build_id) when is_integer(build_id) do
    rows =
      Repo.all(from b in EventBan, where: b.build_id == ^build_id, order_by: [desc: b.id])

    Enum.map(rows, fn b ->
      live_name =
        case b.user_id do
          uid when is_integer(uid) ->
            case Autogenesis.Accounts.get_user(uid) do
              %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
              _ -> nil
            end

          _ ->
            nil
        end

      %{
        "id" => b.id,
        "name" => live_name || b.name || "Someone",
        "kind" => if(is_integer(b.user_id), do: "account", else: "participant"),
        "user_id" => if(is_integer(b.user_id), do: to_string(b.user_id), else: nil)
      }
    end)
  rescue
    _ -> []
  end

  def list(_), do: []

  @doc """
  Settle any join request this account still has waiting on the event, the
  way a decline settles one: silently. The requester is told nothing, and the
  host's alert stops offering an Approve that would open the door again.
  """
  def drop_join_requests(build_id, user_id) when is_integer(build_id) and is_integer(user_id),
    do: Autogenesis.Notifications.settle_join_requests(build_id, user_id, "declined")

  def drop_join_requests(_, _), do: :ok
end
