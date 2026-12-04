defmodule AutogenesisWeb.EventHeadTest do
  @moduledoc """
  EVENT-PAGE-PLAN §1 — THE EVENT'S HEAD, stitched by the edge into the app's
  own index.html on every event address (`ShareController.head/2`).

  What it must do: carry the link preview in the crawler page's own words,
  hand the app the resolved address (so it skips that round trip) and give
  the loading screen the event's name, day and colours – and hold the same
  no-leak line every share door holds: an invite-only event without a live
  code is Mimi's plain head, never its title.
  """
  use ExUnit.Case

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]

  alias Autogenesis.{Accounts, Addresses, Participants, Repo, Sandbox}

  @endpoint AutogenesisWeb.Endpoint
  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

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

  defp owner do
    {:ok, user} = Accounts.register_user(%{email: "head-#{short()}@example.com"})
    {:ok, user} = Accounts.update_profile(user, %{"signature_name" => "Hd #{short()}"})
    user
  end

  defp event(owner, title, attrs \\ %{}) do
    {:ok, b} =
      Sandbox.create_build(Map.merge(%{prompt: title, raw_code: @ast, owner_id: owner.id, title: title}, attrs))

    b
  end

  defp path_of(build), do: build |> Addresses.url_for() |> URI.parse() |> Map.get(:path)

  # The edge's request, as nginx sends it: the original address in headers.
  defp head(uri, opts \\ []) do
    conn =
      build_conn()
      |> put_req_header("x-original-uri", uri)
      |> put_req_header("x-original-host", Keyword.get(opts, :host, "mimi.example"))
      |> put_req_header("user-agent", Keyword.get(opts, :ua, "Mozilla/5.0 (iPhone) Instagram 300.0"))

    get(conn, "/share/head")
  end

  # window.__mimiEvent, parsed back out of the page – asserting on the parse,
  # not on a substring, because the app parses it.
  defp inline(html) do
    [_, json] = Regex.run(~r/<script>window\.__mimiEvent=(.*?);<\/script>/s, html)
    Jason.decode!(json)
  end

  test "an event's address: the preview, the resolved address and the loading screen" do
    b = event(owner(), "Garden Party")
    conn = head(path_of(b))
    html = response(conn, 200)

    # Never cached: one person's arrival, live facts.
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert html =~ "<title>Garden Party</title>"
    assert html =~ ~s(og:url" content="#{Addresses.url_for(b)}")

    data = inline(html)
    assert data["view"] == "token"
    # Byte-for-byte what the app's own resolve call answers for this address.
    [h, p] = String.split(path_of(b), "/", trim: true)
    resolved = build_conn() |> get("/api/v1/public/resolve_address/#{h}/#{p}") |> json_response(200)
    assert data["resolved"] == resolved
    assert data["splash"]["title"] == "Garden Party"
    assert data["splash"]["bg"] =~ ~r/^#[0-9A-Fa-f]{6}$/
    assert data["splash"]["ink"] =~ ~r/^#[0-9A-Fa-f]{6}$/
  end

  # Owner, Sep 25 2026: "when going into an event, i just want that specific
  # events artwork". The loading screen carries the event's own drawing –
  # the same card the home draws – unless the top of the page is the host's
  # photo, which it already carries.
  test "the loading screen carries the event's own drawing, or its photo – never both" do
    b = event(owner(), "Pool Party")

    b =
      b
      |> Ecto.Changeset.change(%{motif: Autogenesis.Templates.motif_for("birthday-party"), motif_variant: "subject"})
      |> Repo.update!()

    splash = head(path_of(b)) |> response(200) |> inline() |> Map.get("splash")
    assert String.starts_with?(splash["art"], "<svg")
    assert splash["art"] == Autogenesis.Archive.card_svg(Sandbox.get_build!(b.id))
    assert splash["image"] in [nil, ""]
    # On the ground the home card gives it.
    assert splash["surface"] == Autogenesis.Archive.art(Sandbox.get_build!(b.id))["surface"]

    # A host who chose no drawing gets none.
    {:ok, _} = b |> Ecto.Changeset.change(%{motif_variant: "none"}) |> Repo.update()
    assert head(path_of(b)) |> response(200) |> inline() |> get_in(["splash", "art"]) == nil
  end

  # Owner, Sep 28 2026 (the backdrop): the loading screen says where, in the
  # rail's one line – the venue's NAME, never its street – and nothing when
  # nobody has said.
  test "the loading screen says where by the venue's name alone, and nothing while it is unset" do
    b = event(owner(), "Pickup Basketball")

    b =
      b
      |> Ecto.Changeset.change(%{archetype: "gathering"})
      |> Repo.update!()

    assert head(path_of(b)) |> response(200) |> inline() |> get_in(["splash", "where"]) == nil

    {:ok, _} =
      b
      |> Ecto.Changeset.change(%{location: %{"name" => "Riverside Courts", "address" => "1 Damen Ave", "lat" => 41.9, "lng" => -87.6}})
      |> Repo.update()

    html = head(path_of(b)) |> response(200)
    assert inline(html)["splash"]["where"] == "Riverside Courts"
    refute html =~ "1 Damen Ave"
  end

  test "an /e/ link resolves inline too, with the token it presented" do
    b = event(owner(), "Book Club")
    data = head("/e/#{b.share_token}") |> response(200) |> inline()
    assert data["resolved"] == %{"build_id" => b.id, "share_token" => b.share_token}
    assert data["splash"]["title"] == "Book Club"
  end

  test "a bare id never becomes the join key" do
    b = event(owner(), "Walkable")
    data = head("/e/#{b.id}") |> response(200) |> inline()
    assert data["resolved"] == %{"build_id" => b.id}
    # And, like every share door, a bare id shows nothing about the event.
    assert data["view"] == "generic"
    assert data["splash"] == nil
  end

  describe "an invite-only event" do
    setup do
      host = owner()
      b = event(host, "Wine dinner")
      # A new event is born on the link rung; the host moves it (ADDRESS-PLAN).
      {:ok, b} = Sandbox.set_visibility(b.id, "private", host.id)
      {:ok, p} = Participants.invite_by_email(b.id, "g-#{short()}@example.com", "Ana")
      %{build: b, code: p.claim_code}
    end

    test "without a code it is Mimi's plain head – no title anywhere", %{build: b} do
      html = head(path_of(b)) |> response(200)
      refute html =~ "Wine dinner"
      data = inline(html)
      assert data["view"] == "generic"
      assert data["splash"] == nil
    end

    # Mirrored pair: the same address with a live code is the invitation.
    test "with a live code it is the invitation, and its picture is the signed one", %{build: b, code: code} do
      html = head(path_of(b) <> "?invite=#{code}") |> response(200)
      assert html =~ "Wine dinner"
      assert inline(html)["view"] == "invited"
      assert inline(html)["splash"]["title"] == "Wine dinner"
      # /share/card/ refuses an invite-only event; the preview must not point there.
      refute html =~ "/share/card/"
      assert html =~ "/share/email/"
    end
  end

  test "an unknown address is the plain head, never an error" do
    html = head("/nobody_here/nothing") |> response(200)
    data = inline(html)
    assert data == %{"view" => "generic", "resolved" => nil, "splash" => nil}
  end

  test "text reaches the page as data: a title cannot break out of the script" do
    b = event(owner(), "</script><script>alert(1)</script>")
    html = head(path_of(b)) |> response(200)
    refute html =~ "</script><script>alert(1)"
    assert inline(html)["splash"]["title"] == "</script><script>alert(1)</script>"
  end

  test "a called-off event says so on its loading screen" do
    b = event(owner(), "Picnic")
    {:ok, b} = Sandbox.set_cancelled(b.id, true)
    data = head(path_of(b)) |> response(200) |> inline()
    assert data["splash"]["when"] == "Called off"
  end

  # The crawler page and the head are ONE reading (share_meta/4), so the
  # preview and the page cannot describe two events.
  test "the crawler page names the same title and picture" do
    b = event(owner(), "Same Words")
    crawler = build_conn() |> get("/share/a" <> path_of(b)) |> html_response(200)
    edge = head(path_of(b)) |> response(200)

    for tag <- ["og:title", "og:image", "og:url"] do
      [crawler_tag] = Regex.run(~r/property="#{tag}" content="[^"]*"/, crawler)
      assert edge =~ crawler_tag, tag
    end

    # A person clicking through the crawler page lands on the PATH, which the
    # edge answers – never the /#/e/ hash route, which reaches no server.
    assert crawler =~ "/e/#{b.share_token}"
    refute crawler =~ "/#/e/"
  end
end
