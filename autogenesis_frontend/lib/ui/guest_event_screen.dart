
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'agent_connection_screen.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, HapticFeedback;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/build.dart' show Build;
import '../transport/socket_client.dart';
import '../services/build_channel_service.dart';
import '../renderer/ast_renderer.dart';
import '../renderer/design_tokens.dart';
// EVENT-PAGE-PLAN §1b: sign-in, the landing and create arrive on first use
// (web) – a guest looking at the event never downloads them.
import 'auth_screen.dart' deferred as auth;
import 'landing_screen.dart' deferred as landing;
import '../widgets/mimi_loading.dart';
import '../widgets/paid_leave_ask.dart';
import '../widgets/host_follow_card.dart';
import '../widgets/event_removed_screen.dart';
import '../widgets/cant_connect.dart';
import '../services/return_to.dart';
import '../widgets/memory_door.dart';
import '../widgets/domain_door.dart';
import '../services/door_client.dart';
import '../widgets/onboarding_dialog.dart';
import '../widgets/invite_notice.dart';
import '../widgets/reach_fixes.dart' show showBounceNotice;
import '../widgets/community_chat_panel.dart' show showCommunityChatDialog;
import '../widgets/centered_content.dart';
import '../widgets/page_artwork.dart';
import '../widgets/page_banners.dart';
import '../widgets/page_chrome.dart';
import '../widgets/motif_background.dart';
import '../services/funnel_client.dart';
import '../services/email_answer.dart';
import '../services/render_telemetry.dart';
import '../services/open_external_url.dart';
import '../services/accessibility.dart';
import 'platform_intents.dart';
import 'signed_out_create.dart' deferred as signed_out_create;
import '../widgets/deferred_screen.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/event_panel.dart' show EventPanel, showEventPanel, EventPanelPage;
import '../widgets/house_palette.dart';

/// The GUEST experience: one event rendered for an anonymous guest — no
/// account, no login. Reached through any of the event's addresses
/// (`/<handle>/<event>`, a custom address, an old `/e/` link), each resolved
/// to the build and its join key first.
///
/// It boots its own guest socket (a client-minted, persisted guest token),
/// joins the build channel in guest mode, and renders the AST with the SAME
/// renderer the authed app uses — minus all owner/account chrome. The server
/// gates guests to anyone-with-the-link events (or an invite) and non-owner
/// actions, so this screen is deliberately thin: it just renders and
/// dispatches.
///
/// The chat no longer emails (owner, Sep 29 2026), so "Chat by email" is not
/// offered; its plumbing stays.
const bool _kChatByEmail = false;

class GuestEventScreen extends StatefulWidget {
  final int buildId;

  /// Optional pre-warmed guest socket (e.g. connected by the landing while the
  /// visitor browsed). When provided, we skip the connect handshake and DON'T
  /// dispose it — the owner does. When null we mint and own our own.
  final SocketClient? socket;

  /// Invite code from an invite link (`…/#/e/<id>?invite=<code>`) — lets an
  /// account-less invitee join a closed (private) build and auto-attach to
  /// their pending participant identity.
  final String? inviteCode;

  /// The join key every address resolves to — threaded into the channel
  /// join, which admits anyone presenting it to an anyone-with-the-link event.
  /// Null for an invite-only event (its door is the invite code).
  final String? shareToken;

  /// A joined channel, injected instead of connecting one. The same seam
  /// `MiniappScreen.channelForTest` is: it lets a test render this screen for
  /// a given build payload without a socket. Null everywhere but in tests.
  final BuildChannelService? channelForTest;

  /// UX-AUDIT-6 M5 – "As a guest": the pass a host's own channel signed. With
  /// it this screen is the host's read-only look at a guest's copy: a fresh,
  /// throwaway socket (no guest identity is kept on the device), no funnel,
  /// no sign-up bar, and every tap that would do something says so instead.
  final String? previewToken;

  /// Drawn under the page while previewing, in place of the sign-up bar:
  /// whose copy this is, and the way back ([GuestPreviewScreen] supplies it).
  final Widget? previewBanner;

  const GuestEventScreen(
      {super.key,
      required this.buildId,
      this.socket,
      this.inviteCode,
      this.shareToken,
      this.channelForTest,
      this.previewToken,
      this.previewBanner});

  bool get previewing => previewToken != null && previewToken!.isNotEmpty;

  @override
  State<GuestEventScreen> createState() => _GuestEventScreenState();
}

class _GuestEventScreenState extends State<GuestEventScreen> {
  SocketClient? _socket;
  BuildChannelService? _svc;
  bool _loading = true;
  String? _error;
  bool _ownsSocket = true;

  /// Set when the join was refused because a host took this guest off the
  /// event: the calm line replaces the "not open to you yet" page.
  String? _removedMessage;

  /// UX-AUDIT-5 L1: this guest took themselves off the event from the email
  /// sheet. The page gives way to a plain "You're off this event".
  bool _leftEvent = false;
  // PUBLIC-MEMORIES-PLAN: the event is over and this guest was not there.
  bool _memoryOnly = false;
  bool _publicMemory = false;

  /// UX-AUDIT H3: WHY opening failed. A ten-second timeout on one bar of
  /// signal, a server fault and an invite-only event all used to show "This
  /// link isn't open to you yet … Log in to ask to join" — so the guest most
  /// likely to hit a timeout, standing outside the venue, was told they were
  /// not allowed in. Only 'closed' is the server saying no; anything else is
  /// "can't connect", with a way to try again and a quiet retry behind it.
  String? _joinFailure;

  /// TEAMS-PLAN §1: the event is open to everyone at this domain and this
  /// device has not shown it is there yet – the door, not the sorry page.
  String? _deniedDomain;

  /// The invitation the domain door handed over, joined with in place of the
  /// link's own (none) – the path every invited guest's link takes.
  String? _doorInvite;

  String? get _invite => _doorInvite ?? widget.inviteCode;
  int _attempt = 0;
  bool _retrying = false;
  SocketClient? _failedSocket;

  /// UX-AUDIT M8: the code last written to `ReturnTo`, so a notify that did
  /// not change it does not rewrite the store.
  String? _rememberedCode;

  /// ONE renderer-ephemeral tier for the whole screen, shared by the body
  /// renderer and the pinned chrome layer (siblings in the Stack below). Without
  /// it, a pinned Fab's "opens_modal" writes a flag the body's Modal never sees.
  /// Owned here, so disposed here.
  final EphemeralStore _screenEphemeral = EphemeralStore();

  // THE PAGE'S OWN EFFECTS, as the signed-in screen runs them (walk, Oct 1
  // 2026): a link guest's taps got no toast ("Taken off the table."), no
  // scroll_to, no copy or link – this screen never drained the channel's
  // pending effects, and had no anchors for a scroll to find.
  final AnchorRegistry _anchors = AnchorRegistry();
  final ScrollController _pageScroll = ScrollController();
  DesignTokens? _ambient;

  // GAP-PLAN D1 — the guest funnel clock. Every guest event carries
  // `ms_since_open` (milliseconds since this screen mounted) so the sacred
  // metric — link → participating, p50 < 10s on a cold phone browser — is
  // one query over funnel_events with no joins. Attached to the BUILD
  // channel (guests have no user channel); events fired before the join
  // queue inside FunnelClient and flush on attach.
  final DateTime _openedAt = DateTime.now();
  bool _firstActionTracked = false;

  int get _msSinceOpen => DateTime.now().difference(_openedAt).inMilliseconds;

