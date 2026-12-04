defmodule Autogenesis.Addresses do
  @moduledoc """
  WHERE AN EVENT LIVES (ADDRESS-PLAN, Sep 2026).

  Every event has one address people are handed:

    * the CUSTOM ADDRESS, `<slug>.mimi.example`, when the host claimed one —
      an option on any rung, never a rung of its own; else
    * the HANDLE PATH, `mimi.example/<handle>/<event>` — the host's username
      and a path that follows the event's title.

  Neither is a secret and neither is a permission: "who can get in" is the
  visibility rung, read at the join. What an address IS is a way to the
  event's share token, which the join still checks — so every address works,
  and nobody can reach events by walking ids.

  LINKS NEVER ROT. A handle or a title can change after the link went out in a
  group chat, so both keep their history: `user_handles` holds every handle a
  person has had (and nobody else may take one), `event_addresses` every path
  an event has had under its host. Resolution reads the history, so an old
  link opens the same event.

  A host with no username gets one here, the first time one of their events
  needs an address, rather than being stopped to pick one. They can change it;
  the minted one keeps working.
  """

  import Ecto.Query, warn: false
  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.Accounts
  alias Autogenesis.Accounts.User
  alias Autogenesis.Sandbox.Build

  # Titles a build carries before it has a real one. An address minted from
  # these would be a path nobody chose, held forever in the history.
  @placeholder_paths ~w(building untitled untitled-app untitled-event fork-of-untitled-app)

  @max_path 48

  # ── URLs ─────────────────────────────────────────────────────────────────

  @doc """
  The address to hand people for `build` ("" when it has none — the hidden,
  owner-only rung). `handle` may be passed when the caller already knows the
  owner's (a list of one host's events), saving the lookup.
  """
  def url_for(build, handle \\ nil)

  def url_for(%{visibility: "hidden"}, _handle), do: ""

  def url_for(%{slug: slug}, _handle) when is_binary(slug) and slug != "",
    do: custom_url(slug)

  def url_for(%{id: id, owner_id: owner_id} = build, handle)
      when is_integer(id) and is_integer(owner_id) do
    # TEAMS-PLAN §2: under the HOST's handle – the team's, for a team event.
    with h when is_binary(h) <- handle || handle_for(Autogenesis.Teams.host_id(build) || owner_id),
         p when is_binary(p) <- event_path(build) do
      path_url(h, p)
    else
      _ -> token_url(build)
    end
  rescue
    e ->
      Logger.warning("address for build #{inspect(Map.get(build, :id))} failed: #{inspect(e)}")
      token_url(build)
  end

  def url_for(build, _handle), do: token_url(build)

  @doc "https://mimi.example/<handle>/<path>"
  def path_url(handle, path), do: web_base() <> "/" <> handle <> "/" <> path

  @doc "https://<slug>.mimi.example, off the configured web base."
  def custom_url(slug) when is_binary(slug) and slug != "" do
    case URI.parse(web_base()) do
      %URI{scheme: scheme, host: host, port: port} when is_binary(scheme) and is_binary(host) ->
        if port in [nil, 80, 443],
          do: "#{scheme}://#{slug}.#{host}",
          else: "#{scheme}://#{slug}.#{host}:#{port}"

      _ ->
        ""
    end
  end

  def custom_url(_), do: ""

  # The address of last resort: an event whose title is still a placeholder,
  # or a row loaded without its owner. It opens exactly like the others.
  # The /e/ PATH, not the old /#/e/ hash route: nothing after a `#` reaches a
  # server, so a hash link could never get the event's own head from the edge
  # (EVENT-PAGE-PLAN §1). The app reads either form.
  defp token_url(%{share_token: t}) when is_binary(t) and t != "",
    do: web_base() <> "/e/" <> t

  defp token_url(_), do: ""

  # ── the handle ───────────────────────────────────────────────────────────

  @doc """
  The owner's handle as it appears in an address (lowercased), minting a
  username for a host who has none. nil only when the account is gone.
  """
  def handle_for(user_id) when is_integer(user_id) do
    case Repo.one(from(u in User, where: u.id == ^user_id, select: u.username)) do
      u when is_binary(u) and u != "" -> String.downcase(u)
      _ -> mint_handle(user_id)
    end
  end

  def handle_for(_), do: nil

  defp mint_handle(user_id) do
    with %User{} = user <- Accounts.get_user(user_id) do
      # Read BEFORE setting: the set records the new handle in this history,
      # and `reused` asked afterwards would always say yes.
      previous = previous_handles(user_id)
      candidates = previous ++ minted_candidates(user)

      Enum.find_value(candidates, fn candidate ->
        if Accounts.username_available?(candidate, user_id) do
          case Accounts.set_username(user, candidate) do
            {:ok, _} ->
              Autogenesis.Funnel.track("handle_minted", %{
                user_id: user_id,
                props: %{"reused" => candidate in previous}
              })

              String.downcase(candidate)

            _ ->
              nil
          end
        end
      end)
    else
      _ -> nil
    end
  end

  # A person who cleared their username gets their last one back, so the
  # links already sent under it stay the address.
  defp previous_handles(user_id) do
    from(h in "user_handles",
      where: h.user_id == ^user_id,
      order_by: [desc: h.inserted_at, desc: h.id],
      select: h.handle
    )
    |> Repo.all()
  end

  # From the name the person signs with (never the email: the address is
  # handed to strangers), else "host"; then with digits until one is free.
  defp minted_candidates(%User{} = user) do
    base =
      user
      |> Map.get(:signature_name)
      |> to_string()
      |> ascii_fold()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "_")
      |> String.trim("_")
      |> String.slice(0, 20)
      |> String.trim("_")

    base = if String.length(base) < 3, do: "host", else: base

    # Short numbers first – "host42" reads better than "host804211937". Then
    # long ones: "host" plus four digits is only ten thousand names, and a
    # platform with enough people who sign with nothing fills it, at which
    # point every candidate is taken and the address falls back to the token
    # link. Nine digits never runs out. (Found by the address tests, whose
    # database keeps its rows between runs and had filled it.) A base of at
    # most 20 characters plus nine digits stays inside the 30 a username may be.
    [base] ++
      for(_ <- 1..8, do: base <> Integer.to_string(Enum.random(10..9999))) ++
      for(_ <- 1..4, do: base <> Integer.to_string(Enum.random(100_000_000..999_999_999)))
  end

  # ── the event path ───────────────────────────────────────────────────────

  @doc """
  The event's current path under its host, bringing it in line with the
  title first when the title moved. nil while the title is a placeholder.
  """
  def event_path(%{id: id, owner_id: owner_id} = build)
      when is_integer(id) and is_integer(owner_id) do
    current = Map.get(build, :address)
    # TEAMS-PLAN §2: a team event's paths are held under the team, like its
    # handle; moving it re-mints (the old row stays, so old links open it).
    owner_id = Autogenesis.Teams.host_id(build) || owner_id

    case path_base(Map.get(build, :title)) do
      nil -> current
      base -> if fresh?(current, base, id, owner_id), do: current, else: sync_path(id, owner_id, base)
    end
  end

  def event_path(_), do: nil

  @doc "The path a title reads as: `Sam's 40th!` -> `sams-40th`. nil for a placeholder."
  def path_base(title) when is_binary(title) do
    s =
      title
      |> String.replace("'", "")
      |> String.replace("’", "")
      |> ascii_fold()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, @max_path)
      |> String.trim("-")

    cond do
      s in @placeholder_paths -> nil
      String.trim(title) == "" -> nil
      # A title in a script with no Latin letters still names a real event.
      s == "" -> "event"
      true -> s
    end
  end

  def path_base(_), do: nil

  # A suffixed path (`bbq-2`) is this title's only if it is still the one the
  # title would be given: a title that was "BBQ 2024" and is now "BBQ" holds
  # `bbq-2024`, which reads like a suffix of `bbq` and is not its path. The
  # query runs only for a suffixed path; the plain case is free.
  defp fresh?(current, base, _id, _owner_id) when current == base, do: true

  defp fresh?(current, base, id, owner_id) when is_binary(current) do
    Regex.match?(~r/\A#{Regex.escape(base)}-\d+\z/, current) and
      pick_path(held_paths(owner_id, base), base, id) == current
  end

  defp fresh?(_, _, _, _), do: false

  defp held_paths(owner_id, base) do
    from(a in "event_addresses",
      where: a.owner_id == ^owner_id and (a.path == ^base or like(a.path, ^"#{base}-%")),
      select: {a.path, a.build_id}
    )
    |> Repo.all()
    |> Map.new()
  end

  # The first of base, base-2, base-3 … that is free or already this event's.
  defp pick_path(held, base, build_id) do
    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> base
      n -> "#{base}-#{n}"
    end)
    |> Enum.find(fn p -> Map.get(held, p) in [nil, build_id] end)
  end

  # Rows are never deleted, so a path once handed out keeps its event.
  defp sync_path(build_id, owner_id, base) do
    held = held_paths(owner_id, base)
    path = pick_path(held, base, build_id)

    if Map.get(held, path) == nil do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Repo.insert_all(
        "event_addresses",
        [%{owner_id: owner_id, path: path, build_id: build_id, inserted_at: now}],
        on_conflict: :nothing
      )
    end

    # A concurrent writer may have taken it between the read and the insert.
    case Repo.one(
           from(a in "event_addresses",
             where: a.owner_id == ^owner_id and a.path == ^path,
             select: a.build_id
           )
         ) do
      ^build_id ->
        from(b in Build, where: b.id == ^build_id) |> Repo.update_all(set: [address: path])
        path

      _ ->
        sync_path(build_id, owner_id, base)
    end
  end

  # ── resolving ────────────────────────────────────────────────────────────

  @doc """
  The build at `/<handle>/<path>`, reading both histories, or nil. Hidden
  builds resolve to nil: they have no address.
  """
  def resolve(handle, path) when is_binary(handle) and is_binary(path) do
    h = handle |> String.trim() |> String.downcase()
    p = path |> String.trim() |> String.trim_trailing("/") |> String.downcase()

    with user_id when is_integer(user_id) <- user_for_handle(h),
         build_id when is_integer(build_id) <-
           Repo.one(
             from(a in "event_addresses",
               where: a.owner_id == ^user_id and a.path == ^p,
               select: a.build_id
             )
           ),
         %Build{visibility: v} = build when v != "hidden" <- Repo.get(Build, build_id) do
      build
    else
      _ -> nil
    end
  end

  def resolve(_, _), do: nil

  @doc """
  The account at `/<handle>` – the host's public page (PUBLIC-PAGE-PLAN) –
  reading the handle history like `resolve/2`, as `{user_id, current?}`:
  `current?` false when `handle` is one they used to have, so the page can
  send the visitor on to the address they have now. nil for nobody.
  """
  def host_at(handle) when is_binary(handle) do
    h = handle |> String.trim() |> String.trim_trailing("/") |> String.downcase()

    case Repo.one(from(u in User, where: fragment("lower(?)", u.username) == ^h, select: u.id)) do
      id when is_integer(id) ->
        {id, true}

      _ ->
        case Repo.one(from(x in "user_handles", where: x.handle == ^h, select: x.user_id)) do
          id when is_integer(id) -> {id, false}
          _ -> nil
        end
    end
  end

  def host_at(_), do: nil

  @doc "https://mimi.example/<handle> – the host's public page."
  def page_url(handle) when is_binary(handle) and handle != "", do: web_base() <> "/" <> handle
  def page_url(_), do: ""

  defp user_for_handle(h) do
    Repo.one(from(u in User, where: fragment("lower(?)", u.username) == ^h, select: u.id)) ||
      Repo.one(from(x in "user_handles", where: x.handle == ^h, select: x.user_id))
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  defp ascii_fold(s) do
    s
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
  end

  defp web_base do
    Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")
  end
end
