defmodule Autogenesis.PersonCardTest do
  @moduledoc """
  Tapping a name gives you something.

  WHAT THIS CLOSES. A person in an event was inert everywhere: the RSVP list's
  row is a bare Text, and the only person-actions in the product sit behind an
  overflow menu in the roster that needs an ACCOUNT plus an accepted friendship
  before it offers anything but a DM. Meanwhile
  the four social handles a person chose to publish are stored, are scoped
  `:circle` by the capability policy, are in `readable_facets/0` — and reach
  no pixels, because the directory shipped to the client is capped at five
  facets.

  A SHEET. It carries who they are, the links they chose to
  show, and their public upcoming events, and nothing else.

  THE DELIBERATE NON-CHANGE, pinned below: `@member_display_facets` was NOT
  widened. That list is what `$members` publishes to the AST, so widening it
  would hand every generated page everyone's Instagram — a capability nobody
  asked for. The platform draws this sheet through its own channel read
  instead.

  ## Sep 10 2026 — two doors, and the bug that kept the first one blank

  The composition moved to `Autogenesis.PersonCard` so a friends list can open
  the same sheet an event page opens, each door keeping its own gate. The
  gates below are unchanged and still pinned against the channel; what is new
  is the SECOND door's gate, and the viewer shape — `person_card` passed a
  BARE ID, which carries no build, so `:members` could not resolve and every
  facet came back "". The sheet drew its own empty state and nothing anywhere
  looked wrong.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Accounts.{MemberProfile, User}
  alias Autogenesis.CapabilityPolicy

  @channel Path.join(~w(lib autogenesis_web channels build_channel.ex))
  @user_channel Path.join(~w(lib autogenesis_web channels user_channel.ex))
  @card Path.join(~w(lib autogenesis person_card.ex))

  defp channel_source, do: Autogenesis.SourceText.read!(@channel)
  defp user_channel_source, do: Autogenesis.SourceText.read!(@user_channel)
  defp card_source, do: Autogenesis.SourceText.read!(@card)

  describe "the policy already allows this" do
    test "the four socials are readable facets, and the payment handles are not" do
      readable = MemberProfile.readable_facets()

      for f <- ~w(instagram twitter tiktok linkedin) do
        assert f in readable, "#{f} is not readable, so the sheet has nothing to show"
      end

      # Mediated, never a facet: a payment handle reaches a deep link and
      # nothing else.
      for f <- ~w(venmo cashapp) do
        refute f in readable
      end
    end

    test "the registry is where the field list comes from" do
      assert Enum.sort(User.social_fields()) ==
               Enum.sort(~w(venmo cashapp instagram twitter tiktok linkedin))
    end

    test "what a person publishes about themselves travels to people they know" do
      # Both groups moved off `:members` together, and the reason they had to
      # move together is the card itself: handles under no name is not a
      # profile.
      assert CapabilityPolicy.scope_for(:socials, "instagram") == :circle
      assert CapabilityPolicy.scope_for(:identity, "name") == :circle
      assert CapabilityPolicy.scope_for(:identity, "avatar") == :circle
      assert CapabilityPolicy.scope_for(:identity, "pronouns") == :circle
    end

    test "and nothing else moved with them" do
      # The widening is deliberately narrow. A payment handle is still
      # unreachable as a value however well you know somebody, and the locale
      # group still resolves only against a shared build.
      assert CapabilityPolicy.scope_for(:payments, "venmo") == :mediated
      assert CapabilityPolicy.scope_for(:contact, "email") == :mediated
      assert CapabilityPolicy.scope_for(:needs, "dietary") == :mediated
      assert CapabilityPolicy.scope_for(:locale, "timezone") == :members
      assert CapabilityPolicy.scope_for(:permissions, "is_owner") == :members
    end
  end

  describe "the AST surface is deliberately unchanged" do
    test "the shipped member directory is still the five display facets" do
      # $members is what a page can bind. If a future pass widens this to make
      # the person sheet easier, every generated page gains the ability to
      # render everyone's handles — which is not what the sheet was for.
      assert channel_source() =~
               ~s|@member_display_facets ~w(name avatar pronouns timezone locale)|,
             "the AST-visible member directory has been widened — the person sheet does not need it"
    end
  end

  describe "the handler's two gates" do
    test "it refuses anyone the guest-list gate does not admit" do
      # If you cannot see who is coming, there is nobody to tap.
      src = channel_source()

      assert src =~ ~s|def handle_in("person_card"|
      assert src =~ "not Autogenesis.GuestPrivacy.list_allowed?(build, viewer)"
    end

    test "it refuses a subject who is not on this event" do
      # Without this the handler is a way to probe arbitrary accounts.
      assert channel_source() =~ "not on_roster?(build, key)"
    end

    test "every facet goes through MemberProfile, the single authorization path" do
      body = card_source() |> String.split("def compose(viewer, key) do") |> Enum.at(1)
      body = body |> String.split("\n  end") |> Enum.at(0)

      # A second opinion about who may read what is how the two come to
      # disagree, and this one would disagree in the direction that leaks.
      refute body =~ "User.socials",
             "the sheet is reading a subject's fields directly instead of through MemberProfile"

      assert body =~ "MemberProfile.project(viewer, key"
    end

    test "a token guest resolves to no events, because a token owns no account" do
      body = card_source() |> String.split("defp events(key) do") |> Enum.at(1)

      # Integer.parse is what separates an account id from a "guest:<uuid>".
      assert body =~ "Integer.parse"
      assert body =~ "list_owner_upcoming_events"
    end

    test "THE VIEWER CARRIES THE BUILD, or every facet resolves to nothing" do
      # This is the bug the sheet shipped with. `:members` — and the members
      # half of `:circle` — resolves against the build a reference lives in,
      # and `load_subject/2` looks a participant up BY BUILD, so a bare id
      # meant no name, no avatar, no pronouns, no handles, and no token guest
      # either. Nothing raised and nothing logged; the sheet drew its own
      # empty state.
      body =
        channel_source()
        |> String.split(~s|def handle_in("person_card"|)
        |> Enum.at(1)
        |> String.split("\n  end")
        |> Enum.at(0)

      assert body =~ "person_card(%{caller_id: viewer, build_id: build.id}, key)",
             "the person card's viewer has lost its build again"
    end
  end

  describe "the second door" do
    test "off an event the gate is the relationship, not a roster" do
      src = user_channel_source()

      assert src =~ ~s|def handle_in("person_card"|
      assert src =~ "Autogenesis.PersonCard.known?(user_id, key)"
    end

    test "the door asks the policy the same question the card will answer" do
      # A door that opened on its own copy of "a friend or a shared event"
      # could admit somebody the projection then refuses, which is an empty
      # card and no reason given for it.
      body = card_source() |> String.split("def known?(viewer_id, key)") |> Enum.at(1)

      assert body =~ ~s|CapabilityPolicy.can_view?(viewer_id, id, "name")|
      # And a token has no standing off the one event it belongs to.
      assert body =~ "_ -> false"
    end

    test "the composition is not duplicated per channel" do
      # One card, two doors: the build channel keeps its own gates and
      # delegates the composing.
      assert channel_source() =~ "Autogenesis.PersonCard.compose(viewer, key)"

      refute channel_source() =~ "MemberProfile.project(viewer, key",
             "the channel has grown a second copy of the card"
    end
  end
end
