defmodule Autogenesis.AlertActsTest do
  @moduledoc """
  A host's own alert opening a platform door.

  The whole safety argument here is the shortness of the allow-list, so these
  are the tests that keep it short.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AutomationRouter, Manager, Notifications}

  describe "the allow-list" do
    test "two verbs, and both are doors rather than words" do
      assert Manager.alert_verbs() == ~w(rsvp_close rsvp_open)
    end

    test "nothing that speaks to a guest can be reached from an alert" do
      # A threshold a host typed once is not a host approving words to their
      # guests. `admit_next` is on this list on purpose: it reads like a door
      # and is not one, because admitting somebody sends them a message.
      for verb <- ~w(send_blast post_chat announce_send nudge_send admit_next) do
        refute Manager.alert_verb?(verb), "#{verb} reaches a guest"
      end
    end

    test "nothing that moves the event can be reached either" do
      for verb <- ~w(set_when set_event_details reuse_fork) do
        refute Manager.alert_verb?(verb)
      end
    end

    test "a verb is only reachable while it stays auto-eligible" do
      # Both halves are checked, so marking a verb auto:false in the table is
      # enough to take it away from alerts too — nobody has to remember that
      # this second list exists.
      for verb <- Manager.alert_verbs() do
        assert Manager.auto_eligible?(verb)
      end

      refute Manager.alert_verb?("nonsense")
      refute Manager.alert_verb?(nil)
    end

    test "the family exists, so the switch can gate it" do
      assert "alerts" in Manager.act_families()
    end
  end

  describe "grounding" do
    test "an allowed verb grounds into an event action" do
      assert {:ok, %{"type" => "event_action", "verb" => "rsvp_close"}} =
               AutomationRouter.build_effect(%{}, %{
                 "effect" => "event_action",
                 "target" => "rsvp_close"
               })
    end

    test "anything else is refused in words, never wired up half-way" do
      assert {:error, message} =
               AutomationRouter.build_effect(%{}, %{
                 "effect" => "event_action",
                 "target" => "send_blast"
               })

      assert message =~ "send_blast"
    end
  end

  describe "the split" do
    @page %{"type" => "set_value", "target" => "mood", "value" => "sad"}
    @door %{"type" => "event_action", "verb" => "rsvp_close"}

    test "page actions and event actions go to different places" do
      # They run in different places and must not be mixed: a page action is a
      # state change and runs inside the serialized write; an event action is a
      # platform call that has no business in there.
      assert {[@page], [@door]} = Notifications.split_on_fire([@page, @door])
    end

    test "an ordinary rule is untouched by the split" do
      assert {[@page], []} = Notifications.split_on_fire([@page])
      assert {[], []} = Notifications.split_on_fire(nil)
      assert {[], []} = Notifications.split_on_fire([])
    end
  end
end
