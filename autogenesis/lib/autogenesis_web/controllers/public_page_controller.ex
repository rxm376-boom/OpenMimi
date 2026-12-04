defmodule AutogenesisWeb.PublicPageController do
  @moduledoc """
  The host's public page and the two website embeds (PUBLIC-PAGE-PLAN).

    * `mimi.example/<handle>` → GET <api>/p/:handle – the edge proxies the
      one-segment path here for everybody, people and crawlers alike: the
      page is server-drawn, so there is no app shell to hand a person.
    * GET /embed/host/:handle  – every public event, in a frame on the host's site
    * GET /embed/event/:token  – one event (a signed build id, not the share
      token: the code sits on a public website for ever, and must stay the
      same through a rename)
    * GET /embed.js            – fits a frame to its content
    * GET /share/go/:token     – a tap from any of them: counted, then sent on
      to the event's address

  Everything here is drawn by `Autogenesis.PublicPage`; this module only
  decides what to draw and counts it. None of it sets X-Frame-Options – being
  framed on somebody else's site is what an embed is.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.{Addresses, Funnel, PublicPage}

  def page(conn, %{"handle" => handle} = params) do
    case PublicPage.host(handle) do
      {:ok, user, false} ->
        # An old handle: the page lives at the one they have now.
        conn
        |> put_resp_header("location", Addresses.page_url(Addresses.handle_for(user.id)))
        |> send_resp(301, "")

      {:ok, user, true} ->
        settings = Autogenesis.PublicPages.get(user.id)
        rows = PublicPage.rows(user, "page", settings)
        memories = PublicPage.memories(user)

        # The host's own live preview in Customize is not a visit.
        unless preview?(params), do: track("public_page_opened", conn, %{
          props: %{
            "bot" => AutogenesisWeb.ShareController.bot_ua?(conn),
            "events" => length(rows),
            "memories" => length(memories),
            "host_id" => user.id
          }
        })

        # The one page here a search engine is MEANT to keep (UX-AUDIT-4 L1):
        # the router says noindex to everything in this scope first.
        conn
        |> AutogenesisWeb.Robots.allow()
        |> put_resp_content_type("text/html")
        |> put_resp_header("cache-control", cache(params))
        |> send_resp(200, PublicPage.page_html(user, rows, memories, settings))

      :none ->
        conn
        |> put_resp_content_type("text/html")
        |> send_resp(404, not_found())
    end
  end

  def embed_host(conn, %{"handle" => handle} = params) do
    html =
      case PublicPage.host(handle) do
        {:ok, user, _current?} ->
          settings = Autogenesis.PublicPages.get(user.id)
          rows = PublicPage.rows(user, "all", settings)

          unless preview?(params),
            do:
              track("embed_loaded", conn, %{
                props: %{"kind" => "all", "site" => site(conn), "events" => length(rows), "host_id" => user.id}
              })

          PublicPage.embed_all_html(user, rows, settings)

        :none ->
          PublicPage.embed_one_html({:closed, nil})
      end

    embed(conn, html, params)
  end

  def embed_event(conn, %{"token" => token} = params) do
    build =
      with {:ok, id} <- PublicPage.embed_build_id(token),
           %{} = b <- Autogenesis.Repo.get(Autogenesis.Sandbox.Build, id) do
        b
      else
        _ -> nil
      end

    {state, _} = view = PublicPage.event_state(build)

    unless preview?(params),
      do:
        track("embed_loaded", conn, %{
          build_id: if(state != :closed and build, do: build.id),
          props: %{"kind" => "one", "site" => site(conn), "state" => Atom.to_string(state)}
        })

    embed(conn, PublicPage.embed_one_html(view), params)
  end

  def embed_js(conn, _params) do
    conn
    |> put_resp_content_type("application/javascript")
    |> put_resp_header("cache-control", "public, max-age=86400")
    |> send_resp(200, PublicPage.resize_script())
  end

  @froms ~w(page all one)

  def go(conn, %{"token" => token} = params) do
    build =
      with {:ok, id} <- PublicPage.go_build_id(token),
           %{} = b <- Autogenesis.Repo.get(Autogenesis.Sandbox.Build, id) do
        b
      else
        _ -> nil
      end

    dest =
      case build do
        %{visibility: "link"} ->
          from = if params["f"] in @froms, do: params["f"], else: "page"
          track("public_event_tapped", conn, %{build_id: build.id, props: %{"from" => from}})

          case Addresses.url_for(build) do
            "" -> web()
            url -> url
          end

        _ ->
          web()
      end

    redirect(conn, external: dest)
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  # Out of search as a bare frame, part of the host's site inside it
  # (AutogenesisWeb.Robots) – header and the frame's own meta agree.
  defp embed(conn, html, params) do
    conn
    |> AutogenesisWeb.Robots.embedded()
    |> put_resp_content_type("text/html")
    |> put_resp_header("cache-control", cache(params))
    |> send_resp(200, html)
  end

  # Customize's live preview asks with `preview=1`: never counted, never kept.
  defp preview?(params), do: params["preview"] in ["1", "true"]

  # Short: the list changes whenever the host adds an event or changes the
  # look, and a host checking their website right after should see it. A
  # preview is never cached at all.
  defp cache(params), do: if(preview?(params), do: "no-store", else: "public, max-age=120")

  # The embedding site's HOST NAME only (Funnel rules: never a full address).
  defp site(conn) do
    case conn |> get_req_header("referer") |> List.first() do
      ref when is_binary(ref) -> URI.parse(ref).host || "unknown"
      _ -> "unknown"
    end
  rescue
    _ -> "unknown"
  end

  defp track(event, _conn, attrs) do
    attrs = attrs |> Map.reject(fn {_k, v} -> is_nil(v) end) |> Map.put(:platform, "web")
    Funnel.track(event, attrs)
  rescue
    _ -> :ok
  end

  defp not_found do
    """
    <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1"><title>Mimi</title>
    <style>body{margin:0;font-family:system-ui,sans-serif;background:#F3F4F6;min-height:100vh;display:flex;align-items:center;justify-content:center;color:#14171B}
    .c{background:#fff;border:1px solid #E5E7EA;border-radius:18px;padding:32px 28px;text-align:center;max-width:380px;margin:16px}
    a{display:inline-block;margin-top:14px;background:#87CEEB;color:#0B1220;font-weight:700;text-decoration:none;padding:10px 22px;border-radius:999px}</style>
    </head><body><div class="c"><h1 style="font-size:22px;margin:0 0 6px">Nobody here yet</h1>
    <p style="margin:0;color:#666D74">There's no public page at this address.</p>
    <a href="#{web()}">Go to Mimi</a></div></body></html>
    """
  end

  defp web, do: Application.get_env(:autogenesis, :public_web_base_url, "http://localhost:3000")
end
