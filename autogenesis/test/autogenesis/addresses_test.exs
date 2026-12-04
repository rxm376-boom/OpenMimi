defmodule Autogenesis.AddressesTest do
  @moduledoc """
  ADDRESS-PLAN (Sep 17 2026) — an event lives at mimi.example/<handle>/<event>
  (or its custom address), links never rot, and the address is the way to the
  join key while a bare id is not.
  """
  use ExUnit.Case

  import Phoenix.ConnTest

  alias Autogenesis.{Accounts, Addresses, Repo, Sandbox}

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"
  # UNIQUE ACROSS RUNS, not only within one. `unique_integer` starts again in
  # every test VM while this database keeps its rows (`:auto` sandbox), so a
  # username built from it alone collided with one a previous run left behind
  # – a different test failed each time. The clock makes it unique across
  # runs; base 36 keeps a prefixed username well inside 30 characters and
  # inside the lowercase alphanumerics a slug and a handle both accept.
  defp short do
    String.downcase(
      Integer.to_string(System.os_time(:microsecond), 36) <> Integer.to_string(System.unique_integer([:positive]), 36)
    )
  end

  # Digits only, for the one test that reads the minted handle back as the
  # name plus a number – unique across runs by the clock, and short enough
  # that the name and all of it fit the handle's first 20 characters.
  defp digits, do: Integer.to_string(rem(System.os_time(:microsecond), 1_000_000_000_000))

  defp account(attrs \\ %{}) do
    {:ok, user} = Accounts.register_user(%{email: "addr-#{unique()}@example.com"})

    case attrs do
      %{} = a when map_size(a) == 0 -> user
      a -> elem(Accounts.update_profile(user, a), 1)
    end
  end

  defp event(owner, title) do
    {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: nil, owner_id: owner.id, title: title})
    b
  end

  defp path_of(url), do: url |> URI.parse() |> Map.get(:path) |> String.split("/", trim: true)

  # Always the ROW: an in-memory struct never carries the address the last
  # read wrote, and a test on one would pass without the freshness check ever
  # running.
  defp url(%{id: id}), do: Addresses.url_for(Sandbox.get_build!(id))

  defp rename(%{id: id}, title) do
    {:ok, b} = Sandbox.update_build(Sandbox.get_build!(id), %{title: title})
    b
  end

  describe "the handle path" do
    test "a new account cannot claim a platform route as its public address" do
      owner = account()

      for handle <- ~w(Agents Agent OAuth MCP Socket Fonts Exports Embed __event_head) do
        refute Accounts.username_available?(handle, owner.id)
        assert {:error, changeset} = Accounts.set_username(owner, handle)
        assert {"is reserved", _} = changeset.errors[:username]
      end

      nearby = "agent_club#{short()}"
      assert Accounts.username_available?(nearby, owner.id)
      assert {:ok, updated} = Accounts.set_username(owner, nearby)
      assert path_of(Addresses.url_for(event(updated, "Meetup"))) == [nearby, "meetup"]
    end

    test "a host with no username gets one from the name they sign with, and the event its title" do
      owner = account(%{"signature_name" => "Zoë Q#{digits()}"})
      refute Accounts.has_username?(owner)

      b = event(owner, "Sam's 40th Birthday!")
      [handle, path] = path_of(Addresses.url_for(b))

      assert path == "sams-40th-birthday"
      assert handle =~ ~r/^zoe_q\d+/
      assert Accounts.get_user(owner.id).username |> String.downcase() == handle
      assert Addresses.resolve(handle, path).id == b.id
    end

    test "a host with nothing to sign with is a host, never their email" do
      owner = account()
      [handle, _] = path_of(Addresses.url_for(event(owner, "Picnic")))
      assert handle =~ ~r/^host/
      refute handle =~ "addr"
    end

    test "a rename moves the address, and the old one still opens the same event" do
      owner = account(%{"username" => "ren#{short()}"})
      b = event(owner, "BBQ")
      [h, "bbq"] = path_of(Addresses.url_for(b))

      rename(b, "Summer BBQ")
      assert path_of(url(b)) == [h, "summer-bbq"]
      assert Addresses.resolve(h, "bbq").id == b.id
      assert Addresses.resolve(h, "summer-bbq").id == b.id
      # And it stays put while the title does.
      assert path_of(url(b)) == [h, "summer-bbq"]

      # Renamed back: the address it already had, not a new suffix.
      rename(b, "BBQ")
      assert path_of(url(b)) == [h, "bbq"]
    end

    test "two events with one name, and a suffix that must still move with its title" do
      owner = account(%{"username" => "two#{short()}"})
      a = event(owner, "BBQ")
      [h, "bbq"] = path_of(Addresses.url_for(a))

      b = event(owner, "BBQ")
      assert path_of(url(b)) == [h, "bbq-2"]
      # A real suffix is fresh: reading it again does not move it.
      assert path_of(url(b)) == [h, "bbq-2"]

      c = event(owner, "BBQ 2024")
      assert path_of(url(c)) == [h, "bbq-2024"]
      rename(c, "BBQ")
      # "bbq-2024" reads like a suffix of "bbq" and is not this title's path.
      assert path_of(url(c)) == [h, "bbq-3"]
      assert Addresses.resolve(h, "bbq").id == a.id
    end

    test "a placeholder title mints nothing and hands out the /e/ link" do
      owner = account(%{"username" => "ph#{short()}"})
      b = event(owner, "Building…")
      assert Addresses.url_for(b) =~ "/e/#{b.share_token}"
      refute Addresses.url_for(b) =~ "#"
      assert Repo.aggregate(from_paths(b.id), :count) == 0
    end

    test "a hidden event has no address and resolves to nothing" do
      owner = account(%{"username" => "hid#{short()}"})
      b = event(owner, "Secret")
      [h, p] = path_of(Addresses.url_for(b))
      {:ok, b} = b |> Autogenesis.Sandbox.Build.visibility_changeset(%{visibility: "hidden"}) |> Repo.update()

      assert Addresses.url_for(b) == ""
      assert Addresses.resolve(h, p) == nil
    end
  end

  describe "handles keep their history" do
    test "an old handle still opens the event, and nobody else can take it" do
      old = "old#{short()}"
      owner = account(%{"username" => old})
      b = event(owner, "Quiz")
      [^old, p] = path_of(Addresses.url_for(b))

      {:ok, _} = Accounts.update_profile(Accounts.get_user(owner.id), %{"username" => "new#{short()}"})
      assert Addresses.resolve(old, p).id == b.id

      other = account()
      refute Accounts.username_available?(old, other.id)
      assert {:error, cs} = Accounts.update_profile(other, %{"username" => old})
      assert Keyword.has_key?(cs.errors, :username)

      # Its holder may take it back.
      assert Accounts.username_available?(old, owner.id)
    end

    test "a handle may not be a word the web origin answers on" do
      owner = account()
      assert {:error, cs} = Accounts.update_profile(owner, %{"username" => "share"})
      assert Keyword.has_key?(cs.errors, :username)
    end
  end

  describe "the custom address" do
    test "is an address on any rung, replaces the handle path, and can be removed" do
      owner = account(%{"username" => "ca#{short()}"})
      b = event(owner, "Poker Night")
      {:ok, _} = Sandbox.set_visibility(b.id, "private", owner.id)
      slug = "poker#{short()}"

      {:ok, b} = Sandbox.set_slug(b.id, slug, owner.id)
      assert Addresses.url_for(b) =~ ~r|^https?://#{slug}\.|

      {:ok, b} = Sandbox.set_slug(b.id, "", owner.id)
      assert b.slug == nil
      assert path_of(Addresses.url_for(b)) |> List.last() == "poker-night"
    end
  end

  describe "the resolve doors" do
    test "an anyone-with-the-link address hands over the join key; invite-only does not" do
      owner = account(%{"username" => "rd#{short()}"})
      b = event(owner, "Open House")
      [h, p] = path_of(Addresses.url_for(b))

      body = build_conn() |> get("/api/v1/public/resolve_address/#{h}/#{p}") |> json_response(200)
      assert body["build_id"] == b.id
      assert body["share_token"] == b.share_token
      assert body["url"] =~ "/#{h}/#{p}"

      {:ok, _} = Sandbox.set_visibility(b.id, "private", owner.id)
      body = build_conn() |> get("/api/v1/public/resolve_address/#{h}/#{p}") |> json_response(200)
      assert body["build_id"] == b.id
      refute Map.has_key?(body, "share_token")

      assert build_conn() |> get("/api/v1/public/resolve_address/#{h}/nope") |> json_response(404)
    end

    test "a bare id never hands over the join key" do
      owner = account(%{"username" => "id#{short()}"})
      b = event(owner, "Walkable")
      body = build_conn() |> get("/api/v1/public/resolve_token/#{b.id}") |> json_response(200)
      refute Map.has_key?(body, "share_token")
    end

    test "the crawler page for an address names the address and sends people to the app" do
      owner = account(%{"username" => "cr#{short()}"})
      b = event(owner, "Garden Party")
      [h, p] = path_of(Addresses.url_for(b))

      html = build_conn() |> get("/share/a/#{h}/#{p}") |> html_response(200)
      assert html =~ "Garden Party"
      assert html =~ ~s(og:url" content="#{Addresses.url_for(b)}")
      assert html =~ "/e/#{b.share_token}"
      refute html =~ "/#/e/"
    end
  end

  describe "telemetry" do
    defp rows(event, where) do
      import Ecto.Query

      from(f in "funnel_events", where: f.event == ^event, select: %{props: f.props, build_id: f.build_id, user_id: f.user_id})
      |> Repo.all()
      |> Enum.filter(where)
    end

    test "an old address is counted as not current, today's as current" do
      owner = account(%{"username" => "tel#{short()}"})
      b = event(owner, "Old Name")
      [h, old] = path_of(url(b))
      rename(b, "New Name")
      [^h, new] = path_of(url(b))

      build_conn() |> get("/api/v1/public/resolve_address/#{h}/#{old}") |> json_response(200)
      build_conn() |> get("/api/v1/public/resolve_address/#{h}/#{new}") |> json_response(200)

      currents =
        rows("address_resolved", &(&1.build_id == b.id and &1.props["via"] == "address"))
        |> Enum.map(& &1.props["current"])
        |> Enum.sort()

      assert currents == [false, true]
    end

    test "an /e/ token link opened in the app is counted as an old link" do
      owner = account(%{"username" => "tok#{short()}"})
      b = event(owner, "Token Night")
      build_conn() |> get("/api/v1/public/resolve_token/#{b.share_token}") |> json_response(200)

      assert [%{props: %{"via" => "token", "current" => false, "resolved" => true}}] =
               rows("address_resolved", &(&1.build_id == b.id))
    end

    test "a username change is counted; a first username is not a change" do
      owner = account()
      {:ok, owner} = Accounts.update_profile(owner, %{"username" => "first#{short()}"})
      assert rows("handle_changed", &(&1.user_id == owner.id)) == []

      {:ok, _} = Accounts.update_profile(owner, %{"username" => "second#{short()}"})
      assert [_] = rows("handle_changed", &(&1.user_id == owner.id))
    end

    test "a minted handle is counted" do
      owner = account()
      _ = url(event(owner, "Minted"))
      assert [%{props: %{"reused" => false}}] = rows("handle_minted", &(&1.user_id == owner.id))
    end
  end

  defp from_paths(build_id) do
    import Ecto.Query
    from(a in "event_addresses", where: a.build_id == ^build_id)
  end
end
