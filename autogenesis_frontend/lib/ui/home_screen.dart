import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../adaptive_modal.dart';
import '../widgets/centered_content.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_connection_screen.dart' show showAgentConnectionPrompt;
import 'home_welcome_sheet.dart';
import 'preview_screen.dart';
import 'push_primer_sheet.dart';

import '../auth/agent_browser_session.dart';
import '../auth/auth_state.dart';
import '../config.dart';
import 'slug_resolver_screen.dart' show followMovedAddress, resolveEventAddress;
import '../models/build.dart';
import '../models/rail_occasion.dart';
import '../services/user_channel_service.dart';
import '../theme/theme_provider.dart';
import '../services/funnel_client.dart';
import '../services/email_answer.dart';
import '../services/location_service.dart';
import '../services/push_service.dart';
import '../models/notification_item.dart';
import '../transport/socket_client.dart';
import '../widgets/app_open_tracker.dart';
import '../widgets/mimi_loading.dart';
import '../widgets/series_rounds_screen.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/mimi_star.dart';
import '../widgets/mimi_wordmark.dart';
import 'blank_event_form.dart';
import 'create_app_dialog.dart';
import '../services/return_to.dart' show CreateDraft;
import 'event_rail.dart';
import 'home_needs.dart';
import 'memories_screen.dart';
import 'memory_screen.dart';
import 'miniapp_screen.dart';
import '../widgets/event_messages.dart' show kCohostsTab, kGuestsTab, kHostLineTab;
import 'timeline_screen.dart';
import '../widgets/hidden_memories_card.dart' show openHiddenMemories;
import 'you_screen.dart';
import 'you_sheet.dart';
import '../models/template.dart';
import '../snackbar_ext.dart';
import '../widgets/paid_leave_ask.dart';
import '../widgets/house_palette.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.initialEventToken,
    this.initialEventBuildId,
    this.initialEventSlug,
    this.initialEventHandle,
    this.initialEventPath,
    this.initialInviteCode,
    this.openCreate = false,
  });

  /// UX-AUDIT-2 L1: the guest page's "Make your own" door signed this person
  /// in to MAKE an event – open create once the shell is live.
  final bool openCreate;

  /// AUTHED DEEP LINK (events pivot, Phase 1): a signed-in user opening an
  /// /e/ URL lands INSIDE that page as themselves — main.dart hands the link
  /// here instead of routing them into the anonymous guest experience. The
  /// token form resolves to a build id (and threads the share token into the
  /// join, so a link build admits an authed non-member at the external
  /// tier); the legacy integer form opens directly.
  final String? initialEventToken;
  final int? initialEventBuildId;
  final String? initialEventSlug;
  // ADDRESS-PLAN: mimi.example/<handle>/<event>, resolved like a slug.
  final String? initialEventHandle;
  final String? initialEventPath;
  final String? initialInviteCode;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  UserChannelService? _userChannel;
  bool _initializing = true;
  String? _initError;

  // Drives the launcher list so tapping the Mimi wordmark can scroll to top.
  final ScrollController _bodyScrollCtrl = ScrollController();

  final Map<int, DateTime> _generationStartedAt = {};
  // Builds whose subject-model question sheet is currently on screen — guards
  // against the push AND a tile tap raising two sheets for the same build.
  final Set<int> _questionSheetShowing = {};
  Timer? _tickTimer;

  // NEW: State for animated tile deletion
  final Set<int> _deletingIds = {};

 



  // First-ever home visit: a one-time tour of the shell. Gated ACCOUNT-LEVEL
  // (profile.seenHomeTour) so a veteran isn't re-toured on a new device and a
  // new account on a shared device still gets toured. The legacy device-local
  // pref is honored as a suppressor (a pre-migration veteran's main device
  // won't re-show; we backfill the account flag), and marking happens ON OPEN
  // — same policy as the first-build hint — so killing the app mid-sheet
  // can't re-show it. The bell row opens the alerts screen, and fresh accounts with no display name get an inline
  // name capture so shared apps never stamp a blank/handle name.
  //
  // Wait for the sheet to close before showing the next onboarding step.
  Future<bool> _maybeShowHomeWelcome() async {
    final profile = _userChannel?.myProfile;
    if (profile == null || profile.seenHomeTour) return false;

    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('seen_home_tour') ?? false) {
      // This device saw the old tour before the flag moved server-side.
      _userChannel?.markHomeTourSeen();
      return false;
    }

    if (!mounted) return false;
    final closed = Completer<bool>();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var shown = false;
      try {
        if (!mounted || _userChannel == null) return;
        // Mark seen on open (server + local, belt and suspenders).
        _userChannel!.markHomeTourSeen();
        prefs.setBool('seen_home_tour', true);

        shown = true;
        await showHomeWelcomeSheet(
          context,
          // The bell – the same door the chrome's bell opens.
          onOpenAlerts: () {
            if (mounted) _openAlerts(context);
          },
          onSaveName: profile.hasDisplayName
              ? null
              : (name) async {
                  await _userChannel?.updateProfile({'signature_name': name});
                },
        );
      } finally {
        closed.complete(shown);
      }
    });
    return closed.future;
  }

  /// UX-AUDIT-2 H1 — WHERE A TAPPED NOTIFICATION GOES.
  ///
  ///   * an invitation → the alerts, where its Going | Maybe | Can't are;
  ///   * a delivered alert → its bell row's own destination (`openAlertTarget`,
  ///     the one route both share), found by the id the push carries – read
  ///     fresh when the feed on hand does not have it yet;
  ///   * anything else about an event → the event.
  Future<void> _openPush(Map<String, String> data) async {
    final svc = _userChannel;
    if (svc == null || !mounted) return;
    final socket = context.read<SocketClient>();
    final kind = data['kind'] ?? '';
    FunnelClient.instance.track('push_opened', props: {'kind': kind});

    // An invitation, and the one morning brief across a host's events
    // (ASSISTANT-BLUEPRINT §3.8, `open: bell`): the bell, where the strip of
    // what waits on them sits on top.
    if (kind == 'invite' || data['open'] == 'bell') {
      _openAlerts(context);
      return;
    }

    // TEAMS-PLAN §2: an invitation to organize for a team, or news about one,
    // opens the team in Profile settings – where its invitation is answered.
    if (kind == 'team_invite' || kind == 'team') {
      await svc.getMyProfile();
      if (!mounted) return;
      await openYouScreen(context, svc, teamId: int.tryParse(data['team_id'] ?? ''));
      return;
    }

    final deliveryId = int.tryParse(data['delivery_id'] ?? '');
    if (deliveryId != null) {
      NotificationItem? find() {
        for (final n in svc.alertDeliveries) {
          if (n.id == deliveryId) return n;
        }
        return null;
      }

      var row = find();
      if (row == null) {
        await svc.refreshTimelineSources(force: true);
        row = find();
      }
      if (row != null && mounted) {
        openAlertTarget(context, svc, socket, row);
        return;
      }
    }

    final buildId = int.tryParse(data['build_id'] ?? '');
    if (buildId != null && mounted) {
      final known = svc.builds.where((b) => b.id == buildId);
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MiniappScreen(
            socketClient: socket,
            userChannelSvc: svc,
            buildId: buildId,
            isOwner: known.isNotEmpty && known.first.role == 'owner',
            // The alert row was not found (yet): the push still names the
            // one decision it is about.
            openDecision: data['open'] == 'decision'
                ? {
                    if ((data['intent'] ?? '').isNotEmpty) 'intent': data['intent']!,
                    if ((data['concern'] ?? '').isNotEmpty) 'concern': data['concern']!,
                  }
                : null,
            // A message's push lands on its conversation (owner, Sep 25
            // 2026): the group chat, the co-hosts room, or a private line
            // (MESSAGES-PLAN – a host on Guests, the guest on their own).
            openMessagesTab: switch (kind) {
              'chat' => 0,
              'host_chat' => kCohostsTab,
              'host_message' => kGuestsTab,
              'host_reply' => kHostLineTab,
              _ => null,
            },
          ),
        ),
      );
    }
  }

  Future<void> _showSignInPrompts(UserChannelService svc) async {
    final showedWelcome = await _maybeShowHomeWelcome();
    if (!mounted) return;
    await maybeAskForPush(context, svc);
    if (!mounted || !showedWelcome || kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await showAgentConnectionPrompt(context);
  }

  @override
  void initState() {
    super.initState();
    _initialize();
    // Load the device-local "last opened" stamps behind the launcher tiles'
    // quiet recency captions, then repaint once they're available.
    AppOpenTracker.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final svc = _userChannel;
      // Only generation/evolution labels need a one-second clock. Rebuilding
      // the complete launcher while idle cost layout for nothing.
      final hasLiveTimer = svc != null &&
          (svc.builds.any((b) => b.isGenerating) ||
              svc.evolvingBuilds.isNotEmpty);
      if (hasLiveTimer) setState(() {});
    });
  }

  // While the connect-failed screen is showing, watch the socket: the moment
  // it connects (phoenix_socket never stops retrying), restart initialization
  // automatically. One listener at a time.
  VoidCallback? _recoverListener;
  SocketClient? _recoverSocket;

  void _armAutoRecover(SocketClient socket) {
    if (_recoverListener != null) return;
    _recoverSocket = socket;
    late VoidCallback l;
    l = () {
      if (socket.isConnected && mounted && _initError != null) {
        socket.removeListener(l);
        _recoverListener = null;
        setState(() {
          _initializing = true;
          _initError = null;
        });
        _initialize();
      }
    };
    _recoverListener = l;
    socket.addListener(l);
  }

  // Manual retry from the error screen. The socket is already retrying on its
  // own; this just re-enters the wait with a fresh deadline.
  void _retryInit() {
    setState(() {
      _initializing = true;
      _initError = null;
    });
    _initialize();
  }

  Future<void> _initialize() async {
    final socket = context.read<SocketClient>();
    final auth = context.read<AuthState>();

    if (!socket.isConnected) {
      // 20s, not 5: connecting now does real serial work BEFORE the websocket
      // handshake (client descriptor from secure storage + a socket-token HTTP
      // round trip with its own timeout), so a cold start on cellular can
      // legitimately need more than 5 seconds. A too-short deadline here shows
      // a scary dead-end while phoenix_socket is still about to succeed.
      try {
        await socket.waitUntilConnected(timeout: const Duration(seconds: 20));
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _initializing = false;
          _initError = 'Socket connection timed out';
        });
        // Do NOT give up: phoenix_socket keeps retrying with backoff
        // underneath. If it connects after our deadline, recover on our own
        // instead of stranding the user on an error screen until app restart.
        _armAutoRecover(socket);
        return;
      }
    }

    final svc = UserChannelService(
      socketClient: socket,
      userId: auth.current!.userId,
    );

    try {
      await svc.join();
      for (final b in svc.builds) {
        if (b.isGenerating) {
          _generationStartedAt.putIfAbsent(b.id, () => DateTime.now());
        }
      }
      if (!mounted) return;
      _followHouseLook(svc);
      setState(() {
        _userChannel = svc;
        _initializing = false;
      });
      // Deep-linked page (see HomeScreen.initialEventToken): open it now that
      // the shell's services are live. Post-frame so the push lands above a
      // fully built home rather than mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOpenDeepLink());
      // Subject-model question pushes must surface WHEREVER the user is in the
      // shell (a Consumer only rebuilds what it wraps),
      // so listen at the screen level.
      svc.addListener(_onUserChannelSignal);
      // Present the welcome, notifications, and agent prompt in sequence.
      if (!AgentBrowserSession.isolated) {
        unawaited(_showSignInPrompts(svc));
      }
      // UX-AUDIT-2 H1: a tapped notification opens what it is about – the
      // same place its bell row opens – instead of this screen.
      if (!AgentBrowserSession.isolated) unawaited(PushService.instance.listenForTaps((data) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openPush(data));
      }));
      // COLD-START-PLAN §1 — the occasions this person's rail is prefilled
      // with. Fire-and-forget and deliberately NOT awaited before the first
      // paint: the server's first read for somebody may have to reach the
      // holidays provider, and a rail with no occasions is the rail this
      // product has always had.
      unawaited(svc.listOccasions());
    } catch (e) {
      // A stale token for a DELETED account still connects the socket, but the
      // server rejects the channel join with reason "account_deleted" (see
      // UserChannel.join). That isn't a transient load failure to surface as
      // "Could not load apps" — the session is simply gone. Clear it and fall
      // back to sign-in; RootRouter swaps in the AuthScreen once logged out.
      if (_isAccountGone(e)) {
        await auth.logout();
        return;
      }
      setState(() {
        _initializing = false;
        _initError = e.toString();
      });
    }
  }

  /// True when an init failure means the account no longer exists (deleted
  /// elsewhere, or this tab acting on an already-deleted account). The server
  /// signals this with the "account_deleted" reason/code; a genuine network or
  /// timeout error does NOT match, so we never log people out over a hiccup.
  bool _isAccountGone(Object e) => e.toString().contains('account_deleted');

  Future<void> _openCreateDialog() async {
    if (_userChannel == null) return;
    // A ROUTE, not a dialog. Create carries a prompt, a time shape, an
    // audience, five detail fields and 67 occasions, and the occasions want a
    // canvas a 480px dialog does not have - the wall was rendering one card
    // per row inside it. The screen returns the same CreateAppRequest through
    // the same pop, so nothing downstream changed.
    // Handed back ONCE: a sentence that reappeared and was not used is a
    // sentence they decided against, and offering it every time would make the
    // create box feel haunted.
    final carried = _lastFailedPrompt;
    if (carried != null) {
      _lastFailedPrompt = null;
      SharedPreferences.getInstance()
          .then((p) => p.remove(_kLastFailedPrompt))
          .catchError((_) => false);
    }

    final request = await Navigator.of(context).push<CreateAppRequest>(
      MaterialPageRoute<CreateAppRequest>(
        fullscreenDialog: true,
        builder: (sheet) => HouseScope(child: CreateAppDialog(
          svc: _userChannel!,
          onStartBlank: () => _openBlankEvent(sheet: sheet),
          // UX-AUDIT-8 M2: the sentence from the last build that failed. The
          // build itself is gone and never reached the rail - a failure is a
          // moment - but their WORDS were never the platform's to lose, and
          // this is the box they would otherwise retype them into.
          initialPrompt: carried,
          // Picking an occasion pushes the read-only preview ON TOP of this
          // screen (whose "Use this template" clones + opens it), so backing
          // out of a preview returns here rather than to the rail.
          onUseTemplate: _previewTemplate,
        )),
      ),
    );
    if (request == null || _userChannel == null) return;
    await _submitCreate(request);
  }

  Future<void> _openBlankEvent({BuildContext? sheet, String initialTitle = '', String? initialError}) async {
    final service = _userChannel;
    if (service == null) return;
    final nav = Navigator.of(context);
    final build = await nav.push<Build>(MaterialPageRoute(
      builder: (form) => HouseScope(child: BlankEventForm(
        initialTitle: initialTitle,
        initialError: initialError,
        onCreate: (title) async {
          final build = await service.createBlankEvent(title);
          if (form.mounted && ModalRoute.of(form)?.isCurrent == true) nav.pop(build);
        },
      )),
    ));
    if (build == null || !mounted) return;
    if (sheet != null) {
      if (!sheet.mounted || ModalRoute.of(sheet)?.isCurrent != true) return;
      nav.pop();
    }
    _openBuild(build, fresh: true);
  }

  /// What Build does with a request: the past lane, or a new event on the
  /// rail. Split out of [_openCreateDialog] (CREATE-PLAN §16) so a sentence
  /// typed before signing in is built through exactly the same path as one
  /// typed here — one way to make an event.
  Future<void> _submitCreate(CreateAppRequest request) async {
    if (_userChannel == null) return;

    // THE PAST LANE (PAST-PLAN §1) leaves before everything below it. There is
    // no generation, so there is no wait screen, no elapsed clock and no
    // best-effort GPS: the server clones the record page, applies the host's
    // facts and picks the artwork out of the bank before it replies, so the
    // event is ready by the time this returns and we open it.
    if (request.past) {
      await _createPastEvent(request);
      return;
    }

    // The clock starts at the TAP. Stamping it after the round-trip meant the
    // timer read 0:00 at the exact moment the tile appeared — it started
    // counting only once the wait was already over, hiding the very delay it
    // exists to make visible.
    final startedAt = DateTime.now();

    try {
      // Coordinates are BEST-EFFORT and must never gate the tile. This call can
      // walk an OS permission prompt and then wait up to 8s for a cold GPS fix,
      // and NOTHING renders while it does: the dialog has already popped and no
      // tile exists yet, so the app just looks frozen. The server prefers the
      // socket's own coords anyway (reported unawaited on join and reconnect)
      // and only falls back to these for older clients — so in the common case
      // we were blocking the create path on a value that gets discarded. Take
      // it only if it is already warm.
      final coords = await LocationService.getCurrentCoords().timeout(
        const Duration(milliseconds: 250),
        onTimeout: () => null,
      );
      // NOT awaited. `createBuild` puts an optimistic negative-id row on the
      // rail before the round trip and reconciles it when the real id lands,
      // so the tile appears on the TAP — which is the whole reason nothing is
      // pushed over the rail any more (see the block after this one).
      final pending = _userChannel!.createBuild(
        request.prompt,
        lat: coords?.lat,
        lon: coords?.lon,
        attachments: request.attachments,
        timeShape: request.timeShape,
        audience: request.audience,
        details: request.details,
        cohostEmails: request.cohostEmails,
        placeVote: request.placeVote,
        teamId: request.teamId,
      );

      // The tile's clock starts at the tap, and the tile is now the only thing
      // showing it.
      unawaited(
        pending.then((b) {
          _generationStartedAt[b.id] = startedAt;
          if (mounted) setState(() {});
        }).catchError((Object e) {
          // The create itself never landed — there is no build row to carry
          // the failure, so this snackbar IS the report, the way it is for
          // every other build failure here.
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBarCapped(
            SnackBar(
              content: Text(
                e is UserFacingException
                    ? e.message
                    : "Couldn't reach Mimi – check your connection and try again.",
              ),
            ),
          );
        }),
      );

      // ONE-PASS-PLAN, the client half: NOTHING IS PUSHED HERE ANY MORE.
      //
      // A fresh event is composed rather than generated now — intake plus the
      // copy pass, about five seconds — and the wait screen was a surface
      // built for three minutes. Its three jobs moved to the page it used to
      // stand in front of (Make it yours, `widgets/make_it_yours/`), so the create tap now
      // leaves the host on their own rail, watching the in-flight row's own
      // clock, and `_maybeAutoOpenCompletedBuild` opens the event the moment
      // it lands — the auto-open that was always there for a host who left
      // the wait, and is now the only path.
      //
      // `build_wait_screen.dart` is intact and still covered: the ESCALATION
      // lane is the same three minutes it always was, and the plumbing for a
      // surface over it should not have to be written twice.
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBarCapped(SnackBar(content: Text("Couldn't make the event – ${plainError(e)}")));
    }
  }

  /// THE PAST LANE'S LANDING for a request that already carries its answers
  /// (the past form, which nothing opens since Sep 27 2026 – kept plumbed).
  Future<void> _createPastEvent(CreateAppRequest request) async {
    if (_userChannel == null) return;
    try {
      final b = await _userChannel!.createPastEvent(
        title: request.name,
        timeShape: request.timeShape ?? const {'lifecycle': 'dated'},
        audience: request.audience,
        details: request.details,
        cohostEmails: request.cohostEmails,
        teamId: request.teamId,
      );
      if (!mounted) return;
      _openBuild(b);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text("Couldn't add the past event – ${plainError(e)}")),
      );
    }
  }

  /// ADD PAST EVENT, FROM MEMORIES (2026-09-13, owner). The door moved off the
  /// create page onto the wall it fills: somebody looking at their nights is
  /// the person who realises one is missing, and seeing the button there is
  /// what says the wall can be filled in backwards at all.
  ///
  /// NO FORM (owner, Sep 27 2026). The tap makes the event and opens it in
  /// Make it yours, which for a past event is where its Memories page is made
  /// and its people invited. A record needs a day that has passed, so it
  /// starts on YESTERDAY – already past everywhere, so it opens on its
  /// Memories page and sits in the gallery – and the When chip asks
  /// "Yesterday – was it?" until the host says.
  Future<void> _openPastEvent(BuildContext ctx) async {
    final svc = _userChannel;
    if (svc == null) return;
    final now = DateTime.now();
    final y = DateTime(now.year, now.month, now.day - 1);
    final iso = '${y.year.toString().padLeft(4, '0')}-${y.month.toString().padLeft(2, '0')}-${y.day.toString().padLeft(2, '0')}';
    try {
      final b = await svc.createPastEvent(timeShape: {'lifecycle': 'dated', 'param': iso});
      if (!mounted) return;
      _openBuild(b, fresh: true, pastDayGuess: iso);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text("Couldn't add the past event – ${plainError(e)}")),
      );
    }
  }
  // Read-only preview of a template — look before using. "Use this template"
  // inside the preview clones it.
  Future<void> _previewTemplate(AppTemplate template) async {
    if (_userChannel == null) return;
    try {
      final data = await _userChannel!.previewTemplate(template.slug);
      if (!mounted) return;
      final navigator = Navigator.of(context);
      // Hold the preview's route so, on ADOPT only, we can remove the
      // "Create a new page" dialog sitting directly beneath it (this template
      // preview is only ever launched from that dialog, so the route below is
      // always it).
      late final MaterialPageRoute<void> previewRoute;

      // THE TEMPLATE ROUTE WITHOUT A FORM (owner, Sep 26 2026). "Use this
      // template" used to open a long details form – name, when, where, who,
      // plus-ones, spots, cost, co-hosts – before the event existed. Make it
      // yours asks all of it on the real event, the same as for an event made
      // from a sentence, so the tap makes the event and opens it there. The
      // form's code stays: "Add past event" still asks its own questions.
      Future<bool> useTemplate() async {
        final b = await _userChannel!.cloneTemplate(template.slug, door: 'gallery');
        if (!mounted) return false;

        // COMMIT: the event is now officially theirs. Tear down the create
        // flow underneath so BACK from the event lands on home – not on the
        // "Create a new event" screen. Backing out of the preview WITHOUT
        // adopting still returns to it.
        if (previewRoute.isActive) navigator.removeRouteBelow(previewRoute);

        // After the preview's own pop lands (PreviewScreen._adopt pops it when
        // this returns true) – otherwise the just-pushed event is the topmost
        // route and that pop removes it.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openBuild(b, fresh: true, fromTemplate: true);
        });
        return true;
      }

      previewRoute = MaterialPageRoute<void>(
        builder: (_) => PreviewScreen(
          ast: Map<String, dynamic>.from(data['ast'] as Map? ?? {}),
          state: Map<String, dynamic>.from(data['state'] as Map? ?? {}),
          title: (data['title'] ?? template.title).toString(),
          adoptLabel: 'Use this template',
          event: data,
          // On a desktop-width window, the column where the desk will be.
          adoptNote: 'It opens as your event – name it, pick the day and change '
              'anything there. Nobody sees it until you invite them.',
          onAdopt: useTemplate,
        ),
      );
      navigator.push(previewRoute);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBarCapped(SnackBar(content: Text(e.toString())));
      }
    }
  }

  // COLD-START-PLAN §1.3 — AN OCCASION IS THE TEMPLATE, OPENED.
  //
  // The ordinary gallery clone with the day already declared: no model call,
  // no wait screen, no create sheet. After "Use this template" it IS any
  // other event, which is exactly why the date, the time, the guest list and
  // every setting are changed afterwards the same way they are on anything
  // else.
  //
  // THE ROW OPENS THE TEMPLATE, IT DOES NOT MAKE THE EVENT (walk, Journey 34,
  // Oct 3 2026): a stray tap on "Later · Friendsgiving" made a whole
  // Friendsgiving and opened it in edit mode – no look first, no way to say
  // no. It is the gallery's own preview now, with the gallery's own button;
  // backing out makes nothing.
  //
  // The row is dismissed once the event is made. It has done its job, and a
  // suggestion sitting next to the event it produced is two rows for one
  // thing.
  Future<void> _startOccasion(RailOccasion o, UserChannelService svc) async {
    FunnelClient.instance.track('occasion_previewed', props: {'slug': o.slug});
    try {
      final data = await svc.previewTemplate(o.slug);
      if (!mounted) return;
      final navigator = Navigator.of(context);

      Future<bool> useTemplate() async {
        final b = await svc.cloneTemplate(
          o.slug,
          title: o.label,
          timeShape: {'lifecycle': 'dated', 'param': o.date},
          door: 'occasion',
        );
        unawaited(svc.dismissOccasion(o.key));
        if (!mounted) return false;
        // After the preview's own pop lands (PreviewScreen._adopt pops it
        // when this returns true) – otherwise that pop removes the event.
        // A new event, like any other: it opens in Make it yours.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openBuild(b, fresh: true, fromTemplate: true);
        });
        return true;
      }

      navigator.push(MaterialPageRoute<void>(
        builder: (_) => PreviewScreen(
          ast: Map<String, dynamic>.from(data['ast'] as Map? ?? {}),
          state: Map<String, dynamic>.from(data['state'] as Map? ?? {}),
          title: o.label,
          adoptLabel: 'Use this template',
          event: data,
          adoptNote: "It opens as your event, already on ${o.label}'s day – name it, "
              'change the time and anything else there. Nobody sees it until you invite them.',
          onAdopt: useTemplate,
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBarCapped(SnackBar(content: Text('Could not open ${o.label}')));
    }
  }

  /// [fresh]: a new event the host just made – it opens in Make it yours.
  /// [fromTemplate]: made from a gallery template, so Make it yours adds the
  /// details rather than showing what Mimi read.
  ///
  /// [pastDayGuess]: a past event started on this day (ISO) until the host
  /// says – its When chip asks.
  void _openBuild(Build build, {bool fresh = false, bool fromTemplate = false, String? pastDayGuess}) {
    if (build.failed) return;
    // A STILL-BUILDING ROW IS NOT A DOOR. It was, while the wait screen was
    // the create flow's surface and leaving it stranded a host. With the wait
    // screen off the create path (ONE-PASS-PLAN) there is nothing behind this
    // row to go to: the event does not exist yet, and the moment it does
    // `_maybeAutoOpenCompletedBuild` opens it. The row's own clock is what
    // says so meanwhile.
    if (build.isGenerating) return;
    _navigateToBuild(build, isNewBuild: fresh, fromTemplate: fromTemplate, pastDayGuess: pastDayGuess);
  }

  // ONE door into the wait, from the create page and from the rail.
  // ONE MEMORY, off the archive wall — the platform's own view of an event
  // that has happened, without opening it. "Open the event" inside is the way
  // through to the after page, which is still the total thing.
  //
  // The read is live rather than cached: a memory gains photos and people
  // while it sits on the wall, and a stale one misses the point of the
  // surface. A failure opens the event instead of showing an error, because
  // the event is what they were reaching for.
  // MEMORIES-PLAN §5. Events you were at and are no longer on arrive in their
  // own list, because `builds` is the set you can ACT on and these you cannot.
  // They join the rail here so the archive wall is the whole of what you have
  // been to rather than the part of it you still have access to. The id guard
  // is the same one the friends' events use: it covers the moment between
  // being re-added and the next refresh.
  List<Build> _withMemories(List<Build> pages, UserChannelService svc) {
    if (svc.memories.isEmpty) return pages;
    final have = pages.map((b) => b.id).toSet();
    for (final card in svc.memories) {
      try {
        final b = Build.fromJson(card);
        if (!have.contains(b.id)) pages.add(b);
      } catch (e) {
        debugPrint('memory build parse error: $e');
      }
    }
    return pages;
  }

  // MEMORIES — the top-level browsing surface (MEMORIES-PLAN §4). The rail is
  // the reading surface and this is the dense view of the SAME rows: the past
  // set is bucketed by `Build.inMemories`, which is the rail's own rule on the
  // model plus ONE stated exception — a running series with a closed round is
  // on the rail AND in here (MEMORIES-PLAN §5; the reasoning is on the model).
  //
  // NO LONG-PRESS MENU here. Rename and delete are acts you take on a row you
  // are living with, and the rail row is the door to that sheet; a browsing
  // wall offers the way in and nothing else.
  void _openMemories(BuildContext ctx, UserChannelService svc) {
    final past = _pastPages(svc);

    // OPENING THE GRID IS WHAT CLEARS THE BADGE (SHELL-PLAN §4). Stamped by
    // the act of looking and by nothing else — not by opening one memory, not
    // by the rail refreshing, not on a timer. Fire-and-forget: a badge that
    // clears a second late is a badge; a door that waits on a round trip
    // before it opens is a broken door.
    unawaited(svc.markMemoriesSeen());

    Navigator.of(ctx).push(
      MaterialPageRoute(
        builder: (memoriesCtx) => HouseScope(child: MemoriesScreen(
          events: past,
          eventsOf: () => _pastPages(svc),
          onAddPast: () => _openPastEvent(memoriesCtx),
          refresh: svc,
          artFor: (b) => svc.archiveArtFor(b.id),
          onNeedArt: svc.listArchiveArt,
          // WHICH NIGHTS HAVE NEW PICTURES — not alerts and messages, which
          // is what this carried before. The bell already answers "what
          // happened while I was away" for the whole account; behind this
          // door the only question is which evenings grew. Computed against
          // the stamp READ BEFORE the write above, so the grid you open still
          // shows you what was new when you tapped.
          newFor: past.isEmpty ? null : _newMemoryFlags(svc, past),
          onOpen: (b) => _openMemory(b, svc),
          // HIDE FROM MY MEMORIES (owner, Sep 25 2026). What is hidden is
          // listed behind the eye in Photos & files (owner, Sep 27 2026).
          onSetHidden: (b, hidden) => svc.setMemoryHidden(b.id, hidden),
          onOpenHidden: (c) => openHiddenMemories(c, svc),
          // MEMORIES ON YOUR PROFILE lives with the memories (owner, Sep 27
          // 2026) – the switch is in the held tile's sheet.
          profileMemories: svc.profileMemories,
          onSetOnProfile: (b, shown) => svc.setProfileMemory(b.id, shown: shown, door: 'gallery'),
          onLikeMedia: (id, ref, liked) => svc.memoryLike(id, ref, liked: liked),
          onPinMedia: svc.memoryPin,
          downloadUrl: svc.mediaDownloadUrl,
          // THE QUICKVIEW — every picture from every event, newest first.
          // The wall answers "which nights do I have"; this answers "where is
          // that photograph". Same reads and the same gate, pivoted.
          loadAlbum: (offset, limit) =>
              svc.listAlbum(offset: offset, limit: limit),
          // ONE MEMORY'S FILES, for the tile's preview (owner, Sep 29 2026).
          loadFiles: (b) async {
            final album = await svc.listAlbum(buildId: b.id, limit: 60);
            return [for (final i in (album?['items'] as List? ?? const [])) if (i is Map) Map<String, dynamic>.from(i)];
          },
          onOpenEventById: (id) => _openBuildById(svc, id),
        )),
      ),
    );
  }

  /// Into an event a PICTURE came from, which carries an id and not a Build.
  ///
  /// DELIBERATELY DOES NOT POP THE ALBUM FIRST, where the memory view does:
  /// there you are leaving one summary for the fuller one, here you went
  /// looking for a single photograph, so back belongs at the photograph.
  void _openBuildById(UserChannelService svc, int id) {
    for (final b in svc.builds) {
      if (b.id == id) {
        _openBuild(b);
        return;
      }
    }

    // The server said this viewer could open it, so getting here means the
    // rail has not caught up rather than that the door is shut. Say so
    // instead of a tap that does nothing.
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      const SnackBar(content: Text("That event isn't loaded right now.")),
    );
  }

  /// Snapshot the "new since you last looked" answer for every past event,
  /// once, at the moment the door is tapped.
  ///
  /// A LIVE READ WOULD ERASE ITSELF. `markMemoriesSeen` moves the stamp the
  /// comparison is made against, so a callback that asked the service each
  /// time a tile painted would return false for everything by the time the
  /// grid finished its first frame — the dots would flicker out under the
  /// reader's thumb, which is precisely the thing they were there to show.
  bool Function(Build) _newMemoryFlags(
    UserChannelService svc,
    List<Build> past,
  ) {
    final fresh = <int>{
      for (final b in past)
        if (svc.hasNewMemories(b)) b.id,
    };
    return (b) => fresh.contains(b.id);
  }

  /// SHELL-PLAN §3 — an answer from a card on the rail.
  ///
  /// Thin on purpose. The service pushes it, the SERVER decides (the approval
  /// gate, the waitlist, the capacity, whether RSVPs are even open), and the
  /// server's own row comes back and replaces this client's copy. Nothing
  /// here computes anything about the event.
  ///
  /// A REFUSAL IS AN ANSWER TOO, and it says so in words rather than by
  /// leaving the pill where it was: "This event is full", "RSVPs are closed
  /// for this event", "Open the event to answer this one". A control that
  /// silently does nothing is worse than one that is not there.
  Future<void> _answerFromRail(
    BuildContext ctx,
    UserChannelService svc,
    Build b,
    String status,
  ) async {
    final error = await svc.answerRsvp(b.id, status);
    if (!mounted || error == null) return;

    // UX-AUDIT-5 H2: this event's Going step asks something they haven't
    // told the host yet – open the event with Going picked on the card.
    if (svc.lastAnswerCode == 'open_step') {
      StepAnswer.offer(b.id, status);
      _openBuild(b);
      return;
    }

    ScaffoldMessenger.of(ctx).showSnackBarCapped(
      SnackBar(
        content: Text(error),
        action: SnackBarAction(
          label: 'Open',
          onPressed: () => _openBuild(b),
        ),
      ),
    );
  }

  // Everything this person has been to, newest first. Same source as the rail
  // (`_withMemories` over the non-profile, non-failed builds) and the same past
  // rule, so the wall and the river never disagree about what has happened.
  // `inMemories` rather than `hasHappened`: a running series with a closed
  // round is here as one tile while it stays on the rail (MEMORIES-PLAN §5).
  List<Build> _pastPages(UserChannelService svc) {
    final pages = _withMemories(
      svc.builds.where((b) => !b.failed).toList(),
      svc,
    );
    final past = pages
        .where((b) => !b.isGenerating && b.inMemories() && !svc.isMemoryHidden(b))
        .toList();
    past.sort((a, b) => b.pastDay.compareTo(a.pastDay));
    return past;
  }

  Future<void> _openMemory(Build b, UserChannelService svc) async {
    // A past event opens its EVENT, not the memory view in front of it. The
    // memory view was a barrier with one real exit ("Open the event"), and
    // the page already carries the photos. MemoryScreen is only for the one
    // row that has no page to open — a memory-only event this viewer is no
    // longer on.
    // COMPONENT-CONTRACT-PLAN §4: a series is one tile; opening it lays its
    // rounds out big, to swipe or pick, and a round opens its own Memories.
    if (!b.memoryOnly && b.lifecycle == 'recurring' && (b.roundsClosed ?? 0) > 0) {
      final memory = await svc.archiveMemory(b.id);
      if (!mounted) return;
      if (memory != null) {
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (routeContext) => HouseScope(child: SeriesRoundsScreen(
              title: b.title ?? 'Every round',
              memory: memory,
              onOpenRound: (date) => _navigateToBuild(b, roundDate: date),
              onOpenLive: () {
                Navigator.of(routeContext).pop();
                _openBuild(b);
              },
            )),
          ),
        );
        return;
      }
    }
    if (!b.memoryOnly) {
      _openBuild(b);
      return;
    }

    final memory = await svc.archiveMemory(b.id);
    if (!mounted) return;

    if (memory == null) {
      // A memory-only event has no page to fall back to — that is what makes
      // it memory-only — so say so instead of opening a door that refuses.
      if (b.memoryOnly) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          const SnackBar(content: Text("That memory isn't loading right now.")),
        );
        return;
      }
      _openBuild(b);
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => HouseScope(child: MemoryScreen(
          memory: memory,
          onOpenEvent: () {
            Navigator.of(context).pop();
            _openBuild(b);
          },
          // MEMORIES-PLAN §2/§4 — the like and the host's cover pin. Both are
          // platform acts on a platform surface, so they go straight to the
          // user channel rather than through the event's own page.
          onLike: (ref, liked) => svc.memoryLike(b.id, ref, liked: liked),
          onPin: (ref) => svc.memoryPin(b.id, ref),
          downloadUrl: svc.mediaDownloadUrl,
          zipUrl: () => svc.memoryZipUrl(b.id),
        )),
      ),
    );
  }



  Future<void> _confirmAndDelete(Build build, UserChannelService svc) async {
    // Anyone but the owner LEAVES – a co-host, a member, a guest with an
    // account (CLEANUP-PLAN §9 row 24 made this reachable for them).
    final isOwner = build.role == 'owner';
    final actionName = isOwner ? 'Delete' : 'Leave';
    final title = build.title ?? 'this event';
    final happened = build.hasHappened();

    // MEMORIES-PLAN §9. "This will permanently remove it for everyone" is true
    // and says nothing: it is the same sentence for an empty draft and for a
    // night twelve people photographed. The server counts what is actually
    // there, including how many people would lose it from their own memories,
    // and null means there is nothing worth naming.
    final toll = isOwner ? await svc.deletePreview(build.id) : null;
    if (!mounted) return;

    final body = isOwner
        ? (toll ??
            'This permanently removes "$title" for everyone. It can\'t be undone.')
        : happened
            // MEMORIES-PLAN §5: leaving an event that has already happened
            // takes you off the page, not out of your own year. Saying you
            // will "no longer have access" would be the platform describing
            // the old behaviour.
            ? 'You\'ll come off the guest list for "$title". It has already happened, so it stays in your memories.'
            // A RUNNING series with closed rounds: the server keeps the fact
            // (`Memberships.memory?/1`), so the rounds that already happened
            // stay in memories while the live one is left.
            : build.inMemories()
                ? 'You\'ll come off the guest list for "$title". The rounds that already happened stay in your memories.'
                : 'You will no longer have access to "$title". The owner will not be notified.';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('$actionName "$title"?'),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            // Deleting is destructive (the house danger button); leaving is
            // an ordinary act and gets the everyday pill.
            style: isOwner ? mimiDangerStyle() : MimiPill.styleOf(context),
            onPressed: () => Navigator.pop(c, true),
            child: Text(actionName),
          ),
        ],
      ),
    );

    if (confirm == true) {
      setState(() => _deletingIds.add(build.id));
      try {
        if (isOwner) {
          await svc.deleteBuild(build.id);
        } else {
          // UX-AUDIT-6 M3: they paid – ask whether the host should hear.
          var tellPaid = false;
          if (build.myRsvp?['paid'] == true && mounted) {
            final tell = await askTellHostPaid(context);
            if (tell == null) return;
            tellPaid = tell;
          }
          await svc.leaveBuild(build.id, tellPaid: tellPaid);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBarCapped(
            SnackBar(content: Text(e.toString()), backgroundColor: Colors.red),
          );
        }
      } finally {
        if (mounted) setState(() => _deletingIds.remove(build.id));
      }
    }
  }

  // One-shot: resolve the deep-linked /e/ token (or take the legacy id) and
  // push the page as the signed-in user, share token threaded into the join.
  bool _deepLinkHandled = false;

  @override
  void didUpdateWidget(covariant HomeScreen old) {
    super.didUpdateWidget(old);
    // A WARM universal-link tap rebuilds this widget with new link args while
    // the State survives — re-arm the one-shot so the new page opens.
    final changed = widget.initialEventToken != old.initialEventToken ||
        widget.initialEventBuildId != old.initialEventBuildId ||
        widget.initialEventSlug != old.initialEventSlug ||
        widget.initialEventPath != old.initialEventPath ||
        widget.initialEventHandle != old.initialEventHandle;
    final hasLink = widget.initialEventToken != null ||
        widget.initialEventBuildId != null ||
        widget.initialEventSlug != null ||
        widget.initialEventPath != null;
    if (changed && hasLink) {
      _deepLinkHandled = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOpenDeepLink());
    }
    if (widget.openCreate && !old.openCreate) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOpenDeepLink());
    }
  }

  bool _createOpened = false;

  Future<void> _maybeOpenDeepLink() async {
    // UX-AUDIT-2 L1: create wins over any link – the door that sent them to
    // sign in was "Make your own", not the event it stood on.
    if (widget.openCreate) {
      if (_createOpened || _userChannel == null) return;
      _createOpened = true;
      _deepLinkHandled = true;
      // CREATE-PLAN §16: they already described it and tapped Build before
      // signing in — that tap was the decision, so it is built now rather than
      // asked for again. No draft (the older "Make your own" path, or one that
      // expired) opens create as before.
      final draft = await CreateDraft.take();
      FunnelClient.instance.track('signin_returned_to_create', props: {'draft': draft != null});
      if (draft != null && draft.blank) {
        if (!mounted) return;
        try {
          final build = await _userChannel!.createBlankEvent(draft.prompt);
          if (mounted) _openBuild(build, fresh: true);
        } catch (e) {
          if (mounted) await _openBlankEvent(initialTitle: draft.prompt, initialError: plainError(e));
        }
        return;
      }
      if (draft != null) {
        await _submitCreate(CreateAppRequest(draft.prompt, const [], timeShape: draft.timeShape));
        return;
      }
      await _openCreateDialog();
      return;
    }
    if (_deepLinkHandled) return;
    final token = widget.initialEventToken;
    final slug = widget.initialEventSlug;
    final handle = widget.initialEventHandle;
    final path = widget.initialEventPath;
    int? id = widget.initialEventBuildId;
    if (token == null && id == null && slug == null && path == null) return;
    _deepLinkHandled = true;

    String? shareToken;
    // An ADDRESS (custom address or /<handle>/<event>) resolves to the build
    // and, on an anyone-with-the-link event, its join key – which a signed-in
    // non-member needs exactly as a guest does. Unresolvable: stay on home.
    if (slug != null || path != null) {
      final r = await resolveEventAddress(slug: slug, handle: handle, path: path);
      // An old custom address whose event is now a memory: the browser goes
      // to the event's own path, and this shell opens it from there.
      if (r != null && followMovedAddress(r)) return;
      if (r != null) {
        id = r.buildId;
        shareToken = r.shareToken;
      }
    }
    if (token != null) {
      try {
        final uri = Uri.parse(
            '${Config.apiBase}/public/resolve_token/${Uri.encodeComponent(token)}');
        final resp = await http.get(uri).timeout(const Duration(seconds: 10));
        if (resp.statusCode == 200) {
          final data = jsonDecode(resp.body);
          if (data['build_id'] is int) {
            id = data['build_id'] as int;
            final st = data['share_token']?.toString();
            if (st != null && st.isNotEmpty) shareToken = st;
          }
        }
      } catch (_) {
        // Unresolvable link — stay on home rather than erroring the shell.
      }
    }
    if (id == null || !mounted || _userChannel == null) return;

    final socket = context.read<SocketClient>();
    final openId = id;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MiniappScreen(
          socketClient: socket,
          userChannelSvc: _userChannel!,
          buildId: openId,
          shareToken: shareToken,
          inviteCode: widget.initialInviteCode,
        ),
      ),
    );
  }

  void _navigateToBuild(Build build, {bool isNewBuild = false, bool fromTemplate = false, String? pastDayGuess, String? roundDate, String? openGap}) {
    final socket = context.read<SocketClient>();
    final svc = _userChannel!;
    // A friend's event off the rail (events from people you know) is opened
    // as a non-member: the share token IS the invite on a link event.
    final isOwner = build.role != 'collaborator' && !build.fromSomeoneYouKnow;

    Widget page() => MiniappScreen(
          socketClient: socket,
          userChannelSvc: svc,
          buildId: build.id,
          titleHint: build.title,
          isNewBuild: isNewBuild,
          fromTemplate: fromTemplate,
          pastDayGuess: pastDayGuess,
          isOwner: isOwner,
          appIcon: build.icon,
          eventCard: build,
          shareToken: build.fromSomeoneYouKnow ? build.shareToken : null,
          roundDate: roundDate,
          openGap: openGap,
        );

    // REVEAL: a freshly generated app MATERIALIZES — a scale-up + fade so the
    // ~10s build lands as a moment, not a plain push. Only for brand-new builds,
    // and skipped under OS reduce-motion. Normal opens keep the platform push.
    // Invitations can also be sent inside the event or immediately after creating it.
    void refreshFirstInvite() {
      if (mounted && build.offerFirstInvite) unawaited(svc.listBuilds());
    }
    if (isNewBuild && !MediaQuery.of(context).disableAnimations) {
      Navigator.of(context).push(
        PageRouteBuilder(
          transitionDuration: const Duration(milliseconds: 420),
          reverseTransitionDuration: const Duration(milliseconds: 240),
          pageBuilder: (_, __, ___) => page(),
          transitionsBuilder: (_, anim, __, child) {
            final curved =
                CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
            return FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.92, end: 1.0).animate(curved),
                child: child,
              ),
            );
          },
        ),
      ).then((_) => refreshFirstInvite());
    } else {
      Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => page()))
          // Back out of a past event: its tile may have a new face (a photo
          // added on the page wins the cover), and the art cache never expires.
          .then((_) {
        refreshFirstInvite();
        if (build.inMemories()) {
          unawaited(svc.refreshArchiveArt(build.id));
        }
        // HOME NEEDS: a host's desk may have put things down or sent them,
        // and Waiting on you, Coming up and the card's dot and gap read the
        // desk's saved copy.
        if (build.role == 'owner' || build.isCohost) {
          unawaited(svc.refreshNotifications());
        }
      });
    }
  }

  void _maybeAutoOpenCompletedBuild(UserChannelService svc) {
    final completedId = svc.lastCompletedBuildId;
    if (completedId == null) return;

    // DO NOT consume before we know we can act. This runs inside a Consumer
    // builder, so it also fires while another route (the wait screen) is on
    // top, and it fires on the notify that lands BEFORE the refreshed rows do
    // — consuming in either case threw the auto-open away and the event never
    // opened. It is held until it is used, or until the build is gone.
    final isOnTop = ModalRoute.of(context)?.isCurrent ?? false;
    if (!isOnTop) return;

    final build = svc.builds.firstWhere(
      (b) => b.id == completedId,
      orElse: () => Build(id: -1),
    );

    // Not in the list at all: nothing is ever going to act on this id, so it
    // must not sit there arming a stale open the next time home is on top.
    if (build.id == -1 || build.failed) {
      svc.consumeCompletedBuild();
      return;
    }

    // Still generating means the rows have not caught up with the push yet.
    // Keep the id and act on the next notify.
    if (build.isGenerating) return;

    svc.consumeCompletedBuild();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _navigateToBuild(build, isNewBuild: true);
    });
  }

  // A build_question push arrived: generation paused to ask who will use the
  // app. Raise the one-tap chip sheet immediately if this screen is on top —
  // the asker is usually still watching the tile they just created.
  // DARK MODE IS THE ACCOUNT'S (HOUSE-PALETTE-PLAN): whatever the profile
  // says – set here, on another device, or never (light) – is the look.
  static bool _houseLookCounted = false;

  // Follows the profile when IT changes, so a switch flipped in Profile
  // settings (which changes the look at once) is not undone by a channel
  // signal that lands before the save does.
  bool? _houseLookSeen;

  void _followHouseLook(UserChannelService svc) {
    final profile = svc.myProfile;
    if (profile == null || profile.darkMode == _houseLookSeen) return;
    _houseLookSeen = profile.darkMode;
    try {
      context.read<ThemeProvider>().setDarkMode(profile.darkMode);
    } on ProviderNotFoundException {
      return;
    }
    if (!_houseLookCounted) {
      _houseLookCounted = true;
      FunnelClient.instance.track('house_palette_viewed', props: {'mode': profile.darkMode ? 'dark' : 'light'});
    }
  }

  void _onUserChannelSignal() {
    final svc = _userChannel;
    if (svc == null || !mounted) return;
    _followHouseLook(svc);

    // BUILD FAILURES are a moment, not a state (events pivot): the rail
    // doesn't render failed builds, so the snackbar here is the entire
    // signal — the server's friendly reason (a decline names what the
    // platform CAN do instead), shown once per failure.
    if (svc.generatingErrorSeq != _shownGenErrorSeq) {
      _shownGenErrorSeq = svc.generatingErrorSeq;
      final msg = svc.generatingError;
      final failedId = svc.failedBuildId;
      final retry = svc.failedRetryable && failedId != null;
      if (msg != null && msg.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final messenger = ScaffoldMessenger.of(context);
          messenger.showSnackBarCapped(
            SnackBar(
              content: Text(msg),
              // Long enough to reach for the button; a decline has none.
              duration: Duration(seconds: retry ? 10 : 6),
              // TRY AGAIN: the same request on the same row – nothing to
              // type twice (PRODUCT-FLOW "A failed build is a dead end").
              action: retry
                  ? SnackBarAction(
                      label: 'Try again',
                      onPressed: () async {
                        _generationStartedAt[failedId] = DateTime.now();
                        final err = await svc.retryBuild(failedId);
                        if (err != null && mounted) {
                          messenger.showSnackBarCapped(SnackBar(content: Text(err)));
                        }
                      },
                    )
                  : null,
            ),
          );
        });
      }
    }

    final qid = svc.lastQuestionedBuildId;
    if (qid == null) return;
    svc.consumeQuestionedBuild();
    final build = svc.builds.firstWhere(
      (b) => b.id == qid,
      orElse: () => Build(id: -1),
    );
    if (build.id == -1 || build.pendingQuestion == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final isOnTop = ModalRoute.of(context)?.isCurrent ?? false;
      // Not on top (user is inside another app/screen): the tile keeps its
      // "needs your answer" state and the timed fallback covers walk-aways.
      if (isOnTop) _showBuildQuestionSheet(build);
    });
  }

  Future<void> _showBuildQuestionSheet(Build build) async {
    final svc = _userChannel;
    if (svc == null || !mounted) return;
    if (_questionSheetShowing.contains(build.id)) return;
    _questionSheetShowing.add(build.id);
    try {
      final choice = await showAdaptiveSheet<String>(
        context: context,
        maxWidth: 460,
        showDragHandle: true,
        builder: (ctx) => _BuildQuestionSheet(buildData: build),
      );
      // Dismissed without answering: the tile keeps "needs your answer" and
      // the server's timed fallback proceeds with the best guess.
      if (choice == null) return;
      final ok = await svc.answerBuildQuestion(build.id, choice);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          const SnackBar(
            content: Text('Already building – Mimi made the call for you.'),
          ),
          mimi: MimiPose.calm,
        );
      }
    } finally {
      _questionSheetShowing.remove(build.id);
    }
  }

  /// Elapsed clock only ("0:12"), empty when we never saw the start. The word
  /// "Building" is composed at the call site now that the title owns the tile's
  /// main line and the clock rides in the meta line beneath it.
  String _elapsedLabel(int buildId) {
    final start = _generationStartedAt[buildId];
    if (start == null) return '';
    final elapsed = DateTime.now().difference(start);
    final mins = elapsed.inMinutes;
    final secs = elapsed.inSeconds % 60;
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  // Failed builds carry nothing worth keeping (just the prompt) and have no
  // UI anymore, so they'd otherwise sit invisibly in the account forever.
  // Silently delete them, once each — the guard set stops a re-fire while
  // the round-trip is in flight. Owner-only server-side; joined pages can't
  // reach a failed state for a viewer anyway.
  final Set<int> _failedPruneRequested = {};

  // Last failure snackbar shown (see _onUserChannelSignal).
  int _shownGenErrorSeq = 0;

  // UX-AUDIT-8 M2 — A MOMENT THE HOST WAS PRESENT FOR.
  //
  // A failure is a moment and not a state (events pivot), and the rail still
  // renders nothing. But the moment was fired by the socket push: generation
  // takes minutes, putting the device down while it runs is the ordinary
  // thing to do, and a host who did came back to no event, no message and no
  // sentence. The moment was spent on an empty room.
  //
  // So it WAITS for them. The failed build already comes down in `svc.builds`
  // and the rail already filters it out, so it can sit there unrendered for
  // one open; the snackbar fires then, and the row is pruned immediately
  // after. One appearance, nothing lingering, nothing red.
  //
  // Persisted because the whole point is surviving a restart: `_shownGenErrorSeq`
  // lives in memory, which is exactly why the old snackbar could not.
  static const _kSpokenFailures = 'failed_builds_spoken';
  static const _kLastFailedPrompt = 'failed_build_prompt';

  Set<String> _spokenFailures = {};
  bool _spokenLoaded = false;

  /// The sentence from the last build that failed, handed back to the create
  /// box. Cleared once it has been.
  String? _lastFailedPrompt;

  /// UX-AUDIT-8 M2 — say it once, THEN prune.
  ///
  /// This used to delete every failed build the moment the home screen
  /// painted, sparing only the one a LIVE snackbar was offering a retry on.
  /// That exception was in memory, so a host who missed the snackbar came back
  /// to the row, the event and the sentence they typed already deleted, with
  /// nothing having said why.
  ///
  /// Now a failure this device has not spoken about is spoken about first. The
  /// rail still renders nothing either way.
  Future<void> _pruneFailedBuilds(UserChannelService svc) async {
    if (!_spokenLoaded) {
      await _loadSpokenFailures();
      if (!mounted) return;
    }

    for (final b in svc.builds) {
      if (!b.failed || b.role != 'owner') continue;

      // The failure the snackbar is offering Try again on stays until it is
      // tried or the app is next opened.
      if (b.id == svc.failedBuildId && svc.failedRetryable) continue;

      // Not yet spoken about: this is the open it waited for.
      if (!_spokenFailures.contains('${b.id}')) {
        await _speakFailure(svc, b);
        if (!mounted) return;
      }

      if (_failedPruneRequested.add(b.id)) {
        // Fire-and-forget; listBuilds refreshes on the server's own push.
        svc.deleteBuild(b.id).catchError((_) {});
      }
    }
  }

  Future<void> _loadSpokenFailures() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _spokenFailures = (prefs.getStringList(_kSpokenFailures) ?? const []).toSet();
      _lastFailedPrompt = prefs.getString(_kLastFailedPrompt);
    } catch (_) {
      // A device with no usable storage speaks about each failure once per
      // run rather than never - the wrong direction to fail is silence.
      _spokenFailures = {};
    }
    _spokenLoaded = true;
  }

  /// The deferred moment: the same sentence and the same Try again the live
  /// snackbar carries, shown on the first open after it happened.
  Future<void> _speakFailure(UserChannelService svc, Build b) async {
    _spokenFailures.add('${b.id}');

    // Their words are kept even though the build is not - see `_openCreateDialog`.
    final prompt = (b.prompt ?? '').trim();
    if (prompt.isNotEmpty) _lastFailedPrompt = prompt;

    try {
      final prefs = await SharedPreferences.getInstance();
      // Bounded: this only has to outlive a restart, not a year.
      await prefs.setStringList(_kSpokenFailures, _spokenFailures.take(50).toList());
      if (prompt.isNotEmpty) await prefs.setString(_kLastFailedPrompt, prompt);
    } catch (_) {}

    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final retry = b.retryable;

    messenger.showSnackBarCapped(
      SnackBar(
        content: Text(
          prompt.isEmpty
              ? "That one didn't come out."
              : "\"$prompt\" didn't come out – your words are saved.",
        ),
        duration: Duration(seconds: retry ? 10 : 6),
        action: retry
            ? SnackBarAction(
                label: 'Try again',
                onPressed: () async {
                  _generationStartedAt[b.id] = DateTime.now();
                  final err = await svc.retryBuild(b.id);
                  if (err != null && mounted) {
                    messenger.showSnackBarCapped(SnackBar(content: Text(err)));
                  }
                },
              )
            : null,
      ),
    );
  }

  void _pruneFinishedBuilds(List<Build> builds) {
    final stillGenerating = builds
        .where((b) => b.isGenerating)
        .map((b) => b.id)
        .toSet();
    _generationStartedAt.removeWhere((id, _) => !stillGenerating.contains(id));
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _userChannel?.removeListener(_onUserChannelSignal);
    _bodyScrollCtrl.dispose();
    _userChannel?.dispose();
    if (_recoverListener != null) {
      _recoverSocket?.removeListener(_recoverListener!);
      _recoverListener = null;
    }
    super.dispose();
  }

  // Tapping the Mimi wordmark scrolls the rail back to the top.
  void _scrollToTop() {
    if (_bodyScrollCtrl.hasClients) {
      _bodyScrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_initError != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.wifi_off_rounded, size: 40, color: Colors.grey),
                const SizedBox(height: 16),
                Text(
                  "Can't reach Mimi right now",
                  style: roleStyle(TextRole.section, house: context.house),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'Still trying to connect – this usually resolves on its own.\n($_initError)',
                  style: const TextStyle(color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _retryInit,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
                const SizedBox(height: 8),
                // Escape hatch: if the stored session is the problem, a fresh
                // sign-in beats being stuck behind a connect error forever.
                TextButton(
                  onPressed: () => context.read<AuthState>().logout(),
                  child: const Text('Sign out'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // THE HOME WEARS THE ACCOUNT'S HOUSE LOOK (HOUSE-PALETTE-PLAN): neutral
    // white cards on grey, or dark mode. It used to seed its own sky-tinted
    // theme here, on top of the app's.
    return HouseScope(
      child: Builder(
        builder: (themedContext) {
          // EVENTS PIVOT (shell re-founding): the platform home is ONE
          // surface — the event rail — with four pieces of chrome: the
          // wordmark, the bell (Alerts), MEMORIES (MEMORIES-PLAN §4, the dense
          // view of the rail's backwards half) and the avatar (the You sheet:
          // profile · People · notifications · account · sign out). No shell
          // tabs, no dock, no side rail, on any width; wide screens get the
          // same centered rail. People covers community, and joined pages
          // in the rail are the social surface.
          return Scaffold(
            backgroundColor: themedContext.house.ground,
            // No Scaffold appBar: the top row lives INSIDE the same centered
            // column as the rail (see _eventsHomeBody), so the wordmark and
            // the bell/avatar align with the content at every width — the
            // way the old My Apps bar rode inside its CenteredContent.
            body: Stack(
              children: [
                // The house ground, flat and neutral: the covers are the only
                // colour on the page (HOUSE-PALETTE-PLAN; it was a sky wash).
                Positioned.fill(
                  child: DecoratedBox(decoration: mimiWash(themedContext)),
                ),
                _eventsHomeBody(themedContext),
              ],
            ),
          );
        },
      ),
    );
  }

  // =====================================================================
  // EVENTS HOME — the rail plus its three-piece chrome.
  // =====================================================================

  // The home's one-row chrome, rendered INSIDE the rail's centered column so
  // wordmark/bell/avatar and content share the same left/right edges exactly
  // — alignment by construction, not by arithmetic.
  //
  // [panes] — SHELL-PLAN §12: above the breakpoint the alerts feed and the
  // memories shelf are STANDING OPEN to the right, so their chrome buttons
  // come out. A button that scrolls you to something already on screen is a
  // button that teaches people the chrome is decorative. The avatar stays at
  // every width: the You sheet has no pane.
  Widget _homeTopRow(
    BuildContext themedContext, {
    bool panes = false,
    bool create = false,
  }) {
    final svc = _userChannel!;
    return SizedBox(
      height: 64,
      child: Row(
        children: [
          _wordmarkTitle(),
          const Spacer(),
          // CREATE, ON DESKTOP — first in the row (owner, 2026-09-13):
          // Create event · Memories · avatar.
          //
          // The floating pill is a device idiom: it exists because the top of
          // a device is a reach away and the thumb is at the bottom. On a
          // desktop the pointer is already wherever you put it, the top row
          // has room going spare, and the pill spends its time floating over
          // the cards it is supposed to sit beside — which is what it was
          // doing on the real rail. Below the breakpoint it is untouched.
          //
          // THE HOME'S ONE MAIN ACTION (owner, Sep 28 2026): the sky fill, in
          // both looks – the one filled button the screen is allowed.
          if (create) ...[
            MimiPrimaryButton(
              label: 'Create event',
              icon: Icons.add,
              onPressed: _openCreateDialog,
            ),
            const SizedBox(width: 10),
          ],
          // ALERTS, ONLY WITHOUT THE RUNDOWN (owner, Sep 28 2026). Beside the
          // rail, Alerts is a list of the Rundown, and the top row is Create
          // event · Memories · profile, each opening its own full screen.
          // Below the split the home is mostly a guest's: it keeps the bell,
          // the guest-facing list, and no desk lists. SAID where the row has
          // room (owner tried "Notifications" and went back to "Alerts", the
          // screen's own name); a device keeps the icons.
          if (!panes) ...[
          ListenableBuilder(
            listenable: svc,
            builder: (context, _) {
              // It carries everything that happened while you were away:
              // deliveries + DMs + friend activity. One number.
              final unread = svc.bellCount;
              // A DOT, NOT A NUMBER, and not red (owner, Sep 24 2026): this
              // is what HAPPENED, which can wait. Red is kept for what needs
              // you, and that is on the home itself.
              return Badge(
                isLabelVisible: unread > 0,
                smallSize: 10,
                backgroundColor: context.house.ink,
                child: create
                    ? MimiPill(
                        label: 'Alerts',
                        icon: Icons.notifications_outlined,
                        onPressed: () => _openAlerts(themedContext),
                      )
                    : _chromeCircle(
                        tooltip: 'Alerts',
                        icon: Icons.notifications_outlined,
                        onPressed: () => _openAlerts(themedContext),
                      ),
              );
            },
          ),
          const SizedBox(width: 10),
          ],
          // MEMORIES-PLAN §4 — its own top-level entry, not a room inside
          // identity. A profile is somewhere you go; this is what you have
          // been to, and the avatar corner stays what it is: profile settings.
          //
          // COLD-START-PLAN §2 — AND IT APPEARS WITH THE FIRST PAST EVENT.
          // A destination with nothing in it teaches that the product is
          // empty, and the grid is the one room in this shell that can be
          // empty for weeks: before anything has happened the rail's own
          // backwards half is already the answer (MEMORIES §4) and a wall
          // adds nothing to it. The chrome grows with the account.
          //
          // The cost is named rather than hidden: chrome that changes shape
          // is chrome somebody has to re-find. It is worth it exactly once,
          // and only for a room whose whole content is accumulated.
          //
          // Gated on `_pastPages` — the SAME list the screen itself renders,
          // never a cheaper predicate beside it, so the entry cannot be
          // present on a wall that would open empty or absent on one that
          // would not.
          //
          // AT EVERY WIDTH NOW (2026-09-13). It used to come out on a wide
          // home because the shelf stood open beside the rail; the shelf is
          // gone from that column, so the button is the way in everywhere.
          ListenableBuilder(
            listenable: svc,
            builder: (context, _) {
              // NO LONGER GATED ON HAVING ANY. It hid until the first past
              // event, so that the door could never open onto an empty wall
              // — and the wall now has a real empty state that says what the
              // room is for, which is worth more on somebody's first day than
              // a button they have not got yet. The cost that ruling named,
              // chrome that changes shape and has to be re-found, is paid
              // once here and paid the other way.
              final past = _pastPages(svc);

              // SHELL-PLAN §4 — AN UNREAD, NOT A SCOREBOARD.
              //
              // MEMORIES-PLAN §4 bans a count at the top of your own
              // memories, and this does not break that ban: that one is about
              // how many nights you have had, and this is what ARRIVED since
              // you last looked. Different object, and only one of them is a
              // score.
              //
              // It counts EVENTS with new pictures, not pictures. "3" means
              // three nights have something on them; "47" would mean somebody
              // had a good weekend, which is not a number this door owes
              // anybody. If it ever starts reading as a score, make it a dot.
              final fresh = svc.newMemories(past);
              // SAID ON WIDE (owner, Sep 27 2026): an unlabelled picture icon
              // beside "Create event" did not say where it went. A device
              // keeps the icon alone, like every button in its top row.
              return Badge(
                isLabelVisible: fresh > 0,
                label: Text(fresh > 9 ? '9+' : '$fresh'),
                child: create
                    ? MimiPill(
                        label: 'Memories',
                        icon: Icons.photo_library_outlined,
                        onPressed: () => _openMemories(themedContext, svc),
                      )
                    : _chromeCircle(
                        tooltip: 'Memories',
                        icon: Icons.photo_library_outlined,
                        onPressed: () => _openMemories(themedContext, svc),
                      ),
              );
            },
          ),
          const SizedBox(width: 10),
          ListenableBuilder(
            listenable: svc,
            // Named like its neighbours, so a screen reader says what it
            // opens (WALK-LOG journey 6: it was the one nameless button).
            builder: (context, _) => Tooltip(
              message: 'You',
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => _openYouSheet(themedContext),
                child: _avatarCircle(svc, radius: kChromeButtonSize / 2),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// ONE ROUND TOOLBAR BUTTON — the house circle button (widgets/mimi_ui.dart),
  /// the page's white with a hairline like the pills and the avatar, at the same 38 height, so the top row reads
  /// as one set of controls rather than three styles side by side.
  Widget _chromeCircle({
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) =>
      MimiCircleButton(icon: icon, tooltip: tooltip, onPressed: onPressed);

  Widget _avatarCircle(UserChannelService svc, {required double radius}) =>
      userAvatarCircle(context, svc, radius: radius, onPage: true);

  Widget _eventsHomeBody(BuildContext themedContext) {
    final svc = _userChannel!;
    return ChangeNotifierProvider.value(
      value: svc,
      child: Consumer<UserChannelService>(
        builder: (context, svc, _) {
          _pruneFinishedBuilds(svc.builds);
          _maybeAutoOpenCompletedBuild(svc);
          unawaited(_pruneFailedBuilds(svc));

          // The rail carries EVERY page the person owns or has joined —
          // "Marco's Trivia Friday" beside "Yours" is the whole social
          // surface v1 needs. FAILED builds stay off it:
          // a failure is a snackbar at the moment it happens, never a
          // lingering red row (the rows themselves are cleaned up in
          // _pruneFailedBuilds so they can't resurface on the next open).
          final pages = _withMemories(
            svc.builds.where((b) => !b.failed).toList(),
            svc,
          );

          // EVENTS FROM PEOPLE YOU KNOW (Sep 2026, owner decision): a
          // friend's upcoming public/opened event rides the rail like one
          // of yours, with an obvious "from <name>" hint on the row. The
          // server already excludes events the viewer joined; the id check
          // guards the moment between joining and the next refresh.
          final mine = pages.map((b) => b.id).toSet();
          for (final card in svc.friendsEvents) {
            try {
              final b = Build.fromJson(card);
              if (!mine.contains(b.id) && b.fromSomeoneYouKnow) pages.add(b);
            } catch (e) {
              debugPrint('friends event parse error: $e');
            }
          }

          return SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // WIDE (desktop): the always-on pages move to a sidebar and
                // the whole composition widens to the platform's standard
                // chrome column (same kChromeMaxWidth every wide surface
                // keys off), so the rail fills the real estate instead of
                // floating in it.
                final wide = constraints.maxWidth >= 1000;

                // SHELL-PLAN §12 — THE TWO DOORS, OPENED.
                //
                // Above `kHomePanesBreakpoint` the alerts feed and the
                // memories shelf stand permanently to the right of the rail
                // instead of living behind buttons in the chrome. It is NOT
                // new surface area: it is the same two rooms the bell and the
                // door already opened, and on a desktop there is no reason to
                // leave the home to visit them.
                //
                // THE FRAME IS UNTOUCHED at every width. The outer column is
                // still `CenteredContent(kChromeMaxWidth)` with the same
                // gutters and the same top row on the same left edge — the
                // split happens INSIDE it, and below the breakpoint nothing
                // about this screen changes at all.
                //
                // The rail is still the one surface for EVENTS; the
                // right column is two shelves beside it, drawn deliberately
                // quieter so the home still reads as the rail with things
                // beside it rather than three panes of equal weight.
                final panes =
                    wide && constraints.maxWidth >= kHomePanesBreakpoint;

                return CenteredContent(
                  maxWidth: wide ? kChromeMaxWidth : 760,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: kChromeHorizontalPadding,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _homeTopRow(
                          themedContext,
                          panes: panes,
                          create: wide,
                        ),
                        Expanded(
                          child: _homeBody(
                            themedContext,
                            svc,
                            panes: panes,
                            rail: RefreshIndicator(
                            onRefresh: () async {
                              await svc.listBuilds();
                              await svc.listInvites();
                              await svc.listOccasions();
                            },
                            child: EventRail(
                              builds: pages,
                              hasBuildList: svc.hasBuildList,
                              occasions: svc.occasions,
                              onStartOccasion: (o) => _startOccasion(o, svc),
                              onDismissOccasion: (o) =>
                                  svc.dismissOccasion(o.key),
                              controller: _bodyScrollCtrl,
                              wide: wide,
                              onOpen: _openBuild,
                              onShareInvite: (build) => _navigateToBuild(build, openGap: 'invite'),
                              onCreate: _openCreateDialog,
                              // The top row is drawing it up there instead.
                              showCreate: !wide,
                              onAnswer: (b, status) =>
                                  _answerFromRail(themedContext, svc, b, status),
                              onAnswerQuestion: _showBuildQuestionSheet,
                              onDelete: (b) => _confirmAndDelete(b, svc),
                              onEdit: (b) => _showRailEditSheet(b, svc),
                              // NO COUNT ON A CARD (owner, Sep 24 2026). It
                              // was that event's unread alerts plus chat, in
                              // the same red as the bell and beside "Waiting
                              // on you", so the home carried three reds for
                              // three things. What needs you lives in Waiting
                              // on you; what happened, behind the bell; a
                              // chat's unread, on the event's own Messages
                              // button. `unreadFor` stays plumbed.
                              //
                              // HOME NEEDS (owner, Sep 27 2026): the event's
                              // gap rides its own card at every width, and
                              // tapping it goes where it is filled. On a
                              // device (no side column) the card also wears a
                              // red DOT when anything waits on the host –
                              // the "N things need you" line that sat on top
                              // of the rail is gone.
                              gapFor: (b) => _gapOf(svc, b)?['title']?.toString(),
                              onGap: (b) => _openGap(themedContext, svc, b, device: !panes),
                              needsYouFor: panes
                                  ? null
                                  : (b) => (svc.openDecisionFor(b.id)?['items'] as List?)?.isNotEmpty ?? false,
                              title: 'Your events',
                              titleSize: panes ? 22 : 20,
                              elapsedFor: (b) => _elapsedLabel(b.id),
                              // ARCHIVE-PLAN §1: the past-events fold opens
                              // into a wall of artwork. The pictures are
                              // fetched on that tap and never with the rail.
                              archiveArtFor: (b) => svc.archiveArtFor(b.id),
                              onNeedArchiveArt: svc.listArchiveArt,
                            ),
                          ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  /// The rail alone, or the rail with its two shelves beside it.
  ///
  /// The rail column is `Expanded` and caps ITSELF at `kRailColumnMax`, so
  /// whatever is left over between the cards and the shelves becomes gutter
  /// rather than stretching a card. The shelves are a FIXED width because a
  /// shelf that grows with the window stops being a shelf.
  Widget _homeBody(
    BuildContext themedContext,
    UserChannelService svc, {
    required bool panes,
    required Widget rail,
  }) {
    if (!panes) return rail;

    // THE SHARED DESKTOP SPLIT (centered_content.dart) — the event page and
    // create draw the same one, so the columns do not jump between them.
    return FrameSplit(
      main: _railSection(themedContext, rail),
      side: _sidePanes(themedContext, svc),
    );
  }

  /// The events column: a house title over the rail, in the same box it has
  /// always had.
  ///
  /// HISTORY. It was once a bare header beside two FRAMED shelves, and the
  /// owner called it out of place – a label floating beside framed panels
  /// reads as the unfinished one – so it wore the shelves' frame. On Sep 24
  /// 2026 both columns lost their frames together (draft A: too many
  /// competing boxes, cards inside panels inside the page), which is the
  /// other way to make them match. Weight comes from the column being wider
  /// and from what is IN it.
  ///
  /// The frame is untouched: same padding, same cap (`kRailColumnMax`), same
  /// left edge under the top row. The rail's own ListView carries the inset.
  ///
  /// WIDE-WITH-PANES ONLY. Below the breakpoint the rail draws its own top
  /// (Mimi's line and "Your events") through `EventRail.header`.
  Widget _railSection(BuildContext themedContext, Widget rail) {
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 12),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kRailColumnMax),
          // UNFRAMED, with the alerts column (owner, Sep 24 2026 – draft A):
          // the same box, no frame. The rail draws its own "Your events"
          // title (with the count of what is coming) on the same line as the
          // side column's first title – measured in the running app.
          child: rail,
        ),
      ),
    );
  }

  // ── THE RIGHT COLUMN (SHELL-PLAN §12) ────────────────────────────────────
  //
  // The alerts feed, drawn quieter than the rail — a soft ground, a hairline,
  // a small uppercase header — so the home still reads as the rail with
  // something beside it rather than two panes of equal weight.
  Widget _sidePanes(BuildContext themedContext, UserChannelService svc) {
    final socket = themedContext.read<SocketClient>();

    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 12),
      // ALERTS IS THE WHOLE COLUMN (2026-09-13, owner). Memories is a toolbar
      // button beside Create event.
      //
      // UNFRAMED (owner, Sep 24 2026 – draft A). The column keeps exactly the
      // box it had – the same width, the same gap to the rail, the same edges
      // under the top row – and loses only the frame: no ground, no hairline,
      // no small-caps header. What is in it says what it is: "Waiting on
      // you" first, then "Alerts" with its count and "Open", both drawn by
      // the feed itself (TimelineScreen's home column).
      //
      // THE RUNDOWN (owner, Sep 28 2026): Needs you, Coming up and Alerts,
      // one at a time, with Open in the corner – the event desk's shape
      // across every event. Alerts is here now, so the bell is not.
      child: HomeRundownColumn(userChannelSvc: svc, socketClient: socket),
    );
  }

  /// The event's first gap – `{id: details, title}` – or null.
  Map<String, dynamic>? _gapOf(UserChannelService svc, Build b) {
    final gaps = svc.openDecisionFor(b.id)?['gaps'];
    if (gaps is! List || gaps.isEmpty || gaps.first is! Map) return null;
    return Map<String, dynamic>.from(gaps.first as Map);
  }

  /// A card's gap, tapped: no day, time or place opens the event in Make it
  /// yours on the details.
  void _openGap(BuildContext themedContext, UserChannelService svc, Build b, {required bool device}) {
    final gap = _gapOf(svc, b);
    if (gap == null) return _openBuild(b);
    final id = '${gap['id']}';
    FunnelClient.instance.track('home_gap_opened', buildId: b.id, props: {'gap': id, 'device': device});
    openHostEvent(themedContext, svc, themedContext.read<SocketClient>(), b.id, openGap: id);
  }

  /// What reached you: beside the rail, the Rundown full screen on Alerts
  /// (owner, Sep 28 2026 – there is no bell there); below the split, the
  /// bell's own screen.
  void _openAlerts(BuildContext themedContext) {
    final svc = _userChannel;
    if (svc == null) return;
    final socket = themedContext.read<SocketClient>();
    if (MediaQuery.sizeOf(themedContext).width >= kHomePanesBreakpoint) {
      openRundown(themedContext, svc, socket, tab: RundownTab.alerts, door: 'alerts');
      return;
    }
    // The bell opens the DELIVERIES feed (the day-grouped timeline, Custom
    // Alert and Manage riding along) — not the bare rules manager. The
    // calendar half is gone (CLEANUP-PLAN §9 row 2): the rail is the agenda.
    //
    // TimelineScreen has NEVER owned a Scaffold, so this route provides the Material surface and the back affordance,
    // and the screen rides inside it.
    Navigator.of(themedContext).push(
      MaterialPageRoute(
        // A platform screen: the account's house look (HOUSE-PALETTE-PLAN).
        builder: (_) => HouseScope(child: Builder(builder: (routeCtx) => Scaffold(
          backgroundColor: routeCtx.house.ground,
          // No route AppBar: the back arrow rides INSIDE the screen's own
          // header row (leading:), so the top is one row — back · Alerts ·
          // mark-all-read · Custom Alert · manage — not two stacked bars.
          body: SafeArea(
            child: TimelineScreen(
              userChannelSvc: svc,
              socketClient: socket,
              leading: IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back),
                color: MimiLoading.brand,
                onPressed: () => Navigator.of(routeCtx).maybePop(),
              ),
            ),
          ),
        ))),
      ),
    );
  }

  // THE AVATAR'S DOOR (owner, Sep 27 2026). From kYouScreenWide up it opens
  // the You screen straight – Profile settings and Community, full screen,
  // side by side on a desktop (you_screen.dart). On a device the You sheet
  // stays the front door, and each of its rows opens that screen on its own
  // column. Notifications live off the Alerts screen; account and privacy –
  // Log out, Delete account – are inside Profile settings.
  Future<void> _openYouSheet(BuildContext themedContext) async {
    final svc = _userChannel;
    if (svc == null) return;
    if (MediaQuery.sizeOf(themedContext).width >= kYouScreenWide) {
      await openYouScreen(themedContext, svc);
      return;
    }
    await showAdaptiveSheet<void>(
      context: themedContext,
      maxWidth: 440,
      showDragHandle: true,
      backgroundColor: context.house.ground,
      // The body is its own widget (you_sheet.dart) so a device test draws
      // the real thing (RENDER-PLAN part 2); the pops and launches stay here.
      builder: (sheetCtx) => MimiPanelTheme(
        child: YouSheetBody(
          svc: svc,
          onProfileSettings: () {
            Navigator.of(sheetCtx).pop();
            openYouScreen(themedContext, svc);
          },
          onCommunity: () {
            Navigator.of(sheetCtx).pop();
            openYouScreen(themedContext, svc, pane: YouPane.community);
          },
          onYourProfile: () {
            Navigator.of(sheetCtx).pop();
            openOwnProfile(themedContext, svc, door: 'sheet');
          },
        ),
      ),
    );
  }
  // The rail's hover-pencil / long-press "Edit name & icon" — the same
  // title+emoji sheet the launcher tiles used, saving through the same
  // updateTitle/updateIcon path.
  Future<void> _showRailEditSheet(Build build, UserChannelService svc) async {
    final result = await showAdaptiveSheet<Map<String, String>>(
      context: context,
      maxWidth: 420,
      showDragHandle: true,
      backgroundColor: context.house.ground,
      builder: (ctx) => MimiPanelTheme(
        child: _EditAppSheet(
          initialTitle: build.title ?? '',
          initialIcon: build.icon ?? '',
        ),
      ),
    );
    if (result == null) return;
    final title = (result['title'] ?? '').trim();
    final icon = (result['icon'] ?? '').trim();
    if (title.isEmpty) return;
    await _saveAppMeta(svc, build, title, icon);
  }

  // SHELL — one surface: the event rail, with the wordmark, bell, memories and
  // avatar as its chrome.

  Widget _wordmarkTitle() {
    return InkWell(
      onTap: _scrollToTop,
      borderRadius: BorderRadius.circular(8),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: MimiWordmark(fontSize: 28, color: MimiLoading.brand),
      ),
    );
  }



  // Persist an edit from the title+emoji sheet: only push what actually changed.
  Future<void> _saveAppMeta(
    UserChannelService svc,
    Build build,
    String title,
    String icon,
  ) async {
    if (title.isNotEmpty && title != (build.title ?? '')) {
      await svc.updateTitle(build.id, title);
    }
    if (icon.isNotEmpty && icon != (build.icon ?? '')) {
      await svc.updateIcon(build.id, icon);
    }
  }


}




// ---- _EditAppSheet ----
// Edit an app's title AND emoji icon in one sheet. Returns {title, icon} via
// Navigator.pop, or null on cancel. The emoji field accepts any pasted emoji;
// a tap-palette of common ones is offered for quick picking.
class _EditAppSheet extends StatefulWidget {
  final String initialTitle;
  final String initialIcon;
  const _EditAppSheet({required this.initialTitle, required this.initialIcon});

  @override
  State<_EditAppSheet> createState() => _EditAppSheetState();
}

class _EditAppSheetState extends State<_EditAppSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _iconCtrl;
  late String _icon;

  // A compact palette for one-tap picking; the field still accepts anything.
  static const _palette = [
    '📦', '⭐', '✅', '📝', '📅', '💡', '🎯', '🔥', '🎨', '🎮',
    '🏆', '💰', '📊', '🛒', '🍽️', '🏃', '🎵', '📚', '❤️', '🌟',
    '🚀', '🧠', '🐾', '🌈', '☀️', '🌙', '⚡', '🎁', '🔔', '🧩',
  ];

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.initialTitle);
    _icon = widget.initialIcon.isEmpty ? '📦' : widget.initialIcon;
    _iconCtrl = TextEditingController(text: _icon);
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _iconCtrl.dispose();
    super.dispose();
  }

  // Pick from the palette: update state AND the text field (which shares _icon).
  void _pickIcon(String e) {
    setState(() => _icon = e);
    _iconCtrl.value = TextEditingValue(
      text: e,
      selection: TextSelection.collapsed(offset: e.length),
    );
  }

  void _save() {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) return;
    Navigator.pop(context, {'title': title, 'icon': _icon});
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: 20 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const MimiPanelTitle(
              title: 'Edit event',
              icon: Icons.edit_outlined,
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Current icon preview.
                Container(
                  width: 56,
                  height: 56,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Text(_icon, style: const TextStyle(fontSize: 30)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _titleCtrl,
                    autofocus: true,
                    textCapitalization: TextCapitalization.words,
                    maxLength: 60,
                    decoration: const InputDecoration(
                      labelText: 'Name',
                      counterText: '',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _save(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'Icon',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 8),
            // The raw emoji field (for pasting any emoji), plus the palette.
            SizedBox(
              width: 88,
              child: TextField(
                textAlign: TextAlign.center,
                controller: _iconCtrl,
                maxLength: 4,
                style: const TextStyle(fontSize: MimiType.panelTitle),
                decoration: const InputDecoration(
                  counterText: '',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (v) {
                  final t = v.trim();
                  if (t.isNotEmpty) setState(() => _icon = t);
                },
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in _palette)
                  InkWell(
                    onTap: () => _pickIcon(e),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: 40,
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _icon == e
                            ? scheme.primary.withValues(alpha: 0.15)
                            : scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _icon == e
                              ? scheme.primary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                      child: Text(e, style: const TextStyle(fontSize: MimiType.heading)),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _save, child: const Text('Save')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ---- _BuildQuestionSheet ----
// The subject-model clarification: generation paused because the request could
// be architected two different ways, and rebuilding later is expensive. One
// tap answers it; dismissing keeps the tile's "needs your answer" state and a
// server-side timed fallback proceeds with the suggested guess. Pops the
// chosen option id (or "auto" for "Let Mimi decide"); null on dismiss.
class _BuildQuestionOption {
  final String id;
  final IconData icon;
  final String title;
  final String subtitle;
  const _BuildQuestionOption(this.id, this.icon, this.title, this.subtitle);
}

class _BuildQuestionSheet extends StatefulWidget {
  final Build buildData;
  const _BuildQuestionSheet({required this.buildData});

  @override
  State<_BuildQuestionSheet> createState() => _BuildQuestionSheetState();

  static const List<_BuildQuestionOption> _allOptions = [
    _BuildQuestionOption(
      'shared_device',
      Icons.smartphone_rounded,
      'One shared device',
      "You'll pass it around the table",
    ),
    _BuildQuestionOption(
      'own_devices',
      Icons.group_rounded,
      'Everyone on their own device',
      'People you invite sign in and use it together',
    ),
    _BuildQuestionOption(
      'open_guests',
      Icons.link_rounded,
      'Anyone with the link',
      'Visitors can open it without an account',
    ),
    _BuildQuestionOption(
      'roster_managed',
      Icons.fact_check_rounded,
      'Just me, tracking others',
      'You manage people who never open the event',
    ),
    _BuildQuestionOption(
      'solo',
      Icons.person_rounded,
      'Just me',
      'A personal tool, nobody else uses it',
    ),
    // REFRAME (events pivot): the counter-offer for an unbounded solo log.
    // Same sheet, same countdown; the ids travel back through the same
    // answer path and the server routes them by the question's kind.
    _BuildQuestionOption(
      'daily_reminder',
      Icons.notifications_active_outlined,
      'Daily reminder',
      'A nudge every day, with a light recent history',
    ),
    _BuildQuestionOption(
      'weekly_reminder',
      Icons.notifications_outlined,
      'Weekly reminder',
      'One nudge a week keeps it effortless',
    ),
    _BuildQuestionOption(
      'as_asked',
      Icons.build_outlined,
      'Build it as I asked',
      'Keep the always-on log – your call',
    ),
  ];

}

class _BuildQuestionSheetState extends State<_BuildQuestionSheet> {
  // The server's fallback proceeds with the suggested guess at a TIGHT
  // deadline (~20s). Render it as a live countdown and resolve the sheet at
  // zero, so the timeout reads as a design decision, never a hang.
  Timer? _ticker;
  late final DateTime _deadline;

  @override
  void initState() {
    super.initState();
    _deadline = _computeDeadline();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_remaining <= 0) {
        // The server-side fallback fires at this same moment; pop quietly and
        // let the build_labeled push flip the tile back to its spinner.
        Navigator.of(context).pop();
      } else {
        setState(() {});
      }
    });
  }

  DateTime _computeDeadline() {
    final q = widget.buildData.pendingQuestion ?? const {};
    final timeout = (q['timeout_seconds'] as num?)?.toInt() ?? 20;
    final now = DateTime.now();
    final expires = DateTime.tryParse(q['expires_at']?.toString() ?? '');
    if (expires != null) {
      final local = expires.toLocal();
      // Clock-skew clamp: never trust a deadline outside [now, now+timeout].
      if (local.isAfter(now) &&
          local.isBefore(now.add(Duration(seconds: timeout + 1)))) {
        return local;
      }
    }
    return now.add(Duration(seconds: timeout));
  }

  int get _remaining {
    final s = _deadline.difference(DateTime.now()).inSeconds;
    return s < 0 ? 0 : s;
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final question = widget.buildData.pendingQuestion ?? const {};
    final bestGuess = question['best_guess'] as String?;
    final serverIds = (question['options'] as List?)?.whereType<String>().toList();

    // Server order when provided, suggested option floated to the top.
    var options = serverIds == null
        ? List<_BuildQuestionOption>.from(_BuildQuestionSheet._allOptions)
        : [
            for (final id in serverIds) ..._BuildQuestionSheet._allOptions.where((o) => o.id == id),
          ];
    if (options.isEmpty) {
      options = List<_BuildQuestionOption>.from(_BuildQuestionSheet._allOptions);
    }
    options.sort((a, b) {
      if (a.id == bestGuess) return -1;
      if (b.id == bestGuess) return 1;
      return 0;
    });

    final title = (widget.buildData.title ?? '').trim();
    final isReframe = question['kind'] == 'reframe';
    // A reframe question carries its own server-written line; the
    // subject-model question keeps the composed heading.
    final heading = isReframe
        ? (question['question']?.toString() ?? 'Make this a reminder event?')
        : (title.isEmpty || title == 'Building…' || title == 'Building...'
            ? 'Who will use this event?'
            : 'Who will use $title?');
    final subheading = isReframe
        ? 'Reminder pages stay reliable forever – or keep exactly what you asked for.'
        : "One quick answer so it's built the right way – this shapes "
            'how the whole page works.';

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              heading,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 6),
            Text(
              subheading,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface.withValues(alpha: 0.65),
                  ),
            ),
            const SizedBox(height: 14),
            for (final opt in options)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: opt.id == bestGuess
                      ? scheme.primary.withValues(alpha: 0.08)
                      : scheme.surfaceContainerHighest.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => Navigator.of(context).pop(opt.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Icon(opt.icon, color: scheme.primary),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        opt.title,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (opt.id == bestGuess) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: scheme.primary
                                              .withValues(alpha: 0.15),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          'Suggested',
                                          style: TextStyle(
                                            fontSize: MimiType.micro,
                                            fontWeight: FontWeight.w700,
                                            color: scheme.primary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  opt.subtitle,
                                  style: TextStyle(
                                    fontSize: MimiType.caption,
                                    color:
                                        scheme.onSurface.withValues(alpha: 0.6),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 2),
            TextButton(
              onPressed: () => Navigator.of(context).pop('auto'),
              child: Text('Let Mimi decide · ${_remaining}s'),
            ),
          ],
        ),
      ),
    );
  }
}