  void _track(String event, [Map<String, dynamic>? props]) {
    // A host looking at their own event is not a guest arriving.
    if (widget.previewing) return;
    FunnelClient.instance.track(
      event,
      buildId: widget.buildId,
      props: {'ms_since_open': _msSinceOpen, ...?props},
    );
  }

  @override
  void initState() {
    super.initState();
    // UX-AUDIT-4 M6: a guest with a screen reader reads the invitation
    // without first finding Flutter's hidden "Enable accessibility" button.
    EventAccessibility.ensureOn();
    _track('guest_link_opened', {
      'via': widget.inviteCode != null
          ? 'invite'
          : (widget.shareToken != null ? 'address' : 'other'),
      'prewarmed': widget.socket != null,
    });
    _boot();
  }

  Future<void> _boot() async {
    final injected = widget.channelForTest;
    if (injected != null) {
      setState(() {
        _svc = injected;
        _ownsSocket = false;
        _loading = false;
      });
      return;
    }
    try {
      final SocketClient socket;
      if (widget.previewing) {
        // A throwaway guest identity: never the device's stored one, and
        // never persisted, so previewing leaves no guest behind on this device.
        socket = SocketClient.guest('');
        _ownsSocket = true;
        await socket.connect();
      } else if (widget.socket != null) {
        // Pre-warmed by the landing — reuse it, skip the handshake.
        socket = widget.socket!;
        _ownsSocket = false;
        if (!socket.isConnected) await socket.connect();
      } else {
        final guestToken = await _guestToken();
        socket = SocketClient.guest(guestToken);
        _ownsSocket = true;
        await socket.connect();
      }
      final svc = BuildChannelService(
        socketClient: socket,
        buildId: widget.buildId,
        inviteCode: _invite,
        shareToken: widget.shareToken,
        previewToken: widget.previewToken,
      );
      final joinStarted = _msSinceOpen;
      try {
        await svc.join();
      } catch (_) {
        _removedMessage = svc.removedMessage;
        _memoryOnly = svc.memoryOnly;
        _publicMemory = svc.publicMemoryAvailable;
        _joinFailure = svc.joinFailure;
        _deniedDomain = svc.deniedDomain;
        svc.dispose();
        if (_ownsSocket) _failedSocket = socket;
        rethrow;
      }
      final joinMs = _msSinceOpen - joinStarted;
      if (widget.previewing) {
        if (!mounted) return;
        setState(() {
          _socket = socket;
          _svc = svc;
          _loading = false;
          _error = null;
          _joinFailure = null;
          _retrying = false;
        });
        return;
      }
      // The guest's funnel events ride this channel from here on.
      FunnelClient.instance.attach(svc.trackEvents);
      // Persist a freshly server-issued signed guest token (first-time or
      // migrating guest) so the next connect reuses this identity.
      await _persistGuestToken(svc.issuedGuestToken);
      if (!mounted) return;
      setState(() {
        _socket = socket;
        _svc = svc;
        _loading = false;
        _error = null;
        _joinFailure = null;
        _retrying = false;
      });
      // UX-AUDIT M8: this is the event a sign-in from here comes back to.
      ReturnTo.remember(buildId: widget.buildId, shareToken: widget.shareToken, code: _invite);
      svc.addListener(_rememberCode);
      _primeChatDot(svc);
      // First PAINT, not first setState: stamp it after the frame that draws
      // the page has actually been rendered.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _track('guest_first_paint', {
          'join_ms': joinMs,
          'connect_ms': joinStarted,
        });
      });

      // ASK-NAME-AT-FIRST-ACTION (events pivot, Phase 1): the guest sees the
      // full page FIRST — no dialog over a page they haven't read. The name
      // prompt now fires from _onAction, the moment their first
      // identity-bearing action needs it (see _maybePromptForName).
      //
      // UX-AUDIT-3 H1: the one exception is whose invitation this is. A link
      // opened here either just became this guest's ("You're invited as Ana
      // · Not Ana?", a line, not a dialog) or belongs to another device, and
      // then the guest must say who they are before acting as anyone.
      if (svc.inviteNotice != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showInviteNotice(context, svc, tokens: _ambient);
        });
      }
      // UX-AUDIT-4 M2: the address this guest gave bounced – said at the top
      // of their event, with the fix one tap away.
      if (svc.contactBounced != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showBounceNotice(context, svc);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        if (_retrying) _attempt++;
        _retrying = false;
      });
    }
  }

  /// A failure the guest did not cause and cannot fix by signing in: no
  /// answer at all (the socket never connected, the join timed out) or a
  /// fault on our side. The server saying no is the only other case.
  bool get _cantConnect =>
      _error != null && _removedMessage == null && !_memoryOnly && _joinFailure != 'closed';

  /// The guest just got a code of their own: remember it with the event, so
  /// signing in from here folds what they did as a guest into their account.
  void _rememberCode() {
    final code = _svc?.claimCode;
    if (code == null || code == _rememberedCode) return;
    _rememberedCode = code;
    ReturnTo.remember(buildId: widget.buildId, shareToken: widget.shareToken, code: code);
  }

  /// Try again, now — the button, and the quiet retry behind it. The
  /// can't-connect screen stays up while it runs.
  void _retry() {
    if (_retrying) return;
    _failedSocket?.dispose();
    _failedSocket = null;
    setState(() => _retrying = true);
    _track('guest_join_retry', {'attempt': _attempt});
    _boot();
  }

  // Stable per-browser guest identity so one-per-person limits / "my entries"
  // work across a guest's session without an account. This is now the SERVER-
  // SIGNED token (Auth.sign_guest); empty on first run, in which case the server
  // mints one and returns it on join (persisted via _persistGuestToken). We no
  // longer generate a raw client id — a raw id can't be presented as an identity.
  Future<String> _guestToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('guest_token') ?? '';
  }

  Future<void> _persistGuestToken(String? token) async {
    if (token == null || token.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('guest_token', token);
  }

  @override
  void dispose() {
    if (_ambient != null && identical(EventPanel.ambientTokens, _ambient)) EventPanel.ambientTokens = null;
    _pageScroll.dispose();
    _failedSocket?.dispose();
    _svc?.removeListener(_rememberCode);
    // A preview never attached the funnel, so it has nothing to detach (and
    // must not take away a channel something else attached).
    if (!widget.previewing) FunnelClient.instance.detach();
    // An injected channel belongs to the test that made it, the same way a
    // landing-warmed socket belongs to the landing.
    if (widget.channelForTest == null) _svc?.dispose();
    _screenEphemeral.dispose();
    // Only close the socket if we minted it; a landing-warmed socket is the
    // landing's to dispose (it's reused across opens).
    if (_ownsSocket) _socket?.dispose();
    super.dispose();
  }

  // GUEST GATES (owner, Sep 25 2026): a door that takes an account – the
  // guestbook, a review – opens the sign-in here, and ReturnTo brings them
  // back to this event.
  Future<void> _gateSignIn(String title, String subtitle) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => _signIn(title, subtitle: subtitle)),
    );
    // Still on this screen means they did not sign in (a sign-in that
    // completes swaps the app's root and takes this screen with it): the
    // guestbook words they were carrying are theirs again, in the box, and
    // not to be signed later behind their back.
    if (!mounted) return;
    await GuestbookDraft.clear();
  }

  /// The sign-in screen, whose code arrives the first time it opens (web).
  Widget _signIn(String title, {String? subtitle}) => DeferredScreen(
        name: 'auth',
        load: auth.loadLibrary,
        builder: (_) => auth.AuthScreen(title: title, subtitle: subtitle),
      );

  // WHETHER BACK LEADS ANYWHERE. A guest who opened the link has this event
  // as the first thing on screen: "back" replaced it with the marketing page,
  // and the arrow floated over the pitch while the page scrolled (walk, Sep
  // 22). Pushed from inside the app – a host previewing the guest view –
  // there is a page behind it, and the arrow stays.
  //
  // Whether THIS route is the first, not whether the navigator can pop: with
  // the chat or a sheet open on top, canPop() is true and the arrow appeared –
  // one tap from popping the event itself once the sheet had gone.
  bool _canGoBack(BuildContext context) => !(ModalRoute.of(context)?.isFirst ?? true);

  void _goHome() {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      nav.pushReplacement(
        MaterialPageRoute(
          builder: (_) => DeferredScreen(
            name: 'landing',
            load: landing.loadLibrary,
            builder: (_) => landing.LandingScreen(),
          ),
        ),
      );
    }
  }

  // THE EVENT WALL (HOUSE-PALETTE-PLAN): everything in here, and every
  // route opened from here, is inside the event – the house's dark mode
  // never reaches it.
  @override
  Widget build(BuildContext context) => EventWallScope(child: Builder(builder: _buildEvent));

  Widget _buildEvent(BuildContext context) {
    if (_loading) {
      return const MimiLoading(message: 'Opening...');
    }

    if (_removedMessage != null) {
      return EventRemovedScreen(message: _removedMessage, onBack: _goHome);
    }

    if (_memoryOnly) {
      return MemoryDoorScreen(
        shareToken: widget.shareToken ?? '',
        available: _publicMemory,
        onBack: _goHome,
        onSignIn: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => _signIn('Sign in to open this memory')),
        ),
      );
    }

    if (_cantConnect) {
      return CantConnectScreen(onRetry: _retry, attempt: _attempt, retrying: _retrying);
    }

    // TEAMS-PLAN §1 – ANYONE AT LINCOLN.EDU: name and school address, a code
    // to it, and the invitation it earns opens the event. Signing in stays
    // the other way in (an account can ask the host).
    final door = _deniedDomain;
    final token = widget.shareToken;
    if (_error != null && door != null && token != null && token.isNotEmpty) {
      return DomainDoorScreen(
        domain: door,
        askName: true,
        onBack: _goHome,
        sendCode: (name, email) => DoorClient.sendCode(buildId: widget.buildId, shareToken: token, name: name, email: email),
        verify: (email, code) async {
          final invite = await DoorClient.verify(buildId: widget.buildId, shareToken: token, email: email, code: code);
          if (!mounted) return;
          _track('door_admitted', {'subject': 'guest'});
          setState(() {
            _doorInvite = invite;
            _deniedDomain = null;
            _error = null;
            _loading = true;
          });
          _retry();
        },
        otherWayLabel: 'Sign in instead',
        onOtherWay: () async {
          await Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => _signIn(
                'Sign in to open it',
                subtitle: 'With your $door address, or to ask the host to let you in.',
              ),
            ),
          );
        },
      );
    }

    if (_error != null || _svc == null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.link_off, size: 48, color: Colors.grey),
                const SizedBox(height: 12),
                Text(
                  'This event isn\'t open to you yet',
                  style: roleStyle(TextRole.section, house: context.house),
                ),
                const SizedBox(height: 6),
                const Text(
                  'It may be for invited guests or signed-in members only. '
                  'Sign in and you can ask the host to let you in.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 16),
                // REQUEST-TO-JOIN (Phase 6r2), guest half: the ask-to-join
                // CTA needs an identity to attribute the request to, so a
                // guest's path is log in first — the authed screen then
                // shows the request flow.
                FilledButton.icon(
                  icon: const Icon(Icons.login),
                  label: const Text('Sign in to ask to join'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => _signIn(
                        'Sign in to ask to join',
                        subtitle: 'Then you can ask the host to let you in.',
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final svc = _svc!;
    return AnimatedBuilder(
      animation: svc,
      builder: (context, _) {
        // UX-AUDIT-5 L1: they took themselves off – said plainly, no way
        // back from this screen but Back.
        if (_leftEvent) {
          return EventRemovedScreen(message: "You're off this event.", onBack: _goHome);
        }

        // A host took this guest off the event while the page was open (the
        // server closed the channel after its "removed" push).
        if (svc.removedMessage != null) {
          return EventRemovedScreen(message: svc.removedMessage, onBack: _goHome);
        }

        final ast = svc.ast;
        if (ast == null) {
          return const MimiLoading(message: 'Opening...');
        }

        final mergedState = {
          ...svc.state,
          ...svc.derived,
          r'$state': {...svc.state, ...svc.derived},
          r'$local': svc.localState,
          // CAPABILITY LAYER (Phase 4): projected member directory for $member.*.
          r'$members': svc.memberFacetDirectory,
          // HOST-PLAN §1: the RSVP fact for the Rsvp component ($rsvp).
          r'$rsvp': svc.rsvp ?? const <String, dynamic>{},
          // The photo drop, as the event screen mounts it. A link guest could
          // never see the drop at all – the page asked for $memories and this
          // screen never gave it, though they may view and save every photo
          // (owner, Sep 16 2026: "saving is for everyone"). Adding stays the
          // sign-up hook: the drop's own add button already asks them to join.
          r'$memories': svc.memories,
          // UX-AUDIT-4 M3: the answer tapped in the invitation or chase email
          // (`?answer=going|maybe|no` on the guest's own link), which the RSVP
          // opens on – picked, never sent – until the guest sends an answer
          // or puts it away. Only for somebody who came with their own code:
          // the answer has to land on their place, not a stranger's.
          r'$email_answer': widget.inviteCode != null ? EmailAnswer.pending : null,
          // CROSS-EVENT AVAILABILITY: what this viewer already has on, so the
          // grid and the poll can grey a day and say why. Per viewer, mounted
          // like $rsvp — it is a note in one person's margin and never enters the
          // marks everybody shares.
          r'$commitments': svc.commitments,
          r'$context': svc.contextMap(),
          // Owner-fill namespace (Phase 3): the page owner's handles resolve
          // for visitors too — that's the point of a marketing surface.
          r'$profile': {'owner': svc.ownerSocials},
        };

        final astTheme = ast['theme'] as Map<String, dynamic>?;
        // The host's Mode, else the cover's tone, else the look's
        // (COVER-PLAN §3) – the same rule the authed page follows.
        final brightness = eventBrightness(context, astTheme, svc.build);
        final tokens = DesignTokens.fromThemeBlock(
          astTheme ?? const {},
          brightness,
        );
        if (svc.pendingEffects.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _runEffects(svc));
        }
        // Panels opened from here (the RSVP's name-and-email ask among them)
        // wear this event, as the signed-in screen's do.
        EventPanel.ambientTokens = tokens;
        _ambient = tokens;

        // Pinned app-shell nav (top-level ast['nav']): left rail on wide, bottom
        // bar on narrow. Null when the app declares no nav.
        final navWide = MediaQuery.of(context).size.width >= kWideBreakpoint;

        // THE SAME CHROME RULE AS THE AUTHED PAGE (miniapp_screen). On a narrow
        // screen the bar goes and a bare back button floats; when the event
        // opens on its artwork band the page starts at the very top, under the
        // status bar and that button, and the band grows by exactly that inset
        // so none of the art it had is spent behind them. A page that opens on
        // text still starts below the button.
        final floatingChrome =
            MediaQuery.sizeOf(context).width < kWideBreakpoint;
        final chromeInset =
            floatingChrome ? MediaQuery.paddingOf(context).top + 56 : 0.0;
        final artUnderChrome = floatingChrome && eventOpensOnArt(svc.build);
        final pinnedNav = buildPinnedNav(
          ast: ast,
          state: mergedState,
          tokens: tokens,
          onAction: (a, p) => _onAction(svc, a, p),
          rail: navWide,
        );

        // THE EVENT'S THEME, as the signed-in event screen sets it (walk,
        // Oct 1 2026): this was a bare ThemeData, so every Material piece on
        // a link guest's page – the RSVP's "I'm in", a picked chip, Cancel,
        // the bar's "Make your own" – came out Flutter's default purple on
        // every event, whatever its colours.
        final eventFace = tokens.inBodyFace(const TextStyle());
        return Theme(
          data: ThemeData(
            useMaterial3: true,
            fontFamily: eventFace.fontFamily,
            fontFamilyFallback: eventFace.fontFamilyFallback,
            colorScheme: ColorScheme.fromSeed(seedColor: tokens.accent, brightness: brightness),
            scaffoldBackgroundColor: tokens.bg,
            checkboxTheme: mimiCheckboxTheme(tokens: tokens),
            radioTheme: mimiRadioTheme(tokens: tokens),
          ),
          child: Scaffold(
            // The artwork runs to the top of the screen when the event opens on
            // it, so the bar is gone on narrow and the back button floats over
            // the band instead of cutting a flat strip out of it.
            appBar: floatingChrome
                ? null
                : AppBar(
                    backgroundColor: tokens.bg,
                    surfaceTintColor: Colors.transparent,
                    elevation: 0,
                    foregroundColor: tokens.textStrong,
                    automaticallyImplyLeading: false,
                    leading: _canGoBack(context) ? BackButton(onPressed: _goHome) : null,
                  ),
            body: wrapWithPinnedNav(
              // THE EVENT'S OWN ARTWORK, the same composition the authed page
              // draws (lib/widgets/page_artwork.dart). A shared link used to
              // open a flatter page than the one its host was looking at: the
              // ground, the hero band and the effect layer were all in this
              // payload and none of them was read.
              PageArtwork(
                event: svc.build,
                tokens: tokens,
                theme: astTheme,
                heroInset: artUnderChrome ? chromeInset : 0,
                children: [
                // The banners stand ABOVE the page, outside the ground, the
                // same way they do on the authed page - they are facts about
                // the event and the connection, not part of the event's own
                // words, and they must not scroll away from a guest.
                Positioned.fill(
                  child: Column(
                  children: [
                    if (svc.isReconnecting) const ReconnectingBanner(),
                    // ANNOUNCE-PLAN section 3: a guest who opens the link after
                    // the event was called off has to be told by the PAGE. Most
                    // of them have no account, so there was no message for them
                    // to have missed - this is the only place they can find out.
                    if (svc.isCancelled)
                      CalledOffBanner(reason: svc.cancelledReason),
                    // WALKS-37-40-PLAN §5: "Shh – it's a surprise."
                    if (!svc.isCancelled && svc.surpriseName != null)
                      SurpriseBanner(name: svc.surpriseName!),
                    Expanded(
                      child: PageGround(
                  tokens: tokens,
                  ground: eventGroundMap(svc.build),
                  child: SingleChildScrollView(
                    controller: _pageScroll,
                    physics: const AlwaysScrollableScrollPhysics(),
                    child: Padding(
                      // Chrome inset: the floating back button sits over the
                      // page, so content clears it - unless the band is drawn
                      // under it on purpose, where the inset is already inside
                      // the band's height.
                      padding: EdgeInsets.only(
                        top: artUnderChrome ? 0 : chromeInset,
                        bottom: floatingChrome
                            ? MediaQuery.paddingOf(context).bottom
                            : 0,
                      ),
                      child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AstRenderer(
                          ast: ast,
                          state: mergedState,
                          tokens: tokens,
                          anchors: _anchors,
                          onRenderProblem: (p) => reportRenderProblem(widget.buildId, p, 'guest'),
                          onAction: (actionId, payload) =>
                              _onAction(svc, actionId, payload),
                          // WALK-LOG Journey 30: "throw somewhere into the
                          // ring" – a guest on the link could vote on a place
                          // and never put one up; the search is open to them.
                          onPlaceSearch: (q) => svc.searchPlaces(q),
                          // MANUAL-LIFECYCLE-AUDIT F48: without it every
                          // MemberPicker drew nothing, so a link guest saw the
                          // awards and no way to pick anyone. The server's
                          // list_members already holds the guest-list gate.
                          onListMembers: () => svc.listMembers(),
                          ephemeral: _screenEphemeral,
                        ),
                        // UX-AUDIT-6 H1: over, or waiting for a spot – "Hear
                        // about <host>'s next events". Never in a preview: it
                        // is this viewer's own choice, not the event's.
                        if (!widget.previewing && hostFollowMoment(svc))
                          HostFollowCard(svc: svc, tokens: tokens),
                        // Room for a pinned StickyBar (see AstChrome below).
                        if (astHasStickyBar(ast, mergedState))
                          const SizedBox(height: 96),
                      ],
                      ),
                    ),
                  ),
                      ),
                    ),
                  ],
                  ),
                ),
                // The bare back button, floating on the artwork - the same
                // button the authed page floats (PageChromeButton). Only when
                // there is somewhere to go back TO (see _canGoBack).
                if (floatingChrome && _canGoBack(context))
                  Positioned(
                    top: 0,
                    left: 0,
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          kChromeHorizontalPadding,
                          10,
                          kChromeHorizontalPadding,
                          2,
                        ),
                        child: PageChromeButton(
                          tokens: tokens,
                          icon: Icons.arrow_back,
                          tooltip: 'Back',
                          onPressed: _goHome,
                        ),
                      ),
                    ),
                  ),
                // Pinned app chrome (StickyBar / Fab), fixed above the body.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: AstChrome(
                    ast: ast,
                    state: mergedState,
                    tokens: tokens,
                    onAction: (actionId, payload) =>
                        _onAction(svc, actionId, payload),
                    ephemeral: _screenEphemeral,
                    onRenderProblem: (p) => reportRenderProblem(widget.buildId, p, 'guest'),
                  ),
                ),
                ],
              ),
              pinnedNav,
              rail: navWide,
            ),
            // Growth on-ramp: a guest viewing a shared app always has a path to
            // the platform — back to the Mimi landing, or straight to sign-up.
            // A preview trades the sign-up bar (Mimi talking to a visitor, not
            // the host's event, and a chat that would post) for its banner –
            // down here, clear of the floating back button and the artwork.
            bottomNavigationBar: widget.previewing ? widget.previewBanner : _GuestCtaBar(
              wrapped: _pageWrapped(svc),
              // THE GUEST'S FIRST JOB FIRST (owner, Oct 1 2026): on a device
              // the RSVP sat three screens down while the bar's one big button
              // was "Make your own". Until they answer, the bar takes them to
              // it; Make your own comes back once they have.
              onAnswer: _unanswered(svc, ast)
                  ? () {
                      FunnelClient.instance.track('guest_bar_rsvp_tapped', buildId: widget.buildId);
                      // WALK-LOG Journey 30: while the group still picks the
                      // day the RSVP is hidden until the date is locked in, so
                      // the tap went nowhere. The vote is the first job then.
                      final rsvpShown = _anchors.contextFor(kRsvpAnchor) != null;
                      _scrollToAnchor(
                        !rsvpShown && _anchors.contextFor(kGroupPickAnchor) != null ? kGroupPickAnchor : kRsvpAnchor,
                      );
                    }
                  : null,
              // UX-AUDIT-2 L2: sign in, come straight back here (ReturnTo
              // already remembers this event), and add your photos.
              onKeepMemory: () {
                FunnelClient.instance.track('guest_keep_memory_tapped', buildId: widget.buildId);
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => _signIn(
                      'Keep this memory',
                      subtitle: "Sign in to add your photos and keep ${svc.appTitle ?? 'this event'}.",
                    ),
                  ),
                );
              },
              onBrand: () {
                FunnelClient.instance.track('guest_brand_tapped', buildId: widget.buildId);
                if (kIsWeb) {
                  openExternalUrl('${Uri.base.origin}/');
                } else {
                  _goHome();
                }
              },
              // GUESTS HAVE A VOICE (Sep 2026): the event chat is open to
              // anyone with the link — read first, name asked at the first
              // post. The dot marks messages that arrived since the guest
              // last opened the chat on this device.
              chatUnread: _newestChatId(svc) > _lastSeenChatId,
              onChat: () => _openChat(context, svc, tokens),
              onNotifications: svc.needsOnboarding
                  ? null
                  // INSIDE THE EVENT, IN ITS COLOURS (walk, Oct 1 2026): the
                  // event's own panel, as every second layer on an event is,
                  // not a white house sheet.
                  : () => showEventPanel<void>(
                        context: context,
                        tokens: tokens,
                        builder: (_) => EventPanelPage(
                          title: "What you'll hear",
                          child: _GuestMailSheet(
                            svc: svc,
                            onLeft: () {
                              if (mounted) setState(() => _leftEvent = true);
                            },
                          ),
                        ),
                      ),
              // GAP-PLAN E2: calendar citizenship — a dated/recurring event
              // offers its .ics to every guest, no account needed.
              onAddToCalendar: (svc.icsUrl != null && !_pageWrapped(svc))
                  ? () => openExternalUrl(svc.icsUrl!)
                  : null,
              // UX-AUDIT-2 L1: the intent rides the sign-in, so it lands on
              // create – not back on this event, which the address bar and
              // ReturnTo would otherwise reopen. Backing out forgets it.
              // CREATE-PLAN §16: and they say what they are planning FIRST –
              // the sheet opens signed out, and sign-in comes on Build, after
              // which the event is set up without a second Build.
              onAgent: svc.callerName == null || svc.callerName == 'Guest' ? null : () async {
                final token = svc.issuedGuestToken ?? await _guestToken();
                if (!mounted || token.isEmpty) return;
                await showAgentConnection(context, tokens: tokens, guest: (token: token, eventId: widget.buildId, shareToken: widget.shareToken));
              },
              onMakeYourOwn: () => runDeferred(
                context,
                'signed_out_create',
                signed_out_create.loadLibrary,
                () => signed_out_create.startSignedOutCreate(context, door: 'guest_page'),
              ),
            ),
          ),
        );
      },
    );
  }

  // UX-AUDIT L3: THE NEWEST MESSAGE THIS DEVICE HAS SEEN, kept per event on
  // the device. The dot used to compare an in-memory count that started at
  // zero against a list that only filled from live broadcasts — so a guest
  // who came back after twelve messages over the weekend saw no dot at all.
  // Now the page asks for the newest message when it opens, and the dot is
  // "newer than what I last saw here".
  int _lastSeenChatId = 0;

  String get _chatSeenKey => 'chat_seen_${widget.buildId}';

  int _newestChatId(BuildChannelService svc) {
    var newest = 0;
    final me = svc.memberKey;
    for (final m in svc.chatMessages) {
      final id = m['id'];
      // Your own words are never news to you.
      final mine = me != null && m['sender_key']?.toString() == me;
      if (id is int && id > newest && !mine) newest = id;
    }
    return newest;
  }

  Future<void> _primeChatDot(BuildChannelService svc) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastSeenChatId = prefs.getInt(_chatSeenKey) ?? 0;
    } catch (_) {}
    // One message is enough to know whether there is something new.
    await svc.loadMessages(limit: 1);
    if (mounted) setState(() {});
  }

  Future<void> _openChat(
    BuildContext context,
    BuildChannelService svc,
    DesignTokens tokens,
  ) async {
    await showCommunityChatDialog(
      context: context,
      channel: svc,
      tokens: tokens,
      currentUserId: -1,
      currentMemberKey: svc.memberKey,
      // WRITING TAKES AN ACCOUNT (owner, Sep 25 2026): sign in, come
      // straight back here (ReturnTo remembers this event), and write.
      onSignIn: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => _signIn(
            'Join the chat',
            subtitle: 'Sign in to write in the chat for ${svc.appTitle ?? 'this event'}.',
          ),
        ),
      ),
    );
    final newest = _newestChatId(svc);
    if (newest > _lastSeenChatId) {
      _lastSeenChatId = newest;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_chatSeenKey, newest);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  // CONVERSION LOOP (events pivot, Phase 4): after the day, the page's one
  // job for a guest is "make one for your thing". A dated page whose date
  // has passed flips the CTA copy.
  //
  // MULTIDAY-PLAN §2: "passed" is the platform's `over`, through the same
  // rule the rail and the memories wall read (`Build.dayIsOver`). Keyed on
  // the start date, a guest on day two of a weekend away got the
  // make-your-own end state and lost Add to calendar mid-trip.
  bool _pageWrapped(BuildChannelService svc) {
    final b = svc.build;
    if (b == null || b['lifecycle'] != 'dated') return false;
    final param = b['lifecycle_param']?.toString();
    if (param == null || param.length < 10) return false;
    final d = DateTime.tryParse(param.substring(0, 10));
    if (d == null) return false;
    final last = b['last_day']?.toString() ?? '';
    return Build.dayIsOver(
      over: b['over'] is bool ? b['over'] as bool : null,
      first: d,
      last: last.length >= 10 ? DateTime.tryParse(last.substring(0, 10)) : null,
    );
  }

  /// Open for answers, this guest has not given one, and the page asks.
  bool _unanswered(BuildChannelService svc, Map<String, dynamic> ast) {
    final rsvp = svc.rsvp;
    if (rsvp == null || rsvp['open'] != true || rsvp['mine'] != null) return false;
    if (svc.isCancelled || _pageWrapped(svc)) return false;
    bool has(dynamic n) {
      if (n is Map) {
        if (n['type'] == 'Rsvp' && n['for'] == null) return true;
        return n.values.any(has);
      }
      if (n is List) return n.any(has);
      return false;
    }

    return has(ast['screens']);
  }

  void _scrollToAnchor(String? anchor) {
    if (anchor == null || anchor.isEmpty) return;
    void attempt(int triesLeft) {
      if (!mounted) return;
      final ctx = _anchors.contextFor(anchor);
      if (ctx != null) {
        final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        Scrollable.ensureVisible(
          ctx,
          duration: still ? Duration.zero : const Duration(milliseconds: 350),
          curve: Curves.easeInOut,
          alignment: 0.1,
        );
        return;
      }
      if (triesLeft > 0) WidgetsBinding.instance.addPostFrameCallback((_) => attempt(triesLeft - 1));
    }

    attempt(5);
  }

  /// The effects a page action hands back – the ones that mean something to
  /// a guest. The rest (timers, exports, payments) stay the signed-in
  /// screen's.
  void _runEffects(BuildChannelService svc) {
    if (!mounted || svc.pendingEffects.isEmpty) return;
    final effects = List<Map<String, dynamic>>.from(svc.pendingEffects);
    svc.clearPendingEffects();
    final messenger = ScaffoldMessenger.maybeOf(context);
    for (final e in effects) {
      switch (e['type']) {
        case 'toast':
          final message = e['message']?.toString() ?? '';
          if (message.isEmpty || messenger == null) break;
          final label = e['action_label']?.toString();
          final id = e['action_id']?.toString();
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(SnackBar(
            content: Text(message),
            action: (label != null && label.isNotEmpty && id != null)
                ? SnackBarAction(label: label, onPressed: () => _onAction(svc, id, e['action_payload']))
                : null,
          ));
        case 'scroll_to':
          _scrollToAnchor(e['anchor']?.toString());
        case 'scroll_to_top':
          if (_pageScroll.hasClients) {
            _pageScroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
          }
        case 'haptic':
          HapticFeedback.selectionClick();
        case 'copy':
          Clipboard.setData(ClipboardData(text: e['text']?.toString() ?? ''));
          messenger?.showSnackBar(const SnackBar(content: Text('Copied'), duration: Duration(seconds: 1)));
        case 'open_url':
          final url = e['url']?.toString() ?? '';
          if (url.isNotEmpty) openExternalUrl(url);
        default:
          break;
      }
    }
  }

  Future<void> _onAction(
    BuildChannelService svc,
    String actionId,
    dynamic payload,
  ) async {
    // Platform back (MANUAL-LIFECYCLE-AUDIT F40): a PageHeader with no
    // authored back action emits this, and the guest's handler used to send
    // it to the server as an undefined action, so an auction lot's sheet
    // never closed. Same as the host's: unwind the screen trail, else leave.
    // Moving around is looking, so a preview takes it too.
    if (actionId == '__back__') {
      if (!svc.popScreen() && mounted) {
        final route = ModalRoute.of(context);
        if (route?.canPop == true) Navigator.of(context).maybePop();
      }
      return;
    }

    // UX-AUDIT-6 M5: A PREVIEW IS READ-ONLY. Moving around the page and
    // looking at the photos work as they do for a guest; anything that would
    // answer, post or save says so instead of silently doing nothing (the
    // server refuses it either way).
    if (widget.previewing) {
      const looking = {'__memory_open__', '__input_update__'};
      if (looking.contains(actionId) || _clientLocalAction(svc, actionId)) {
        if (actionId == '__input_update__' && payload is Map) {
          final bind = payload['bind']?.toString();
          if (bind != null && bind.isNotEmpty) await svc.updateInput(bind, payload['value']);
          return;
        }
        if (kPlatformIntents.contains(actionId)) {
          await handlePlatformIntent(context, svc, actionId, payload, onSignIn: _gateSignIn);
        } else {
          await svc.dispatchAction(actionId, payload: payload);
        }
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("This is a preview – a guest's tap would work here, yours isn't saved.")),
        );
      }
      return;
    }

    // OCCASION-PLAN §4: the renderer's sign-in doorway. Uploading is
    // account-only on purpose, so a guest who taps "add a photo" is sent to
    // the door rather than being shown a dead button. They come back to the
    // same event — the deeplink is still where they were.
    if (actionId == kSignInAction) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          // Said for what the tap was: a guest who already answered was told
          // to "join in" when all they wanted was to add a photo (WALK-LOG
          // Journey 39, Found broken 7). Photos take an account; they keep
          // their answer either way.
          builder: (_) => _signIn(
            (payload is Map && payload['reason'] == 'upload') ? 'Sign in to add photos' : 'Sign in to join in',
            subtitle: (payload is Map && payload['reason'] == 'upload')
                ? "Photos stay with the event's memories, so they need an account. You'll come back to this event – your answer stays as it is."
                : "You'll come back to this event.",
          ),
        ),
      );
      return;
    }

    // Input bindings (text fields, etc.) write to $local without a round-trip.
    if (actionId == '__input_update__' && payload is Map) {
      final bind = payload['bind']?.toString();
      if (bind != null && bind.isNotEmpty) {
        await svc.updateInput(bind, payload['value']);
      }
      return;
    }

    // Server-authoritative game move (bound TicTacToe/ConnectFour). The
    // renderer asks; the server rules. When the reply says THIS move ended
    // the game, fire the board's authored action with {winner} — exactly
    // once, on the mover's device only.
    if (actionId == '__game_move__' && payload is Map) {
      final bind = payload['bind']?.toString();
      final game = payload['game']?.toString();
      final move = payload['move'];
      if (bind != null && bind.isNotEmpty && game != null && move is Map) {
        final winner = await svc.gameMove(
          bind,
          game,
          move.map((k, v) => MapEntry(k.toString(), v)),
        );
        final followUp = payload['action_id']?.toString();
        if (winner != null &&
            winner.isNotEmpty &&
            followUp != null &&
            followUp.isNotEmpty) {
          await _onAction(svc, followUp, {'winner': winner});
        }
      }
      return;
    }

    // UX-AUDIT-4 M3: the RSVP card telling us what became of the email's
    // answer. Nothing goes to the server from here – the answer itself went
    // as an ordinary `__rsvp_set__` – only the funnel hears it.
    if (actionId == '__email_answer__' && payload is Map) {
      final answer = '${payload['answer'] ?? ''}';
      switch ('${payload['event'] ?? ''}') {
        case 'shown':
          EmailAnswer.shown();
        case 'sent':
          EmailAnswer.sent(answer);
        default:
          EmailAnswer.dismiss();
      }
      return;
    }

    // Platform-backed component intents (RSVP, DatePoll, Waitlist,
    // Guestbook, …) — server-authorized, never an authored action. The RSVP
    // path asks for a name itself when the server requires one.
    if (kPlatformIntents.contains(actionId)) {
      // Looking at the photos, or saving them, is not taking part – nor is
      // being shown the Chip in button (SETTINGS-PLAN §4).
      const looking = {'__memory_open__', '__memory_save_all__'};
      final shownOnly = actionId == '__chip_in__' && payload is Map && payload['event'] == 'shown';
      if (!_firstActionTracked && !looking.contains(actionId) && !shownOnly) {
        _firstActionTracked = true;
        _track('guest_first_action', {'action': actionId});
      }
      await handlePlatformIntent(context, svc, actionId, payload, onSignIn: _gateSignIn);
      return;
    }

    // "Just looking" on the name sheet means the tap doesn't happen
    // (MANUAL-LIFECYCLE-AUDIT F46).
    if (!await _maybePromptForName(svc, actionId) || !mounted) return;

    // GAP-PLAN D1: "participating" = the first server-bound action. Stamped
    // once per guest visit, before the dispatch so a rejected action still
    // counts as the guest having tried.
    if (!_firstActionTracked && !_clientLocalAction(svc, actionId)) {
      _firstActionTracked = true;
      _track('guest_first_action', {'action': actionId});
    }

    try {
      await svc.dispatchAction(actionId, payload: payload);
    } catch (_) {
      // Rejected guest actions (e.g. owner_only) surface through rendered state;
      // nothing else to do here.
    }
  }

  // ASK-NAME-AT-FIRST-ACTION: an unnamed guest's first SERVER-BOUND action on
  // an identity-bearing page opens the name prompt, once. Skippable, and the
  // skip says what it does: "Just looking" puts the sheet away and the tap
  // does NOT happen – it booked the nursery's 10:30 for nobody
  // (MANUAL-LIFECYCLE-AUDIT F46). It never traps either: the prompt is asked
  // once, so a guest who taps again acts without a name, having been asked.
  // Returns whether the action goes ahead. Pure client-side actions (navigation, tab
  // switches, $local writes, external links) never prompt: they carry no
  // identity, and interrupting a scroll-around with a form is exactly the
  // boot-time dialog this replaces.
  bool _namePrompted = false;

  Future<bool> _maybePromptForName(BuildChannelService svc, String actionId) async {
    if (_namePrompted) return true;
    if (!(svc.needsOnboarding && svc.identityMatters)) return true;
    if (_clientLocalAction(svc, actionId)) return true;
    if (_onlyLocal(svc, svc.ast?['actions']?[actionId], 0)) return true;
    // WALKS-37-40-PLAN §4 – A SHOP IS NOT A PARTY: an order never meets a
    // "Join" sheet. The order form already says who is buying, so they are
    // named from it instead.
    if (_hasCheckout(svc, svc.ast?['actions']?[actionId], 0)) {
      await _nameBuyer(svc);
      return true;
    }
    _namePrompted = true;
    _track('guest_name_prompted', {'action': actionId});
    await OnboardingDialog.show(
      context,
      svc,
      title: svc.appTitle != null ? 'Join ${svc.appTitle}' : "What's your name?",
      subtitle: 'Add your name so the host knows who you are.',
    );
    // Name-or-skip: the dialog is dismissible, so the outcome is whatever
    // the service says afterwards.
    final skipped = svc.needsOnboarding;
    _track(skipped ? 'guest_name_skipped' : 'guest_name_set', {'action': actionId});
    return !skipped;
  }

  bool _hasCheckout(BuildChannelService svc, Object? a, int depth) {
    if (depth > 6) return false;
    if (a is String) return _hasCheckout(svc, svc.ast?['actions']?[a], depth + 1);
    if (a is! Map) return false;
    if ('${a['type'] ?? ''}' == 'checkout') return true;
    final steps = a['steps'] ?? a['do'];
    return steps is List && steps.any((s) => _hasCheckout(svc, s, depth + 1));
  }

  // THE BUYER, NAMED FROM THE ORDER FORM (WALKS-37-40-PLAN §4). The page's
  // ContactCapture declares which of its fields are the buyer's own name and
  // email ("from": "caller_name" / "caller_email" – `Orders.contact_fields`
  // reads the same declaration). Naming them from those is what the join
  // sheet did, without asking twice – and it is what lets the order be
  // confirmed and "your order is ready" reach them, at the address they typed
  // on their own device. No name typed, nothing is sent: the order still goes.
  Future<void> _nameBuyer(BuildChannelService svc) async {
    String? from(String which) {
      String? found;
      void walk(Object? n) {
        if (found != null) return;
        if (n is Map) {
          final bind = '${n['bind'] ?? ''}';
          if (n['from'] == which && bind.startsWith(r'$local.')) {
            found = '${svc.localState[bind.substring(7)] ?? ''}'.trim();
            return;
          }
          n.values.forEach(walk);
        } else if (n is List) {
          n.forEach(walk);
        }
      }

      walk(svc.ast);
      return found;
    }

    final name = from('caller_name') ?? '';
    if (name.isEmpty) return;
    final contact = from('caller_email') ?? '';
    final email = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(contact) ? contact : null;
    await svc.setParticipant(name, email: email);
    // The same address already on this event (yesterday's order, another
    // device): carry on as a second record, the join sheet's "not me".
    if (svc.lastParticipantErrorCode == 'claimable') {
      await svc.setParticipant(name, email: email, anyway: true);
    }
    _track('buyer_named', {'email': email != null});
  }

  // An action that writes only this device's own drafts – a bag being
  // filled, a picked list – carries no identity either, even though it goes
  // by the server: a buyer's first "Add to bag" asked them to join the bake
  // sale, and the bag looked empty after (WALK-LOG Journey 40, Found broken
  // 5). The name is asked at the order, which is the first write anybody
  // else sees.
  static const _feedbackSteps = {'trigger_haptic', 'show_toast', 'celebrate', 'scroll_to', 'scroll_to_top'};

  bool _onlyLocal(BuildChannelService svc, Object? a, int depth) {
    if (depth > 6) return false;
    if (a is String) return _onlyLocal(svc, svc.ast?['actions']?[a], depth + 1);
    if (a is! Map) return false;
    final type = '${a['type'] ?? ''}';
    if (type == 'sequence') {
      final steps = a['steps'];
      return steps is List && steps.isNotEmpty && steps.every((s) => _onlyLocal(svc, s, depth + 1));
    }
    if (_feedbackSteps.contains(type) || type == 'set_local_fields') return true;
    return '${a['target'] ?? ''}'.startsWith(r'$local.');
  }

  // Mirrors the client-side short-circuits at the top of
  // BuildChannelService.dispatchAction — the action kinds that never reach
  // the server.
  bool _clientLocalAction(BuildChannelService svc, String actionId) {
    final action = svc.ast?['actions']?[actionId];
    if (action is! Map) return false;
    final type = action['type']?.toString();
    if (type == 'navigate' || type == 'set_local_fields' || type == 'open_url') {
      return true;
    }
    if (type == 'update_state') {
      final target = action['target']?.toString() ?? '';
      return target.startsWith(r'$local.');
    }
    return false;
  }
}

