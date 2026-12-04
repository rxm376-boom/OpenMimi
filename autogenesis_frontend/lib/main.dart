import 'ui/agent_draft_preview.dart';
import 'ui/auth_screen.dart';
import 'ui/agent_connection_screen.dart';
import 'ui/agent_sign_in_stub.dart' if (dart.library.js_interop) 'ui/agent_sign_in_web.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:app_links/app_links.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'auth/auth_state.dart';
import 'auth/agent_browser_session.dart';
import 'auth/clear_url_stub.dart' if (dart.library.js_interop) 'auth/clear_url_web.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'transport/socket_client.dart';
// EVENT-PAGE-PLAN §1b: the landing and the signed-in home arrive on first use
// (web), so a guest opening an event link never downloads them.
import 'ui/landing_screen.dart' deferred as landing;
import 'ui/home_screen.dart' deferred as home;
import 'widgets/deferred_screen.dart';
import 'widgets/mimi_loading.dart';
import 'ui/guest_event_screen.dart';
import 'services/return_to.dart';
import 'ui/slug_resolver_screen.dart';
import 'ui/token_resolver_screen.dart';
import 'config.dart';
import 'services/funnel_client.dart';
import 'services/page_ready.dart';
import 'theme/theme_provider.dart';
import 'widgets/house_palette.dart';
import 'widgets/mimi_ui.dart';
import 'widgets/text_roles.dart';
import 'widgets/centered_content.dart';
import 'services/hash_link_stub.dart' if (dart.library.js_interop) 'services/hash_link_web.dart';
import 'services/font_mirror.dart';

Future<void> main() async {
  // FIRST, before anything reads the address: an old `/#/e/<token>` link
  // becomes `/e/<token>`, so refresh and back keep the event (hash_link.dart).
  final agentHandle = kIsWeb ? AgentBrowserSession.takeHandle(Uri.base, clearUrlToken) : null;
  if (agentHandle == null) adoptHashLink();
  WidgetsFlutterBinding.ensureInitialized();
  if (agentHandle != null) {
    AgentBrowserSession.isolated = true;
    SharedPreferencesStorePlatform.instance = InMemorySharedPreferencesStore.empty();
  }
  // UX-AUDIT-12 M5: every event's fonts from our own server, not Google's.
  useMimiFontServer();

  // Localize number/currency/date formatting to the device locale so an
  // international user sees 24-hour clocks, localized month names, and the
  // right grouping/decimal/currency conventions (1.234,56 €, not 1,234.56).
  // Formatters (state_resolver.dart) read Intl.defaultLocale. Failure here must
  // never block boot — fall back to en_US.
  try {
    final l = WidgetsBinding.instance.platformDispatcher.locale;
    final tag = (l.countryCode != null && l.countryCode!.isNotEmpty)
        ? '${l.languageCode}_${l.countryCode}'
        : l.languageCode;
    await initializeDateFormatting();
    Intl.defaultLocale = tag;
  } catch (e) {
    debugPrint('Locale init failed, using default: $e');
  }

  // Instantiate immediately so a cold-start universal link is retained while
  // the rest of app startup completes.
  final AppLinks? appLinks = kIsWeb ? null : AppLinks();

  final authState = AuthState(clearCompanionPreferences: agentHandle == null ? null : () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
  });
  Uri? initialNativeLink;
  if (appLinks != null) {
    authState.listenForNativeLinks(appLinks);
    try {
      initialNativeLink = await appLinks.getInitialLink();
    } catch (e) {
      debugPrint('Could not read initial universal link: $e');
    }
  }
  await authState.initialize(initialNativeLink: initialNativeLink, agentHandle: agentHandle);

  // Funnel: one durable app_open per launch. Queues in FunnelClient until the
  // user channel joins (or is dropped for a session that never signs in).
  FunnelClient.instance.track('app_open', props: {'trigger': 'launch'});

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: authState),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: const AutogenesisApp(),
    ),
  );

  // Web: tell the page when the app has drawn something that is not a
  // loading screen, so its own loading screen can go (EVENT-PAGE-PLAN §1).
  PageReady.watch();
}

class AutogenesisApp extends StatelessWidget {
  const AutogenesisApp({super.key});

