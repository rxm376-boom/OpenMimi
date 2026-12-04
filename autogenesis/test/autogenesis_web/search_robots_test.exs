defmodule AutogenesisWeb.SearchRobotsTest do
  @moduledoc """
  UX-AUDIT-4 L1 – a search engine keeps only what the host made public.

  Every door a crawler reaches for an event answers `noindex` (header AND
  meta) unless the host showed the event to everyone; the host's public page
  stays indexable, and the website embeds are indexable only inside the
  host's own page. Link previews keep every Open Graph tag.

  Negative controls, run by hand (Sep 19 2026): dropping `plug
  AutogenesisWeb.Robots` from the router's :crawler pipeline fails "not the
  event's own card" (the default-deny is what covers the invite-only, unknown
  and bare-id doors); making `Robots.indexable?/1` ignore `share_with` fails
  the four anyone-with-the-link tests and "the rule".
  """
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2]
  import Ecto.Query

  alias Autogenesis.{Accounts, Addresses, PublicPage, Repo, Sandbox}
  alias AutogenesisWeb.Robots

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp short do
    String.downcase(
      Integer.to_string(System.os_time(:microsecond), 36) <> Integer.to_string(System.unique_integer([:positive]), 36)
    )
  end

  # Every host here has their public page on (Sep 27 2026: it is off until
  # switched on, and an "Everyone" event is searchable only while it is).
  defp account do
    {:ok, user} = Accounts.register_user(%{email: "rb-#{short()}@example.com"})
    {:ok, user} = Accounts.update_profile(user, %{"username" => "rb#{short()}"})
    {:ok, _, _} = Autogenesis.PublicPages.update(user.id, %{"enabled" => true})
    user
  end

  @raw ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  defp event(owner, title, opts) do
    {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: @raw, owner_id: owner.id, title: title})
    {:ok, b} = Sandbox.set_lifecycle(b.id, "dated", Date.utc_today() |> Date.add(5) |> Date.to_iso8601())
    {:ok, b} = Sandbox.set_visibility(b.id, Keyword.get(opts, :vis, "link"), owner.id)
    {:ok, _} = Sandbox.set_event_details(b.id, %{"share_with" => Keyword.fetch!(opts, :share)})
    Sandbox.get_build!(b.id)
  end

  defp address(b) do
    [h, p] = Addresses.url_for(b) |> URI.parse() |> Map.get(:path) |> String.split("/", trim: true)
    "/share/a/#{h}/#{p}"
  end

  defp robots(conn), do: get_resp_header(conn, "x-robots-tag")

  defp meta_robots(html) do
    case Regex.run(~r/<meta name="robots" content="([^"]*)">/, html) do
      [_, v] -> v
      _ -> nil
    end
  end

  describe "an anyone-with-the-link event" do
    test "its page says noindex twice, and still unfurls" do
      b = event(account(), "Maya's 6th Birthday", share: "none")
      conn = build_conn() |> get(address(b))
      html = html_response(conn, 200)

      assert robots(conn) == ["noindex"]
      assert meta_robots(html) == "noindex"
      assert html =~ "Maya&#39;s 6th Birthday"
      assert html =~ ~s(property="og:image")
      assert html =~ ~s(property="og:title")
    end

    test "shown to friends is still not the internet" do
      b = event(account(), "Game Night", share: "friends")
      conn = build_conn() |> get(address(b))

      assert robots(conn) == ["noindex"]
      assert meta_robots(html_response(conn, 200)) == "noindex"
    end

    test "its card picture and its /e/ link say noindex too" do
      b = event(account(), "Backyard BBQ", share: "none")

      card = build_conn() |> get("/share/card/#{b.share_token}.png")
      assert card.status == 200
      assert robots(card) == ["noindex"]

      conn = build_conn() |> get("/share/e/#{b.share_token}")
      assert robots(conn) == ["noindex"]
      assert meta_robots(html_response(conn, 200)) == "noindex"
    end
  end

  describe "an event the host showed to everyone" do
    test "its page and its card may be indexed" do
      b = event(account(), "Trivia Thursday", share: "everyone")
      conn = build_conn() |> get(address(b))
      html = html_response(conn, 200)

      assert robots(conn) == []
      assert meta_robots(html) == nil
      assert html =~ "Trivia Thursday"

      card = build_conn() |> get("/share/card/#{b.share_token}.png")
      assert card.status == 200
      assert robots(card) == []
    end

    test "called off, it comes out of search with it" do
      b = event(account(), "Picnic", share: "everyone")
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      from(x in Autogenesis.Sandbox.Build, where: x.id == ^b.id) |> Repo.update_all(set: [cancelled_at: now])

      assert robots(build_conn() |> get(address(b))) == ["noindex"]
    end
  end

  describe "what is not the event's own card" do
    test "an invite-only event, an unknown address and a bare id are noindex" do
      host = account()
      b = event(host, "Quiet Dinner", share: "none", vis: "private")

      assert robots(build_conn() |> get(address(b))) == ["noindex"]
      assert robots(build_conn() |> get("/share/a/nobody#{short()}/nothing")) == ["noindex"]

      open = event(host, "Open House", share: "everyone")
      conn = build_conn() |> get("/share/e/#{open.id}")
      assert robots(conn) == ["noindex"]
      assert meta_robots(html_response(conn, 200)) == "noindex"
    end
  end

  describe "the host's public surfaces" do
    test "the host's page is indexable – finding it is its job" do
      host = account()
      event(host, "Open Mic", share: "everyone")
      conn = build_conn() |> get("/p/#{host.username}")
      html = html_response(conn, 200)

      assert robots(conn) == []
      assert meta_robots(html) == nil
      assert html =~ "Open Mic"
    end

    test "the embeds are readable inside the host's site, not as bare frames" do
      host = account()
      b = event(host, "Book Club", share: "none")

      for path <- ["/embed/host/#{host.username}", URI.parse(PublicPage.embed_one_src(b)).path] do
        conn = build_conn() |> get(path)
        html = html_response(conn, 200)
        assert robots(conn) == ["noindex, indexifembedded"], path
        assert meta_robots(html) == "noindex, indexifembedded", path
      end
    end
  end

  describe "the rule" do
    test "is anyone-with-the-link, shown to everyone, not called off, the host's page on" do
      o = account().id
      assert Robots.indexable?(%{owner_id: o, visibility: "link", share_with: "everyone", cancelled_at: nil})
      refute Robots.indexable?(%{owner_id: o, visibility: "link", share_with: "mutuals", cancelled_at: nil})
      refute Robots.indexable?(%{owner_id: o, visibility: "link", share_with: "none", cancelled_at: nil})
      refute Robots.indexable?(%{owner_id: o, visibility: "private", share_with: "everyone", cancelled_at: nil})
      refute Robots.indexable?(%{owner_id: o, visibility: "hidden", share_with: "everyone", cancelled_at: nil})
      refute Robots.indexable?(%{owner_id: o, visibility: "link", share_with: "everyone", cancelled_at: DateTime.utc_now()})
      refute Robots.indexable?(nil)

      # Sep 27 2026: an "Everyone" event whose host switched the page off is
      # on no page, so it is not the internet's either.
      {:ok, _, _} = Autogenesis.PublicPages.update(o, %{"enabled" => false})
      refute Robots.indexable?(%{owner_id: o, visibility: "link", share_with: "everyone", cancelled_at: nil})
    end

    test "a crawler hit records whether it was allowed to keep the page" do
      b = event(account(), "Counted", share: "none")
      build_conn() |> Plug.Conn.put_req_header("user-agent", "Googlebot/2.1") |> get(address(b))

      props =
        from(f in "funnel_events", where: f.event == "link_hit" and f.build_id == ^b.id, select: f.props)
        |> Repo.all()

      assert [%{"bot" => true, "indexable" => false, "resolved" => true}] = props
    end
  end
end
