defmodule Autogenesis.MimiIntroTest do
  @moduledoc """
  WHO IS MIMI — the first Mimi-authored delivery a guest gets on an event
  carries one introduction line, and nothing after it does.

  End to end against the database like BlastAudienceTest: a delivery row (and
  a sent email) is what actually reaches somebody. Every "does not carry it"
  sits beside a positive control in the same send, so a send that reached
  nobody, or a line that was never written, cannot pass for a guest who was
  already introduced.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{ActionExecutor, BuildMessages, MimiIntro, Participants, Repo, Sandbox}
  alias Autogenesis.Notifications.Delivery

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email: "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  defp event do
    owner = account("owner")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "tacos", raw_code: @ast, owner_id: owner.id, title: "Taco night"})

    build = Sandbox.get_build!(build.id)
    guest = account("guest")
    other = account("other")
    cohost = account("cohost")

    for u <- [guest, other, cohost], do: Sandbox.add_member(build, u.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{build: build, owner: owner, guest: guest, other: other, cohost: cohost}
  end

  defp send_all(build, message, written_by) do
    action =
      %{"type" => "notify_all", "message" => message}
      |> then(fn a -> if written_by, do: Map.put(a, "written_by", written_by), else: a end)

    ActionExecutor.execute(action, %{}, %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "test"
    })
  end

  # The in-app row a user got for the send whose words contain `marker`.
  defp row(build, user, marker) do
    Repo.all(from(d in Delivery, where: d.build_id == ^build.id and d.user_id == ^user.id))
    |> Enum.filter(&String.contains?(&1.message, marker))
    |> case do
      [d] -> d
      other -> flunk("expected exactly one delivery with #{inspect(marker)} for user #{user.id}, got #{length(other)}")
    end
  end

  defp drain_emails(acc \\ []) do
    receive do
      {:email, email} -> drain_emails([email | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp email_to(emails, address) do
    Enum.filter(emails, fn e -> Enum.any?(e.to, fn {_, a} -> a == address end) end)
  end

  describe "the line" do
    test "names the host and the event, and never an em dash", %{} do
      %{build: build} = event()
      line = MimiIntro.line(build)

      assert line =~ "Taco night"
      assert line =~ "Hi, I'm Mimi"
      refute line =~ "—"
      refute line =~ "phone"
      assert MimiIntro.line(build.id) == line
    end
  end

  describe "Mimi's one-person sends" do
    test "a reminder from the desk is signed as hers, and introduces her once" do
      %{build: build, guest: guest} = event()
      line = MimiIntro.line(build)
      key = to_string(guest.id)

      nudge = fn text ->
        Autogenesis.Manager.run(build, "nudge_send", %{"people" => [%{"key" => key, "name" => "G", "text" => text}]})
      end

      assert {:ok, _} = nudge.("first: you're on salsa")
      first = row(build, guest, "first: you're on salsa")
      assert String.starts_with?(first.message, "Mimi")
      assert String.ends_with?(first.message, "

" <> line)
      assert first.data["written_by"] == "mimi"

      assert {:ok, _} = nudge.("second: still on salsa")
      second = row(build, guest, "second: still on salsa")
      assert String.starts_with?(second.message, "Mimi")
      refute second.message =~ line
    end
  end

  describe "the first Mimi delivery to a guest" do
    test "carries the introduction in its body" do
      %{build: build, guest: guest} = event()
      line = MimiIntro.line(build)

      send_all(build, "first: bring salsa", "mimi")

      d = row(build, guest, "first: bring salsa")
      assert String.starts_with?(d.message, "Mimi")
      assert String.ends_with?(d.message, "\n\n" <> line)
      assert d.data["written_by"] == "mimi"
      assert d.data["mimi_intro"] == true
    end

    test "the second does not, and still arrives signed" do
      %{build: build, guest: guest} = event()
      line = MimiIntro.line(build)

      send_all(build, "first: bring salsa", "mimi")
      send_all(build, "second: bring chips", "mimi")

      d = row(build, guest, "second: bring chips")
      assert String.starts_with?(d.message, "Mimi")
      refute String.contains?(d.message, line)
      assert d.data["written_by"] == "mimi"
      refute Map.has_key?(d.data, "mimi_intro")
    end
  end

  describe "hosts" do
    test "the owner and a co-host never get it, while the guest in the same send does" do
      %{build: build, owner: owner, cohost: cohost, guest: guest} = event()
      line = MimiIntro.line(build)

      send_all(build, "hosts check", "mimi")

      assert String.contains?(row(build, guest, "hosts check").message, line)
      refute String.contains?(row(build, owner, "hosts check").message, line)
      refute String.contains?(row(build, cohost, "hosts check").message, line)

      keys = MimiIntro.introduced(build.id)
      refute MapSet.member?(keys, to_string(owner.id))
      refute MapSet.member?(keys, to_string(cohost.id))
    end
  end

  describe "a host's own words" do
    test "never carry it, and do not spend it" do
      %{build: build, guest: guest} = event()
      line = MimiIntro.line(build)

      send_all(build, "host typed this", nil)

      d = row(build, guest, "host typed this")
      refute String.contains?(d.message, line)
      refute Map.has_key?(d.data, "written_by")
      assert MimiIntro.introduced(build.id) == MapSet.new()

      # Positive control: Mimi's first words to the same guest still introduce.
      # The line is read again: an account email names the event by its
      # address (UX-AUDIT-2 H2), and giving the host an address can settle
      # the name the introduction uses.
      send_all(build, "mimi after host", "mimi")
      assert String.contains?(row(build, guest, "mimi after host").message, MimiIntro.line(Sandbox.get_build!(build.id)))
    end
  end

  describe "durable" do
    test "a guest recorded by an earlier boot is not introduced again; one who is not, is" do
      %{build: build, guest: guest, other: other} = event()
      line = MimiIntro.line(build)

      # What a previous process left behind – nothing in memory, only the row.
      Sandbox.Store.put_quiet(build.id, MimiIntro.row(), %{"keys" => [to_string(guest.id)]})

      send_all(build, "after restart", "mimi")

      refute String.contains?(row(build, guest, "after restart").message, line)
      assert String.contains?(row(build, other, "after restart").message, line)

      stored = Repo.get_by!(Sandbox.Store, build_id: build.id, key: MimiIntro.row())
      assert to_string(guest.id) in stored.value["keys"]
      assert to_string(other.id) in stored.value["keys"]
    end
  end

  describe "a guest without an account" do
    test "the first email carries it in the body and never the subject; the second does not" do
      %{build: build} = event()
      line = MimiIntro.line(build)
      address = "p-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      token = "guest:" <> Ecto.UUID.generate()
      {:ok, _} = Participants.upsert(build.id, token, %{"name" => "Priya", "email" => address})
      drain_emails()

      send_all(build, "email one", "mimi")
      [first] = email_to(drain_emails(), address)
      assert first.text_body =~ line
      refute first.subject =~ "Hi, I'm Mimi"
      assert MapSet.member?(MimiIntro.introduced(build.id), token)

      send_all(build, "email two", "mimi")
      [second] = email_to(drain_emails(), address)
      assert second.text_body =~ "email two"
      refute second.text_body =~ line
    end
  end

  describe "the chat" do
    test "the first Mimi post carries the line in meta; the next does not, across a fresh read" do
      %{build: build} = event()
      line = MimiIntro.line(build)

      {:ok, first} = BuildMessages.post_as_mimi(build.id, "It might rain – bring a jacket.")
      assert first.meta["intro"] == line
      assert BuildMessages.payload(first).meta["intro"] == line

      {:ok, second} = BuildMessages.post_as_mimi(build.id, "Still on for 6.")
      refute Map.has_key?(second.meta || %{}, "intro")

      assert %{"chat_at" => _} = Repo.get_by!(Sandbox.Store, build_id: build.id, key: MimiIntro.row()).value
    end

    test "the chat's introduction does not introduce anybody's inbox" do
      %{build: build, guest: guest} = event()
      line = MimiIntro.line(build)

      {:ok, _} = BuildMessages.post_as_mimi(build.id, "Chat first.")
      send_all(build, "push after chat", "mimi")

      assert String.contains?(row(build, guest, "push after chat").message, line)
    end
  end

  describe "a correction" do
    test "keeps the introduction on the copy that carried it" do
      %{build: build, guest: guest} = event()
      line = MimiIntro.line(build)
      bid = Autogenesis.SentMessages.new_id()

      Autogenesis.AutomationLog.record("broadcast", %{
        build_id: build.id,
        user_id: build.owner_id,
        detail: %{"message" => "orig words", "broadcast_id" => bid, "written_by" => "mimi"}
      })

      ActionExecutor.execute(
        %{"type" => "notify_all", "message" => "orig words", "written_by" => "mimi", "broadcast_id" => bid},
        %{},
        %{"caller_id" => build.owner_id, "build_id" => build.id, "is_owner" => true, "automation" => true, "suppress_triggers" => true}
      )

      assert String.contains?(row(build, guest, "orig words").message, line)

      case Autogenesis.SentMessages.edit(build.id, build.owner_id, bid, "fixed words") do
        {:ok, _} ->
          d = row(build, guest, "fixed words")
          # Re-read: see "a host's own words" on why the host's name can settle.
          assert String.ends_with?(d.message, "\n\n" <> MimiIntro.line(Sandbox.get_build!(build.id)))

        other ->
          flunk("the edit did not apply: #{inspect(other)}")
      end
    end
  end
end
