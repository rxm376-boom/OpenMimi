defmodule Autogenesis.AlertsRowTest do
  @moduledoc """
  WHAT AN ALERTS ROW IS MADE OF — the event's name, and where it may appear.

  Reported from the alerts timeline: every row read "<event>: <sentence>" with
  a chip beside it saying the literal word "Page". Two defects meeting.

    * The name was IN THE SENTENCE because the push needed it there — and the
      push did not, because `dispatch(:push, …)` builds a TITLE and a BODY and
      `HostNotify` was handing the same string to both. One push showing one
      sentence twice, and an in-app row showing the name twice.

    * The chip said "Page" because the client resolved the name itself, by
      scanning a launcher list that does not hold every build, with a
      placeholder word for the miss. A fact the server knows, re-derived by a
      client that half-knows it.

  So the name travels as a FIELD, once, and the sentence never carries it.
  """
  use ExUnit.Case

  alias Autogenesis.{Notifications, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{email: "alerts-#{unique()}@example.com"})

    user
  end

  defp event(owner, title) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "p",
        raw_code: @ast,
        owner_id: owner.id,
        title: title
      })

    build
  end

  describe "titles travel with the row" do
    test "one query answers a whole page of rows" do
      owner = account()
      a = event(owner, "Band Practice")
      b = event(owner, "Bake Sale")

      titles = Sandbox.titles_for_builds([a.id, b.id])

      assert titles[a.id] == "Band Practice"
      assert titles[b.id] == "Bake Sale"
    end

    test "nils and duplicates are tolerated, because a delivery list has both" do
      # A delivery with no event behind it carries a nil build_id, and several
      # rows about the SAME event is the common case on a busy timeline.
      owner = account()
      a = event(owner, "Band Practice")

      titles = Sandbox.titles_for_builds([a.id, nil, a.id, nil])

      assert titles == %{a.id => "Band Practice"}
    end

    test "an id that no longer exists is simply absent" do
      # A deleted event's deliveries outlive it. Absent means the row drops
      # its chip, which is the honest answer — never a placeholder.
      assert Sandbox.titles_for_builds([-1]) == %{}
    end

    test "an empty list costs nothing" do
      assert Sandbox.titles_for_builds([]) == %{}
      assert Sandbox.titles_for_builds([nil]) == %{}
    end
  end

  describe "the sentence never carries the event's name" do
    test "a host push persists the headline exactly as given" do
      # THE COMPOSITION, not the helper: what matters is the row that lands in
      # the timeline. `display_text` (the push's TITLE) is where the event's
      # name goes now, and `message` — this — is the sentence alone.
      owner = account()
      build = event(owner, "Band Practice")

      Autogenesis.HostNotify.hosts(build, "I'll be watching for: kept going", %{
        "kind" => "concerns",
        "open" => "desk"
      })

      [delivery | _] = Notifications.list_recent(owner.id, nil, 5)

      assert delivery.message == "I'll be watching for: kept going"
      refute delivery.message =~ "Band Practice"
      assert delivery.build_id == build.id
    end

    test "the row can still be labelled, from the field rather than the text" do
      owner = account()
      build = event(owner, "Bake Sale")

      Autogenesis.HostNotify.hosts(build, "a number reached", %{"kind" => "concerns"})

      [delivery | _] = Notifications.list_recent(owner.id, nil, 5)
      titles = Sandbox.titles_for_builds([delivery.build_id])

      # Together these are exactly what the card draws: the name in the chip,
      # the sentence in the body, and neither one saying the other's half.
      assert titles[delivery.build_id] == "Bake Sale"
      assert delivery.message == "a number reached"
    end
  end
end
