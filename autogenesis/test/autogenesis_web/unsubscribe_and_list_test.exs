defmodule AutogenesisWeb.UnsubscribeAndListTest do
  @moduledoc """
  UX-AUDIT M9 and M6, where they meet the outside world.

    * M9 — the unsubscribe link ASKS before it acts (a mail scanner opens every
      link and used to unsubscribe guests by doing so), offers "just the chat"
      as well as "everything", and a mail client's RFC 8058 one-click POST
      takes the narrow reading of the link it came from.
    * The sending domain — every list email carries the one-click headers
      Gmail and Yahoo require of a bulk sender.
    * M6 — the host's guest list as a spreadsheet, from the platform's own
      records.
  """
  use ExUnit.Case

  import Phoenix.ConnTest

  alias Autogenesis.{ChatDelivery, GuestList, Participants, Repo, Rsvps, Sandbox}

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "ul-owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "unsubscribe",
        raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}}),
        owner_id: owner.id,
        title: "Quiz league",
        icon: "🧠"
      })

    token = "ul-tok-#{System.unique_integer([:positive])}"
    {:ok, p} = Participants.upsert(build.id, token, %{"name" => "Ana Vale", "email" => "ana-#{token}@example.com"})

    {:ok, build: Sandbox.get_build!(build.id), p: p}
  end

  describe "the guest unsubscribe link" do
    test "opening it changes nothing – it asks", %{p: p} do
      link = Participants.unsubscribe_token(p)
      html = build_conn() |> get("/u/#{link}?c=chat") |> html_response(200)

      assert html =~ "Just the chat messages"
      assert html =~ "All emails from Quiz league"
      refute Participants.get(p.build_id, p.token).email_opt_out
      refute MapSet.member?(ChatDelivery.chat_mail_off_keys(p.build_id), p.token)
    end

    test "choosing the chat stops only the chat", %{p: p} do
      link = Participants.unsubscribe_token(p)
      build_conn() |> post("/u/#{link}", %{"scope" => "chat"}) |> html_response(200)

      assert MapSet.member?(ChatDelivery.chat_mail_off_keys(p.build_id), p.token)
      refute Participants.get(p.build_id, p.token).email_opt_out, "the reminders were switched off with the chat"
    end

    test "a mail client's one-click from a chat digest stops the chat, not everything", %{p: p} do
      link = Participants.unsubscribe_token(p)
      build_conn() |> post("/u/#{link}?c=chat", %{"List-Unsubscribe" => "One-Click"}) |> html_response(200)

      assert MapSet.member?(ChatDelivery.chat_mail_off_keys(p.build_id), p.token)
      refute Participants.get(p.build_id, p.token).email_opt_out
    end

    test "choosing everything is everything", %{p: p} do
      link = Participants.unsubscribe_token(p)
      build_conn() |> post("/u/#{link}", %{"scope" => "all"}) |> html_response(200)

      assert Participants.get(p.build_id, p.token).email_opt_out
    end

    test "a forged link reads the same as an expired one" do
      assert build_conn() |> get("/u/nonsense") |> html_response(200) =~ "Link expired"
      assert build_conn() |> post("/u/nonsense", %{"scope" => "all"}) |> html_response(200) =~ "Link expired"
    end
  end

  describe "the sending domain" do
    test "a list email carries the one-click unsubscribe headers" do
      {:ok, email} =
        Autogenesis.Accounts.UserNotifier.deliver_participant_notification(
          "guest@example.com",
          "Quiz league: 3 new messages",
          "Hello.",
          "https://api.example.com/u/tok?c=chat"
        )

      assert email.headers["List-Unsubscribe"] == "<https://api.example.com/u/tok?c=chat>"
      assert email.headers["List-Unsubscribe-Post"] == "List-Unsubscribe=One-Click"
    end
  end

  describe "the guest list (M6)" do
    test "one row per answer, with the facts a caterer and a door need", %{build: build, p: p} do
      {:ok, _} =
        Rsvps.set(build.id, p.token, %{
          "status" => "going",
          "plus_ones" => 1,
          "needs" => %{"dietary" => ["vegan", "nut_allergy"]},
          "note" => "=cmd()"
        })

      {filename, csv} = GuestList.csv(build)

      assert filename == "quiz-league-guest-list.csv"
      [header, row] = String.split(csv, "\r\n")
      assert header =~ "Name,Answer,Party size"
      assert row =~ "Ana Vale"
      assert row =~ "Going"
      assert row =~ ",2,"
      assert row =~ "Vegan, Nut allergy"
      assert row =~ p.email, "a link guest's address is the host's to have"
      # A cell that would run as a spreadsheet formula is neutralised.
      assert row =~ "'=cmd()"
    end

    test "an answer waiting on the host says so", %{build: build, p: p} do
      {:ok, _} = Rsvps.set(build.id, p.token, %{"status" => "going", "approval" => "pending"})
      {_, csv} = GuestList.csv(build)
      assert csv =~ "Going (waiting for you)"
    end
  end
end