/// Persistent conversion bar shown under any guest-viewed app: a path back to
/// the Mimi landing, and a one-tap "make your own" into sign-up.
class _GuestCtaBar extends StatelessWidget {
  /// "Made with Mimi" – the brand link. The web opens Mimi in a NEW tab, so
  /// the event stays where the guest left it.
  final VoidCallback onBrand;
  final VoidCallback? onAgent;
  final VoidCallback onMakeYourOwn;

  /// Add-to-calendar (.ics) — null when the event has no calendar shape.
  final VoidCallback? onAddToCalendar;

  /// The event chat (guests have a voice). Always offered; posting asks for
  /// a name on the first message.
  final VoidCallback? onChat;
  final bool chatUnread;

  /// UX-AUDIT M9: this guest's own email switches — null until they have
  /// named themselves (before that, nothing is sent to them to switch off).
  final VoidCallback? onNotifications;

  /// True once a dated page's day has passed — the CTA leans into the
  /// guest→organizer loop ("every guest is a future organizer").
  final bool wrapped;

  /// Non-null while the guest has not answered an open RSVP: the bar's main
  /// button takes them to it, in place of "Make your own".
  final VoidCallback? onAnswer;

  /// UX-AUDIT-2 L2: after the event, the bar's main button is keeping the
  /// memory – signing in to add your photos is the hook, and the morning
  /// after is when it applies. "Make your own" stays, as the quiet option.
  final VoidCallback? onKeepMemory;

