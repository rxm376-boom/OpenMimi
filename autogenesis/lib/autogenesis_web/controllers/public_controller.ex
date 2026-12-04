defmodule AutogenesisWeb.PublicController do
  @moduledoc """
  Unauthenticated, read-only endpoints for the logged-out web: the template
  catalog (mirroring the authed `list_templates`) so a visitor with no account
  can browse before signing up, and the resolvers that turn an address or a
  share token into the event it opens.

  Only PUBLIC, non-sensitive data is exposed — the same template summaries an
  authed user sees, minus any per-user personalization.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.Sandbox
  alias Autogenesis.Templates

  def templates(conn, _params) do
    json(conn, %{"templates" => Templates.list_summaries()})
  rescue
    _ -> json(conn, %{"templates" => []})
  end

  # The gallery's artwork for a signed-out visitor - the same payload the
  # authed channel serves, so the landing gallery and the in-app one cannot
  # look like two different products. Cached hard: the corpus is compile-time
  # constant, so this response only changes on a deploy.
  def template_art(conn, _params) do
    conn
    |> put_resp_header("cache-control", "public, max-age=3600")
    |> json(%{"art" => Templates.gallery_art()})
  rescue
    _ -> json(conn, %{"art" => %{}})
  end

  # Resolve a CUSTOM ADDRESS (<slug>.mimi.example) to its build, so the app
  # can open it. An address is the way to the join key, so an anyone-with-
  # the-link build hands its token over; an invite-only one gives only its id
  # (its door is the invite, or asking). 404 for an unknown or hidden one.
  def resolve(conn, %{"slug" => slug}) do
    case Sandbox.get_build_by_slug(slug) do
      %{visibility: v} = build when v != "hidden" ->
        # A custom address has no history: a hit on one is always current.
        track_resolve("slug", build, true)
        json(conn, address_payload(build))

      _ ->
        # PUBLIC-MEMORIES-PLAN: a name released when its event became a
        # memory still reaches that event while it is held. `url` is the
        # host's path the memory lives at now, and `moved` tells the web app
        # to go there – the path always worked, so this is a redirect, not a
        # second address. `current` is false: the old link is still in
        # somebody's chat.
        case Autogenesis.PublicMemories.held_build(slug) do
          %{visibility: v} = build when v != "hidden" ->
            track_resolve("slug", build, false)
            json(conn, Map.put(address_payload(build), "moved", true))

          _ ->
            track_resolve("slug", nil, false)
            conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
        end
    end
  rescue
    _ -> conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
  end

  # PUBLIC-MEMORIES-PLAN: the public memory behind an address, for somebody
  # who was not there – the join refused them the page (`memory_only`) and
  # this is what it offered instead. Keyed by the share token, the same key
  # the join checks, so it reaches exactly what the address could and no id
  # walks to it. 404 when there is no public memory to show.
  def public_memory(conn, %{"token" => token}) do
    with %{} = build <- Sandbox.get_build_by_token(token),
         true <- build.visibility == "link",
         %{} = memory <- Autogenesis.PublicMemories.public_view(build) do
      Autogenesis.Funnel.track("public_memory_opened", %{
        build_id: build.id,
        props: %{"door" => "address"}
      })

      json(conn, %{"memory" => memory})
    else
      _ -> conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
    end
  rescue
    _ -> conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
  end

  # Resolve an event's address, mimi.example/<handle>/<event> (ADDRESS-PLAN).
  # An old handle or an old title's path resolves too, and `url` is the
  # address today, so the app can show the current one.
  def resolve_address(conn, %{"handle" => handle, "path" => path}) do
    case Autogenesis.Addresses.resolve(handle, path) do
      %{} = build ->
        payload = address_payload(build)
        # Current = the address asked for is the one the event has today.
        # False is an old handle or an old title still in somebody's chat.
        requested = "/" <> String.downcase(handle) <> "/" <> String.downcase(path)
        track_resolve("address", build, String.ends_with?(payload["url"], requested))
        json(conn, payload)

      _ ->
        track_resolve("address", nil, false)
        conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
    end
  rescue
    _ -> conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
  end

  # Public: the event head (`ShareController.head/2`) inlines this same answer
  # into the app's page, so the two can never disagree about an address.
  @doc false
  def address_payload(build) do
    base = %{"build_id" => build.id, "url" => Autogenesis.Addresses.url_for(build)}

    # TEAMS-PLAN §1: the domain door needs the address too – the token opens
    # nothing there by itself; it only lets the door ask who you are.
    if build.visibility in ["link", "domain"] and is_binary(build.share_token),
      do: Map.put(base, "share_token", build.share_token),
      else: base
  end

  # The app-side head of the address funnel: how often each kind of address
  # is opened, and how often one is dead. (The crawler side is `link_hit`.)
  defp track_resolve(via, build, current) do
    attrs = %{
      props: %{"via" => via, "resolved" => not is_nil(build), "current" => current},
      platform: "web"
    }

    attrs = if build, do: Map.put(attrs, :build_id, build.id), else: attrs
    Autogenesis.Funnel.track("address_resolved", attrs)
  rescue
    _ -> :ok
  end

  # Resolve an /e/ share token to its build id, so the SPA can join the
  # channel (which re-verifies the token for `link` builds). Legacy integer /e/
  # links resolve too — an id alone opens nothing but the caller's own events.
  def resolve_token(conn, %{"token" => token}) do
    raw = to_string(token)

    # SECURITY: the share_token is only ever echoed back when the caller
    # ALREADY presented it — a legacy integer id must never be convertible
    # into the link-rung bearer key (ids are enumerable; tokens are the key).
    case Integer.parse(raw) do
      {n, ""} ->
        case Sandbox.get_build(n) do
          %{id: id} = b ->
            track_resolve("id", b, false)
            json(conn, %{"build_id" => id})

          _ ->
            track_resolve("id", nil, false)
            conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
        end

      _ ->
        # ADDRESS-PLAN: nothing hands out /e/ links any more, so every hit here
        # is an old link still in use – `current` is false by definition.
        case Sandbox.get_build_by_token(raw) do
          %{id: id} = b ->
            track_resolve("token", b, false)
            json(conn, %{"build_id" => id, "share_token" => raw})

          _ ->
            track_resolve("token", nil, false)
            conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
        end
    end
  rescue
    _ -> conn |> put_status(:not_found) |> json(%{"error" => "not_found"})
  end
end
