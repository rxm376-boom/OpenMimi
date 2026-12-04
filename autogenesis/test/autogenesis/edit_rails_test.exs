defmodule Autogenesis.EditRailsTest do
  @moduledoc """
  PRODUCT-FLOW "Edit-mode safety rails that aren't there".

    * The last visible RSVP cannot be removed – deleted or hidden – while the
      address or the guest list opens only to people who answered. Otherwise
      it can, and the app asks first.
    * The record exemplar and the shells are the server's to choose; the
      ordinary clone door does not hand them out by name.
  """
  use ExUnit.Case, async: true

  alias AutogenesisWeb.BuildChannel.Editing

  defp page(children), do: %{"screens" => %{"home" => %{"type" => "Page", "children" => children}}}

  @rsvp %{"type" => "Rsvp", "nid" => "r1"}
  @text %{"type" => "Text", "content" => "hi"}

  describe "the last RSVP" do
    test "is refused while the address waits on an answer" do
      build = %{guest_privacy: "rsvp", guest_list: nil}
      assert Editing.rsvp_removal_ok(build, page([@rsvp, @text]), page([@text])) == {:error, :rsvp_needed}
    end

    test "is refused while the guest list waits on one, hidden as much as deleted" do
      build = %{guest_privacy: "open", guest_list: "approval"}
      hidden = Map.put(@rsvp, "hidden", true)
      assert Editing.rsvp_removal_ok(build, page([@rsvp]), page([hidden])) == {:error, :rsvp_needed}
    end

    test "can go on an event nothing is gated on" do
      build = %{guest_privacy: "open", guest_list: nil}
      assert Editing.rsvp_removal_ok(build, page([@rsvp, @text]), page([@text])) == :ok
    end

    test "a second RSVP can always go, and a page that had none is not blocked" do
      gated = %{guest_privacy: "rsvp", guest_list: nil}
      assert Editing.rsvp_removal_ok(gated, page([@rsvp, Map.put(@rsvp, "nid", "r2")]), page([@rsvp])) == :ok
      assert Editing.rsvp_removal_ok(gated, page([@text]), page([])) == :ok
    end
  end

  test "server-owned templates are named, and ordinary ones are not" do
    assert Autogenesis.Templates.server_owned_slug?(Autogenesis.Templates.record_slug())
    for slug <- Map.values(Autogenesis.Templates.shell_slugs()), do: assert(Autogenesis.Templates.server_owned_slug?(slug))
    refute Autogenesis.Templates.server_owned_slug?("potluck")
    refute Autogenesis.Templates.server_owned_slug?(nil)
  end
end