  const _GuestCtaBar({
    required this.onBrand,
    this.onAgent,
    required this.onMakeYourOwn,
    this.onAnswer,
    this.onKeepMemory,
    this.onAddToCalendar,
    this.onChat,
    this.chatUnread = false,
    this.onNotifications,
    this.wrapped = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 12, 6),
          // UX-AUDIT-4 M6: at 320 and iOS's largest text the one Row this was
          // overflowed by 476px – the "Make your own" a guest is being offered
          // was off the screen. An OverflowBar is the same row whenever it
          // fits, and stacks its two halves (and, inside, their parts) when it
          // does not, so every word stays whole and on screen.
          child: OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            overflowSpacing: 4,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                // THE WALK OF SEP 22: a "✨ Mimi" button led the bar. It was
                // the brand link home, wearing the host assistant's sparkle,
                // so a guest read it as "ask Mimi" – and on the web it
                // replaced the event with the landing, gone. The brand lives
                // in "Made with Mimi" now, which opens beside the event.
                children: [
                  if (onAgent != null)
                    IconButton(tooltip: 'Connect your agent', icon: const Icon(Icons.hub_outlined), onPressed: onAgent),
                  if (onAddToCalendar != null)
                    IconButton(
                      tooltip: 'Add to calendar',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.event_available_outlined, size: 20),
                      onPressed: onAddToCalendar,
                    ),
                  if (onChat != null)
                    IconButton(
                      // The dot is drawn, so it is said: "Chat, new messages".
                      tooltip: chatUnread ? 'Chat – new messages' : 'Chat',
                      visualDensity: VisualDensity.compact,
                      icon: Badge(
                        isLabelVisible: chatUnread,
                        smallSize: 8,
                        child: const Icon(Icons.forum_outlined, size: 20),
                      ),
                      onPressed: onChat,
                    ),
                  if (onNotifications != null)
                    IconButton(
                      tooltip: 'Emails from this event',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.notifications_none_outlined, size: 20),
                      onPressed: onNotifications,
                    ),
                ],
              ),
              if (wrapped && onKeepMemory != null)
                OverflowBar(
                  spacing: 4,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    TextButton(
                      onPressed: onMakeYourOwn,
                      child: const Text('Make your own'),
                    ),
                    FilledButton(
                      onPressed: onKeepMemory,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      ),
                      child: const Text('Keep this memory'),
                    ),
                  ],
                )
              else
                OverflowBar(
                  spacing: 10,
                  overflowSpacing: 4,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    TextButton(
                      onPressed: onBrand,
                      style: TextButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
                        textStyle: const TextStyle(fontSize: MimiType.caption),
                      ),
                      child: const Text('Made with Mimi'),
                    ),
                    // Once they have answered, "Make your own" is the quiet
                    // option, never a filled button where the RSVP stood – a
                    // runner's tap there left the race for a create screen
                    // (walk, Journey 35). After the event it leads again.
                    if (onAnswer == null && !wrapped)
                      TextButton(
                        onPressed: onMakeYourOwn,
                        child: const Text('Make your own'),
                      )
                    else
                      FilledButton(
                        key: onAnswer != null ? const ValueKey('guest-bar-rsvp') : null,
                        onPressed: onAnswer ?? onMakeYourOwn,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                        ),
                        child: Text(onAnswer != null ? 'RSVP' : 'Make an event for your thing'),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// UX-AUDIT M9 — WHAT THIS EVENT EMAILS ME, from the guest's own screen.
