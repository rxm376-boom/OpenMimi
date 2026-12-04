defmodule Autogenesis.ChatDeliveryTest do
  @moduledoc """
  Who a chat message reaches when they are not looking. The decisions are pure
  functions over plain data, so they are pinned here without a mailer or FCM;
  each rule is held by a MIRRORED PAIR that must flip on the one input it names.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ChatDelivery
  alias Autogenesis.BuildMessages.Message

  defp targets(overrides) do
    ChatDelivery.push_targets(
      Map.merge(
        %{accounts: [1, 2, 3], sender_key: "1", sender_host?: false, muted: MapSet.new(), crowd?: false},
        overrides
      )
    )
  end

  defp msg(id, sender, body \\ "hi") do
    base = %Message{id: id, body: body, build_id: 9}

    case sender do
      uid when is_integer(uid) -> %{base | user_id: uid}
      token when is_binary(token) -> %{base | actor_token: token, actor_name: "Guest #{token}"}
    end
  end

  describe "push_targets/1" do
    test "everyone in the audience but the sender" do
      assert targets(%{}) == [2, 3]
    end

    test "a muted person is skipped, and only them" do
      assert targets(%{muted: MapSet.new(["3"])}) == [2]
      assert targets(%{muted: MapSet.new(["99"])}) == [2, 3]
    end

    test "a participant sender pushes to every account" do
      assert targets(%{sender_key: "tok-abc"}) == [1, 2, 3]
    end

    test "in a crowd a guest's message pushes to nobody, a host's to everyone" do
      assert targets(%{crowd?: true, sender_host?: false}) == []
      assert targets(%{crowd?: true, sender_host?: true}) == [2, 3]
    end
  end

  describe "unseen/3" do
    # REACH (Sep 2026): Mimi's chat posts reach people like anyone's — except
    # the change notice, which `Announce` already sent to everyone directly.
    # A mirrored pair: the same Mimi post flips on its kind alone.
    test "newer than the baseline, never your own, never a notice already sent, oldest first" do
      fact = %{msg(13, "mimi") | kind: "room:rsvp"}
      notice = %{msg(14, "mimi") | kind: "room:announce"}
      messages = [msg(12, "tok-b"), msg(10, 2), msg(11, "tok-a"), fact, notice]

      assert Enum.map(ChatDelivery.unseen(messages, "tok-a", 0), & &1.id) == [10, 12, 13]
      assert Enum.map(ChatDelivery.unseen(messages, "tok-a", 10), & &1.id) == [12, 13]
    end

    test "only Mimi's lines whose news went out by its own route count as told elsewhere" do
      assert ChatDelivery.told_elsewhere?(%{msg(1, "mimi") | kind: "room:announce"})
      refute ChatDelivery.told_elsewhere?(%{msg(1, "mimi") | kind: "room:rsvp"})
      refute ChatDelivery.told_elsewhere?(%{msg(1, "tok-a") | kind: "room:announce"})
    end

    # ONE DELIVERY RULE (Sep 19 2026): the photo notice and the weather
    # heads-up already reached people, so their chat copies stay quiet; the
    # date being set and a new round opening ARE the notification.
    test "the photo and forecast lines are sent elsewhere; the date and the round are not" do
      for kind <- ~w(archive conditions) do
        assert ChatDelivery.told_elsewhere?(%{msg(1, "mimi") | kind: "room:" <> kind}), kind
      end

      for kind <- ~w(poll epochs claims) do
        refute ChatDelivery.told_elsewhere?(%{msg(1, "mimi") | kind: "room:" <> kind}), kind
      end
    end

    test "a host's plain Mimi post (no room kind) is never told elsewhere" do
      refute ChatDelivery.told_elsewhere?(msg(1, "mimi"))
    end
  end

  describe "speaks_for_event?/2" do
    # A crowd still hears the event: Mimi's words pass the crowd rule the way a
    # host's do, and a guest's do not. Mirrored on the sender alone.
    test "a host and Mimi speak for the event; a guest does not" do
      assert ChatDelivery.speaks_for_event?(msg(1, 7), [7])
      assert ChatDelivery.speaks_for_event?(msg(1, "mimi"), [7])
      refute ChatDelivery.speaks_for_event?(msg(1, 8), [7])
      refute ChatDelivery.speaks_for_event?(msg(1, "tok-a"), [7])
    end

    test "the baseline is exclusive — the message you last read is not pending" do
      messages = [msg(10, 2)]

      assert ChatDelivery.unseen(messages, "5", 9) != []
      assert ChatDelivery.unseen(messages, "5", 10) == []
    end
  end

  describe "email_due?/3" do
    @now ~U[2026-09-12 12:00:00Z]

    test "never emailed is always due" do
      assert ChatDelivery.email_due?(%{}, @now, 3600)
    end

    test "flips exactly at the cooldown" do
      just_inside = %{"at" => DateTime.to_iso8601(DateTime.add(@now, -3599))}
      at_edge = %{"at" => DateTime.to_iso8601(DateTime.add(@now, -3600))}

      refute ChatDelivery.email_due?(just_inside, @now, 3600)
      assert ChatDelivery.email_due?(at_edge, @now, 3600)
    end
  end

  describe "digest_body/1" do
    test "the last four lines, with a count of what came before" do
      pending = for i <- 1..6, do: msg(i, "tok-#{i}", "line #{i}")
      body = ChatDelivery.digest_body(pending)

      assert body =~ "…and 2 earlier"
      assert body =~ "Guest tok-3: line 3"
      assert body =~ "Guest tok-6: line 6"
      refute body =~ "line 2"
    end

    test "no earlier-count line when everything fits" do
      refute ChatDelivery.digest_body([msg(1, "tok-1", "only")]) =~ "earlier"
    end
  end
end
