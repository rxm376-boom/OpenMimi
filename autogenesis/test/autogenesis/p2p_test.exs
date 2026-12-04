defmodule Autogenesis.P2PTest do
  @moduledoc """
  P2P-PLAN §1 — the settlement pays.

  `Settlement` worked out the fewest payments that square everyone up and then
  stopped: the debtor left the event to pay and came back to tick a box. Both
  halves of the handoff already existed — `pay_capability/5` resolves the
  payee's handles, `MemberProfile.capability_allowed?/2` makes shared
  membership the consent, and the client's `_payMember` opens the deep link —
  and nothing reached them, because the only door was a `pay_member` ACTION a
  page had to declare and no template in 84 ever did.

  SOURCE-READING, like `build_envelope_test` and `attribution_test`, because
  this repo has no Phoenix channel harness (see the moduledoc of
  `channel_test.exs`, which says the same about the join gate) and because what
  is worth pinning here is not that it works today — it is the four places this
  could silently become wrong.
  """
  use ExUnit.Case, async: true

  # Path.expand from __DIR__, the convention capability_parity_test already
  # uses: a CWD-relative path is a different thing and breaks the moment a test
  # runs from anywhere else.
  @channel "lib/autogenesis_web/channels/build_channel.ex"
  @renderer Path.expand("../../../autogenesis_frontend/lib/renderer/ast_renderer.dart", __DIR__)
  @intents Path.expand("../../../autogenesis_frontend/lib/ui/platform_intents.dart", __DIR__)

  defp handler do
    src = Autogenesis.SourceText.read!(@channel)
    # ~S|…| rather than ~s(…): a paren-delimited sigil BALANCES nested parens,
    # so ~s(def handle_in("pay_member_intent"), parts: 2) is one sigil that
    # swallowed the parts: 2 argument whole. It does not fail where you wrote
    # it — it fails at the end of the enclosing block, pointing at the wrong
    # line entirely.
    [_, body] = String.split(src, ~S|def handle_in("pay_member_intent",|, parts: 2)
    [body | _] = String.split(body, ~S|def handle_in("date_poll_vote", _params, socket)|, parts: 2)
    body
  end

  test "the anchors still find something, and BOTH ends narrow" do
    # A source-reading test passes trivially once an anchor stops matching —
    # and the closing anchor is the one that rots silently: String.split returns
    # a one-element list, `[body | _] =` still matches, and `body` quietly
    # becomes the WHOLE FILE. Every refute below would then be scanning 10,000
    # lines of channel for a string it was never meant to see. So assert the
    # slice is a slice.
    src = Autogenesis.SourceText.read!(@channel)
    assert String.contains?(src, ~S|def handle_in("pay_member_intent",|)
    assert String.contains?(src, ~S|def handle_in("date_poll_vote", _params, socket)|)

    assert String.length(handler()) > 200, "the opening anchor stopped matching"

    assert String.length(handler()) < div(String.length(src), 4),
           "the closing anchor stopped matching — handler/0 is returning the file"
  end

  test "the PAYER is the socket, never the client" do
    # The whole reason this is a reserved event rather than an AST action. If
    # the payer ever came off params, a client could ask for anyone's handles.
    body = handler()

    assert body =~ "socket.assigns[:user_id] || socket.assigns[:guest_id]"

    refute body =~ ~S|params["from"]|,
           "the payer must never be read from the client's params"

    refute body =~ ~S|params["payer"]|,
           "the payer must never be read from the client's params"
  end

  test "the viewer carries both keys the authorization reads" do
    # MemberProfile.capability_allowed?/2 reads build_id/1 and viewer_id/1 off
    # the viewer map and returns NO handles when either is missing — it fails
    # silently in the safe direction, which is the hard direction to notice. A
    # viewer missing build_id would make every Pay say "no payment method".
    assert handler() =~ ~S|%{"caller_id" => member_id, "build_id" => build_id}|
  end

  test "it refuses the cases that are not a payment" do
    body = handler()
    assert body =~ "member_id == nil", "a viewer who has not joined"
    assert body =~ "to_string(member_id) == member", "paying yourself"
    assert body =~ "rate_limited", "the spam guard"
  end

  test "the button and the doctrine agree about which roster can be paid" do
    # DRIFT PAIR. The renderer offers Pay only when members_source is the
    # PLATFORM roster, because only those ids name somebody the server can
    # resolve a handle for; a page-authored roster mints ids that name nobody.
    # The doctrine has to promise exactly that, or the model binds a typed-in
    # roster and the button quietly never appears.
    renderer = Autogenesis.SourceText.read!(@renderer)
    doctrine = Autogenesis.SourceText.read!("lib/autogenesis/ai.ex")

    assert renderer =~ "rosterIsPlatform",
           "the renderer's platform-roster gate is gone"

    assert renderer =~ ~S|startsWith(r'$rsvp.')|,
           "the gate no longer keys on the platform roster"

    assert doctrine =~ "PLATFORM ROSTER",
           "the doctrine no longer tells the model which roster gets the button"

    assert renderer =~ "kPayMemberAction" and Autogenesis.SourceText.read!(@intents) =~ "'__pay_member__'",
           "the renderer fires an intent the client does not route"
  end

  test "Pay is offered on the viewer's own debt only" do
    renderer = Autogenesis.SourceText.read!(@renderer)
    [_, row] = String.split(renderer, "kPayMemberAction, {", parts: 2)

    assert renderer =~ "from == viewerKey",
           "Pay must appear on the row the viewer owes, not on every row"

    assert row =~ "'member': to", "the payee is the row's creditor"
    assert row =~ "'amount'", "the amount rides along so the deep link is prefilled"
  end

  # ── §2 the rides introduce themselves ──────────────────────────────────────
  #
  # `Transport.peers/3` is a pure function over plain maps, so unlike §1 this
  # half gets REAL tests rather than source-reading ones. Every refusal is
  # written out, because a leak here is somebody's name reaching a stranger
  # and the failure mode of a too-generous filter is silent.

  # Named apart from the `row` VARIABLE two tests up, which is a slice of
  # renderer source. Both would compile, but one of them reading as the other
  # is exactly the kind of thing nobody looks at twice.
  defp tr_row(key, mode, seats \\ 0, shared \\ true) do
    %{member_key: key, transport: mode, spare_seats: seats, share_transport: shared}
  end

  @names %{"ana" => "Ana", "bo" => "Bo", "cy" => "Cy"}

  test "a rider who consented sees a consenting driver with room" do
    rows = [tr_row("ana", "need_ride"), tr_row("bo", "driving", 2)]

    assert [%{key: "bo", name: "Bo", mode: "driving", seats: 2}] =
             Autogenesis.Transport.peers(rows, @names, "ana")
  end

  test "and the driver sees the rider — the same list from the other end" do
    rows = [tr_row("ana", "need_ride"), tr_row("bo", "driving", 2)]

    assert [%{key: "ana", name: "Ana", mode: "need_ride"}] =
             Autogenesis.Transport.peers(rows, @names, "bo")
  end

  test "BOTH sides have to consent" do
    # The viewer has not agreed to be named, so they see nobody either — the
    # read is symmetric on purpose. Anything else is a one-way mirror.
    rows = [tr_row("ana", "need_ride", 0, false), tr_row("bo", "driving", 2)]
    assert Autogenesis.Transport.peers(rows, @names, "ana") == []

    # And the other direction: Ana consented, Bo did not, so Bo is not named.
    rows = [tr_row("ana", "need_ride"), tr_row("bo", "driving", 2, false)]
    assert Autogenesis.Transport.peers(rows, @names, "ana") == []
  end

  test "complementary only — and never yourself" do
    # Two riders have nothing to arrange between them.
    rows = [tr_row("ana", "need_ride"), tr_row("cy", "need_ride")]
    assert Autogenesis.Transport.peers(rows, @names, "ana") == []

    # A driver with no spare seat is not an offer.
    rows = [tr_row("ana", "need_ride"), tr_row("bo", "driving", 0)]
    assert Autogenesis.Transport.peers(rows, @names, "ana") == []

    # Two drivers with room are not each other's answer.
    rows = [tr_row("bo", "driving", 2), tr_row("cy", "driving", 1)]
    assert Autogenesis.Transport.peers(rows, @names, "bo") == []

    # Own way has no half to complete.
    rows = [tr_row("ana", "own_way"), tr_row("bo", "driving", 2)]
    assert Autogenesis.Transport.peers(rows, @names, "ana") == []

    # A viewer alone in the list is never shown to themselves.
    assert Autogenesis.Transport.peers([tr_row("bo", "driving", 2)], @names, "bo") == []
  end

  test "a viewer with no answer, and no viewer at all, see nothing" do
    rows = [tr_row("bo", "driving", 2)]
    assert Autogenesis.Transport.peers(rows, @names, "ana") == []
    assert Autogenesis.Transport.peers(rows, @names, nil) == []
  end

  test "consent can only ever be written by the guest's own answer" do
    # THE LOAD-BEARING RULE. Both the channel and the write path key on the
    # CLIENT having sent the field rather than defaulting it, so a host
    # answering FOR somebody leaves the column alone. Defaulting it to false
    # here would be safe; defaulting it to true, or reading it off a set_for
    # payload, is the bug this pins.
    channel = Autogenesis.SourceText.read!(@channel)
    rsvps = Autogenesis.SourceText.read!("lib/autogenesis/rsvps.ex")

    assert rsvps =~ ~S|if Map.has_key?(attrs, "share_transport") do|,
           "the write path no longer keys on the writer having sent consent"

    # THE SECOND GATE, and the one that actually holds. `write_rsvp/6` is the
    # single write path: `rsvp_set_for` calls it too, with the HOST's params
    # under the guest's member_key. Without `not by_host?` a host could post
    # `share_transport: true` for somebody and hand their name to strangers.
    assert channel =~ ~S|if not by_host? and Map.has_key?(params, "share_transport") do|,
           "a host's payload can reach the consent field"

    # And the channel reads the field off the client in exactly one place. A
    # second read is the signal that another handler started writing consent,
    # which is the shape the gate above is defending against.
    assert length(String.split(channel, ~S|params["share_transport"]|)) == 2,
           "share_transport is read from the client in more than one place"
  end

  test "the payload carries peers, and the host list is still the stripped one" do
    rsvps = Autogenesis.SourceText.read!("lib/autogenesis/rsvps.ex")
    privacy = Autogenesis.SourceText.read!("lib/autogenesis/guest_privacy.ex")

    assert rsvps =~ ~S|"peers" => Autogenesis.Transport.peers(coming, name_of, viewer_key)|,
           "the guest-facing list is gone from the payload"

    assert rsvps =~ ~S|"shared" => r.share_transport == true|,
           "the guest can no longer see their own consent, so the switch cannot prefill"

    # `peers` is deliberately NOT stripped — it is already per-viewer — while
    # `people` is. If the gate ever started emptying peers the feature would
    # go quiet, and if it stopped emptying people the host's list would leak.
    assert privacy =~ ~S|"people"|, "the host-only transport list is no longer stripped"
    refute privacy =~ "peers", "peers must not be stripped; it is already per-viewer"
  end

  test "the guest cannot be named without having answered the switch" do
    renderer = Autogenesis.SourceText.read!(@renderer)

    assert renderer =~ "bool _shareTransport = false;",
           "consent must default to off"

    assert renderer =~ ~S|if (transport != null && itemKey.isEmpty) 'share_transport': shareTransport|,
           "consent must ride with the travel answer and nothing else"

    assert renderer =~ "_matchableTransport && _shareTransport",
           "an answer that cannot be matched must carry no consent"

    assert renderer =~ "_transportPeers(tok)", "the guest-facing list is not drawn"
  end
end