///
/// A guest with no account had exactly one control over this event's email:
/// the unsubscribe link, which stopped everything — "it's tomorrow at 7"
/// included. The mute always worked for them on the server; nothing on their
/// screen reached it. Two switches, each the server's answer rather than the
/// value asked for.
class _GuestMailSheet extends StatefulWidget {
  const _GuestMailSheet({required this.svc, required this.onLeft});
  final BuildChannelService svc;

  /// UX-AUDIT-5 L1: called once the guest is off the event.
  final VoidCallback onLeft;

  @override
  State<_GuestMailSheet> createState() => _GuestMailSheetState();
}

class _GuestMailSheetState extends State<_GuestMailSheet> {
  bool? _muted;
  bool? _chatMail;
  bool _busy = false;

  /// UX-AUDIT-8 M4 — AND WHAT IS ACTUALLY COMING. This sheet had the two
  /// switches and not the LIST, while the signed-in half of the same audience
  /// got both: "a list of things arriving with no way to stop any of them
  /// reads worse than not showing the list at all" was the argument for
  /// building that surface, and a link guest was shown neither half.
  ///
  /// `Coming.for_viewer/2` was already built for them — it is keyed on
  /// `member_key` and its own note says "so a link guest gets the same answer
  /// an account holder does, which is the point of the surface" — and the
  /// channel handler is ungated. It was a door, not a feature.
  List<Map> _coming = const [];

