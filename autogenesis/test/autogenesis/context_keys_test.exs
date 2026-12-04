defmodule Autogenesis.ContextKeysTest do
  @moduledoc """
  DOCTRINE-AUDIT §4.4. Three guards, each holding the published `$context`
  vocabulary against the code that actually produces it.

  The one that matters most is the CAPABILITY guard. The server's
  `capability_context/1` merges `media_context/1`, while the client's
  `capabilityContext` was a hardcoded list — and the two had drifted by exactly
  the two media keys, which killed a whole doctrine-taught feature in silence:
  the prompt instructs `"visible_when":"$context.connected_spotify"` on the
  Spotify MediaCard and `ast_renderer` reads `$context.now_playing` for its
  content, so the gate resolved null (falsy, card never shown) and the card
  would have read null if it ever had. Neither side errored. This test is the
  reason that cannot happen again.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ContextKeys, EventContext}

  @service Path.expand(
             "../../../autogenesis_frontend/lib/services/build_channel_service.dart",
             __DIR__
           )
  @channel Path.expand("../../lib/autogenesis_web/channels/build_channel.ex", __DIR__)

  describe "the event subtree" do
    test "EventContext publishes exactly the keys for_build/2 returns, on BOTH sides of the gate" do
      # A real struct, not a bare map: for_build/2 rescues to %{} on anything it
      # cannot read, so a fixture missing a field would fail this test for a
      # reason that has nothing to do with the keys it is pinning.
      build = %Autogenesis.Sandbox.Build{
        title: "T",
        lifecycle: "dated",
        lifecycle_param: "2026-10-01",
        guest_privacy: "open"
      }

      admitted = EventContext.for_build(build, nil)

      refute admitted == %{},
             "for_build/2 rescued to an empty map — fix the fixture, not the assertion: " <>
               "an empty map would make every key assertion below vacuously true"

      assert Enum.sort(Map.keys(admitted)) == Enum.sort(EventContext.keys())

      # The narrowed branch must emit the SAME KEYS with emptied values — a page
      # binding `locked` has to find it whether or not the viewer is admitted.
      gated = EventContext.for_build(%{build | guest_privacy: "rsvp"}, nil)
      assert Enum.sort(Map.keys(gated)) == Enum.sort(EventContext.keys())
      assert gated["address"] == ""
      assert gated["locked"] == "rsvp"
    end
  end

  if File.exists?(@service) and File.exists?(@channel) do
    @service_src Autogenesis.SourceText.read!(@service)
    @channel_src Autogenesis.SourceText.read!(@channel)

    # Every string key the server can put in $context via capability_context/1,
    # INCLUDING the media_context/1 it merges.
    defp server_capability_keys do
      [~r/defp capability_context\(.*?\n  end/s, ~r/defp media_context\(.*?\n  end/s]
      |> Enum.flat_map(fn re ->
        case Regex.run(re, @channel_src) do
          [chunk] ->
            # BOTH spellings. media_context/1 adds now_playing with Map.put/3,
            # not `=>`, so an arrow-only scan was blind to the very key whose
            # absence from the Dart list broke the Spotify MediaCard.
            (Regex.scan(~r/"([a-z_]+)" =>/, chunk) ++
               Regex.scan(~r/Map\.put\(\s*\w+,\s*"([a-z_]+)"/, chunk))
            |> Enum.map(&Enum.at(&1, 1))
          _ -> []
        end
      end)
      |> Enum.uniq()
      |> Enum.sort()
    end

    # ANCHOR ON THE LIST, NOT THE NAME. `capabilityContext = {` also matches the
    # FIELD DECLARATION (`Map<String, dynamic> capabilityContext = {};`), and a
    # lazy `.*?])` from there ran on to the first `])` anywhere below and
    # scraped unrelated quoted tokens — which failed this test against a Dart
    # file that was correct. Requiring the `for (final k in const [` to follow
    # the brace can only match the real assignment.
    defp dart_capability_keys do
      [_, list] =
        Regex.run(~r/capabilityContext = \{\s*for \(final k in const \[(.*?)\]/s, @service_src)

      Regex.scan(~r/'([a-z_]+)'/, list) |> Enum.map(&Enum.at(&1, 1)) |> Enum.sort()
    end

    defp dart_context_map_keys do
      [chunk] = Regex.run(~r/Map<String, dynamic> contextMap\(.*?\n  \}/s, @service_src)
      Regex.scan(~r/'([a-z_]+)':/, chunk) |> Enum.map(&Enum.at(&1, 1)) |> Enum.sort()
    end

    test "every capability key the server emits reaches the client's $context" do
      missing = server_capability_keys() -- dart_capability_keys()

      assert missing == [],
             "capability_context/1 (with the media_context/1 it merges) emits " <>
               "#{inspect(missing)}, which BuildChannelService.capabilityContext does not " <>
               "copy out of the join payload — so a page gating on one sees null and the " <>
               "gate silently reads false. Add them to the Dart list."
    end

    test "every key the client's contextMap publishes is documented in the registry" do
      # `event` is the subtree, addressed as $context.event.<key> and covered above.
      undocumented = (dart_context_map_keys() -- ["event"]) -- ContextKeys.published()

      assert undocumented == [],
             "BuildChannelService.contextMap resolves #{inspect(undocumented)} and the " <>
               "doctrine never names it, so the builder cannot know it exists"
    end
  end

  describe "the assembled catalog" do
    setup do
      %{catalog: Autogenesis.AI.__prompt_catalog__(:generate)}
    end

    test "the whole vocabulary reaches the model", %{catalog: c} do
      for key <- ContextKeys.published() ++ EventContext.keys() do
        assert String.contains?(c, key), "$context key #{key} is absent from the catalog"
      end
    end

    test "the hand-typed five are gone", %{catalog: c} do
      # Contiguous single-line fragment, per prompt_inventory_test's note.
      refute String.contains?(c, "caller_id / caller_name / caller_avatar / is_owner / is_member")
    end
  end

  # ── a published key must actually be SUPPLIED ─────────────────────────────
  #
  # The vocabulary's promise is "binding a key that is not here resolves to
  # nothing SILENTLY, which is why the list is generated rather than
  # remembered" — and the inverse has to hold or the promise is worthless.
  # `caller_email` was the counter-example: ContactCapture taught
  # `"from":"caller_email"` from the day it shipped, five templates bound it on
  # checkout forms, and no context map anywhere carried it, so the pre-seed
  # no-opped and every signed-in buyer retyped an address the platform held.
  # Two route-test agents found it independently. This reads the source rather
  # than the docs, because that is what the last one got wrong.
  describe "the identity keys are supplied, not just published" do
    @channel Path.expand("../../lib/autogenesis_web/channels/build_channel.ex", __DIR__)

    test "caller_email is in the vocabulary" do
      assert "caller_email" in ContextKeys.published()
    end

    test "the join payload carries it" do
      src = Autogenesis.SourceText.read!(@channel)

      assert src =~ ~r/Map\.put\("caller_email"/,
             "the client harvests every caller_* key off the join reply; without this one " <>
               "$context.caller_email resolves to nothing on the page"
    end

    test "and so does every dispatch-time context map" do
      src = Autogenesis.SourceText.read!(@channel)

      names = length(Regex.scan(~r/"caller_name" => socket\.assigns\[:caller_name\]/, src))
      emails = length(Regex.scan(~r/"caller_email" => socket\.assigns\[:caller_email\]/, src))

      assert names > 0
      assert emails == names,
             "#{names} context maps carry caller_name and #{emails} carry caller_email — " <>
               "a key that resolves at join and not on a dispatch is the $context.event bug again"
    end
  end
end
