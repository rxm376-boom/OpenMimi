defmodule Autogenesis.PublicPageTest do
  @moduledoc """
  PUBLIC-PAGE-PLAN (Sep 18 2026) – a host's public page at
  mimi.example/<handle>, the all-events and one-event website embeds, the
  `everyone` rung that feeds them, and the desk's one-tap suggestion.
  """
  use ExUnit.Case

  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]
  import Ecto.Query

  alias Autogenesis.{Accounts, Addresses, PublicPage, Repo, Sandbox, Watchers}

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # Unique across runs (the :auto sandbox keeps rows between them).
  defp short do
    String.downcase(
      Integer.to_string(System.os_time(:microsecond), 36) <> Integer.to_string(System.unique_integer([:positive]), 36)
    )
  end

  # `page: false` for a person whose public page is off – every account starts
  # that way (Sep 27 2026); the tests of a working page switch it on first.
  defp account(prefix \\ "pp", opts \\ []) do
    {:ok, user} = Accounts.register_user(%{email: "#{prefix}-#{short()}@example.com"})
    {:ok, user} = Accounts.update_profile(user, %{"username" => "#{prefix}#{short()}"})
    if Keyword.get(opts, :page, true), do: {:ok, _, _} = Autogenesis.PublicPages.update(user.id, %{"enabled" => true})
    user
  end

  @raw ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  defp day(n), do: Date.utc_today() |> Date.add(n) |> Date.to_iso8601()

  defp event(owner, title, opts \\ []) do
    {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: @raw, owner_id: owner.id, title: title, icon: "x"})
    {:ok, b} = Sandbox.set_lifecycle(b.id, "dated", Keyword.get(opts, :date, day(5)))
    {:ok, b} = Sandbox.set_visibility(b.id, Keyword.get(opts, :vis, "link"), owner.id)
    {:ok, b} = Sandbox.set_event_details(b.id, %{"share_with" => Keyword.get(opts, :share, "everyone")})
    b
  end

  defp call_off(%{id: id}) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    from(b in Autogenesis.Sandbox.Build, where: b.id == ^id) |> Repo.update_all(set: [cancelled_at: now])
  end

  defp funnel(event, where) do
    from(f in "funnel_events", where: f.event == ^event, select: %{props: f.props, build_id: f.build_id})
    |> Repo.all()
    |> Enum.filter(where)
  end

  describe "the everyone rung" do
    test "is a share_with value, and still shows friends and friends of friends" do
      assert "everyone" in Autogenesis.Sandbox.Build.share_withs()
      assert "everyone" in Autogenesis.Sandbox.Build.shown_to_friends()
      assert "everyone" in Autogenesis.Sandbox.Build.shown_to_mutuals()
    end

    test "only upcoming, anyone-with-the-link, everyone events of this host are listed, soonest first" do
      host = account()
      other = account()

      later = event(host, "Later", date: day(9))
      soon = event(host, "Soon", date: day(2))
      _friends = event(host, "Friends only", share: "friends")
      _private = event(host, "Invite only", vis: "private")
      _past = event(host, "Past", date: day(-3))
      _theirs = event(other, "Somebody else's")
      off = event(host, "Called off")
      call_off(off)

      assert Enum.map(Sandbox.list_public_events(host.id), & &1.id) == [soon.id, later.id]
    end

    test "an everyone event is also in the host's 'more from this host' listing" do
      host = account()
      a = event(host, "One")
      _b = event(host, "Two")

      _gone = event(host, "Last week", date: day(-7))

      ids = host.id |> Sandbox.list_owner_upcoming_events(exclude_build_id: a.id) |> Enum.map(& &1["title"])
      assert ids == ["Two"]
    end
  end

  describe "the page" do
    test "draws the host's public events and nothing they kept off it" do
      host = account()
      event(host, "Trivia Night")
      event(host, "Staff Party", share: "none")

      html = build_conn() |> get("/p/#{host.username}") |> html_response(200)
      assert html =~ "Trivia Night"
      refute html =~ "Staff Party"
      assert html =~ ~s(og:url" content="#{Addresses.page_url(String.downcase(host.username))}")
      assert html =~ "/share/go/"
    end

    test "a GIPHY cover carries GIPHY's mark; anybody else's picture does not" do
      # Their mark is a condition of the free tier wherever their picture
      # shows, and the platform's automatic cover can be one (walk, Sep 22).
      host = account()
      gif = event(host, "Gif Night")
      snap = event(host, "Snap Night")

      from(b in Autogenesis.Sandbox.Build, where: b.id == ^gif.id)
      |> Repo.update_all(set: [cover_image: "https://media2.giphy.com/media/abc/giphy.gif"])

      from(b in Autogenesis.Sandbox.Build, where: b.id == ^snap.id)
      |> Repo.update_all(set: [cover_image: "https://images.pexels.com/photos/1/x.jpeg"])

      html = build_conn() |> get("/p/#{host.username}") |> html_response(200)
      assert [_] = Regex.scan(~r/Powered by GIPHY/, html)
      assert html =~ ~r/giphy\.gif"[^>]*><span class="giphy">Powered by GIPHY/
    end

    # It used to exist for anybody who hosted one anyone-with-the-link event –
    # nearly everybody. Hosting is not asking for a page (Sep 27 2026).
    test "there is no page until the host switches it on – hosting alone is not asking for one" do
      guest = account("gst", page: false)
      assert build_conn() |> get("/p/#{guest.username}") |> html_response(404) =~ "Nobody here yet"

      host = account("pp", page: false)
      event(host, "Friendsgiving", share: "mutuals")
      assert build_conn() |> get("/p/#{host.username}") |> html_response(404) =~ "Nobody here yet"

      {:ok, _, ["enabled"]} = Autogenesis.PublicPages.update(host.id, %{"enabled" => true})
      assert build_conn() |> get("/p/#{host.username}") |> html_response(200) =~ "Nothing coming up right now."
    end

    test "an old handle sends people on to the page at the new one" do
      host = account()
      old = host.username
      event(host, "Supper Club")
      new = "nw#{short()}"
      {:ok, _} = Accounts.update_profile(Accounts.get_user(host.id), %{"username" => new})

      conn = build_conn() |> get("/p/#{old}")
      assert conn.status == 301
      assert get_resp_header(conn, "location") == [Addresses.page_url(new)]
    end

    # WALK-LOG journey 6, note 10: Book Club's card said "0 going · 0 checked
    # in", which reads to a stranger as "nobody is coming".
    test "a zero count never reaches a stranger, and all zeros leave no count line" do
      assert PublicPage.public_pulse("0 going · 0 checked in") == nil
      assert PublicPage.public_pulse("3 going · 0 checked in") == "3 going"
      assert PublicPage.public_pulse("0 going · 1 maybe · 4 spots left") == "1 maybe · 4 spots left"
      assert PublicPage.public_pulse("$0 of $500 raised") == nil
      assert PublicPage.public_pulse("£0 of £2,000 pledged · 12 going") == "12 going"
      assert PublicPage.public_pulse("10 going") == "10 going"
      assert PublicPage.public_pulse("0.5 miles run") == "0.5 miles run"
      assert PublicPage.public_pulse("Full") == "Full"
      assert PublicPage.public_pulse(nil) == nil

      host = account()
      quiet = event(host, "Quiet Club")
      busy = event(host, "Busy Club")
      Sandbox.Store.put_quiet(quiet.id, "pulse", %{"text" => "0 going · 0 checked in"})
      Sandbox.Store.put_quiet(busy.id, "pulse", %{"text" => "5 going · 0 checked in"})

      html = build_conn() |> get("/p/#{host.username}") |> html_response(200)
      refute html =~ "0 going"
      refute html =~ "checked in"
      assert html =~ ~s(<p class="pulse">5 going</p>)

      embed = build_conn() |> get("/embed/host/#{host.username}") |> response(200)
      refute embed =~ "checked in"
      assert embed =~ ~s(<p class="pulse">5 going</p>)
    end

    test "is counted" do
      host = account()
      event(host, "Counted")
      build_conn() |> get("/p/#{host.username}")

      assert [%{props: %{"events" => 1, "host_id" => id}} | _] =
               funnel("public_page_opened", &(&1.props["host_id"] == host.id))

      assert id == host.id
    end
  end

  describe "the embeds" do
    test "the all-events embed lists the public events and can be framed" do
      host = account()
      event(host, "Open Mic")
      conn = build_conn() |> put_req_header("referer", "https://joes-diner.com/events?x=1") |> get("/embed/host/#{host.username}")

      assert html_response(conn, 200) =~ "Open Mic"
      assert get_resp_header(conn, "x-frame-options") == []
      assert [_ | _] = funnel("embed_loaded", &(&1.props["host_id"] == host.id and &1.props["site"] == "joes-diner.com"))
    end

    test "the one-event embed needs no everyone – any anyone-with-the-link event" do
      host = account()
      b = event(host, "Book Club", share: "none")
      src = PublicPage.embed_one_src(b)

      assert build_conn() |> get(URI.parse(src).path) |> html_response(200) =~ "Book Club"
    end

    test "an event gone invite-only says nothing about itself" do
      host = account()
      b = event(host, "Quiet Dinner", share: "none")
      {:ok, _} = Sandbox.set_visibility(b.id, "private", host.id)

      html = build_conn() |> get(URI.parse(PublicPage.embed_one_src(b)).path) |> html_response(200)
      assert html =~ "isn't public"
      refute html =~ "Quiet Dinner"
    end

    test "a called-off event says so" do
      host = account()
      b = event(host, "Picnic")
      call_off(b)

      assert build_conn() |> get(URI.parse(PublicPage.embed_one_src(b)).path) |> html_response(200) =~ "called off"
    end

    test "a token that does not verify draws nothing" do
      assert build_conn() |> get("/embed/event/nope") |> html_response(200) =~ "isn't public"
    end

    test "the code is a frame and the script that sizes it" do
      host = account()
      b = event(host, "Club")
      code = PublicPage.embed_code(:one, b)
      assert code =~ ~s(<iframe src="#{PublicPage.embed_one_src(b)}")
      assert code =~ "/embed.js"
      assert PublicPage.embed_code(:all, host) =~ "/embed/host/#{String.downcase(host.username)}"
      assert build_conn() |> get("/embed.js") |> response(200) =~ "mimiEmbed"
    end
  end

  describe "the tap-through" do
    test "counts the tap and sends it to the event's address" do
      host = account()
      b = event(host, "Karaoke")
      conn = build_conn() |> get(URI.parse(PublicPage.go_url(b, "all")) |> then(&"#{&1.path}?#{&1.query}"))

      assert redirected_to(conn, 302) == Addresses.url_for(Sandbox.get_build!(b.id))
      assert [%{props: %{"from" => "all"}}] = funnel("public_event_tapped", &(&1.build_id == b.id))
    end

    test "an invite-only event is never where it sends anybody" do
      host = account()
      b = event(host, "Private", vis: "private")
      conn = build_conn() |> get(URI.parse(PublicPage.go_url(b, "page")).path)
      refute redirected_to(conn, 302) =~ "private"
      assert funnel("public_event_tapped", &(&1.build_id == b.id)) == []
    end
  end

  describe "the desk suggestion" do
    defp facts(overrides) do
      Map.merge(
        %{
          title: "Trivia",
          visibility: "link",
          share_with: "none",
          public_page_others: 2,
          days_to_go: 4,
          counts: %{going: 3, maybe: 0},
          cancelled: false,
          ended: false
        },
        overrides
      )
    end

    test "offers one tap when the host uses their page and this event looks ready" do
      c = Watchers.public_page(facts(%{}), %{}, Date.utc_today())
      assert c.id == "public_page"
      assert c.proposal.verb == "set_event_details"
      # UX-AUDIT-6 L2: public EVENT, not a public list – the one tap also keeps
      # the names to people who answered, on an event whose list was open.
      assert c.proposal.args == %{"details" => %{"share_with" => "everyone", "guest_list" => "rsvp"}}
      assert c.proposal.label == "Put it on"
    end

    test "stays quiet otherwise" do
      for o <- [
            %{public_page_others: 0},
            %{share_with: "everyone"},
            %{share_with: "people"},
            %{visibility: "private"},
            %{counts: %{going: 0, maybe: 0}},
            %{days_to_go: nil},
            %{days_to_go: -1},
            %{cancelled: true}
          ] do
        assert Watchers.public_page(facts(o), %{}, Date.utc_today()) == nil, inspect(o)
      end
    end

    test "the brief carries the host's other public events – asked only when the row could fire" do
      host = account()
      _on_page = event(host, "Already public")
      b = Sandbox.get_build!(event(host, "Not yet", share: "none").id)

      going = %Autogenesis.Sandbox.Rsvp{member_key: "1", status: "going", item_key: "", approval: nil, answers: %{}, plus_ones: 0, note: nil}
      facts = Autogenesis.EventBrief.assemble(b, %{}, %{}, [going], 1, Date.utc_today())
      assert facts.public_page_others == 1
      assert %{id: "public_page"} = Watchers.public_page(facts, b, Date.utc_today())

      # Nobody has answered: nothing to offer, so the builds table is not read.
      assert Autogenesis.EventBrief.assemble(b, %{}, %{}, [], 1, Date.utc_today()).public_page_others == 0
    end

    test "the tap puts it on – set_event_details is tap-only, so Mimi never does it alone" do
      refute Autogenesis.Manager.auto_eligible?("set_event_details")

      host = account()
      b = event(host, "Quiz", share: "none")
      assert {:ok, summary} = Autogenesis.Manager.run(b, "set_event_details", %{"details" => %{"share_with" => "everyone"}})
      assert summary =~ "public page"
      assert Sandbox.get_build!(b.id).share_with == "everyone"
      assert [%{props: %{"on" => true, "door" => "desk"}}] = funnel("public_page_set", &(&1.build_id == b.id))
    end
  end

  test "Ask Mimi may offer it, in plain words" do
    host = account()
    b = event(host, "Ask", share: "none")

    assert {:ok, %{"fields" => %{"share_with" => "everyone"}, "confirm" => confirm}} =
             Autogenesis.HostCard.settings_card(b, %{"share_with" => "everyone"}, Date.utc_today())

    assert inspect(confirm) =~ "Everyone – on your public page"
    assert inspect(confirm) =~ "public page and your website"
  end

  test "the person card carries the page link for a host, and none for a guest" do
    host = account()
    event(host, "Hosted")
    guest = account("gst", page: false)

    # Your own card – where the link is copied for a bio. (A stranger's card
    # withholds the name, and the link rides the name like the handle does.)
    assert Autogenesis.PersonCard.compose(host.id, to_string(host.id))["page_url"] ==
             Addresses.page_url(String.downcase(host.username))

    assert Autogenesis.PersonCard.compose(guest.id, to_string(guest.id))["page_url"] == ""
  end

  describe "customizing (part 2)" do
    alias Autogenesis.PublicPages

    defp page(user, q \\ ""), do: build_conn() |> get("/p/#{user.username}#{q}") |> html_response(200)
    defp embed(user), do: build_conn() |> get("/embed/host/#{user.username}") |> html_response(200)

    test "nothing set is Mimi's look, the platform's words, soonest first" do
      host = account()
      event(host, "Only one")
      s = PublicPages.get(host.id)
      assert s["theme"] == %{}
      assert PublicPages.word(s, "button") == "RSVP"
      assert page(host) =~ "--sky:#87CEEB"
    end

    test "a theme change starts from a whole look and draws in it" do
      host = account()
      event(host, "Green night")
      assert {:ok, s, ["theme"]} = PublicPages.update(host.id, %{"theme" => %{"accent" => "#16A34A", "font" => "editorial"}})
      assert s["theme"]["accent"] == "#16A34A"
      assert s["theme"]["surface"], "every other token is decided"

      html = page(host)
      assert html =~ "--sky:#16a34a"
      assert html =~ "family=Fraunces"
      assert embed(host) =~ "--sky:#16a34a"

      assert {:ok, s, ["theme"]} = PublicPages.update(host.id, %{"theme" => "mimi"})
      assert s["theme"] == %{}
    end

    test "a saved look goes on whole; somebody else's never" do
      host = account()
      other = account()
      {:ok, mine} = Autogenesis.SavedLooks.save(host.id, "Brand", %{"accent" => "#E11D48", "mode" => "dark"})
      {:ok, theirs} = Autogenesis.SavedLooks.save(other.id, "Theirs", %{"accent" => "#000000"})

      assert {:ok, s, ["theme"]} = PublicPages.update(host.id, %{"look_id" => mine.id})
      assert s["theme"]["accent"] == "#E11D48" and s["theme"]["mode"] == "dark"
      assert {:error, _} = PublicPages.update(host.id, %{"look_id" => theirs.id})
    end

    test "words: the host's, an empty one is the default again, and a limit" do
      host = account()
      event(host, "Supper")
      {:ok, _, _} = PublicPages.update(host.id, %{"words" => %{"button" => "Book a table", "tagline" => "Live music Fridays", "events_title" => "This month"}})

      html = page(host)
      assert html =~ "Book a table" and html =~ "Live music Fridays" and html =~ "This month"
      refute html =~ ">RSVP<"
      assert embed(host) =~ "Book a table"

      {:ok, s, _} = PublicPages.update(host.id, %{"words" => %{"button" => ""}})
      assert PublicPages.word(s, "button") == "RSVP"
      assert {:error, _} = PublicPages.update(host.id, %{"words" => %{"button" => String.duplicate("x", 40)}})
    end

    test "layout: a list, no pictures, how many, see-through, no memories" do
      host = account()
      for n <- 1..4, do: event(host, "Night #{n}", date: day(n + 1))

      {:ok, _, ["layout"]} =
        PublicPages.update(host.id, %{"layout" => %{"style" => "list", "pictures" => false, "count" => 2, "background" => "clear"}})

      html = embed(host)
      assert html =~ ~s(class="list")
      refute html =~ ~s(class="art")
      assert html =~ ~s(class="embed clear")
      assert html =~ "Night 1" and html =~ "Night 2"
      refute html =~ "Night 3"
      # The page shows every event; the count is the website's.
      assert page(host) =~ "Night 4"

      {:ok, _, _} = PublicPages.update(host.id, %{"layout" => %{"style" => "nonsense", "count" => nil}})
      assert PublicPages.get(host.id)["layout"]["style"] == "list"
      assert PublicPages.get(host.id)["layout"]["count"] == nil
    end

    test "pins come first, in the host's order, and only the host's own" do
      host = account()
      other = account()
      soon = event(host, "Soonest", date: day(1))
      mid = event(host, "Middle", date: day(4))
      late = event(host, "Latest", date: day(9))
      theirs = event(other, "Not yours")

      {:ok, _, ["pins"]} = PublicPages.update(host.id, %{"pins" => [late.id, theirs.id, mid.id]})
      assert PublicPages.get(host.id)["pins"] == [late.id, mid.id]

      html = page(host)
      [a, b, c] = for t <- ["Latest", "Middle", "Soonest"], do: :binary.match(html, t) |> elem(0)
      assert a < b and b < c

      assert {:error, _} = PublicPages.update(host.id, %{"pin" => %{"id" => theirs.id, "on" => true}})
      {:ok, s, _} = PublicPages.update(host.id, %{"pin" => %{"id" => soon.id, "on" => true}})
      assert s["pins"] == [late.id, mid.id, soon.id]
      {:ok, s, _} = PublicPages.update(host.id, %{"pin" => %{"id" => late.id, "on" => false}})
      assert s["pins"] == [mid.id, soon.id]

      # The person card lists them in the same order.
      titles = Autogenesis.PersonCard.compose(host.id, to_string(host.id))["events"] |> Enum.map(& &1["title"])
      assert Enum.take(titles, 2) == ["Middle", "Soonest"]
    end

    test "the host's preview is never counted and never cached" do
      host = account()
      event(host, "Previewed")
      conn = build_conn() |> get("/p/#{host.username}?preview=1&v=3")
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert funnel("public_page_opened", &(&1.props["host_id"] == host.id)) == []
    end

    # WALK-LOG journey 6: Customize's preview loaded the shared address, which
    # reaches the page only through the web server's forwarding – without it
    # the preview showed the app's own home.
    test "the host's preview is the page from the server that draws it" do
      host = account()
      event(host, "Previewed")
      owner = Autogenesis.PublicPage.for_owner(host)
      assert owner["page_preview"] == AutogenesisWeb.Endpoint.url() <> "/p/" <> host.username
      conn = build_conn() |> get(URI.parse(owner["page_preview"]).path <> "?preview=1")
      assert html_response(conn, 200) =~ "Previewed"
    end

    test "a change is counted with what changed and through which door" do
      host = account()
      {:ok, _, _} = PublicPages.update(host.id, %{"words" => %{"button" => "Join"}, "layout" => %{"style" => "list"}}, "ask_mimi")

      assert [_ | _] =
               from(f in "funnel_events", where: f.event == "public_page_customized" and f.user_id == ^host.id, select: f.props)
               |> Repo.all()
               |> Enum.filter(&(&1["what"] == "words,layout" and &1["door"] == "ask_mimi"))
    end

    test "the one-event embed wears the event's look and the host's button word" do
      host = account()
      b = event(host, "Club", share: "none")
      {:ok, _, _} = PublicPages.update(host.id, %{"words" => %{"button" => "Come along"}, "theme" => %{"accent" => "#16A34A"}})

      html = build_conn() |> get(URI.parse(PublicPage.embed_one_src(b)).path) |> html_response(200)
      assert html =~ "Come along"
      refute html =~ "--sky:#16a34a", "the event's own look, not the page's"
    end

    test "the host's card carries the page look" do
      host = account()
      event(host, "Hosted")
      {:ok, _, _} = PublicPages.update(host.id, %{"theme" => %{"accent" => "#E11D48"}})
      assert Autogenesis.PersonCard.compose(host.id, to_string(host.id))["look"]["accent"] == "#E11D48"
    end

    test "the pasted code decides nothing but the window" do
      host = account()
      event(host, "Code")
      refute PublicPage.embed_code(:all, host) =~ "max-width"
    end
  end

  # THE SWITCH (owner, Sep 27 2026): "its mostly for businesses and most wont
  # want, they'll just want the normal in-platform profile". Off until the host
  # turns it on; off takes the page, the website list, the sign-up, search and
  # the card's link away, and keeps every setting for the day it comes back.
  describe "the switch" do
    alias Autogenesis.PublicPages

    test "off by default: no page, no address, no website code" do
      host = account("sw", page: false)
      event(host, "House party", share: "mutuals")

      refute PublicPages.on?(host.id)
      owner = PublicPage.for_owner(host)
      assert owner["has_page"] == false
      assert owner["url"] == "" and owner["embed_code"] == ""
      assert Autogenesis.PersonCard.compose(host.id, to_string(host.id))["page_url"] == ""
    end

    test "off keeps everything and on again restores it – the one-event embed never needed it" do
      host = account()
      b = event(host, "Trivia")
      {:ok, _, _} = PublicPages.update(host.id, %{"words" => %{"button" => "Book a table"}, "theme" => %{"accent" => "#E11D48"}})
      assert AutogenesisWeb.Robots.indexable?(Sandbox.get_build!(b.id))

      assert {:ok, s, ["enabled"]} = PublicPages.update(host.id, %{"enabled" => false})
      refute s["enabled"]

      # Gone: the page, the website list, search, the card's link and look.
      assert build_conn() |> get("/p/#{host.username}") |> html_response(404) =~ "Nobody here yet"
      assert build_conn() |> get("/embed/host/#{host.username}") |> html_response(200) =~ "This event isn't public."
      refute AutogenesisWeb.Robots.indexable?(Sandbox.get_build!(b.id))
      card = Autogenesis.PersonCard.compose(host.id, to_string(host.id))
      assert card["page_url"] == "" and card["look"] == %{}

      # Kept: the event's own choice, the words, the look – and the one-event
      # embed, which is the host choosing to show that event on their site.
      assert Sandbox.get_build!(b.id).share_with == "everyone"
      assert PublicPages.get(host.id)["words"]["button"] == "Book a table"
      assert build_conn() |> get(URI.parse(PublicPage.embed_one_src(b)).path) |> html_response(200) =~ "Trivia"

      assert [%{"on" => false, "door" => "settings"}] =
               from(f in "funnel_events", where: f.event == "public_page_switched" and f.user_id == ^host.id, select: f.props)
               |> Repo.all()
               |> Enum.filter(&(&1["on"] == false))

      assert {:ok, _, ["enabled"]} = PublicPages.update(host.id, %{"enabled" => true})
      html = build_conn() |> get("/p/#{host.username}") |> html_response(200)
      assert html =~ "Trivia" and html =~ "Book a table"
      assert AutogenesisWeb.Robots.indexable?(Sandbox.get_build!(b.id))
      assert Autogenesis.PersonCard.compose(host.id, to_string(host.id))["look"]["accent"] == "#E11D48"
    end

    test "'Everyone' can't be newly chosen while the page is off, from any door; an event on it keeps it" do
      host = account("sw", page: false)
      b = event(host, "Quiz", share: "none")

      assert {:error, _} = Sandbox.set_event_details(b.id, %{"share_with" => "everyone"})
      assert Sandbox.get_build!(b.id).share_with == "none"
      assert {:error, msg} = Autogenesis.HostCard.settings_card(b, %{"share_with" => "everyone"}, Date.utc_today())
      assert msg =~ "public page is off"

      # On, it goes on; off again, it stays – and other edits still save.
      {:ok, _, _} = PublicPages.update(host.id, %{"enabled" => true})
      {:ok, _} = Sandbox.set_event_details(b.id, %{"share_with" => "everyone"})
      {:ok, _, _} = PublicPages.update(host.id, %{"enabled" => false})
      assert {:ok, _} = Sandbox.set_event_details(b.id, %{"capacity" => 12})
      assert {:ok, _} = Sandbox.set_event_details(b.id, %{"share_with" => "everyone"})
      assert Sandbox.get_build!(b.id).share_with == "everyone"
    end

    test "the desk never offers to put an event on a page that is off" do
      host = account()
      _on_page = event(host, "Already public")
      b = Sandbox.get_build!(event(host, "Not yet", share: "none").id)
      going = %Autogenesis.Sandbox.Rsvp{member_key: "1", status: "going", item_key: "", approval: nil, answers: %{}, plus_ones: 0, note: nil}

      assert Autogenesis.EventBrief.assemble(b, %{}, %{}, [going], 1, Date.utc_today()).public_page_others == 1

      {:ok, _, _} = PublicPages.update(host.id, %{"enabled" => false})
      facts = Autogenesis.EventBrief.assemble(b, %{}, %{}, [going], 1, Date.utc_today())
      assert facts.public_page_others == 0
      assert Watchers.public_page(facts, b, Date.utc_today()) == nil
    end

    test "the follow sign-up takes nobody while the page is off" do
      host = account("sw", page: false)
      email = "fan-#{short()}@example.com"

      conn = build_conn() |> post("/p/#{host.username}/follow", %{"email" => email})
      assert html_response(conn, 200) =~ "Check your inbox", "says the same whatever happened"

      assert from(r in "host_audience", where: r.host_id == ^host.id and r.email == ^email, select: r.id) |> Repo.all() == []
    end

    test "Ask Mimi turns it on or off, with a card that says which" do
      host = account("sw", page: false)
      b = event(host, "Supper club", share: "none")

      assert {:ok, %{"params" => %{"enabled" => true} = params, "confirm" => confirm}} =
               Autogenesis.HostCard.card("page", "page=on", b)

      assert confirm["title"] == "Turn on your public page?"
      assert confirm["ok"] == "Turn it on"
      assert {:ok, _, ["enabled"]} = PublicPages.update(host.id, params, "ask_mimi")
      assert PublicPages.on?(host.id)
      assert Autogenesis.HostCard.card("page", "page=on", b) == :same

      assert {:ok, %{"params" => %{"enabled" => false}, "confirm" => %{"title" => "Turn off your public page?"}}} =
               Autogenesis.HostCard.card("page", "page=off", b)
    end
  end

  describe "Ask Mimi's page card" do
    test "offers what the tap will write, in plain words" do
      host = account()
      b = event(host, "Quiz night")

      assert {:ok, %{"kind" => "page", "params" => params, "confirm" => confirm}} =
               Autogenesis.HostCard.card("page", "pin=on; button=Book a table; accent=#16A34A; layout=list", b)

      assert params["pin"] == %{"id" => b.id, "on" => true}
      assert params["words"] == %{"button" => "Book a table"}
      assert confirm["body"] =~ "Quiz night pinned to the top"
      assert confirm["body"] =~ "“Book a table”"

      assert {:ok, _, _} = Autogenesis.PublicPages.update(host.id, params, "ask_mimi")
      assert Autogenesis.HostCard.card("page", "pin=on", b) == :same
      assert {:error, _} = Autogenesis.HostCard.card("page", "look=No such look", b)
      assert "page" in Autogenesis.HostCard.owner_kinds()
    end
  end

  test "a social handle becomes its profile address, and nothing else does" do
    assert PublicPage.social_url("instagram", "@joesdiner") == "https://instagram.com/joesdiner"
    assert PublicPage.social_url("tiktok", "joes") == "https://www.tiktok.com/@joes"
    assert PublicPage.social_url("instagram", "javascript:alert(1)") == nil
    assert PublicPage.social_url("instagram", "https://instagram.com/x") == "https://instagram.com/x"
  end
end