  @override
  void initState() {
    super.initState();
    widget.svc.mailPrefs().then((p) {
      if (!mounted || p == null) return;
      setState(() {
        _muted = p['muted'] == true;
        _chatMail = p['chat_mail'] != false;
      });
    });
    widget.svc.whatsComing().then((d) {
      if (!mounted) return;
      final rows = d['rows'];
      if (rows is List) setState(() => _coming = rows.whereType<Map>().toList());
    });
  }

  Future<void> _setMuted(bool v) async {
    setState(() => _busy = true);
    final settled = await widget.svc.muteEvent(v);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (settled != null) _muted = settled;
    });
  }

  Future<void> _setChat(bool v) async {
    setState(() => _busy = true);
    final settled = await widget.svc.setChatMail(v);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (settled != null) _chatMail = settled;
    });
  }

  /// UX-AUDIT-5 L1 — "Take me off this event", the link guest's own Leave.
  /// Asked once, because it cannot be undone from here. The host is not
  /// told (owner, Sep 19 2026: leaving is private).
  Future<void> _leave() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Take you off this event?'),
        content: const Text(
          'Your name, email and answer come off the list, and anything you '
          "said you'd bring is open for someone else. The host isn't sent anything about it.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Take me off')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    // UX-AUDIT-6 M3: somebody who paid is asked – never told on – whether the
    // host should hear, so they can be paid back.
    var tellPaid = false;
    final mine = widget.svc.rsvp?['mine'];
    if (mine is Map && mine['paid'] == true) {
      final tell = await askTellHostPaid(context);
      if (tell == null || !mounted) return;
      tellPaid = tell;
    }
    setState(() => _busy = true);
    final error = await widget.svc.leaveAsGuest(tellPaid: tellPaid);
    if (!mounted) return;
    if (error != null) {
      setState(() => _busy = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    Navigator.of(context).pop();
    widget.onLeft();
  }

  @override
  Widget build(BuildContext context) {
    final loaded = _muted != null && _chatMail != null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The panel's title says what this is: what reaches this guest
            // – by email, and in the chat they read on the event – and the
            // switches that stop it. It was titled "Emails" over chat posts.
            // UX-AUDIT-8 M4: WHAT IS COMING, above the switches that stop it.
            // In that order because the list is what makes the switches mean
            // anything - a mute with nothing named beside it is a guess about
            // what you are turning off. Quiet when the event has nothing
            // scheduled, which is the truthful empty state rather than a
            // heading over nothing.
            if (_coming.isNotEmpty) ...[
              for (final row in _coming)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(Icons.schedule, size: 15, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          row['detail']?.toString() ?? '',
                          // onSurfaceVariant, not outline: outline is a border
                          // colour, and the list read as switched off.
                          style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              const Divider(height: 20),
            ],
            if (!loaded)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else ...[
              SwitchListTile(
                value: _muted!,
                onChanged: _busy ? null : _setMuted,
                title: const Text('Mute this event'),
                // UX-AUDIT-10 M2: "only a change of plan will reach you" was
                // not true – the event page can message one person about their
                // own order, slot or turn, and that is not on the mute path.
                subtitle: const Text(
                  'Stops the reminders and chat notifications. The event can still tell you about your own part in it, and a change of plan always reaches you.',
                ),
              ),
              // THE CHAT NEVER EMAILS (owner, Sep 29 2026): what is new there
              // rides the event's other emails, so this switch would do
              // nothing. Hidden, not deleted – the plumbing stays.
              if (_kChatByEmail)
              SwitchListTile(
                value: _chatMail! && !_muted!,
                onChanged: (_busy || _muted!) ? null : _setChat,
                title: const Text('Chat by email'),
                subtitle: const Text('New messages from the chat, now and then. Reminders come either way.'),
              ),
              const Divider(height: 24),
              ListTile(
                enabled: !_busy,
                leading: const Icon(Icons.logout),
                title: const Text('Take me off this event'),
                subtitle: const Text('Your name and email come off the list.'),
                onTap: _busy ? null : _leave,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
