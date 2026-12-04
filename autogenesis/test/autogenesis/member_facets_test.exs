defmodule Autogenesis.MemberFacetsTest do
  @moduledoc """
  THE FACET REGISTRY, AND WHETHER A $member READ RETURNS ANYTHING.

  Two different things decide that, in two modules, and they do not agree:
  CapabilityPolicy decides whether the VIEWER may see a facet, and
  MemberProfile.facet_value/2 decides whether there is a value behind it at
  all. Every `permissions` facet is scoped :members — so the authorization
  says yes — and facet_value has no branch for one, so
  `$member.<ref>.is_owner` resolves to "" with nothing anywhere reporting it.

  The doctrine used to settle this with five hand-typed names (name, avatar,
  pronouns, timezone, locale) against a registry holding twenty-two, so the
  builder was told a dozen real facets did not exist. It now renders
  `MemberProfile.facet_block/0`. These tests hold that generated answer against
  both halves of the truth it claims to describe.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Accounts.MemberProfile
  alias Autogenesis.CapabilityPolicy

  @profile_src Autogenesis.SourceText.read!(Path.expand("../../lib/autogenesis/accounts/member_profile.ex", __DIR__))

  describe "value_facets/0 is what facet_value/2 actually answers" do
    # The drift guard: a new branch in facet_value/2 wants a name in
    # @value_facets in the same commit, and a name with no branch is a facet
    # the doctrine would advertise and the platform would return "" for.
    test "every literal facet named in facet_value/2 is published" do
      named =
        Regex.scan(~r/facet == "([a-z_]+)"/, @profile_src)
        |> Enum.map(fn [_, f] -> f end)
        |> Enum.uniq()

      assert named != [], "the facet_value/2 scan matched nothing — the shape changed"
      assert named -- MemberProfile.value_facets() == []
    end

    test "the two collection branches are still the ones published" do
      assert String.contains?(@profile_src, "facet in @locale_facets")
      assert String.contains?(@profile_src, "facet in User.social_fields()")

      for f <- Autogenesis.Accounts.User.social_fields() do
        assert f in MemberProfile.value_facets()
      end
    end
  end

  describe "readable_facets/0 needs BOTH halves to say yes" do
    test "every readable facet is in the registry" do
      for f <- MemberProfile.readable_facets() do
        refute is_nil(CapabilityPolicy.group_for(f)), "#{f} is readable but has no group"
      end
    end

    test "nothing mediated is readable" do
      for group <- [:payments, :contact, :needs],
          f <- CapabilityPolicy.facets_in_group(group) do
        refute f in MemberProfile.readable_facets(),
               "#{f} is mediated and must never be published as readable"
      end
    end

    test "permissions authorize but have no value — so they are not readable" do
      for f <- CapabilityPolicy.facets_in_group(:permissions) do
        assert CapabilityPolicy.scope_for(:permissions, f) == :members
        refute f in MemberProfile.readable_facets()
      end
    end

    test "the readable set is the identity, locale and social facets, and nothing else" do
      expected =
        (CapabilityPolicy.facets_in_group(:identity) ++
           CapabilityPolicy.facets_in_group(:locale) ++
           CapabilityPolicy.facets_in_group(:socials))
        |> Enum.sort()

      assert Enum.sort(MemberProfile.readable_facets()) == expected
    end
  end

  describe "the block the model reads" do
    test "every group that has facets is in it, with a verdict" do
      block = MemberProfile.facet_block()

      for group <- CapabilityPolicy.groups(),
          CapabilityPolicy.facets_in_group(group) != [] do
        assert String.contains?(block, to_string(group)), "#{group} is missing from the block"
      end

      assert String.contains?(block, "yes")
      assert String.contains?(block, "NO")
    end

    test "a mediated group carries the action to use instead" do
      block = MemberProfile.facet_block()
      assert String.contains?(block, "pay_member")
      assert String.contains?(block, "notify_contact")
    end

    test "every facet in the registry appears" do
      block = MemberProfile.facet_block()

      for group <- CapabilityPolicy.groups(), f <- CapabilityPolicy.facets_in_group(group) do
        assert String.contains?(block, f), "#{f} is in the registry but not in the block"
      end
    end
  end
end
