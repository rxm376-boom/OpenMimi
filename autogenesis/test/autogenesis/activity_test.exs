defmodule Autogenesis.ActivityTest do
  use ExUnit.Case, async: true

  alias Autogenesis.Activity
  alias Autogenesis.Notifications.Delivery

  defp d(attrs), do: struct(Delivery, Map.merge(%{data: %{}, topic: "lifecycle", rule_id: nil, message: "x"}, attrs))

  describe "which deliveries survive" do
    test "a push the log already carries is dropped; one it does not is kept" do
      kept =
        Activity.keep([
          d(%{id: 1, data: %{"kind" => "care_sent"}}),
          d(%{id: 2, data: %{"kind" => "manager_acted"}}),
          d(%{id: 3, data: %{"kind" => "rsvps"}}),
          d(%{id: 4, data: %{"kind" => "concerns"}}),
          d(%{id: 5, data: %{"kind" => "rsvp_request"}})
        ])

      assert Enum.map(kept, & &1.id) == [4, 5]
    end

    test "an alert firing and an automation's log mirror are the log's, by shape" do
      assert Activity.keep([d(%{id: 1, rule_id: 9}), d(%{id: 2, topic: "automation"})]) == []
    end

    test "a kind nobody has classified is KEPT, never silently lost" do
      assert [%{id: 7}] = Activity.keep([d(%{id: 7, data: %{"kind" => "brand_new_thing"}})])
    end

    test "the two sides of the table never overlap" do
      %{logged: logged, own: own} = Activity.delivery_kinds()
      assert MapSet.disjoint?(MapSet.new(logged), MapSet.new(own))
    end

    test "every kind the host door sends today is classified on one side" do
      # HostNotify callers, read off the source: care, manager, shape, builds,
      # host_news, lifecycle_sweeper, archive_activity, words, build_channel.
      sent = ~w(concerns care_sent manager_acted nudge waitlist_let_in manager_shaped invite_accepted
                member_joined guestbook rsvps stickers blast_suggested manager_brief rsvp_closed
                auto_chase_sent archive_nudge archive_activity words_test rsvp_request spot_opened
                rsvp_approved host_acted)

      %{logged: logged, own: own} = Activity.delivery_kinds()
      assert Enum.reject(sent, &(&1 in logged or &1 in own)) == []
    end
  end

  describe "one list" do
    test "newest first across both sources, whatever format the time came in" do
      log = Activity.from_log(%{"at" => "2026-09-14 10:00:00Z", "kind" => "care", "auto" => true, "summary" => "Mimi told the group"})
      push = Activity.from_delivery(d(%{inserted_at: ~U[2026-09-14 11:00:00.000000Z], data: %{"kind" => "concerns"}}))
      older = Activity.from_log(%{"at" => "2026-09-13T09:00:00Z", "kind" => "broadcast", "summary" => "Sent a message"})

      assert Enum.map(Activity.merge([log, older], [push], 10), & &1["source"]) == ["delivery", "log", "log"]
    end

    test "who did it reads the way a host would say it" do
      assert Activity.from_log(%{"kind" => "host_news", "auto" => true})["who"] == "guests"
      assert Activity.from_log(%{"kind" => "rule_fire", "auto" => true})["who"] == "alert"
      assert Activity.from_log(%{"kind" => "broadcast", "auto" => true})["who"] == "you"
      assert Activity.from_log(%{"kind" => "manager", "auto" => false})["who"] == "you"
      assert Activity.from_log(%{"kind" => "care", "auto" => true})["who"] == "mimi"
    end

    test "an unread delivery says so; the log is never unread" do
      assert Activity.from_delivery(d(%{inserted_at: ~U[2026-09-14 11:00:00.000000Z], read_at: nil}))["unread"]
      refute Activity.from_log(%{"kind" => "care"})["unread"]
    end

    test "junk never raises" do
      assert Activity.for_host(nil, 1) == []
      assert Activity.mark_build_read(nil, 1) == {:ok, 0}
    end
  end
end
