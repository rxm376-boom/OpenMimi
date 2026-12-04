import '../config.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:phoenix_socket/phoenix_socket.dart';

import '../transport/socket_client.dart';
import '../renderer/design_tokens.dart' show DesignTokens;
import '../renderer/event_context.dart';
import '../renderer/state_resolver.dart' show Formatters;
import 'open_external_url.dart';
import 'accessibility.dart' show MediaAlts;
import 'location_service.dart';
import 'package:flutter/painting.dart' show NetworkImage;
import '../widgets/picture_tone.dart' show readLightness, toneOf;
import 'device_locale.dart';

/// The token a new event's note rides as, in place of an ask's.
const kBuildNoteAsk = 'build_note';

class BuildChannelService extends ChangeNotifier {
  final SocketClient _socketClient;
  final int buildId;

  PhoenixChannel? _channel;
  StreamSubscription? _stateUpdatedSub;
  StreamSubscription? _buildUpdatedSub;
  StreamSubscription? _titleChangedSub;
  StreamSubscription? _toastSub;
  StreamSubscription? _motifStripSub;
  StreamSubscription? _hapticSub;
  StreamSubscription? _shareSheetSub;
  StreamSubscription? _celebrateSub;
  StreamSubscription? _stateResetSub;
  StreamSubscription? _startTimerSub;
  StreamSubscription? _stopTimerSub;
  StreamSubscription? _copySub;
  StreamSubscription? _scrollSub;
  StreamSubscription? _scrollToSub;
  StreamSubscription? _versionAddedSub;
  StreamSubscription? _rsvpChangedSub;
  StreamSubscription? _memoriesChangedSub;
  StreamSubscription? _checkInChangedSub;
  StreamSubscription? _reviewChangedSub;
  StreamSubscription? _newMessageSub;
  StreamSubscription? _messageDeletedSub;
  StreamSubscription? _messageEditedSub;
  StreamSubscription? _hostThreadSub;

  /// UX-AUDIT-2 M5: whose thread with the hosts just moved (a member key).
  /// An open thread panel listens and re-reads; the guest's own RSVP card
  /// repaints from the next `rsvp_changed` / payload read.
  final ValueNotifier<String?> hostThreadChanged = ValueNotifier<String?>(null);
  StreamSubscription? _draftUpdatedSub;
  StreamSubscription? _pendingAddsSub;
  StreamSubscription? _mediaAltsSub;
  StreamSubscription? _additionLandedSub;
  StreamSubscription? _editFactsSub;
  StreamSubscription? _askReplySub;
  StreamSubscription? _draftRewritingSub;
  StreamSubscription? _removedSub;
  StreamSubscription? _mayInviteSub;
  StreamSubscription? _inviteImportSub;
  StreamSubscription? _hostOfferSub;
  StreamSubscription? _hostChangedSub;
  StreamSubscription? _hostChatSub;

  /// UX-AUDIT-5 M5: an offer to hand this event on, as the server shows it to
  /// THIS viewer – the owner who made it (`for_you` false) or the co-host it
  /// went to (`for_you` true): `{for_you, to_id, to_name, from_name, then,
  /// expires_at, title}`. Null for everyone else, and when there is none.
  Map<String, dynamic>? hostOffer;

  /// Bumped when the event changed hands and this viewer's role with it; the
  /// event screen says so once the channel has reopened.
  final ValueNotifier<String?> hostChanged = ValueNotifier<String?>(null);

  /// UX-AUDIT M7: the latest guest-list import going out in the background
  /// (`{total, sent, skipped, left, daily_limit}`), pushed to hosts after
  /// every batch. Null until an import is queued this session.
  Map<String, dynamic>? inviteImport;

  final List<Map<String, dynamic>> _chatMessages = [];
  List<Map<String, dynamic>> get chatMessages =>
      List.unmodifiable(_chatMessages);

  bool _joined = false;
  String? _error;


  /// Tracks which socket connection we last joined on. When the socket's
  /// epoch advances past this, we know we need to re-join.
  int _joinedEpoch = -1;
  bool _rejoining = false;

  Map<String, dynamic>? _build;

  // "What changed" for the change bubbles: the latest evolve's plain-language
  // added/removed, plus a monotonic sequence so the UI can show each set once.
  Map<String, dynamic>? _lastChanges;
  int _changesSeq = 0;
  Map<String, dynamic>? _ast;

  // ==================================================================
  // PER-SURFACE STATE CACHE (Phase 6r3)
  //
  // The server keeps ONE state row per audience surface; the client used to
  // keep ONE state map — so every surface switch rendered the new surface's
  // TREE against the old one's STATE until the set_active_surface round-trip
  // landed. Because all text content is hoisted into _cN state keys, that
  // window rendered a COMPLETELY BLANK page, and got seconds long whenever the server was busy (mid-evolve/publish).
  //
  // Now every state map is kept per surface namespace. `_state` stays the
  // single rendering source of truth (all ~20 assignment sites unchanged);
  // its setter mirrors into the cache under the active namespace, so a tab
  // switch can swap the last-known state in SYNCHRONOUSLY and let the server
  // reply refresh it. This is host-owned view state, not app semantics.
  // ==================================================================
  Map<String, dynamic> _stateStore = {};
  final Map<String, Map<String, dynamic>> _surfaceStates = {};

  // The active surface NAMESPACE ("internal" | "private" | "external") —
  // server-confirmed via the `surface` tag on join/get_state/set_active_surface
  // payloads; optimistically advanced on tab switch.
  String _activeSurfaceNs = 'internal';
  // The surface namespace the join reply mounted, until the screen's first
  // setActiveSurface consumes it (see there).
  String? _joinMountedSurface;

  Map<String, dynamic> get _state => _stateStore;

  set _state(Map<String, dynamic> v) {
    _stateStore = v;
    _surfaceStates[_activeSurfaceNs] = v;
  }

  /// The namespace a surface's state lives in — mirrors the server's
  /// linked-fallback chain (Audiences.state_namespace): a forked surface has
  /// its own row, a linked one shares "internal".
  String surfaceNsFor(String tab) {
    if (tab != 'private' && tab != 'external') return 'internal';
    final audiences = _ast?['audiences'];
    return (audiences is Map && audiences[tab] is Map) ? tab : 'internal';
  }

  final Map<String, dynamic> _localState = {};
  // Client-computed derived_keys. Recomputed whenever $state or $local changes,
  // because derived keys can depend on $local (filters, navigation params) which
  // the server never sees. The renderer reads these as $state.<derived>.
  Map<String, dynamic> _derived = {};
  List<dynamic> _versions = [];

  // DRAFT SESSION (Edit Mode publish gate) — while the owner edits, changes
  // accumulate in a server-side draft only they can see; viewers keep the
  // published app. `_draftHasChanges` gates the exit confirmation and the
  // "unpublished changes" banner.
  bool _draftActive = false;
  bool _draftHasChanges = false;

  // SESSION undo/redo (draft mutation steps — evolves, node ops, inline
  // edits, history picks). Distinct from version-based time travel, which
  // lives in the Edit History sheet.
  bool _draftCanUndo = false;
  bool _draftCanRedo = false;

  // When the draft was last touched — drives the resume banner's age label.
  DateTime? _draftTouchedAt;

  // UX-AUDIT-11 H1 (owner, Sep 24 2026): THIS screen is in the edit session
  // (edit mode, or the Make it yours dock). A draft can exist without it – one
  // of Mimi's ideas, a card tapped on the desk – and then the page shown is
  // the LIVE event, the same one guests see. The server's flag is per socket
  // and off at a plain join, so a rejoin mid-edit asks for the session again.
  // The flag also rides the channel's join payload (`edit_session`): the
  // phoenix library resends that payload on every rejoin it makes by itself –
  // a restarted channel on a live socket included, which never reaches
  // [_rejoin] – so the server comes back inside the session before the first
  // write, and a setting touched in that moment still waits for Save.
  bool _editSessionFlag = false;
  bool get _editSession => _editSessionFlag;
  set _editSession(bool on) {
    _editSessionFlag = on;
    final params = _channel?.parameters;
    if (params == null) return;
    if (on) {
      params['edit_session'] = true;
    } else {
      params.remove('edit_session');
    }
  }

  // The last artwork or look write went into the draft from OUTSIDE the edit
  // session: the page on screen did not change, and the caller says where
  // the change went ("Waiting in your edits").
  bool _lastWriteWaiting = false;

  // TIME-SHAPE-PLAN §1: fact changes the edit box staged in the draft ("move
  // it to the 12th"), as the server words them – `{key, label, from, to}` –
  // for the Publish step. Written on Publish, dropped on Discard.
  List<Map<String, dynamic>> _draftFactLines = const [];

  // What the last Publish said about those facts: the lines it wrote, or why
  // it could not write them (`{code, message, kind?, votes?, shape?}`; the
  // facts are then still in the draft).
  List<Map<String, dynamic>> _publishedFactLines = const [];
  Map<String, dynamic>? _publishFactError;
  // Came by the link, when the facts that last Publish wrote made the event
  // invite-only (the keep-them question); 0 otherwise.
  int _publishedLinkParticipants = 0;

  static List<Map<String, dynamic>> _factLines(dynamic v) => [
        for (final l in (v is List ? v : const []))
          if (l is Map) Map<String, dynamic>.from(l),
      ];

  // Draft-only on_mount actions (live-data fetches added in the staged draft)
  // reported by the server at join/refresh — dispatched once joined, since
  // dispatchAction is a no-op before the channel is up.
  List<String> _pendingDraftOnMount = const [];

  void _runPendingDraftOnMount() {
    if (_pendingDraftOnMount.isEmpty) return;
    final ids = Set<String>.from(_pendingDraftOnMount);
    _pendingDraftOnMount = const [];
    _runAddedOnMount(ids);
  }

  int _latestIndex = 0;

  final List<Map<String, dynamic>> _pendingEffects = [];

  List<Map<String, dynamic>> _invites = [];
  List<Map<String, dynamic>> get invites => List.unmodifiable(_invites);

  /// The current user's id — exposed to derived-key recomputation as
  /// $context.caller_id so "my items" filters work client-side too.
  final int? callerId;

  /// The caller's display signature from the build-channel join reply. The
  /// legacy callerAvatar value is retained only for older generated apps.
  String? callerName;
  String? callerAvatar;
  String? callerSignatureFont;

  /// The app OWNER's display signature (who shared it), from the join reply.
  /// Shown in the share UI so collaborators can see who shared the app.
  String? ownerSignatureName;
  String? ownerSignatureFont;

  /// Owner platform identity (avatar url / profile emoji) — backs
  /// $context.owner_name / owner_avatar / owner_icon so a ProfileHeader always
  /// shows the CURRENT platform identity, never a baked one.
  String? ownerAvatar;
  String? ownerIcon;

  /// Owner/role/address, from the join reply. `isOwner` gates admin-only UI
  /// (via $context.is_owner + the renderer's visible_when); `publicUrl` is the
  /// event's address at join – read [eventAddress], which stays current.
  bool isOwner = false;
  bool isMember = false;

  /// May this viewer send EMAIL invitations (the server's `may_invite`):
  /// hosts, and members unless the host limited it to hosts. Somebody who only
  /// came by the link is on the list but is not a member, so this is false for
  /// them even though [isMember] is true — they can still share the link.
  bool mayInvite = false;

  /// UX-AUDIT-3 H1 — what the invitation link did at join, or null.
  /// `{"state": "bound" | "held", "name": "Ana", "email_hint": "a•••@x.com"}`.
  /// "bound": this device just opened Ana's invitation (the app offers
  /// "Not Ana?"). "held": another device holds it, and the app asks
  /// "I'm Ana / I'm someone else". Cleared once it has been answered.
  Map<String, dynamic>? inviteNotice;
  String? role;
  String? publicUrl;

  /// The server-authoritative caller id from the join reply: the account id for
  /// signed-in users, or the namespaced guest token ("guest:…") for public-link
  /// visitors. Used as $context.caller_id so one-per-person / "my items" work for
  /// guests too. Falls back to the constructor [callerId] before join completes.
  dynamic callerIdValue;

  /// Invite code from an invite link (`…/#/e/<id>?invite=<code>`). Passed in the
  /// channel join so an account-less invitee can join a closed (private) build
  /// and be auto-attached to their pending participant identity.
  final String? inviteCode;

  /// The join key. Every address resolves to it (ADDRESS-PLAN); on an
  /// anyone-with-the-link event the join checks it, so nobody reaches an
  /// event by walking ids.
  final String? shareToken;

  /// UX-AUDIT-6 M5 – "As a guest": the pass the host's own channel signed
  /// ([guestPreview]). Joined with it, this is a read-only guest's copy of the
  /// event (`preview:new` / `preview:going`); the server refuses every write.
  final String? previewToken;

  /// Audience tier from the join reply: "private" (owner), "internal"
  /// (member), or "external" (visitor). Drives surface selection +
  /// visitor-facing chrome.
  String viewerTier = 'internal';

  /// PROFILE PRIMITIVES (Phase 3): the build owner's socials registry —
  /// mounted into merged state as the `$profile.owner` namespace (owner-fill
  /// bindings) — and the caller's own handles (mirrored into `$context` as
  /// `caller_<field>`, '' when unset).
  Map<String, dynamic> ownerSocials = {};
  Map<String, dynamic> callerSocials = {};

  /// CAPABILITY LAYER (Phase 2/3): every `caller_*` facet the server ships in the
  /// join reply ($context.caller_locale / caller_currency / caller_timezone /
  /// caller_pronouns / …), spread into the renderer's $context so bindings and
  /// format pipes resolve them. Captured from the join reply top-level.
  Map<String, dynamic> callerContextExtra = {};

  /// CAPABILITY LAYER (Phase 6): capability + relationship booleans from the join
  /// reply (is_host / is_connection / shares_build / …), spread into the
  /// renderer's $context so UI gates on the capability, never a role name.
  Map<String, dynamic> capabilityContext = {};

  /// CAPABILITY LAYER (Phase 4): the projected member facet directory
  /// {member_id: {name, avatar, pronouns, timezone, locale}} for this build's
  /// members, authorized for THIS viewer (empty for non-members). The client
  /// resolves `$member.<idField>.<facet>` against it. (Distinct from the
  /// on-demand `membersDirectory()` roster fetch below.)
  Map<String, dynamic> memberFacetDirectory = {};

  /// HOST-PLAN §1: the RSVP fact — counts, who's going, the viewer's own
  /// answer, open/closed, capacity — shipped at join and re-pushed on every
  /// rsvp_* write ("rsvp_changed"). The Rsvp component reads ONLY this
  /// (mounted as `$rsvp` in the renderer state); the page never computes it.
  Map<String, dynamic>? rsvp;

  /// FACTS-HANDOFF §1 — THE PLATFORM'S OWN LEAVE-BEHIND HOME, when this event
  /// has one: `{on, can_add, can_moderate, gated, sign_in, items}`.
  ///
  /// `{on: false}` for every page that declares its own `memories` pointer (the
  /// gallery it built IS the home) and for every occasion the archetype says
  /// leaves nothing behind, and then the block is not drawn at all. Mounted as
  /// `\$memories` beside `\$rsvp` for the same reason: a per-viewer platform
  /// fact the page never binds. The rows are deliberately NOT page state — the
  /// approval gate is a per-viewer question, so they arrive per socket.
  Map<String, dynamic> memories = const {'on': false, 'can_add': false, 'items': <dynamic>[]};

  /// HOST-PLAN §2: owner OR co-host — the host gate for Blast, RSVP switches,
  /// lock-in, next round, event details.
  bool get isHost => capabilityContext['is_host'] == true || isOwner;

  /// ANNOUNCE-PLAN §1: what the audience has not been told, as it came back
  /// on the reply to the save that caused it — `{id, changes, draft, count,
  /// line, audience}`, or null when nothing is owed.
  ///
  /// It rides the REPLY rather than the build payload on purpose: the pending
  /// notice is host business, and `build_detail` goes to every viewer. The
  /// sheet that saved reads it once, asks, and clears it; if the host says
  /// "not now" the desk's own row is the backstop.
  Map<String, dynamic>? _pendingAnnounce;
  Map<String, dynamic>? get pendingAnnounce => _pendingAnnounce;
  void clearPendingAnnounce() => _pendingAnnounce = null;

  /// The schedule that stayed behind when the date moved: {count, days, from,
  /// to, line}, or null when there is nothing to offer. Set by the two writers
  /// that can move a date (set_when, date_poll_lock) and consumed by the
  /// surface that made the change — the same shape [pendingAnnounce] uses,
  /// because it is the same question: a consequence the host should decide on
  /// while they are still looking at what caused it.
  Map<String, dynamic>? _pendingPlanMove;
  Map<String, dynamic>? get pendingPlanMove => _pendingPlanMove;
  void clearPendingPlanMove() => _pendingPlanMove = null;

  /// WALK (Sep 23 2026): lines of the event's own words that still name the
  /// day, time or place it had before this save moved it, each with its
  /// rewrite (`[{key, was, now}]`), or null. Same shape of question as the
  /// plan move: decided while the host still looks at what caused it.
  List<Map<String, dynamic>>? _pendingWords;
  List<Map<String, dynamic>>? get pendingWords => _pendingWords;
  void clearPendingWords() => _pendingWords = null;

  /// ANNOUNCE-PLAN §3: is the event called off? Every surface that draws it
  /// asks this first.
  bool get isCancelled => _build?['cancelled'] == true;

  /// WALKS-37-40-PLAN §5: who the event is a surprise for, by name – null on
  /// every other event. The address never reaches the app but a host's
  /// (`surpriseGet`).
  String? get surpriseName {
    final s = _build?['surprise'];
    final n = s is Map ? '${s['name'] ?? ''}'.trim() : '';
    return n.isEmpty ? null : n;
  }
  String? get cancelledReason {
    final r = _build?['cancelled_reason']?.toString();
    return (r == null || r.isEmpty) ? null : r;
  }

  /// HOST-PLAN §2: the declared event details (hub card; read-only here,
  /// written through [setEventDetails]).
  Map<String, dynamic> get eventDetails {
    final d = _build?['details'];
    return d is Map ? _normalizeMap(d) : const {};
  }

  /// THE ONE $context MAP — every resolver reads the same vocabulary.
  ///
  /// FOUR copies of this existed and no two carried the same keys: the
  /// derivation merge and the value resolver in this service (11 keys each),
  /// miniapp_screen (the full set) and guest_event_screen (the full set minus
  /// caller_signature_font and the three owner_* keys). The consequences were
  /// silent and viewer-visible: `$context.event.capacity` resolved in a page
  /// BINDING and null in a DERIVED KEY, and every capability boolean
  /// (is_host, is_connection, shares_build) was missing from both engine paths, so a
  /// derived key gating on one silently computed against null.
  ///
  /// The doctrine cannot publish a $context vocabulary that depends on which
  /// resolver happens to read it, so there is now one producer. `fallbackCallerId`
  /// is the screen's own user id (used before the service has resolved one) and
  /// `ownerFill` lets a screen pass the owner-fill map it already built.
  Map<String, dynamic> contextMap({Object? fallbackCallerId, Map<String, dynamic>? ownerFill}) {
    return <String, dynamic>{
      ...callerContextExtra,
      ...capabilityContext,
      ...callerSocialStamps,
      'caller_id': callerIdValue ?? fallbackCallerId,
      'caller_name': callerName,
      'caller_avatar': callerAvatar,
      'caller_signature_font': callerSignatureFont,
      // WALKS-37-40-PLAN §2: how many this viewer's going answer brings.
      'caller_party': callerParty,
      'is_owner': isOwner,
      'is_member': isMember,
      // UX-AUDIT-9 H2 — the platform's own call-off fact. PUBLISHED, and
      // documented in `Autogenesis.ContextKeys` @page: this function IS the
      // published $context vocabulary (`context_keys_test` holds every key
      // here to the registry), so a key added quietly would be one the
      // builder is told does not exist. Read-only, like $context.event.floor:
      // the platform draws the banner, closes the RSVP and refuses a guest's
      // actions, and a page never writes it.
      //
      // The renderer reads it to stop the controls that COMMIT something,
      // which for PayButton is the only gate there is — its tap opens the
      // host's own payment link and never reaches the server at all.
      'called_off': isCancelled,
      'role': role,
      'viewer_tier': viewerTier,
      'public_url': publicUrl,
      'owner_name': ownerSignatureName,
      'owner_avatar': ownerAvatar,
      'owner_icon': ownerIcon,
      'owner_socials': ownerFill ?? ownerSocials,
      // The organizer's declared facts, gated per viewer (the street only once
      // admitted) — see eventContext below.
      'event': eventContext,
    };
  }

  /// `$context.caller_party` (WALKS-37-40-PLAN §2): 1 + the plus-ones on this
  /// viewer's own going answer, else 1 – documented in `ContextKeys`. The
  /// server resolves its own on every write (a seat for every head); this is
  /// the same number for what the page draws.
  int get callerParty {
    final mine = rsvp?['mine'];
    if (mine is Map && mine['status'] == 'going') {
      final p = mine['plus_ones'];
      return 1 + (p is int && p > 0 ? p : 0);
    }
    return 1;
  }

  /// `$context.event` — the organizer's declared facts as THIS viewer may
  /// see them. Built from the server-gated `details` (the street, lat/lon
  /// and a ready Map markers list are present only for an admitted viewer;
  /// `locked` says why otherwise), so a page that binds
  /// `$context.event.address` can never show a street the gate withholds.
  ///
  /// THE BODY LIVES IN `renderer/event_context.dart` because a second caller
  /// needed it: the desktop template preview builds the same map out of a form
  /// as the host types (CREATE-PLAN §12). Two builders of one vocabulary is
  /// the drift the server-versus-client guard already exists to catch, and a
  /// third would be a third place to catch it.
  Map<String, dynamic> get eventContext =>
      eventContextFrom(details: eventDetails, build: _build, ast: ast);

  /// The socials registry field list (mirror of the server's
  /// Accounts.User.social_fields — keep in sync when the registry grows).
  static const socialFields = [
    'venmo',
    'cashapp',
    'instagram',
    'twitter',
    'tiktok',
    'linkedin',
  ];

  /// $context caller-stamp entries: one caller_<field> per registry field.
  Map<String, String> get callerSocialStamps => {
        for (final f in socialFields)
          'caller_$f': (callerSocials[f] ?? '').toString(),
      };

  /// Set when the server denied the join outright ("denied" reason):
  /// 'authed' → show the platform snackbar; 'guest' → the sorry page.
  String? deniedViewer;

  /// TEAMS-PLAN §1: the domain an event refusing this viewer is open to
  /// ("lincoln.edu") – the refusal says so only to somebody holding the
  /// event's address. The screen draws the door instead of the sorry page.
  String? deniedDomain;

  /// Set when this viewer is no longer on the event: a host removed them
  /// while the page was open (the "removed" push, after which the server
  /// closes the channel), or the join was refused for the same reason. It is
  /// the server's own calm line; the screen leaves the event and shows it.
  /// Never says which kind of removal it was.
  String? removedMessage;

  /// PUBLIC-MEMORIES-PLAN: the event has happened and this viewer was not
  /// there, so the link follows the memory, not the page ("memory_only").
  /// [publicMemoryAvailable] says whether there is a public memory to show
  /// instead; the screen fetches it by [shareToken]
  /// (`fetchPublicMemory`, widgets/memory_door.dart).
  bool memoryOnly = false;
  bool publicMemoryAvailable = false;

  BuildChannelService({
    required SocketClient socketClient,
    required this.buildId,
    this.callerId,
    this.inviteCode,
    this.shareToken,
    this.previewToken,
  }) : _socketClient = socketClient {
    // React to socket reconnects.
    _socketClient.addListener(_onSocketChange);
  }

  bool get isJoined => _joined;
  String? get error => _error;
  bool get isReconnecting =>
      _rejoining || (!_socketClient.isConnected && _joinedEpoch != -1);
  Map<String, dynamic>? get build => _build;

  // Model-emitted next-step suggestion chips (Edit Mode). [] when none.
  List<String> get suggestions {
    final s = _build?['suggestions'];
    if (s is List) {
      return s
          .map((e) => e.toString())
          .where((e) => e.trim().isNotEmpty)
          .toList();
    }
    return const [];
  }

  // AI-DOOR-PLAN — THE HINTS FOLLOW THE TAB: the suggestions grouped by the
  // phase each is about ("before" | "during" | "after"), from the join.
  Map<String, List<String>> _suggestionsByPhase = const {};

  /// The edit box's hints for one phase tab; the page-wide [suggestions] for
  /// the whole page, or when the server sent none for that phase.
  List<String> suggestionsFor(String phase) {
    if (phase.isEmpty) return suggestions;
    final forPhase = _suggestionsByPhase[phase];
    return (forPhase == null || forPhase.isEmpty) ? suggestions : forPhase;
  }

  // Latest what-changed summary ({added:[], removed:[]}) and a sequence number
  // that increments each time a new one arrives, so the screen shows it once.
  Map<String, dynamic>? get lastChanges => _lastChanges;
  int get changesSeq => _changesSeq;
  // OVERLAY SHEETS: a screen declaring present:"sheet" is a focused task
  // (create/edit/detail) shown OVER its parent surface, not a full swap. The
  // host UI owns presentation (it has the BuildContext + showAdaptiveSheet), so
  // navigation to such a screen is handed off here. When [onPresentSheet] is
  // null (a host that hasn't wired sheets) navigation FALLS BACK to a normal
  // in-place screen swap — so present:"sheet" degrades safely to today's
  // behavior and nothing breaks. [onExitSheets] lets an in-place navigation
  // (e.g. a form's "then":"parent") dismiss whatever sheet is open.
  void Function(String screen, Map<String, dynamic> params)? onPresentSheet;
  void Function()? onExitSheets;

  // The `present` mode declared on a screen ("sheet" | "screen"/null). Reads the
  // viewer's resolved surface so forked audiences are honored.
  String? _screenPresentation(String screen) {
    final screens = resolveSurface(_ast)?['screens'];
    final s = (screens is Map) ? screens[screen] : null;
    return (s is Map) ? s['present']?.toString() : null;
  }

  // Route a navigation. Returns true when the target was handed to the host as
  // an overlay sheet and the caller must NOT swap __screen__. Returns false for
  // a normal in-place navigation (and first dismisses any open sheet, so a
  // submit's "then":"<parent>" both closes the sheet and lands on the target).
  bool _routeAsSheet(String screen, Map<String, dynamic> params) {
    if (_screenPresentation(screen) == 'sheet' && onPresentSheet != null) {
      _openSheetScreen = screen;
      // Expose the navigation params in $local.__screen_params__ exactly like
      // an in-place nav does (_setScreen), THEN recompute derived keys before
      // handing off to the host. Without this, a sheet detail's derived key —
      // the canonical master→detail `array_find` on
      // $local.__screen_params__.id — never resolved, because sheet routing
      // gave the params only to the host and left __screen_params__ empty, so
      // every field on the sheet rendered blank. The underlying screen is an
      // overlay target, so __screen__ is deliberately NOT swapped; only the
      // params channel is populated. Recompute + notify so the sheet the host
      // is about to mount reads the freshly-derived value.
      _localState['__screen_params__'] = params;
      _recomputeDerived();
      onPresentSheet!(screen, params);
      notifyListeners();
      return true;
    }
    _openSheetScreen = null;
    onExitSheets?.call();
    return false;
  }

  // The sheet-presented screen currently handed to the host, if any.
  String? _openSheetScreen;

  // OVERLAY DISMISSAL — a sheet closes when its OWN primary action succeeds.
  //
  // This is platform behaviour, not something each generated app should have to
  // wire: an add/edit sheet that stays open after a successful save reads as
  // broken. The only dismissal path that existed was an explicit navigate
  // effect, and collection_insert never emits one — so a CollectionForm whose
  // submit_action is a bare insert left the sheet sitting there, blanked, over
  // the list it had just written to.
  //
  // Gated so an incidental tap inside the sheet (a Toggle, a filter chip, an
  // inline row op, __input_update__) never closes it: the action must be the
  // screen's DECLARED submit/primary action. Opt out per screen with
  // "stay_open": true.
  void _maybeCloseSheetAfter(String actionId) {
    final screen = _openSheetScreen;
    if (screen == null) return;

    final screens = resolveSurface(_ast)?['screens'];
    final node = (screens is Map) ? screens[screen] : null;
    if (node is! Map) return;
    if (node['stay_open'] == true) return;
    if (!_isPrimaryActionOf(node, actionId)) return;

    _openSheetScreen = null;
    onExitSheets?.call();
  }

  bool _isPrimaryActionOf(dynamic node, String actionId) {
    if (node is List) {
      return node.any((n) => _isPrimaryActionOf(n, actionId));
    }
    if (node is! Map) return false;

    final type = node['type']?.toString();
    if (type == 'CollectionForm' || type == 'Form' || type == 'FormCard') {
      if (node['submit_action'] == actionId || node['action_id'] == actionId) {
        return true;
      }
    }
    // A primary / full-width button on a focused task screen IS its primary
    // action — that is the button the person believes commits the sheet.
    if (type == 'Button' &&
        node['action_id'] == actionId &&
        (node['variant'] == 'primary' || node['full_width'] == true)) {
      return true;
    }
    return node.values.any((v) => _isPrimaryActionOf(v, actionId));
  }

  Map<String, dynamic>? get ast => _ast;
  Map<String, dynamic> get state => Map.unmodifiable(_state);
  Map<String, dynamic> get localState => Map.unmodifiable(_localState);
  Map<String, dynamic> get derived => Map.unmodifiable(_derived);
  List<dynamic> get versions => List.unmodifiable(_versions);
  int get latestIndex => _latestIndex;
  bool get draftActive => _draftActive;
  bool get draftHasChanges => _draftHasChanges;
  bool get draftCanUndo => _draftCanUndo;
  bool get draftCanRedo => _draftCanRedo;
  DateTime? get draftTouchedAt => _draftTouchedAt;
  bool get editSession => _editSession;
  bool get lastWriteWaiting => _lastWriteWaiting;

  // MAKE IT YOURS HOLDS ITS ROWS (owner, Sep 26 2026). While the panel is up
  // – open, or folded to its bar – the page fixes, the missing details and
  // the ideas are ITS to ask, and the desk leaves them out so the host is not
  // asked twice (`deskRowHeldBySetup`). Closing it hands back whatever was
  // left unanswered. A screen-side flag, not a server one: the panel belongs
  // to this open of the event, and the next open has no panel.
  bool _setupHolds = false;

  /// What the last staged fix replaced ([managerShape]), for its Undo.
  dynamic lastTidyWas;
  bool get setupHolds => _setupHolds;
  set setupHolds(bool v) {
    if (_setupHolds == v) return;
    _setupHolds = v;
    notifyListeners();
  }

  // AI-DOOR-PLAN: how many accepted ideas are waiting in the draft (they
  // landed there because guests have the event). For the desk row's funnel.
  int _draftWaitingCount = 0;
  int get draftWaitingCount => _draftWaitingCount;
  List<Map<String, dynamic>> get draftFactLines => _draftFactLines;
  List<Map<String, dynamic>> get publishedFactLines => _publishedFactLines;
  Map<String, dynamic>? get publishFactError => _publishFactError;

  /// ONE-PANEL-PLAN §4: a held setting Save could not write (`message`),
  /// kept in the draft with what came after it. Null when every one landed.
  Map<String, dynamic>? get publishSettingsError => _publishSettingsError;
  Map<String, dynamic>? _publishSettingsError;
  int get publishedLinkParticipants => _publishedLinkParticipants;
  List<Map<String, dynamic>> get pendingEffects =>
      List.unmodifiable(_pendingEffects);

  /// Ask the in-app assistant. Returns the answer text plus any tappable
  /// handoff actions the server parsed from the reply
  /// ([{kind: 'edit'|'automation', prompt: '…'}]).
  ///
  /// ASSISTANT-BLUEPRINT §3.5: Mimi is an agent now – she looks things up and
  /// may take several model calls, so the words STREAM: [onDelta] gets each
  /// piece as it is written (`assistant_delta`, matched by this call's own
  /// stream id), and the reply carries the whole answer once she is done.
  /// `plan` is true when she proposed more than one card ("Do all").
  Future<({String answer, List<Map<String, dynamic>> actions, bool plan})> askAssistant(
    String question, {
    List<Map<String, String>> history = const [],
    void Function(String text)? onDelta,
    // BRAND (owner, Sep 22 2026): one picture the host attached – the address
    // of their own upload. Mimi sees it; "this is our logo" becomes a card.
    String? picture,
  }) async {
    if (!_joined || _channel == null) {
      return (
        answer: 'Not connected to this event yet.',
        actions: const <Map<String, dynamic>>[],
        plan: false,
      );
    }

    final stream = 'ask-${DateTime.now().microsecondsSinceEpoch}';
    StreamSubscription? deltas;
    if (onDelta != null) {
      deltas = _channel!.messages
          .where((m) => m.event.value == 'assistant_delta')
          .listen((m) {
        final p = _normalizeMap(m.payload);
        final text = p['text']?.toString() ?? '';
        if (p['stream'] == stream && text.isNotEmpty) onDelta(text);
      });
    }

    final push = _channel!.push('ask_assistant', {
      'question': question,
      'history': history,
      if (onDelta != null) 'stream': stream,
      if (picture != null && picture.isNotEmpty) 'attachments': [picture],
    }, const Duration(seconds: 70));

    try {
      // The server runs up to five model turns (each may look something up),
      // falls back to one plain call if that loop fails, and replies via
      // socket_ref. Keep this strictly LONGER than that whole path, so a slow
      // but successful answer is not cut off as "took too long".
      final reply = await push.future.timeout(const Duration(seconds: 70));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        final answer = (body['answer'] ?? body['error'] ?? 'No response.')
            .toString();
        final raw = body['actions'];
        final actions = raw is List
            ? raw
                  .whereType<Map>()
                  .map((a) => Map<String, dynamic>.from(a))
                  .toList()
            : const <Map<String, dynamic>>[];
        return (answer: answer, actions: actions, plan: body['plan'] == true || actions.length > 1);
      } else {
        debugPrint('ask_assistant failed: ${reply.response}');
        return (
          answer: "Mimi couldn't answer just now – try again.",
          actions: const <Map<String, dynamic>>[],
          plan: false,
        );
      }
    } catch (e) {
      debugPrint('ask_assistant error: $e');
      return (
        answer: 'Mimi took too long to answer – try again in a moment.',
        actions: const <Map<String, dynamic>>[],
        plan: false,
      );
    } finally {
      await deltas?.cancel();
    }
  }

  /// Load this user's saved assistant conversation for this build (server-side,
  /// so it follows them across devices). Returns oldest-first [{role, content}].
  Future<List<Map<String, String>>> loadAssistantHistory() async {
    if (!_joined || _channel == null) return const [];
    try {
      final reply = await _channel!
          .push('load_assistant_history', {})
          .future
          .timeout(const Duration(seconds: 8));
      if (!reply.isOk) return const [];
      final body = _normalizeMap(reply.response);
      final list = (body['messages'] as List?) ?? const [];
      return list
          .whereType<Map>()
          .map(
            (m) => {
              'role': (m['role'] ?? 'assistant').toString(),
              'content': (m['content'] ?? '').toString(),
            },
          )
          .toList();
    } catch (e) {
      debugPrint('load_assistant_history error: $e');
      return const [];
    }
  }

  /// Wipe this user's saved assistant conversation for this build.
  Future<void> clearAssistantHistory() async {
    if (!_joined || _channel == null) return;
    try {
      await _channel!
          .push('clear_assistant_history', {})
          .future
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('clear_assistant_history error: $e');
    }
  }

  /// Load a page of chat history (newest-first from the server). Pass the
  /// smallest id you currently hold as [beforeId] to page backwards into older
  /// messages. Returns {messages: [...], hasMore: bool}; also merges the page
  /// into _chatMessages (oldest-first) and notifies listeners.
  Future<Map<String, dynamic>> loadMessages({
    int? beforeId,
    int limit = 30,
  }) async {
    if (!_joined || _channel == null) {
      return {'messages': <Map<String, dynamic>>[], 'hasMore': false};
    }

    final push = _channel!.push('list_messages', {
      if (beforeId != null) 'before_id': beforeId,
      'limit': limit,
    });

    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) {
        return {'messages': <Map<String, dynamic>>[], 'hasMore': false};
      }
      final body = _normalizeMap(reply.response);
      final raw = (body['messages'] as List?) ?? [];
      // Server returns newest-first; we store oldest-first for display.
      final page = raw.map((m) => _normalizeMap(m)).toList().reversed.toList();

      if (beforeId == null) {
        // Initial load: replace.
        _chatMessages
          ..clear()
          ..addAll(page);
      } else {
        // Older page: prepend, de-duped by id.
        final existingIds = _chatMessages.map((m) => m['id']).toSet();
        final older = page.where((m) => !existingIds.contains(m['id']));
        _chatMessages.insertAll(0, older);
      }
      notifyListeners();

      return {'messages': page, 'hasMore': body['has_more'] == true};
    } catch (e) {
      debugPrint('list_messages error: $e');
      return {'messages': <Map<String, dynamic>>[], 'hasMore': false};
    }
  }

  /// Send a chat message. The server persists it and broadcasts `new_message`
  /// to everyone (including this client), so we do NOT optimistically append
  /// here — the broadcast handler appends it once, avoiding a double-render.
  /// Returns null on success, or an error string.
  ///
  /// Error codes ride [lastSendMessageCode]: a link guest who has not given
  /// a name gets `name_required` (the same lazy-identity rule as the RSVP),
  /// and the chat panel opens the name prompt, then retries.
  String? lastSendMessageCode;

  Future<String?> sendMessage(String body) async {
    lastSendMessageCode = null;
    final text = body.trim();
    if (text.isEmpty) return 'Message is empty.';
    if (!_joined || _channel == null) return 'Not connected.';

    final push = _channel!.push('send_message', {'body': text});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      lastSendMessageCode = body['code']?.toString();
      return (body['message'] ?? 'Could not send message.').toString();
    } catch (e) {
      debugPrint('send_message error: $e');
      return 'Could not send message.';
    }
  }

  /// Presign a BUILD-scoped audio upload (VoiceRecorder). Build-scoped so the
  /// server can enforce the per-app audio quota. Returns {upload_url, file_url}
  /// or null (quota reached / uploads unconfigured / not connected).
  ///
  /// [size] is the exact byte length that will be PUT (signed into the link).
  Future<Map<String, String>?> requestAudioUploadUrl(
    String filename,
    String contentType, {
    required int size,
  }) async {
    if (!_joined || _channel == null) return null;
    final push = _channel!.push('request_audio_upload_url', {
      'filename': filename,
      'content_type': contentType,
      'size': size,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final r = _normalizeMap(reply.response);
        return {
          'upload_url': r['upload_url'].toString(),
          'file_url': r['file_url'].toString(),
        };
      }
    } catch (e) {
      debugPrint('request_audio_upload_url error: $e');
    }
    return null;
  }

  /// Runtime bulk import (build-scoped): the server (owner-only) fetches the
  /// uploaded CSV at [url] and appends ("append") or replaces ("replace") its
  /// rows into [collection], then broadcasts the refreshed collection.
  Future<bool> ingestCsv(String collection, String url, String mode) async {
    if (!_joined || _channel == null) return false;
    final push = _channel!.push('ingest_csv', {
      'collection': collection,
      'url': url,
      'mode': mode,
    }, const Duration(seconds: 30));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 30));
      return reply.isOk;
    } catch (e) {
      debugPrint('ingest_csv error: $e');
      return false;
    }
  }

  /// The app's people directory: {members: [...], can_manage, ...}. Visible to
  /// all; managing it stays host-only (server-enforced).
  Future<Map<String, dynamic>> membersDirectory() async {
    if (!_joined || _channel == null) {
      return {'members': [], 'can_manage': false};
    }
    final push = _channel!.push('list_members', {});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final r = _normalizeMap(reply.response);
        List<Map<String, dynamic>> asList(v) => ((v as List?) ?? [])
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        return {
          'members': asList(r['members']),
          // Whether THIS caller may manage the roster (a host); the dialog
          // shows Remove and the "Not allowed back" list only when true.
          'can_manage': r['can_manage'] == true,
          // HOST-PLAN §2: only the OWNER hands out the co-host elevation.
          // (Was dropped here, so the roster's "Make co-host" never showed.)
          'can_set_cohost': r['can_set_cohost'] == true,
          // Guest privacy: the viewer sees hosts + themselves only.
          'roster_locked': r['roster_locked'] == true,
          // The guest list's own reveal while it is pending (ISO, UTC).
          'list_reveal_at': r['list_reveal_at'],
          // "Not allowed back": people a host removed and did not let back
          // in. The server sends it to managers only ([] for everyone else).
          'banned': asList(r['banned']),
          // UX-AUDIT-4 M2: every address that bounced, each with a field in
          // People. Hosts only ([] for everyone else).
          'bounced': asList(r['bounced']),
        };
      }
    } catch (e) {
      debugPrint('membersDirectory error: $e');
    }
    return {'members': [], 'can_manage': false};
  }

  // ── UX-AUDIT-4 M2 / M4: fixing a bounced address, adding by name ──────────

  /// One push whose reply is `{ok, message, ...body}` – what the People
  /// fixes and the add-by-name form all need, and never a throw.
  Future<Map<String, dynamic>> _peoplePush(String event, Map<String, dynamic> params) async {
    if (!_joined || _channel == null) return {'ok': false, 'message': "You're not connected."};
    try {
      final reply = await _channel!.push(event, params, const Duration(seconds: 20)).future.timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) return {...body, 'ok': true};
      return {...body, 'ok': false, 'message': body['message']?.toString() ?? "Couldn't do that – try again."};
    } catch (e) {
      debugPrint('$event error: $e');
      return {'ok': false, 'message': "Couldn't do that – try again."};
    }
  }

  /// UX-AUDIT-4 M4 – put somebody on the list by name, with the host's answer.
  /// `contact` is optional (an email or a number); without it they receive
  /// nothing. The reply carries `sent` ("invite" | "text" | "none") and, for
  /// a number, the `text` to send from the host's own device.
  Future<Map<String, dynamic>> addByName({
    required String name,
    int party = 1,
    String answer = 'going',
    String contact = '',
    String door = 'people',
  }) =>
      _peoplePush('add_by_name', {
        'name': name,
        'party': party,
        'answer': answer,
        if (contact.trim().isNotEmpty) 'contact': contact.trim(),
        'door': door,
      });

  /// UX-AUDIT-4 M4 – an email or a number, later, for somebody added by name:
  /// their invitation goes out then.
  Future<Map<String, dynamic>> addGuestContact(int id, String contact) =>
      _peoplePush('add_guest_contact', {'id': id, 'contact': contact.trim()});

  /// UX-AUDIT-4 M2 – a host's corrected address for a bounced guest record.
  /// Returns null when it saved (and what never arrived went again), else the
  /// server's words.
  /// `sent`: what went to the corrected address – "invite", "confirmation"
  /// or "none" (EmailConsent: an address the host typed is emailed only at
  /// their school or work).
  Future<({String? error, String sent})> fixGuestEmail(int id, String email) async {
    final r = await _peoplePush('fix_guest_email', {'id': id, 'email': email.trim()});
    return r['ok'] == true
        ? (error: null, sent: '${r['sent'] ?? 'none'}')
        : (error: r['message']?.toString(), sent: 'none');
  }

  /// UX-AUDIT-4 M2 – `{"email", "line"}` when the address THIS guest gave
  /// bounced (from the join reply), else null. Cleared once they fix it.
  Map<String, dynamic>? contactBounced;

  /// UX-AUDIT-4 M2 – the guest's own corrected address. Null when it saved.
  Future<String?> fixMyEmail(String email) async {
    final r = await _peoplePush('fix_my_email', {'email': email.trim()});
    if (r['ok'] == true) {
      contactBounced = null;
      notifyListeners();
      return null;
    }
    return r['message']?.toString();
  }

  /// Typed text -> place suggestions for a PlaceInput field.
  ///
  /// A plain request/reply, never a dispatched action: a lookup that mutates
  /// nothing must not become a state write and a broadcast per keystroke (and
  /// non-owners would trip the dispatch spam guard mid-word). The server
  /// returns `[]` for anything it can't answer -- short query, upstream down,
  /// no key -- so callers never need an error branch, and a field that shows no
  /// suggestions still lets the user type the name themselves.
  ///
  /// Returns `null` when the lookup FAILED (timeout, transport, upstream) and
  /// an empty list only when the geocoder genuinely had no matches. The caller
  /// needs the difference: it renders the newest response, and the newest is
  /// always the longest, slowest, most timeout-prone query -- so treating a
  /// failure as "no matches" erased a perfectly good list on the last
  /// keystroke of a full street address.
  ///
  /// The client budget must EXCEED the server's upstream budget (8s), or this
  /// gives up while an answer is still on the wire and manufactures the very
  /// failure it is reporting. 6s against an 8s server was exactly that bug.
  Future<List<Map<String, dynamic>>?> searchPlaces(String query) async {
    if (!_joined || _channel == null) return null;
    final q = query.trim();
    if (q.length < 3) return const [];
    final push = _channel!.push('place_search', {'query': q}, const Duration(seconds: 12));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 12));
      if (reply.isOk) {
        final r = _normalizeMap(reply.response);
        if (r['ok'] == false) return null;
        return ((r['results'] as List?) ?? [])
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      }
    } catch (e) {
      debugPrint('searchPlaces error: $e');
    }
    return null;
  }

  /// Just the member list (for the MemberPicker component).
  Future<List<Map<String, dynamic>>> listMembers() async {
    final d = await membersDirectory();
    return (d['members'] as List).cast<Map<String, dynamic>>();
  }

  /// UX-AUDIT-3 M9 — "Send later". `anchor`: "morning_of" | "hour_before" |
  /// "day_after" | "at" (with `at`, a UTC moment). The message goes through
  /// the same door as Send when its time comes, and is a row in "Runs by
  /// itself" until then. Returns `(whenLabel, error)`; exactly one is set.
  Future<(String?, String?)> scheduleMessage(
    String message, {
    required String anchor,
    DateTime? at,
    String audience = 'everyone',
  }) async {
    if (!_joined || _channel == null) return (null, 'Not connected.');
    try {
      final reply = await _channel!
          .push('schedule_message', {
            'message': message,
            'anchor': anchor,
            if (at != null) 'at': at.toUtc().toIso8601String(),
            'audience': audience,
          })
          .future
          .timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return (null, r['message']?.toString() ?? "Couldn't schedule that – try again.");
      return (r['when']?.toString() ?? 'later', null);
    } catch (e) {
      debugPrint('schedule_message error: $e');
      return (null, "Couldn't reach the server – try again.");
    }
  }

  /// Owner-only: broadcast an alert to the WHOLE audience (members + guests).
  /// Server fans out in-app/email/push to account members and email to guests,
  /// with all the existing opt-out + rate caps. Best-effort: the server replies
  /// immediately and sends in the background. `channels` is the subset of
  /// {"email","push"} to add on top of the always-on in-app delivery.
  ///
  /// GAP-PLAN B1 (the Blast): `audience` is "everyone" (default), "members"
  /// (account holders), "guests" (account-less participants) or — HOST-PLAN
  /// §1d — "going" / "maybe" / "not_responded" from the RSVP fact; `suggested`
  /// marks a send that started from a platform suggestion (funnel only).
  Future<bool> broadcastAlert(
    String message, {
    List<String> channels = const [],
    String? subject,
    String audience = 'everyone',
    bool suggested = false,
    // ATTRIBUTION: whose words these are, which only this side knows — this
    // composer opens empty (the host's own) or seeded with a draft Mimi wrote.
    // Null leaves the message untagged, exactly as it has always been.
    String? writtenBy,
  }) async {
    if (!_joined || _channel == null) return false;
    final push = _channel!.push('broadcast_notification', {
      'message': message,
      'channels': channels,
      // No exclude_self: the server leaves the sender out unless asked, and
      // this used to send false on every blast (no caller ever set it), so
      // every host got their own message back – CLEANUP-PLAN §9 row 16.
      'audience': audience,
      'suggested': suggested,
      if (writtenBy != null && writtenBy.isNotEmpty) 'written_by': writtenBy,
      if (subject != null && subject.isNotEmpty) 'subject': subject,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      return reply.isOk;
    } catch (e) {
      debugPrint('broadcast_notification error: $e');
      return false;
    }
  }

  /// WHO A BLAST REACHES (EmailConsent, owner Sep 29 2026), before it is
  /// sent: `{app, email, none, domains}` – everyone in Mimi, those Mimi may
  /// email (their own address, or at a host's school or workplace), and the
  /// guests nothing reaches yet. Null when it cannot be read.
  Future<Map<String, dynamic>?> blastReach(String audience) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('blast_reach', {'audience': audience}).future.timeout(const Duration(seconds: 8));
      if (!reply.isOk) return null;
      return _normalizeMap(reply.response);
    } catch (e) {
      debugPrint('blast_reach error: $e');
      return null;
    }
  }

  /// HOST AS SENSOR: answer a question only the host can answer. Returns null
  /// on success, an error sentence otherwise. The vocabulary is the server's
  /// (Autogenesis.HostCheck) — this sends what the row offered and nothing it
  /// made up.
  Future<String?> hostCheck(String check, String answer) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('host_check', {'check': check, 'answer': answer});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 8));
      if (reply.isOk) return null;
      final r = reply.response;
      if (r is Map && r['message'] is String) return r['message'] as String;
      return 'Could not save that.';
    } catch (e) {
      debugPrint('host_check error: $e');
      return 'Could not save that.';
    }
  }

  // NO SEND TO HAND-PICKED PEOPLE (owner, Sep 25 2026 – MESSAGES-PLAN): a
  // host messages an AUDIENCE, never a list of names. `notifySelectedMembers`
  // went with the composer's "Specific people" and the chat's "Pick people…".
  // What a host sent is read back on the desk under Done (`desk['done']`,
  // marked with who sent it) and corrected there through `mimiFix` – the
  // composer's own "What you've sent" list and its edit went with it.

  /// Host-only (the owner or a co-host): remove a member from
  /// the roster. `userId` is the unified id — an account id or a participant
  /// token. Returns true on success; the server refuses to remove the owner.
  ///
  /// `ban: true` is "Remove and don't let them back in": the server also
  /// refuses them at every door until a host lets them back in
  /// ([unbanMember]). Either way their open page on this event closes.
  ///
  /// UX-AUDIT-6 L1: [tell] is "Remove and tell them" – somebody who had said
  /// going or maybe gets the host's words once. Never sent without it.
  Future<bool> removeMember(String userId, {bool ban = false, bool tell = false}) async {
    if (!_joined || _channel == null) return false;
    final push = _channel!.push('remove_member', {'user_id': userId, 'ban': ban, if (tell) 'tell': true});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      return reply.isOk;
    } catch (e) {
      debugPrint('remove_member error: $e');
      return false;
    }
  }

  /// "N PEOPLE CAME BY THE LINK – KEEP THEM?" Hosts only. The people on the
  /// list who only took part through the event's link: `[{key, kind, name}]`.
  /// Pass `context: 'private_switch'` when the sheet is about to show right
  /// after going invite-only (the server counts the offer), and [door] – the
  /// way the host got here (people_sheet | settings | ask_mimi | edit_box |
  /// desk_row) – whenever the keep-them page is what is asking. Null on
  /// failure.
  Future<List<Map<String, dynamic>>?> linkParticipants({
    String? context,
    String? door,
  }) async {
    if (!_joined || _channel == null) return null;
    final push = _channel!.push('link_participants', {
      'context': ?context,
      'door': ?door,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      final r = _normalizeMap(reply.response);
      return ((r['people'] as List?) ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (e) {
      debugPrint('link_participants error: $e');
      return null;
    }
  }

  /// The host's answer: `all` is 'keep' or 'remove'; otherwise [keep] and
  /// [remove] name unified keys from [linkParticipants]. Kept people become
  /// members; removed people come off the event (never a ban). Returns
  /// `{kept, removed, left}`, or null on failure. [door] as [linkParticipants]
  /// (telemetry only).
  Future<Map<String, dynamic>?> resolveLinkParticipants({
    String? all,
    List<String> keep = const [],
    List<String> remove = const [],
    String? door,
  }) async {
    if (!_joined || _channel == null) return null;
    final push = _channel!.push('resolve_link_participants', {
      'all': ?all,
      'door': ?door,
      if (all == null) 'keep': keep,
      if (all == null) 'remove': remove,
    }, const Duration(seconds: 15));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 15));
      return reply.isOk ? _normalizeMap(reply.response) : null;
    } catch (e) {
      debugPrint('resolve_link_participants error: $e');
      return null;
    }
  }

  /// Manager-only: let somebody on the "Not allowed back" list back in.
  /// `banId` is the row id from [membersDirectory]'s `banned` list.
  Future<bool> unbanMember(Object banId) async {
    if (!_joined || _channel == null) return false;
    final push = _channel!.push('unban_member', {'ban_id': banId});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      return reply.isOk;
    } catch (e) {
      debugPrint('unban_member error: $e');
      return false;
    }
  }

  static String _removedLine(dynamic message) {
    final m = message?.toString() ?? '';
    return m.isNotEmpty ? m : "You're no longer on this event.";
  }

  void _onRemoved(Message message) {
    removedMessage = _removedLine(_normalizeMap(message.payload)['message']);
    notifyListeners();
  }

  /// Whether this caller still needs to onboard: a guest (no account) who hasn't
  /// yet named themselves. `caller_name` comes back as "Guest" and role as "guest"
  /// until they do. Only meaningful for apps where identity matters (the page
  /// shows people's names); callers gate the prompt on that.
  // ROLE ROT FIX (events pivot): the join reply's role is the TIER role —
  // an external-tier guest arrives as 'visitor', not 'guest' (the pre-tier
  // value this check was written against), so the prompt never fired for
  // exactly the audience it exists for. An authed non-member on a link
  // build is also 'visitor' but carries their real name — the callerName
  // guard keeps them unprompted.
  bool get needsOnboarding =>
      (role == 'guest' || role == 'visitor') &&
      (callerName == null || callerName == 'Guest');

  /// Whether the app's UI shows people's NAMES ($context.caller_name stamped
  /// onto records or rendered in copy). Rosters/signup sheets do this — their
  /// guests would all read as "Guest" unless we prompt. caller_id-only apps
  /// (anonymous one-per-person voting) stay anonymous and don't prompt.
  bool get referencesCallerName =>
      jsonEncode(_ast ?? const {}).contains(r'$context.caller_name');

  /// The gate for the guest name prompt: name-bearing UI.
  bool get identityMatters => referencesCallerName;

  /// The app's title (for onboarding framing like "Join <title>").
  String? get appTitle => _build?['title']?.toString();

  /// The claimed custom subdomain slug (null until one is claimed).
  String? get slug {
    final s = _build?['slug']?.toString();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  /// The full custom address (`https://<slug>.mimi.example`), or null.
  String? get slugUrl {
    final s = slug;
    return s == null ? null : Config.webOrigin.replace(host: '$s.${Config.webApexDomain}').origin;
  }

  /// ADDRESS-PLAN: the event's address as it is handed out – its custom
  /// address, else `mimi.example/<handle>/<event>`. From the build payload,
  /// which every `build_updated` refreshes (a rename moves it, a custom
  /// address replaces it); the join reply's copy is the fallback. Null only
  /// before the first payload.
  String? get eventAddress {
    final fromBuild = _build?['public_url']?.toString();
    if (fromBuild != null && fromBuild.isNotEmpty) return fromBuild;
    final fromJoin = publicUrl;
    return (fromJoin != null && fromJoin.isNotEmpty) ? fromJoin : null;
  }

  /// ONBOARDING — a guest names themselves (+ optional contact for reach),
  /// becoming a first-class member. On success the server returns their resolved
  /// role + name; we adopt them and re-route to their role's home screen. Returns
  /// the claim code (for cross-device re-attach) or null on failure.
  /// Whether the last setParticipant's rejoin code was emailed to the guest
  /// (they gave an email, so the code modal is redundant ceremony).
  bool lastRejoinCodeEmailed = false;

  /// Why the last [setParticipant] failed, when it did: `invalid_email`
  /// (format check — the server never verifies, but "sam" is not an email)
  /// or `save_failed`. null after a success.
  String? lastParticipantErrorCode;
  String? lastParticipantErrorMessage;

  /// This guest's claim code, once the server has given them one this
  /// session (set_participant). Null for accounts and for a guest who has
  /// not named themselves.
  String? claimCode;

  /// The roster's unified member id for THIS viewer as the server sees it
  /// (an account id, or the "guest:…" participant token). Lets a guest tell
  /// their own chat messages apart without an account id.
  String? get memberKey => (callerIdValue ?? callerId)?.toString();

  /// UX-AUDIT-7 M2 — somebody is already on this event with the address they
  /// just gave. Almost always it is them, on a second device or after a
  /// browser forgot; the server refuses to write a second guest silently and
  /// hands back who it already has. `{name, email_hint, invited}`, null
  /// otherwise. An address is not proof, so the only way to BE them is the
  /// email [requestRejoinByEmail] sends; [anyway] carries on as a new guest.
  Map<String, dynamic>? lastParticipantClaimable;

  Future<String?> setParticipant(
    String name, {
    String? email,
    String? phone,
    bool anyway = false,
  }) async {
    lastParticipantErrorCode = null;
    lastParticipantErrorMessage = null;
    lastParticipantClaimable = null;
    if (!_joined || _channel == null) return null;
    final push = _channel!.push('set_participant', {
      'name': name,
      if (email != null && email.isNotEmpty) 'email': email,
      if (phone != null && phone.isNotEmpty) 'phone': phone,
      if (anyway) 'anyway': true,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) {
        final err = _normalizeMap(reply.response);
        lastParticipantErrorCode = err['code']?.toString();
        lastParticipantErrorMessage = err['message']?.toString();
        if (lastParticipantErrorCode == 'claimable') {
          lastParticipantClaimable = {
            'name': err['name']?.toString() ?? 'Someone',
            'email_hint': err['email_hint']?.toString() ?? 'that address',
            'invited': err['invited'] == true,
          };
        }
        return null;
      }
      final r = _normalizeMap(reply.response);
      callerName = r['caller_name']?.toString() ?? name;
      callerSignatureFont =
          r['caller_signature_font']?.toString() ?? callerSignatureFont;
      // Same harvest as the join reply: a guest who identifies mid-session gets
      // their own caller_* facets (caller_email, for the form pre-seed) without
      // waiting for a rejoin.
      callerContextExtra.addAll({
        for (final e in r.entries)
          if (e.key.startsWith('caller_')) e.key: e.value,
      });
      role = r['role']?.toString() ?? role;
      // Rejoin-code delivery: when the guest left an email, the server mails
      // the claim code — the dialog then skips the screenshot-this modal.
      lastRejoinCodeEmailed = r['code_emailed'] == true;
      // UX-AUDIT M8: kept, so a guest who goes on to sign in brings their
      // answers with them (`ReturnTo`).
      final code = r['claim_code']?.toString();
      if (code != null && code.isNotEmpty) claimCode = code;
      // They now hold a real role — re-seed so role→home routing lands them on
      // their view instead of the guest landing.
      _localState.remove('__screen__');
      _seedInitialScreen();
      _recomputeDerived();
      notifyListeners();
      return r['claim_code']?.toString();
    } catch (e) {
      debugPrint('set_participant error: $e');
      return null;
    }
  }

  /// CLAIM — a guest re-attaches an identity created on ANOTHER device by
  /// presenting the claim code they were shown (or emailed) when they joined.
  /// On success we adopt the participant's name/role and re-route to their
  /// role's home screen, exactly like setParticipant. Returns null on success
  /// or a user-facing error message.
  Future<String?> claimParticipant(String code) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('claim_participant', {'code': code.trim()});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) {
        return r['message']?.toString() ?? "That code didn't match.";
      }
      callerName = r['caller_name']?.toString() ?? callerName;
      callerSignatureFont =
          r['caller_signature_font']?.toString() ?? callerSignatureFont;
      // Same harvest as the join reply: a guest who identifies mid-session gets
      // their own caller_* facets (caller_email, for the form pre-seed) without
      // waiting for a rejoin.
      callerContextExtra.addAll({
        for (final e in r.entries)
          if (e.key.startsWith('caller_')) e.key: e.value,
      });
      role = r['role']?.toString() ?? role;
      _localState.remove('__screen__');
      _seedInitialScreen();
      _recomputeDerived();
      notifyListeners();
      // F66 (Journey 60): the claim moved this person's booking, arrival and
      // seat onto this device, but everything a join hands a viewer – their
      // RSVP, the address it unlocks, their door receipt – was still the
      // stranger's until a reload: a paid pair read as unbooked and the
      // street stayed hidden. Join again, so the page is theirs at once.
      unawaited(_reopenAs(role, announce: false));
      return null;
    } catch (e) {
      debugPrint('claim_participant error: $e');
      return "Couldn't reach the server – try again.";
    }
  }

  /// UX-AUDIT-3 H1 — "I'm Ana": mail a fresh code to the address the
  /// invitation went to. Returns `(emailHint, error)`; exactly one is set.
  Future<(String?, String?)> requestRejoinCode() async {
    final code = inviteCode;
    if (!_joined || _channel == null || code == null || code.isEmpty) {
      return (null, 'Not connected.');
    }
    try {
      final reply = await _channel!
          .push('request_rejoin_code', {'code': code})
          .future
          .timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) {
        return (null, r['message']?.toString() ?? "Couldn't send a code – try again.");
      }
      return (r['email_hint']?.toString() ?? 'your inbox', null);
    } catch (e) {
      debugPrint('request_rejoin_code error: $e');
      return (null, "Couldn't reach the server – try again.");
    }
  }

  /// UX-AUDIT-7 M2 — "that's me, on my other device": mail the rejoin link to
  /// the address on record. The same act as [requestRejoinCode], reached by
  /// ADDRESS instead of by code, because a guest whose browser forgot them has
  /// no code to present. Returns `(emailHint, error)`; exactly one is set.
  ///
  /// The server answers the same way for an address it does not know, so a
  /// wrong guess here tells this device nothing either way.
  Future<(String?, String?)> requestRejoinByEmail(String email) async {
    if (!_joined || _channel == null || email.trim().isEmpty) {
      return (null, 'Not connected.');
    }
    try {
      final reply = await _channel!
          .push('request_rejoin_by_email', {'email': email.trim()})
          .future
          .timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) {
        return (null, r['message']?.toString() ?? "Couldn't send a link – try again.");
      }
      return (r['email_hint']?.toString() ?? 'your inbox', null);
    } catch (e) {
      debugPrint('request_rejoin_by_email error: $e');
      return (null, "Couldn't reach the server – try again.");
    }
  }

  /// The co-host's sign-in without typing the address (walk, Journey 14): the
  /// server emails the sign-in code to the invited address and hands back the
  /// attempt and the masked address. Null when this device holds no co-host
  /// invitation (the sign-in screen then asks for the address as usual).
  Future<({String attemptId, String hint})?> cohostSignIn() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('cohost_sign_in', {}).future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      final id = r['attempt_id']?.toString() ?? '';
      if (!reply.isOk || id.isEmpty) return null;
      return (attemptId: id, hint: r['email_hint']?.toString() ?? 'your inbox');
    } catch (e) {
      debugPrint('cohost_sign_in error: $e');
      return null;
    }
  }

  /// UX-AUDIT-3 H1 — "Not Ana?": hand the invitation this device just opened
  /// back to its invitee, and stay here as a guest of our own. Null on
  /// success, else a user-facing message.
  Future<String?> releaseInvite() async {
    if (!_joined || _channel == null) return 'Not connected.';
    try {
      final reply = await _channel!
          .push('release_invite', {})
          .future
          .timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) {
        return r['message']?.toString() ?? "Couldn't do that – try again.";
      }
      callerName = r['caller_name']?.toString() ?? callerName;
      callerContextExtra.addAll({
        for (final e in r.entries)
          if (e.key.startsWith('caller_')) e.key: e.value,
      });
      role = r['role']?.toString() ?? role;
      inviteNotice = null;
      _recomputeDerived();
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('release_invite error: $e');
      return "Couldn't reach the server – try again.";
    }
  }

  /// GAP-PLAN E2 — the add-to-calendar (.ics) link; null when the event has
  /// no calendar shape (ongoing, tbd, goal without a deadline).
  String? get icsUrl {
    final u = _build?['ics_url']?.toString();
    return (u == null || u.isEmpty) ? null : u;
  }

  /// The server samples a specific visual revision, only for its owner.
  bool get floorSample => _build?['floor_sample'] == true;
  String? get floorRevision {
    final revision = _build?['floor_revision'];
    return isOwner && _build?['floor_sample'] == true && revision is String && revision.isNotEmpty ? revision : null;
  }

  Future<bool> floorCapture(String imageUrl, [String? revision]) async {
    if (!_joined || _channel == null || (revision != null && floorRevision != revision)) return false;
    final reply = await _channel!.push('floor_capture', {
      'image_url': imageUrl, 'revision': ?revision,
    }).future.timeout(const Duration(seconds: 10));
    return reply.isOk;
  }

  /// GAP-PLAN D1 — batched funnel events over THIS channel, for guests who
  /// have no user channel. Fire-and-forget: the server whitelists the guest
  /// vocabulary and rate-limits; a dropped batch costs nothing.
  void trackEvents(List<Map<String, dynamic>> events) {
    if (!_joined || _channel == null || events.isEmpty) return;
    try {
      _channel!.push('track_events', {'events': events});
    } catch (e) {
      debugPrint('track_events push failed: $e');
    }
  }

  /// GAP-PLAN A4 — the first-person invite the share sheet sends with the
  /// link. Server-computed per time shape (ShareCopy) unless the owner wrote
  /// their own (`share_text_custom`). Null before join.
  String? get shareText {
    final t = _build?['share_text']?.toString().trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  bool get shareTextCustom => _build?['share_text_custom'] == true;

  /// Owner-only: set (or, with an empty string, reset to the platform
  /// default) the invite text. Returns `{ok, share_text, message}`.
  Future<Map<String, dynamic>> setShareText(String text) async {
    if (!_joined || _channel == null) {
      return {'ok': false, 'message': 'Not connected.'};
    }
    final push = _channel!.push('set_share_text', {'text': text});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (_build != null) {
          _build!['share_text'] = r['share_text'];
          _build!['share_text_custom'] = r['share_text_custom'] == true;
          notifyListeners();
        }
        return {'ok': true, 'share_text': r['share_text']};
      }
      return {
        'ok': false,
        'message': r['message']?.toString() ?? "Couldn't save that.",
      };
    } catch (e) {
      debugPrint('set_share_text error: $e');
      return {'ok': false, 'message': 'Something went wrong.'};
    }
  }

  /// Owner-only: claim, change or (with '') remove the event's custom address
  /// (`<slug>.mimi.example`). Returns `{ok: true, slug, url}` on success or
  /// `{ok: false, message}`.
  /// TEAMS-PLAN §2 – HOSTED BY: the team hosting this event (id, name), or
  /// null when it is its owner's. From the join, and after a move.
  Map<String, dynamic>? team;

  /// The owner puts the event on one of their teams, or ([teamId] null) takes
  /// it back as their own. Null on success, else the words to show.
  Future<String?> setEventTeam(int? teamId) async {
    if (!_joined || _channel == null) return "You're not connected – try again.";
    try {
      final reply = await _channel!.push('set_event_team', {'team_id': teamId}).future.timeout(const Duration(seconds: 12));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return r['message']?.toString() ?? "Couldn't change that.";
      team = r['team'] is Map ? _normalizeMap(r['team']) : null;
      if (_build != null) {
        _build!['team_id'] = team?['id'];
        final address = r['public_url']?.toString();
        if (address != null && address.isNotEmpty) {
          _build!['public_url'] = address;
          publicUrl = address;
        }
      }
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('set_event_team error: $e');
      return "Couldn't change that – try again.";
    }
  }

  /// WALKS-37-40-PLAN §5: the surprise as a host sees it – `{name, email}`,
  /// or null when the event is not one (or this is not a host).
  Future<Map<String, dynamic>?> surpriseGet() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('get_surprise', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      final s = _normalizeMap(reply.response)['surprise'];
      return s is Map ? _normalizeMap(s) : null;
    } catch (e) {
      debugPrint('get_surprise error: $e');
      return null;
    }
  }

  /// Set who the event is a surprise for (an empty [name] takes it off).
  /// Written at once. Returns `(problem, alreadyOn)` – the server's words
  /// when it refused, and whether that address is already on the event.
  Future<(String?, bool)> surpriseSet(String name, {String? email}) async {
    if (!_joined || _channel == null) return ("You're not connected – try again.", false);
    try {
      final reply = await _channel!
          .push('set_surprise', {'name': name, if (email != null && email.trim().isNotEmpty) 'email': email.trim()})
          .future
          .timeout(const Duration(seconds: 12));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return (r['message']?.toString() ?? "Couldn't save that.", false);
      if (_build != null) {
        final row = r['surprise'];
        _build!['surprise'] = row is Map ? {'name': row['name']} : null;
      }
      notifyListeners();
      return (null, r['already_on'] == true);
    } catch (e) {
      debugPrint('set_surprise error: $e');
      return ("Couldn't save that – try again.", false);
    }
  }

  Future<Map<String, dynamic>> setSlug(String slug, {String? door}) async {
    if (!_joined || _channel == null) {
      return {'ok': false, 'message': 'Not connected.'};
    }
    final push = _channel!.push('set_slug', {'slug': slug, if (door != null) 'door': door});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (reply.isOk) {
        // Reflect the new address locally so the People card updates live
        // (a removal comes back as a null slug).
        if (_build != null) {
          _build!['slug'] = r['slug'];
          final address = r['public_url']?.toString();
          if (address != null && address.isNotEmpty) {
            _build!['public_url'] = address;
          }
          notifyListeners();
        }
        return {'ok': true, 'slug': r['slug'], 'url': r['url']};
      }
      return {
        'ok': false,
        'message': r['message']?.toString() ?? 'That address is unavailable.',
      };
    } catch (e) {
      debugPrint('set_slug error: $e');
      return {'ok': false, 'message': 'Something went wrong.'};
    }
  }


  /// Flag a piece of user-generated content (e.g. an audio clip) for review.
  /// Returns true if the server accepted the report.
  Future<bool> reportContent(String kind, String url) async {
    if (!_joined || _channel == null) return false;
    final push = _channel!.push('report_content', {'kind': kind, 'url': url});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      return reply.isOk;
    } catch (e) {
      debugPrint('report_content error: $e');
      return false;
    }
  }

  // ── UX-AUDIT-6 ─────────────────────────────────────────────────────────────

  Future<(bool, Map<String, dynamic>, String?)> _ux6Push(String event, Map<String, dynamic> payload, String fail) async {
    if (!_joined || _channel == null) return (false, const <String, dynamic>{}, "You're not connected.");
    try {
      final reply = await _channel!.push(event, payload, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) return (true, body, null);
      return (false, body, (body['message'] ?? fail).toString());
    } catch (e) {
      debugPrint('$event error: $e');
      return (false, const <String, dynamic>{}, fail);
    }
  }

  /// M2 – "Ask to take this down": a photo, a guestbook entry or a review, for
  /// any reason. [collection] names an entry's list. Null on success (a photo
  /// is then gone for this person at once), else the words to show.
  Future<String?> reportItem(String kind, String id, {String? collection, String? reason}) async {
    final (ok, _, err) = await _ux6Push('report_item', {
      'kind': kind,
      'id': id,
      if (collection != null) 'collection': collection,
      if (reason != null) 'reason': reason,
    }, "Couldn't send that – try again.");
    return ok ? null : err;
  }

  /// M2 – the review screen's rows: desk-row shaped, each with its answers.
  Future<List<Map<String, dynamic>>?> reviewQueue() async {
    final (ok, body, _) = await _ux6Push('review_queue', {}, '');
    if (!ok) return null;
    final rows = body['rows'];
    final list = rows is List ? rows.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : <Map<String, dynamic>>[];
    reviewCount.value = list.length;
    return list;
  }

  /// M2 – a host's answer to a reported photo, entry or review.
  Future<String?> resolveItemReport(String target, String decision) async {
    final (ok, _, err) = await _ux6Push('resolve_item_report', {'target': target, 'decision': decision}, 'Could not save that.');
    return ok ? null : err;
  }

  /// M3 – "Paid back": the host's tick for somebody who paid and is owed it.
  Future<String?> rsvpPaidBack(String memberKey, {bool back = true}) async {
    final (ok, _, err) = await _ux6Push('rsvp_paid_back', {'member_key': memberKey, 'back': back}, 'Could not save that.');
    return ok ? null : err;
  }

  /// H1 – Invite's two sources for the owner: `{events: [{build_id, title,
  /// date, people: [{email, name, came, yes, waited}]}], followers: n}`.
  Future<Map<String, dynamic>?> pastGuests() async {
    final (ok, body, _) = await _ux6Push('past_guests', {}, '');
    return ok ? body : null;
  }

  /// H1 – invite people picked from the owner's other events. The same tally
  /// `inviteContacts` returns.
  Future<Map<String, dynamic>> invitePastGuests(List<String> emails) async {
    final (ok, body, err) = await _ux6Push('invite_past_guests', {'emails': emails}, "Couldn't send those.");
    if (!ok) throw Exception(err);
    return body;
  }

  /// H1 – invite everybody who follows the owner.
  Future<Map<String, dynamic>> inviteFollowers() async {
    final (ok, body, err) = await _ux6Push('invite_followers', {}, "Couldn't send those.");
    if (!ok) throw Exception(err);
    return body;
  }

  /// H1 – whether this viewer follows the event's host:
  /// `{available, following, host}`. Null when it couldn't be read.
  Future<Map<String, dynamic>?> hostFollowState() async {
    final (ok, body, _) = await _ux6Push('host_follow', {}, '');
    return ok ? body : null;
  }

  /// H1 – follow (or stop following) the event's host. Returns the new state,
  /// or throws the words to show.
  Future<Map<String, dynamic>> setHostFollow(bool on, {String door = 'event'}) async {
    final (ok, body, err) = await _ux6Push('set_host_follow', {'on': on, 'door': door}, "Couldn't do that – try again.");
    if (!ok) throw Exception(err);
    return body;
  }

  /// M5 – a pass to open this event as a guest does (`as`: 'new' or 'going'),
  /// with the event's share token and why a guest's copy differs.
  Future<Map<String, dynamic>?> guestPreview({String as = 'new'}) async {
    final (ok, body, _) = await _ux6Push('guest_preview', {'as': as}, '');
    return ok ? body : null;
  }

  /// M5 – why a guest's copy differs from the host's (empty: it doesn't, and
  /// the phase tabs offer no "As a guest").
  List<String> get guestViewDifferences {
    final g = build?['guest_view'];
    return g is List ? g.map((e) => '$e').toList() : const [];
  }

  /// The reasons a chat message can be reported for, in the server's closed
  /// vocabulary (Autogenesis.Moderation.reasons/0) with the words shown.
  static const List<(String, String)> messageReportReasons = [
    ('spam', 'Spam'),
    ('harassment', 'Harassment or bullying'),
    ('inappropriate', 'Inappropriate'),
    ('other', 'Something else'),
  ];

  /// Delete a chat message: your own, or any as a host. Returns null on
  /// success, an error sentence otherwise. The line leaves the list at once;
  /// the server's `message_deleted` push does the same for everyone else.
  Future<String?> deleteMessage(int id) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('delete_message', {'id': id});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      // Already gone is what was asked for.
      if (reply.isOk || body['code'] == 'not_found') {
        _dropChatMessage(id);
        return null;
      }
      return (body['message'] ?? "Couldn't delete that.").toString();
    } catch (e) {
      debugPrint('delete_message error: $e');
      return "Couldn't delete that.";
    }
  }

  /// Report somebody else's chat message, with an optional reason from
  /// [messageReportReasons]. Returns null on success (the message is then
  /// hidden for this person), an error sentence otherwise.
  Future<String?> reportMessage(int id, {String? reason}) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('report_message', {
      'id': id,
      if (reason != null) 'reason': reason,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        _dropChatMessage(id);
        return null;
      }
      final body = _normalizeMap(reply.response);
      return (body['message'] ?? "Couldn't send that.").toString();
    } catch (e) {
      debugPrint('report_message error: $e');
      return "Couldn't send that.";
    }
  }

  /// The hosts' desk row for a reported message: 'remove' or 'keep'.
  Future<String?> resolveReport(int messageId, String decision) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('resolve_report', {'id': messageId, 'decision': decision});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        if (decision == 'remove') _dropChatMessage(messageId);
        return null;
      }
      final body = _normalizeMap(reply.response);
      return (body['message'] ?? 'Could not save that.').toString();
    } catch (e) {
      debugPrint('resolve_report error: $e');
      return 'Could not save that.';
    }
  }

  /// SCREENING: a host's call on something Mimi checked — a desk row's answer
  /// ('show' / 'hide' for a photo, 'remove' / 'keep' / 'hold' for a message),
  /// or the Undo on a call she made herself. Null on success.
  Future<String?> screenDecide(int screeningId, String decision) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('screen_decide', {'id': screeningId, 'decision': decision});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return (body['message'] ?? 'Could not save that.').toString();
    } catch (e) {
      debugPrint('screen_decide error: $e');
      return 'Could not save that.';
    }
  }

  /// ASKING TO JOIN: a host's answer from the desk's row – let them in, or
  /// not this time. Settles the request for every host. Null on success.
  Future<String?> joinRequestAnswer(int requesterId, bool approve) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('join_request_answer', {'requester_id': requesterId, 'approve': approve});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return (body['message'] ?? 'Could not save that.').toString();
    } catch (e) {
      debugPrint('join_request_answer error: $e');
      return 'Could not save that.';
    }
  }

  /// MODERATION: the host's own rules for this event ('' clears them).
  /// Null on success.
  Future<String?> setScreenRules(String text) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('set_screen_rules', {'text': text});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return (body['message'] ?? "Couldn't save your rules.").toString();
    } catch (e) {
      debugPrint('set_screen_rules error: $e');
      return "Couldn't save your rules.";
    }
  }

  /// BLUR (owner, Sep 27 2026): may Mimi blur the part of a guest's picture
  /// that breaks a rule instead of keeping it out? Any host. Null on success.
  Future<String?> setScreenBlur(bool on) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('set_screen_blur', {'on': on});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return (body['message'] ?? "Couldn't save that.").toString();
    } catch (e) {
      debugPrint('set_screen_blur error: $e');
      return "Couldn't save that.";
    }
  }

  /// Correct your own chat message. Returns null on success, an error
  /// sentence otherwise. Nothing is sent again; every open chat shows the new
  /// words with "edited" through `message_edited`.
  Future<String?> editMessage(int id, String body) async {
    if (!_joined || _channel == null) return 'Not connected.';
    final push = _channel!.push('edit_message', {'id': id, 'body': body});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (reply.isOk) {
        final message = r['message'];
        if (message is Map) _replaceChatMessage(_normalizeMap(message));
        return null;
      }
      return (r['message'] ?? "Couldn't save that.").toString();
    } catch (e) {
      debugPrint('edit_message error: $e');
      return "Couldn't save that.";
    }
  }

  // ── THE CO-HOSTS CHAT (owner, Sep 25 2026) ─────────────────────────────
  //
  // The hosting team's own room beside the group chat, there once the team is
  // at least two people, the owner included. The server says whether it is
  // there FOR THIS VIEWER (`host_chat` at join, `host_chat_state` whenever the
  // team changes) and nothing about it ever reaches a guest.

  /// `{open, unread, team}` for a member of the hosting team, else null.
  Map<String, dynamic>? hostChat;

  /// Is there a co-hosts room for this viewer?
  bool get hostChatOpen => hostChat?['open'] == true;

  /// Messages from the rest of the team this viewer has not read.
  int get hostChatUnread => (hostChat?['unread'] as num?)?.toInt() ?? 0;

  /// The room, oldest first; null until it has been loaded once.
  List<Map<String, dynamic>>? hostChatMessages;

  /// The room is on screen: what arrives now is read as it lands.
  bool hostChatViewing = false;

  void _onHostChat(String event, Map<String, dynamic> p) {
    switch (event) {
      case 'host_chat_state':
        final s = p['summary'];
        hostChat = s is Map ? _normalizeMap(s) : null;
        if (hostChat == null) hostChatMessages = null;
      case 'host_chat_message':
        final list = hostChatMessages;
        final id = p['id'];
        // The sender hears it twice – the reply and the room's own push.
        if (list != null && !list.any((m) => m['id'] == id)) list.add(p);
        final mine = p['user_id'] != null && '${p['user_id']}' == memberKey;
        if (!mine && hostChat != null) {
          if (hostChatViewing) {
            unawaited(markHostChatRead());
          } else {
            hostChat = {...hostChat!, 'unread': hostChatUnread + 1};
          }
        }
      case 'host_chat_edited':
        final list = hostChatMessages;
        if (list != null) {
          final i = list.indexWhere((m) => m['id'] == p['id']);
          if (i >= 0) list[i] = p;
        }
      case 'host_chat_deleted':
        hostChatMessages?.removeWhere((m) => m['id'] == p['id']);
      // The chat's scheduled messages changed – one set, moved, edited,
      // stopped, deleted, or gone out (host sockets only).
      case 'scheduled_chat':
        scheduledChat = _scheduledFrom(p['scheduled']);
      // LLM-CALLS-PLAN D: Mimi finished writing this event's messages (or
      // gave up). The desk stops waiting and reads them again.
      case 'words_voiced':
        wordsVoiced++;
        final d = desk;
        if (d != null) desk = {...d, 'writing_words': false};
        hostDesk().ignore();
    }
    notifyListeners();
  }

  // ── THE CHAT'S SCHEDULED MESSAGES (owner, Sep 25 2026) ─────────────────
  //
  // A host writes in the chat and picks when it goes – instead of the desk's
  // separate one-way composer. Until it goes it is the hosts' alone: drawn
  // inline at the foot of their chat, in Coming up and in the preview. The
  // controls are Coming up's (`mimiIntent` on its key "send:<id>").

  /// What the hosts have set to post in the chat later, soonest first:
  /// `{id, key, body, at, state (planned | stopped), sender_id, sender_name}`.
  /// Empty for a guest, always.
  List<Map<String, dynamic>> scheduledChat = const [];

  List<Map<String, dynamic>> _scheduledFrom(Object? raw) => [
        if (raw is List)
          for (final m in raw)
            if (m is Map) _normalizeMap(m),
      ];

  /// Read the chat's scheduled messages (hosts; a guest gets none).
  Future<void> loadScheduledChat() async {
    if (!_joined || _channel == null || !isHost) return;
    try {
      final reply = await _channel!.push('scheduled_chat', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return;
      scheduledChat = _scheduledFrom(_normalizeMap(reply.response)['scheduled']);
      notifyListeners();
    } catch (e) {
      debugPrint('scheduled_chat error: $e');
    }
  }

  /// Schedule a message in the chat for [at]. Null on success, else a
  /// sentence to show. The list redraws from the server's own push.
  Future<String?> scheduleChatMessage(String message, DateTime at) async {
    if (!_joined || _channel == null) return 'Not connected.';
    try {
      final reply = await _channel!
          .push('schedule_message', {
            'message': message,
            'anchor': 'at',
            'at': at.toUtc().toIso8601String(),
            'channel': 'chat',
            'door': 'chat',
          })
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't schedule that – try again.";
      await loadScheduledChat();
      return null;
    } catch (e) {
      debugPrint('schedule_message (chat) error: $e');
      return "Couldn't reach the server – try again.";
    }
  }

  /// Load the room. Null on success, else a sentence to show.
  Future<String?> loadHostChat() async {
    if (!_joined || _channel == null) return 'Not connected.';
    try {
      final reply = await _channel!.push('host_chat_list', {}).future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return (r['message'] ?? "Couldn't load the co-hosts chat.").toString();
      final msgs = r['messages'];
      hostChatMessages = [
        if (msgs is List)
          for (final m in msgs)
            if (m is Map) _normalizeMap(m),
      ];
      final s = r['summary'];
      if (s is Map) hostChat = _normalizeMap(s);
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('host_chat_list error: $e');
      return "Couldn't load the co-hosts chat.";
    }
  }

  /// Post to the room. Null on success, else a sentence to show.
  Future<String?> sendHostChat(String body) async {
    final text = body.trim();
    if (text.isEmpty) return null;
    if (!_joined || _channel == null) return 'Not connected.';
    try {
      final reply = await _channel!.push('host_chat_send', {'body': text}).future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return (r['message'] ?? "Couldn't send that.").toString();
      final m = r['message'];
      if (m is Map) _onHostChat('host_chat_message', _normalizeMap(m));
      return null;
    } catch (e) {
      debugPrint('host_chat_send error: $e');
      return "Couldn't send that.";
    }
  }

  /// Correct your own message in the room. Null on success.
  Future<String?> editHostChat(int id, String body) async {
    if (!_joined || _channel == null) return 'Not connected.';
    try {
      final reply = await _channel!.push('host_chat_edit', {'id': id, 'body': body}).future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return (r['message'] ?? "Couldn't save that.").toString();
      final m = r['message'];
      if (m is Map) _onHostChat('host_chat_edited', _normalizeMap(m));
      return null;
    } catch (e) {
      debugPrint('host_chat_edit error: $e');
      return "Couldn't save that.";
    }
  }

  /// Take back your own message in the room. Null on success.
  Future<String?> deleteHostChat(int id) async {
    if (!_joined || _channel == null) return 'Not connected.';
    try {
      final reply = await _channel!.push('host_chat_delete', {'id': id}).future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return (r['message'] ?? "Couldn't remove that.").toString();
      _onHostChat('host_chat_deleted', {'id': id});
      return null;
    } catch (e) {
      debugPrint('host_chat_delete error: $e');
      return "Couldn't remove that.";
    }
  }

  /// Seeing the room is reading it – on every device this host has.
  Future<void> markHostChatRead() async {
    if (hostChat != null && hostChatUnread > 0) {
      hostChat = {...hostChat!, 'unread': 0};
      notifyListeners();
    }
    if (!_joined || _channel == null) return;
    try {
      await _channel!.push('host_chat_read', {}).future.timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('host_chat_read error: $e');
    }
  }

  // Replace a chat message in place (an edit), never append: a message this
  // person reported, or one not loaded, stays out.
  void _replaceChatMessage(Map<String, dynamic> payload) {
    final id = payload['id'];
    final idx = _chatMessages.indexWhere((m) => m['id'] == id);
    if (idx == -1) return;
    _chatMessages[idx] = payload;
    notifyListeners();
  }

  void _dropChatMessage(dynamic id) {
    final before = _chatMessages.length;
    _chatMessages.removeWhere((m) => m['id'] == id);
    if (_chatMessages.length != before) notifyListeners();
  }

  /// Live broadcast handler: a message left the chat (deleted, or reported by
  /// this person). No placeholder — the line simply goes.
  void _onMessageDeleted(dynamic message) {
    try {
      final payload = _normalizeMap(message.payload);
      final id = payload['id'];
      if (id != null) _dropChatMessage(id is num ? id.toInt() : id);
    } catch (e) {
      debugPrint('_onMessageDeleted error: $e');
    }
  }

  /// Live broadcast handler: a new message arrived (from anyone). Append if we
  /// don't already have it (id-deduped), then notify.
  void _onNewMessage(dynamic message) {
    try {
      final payload = _normalizeMap(message.payload);
      final id = payload['id'];
      if (id != null && _chatMessages.any((m) => m['id'] == id)) return;
      _chatMessages.add(payload);
      notifyListeners();
    } catch (e) {
      debugPrint('_onNewMessage error: $e');
    }
  }

  Future<void> inviteFriend(int friendUserId) async {
    if (!_joined) {
      debugPrint('BuildChannel($buildId): cannot invite friend, not joined');
      return;
    }
    final push = _channel!.push('invite_friend', {
      'friend_user_id': friendUserId,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) {
        final r = _normalizeMap(reply.response);
        throw Exception(r['message'] ?? 'Failed to send invite');
      }
    } catch (e) {
      throw Exception(
        'Error sending invite: ${e.toString().replaceAll('Exception: ', '')}',
      );
    }
  }
  // ====================================================================
  // RECONNECTION
  // ====================================================================

  bool _disposed = false;

  void _onSocketChange() {
    if (_disposed) return; // dead instance, ignore
    debugPrint(
      'BuildChannel($buildId): _onSocketChange fired – '
      'connected=${_socketClient.isConnected} '
      'epoch=${_socketClient.connectionEpoch} '
      'joinedEpoch=$_joinedEpoch '
      'isReconnecting=$isReconnecting',
    );

    if (_socketClient.isConnected &&
        _socketClient.connectionEpoch > _joinedEpoch &&
        _joinedEpoch != -1 &&
        !_rejoining) {
      debugPrint('BuildChannel($buildId): socket reconnected, re-joining');
      _rejoin();
    } else {
      notifyListeners();
    }
  }

  Future<void> _rejoin() async {
    // Library auto-rejoins the channel; we only reload the build's full state.
    _rejoining = true;
    notifyListeners();

    await Future.delayed(const Duration(milliseconds: 500));

    try {
      _joinedEpoch = _socketClient.connectionEpoch;

      // Re-request the full state. The channel is already rejoined by the
      // library, so a normal push works. If your build channel doesn't have a
      // "get_state" handler, use the join-reply path instead (see note below).
      final push = _channel!.push('get_state', {});
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        _applyFullState(_normalizeMap(reply.response));
        await _afterRejoinRefresh();
      }
      debugPrint('BuildChannel($buildId): state refreshed after reconnect');
    } catch (e) {
      debugPrint('BuildChannel($buildId): post-reconnect refresh failed: $e');
      _error = 'Reconnection refresh failed: $e';
    } finally {
      _rejoining = false;
      notifyListeners();
    }
  }

  /// What a reconnect owes the screen after the state is pulled again. The
  /// server's edit-session flag is per socket and off at every join – the
  /// library's automatic rejoin included – so a screen still in Make it yours
  /// asks for the session again, as the first join does. Without it (walk,
  /// Journey 33) a blip mid-edit put the live event back on screen (the
  /// staged name and date gone from the page and the panel) and the next
  /// setting the host touched went straight to guests instead of waiting for
  /// Save.
  Future<void> _afterRejoinRefresh() async {
    _runPendingDraftOnMount();
    if (_editSession) await draftStart();
  }

  @visibleForTesting
  Future<void> afterRejoinRefreshForTest() => _afterRejoinRefresh();

  @visibleForTesting
  set editSessionForTest(bool on) => _editSession = on;

  /// FULL STATE RE-PULL — the tab-switch equivalent, on demand. Re-fetches
  /// and re-applies build + ast + state + versions through the same
  /// _applyFullState path a rejoin uses, so no widget-layer gate can be left
  /// holding a stale tree. Called by the host screen when a generation /
  /// evolve for this build completes (the push-based hot swap remains the
  /// fast path; this is the guarantee behind it).
  Future<void> refreshFullState() async {
    if (_channel == null) return;
    try {
      final reply = await _channel!
          .push('get_state', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        _applyFullState(_normalizeMap(reply.response));
        _recomputeDerived();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('BuildChannel($buildId): refreshFullState failed: $e');
    }
  }

  // =====================================================================
  // VERSION CONTROL (UNDO / REDO)
  // =====================================================================

  bool get canUndo => _latestIndex > 0;

  bool get canRedo => _latestIndex < _versions.length - 1;

  void undo() {
    if (canUndo && _channel != null) {
      _channel!.push('select_version', {'index': _latestIndex - 1});
    }
  }

  void redo() {
    if (canRedo && _channel != null) {
      _channel!.push('select_version', {'index': _latestIndex + 1});
    }
  }

  /// MANAGER-PLAN §3: undo a manager add — roll the page to the version
  /// before it (owner only server-side). Returns null or an error line.
  ///
  /// Named apart from `selectVersion` below on purpose: both push
  /// select_version, but this one is awaited for its error and that one is
  /// the Edit-history jump. They collided under one name and the frontend
  /// had never been compiled since.
  Future<String?> undoToVersion(int index) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('select_version', {'index': index}, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return body['message']?.toString() ?? "Couldn't undo that.";
    } catch (e) {
      debugPrint('select_version error: $e');
      return "Couldn't undo that.";
    }
  }

  /// Jump to a specific version index (Edit history "Go here"). Shares the
  /// select_version path with undo/redo.
  void selectVersion(int index) {
    if (_channel != null && index >= 0 && index < _versions.length) {
      _channel!.push('select_version', {'index': index});
      // During a draft session the server stages the pick into the draft
      // (owner-only view) instead of rewriting the live app.
      if (_draftActive) {
        _draftHasChanges = true;
        notifyListeners();
      }
    }
  }

  // =====================================================================
  // DRAFT SESSION (Edit Mode publish gate)
  // =====================================================================

  /// Open an edit session: changes from here on are staged server-side and
  /// visible only to the owner until published.
  Future<void> draftStart() async {
    if (!_joined || _channel == null) return;
    try {
      final reply = await _channel!
          .push('draft_start', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        _editSession = true;
        _draftActive = true;
        _draftHasChanges = body['has_changes'] == true;
        _draftCanUndo = body['can_undo'] == true;
        _draftCanRedo = body['can_redo'] == true;
        // UX-AUDIT-11 H1: outside edit mode the page is the live event, so a
        // draft already waiting (Mimi's idea, a card tapped on the desk)
        // arrives here, with its state and staged artwork.
        if (body['ast'] is Map) {
          _ast = _normalizeMap(body['ast']);
          if (body['state'] is Map) _state = _normalizeMap(body['state']);
          _seedInitialScreen();
          _recomputeDerived();
        }
        if (body['build'] is Map) _build = _normalizeMap(body['build']);
        final draft = body['draft'];
        if (draft is Map) {
          _draftFactLines = _factLines(draft['fact_lines']);
          final waiting = draft['waiting'];
          _draftWaitingCount = waiting is List ? waiting.length : 0;
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('draft_start error: $e');
    }
  }

  /// SESSION undo/redo: step the staged draft back/forward one mutation
  /// (evolve, quick node op, inline edit, history pick). The fast recovery
  /// path behind confirmation-free delete. Applies the returned view
  /// (AST + overlaid state) and the new stack availability.
  Future<bool> draftUndo() => _draftTimeTravel('draft_undo');
  Future<bool> draftRedo() => _draftTimeTravel('draft_redo');

  Future<bool> _draftTimeTravel(String event) async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push(event, {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return false;
      _applyTimeTravelBody(_normalizeMap(reply.response));
      return true;
    } catch (e) {
      debugPrint('$event error: $e');
      return false;
    }
  }

  // A step back or forward, as the server's reply leaves the draft – undo,
  // redo, and an ask's own Undo (`askUndo`).
  void _applyTimeTravelBody(Map<String, dynamic> body) {
    {
      if (body['ast'] is Map) _ast = _normalizeMap(body['ast']);
      if (body['state'] is Map) _state = _normalizeMap(body['state']);
      _draftActive = true;
      _draftHasChanges = body['has_changes'] == true;
      _draftCanUndo = body['can_undo'] == true;
      _draftCanRedo = body['can_redo'] == true;
      if (body.containsKey('fact_lines')) {
        _draftFactLines = _factLines(body['fact_lines']);
      }
      // A step may stage or un-stage artwork (WALK-LOG journey 7).
      if (body['build'] is Map) _build = _normalizeMap(body['build']);
      // The build is the saved event's; the background is the draft's
      // (COVER-PLAN §2), so the step shows on the page.
      _applyDraftGround(body);
      _seedInitialScreen();
      _recomputeDerived();
      notifyListeners();
    }
  }

  /// Publish the staged draft to everyone. Inline-edit-only drafts land
  /// instantly (the reply carries the new shared state); drafts with an AST
  /// go through the evolve pipeline — the finished app arrives over the
  /// channel as build_updated. Returns 'published' (done), 'publishing'
  /// (async — caller shows the standard updating timer), or 'failed'.
  ///
  /// [resume] = publish-and-keep-editing (the edit bar's Publish button):
  /// the server restarts a fresh empty draft session so continuing edits
  /// keep staging instead of landing live.
  ///
  /// TIME-SHAPE-PLAN §1: staged fact changes are written first. What was
  /// written lands in [publishedFactLines] and the announce/plan offers land
  /// on this service as a Settings save leaves them; a fact that could not be
  /// written is in [publishFactError] and stays in the draft.
  /// [confirmRetract] is the host's yes to dropping answered votes.
  Future<String> publishDraft({bool resume = false, bool confirmRetract = false}) async {
    if (!_joined || _channel == null) return 'failed';
    try {
      final reply = await _channel!
          .push('publish_draft', {
            'resume': resume,
            if (confirmRetract) 'confirm_retract': true,
          }, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      // ONE-PANEL-PLAN §4: the settings Save wrote are listed with the facts.
      _publishedFactLines = [..._factLines(body['fact_lines']), ..._factLines(body['settings_lines'])];
      _publishFactError = body['fact_error'] is Map ? _normalizeMap(body['fact_error']) : null;
      _publishSettingsError = body['settings_error'] is Map ? _normalizeMap(body['settings_error']) : null;
      _publishedLinkParticipants =
          body['link_participants'] is num ? (body['link_participants'] as num).toInt() : 0;
      _readAnnounce(body);
      _readPlanMove(body);
      if (!reply.isOk) return 'failed';
      if (body['state'] is Map) {
        _state = _normalizeMap(body['state']);
        _recomputeDerived();
      }
      // The staged artwork was written by this Save (WALK-LOG journey 7).
      if (body['build'] is Map) _build = _normalizeMap(body['build']);
      // A setting Save could not write stays waiting, like a held fact.
      final held = body['facts_held'] == true || _publishSettingsError != null;
      _editSession = resume;
      _draftActive = resume || held;
      _draftHasChanges = held;
      if (!held) _draftFactLines = const [];
      // Published changes leave the session's undo scope — reverting them is
      // version history's job now.
      _draftCanUndo = false;
      _draftCanRedo = false;
      notifyListeners();
      return body['status'] == 'publishing' ? 'publishing' : 'published';
    } catch (e) {
      debugPrint('publish_draft error: $e');
      return 'failed';
    }
  }

  /// Quick node op (Edit Mode): delete a block or move it among its siblings.
  /// Path-addressed against the draft AST; the server verifies the node's
  /// type before mutating and replies with the new (staged) AST, which we
  /// hot-swap locally. Viewers see nothing until publish.
  Future<bool> draftNodeOp(
    String op,
    List<Object> path,
    String type, [
    Map<String, dynamic>? props,
  ]) async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('draft_node_op', {
            'op': op,
            'path': path,
            'type': type,
            if (props != null) 'props': props,
          })
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) {
        // The server's own words when it says why (a block that stays on
        // Plans, a move that would strand its data, the last RSVP) – the
        // generic line only when it gives none.
        final why = _normalizeMap(reply.response)['message'];
        _pendingEffects.add({
          'type': 'toast',
          'message': why is String && why.isNotEmpty ? why : 'That section changed – try again.',
          'variant': 'warning',
        });
        notifyListeners();
        return false;
      }
      final body = _normalizeMap(reply.response);
      _adoptNodeEdit(body);
      if (op == 'delete') {
        _pendingEffects.add({
          'type': 'toast',
          'message': 'Removed – save to make it permanent.',
          'variant': 'info',
        });
      }
      // A block sent to the other page lands at its end, out of sight.
      if (op == 'to_page') {
        final where = props?['page'] == 'after' ? 'Memories' : 'Plans';
        _pendingEffects.add({
          'type': 'toast',
          'message': props?['copy'] == true
              ? 'Copied to the end of $where – save to make it permanent.'
              : 'Moved to the end of $where – save to make it permanent.',
          'variant': 'info',
        });
      }
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('draft_node_op error: $e');
      return false;
    }
  }

  void _adoptNodeEdit(Map<String, dynamic> body) {
    if (body['ast'] is Map) {
      _ast = _normalizeMap(body['ast']);
      _adoptTreeSeeds();
      _seedInitialScreen();
      _recomputeDerived();
    }
    _draftActive = true;
    _draftHasChanges = true;
    _draftTouchedAt = DateTime.now();
    // A fresh mutation always means undo-yes / redo-no.
    _draftCanUndo = true;
    _draftCanRedo = false;
  }

  Future<Map<String, dynamic>> _savedSectionRequest(String event, Map<String, dynamic> params) async {
    if (!_joined || _channel == null) throw Exception("Mimi isn't connected right now.");
    final reply = await _channel!.push(event, params).future.timeout(const Duration(seconds: 12));
    final body = _normalizeMap(reply.response);
    if (!reply.isOk) throw Exception(body['message'] ?? 'This section could not be used here.');
    return body;
  }

  Future<List<Map<String, dynamic>>> listSavedSections() async {
    final body = await _savedSectionRequest('list_saved_sections', {});
    return [for (final row in body['sections'] as List) _normalizeMap(row)];
  }

  Future<void> saveSection(String nid, List<Object> path, String name) async {
    await _savedSectionRequest('save_section', {'nid': nid, 'path': path, 'name': name});
  }

  Future<void> installSavedSection(Object id, List<Object> path, String afterNid,
      Map<String, dynamic> settings, bool delivery) async {
    final body = await _savedSectionRequest('install_saved_section', {
      'id': id, 'path': path, if (afterNid.isNotEmpty) 'after_nid': afterNid,
      'settings': settings, 'enable_delivery': delivery,
    });
    _adoptNodeEdit(body);
    notifyListeners();
  }

  /// Stage a full or partial APP THEME into the draft (Edit Mode restyle —
  /// owner-only). The server sanitizes tokens/hexes and merges over the
  /// current draft theme; the swapped AST previews live, and publish/discard
  /// decides its fate with everything else.
  Future<bool> draftTheme(Map<String, dynamic> theme) async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('draft_theme', {'theme': theme})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return false;
      final body = _normalizeMap(reply.response);
      if (body['ast'] is Map) {
        _ast = _normalizeMap(body['ast']);
        _seedInitialScreen();
        _recomputeDerived();
      }
      _applyDraftGround(body);
      // Only edit mode and the Make it yours dock stage a theme – both are
      // the edit session (the server set its flag on this socket too).
      _editSession = true;
      _draftActive = true;
      _draftHasChanges = true;
      _draftCanUndo = true;
      _draftCanRedo = false;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('draft_theme error: $e');
      return false;
    }
  }

  /// COVER-PLAN §2 – THE PAGE BACKGROUND AS THE DRAFT HAS IT, from a draft
  /// reply (a theme tap, a saved look, an undo or redo), so a staged
  /// background shows on the page before Save. Save and Discard both hand
  /// back the event, so this never outlives the draft.
  void _applyDraftGround(Map<String, dynamic> body) {
    if (!body.containsKey('ground') || _build == null) return;
    _build = {..._build!, 'ground': body['ground'] is Map ? _normalizeMap(body['ground']) : null};
  }

  /// COVER-PLAN §2 – a Background slider being dragged. The page shows the
  /// value at once; it is staged (`draftTheme`) when the host lets go, so a
  /// drag is not a hundred draft writes.
  void previewGround(Map<String, dynamic> levels) {
    final g = _build?['ground'];
    if (g is! Map) return;
    _build = {..._build!, 'ground': {...g, ...levels}};
    notifyListeners();
  }

  String? _toneRead;

  /// COVER-PLAN §3 – LIGHT OR DARK, BY THE PICTURE. A host's app that has the
  /// cover reads how light it is, once per picture, and stores it with the
  /// cover (`report_cover_tone`), so the event can default to a light or a
  /// dark page for everyone without any guest's device working it out. The
  /// read resolves the same picture the page draws, so it is that download
  /// rather than a second one. A no-op for a guest, with no photo on top, or
  /// once this cover's tone is known.
  void readCoverToneIfNeeded() {
    final b = _build;
    if (b == null || !isHost || !_joined || _channel == null) return;
    final art = b['artwork'];
    if (art is! Map) return;
    final url = art['cover_image'];
    if (url is! String || url.isEmpty || art['cover_tone'] != null) return;
    if (_toneRead == url) return;
    _toneRead = url;
    readLightness(NetworkImage(url)).then((lightness) async {
      final tone = toneOf(lightness);
      if (tone == null || _channel == null) return;
      try {
        final reply = await _channel!
            .push('report_cover_tone', {'url': url, 'tone': tone})
            .future
            .timeout(const Duration(seconds: 10));
        if (!reply.isOk) return;
        final now = _build?['artwork'];
        if (now is Map && now['cover_image'] == url) {
          _build = {..._build!, 'artwork': {...now, 'cover_tone': tone}};
          notifyListeners();
        }
      } catch (_) {
        // A tone not stored is read again next time a host opens the event.
        _toneRead = null;
      }
    });
  }

  /// Strip every per-node custom color (accent/accent2) from the draft —
  /// the one-tap "back to the theme" reset in the App theme sheet.
  Future<bool> draftClearStyles() async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('draft_clear_styles', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return false;
      final body = _normalizeMap(reply.response);
      if (body['ast'] is Map) {
        _ast = _normalizeMap(body['ast']);
        _seedInitialScreen();
        _recomputeDerived();
      }
      _draftActive = true;
      _draftHasChanges = true;
      _draftCanUndo = true;
      _draftCanRedo = false;
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('draft_clear_styles error: $e');
      return false;
    }
  }

  List<Map<String, dynamic>>? _vibesCache;

  /// The "Looks" strip order for THIS event (current look first) and the
  /// preset the current theme is nearest to — filled by listVibes().
  List<String> vibesSuggested = const [];
  String? vibeCurrent;

  /// The platform's vibe presets (id + the full 8-token theme each expands
  /// to), served from the backend registry so the picker can never drift
  /// from the generator's menu. Cached per session.
  Future<List<Map<String, dynamic>>> listVibes() async {
    final cached = _vibesCache;
    if (cached != null) return cached;
    if (!_joined || _channel == null) return const [];
    try {
      final reply = await _channel!
          .push('list_vibes', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return const [];
      final body = _normalizeMap(reply.response);
      final list = [
        for (final v in (body['vibes'] as List? ?? const []))
          if (v is Map) _normalizeMap(v),
      ];
      _vibesCache = list;
      vibesSuggested = [for (final id in (body['suggested'] as List? ?? const [])) '$id'];
      vibeCurrent = body['current']?.toString();
      return list;
    } catch (e) {
      debugPrint('list_vibes error: $e');
      return const [];
    }
  }

  /// SAVED LOOKS: put one of the owner's saved looks on this event. Owner
  /// only. With an edit-mode draft open the server stages it into the draft
  /// (`staged: true`, and the draft broadcast repaints); otherwise it goes
  /// live and the page repaints through the usual broadcast. [door] is
  /// "make_it_yours", "edit_mode" or "ask_mimi".
  Future<({Map<String, dynamic>? theme, bool staged, bool waiting, String? error})> applyLook(
    int lookId, {
    required String door,
  }) async {
    if (!_joined || _channel == null) {
      return (theme: null, staged: false, waiting: false, error: "You're not connected – try again.");
    }
    try {
      final reply = await _channel!
          .push('apply_look', {'look_id': lookId, 'door': door})
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (!reply.isOk) {
        return (
          theme: null,
          staged: false,
          waiting: false,
          error: body['message']?.toString() ?? "Couldn't put that look on.",
        );
      }
      final staged = body['staged'] == true;
      // UX-AUDIT-11: staged from outside the edit session (a card on the
      // desk), it waits in the draft and the page on screen stays live.
      final waiting = body['waiting'] == true;
      if (staged) {
        if (!waiting) {
          _editSession = true;
          _applyDraftGround(body);
        }
        _draftActive = true;
        _draftHasChanges = true;
        _draftCanUndo = true;
        _draftCanRedo = false;
        notifyListeners();
      }
      return (
        theme: body['theme'] is Map ? _normalizeMap(body['theme']) : null,
        staged: staged,
        waiting: waiting,
        error: null,
      );
    } catch (e) {
      debugPrint('apply_look error: $e');
      return (theme: null, staged: false, waiting: false, error: "Couldn't put that look on – try again.");
    }
  }

  /// Throw the staged draft away and repaint the published view (same
  /// full-state refresh path as a reconnect).
  Future<bool> discardDraft() async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('discard_draft', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return false;
      _editSession = false;
      _draftActive = false;
      _draftHasChanges = false;
      _draftCanUndo = false;
      _draftCanRedo = false;
      _draftFactLines = const [];
      // The saved event, so staged artwork leaves with the draft.
      final discarded = _normalizeMap(reply.response);
      if (discarded['build'] is Map) _build = _normalizeMap(discarded['build']);
      final refresh = await _channel!
          .push('get_state', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (refresh.isOk) {
        _applyFullState(_normalizeMap(refresh.response));
      }
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('discard_draft error: $e');
      return false;
    }
  }

  // ====================================================================
  // JOIN
  // ====================================================================

  /// A fresh server-signed guest identity returned on join — present ONLY when the
  /// server minted one (a first-time or migrating guest). The UI persists it so
  /// the next connect reuses it; a leaked raw id can't impersonate because only a
  /// server-signed token verifies.
  String? issuedGuestToken;

  Future<void> join() async {
    if (_joined) {
      debugPrint('BuildChannel($buildId): already joined, skipping');
      return;
    }
    if (!_socketClient.isConnected) {
      try {
        await _socketClient.waitUntilConnected();
      } catch (e) {
        _error = 'Socket connection timed out before join: $e';
        notifyListeners();
        throw Exception(_error);
      }
    }
    await _doJoin();
  }

  /// The actual join mechanics, shared by first-join and rejoin.
  Future<void> _doJoin() async {
    final topic = 'build:$buildId';
    debugPrint('BuildChannel($buildId): creating channel "$topic"');

    // Send live device coordinates as the join payload so weather/local apps
    // localize to where the user is now (relocate / location-on-after-creation).
    // Null coords (off/denied) just omit them — the server falls back to baked
    // params. This runs on every join, including reconnects.
    final coords = await LocationService.getCurrentCoords();
    debugPrint(
      'BuildChannel($buildId): device coords for join → '
      '${coords == null ? 'unavailable (off/denied/timeout)' : '${coords.lat}, ${coords.lon}'}',
    );
    final joinParams = coords != null
        ? <String, dynamic>{'lat': coords.lat, 'lon': coords.lon}
        : <String, dynamic>{};
    // Live device locale + IANA timezone → the caller's own display facets
    // (currency/units/date-time/local clock). Best-effort; omitted when unknown.
    joinParams.addAll(DeviceLocale.joinFields());
    // Carry the invite code (if arrived via an invite link) so the server can
    // admit + auto-attach an account-less invitee on a private build.
    if (inviteCode != null && inviteCode!.isNotEmpty) {
      joinParams['invite'] = inviteCode;
    }
    // The /e/ bearer key — required for `link`-visibility builds.
    if (shareToken != null && shareToken!.isNotEmpty) {
      joinParams['share_token'] = shareToken;
    }
    // UX-AUDIT-6 M5: the host's preview pass (on a guest socket only).
    if (previewToken != null && previewToken!.isNotEmpty) {
      joinParams['preview'] = previewToken;
    }
    // Still in Make it yours: come back inside the edit session.
    if (_editSession) joinParams['edit_session'] = true;
    // Expose device coords to the renderer (Map's "you are here" pin) as $local.
    if (coords != null) {
      _localState['__device_lat__'] = coords.lat;
      _localState['__device_lon__'] = coords.lon;
    }
    _channel = _socketClient.channel(topic, joinParams);

    _stateUpdatedSub = _channel!.messages
        .where((m) => m.event.value == 'state_updated')
        .listen(_onStateUpdated);
    _buildUpdatedSub = _channel!.messages
        .where((m) => m.event.value == 'build_updated')
        .listen(_onBuildUpdated);
    _titleChangedSub = _channel!.messages
        .where((m) => m.event.value == 'title_changed')
        .listen(_onBuildUpdated);
    _toastSub = _channel!.messages
        .where((m) => m.event.value == 'toast')
        .listen(_onToast);
    _motifStripSub = _channel!.messages
        .where((m) => m.event.value == 'motif_strip')
        .listen(_onMotifStrip);
    _hapticSub = _channel!.messages
        .where((m) => m.event.value == 'haptic')
        .listen(_onHaptic);
    _shareSheetSub = _channel!.messages
        .where((m) => m.event.value == 'share_sheet')
        .listen(_onShareSheet);
    _celebrateSub = _channel!.messages
        .where((m) => m.event.value == 'celebrate')
        .listen(_onCelebrate);
    // "Start it over" (CLEANUP-PLAN §9 live bug). The server clears rows and
    // RSVPs through writes that broadcast nothing, then says `state_reset` to
    // every open page – which nothing heard, so the host saw the old RSVPs and
    // rows until they reopened and read the reset as a failure. The full
    // re-pull a reconnect uses is exactly the right answer.
    _stateResetSub = _channel!.messages
        .where((m) => m.event.value == 'state_reset')
        .listen((_) => refreshFullState());
    _startTimerSub = _channel!.messages
        .where((m) => m.event.value == 'start_timer')
        .listen(_onStartTimer);
    _stopTimerSub = _channel!.messages
        .where((m) => m.event.value == 'stop_timer')
        .listen(_onStopTimer);
    _copySub = _channel!.messages
        .where((m) => m.event.value == 'copy')
        .listen(_onCopy);
    _scrollSub = _channel!.messages
        .where((m) => m.event.value == 'scroll_to_top')
        .listen(_onScrollToTop);
    _scrollToSub = _channel!.messages
        .where((m) => m.event.value == 'scroll_to')
        .listen(_onScrollTo);
    _rsvpChangedSub = _channel!.messages
        .where((m) => m.event.value == 'rsvp_changed')
        .listen(_onRsvpChanged);
    _memoriesChangedSub = _channel!.messages
        .where((m) => m.event.value == 'memories_changed')
        .listen(_onMemoriesChanged);
    // CHECK-IN: somebody arrived. Hosts only ever receive it; an open door
    // screen re-reads the list, so two hosts at two doors agree.
    _checkInChangedSub = _channel!.messages
        .where((m) => m.event.value == 'check_in_changed')
        .listen((_) => checkInChanged.value++);
    // UX-AUDIT-6 M2: something was reported, or somebody decided – hosts only
    // ever receive it.
    _reviewChangedSub = _channel!.messages
        .where((m) => m.event.value == 'review_changed')
        .listen((m) {
      final c = _normalizeMap(m.payload)['count'];
      if (c is int) reviewCount.value = c;
    });
    _versionAddedSub = _channel!.messages
        .where((m) => m.event.value == 'version_added')
        .listen(_onVersionAdded);
    _newMessageSub = _channel!.messages
        .where((m) => m.event.value == 'new_message')
        .listen(_onNewMessage);
    // The chat's delete + report: a message its sender took back or a host
    // removed, or one THIS person reported, leaves every open chat.
    _messageDeletedSub = _channel!.messages
        .where((m) => m.event.value == 'message_deleted')
        .listen(_onMessageDeleted);
    // EDIT: a sender corrected a message – the new words, in place.
    _messageEditedSub = _channel!.messages
        .where((m) => m.event.value == 'message_edited')
        .listen((m) => _replaceChatMessage(_normalizeMap(m.payload)));
    _hostThreadSub = _channel!.messages
        .where((m) => m.event.value == 'host_thread_changed')
        .listen((m) => _onHostThreadChanged(_normalizeMap(m.payload)));
    _draftUpdatedSub = _channel!.messages
        .where((m) => m.event.value == 'draft_updated')
        .listen(_onDraftUpdated);
    // ONE-PASS: which accepted suggestions are still being built. Owner-only
    // on the server, so a guest's socket never sees this event at all.
    _pendingAddsSub = _channel!.messages
        .where((m) => m.event.value == 'pending_adds')
        .listen(_onPendingAdds);
    // UX-AUDIT-4 M6: a picture was described for screen readers (or its
    // description taken back). The whole map, every time.
    _mediaAltsSub = _channel!.messages
        .where((m) => m.event.value == 'media_alts')
        .listen((m) => _setMediaAlts(_normalizeMap(m.payload)['alts']));
    // An accepted addition is on the page: the screen shows "Added … · Undo"
    // and marks the block. Owner-only on the server. Sent BEFORE the evolved
    // page, so the render that draws the block already knows it is new.
    _additionLandedSub = _channel!.messages
        .where((m) => m.event.value == 'addition_landed')
        .listen(_onAdditionLanded);
    // TIME-SHAPE-PLAN §1: a fact change typed into the edit box. Owner-only.
    _editFactsSub = _channel!.messages
        .where((m) => m.event.value == 'edit_facts')
        .listen(_onEditFacts);
    // AI-DOOR audit (Sep 29 2026): one ask's reply, to the host who asked.
    _askReplySub = _channel!.messages
        .where((m) => m.event.value == 'ask_reply')
        .listen((m) {
      askReply = _normalizeMap(m.payload);
      askReplySeq++;
      final token = askReply?['ask'];
      if (token is String && token.isNotEmpty) answeredAsks.add(token);
      notifyListeners();
    });
    // A whole-page rewrite started or ended: hand edits to the page wait.
    _draftRewritingSub = _channel!.messages
        .where((m) => m.event.value == 'draft_rewriting')
        .listen((m) {
      final on = _normalizeMap(m.payload)['on'] == true;
      if (on != draftRewriting) {
        draftRewriting = on;
        notifyListeners();
      }
    });
    // A host took this viewer off the event. The server stops the channel
    // right after this push, so nothing else will arrive on it.
    _removedSub = _channel!.messages
        .where((m) => m.event.value == 'removed')
        .listen(_onRemoved);
    // Taking part put this viewer on the list mid-visit: Invite opens now,
    // not on the next open (`may_invite` otherwise arrives only at join).
    _inviteImportSub = _channel!.messages
        .where((m) => m.event.value == 'invite_import')
        .listen((m) {
      inviteImport = _normalizeMap(m.payload);
      notifyListeners();
    });
    _mayInviteSub = _channel!.messages
        .where((m) => m.event.value == 'may_invite')
        .listen((m) {
      mayInvite = _normalizeMap(m.payload)['may_invite'] == true;
      notifyListeners();
    });
    // UX-AUDIT-5 M5: an offer to hand the event on was made, withdrawn,
    // answered or lapsed – only the owner and the co-host it went to hear it.
    _hostOfferSub = _channel!.messages
        .where((m) => m.event.value == 'host_offer_changed')
        .listen((m) {
      final o = _normalizeMap(m.payload)['host_offer'];
      hostOffer = o is Map ? _normalizeMap(o) : null;
      notifyListeners();
    });
    // The event changed hands and this viewer's role with it. What the
    // socket knows about who this is was fixed at join, so open it again.
    _hostChangedSub = _channel!.messages
        .where((m) => m.event.value == 'host_changed')
        .listen((m) => _reopenAs(_normalizeMap(m.payload)['role']?.toString()));
    // THE CO-HOSTS CHAT (owner, Sep 25 2026): the hosts' room – a message, an
    // edit, a take-back, or the team changing. The server sends these to the
    // hosting team's sockets only.
    _hostChatSub = _channel!.messages
        .where((m) => const {'host_chat_message', 'host_chat_edited', 'host_chat_deleted', 'host_chat_state', 'scheduled_chat', 'words_voiced'}
            .contains(m.event.value))
        .listen((m) => _onHostChat(m.event.value, _normalizeMap(m.payload)));

    final push = _channel!.join();

    final PushResponse reply;
    try {
      reply = await push.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () =>
            throw TimeoutException('Build channel join timed out after 10s'),
      );
    } catch (e) {
      _error = 'Failed to join: $e';
      joinFailure = 'offline';
      notifyListeners();
      throw Exception(_error);
    }

    if (!reply.isOk) {
      // Tier-table denial carries a distinct shape so the UI can pick the
      // right treatment: platform snackbar (authed) vs sorry page (guest).
      final resp = _normalizeMap(reply.response);
      if (resp['reason'] == 'removed') {
        // Not on this event any more. The calm line, and no ask-to-join door.
        removedMessage = _removedLine(resp['message']);
        _error = removedMessage;
      } else if (resp['reason'] == 'memory_only') {
        memoryOnly = true;
        publicMemoryAvailable = resp['public_memory'] == true;
        _error = 'This event has happened.';
      } else if (resp['reason'] == 'forbidden_or_not_found') {
        // Not open to this viewer, or not there: the server will not say
        // which (a guessed id must not confirm an event exists).
        joinFailure = 'closed';
        _error = 'Channel rejected join: ${reply.response}';
      } else if (resp['reason'] == 'denied') {
        joinFailure = 'closed';
        deniedViewer = resp['viewer']?.toString() ?? 'guest';
        final door = resp['door'];
        if (door is Map && door['kind'] == 'domain' && (door['domain'] ?? '').toString().isNotEmpty) {
          deniedDomain = door['domain'].toString();
        }
        _error = deniedViewer == 'authed'
            ? "You don't have access to this event."
            : 'Sorry about that – this event isn\'t available.';
      } else {
        // Anything else the server said no with is a fault on our side, not
        // a door the guest can open — so it reads as "try again", never as
        // "this is private" (UX-AUDIT H3).
        joinFailure = 'error';
        _error = 'Channel rejected join: ${reply.response}';
      }
      notifyListeners();
      throw Exception(_error);
    }

    _absorbJoinReply(_normalizeMap(reply.response));
    _joined = true;
    _error = null;
    _joinedEpoch = _socketClient.connectionEpoch;
    // The server's edit-session flag is per socket and off at every join
    // (UX-AUDIT-11 H1): a screen still in edit mode asks for it again, and
    // gets the draft back with the reply.
    if (_editSession) unawaited(draftStart());
    // Draft-only live-data fetches can only dispatch now that we're joined.
    _runPendingDraftOnMount();
    await listInvites();
    // CROSS-EVENT AVAILABILITY — what this viewer already has on. Fetched for
    // EVERY viewer, not just hosts: the grid and the poll are the guests'
    // instruments, and being told you are already busy is the whole point.
    // Not awaited before the page paints; a note in the margin can arrive a
    // beat late, and a page with no grid never reads it at all.
    unawaited(listCommitments());
    // UX-AUDIT-4 M6: what each shown picture shows, for a screen reader.
    unawaited(listMediaAlts());
    // ONE-PASS: what is still being built. Not awaited — the page paints and
    // the strip appears a beat later, which is right: a host who reopens mid
    // build should see the page first and the badge second. The server answers
    // a non-owner with an empty list, so this is a no-op for a guest.
    unawaited(listPendingAdds());
    unawaited(listAdditions());
    debugPrint('BuildChannel($buildId): join COMPLETE on epoch $_joinedEpoch');
    notifyListeners();
  }

  /// Everything a join reply tells this viewer, read in ONE place: [_doJoin]
  /// with the server's live reply, and the contract test with the reply the
  /// real server sent, as recorded (test/contract_fixtures_test.dart). A key
  /// read anywhere else is a key that test cannot hold to the server.
  void _absorbJoinReply(Map<String, dynamic> payload) {
    final gt = payload['guest_token'];
    issuedGuestToken = (gt is String && gt.isNotEmpty) ? gt : null;
    // CAPABILITY LAYER (Phase 2): set the viewer's locale + currency so the
    // format pipes (| currency / | date / | number) localize to them.
    Formatters.configureFrom(payload);
    // The event's own money. A closure rather than a copy: `_build` is
    // re-assigned in ten places and this must never be one edit behind.
    Formatters.eventCurrencyProvider =
        () => (eventDetails['cost_currency'] ?? '').toString();
    _applyFullState(payload);
    // The surface this join's state was mounted for, when the server tagged it
    // — lets the screen's first setActiveSurface skip re-fetching it.
    final joinedSurface = payload['surface']?.toString();
    _joinMountedSurface =
        (joinedSurface != null && joinedSurface.isNotEmpty) ? joinedSurface : null;
    callerName = payload['caller_name']?.toString();
    callerAvatar = payload['caller_avatar']?.toString();
    callerSignatureFont = payload['caller_signature_font']?.toString();
    ownerSignatureName = payload['owner_signature_name']?.toString();
    ownerSignatureFont = payload['owner_signature_font']?.toString();
    ownerAvatar = payload['owner_avatar']?.toString();
    ownerIcon = payload['owner_icon']?.toString();
    isOwner = payload['is_owner'] == true;
    isMember = payload['is_member'] == true;
    mayInvite = payload['may_invite'] == true;
    final ho = payload['host_offer'];
    hostOffer = ho is Map ? _normalizeMap(ho) : null;
    // THE CO-HOSTS CHAT: there for this viewer, or null.
    final hc = payload['host_chat'];
    hostChat = hc is Map ? _normalizeMap(hc) : null;
    // MESSAGES-PLAN: guests waiting on an answer in Messages → Guests (hosts).
    final gl = payload['guest_lines'];
    guestLinesWaiting = gl is Map ? ((gl['waiting'] as num?)?.toInt() ?? 0) : 0;
    final inv = payload['invite'];
    inviteNotice = inv is Map ? _normalizeMap(inv) : null;
    // UX-AUDIT-4 M2: the address this guest gave bounced.
    final bounced = payload['contact_bounced'];
    contactBounced = bounced is Map ? _normalizeMap(bounced) : null;
    role = payload['role']?.toString();
    viewerTier = payload['viewer_tier']?.toString() ?? 'internal';
    publicUrl = payload['public_url']?.toString();
    // TEAMS-PLAN §2: the team hosting it, when one is.
    team = payload['team'] is Map ? _normalizeMap(payload['team']) : null;
    // PROFILE PRIMITIVES (Phase 3): the build owner's socials (mounted as the
    // $profile.owner namespace) and the caller's own (→ $context.caller_*).
    ownerSocials = payload['owner_socials'] is Map
        ? _normalizeMap(payload['owner_socials'])
        : {};
    callerSocials = payload['caller_socials'] is Map
        ? _normalizeMap(payload['caller_socials'])
        : {};
    // CAPABILITY LAYER (Phase 2/3): capture every caller_* facet from the reply
    // (locale/currency/timezone/pronouns/…) for the renderer's $context.
    callerContextExtra = {
      for (final e in payload.entries)
        if (e.key.startsWith('caller_')) e.key: e.value,
    };
    // CAPABILITY LAYER (Phase 4): the projected member directory.
    final md = payload[r'$members'];
    memberFacetDirectory = md is Map ? _normalizeMap(md) : {};
    // CAPABILITY LAYER (Phase 6): capability + relationship booleans.
    // HOST-PLAN §1: the RSVP payload.
    rsvp = payload['rsvp'] is Map ? _normalizeMap(payload['rsvp']) : null;
    _absorbMemories(payload[r'$memories']);
    capabilityContext = {
      for (final k in const [
        'is_host',
        'is_connection',
        'shares_build',
        // MEDIA (server: capability_context merges media_context/1). Both were
        // MISSING here, and the whole doctrine-taught "LIVE FROM SPOTIFY"
        // MediaCard depended on them: the prompt instructs
        // "visible_when":"$context.connected_spotify" on that card, and
        // ast_renderer reads $context.now_playing for its content. Neither key
        // reached $context, so the gate resolved null (falsy — card never
        // shown) and the card would have read null if it ever had. The server
        // omits now_playing unless the page mentions it, which containsKey
        // already handles.
        'connected_spotify',
        'now_playing',
        // WHO WILL SEE A NAME on each people list, date poll and name-writing
        // action (server: Autogenesis.GuestNames.audiences/2) – the line
        // under the list or the button, and what tells the host's block
        // sheet that a List / Table / Leaderboard shows a people list.
        'names_seen_by',
      ])
        if (payload.containsKey(k)) k: payload[k],
    };
    callerIdValue = payload['caller_id'] ?? callerId;
    // MANUAL-LIFECYCLE-AUDIT F101 (Journey 75): the state above was derived
    // before this viewer's identity was known, so anything keyed on
    // $context.caller_id – "I'm grabbing this" on a kit line – read as
    // somebody else's on a cold open, and offered the pledge again. Derive
    // once more now that the caller, role and capabilities are in.
    _recomputeDerived();
  }

  @visibleForTesting
  void absorbJoinReplyForTest(Map<String, dynamic> reply) => _absorbJoinReply(_normalizeMap(reply));

  // ====================================================================
  // ACTIONS
  // ====================================================================

  // ==========================================================================
  // DERIVED KEYS (client-side)
  // ==========================================================================
  // Mirrors the Elixir ActionExecutor.compute_derivation ops. Recomputed on any
  // $state or $local change so derived keys that depend on $local (filters,
  // navigation-param detail screens) stay fresh — the server can't compute those
  // because it never sees $local. Results are merged in as $state.<key>.

  /// Derived keys whose value this client must NOT recompute: everything
  /// transitively sourced from a key the AST declares a scope on.
  ///
  /// Deliberately broader than the server's own cascade (which propagates
  /// `row_scope` and `hide_fields`): ANY scope rule means the copy of the
  /// source we hold has been projected, and a derivation over a projected
  /// source is wrong whatever the rule was. Being conservative costs those few
  /// keys their optimistic update — they refresh on the next server push —
  /// and being clever here would cost correctness.
  Set<String> _scopedDerived(Map<String, dynamic>? ast) {
    final scopes = ast?['scopes'];
    final specs = ast?['derived_keys'];
    if (scopes is! Map || scopes.isEmpty || specs is! Map || specs.isEmpty) {
      return const <String>{};
    }

    final tainted = <String>{...scopes.keys.map((k) => k.toString())};

    // Fixed point rather than one pass: a derived key may source another.
    var changed = true;
    var guard = 0;
    while (changed && guard++ < 8) {
      changed = false;
      specs.forEach((key, spec) {
        final name = key.toString();
        if (tainted.contains(name) || spec is! Map) return;
        for (final src in _derivationSources(spec)) {
          if (tainted.contains(src)) {
            tainted.add(name);
            changed = true;
            return;
          }
        }
      });
    }

    return tainted;
  }

  /// The state keys a derivation reads, by the same channel the server's
  /// `spec_sources/1` uses — the bare-key and `$state.`-prefixed spellings of
  /// `source` / `sources`.
  Set<String> _derivationSources(Map spec) {
    final out = <String>{};
    void add(dynamic v) {
      if (v is String && v.isNotEmpty) {
        out.add(v.startsWith(r'$state.') ? v.substring(7) : v);
      } else if (v is List) {
        for (final e in v) add(e);
      }
    }

    add(spec['source']);
    add(spec['sources']);
    return out;
  }

  void _recomputeDerived() {
    // Recompute the derived keys of the ACTIVE surface (Phase 6r3): the owner
    // on a forked surface needs THAT fork's derived_keys, not the
    // base tree's. For everyone else the tree is pre-resolved (no audiences
    // key) and this is a pass-through, and an owner on the base ("internal")
    // resolves to the base exactly as before.
    final ast = resolveSurface(
      _ast,
      audience: _activeSurfaceNs == 'internal' ? null : _activeSurfaceNs,
    );
    final specs = (ast?['derived_keys']);
    if (specs is! Map || specs.isEmpty) {
      if (_derived.isNotEmpty) _derived = {};
      return;
    }

    // Multiple passes so a derivation can source ANOTHER derived key (chained
    // derived) regardless of key order. Forward references (source defined
    // before consumer) resolve in one pass because we expose each result into
    // the merged $state as we go; backward references need a few more passes.
    // Capped at key-count so a reference cycle can't loop forever.
    var out = <String, dynamic>{};
    final scoped = _scopedDerived(ast);
    final passes = specs.length.clamp(1, 8);
    for (var p = 0; p < passes; p++) {
      // Merged view the derivations resolve against (server state + local + the
      // derived values from the previous pass).
      final merged = <String, dynamic>{
        ..._state,
        r'$state': {..._state, ...out},
        r'$local': _localState,
        r'$context': contextMap(),
      };

      final next = <String, dynamic>{};
      specs.forEach((key, spec) {
        if (spec is Map) {
          // Pass the value the server already computed for this key, so a
          // derivation the client engine doesn't recognize (a server-only kind)
          // is preserved rather than clobbered with null.
          final existing = _state[key.toString()] ?? _derived[key.toString()];
          // A derivation over a SCOPED source is the server's alone. Our copy
          // of the source has already been projected for this viewer — rows
          // filtered, fields stripped — so recomputing over it produces a
          // number about ourselves and then overwrites the true one: a
          // scoped list's count read 1 for everybody while the home rail,
          // resolved server-side, showed the real total. Keep what the server
          // sent; it arrives again on the next push.
          if (scoped.contains(key.toString())) {
            next[key.toString()] = existing;
            (merged[r'$state'] as Map)[key.toString()] = existing;
            return;
          }
          next[key.toString()] = _computeDerivation(
            Map<String, dynamic>.from(spec),
            merged,
            existing,
          );
          // expose to later keys WITHIN this pass (forward refs)
          (merged[r'$state'] as Map)[key.toString()] = next[key.toString()];
        }
      });
      out = next;
    }
    _derived = out;
  }

  // Optional "where" pre-filter for derivations: keep rows matching ALL clauses
  // {field, op, value} before the derivation runs. Lets one derived key aggregate a
  // FILTERED subset (e.g. points by member among DONE chores) without chaining a
  // derived source (which the client reads from raw state, so it would be empty).
  List<dynamic> _applyWhere(
    List<dynamic> list,
    Map spec,
    Map<String, dynamic> merged,
  ) {
    final where = spec['where'];
    if (where == null) return list;
    final clauses = where is List ? where : [where];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return list.where((item) {
      if (item is! Map) return false;
      for (final c in clauses) {
        if (c is! Map) continue;
        final f = c['field']?.toString();
        if (f == null) continue;
        // DATE-WINDOW clause — {"field":"due_at","window":"past"} — the same
        // vocabulary array_date_filter uses. Mirrors the Elixir clause so a
        // date-scoped count means the same on both engines.
        final window = c['window'];
        if (window is String && window.isNotEmpty) {
          final d = _parseDate(item[f]?.toString());
          if (d == null) return false;
          if (!_dateInWindow(DateTime(d.year, d.month, d.day), today, window)) {
            return false;
          }
          continue;
        }
        final op = c['op']?.toString() ?? 'eq';
        final v = _resolvePath(c['value'], merged);
        if (!_compare(item[f], op, v)) return false;
      }
      return true;
    }).toList();
  }

  /// ONE derivation over [state], for tests that hold this engine to the
  /// server's (`Derivations.compute_derivation/2`): the two must agree on
  /// every row, and nothing else reaches this engine without a socket.
  @visibleForTesting
  dynamic computeDerivationForTest(Map<String, dynamic> spec, Map<String, dynamic> state) =>
      _computeDerivation(spec, {r'$state': state, r'$local': const <String, dynamic>{}, r'$context': const <String, dynamic>{}}, null);

  dynamic _computeDerivation(
    Map<String, dynamic> spec,
    Map<String, dynamic> merged,
    dynamic existing,
  ) {
    final from = spec['from']?.toString();
    final srcKey = spec['source']?.toString();
    // Read the source from the MERGED $state (base state + derived computed so
    // far) so a derivation can source ANOTHER derived key (chained derived).
    // Falls back to raw _state for base keys not present in the merged view.
    final mergedState = merged[r'$state'];
    final srcVal = (mergedState is Map && mergedState.containsKey(srcKey))
        ? mergedState[srcKey]
        : _state[srcKey];
    final list = _applyWhere(_asList(srcVal), spec, merged);

    switch (from) {
      case 'array_count':
        return list.length;

      case 'array_concat':
        // UNION of two or more arrays in declared order ("me + the roster", a
        // combined feed). Mirrors Elixir: each entry in "sources" is a bare
        // state/derived key; non-list values are skipped, not wrapped.
        {
          final sources = spec['sources'];
          if (sources is! List) return existing;
          final out = <dynamic>[];
          for (final s in sources) {
            final key = s?.toString();
            if (key == null || key.isEmpty) continue;
            final v = (mergedState is Map && mergedState.containsKey(key))
                ? mergedState[key]
                : _state[key];
            if (v is List) out.addAll(v);
          }
          return out;
        }

      case 'array_sort':
        {
          final key = (spec['key'] ?? spec['sort_by'])?.toString();
          final desc = (spec['order']?.toString() ?? 'asc') == 'desc';
          final out = List.of(list);
          if (key != null && key.isNotEmpty) {
            out.sort((a, b) {
              final av = a is Map ? a[key] : a;
              final bv = b is Map ? b[key] : b;
              if (av == null && bv == null) return 0;
              if (av == null) return 1;
              if (bv == null) return -1;
              if (av is num && bv is num) return av.compareTo(bv);
              return av.toString().compareTo(bv.toString());
            });
          }
          return desc ? out.reversed.toList() : out;
        }

      case 'array_filter':
        final mkRaw = spec['match_key'];
        // match_key may be a LIST of fields: the row matches when ANY does
        // (either-side matches — home_team OR away_team). Mirrors Elixir.
        final keys = mkRaw is List
            ? [for (final k in mkRaw) '$k']
            : (mkRaw == null ? const <String>[] : ['$mkRaw']);
        final mv = _resolvePath(spec['match_value'], merged);
        final op = spec['op']?.toString() ?? 'eq';
        // "all"/""/null means show everything (matches the Elixir bypass) –
        // unless the spec itself says "" ("the rows where this field is
        // blank"): a literal is never a picker. Mirrors `blank_literal?/1`.
        if (keys.isEmpty) return list;
        final mvStr = mv?.toString().toLowerCase();
        final blankLiteral = spec['match_value'] == '';
        if (!blankLiteral &&
            (mvStr == null || mvStr == '' || mvStr == 'all' || mvStr == 'any')) {
          return list;
        }
        return list
            .where(
              (it) => it is Map && keys.any((k) => _compare(it[k], op, mv)),
            )
            .toList();

      case 'array_group_by':
        final key = spec['key']?.toString();
        if (key == null) return [];
        final groups = <String, List<dynamic>>{};
        for (final it in list) {
          if (it is Map) {
            final k = '${it[key]}';
            (groups[k] ??= []).add(it);
          }
        }
        return groups.entries
            .map((e) => {'key': e.key, 'items': e.value})
            .toList();

      case 'array_group_count':
        // Count rows per distinct value of `key` → [{label, value}], the shape
        // Chart wants. Optional "labels" fixes bucket order (empty buckets = 0).
        final key = spec['key']?.toString();
        if (key == null) return [];
        final counts = <String, int>{};
        for (final it in list) {
          if (it is Map) {
            final k = '${it[key] ?? ''}';
            counts[k] = (counts[k] ?? 0) + 1;
          }
        }
        final labels = spec['labels'];
        if (labels is List) {
          return labels
              .map((l) => {'label': '$l', 'value': counts['$l'] ?? 0})
              .toList();
        }
        return counts.entries
            .map((e) => {'label': e.key, 'value': e.value})
            .toList();

      case 'array_group_agg':
        // Group by `key`, aggregate `field` per group with `op`
        // (sum|avg|min|max|count) → [{label, value}]. Omit field to count.
        final key = spec['key']?.toString();
        if (key == null) return [];
        final field = spec['field']?.toString();
        final op = spec['op']?.toString() ?? 'sum';
        final groups = <String, List<num>>{};
        for (final it in list) {
          if (it is Map) {
            final k = '${it[key] ?? ''}';
            (groups[k] ??= []).add(field == null ? 1 : _num(it[field]));
          }
        }
        List<Map<String, dynamic>> series = groups.entries
            .map((e) =>
                <String, dynamic>{'label': e.key, 'value': _agg(op, e.value)})
            .toList();
        final aggLabels = spec['labels'];
        if (aggLabels is List) {
          // The literals MUST be annotated <String, dynamic>: an un-annotated
          // {'label': String, 'value': num} reifies as Map<String, Object>, so
          // `series` would be a runtime List<Map<String, Object>> whose
          // firstWhere expects a () => Map<String, Object> orElse — and the
          // dynamic-typed closure below then fails the runtime subtype check
          // ("() => Map<String, dynamic> is not a subtype of () =>
          // Map<String, Object>"). This branch only runs for array_group_agg
          // WITH labels, which is why it stayed latent until a template used it.
          series = aggLabels.map((l) {
            return series.firstWhere(
              (s) => s['label'] == '$l',
              orElse: () => <String, dynamic>{'label': '$l', 'value': 0},
            );
          }).toList();
        }
        return series;

      case 'array_group_argmax':
        // Group by `key`, then within each group aggregate `field` per `subkey`
        // with `op` (sum|avg|min|max|count, default sum) and return the subkey
        // with the highest aggregate — the per-group WINNER →
        // [{label, winner, value}], one row per group in first-seen order. Ties
        // resolve to the first subkey seen. Omit `field` to argmax by count.
        // Mirrors Elixir.
        final gk = spec['key']?.toString();
        final subk = spec['subkey']?.toString();
        if (gk == null || subk == null) return [];
        final aggField = spec['field']?.toString();
        final aggOp = spec['op']?.toString() ?? 'sum';
        final order = <String>[];
        final subOrder = <String, List<String>>{};
        final groups = <String, Map<String, List<num>>>{};
        for (final it in list) {
          if (it is! Map) continue;
          final k = '${it[gk] ?? ''}';
          final s = '${it[subk] ?? ''}';
          final v = aggField != null ? _num(it[aggField]) : 1;
          if (!order.contains(k)) order.add(k);
          (subOrder[k] ??= <String>[]);
          if (!subOrder[k]!.contains(s)) subOrder[k]!.add(s);
          ((groups[k] ??= {})[s] ??= []).add(v);
        }
        return order.map((k) {
          num? best;
          String? winner;
          for (final s in subOrder[k]!) {
            final av = _agg(aggOp, groups[k]![s]!);
            if (best == null || av > best!) {
              best = av;
              winner = s;
            }
          }
          return {'label': k, 'winner': winner, 'value': best ?? 0};
        }).toList();

      case 'array_compute_field':
        // Map each row adding target_field = a (op) b, where b is a field name
        // or a literal number. op: mul|add|sub|div. Mirrors Elixir.
        final tf = spec['target_field']?.toString();
        if (tf == null) return list;
        final op = spec['op']?.toString() ?? 'mul';
        final a = spec['a']?.toString();
        final b = spec['b'];
        num fieldOrNum(Map item) {
          if (b is num) return b;
          final bs = b?.toString() ?? '';
          // $-bindings resolve against live state first — "$state.x" can never
          // be a row field name. Mirrors Elixir.
          if (bs.startsWith(r'$')) return _num(_resolvePath(bs, merged));
          if (item.containsKey(bs)) return _num(item[bs]);
          return num.tryParse(bs) ?? 0;
        }
        num rowOp(num x, num y) {
          switch (op) {
            case 'add':
              return x + y;
            case 'sub':
              return x - y;
            case 'div':
              return y == 0 ? 0 : x / y;
            default:
              return x * y;
          }
        }
        // Comparison ops produce a 1/0 flag column (e.g. is_correct = choice eq
        // answer_key). `b` is a $-binding resolved against live state, a row
        // field, or a raw literal (kept RAW so string equality works). Mirrors
        // Elixir: $-bindings resolve FIRST — comparing against the unresolved
        // binding string silently zeroes the column.
        const cmpOps = {'eq', 'neq', 'gt', 'gte', 'lt', 'lte', 'contains'};
        dynamic cmpOperand(Map item) {
          final bs = b?.toString() ?? '';
          if (b is! num && bs.startsWith(r'$')) {
            return _resolvePath(bs, merged);
          }
          if (b is! num && item.containsKey(bs)) return item[bs];
          return b;
        }
        return list.map((it) {
          if (it is Map) {
            final m = Map<String, dynamic>.from(it);
            if (cmpOps.contains(op)) {
              m[tf] = _compare(m[a], op, cmpOperand(m)) ? 1 : 0;
            } else {
              m[tf] = rowOp(_num(m[a]), fieldOrNum(m));
            }
            return m;
          }
          return it;
        }).toList();

      case 'array_lookup_field':
        // LEFT JOIN: enrich each source row with a field copied from a matching
        // row in another array (source_key <-> lookup_key). Mirrors Elixir.
        final lsrc = spec['lookup_source']?.toString();
        final lkey = spec['lookup_key']?.toString();
        final bring = spec['bring']?.toString();
        final sourceKey = spec['source_key']?.toString() ?? 'id';
        final asName = spec['as']?.toString() ?? bring;
        // "default" fills a MISS – no matching row, or a null brought value –
        // exactly as the server's does. Without it a bring list's rows had no
        // count until someone claimed one, and "$it.filled of $it.needed
        // claimed" read "of 2 claimed" (walk, Sep 22).
        final dflt = spec['default'];
        if (lsrc == null || lkey == null || bring == null || asName == null) {
          return list;
        }
        final lookupList = _asList(
          merged[r'$state'] is Map
              ? (merged[r'$state'] as Map)[lsrc] ?? _state[lsrc]
              : _state[lsrc],
        );
        final index = <String, dynamic>{};
        for (final r in lookupList) {
          if (r is Map) index[_scalar(r[lkey]).toString()] = r[bring];
        }
        return list.map((it) {
          if (it is Map) {
            final m = Map<String, dynamic>.from(it);
            m[asName] = index[_scalar(m[sourceKey]).toString()] ?? dflt;
            return m;
          }
          return it;
        }).toList();

      case 'array_time_bucket':
        // Bucket rows by a date field (day|week|month), aggregate (default
        // count) → chronologically-sorted [{label, value}].
        final df = spec['date_field']?.toString();
        if (df == null) return [];
        final unit = spec['unit']?.toString() ?? 'day';
        final field = spec['field']?.toString();
        final op = spec['op']?.toString() ?? 'count';
        final buckets = <String, List<num>>{};
        for (final it in list) {
          if (it is Map) {
            final bk = _bucketKey(_parseDate('${it[df]}'), unit);
            if (bk == null) continue;
            (buckets[bk] ??= []).add(field == null ? 1 : _num(it[field]));
          }
        }
        final entries = buckets.entries.toList()
          ..sort((a, b) => a.key.compareTo(b.key));
        return entries
            .map((e) => {'label': e.key, 'value': _agg(op, e.value)})
            .toList();

      case 'array_paginate':
        final page = _num(_resolvePath(spec['page'], merged)).toInt();
        final perPage = _num(spec['per_page']).toInt().clamp(1, 1000);
        final start = ((page < 1 ? 1 : page) - 1) * perPage;
        if (start >= list.length) return [];
        return list.sublist(start, (start + perPage).clamp(0, list.length));

      case 'map_lookup':
        final v = '${_resolvePath(spec['value'], merged)}';
        final cases = spec['cases'];
        if (cases is Map && cases.containsKey(v)) return cases[v];
        return spec['default'];

      case 'compute':
        return _evalExpression(spec['expression']?.toString(), merged);

      // ROW-SCOPED COMPUTE. Enriches every row of `source` with named fields,
      // each an ordinary expression evaluated with $item bound to that row:
      //   {"from":"row_compute","source":"tasks",
      //    "fields":{"is_out":"$item.stock == 0","overdue":"$item.days_left < 0"}}
      //
      // The gap this fills: derived keys are top-level over $state and cannot
      // be evaluated per row — the catalog states that outright, and
      // gate_expression_repair gives up on row scope in three separate places.
      // Every per-row conditional therefore had to be inlined into a gate
      // string, and the platform kept growing single-purpose props for the
      // cases where even that wouldn't fit: tone_source/tone_map, badge_when,
      // good_above, bad_below, trend_tone, and array_compute_field (which is
      // exactly this, restricted to one field and four arithmetic ops).
      //
      // With a computed field the gate becomes a plain TRUTHY PATH —
      // "disabled_when":"$item.is_out" — which is inside the closed gate
      // grammar, needs no hoisting, and cannot collide with the expression
      // tokenizer. Rows keep their identity, so edit-through still works.
      //
      // MIRRORED ON THE SERVER (ActionExecutor.compute_derivation for
      // "row_compute"). It must be: 10 of the 14 array_compute_field keys in
      // the template corpus chain into another derivation, and a client-only
      // link in a server-computed chain leaves the server summing rows that
      // never got the field.
      case 'row_compute':
        {
          final fields = spec['fields'];
          if (fields is! Map || fields.isEmpty) return list;

          return list.map((row) {
            if (row is! Map) return row;
            // $item shadows anything of that name in the outer scope for the
            // life of this row; the row itself is only read.
            final scoped = Map<String, dynamic>.from(merged)..[r'$item'] = row;
            final out = Map<String, dynamic>.from(row);

            fields.forEach((k, expr) {
              final name = k?.toString();
              if (name == null || name.isEmpty) return;
              // A field that fails to evaluate stays ABSENT rather than
              // becoming null: absent reads falsy in a gate, which is the same
              // answer, and it stops a broken expression from blanking a real
              // column that happens to share the name.
              final v = _evalExpression(expr?.toString(), scoped);
              if (v != null) out[name] = v;
            });

            return out;
          }).toList();
        }

      case 'date_diff':
        // 'from' is the derivation KIND on every spec — the start date lives
        // in 'from_date' (legacy alias 'start'), mirroring the Elixir engine's
        // spec["from_date"] || spec["start"]. Reading spec['from'] here fed
        // the literal string "date_diff" to _parseDate, so the optimistic
        // recompute always produced 0 and the real value only arrived on the
        // server echo — classic engine drift.
        final fromD =
            _parseDate(_resolvePath(spec['from_date'] ?? spec['start'], merged));
        final toD =
            _parseDate(_resolvePath(spec['to'], merged)) ?? DateTime.now();
        if (fromD == null) return 0;
        final unit = spec['unit']?.toString() ?? 'days';
        final diff = toD.difference(fromD);
        switch (unit) {
          case 'seconds':
            return diff.inSeconds;
          case 'hours':
            return diff.inHours;
          case 'minutes':
            return diff.inMinutes;
          case 'weeks':
            return (diff.inDays / 7).floor();
          default:
            return diff.inDays;
        }

      case 'array_find':
        // "field" extracts ONE value off the matched row; "default" covers
        // no-match and missing-field. Mirrors the Elixir engine exactly —
        // see its comment for the build-425 postmortem. Without "field",
        // byte-identical to the old row-or-null behavior (plus default).
        final mk = spec['match_key']?.toString();
        final mv = _resolvePath(spec['match_value'], merged);
        final findField = spec['field']?.toString();
        Map? found;
        if (mk != null && mv != null && mv != '') {
          for (final it in list) {
            if (it is Map && _scalar(it[mk]) == _scalar(mv)) {
              found = it;
              break;
            }
          }
        }
        if (found == null) return spec['default'];
        if (findField != null && findField.isNotEmpty) {
          return found[findField] ?? spec['default'];
        }
        return found;

      case 'array_date_filter':
        {
          // Keep rows whose `field` date falls in a window relative to today.
          // Mirrors Elixir compute_derivation array_date_filter (date-only).
          final f = spec['field']?.toString() ?? 'at';
          final window = spec['window']?.toString() ?? 'upcoming';
          final now = DateTime.now();
          final t0 = DateTime(now.year, now.month, now.day);
          return list.where((it) {
            if (it is! Map) return false;
            final d = _toDate(it[f]);
            if (d == null) return false;
            final dd = DateTime(d.year, d.month, d.day);
            switch (window) {
              case 'today':
                return dd == t0;
              case 'past':
                return dd.isBefore(t0);
              case 'next_7_days':
                return !dd.isBefore(t0) && dd.difference(t0).inDays <= 7;
              // Calendar-period windows — mirror Elixir date_in_window?.
              // Week starts Monday (DateTime.weekday: Mon=1).
              case 'this_week':
                final monday = t0.subtract(Duration(days: t0.weekday - 1));
                final sunday = monday.add(const Duration(days: 6));
                return !dd.isBefore(monday) && !dd.isAfter(sunday);
              case 'this_month':
                return dd.year == t0.year && dd.month == t0.month;
              case 'this_year':
                return dd.year == t0.year;
              case 'last_30_days':
                return !dd.isAfter(t0) && t0.difference(dd).inDays < 30;
              default: // "upcoming" and any unknown window
                return !dd.isBefore(t0);
            }
          }).toList();
        }

      case 'array_count_where':
        final mk = spec['match_key']?.toString();
        final mv = _resolvePath(spec['match_value'], merged);
        return list
            .where((it) => it is Map && _scalar(it[mk]) == _scalar(mv))
            .length;

      case 'array_sum':
        final f = spec['field']?.toString();
        return list.fold<num>(0, (a, it) => a + _num(it is Map ? it[f] : null));

      case 'array_avg':
        final f = spec['field']?.toString();
        if (list.isEmpty) return 0;
        final total = list.fold<num>(
          0,
          (a, it) => a + _num(it is Map ? it[f] : null),
        );
        return total / list.length;

      case 'array_max':
        final f = spec['field']?.toString();
        if (list.isEmpty) return 0;
        return list
            .map((it) => _num(it is Map ? it[f] : null))
            .reduce((a, b) => a > b ? a : b);

      case 'array_min':
        final f = spec['field']?.toString();
        if (list.isEmpty) return 0;
        return list
            .map((it) => _num(it is Map ? it[f] : null))
            .reduce((a, b) => a < b ? a : b);

      // ----- deep-dive derivations (dashboards); mirror action_executor.ex -----

      case 'array_cumulative':
        final f = spec['field']?.toString() ?? 'value';
        final lf = spec['label_field']?.toString() ?? 'label';
        num run = 0;
        final out = <Map<String, dynamic>>[];
        for (final it in list) {
          run += _num(it is Map ? it[f] : null);
          out.add({'label': it is Map ? (it[lf] ?? '') : '', 'value': run});
        }
        return out;

      case 'array_top_n':
        final f = spec['field']?.toString();
        final n = _int(spec['n'] ?? spec['limit'] ?? 5);
        final asc = spec['order']?.toString() == 'asc';
        final sorted = [...list];
        sorted.sort((a, b) {
          final av = _num(a is Map ? a[f] : null);
          final bv = _num(b is Map ? b[f] : null);
          return asc ? av.compareTo(bv) : bv.compareTo(av);
        });
        return sorted.take(n < 0 ? 0 : n).toList();

      case 'array_distinct_count':
        final key = spec['key']?.toString();
        final seen = <String>{};
        for (final it in list) {
          seen.add(_scalar(it is Map ? it[key] : null));
        }
        return seen.length;

      case 'array_median':
        final f = spec['field']?.toString();
        final vals = list.map((it) => _num(it is Map ? it[f] : null)).toList()
          ..sort();
        return _percentile(vals, _num(spec['percentile'] ?? 50));

      case 'array_histogram':
        final f = spec['field']?.toString();
        final vals = list.map((it) => _num(it is Map ? it[f] : null)).toList();
        if (vals.isEmpty) return [];
        var bins = _int(spec['bins'] ?? 8);
        if (bins < 1) bins = 1;
        final lo = vals.reduce((a, b) => a < b ? a : b);
        final hi = vals.reduce((a, b) => a > b ? a : b);
        final width = hi > lo ? (hi - lo) / bins : 1.0;
        final hist = <Map<String, dynamic>>[];
        for (var b = 0; b < bins; b++) {
          final bLo = lo + b * width;
          final bHi = bLo + width;
          final last = b == bins - 1;
          final count = vals
              .where((v) => v >= bLo && (last ? v <= bHi : v < bHi))
              .length;
          hist.add({
            'label': '${_roundNum(bLo)}–${_roundNum(bHi)}',
            'value': count,
          });
        }
        return hist;

      case 'array_pivot':
        final rk = spec['row_key']?.toString();
        final ck = spec['col_key']?.toString();
        final f = spec['field']?.toString();
        final op = spec['op']?.toString() ?? 'sum';
        final groups = <String, Map<String, List<num>>>{};
        final rowOrder = <String>[];
        final colOrder = <String>[];
        for (final it in list) {
          if (it is! Map) continue;
          final r = _scalar(it[rk]);
          final c = _scalar(it[ck]);
          final v = f != null ? _num(it[f]) : 1;
          if (!rowOrder.contains(r)) rowOrder.add(r);
          if (!colOrder.contains(c)) colOrder.add(c);
          ((groups[r] ??= {})[c] ??= []).add(v);
        }
        return rowOrder.map((r) {
          final row = <String, dynamic>{'label': r};
          for (final c in colOrder) {
            final vs = groups[r]?[c] ?? const <num>[];
            row[c] = vs.isEmpty ? 0 : _agg(op, vs);
          }
          return row;
        }).toList();

      case 'array_first':
      case 'array_last':
      case 'array_nth':
        // One-element reads with graceful scalar passthrough — mirrors Elixir.
        {
          final st = merged[r'$state'];
          final raw = (st is Map && st.containsKey(srcKey))
              ? st[srcKey]
              : _state[srcKey];
          final dflt = spec['default'];
          if (raw == null) return dflt;
          if (raw is! List) return raw;
          if (raw.isEmpty) return dflt;
          var idx = from == 'array_first'
              ? 0
              : (from == 'array_last'
                    ? raw.length - 1
                    : _num(_resolvePath(spec['index'], merged)).truncate());
          if (idx < 0) idx += raw.length;
          if (idx < 0 || idx >= raw.length) return dflt;
          final item = raw[idx];
          final f = spec['field']?.toString();
          if (item is Map && f != null && f.isNotEmpty) {
            return item[f] ?? dflt;
          }
          return item;
        }

      case 'array_streak':
        // Consecutive-calendar-day run from log history. Mirrors Elixir:
        // dedup by day, count back from today-or-yesterday (self-decaying),
        // "longest" mode, optional group_key -> [{key, streak}].
        {
          final f = spec['date_field']?.toString() ?? 'date';
          final mode = spec['mode']?.toString();
          final gk = spec['group_key']?.toString();

          int streakOf(Iterable<dynamic> rows) {
            final days = <String>{};
            for (final it in rows) {
              if (it is Map) {
                final d = _toDate(it[f]);
                if (d != null) {
                  days.add(
                    '${d.year.toString().padLeft(4, '0')}-'
                    '${d.month.toString().padLeft(2, '0')}-'
                    '${d.day.toString().padLeft(2, '0')}',
                  );
                }
              }
            }
            if (days.isEmpty) return 0;
            final sorted = days.toList()..sort((a, b) => b.compareTo(a));
            final parsed = [for (final s0 in sorted) DateTime.parse(s0)];
            if (mode == 'longest') {
              var best = 0;
              var run = 0;
              DateTime? prev;
              for (final d in parsed) {
                run = (prev != null && prev.difference(d).inDays == 1)
                    ? run + 1
                    : 1;
                if (run > best) best = run;
                prev = d;
              }
              return best;
            }
            final now = DateTime.now();
            final today = DateTime(now.year, now.month, now.day);
            if (today.difference(parsed.first).inDays > 1) return 0;
            var run = 1;
            for (var i = 0; i + 1 < parsed.length; i++) {
              if (parsed[i].difference(parsed[i + 1]).inDays == 1) {
                run++;
              } else {
                break;
              }
            }
            return run;
          }

          // "by":"row" - the RESULT streak, consecutive ROWS at the end of the
          // list whose match_field holds match_value ("three wins in a row").
          // The day form cannot express it: same-day rows collapse, a day with
          // a win and a loss still counts, and a rest day zeroes it. Mirrors
          // Elixir's row_streak/4, order rule included.
          final byRow = spec['by']?.toString() == 'row';
          final matchField = spec['match_field']?.toString();
          final rawMatch = spec.containsKey('match_value')
              ? spec['match_value']
              : true;
          final matchValue = rawMatch is String
              ? _resolvePath(rawMatch, merged)
              : rawMatch;
          final declaredDateField = spec['date_field'];

          int rowStreakOf(Iterable<dynamic> rows) {
            final ordered = rows.whereType<Map>().toList();
            // Only a DECLARED date_field sorts; never the defaulted "date",
            // which would silently reorder rows that have no such field.
            if (declaredDateField is String && declaredDateField.isNotEmpty) {
              ordered.sort((a, b) {
                final da = _toDate(a[f]);
                final db = _toDate(b[f]);
                if (da == null) return -1;
                if (db == null) return 1;
                return da.compareTo(db);
              });
            }
            final hits = [
              for (final r in ordered)
                matchField != null &&
                    matchField.isNotEmpty &&
                    '${_scalar(r[matchField])}' == '${_scalar(matchValue)}',
            ];
            if (mode == 'longest') {
              var best = 0;
              var run = 0;
              for (final hit in hits) {
                run = hit ? run + 1 : 0;
                if (run > best) best = run;
              }
              return best;
            }
            var run = 0;
            for (var i = hits.length - 1; i >= 0; i--) {
              if (!hits[i]) break;
              run++;
            }
            return run;
          }

          int runOf(Iterable<dynamic> rows) =>
              byRow ? rowStreakOf(rows) : streakOf(rows);

          if (gk != null && gk.isNotEmpty) {
            final groups = <String, List<dynamic>>{};
            for (final it in list) {
              if (it is Map) {
                (groups['${_scalar(it[gk])}'] ??= []).add(it);
              }
            }
            return [
              for (final e in groups.entries)
                {'key': e.key, 'streak': runOf(e.value)},
            ];
          }
          return runOf(list);
        }

      case 'array_annotate_exists':
        // Relational EXISTS: flag each source row with a boolean `as` field
        // that is true when ANOTHER array holds a matching row (source_key <->
        // lookup_key), optionally narrowed by "lookup_where" clauses and/or a
        // date "window" ({"field":"paid_at","in":"this_month"}) on the lookup
        // rows. Mirrors Elixir.
        {
          final lsrc = spec['lookup_source']?.toString();
          final lkey = spec['lookup_key']?.toString();
          if (lsrc == null || lkey == null) return existing;
          final sourceKey = spec['source_key']?.toString() ?? 'id';
          final asName = spec['as']?.toString() ?? 'has_match';

          var lookupList = _asList(
            merged[r'$state'] is Map
                ? (merged[r'$state'] as Map)[lsrc] ?? _state[lsrc]
                : _state[lsrc],
          ).whereType<Map>().cast<dynamic>().toList();

          final lw = spec['lookup_where'];
          if (lw != null) {
            lookupList = _applyWhere(lookupList, {'where': lw}, merged);
          }

          final win = spec['window'];
          if (win is Map && win['field'] != null) {
            final f = win['field'].toString();
            final w = (win['in'] ?? win['window'] ?? 'this_month').toString();
            final now = DateTime.now();
            final t0 = DateTime(now.year, now.month, now.day);
            lookupList = lookupList.where((r) {
              if (r is! Map) return false;
              final d = _toDate(r[f]);
              if (d == null) return false;
              return _dateInWindow(DateTime(d.year, d.month, d.day), t0, w);
            }).toList();
          }

          final keys = <String>{
            for (final r in lookupList)
              if (r is Map) _scalar(r[lkey]).toString(),
          };

          return list.map((it) {
            if (it is Map) {
              final m = Map<String, dynamic>.from(it);
              m[asName] = keys.contains(_scalar(m[sourceKey]).toString());
              return m;
            }
            return it;
          }).toList();
        }

      case 'score_picks':
        {
          // Pick'em / prediction scoreboard in ONE derivation — the client
          // twin of the Elixir compute_derivation(score_picks). `list` is
          // already the picks (source, where-filtered by the entry). Grade each
          // pick against the answer key, group by player, return standings
          // sorted best-first: [{key, name, score, total}]. Ported so pick'em
          // boards update optimistically instead of waiting a server round-trip.
          final asrcKey = spec['answer_source']?.toString();
          final answersRaw = (mergedState is Map && mergedState.containsKey(asrcKey))
              ? mergedState[asrcKey]
              : _state[asrcKey];
          final answers = _asList(answersRaw);
          final qIdKey = (spec['question_id_key'] ?? 'id').toString();
          final answerField =
              (spec['answer_field'] ?? spec['answer_key'] ?? 'answer').toString();
          final pickQKey = (spec['pick_question_key'] ?? 'question_id').toString();
          final pickChoiceKey = (spec['pick_choice_key'] ?? 'choice').toString();
          final groupKey = (spec['group_key'] ?? 'player_id').toString();
          final nameKey = (spec['name_key'] ?? 'player_name').toString();

          // Only a question with a real answer grades anything: a pick on a
          // question with no answer (or one that is gone) counts in neither
          // the score nor the total, and a blank choice never hits. Mirrors
          // the Elixir clause (MANUAL-LIFECYCLE-AUDIT F54).
          final answerIndex = <String, String>{};
          for (final q in answers) {
            if (q is! Map) continue;
            final ans = _scalar(q[answerField]);
            if (ans.isNotEmpty) answerIndex[_scalar(q[qIdKey])] = ans;
          }

          final groups = <String, List<Map>>{};
          for (final p in list) {
            if (p is Map && answerIndex.containsKey(_scalar(p[pickQKey]))) {
              (groups[_scalar(p[groupKey])] ??= []).add(p);
            }
          }

          final rows = groups.entries.map((e) {
            final ps = e.value;
            var hits = 0;
            for (final p in ps) {
              final choice = _scalar(p[pickChoiceKey]);
              if (choice.isNotEmpty && choice == answerIndex[_scalar(p[pickQKey])]) {
                hits++;
              }
            }
            String? name;
            for (final p in ps) {
              final v = p[nameKey];
              if (v is String && v.isNotEmpty) {
                name = v;
                break;
              }
            }
            return {
              'key': e.key,
              'name': name ?? e.key,
              'score': hits,
              'total': ps.length,
            };
          }).toList();

          rows.sort((a, b) => (b['score'] as int).compareTo(a['score'] as int));
          return rows;
        }

      case 'next_occurrence':
        // Recurrence: add an ISO next-due date per row from a day-of-month
        // field ("day_field") or the day of a date field ("date_field").
        // Today counts as due today; day 31 clamps to short months. Mirrors
        // Elixir.
        {
          final asName = spec['as']?.toString() ?? 'next_date';
          final dayField = spec['day_field']?.toString();
          final dateField = spec['date_field']?.toString();
          final everyField = spec['every_days_field']?.toString();
          final now = DateTime.now();
          final t0 = DateTime(now.year, now.month, now.day);

          // INTERVAL mode — anchor + N days, rolled forward past today.
          if (everyField != null) {
            return list.map((it) {
              if (it is! Map) return it;
              final m = Map<String, dynamic>.from(it);
              final every = _num(m[everyField]).truncate();
              final anchorRaw = _toDate(m[dateField ?? 'last_done']);
              if (every <= 0 || anchorRaw == null) {
                m[asName] = null;
                return m;
              }
              final anchor = DateTime(
                anchorRaw.year,
                anchorRaw.month,
                anchorRaw.day,
              );
              var next = anchor.add(Duration(days: every));
              if (next.isBefore(t0)) {
                final behind = t0.difference(next).inDays;
                final steps = (behind + every - 1) ~/ every;
                next = next.add(Duration(days: steps * every));
              }
              m[asName] =
                  '${next.year.toString().padLeft(4, '0')}-'
                  '${next.month.toString().padLeft(2, '0')}-'
                  '${next.day.toString().padLeft(2, '0')}';
              return m;
            }).toList();
          }

          return list.map((it) {
            if (it is! Map) return it;
            final m = Map<String, dynamic>.from(it);
            int? day;
            if (dayField != null) {
              final d = _num(m[dayField]).truncate();
              if (d >= 1 && d <= 31) day = d;
            } else if (dateField != null) {
              day = _toDate(m[dateField])?.day;
            }
            if (day == null) {
              m[asName] = null;
            } else {
              var next = _clampedMonthDate(t0.year, t0.month, day);
              if (next.isBefore(t0)) {
                final y = t0.month == 12 ? t0.year + 1 : t0.year;
                final mo = t0.month == 12 ? 1 : t0.month + 1;
                next = _clampedMonthDate(y, mo, day);
              }
              m[asName] =
                  '${next.year.toString().padLeft(4, '0')}-'
                  '${next.month.toString().padLeft(2, '0')}-'
                  '${next.day.toString().padLeft(2, '0')}';
            }
            return m;
          }).toList();
        }

      case 'recurring_dates':
        // Expand each row into `count` future MONTHLY occurrences (one row per
        // month, `as` = that month's ISO date), starting at the next occurrence
        // today-or-later. Powers a Calendar that shows a due date recurring
        // across months. day 31 clamps to short months; `count` (aka `months`)
        // defaults to 12, capped at 60. Mirrors Elixir.
        {
          final asName = spec['as']?.toString() ?? 'occurrence_date';
          final dayField = spec['day_field']?.toString();
          final dateField = spec['date_field']?.toString();
          var count = _num(spec['count'] ?? spec['months'] ?? 12).truncate();
          if (count < 1) count = 1;
          if (count > 60) count = 60;
          final now = DateTime.now();
          final t0 = DateTime(now.year, now.month, now.day);
          final out = <dynamic>[];
          for (final it in list) {
            if (it is! Map) {
              out.add(it);
              continue;
            }
            final base = Map<String, dynamic>.from(it);
            int? day;
            if (dayField != null) {
              final d = _num(base[dayField]).truncate();
              if (d >= 1 && d <= 31) day = d;
            } else if (dateField != null) {
              day = _toDate(base[dateField])?.day;
            }
            if (day == null) {
              out.add(base);
              continue;
            }
            var first = _clampedMonthDate(t0.year, t0.month, day);
            if (first.isBefore(t0)) {
              final y = t0.month == 12 ? t0.year + 1 : t0.year;
              final mo = t0.month == 12 ? 1 : t0.month + 1;
              first = _clampedMonthDate(y, mo, day);
            }
            for (var k = 0; k < count; k++) {
              final total = (first.month - 1) + k;
              final y = first.year + total ~/ 12;
              final mo = (total % 12) + 1;
              final d = _clampedMonthDate(y, mo, day);
              final row = Map<String, dynamic>.from(base);
              row[asName] =
                  '${d.year.toString().padLeft(4, '0')}-'
                  '${d.month.toString().padLeft(2, '0')}-'
                  '${d.day.toString().padLeft(2, '0')}';
              out.add(row);
            }
          }
          return out;
        }

      case 'all_of':
      case 'any_of':
      case 'none_of':
        // Boolean combinators: fold a list of simple condition expressions with
        // AND / OR / NOR into one bool. Composable, no-precedence alternative to
        // &&/|| -- reference the named result from any $state-bound gate. Each
        // condition runs the same _condTrue truthiness as the server. all_of
        // over [] is false. Mirrors Elixir.
        {
          final raw = spec['conditions'];
          final conds = (raw is List ? raw : const [])
              .whereType<String>()
              .toList();
          final results = conds.map((c) => _condTrue(c, merged));
          if (from == 'all_of') {
            return conds.isNotEmpty && results.every((b) => b);
          }
          if (from == 'any_of') return results.any((b) => b);
          return !results.any((b) => b); // none_of
        }

      case 'array_map_field':
        // Per-row bucketize: add `as` = `field` mapped through a "cases" dict
        // (matched on the scalar string) or numeric "thresholds" (first hit
        // wins). Mirrors Elixir.
        {
          final field = spec['field']?.toString();
          if (field == null) return existing;
          final asName = spec['as']?.toString() ?? '${field}_mapped';
          final cases = spec['cases'];
          final thresholds = spec['thresholds'];
          final fallback = _resolvePath(spec['default'], merged);

          dynamic mapValue(dynamic v) {
            if (cases is Map) {
              final k = _scalar(v).toString();
              return cases.containsKey(k) ? cases[k] : fallback;
            }
            if (thresholds is List) {
              final n = _num(v);
              bool hit(Map t) {
                // Mirror Elixir's cond: the FIRST op present on the entry
                // decides — no fallthrough to a second op on the same entry.
                if (t['gte'] is num) return n >= (t['gte'] as num);
                if (t['gt'] is num) return n > (t['gt'] as num);
                if (t['lte'] is num) return n <= (t['lte'] as num);
                if (t['lt'] is num) return n < (t['lt'] as num);
                return false;
              }

              for (final t in thresholds) {
                if (t is Map && hit(t)) return t['value'];
              }
              return fallback;
            }
            return fallback;
          }

          return list.map((it) {
            if (it is Map) {
              final m = Map<String, dynamic>.from(it);
              m[asName] = mapValue(m[field]);
              return m;
            }
            return it;
          }).toList();
        }

      default:
        // Unknown to the client engine (e.g. a server-only derivation): keep
        // the value the server already computed instead of nulling it out.
        return existing;
    }
  }

  /// Date-window membership for `array_annotate_exists` — same closed set as
  /// array_date_filter's switch (and the Elixir date_in_window?). `dd` and `t0`
  /// must already be date-only (midnight) values.
  bool _dateInWindow(DateTime dd, DateTime t0, String window) {
    switch (window) {
      case 'today':
        return dd == t0;
      case 'past':
        return dd.isBefore(t0);
      case 'next_7_days':
        return !dd.isBefore(t0) && dd.difference(t0).inDays <= 7;
      case 'this_week':
        final monday = t0.subtract(Duration(days: t0.weekday - 1));
        final sunday = monday.add(const Duration(days: 6));
        return !dd.isBefore(monday) && !dd.isAfter(sunday);
      case 'this_month':
        return dd.year == t0.year && dd.month == t0.month;
      case 'this_year':
        return dd.year == t0.year;
      case 'last_30_days':
        return !dd.isAfter(t0) && t0.difference(dd).inDays < 30;
      default: // "upcoming" and any unknown window
        return !dd.isBefore(t0);
    }
  }

  /// The `day`-th of (year, month), clamped to the month's length (31 → Feb 28).
  DateTime _clampedMonthDate(int year, int month, int day) {
    final daysInMonth = DateTime(year, month + 1, 0).day;
    return DateTime(year, month, day > daysInMonth ? daysInMonth : day);
  }

  // Resolve a $-path (e.g. "$local.active_tag", "$local.__screen_params__.id")
  // against the merged map. Non-$ values pass through as literals.
  dynamic _resolvePath(dynamic value, Map<String, dynamic> merged) {
    if (value is! String) return value;
    if (!value.startsWith(r'$')) return value;
    // Runtime clock tokens — mirror the server's resolve_action_value so a
    // derived match_value "$today"/"$now" compares against real values here
    // too. Without this, "$today" resolved as a bare path → null → the filter
    // normalized to match-EVERYTHING while the server matched today only.
    if (value == r'$today') {
      final n = DateTime.now();
      return '${n.year.toString().padLeft(4, '0')}-'
          '${n.month.toString().padLeft(2, '0')}-'
          '${n.day.toString().padLeft(2, '0')}';
    }
    if (value == r'$now') return DateTime.now().toUtc().toIso8601String();
    final parts = value.substring(1).split('.');
    dynamic cur = merged['\$${parts.first}'];
    for (var i = 1; i < parts.length; i++) {
      if (cur is Map) {
        cur = cur[parts[i]];
      } else {
        return null;
      }
    }
    return cur;
  }

  // Resolve a value-source for client-handled actions: $action_payload[.path],
  // $local/$state/$context paths, or a literal pass-through.
  // Roots the server's resolve_action_value/3 actually resolves. Anything else
  // starting with '$' is a literal there ("$5 off", "$1,200") and must stay one
  // here too -- before this list existed, ANY leading '$' went to _resolvePath
  // and a money string came back null.
  static const _resolvableRoots = [
    r'$state.',
    r'$local.',
    r'$context.',
    r'$profile.owner.',
    r'$member.',
  ];

  dynamic _resolveActionValue(dynamic v, dynamic payload) {
    // Structures resolve element-wise, matching the executor's is_map/is_list
    // clauses. Without this a client-handled action -- update_state into
    // $local, set_local_fields -- stored a map or list of bindings RAW, and
    // because those paths return early and never reach the server, nothing
    // downstream ever corrected them.
    if (v is Map) {
      return v.map(
        (k, val) => MapEntry(k.toString(), _resolveActionValue(val, payload)),
      );
    }
    if (v is List) {
      return v.map((e) => _resolveActionValue(e, payload)).toList();
    }
    if (v is! String) return v;
    if (v == r'$action_payload') return payload;
    if (v.startsWith(r'$action_payload.')) {
      dynamic cur = payload;
      for (final p in v.substring(r'$action_payload.'.length).split('.')) {
        cur = (cur is Map) ? cur[p] : null;
      }
      return cur;
    }
    if (v == r'$now' ||
        v == r'$today' ||
        _resolvableRoots.any(v.startsWith)) {
      return _resolvePath(v, <String, dynamic>{
        ..._state,
        r'$state': {..._state, ..._derived},
        r'$local': _localState,
        r'$context': contextMap(),
      });
    }
    return v;
  }

  // Aggregate a list of numbers under a named op. Mirrors the Elixir
  // aggregate/2 used by array_group_agg / array_time_bucket.
  num _agg(String op, List<num> vs) {
    if (vs.isEmpty) return 0;
    switch (op) {
      case 'avg':
        return vs.reduce((a, b) => a + b) / vs.length;
      case 'min':
        return vs.reduce((a, b) => a < b ? a : b);
      case 'max':
        return vs.reduce((a, b) => a > b ? a : b);
      case 'count':
        return vs.length;
      default:
        return vs.reduce((a, b) => a + b);
    }
  }

  // Helpers for the deep-dive derivations. Mirror the Elixir to_int /
  // percentile_of / round_num so both engines agree.
  int _int(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? 0;
    return 0;
  }

  num _percentile(List<num> sorted, num p) {
    if (sorted.isEmpty) return 0;
    if (sorted.length == 1) return sorted.first;
    final pp = p < 0 ? 0.0 : (p > 100 ? 100.0 : p.toDouble());
    final n = sorted.length;
    final rank = pp / 100 * (n - 1);
    final lo = rank.floor();
    final frac = rank - lo;
    final a = sorted[lo];
    final b = sorted[lo + 1 < n ? lo + 1 : n - 1];
    return a + (b - a) * frac;
  }

  String _roundNum(num n) =>
      n == n.truncate() ? n.truncate().toString() : n.toStringAsFixed(1);

  // Chronologically-sortable bucket label. Week uses the same day-of-year/7
  // scheme as the Elixir bucket_key so the engines agree.
  String? _bucketKey(DateTime? d, String unit) {
    if (d == null) return null;
    String two(int n) => n.toString().padLeft(2, '0');
    switch (unit) {
      case 'month':
        return '${d.year}-${two(d.month)}';
      case 'week':
        final doy = d.difference(DateTime(d.year, 1, 1)).inDays + 1;
        final week = ((doy - 1) ~/ 7) + 1;
        return '${d.year}-W${two(week)}';
      default:
        return '${d.year}-${two(d.month)}-${two(d.day)}';
    }
  }

  // Coerce a match value to a scalar string. A record (map) matches by its
  // "id" — mirrors the Elixir scalar/1 so passing a whole record matches by id
  // on both engines.
  String _scalar(dynamic v) {
    if (v == null) return '';
    if (v is Map) return (v['id'] ?? '').toString();
    if (v is List) return '';
    return v.toString();
  }

  List<dynamic> _asList(dynamic v) => v is List ? v : const [];
  num _num(dynamic v) {
    if (v is num) return v;
    if (v is String) return num.tryParse(v) ?? 0;
    return 0;
  }

  // Parse an ISO date/datetime string to a DateTime, or null. Mirrors Elixir
  // to_date/1 — accepts full ISO or a bare YYYY-MM-DD prefix. Used by
  // array_date_filter so client and server keep the same rows.
  DateTime? _toDate(dynamic v) {
    if (v is DateTime) return v.isUtc ? v.toLocal() : v;
    if (v is! String || v.isEmpty) return null;
    final full = DateTime.tryParse(v);
    // A "$now"-stamped UTC instant must map to the VIEWER's calendar day
    // before any day-truncation ("today" windows, streaks, buckets) — without
    // toLocal(), an 8pm Chicago log read as tomorrow's date and the client
    // disagreed with both the wall clock and the (caller-anchored) server.
    // Date-only strings parse as local midnight already and pass through.
    if (full != null) return full.isUtc ? full.toLocal() : full;
    return v.length >= 10 ? DateTime.tryParse(v.substring(0, 10)) : null;
  }

  // Operator compare for array_filter ops — mirrors Elixir's compare/3 so
  // client-side filtering matches server-side exactly (eq/neq/contains for
  // strings; gt/gte/lt/lte numeric; in/between).
  bool _compare(dynamic actual, String op, dynamic expected) {
    switch (op) {
      case 'eq':
        return _scalar(actual).toLowerCase() == _scalar(expected).toLowerCase();
      case 'neq':
        return _scalar(actual).toLowerCase() != _scalar(expected).toLowerCase();
      case 'contains':
        return _scalar(
          actual,
        ).toLowerCase().contains(_scalar(expected).toLowerCase());
      case 'gt':
        return _num(actual) > _num(expected);
      case 'gte':
        return _num(actual) >= _num(expected);
      case 'lt':
        return _num(actual) < _num(expected);
      case 'lte':
        return _num(actual) <= _num(expected);
      case 'in':
        return expected is List &&
            expected.any(
              (e) => _scalar(e).toLowerCase() == _scalar(actual).toLowerCase(),
            );
      case 'between':
        return expected is List &&
            expected.length == 2 &&
            _num(actual) >= _num(expected[0]) &&
            _num(actual) <= _num(expected[1]);
      default:
        return false;
    }
  }

  DateTime? _parseDate(dynamic v) {
    if (v is String && v.isNotEmpty) return DateTime.tryParse(v);
    return null;
  }

  // Minimal arithmetic/comparison expression evaluator for derived `compute`
  // keys — same closed grammar the Elixir ExpressionValidator allows:
  // $paths, numbers, "strings", + - * / %, comparisons, ==/!=, parens.
  // Returns num, bool, or null. Kept small and total (never throws).
  dynamic _evalExpression(String? expr, Map<String, dynamic> merged) {
    if (expr == null || expr.trim().isEmpty) return null;
    try {
      final tokens = _tokenize(expr, merged);
      final p = _ExprParser(tokens);
      final v = p.parseExpression();
      return p.atEnd ? v : null;
    } catch (_) {
      return null;
    }
  }

  // Truthiness of ONE condition expression, matched to the server's
  // evaluate_condition: a comparison yields a bool; a number is true when != 0;
  // a resolved value is true unless null / "" / "0" / "false" / "null" / empty.
  // Used by the all_of / any_of / none_of combinators.
  bool _condTrue(String expr, Map<String, dynamic> merged) {
    final v = _evalExpression(expr, merged);
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v == null) return false;
    if (v is String) {
      final s = v.trim().toLowerCase();
      return s.isNotEmpty && s != '0' && s != 'false' && s != 'null';
    }
    if (v is Iterable) return v.isNotEmpty;
    if (v is Map) return v.isNotEmpty;
    return true;
  }

  List<_Tok> _tokenize(String expr, Map<String, dynamic> merged) {
    final toks = <_Tok>[];
    int i = 0;
    while (i < expr.length) {
      final c = expr[i];
      if (c == ' ') {
        i++;
        continue;
      }
      if (c == '"' || c == "'") {
        final end = expr.indexOf(c, i + 1);
        final str = end == -1
            ? expr.substring(i + 1)
            : expr.substring(i + 1, end);
        toks.add(_Tok('val', str));
        i = end == -1 ? expr.length : end + 1;
      } else if (c == r'$') {
        // Never capture a trailing dot (sentence/typo punctuation) — parity
        // with the server's inject path regexes and StateResolver.
        final m = RegExp(
          r'^\$[a-zA-Z_]\w*(?:\.\w+)*',
        ).firstMatch(expr.substring(i));
        final path = m?.group(0) ?? c;
        toks.add(_Tok('val', _resolvePath(path, merged)));
        i += path.length;
      } else if (RegExp(r'[0-9.]').hasMatch(c)) {
        final m = RegExp(r'^[0-9.]+').firstMatch(expr.substring(i))!;
        toks.add(_Tok('val', num.tryParse(m.group(0)!) ?? 0));
        i += m.group(0)!.length;
      } else {
        // Multi-char operators first. && and || are real tokens: dropping
        // them (the old behavior) left "a > 0 && b > 0" tokenized as two
        // adjacent expressions, so the parse failed atEnd and the whole
        // field evaluated null — a row_compute boolean guard silently
        // vanished on the client while the server computed it fine.
        final two = i + 1 < expr.length ? expr.substring(i, i + 2) : '';
        if (['==', '!=', '>=', '<=', '&&', '||'].contains(two)) {
          toks.add(_Tok('op', two));
          i += 2;
        } else if ('+-*/%<>'.contains(c) || c == '(' || c == ')') {
          toks.add(_Tok(c == '(' || c == ')' ? c : 'op', c));
          i++;
        } else {
          i++; // skip anything unexpected
        }
      }
    }
    return toks;
  }

  /// Returns true when the action deleted collection rows the server stashed
  /// for undo — the host then offers an Undo snackbar (undoLastDelete).
  // Monotonic per-session counter feeding the idempotency id below.
  int _dispatchSeq = 0;

  // ==========================================================================
  // SCREEN HISTORY — the platform's back guarantee
  // ==========================================================================
  //
  // A screen change is a $local key swap, not a route push (see `navigate`
  // below), so there is no Navigator stack to pop and nothing ever recorded
  // where you came from. A build with no top-level `nav`, navigating to a
  // screen that isn't present:"sheet", was therefore a ONE-WAY DOOR — and the
  // only intended exit, PageHeader's `back`, is authored per screen and easy to
  // omit. The trail lives in $local next to __screen__ so the renderer can read
  // it as $local.__screen_stack__ with no new plumbing, and so it survives a
  // reconnect exactly like the current screen does.
  static const int _screenHistoryMax = 12;

  /// Is this screen one of the app's top-level nav destinations?
  ///
  /// Arriving at one is a RESET, not a drill-down: the nav is already the way
  /// back, so recording history there would put a redundant "Back" on every tab
  /// and grow a trail nobody asked for.
  bool _isNavDestination(String screen) {
    final nav = _ast?['nav'];
    if (nav is! Map) return false;
    final items = nav['items'];
    if (items is! List) return false;
    return items.any(
      (i) => i is Map && i['screen']?.toString() == screen,
    );
  }

  void _setScreen(String next, Map<String, dynamic> params) {
    final current = _localState['__screen__'];
    final raw = _localState['__screen_stack__'];
    final stack = raw is List ? raw.whereType<String>().toList() : <String>[];

    if (_isNavDestination(next)) {
      _localState['__screen_stack__'] = <String>[];
    } else if (current is String && current.isNotEmpty && current != next) {
      final seen = stack.indexOf(next);
      if (seen >= 0) {
        // Returning somewhere already in the trail UNWINDS to it rather than
        // growing a loop — A -> B -> A -> B would otherwise never terminate.
        _localState['__screen_stack__'] = stack.sublist(0, seen);
      } else {
        stack.add(current);
        if (stack.length > _screenHistoryMax) {
          stack.removeRange(0, stack.length - _screenHistoryMax);
        }
        _localState['__screen_stack__'] = stack;
      }
    }

    _localState['__screen__'] = next;
    _localState['__screen_params__'] = params;
  }

  /// Step back one screen. False when there is nowhere to go, so the caller can
  /// fall through to whatever the host does with an unhandled back.
  bool popScreen() {
    final raw = _localState['__screen_stack__'];
    final stack = raw is List ? raw.whereType<String>().toList() : <String>[];
    if (stack.isEmpty) return false;
    final prev = stack.removeLast();
    _localState['__screen_stack__'] = stack;
    _localState['__screen__'] = prev;
    _localState['__screen_params__'] = <String, dynamic>{};
    _recomputeDerived();
    notifyListeners();
    return true;
  }

  /// Direct client-local screen switch. Powers the Edit-Mode screen switcher
  /// (on narrow viewports the app's bottom nav is suppressed under the edit
  /// dock, so navigation moves into the edit chrome).
  void goToScreen(String screen) {
    if (screen.isEmpty) return;
    // Through _setScreen like every other hop. Jumping via the edit switcher
    // used to leave __screen_stack__ untouched, so the trail described a route
    // the owner had not taken and back popped somewhere unrelated.
    _setScreen(screen, <String, dynamic>{});
    _recomputeDerived();
    notifyListeners();
  }

  /// AUDIENCE SURFACE resolution (Phase 2). Non-owners receive an already
  /// resolved tree (no "audiences" key) so this is a pass-through; the owner's
  /// full document resolves by [audience] (the editor tab) or the viewer tier,
  /// with the linked chain (absent fork -> base tree).
  Map<String, dynamic>? resolveSurface(
    Map<String, dynamic>? ast, {
    String? audience,
  }) {
    if (ast == null) return null;
    final audiences = ast['audiences'];
    if (audiences is! Map || audiences.isEmpty) return ast;
    // PRIVATE SURFACE: tier-driven resolution still falls owners onto the base
    // tree (an owner's default viewerTier must not silently land on the private
    // fork). The owner reaches it only via an EXPLICIT audience:'private'.
    final tier =
        audience ?? (viewerTier == 'private' ? 'internal' : viewerTier);
    if ((tier == 'private' || tier == 'external') && audiences[tier] is Map) {
      return _normalizeMap(audiences[tier]);
    }
    final base = Map<String, dynamic>.from(ast);
    base.remove('audiences');
    return base;
  }

  // The baked seed state of a surface's tree — the cold-cache fallback a
  // surface switch renders until the server's authoritative state lands.
  // Carries the _cN text seeds, so it paints real content instead of blanking.
  Map<String, dynamic>? _seedStateFor(String tab) {
    final tree = resolveSurface(_ast, audience: tab == 'internal' ? null : tab);
    final seeds = tree?['state'];
    return seeds is Map ? _normalizeMap(seeds) : null;
  }

  // A DRAFT'S NEW WORDS (journey 10, Oct 1 2026). A block added in edit mode
  // seeds its words into the draft tree's state (fresh `_c` keys), and the
  // reply carries the tree, not the state – so a Big header drew "Tap to
  // edit" three times where "You're invited", "Headline" and its line should
  // have been. The tree's keys the event's state doesn't have yet join it, as
  // the server's join does (`Support.draft_defaults`); a key the state
  // already holds is never overwritten.
  void _adoptTreeSeeds() {
    final seeds = _seedStateFor(_activeSurfaceNs);
    if (seeds == null || seeds.isEmpty) return;
    final missing = seeds.keys.where((k) => !_state.containsKey(k)).toList();
    if (missing.isEmpty) return;
    _state = {..._state, for (final k in missing) k: seeds[k]};
  }

  /// A draft tree arriving as `draftNodeOp`'s reply and `draft_updated` apply
  /// it – for the test of [_adoptTreeSeeds].
  @visibleForTesting
  void adoptDraftTreeForTest(Map<String, dynamic> ast) {
    _ast = _normalizeMap(ast);
    _adoptTreeSeeds();
  }

  Future<bool> dispatchAction(
    String actionId, {
    dynamic payload,
    String? dispatchId,
    // Editor audience tab (owner only): resolves the action from — and asks
    // the server to execute against — that surface's tree.
    String? audience,
  }) async {
    final action = resolveSurface(_ast, audience: audience)?['actions']?[actionId];

    // Navigation — client-local screen switch. Like input/tab state, the active
    // screen is per-device $local and never hits the server. Writes the reserved
    // __screen__ key (and __screen_params__ for any passed params).
    if (action != null && action['type'] == 'navigate') {
      final screen = action['screen']?.toString();
      if (screen != null && screen.isNotEmpty) {
        // Params are RESOLVED, mirroring the executor's navigate clause
        // (`resolve_action_value(action["params"] || %{}, …)`). The client used
        // to take them raw and demand a literal Map, so the natural
        //   {"type":"navigate","screen":"edit","params":"$action_payload"}
        // — which works server-side — silently produced {} here, because the
        // client short-circuits navigate and never reaches the server. An edit
        // sheet opened that way got an empty record: no prefill, and on submit
        // no `id`, so the collection_update matched nothing and the save
        // vanished. Two shapes, resolved differently:
        //   "params": "$action_payload"          -> resolve once, expect a Map
        //   "params": {"id": "$action_payload.id"} -> resolve each VALUE
        // (Never both: re-resolving the values of an already-resolved record
        // would corrupt any datum that happens to start with "$".)
        final rawParams = action['params'];
        var paramsMap = <String, dynamic>{};
        if (rawParams is String) {
          final resolved = _resolveActionValue(rawParams, payload);
          if (resolved is Map) {
            paramsMap = resolved.map((k, v) => MapEntry(k.toString(), v));
          }
        } else if (rawParams is Map) {
          paramsMap = rawParams.map(
            (k, v) => MapEntry(k.toString(), _resolveActionValue(v, payload)),
          );
        }
        // present:"sheet" → host mounts an overlay; skip the in-place swap.
        if (!_routeAsSheet(screen, paramsMap)) {
          _setScreen(screen, paramsMap);
          _recomputeDerived();
          notifyListeners();
        }
      }
      return false;
    }

    // Local-only state mutation (e.g. tab switch) — never hits the server.
    //
    // value_source goes through _resolveActionValue, exactly like the
    // set_local_fields clause below. It used to special-case only the literal
    // $action_payload and store everything else RAW, so
    //   {"type":"update_state","target":"$local.a","value_source":"$local.b"}
    // wrote the seven-character string "$local.b" into the field and the bound
    // input rendered it verbatim. Any $path source was silently broken; the
    // divergence from set_local_fields six lines down was the whole bug.
    //
    // `value` stays a literal pass-through, mirroring the executor's two
    // clauses (value_source = resolved, value = as-written).
    if (action != null && action['type'] == 'update_state') {
      final target = action['target'] as String?;
      if (target != null && target.startsWith(r'$local.')) {
        final key = target.replaceFirst(r'$local.', '');
        final val = action.containsKey('value_source')
            ? _resolveActionValue(action['value_source'], payload)
            : action['value'];
        // Writing the reserved screen key IS navigation — same trail rules as
        // a `navigate` action, so back keeps working after one.
        if (key == '__screen__' && val is String && val.isNotEmpty) {
          if (!_routeAsSheet(val, <String, dynamic>{})) {
            _setScreen(val, <String, dynamic>{});
          }
        } else {
          _localState[key] = val;
        }
        _recomputeDerived();
        notifyListeners();
        return false;
      }
    }

    // Multi-field local write — the missing half of CRUD (editing). Copies
    // several values into $local at once (typically a record's fields, so an
    // edit form opens pre-filled) and optionally switches screens. Pure
    // client/$local + navigation, exactly like navigate / update_state above.
    if (action != null && action['type'] == 'set_local_fields') {
      final fields = action['fields'];
      if (fields is Map) {
        fields.forEach((k, v) {
          final key = k.toString();
          final val = _resolveActionValue(v, payload);
          // A "__screen__" field is navigation smuggled into a field write;
          // route it so the trail is maintained (then_navigate below is the
          // canonical spelling, but both must behave identically).
          if (key == '__screen__' && val is String && val.isNotEmpty) {
            if (!_routeAsSheet(val, <String, dynamic>{})) {
              _setScreen(val, <String, dynamic>{});
            }
          } else {
            _localState[key] = val;
          }
        });
      }
      final nav = action['then_navigate'];
      if (nav is String && nav.isNotEmpty) {
        // A present:"sheet" target (a prefilled detail/edit form) opens as an
        // overlay; anything else swaps in place. The $local fields set above are
        // already in place, so the sheet reads its prefill.
        if (!_routeAsSheet(nav, <String, dynamic>{})) {
          _setScreen(nav, <String, dynamic>{});
        }
      }
      _recomputeDerived();
      notifyListeners();
      return false;
    }

    // External link — open_url opens an http(s) URL in an in-app browser
    // (news/article source links). Purely client-side, like navigate; never hits
    // the server. The URL comes from action["url"] (often "$action_payload") or
    // straight from the payload the component resolved in row context. Sanitized
    // to http(s) in openExternalUrl; a failed launch surfaces a toast.
    if (action != null && action['type'] == 'open_url') {
      final raw = action['url'] != null
          ? _resolveActionValue(action['url'], payload)
          : payload;
      final ok = await openExternalUrl(raw?.toString() ?? '');
      if (!ok) {
        _pendingEffects.add({
          'type': 'toast',
          'message': "Couldn't open link",
          'variant': 'warning',
        });
        notifyListeners();
      }
      return false;
    }

    // UX-AUDIT-9 H2 — A CALLED-OFF EVENT TAKES NO MORE ACTIONS FROM GUESTS.
    // The server refuses these too (`authorize_called_off`), and it has to:
    // this is a courtesy, not the gate. What it buys is the right words
    // instantly instead of a round trip that comes back with a refusal, on
    // every generated control in every app, from one place.
    //
    // BELOW the client-local branches on purpose. Navigating the page, opening
    // a link and switching a tab are how a guest reads what happened, and a
    // cancellation is the moment they are most likely to want to. Only the
    // half that commits something is stopped. Hosts are exempt — they may be
    // the ones fixing it.
    if (isCancelled && !isHost) {
      _pendingEffects.add({
        'type': 'toast',
        'message': 'This event was called off.',
        'variant': 'warning',
      });
      notifyListeners();
      return false;
    }

    if (!_joined) {
      debugPrint('BuildChannel($buildId): dispatch before join, ignoring');
      return false;
    }

    // Idempotency: one stable id per intent. The auto-retry below reuses it so the
    // server dedups a re-send instead of double-executing (a duplicate booking or
    // order). A fresh tap gets a fresh id.
    final id =
        dispatchId ??
        'd${DateTime.now().microsecondsSinceEpoch}_${_dispatchSeq++}';

    final push = _channel!.push('dispatch_action', {
      'action_id': actionId,
      'payload': payload,
      'local_state': _localState,
      'dispatch_id': id,
      if (audience != null) 'audience': audience,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        final navigated = _absorbDispatchReply(body);
        // Only when the action didn't already route: a navigate effect goes
        // through _routeAsSheet, which dismisses on its own, and a second pop
        // would take the parent route with it.
        if (!navigated) _maybeCloseSheetAfter(actionId);
        _recomputeDerived();
        notifyListeners();
        return body['undoable'] == true;
      } else {
        // Server rejected it (forbidden / rate-limited / not found). Surface the
        // message instead of swallowing it (L2).
        final m = _normalizeMap(reply.response);
        _pendingEffects.add({
          'type': 'toast',
          'message': (m['message'] as String?) ?? "That didn't go through.",
          'variant': 'warning',
        });
        notifyListeners();
        debugPrint('dispatch_action failed: ${reply.response}');
      }
    } catch (e) {
      // Timeout / socket blip: the server may have committed but the ack was lost.
      // Retry ONCE with the SAME id — the server dedups if it already ran, or
      // executes if it didn't, so a dropped ack can't become a double-submit.
      if (dispatchId == null) {
        await Future.delayed(const Duration(milliseconds: 600));
        return dispatchAction(
          actionId,
          payload: payload,
          dispatchId: id,
          audience: audience,
        );
      }
      // Second failure: stop retrying and tell the user (no silent swallow).
      _pendingEffects.add({
        'type': 'toast',
        'message':
            "That didn't go through – check your connection and try again.",
        'variant': 'warning',
      });
      notifyListeners();
      debugPrint('dispatch_action error (after retry): $e');
    }
    return false;
  }

  /// What a tapped action's reply carries – the state, this client's own
  /// `$local` writes and the effects, which travel in the reply only – read
  /// in one place, for [dispatchAction] and the contract test. True when an
  /// effect already navigated.
  bool _absorbDispatchReply(Map<String, dynamic> body) {
    _state = _normalizeMap(body['state']);
    // The host's typed words, staged for Save in their edit session (walk,
    // Journeys 12–13): the Save bar wakes exactly as for any other edit.
    if (body['draft'] is Map) {
      _draftActive = true;
      _draftHasChanges = true;
      _draftCanUndo = true;
      _draftCanRedo = false;
      _draftTouchedAt = DateTime.now();
    }
    // $local writes made by server-executed steps come back targeted at
    // this client only (they're per-client, never shared state).
    final localUpdates = body['local_updates'];
    if (localUpdates is Map) {
      localUpdates.forEach((k, v) {
        _localState[k.toString()] = v;
      });
    }
    final effects = (body['effects'] as List?) ?? [];
    var navigated = false;
    for (final e in effects) {
      final m = _normalizeMap(e);
      if (_applyControlEffect(m)) {
        navigated = true;
        continue;
      }
      _pendingEffects.add(m);
    }
    return navigated;
  }

  @visibleForTesting
  void absorbDispatchReplyForTest(Map<String, dynamic> reply) {
    _absorbDispatchReply(_normalizeMap(reply));
    _recomputeDerived();
  }

  /// SERVER-AUTHORITATIVE game move (events pivot, Phase 3): the renderer's
  /// bound TicTacToe/ConnectFour boards ask the server to apply a move —
  /// seats, turns, legality, and wins are decided there — instead of
  /// pushing a client-computed board through update_input. Returns the
  /// winner ('' while play continues, 'X'/'O'/'draw' exactly when THIS move
  /// ended the game — the caller fires the authored winner action off that)
  /// or null on failure; rejections surface as toasts.
  Future<String?> gameMove(
    String bind,
    String game,
    Map<String, dynamic> move,
  ) async {
    if (!_joined || _channel == null) return null;
    final push = _channel!.push('game_move', {
      'bind': bind,
      'game': game,
      'move': move,
    });
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        _state = _normalizeMap(body['state']);
        _recomputeDerived();
        notifyListeners();
        return body['winner']?.toString() ?? '';
      }
      final m = _normalizeMap(reply.response);
      _pendingEffects.add({
        'type': 'toast',
        'message': (m['message'] as String?) ?? "That didn't go through.",
        'variant': 'warning',
      });
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('game_move error: $e');
      return null;
    }
  }

  Future<void> updateInput(String bind, dynamic value) async {
    // Local writes: an explicit $local.* bind, OR the synthetic per-client
    // app-shell keys the NavBar emits BARE (__screen__ / __screen_params__).
    // Without the bare-key case, tapping a top-level nav tab pushed a bare key
    // to the server and the active screen never changed — the nav looked dead.
    if (bind.startsWith(r'$local.') ||
        bind == '__screen__' ||
        bind == '__screen_params__') {
      final key = bind.startsWith(r'$local.')
          ? bind.replaceFirst(r'$local.', '')
          : bind;
      // A screen change is navigation, not an input write: route it through
      // _setScreen so Tile / NavBar destinations push the back trail like
      // every other hop. (Top-level nav items intentionally RESET the trail —
      // _setScreen already encodes that rule; writing the key bare skipped it.)
      if (key == '__screen__' && value is String && value.isNotEmpty) {
        _setScreen(value, <String, dynamic>{});
        _recomputeDerived();
        notifyListeners();
        return;
      }
      _localState[key] = value;
      _recomputeDerived();
      notifyListeners();
      return;
    }

    if (!_joined) return;

    final push = _channel!.push('update_input', {'bind': bind, 'value': value});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        _state = _normalizeMap(body['state']);
        _recomputeDerived();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('update_input error: $e');
    }
  }

  /// Owner-only durable write for owner-fillable content (e.g. a VideoEmbed's
  /// video URL). Goes through the server's gated `update_owner_field` so a viewer
  /// can't overwrite it — unlike the open `update_input`. The server also reclaims
  /// a replaced Stream video.
  Future<void> updateOwnerField(String key, dynamic value) async {
    if (!_joined || _channel == null) return;
    try {
      final reply = await _channel!
          .push('update_owner_field', {'key': key, 'value': value})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        _state = _normalizeMap(body['state']);
        // During a draft session the write was staged, not published — arm
        // the exit confirmation.
        if (body['draft'] is Map) {
          _draftActive = true;
          _draftHasChanges = true;
          _draftCanUndo = true;
          _draftCanRedo = false;
          _draftTouchedAt = DateTime.now();
        }
        _recomputeDerived();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('update_owner_field error: $e');
    }
  }

  /// Owner edit-mode collection edit (Tier 2.5): insert / delete / set_field on a
  /// collection-backed list row. Server runs the mutation + auto-refresh and
  /// returns the refreshed state. Returns true when a delete stashed rows for
  /// undo (the host then offers an Undo snackbar).
  Future<bool> ownerCollectionOp(Map<String, dynamic> payload) async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('owner_collection_op', payload)
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return body['undoable'] == true;
      }
      return false;
    } catch (e) {
      debugPrint('owner_collection_op error: $e');
      return false;
    }
  }

  /// Currently component add: the server resolves REAL cover art for the
  /// {kind, title} entry and appends it to the bound $state array. Owner-only
  /// (server-gated); returns an error message or null on success.
  Future<String?> currentlyAdd(String key, String kind, String title) async {
    if (!_joined || _channel == null) return 'Not connected';
    try {
      final reply = await _channel!
          .push('currently_add', {'key': key, 'kind': kind, 'title': title}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) {
        final body = _normalizeMap(reply.response);
        return body['message']?.toString() ?? 'Could not add';
      }
      final body = _normalizeMap(reply.response);
      if (body['state'] is Map) {
        _state = _normalizeMap(body['state']);
        if (body['draft'] is Map) {
          _draftActive = true;
          _draftHasChanges = true;
          _draftCanUndo = true;
          _draftCanRedo = false;
          _draftTouchedAt = DateTime.now();
        }
        _recomputeDerived();
        notifyListeners();
      }
      return null;
    } catch (e) {
      debugPrint('currently_add error: $e');
      return 'Could not add – try again.';
    }
  }

  /// Resolve a pasted media link (or a typed song name) server-side and store
  /// the resulting reference on [key]. Backs MediaCard's owner add flow.
  ///
  /// The 20s timeout is longer than currentlyAdd's on purpose: this can chain
  /// two upstream lookups (a provider oEmbed, then iTunes for the artwork and
  /// the playable preview) before it replies.
  Future<String?> resolveMediaLink(String key, String input, String hint) async {
    if (!_joined || _channel == null) return 'Not connected';
    try {
      final reply = await _channel!
          .push('media_link_resolve', {'key': key, 'input': input, 'hint': hint}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (!reply.isOk) {
        final body = _normalizeMap(reply.response);
        return body['message']?.toString() ?? 'Could not add that link';
      }
      final body = _normalizeMap(reply.response);
      if (body['state'] is Map) {
        _state = _normalizeMap(body['state']);
        // A write during an edit session was STAGED, not published — arm the
        // exit confirmation, same as updateOwnerField and currentlyAdd.
        if (body['draft'] is Map) {
          _draftActive = true;
          _draftHasChanges = true;
          _draftCanUndo = true;
          _draftCanRedo = false;
          _draftTouchedAt = DateTime.now();
        }
        _recomputeDerived();
        notifyListeners();
      }
      return null;
    } catch (e) {
      debugPrint('media_link_resolve error: $e');
      return 'Could not add that link – try again.';
    }
  }

  /// UNDO the most recent delete (server-stashed rows, ~30s window). Applies
  /// the refreshed state on success.
  Future<bool> undoLastDelete() async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('undo_last_delete', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('undo_last_delete error: $e');
      return false;
    }
  }

  /// Sign the page's guestbook (Guestbook component). Open to any joined
  /// member — the server stamps identity (created_by + display name) and
  /// caps length, so the renderer sends only the text. Returns true when the
  /// entry landed.
  /// Ask a question through a QABox. Server-side: allowlisted collection,
  /// identity stamped, rate-limited, lands pending until the owner answers.
  Future<bool> qaSubmit(String collection, String question) async {
    lastRsvpErrorCode = null;
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('qa_submit', {'collection': collection, 'question': question})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return true;
      }
      // name_required (owner, Sep 25 2026): a question box that is not
      // anonymous asks a link guest's name.
      lastRsvpErrorCode = _normalizeMap(reply.response)['code']?.toString();
      return false;
    } catch (e) {
      debugPrint('qa_submit error: $e');
      return false;
    }
  }

  Future<bool> guestbookSign(String collection, String text) async {
    lastRsvpErrorCode = null;
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('guestbook_sign', {'collection': collection, 'text': text})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return true;
      }
      // sign_in_required (owner, Sep 25 2026): a guestbook entry takes an
      // account; a sticker takes nothing.
      lastRsvpErrorCode = _normalizeMap(reply.response)['code']?.toString();
      return false;
    } catch (e) {
      debugPrint('guestbook_sign error: $e');
      return false;
    }
  }

  /// Remove one sticker from a StickerWall. Authorization is server-side: the
  /// owner may remove any sticker, anyone else only their own (created_by).
  /// Returns true when a row was stashed for undo (the host offers an Undo
  /// snackbar), mirroring ownerCollectionOp's contract.
  /// CRUD-PLAN §4D — a host's add / change / remove on a host-decided list
  /// (Agenda, Checklist, SlotBoard, DatePoll dates), addressed by the block's
  /// nid. The server decides which list and which columns; this carries the
  /// payload. Returns null when it landed, else a user-facing message.
  Future<String?> hostListOp(Map<String, dynamic> payload) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('host_list_op', payload)
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        _absorbHostListReply(body);
        return null;
      }
      return body['message']?.toString() ?? "Couldn't save that.";
    } catch (e) {
      debugPrint('host_list_op error: $e');
      return "Couldn't save that.";
    }
  }

  void _absorbHostListReply(Map<String, dynamic> body) {
    if (body['state'] is Map) {
      _state = _normalizeMap(body['state']);
      _recomputeDerived();
    }
    // In Make it yours the edit waits for Save (`Draft.put_list_op/2`): arm
    // Save and the leave confirmation, as an owner-field write does.
    // MANUAL-LIFECYCLE-AUDIT F33: rows added on a clean page left Save grey,
    // and leaving would have thrown the staged rows away.
    if (body['staged'] == true) {
      _draftActive = true;
      _draftHasChanges = true;
      _draftCanUndo = true;
      _draftCanRedo = false;
      _draftTouchedAt = DateTime.now();
    }
    notifyListeners();
  }

  @visibleForTesting
  void absorbHostListReplyForTest(Map<String, dynamic> body) => _absorbHostListReply(_normalizeMap(body));

  Future<bool> stickerRemove(String collection, String id) async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('sticker_remove', {'collection': collection, 'id': id})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return body['undoable'] == true;
      }
      return false;
    } catch (e) {
      debugPrint('sticker_remove error: $e');
      return false;
    }
  }

  /// Submit a review (Reviews component). Open to any joined member — the
  /// server stamps identity (created_by + display name), clamps stars to
  /// 1..5, caps length, and rate-guards, so the renderer sends only the
  /// caller's stars + text. Returns null when the review landed, or a
  /// user-facing error message.
  Future<String?> reviewSubmit(String collection, int stars, String text) async {
    lastRsvpErrorCode = null;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('review_submit', {
            'collection': collection,
            'stars': stars,
            'text': text,
          })
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return null;
      }
      final err = _normalizeMap(reply.response);
      // sign_in_required (owner, Sep 25 2026): a review takes an account.
      lastRsvpErrorCode = err['code']?.toString();
      return err['message']?.toString() ?? "Couldn't post the review.";
    } catch (e) {
      debugPrint('review_submit error: $e');
      return "Couldn't post the review.";
    }
  }

  /// Join a waitlist (Waitlist component). The server stamps identity and
  /// customer_token and enforces one spot per person (unique_by), so the
  /// renderer sends only the optional note. Returns null on success, or a
  /// user-facing error message.
  Future<String?> waitlistJoin(String collection, String note, {List<int>? days, Map<String, dynamic>? party}) async {
    lastRsvpErrorCode = null;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          // DAYS-AND-SLOTS-PLAN §A2: [days] waits for those full days only.
          .push('waitlist_join', {
            'collection': collection,
            'note': note,
            if (days != null && days.isNotEmpty) 'days': days,
            // F95: who they were bringing, so the line seats the party whole.
            if (party != null) 'party': party,
          })
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return null;
      }
      final err = _normalizeMap(reply.response);
      // Same codes as the RSVP (name_required / email_required): the
      // platform intent handler runs the same prompts.
      lastRsvpErrorCode = err['code']?.toString();
      return err['message']?.toString() ?? "Couldn't join the waitlist.";
    } catch (e) {
      debugPrint('waitlist_join error: $e');
      return "Couldn't join the waitlist.";
    }
  }

  /// Leave a waitlist — the caller's OWN row only (own_only server-side; the
  /// owner works the list through ownerCollectionOp instead). Returns true
  /// when the row was removed.
  Future<bool> waitlistLeave(String collection, String id) async {
    if (!_joined || _channel == null) return false;
    try {
      final reply = await _channel!
          .push('waitlist_leave', {'collection': collection, 'id': id})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('waitlist_leave error: $e');
      return false;
    }
  }

  /// DatePoll vote toggle (events pivot, "tbd" pages) — one vote per person
  /// per date, identity stamped server-side. Returns null on success or a
  /// user-facing error line.
  Future<String?> datePollVote(String collection, String date, bool on) async {
    lastRsvpErrorCode = null;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('date_poll_vote', {
            'collection': collection,
            'date': date,
            'on': on,
          })
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        return null;
      }
      final err = _normalizeMap(reply.response);
      // name_required / email_required (owner, Sep 25 2026): a vote asks what
      // a "going" asks – the voter hears the day that is picked.
      lastRsvpErrorCode = err['code']?.toString();
      return err['message']?.toString() ?? "Couldn't record your vote.";
    } catch (e) {
      debugPrint('date_poll_vote error: $e');
      return "Couldn't record your vote.";
    }
  }

  void _onHostThreadChanged(Map<String, dynamic> payload) {
    final key = payload['member_key']?.toString();
    // A fresh value every time, so the same thread moving twice still fires.
    hostThreadChanged.value = null;
    hostThreadChanged.value = key;
    // MESSAGES-PLAN: a guest's private line lives in Messages → Guests, not on
    // the desk, so a host re-reads the Guests list (and its badge) instead.
    if (isHost) hostThreads();
  }

  @visibleForTesting
  void onHostThreadChangedForTest(Map<String, dynamic> payload) => _onHostThreadChanged(payload);

  void _onRsvpChanged(dynamic message) {
    try {
      final payload = _normalizeMap(message.payload);
      if (payload['build'] is Map) _build = _normalizeMap(payload['build']);
      if (payload['rsvp'] is Map) {
        rsvp = _normalizeMap(payload['rsvp']);
        notifyListeners();
        rsvpChanged.value++;
        // The owner's desk badge follows the answers.
        if (desk != null) hostDesk();
      }
    } catch (e) {
      debugPrint('rsvp_changed parse error: $e');
    }
  }

  // ── HOST-PLAN §1: the RSVP primitive ──────────────────────────────────────

  /// Answer for yourself: status ∈ going | maybe | no | clear. Returns null on
  /// success or a user-facing error line. Error codes ride [lastRsvpErrorCode]
  /// so the screen can open the name prompt on "name_required". A "going"
  /// reply carries the .ics link in [lastRsvpIcsUrl] (offer Add to calendar).
  String? lastRsvpErrorCode;
  String? lastRsvpIcsUrl;

  /// UX-AUDIT H3: WHY the last join failed, for the guest screen to say the
  /// right thing — 'offline' (no answer: bad signal, a dropped socket),
  /// 'closed' (the server said this viewer may not open it), 'error' (the
  /// server refused for a reason that is ours, not theirs). Null on success.
  String? joinFailure;

  /// UX-AUDIT M1: the answer's approval as the server settled it —
  /// 'pending' while the host has not let this guest in yet (no seat, no
  /// calendar link), else null / 'approved'.
  String? lastRsvpApproval;

  /// A GOING IS A GOING (owner, Oct 2 2026): the answer was saved, and the
  /// server has no email for this guest – the app may ask once, optionally.
  bool lastRsvpAskEmail = false;

  Future<String?> rsvpSet(
    String status, {
    // UX-AUDIT-5 H2: null = the caller chose no party size, so the stored
    // one stands. A default of 0 here reset a +2 to +0 on every answer that
    // did not carry the step's own number.
    int? plusOnes,
    String? note,
    Map<String, dynamic>? needs,
    bool remember = false,
    String? item,
    String? transport,
    int spareSeats = 0,
    Map<String, dynamic>? answers,
    List<String>? guests,
    bool? every,
    List<int>? days,
    bool? shareTransport,
    String? mode,
    // UX-AUDIT-6 M1: the plus-ones who left an email – `[{name, email}]`.
    // Absent leaves them as they were.
    List<Map<String, String>>? companions,
    // TEAMS: the team's name, from a team RSVP's Going step. Absent leaves it.
    String? team,
  }) async {
    return _rsvpPush('rsvp_set', {
      if (team != null) 'team': team,
      if (companions != null) 'companions': companions,
      // P2P-PLAN §2: lift-sharing consent, from the guest's own Going step
      // only (the server ignores it on a host's write). Absent = unchanged.
      if (shareTransport != null) 'share_transport': shareTransport,
      // VIRTUAL-PLAN §M4: in person or online, on a hybrid event. Absent =
      // unchanged, so a Maybe never wipes it.
      if (mode != null) 'mode': mode,
      // MULTIDAY-PLAN §4: day numbers of a several-day event. Absent leaves
      // the stored pick alone.
      if (days != null) 'days': days,
      // UX-AUDIT-3 M6: "every week" on a series. Absent leaves it as it was.
      if (every != null) 'every': every,
      'status': status,
      if (plusOnes != null) 'plus_ones': plusOnes,
      if (note != null) 'note': note,
      // ROUNDS-PLAN (sessions): the session this answer is for.
      if (item != null && item.isNotEmpty) 'item': item,
      // CARE-PLAN §1: the needs the Going step collected (absent = keep
      // what's stored); remember writes them to the profile / participant row.
      if (needs != null) 'needs': needs,
      if (needs != null) 'remember': remember,
      // PHASE-PLAN §2: how they're getting there. The Going step has always
      // collected this and the server has always consumed it — these two
      // lines were the missing middle, so every answer was dropped here.
      if (transport != null) 'transport': transport,
      if (transport != null) 'spare_seats': spareSeats,
      // ASKS-PLAN §1: the host's own questions, coerced server-side against
      // what the page actually declares.
      if (answers != null) 'answers': answers,
      // GUESTS §1: who they are bringing, by name. Absent leaves what is
      // stored alone, so a Maybe or a host's write never blanks them.
      if (guests != null) 'guests': guests,
    });
  }

  /// ASKS-PLAN §1: answer the event's questions WITHOUT re-answering the RSVP
  /// — for a guest who already said yes and is picking up a question the host
  /// added since, or one they skipped. Touches nothing but `answers`.
  Future<String?> rsvpAnswer(Map<String, dynamic> answers) =>
      _rsvpPush('rsvp_answer', {'answers': answers});

  /// SEAT-PLAN §2: a host puts somebody in (or takes them out of) a claimed
  /// slot — a seat at a table, a shift, a pickup. Pass `memberKey` to seat
  /// them, `claimId` to clear the slot they hold. Host-gated server-side, and
  /// written through the page's DECLARED claims pointer.
  /// P2P-PLAN §1: pay the person this settlement says you owe. Only the PAYEE
  /// is named — who is paying is the socket, decided server-side — and the
  /// server replies with the ordinary `pay_member` capability effect in the
  /// reply's `effects`, so the handle resolution, the authorization and the
  /// deep link are all the paths that already existed.
  Future<String?> payMemberIntent(
    String member, {
    num? amount,
    String? memo,
  }) =>
      _rsvpPush('pay_member_intent', {
        'member': member,
        if (amount != null) 'amount': amount,
        if (memo != null && memo.isNotEmpty) 'memo': memo,
      });

  /// [list] names which of the page's lists (DAYS-AND-SLOTS-PLAN §B7).
  Future<String?> claimAssign(String item, {String? memberKey, String? claimId, String? list}) =>
      _rsvpPush('claim_assign', {
        'item': item,
        if (list != null && list.isNotEmpty) 'list': list,
        if (memberKey != null && memberKey.isNotEmpty) 'member_key': memberKey,
        if (claimId != null && claimId.isNotEmpty) 'claim_id': claimId,
      });

  /// A host answers on someone's behalf (`memberKey` is a roster unified id).
  Future<String?> rsvpSetFor(String memberKey, String status, {String? item}) async {
    return _rsvpPush('rsvp_set_for', {
      'member_key': memberKey,
      'status': status,
      if (item != null && item.isNotEmpty) 'item': item,
    });
  }

  /// A host answers one of the event's QUESTIONS for a guest — the deposit
  /// they took in cash, the shirt size someone texted. Sibling of
  /// [rsvpAnswer], and separate from [rsvpSetFor] for the same reason
  /// `rsvp_answer` is separate from `rsvp_set`: this changes nothing about
  /// whether they are coming, so it must not run the approval gate, the
  /// waitlist or the capacity check on somebody who has not moved.
  Future<String?> rsvpAnswerFor(String memberKey, Map<String, dynamic> answers) =>
      _rsvpPush('rsvp_answer_for', {'member_key': memberKey, 'answers': answers});

  /// A host gives everyone coming who has none yet the next number, in the
  /// order they answered – a host-set number question (race numbers, tables).
  Future<String?> rsvpNumberInOrder(String questionKey) =>
      _rsvpPush('rsvp_number_in_order', {'key': questionKey});

  /// Guest privacy "approval": the host's yes/no on a pending answer.
  /// UX-AUDIT-5 M6: [tell] on a "decline" sends the turned-down guest the
  /// host's "not this time" words, once. Never sent without it.
  Future<String?> rsvpApprove(String memberKey, String decision, {bool tell = false}) =>
      _rsvpPush('rsvp_approve', {
        'member_key': memberKey,
        'decision': decision,
        if (tell) 'tell': true,
      });

  Future<String?> rsvpClose() => _rsvpPush('rsvp_close', {});
  Future<String?> rsvpOpen() => _rsvpPush('rsvp_open', {});

  /// UX-AUDIT-3 M7 — a host ticks whether somebody going has paid (an event
  /// with a price only). Null on success, else a user-facing message.
  Future<String?> rsvpPaid(String memberKey, bool paid) =>
      _rsvpPush('rsvp_paid', {'member_key': memberKey, 'paid': paid});

  /// The member keys a host has ticked paid, or null when the event has no
  /// price (the tick is not offered) or this viewer is not a host.
  Set<String>? get paidKeys {
    final p = rsvp?['paid'];
    return p is List ? p.map((e) => '$e').toSet() : null;
  }

  /// UX-AUDIT-5 M2 — the member keys whose going or maybe was given before
  /// the day moved and not since. Hosts only (the server strips the list for
  /// everyone else); empty when the day never moved or everyone has answered
  /// again.
  Set<String> get beforeMoveKeys {
    final m = rsvp?['moved'];
    final keys = m is Map ? m['keys'] : null;
    return keys is List ? keys.map((e) => '$e').toSet() : const <String>{};
  }

  /// How many of them (hosts only; 0 otherwise) – the Nudge's reach.
  int get unconfirmedCount {
    final m = rsvp?['moved'];
    final n = m is Map ? m['unconfirmed'] : null;
    return n is int ? n : int.tryParse('${n ?? ''}') ?? 0;
  }

  Future<String?> _rsvpPush(String event, Map<String, dynamic> params) async {
    lastRsvpErrorCode = null;
    lastRsvpIcsUrl = null;
    lastRsvpApproval = null;
    lastRsvpAskEmail = false;
    lastSaveStaged = false;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push(event, params)
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        _absorbRsvpReply(body);
        return null;
      }
      lastRsvpErrorCode = body['code']?.toString();
      return body['message']?.toString() ?? "Couldn't save your answer.";
    } catch (e) {
      debugPrint('$event error: $e');
      return "Couldn't save your answer.";
    }
  }

  /// An answer's reply, read in one place for [_rsvpPush] and the contract
  /// test.
  void _absorbRsvpReply(Map<String, dynamic> body) {
    // ONE-PANEL-PLAN §4: from the panel, opening or closing RSVPs waits.
    _readStaged(body);
    if (body['rsvp'] is Map) {
      rsvp = _normalizeMap(body['rsvp']);
      notifyListeners();
    }
    // The viewer's re-gated detail (the address may have just unlocked).
    if (body['build'] is Map) {
      _build = _normalizeMap(body['build']);
      notifyListeners();
    }
    final ics = body['ics_url']?.toString();
    lastRsvpIcsUrl = (ics == null || ics.isEmpty) ? null : ics;
    lastRsvpApproval = body['approval']?.toString();
    lastRsvpAskEmail = body['ask_email'] == true;
    // Effects in the REPLY, the way a tapped action's come back
    // (CLEANUP-PLAN §9 live bug "the Pay chip does nothing"): the
    // settle-up chip's pay_member effect used to be PUSHED, and nothing
    // here listens for that push, so the tap did nothing at all.
    final effects = body['effects'];
    if (effects is List && effects.isNotEmpty) {
      for (final e in effects) {
        final m = _normalizeMap(e);
        if (_applyControlEffect(m)) continue;
        _pendingEffects.add(m);
      }
      notifyListeners();
    }
  }

  @visibleForTesting
  void absorbRsvpReplyForTest(Map<String, dynamic> reply) => _absorbRsvpReply(_normalizeMap(reply));

  // ── Assistant (host desk, formerly "Run it") (owner only) ───────────────────────────────────

  /// The phase-aware desk: {phase, title, subtitle, section, rows, footnote,
  /// badge, asking, chaseable}. Server-computed, deterministic. Null
  /// when not the owner / not connected. Cached in [desk] for the badge.
  Map<String, dynamic>? desk;

  /// LLM-CALLS-PLAN D: how many times the server has said this event's
  /// messages are written (`words_voiced`). A screen showing the messages
  /// reads them again when it moves.
  int wordsVoiced = 0;

  /// Whether the last `wordsForRow` read said Mimi is still writing them.
  bool wordsWriting = false;

  /// WHERE THE DESK SHOULD LOOK, asked from outside it: a notification that
  /// is about the desk ("needs" | "coming" | "done" | "jobs"). The desk that
  /// is showing – the standing column on a wide window – turns to it and
  /// clears it. A desk opened afterwards is handed the tab directly.
  final ValueNotifier<String?> deskFocus = ValueNotifier<String?>(null);

  // ====================================================================
  // CROSS-EVENT AVAILABILITY
  // ====================================================================
  // The viewer's OWN commitments, assembled server-side from their own "going"
  // answers and their own events. Never shared state and never anybody else's:
  // telling somebody Thursday is busy is helpful, telling the room that THEY
  // are busy on Thursday hands over a diary nobody asked for.

  List<Map<String, dynamic>> _commitments = const [];

  /// `[{date, dow, title, repeats}]` — soonest first. `date` is null on a
  /// repeating commitment, which holds a WEEKDAY rather than a day.
  List<Map<String, dynamic>> get commitments => _commitments;

  /// UX-AUDIT-4 M6: the event's picture descriptions (`needle → sentence`,
  /// written by the same AI look that moderates them). Published into
  /// [MediaAlts], which every picture's screen-reader words consult.
  Future<void> listMediaAlts() async {
    if (!_joined || _channel == null) return;
    try {
      final reply = await _channel!.push('media_alts', {}).future.timeout(const Duration(seconds: 10));
      if (reply.isOk) _setMediaAlts(_normalizeMap(reply.response)['alts']);
    } catch (e) {
      debugPrint('media_alts error: $e');
    }
  }

  void _setMediaAlts(dynamic raw) {
    if (raw is! Map) return;
    MediaAlts.set({
      for (final e in raw.entries)
        if (e.value is String && '${e.key}'.isNotEmpty) '${e.key}': e.value as String,
    });
    notifyListeners();
  }

  Future<void> listCommitments() async {
    if (!_joined || _channel == null) return;
    try {
      final reply = await _channel!
          .push('list_commitments', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return;

      final raw = _normalizeMap(reply.response)['commitments'] as List? ?? const [];
      _commitments =
          raw.map((c) => Map<String, dynamic>.from(c as Map)).toList();
      notifyListeners();
    } catch (e) {
      debugPrint('list_commitments error: $e');
    }
  }

  // ====================================================================
  // PHOTO APPROVAL — the host's gate on what the album shows other people
  // ====================================================================
  // ONE READ BEHIND BOTH SURFACES. The desk row counts what is waiting and the
  // album marks it; the server answers both from Memories.partitioned/1, so a
  // count of four can never sit above a wall of three.
  //
  // The pictures themselves are NOT fetched separately: a host already
  // receives every row (the projection treats them as a superuser), so this
  // call is about WHICH of the rows already in hand are still pending.

  List<Map<String, dynamic>> _pendingMemories = const [];
  // A host kept these hidden, or took their approval back. Not waiting.
  List<Map<String, dynamic>> _hiddenMemories = const [];
  // Let through while the gate is on — what "Hide from everyone" is offered
  // on. Always empty on an ungated event (the server sends none).
  Set<String> _approvedMediaRefs = const {};


  /// The photographs still waiting, whole – what the desk's Review sheet draws.
  List<Map<String, dynamic>> get pendingMemories => List.unmodifiable(_pendingMemories);

  /// The ids of the photographs still waiting — what the album marks.
  Set<String> get pendingMediaRefs => _pendingMemories
      .map((m) => '${m['id'] ?? ''}')
      .where((id) => id.isNotEmpty)
      .toSet();

  /// The ids a host kept hidden or took back — marked with "Show everyone".
  Set<String> get hiddenMediaRefs => _hiddenMemories
      .map((m) => '${m['id'] ?? ''}')
      .where((id) => id.isNotEmpty)
      .toSet();

  /// The ids already let through on a gated event.
  Set<String> get approvedMediaRefs => _approvedMediaRefs;

  // ── FACTS-HANDOFF §1: the platform's own photo drop ──────────────────────

  void _onMemoriesChanged(dynamic message) {
    try {
      _absorbMemories(_normalizeMap(message.payload)['memories']);
    } catch (e) {
      debugPrint('memories_changed parse error: $e');
    }
  }

  void _absorbMemories(dynamic raw) {
    if (raw is! Map) return;
    memories = _normalizeMap(raw);
    notifyListeners();
  }

  /// Presign one picture for the drop. ACCOUNTS ONLY — the server refuses a
  /// link-only guest with code "sign_in" and the words to show them, which is
  /// the one refusal here that is an invitation rather than a failure.
  /// Returns `{upload_url, file_url}`, or null with [lastMemoryError] set.
  String? lastMemoryError;

  /// [size] is the exact byte length that will be PUT — the server signs it
  /// into the link and refuses a picture over its cap with words to show.
  Future<Map<String, String>?> requestMemoryUploadUrl(
      String filename, String contentType, {required int size}) async {
    lastMemoryError = null;
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('request_memory_upload_url', {'filename': filename, 'content_type': contentType, 'size': size}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) {
        lastMemoryError = '${_normalizeMap(reply.response)['message'] ?? "Couldn't start that upload."}';
        return null;
      }
      final body = _normalizeMap(reply.response);
      final up = body['upload_url']?.toString();
      final file = body['file_url']?.toString();
      if (up == null || file == null) return null;
      return {'upload_url': up, 'file_url': file};
    } catch (e) {
      debugPrint('request_memory_upload_url error: $e');
      lastMemoryError = "Couldn't start that upload – try again.";
      return null;
    }
  }

  /// Put an uploaded picture — or, with [video], a Stream clip — in the drop.
  /// Null on success, a line to show on failure. The server pushes the new
  /// list to every open socket.
  /// [file] marks a document (AFTER-PLAN §4: a series, a drive or a decision's
  /// drop takes PDFs). Its [caption] is the file's own name, so the drop can
  /// say what each one is.
  Future<String?> memoryAdd(
    String url, {
    bool video = false,
    bool file = false,
    String? caption,
  }) async {
    if (!_joined || _channel == null) return 'Not connected.';
    try {
      final reply = await _channel!
          .push('memory_add', {
            'url': url,
            if (video) 'kind': 'video',
            if (file) 'kind': 'file',
            if (caption != null && caption.isNotEmpty) 'caption': caption,
          }, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (reply.isOk) return null;
      return '${_normalizeMap(reply.response)['message'] ?? "Couldn't add that."}';
    } catch (e) {
      debugPrint('memory_add error: $e');
      return "Couldn't add that – try again.";
    }
  }

  // ── CHECK-IN (Sep 17 2026): the host's door record ──────────────────────
  //
  // Hosts and co-hosts only; the server refuses everyone else. Every write
  // answers with the whole door (`check_in`: summary, guests, walk_ins), so
  // the screen draws the server's truth rather than its own guess.

  /// Bumped when another host's device checks somebody in.
  final ValueNotifier<int> checkInChanged = ValueNotifier<int>(0);

  /// Bumped when somebody's answer changes – an open door re-reads, so a
  /// guest who says yes at the door is on its list (WALK, Sep 23 2026).
  final ValueNotifier<int> rsvpChanged = ValueNotifier<int>(0);

  /// UX-AUDIT-6 M2: how many things wait on the review screen (reported, or
  /// flagged by Mimi). Hosts only; 0 for everybody else.
  final ValueNotifier<int> reviewCount = ValueNotifier<int>(0);

  /// The last refusal's sentence, for the door to show.
  String? lastCheckInError;

  /// The door: `{on, summary{here, checked_in, going, capacity}, guests[], walk_ins[], day, days[]}`.
  ///
  /// DAYS-AND-SLOTS-PLAN §A1: on a several-day event whose host counts some
  /// days on their own, [day] is the door the host is looking at (`days` in
  /// the reply lists them); null lets the server pick the one that is on now.
  /// Every act below takes the same [day].
  Future<Map<String, dynamic>?> checkInList({int? day}) =>
      _checkInPush('check_in_list', {if (day != null) 'day': day});

  /// A scanned QR or a typed code. `{result: new|already, person, check_in}`.
  Future<Map<String, dynamic>?> checkInScan(String code, {bool typed = false, int? day}) =>
      _checkInPush('check_in_scan', {'code': code, 'method': typed ? 'code' : 'scan', if (day != null) 'day': day});

  /// Ticked off the list.
  Future<Map<String, dynamic>?> checkInMember(String memberKey, {int? party, int? day}) =>
      _checkInPush('check_in_member', {'member_key': memberKey, if (party != null) 'party': party, if (day != null) 'day': day});

  /// Somebody at the door who was never on the list.
  /// UX-AUDIT-6 M1: [email] makes the walk-in a guest of their own – the
  /// photos and the memory reach them, and they can be invited next time.
  Future<Map<String, dynamic>?> checkInWalkIn(String name, int party, {String? email, int? day}) =>
      _checkInPush('check_in_walk_in', {
        'name': name,
        'party': party,
        if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
        if (day != null) 'day': day,
      });

  /// How many came on one check-in.
  Future<Map<String, dynamic>?> checkInParty(int id, int party, {int? day}) =>
      _checkInPush('check_in_party', {'id': id, 'party': party, if (day != null) 'day': day});

  /// Take one back.
  Future<Map<String, dynamic>?> checkInUndo(int id, {int? day}) =>
      _checkInPush('check_in_undo', {'id': id, if (day != null) 'day': day});

  /// PUBLIC-PAGE-PLAN part 2: Ask Mimi's page card – the owner's public page,
  /// through this event's channel. Null when it landed, else the server's words.
  Future<String?> setPublicPage(Map<String, dynamic> params) async {
    if (!_joined || _channel == null) return 'Not connected – try again in a moment.';
    try {
      final reply = await _channel!.push('set_public_page', params, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return '${body['message'] ?? "Couldn't change your page."}';
    } catch (e) {
      debugPrint('set_public_page error: $e');
      return "Couldn't change your page – check your connection.";
    }
  }

  /// PUBLIC-PAGE-PLAN: the code that puts THIS event on a website –
  /// `{embed_code, embed_preview, public}`, or null (hosts only).
  Future<Map<String, dynamic>?> eventEmbed() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('event_embed', {}, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('event_embed error: $e');
      return null;
    }
  }

  /// Is the event owner's public page switched on (Sep 27 2026)? `{on, owner}`
  /// – `owner` says whether the asker is that owner. Null when it can't be
  /// asked (offline, or not a host).
  Future<Map<String, dynamic>?> publicPageOn() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('public_page_on', {}, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('public_page_on error: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> _checkInPush(String event, Map<String, dynamic> params) async {
    lastCheckInError = null;
    if (!_joined || _channel == null) {
      lastCheckInError = 'Not connected – try again in a moment.';
      return null;
    }
    try {
      final reply = await _channel!.push(event, params, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      final body = Map<String, dynamic>.from(_normalizeMap(reply.response));
      if (!reply.isOk) {
        lastCheckInError = '${body['message'] ?? "That didn't go through."}';
        return null;
      }
      return body;
    } catch (e) {
      debugPrint('$event error: $e');
      lastCheckInError = "That didn't go through – check your connection.";
      return null;
    }
  }

  /// A resumable upload for one clip in the drop: `{tus_url, playback_url,
  /// thumbnail_url, uid}`, or null with [lastMemoryError] set.
  Future<Map<String, String>?> requestMemoryVideoUpload(int sizeBytes) async {
    lastMemoryError = null;
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('request_memory_video_upload', {'size': sizeBytes}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (!reply.isOk) {
        lastMemoryError = '${body['message'] ?? "Couldn't start that upload."}';
        return null;
      }
      final tus = body['tus_url']?.toString() ?? '';
      final playback = body['playback_url']?.toString() ?? '';
      if (tus.isEmpty || playback.isEmpty) return null;
      return {
        'tus_url': tus,
        'playback_url': playback,
        'thumbnail_url': body['thumbnail_url']?.toString() ?? '',
        'uid': body['uid']?.toString() ?? '',
      };
    } catch (e) {
      debugPrint('request_memory_video_upload error: $e');
      lastMemoryError = "Couldn't start that upload – try again.";
      return null;
    }
  }

  /// Like or unlike one of the drop's pictures. `{likes, liked}` as the server
  /// has it, or null when the call failed.
  Future<Map<String, dynamic>?> memoryLike(String mediaRef, {required bool liked}) async {
    if (!_joined || _channel == null || mediaRef.isEmpty) return null;
    try {
      final reply = await _channel!
          .push(liked ? 'memory_like' : 'memory_unlike', {'media': mediaRef})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('memory_like error: $e');
      return null;
    }
  }

  /// Make one of the drop's pictures the event's cover (hosts), or unpin with
  /// an empty ref. The pin the server ended up with ('' for none), or null.
  Future<String?> memoryPin(String mediaRef) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('memory_pin', {'media': mediaRef.isEmpty ? null : mediaRef})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return _normalizeMap(reply.response)['pin']?.toString() ?? '';
    } catch (e) {
      debugPrint('memory_pin error: $e');
      return null;
    }
  }

  /// What to fetch to keep one picture or clip: `{url}` or `{pending: true}`.
  Future<Map<String, dynamic>?> mediaDownloadUrl(String url) async {
    if (!_joined || _channel == null || url.isEmpty) return null;
    try {
      final reply = await _channel!
          .push('media_download_url', {'url': url}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      return Map<String, dynamic>.from(_normalizeMap(reply.response));
    } catch (e) {
      debugPrint('media_download_url error: $e');
      return null;
    }
  }

  /// A browser's one-file download of the whole drop, as this viewer sees it.
  Future<String?> memoryZipUrl() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('memory_zip_url', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return _normalizeMap(reply.response)['url']?.toString();
    } catch (e) {
      debugPrint('memory_zip_url error: $e');
      return null;
    }
  }

  /// Take one back down — your own, or anyone's if you are a host.
  Future<String?> memoryRemove(String id) async {
    if (!_joined || _channel == null || id.isEmpty) return 'Not connected.';
    try {
      final reply = await _channel!
          .push('memory_remove', {'id': id}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (reply.isOk) return null;
      return '${_normalizeMap(reply.response)['message'] ?? "Couldn't remove that photo."}';
    } catch (e) {
      debugPrint('memory_remove error: $e');
      return "Couldn't remove that photo – try again.";
    }
  }

  Future<void> listPendingMemories() async {
    if (!_joined || _channel == null) return;
    try {
      final reply = await _channel!
          .push('list_pending_memories', {})
          .future
          .timeout(const Duration(seconds: 10));
      // A guest gets an error here by design; that is not worth a log line.
      if (!reply.isOk) return;
      _absorbPending(reply.response);
    } catch (e) {
      debugPrint('list_pending_memories error: $e');
    }
  }

  /// Let one photograph through. The server re-projects every open socket, so
  /// the picture appears on the guests' wall without anybody reconnecting.
  Future<void> approveMemory(String mediaRef) => _memoryGate('approve_memory', mediaRef);

  /// Keep one hidden, or take an approval back: only whoever added it (and the
  /// hosts) see it, and it stops waiting. Never a delete. Same refresh as
  /// approving, so it leaves every guest's wall at once.
  Future<void> hideMemory(String mediaRef) => _memoryGate('hide_memory', mediaRef);

  Future<void> _memoryGate(String event, String mediaRef) async {
    if (!_joined || _channel == null || mediaRef.isEmpty) return;
    try {
      final reply = await _channel!
          .push(event, {'media_ref': mediaRef})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return;
      _absorbPending(reply.response);
    } catch (e) {
      debugPrint('$event error: $e');
    }
  }

  void _absorbPending(dynamic response) {
    final body = _normalizeMap(response);
    final raw = body['pending'] as List? ?? const [];

    _pendingMemories =
        raw.map((m) => Map<String, dynamic>.from(m as Map)).toList();
    final hidden = body['hidden'] as List? ?? const [];
    _hiddenMemories =
        hidden.map((m) => Map<String, dynamic>.from(m as Map)).toList();
    _approvedMediaRefs = (body['approved_refs'] as List? ?? const [])
        .map((e) => '$e')
        .where((id) => id.isNotEmpty)
        .toSet();
    notifyListeners();
  }

  // The desk read currently on the wire, and when one last landed. Only
  // currentDesk() consults them: hostDesk() always reads, because the caller
  // after an act must never be answered by a read that left before it.
  Future<Map<String, dynamic>?>? _deskRead;
  DateTime? _deskLoadedAt;

  /// Read the desk from the server, always.
  Future<Map<String, dynamic>?> hostDesk() {
    final read = _hostDeskRead();
    _deskRead = read;
    // The bookkeeping chain is not awaited by anyone; the caller awaits `read`.
    read.whenComplete(() {
      if (identical(_deskRead, read)) _deskRead = null;
    }).ignore();
    return read;
  }

  /// The desk for a surface that is only APPEARING (the standing pane, the
  /// sheet opening): the read already on the wire, or one that landed in the
  /// last few seconds, or else a fresh read. The desk is ~60 queries server
  /// side, and opening an event used to run it twice back to back.
  Future<Map<String, dynamic>?> currentDesk() {
    final pending = _deskRead;
    if (pending != null) return pending;
    final at = _deskLoadedAt;
    if (desk != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 10)) {
      return Future.value(desk);
    }
    return hostDesk();
  }

  Future<Map<String, dynamic>?> _hostDeskRead() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('host_desk', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      if (body['desk'] is Map) {
        desk = _normalizeMap(body['desk']);
        _deskLoadedAt = DateTime.now();
        // UX-AUDIT-6 M2: the desk's own Review button reads this.
        final review = desk?['review'];
        if (review is Map && review['count'] is int) reviewCount.value = review['count'] as int;
        notifyListeners();
        return desk;
      }
      return null;
    } catch (e) {
      debugPrint('host_desk error: $e');
      return null;
    }
  }

  /// CARE-PLAN §3d: "Let Mimi handle it" (owner only). Params: weather /
  /// coverage booleans, coverage_template. The desk's care block refreshes.
  Future<String?> setCare(Map<String, dynamic> params) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('set_care', params).future.timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (desk != null && body['care'] is Map) {
          desk = {...desk!, 'care': _normalizeMap(body['care'])};
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't save that.";
    } catch (e) {
      debugPrint('set_care error: $e');
      return "Couldn't save that.";
    }
  }

  /// MANAGER-PLAN §1: the two switches (owner only). `params` is
  /// {act: {on, waitlist, questions, weather, coverage}, shape: {on, add, tidy}}
  /// with only the keys being changed.
  /// RUNNING-PLAN §1: pause or resume ONE row of "Runs by itself" — a watcher
  /// family, the countdown, one of your own alerts, or an automation the model
  /// built into the page. The server dispatches to whichever subsystem owns
  /// the row and hands back the whole list, so the card never has to guess
  /// what a pause did to its neighbours.
  /// What the last successful `runningSet` changed BESIDES the row, in words
  /// for the host, or null. Today one case: moderation switched off while Mimi
  /// held photos, so the host's own photo check took over (Screening.set_on/2).
  String? lastRunningNote;

  Future<String?> runningSet(String id, bool enabled) async {
    if (!_joined || _channel == null) return "You're not connected.";
    lastRunningNote = null;
    try {
      final reply = await _channel!
          .push('running_set', {'id': id, 'enabled': enabled})
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (body['kept_photo_check'] == true) {
          lastRunningNote =
              "Photo check is on now – Mimi was holding photos back, so they'll wait for you instead of showing.";
        }
        if (desk != null && body['running'] is List) {
          desk = {...desk!, 'running': body['running']};
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't change that one.";
    } catch (e) {
      debugPrint('running_set error: $e');
      return "Couldn't change that one.";
    }
  }

  /// UX-AUDIT-10 H1 — call off a row that cannot be paused, which today is a
  /// reminder the page queued for one moment. Its own call rather than
  /// `runningSet(id, false)`: a pause is a switch and this is not reversible,
  /// and the two should not be one tap apart with a different boolean.
  Future<String?> runningCancel(String id) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('running_cancel', {'id': id})
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (desk != null && body['running'] is List) {
          desk = {...desk!, 'running': body['running']};
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't call that one off.";
    } catch (e) {
      debugPrint('running_cancel error: $e');
      return "Couldn't call that one off.";
    }
  }

  /// WORDS-PLAN — what one "Runs by itself" row says to guests: each message
  /// with its editable words, Mimi's default, and a preview of exactly what a
  /// guest gets on THIS event. Null when it could not be read.
  Future<List<Map<String, dynamic>>?> wordsForRow(String rowId) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('words_for_row', {'id': rowId})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      wordsWriting = body['writing'] == true;
      final list = body['messages'];
      if (list is! List) return const [];
      return [for (final m in list) if (m is Map) Map<String, dynamic>.from(m)];
    } catch (e) {
      debugPrint('words_for_row error: $e');
      return null;
    }
  }

  /// Change one message's words. Returns the message as the server now holds
  /// it, or the error sentence to show.
  Future<({Map<String, dynamic>? message, String? error})> wordsSet(String id, String text) =>
      _wordsWrite('words_set', {'id': id, 'text': text});

  /// Put Mimi's own words back.
  Future<({Map<String, dynamic>? message, String? error})> wordsReset(String id) =>
      _wordsWrite('words_reset', {'id': id});

  /// One scheduled message on or off by itself – the countdown's and the
  /// room's (Sep 17 2026).
  Future<({Map<String, dynamic>? message, String? error})> wordsSetOn(String id, bool on) =>
      _wordsWrite('words_set_on', {'id': id, 'on': on});

  Future<({Map<String, dynamic>? message, String? error})> _wordsWrite(String event, Map<String, dynamic> params) async {
    if (!_joined || _channel == null) return (message: null, error: "You're not connected.");
    try {
      final reply = await _channel!.push(event, params).future.timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk && body['message'] is Map) {
        return (message: Map<String, dynamic>.from(body['message'] as Map), error: null);
      }
      return (message: null, error: body['message']?.toString() ?? "Couldn't change those words.");
    } catch (e) {
      debugPrint('$event error: $e');
      return (message: null, error: "Couldn't change those words.");
    }
  }

  /// Send the host one message exactly as a guest would get it. [text] tests
  /// unsaved words. Returns null on success, or the error sentence.
  Future<String?> wordsTest(String id, {String? text}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('words_test', {'id': id, if (text != null) 'text': text})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't send the test.";
    } catch (e) {
      debugPrint('words_test error: $e');
      return "Couldn't send the test.";
    }
  }

  /// ALERTS-PLAN §3.1 — what this event is going to send ME, and whether I
  /// have turned it down. Not host-gated: this is the one surface in the
  /// product that answers a guest's own question about an event.
  /// RUN-IT-PLAN part 2, §B: a host's one history of this event —
  /// `{entries: [...], coming: {rows, muted}}`. Empty on any failure.
  Future<Map<String, dynamic>> hostActivity() async {
    if (!_joined || _channel == null) return const {};
    try {
      final reply = await _channel!
          .push('host_activity', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return _normalizeMap(reply.response);
      return const {};
    } catch (e) {
      debugPrint('host_activity error: $e');
      return const {};
    }
  }

  /// EVENT-ALERTS-PLAN §3.4 — how Mimi reads a watch request, BEFORE anything
  /// is saved. Returns `{token, kind, sentence, detail, can_act, already}`;
  /// `kind: "none"` means the request is not an event pattern and the commit
  /// sets it up through the general route. [ruleId] reads the sentence as a
  /// change to that alert. Throws with a sentence the host can act on.
  ///
  /// [said] is what the host actually typed, when the desk has it: the alert
  /// keeps it as "You asked" rather than Mimi's reading (WALK-LOG journey 4).
  ///
  /// AUTOMATIONS: the reply also carries `acts` (it does something beyond
  /// telling the host), `edit` (the page change, as the edit lane will make
  /// it), `words` (what everyone gets) and `warning`. [replaces] is the
  /// Running id (`auto:<kind>:<id>`) of a page automation this reading
  /// replaces once it is saved – "Change it" on its page.
  Future<Map<String, dynamic>> previewWatch(String sentence, {int? ruleId, String? said, String? replaces}) async {
    return _previewWatch({'sentence': sentence, 'rule_id': ?ruleId, 'said': ?said, 'replaces': ?replaces});
  }

  Future<Map<String, dynamic>> previewEventCondition(Map<String, dynamic> rule, {int? ruleId}) {
    return _previewWatch({'rule': rule, 'rule_id': ?ruleId});
  }

  Future<Map<String, dynamic>> _previewWatch(Map<String, dynamic> request) async {
    if (!_joined || _channel == null) throw Exception("Mimi isn't connected right now.");
    final reply = await _channel!
        .push('preview_watch', request, const Duration(seconds: 40))
        .future
        .timeout(const Duration(seconds: 40));
    final body = _normalizeMap(reply.response);
    if (reply.isOk) return body;
    throw Exception(body['message'] ?? "Mimi couldn't read that just now.");
  }

  /// Save a previewed watch exactly as it was read. [channels] are the opt-ins
  /// ("email"), or null to keep an existing alert's. Throws
  /// [WatchPreviewExpired] when the preview has lapsed (preview again), or
  /// with a sentence.
  Future<Map<String, dynamic>> commitWatch(String token, {List<String>? channels}) async {
    if (!_joined || _channel == null) throw Exception("Mimi isn't connected right now.");
    final reply = await _channel!
        .push('commit_watch', {
          'token': token,
          'channels': ?channels,
          'tz_offset': DateTime.now().timeZoneOffset.inMinutes,
        }, const Duration(seconds: 40))
        .future
        .timeout(const Duration(seconds: 40));
    final body = _normalizeMap(reply.response);
    if (reply.isOk) return body;
    if (body['code'] == 'expired') throw const WatchPreviewExpired();
    throw Exception(body['message'] ?? "Mimi couldn't save that.");
  }

  Future<Map<String, dynamic>> whatsComing() async {
    if (!_joined || _channel == null) return const {};
    try {
      final reply = await _channel!
          .push('whats_coming', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return _normalizeMap(reply.response);
      return const {};
    } catch (e) {
      debugPrint('whats_coming error: $e');
      return const {};
    }
  }

  /// Turn this one event down, or back up. Returns the state the server now
  /// holds, or null if it could not be changed – never the value we asked
  /// for, so a failed tap cannot leave the switch lying about it.
  /// UX-AUDIT M6: the guest list as a spreadsheet — `{filename, content, mime}`,
  /// or null with the reason in [lastGuestListError]. Hosts only.
  String? lastGuestListError;

  Future<Map<String, dynamic>?> exportGuestList({String door = 'people'}) async {
    lastGuestListError = null;
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('export_guest_list', {'door': door}, const Duration(seconds: 20)).future.timeout(const Duration(seconds: 20));
      if (!reply.isOk) {
        lastGuestListError = _normalizeMap(reply.response)['message']?.toString();
        return null;
      }
      return _normalizeMap(reply.response);
    } catch (e) {
      debugPrint('export_guest_list error: $e');
      lastGuestListError = "Couldn't get the list – try again.";
      return null;
    }
  }

  /// UX-AUDIT M2: where guests' replies to this event's emails go — the
  /// owner's own inbox (true) or back into Mimi. The server's answer, or null.
  Future<bool?> setReplyRoute(bool toHost) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('set_reply_route', {'to_host': toHost}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return _normalizeMap(reply.response)['replies_to_host'] == true;
    } catch (e) {
      debugPrint('set_reply_route error: $e');
      return null;
    }
  }

  /// UX-AUDIT M9: this viewer's own email switches for the event —
  /// `{muted, chat_mail}`, or null when the server could not say.
  Future<Map<String, dynamic>?> mailPrefs() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('mail_prefs', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return _normalizeMap(reply.response);
    } catch (e) {
      debugPrint('mail_prefs error: $e');
      return null;
    }
  }

  /// UX-AUDIT M9: this event's chat by email, on or off. The server's answer,
  /// or null on failure.
  Future<bool?> setChatMail(bool on) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('chat_mail', {'on': on}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      return _normalizeMap(reply.response)['chat_mail'] == true;
    } catch (e) {
      debugPrint('chat_mail error: $e');
      return null;
    }
  }

  Future<bool?> muteEvent(bool muted) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('mute_event', {'muted': muted})
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) return body['muted'] == true;
      return null;
    } catch (e) {
      debugPrint('mute_event error: $e');
      return null;
    }
  }

  /// UX-AUDIT-5 L1: a guest with no account takes themselves off this event
  /// (the server removes their own record only, and tells the host nothing).
  /// null when it went through, else the words to show.
  ///
  /// UX-AUDIT-6 M3: [tellPaid] – they paid, and chose to let the host know so
  /// they can be paid back. Without it, leaving tells the host nothing.
  Future<String?> leaveAsGuest({bool tellPaid = false}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('leave_as_guest', {if (tellPaid) 'tell_paid': true})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't do that – try again.";
    } catch (e) {
      debugPrint('leave_as_guest error: $e');
      return "Couldn't do that – try again.";
    }
  }

  Future<String?> setManager(Map<String, dynamic> params) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('set_manager', params).future.timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (desk != null && body['manager'] is Map) {
          desk = {...desk!, 'manager': _normalizeMap(body['manager'])};
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't save that.";
    } catch (e) {
      debugPrint('set_manager error: $e');
      return "Couldn't save that.";
    }
  }

  /// LET MIMI HANDLE IT ALL (Sep 17 2026): every automatic job on in one call.
  /// Returns null on success, else the server's sentence.
  Future<String?> mimiHandleAll({String door = 'desk'}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('mimi_handle_all', {'door': door}, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (desk != null && body['manager'] is Map) {
          desk = {...desk!, 'manager': _normalizeMap(body['manager'])};
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't hand that over.";
    } catch (e) {
      debugPrint('mimi_handle_all error: $e');
      return "Couldn't hand that over.";
    }
  }

  /// What guests may get from Mimi once it is all hers – the shortcut's
  /// preview. Each: {row, title, text}. Empty on any failure.
  Future<List<Map<String, dynamic>>> mimiHandleAllPreview() async {
    if (!_joined || _channel == null) return const [];
    try {
      final reply = await _channel!.push('mimi_handle_all_preview', {}).future.timeout(const Duration(seconds: 10));
      final raw = _normalizeMap(reply.response)['messages'];
      if (!reply.isOk || raw is! List) return const [];
      return raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (e) {
      debugPrint('mimi_handle_all_preview error: $e');
      return const [];
    }
  }

  /// MANAGER-PLAN §2: a suggestion's "Do it" — one of the platform's closed
  /// verbs, run server-side as a host tap. Returns the summary line or
  /// throws a user-facing error string.
  Future<String> managerAct(String verb, Map<String, dynamic> args, {String? concern}) async {
    final reply = await managerActFull(verb, args, concern: concern);
    return reply['summary']?.toString() ?? 'Done.';
  }

  /// The same act, with the reply whole.
  ///
  /// DESK-PLAN §5: a verb can come back with the act that NATURALLY FOLLOWS it
  /// (`next`: {label, action}) — moving a date comes back with the change
  /// notice — and the desk offers it beside the result instead of leaving the
  /// host to notice a row on a sheet they have just closed. One implementation;
  /// `managerAct` above is the summary-only door every other caller already
  /// uses.
  ///
  /// ASSISTANT-BLUEPRINT: a Needs-you row says which job it belongs to
  /// ([family]), which door the host used ([door]: desk | decision | ask),
  /// whether they changed Mimi's words first ([edited]), and – for a
  /// question – the answer to keep for next time ([saveAnswer], `{q, a}`).
  Future<Map<String, dynamic>> managerActFull(
    String verb,
    Map<String, dynamic> args, {
    String? concern,
    String? family,
    String? door,
    bool edited = false,
    Map<String, String>? saveAnswer,
  }) async {
    if (!_joined || _channel == null) throw "You're not connected.";
    try {
      final reply = await _channel!
          .push('manager_act', {
            'verb': verb,
            'args': args,
            if (concern != null) 'concern': concern,
            if (family != null) 'family': family,
            if (door != null) 'door': door,
            if (edited) 'edited': true,
            if (saveAnswer != null) 'save_answer': saveAnswer,
          }, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) return body;
      throw body['message']?.toString() ?? "That didn't go through.";
    } on String {
      rethrow;
    } catch (e) {
      debugPrint('manager_act error: $e');
      throw "That didn't go through.";
    }
  }

  // ── MIMI'S JOBS, THE QUEUE, THE ANSWERS (ASSISTANT-BLUEPRINT, Sep 21 2026) ──
  //
  // The server owns every one of these answers: a job's position and which
  // positions this viewer may pick (`jobs[].position/positions`), what is
  // coming up and what can be done to each line (`coming.dated[].can`), and
  // what Mimi did. The app draws them and sends the host's choice back.

  /// Move one job: `id` is its row ("watch:chase"), `to` is off | ask |
  /// handle | on. Folds the fresh jobs and handling card into [desk]. Returns
  /// null on success, else the server's sentence.
  Future<String?> mimiJobSet(String id, String to) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('mimi_job_set', {'id': id, 'to': to}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (desk != null) {
          desk = {
            ...desk!,
            if (body['jobs'] is List) 'jobs': body['jobs'],
            if (body['handling'] is Map) 'handling': _normalizeMap(body['handling']),
          };
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't change that job.";
    } catch (e) {
      debugPrint('mimi_job_set error: $e');
      return "Couldn't change that job.";
    }
  }

  /// PLAY-IT-THROUGH-PLAN — "How your event runs": every send and every phase
  /// from the day the event was made to the day it lands in Memories
  /// (`Plan.run/4`). [door] says where it was opened from, for the funnel.
  /// Opening it is what "since you last looked" measures from, so the server
  /// remembers this read. Null when it could not be read.
  Future<Map<String, dynamic>?> playRun({String door = 'edit_bar'}) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('play_run', {'door': door}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return body['run'] is Map ? _normalizeMap(body['run']) : null;
    } catch (e) {
      debugPrint('play_run error: $e');
      return null;
    }
  }

  /// A Coming-up line: stop it this once, undo a stop, change its words (this
  /// once, or [always] for this event), send it now, change WHEN it goes
  /// ("move", with [at]), or take back a host's own for good ("delete").
  /// `key` is the line's own key; the server looks it up in its own plan.
  /// Null on success.
  Future<String?> mimiIntent(String op, String key, {String? words, bool always = false, String? door, DateTime? at}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('mimi_intent', {
            'op': op,
            'key': key,
            if (words != null) 'words': words,
            if (always) 'always': true,
            if (at != null) 'at': at.toUtc().toIso8601String(),
            // Where the control was used, for the funnel ("preview"; the
            // desk's Coming up sends none).
            if (door != null) 'door': door,
          }, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't do that just now.";
    } catch (e) {
      debugPrint('mimi_intent error: $e');
      return "Couldn't do that just now.";
    }
  }

  /// Done's Fix: correct the words of something Mimi already sent, wherever
  /// it landed in the app (nothing is sent again). Null on success.
  Future<String?> mimiFix(Object id, String words) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('mimi_fix', {'id': id, 'words': words}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't fix it just now.";
    } catch (e) {
      debugPrint('mimi_fix error: $e');
      return "Couldn't fix it just now.";
    }
  }

  /// The one queued send a heads-up notification is about, as Coming up
  /// shows it (`gone: true` once it has been dealt with). Throws the
  /// server's sentence when there is nothing to show.
  Future<Map<String, dynamic>> mimiDecision(Object id) async {
    if (!_joined || _channel == null) throw "You're not connected.";
    try {
      final reply = await _channel!
          .push('mimi_decision', {'id': id}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk && body['line'] is Map) return _normalizeMap(body['line']);
      throw body['message']?.toString() ?? "That's already been dealt with.";
    } on String {
      rethrow;
    } catch (e) {
      debugPrint('mimi_decision error: $e');
      throw "Couldn't open that just now.";
    }
  }

  /// THE SAVED ANSWERS. With no [op] the server first suggests what the event
  /// can already answer (its details, its Q&A box), then lists them. Ops:
  /// `save` ({q, a, id?} with a [source]), `delete` ([id]), `approve_all`.
  /// Returns the list, or throws the server's sentence.
  Future<List<Map<String, dynamic>>> answers({
    String? op,
    Map<String, dynamic>? answer,
    String? id,
    String source = 'jobs',
  }) async {
    if (!_joined || _channel == null) throw "You're not connected.";
    try {
      final reply = await _channel!
          .push('answers', {
            if (op != null) 'op': op,
            if (answer != null) 'answer': answer,
            if (id != null) 'id': id,
            if (op == 'save') 'source': source,
          }, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        final raw = body['answers'];
        return raw is List ? raw.whereType<Map>().map((m) => _normalizeMap(m)).toList() : const [];
      }
      throw body['message']?.toString() ?? "Couldn't save that.";
    } on String {
      rethrow;
    } catch (e) {
      debugPrint('answers error: $e');
      throw "Couldn't reach the saved answers.";
    }
  }

  /// "USE ON NEW EVENTS" for Mimi: `get`, `save` (this event's jobs, words
  /// and saved answers become the host's usual) or `clear`. Returns the
  /// usual's summary (null when there is none) and folds it into [desk].
  Future<({Map<String, dynamic>? usual, String? error})> mimiDefaults(String op) async {
    if (!_joined || _channel == null) return (usual: null, error: "You're not connected.");
    try {
      final reply = await _channel!
          .push('mimi_defaults', {'op': op}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        final usual = body['usual'] is Map ? _normalizeMap(body['usual']) : null;
        if (desk != null) {
          desk = {...desk!, 'usual': usual};
          notifyListeners();
        }
        return (usual: usual, error: null);
      }
      return (usual: null, error: body['message']?.toString() ?? "Couldn't save that.");
    } catch (e) {
      debugPrint('mimi_defaults error: $e');
      return (usual: null, error: "Couldn't save that.");
    }
  }

  /// MANAGER-PLAN §3: a tidy (or its undo). Returns the summary or throws a
  /// user-facing line.
  ///
  /// A HOST'S TAP WAITS FOR SAVE (the save rule, owner Sep 26 2026): the server
  /// stages it in the draft, and [lastWriteWaiting] says so when this screen
  /// is not the edit session, so the caller can say where it went. The Done
  /// list's Undo of a fix Mimi made herself stays live ([undo] without
  /// [stage]). [lastTidyWas] is the value an undo of a staged fix puts back.
  Future<String> managerShape({
    required String nid,
    required String prop,
    dynamic value,
    dynamic was,
    bool undo = false,
    bool stage = false,
    String door = 'desk',
  }) async {
    if (!_joined || _channel == null) throw "You're not connected.";
    try {
      final reply = await _channel!
          .push('manager_shape', {
            'nid': nid,
            'prop': prop,
            'value': value,
            'was': was,
            'undo': undo,
            if (stage) 'stage': true,
            'door': door,
          }, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        final staged = body['staged'] == true;
        _lastWriteWaiting = staged && !_editSession;
        lastTidyWas = body['was'];
        // An edit-session screen gets the page itself from the server's
        // `draft_updated` push, as it does for an edit-mode tap.
        return body['summary']?.toString() ?? 'Done.';
      }
      throw body['message']?.toString() ?? "Couldn't change the page.";
    } on String {
      rethrow;
    } catch (e) {
      debugPrint('manager_shape error: $e');
      throw "Couldn't change the page.";
    }
  }

  /// ASKING-PLAN: the host's hand on WHEN Mimi asks the people who haven't
  /// answered – `{'off': [moment]}`, `{'moment', 'date'}` or
  /// `{'moment', 'reset': true}`. The desk's `asking` payload refreshes from
  /// the reply. Returns null on success, else the message to show.
  /// UX-AUDIT-12: when one of Mimi's messages goes, by its words id – `at`
  /// on the event's clock ("YYYY-MM-DDTHH:MM"), a `minute` of the day only,
  /// or `reset` to Mimi's own. Ask Mimi's message card taps this.
  /// DAYS-AND-SLOTS-PLAN §B9: [lead] – how many minutes before each person's
  /// own time ("arc.soon").
  Future<String?> setMessageTime(String line, {String? at, int? minute, int? lead, bool reset = false}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('set_message_time', {
            'line': line,
            if (at != null) 'at': at,
            if (minute != null) 'minute': minute,
            if (lead != null) 'lead': lead,
            if (reset) 'reset': true,
          })
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't change when it goes.";
    } catch (e) {
      debugPrint('set_message_time error: $e');
      return "Couldn't change when it goes.";
    }
  }

  Future<String?> setAsking(Map<String, dynamic> params) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('set_asking', params).future.timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (desk != null && body['asking'] is Map) {
          desk = {...desk!, 'asking': _normalizeMap(body['asking'])};
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't save that.";
    } catch (e) {
      debugPrint('set_asking error: $e');
      return "Couldn't save that.";
    }
  }

  // ── HOST-PLAN §2: co-hosts + event details ───────────────────────────────

  /// Owner-only: elevate/demote an account member to co-host.
  ///
  /// [door] is telemetry only: an Ask Mimi card passes 'ask_mimi' so the
  /// server records the card as applied (TWO DOORS, one write).
  Future<String?> setCohost(String userId, bool on, {String? door}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('set_cohost', {'user_id': userId, 'on': on, if (door != null) 'door': door})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't update co-hosts.";
    } catch (e) {
      debugPrint('set_cohost error: $e');
      return "Couldn't update co-hosts.";
    }
  }

  // ── UX-AUDIT-5 M5: hand this event on ────────────────────────────────────

  /// The Settings read: `{host_offer, candidates: [{user_id, name}], days}`.
  /// Candidates are the co-hosts, and only the owner gets them. Null when
  /// it could not be read.
  Future<Map<String, dynamic>?> loadHostOffer() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('host_offer', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      final r = _normalizeMap(reply.response);
      final o = r['host_offer'];
      hostOffer = o is Map ? _normalizeMap(o) : null;
      notifyListeners();
      return r;
    } catch (e) {
      debugPrint('host_offer error: $e');
      return null;
    }
  }

  /// Owner-only: offer the event to a co-host. [then] is what the owner
  /// becomes once they say yes – 'cohost' or 'leave'. [door] is telemetry
  /// ('ask_mimi' from the Ask Mimi card). Null on success, else the words.
  Future<String?> offerHost(String userId, String then, {String? door}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('offer_host', {'user_id': userId, 'then': then, if (door != null) 'door': door})
          .future
          .timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) return r['message']?.toString() ?? "Couldn't send the offer.";
      final o = r['host_offer'];
      hostOffer = o is Map ? _normalizeMap(o) : null;
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('offer_host error: $e');
      return "Couldn't send the offer.";
    }
  }

  /// Owner-only: take the offer back. Null on success, else the words.
  Future<String?> withdrawHostOffer() async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('withdraw_host_offer', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) {
        return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't withdraw it.";
      }
      hostOffer = null;
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('withdraw_host_offer error: $e');
      return "Couldn't withdraw it.";
    }
  }

  /// The co-host's answer. A yes makes this viewer the owner; the server's
  /// `host_changed` push reopens the event with that role. Null on success.
  Future<String?> answerHostOffer(bool accept) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('answer_host_offer', {'accept': accept}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) {
        return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't answer that – try again.";
      }
      hostOffer = null;
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('answer_host_offer error: $e');
      return "Couldn't answer that – try again.";
    }
  }

  bool _reopening = false;

  /// Leave the channel and join it again, so everything fixed at join – the
  /// owner flag, the role, what this viewer may see – is read afresh. Used
  /// when the event changed hands under this viewer.
  Future<void> _reopenAs(String? role, {bool announce = true}) async {
    if (_reopening || _disposed) return;
    _reopening = true;
    try {
      await _cancelSubscriptions();
      final old = _channel;
      try {
        await old?.leave().future.timeout(const Duration(seconds: 5));
      } catch (_) {}
      old?.close();
      _joined = false;
      await _doJoin();
      if (announce) {
        hostChanged.value = null;
        hostChanged.value = role;
      }
    } catch (e) {
      debugPrint('BuildChannel($buildId): reopen after hand-on failed: $e');
    } finally {
      _reopening = false;
      notifyListeners();
    }
  }

  /// Host-only: write the event details (start_time, end_time, location,
  /// cost_per_person, cost_currency, capacity, plus_ones_max, rsvp_deadline).
  /// Send "" to clear a field. The fresh build (with `details`) lands on the
  /// reply and the build_updated push.
  // ── VISUAL-PLAN: the event's artwork ───────────────────────────────────
  //
  // Three doors, and only the last one costs a model call. The client offers
  // them in this order for that reason: a host who just wants something
  // different should land on a free answer first.

  /// The motif map the server sent, or null. `{id, background, hero, palette,
  /// palette_dark}` — the SVGs still carry role names; [MotifPaint] resolves
  /// them against this page's tokens.
  Map<String, dynamic>? get motif {
    final m = _build?['motif'];
    return m is Map ? _normalizeMap(m) : null;
  }

  /// THE HOST'S FIVE (owner, Sep 25 2026): how many drawings the event keeps
  /// now – the one it wears included – and the most it may. Read with the
  /// strip ([listMotifOptions]).
  int _motifDrawn = 0;
  int _motifDrawnMax = 5;
  int get motifDrawn => _motifDrawn;
  int get motifDrawnMax => _motifDrawnMax;
  bool get motifStripFull => _motifDrawn >= _motifDrawnMax;

  /// A drawing the host asked for is on its way. Held here, not on the sheet,
  /// so closing and reopening the sheet still says so.
  bool _motifMaking = false;
  bool get motifMaking => _motifMaking;

  /// Bumped when a drawing lands in the strip or fails – a sheet showing the
  /// strip reads it again.
  int _motifStripVersion = 0;
  int get motifStripVersion => _motifStripVersion;

  /// The held alternates, composed for preview. Fetched ON DEMAND — they are
  /// owner-only and useless to anyone who cannot pick one, so they never ride
  /// on a page load. Each is `{index, id, preview, palette, palette_dark,
  /// drawn, live}` – `drawn` a saved drawing the host may remove, `live` the
  /// one guests see while a draft wears another.
  Future<List<Map<String, dynamic>>> listMotifOptions() async {
    if (!_joined || _channel == null) return const [];
    try {
      final reply = await _channel!
          .push('list_motif_options', {}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (body['drawn'] is int) _motifDrawn = body['drawn'] as int;
      if (body['drawn_max'] is int) _motifDrawnMax = body['drawn_max'] as int;
      if (reply.isOk && body['options'] is List) {
        return [
          for (final o in body['options'] as List)
            if (o is Map) _normalizeMap(o),
        ];
      }
      return const [];
    } catch (e) {
      debugPrint('list_motif_options error: $e');
      return const [];
    }
  }

  /// OCCASION-PLAN §3: the host's friends, for the "open to specific people"
  /// picker and the invite quick-add. Host-gated server-side; names only.
  Future<List<Map<String, dynamic>>> listFriends() async {
    if (!_joined || _channel == null) return const [];
    try {
      final reply = await _channel!
          .push('list_friends', {}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk && body['friends'] is List) {
        return [
          for (final f in body['friends'] as List)
            if (f is Map) _normalizeMap(f),
        ];
      }
      return const [];
    } catch (e) {
      debugPrint('list_friends error: $e');
      return const [];
    }
  }

  /// OCCASION-PLAN §3: invite every friend at once. Each one goes through the
  /// same path as a single invite and is skipped for the same reasons (already
  /// invited, already a member), so pressing it twice is harmless.
  /// Returns {sent, skipped} on success, null when the server refused.
  Future<Map<String, dynamic>?> inviteFriends() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('invite_friends', {}, const Duration(seconds: 30))
          .future
          .timeout(const Duration(seconds: 30));
      if (reply.isOk) return _normalizeMap(reply.response);
      return null;
    } catch (e) {
      debugPrint('invite_friends error: $e');
      return null;
    }
  }

  /// FREE: swap to one of the held alternates. Returns null on success, else a
  /// message. The look being replaced goes back into the pool, so this is
  /// reversible.
  ///
  /// Addressed by the look's stable ID. The strip mixes held alternates with
  /// bank candidates, and a bank candidate has no index (it is not on the
  /// row), so the old `{'index': ...}` door threw on every bank tile before
  /// the request was even sent.
  Future<String?> pickMotif(String id) =>
      _motifWrite('pick_motif', {'id': id}, "Couldn't switch the artwork.");

  /// THE HOST'S FIVE: remove a saved drawing from the strip, to make room.
  /// Goes at once – the strip is not page content. The server keeps the one
  /// on the event.
  Future<String?> dismissMotif(String id) =>
      _motifWrite('dismiss_motif', {'id': id}, "Couldn't remove that drawing.");

  /// FREE: recolor the artwork the event already has. `palette` is slot => hex
  /// ("p1" => "#E40303"). The server refuses an edit that would orphan a color
  /// the artwork paints with, and writes nothing in that case.
  Future<String?> setMotifPalette(Map<String, String> palette) =>
      _motifWrite('set_motif_palette', {'palette': palette}, "Couldn't apply those colors.");

  /// FREE: how loud this event is – "ground", "subject" or "none". The artwork
  /// does not change; only which of it is drawn, and how large. "none" puts it
  /// away without discarding anything.
  Future<String?> setMotifVariant(String variant, {String? door}) =>
      _motifWrite('set_motif_variant', {'variant': variant, if (door != null) 'door': door}, "Couldn't change the look.");

  /// BRAND (owner, Sep 22 2026): Ask Mimi's brand card – the owner's brand
  /// colours and/or a picture they attached as their logo, merged into their
  /// brand. Null on success, else the words to show.
  Future<String?> setBrand({List<String>? colors, String? logo}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('set_brand', {
            if (colors != null && colors.isNotEmpty) 'colors': colors,
            if (logo != null && logo.isNotEmpty) 'logo': logo,
            'door': 'ask_mimi',
          }, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't save that to your brand.";
    } catch (_) {
      return "Couldn't save that to your brand.";
    }
  }

  /// COVER HEIGHT (owner, Sep 22 2026): how tall the host's own photo is drawn
  /// at the top of the event – "auto" (its own shape), "short", "medium",
  /// "tall" or "square". The photo only;
  /// generated artwork keeps the heights it is composed at.
  Future<String?> setCoverHeight(String height, {String? door}) =>
      _motifWrite('set_cover_height', {'height': height, if (door != null) 'door': door}, "Couldn't change the height.");

  /// THE PHOTO'S POINT (owner, Sep 27 2026): where every crop of the host's
  /// photo is aligned, 0–1 across and down – the Look sheet's drag. Waits for
  /// Save like the height.
  /// …and how far the host zoomed in about it (COVER-PLAN §5, 1–3).
  /// [door] "ask_mimi" when an Ask Mimi framing card is tapped.
  Future<String?> setCoverFocus(double x, double y, {double zoom = 1, String? door}) => _motifWrite(
        'set_cover_focus',
        {
          'x': x,
          'y': y,
          if (zoom > 1) 'zoom': double.parse(zoom.toStringAsFixed(2)),
          if (door != null) 'door': door,
        },
        "Couldn't move the photo.",
      );

  /// Hand the photo's point back to Mimi's own look.
  Future<String?> setCoverFocusAuto({String? door}) =>
      _motifWrite('set_cover_focus', {'auto': true, if (door != null) 'door': door}, "Couldn't change that.");

  /// FREE: the short string drawn over the artwork. Pass an empty string to
  /// take it off. This is a write, never a regeneration – the artwork holds no
  /// text, so the platform draws this over it.
  Future<String?> setMotifDisplay(String text) =>
      _motifWrite('set_motif_display', {'text': text}, "Couldn't change that word.");

  /// How the words on the artwork sit – one part at a time ({'size': 's'},
  /// {'place': 'top'}, {'tilt': 'straight'}); '' clears that part. Staged
  /// like the words (Journey 19).
  Future<String?> setMotifDisplayStyle(Map<String, String> style) =>
      _motifWrite('set_motif_display', {'style': style}, "Couldn't move those words.");

  /// EVENT-IMAGE-PLAN §3/§4 — the variant, the band height and the host's own
  /// picture, as one block on the build. Separate from [motif] because an event
  /// can have a picture and no generated artwork at all.
  Map<String, dynamic>? get artwork {
    final a = _build?['artwork'];
    return a is Map ? _normalizeMap(a) : null;
  }

  /// FREE: the event's own picture, through either door – a file the host just
  /// uploaded (`url`), or a thing they NAMED and the platform resolved
  /// (`query` + `kind`: music, movie, tv, book, logo, or photo). Pass an empty
  /// url to take it off.
  ///
  /// CREATE-PLAN §16: or a result tapped in the picture picker (`pick`, the
  /// signed id `searchPictures` handed out — never a URL).
  Future<String?> setCoverImage({String? url, String? query, String? kind, String? pick}) =>
      _motifWrite(
        'set_cover_image',
        {
          if (url != null) 'url': url,
          if (query != null) 'query': query,
          if (kind != null) 'kind': kind,
          if (pick != null) 'pick': pick,
        },
        "Couldn't set that picture.",
      );

  /// MEDIA-AUDIT U2 — a picker result turned into an address for the page's
  /// Background photo (a stock photo comes back as Mimi's own copy). The
  /// caller stages it as the theme's `background_image`.
  Future<({String? url, String? error})> resolvePicturePick(String pick) async {
    if (!_joined || _channel == null) return (url: null, error: "You're not connected.");
    try {
      final reply = await _channel!
          .push('resolve_picture_pick', {'pick': pick}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      if (reply.isOk && body['url'] is String) return (url: body['url'] as String, error: null);
      return (url: null, error: '${body['message'] ?? "Couldn't use that picture."}');
    } catch (_) {
      return (url: null, error: "Couldn't use that picture.");
    }
  }

  /// CREATE-PLAN §16 — ONE PAGE of the picture picker. `tab` is `photos`,
  /// `gifs`, or a named kind (`music`, `movie`, `tv`, `book`, `logo`); an empty
  /// query on Photos or GIFs is the provider's own curated / trending page.
  /// Each result is `{id, thumb, credit, provider, width, height}` — the id is
  /// what [setCoverImage] takes as `pick`.
  Future<({List<Map<String, dynamic>> results, bool more, String? error})> searchPictures({
    required String tab,
    String query = '',
    int page = 0,
  }) async {
    if (!_joined || _channel == null) {
      return (results: const <Map<String, dynamic>>[], more: false, error: "You're not connected.");
    }
    try {
      final reply = await _channel!
          .push('search_pictures', {'tab': tab, 'query': query, 'page': page}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (!reply.isOk) {
        return (
          results: const <Map<String, dynamic>>[],
          more: false,
          error: body['message']?.toString() ?? "Couldn't search just now.",
        );
      }
      final raw = body['results'];
      return (
        results: raw is List
            ? raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
            : const <Map<String, dynamic>>[],
        more: body['more'] == true,
        error: null,
      );
    } catch (e) {
      debugPrint('search_pictures error: $e');
      return (results: const <Map<String, dynamic>>[], more: false, error: "Couldn't search just now.");
    }
  }

  /// The picker's mood chips for THIS event (its own words first). Empty on
  /// any failure — the picker still works without chips.
  /// THE STICKERS THIS EVENT IS OFFERED (Journey 21), in groups – its
  /// occasion's, its month's, then the everyday set – from the server
  /// (`Autogenesis.Stickers`). Asked once per open event; empty when the
  /// answer could not come, and the caller falls back to `kEventEmoji`.
  Future<List<({String key, String label, List<String> stickers})>>? _stickerGroups;

  Future<List<({String key, String label, List<String> stickers})>> stickerGroups() =>
      _stickerGroups ??= _fetchStickerGroups();

  Future<List<({String key, String label, List<String> stickers})>> _fetchStickerGroups() async {
    if (!_joined || _channel == null) {
      _stickerGroups = null;
      return const [];
    }
    try {
      final reply = await _channel!.push('sticker_set', {}).future.timeout(const Duration(seconds: 10));
      final raw = _normalizeMap(reply.response)['groups'];
      if (!reply.isOk || raw is! List) {
        _stickerGroups = null;
        return const [];
      }
      return [
        for (final g in raw.whereType<Map>())
          if (g['stickers'] is List && (g['stickers'] as List).isNotEmpty)
            (
              key: '${g['key'] ?? ''}',
              label: '${g['label'] ?? ''}',
              stickers: [for (final s in g['stickers'] as List) '$s'],
            ),
      ];
    } catch (e) {
      debugPrint('sticker_set error: $e');
      _stickerGroups = null;
      return const [];
    }
  }

  Future<List<String>> pictureMoods() async {
    if (!_joined || _channel == null) return const [];
    try {
      final reply = await _channel!.push('picture_moods', {}).future.timeout(const Duration(seconds: 10));
      final raw = _normalizeMap(reply.response)['moods'];
      if (!reply.isOk || raw is! List) return const [];
      return raw.map((m) => '$m').where((m) => m.trim().isNotEmpty).toList();
    } catch (e) {
      debugPrint('picture_moods error: $e');
      return const [];
    }
  }

  Future<String?> _motifWrite(
    String event,
    Map<String, dynamic> params,
    String fallback,
  ) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push(event, params, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      _lastWriteWaiting = reply.isOk && body['waiting'] == true;
      if (reply.isOk) {
        // WALK-LOG journey 7: in edit mode the artwork waits in the draft
        // like the rest of the Look sheet – Save turns on, Discard drops it.
        // Outside it (`waiting`) it waits too, and the build that came back
        // is the live one.
        if (body['staged'] == true) {
          _draftActive = true;
          _draftHasChanges = true;
          _draftCanUndo = true;
          _draftCanRedo = false;
          _draftTouchedAt = DateTime.now();
        }
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
        }
        notifyListeners();
        return null;
      }
      return body['message']?.toString() ?? fallback;
    } catch (e) {
      debugPrint('$event error: $e');
      return fallback;
    }
  }

  /// ONE MODEL CALL: new artwork, optionally in the host's own words.
  ///
  /// Queued rather than awaited — generation is a model call and a sheet must
  /// not sit on one. The event keeps the artwork it has until the new one
  /// lands, which arrives with the next build payload.
  Future<String?> regenerateMotif({String? prompt, String? door}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('regenerate_motif', {if (prompt != null) 'prompt': prompt, if (door != null) 'door': door}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (reply.isOk) {
        _motifMaking = true;
        notifyListeners();
        return null;
      }
      return _normalizeMap(reply.response)['message']?.toString() ??
          "Couldn't start new artwork.";
    } catch (e) {
      debugPrint('regenerate_motif error: $e');
      return "Couldn't start new artwork.";
    }
  }

  /// RUN-IT-AGAIN: who could come along to a copy — `{came, yes, none}`, each
  /// `{count, unreachable, available, rule}`. Null when it couldn't be read;
  /// the sheet still offers the choice, just without numbers.
  Future<Map<String, dynamic>?> forkPeople() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('fork_people', {}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk && body['options'] is Map) return _normalizeMap(body['options']);
      return null;
    } catch (e) {
      debugPrint('fork_people error: $e');
      return null;
    }
  }

  /// SKELETON §7: run it again — a NEW event with the same page and none of
  /// the history. [people] is "came" | "yes" | "none": who from this event is
  /// INVITED to the copy (an invitation, never a membership). [lifecycle] and
  /// [lifecycle_param] give the copy a different time shape; omitted, the
  /// server's carry rule applies. Returns the reply — `build` (the new
  /// build's summary), `invited`, `skipped` — or null on failure.
  Future<Map<String, dynamic>?> forkEvent({
    String people = 'none',
    String? lifecycle,
    String? lifecycleParam,
    // Which door started it (settings | next_up | ask_mimi | edit_box) –
    // telemetry only.
    String door = 'settings',
    // UX-AUDIT-6 H1: also invite everyone still waiting for a spot.
    bool waitlist = false,
    // A shop's things: "full" (start full again) or "left" (keep what was left).
    String stock = 'full',
    // An auction's lots: "unsold" (bring them, as posted) or "none".
    String lots = 'unsold',
  }) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('fork_event', {
            'people': people,
            if (waitlist) 'waitlist': true,
            if (stock == 'left') 'stock': 'left',
            if (lots == 'none') 'lots': 'none',
            'door': door,
            if (lifecycle != null) 'lifecycle': lifecycle,
            if (lifecycleParam != null) 'lifecycle_param': lifecycleParam,
          }, const Duration(seconds: 30))
          .future
          .timeout(const Duration(seconds: 30));
      final body = _normalizeMap(reply.response);
      if (reply.isOk && body['build'] is Map) {
        return {
          'build': _normalizeMap(body['build']),
          'invited': body['invited'] is int ? body['invited'] : 0,
          'skipped': body['skipped'] is int ? body['skipped'] : 0,
          'waiting': body['waiting'] is int ? body['waiting'] : 0,
        };
      }
      return null;
    } catch (e) {
      debugPrint('fork_event error: $e');
      return null;
    }
  }

  /// SKELETON §7: start it over — the SAME event, rows cleared and guest list
  /// emptied. Destructive; the caller confirms first.
  Future<String?> resetEvent() async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('reset_event', {}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't start it over.";
    } catch (e) {
      debugPrint('reset_event error: $e');
      return "Couldn't start it over.";
    }
  }

  // ── ONE-PANEL-PLAN §4: SETTINGS WAIT FOR SAVE ─────────────────────────────
  //
  // Make it yours, edit mode and Settings are one panel, and everything in it
  // waits for Save. While this screen is in the edit session the server
  // HOLDS a settings save instead of writing it: the reply says `staged`, its
  // `build` is the event as the save would leave it (the page, the
  // countdown and every row repaint from it), and `lines` are what Save will
  // write. A desk card asks for the same with `stage: true` and keeps the host
  // on the live event. Save writes them (`publishDraft`), Discard drops them.

  /// Did the last settings call wait for Save rather than write? Read right
  /// after the call – Settings skips "tell everyone?" and the plan's move,
  /// which belong to Save now, and says the change is waiting.
  bool lastSaveStaged = false;

  /// Did the last [stageBuildFacts] never reach the server (no connection, no
  /// reply)? Only then is sending the same edit again the answer – a refusal
  /// would only be refused again (WALK 2026-10-09 F15).
  bool lastStageUnreached = false;

  void _readStaged(Map<String, dynamic> body) {
    if (body['staged'] != true) return;
    lastSaveStaged = true;
    _draftActive = true;
    _draftHasChanges = true;
    _draftCanUndo = true;
    _draftCanRedo = false;
    _draftTouchedAt = DateTime.now();
    final lines = body['lines'];
    if (lines is List) _draftFactLines = _factLines(lines);
  }

  /// "What Mimi read", from the event as this screen's unsaved changes leave
  /// it – the server sends it with every copy of the event an editing screen
  /// gets. Null outside the edit session (the desk's own table is the one).
  List<Map<String, dynamic>>? get stagedSetupFacts {
    final f = _build?['setup_facts'];
    return f is List ? [for (final m in f.whereType<Map>()) _normalizeMap(m)] : null;
  }

  /// Make it yours' chips and the desk's details row, HELD FOR SAVE on the
  /// event's own channel (the account channel's `set_build_facts` door,
  /// checked now and written at Save). Same answers as that door: null on
  /// success, a sentence otherwise; answered votes are asked about first.
  Future<String?> stageBuildFacts({
    Map<String, dynamic>? timeShape,
    String? audience,
    Map<String, dynamic>? details,
    bool? placeVote,
    List<String> cohostEmails = const [],
    List<String> clear = const [],
    Future<bool> Function(String kind, int votes)? confirmVoteRemoval,
    VoidCallback? onShapeLocked,
    bool createCall = false,
    int? placeId,
    String? placeHow,
    Map<String, dynamic>? savePlace,
    String? name,
  }) async {
    lastSaveStaged = false;
    lastStageUnreached = false;
    if (!_joined || _channel == null) {
      lastStageUnreached = true;
      return "You're not connected.";
    }
    final payload = <String, dynamic>{
      'stage': true,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (placeId != null) 'place_id': placeId,
      if (placeHow != null) 'place_how': placeHow,
      if (savePlace != null) 'save_place': savePlace,
      if (timeShape != null) 'time_shape': timeShape,
      if (audience != null) 'audience': audience,
      if (details != null && details.isNotEmpty) 'details': details,
      if (placeVote != null) 'place_vote': placeVote,
      if (cohostEmails.isNotEmpty) 'cohost_emails': cohostEmails,
      if (clear.isNotEmpty) 'clear': clear,
      if (createCall) 'create_call': true,
    };
    try {
      var reply = await _channel!.push('stage_build_facts', payload).future.timeout(const Duration(seconds: 10));
      var body = _normalizeMap(reply.response);
      if (!reply.isOk && body['code'] == 'votes_cast') {
        final ok = confirmVoteRemoval != null &&
            await confirmVoteRemoval('${body['kind']}', (body['votes'] as num?)?.toInt() ?? 0);
        if (!ok) return null;
        payload['confirm_retract'] = true;
        reply = await _channel!.push('stage_build_facts', payload).future.timeout(const Duration(seconds: 10));
        body = _normalizeMap(reply.response);
      }
      if (!reply.isOk) {
        if (body['code'] == 'shape_locked' && onShapeLocked != null) {
          onShapeLocked();
          return null;
        }
        return body['message']?.toString() ?? "That didn't save";
      }
      _readStaged(body);
      if (body['build'] is Map) _build = _normalizeMap(body['build']);
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('stage_build_facts error: $e');
      lastStageUnreached = true;
      return "That didn't save – check your connection.";
    }
  }

  Future<String?> setEventDetails(Map<String, dynamic> details, {String? door, bool stage = false}) async {
    lastSaveStaged = false;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('set_event_details', {
            'details': details,
            if (door != null) 'door': door,
            if (stage) 'stage': true,
          })
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        _readStaged(body);
        _readAnnounce(body);
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't save the details.";
    } catch (e) {
      debugPrint('set_event_details error: $e');
      return "Couldn't save the details.";
    }
  }

  /// CALLS-PLAN §3: the event's Zoom meeting, as THIS host can act on it –
  /// `{offer: connect|create|created|null, zoom_account, recordings: {available,
  /// on}, sync_failed}`. Null when it could not be read.
  Future<Map<String, dynamic>?> callStatus() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('call_status', {}).future.timeout(const Duration(seconds: 10));
      return reply.isOk ? _normalizeMap(reply.response) : null;
    } catch (e) {
      debugPrint('call_status error: $e');
      return null;
    }
  }

  /// "Create the Zoom meeting". Answers like a details save (the link lands on
  /// the event, and what the audience is owed comes back). Null on success,
  /// else the words to show.
  Future<String?> callCreate({String door = 'settings'}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('call_create', {'door': door}, const Duration(seconds: 25))
          .future
          .timeout(const Duration(seconds: 25));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        _readAnnounce(body);
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Zoom didn't create the meeting.";
    } catch (e) {
      debugPrint('call_create error: $e');
      return "Zoom didn't create the meeting.";
    }
  }

  /// CALLS-PLAN §4: "Add Zoom recordings to Memories". Null on success.
  Future<String?> callRecordingsSet(bool on) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('call_recordings_set', {'on': on}).future.timeout(const Duration(seconds: 10));
      return reply.isOk ? null : (_normalizeMap(reply.response)['message']?.toString() ?? "Couldn't change that.");
    } catch (e) {
      debugPrint('call_recordings_set error: $e');
      return "Couldn't change that.";
    }
  }

  /// ANNOUNCE-PLAN §1: both writers of the material facts answer with what
  /// the audience is now owed. The later reply wins — a save that moves the
  /// date and then the details sends two, and the second is computed after
  /// both writes, so it is the complete picture.
  void _readAnnounce(Map<String, dynamic> body) {
    if (!body.containsKey('announce')) return;
    final a = body['announce'];
    _pendingAnnounce = a is Map ? _normalizeMap(a) : null;
    // The words ride the same replies, only when THIS save moved a fact –
    // so a reply with `announce` and no `words` means there are none now.
    final w = body['words'];
    _pendingWords = w is List ? [for (final l in w) if (l is Map) _normalizeMap(l)] : null;
  }

  /// Write the rewrite the host was shown, for the lines they kept. The
  /// server recomputes it from the words as they stand.
  Future<String?> updateWords(List<String> keys) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('update_words', {'keys': keys}).future.timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't update the words.";
    } catch (e) {
      debugPrint('update_words error: $e');
      return "Couldn't update the words.";
    }
  }

  /// "Leave them": the host decided, so the desk stops asking.
  Future<String?> keepWords() async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('keep_words', const {}).future.timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't save that.";
    } catch (e) {
      debugPrint('keep_words error: $e');
      return "Couldn't save that.";
    }
  }

  /// Only when the key is PRESENT, for the same reason [_readAnnounce] checks:
  /// the details sheet saves the date and then the details, and the second
  /// reply carries no plan offer — reading its absence as "nothing to move"
  /// would throw away the first one's answer.
  void _readPlanMove(Map<String, dynamic> body) {
    if (!body.containsKey('plan')) return;
    final p = body['plan'];
    _pendingPlanMove = p is Map ? _normalizeMap(p) : null;
  }

  /// The host says yes to the shift they were shown. Days, and nothing else —
  /// which rows move and what their new dates are is re-derived server-side
  /// from the page's own `agenda` declaration.
  Future<String?> movePlan(int days) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('move_plan', {'days': days})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ??
          "Couldn't move the plan.";
    } catch (e) {
      debugPrint('move_plan error: $e');
      return "Couldn't move the plan.";
    }
  }

  /// ROUNDS-PLAN §1: the host's "when" edit — a dated event's date, or a
  /// series' cadence and/or moved next occurrence (`nextDate` '' clears the
  /// move). Server-gated to hosts; every consumer (rail, countdown,
  /// reminders, .ics, rollover) re-projects from the one write. Returns
  /// null on success or a user-facing error line.
  /// `endsOn` is SERIES-END: the last day of a repeat, or '' to clear it and
  /// let the series run on.
  /// `deadline` is a GOAL's day to be done by — optional, and '' clears it.
  /// A drive is two-fold (a target and, sometimes, a deadline); the target
  /// travels with the outcome rows, this is the time half.
  Future<String?> setWhen({
    String? date,
    String? cadence,
    String? nextDate,
    String? endsOn,
    String? deadline,
    bool stage = false,
  }) async {
    lastSaveStaged = false;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('set_when', {
            if (date != null) 'date': date,
            if (cadence != null) 'cadence': cadence,
            if (nextDate != null) 'next_date': nextDate,
            if (endsOn != null) 'ends_on': endsOn,
            if (deadline != null) 'deadline': deadline,
            if (stage) 'stage': true,
          })
          .future
          .timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        _readStaged(body);
        _readAnnounce(body);
        _readPlanMove(body);
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
          notifyListeners();
        }
        return null;
      }
      return body['message']?.toString() ?? "Couldn't save when it happens.";
    } catch (e) {
      debugPrint('set_when error: $e');
      return "Couldn't save when it happens.";
    }
  }

  /// GROUP-PICKS — switch the day or the place between decided and "the group
  /// picks". [day] false needs the [date] (or [cadence]) to go back to. When
  /// the switch would throw away answers, [confirmVoteRemoval] is asked with
  /// the count; true resends with the host's go-ahead. Returns null on
  /// success (including a host who chose to keep the vote), or a line to show.
  Future<String?> setGroupPicks({
    bool? day,
    bool? place,
    String? date,
    String? cadence,
    // ROUND-DAY-PLAN: who picks a day that is still open – 'guests' | 'host'.
    String? dayBy,
    Future<bool> Function(String kind, int votes)? confirmVoteRemoval,
  }) async {
    lastSaveStaged = false;
    if (!_joined || _channel == null) return "You're not connected.";
    final payload = <String, dynamic>{
      if (day != null) 'day': day,
      if (place != null) 'place': place,
      if (date != null) 'date': date,
      if (cadence != null) 'cadence': cadence,
      if (dayBy != null) 'day_by': dayBy,
    };
    try {
      var reply = await _channel!.push('set_group_picks', payload, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      var body = _normalizeMap(reply.response);

      if (!reply.isOk && body['code'] == 'votes_cast') {
        final ok = confirmVoteRemoval != null &&
            await confirmVoteRemoval('${body['kind']}', (body['votes'] as num?)?.toInt() ?? 0);
        if (!ok) return null;
        payload['confirm_retract'] = true;
        reply = await _channel!.push('set_group_picks', payload, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
        body = _normalizeMap(reply.response);
      }

      if (reply.isOk) {
        _readStaged(body);
        if (body['build'] is Map) _build = _normalizeMap(body['build']);
        notifyListeners();
        return null;
      }
      return body['message']?.toString() ?? "That didn't save.";
    } catch (e) {
      debugPrint('set_group_picks error: $e');
      return "That didn't save.";
    }
  }

  /// TIME-SHAPE-PLAN §3: what this event's time shape can become, and how —
  /// `{shape, fresh, over, retro, moves: {dated|recurring|goal|ongoing|tbd:
  /// same|in_place|fresh|group|clone}, cadences: [{cadence, label, phrase}]}`.
  /// Settings and the fact chips offer exactly the moves this allows, so
  /// neither shows a choice the server would refuse. Host-only server-side;
  /// null when it could not be read.
  Future<Map<String, dynamic>?> shapeOptions() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('shape_options', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      return body['moves'] is Map ? body : null;
    } catch (e) {
      debugPrint('shape_options error: $e');
      return null;
    }
  }

  /// TIME-SHAPE-PLAN §1: check a change to the event's facts before the host
  /// taps — `{ok: true, change, confirm: {title, body, ok, lines}}`, or
  /// `{ok: false, code, message}` (code `clone` carries the `shape` a copy
  /// would take). The words come from the server so every door says the same.
  Future<Map<String, dynamic>> previewFactChange(
    Map<String, dynamic> change, {
    String door = 'settings',
  }) async {
    if (!_joined || _channel == null) {
      return {'ok': false, 'message': "You're not connected."};
    }
    try {
      final reply = await _channel!
          .push('preview_fact_change', {'change': change, 'door': door}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) return {...body, 'ok': true};
      return {...body, 'ok': false, 'message': body['message']?.toString() ?? "Couldn't check that change."};
    } catch (e) {
      debugPrint('preview_fact_change error: $e');
      return {'ok': false, 'message': "Couldn't check that change."};
    }
  }

  /// TIME-SHAPE-PLAN §1: write a change through the platform's one fact
  /// writer. On success returns `{ok: true, build, lines, announce, plan,
  /// round_closed, rebuilding}` and the announce and plan offers land on this
  /// service exactly as a [setWhen] save leaves them. When the change would
  /// throw away answered votes, [confirmVoteRemoval] is asked and true resends
  /// with the host's go-ahead; a host who keeps the vote gets `code: declined`.
  Future<Map<String, dynamic>> applyFactChange(
    Map<String, dynamic> change, {
    Future<bool> Function(String kind, int votes)? confirmVoteRemoval,
    // Which door the host used – settings | next_up | ask_mimi | edit_box.
    // Telemetry only; the server writes the same change whichever it is.
    String door = 'settings',
    // ONE-PANEL-PLAN §4: a desk card's change waits for Save.
    bool stage = false,
  }) async {
    lastSaveStaged = false;
    if (!_joined || _channel == null) {
      return {'ok': false, 'message': "You're not connected."};
    }
    final payload = <String, dynamic>{'change': change, 'door': door, if (stage) 'stage': true};
    try {
      var reply = await _channel!
          .push('apply_fact_change', payload, const Duration(seconds: 30))
          .future
          .timeout(const Duration(seconds: 30));
      var body = _normalizeMap(reply.response);

      if (!reply.isOk && body['code'] == 'votes_cast') {
        final ok = confirmVoteRemoval != null &&
            await confirmVoteRemoval('${body['kind']}', (body['votes'] as num?)?.toInt() ?? 0);
        if (!ok) return {'ok': false, 'code': 'declined'};
        payload['confirm_retract'] = true;
        reply = await _channel!
            .push('apply_fact_change', payload, const Duration(seconds: 30))
            .future
            .timeout(const Duration(seconds: 30));
        body = _normalizeMap(reply.response);
      }

      if (reply.isOk) {
        _readStaged(body);
        _readAnnounce(body);
        _readPlanMove(body);
        if (body['build'] is Map) _build = _normalizeMap(body['build']);
        notifyListeners();
        return {...body, 'ok': true};
      }
      return {...body, 'ok': false, 'message': body['message']?.toString() ?? "Couldn't change that."};
    } catch (e) {
      debugPrint('apply_fact_change error: $e');
      return {'ok': false, 'message': "Couldn't change that."};
    }
  }

  /// ANNOUNCE-PLAN §3: call it off. Owner-only server-side, and it tells the
  /// guests in the same breath — a cancellation nobody hears about is not a
  /// cancellation. Nothing is destroyed: [restoreEvent] puts it back exactly
  /// as it was. Returns null on success, or a user-facing line.
  Future<String?> cancelEvent({String? reason, String? door}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('cancel_event', {
            if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
            if (door != null) 'door': door,
          }, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
          notifyListeners();
        }
        _pendingAnnounce = null;
        return null;
      }
      return body['message']?.toString() ?? "Couldn't call it off.";
    } catch (e) {
      debugPrint('cancel_event error: $e');
      return "Couldn't call it off.";
    }
  }

  /// ROUND-DAY-PLAN §1: what calling off ONE round would say – `{day, when:
  /// ahead | after, text, confirm}` – or an error string. [date] null is the
  /// next round (or, on a series whose day changes, this round).
  Future<Object> roundOffPreview({String? date, String? note}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('round_off', {
            'preview': true,
            if (date != null) 'date': date,
            if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
          }, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) return body;
      return body['message']?.toString() ?? "Couldn't check that one.";
    } catch (e) {
      debugPrint('round_off preview error: $e');
      return "Couldn't check that one.";
    }
  }

  /// ROUND-DAY-PLAN §1: call off ONE round. [text] is the words the host saw
  /// (and maybe edited); the server sends exactly those. null on success.
  /// The last call-off's reach – how many people it went to, and whether the
  /// notice went out – so the confirmation says what happened (WALK, Sep 23
  /// 2026: "everyone on it has been told" of an event nobody was on).
  int? lastRoundOffReached;
  bool? lastRoundOffTold;

  Future<String?> callOffRound({String? date, String? note, String? text, String? door}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('round_off', {
            if (date != null) 'date': date,
            if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
            if (text != null && text.trim().isNotEmpty) 'text': text.trim(),
            if (door != null) 'door': door,
          }, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        lastRoundOffReached = (body['reached'] as num?)?.toInt();
        lastRoundOffTold = body['told'] is bool ? body['told'] as bool : null;
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
          notifyListeners();
        }
        _pendingAnnounce = null;
        return null;
      }
      return body['message']?.toString() ?? "Couldn't call it off.";
    } catch (e) {
      debugPrint('round_off error: $e');
      return "Couldn't call it off.";
    }
  }

  /// ANNOUNCE-PLAN §3: back on, and everyone who was told it was off is told
  /// it isn't.
  /// UX-AUDIT-2 M5: a guest's thread with the hosts – their own, or (for a
  /// host) the one named by [memberKey]. Oldest first; each message is
  /// `{id, from: guest|host, name, body, source, at}`. null when unreachable.
  Future<List<Map<String, dynamic>>?> hostThread({String? memberKey}) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('host_thread', {if (memberKey != null) 'member_key': memberKey}, const Duration(seconds: 15))
          .future
          .timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      final raw = body['messages'];
      return raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
    } catch (e) {
      debugPrint('host_thread error: $e');
      return null;
    }
  }

  /// MESSAGES-PLAN: how many guests are waiting on an answer in Messages →
  /// Guests – the tab's badge. Hosts only; 0 for everyone else.
  int guestLinesWaiting = 0;

  /// MESSAGES-PLAN: Messages → Guests – every guest who has written to the
  /// hosts, newest first (`{member_key, name, last, from, at, waiting}`).
  /// Hosts only. null when unreachable. Refreshes [guestLinesWaiting].
  Future<List<Map<String, dynamic>>?> hostThreads() async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('host_threads', {}, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      if (!reply.isOk) return null;
      final raw = _normalizeMap(reply.response)['threads'];
      final list = raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : <Map<String, dynamic>>[];
      final waiting = list.where((t) => t['waiting'] == true).length;
      if (waiting != guestLinesWaiting) {
        guestLinesWaiting = waiting;
        notifyListeners();
      }
      return list;
    } catch (e) {
      debugPrint('host_threads error: $e');
      return null;
    }
  }

  /// The viewer's own line to the hosts, off their RSVP payload: `{count,
  /// host_replied, started, hosts}`, or null when they never wrote.
  Map<String, dynamic>? get ownHostLine {
    final h = rsvp?['host_thread'];
    return h is Map ? Map<String, dynamic>.from(h) : null;
  }

  /// UX-AUDIT-2 M5: a guest's words to the hosts. [about] is the broadcast id
  /// of a one-way message they are answering from Alerts – the thread opens
  /// with that message in it (MESSAGES-PLAN). null on success.
  Future<String?> hostAsk(String text, {String? about}) => _hostSend('host_ask', {'text': text, 'about': ?about});

  /// UX-AUDIT-2 M5: a host's answer to one guest, on a line the guest
  /// started – only a guest starts one (MESSAGES-PLAN). [entry] is the door
  /// the host came by (messages | push), for telemetry. null on success.
  Future<String?> hostReply(String memberKey, String text, {String? entry}) =>
      _hostSend('host_reply', {'member_key': memberKey, 'text': text, 'entry': ?entry});

  /// The server's code for the last host-thread refusal – `name_required`
  /// when a link guest has not named themselves, which the panel answers with
  /// the name prompt and a retry, as the chat does.
  String? lastHostSendCode;

  Future<String?> _hostSend(String event, Map<String, dynamic> payload) async {
    lastHostSendCode = null;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push(event, payload, const Duration(seconds: 15)).future.timeout(const Duration(seconds: 15));
      if (reply.isOk) return null;
      final body = _normalizeMap(reply.response);
      lastHostSendCode = body['code']?.toString();
      return body['message']?.toString() ?? "That didn't send – try again.";
    } catch (e) {
      debugPrint('$event error: $e');
      return "That didn't send – try again.";
    }
  }

  /// UX-AUDIT-2 M6: contacts with only a number – each gets a pending
  /// invitee on the server, and back comes the text to send each one, with
  /// their own link in it. Nothing is sent from the server.
  Future<List<Map<String, dynamic>>> inviteByText(List<Map<String, dynamic>> contacts) async {
    if (!_joined || _channel == null) throw Exception("You're not connected.");
    final reply = await _channel!
        .push('invite_by_text', {'contacts': contacts}, const Duration(seconds: 30))
        .future
        .timeout(const Duration(seconds: 30));
    final body = _normalizeMap(reply.response);
    if (!reply.isOk) throw Exception(body['message'] ?? "Couldn't get those invitations ready.");
    final raw = body['texts'];
    return raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  }

  /// SEND-PLAN §1 — how this event's invitation goes out.
  /// `{invite: ['email','phone'], host_default: [...], destinations: [...]}`.
  /// `invite: []` is LINK ONLY and is an answer, not an absence.
  Future<Map<String, dynamic>> sendChannels() async {
    if (!_joined || _channel == null) return const {};
    try {
      final reply = await _channel!.push('send_channels', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return const {};
      return _normalizeMap(reply.response);
    } catch (e) {
      debugPrint('send_channels error: $e');
      return const {};
    }
  }

  /// The host's choice for this event. [remember] also makes it their default
  /// on every event they create from now on (UX-AUDIT-7 M3's "My usual setup").
  /// Returns null on success, else a user-facing message.
  Future<String?> setSendChannels(List<String> invite, {bool remember = false}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('set_send_channels', {'invite': invite, if (remember) 'remember': true})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't save that.";
      return null;
    } catch (e) {
      debugPrint('set_send_channels error: $e');
      return "Couldn't reach the server – try again.";
    }
  }

  /// SEND-PLAN §1 — the ONE invite door, routed by the host's destinations.
  /// The platform emails whoever it should; whoever is left for the host to
  /// text comes back under `texts` for the hand-off panel.
  Future<Map<String, dynamic>> inviteSend(List<Map<String, dynamic>> contacts) async {
    if (!_joined || _channel == null) throw Exception("You're not connected.");
    final reply = await _channel!
        .push('invite_send', {'contacts': contacts}, const Duration(seconds: 60))
        .future
        .timeout(const Duration(seconds: 60));
    final body = _normalizeMap(reply.response);
    if (!reply.isOk) throw Exception(body['message'] ?? "Couldn't send those invitations.");
    return body;
  }

  /// SEND-PLAN §4: the same hand-off, by email. Each contact gets a pending
  /// invitee on the server, and back comes the subject and body to send each
  /// one, with their own link in it. Nothing is sent from the server, and the
  /// host's own address ends up on the From line.
  Future<List<Map<String, dynamic>>> inviteByMail(List<Map<String, dynamic>> contacts) async {
    if (!_joined || _channel == null) throw Exception("You're not connected.");
    final reply = await _channel!
        .push('invite_by_mail', {'contacts': contacts}, const Duration(seconds: 30))
        .future
        .timeout(const Duration(seconds: 30));
    final body = _normalizeMap(reply.response);
    if (!reply.isOk) throw Exception(body['message'] ?? "Couldn't get those invitations ready.");
    final raw = body['mails'];
    return raw is List ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
  }

  /// UX-AUDIT-2 H3: the invitation again, to everyone who has not opened it.
  /// null on success, else the server's reason (e.g. sent too recently).
  Future<String?> resendInvites() async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push('resend_invites', {}, const Duration(seconds: 20)).future.timeout(const Duration(seconds: 20));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't resend.";
    } catch (e) {
      debugPrint('resend_invites error: $e');
      return "Couldn't resend.";
    }
  }

  Future<String?> restoreEvent({String? door}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('restore_event', {if (door != null) 'door': door}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (body['build'] is Map) {
          _build = _normalizeMap(body['build']);
          notifyListeners();
        }
        _pendingAnnounce = null;
        return null;
      }
      return body['message']?.toString() ?? "Couldn't put it back on.";
    } catch (e) {
      debugPrint('restore_event error: $e');
      return "Couldn't put it back on.";
    }
  }

  /// ANNOUNCE-PLAN §4: put a concern down, at the severity it has now — so
  /// the same concern getting worse still comes back. Returns null on
  /// success.
  Future<String?> dismissConcern(String id, {String severity = 'attention'}) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('dismiss_concern', {'id': id, 'severity': severity})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't put that down.";
    } catch (e) {
      debugPrint('dismiss_concern error: $e');
      return "Couldn't put that down.";
    }
  }

  /// The Undo on the snackbar.
  Future<String?> undismissConcern(String id) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('undismiss_concern', {'id': id})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      return _normalizeMap(reply.response)['message']?.toString() ?? "Couldn't undo that.";
    } catch (e) {
      debugPrint('undismiss_concern error: $e');
      return "Couldn't undo that.";
    }
  }

  /// DatePoll lock-in — owner-only server-side: upgrades the page's platform
  /// lifecycle to dated via the guarded set_lifecycle path. Returns null on
  /// success or a user-facing error line; the refreshed build shape arrives
  /// on the build_updated push.
  /// AvailabilityGrid's host lock-in. The slot's weekday becomes the event's
  /// cadence; the server refuses a grid whose columns are not weekdays, and
  /// says why. Returns null on success or a user-facing error line.
  /// POLL LOCK — the third bridge to a platform field, after the date and the
  /// cadence. The tap sends the OPTION ID only; the server reads the venue,
  /// street and coordinates out of the row the pointer declares and writes
  /// them through the same set_event_details path the details sheet uses, so
  /// the change notice and the .ics revision follow on their own.
  ///
  /// `poll` names the vote by its options list: an event may carry several
  /// votes, and only the one that settles the place can be locked in.
  Future<String?> pollLock(String option, String poll) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('poll_lock', {'option': option, 'poll': poll})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final err = _normalizeMap(reply.response);
      return err['message']?.toString() ?? "Couldn't settle the place.";
    } catch (e) {
      debugPrint('poll_lock error: $e');
      return "Couldn't settle the place.";
    }
  }

  // ── THE PLACE VOTE (owner, Sep 25 2026 – a platform primitive) ──────────
  //
  // PlaceVote's writes: put a place up, vote (or take it back), take a place
  // off, and the host's lock-in. Identity is the socket's; a guest on the link
  // gives a name and an email first (codes ride [lastRsvpErrorCode], as for a
  // date vote). Null on success, else a sentence to show.

  Future<String?> _placeVoteWrite(String event, Map<String, dynamic> args, String fallback) async {
    lastRsvpErrorCode = null;
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!.push(event, args).future.timeout(const Duration(seconds: 10));
      final body = _normalizeMap(reply.response);
      if (reply.isOk) {
        if (body['state'] is Map) {
          _state = _normalizeMap(body['state']);
          _recomputeDerived();
          notifyListeners();
        }
        // The place settled: "Tell everyone?" rides the reply, and the desk
        // reads again (WALK-LOG Journey 30).
        if (event == 'place_vote_lock') {
          _readAnnounce(body);
          if (desk != null) hostDesk();
        }
        return null;
      }
      lastRsvpErrorCode = body['code']?.toString();
      return body['message']?.toString() ?? fallback;
    } catch (e) {
      debugPrint('$event error: $e');
      return fallback;
    }
  }

  Future<String?> placeVoteSuggest(String collection, Object place) =>
      _placeVoteWrite('place_vote_suggest', {'collection': collection, 'place': place}, "Couldn't put that place up.");

  Future<String?> placeVoteVote(String collection, String option, bool on) =>
      _placeVoteWrite('place_vote_vote', {'collection': collection, 'option': option, 'on': on}, "Couldn't record your vote.");

  Future<String?> placeVoteRemove(String collection, String option) =>
      _placeVoteWrite('place_vote_remove', {'collection': collection, 'option': option}, "Couldn't take that off.");

  Future<String?> placeVoteLock(String collection, String option) =>
      _placeVoteWrite('place_vote_lock', {'collection': collection, 'option': option}, "Couldn't settle the place.");

  Future<String?> slotLock(String slot) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('slot_lock', {'slot': slot})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return null;
      final err = _normalizeMap(reply.response);
      return err['message']?.toString() ?? "Couldn't settle the slot.";
    } catch (e) {
      debugPrint('slot_lock error: $e');
      return "Couldn't settle the slot.";
    }
  }

  /// Who is this? The name, the links they chose to publish and their public
  /// upcoming events, for the person sheet. Server-gated twice: the caller has
  /// to be admitted to the guest list, and the subject has to be on this
  /// event. A token guest resolves to a name and nothing else, which is the
  /// sign-in incentive rather than a hole.
  Future<Map<String, dynamic>?> personCard(String memberKey) async {
    if (!_joined || _channel == null || memberKey.isEmpty) return null;
    try {
      final reply = await _channel!
          .push('person_card', {'member_key': memberKey})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) return _normalizeMap(reply.response);
      return null;
    } catch (e) {
      debugPrint('person_card error: $e');
      return null;
    }
  }

  Future<String?> datePollLock(String date) async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('date_poll_lock', {'date': date})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        // A tbd page's schedule was seeded with no date to anchor on, so
        // settling one is exactly when to offer to bring it across.
        final body = _normalizeMap(reply.response);
        _readPlanMove(body);
        // WALK-LOG Journey 30: "Tell everyone?" rides the reply, and the desk
        // said "The date is still open" until a reload – read it again now.
        _readAnnounce(body);
        if (desk != null) hostDesk();
        return null;
      }
      final err = _normalizeMap(reply.response);
      return err['message']?.toString() ?? "Couldn't lock the date in.";
    } catch (e) {
      debugPrint('date_poll_lock error: $e');
      return "Couldn't lock the date in.";
    }
  }

  /// ROUNDS-PLAN: the archived rounds behind the NextUp round line. Empty
  /// on any error. Hosts/admitted members get who came + the round's
  /// state; others get dates and counts (server-gated).
  /// UX-AUDIT-7 H3 — the read ACROSS the rounds the last [epochHistory] call
  /// returned: one row per standing "every week", oldest round first, each
  /// mark `came | carried | missed | unknown`. Host-only (the server decides),
  /// so empty for everybody else.
  ///
  /// Attendance used to be legible one round at a time, which meant seeing a
  /// pattern was comparing four sheets by eye — and it is the pattern that
  /// tells a series host somebody has drifted away.
  List<Map<String, dynamic>> lastRegulars = const [];

  /// COMPONENT-CONTRACT-PLAN §4 – one past round, as its Memories page reads
  /// it: `{round, date, from, to, state, collections}` (state and rows only
  /// for a viewer the Past rounds gate admits). Null while not joined or on
  /// any failure; `{'missing': true}` when the server has no such round.
  Future<Map<String, dynamic>?> roundView(String date) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!.push('round_view', {'date': date}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return const {'missing': true};
      return _normalizeMap(reply.response);
    } catch (e) {
      debugPrint('round_view error: $e');
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> epochHistory() async {
    if (!_joined || _channel == null) return const [];
    try {
      final reply = await _channel!.push('epoch_history', {}).future.timeout(const Duration(seconds: 10));
      if (!reply.isOk) return const [];
      final body = _normalizeMap(reply.response);
      final regulars = body['regulars'];
      lastRegulars = regulars is List
          ? regulars.whereType<Map>().map((e) => _normalizeMap(e)).toList()
          : const [];
      final rounds = body['rounds'];
      return rounds is List ? rounds.whereType<Map>().map((e) => _normalizeMap(e)).toList() : const [];
    } catch (e) {
      debugPrint('epoch_history error: $e');
      return const [];
    }
  }

  /// Epoch rollover (events pivot, recurring pages): the owner's "start next
  /// round". Server-side, the AST-declared per-occurrence state/collections
  /// are snapshotted and reset to seeds; the fresh state arrives on the
  /// normal state_updated push. Returns null on success, "no_epochs" when the
  /// page declares no per-round state, or a user-facing error line.
  ///
  /// GAP-PLAN B2: a successful rollover also leaves the server's suggested
  /// "next round" blast in [lastSuggestedBlast] for the screen to offer.
  String? lastSuggestedBlast;

  Future<String?> epochRollover() async {
    if (!_joined || _channel == null) return "You're not connected.";
    try {
      final reply = await _channel!
          .push('epoch_rollover', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        final s = body['suggested_blast']?.toString();
        lastSuggestedBlast = (s == null || s.trim().isEmpty) ? null : s;
        return null;
      }
      final err = _normalizeMap(reply.response);
      if (err['code'] == 'no_epochs') return 'no_epochs';
      return err['message']?.toString() ?? "Couldn't start the next round.";
    } catch (e) {
      debugPrint('epoch_rollover error: $e');
      return "Couldn't start the next round.";
    }
  }


  /// HOST-PLAN §2: `cohost: true` (owner only) invites them AS a co-host —
  /// the elevation lands when they accept. Returns true when they have no
  /// account yet, so they become a co-host once they sign in with that
  /// address (UX-AUDIT-3 M3) – the host's confirmation says exactly that.
  Future<bool> invite(String email, {bool cohost = false}) async {
    if (!_joined) {
      debugPrint('BuildChannel($buildId): cannot invite, not joined');
      return false;
    }
    final push = _channel!.push('invite', {'email': email, if (cohost) 'cohost': true});
    try {
      final reply = await push.future.timeout(const Duration(seconds: 10));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) {
        throw Exception(r['message'] ?? 'Failed to send invite');
      }
      return r['cohost_pending'] == true;
    } catch (e) {
      // The server's refusal is already a sentence for the host ("Mimi only
      // emails invitations to people already on Mimi, or at your school or
      // work…"); "Error sending invite:" in front of it read as a crash.
      throw Exception(e.toString().replaceAll('Exception: ', ''));
    }
  }

  /// INVITE-IMPORT §3: invite everyone on a guest list the host already keeps
  /// somewhere else. `url` is an uploaded CSV/TSV (the same presigned upload
  /// `ingest_csv` uses); the server parses it, finds the addresses and returns
  /// its tally — {sent, skipped, invalid, over_cap, cap, found, unreadable}.
  /// INVITE FROM THE DEVICE'S CONTACTS — the same import, different rows.
  ///
  /// Terminates in the same `Invites.send_many/3` the file import does, so the
  /// cap, the de-duplication and the tally are one implementation and the two
  /// doors share one spam budget. Only the chosen name-and-address pairs are
  /// sent; the address book itself never leaves the device.
  Future<Map<String, dynamic>> inviteContacts(
    List<Map<String, String>> contacts,
  ) async {
    if (!_joined) throw Exception('Not connected to this event.');
    final push = _channel!.push('invite_contacts', {'contacts': contacts}, const Duration(seconds: 45));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 45));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) {
        throw Exception(r['message'] ?? 'Those invitations could not be sent.');
      }
      return r;
    } catch (e) {
      throw Exception(e.toString().replaceAll('Exception: ', ''));
    }
  }

  Future<Map<String, dynamic>> inviteCsv(String url) async {
    if (!_joined) throw Exception('Not connected to this event.');
    final push = _channel!.push('invite_csv', {'url': url}, const Duration(seconds: 45));
    try {
      final reply = await push.future.timeout(const Duration(seconds: 45));
      final r = _normalizeMap(reply.response);
      if (!reply.isOk) throw Exception(r['message'] ?? 'That list could not be imported.');
      return r;
    } catch (e) {
      throw Exception(e.toString().replaceAll('Exception: ', ''));
    }
  }

  Future<void> listInvites() async {
    if (!_joined) return;
    final push = _channel!.push('list_invites', {});
    final reply = await push.future;

    if (reply.isOk) {
      final raw = reply.response as Map;
      _invites = List<Map<String, dynamic>>.from(raw['invites'] ?? []);
      notifyListeners();
    }
  }

  /// One ask. Returns the server's reply – `status` ('evolving' | 'adding')
  /// and `ask`, the token its one `ask_reply` will carry – or null when the
  /// channel is not joined.
  Future<Map<String, dynamic>?> evolve(
    String prompt, {
    List<Map<String, dynamic>>? attachments,
    List<String>? recentPrompts,
    String? suggestionText,
    // AUDIENCE SCOPE (Phase 2): which editor surface tab this evolve
    // addresses ('private' | 'internal' | 'external'). Omitted = internal.
    String? audience,
    // NODE-PINNED QUICK EDIT: the nid of the component the owner
    // long-pressed. The server routes the request to the targeted
    // prop-splice lane pinned to that node's subtree (and escalates to a
    // normal full evolve automatically if the request needs more).
    String? targetNid,
    // MANAGER-PLAN §3: an add the manager proposed — takes the careful
    // backend server-side and is logged with an Undo.
    String? source,
    String? card,
    // AI-DOOR-PLAN: the phase tab the host is on ('before' | 'during' |
    // 'after'); empty or null = the whole page.
    String? phaseTab,
    // AI-DOOR audit: a block from the catalogue Mimi builds – already an
    // addition, so it skips intake and goes straight onto the add queue.
    String? asAdd,
  }) async {
    if (!_joined) {
      debugPrint('BuildChannel($buildId): cannot evolve, not joined');
      return null;
    }

    final payload = <String, dynamic>{'prompt': prompt};
    if (asAdd != null && asAdd.isNotEmpty) payload['as_add'] = asAdd;
    if (source != null) payload['source'] = source;
    if (card != null) payload['card'] = card;
    if (phaseTab != null && phaseTab.isNotEmpty) payload['phase_tab'] = phaseTab;
    if (audience != null && audience.isNotEmpty) {
      payload['audience'] = audience;
    }
    if (targetNid != null && targetNid.isNotEmpty) {
      payload['target_nid'] = targetNid;
    }
    if (attachments != null && attachments.isNotEmpty) {
      payload['attachments'] = attachments;
    }
    // Edit Mode rolling context: the prior instructions this session so the
    // server can resolve references like "bigger". History only; already applied.
    if (recentPrompts != null && recentPrompts.isNotEmpty) {
      payload['recent'] = recentPrompts;
    }
    // Suggestion-origin telemetry: this edit started from a tapped chip.
    if (suggestionText != null) {
      payload['from_suggestion'] = true;
      payload['suggestion_text'] = suggestionText;
    }

    final push = _channel!.push('evolve', payload, const Duration(seconds: 30));

    // The server's own words when it refused (a daily limit, an owner check),
    // as they are; anything else – a dropped socket, a timeout – is ours to
    // word. The text used to arrive as "Error updating the event: Exception: …".
    final PushResponse reply;
    try {
      reply = await push.future.timeout(const Duration(seconds: 30));
    } catch (_) {
      throw Exception("Couldn't reach Mimi – check your connection and try again.");
    }
    if (!reply.isOk) {
      final r = reply.response;
      throw Exception(
        (r is Map && r['message'] is String) ? r['message'] as String : "Couldn't make that change – try again.",
      );
    }
    final r = reply.response;
    return r is Map ? Map<String, dynamic>.from(r) : const <String, dynamic>{};
  }

  // AI-DOOR audit (Sep 29 2026) – THE ASK'S REPLY. The server sends one per
  // ask, to the host who asked: what changed and where, facts staged, adds
  // on their way, artwork queued, a part handed to the desk, or why nothing
  // happened. The Ask box shows the one whose token it is waiting on.
  Map<String, dynamic>? askReply;
  int askReplySeq = 0;

  /// The asks this device has had a reply for (their tokens).
  final Set<String> answeredAsks = {};

  /// Withdraw an ask still waiting its turn (the × on "Next: …"). True when
  /// the server took it back; false once it has started.
  Future<bool> askCancel(String ask) async {
    if (!_joined) return false;
    try {
      final reply = await _channel!.push('ask_cancel', {'ask': ask}, const Duration(seconds: 10)).future;
      return reply.isOk && _normalizeMap(reply.response)['withdrawn'] == true;
    } catch (_) {
      return false;
    }
  }

  /// A whole-page rewrite is running (the server's `draft_rewriting`): hand
  /// edits to the page wait until it lands – the server refuses them too.
  bool draftRewriting = false;

  /// The reply's Undo: undoes exactly that ask's landing, and only while it
  /// is still the draft's latest step. Null on success, else the words.
  /// The new event's note put away: the server forgets it, so it is not
  /// handed over again on the next open. Best-effort.
  void buildNoteSeen() {
    if (!_joined) return;
    try {
      _channel!.push('build_note_seen', {});
    } catch (_) {}
  }

  Future<String?> askUndo(String ask) async {
    if (!_joined) return "Couldn't reach Mimi – try again.";
    try {
      final reply = await _channel!.push('ask_undo', {'ask': ask}, const Duration(seconds: 10)).future;
      if (reply.isOk) {
        final r = _normalizeMap(reply.response);
        _applyTimeTravelBody(r);
        return null;
      }
      final r = reply.response;
      return (r is Map && r['message'] is String) ? r['message'] as String : "Couldn't undo that.";
    } catch (_) {
      return "Couldn't reach Mimi – try again.";
    }
  }

  // EDIT-MODE ADD PALETTE: the server-owned insert catalog, fetched once per
  // session. Ready recipes insert via draftNodeOp('insert', …) and may
  // also supply a prompt for the edit bar.
  List<Map<String, dynamic>> _insertTemplates = [];
  List<Map<String, dynamic>> get insertTemplates =>
      List.unmodifiable(_insertTemplates);

  /// The catalog for the page the host is on (MANUAL-LIFECYCLE-AUDIT F42):
  /// a tile marked `one_per_page` (Date & place) is left out when this page
  /// already holds that block. Read off the live tree, since the catalog is
  /// fetched once – another page's block (the auction's NextUp on Manage)
  /// no longer hides it from a page that has none.
  List<Map<String, dynamic>> placeableHere(List<Map<String, dynamic>> all) {
    final tree = ast;
    final screens = tree?['screens'];
    final name = localState['__screen__']?.toString() ?? tree?['initial_screen']?.toString();
    final page = screens is Map ? screens[name] : tree?['ui'];
    if (page is! Map) return all;
    final types = <String>{};
    void walk(dynamic n) {
      if (n is Map) {
        final t = n['type'];
        if (t is String) types.add(t);
        n.values.forEach(walk);
      } else if (n is List) {
        n.forEach(walk);
      }
    }

    walk(page);
    return [
      for (final t in all)
        if (t['one_per_page'] is! String || !types.contains(t['one_per_page'])) t,
    ];
  }

  // ONE-PASS: ACCEPTED ADDITIONS still being built. The palette below is the
  // instant half of adding a block; this is the half that has to be planned
  // first. The list is server-owned and arrives whole on every change, so the
  // client never reconciles - it replaces. That is what stops a badge
  // outliving the record behind it.
  List<Map<String, dynamic>> _pendingAdds = const [];
  List<Map<String, dynamic>> get pendingAdds => List.unmodifiable(_pendingAdds);

  // THE DESK'S IDEAS: things this event could have. Server-computed by
  // `Shape.additions_for/2` (wants only – every gap is already a desk row),
  // minus whatever is pending or the host turned down. Re-fetched after every
  // pending change and after every landed addition, because both change what
  // is worth offering. (Until Sep 17 2026 this fed a chip rail over the page.)
  List<Map<String, dynamic>> _additions = const [];
  List<Map<String, dynamic>> get additions => List.unmodifiable(_additions);

  /// The ideas the host can tap. Empty for anyone who is not the owner — the
  /// server decides that, not this method.
  Future<void> listAdditions() async {
    if (!_joined || _channel == null) return;
    try {
      final reply = await _channel!
          .push('list_additions', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) return;
      final raw = _normalizeMap(reply.response)['additions'];
      if (raw is! List) return;
      _additions = raw
          .whereType<Map>()
          .map((a) => Map<String, dynamic>.from(a))
          .toList();
      if (!_disposed) notifyListeners();
    } catch (e) {
      debugPrint('list_additions failed: $e');
    }
  }

  /// Accept one suggestion. Returns the pending record so the caller can show
  /// the block as coming immediately; the work lands later over the channel.
  ///
  /// Only the CARD ID travels. The prompt the planner gets is looked up
  /// server-side, so nothing a client composes can reach the model.
  ///
  /// [door] is which desk door it came through – `idea` (the Ideas section)
  /// or `gap` (a "still needs doing" row's Add it) – for telemetry only.
  Future<Map<String, dynamic>?> acceptAddition(String cardId, {String door = 'idea'}) async {
    if (!_joined || _channel == null) return null;
    try {
      final reply = await _channel!
          .push('accept_addition', {'card': cardId, 'door': door})
          .future
          .timeout(const Duration(seconds: 10));
      if (!reply.isOk) {
        // A refusal says why – too many still building, or today's AI edits
        // used up – instead of a chip that silently does nothing.
        final m = _normalizeMap(reply.response);
        _pendingEffects.add({
          'type': 'toast',
          'message': (m['message'] as String?) ?? "Couldn't start that just now.",
          'variant': 'warning',
        });
        notifyListeners();
        return null;
      }
      final body = _normalizeMap(reply.response);
      final rec = body['pending'];
      if (rec is Map) {
        final record = Map<String, dynamic>.from(rec);
        // Optimistic: the pending_adds push follows, but the host tapped and
        // is looking at the spot right now.
        if (!_pendingAdds.any((r) => r['id'] == record['id'])) {
          _pendingAdds = [..._pendingAdds, record];
        }
        // The chip goes with it: the server would drop it from the next rail
        // anyway, and leaving it tappable invites a second start of the same
        // block while the first is still planning.
        _additions = _additions.where((a) => a['card'] != cardId).toList();
        notifyListeners();
        return record;
      }
    } catch (e) {
      debugPrint('accept_addition failed: $e');
    }
    return null;
  }

  /// Clear a failed addition, or drop one before retrying it.
  Future<void> dismissAddition(String id) async {
    if (!_joined || _channel == null) return;
    // Local first: the row is gone from under the host's thumb either way, and
    // the server's push is what makes it true.
    _pendingAdds = _pendingAdds.where((r) => r['id'] != id).toList();
    notifyListeners();
    try {
      await _channel!
          .push('dismiss_addition', {'id': id})
          .future
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('dismiss_addition failed: $e');
    }
  }

  /// AI-DOOR-PLAN: leaving edit mode with adds still building. 'save_now'
  /// lets them land live when they finish (the host said so); 'discard'
  /// drops them. The draft itself is saved or discarded by the caller, with
  /// the same calls the ordinary exit uses.
  Future<void> exitWithAdds(String choice, List<String> ids) async {
    if (!_joined || _channel == null) return;
    if (choice == 'discard') {
      _pendingAdds = _pendingAdds.where((r) => !ids.contains(r['id'])).toList();
      notifyListeners();
    }
    try {
      await _channel!
          .push('exit_with_adds', {'choice': choice, 'ids': ids})
          .future
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('exit_with_adds failed: $e');
    }
  }

  /// What is still coming, on join or after a reconnect. The server answers
  /// with an empty list for anyone who is not the owner.
  Future<void> listPendingAdds() async {
    if (!_joined || _channel == null) return;
    try {
      final reply = await _channel!
          .push('list_pending_adds', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        _applyPendingAdds(_normalizeMap(reply.response)['pending']);
      }
    } catch (e) {
      debugPrint('list_pending_adds failed: $e');
    }
  }

  void _onPendingAdds(Message message) {
    _applyPendingAdds(_normalizeMap(message.payload)['pending']);
  }

  /// "Not for this event" on one idea: never offered again here. The reply is
  /// the refreshed list, so the next idea takes its place.
  Future<void> declineIdea(String cardId) async {
    if (!_joined || _channel == null) return;
    // Local first: the row leaves from under the host's thumb either way.
    _additions = _additions.where((a) => a['card'] != cardId).toList();
    notifyListeners();
    try {
      final reply = await _channel!
          .push('decline_idea', {'card': cardId})
          .future
          .timeout(const Duration(seconds: 10));
      final raw = _normalizeMap(reply.response)['additions'];
      if (reply.isOk && raw is List) {
        _additions = raw.whereType<Map>().map((a) => Map<String, dynamic>.from(a)).toList();
        if (!_disposed) notifyListeners();
      }
    } catch (e) {
      debugPrint('decline_idea failed: $e');
    }
  }

  /// Undo on the "Added …" notice. Returns null when it came back out, else
  /// the server's sentence for why it could not.
  Future<String?> undoAddition(String id) async {
    if (!_joined || _channel == null) return "Couldn't reach the event – try again.";
    try {
      final reply = await _channel!
          .push('undo_addition', {'id': id}, const Duration(seconds: 20))
          .future
          .timeout(const Duration(seconds: 20));
      if (reply.isOk) {
        // The idea it came from may be worth offering again.
        unawaited(listAdditions());
        return null;
      }
      return (_normalizeMap(reply.response)['message'] as String?) ?? "Couldn't undo that.";
    } catch (e) {
      debugPrint('undo_addition failed: $e');
      return "Couldn't undo that – try again.";
    }
  }

  // The landing rides the effect queue the screen already drains, as a
  // PLATFORM effect: nothing generated can emit it (the action vocabulary is
  // closed server-side), and it reaches the one screen that can mark the block.
  void _onAdditionLanded(Message message) {
    _pendingEffects.add({..._normalizeMap(message.payload), 'type': 'addition_landed'});
    if (!_disposed) notifyListeners();
  }

  void _applyPendingAdds(Object? raw) {
    if (raw is! List) return;
    _pendingAdds = raw
        .whereType<Map>()
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
    if (!_disposed) notifyListeners();
    // A landed addition satisfies an expectation and a dismissed one frees its
    // chip again, so both change the rail. Not awaited: the strip is already
    // correct, and the chips can settle a beat later.
    unawaited(listAdditions());
  }

  Future<List<Map<String, dynamic>>> listInsertTemplates() async {
    if (!_joined || _channel == null) return const [];
    if (_insertTemplates.isNotEmpty) return insertTemplates;
    try {
      final reply = await _channel!
          .push('list_insert_templates', {})
          .future
          .timeout(const Duration(seconds: 10));
      if (reply.isOk) {
        final body = _normalizeMap(reply.response);
        final raw = body['templates'];
        if (raw is List) {
          _insertTemplates = raw
              .whereType<Map>()
              .map((t) => Map<String, dynamic>.from(t))
              .toList();
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('list_insert_templates failed: $e');
    }
    return insertTemplates;
  }

  /// CAPTURE DIAGNOSIS (Edit Mode): hand the server an uploaded crop of the
  /// rendered app (already through the validated prompt-upload presign flow)
  /// plus the nids of the blocks under the selection and an optional owner
  /// note. The server reads it with the vision model and returns
  /// {diagnosis, severity, fix_prompt}. Read-only — the fix itself goes
  /// through the normal evolve → draft → publish path. Throws on failure.
  Future<Map<String, dynamic>> diagnoseCapture({
    required String imageUrl,
    List<String> nids = const [],
    String? note,
  }) async {
    if (!_joined || _channel == null) {
      throw Exception('Not connected to this event yet.');
    }
    final push = _channel!.push('diagnose_capture', {
      'image_url': imageUrl,
      if (nids.isNotEmpty) 'nids': nids,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    }, const Duration(seconds: 40));
    // The server runs the vision model in a Task and replies via socket_ref
    // (same pattern as ask_assistant) — keep this LONGER than the server's
    // model ceiling so a slow-but-successful read surfaces its real result.
    final reply = await push.future.timeout(const Duration(seconds: 40));
    if (!reply.isOk) {
      final msg =
          (reply.response is Map ? (reply.response as Map)['message'] : null) ??
          "Couldn't read that capture.";
      throw Exception('$msg');
    }
    final body = _normalizeMap(reply.response);
    if (body['error'] != null) throw Exception('${body['error']}');
    return body;
  }

  /// PER-SURFACE STATE (Phase 2): report which surface is active. The server
  /// records the namespace AND returns that tab's own state, which we swap in so
  /// the tab shows its own state (not the previous tab's). One round trip.
  Future<void> setActiveSurface(String tab) async {
    if (!_joined || _channel == null) return;
    // Track the most recent request so an out-of-order reply from a superseded
    // switch can't clobber the tab the user actually landed on.
    _surfaceRequest = tab;

    // LANDING ON THE SURFACE THE JOIN JUST MOUNTED is not a switch. The join
    // reply already carried that surface's full state and the server already
    // routes this socket to it, so the round trip only re-ran the whole mount
    // (every saved version, the state rows, the RSVP payload) to send back
    // what is on screen. Live pushes keep it current from here. One use: the
    // next call is a real switch, or a return to this tab, and reads.
    final mounted = _joinMountedSurface;
    _joinMountedSurface = null;
    if (mounted != null && surfaceNsFor(tab) == mounted && mounted == _activeSurfaceNs) {
      return;
    }

    // INSTANT SWAP (Phase 6r3): before the round-trip, land the tab on its
    // own state — the cached copy when we've visited it this session, else
    // the target tree's baked seeds (which carry the _cN text content) — so
    // the new tab NEVER renders against the previous tab's state. The server
    // reply below remains authoritative and refreshes whatever we swapped in.
    final ns = surfaceNsFor(tab);
    if (ns != _activeSurfaceNs) {
      final cached = _surfaceStates[ns];
      final provisional =
          cached ?? _seedStateFor(tab) ?? const <String, dynamic>{};
      _activeSurfaceNs = ns;
      _state = Map<String, dynamic>.from(provisional);
      _recomputeDerived();
      notifyListeners();
    }

    try {
      final reply = await _channel!
          .push('set_active_surface', {'surface': tab})
          .future
          .timeout(const Duration(seconds: 8));
      if (reply.isOk) {
        // A newer switch already went out while this was in flight — its reply
        // is the source of truth, so drop this stale surface payload.
        if (_surfaceRequest != tab) return;
        _applyFullState(_normalizeMap(reply.response));
        // CRITICAL: _applyFullState swaps in this tab's state/ast but does NOT
        // notify on its own (every other caller notifies right after). Without
        // this, the mounted surface's state is held but never painted — the tab
        // shows the previously-rendered state until some later dispatch happens
        // to notify.
        notifyListeners();
      }
    } catch (e) {
      debugPrint('set_active_surface failed: $e');
    }
  }

  // The surface tab of the most recent setActiveSurface request (for dropping
  // stale, out-of-order replies).
  String? _surfaceRequest;

  void clearPendingEffects() => _pendingEffects.clear();

  // Some effects are CLIENT-CONTROL, not UI: a `navigate` emitted by a
  // server-executed sequence (e.g. "select row → update_state → navigate to
  // detail") changes the per-client active screen, which lives here in
  // _localState — not in the UI's effect drain. Apply those here and return true
  // so they aren't also queued as a UI effect. Returns false for ordinary UI
  // effects (toast/copy/open_url/…), which fall through to _pendingEffects.
  bool _applyControlEffect(Map<String, dynamic> e) {
    if (e['type'] == 'navigate') {
      final screen = e['screen']?.toString();
      if (screen != null && screen.isNotEmpty) {
        final params = e['params'];
        final paramsMap = params is Map
            ? Map<String, dynamic>.from(params)
            : <String, dynamic>{};
        // present:"sheet" → host mounts an overlay; skip the in-place swap.
        //
        // Goes through _setScreen so a SERVER-executed navigate maintains the
        // back trail exactly like the client-local one. It used to write
        // __screen__ bare, so any navigate that arrived as an effect — the last
        // step of a sequence, a conditional branch, a trigger — moved the user
        // forward without pushing __screen_stack__. PageHeader's back control
        // reads that stack: an unpushed hop meant back either skipped the
        // screen you came from or vanished entirely, and it looked like a
        // rendering bug rather than a missing push.
        if (!_routeAsSheet(screen, paramsMap)) {
          _setScreen(screen, paramsMap);
        }
      }
      return true;
    }
    return false;
  }

  // ====================================================================
  // INTERNAL
  // ====================================================================

  Map<String, dynamic> _normalizeMap(dynamic input) {
    if (input == null) return {};
    if (input is! Map) return {};
    return input.map((k, v) => MapEntry(k.toString(), _normalizeValue(v)));
  }

  dynamic _normalizeValue(dynamic value) {
    if (value is Map) return _normalizeMap(value);
    if (value is List) return value.map(_normalizeValue).toList();
    return value;
  }

  Future<void>? _fontsWarming;

  /// The page's fonts, waited on for at most [cap] – for the event's opening
  /// screen, which is already up while the event joins (UX-AUDIT-12 M5).
  /// Never throws and never waits longer than [cap]; a face that loses the
  /// race swaps in on the page as before.
  Future<void> fontsSettled([Duration cap = const Duration(milliseconds: 600)]) async {
    final warming = _fontsWarming;
    if (warming == null) return;
    try {
      await warming.timeout(cap);
    } catch (_) {}
  }

  void _applyFullState(Map<String, dynamic> payload) {
    _build = _normalizeMap(payload['build']);
    // AI-DOOR-PLAN: the edit box's hints per phase tab ride the join only
    // (they are computed for the owner there), so they are kept apart from
    // `_build`, which later pushes replace wholesale.
    final byPhase = _build?['suggestions_by_phase'];
    if (byPhase is Map) {
      _suggestionsByPhase = {
        for (final e in byPhase.entries)
          if (e.value is List)
            e.key.toString(): [
              for (final s in e.value as List)
                if (s.toString().trim().isNotEmpty) s.toString(),
            ],
      };
    }
    _ast = _normalizeMap(payload['ast']);

    // START THE FONTS NOW, not when the first heading builds. This is the join:
    // between here and first paint there is real work to overlap a font fetch
    // with, and a face that arrives late repaints AND reflows — the metrics
    // differ, so a heading that fit on one line can wrap once the real one
    // lands.
    //
    // Fire-and-forget: nothing waits on it, and a page whose fonts never
    // arrive renders in the fallback exactly as it always did. UX-AUDIT-12 M5:
    // the event's opening screen alone waits on it, briefly (`fontsSettled`) –
    // every event now wears its own two faces, a cold fetch on each guest's
    // first open, and that swap is better spent behind the artwork.
    final warmTheme = _ast?['theme'];
    _fontsWarming = DesignTokens.warmFontsFor(
      warmTheme is Map ? Map<String, dynamic>.from(warmTheme) : null,
      _ast,
    );
    unawaited(_fontsWarming);
    // Adopt the server's surface tag BEFORE assigning _state, so the setter
    // mirrors this state into the right cache slot (Phase 6r3).
    final ps = payload['surface']?.toString();
    if (ps != null && ps.isNotEmpty) _activeSurfaceNs = ps;
    _state = _normalizeMap(payload['state']);

    // Set identity from the payload BEFORE seeding the initial screen, so role→
    // home routing can land the viewer on their role's screen. Guarded so a
    // state_updated/build_updated payload that omits these never clobbers them.
    if (payload.containsKey('is_owner')) isOwner = payload['is_owner'] == true;
    if (payload.containsKey('role')) role = payload['role']?.toString();

    // Per-client defaults from on_mount's $local writes (filter defaults,
    // initial tab, …). Seed ONLY unset keys — the user's drafts and current
    // tab survive reconnects.
    final initLocal = payload['initial_local'];
    if (initLocal is Map) {
      initLocal.forEach((k, v) {
        _localState.putIfAbsent(k.toString(), () => _normalizeValue(v));
      });
    }
    final v = payload['versions'];
    _versions = v is List ? List<dynamic>.from(v) : [];
    _latestIndex = (payload['latest_index'] as int?) ?? 0;

    // DRAFT SESSION status (owner-only key; absent for viewers). The join/
    // get_state payload arrives with the draft already overlaid when it has
    // changes. `added_on_mount` lists draft-only on_mount actions the server
    // couldn't run at join (its mount persists to SHARED state, which a draft
    // fetch must not overwrite) — we dispatch them once joined, so a drafted
    // live-data section fills in instead of sitting empty until publish.
    final draft = payload['draft'];
    if (draft is Map) {
      _draftActive = draft['active'] == true;
      _draftHasChanges = draft['has_changes'] == true;
      _draftCanUndo = draft['can_undo'] == true;
      _draftCanRedo = draft['can_redo'] == true;
      _draftTouchedAt = DateTime.tryParse(
        draft['touched_at']?.toString() ?? '',
      );
      final added = draft['added_on_mount'];
      _pendingDraftOnMount = added is List
          ? added.whereType<String>().toList()
          : const [];
      _draftFactLines = _factLines(draft['fact_lines']);
      final waiting = draft['waiting'];
      _draftWaitingCount = waiting is List ? waiting.length : 0;
      // An app opened mid-rewrite greys hand edits from its first frame.
      draftRewriting = draft['rewriting'] == true;
    }

    // A NEW EVENT'S NOTE (owner, Sep 30 2026): the builder's lines to the
    // host, shown as the Ask box's reply until put away (`buildNoteSeen`) or
    // replaced by the next ask's. Owner-only on the server.
    // `{lines, desk}`: the desk part rides as the reply's one-tap "Ask on the
    // desk", the same handoff an ask's reply makes (AskDoors).
    final note = payload['build_note'];
    final noteLines = note is Map ? note['lines'] : note;
    if (noteLines is List && noteLines.isNotEmpty && askReply?['ask'] != kBuildNoteAsk) {
      final desk = note is Map ? '${note['desk'] ?? ''}'.trim() : '';
      askReply = {
        'ask': kBuildNoteAsk,
        'status': 'done',
        'lines': [for (final l in noteLines) l.toString()],
        if (desk.isNotEmpty) 'desk': desk,
      };
      askReplySeq++;
    }

    final effects = (payload['effects'] as List?) ?? [];
    for (final e in effects) {
      final m = _normalizeMap(e);
      if (_applyControlEffect(m)) continue;
      _pendingEffects.add(m);
    }
    // NOTE: _localState is deliberately preserved across rejoin — per-client
    // draft text shouldn't vanish just because the socket blipped.
    _seedInitialScreen();
    _recomputeDerived();
  }

  // Seed the active screen, but only if the user isn't already on one (preserve
  // navigation across reconnects, like the rest of _localState): initial_screen,
  // then the first screen. Mirrors the renderer's _activeRoot so both agree.
  void _seedInitialScreen() {
    if (_localState['__screen__'] != null) return;
    // Seed from the VIEWER'S surface (Phase 2) — pass-through for non-owners.
    final surface = resolveSurface(_ast);
    final screens = surface?['screens'];
    if (screens is! Map || screens.isEmpty) return;

    final initial = surface?['initial_screen']?.toString();

    if (initial != null && initial.isNotEmpty && screens[initial] is Map) {
      _localState['__screen__'] = initial;
    } else {
      _localState['__screen__'] = screens.keys.first.toString();
    }
  }

  /// The active screen key (from $local), or null for legacy single-`ui` ASTs.
  String? get currentScreen => _localState['__screen__']?.toString();

  void _onStateUpdated(Message message) {
    final payload = _normalizeMap(message.payload);
    final st = _normalizeMap(payload['state']);
    // Route by the payload's surface tag (Phase 6r3). The server only pushes
    // to sockets ON that surface, so a mismatch means we switched tabs while
    // this was in flight — cache it for its surface instead of painting it
    // over the tab the user is looking at.
    final surface = payload['surface']?.toString();
    if (surface != null && surface.isNotEmpty && surface != _activeSurfaceNs) {
      _surfaceStates[surface] = st;
      return;
    }
    _state = st;
    _recomputeDerived();
    notifyListeners();
  }

  void _onBuildUpdated(Message message) {
    final payload = _normalizeMap(message.payload);
    // Capture the on_mount set BEFORE swapping the AST, so we can run any NEWLY
    // added on_mount fetches (see below).
    final oldOnMount =
        ((_ast?['on_mount'] as List?)?.whereType<String>().toSet()) ??
        <String>{};
    if (payload['build'] is Map) _build = _normalizeMap(payload['build']);
    if (payload['ast'] is Map) _ast = _normalizeMap(payload['ast']);

    // STATE RIDES THE SWAP (Phase 6r3): when the evolve's ship pipeline
    // mounted the evolved surface, its fresh state (on_mount fetches already
    // run server-side) arrives WITH the AST. Apply tree+state atomically for
    // the surface we're on; cache it for a surface we're not. Without this,
    // the new tree rendered against stale keys until a backstop re-pull
    // (the "data came later" bug).
    final evolvedSurface = payload['surface']?.toString();
    if (evolvedSurface != null &&
        evolvedSurface.isNotEmpty &&
        payload['state'] is Map) {
      final st = _normalizeMap(payload['state']);
      if (evolvedSurface == _activeSurfaceNs) {
        _state = st;
        // Per-client defaults from the remount's $local writes — unset keys
        // only, same contract as _applyFullState.
        final initLocal = payload['initial_local'];
        if (initLocal is Map) {
          initLocal.forEach((k, v) {
            _localState.putIfAbsent(k.toString(), () => _normalizeValue(v));
          });
        }
      } else {
        _surfaceStates[evolvedSurface] = st;
      }
    }

    // "What changed" for the change bubbles (evolve only; may be absent/null).
    final ch = payload['changes'];
    if (ch is Map) {
      final norm = _normalizeMap(ch);
      final added = norm['added'] is List ? norm['added'] as List : const [];
      final changed = norm['changed'] is List
          ? norm['changed'] as List
          : const [];
      final removed = norm['removed'] is List
          ? norm['removed'] as List
          : const [];
      if (added.isNotEmpty || changed.isNotEmpty || removed.isNotEmpty) {
        _lastChanges = norm;
        _changesSeq++;
      }
    }
    _seedInitialScreen();
    _recomputeDerived();
    notifyListeners();

    // on_mount runs only at JOIN, so an evolve that ADDS on_mount fetches (e.g.
    // a newly placed section's live-data fetch) would render empty until
    // the user refreshes. Run only the NEW on_mount actions now — existing
    // state is never touched, so nothing already on the page is disturbed.
    final newOnMount =
        ((_ast?['on_mount'] as List?)?.whereType<String>().toSet()) ??
        <String>{};
    final added = newOnMount.difference(oldOnMount);
    if (added.isNotEmpty) {
      _runAddedOnMount(added);
    }
  }

  // A staged draft change landed (draft evolve / history pick during a
  // session) — owner-only push. Same hot-swap as build_updated, plus the
  // dirty flag that arms the exit confirmation.

  // TIME-SHAPE-PLAN §1: a fact change the owner typed into the edit box.
  // `staged` updates the draft's Publish lines here (the change is waiting in
  // the draft, and Publish is its confirmation); every other kind – the
  // one-tap card outside a draft, a new occasion, a refusal – is a moment for
  // the screen, so it rides the effect queue like a toast.
  void _onEditFacts(Message message) {
    final payload = _normalizeMap(message.payload);
    if (payload['kind'] == 'staged') {
      _draftFactLines = _factLines(payload['lines']);
      _draftActive = true;
      _draftTouchedAt = DateTime.now();
      _draftCanUndo = true;
      _draftCanRedo = false;
      if (_draftFactLines.isNotEmpty) _draftHasChanges = true;
    }
    _pendingEffects.add({...payload, 'type': 'edit_facts'});
    notifyListeners();
  }

  void _onDraftUpdated(Message message) {
    final payload = _normalizeMap(message.payload);
    // Optional riders: overlaid state (an undo restored inline edits) and
    // session undo/redo availability.
    if (payload['state'] is Map) {
      _state = _normalizeMap(payload['state']);
    }
    if (payload.containsKey('can_undo')) {
      _draftCanUndo = payload['can_undo'] == true;
    }
    if (payload.containsKey('can_redo')) {
      _draftCanRedo = payload['can_redo'] == true;
    }
    if (payload.containsKey('fact_lines')) {
      _draftFactLines = _factLines(payload['fact_lines']);
    }
    if (payload['ast'] is Map) {
      final oldOnMount =
          ((_ast?['on_mount'] as List?)?.whereType<String>().toSet()) ??
          <String>{};
      _ast = _normalizeMap(payload['ast']);
      // Another device's add (or this one's, pushed back): its words.
      _adoptTreeSeeds();
      final ch = payload['changes'];
      if (ch is Map) {
        final norm = _normalizeMap(ch);
        final added = norm['added'] is List ? norm['added'] as List : const [];
        final changed = norm['changed'] is List
            ? norm['changed'] as List
            : const [];
        final removed = norm['removed'] is List
            ? norm['removed'] as List
            : const [];
        if (added.isNotEmpty || changed.isNotEmpty || removed.isNotEmpty) {
          _lastChanges = norm;
          _changesSeq++;
        }
      }
      _seedInitialScreen();
      _recomputeDerived();
      // Newly added on_mount fetches would otherwise render empty until a
      // refresh — same catch-up as _onBuildUpdated.
      final newOnMount =
          ((_ast?['on_mount'] as List?)?.whereType<String>().toSet()) ??
          <String>{};
      final addedIds = newOnMount.difference(oldOnMount);
      if (addedIds.isNotEmpty) _runAddedOnMount(addedIds);
    }
    _draftActive = true;
    _draftTouchedAt = DateTime.now();
    // Mutation pushes imply dirty; an undo-to-pristine push says otherwise.
    _draftHasChanges = payload.containsKey('has_changes')
        ? payload['has_changes'] == true
        : true;
    notifyListeners();
  }

  Future<void> _runAddedOnMount(Set<String> ids) async {
    for (final id in ids) {
      try {
        await dispatchAction(id);
      } catch (e) {
        debugPrint('_runAddedOnMount($id) error: $e');
      }
    }
  }

  void _onToast(Message message) {
    _pendingEffects.add({'type': 'toast', ..._normalizeMap(message.payload)});
    notifyListeners();
  }

  // A drawing the host asked for landed in the strip, or did not come.
  void _onMotifStrip(Message message) {
    final body = _normalizeMap(message.payload);
    _motifMaking = false;
    _motifStripVersion++;
    if (body['status'] == 'failed') {
      _pendingEffects.add({
        'type': 'toast',
        'message': body['message']?.toString() ?? "Couldn't make new artwork – try again.",
        'variant': 'danger',
      });
    }
    notifyListeners();
  }

  void _onHaptic(Message message) {
    _pendingEffects.add({'type': 'haptic', ..._normalizeMap(message.payload)});
    notifyListeners();
  }

  void _onShareSheet(Message message) {
    _pendingEffects.add({
      'type': 'share_sheet',
      ..._normalizeMap(message.payload),
    });
    notifyListeners();
  }

  void _onCelebrate(Message message) {
    _pendingEffects.add({
      'type': 'celebrate',
      ..._normalizeMap(message.payload),
    });
    notifyListeners();
  }

  void _onStartTimer(Message message) {
    _pendingEffects.add({
      'type': 'start_timer',
      ..._normalizeMap(message.payload),
    });
    notifyListeners();
  }

  void _onStopTimer(Message message) {
    _pendingEffects.add({
      'type': 'stop_timer',
      ..._normalizeMap(message.payload),
    });
    notifyListeners();
  }

  void _onCopy(Message message) {
    _pendingEffects.add({'type': 'copy', ..._normalizeMap(message.payload)});
    notifyListeners();
  }

  void _onScrollToTop(Message message) {
    _pendingEffects.add({'type': 'scroll_to_top'});
    notifyListeners();
  }

  void _onScrollTo(Message message) {
    final payload = _normalizeMap(message.payload);
    _pendingEffects.add({
      'type': 'scroll_to',
      'anchor': payload['anchor']?.toString() ?? '',
    });
    notifyListeners();
  }

  Future<void> _cancelSubscriptions() async {
    await _stateUpdatedSub?.cancel();
    await _buildUpdatedSub?.cancel();
    await _titleChangedSub?.cancel();
    await _toastSub?.cancel();
    await _motifStripSub?.cancel();
    await _hapticSub?.cancel();
    await _shareSheetSub?.cancel();
    await _celebrateSub?.cancel();
    await _stateResetSub?.cancel();
    await _startTimerSub?.cancel();
    await _stopTimerSub?.cancel();
    await _copySub?.cancel();
    await _scrollSub?.cancel();
    await _scrollToSub?.cancel();
    await _versionAddedSub?.cancel();
    await _rsvpChangedSub?.cancel();
    await _memoriesChangedSub?.cancel();
    await _checkInChangedSub?.cancel();
    await _reviewChangedSub?.cancel();
    await _newMessageSub?.cancel();
    await _messageDeletedSub?.cancel();
    await _messageEditedSub?.cancel();
    await _hostThreadSub?.cancel();
    await _draftUpdatedSub?.cancel();
    await _pendingAddsSub?.cancel();
    await _mediaAltsSub?.cancel();
    await _additionLandedSub?.cancel();
    await _editFactsSub?.cancel();
    await _askReplySub?.cancel();
    await _draftRewritingSub?.cancel();
    await _removedSub?.cancel();
    await _mayInviteSub?.cancel();
    await _inviteImportSub?.cancel();
    await _hostOfferSub?.cancel();
    await _hostChangedSub?.cancel();
    await _hostChatSub?.cancel();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    // Let go of the event's currency: the provider closes over THIS service,
    // and a dead instance answering "what currency is this event in" is the
    // kind of stale global that outlives the page it belongs to.
    Formatters.eventCurrencyProvider = null;
    _socketClient.removeListener(_onSocketChange);
    await _cancelSubscriptions();
    if (_joined) {
      try {
        await _channel?.leave().future;
      } catch (_) {}
    }
    super.dispose();
  }

  void _onVersionAdded(Message message) {
    final payload = _normalizeMap(message.payload);
    final v = payload['versions'];
    _versions = v is List ? List<dynamic>.from(v) : [];
    _latestIndex = (payload['latest_index'] as int?) ?? 0;
    notifyListeners();
  }
}

// ======================================================================
// EXPRESSION EVALUATION (for derived `compute` keys)
// ======================================================================

/// A held watch preview lapsed (thirty minutes, single use) — read the
/// sentence again and commit the new preview.
class WatchPreviewExpired implements Exception {
  const WatchPreviewExpired();

  @override
  String toString() => 'That preview expired.';
}

class _Tok {
  final String kind; // 'val' | 'op' | '(' | ')'
  final dynamic value;
  _Tok(this.kind, this.value);
}

/// Recursive-descent parser over pre-resolved tokens. Precedence:
/// comparison (lowest) → +/- → *///% → primary. Total: never throws
/// (the caller wraps it), returns num/bool/null.
class _ExprParser {
  final List<_Tok> toks;
  int _i = 0;
  _ExprParser(this.toks);

  bool get atEnd => _i >= toks.length;
  _Tok? get _peek => _i < toks.length ? toks[_i] : null;
  _Tok _next() => toks[_i++];

  dynamic parseExpression() => _parseOr();

  // Logical level, LOWEST precedence (|| below &&, both below comparison),
  // mirroring the server's Abacus grammar so row_compute booleans and
  // compute expressions agree across engines. Short-circuit-shaped but
  // fully evaluated (operands are already-resolved values, no side effects).
  dynamic _parseOr() {
    var left = _parseAnd();
    while (_peek?.kind == 'op' && _peek!.value == '||') {
      _next();
      final right = _parseAnd();
      left = _truthy(left) || _truthy(right);
    }
    return left;
  }

  dynamic _parseAnd() {
    var left = _parseComparison();
    while (_peek?.kind == 'op' && _peek!.value == '&&') {
      _next();
      final right = _parseComparison();
      left = _truthy(left) && _truthy(right);
    }
    return left;
  }

  // Truthiness matched to _condTrue / the server's evaluate_condition.
  bool _truthy(dynamic v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v == null) return false;
    if (v is String) {
      final s = v.trim().toLowerCase();
      return s.isNotEmpty && s != '0' && s != 'false' && s != 'null';
    }
    if (v is Iterable) return v.isNotEmpty;
    if (v is Map) return v.isNotEmpty;
    return true;
  }

  dynamic _parseComparison() {
    var left = _parseAddSub();
    while (_peek?.kind == 'op' &&
        ['==', '!=', '>', '<', '>=', '<='].contains(_peek!.value)) {
      final op = _next().value as String;
      final right = _parseAddSub();
      left = _applyComparison(left, op, right);
    }
    return left;
  }

  dynamic _parseAddSub() {
    var left = _parseMulDiv();
    while (_peek?.kind == 'op' && ['+', '-'].contains(_peek!.value)) {
      final op = _next().value as String;
      final right = _parseMulDiv();
      left = op == '+' ? _n(left) + _n(right) : _n(left) - _n(right);
    }
    return left;
  }

  dynamic _parseMulDiv() {
    var left = _parsePrimary();
    while (_peek?.kind == 'op' && ['*', '/', '%'].contains(_peek!.value)) {
      final op = _next().value as String;
      final right = _parsePrimary();
      final r = _n(right);
      switch (op) {
        case '*':
          left = _n(left) * r;
          break;
        case '/':
          left = r == 0 ? 0 : _n(left) / r;
          break;
        case '%':
          left = r == 0 ? 0 : _n(left) % r;
          break;
      }
    }
    return left;
  }

  dynamic _parsePrimary() {
    final t = _peek;
    if (t == null) return null;
    if (t.kind == '(') {
      _next();
      // Parens restart at the TOP of the precedence chain so "(a || b) && c"
      // parses — restarting at comparison silently dropped logical ops
      // inside parentheses.
      final v = _parseOr();
      if (_peek?.kind == ')') _next();
      return v;
    }
    return _next().value;
  }

  dynamic _applyComparison(dynamic a, String op, dynamic b) {
    switch (op) {
      case '==':
        return '$a'.toLowerCase() == '$b'.toLowerCase();
      case '!=':
        return '$a'.toLowerCase() != '$b'.toLowerCase();
      case '>':
        return _n(a) > _n(b);
      case '<':
        return _n(a) < _n(b);
      case '>=':
        return _n(a) >= _n(b);
      case '<=':
        return _n(a) <= _n(b);
      default:
        return false;
    }
  }

  num _n(dynamic v) {
    if (v is num) return v;
    if (v is bool) return v ? 1 : 0;
    if (v is String) return num.tryParse(v) ?? 0;
    return 0;
  }
}
