defmodule Autogenesis.DomainDoorTest do
  @moduledoc """
  "ANYONE AT LINCOLN.EDU" (TEAMS-PLAN §1, Sep 29 2026), against the database.

  Pinned here:

    * which domains a host may offer – proven addresses only, never free mail –
      and the subdomain rule;
    * the switch: only a host, only onto a domain they are at, the domain kept;
    * the join: an account at the domain with the address is in, one that is
      not (or has no address) is refused and told which door it is, and the
      refusal says nothing to somebody without the address;
    * a guest: the code, the invitation it earns, coming back by the address,
      and the door closing behind them when the host goes invite-only;
    * the keep-them question counts only the people the door stops admitting;
    * the HTTP doors refuse without the event's address.

  `:auto` sandbox like the other DB suites.
  """
  use ExUnit.Case

  import Phoenix.ConnTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{DomainDoor, DoorCodes, Participants, Repo, Sandbox, Visibility}
  alias Autogenesis.Accounts.User
  alias AutogenesisWeb.BuildChannel.{Access, Support}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  # An account signed up with `email`, confirmed unless told otherwise.
  defp account(email, opts \\ []) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: email})

    if Keyword.get(opts, :confirmed, true) do
      u |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
    else
      u
    end
  end

  defp school, do: "lincoln#{uniq()}.edu"

  defp event(owner) do
    {:ok, build} = Sandbox.create_build(%{prompt: "a school fair", raw_code: @ast, owner_id: owner.id, title: "Spring fair"})
    Sandbox.get_build!(build.id)
  end

  defp on_door(build, owner, domain) do
    {:ok, b} = Sandbox.set_visibility(build.id, "domain", owner.id, domain: domain)
    b
  end

  describe "which domains a host may offer" do
    test "a proven address at a school counts; free mail and unconfirmed addresses do not" do
      d = school()
      teacher = account("ms.rivera.#{uniq()}@#{d}")
      assert DomainDoor.domains_for(teacher) == [d]

      gmail = account("sam#{uniq()}@gmail.com")
      assert DomainDoor.domains_for(gmail) == []

      unconfirmed = account("x#{uniq()}@#{school()}", confirmed: false)
      assert DomainDoor.domains_for(unconfirmed) == []

      # A second, verified address at work is offered too.
      {:ok, _} = Autogenesis.Accounts.add_verified_email(gmail, "sam#{uniq()}@#{d}", "registration")
      assert DomainDoor.domains_for(Repo.get!(User, gmail.id)) == [d]
    end

    test "free mail is recognised by family and country, a school's subdomain is not" do
      assert DomainDoor.free?("yahoo.co.uk")
      assert DomainDoor.free?("hotmail.fr")
      assert DomainDoor.free?("outlook.com.au")
      refute DomainDoor.free?("live.lincoln.edu")
      refute DomainDoor.free?("acme.com")
    end

    test "subdomains are at the domain; a lookalike is not" do
      assert DomainDoor.at?("kid@students.lincoln.edu", "lincoln.edu")
      assert DomainDoor.at?("T@Lincoln.EDU", "lincoln.edu")
      refute DomainDoor.at?("kid@notlincoln.edu", "lincoln.edu")
      refute DomainDoor.at?("kid@lincoln.edu.evil.com", "lincoln.edu")
    end
  end

  describe "the host's switch" do
    test "a host opens it to their own domain; never to one they are not at" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = event(teacher)

      assert {:ok, b} = Sandbox.set_visibility(build.id, "domain", teacher.id, domain: d)
      assert b.visibility == "domain" and b.door_domain == d

      assert {:error, _} = Sandbox.set_visibility(build.id, "domain", teacher.id, domain: "harvard.edu")
      assert Sandbox.get_build!(build.id).door_domain == d
    end

    test "a co-host with no address there may keep the event's domain but not pick one" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      helper = account("h#{uniq()}@gmail.com")
      build = event(teacher)
      :ok = Sandbox.add_member(build, helper.id, "invite")
      Sandbox.set_cohost(build.id, helper.id, true)

      {:ok, _} = Sandbox.set_visibility(build.id, "link", teacher.id)
      {:ok, _} = Sandbox.set_visibility(build.id, "domain", teacher.id, domain: d)
      {:ok, _} = Sandbox.set_visibility(build.id, "private", helper.id)
      # Back onto the door the event already names.
      assert {:ok, %{visibility: "domain", door_domain: ^d}} = Sandbox.set_visibility(build.id, "domain", helper.id)
    end
  end

  describe "the join" do
    test "an account at the domain with the address is in; others are refused and told the door" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)

      student = account("s#{uniq()}@students.#{d}")
      assert {:ok, _, :authed} = Support.fetch_authorized(build.id, student.id, build.share_token)
      assert Visibility.viewer_tier("domain", :authed) == "external"

      outsider = account("o#{uniq()}@gmail.com")
      assert {:error, :denied} = Support.fetch_authorized(build.id, outsider.id, build.share_token)
      assert %{door: %{"kind" => "domain", "domain" => ^d}} = Access.door_of(build.id, build.share_token)

      # Without the event's address: no door, nothing said.
      assert {:error, :denied} = Support.fetch_authorized(build.id, student.id, nil)
      assert Access.door_of(build.id, "nope") == %{}
    end

    test "an account that takes part stays in while at the domain, and not once the host goes invite-only" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)
      student = account("s#{uniq()}@#{d}")

      assert :ok = Sandbox.record_participation(build, student.id)
      assert Sandbox.admitted_member?(build, student.id)

      {:ok, closed} = Sandbox.set_visibility(build.id, "private", teacher.id)
      refute Sandbox.admitted_member?(closed, student.id)
    end

    test "an outsider cannot take part on the domain door" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)
      outsider = account("o#{uniq()}@gmail.com")
      assert {:error, :not_admitted} = Sandbox.add_member(build, outsider.id, "link")
    end
  end

  describe "a guest with no account" do
    test "the code earns an invitation that opens the event, and the device comes back by the address" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)
      address = "kid#{uniq()}@students.#{d}"

      assert {:ok, hint} = DoorCodes.send_code(build, address, "Jo")
      assert hint =~ "•••@students."

      # The code was mailed; read it back through the store the way verify does
      # by trying every code would be absurd, so seed a known one.
      code = "123456"
      seed_code(build, address, code, "Jo")

      assert {:error, :wrong_code} = DoorCodes.verify(build, address, "000000")
      assert {:ok, invite} = DoorCodes.verify(build, address, code)
      # Spent.
      assert {:error, :no_code} = DoorCodes.verify(build, address, code)

      p = Participants.get_by_claim_code(build.id, invite)
      assert p.source == "domain" and p.name == "Jo"

      # The invitation opens the event for a device with no identity yet…
      assert {:ok, _, :guest} = Access.authorize_join(build.id, nil, "guest:dev1", invite, build.share_token)
      # …and once the place is bound to the device, the address alone does.
      {:ok, _} = Participants.claim(build.id, invite, "guest:dev1")
      assert {:ok, _, :guest} = Access.authorize_join(build.id, nil, "guest:dev1", nil, build.share_token)
      assert {:error, :denied} = Access.authorize_join(build.id, nil, "guest:other", nil, build.share_token)

      # Invite-only closes the door behind them (they came by it).
      {:ok, _} = Sandbox.set_visibility(build.id, "private", teacher.id)
      assert {:error, :denied} = Access.authorize_join(build.id, nil, "guest:dev1", nil, build.share_token)
      assert [%{"kind" => "participant"}] = Sandbox.link_participants(build.id)
    end

    test "an address outside the domain, or one with an account, gets no code" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)

      assert {:error, :not_at_domain} = DoorCodes.send_code(build, "kid@gmail.com", "Jo")
      member = account("m#{uniq()}@#{d}")
      assert {:error, :has_account} = DoorCodes.send_code(build, member.email, "M")
      assert {:error, :no_name} = DoorCodes.send_code(build, "kid#{uniq()}@#{d}", "  ")
    end

    test "five wrong codes spend it" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)
      address = "kid#{uniq()}@#{d}"
      seed_code(build, address, "111111", "Jo")

      for _ <- 1..5, do: assert({:error, :wrong_code} = DoorCodes.verify(build, address, "000000"))
      assert {:error, :too_many_tries} = DoorCodes.verify(build, address, "111111")
    end
  end

  describe "moving between doors" do
    test "going from the link to the domain asks only about the people not at the domain" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = event(teacher)
      {:ok, _} = Sandbox.set_visibility(build.id, "link", teacher.id)
      build = Sandbox.get_build!(build.id)

      at = account("a#{uniq()}@#{d}")
      away = account("b#{uniq()}@gmail.com")
      :ok = Sandbox.record_participation(build, at.id)
      :ok = Sandbox.record_participation(build, away.id)

      on_door(build, teacher, d)
      keys = Sandbox.link_participants(build.id) |> Enum.map(& &1["key"])
      assert keys == [to_string(away.id)]
    end

    test "Run it again keeps the door and its domain" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)
      assert Enum.member?(Autogenesis.Reuse.carries(build)["kept"], "Anyone at #{d}")
    end
  end

  describe "the HTTP doors" do
    test "refuse without the event's address, and answer the masked address with it" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)
      address = "kid#{uniq()}@#{d}"

      conn = post(build_conn(), "/api/v1/public/door/code", %{"build_id" => build.id, "share_token" => "wrong", "email" => address, "name" => "Jo"})
      assert json_response(conn, 404)["reason"] == "not_door"

      conn = post(build_conn(), "/api/v1/public/door/code", %{"build_id" => build.id, "share_token" => build.share_token, "email" => address, "name" => "Jo"})
      assert json_response(conn, 200)["email_hint"] =~ "@#{d}"

      seed_code(build, address, "424242", "Jo")

      conn = post(build_conn(), "/api/v1/public/door/verify", %{"build_id" => build.id, "share_token" => build.share_token, "email" => address, "code" => "424 242"})
      assert is_binary(json_response(conn, 200)["invite"])
    end

    test "the address resolver hands the token over for the domain door" do
      d = school()
      teacher = account("t#{uniq()}@#{d}")
      build = teacher |> event() |> on_door(teacher, d)
      assert AutogenesisWeb.PublicController.address_payload(build)["share_token"] == build.share_token
    end
  end

  # The code is random; tests replace the row `send_code` wrote with a known
  # one, hashed exactly as DoorCodes does (through its own verify path).
  defp seed_code(build, email, code, name) do
    key = "door:" <> (:crypto.hash(:sha256, email) |> Base.url_encode64(padding: false) |> binary_part(0, 22))
    h = :crypto.hash(:sha256, "door v1|#{build.id}|#{email}|#{code}") |> Base.encode16(case: :lower)

    Sandbox.Store.put_quiet(build.id, key, %{
      "h" => h,
      "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "tries" => 0,
      "name" => name
    })
  end
end