  @override
  Widget build(BuildContext context) {
    // THE APP'S THEME IS THE LIGHT HOUSE LOOK, with no hue in any surface
    // (HOUSE-PALETTE-PLAN). Dark mode is not applied here: it is the
    // account's, reaches only platform screens through `HouseScope`, and must
    // never reach into an event – which a dark app theme would.
    return MaterialApp(
      title: 'Mimi',
      theme: houseTheme(HousePalette.light),
      themeMode: ThemeMode.light,
      // Which routes were opened from inside an event (the event wall).
      navigatorObservers: [HouseRouteLedger.instance],
      builder: (context, child) {
        if (!AgentBrowserSession.isolated) return child!;
        final auth = context.watch<AuthState>();
        if (!auth.isAuthenticated) return child!;
        // Navigator routes block earlier semantics siblings. Paint the session
        // controls last so keyboard and assistive clients can always reach them.
        return Column(verticalDirection: VerticalDirection.up, children: [
          Expanded(child: child!),
          HouseScope(child: Builder(builder: (ctx) => Material(color: ctx.house.card, child: SafeArea(bottom: false,
            child: CenteredContent(child: Padding(
              padding: EdgeInsets.symmetric(horizontal: mimiGutter(ctx)),
              child: Row(children: [
                Expanded(child: Text('Agent session · ${auth.current!.email}', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: roleStyle(TextRole.rowTitle, house: ctx.house))),
                MimiLink(onPressed: auth.logout, label: 'End session'),
              ]),
            )))))),
        ]);
      },
      home: const _RootRouter(),
    );
  }
}

/// Watches auth state and routes between login and home.
class _RootRouter extends StatefulWidget {
  const _RootRouter();

  @override
  State<_RootRouter> createState() => _RootRouterState();
}

