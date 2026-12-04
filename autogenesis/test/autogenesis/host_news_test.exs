defmodule Autogenesis.HostNewsTest do
  @moduledoc """
  HOST NEWS (Sep 2026) — the host hears what people do on their event: an
  invite accepted, an invite code claimed, an answer, a guestbook signature, a
  sticker. Before this every one of them reached nobody who was not looking.

  Pinned: the words (pure), that the actor is never told about their own
  doing, that a host's switch in "Runs by itself" stops it, and that a batch
  of answers is one line.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{HostNews, Repo, Sandbox}

  describe "rsvp_line/4 (pure)" do
    test "one answer reads as a sentence about that person" do
      build = %{title: "Game night"}
      row = fn key, status -> %{member_key: key, status: status} end
      names = %{"1" => "Sam", "2" => "Ana", "3" => "Lee", "4" => "Kit"}

      assert HostNews.rsvp_line(build, [row.("1", "going")], names, %{}) == "Sam is coming to Game night"
      assert HostNews.rsvp_line(build, [row.("1", "maybe")], names, %{}) == "Sam might come to Game night"
      assert HostNews.rsvp_line(build, [row.("1", "no")], names, %{}) == "Sam can't make it to Game night"
    end

    test "a batch is one line, grouped by answer, with the headcount" do
      build = %{title: "Game night"}
      rows = [%{member_key: "1", status: "going"}, %{member_key: "2", status: "going"}, %{member_key: "3", status: "no"}]
      names = %{"1" => "Sam", "2" => "Ana", "3" => "Lee"}

      assert HostNews.rsvp_line(build, rows, names, %{headcount: 12}) ==
               "3 new answers on Game night – Sam and Ana are coming, Lee can't make it · 12 going"
    end
  end

  describe "on an event" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      register = fn tag ->
        {:ok, u} =
          Autogenesis.Accounts.register_user(%{
            email: "news-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
          })

        u
      end

      owner = register.("owner")

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "news",
          raw_code: Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Guestbook"}]}}}),
          owner_id: owner.id,
          title: "Game night",
          icon: "🎲"
        })

      {:ok, build: Sandbox.get_build!(build.id), owner: owner, register: register}
    end

    defp messages(build_id, uid) do
      Repo.all(from d in "notification_deliveries", where: d.build_id == ^build_id and d.user_id == ^uid, select: d.message)
    end

    test "a guestbook signature reaches the host with its words, not the signer", %{build: build, owner: owner, register: register} do
      cohost = register.("cohost")
      Repo.insert!(%Autogenesis.Sandbox.Collaborator{build_id: build.id, user_id: cohost.id, cohost: true})

      HostNews.signed(build, cohost.id, "Kit", "What a night!")

      assert messages(build.id, owner.id) == ["Kit signed the guestbook on Game night: “What a night!”"]
      assert messages(build.id, cohost.id) == []
    end

    test "the host's switch stops it", %{build: build, owner: owner} do
      assert {:ok, _} = HostNews.set_on(build.id, "guestbook", false)
      HostNews.signed(build, "guest:abc", "Kit", "Hi")
      assert messages(build.id, owner.id) == []
    end

    test "an accepted invite reaches whoever sent it", %{build: build, owner: owner, register: register} do
      friend = register.("friend")

      HostNews.invite_accepted(%{build_id: build.id, sender_id: owner.id, receiver_id: friend.id, as_cohost: true})

      assert [line] = messages(build.id, owner.id)
      assert line =~ "will co-host Game night"
    end

    test "answers settle into one line, leaving out what a host set", %{build: build, owner: owner} do
      Sandbox.Store.put_quiet(build.id, "host_news", %{"rsvps_at" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), -60, :second))})

      {:ok, _} = Autogenesis.Rsvps.set(build.id, "guest:a", %{"status" => "going"})
      {:ok, _} = Autogenesis.Rsvps.set(build.id, "guest:b", %{"status" => "no"})
      {:ok, _} = Autogenesis.Rsvps.set(build.id, "guest:c", %{"status" => "going"}, to_string(owner.id))

      HostNews.settle(build.id, "rsvps")

      assert [line] = messages(build.id, owner.id)
      assert line =~ "2 new answers on Game night"
      assert line =~ "can't make it"

      # Settled: a second pass has nothing new to say.
      HostNews.settle(build.id, "rsvps")
      assert length(messages(build.id, owner.id)) == 1
    end

    # WALK-LOG journey 4: one arrival was two lines – "joined by the link" and
    # "…is coming". The answer's line covers whoever answered.
    test "a link join that also answered is told once, by the answer", %{build: build, owner: owner} do
      {:ok, _} = Autogenesis.Rsvps.set(build.id, "guest:a", %{"status" => "going"})
      Sandbox.Store.put_quiet(build.id, "host_news", %{"link_joins" => ["guest:a", "guest:b"]})

      HostNews.settle(build.id, "link_joins")

      assert [line] = messages(build.id, owner.id)
      assert line =~ "joined Game night by the link"
      refute line =~ "2 people"
    end

    test "with answers switched off, the join line still names everyone", %{build: build, owner: owner} do
      assert {:ok, _} = HostNews.set_on(build.id, "rsvps", false)
      {:ok, _} = Autogenesis.Rsvps.set(build.id, "guest:a", %{"status" => "going"})
      Sandbox.Store.put_quiet(build.id, "host_news", %{"link_joins" => ["guest:a", "guest:b"]})

      HostNews.settle(build.id, "link_joins")

      assert [line] = messages(build.id, owner.id)
      assert line =~ "2 people joined Game night by the link"
    end

    test "stickers are counted and told without a name", %{build: build, owner: owner} do
      HostNews.sticker_added(build, "guest:a", "🎉")
      HostNews.sticker_added(build, "guest:b", "🔥")
      HostNews.settle(build.id, "stickers")

      assert [line] = messages(build.id, owner.id)
      assert line =~ "2 new stickers on Game night"
      refute line =~ "guest"
    end

    test "rows show only what the page can produce", %{build: build} do
      ids = build |> HostNews.rows() |> Enum.map(& &1.id)
      assert "news:guestbook" in ids
      assert "news:rsvps" in ids
      refute "news:stickers" in ids
    end
  end
end