class _RootRouterState extends State<_RootRouter>
    with WidgetsBindingObserver {
  SocketClient? _socket;
  String? _lastUserKey;
  Uri? _pendingAgentReview;

  // Tracks the authed->signed-out EDGE (not the steady state): AuthScreen is
  // legitimately pushed as a route in guest flows, so popping on every
  // unauthenticated build would fight normal navigation. Only the transition
  // needs the sweep.
  bool _wasAuthenticated = false;

  // UX-AUDIT M8: the event link a device was opened with, HELD for as long as
  // the guest is on it. It used to be taken once and forgotten, so the next
  // rebuild — sending a sign-in email is one — dropped the guest page for the
  // landing, and signing in landed on a plain home.
  Uri? _nativeLink;

  // UX-AUDIT M8: the event a signed-out guest had open when they went to sign
  // in (`ReturnTo`), read once on the signed-in edge and handed to the shell.
  ReturnToEvent? _returnTo;
  bool _returnAsked = false;
  // UX-AUDIT-2 L1: the "Make your own" door's intent, read once per sign-in.
  bool _createAsked = false;
  bool _createNow = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  // Whether the app has actually been AWAY since the last resume we counted,
  // and when that was. See didChangeAppLifecycleState.
  bool _wentAway = false;
  DateTime? _lastResumeTracked;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Foregrounding is an app_open too — "sessions" on mobile are mostly
    // resumes, not cold starts. On background, flush the pending batch while
    // the OS still lets us run.
    //
    // Only a return from HIDDEN or PAUSED counts. `inactive` -> `resumed` is a
    // focus flicker (a web tab losing focus to devtools or an iframe, an iOS
    // notification shade), and on web one tab switch walks through several of
    // these transitions — which recorded four app_opens in the same second.
    // The 30-second floor catches whatever sequence a platform still repeats.
    switch (state) {
      case AppLifecycleState.hidden:
        _wentAway = true;
      case AppLifecycleState.paused:
        _wentAway = true;
        FunnelClient.instance.flushNow();
      case AppLifecycleState.resumed:
        if (mounted && AgentBrowserSession.current != null) context.read<AuthState>().checkAgentSession();
        final now = DateTime.now();
        final last = _lastResumeTracked;
        if (_wentAway &&
            (last == null || now.difference(last) >= const Duration(seconds: 30))) {
          _lastResumeTracked = now;
          FunnelClient.instance.track('app_open', props: {'trigger': 'resume'});
        }
        _wentAway = false;
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    // EVENT DEEP-LINK (web): /e/:token (or legacy /e/:buildId) in either URL
    // strategy (/e/… or /#/e/…). Logged-out visitors boot straight into the
    // anonymous guest experience (its screen owns its own guest socket).
    // A SIGNED-IN user opens the same page as THEMSELVES: the link is handed
    // to HomeScreen, which resolves it once the shell's services are live and
    // pushes the page with the share token threaded into the authed join
    // (events pivot, Phase 1 — a link should never demote a member to guest).
    final seg = _eventSegments();
    if (kIsWeb && seg.length == 2 && seg[0] == 'agent' && seg[1] == 'sign-in') {
      return const AgentSignInScreen();
    }
    if (kIsWeb && seg.length == 4 && seg[0] == 'agent' && seg[1] == 'drafts' && seg[3] == 'preview') {
      final auth = context.watch<AuthState>();
      if (auth.isInitializing) return const MimiLoading();
      final session = auth.current;
      final query = Uri.base.pathSegments.isEmpty ? Uri.tryParse(Uri.base.fragment)?.queryParameters : Uri.base.queryParameters;
      if (session == null) {
        final url = AgentReviewReturn.location(seg[2], query ?? {});
        if (url != null && url != _pendingAgentReview) {
          _pendingAgentReview = url;
          AgentReviewReturn.remember(url);
        }
        return const AuthScreen(title: 'Sign in to review this draft');
      }
      if (_pendingAgentReview != null) {
        _pendingAgentReview = null;
        AgentReviewReturn.take();
      }
      return AgentDraftPreview(id: seg[2], token: session.token, revision: query?['revision'] ?? '', surface: query?['surface'] ?? 'internal', initialMode: query?['mode'] ?? 'host');
    }
    if (kIsWeb && seg.length == 1 && seg.first == 'agents') return const AgentConnectionScreen();
    String? deepLinkToken;
    int? deepLinkBuildId;
    if (seg.length >= 2 && seg[0] == 'e') {
      final id = int.tryParse(seg[1]);
      final auth0 = context.watch<AuthState>();
      if (auth0.isInitializing) {
        // Don't flash a signed-in user into the guest experience while their
        // session restores — wait the beat and route once auth is known.
        return const MimiLoading();
      }
      if (!auth0.isAuthenticated) {
        if (id != null) {
          // Legacy integer link — only ever opens what the tier table admits
          // without a token (public builds, or the caller's own).
          return GuestEventScreen(buildId: id, inviteCode: _inviteCode());
        }
        // Share-token link (guest-by-possession): resolve to a build id, then
        // join with the token threaded through.
        return TokenResolverScreen(token: seg[1], inviteCode: _inviteCode());
      }
      deepLinkToken = id == null ? seg[1] : null;
      deepLinkBuildId = id;
    }

    // ADDRESS-PLAN (web): mimi.example/<handle>/<event>, the address every
    // event is handed out under. PATH form only – the hash routes the app
    // uses for itself (/#/auth/callback) are never an address. Signed out, it
    // resolves straight into the guest experience; signed in, the shell opens
    // it as the user, exactly like /e/.
    String? deepLinkHandle;
    String? deepLinkPath;
    if (kIsWeb && !AgentBrowserSession.isolated && deepLinkToken == null && deepLinkBuildId == null) {
      final addr = Config.eventAddress(Uri.base.pathSegments);
      if (addr != null) {
        final auth0 = context.watch<AuthState>();
        if (auth0.isInitializing) return const MimiLoading();
        if (!auth0.isAuthenticated) {
          return SlugResolverScreen(
            handle: addr.$1,
            path: addr.$2,
            inviteCode: _inviteCode(),
          );
        }
        deepLinkHandle = addr.$1;
        deepLinkPath = addr.$2;
      }
    }

    // WEB-ONLY: an event's custom address (<slug>.mimi.example) resolves to a
    // build and opens it like /e/. Gated to web — native has no web host, so
    // native entry (in-app build_id navigation) is completely unaffected.
    if (kIsWeb && !AgentBrowserSession.isolated) {
      final slug = _appSlug();
      if (slug != null) {
        return SlugResolverScreen(slug: slug, inviteCode: _inviteCode());
      }
    }

    // NATIVE universal link (events pivot, Phase 1): a tapped /e/ or slug
    // link, cold start or warm — AuthState stashes it, this consumes it once
    // and routes it exactly like the web URL forms above. Left pending while
    // auth is still restoring (it survives the rebuild).
    String? deepLinkSlug;
    String? deepLinkInvite;
    final authN = context.watch<AuthState>();
    if (!kIsWeb && !authN.isInitializing && authN.hasPendingEventLink) {
      _nativeLink = authN.takePendingEventLink();
    }
    if (!kIsWeb &&
        deepLinkToken == null &&
        deepLinkBuildId == null &&
        !authN.isInitializing &&
        _nativeLink != null) {
      final uri = _nativeLink!;
      // Signed in, the shell opens it once and it is done; signed out, it
      // stays the page this app is showing (see `_nativeLink`).
      if (authN.isAuthenticated) _nativeLink = null;
      final inv = uri.queryParameters['invite'];
      deepLinkInvite = (inv != null && inv.isNotEmpty) ? inv : null;
      final segsN = uri.pathSegments;
      if (segsN.length >= 2 && segsN.first == 'e') {
        final id = int.tryParse(segsN[1]);
        if (!authN.isAuthenticated) {
          if (id != null) {
            return GuestEventScreen(buildId: id, inviteCode: deepLinkInvite);
          }
          return TokenResolverScreen(
            token: segsN[1],
            inviteCode: deepLinkInvite,
          );
        }
        deepLinkToken = id == null ? segsN[1] : null;
        deepLinkBuildId = id;
      } else if (Config.eventAddress(segsN) != null) {
        // ADDRESS-PLAN: mimi.example/<handle>/<event>.
        final addr = Config.eventAddress(segsN)!;
        if (!authN.isAuthenticated) {
          return SlugResolverScreen(
            handle: addr.$1,
            path: addr.$2,
            inviteCode: deepLinkInvite,
          );
        }
        deepLinkHandle = addr.$1;
        deepLinkPath = addr.$2;
      } else {
        // Slug subdomain root.
        final host = uri.host;
        final slug = host.endsWith('.${Config.webApexDomain}')
            ? host.substring(0, host.length - '.${Config.webApexDomain}'.length)
            : null;
        if (slug != null && slug.isNotEmpty) {
          if (!authN.isAuthenticated) {
            return SlugResolverScreen(slug: slug, inviteCode: deepLinkInvite);
          }
          deepLinkSlug = slug;
        }
      }
    }

    final auth = context.watch<AuthState>();

    if (auth.isInitializing) {
      return const MimiLoading();
    }

    if (!auth.isAuthenticated) {
      _maybeDisposeSocket();
      _returnAsked = false;
      _returnTo = null;
      _createAsked = false;
      _createNow = false;
      if (_wasAuthenticated) {
        _wasAuthenticated = false;
        // Swapping the root screen replaces the first route's content,
        // but modal sheets / dialogs / pushed screens live as routes ABOVE it
        // and survive the swap — the previous account's settings modal would
        // keep floating over the sign-in screen. Sweep them after this frame
        // (can't pop mid-build). Covers every sign-out path: manual logout,
        // account deletion, and a server-revoked session.
        final nav = Navigator.maybeOf(context);
        final theme = context.read<ThemeProvider>();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) nav?.popUntil((route) => route.isFirst);
          // Dark mode is the account's: signed out, there is none.
          theme.setDarkMode(false);
        });
      }
      if (auth.isAgentSession) {
        return MimiScreen(title: 'Agent session', showBack: false, body: Center(child:
          MimiEmptyState(icon: Icons.hub_outlined, title: auth.authNotice ?? 'This companion session has ended.',
            line: 'Open a new session from your agent.'),
        ));
      }
      if (!kIsWeb) return const AuthScreen();

      return DeferredScreen(
        name: 'landing',
        load: landing.loadLibrary,
        builder: (_) => landing.LandingScreen(),
      );
    }

    // Authenticated — make sure we have a live socket for this user.
    _wasAuthenticated = true;
    // UX-AUDIT-2 L1: a guest who tapped "Make your own" signed in to MAKE one.
    // Read before every deep link; the in-process half is synchronous so the
    // event they came from is never opened first.
    if (!auth.isAgentSession && !_createAsked) {
      _createAsked = true;
      if (CreateIntent.pendingNow) _createNow = true;
      CreateIntent.take().then((yes) {
        if (yes && mounted && !_createNow) setState(() => _createNow = true);
      });
    }
    if (!auth.isAgentSession && !_returnAsked) {
      _returnAsked = true;
      ReturnTo.take().then((r) {
        if (r != null && mounted) {
          FunnelClient.instance.track('signin_returned_to_event', props: {'with_code': r.code != null});
          setState(() => _returnTo = r);
        }
      });
    }
    // A link in the address bar or a tapped link wins; the remembered event
    // is for the sign-in that arrived with neither (the emailed link's new
    // tab, a device sign-in).
    if (_createNow) {
      deepLinkToken = null;
      deepLinkBuildId = null;
      deepLinkSlug = null;
      deepLinkPath = null;
      deepLinkHandle = null;
    }
    final back = (!_createNow &&
            deepLinkToken == null &&
            deepLinkBuildId == null &&
            deepLinkSlug == null &&
            deepLinkPath == null)
        ? _returnTo
        : null;
    if (back != null) {
      deepLinkToken = back.shareToken;
      deepLinkBuildId = back.shareToken == null ? back.buildId : null;
      deepLinkInvite ??= back.code;
    }
    if (auth.isAgentSession) {
      deepLinkToken = null;
      deepLinkSlug = null;
      deepLinkPath = null;
      deepLinkHandle = null;
      deepLinkInvite = null;
      deepLinkBuildId = AgentBrowserSession.current?.eventId;
    }
    final key = '${auth.current!.userId}:${auth.current!.token}';
    if (_lastUserKey != key) {
      _lastUserKey = key;
      _socket?.dispose();
      _socket = SocketClient(
        token: auth.current!.token,
        userId: auth.current!.userId,
        // Fresh 2-minute handshake token per connection attempt — the
        // long-lived session token stays out of websocket URLs (and logs).
        agentSession: auth.isAgentSession,
        onAgentSocketLost: auth.isAgentSession ? auth.checkAgentSession : null,
        tokenProvider: auth.isAgentSession ? null : auth.socketToken,
        // Validated client descriptor for attribution + funnel correlation.
        descriptorProvider: auth.clientDescriptor,
      );
      _socket!.connect();
    }

    return ChangeNotifierProvider<SocketClient>.value(
      value: _socket!,
      // THE HOME IS A PLATFORM SCREEN: the account's house look, from above
      // it, so everything it draws and every dialog it opens takes it
      // (HOUSE-PALETTE-PLAN).
      child: DeferredScreen(
        name: 'home',
        load: home.loadLibrary,
        builder: (_) => HouseScope(child: (deepLinkToken != null ||
                deepLinkBuildId != null ||
                deepLinkSlug != null ||
                deepLinkPath != null)
            ? home.HomeScreen(
                initialEventToken: deepLinkToken,
                initialEventBuildId: deepLinkBuildId,
                initialEventSlug: deepLinkSlug,
                initialEventHandle: deepLinkHandle,
                initialEventPath: deepLinkPath,
                initialInviteCode: deepLinkInvite ?? _inviteCode(),
              )
            : home.HomeScreen(openCreate: _createNow)),
      ),
    );
  }

  void _maybeDisposeSocket() {
    if (_socket != null) {
      _socket!.dispose();
      _socket = null;
      _lastUserKey = null;
    }
  }

  // Deep-link path segments, from either URL strategy: path (/e/42) or the
  // Flutter-web default hash strategy (/#/e/42, where the route is in the
  // fragment).
  List<String> _eventSegments() {
    if (AgentBrowserSession.isolated) return const [];
    final path = Uri.base.pathSegments;
    if (path.isNotEmpty) return path;
    final frag = Uri.base.fragment;
    if (frag.isEmpty) return const [];
    return Uri.parse(frag.startsWith('/') ? frag : '/$frag').pathSegments;
  }

  // A single-level, non-reserved app subdomain (`oakwood-hoa.mimi.example`) ->
  // the slug ("oakwood-hoa"), or null for the apex / www / api / a reserved host.
  // Web-only by construction (callers gate on kIsWeb).
  String? _appSlug() {
    final host = Uri.base.host;
    final apex = Config.webApexDomain;
    if (host.isEmpty || host == apex || !host.endsWith('.$apex')) return null;
    final sub = host.substring(0, host.length - apex.length - 1);
    if (sub.isEmpty || sub.contains('.') || Config.reservedSubdomains.contains(sub)) {
      return null;
    }
    return sub;
  }

  // The invite code from an invite link (`?invite=<code>`), read from either URL
  // strategy: the query on the path, or the query inside the hash fragment
  // (`/#/e/42?invite=CODE`).
  String? _inviteCode() {
    final direct = Uri.base.queryParameters['invite'];
    if (direct != null && direct.isNotEmpty) return direct;
    final frag = Uri.base.fragment;
    if (frag.isEmpty) return null;
    final fq = Uri.parse(frag.startsWith('/') ? frag : '/$frag').queryParameters['invite'];
    return (fq != null && fq.isNotEmpty) ? fq : null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _socket?.dispose();
    super.dispose();
  }
}
