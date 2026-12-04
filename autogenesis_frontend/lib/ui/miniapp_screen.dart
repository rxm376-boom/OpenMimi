import '../config.dart';
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:confetti/confetti.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../adaptive_modal.dart';
import '../renderer/ast_renderer.dart';
import 'alerts_compose_screen.dart';
import '../services/build_channel_service.dart';
import '../services/image_shrink.dart';
import '../services/funnel_client.dart';
import '../services/return_to.dart' show GuestbookDraft;
import '../services/email_answer.dart';
import '../services/render_telemetry.dart';
import '../services/open_external_url.dart';
import '../services/accessibility.dart';
import '../transport/socket_client.dart';
import '../auth/auth_state.dart';
import '../services/user_channel_service.dart';
import 'package:file_picker/file_picker.dart';

import '../widgets/mail_invites_panel.dart' show showMailInvites;
import '../widgets/add_block_sheet.dart';
import '../widgets/saved_sections_panel.dart';
import '../widgets/text_invites_panel.dart';
import '../widgets/past_guests_sheet.dart';
import '../widgets/past_rounds_sheet.dart' show confirmNextRound, nextRoundDoneLine;
import '../widgets/host_follow_card.dart';
import '../widgets/add_block_dock.dart';
import '../renderer/drag_drop.dart';
import '../widgets/capture_diagnose.dart';
import '../widgets/cant_connect.dart';
import '../widgets/motif_background.dart';
import '../widgets/page_artwork.dart';
import '../widgets/picture_picker.dart' show showPicturePicker, PicturePickerResult;
import '../widgets/page_chrome.dart';
import '../widgets/page_banners.dart';
import 'shareables_screen.dart';
import '../renderer/export_download_stub.dart'
    if (dart.library.js_interop) '../renderer/export_download_web.dart';
import '../models/build.dart';
import '../models/friend.dart';
import 'dm_thread_screen.dart';
import 'platform_intents.dart';
import '../widgets/event_messages.dart';
import '../widgets/host_thread_panel.dart' show showHostThread;
import '../widgets/event_panel.dart';
import '../widgets/website_embed_sheet.dart';
import '../widgets/chip_in_handles.dart' show askChipInHandles;
import '../widgets/onboarding_dialog.dart';
import '../widgets/invite_notice.dart';
import '../widgets/reach_fixes.dart';
import 'locked_in_line.dart';
import '../widgets/slug_dialog.dart';
import '../widgets/video_upload_snack.dart';
import '../widgets/check_in_door.dart';
import '../services/tus_video_uploader.dart';
import '../services/video_byte_source.dart';
import '../services/video_compressor.dart';
import '../widgets/app_open_tracker.dart';
import '../widgets/mimi_loading.dart';
import '../widgets/event_opening.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/event_details_sheet.dart';
import '../widgets/host_desk_sheet.dart';
import '../widgets/mimi_decision.dart' show showMimiDecision;
import '../widgets/link_keep_sheet.dart';
import '../widgets/domain_door.dart';
import '../widgets/host_offer_sheets.dart';
import '../widgets/setup_facts_block.dart';
// ONE-PANEL-PLAN (owner, Sep 26 2026): Make it yours, edit mode and Settings
// are one panel. Its pieces live in widgets/make_it_yours/.
import '../widgets/make_it_yours/make_it_yours_panel.dart';
import '../widgets/make_it_yours/past_event_facts.dart';
import '../widgets/make_it_yours/ask_box.dart';
import '../widgets/make_it_yours/panel_fixes.dart';
import '../widgets/make_it_yours/panel_ideas.dart';
import '../widgets/make_it_yours/panel_look.dart';
import '../widgets/make_it_yours/panel_decorate.dart';
import '../widgets/brand_kit.dart';
import '../models/notification_item.dart';
import '../widgets/centered_content.dart';
import '../widgets/contacts_picker.dart';
import '../widgets/send_channels_sheet.dart';
import '../widgets/pane_section.dart';
import '../widgets/guest_column_frame.dart';
import '../widgets/person_sheet.dart';
import '../widgets/mimi_wordmark.dart';
import '../widgets/signature_text.dart';
import '../renderer/design_tokens.dart';

import 'you_screen.dart';
import '../snackbar_ext.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/mimi_star.dart';
import '../widgets/event_removed_screen.dart';
import '../widgets/memory_door.dart';
import '../widgets/addition_landed_notice.dart';
import '../widgets/phase_tabs.dart';
import '../renderer/renderer_clock.dart';
import '../renderer/round_state.dart';
import '../widgets/play_it_through.dart';
import '../widgets/house_palette.dart';
import '../widgets/edit_facts_prompt.dart'
    show handleEditFactsEffect, afterDraftPublish, DraftFactLines;

// The add-names sentence moved with the panel; kept importable from here.
export '../widgets/make_it_yours/make_it_yours_panel.dart' show addNamesInSentence;

part 'miniapp_screen/member_panels.dart';
part 'miniapp_screen/make_it_yours_wiring.dart';
part 'miniapp_screen/drafts_history_alerts.dart';
part 'miniapp_screen/motif_reads.dart';



/// Mimi-branded tokens for the platform panels that open over a mini app —
/// the People hub, Invite, Chat. Deliberately NOT the app's generated theme:
/// these are Mimi surfaces and must read identically in every app, the same
/// reason [MimiPanelTheme] exists for their Material theming.
/// "just now" / "12m ago" / "3h ago" / "5d ago" — ONE spelling of elapsed
/// time in this file, read by the version bubbles and by the event page's
/// alerts pane.
String relativeTime(dynamic iso) {
  final t = DateTime.tryParse(iso?.toString() ?? '');
  if (t == null) return '';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 24) return '${d.inHours}h ago';
  return '${d.inDays}d ago';
}


final DesignTokens _mimiPanelTokens = DesignTokens.fromThemeBlock(
  const {'accent': '#87CEEB'},
  Brightness.light,
);

class MiniappScreen extends StatefulWidget {
  final SocketClient socketClient;
  final UserChannelService userChannelSvc;
  final int buildId;
  final String? titleHint;
  final bool isNewBuild;

  /// Made from a gallery template (owner, Sep 26 2026): its first Make it
  /// yours says "Add the details" – nothing was read from a sentence.
  final bool fromTemplate;

  /// A past event just added (owner, Sep 27 2026): it starts on this day
  /// (ISO, yesterday) until the host says, so Make it yours asks "Yesterday –
  /// was it?" – and asks for a name while it still has the record page's.
  final String? pastDayGuess;

  /// PRE-JOIN HINT ONLY — the launcher's guess at the caller's role, used for
  /// the first frame before the channel replies. `_viewerIsOwner` (the join
  /// reply's `is_owner`) is the value every owner affordance actually reads.
  ///
  /// It defaults to FALSE deliberately. It used to default to true, and
  /// timeline_screen omitted it, so opening someone else's app from the
  /// activity feed painted the whole owner surface at a non-owner. Closed
  /// is the only safe default for a role flag: a launcher that knows the
  /// caller owns the build passes true and loses nothing.
  final bool isOwner;
  final String? appIcon; // ADDED for Hero Animation

  /// The home's card for this event, when a card is what was tapped: the
  /// opening screen says its when, where and who while the event loads
  /// (`EventOpening`, owner Sep 28 2026). null from a link or a notification.
  final Build? eventCard;

  /// Invite code from an invite link (`…/#/e/<id>?invite=<code>`), threaded into
  /// the channel join so an account-less invitee can join a closed build.
  final String? inviteCode;

  /// The /e/ share token, when this screen was opened from a deep link.
  /// Threaded into the channel join so an authed NON-member holding a link
  /// build's URL is admitted at the external tier (guest-by-possession)
  /// instead of bouncing to the ask-to-join landing.
  final String? shareToken;

  /// GAP-PLAN B2: open the Blast composer prefilled with this line as soon
  /// as the event is ready — the tap-through from a "blast a reminder?"
  /// suggestion in Alerts. Owner only; ignored for everyone else.
  final String? openBlastComposerWith;

  /// HOST-PLAN §1d/§3b: the audience the prefilled Blast targets
  /// ("not_responded" for the chase). Only read with [openBlastComposerWith].
  final String? openBlastAudience;

  /// HOST-PLAN §3c: open the assistant with this question already asked —
  /// the day-before brief's tap-through from Alerts. Hosts only.
  final String? openAssistantWith;

  /// ASSISTANT-BLUEPRINT: open the desk on this tab ("needs" | "coming" |
  /// "done" | "jobs") – a notification about the desk. Hosts only.
  final String? openDesk;

  /// ASSISTANT-BLUEPRINT §3.6: open the ONE decision a notification is about,
  /// over the event – `{intent: <id>}` for a send Mimi queued, or
  /// `{concern: <id>}` for a Needs-you row. Hosts only.
  final Map<String, String>? openDecision;

  /// Open Messages on this conversation once the event is ready – a chat push
  /// (0, Everyone), a co-hosts one ([kCohostsTab]), a guest's private line for
  /// a host ([kGuestsTab]) or a host's answer for the guest ([kHostLineTab]);
  /// Everyone when the viewer has no such tab. Owner, Sep 25 2026: a
  /// message's push lands on the message.
  final int? openMessagesTab;

  /// HOME NEEDS (owner, Sep 27 2026): the event card's gap, tapped on the
  /// home. "details" (no day, time or place) opens Make it yours on the
  /// details – edit mode, where they are filled; "share" (nobody invited)
  /// opens People on Guests, where the link and Invite are. Hosts only.
  final String? openGap;

  /// RENDER-PLAN part 3: the ONE seam a device test needs to draw an event.
  /// The screen otherwise builds its own channel and awaits a real server
  /// join, so no test could reach the page. When given, the screen uses it
  /// as the joined channel and skips `join()`. Nothing in the app passes it.
  @visibleForTesting
  final BuildChannelService? channelForTest;

  /// COMPONENT-CONTRACT-PLAN §4 – open a past round's Memories page (the day
  /// that round closed on), from the series tile in the memories gallery.
  /// Read-only; a line at the top goes to the live event.
  final String? roundDate;

  const MiniappScreen({
    super.key,
    required this.socketClient,
    required this.userChannelSvc,
    required this.buildId,
    this.titleHint,
    this.isNewBuild = false,
    this.fromTemplate = false,
    this.pastDayGuess,
    this.isOwner = false,
    this.appIcon,
    this.eventCard,
    this.inviteCode,
    this.shareToken,
    this.openBlastComposerWith,
    this.openBlastAudience,
    this.openAssistantWith,
    this.openDesk,
    this.openDecision,
    this.openMessagesTab,
    this.openGap,
    this.channelForTest,
    this.roundDate,
  });

  @override
  State<MiniappScreen> createState() => _MiniappScreenState();
}

class _MiniappScreenState extends State<MiniappScreen> {
  BuildChannelService? _channel;

  bool _initializing = true;
  String? _error;
  // A join that failed for no reason the viewer chose (a timeout, a fault on
  // our side) waits on the can't-connect screen and tries again by itself.
  int _joinAttempt = 0;
  bool _joinRetrying = false;
  // REQUEST-TO-JOIN (Phase 6r2): CTA settles to "Request sent" after one tap.
  bool _joinRequested = false;
  // Let in while waiting at the door: the event opens (walk, Journey 67 –
  // the guest had to leave and come back to see a host's yes).
  StreamSubscription<int>? _letInSub;

  final ScrollController _scrollController = ScrollController();
  final AnchorRegistry _anchors = AnchorRegistry();
  final Map<String, Timer> _activeTimers = {};

  /// ONE renderer-ephemeral tier for the app surface, shared by the body
  /// AstRenderer and the pinned AstChrome layer. AstChrome LIFTS Fab/StickyBar
  /// out of the page tree and renders them as a sibling in the overlay Stack,
  /// so with a store each the two halves of one screen cannot see each other's
  /// ephemeral state — which silently broke "opens_modal" on every pinned
  /// launcher. Owned here, so disposed here. The present:"sheet" overlay
  /// renderer deliberately does NOT share this: it is a different screen.
  final EphemeralStore _screenEphemeral = EphemeralStore();

  // MAKE IT YOURS – ONE PANEL (ONE-PANEL-PLAN, owner Sep 26 2026). The panel
  // IS edit mode (`_editMode`): the pencil opens it, and a new event's first
  // open opens it by itself. These say how it stands (the wiring is in
  // miniapp_screen/make_it_yours_wiring.dart).
  //
  // The FIRST open of a new event: "What Mimi read" on its first screen, and
  // its first Save leads to inviting people.
  bool _panelFirst = false;

  // ON A DEVICE the panel folds to a bar so the host can look at – and edit –
  // their event. A first open starts as the bar (the event is what they came
  // to see); the pencil opens it open. On a wide window it stands in the
  // desk's column and this is not read.
  bool _panelFolded = false;

  // The page the panel is showing (null: its first screen), for its height
  // on a device.
  PanelPage? _panelPage;

  // The panel's own page stack – for opening it on a page (Settings, from
  // any of its doors) and walking back to its first screen.
  final GlobalKey<NavigatorState> _panelNav = GlobalKey<NavigatorState>();

  /// Which side of Make it yours shows – Details · Design (owner, Sep 29
  /// 2026). Here rather than in the panel, so every door to it can turn it.
  final ValueNotifier<PanelSide> _panelSide = ValueNotifier<PanelSide>(PanelSide.design);

  // What the host did with each page fix while the panel is open.
  final PanelFixesMemory _panelFixes = PanelFixesMemory();

  // How the panel was opened, for its close telemetry.
  String _panelDoor = 'pencil';
  bool _actionBusy = false; // drives the top progress bar during dispatch


  // RUN IT: the desk's badge (things needing doing), refreshed on join and
  // on every RSVP change; owner only.
  int get _deskBadge => deskNeedsCount(_channel?.desk, holding: _channel?.setupHolds ?? false);

  // [fresh] false is for the OPEN, where the desktop pane mounting beside the
  // page may already have the desk read on the wire — join it rather than
  // run the same ~60-query read a second time. After an act, always fresh.
  Future<void> _refreshDesk(BuildChannelService svc, {bool fresh = true}) async {
    if (!_viewerIsOwner && !svc.isHost) return;
    await (fresh ? svc.hostDesk() : svc.currentDesk());
    // The same read behind the desk's count and the album's markers, on the
    // same hook — so a host cannot be looking at a row that says four while
    // the wall marks three.
    await svc.listPendingMemories();
    if (mounted) setState(() {});
  }

  /// THE SETUP DOCK'S DETAILS SECTION reads the desk's own `setup.facts`.
  ///
  /// The desk is the only place on this screen that holds them, and it is the
  /// right place: `EventBrief` builds that table from `SetupFacts.facts/1`,
  /// which is also what the desk's details row draws — so the dock and the
  /// desk cannot come to describe one fact two ways. Empty before the desk
  /// read lands (it is fired unawaited on open), and the dock leaves the
  /// section out until it does.
  List<Map<String, dynamic>> _setupFacts(BuildChannelService svc) {
    final setup = svc.desk?['setup'];
    final facts = setup is Map ? setup['facts'] : null;
    if (facts is! List) return const [];
    return [for (final f in facts.whereType<Map>()) Map<String, dynamic>.from(f)];
  }

  /// The fact the dock is currently writing, so its chip can say so. The desk
  /// sheet keeps its own; this one belongs to the dock, which outlives no
  /// sheet and has to hold it here.
  String? _busyFact;

  Future<void> _editSetupFactBusy(
    BuildChannelService svc,
    String key,
    FactEdit edit,
  ) async {
    setState(() => _busyFact = key);
    try {
      await _editSetupFact(svc, key, edit);
    } finally {
      if (mounted) setState(() => _busyFact = null);
    }
  }

  /// One correction from Make it yours' Details chips or the desk's details
  /// row. ONE-PANEL-PLAN §4 (owner, Sep 26 2026): it WAITS FOR SAVE – the
  /// account channel's `set_build_facts` door, checked now and held on the
  /// event's own channel (`stage_build_facts`). In the panel the event beside
  /// it shows it at once; from the desk the host stays on the live event and
  /// the desk says it is waiting in their edits.
  Future<void> _editSetupFact(
    BuildChannelService svc,
    String key,
    FactEdit edit,
  ) async {
    final error = await svc.stageBuildFacts(
      timeShape: edit.timeShape,
      audience: edit.audience,
      details: edit.details,
      placeVote: edit.placeVote,
      cohostEmails: edit.cohostEmails,
      clear: edit.clear,
      createCall: edit.createCall,
      placeId: edit.placeId,
      placeHow: edit.placeHow,
      savePlace: edit.savePlace,
      name: edit.name,
      confirmVoteRemoval: (kind, votes) => confirmVoteRemoval(context, kind, votes),
      // TIME-SHAPE-PLAN §3: people already know this event, so its shape
      // changes in Settings (which can close a round and rebuild the page) –
      // point there rather than at a refusal.
      onShapeLocked: () {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('People already know this event – change how often it happens in Settings.'),
          action: SnackBarAction(
            label: 'Settings',
            onPressed: () => showEventSettingsSection(context, svc, EventSettingsSection.when, places: widget.userChannelSvc),
          ),
        ));
      },
    );

    if (!mounted) return;

    if (error != null) {
      // WALK 2026-10-09 F15: the editor has already closed, so the host's
      // words live only in this edit – Try again sends exactly them, rather
      // than asking for a name typed offline to be typed again.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error),
        action: svc.lastStageUnreached
            ? SnackBarAction(
                label: 'Try again',
                onPressed: () {
                  if (!mounted) return;
                  FunnelClient.instance.track('fact_edit_retried', buildId: widget.buildId, props: {'key': key});
                  _editSetupFactBusy(svc, key, edit);
                },
              )
            : null,
      ));
      return;
    }

    // From the desk (outside the panel) the host is still looking at the live
    // event, so the change says where it went – and how to see it.
    if (!_editMode && svc.lastSaveStaged) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(
        content: const Text('Waiting in your edits – guests see it once you save.'),
        action: SnackBarAction(label: 'Open', onPressed: () => _openEditMode(door: 'desk')),
      ));
    }

    // The desk's rows are the saved event's, so the desk is re-read; the
    // panel's chips follow the unsaved one (`svc.stagedSetupFacts`).
    await _refreshDesk(svc);
  }

  Future<void> _openHostDesk(BuildContext context, BuildChannelService svc, {String? initialQuestion, String? initialTab}) async {
    await showHostDeskSheet(
      context,
      svc,
      tokens: _lastTokens,
      onIntent: (intent) => _runDeskIntent(context, svc, intent),
      onWatch: _deskWatch,
      initialQuestion: initialQuestion,
      userSvc: widget.userChannelSvc,
      initialTab: initialTab,
    );
    if (mounted) _refreshDesk(svc);
  }

  /// "Open" on the standing desk: THE WHOLE DESK, Needs you, Coming up and
  /// Done side by side (owner, Sep 21 2026). It used to open the same desk
  /// again as a panel on top of the column it came from.
  Future<void> _openHostDeskFull(BuildContext context, BuildChannelService svc) async {
    await showHostDeskFull(
      context,
      svc,
      tokens: _lastTokens,
      onIntent: (intent) => _runDeskIntent(context, svc, intent),
      onWatch: _deskWatch,
      userSvc: widget.userChannelSvc,
    );
    if (mounted) _refreshDesk(svc);
  }

  /// PLAY-IT-THROUGH-PLAN — "How your event runs", from any of its doors
  /// (the edit bar, the Saved note, the first-time card, the desk). [state] is
  /// the page's merged state; the panels draw from a private copy of it.
  Future<void> _openRun(
    BuildContext context,
    BuildChannelService svc,
    DesignTokens tokens,
    Map<String, dynamic> state,
    String door, {
    String? startPhase,
  }) async {
    if (_introDue) {
      setState(() => _introDue = false);
      markPhasesIntroDone(context.read<AuthState>().current?.userId);
    }
    // THE RED SCREEN ON THE WAY BACK (owner, Sep 21 2026): the pill's
    // tooltip was still showing when the route opened over it, and coming
    // back laid out an overlay child sized for a layout that was gone
    // (`size == theater.size`). Nothing may be left hovering when we leave.
    Tooltip.dismissAllToolTips();
    await showPlayItThrough(
      context,
      svc: svc,
      tokens: tokens,
      state: state,
      door: door,
      startPhase: startPhase ?? (_editMode && _phaseTab.isNotEmpty ? _phaseTab : null),
      onOpenDesk: () => _showDeskOn(context, svc, 'jobs'),
    );
  }

  /// Where the event's name starts inside the wide top row's envelope so the
  /// back button is never under it (walk, Sep 28 2026: at 1,220 the name
  /// began at 24 and the button spans 22–62). [width] is the title area,
  /// [railLeft] a pinned nav rail's offset, [cap] the envelope's widest. The
  /// house gap between a back button and a title is 14.
  double _titleClearOfBack(double width, double railLeft, double cap) {
    final room = width - railLeft;
    final envelope = room < cap ? room : cap;
    final contentLeft = railLeft + (room - envelope) / 2 + kChromeHorizontalPadding;
    const backRight = kPlatformRailWidth / 2 + 20;
    final inset = backRight + 14 - contentLeft;
    return inset > 0 ? inset : 0;
  }

  /// The desk, on a tab: the standing column turns to it on a wide window;
  /// elsewhere the desk opens on it.
  void _showDeskOn(BuildContext context, BuildChannelService svc, String tab) {
    if (_sideColumnOn(context, svc)) {
      svc.deskFocus.value = tab;
    } else {
      _openHostDesk(context, svc, initialTab: tab);
    }
  }

  /// RUN-IT-PLAN §3: a watch the host confirmed on its desk row — their own
  /// sentence through the same router the old "Add custom alert" dialog used,
  /// attributed to the assistant. Returns the router's summary; throws with
  /// its sentence when it could not make one.
  Future<String?> _deskWatch(String prompt, List<String> channels) async {
    final reply = await widget.userChannelSvc.addAutomation(
      widget.buildId,
      prompt,
      channels: channels,
      source: 'assistant',
    );
    return reply['summary']?.toString();
  }

  /// The desk's intents the sheet doesn't handle itself, each mapped to
  /// the surface that already exists for it.
  Future<void> _runDeskIntent(BuildContext context, BuildChannelService svc, HostDeskIntent intent) async {
    switch (intent.kind) {
      // PLAY-IT-THROUGH-PLAN: Coming up's first row – the same list, with the
      // page beside it.
      case 'play_run':
        final tokens = _lastTokens;
        if (tokens != null) await _openRun(context, svc, tokens, _lastMergedState, 'desk');
        return;
      case 'share':
        // The one tap that matters: the native share sheet, first-person
        // invite + link (GAP-PLAN A4), no dialog in between.
        try {
          final inviteText = svc.shareText;
          final address = _shareUrlFor(svc);
          _trackAddressShared(svc, 'desk_share', address);
          await Share.share(inviteText == null ? address : '$inviteText\n$address');
        } catch (e) {
          debugPrint('share sheet failed: $e');
          if (mounted) _showBringPeople(context, svc, door: 'desk_share');
        }
        return;
      // ONE-PANEL-PLAN: the details open in Make it yours, where they wait
      // for Save with everything else.
      case 'details':
        if (!_viewerEdits) return;
        // "Nobody can pay yet" (walk, Journey 66): the handles themselves –
        // they are the account's, saved at once, and Who only pointed there.
        if ('${intent.action['section'] ?? ''}' == 'pay') {
          final saved = await askChipInHandles(context, userSvc: widget.userChannelSvc, buildId: svc.buildId, tokens: _lastTokens);
          if (saved && mounted) unawaited(_refreshDesk(svc));
          return;
        }
        // A row about one Settings page (the arrival note → Where) opens that
        // page, in Make it yours like every other door to Settings.
        final section = switch ('${intent.action['section'] ?? ''}') {
          'when' => EventSettingsSection.when,
          'where' => EventSettingsSection.where,
          'who' => EventSettingsSection.who,
          'memories' => EventSettingsSection.memories,
          'chat' => EventSettingsSection.chat,
          _ => null,
        };
        if (section != null) {
          await showEventSettingsSection(context, svc, section, places: widget.userChannelSvc);
          return;
        }
        _openEditMode(door: 'desk', at: PanelPage.details);
        return;
      // AI-DOOR-PLAN: "Your edits aren't live yet · Look" – the desk row that
      // replaced the floating bar. The edits open in Make it yours, where
      // Save is.
      case 'draft':
        if (!_viewerEdits) return;
        if (!_editMode) _openEditMode(door: 'desk');
        return;
      // MANAGER-PLAN §3: "Add it" — the card's prompt through the owner's
      // edit session as a draft: enter edit mode, start the draft, send.
      // The preview and its Keep / Undo are the edit session's own.
      case 'add':
        final prompt = intent.action['prompt']?.toString() ?? '';
        if (prompt.isEmpty || !_viewerEdits) return;
        if (!_editMode && !_openEditMode(door: 'desk')) return;
        await svc.draftStart();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBarCapped(
          const SnackBar(content: Text("Mimi is adding it – Keep or Undo when it lands.")),
          mimi: MimiPose.working,
        );
        try {
          await _sendEdit(svc, prompt,
              suggestionText: 'idea:${intent.action['card'] ?? ''}', source: 'manager', card: intent.action['card']?.toString());
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text("Couldn't start the change: $e")));
          }
        }
        return;
      case 'approvals':
        await showApprovalsSheet(context, svc);
        return;
      // "N photos waiting": the same Review sheet the desk opens.
      case 'review_photos':
        await showPhotosWaitingSheet(context, svc);
        if (mounted) _refreshDesk(svc);
        return;
      // A desk row drawn outside the desk sheet opens the same keep-them page
      // (the sheet handles its own tap).
      case 'link_review':
        final linkCount = intent.action['count'];
        await showLinkKeepSheet(
          context,
          svc,
          count: linkCount is num && linkCount > 0 ? linkCount.toInt() : 1,
          door: 'desk_row',
          tokens: _lastTokens,
        );
        if (mounted) _refreshDesk(svc);
        return;
      // CHECK-IN: the desk's day-of row opens the door.
      case 'check_in':
        await showCheckInDoor(context, svc);
        return;
      // THE CHAT'S REPORTS: "See who sent it" opens the guest list, where
      // Remove and "don't let back in" already live.
      case 'people':
        await _openPeople(context, svc, section: PeopleSection.guests, door: 'desk');
        return;
      // A row's "say something to them": the one composer, on the row's own
      // audience (MESSAGES-PLAN – the nudge sheet was a second composer).
      case 'blast':
        await showAlertsComposeDialog(
          context,
          svc,
          initialAudience: (intent.action['audience'] ?? 'everyone').toString(),
          initialMessage: intent.action['draft']?.toString(),
          suggested: true,
          door: 'row',
        );
        return;
      case 'open_rsvp_list':
        // The page itself shows the list (the Rsvp block) — LAND on it:
        // its screen first (the desk told us which), then scroll to the
        // block's reserved anchor. The row only carries this intent when
        // the page has a listing Rsvp, so there is always somewhere to go.
        final screen = intent.action['screen']?.toString();
        if (screen != null && screen.isNotEmpty && svc.currentScreen != screen) {
          svc.goToScreen(screen);
        }
        _scrollToAnchor(kRsvpAnchor);
        return;
      case 'open_poll':
        // The page itself shows the vote — LAND on it, exactly as
        // open_rsvp_list does: its screen, then the reserved anchor every
        // DatePoll and AvailabilityGrid registers. (This returned without
        // moving, so "See votes" closed the desk and went nowhere.)
        final pollScreen = intent.action['screen']?.toString();
        if (pollScreen != null && pollScreen.isNotEmpty && svc.currentScreen != pollScreen) {
          svc.goToScreen(pollScreen);
        }
        // The place vote's row names its own anchor (Sep 25 2026): a page
        // may carry the day vote too.
        _scrollToAnchor(intent.action['anchor'] == 'place' ? kPlaceVoteAnchor : kGroupPickAnchor);
        return;
      // MANUAL-LIFECYCLE-AUDIT F29: "N orders not marked paid · See orders"
      // lands on the screen holding the page's own order list, where Paid
      // is ticked. The row only carries it when the page has that list.
      case 'open_orders':
        final ordersScreen = intent.action['screen']?.toString();
        // The list's own block (F32): a Manage screen keeps the ledger in a
        // tab, and the screen alone opened on its first one.
        final ordersNid = intent.action['nid']?.toString();
        if (ordersNid != null && ordersNid.isNotEmpty) {
          setState(() => _anchors.reveal(ordersNid));
        }
        if (ordersScreen != null && ordersScreen.isNotEmpty && svc.currentScreen != ordersScreen) {
          svc.goToScreen(ordersScreen);
        }
        _scrollToAnchor(kRevealAnchor);
        FunnelClient.instance.track('desk_orders_opened', buildId: svc.buildId);
        return;
      case 'chat':
        // CARE-PLAN §3: a question waiting in the chat — open it to reply.
        // (This used to set `_communityOpen` and nothing else, which stopped
        // opening anything when chat moved from a floating panel to a dialog.)
        await _openPeople(context, svc, section: PeopleSection.messages, door: 'desk');
        return;
      // The owner's handle on a page that declares per-round state. It lost
      // its toolbar button when the two toolbars merged; it lives here now.
      case 'next_round':
        await _confirmEpochRollover(svc);
        return;
      // A setup chip on the desk's details row: the same write the old strip
      // made, through the same owner-only door.
      case 'set_fact':
        final key = intent.action['key']?.toString();
        final edit = intent.action['edit'];
        if (key == null || edit is! FactEdit) return;
        await _editSetupFact(svc, key, edit);
        return;
      // RUN-IT-PLAN §1: a proposal Mimi made in the desk's conversation that
      // the desk does not run itself — its own handlers, each with a confirm.
      case 'assistant_action':
        await _runManagerAction(context, svc, intent.action);
        return;
    }
  }
  bool _communityOpen = false;

  // PEOPLE IN THE COLUMN (owner, Sep 28 2026): beside a wide event a host's
  // People stands where the desk and Make it yours stand, instead of sliding
  // in over them; the desk comes back when it closes. A guest's column holds
  // People under Alerts. Asks for a half (a notification, a desk row, the
  // first Save's invite) reach a standing panel through [_peopleRequest].
  bool _peopleInColumn = false;
  String _peopleColumnDoor = 'toolbar';
  final ValueNotifier<PeopleRequest?> _peopleRequest = ValueNotifier<PeopleRequest?>(null);
  final GlobalKey<NavigatorState> _peopleNav = GlobalKey<NavigatorState>();
  final GlobalKey<NavigatorState> _guestPeopleNav = GlobalKey<NavigatorState>();

  // TOP TOOLS ROW: the action cluster is always visible. The collapse/expand
  // toggle was removed, so the right-aligned tools sit permanently on; the
  // left side of the row is unchanged.

  // A request handed to Make it yours' Ask box (a palette tile Mimi builds,
  // the assistant's "Add this"): applied once, then cleared.
  String? _pendingEditPrefill;

  // AI-DOOR audit (Sep 29 2026): a prefill that is a block Mimi builds – an
  // addition already. Sent as one (straight onto the add queue, no triage)
  // while the host's words still open with it.
  ({String text, String label})? _prefillAsAdd;

  // THE ASK'S REPLY. The token of the last ask sent from the box, a reply
  // worked out here (an add started, an Undo that could not – shown until the
  // server's next reply), and the token whose reply was closed.
  String? _askToken;
  Map<String, dynamic>? _askLocalReply;
  int _askLocalSeq = -1;
  String? _askReplyClosed;

  // Asks sent from this box and not answered yet, oldest first. Every ask is
  // sent at once; the SERVER runs one event's asks in order
  // (`BuildRunner.older_ask_waiting?/1`), so they survive this app closing.
  // The first is the one running; the rest show as "Next: …" with ×.
  final List<({String token, String prompt})> _askPending = [];

  // CAPTURE DIAGNOSIS ("point at a problem") — Edit-Mode tool. The owner
  // rubber-bands a region of the rendered app; we snapshot the RepaintBoundary
  // below, crop to the selection, upload it through the validated prompt-
  // upload flow, and ask the server's vision model what's wrong. All of this
  // is host/renderer-ephemeral — nothing here is synced or AST-addressable.
  final GlobalKey _captureKey = GlobalKey();
  ({String revision, Uint8List image})? _designSample;
  bool _sendingDesignSample = false;
  final NidGeometryRegistry _nidGeometry = NidGeometryRegistry();

  // EDIT-MODE DRAG AND DROP. Owned HERE rather than inside the renderer
  // because the add dock lives in this screen's bottom chrome, outside the
  // renderer's subtree — a tile dragged out of the dock has to resolve
  // against the same block geometry a block drag does, and a registry the
  // renderer owned privately could not be reached from up here. Populated
  // only while owner edit chrome is mounted; permanently empty for viewers.
  final BlockSlotRegistry _blockSlots = BlockSlotRegistry();

  bool _captureMode = false;
  bool _diagnosing = false;
  Map<String, dynamic>? _diagnosis; // {error?|severity, diagnosis, fix_prompt}
  String? _diagnosisImageUrl; // the uploaded crop, re-attached by "Fix it"

  // Attachments riding the NEXT edit-bar send (set by the diagnosis card's
  // "Fix it" so the evolve model sees the same pixels Haiku diagnosed).
  List<Map<String, dynamic>> _pendingEditAttachments = [];

  // EDIT MODE — a persistent, conversational way for the owner to refine the
  // app. The bar docks at the bottom of the live app; each change lands in
  // seconds and in place. _recentEdits is this session's instruction history,
  // sent with each request so "bigger" / "warmer" resolve against what came
  // before (see the backend rolling-context block). Kept to the last 10.
  // OVERLAY SHEETS (present:"sheet"): a focused task screen shown over its
  // parent. Captured each build so the sheet — which mounts outside build scope
  // — can render with the current tokens/service; the sheet rebuilds its STATE
  // fresh from the service so it never goes stale.
  DesignTokens? _lastTokens;
  bool _transientSheetOpen = false;

  // Backing field + setter rather than a plain bool: entering/leaving edit mode
  // also measures (or drops) the edit bar's height, and routing every
  // assignment site through one setter keeps that in step.
  bool _editModeRaw = false;

  bool get _editMode => _editModeRaw;

  set _editMode(bool v) {
    if (_editModeRaw == v) return;
    _editModeRaw = v;
    // The bar is gone the moment edit mode closes; drop the inset with it so a
    // stale height can't push chrome up over a page with no edit bar under it.
    if (v) {
      _measureEditBar();
    } else {
      _editBarHeight = 0;
    }
  }

  // The People hub's Share pill, so the OS share sheet can be anchored to it.
  // iPad/macOS present the sheet as a popover and REQUIRE a source rect; the
  // key lives on the State (not inside the dialog closure) so it survives the
  // setLocal rebuilds that hub's StatefulBuilder does on every access change.
  final GlobalKey _shareBtnKey = GlobalKey();

  // EDIT-BAR HEIGHT, MEASURED. Published to the renderer (AstRenderer
  // .editChromeInset -> EditScope.bottomInset) so the docked per-block ops
  // toolbar can sit exactly on top of the edit bar on non-wide.
  //
  // Measured rather than a constant because the bar is not a fixed height: it
  // grows with the suggestion-chip row and again when the field wraps to a
  // second line. A hard-coded number would be right on one screen and leave a
  // gap or an overlap everywhere else.
  final GlobalKey _editBarKey = GlobalKey();
  double _editBarHeight = 0;

  void _measureEditBar() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _editBarKey.currentContext?.findRenderObject();
      final h = (box is RenderBox && box.hasSize) ? box.size.height : 0.0;
      // Tolerance, not equality: sub-pixel jitter from the field's cursor
      // would otherwise setState on every frame.
      if ((h - _editBarHeight).abs() > 0.5) {
        setState(() => _editBarHeight = h);
      }
    });
  }

  // Edit mode: temporarily hide affordances to check the published look.
  bool _previewMode = false;

  /// The edit bar's own way into "How your event runs", kept so a server
  /// toast (the Saved note after a background publish) can offer it too.
  void Function(String door)? _playRunOpener;

  // AFTER-PLAN §2 — WHICH PHASE THE HOST IS ARRANGING. '' is the declared
  // tree, which is where edit mode has always been and stays the default: a
  // host who never opens a phase gets exactly the editor they had before this
  // existed. A phase name here makes the page render as a VIEWER of that
  // phase — its sort, its folds, its placements — which is the whole point of
  // the tabs and the reason they are not a separate preview surface.
  String _phaseTabRaw = kDeclaredTab;
  String get _phaseTab => _phaseTabRaw;
  // Make it yours' Add to it page follows the tab (ONE-PANEL-PLAN §3).
  set _phaseTab(String v) {
    _phaseTabRaw = v;
    _phaseTabView.value = v;
  }
  final List<String> _recentEdits = [];

  /// A page tab picked: that page, from its top. A host on an inner screen a
  /// button opened (a trip's Budget) picked Memories and went on seeing
  /// Budget (walk, Journey 67) – the inner screen outranks the tab.
  void _pickPage(BuildChannelService svc, String tab) {
    setState(() => _phaseTab = tab);
    final surface = svc.resolveSurface(svc.ast);
    final initial = surface?['initial_screen']?.toString() ?? '';
    final current = svc.currentScreen ?? '';
    if (initial.isNotEmpty && current.isNotEmpty && current != initial && current != kMemoriesScreen) {
      svc.goToScreen(initial);
    }
  }

  // PLAY-IT-THROUGH-PLAN: the first-time card above the phase tabs is owed
  // (read once from this device), and the page's last merged state, for the
  // doors that open "How your event runs" from outside the page's builder.
  bool _introDue = false;
  bool _introChecked = false;
  Map<String, dynamic> _lastMergedState = const <String, dynamic>{};

  // AUDIENCE SURFACE TABS (Phase 2): which surface the editor is looking at —
  // 'private' (owner's own view) | 'internal' (the app members see) |
  // 'external' (link/public visitors). Outside edit mode the renderer selects
  // by $context.viewer_tier on its own.
  String _editAudience = 'internal';

  // Server-authoritative ownership (from the join reply's $context.is_owner),
  // NOT the pre-join nav hint. This is what EVERY owner affordance reads —
  // the edit entry point, node ops, the draft banner, the settings and
  // audience controls.
  //
  // The hint is only a first-frame guess: launchers derive it from a builds
  // list that may be stale, one of them used to omit it entirely, and it once
  // defaulted to true. Falling back to false while the channel is still
  // joining costs one frame of missing chrome for the real owner and closes
  // the whole class of "non-owner sees the owner surface" bug. build() re-runs
  // on the channel's notify, so the chrome appears as soon as the reply lands.
  bool get _viewerIsOwner => _channel?.isOwner ?? widget.isOwner;

  /// May this viewer change the PAGE – edit mode, the edit bar, a quick edit,
  /// the ideas? Every host (UX-AUDIT-12, owner Sep 26 2026: co-hosts are
  /// trusted with the page). The server gates the same doors on the same rule
  /// (`Writes.editor?`); what stays the owner's is the event itself.
  bool get _viewerEdits => _viewerIsOwner || (_channel?.isHost ?? false);

  // The renderer/dispatch/evolve audience: the (dormant) editor surface while
  // the owner edits — _editAudience stays 'internal' now, which also keeps
  // owners off any orphaned private fork.
  String? get _audienceOverride {
    return (_editMode && _viewerEdits) ? _editAudience : null;
  }

  // Change bubbles: show each what-changed set once, then auto-dismiss.
  int _shownChangesSeq = 0;
  // ignore: unused_field
  Map<String, dynamic>? _activeChanges;
  Timer? _changesDismissTimer;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _evolveSnack;
  bool _evolveSnackScheduled = false;

  // NODE-PINNED QUICK EDIT: the nid of the block the owner long-pressed to
  // enter Edit Mode. The NEXT edit-bar send carries it so the server can run
  // the targeted prop-splice lane pinned to that component (escalating to a
  // full evolve automatically when the request needs more). Consumed on
  // send; cleared on any node op (the pin is stale once the owner starts
  // manipulating other blocks) and on Edit Mode exit.
  String? _quickEditTargetNid;

  // AI-DOOR audit: what the pin is called on the Ask box's chip ("the bring
  // list") – the pin used to be invisible.
  String? _quickEditLabel;

  // Point the next ask at one block: its chip shows over the Ask box.
  void _pinAsk(String? nid, String? label, String door) {
    setState(() {
      _quickEditTargetNid = nid;
      _quickEditLabel = nid == null ? null : (label == null || label.isEmpty ? 'this block' : label);
      _panelFolded = false;
    });
    if (nid != null) FunnelClient.instance.track('ask_pin_set', buildId: widget.buildId, props: {'door': door});
  }

  // The reply the box shows: the server's for the last ask (until it is
  // closed), else one worked out here.
  // The server sends a reply only to the host who asked, so any reply that
  // arrives is this host's own – including one for an ask sent before the
  // app was last closed.
  Map<String, dynamic>? _askReplyFor(BuildChannelService svc) {
    if (_askLocalReply != null && _askLocalSeq == svc.askReplySeq) return _askLocalReply;
    final server = svc.askReply;
    if (server != null && server['ask'] != _askReplyClosed) return server;
    return null;
  }

  // This box's asks with no reply yet, oldest first.
  List<({String token, String prompt})> _unansweredAsks(BuildChannelService svc) =>
      [for (final a in _askPending) if (!svc.answeredAsks.contains(a.token)) a];

  // The Details side's hints: what its box is for (AI-DOOR audit) – the
  // Design side's are Mimi's own ideas for the page.
  static const _detailsHints = ['Rename it to …', 'Move it to Saturday at 7', 'Make it free', 'Cap it at 20 people'];

  // A WHOLE-PAGE REWRITE owns the page while it runs (owner, Sep 29 2026):
  // the Design side's hand tools wait, and the first of them says why. The
  // server refuses them too (`Hosting.page_locked/2`); this is the UX.
  Widget _pageLock(BuildChannelService svc, DesignTokens tokens, Widget child, {bool note = false}) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final on = svc.draftRewriting;
        final locked = IgnorePointer(
          ignoring: on,
          child: AnimatedOpacity(opacity: on ? 0.4 : 1, duration: const Duration(milliseconds: 200), child: child),
        );
        if (!note || !on) return locked;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                "Mimi is redoing the event – you can edit it again when she's done.",
                style: roleStyle(TextRole.caption, tokens: tokens, color: tokens.textMuted, house: context.house),
              ),
            ),
            locked,
          ],
        );
      },
    );
  }

  // A block's name for the chip: its own title or words when it has literal
  // ones, else its kind.
  String? _blockLabel(String nid) {
    Map? found;
    void walk(Object? n) {
      if (found != null) return;
      if (n is Map) {
        if (n['nid'] == nid) {
          found = n;
          return;
        }
        for (final v in n.values) {
          walk(v);
        }
      } else if (n is List) {
        for (final v in n) {
          walk(v);
        }
      }
    }

    walk(_channel?.ast);
    final node = found;
    if (node == null) return null;
    for (final k in const ['title', 'label', 'heading', 'content', 'text']) {
      final v = node[k];
      if (v is String && v.isNotEmpty && !v.startsWith(r'$')) {
        return '\u201c${v.length > 32 ? '${v.substring(0, 32)}…' : v}\u201d';
      }
    }
    final type = '${node['type'] ?? ''}';
    return type.isEmpty ? null : 'the ${type.toLowerCase()}';
  }

  /// Enter edit mode. Returns whether it actually opened: a caller that was
  /// about to promise the edit bar (the alert handoff) needs to know it can't.
  /// OPEN MAKE IT YOURS – the one panel that is edit mode, the look, the
  /// details and Settings (ONE-PANEL-PLAN). [door] is where it was opened
  /// from (pencil | first_open | desk | long_press | settings | assistant |
  /// home_gap),
  /// [at] a page to open it on (and [section] a Settings section), [first] a
  /// new event's first open. Already open, it just turns to [at].
  bool _openEditMode({
    String door = 'pencil',
    PanelPage? at,
    EventSettingsSection? section,
    bool first = false,
  }) {
    if (!mounted) return false;
    // A past round is a memory to look at, not the page to edit.
    if (_roundDate != null) return false;
    if (_editMode) {
      // Put away beside a wide event: any door to the panel brings it back.
      final ch = _channel;
      if (ch != null && _sideColumnOn(context, ch) && !_hostColumnOpen) _setHostColumn(true, door, ch);
      if (at != null) _openPanelAt(at, section: section);
      if (_panelFolded) setState(() => _panelFolded = false);
      return true;
    }
    {
      // A present:"sheet" overlay can't host edit chrome — close any open one so
      // its screen is edited full-view (navigation stays full-swap while
      // editing; see the onPresentSheet wiring).
      _dismissTransientSheets();
      // No side column: the panel is the device's (a bar and a sheet).
      final device = !_sideColumnOn(context, _channel);
      // Opening Make it yours beside a wide event opens the column it stands in.
      final ch = _channel;
      if (!device && ch != null && !_hostColumnOpen) _setHostColumn(true, door, ch);
      setState(() {
        _editMode = true;
        // Make it yours takes the column; People comes back from the toolbar
        // once it closes.
        _peopleInColumn = false;
        // Every session starts on the main (internal) surface.
        _editAudience = 'internal';
        // COMPONENT-CONTRACT-PLAN §2: edit mode is always on a page – the one
        // guests are seeing now.
        _phaseTab = _livePage();
        _panelFirst = first;
        // A first open on a device starts as the bar – the event is what the
        // host came to see; any other door opens the panel.
        _panelFolded = device && first && at == null;
        _panelPage = null;
        _panelDoor = door;
        _panelSide.value = _panelSideFor(at, first: first);
      });
      // WHILE IT IS UP THE DESK LEAVES THE PANEL ITS ROWS (owner, Sep 26
      // 2026): the page fixes and the missing details are asked in the panel;
      // closing hands back whatever was left, read fresh. (Mimi's ideas stay
      // on the desk since Sep 29 2026 – the panel has no add rows.)
      _channel?.setupHolds = true;
      // DRAFT SESSION: from here on, changes stage server-side (owner-only
      // view) until saved – settings included (ONE-PANEL-PLAN §4) – and the
      // way out decides their fate.
      _channel?.draftStart();
      FunnelClient.instance.track('panel_opened', buildId: widget.buildId, props: {
        'door': door,
        'fresh': first && widget.isNewBuild,
        'frame': device ? (_panelFolded ? 'bar' : 'panel') : 'column',
      });
      if (at != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openPanelAt(at, section: section));
      }
      // TOUCH REMINDER (every entry but the first open, whose bar says what
      // it is): on phones the edit gestures aren't discoverable — taps select
      // (even buttons/inputs, whose real function pauses while editing), and
      // there's no hover to teach it.
      // ABOVE THE PANEL (walk, Sep 28 2026): it sat on the panel's own foot
      // and covered Preview and Save. Shown once the panel has laid out, lifted
      // by its measured height.
      if (device && !first) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (!mounted || messenger == null) return;
          messenger.showSnackBarCapped(
            SnackBar(
              margin: EdgeInsets.fromLTRB(12, 0, 12, 12 + _editBarHeight),
              content: const Text(
                'Tap any part of your event to select and edit it. '
                'Buttons and inputs pause while you edit.',
              ),
              duration: const Duration(seconds: 4),
            ),
          );
        });
      }
    }
    return true;
  }


  // ══ MAKE IT YOURS – THE ONE PANEL (ONE-PANEL-PLAN) ═════════════════════
  //
  // The panel itself is widgets/make_it_yours/make_it_yours_panel.dart; this
  // is what only the event screen can give it: the sending, the pickers, the
  // pages' contents, and what happens on Save and on the way out.

  /// Where every door to Settings lands while this screen is up.
  late final Future<void> Function(EventSettingsSection? section) _settingsDoor = (section) async {
    _openEditMode(door: 'settings', at: PanelPage.settings, section: section);
  };

  /// The page tab the panel's pages follow (Add to it adds to it).
  final ValueNotifier<String> _phaseTabView = ValueNotifier<String>(kDeclaredTab);

  /// The side Make it yours shows for [at] (Sep 29 2026). With none asked
  /// for: Details on a new event's first open and while a detail is still
  /// missing, Design after that.
  PanelSide _panelSideFor(PanelPage? at, {bool first = false}) {
    switch (at) {
      case PanelPage.details || PanelPage.settings:
        return PanelSide.details;
      case PanelPage.theme || PanelPage.decorate || PanelPage.components || PanelPage.fixes:
        return PanelSide.design;
      case null:
        final svc = _channel;
        if (first) return PanelSide.details;
        return svc != null && _panelRowInfo(svc, PanelPage.details).count > 0 ? PanelSide.details : PanelSide.design;
    }
  }

  /// Turn the panel to [page] from its first screen: its side, and the page
  /// of its own when it has one – a Settings [section] on Details.
  void _openPanelAt(PanelPage page, {EventSettingsSection? section}) {
    final nav = _panelNav.currentState;
    final ctx = _panelNav.currentContext;
    final svc = _channel;
    if (nav == null || ctx == null || svc == null) return;
    nav.popUntil((r) => r.isFirst);
    _panelSide.value = _panelSideFor(page);
    switch (page) {
      case PanelPage.theme || PanelPage.decorate:
        pushEventPanelPage<void>(ctx, (c) => _panelPageFor(c, svc, page), name: page.name);
      case PanelPage.details || PanelPage.settings:
        if (section != null) showEventSettingsSection(ctx, svc, section, places: widget.userChannelSvc);
      case PanelPage.components || PanelPage.fixes:
        // On the Design side itself.
        break;
    }
    if (_panelFolded) setState(() => _panelFolded = false);
  }

  /// A request handed to the Ask box: the panel opens on its first screen
  /// with the words in the box, never sent.
  void _prefillAsk(String text) {
    if (!_editMode) _openEditMode(door: 'assistant');
    setState(() {
      _pendingEditPrefill = text;
      _panelFolded = false;
    });
    _panelNav.currentState?.popUntil((r) => r.isFirst);
  }

  /// DISCARD – everything since the last Save goes, after asking, and the
  /// session carries on as it does after Save (a fresh draft behind it).
  /// Leaving edit mode is another toolbar button (owner, Sep 28 2026).
  Future<void> _discardPanel(BuildChannelService svc) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => EventDialogTheme(
        fallback: (c) => MimiPanelTheme(child: c),
        child: AlertDialog(
          title: const MimiPanelTitle(title: 'Discard your changes?', icon: Icons.delete_outline),
          content: const Text(
            'Everything since you last saved goes, settings included. Guests never saw it.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep editing')),
            FilledButton(
              key: const ValueKey('panel-discard-confirm'),
              style: mimiDangerStyle(),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Discard'),
            ),
          ],
        ),
      ),
    );
    if (sure != true || !mounted) return;
    final ok = await svc.discardDraft();
    if (!mounted) return;
    FunnelClient.instance.track('panel_discarded', buildId: widget.buildId, props: {'ok': ok, 'door': 'footer'});
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text("Couldn't discard – try again.")),
      );
      return;
    }
    // Still editing: a fresh draft, as after Save.
    await svc.draftStart();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      const SnackBar(content: Text('Changes discarded.')),
    );
  }

  /// SAVE – everything the panel holds, settings included, and the session
  /// carries on (the server opens a fresh draft behind it). The facts' and
  /// settings' after-moments follow (tell everyone, the plan, a held one);
  /// a new event's first Save leads to inviting people (UX-AUDIT H2: nobody
  /// knows the event exists yet).
  Future<void> _savePanel(BuildChannelService svc) async {
    final status = await svc.publishDraft(resume: true);
    if (!mounted) return;
    if (status == 'publishing') {
      widget.userChannelSvc.markEvolving(widget.buildId, phase: 'publishing');
    } else if (status == 'failed') {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text("Couldn't save – try again.")),
      );
      return;
    } else if (svc.publishFactError == null && svc.publishSettingsError == null) {
      final play = _playRunOpener;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(
          content: const Text('Saved – your changes are live.'),
          // PLAY-IT-THROUGH-PLAN: the moment after a change is the moment to
          // check the whole run again.
          action: play == null ? null : SnackBarAction(label: 'Preview', onPressed: () => play('saved')),
        ),
      );
    }
    await afterDraftPublish(context, svc, resume: true);
    if (!mounted) return;
    if (_panelFirst) {
      setState(() => _panelFirst = false);
      await _openPeople(context, svc, section: PeopleSection.guests, door: 'first_save');
    }
    if (mounted) unawaited(_refreshDesk(svc));
  }

  /// The panel has closed (saved, discarded, or nothing to keep): edit mode
  /// ends, the desk takes back the rows the panel held, read fresh – and a
  /// first open closed with Save leads to inviting people too.
  void _panelClosed(BuildChannelService svc, String how, {bool changed = false}) {
    final first = _panelFirst;
    FunnelClient.instance.track('panel_closed', buildId: widget.buildId, props: {
      'how': how,
      'changed': changed,
      'first': first,
      'door': _panelDoor,
    });
    if (mounted) {
      setState(() {
        _editMode = false;
        _previewMode = false;
        _quickEditTargetNid = null;
        _quickEditLabel = null;
        _askPending.clear();
        _askToken = null;
        _askLocalReply = null;
        _clearCaptureState();
        _panelFirst = false;
        _panelPage = null;
      });
    }
    svc.setupHolds = false;
    unawaited(_refreshDesk(svc));
    if (how == 'save' && first && mounted) _openPeople(context, svc, section: PeopleSection.guests, door: 'first_save');
  }

  /// "What Mimi read" – the desk's own table, read off the event as the
  /// host's unsaved changes leave it while the panel is open.
  List<Map<String, dynamic>> _panelFacts(BuildChannelService svc) {
    final facts = svc.stagedSetupFacts ?? _setupFacts(svc);
    final guess = widget.pastDayGuess;
    if (guess == null) return facts;
    // A PAST EVENT JUST ADDED: until the host says, the chips ask.
    return askPastEventFacts(facts, guess);
  }

  /// What each row on the panel's first screen says about itself.
  PanelRowInfo _panelRowInfo(BuildChannelService svc, PanelPage page) {
    switch (page) {
      case PanelPage.details:
        final facts = _panelFacts(svc);
        if (facts.isEmpty) return const PanelRowInfo(summary: 'When, where, cost and spots');
        final missing = [
          for (final f in facts)
            if (f['value'] == null && f['optional'] != true) '${f['prompt'] ?? f['name'] ?? ''}'.trim(),
        ].where((s) => s.isNotEmpty).toList();
        final known = [
          // The name is the event's own title, already over the page.
          for (final f in facts)
            if (f['value'] != null && f['key'] != 'name') '${f['label'] ?? ''}'.trim(),
        ].where((s) => s.isNotEmpty).take(missing.isEmpty ? 3 : 2).toList();
        return PanelRowInfo(
          summary: [...known, ...missing.map((m) => m[0].toLowerCase() + m.substring(1))].join(' · '),
          attention: missing.isNotEmpty,
          count: missing.length,
        );
      case PanelPage.theme:
        return const PanelRowInfo(summary: 'The artwork, colours, fonts, background and effect');
      case PanelPage.decorate:
        final n = PanelDecorate.countOn(svc.ast);
        return PanelRowInfo(
          summary: n == 0 ? 'Stickers, words and pictures on the page' : '$n on the page · stickers, words and pictures',
        );
      case PanelPage.components:
        return const PanelRowInfo();
      case PanelPage.fixes:
        final open = _panelFixes.open(svc.desk);
        final shown = open > 0 || _panelFixes.state.isNotEmpty;
        return PanelRowInfo(
          shown: shown,
          summary: open > 0 ? '$open to look at' : 'All answered',
          attention: open > 0,
          count: open,
        );
      case PanelPage.settings:
        return const PanelRowInfo(summary: 'RSVPs, privacy, photos, call it off');
    }
  }

  /// Things still to look at, for the folded bar: the missing details and
  /// the open fixes. (Mimi's ideas were counted while the panel offered them;
  /// since Sep 29 2026 they are the desk's alone – owner: no add rows here.)
  int _panelPending(BuildChannelService svc) {
    final missing = _panelFacts(svc).where((f) => f['value'] == null && f['optional'] != true).length;
    return missing + _panelFixes.open(svc.desk);
  }

  /// A page of the panel's own. Theme's "Colours, fonts and artwork" and
  /// Decorate (opened at [part]) are pushed from the Design side; the rest
  /// are drawn on a side now and kept here, plumbed.
  Widget _panelPageFor(BuildContext ctx, BuildChannelService svc, PanelPage page, [String? part]) {
    switch (page) {
      case PanelPage.details:
        return EventPanelPage(
          title: 'Details',
          child: _PanelDetails(
            svc: svc,
            facts: () => _panelFacts(svc),
            ownerChips: _viewerEdits,
            busyKey: () => _busyFact,
            allowShapeChange: widget.isNewBuild,
            onEdit: (key, edit) => _editSetupFactBusy(svc, key, edit),
            places: widget.userChannelSvc,
          ),
        );
      case PanelPage.theme:
        // THEME'S SECOND HALF (owner, Sep 29 2026): everything under the
        // looks, which stand on the Design side itself.
        return EventPanelPage(
          title: 'Colours, fonts and artwork',
          child: PanelLook(
            svc: svc,
            mergedState: _lastMergedState,
            onPickPhoto: () => _pickAndUploadFile('image'),
            looks: widget.userChannelSvc,
            // The OWNER's brand: a co-host's own colours are not this event's.
            brandColours: svc.isOwner ? widget.userChannelSvc.myProfile?.brandColors ?? const [] : const [],
            part: PanelLookPart.rest,
          ),
        );
      case PanelPage.decorate:
        return EventPanelPage(
          title: 'Decorate',
          child: PanelDecorate(
            svc: svc,
            tokens: EventPanelScope.maybeOf(ctx)?.tokens ?? _lastTokens ?? DesignTokens.fallback(Brightness.light),
            pageState: _lastMergedState,
            onPickPhoto: () => _pickAndUploadFile('image'),
            opensAt: part,
          ),
        );
      case PanelPage.components:
        // ADD TO IT follows the page tab the host is on: it adds to that
        // page, and offers Mimi's ideas for it first.
        final docked = _sideColumnOn(ctx, svc);
        return ValueListenableBuilder<String>(
          valueListenable: _phaseTabView,
          builder: (context, tab, _) {
            final memories = tab == 'after';
            final dock = AddBlockDock(
              svc: svc,
              tokens: EventPanelScope.maybeOf(context)?.tokens ?? _lastTokens ?? DesignTokens.fallback(Brightness.light),
              vertical: docked,
              // TAP-TO-ADD appends to the end of the page showing; a drag is
              // the precise version of the same action.
              onSavedSections: () => _openSavedAtEnd(svc),
              onTapInsert: (templateId) => _appendFromDock(svc, _lastMergedState, templateId),
              // A block Mimi builds: its sentence goes to the Ask box.
              onMimi: _prefillFromMimiTemplate,
              lead: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // The page it adds to, switched here without backing out.
                    if (_hostTabs(svc).length > 1) ...[
                      PageSwitch(
                        tokens: EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Brightness.light),
                        tabs: _hostTabs(svc),
                        selected: tab,
                        onSelect: (t) => _pickPage(svc, t),
                        hint: false,
                        compact: true,
                      ),
                      const SizedBox(height: 10),
                    ],
                    PanelIdeas(svc: svc, tokens: EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Brightness.light), page: memories ? 'memories' : 'plans'),
                  ],
                ),
              ),
            );
            return EventPanelPage(
              title: memories ? 'Add to Memories' : 'Add to Plans',
              scroll: !docked,
              padding: docked ? EdgeInsets.zero : const EdgeInsets.fromLTRB(8, 0, 8, 16),
              child: dock,
            );
          },
        );
      case PanelPage.fixes:
        return EventPanelPage(
          title: 'Fixes',
          child: PanelFixes(
            svc: svc,
            tokens: EventPanelScope.maybeOf(ctx)?.tokens ?? DesignTokens.fallback(Brightness.light),
            memory: _panelFixes,
            facts: _panelFacts(svc),
            onEditFact: _viewerEdits ? (key, edit) => _editSetupFactBusy(svc, key, edit) : null,
            places: widget.userChannelSvc,
          ),
        );
      case PanelPage.settings:
        return eventSettingsPage(svc, places: widget.userChannelSvc);
    }
  }

  // ---- ADD PALETTE (Edit Mode "add component") ----

  // ── GROUP-PICKS: the vote tiles (2026-09-13) ─────────────────────────────
  //
  // "Vote on a date" and "Vote on a place" do not insert a block. A vote on a
  // page whose event still has a set day contradicts the rail, the calendar
  // file and the reminders, so the tile is a shortcut to the EVENT FACT — the
  // same switch Event details has — and the platform puts the vote directly
  // under the page's opening. Wherever the tile was dropped, that is where it
  // lands; the host drags it from there like any block.
  static const _groupPickTiles = {'date_poll', 'place_vote'};

  Future<void> _groupPickFromCatalog(BuildChannelService svc, String tile) async {
    final build = svc.build ?? const <String, dynamic>{};
    final place = tile == 'place_vote';
    final alreadyDeciding = place ? build['place_vote'] == true : build['lifecycle'] == 'tbd';

    if (!alreadyDeciding) {
      final repeats = build['lifecycle'] == 'recurring';
      final loc = svc.eventDetails['location'];
      final hasPlace = loc is Map && '${loc['name'] ?? ''}'.trim().isNotEmpty;

      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(place
              ? 'Let the group pick the place?'
              : (repeats ? 'Let the group pick the night?' : 'Let the group pick the day?')),
          content: Text(place
              ? 'Everyone suggests places and votes on the page, and you lock one in.'
                  '${hasPlace ? ' The place you named comes off until then.' : ''}'
              : 'The event stops having a set ${repeats ? 'night' : 'day'} – everyone '
                  'votes on the page and you lock one in. Reminders and the calendar '
                  'file wait for the ${repeats ? 'night' : 'day'} you pick.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Not now')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Let them pick')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    final err = await svc.setGroupPicks(
      day: place ? null : true,
      place: place ? true : null,
      confirmVoteRemoval: (kind, votes) => confirmVoteRemoval(context, kind, votes),
    );
    if (!mounted) return;
    // ONE-PANEL-PLAN §4: in Make it yours "the group picks" is a setting that
    // waits for Save. The vote comes onto the draft at once (the server's
    // `GroupPicks.follow_in_draft`), so the host sees it where it will be;
    // guests can vote once it is saved.
    ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(
      SnackBar(
        content: Text(err ??
            (svc.lastSaveStaged
                ? 'The vote is at the top of the page – everyone can vote once you save.'
                : 'The vote is at the top of the page – drag it where you want it.')),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  // TAP-TO-ADD from the dock. No slot was chosen — the owner picked a
  // component before deciding where it goes — so it appends to the end of the
  // active screen's root flow, which is the one slot that always exists and
  // never needs a race guard. Dragging the same tile is the precise version;
  // this is the "just show me one" version, and the block is movable the
  // instant it lands.
  List<Object>? _endOfEditedPage(BuildChannelService svc, Map<String, dynamic> state) {
    final tab = _editMode && !_previewMode ? _phaseTab : kDeclaredTab;
    return astRootInsertPath(svc.ast, tab.isEmpty ? state : stateOnPage(state, tab), audience: _audienceOverride);
  }

  void _openSavedAtEnd(BuildChannelService svc) {
    final path = _endOfEditedPage(svc, _lastMergedState);
    if (path != null) _openSavedSections(svc, path, '');
  }

  void _openSavedSections(BuildChannelService svc, List<Object> path, String afterNid) {
    showEventPanel<void>(context: context, tokens: _lastTokens,
      builder: (_) => SavedSectionsPanel(
        load: svc.listSavedSections,
        install: (id, settings, delivery) => svc.installSavedSection(id, path, afterNid, settings, delivery),
      ));
  }

  Future<void> _appendFromDock(
    BuildChannelService svc,
    Map<String, dynamic> mergedState,
    String templateId,
  ) async {
    if (_groupPickTiles.contains(templateId)) {
      await _groupPickFromCatalog(svc, templateId);
      return;
    }
    // COMPONENT-CONTRACT-PLAN §1: at the end of the page the host is on –
    // each page is its own screen, so the tab's state picks the screen.
    final tab = _editMode && !_previewMode ? _phaseTab : kDeclaredTab;
    final root = _endOfEditedPage(svc, mergedState);
    if (root == null) return;
    final ok = await svc.draftNodeOp('insert', root, templateId, const {});
    if (!ok || !mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(
      SnackBar(
        content: Text(
          tab.isEmpty
              ? 'Added at the end – drag it where you want it.'
              : 'Added at the end of ${phaseTabLabel(tab)} – drag it where you want it.',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// Customizing a recipe from the dock opens its prompt in the edit bar.
  void _prefillFromMimiTemplate(Map<String, dynamic> template) {
    final stub =
        '${template['prompt_stub'] ?? 'add a ${'${template['label'] ?? 'component'}'.toLowerCase()} '}';
    if (stub.isEmpty || !mounted) return;
    final text = stub[0].toUpperCase() + stub.substring(1);
    _prefillAsk(text);
    _prefillAsAdd = (text: text, label: '${template['label'] ?? 'Something new'}');
  }

  // A renderer add-request ('add_after' from a block's ops row, 'add_into'
  // from a container's dashed append button) → open the palette, then either
  // insert the server recipe or let the host customize it through Mimi.
  // The client never composes node JSON — only a template id
  // and a slot.
  void _handleAddRequest(
    BuildChannelService svc,
    String op,
    List<Object> path,
    Map<String, dynamic>? props,
  ) {
    List<Object> insertPath;
    var afterNid = '';
    if (op == 'add_after') {
      // path addresses the tapped block; insert lands in the slot below it,
      // pinned to that block's nid so a racing evolve refuses cleanly.
      final last = path.isNotEmpty ? path.last : null;
      insertPath = last is int ? [...path.take(path.length - 1), last + 1] : [...path, 1];
      afterNid = '${props?['nid'] ?? ''}';
    } else {
      // 'add_into' already carries the insertion path (container end).
      insertPath = path;
    }
    final anchor = '${props?['anchor'] ?? ''}';

    showAddBlockSheet(
      context: context,
      svc: svc,
      tokens: _lastTokens,
      // Inside a platform part's slot, only what a slot takes.
      slotOnly: '${props?['slot'] ?? ''}'.isNotEmpty,
      onSavedSections: () => _openSavedSections(svc, insertPath, afterNid),
      onInsert: (templateId) async {
        if (_groupPickTiles.contains(templateId)) {
          await _groupPickFromCatalog(svc, templateId);
          return;
        }
        final ok = await svc.draftNodeOp('insert', insertPath, templateId, {
          if (afterNid.isNotEmpty) 'after_nid': afterNid,
        });
        if (ok && mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(
            const SnackBar(
              content: Text('Added – tap it to style or edit the text.'),
              duration: Duration(seconds: 2),
            ),
          );
        }
      },
      onMimi: (template) {
        final stub =
            '${template['prompt_stub'] ?? 'add a ${'${template['label'] ?? 'component'}'.toLowerCase()} '}';
        final prefill = anchor.isEmpty
            ? (stub.isEmpty
                  ? ''
                  : stub[0].toUpperCase() + stub.substring(1))
            : 'Below "$anchor", $stub';
        if (prefill.isNotEmpty && mounted) {
          _prefillAsk(prefill);
          _prefillAsAdd = (text: prefill, label: '${template['label'] ?? 'Something new'}');
        }
      },
    );
  }

  // ---- CAPTURE DIAGNOSIS ("point at a problem") ----

  // Reset every capture-tool flag. Called INSIDE a setState (or before one).
  void _clearCaptureState() {
    _captureMode = false;
    _diagnosing = false;
    _diagnosis = null;
    _diagnosisImageUrl = null;
  }

  // POINT AT A PROBLEM has no door (owner, Sep 26 2026: "its not used at all
  // really"); its plumbing – this, the selection overlay and the diagnosis
  // card – is kept, unreached, per the house rule on hidden-but-plumbed code.
  // ignore: unused_element
  void _startCapture() {
    if (!_viewerEdits || !_editMode) return;
    setState(() {
      _captureMode = true;
      _diagnosis = null;
      _diagnosisImageUrl = null;
      // The tool reads the LIVE canvas — close the panels that would cover it.
      _communityOpen = false;
    });
  }

  // The stamped blocks under the selection, largest overlap first (capped —
  // the server treats them as context, not an exhaustive list).
  List<String> _nidsUnder(Rect globalRect) {
    final entries = <MapEntry<String, double>>[];
    _nidGeometry.globalRects().forEach((nid, rect) {
      final overlap = rect.intersect(globalRect);
      if (overlap.width <= 0 || overlap.height <= 0) return;
      entries.add(MapEntry(nid, overlap.width * overlap.height));
    });
    entries.sort((a, b) => b.value.compareTo(a.value));
    return entries.take(6).map((e) => e.key).toList();
  }

  // Crop the boundary snapshot to the selection (both in PIXEL space) and
  // encode PNG.
  Future<Uint8List?> _cropToPngBytes(ui.Image src, Rect px) async {
    final w = px.width.round();
    final h = px.height.round();
    if (w < 8 || h < 8) return null;
    final rec = ui.PictureRecorder();
    Canvas(rec).drawImageRect(
      src,
      px,
      Rect.fromLTWH(0, 0, px.width, px.height),
      Paint(),
    );
    final cropped = await rec.endRecording().toImage(w, h);
    try {
      final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      cropped.dispose();
    }
  }

  // Selection confirmed: snapshot → crop → upload (validated prompt-upload
  // presign flow) → ask the server's vision model. The diagnosis card shows
  // progress and the result; failures land in the same card.
  Future<void> _onCaptureConfirmed(
    BuildChannelService svc,
    Rect globalRect,
    String? note,
  ) async {
    // Collect nids BEFORE any await — geometry must match the frame we shot.
    final nids = _nidsUnder(globalRect);
    setState(() {
      _captureMode = false;
      _diagnosing = true;
      _diagnosis = null;
    });
    try {
      final boundary = _captureKey.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary) {
        throw Exception("Couldn't capture the screen – try again.");
      }
      final dpr = MediaQuery.of(context).devicePixelRatio;
      final image = await boundary.toImage(pixelRatio: dpr);
      try {
        // Global → boundary-local → pixel space, clamped to the snapshot.
        final origin = boundary.localToGlobal(Offset.zero);
        final local = globalRect
            .shift(-origin)
            .intersect(Offset.zero & boundary.size);
        if (local.width < 8 || local.height < 8) {
          throw Exception('That selection was outside the event – try again.');
        }
        final bytes = await _cropToPngBytes(
          image,
          Rect.fromLTWH(
            local.left * dpr,
            local.top * dpr,
            local.width * dpr,
            local.height * dpr,
          ),
        );
        if (bytes == null) {
          throw Exception("Couldn't read that selection – try again.");
        }
        if (bytes.length > 4500000) {
          throw Exception('That area is too large – select a smaller region.');
        }

        // Same validated presign flow as prompt attachments (user-namespaced
        // key, signed content type and size, server-side re-verification on
        // fetch). Prepared first: the link is signed for exactly these bytes.
        final body = await UserChannelService.prepareUploadBytes(bytes, 'image/png');
        final urls = await widget.userChannelSvc.requestPromptUploadUrl(
          'problem-capture.png',
          'image/png',
          'image',
          size: body.length,
        );
        await UserChannelService.uploadBytesToUrl(
          urls['upload_url']!,
          body,
          'image/png',
        );
        final fileUrl = urls['file_url']!;

        final result = await svc.diagnoseCapture(
          imageUrl: fileUrl,
          nids: nids,
          note: note,
        );
        if (!mounted) return;
        setState(() {
          _diagnosing = false;
          _diagnosis = result;
          _diagnosisImageUrl = fileUrl;
        });
      } finally {
        image.dispose();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _diagnosing = false;
        _diagnosis = {
          'error': e.toString().replaceFirst('Exception: ', ''),
        };
      });
    }
  }

  // GAP-PLAN C2: snapshot the whole rendered page at 1x (bounded bytes),
  // upload, report. Best-effort and silent — a failed capture must never be
  // visible to the owner; the sample is simply missing.
  Future<void> _captureFloorSample(BuildChannelService svc) async {
    try {
      final boundary = _captureKey.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary) return;
      final image = await boundary.toImage(pixelRatio: 1.0);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final bytes = data?.buffer.asUint8List();
        if (bytes == null || bytes.isEmpty || bytes.length > 4500000) return;
        final body = await UserChannelService.prepareUploadBytes(bytes, 'image/png');
        final urls = await widget.userChannelSvc.requestPromptUploadUrl(
          'floor-capture.png',
          'image/png',
          'image',
          size: body.length,
        );
        await UserChannelService.uploadBytesToUrl(
          urls['upload_url']!,
          body,
          'image/png',
        );
        await svc.floorCapture(urls['file_url']!);
      } finally {
        image.dispose();
      }
    } catch (e) {
      debugPrint('floor capture skipped: $e');
    }
  }

  Future<void> _sampleDesign(BuildChannelService svc, String revision) async {
    bool eligible() => mounted && svc.floorRevision == revision && !_editMode;
    if (!eligible()) return;
    final boundary = _captureKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return;
    try {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (!eligible() || data == null || data.lengthInBytes == 0 || data.lengthInBytes > 4500000) return;
        setState(() => _designSample = (revision: revision, image: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)));
      } finally {
        image.dispose();
      }
    } catch (e) {
      debugPrint('Design sample unavailable: $e');
    }
  }

  Future<void> _offerDesignReview(BuildChannelService svc, DesignTokens tokens) async {
    final sample = _designSample;
    if (sample == null || svc.floorRevision != sample.revision || _sendingDesignSample) return;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: tokens.surface,
        title: Text('Share this design for review?', style: roleStyle(TextRole.panelTitle, tokens: tokens)),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Mimi design reviewers will see this screenshot, including any event or guest details visible in it.', style: roleStyle(TextRole.body, tokens: tokens)),
          const SizedBox(height: 12), Image.memory(sample.image, fit: BoxFit.contain),
        ])),
        actions: [
          TextButton(style: eventPanelLinkStyle(tokens), onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(style: eventPanelPrimaryStyle(tokens), onPressed: () => Navigator.pop(ctx, true), child: const Text('Share screenshot')),
        ],
      ),
    );
    if (allowed != true || !mounted || svc.floorRevision != sample.revision || _sendingDesignSample) return;
    setState(() => _sendingDesignSample = true);
    var sent = false;
    try {
      final bytes = await UserChannelService.prepareUploadBytes(sample.image, 'image/png');
      final urls = await widget.userChannelSvc.requestPromptUploadUrl('design-review.png', 'image/png', 'image', size: bytes.length);
      if (!mounted || svc.floorRevision != sample.revision) return;
      await UserChannelService.uploadBytesToUrl(urls['upload_url']!, bytes, 'image/png');
      sent = await svc.floorCapture(urls['file_url']!, sample.revision);
    } catch (e) {
      debugPrint('Design review upload failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _sendingDesignSample = false;
          if (sent) _designSample = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(sent ? 'Screenshot shared for design review.' : 'The screenshot could not be shared.')));
      }
    }
  }

  // "Fix it": hand the suggested instruction to the edit bar (editable, never
  // auto-sent) with the diagnosed capture attached, so the evolve model sees
  // the same pixels Haiku did. The change still rides evolve → draft →
  // publish like any other edit.
  void _applyDiagnosisFix() {
    final d = _diagnosis;
    if (d == null) return;
    final fix = '${d['fix_prompt'] ?? ''}'.trim();
    if (fix.isEmpty) return;
    setState(() {
      _pendingEditPrefill = fix;
      _pendingEditAttachments = [
        if (_diagnosisImageUrl != null)
          {
            'kind': 'image',
            'url': _diagnosisImageUrl,
            'name': 'problem-capture.png',
          },
      ];
      _diagnosis = null;
      _diagnosisImageUrl = null;
    });
  }

  // EXIT GATE (save confirmation): leaving Edit Mode with staged changes
  // asks Save / Discard / Keep editing. With no changes it exits silently
  // and drops the empty draft marker so the session doesn't linger.
  Future<void> _requestExitEditMode(BuildChannelService svc) async {
    // AI-DOOR-PLAN — LEAVING WITH ADDS STILL BUILDING. They would land in a
    // draft the host just walked away from, so the host decides: wait (the
    // default – stay, they land in a moment), save what is here now and let
    // the rest go live when it finishes, or discard the lot.
    final building = svc.pendingAdds.where((p) => p['status'] != 'failed').toList();
    if (building.isNotEmpty) {
      final choice = await _askAboutBuildingAdds(building);
      if (!mounted || choice == null || choice == 'wait') return;
      final ids = [for (final p in building) '${p['id']}'];
      await svc.exitWithAdds(choice, ids);
      if (!mounted) return;
      if (choice == 'save_now' && svc.draftHasChanges) {
        final status = await svc.publishDraft();
        if (status == 'failed') {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBarCapped(
              const SnackBar(content: Text("Couldn't save – try again.")),
            );
          }
          return;
        }
        if (status == 'publishing') {
          widget.userChannelSvc.markEvolving(widget.buildId, phase: 'publishing');
        }
        if (mounted) await afterDraftPublish(context, svc);
      } else if (svc.draftActive) {
        // Discard – or Save with nothing yet to save: the empty session goes.
        await svc.discardDraft();
      }
      _panelClosed(svc, choice == 'save_now' ? 'save' : 'discard');
      return;
    }

    if (!svc.draftHasChanges) {
      if (svc.draftActive) unawaited(svc.discardDraft());
      _panelClosed(svc, 'nothing');
      return;
    }

    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => EventDialogTheme(
        fallback: (c) => MimiPanelTheme(child: c),
        child: AlertDialog(
          title: const MimiPanelTitle(
            title: 'Save your changes?',
            icon: Icons.save_outlined,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Your changes aren\'t saved – nobody else can see them yet. '
                'Save to make them live for everyone, or discard to throw '
                'them away.',
              ),
              // TIME-SHAPE-PLAN §1: staged fact changes are their own lines
              // here – Save is what changes the event itself.
              if (svc.draftFactLines.isNotEmpty) ...[
                const SizedBox(height: 12),
                DraftFactLines(lines: svc.draftFactLines),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Keep editing'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: context.house.danger,
              ),
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('Discard'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, 'publish'),
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) {
      FunnelClient.instance.track('panel_closed', buildId: widget.buildId, props: {'how': 'keep', 'changed': true, 'first': _panelFirst});
      return; // keep editing
    }

    switch (choice) {
      case 'publish':
        final status = await svc.publishDraft();
        if (status == 'failed') {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBarCapped(
              const SnackBar(content: Text("Couldn't save – try again.")),
            );
          }
          return; // stay in edit mode; the draft is intact
        }
        if (status == 'publishing') {
          // An AST draft ships through the evolve pipeline — show the
          // "publishing…" treatment (the evolve itself already succeeded;
          // this is the ship step) until build_updated lands.
          widget.userChannelSvc.markEvolving(
            widget.buildId,
            phase: 'publishing',
          );
        }
        // The facts' part: move the plan, tell everyone – or why not.
        if (mounted) await afterDraftPublish(context, svc);
        break;
      case 'discard':
        final ok = await svc.discardDraft();
        if (!ok) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBarCapped(
              const SnackBar(content: Text("Couldn't discard – try again.")),
            );
          }
          return; // stay in edit mode rather than silently keep a zombie draft
        }
        break;
    }

    _panelClosed(svc, choice == 'publish' ? 'save' : 'discard', changed: true);
  }

  /// "Mimi is still adding" – the exit prompt when adds are still building.
  /// Returns 'wait' | 'save_now' | 'discard', or null (closed = wait).
  Future<String?> _askAboutBuildingAdds(List<Map<String, dynamic>> building) {
    final names = [
      for (final p in building)
        (p['label']?.toString().trim().isNotEmpty ?? false) ? '${p['label']}' : 'Something new',
    ];
    return showDialog<String>(
      context: context,
      builder: (ctx) => EventDialogTheme(
        fallback: (c) => MimiPanelTheme(child: c),
        child: AlertDialog(
          title: const MimiPanelTitle(
            title: 'Mimi is still adding',
            icon: Icons.hourglass_top_outlined,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // "it" for one add, "they" for several (WALK-LOG journey 7).
              Text(
                names.length == 1
                    ? '${names.first} is still being built. It lands in your edits in a moment.'
                    : '${names.length} additions are still being built: ${addNamesInSentence(names)}. They land in your edits in a moment.',
              ),
              const SizedBox(height: 10),
              Text(
                names.length == 1
                    ? 'Save now and it goes live when it finishes – or wait and look at it first.'
                    : 'Save now and they go live when they finish – or wait and look at them first.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'wait'),
              child: Text(names.length == 1 ? 'Wait for it' : 'Wait for them'),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: context.house.danger),
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('Discard'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save_now'),
              child: const Text('Save now'),
            ),
          ],
        ),
      ),
    );
  }

  // One edit turn: mark the app as updating, send the change with the rolling
  // context, then remember it. On a send failure we clear the spinner so the
  // bar never gets stuck. The reply returns fast ("evolving"); the finished
  // AST arrives later over the channel and hot-swaps the page in place.
  Future<void> _sendEdit(
    BuildChannelService svc,
    String prompt, {
    String? suggestionText,
    String? source,
    String? card,
    String? asAdd,
  }) async {
    // AI-DOOR audit (Sep 29–30 2026): the box never locks while Mimi works –
    // the next ask is sent at once and the server runs it after this one.
    final boxAsk = source == null && card == null;
    if (boxAsk && widget.userChannelSvc.evolvingBuilds.containsKey(widget.buildId)) {
      FunnelClient.instance.track('ask_queued', buildId: widget.buildId, props: {'waiting': _unansweredAsks(svc).length});
    }
    final priorContext = List<String>.from(_recentEdits);
    // CAPTURE DIAGNOSIS handoff: a "Fix it" send carries the diagnosed crop
    // so the evolve model sees the same pixels. Consumed on send (success or
    // not — a retry can re-run the capture tool).
    final attachments = _pendingEditAttachments;
    _pendingEditAttachments = [];
    // NODE-PINNED QUICK EDIT: consumed by this send only — later sends in
    // the same session go through the normal (intake-classified) path. An
    // attachment send is never pinned (the targeted lane is text-only).
    final targetNid = attachments.isEmpty ? _quickEditTargetNid : null;
    _quickEditTargetNid = null;
    _quickEditLabel = null;
    // A block from the catalogue goes straight onto the add queue: nothing
    // to wait for, so no spinner.
    if (asAdd == null) widget.userChannelSvc.markEvolving(widget.buildId);
    try {
      final reply = await svc.evolve(
        prompt,
        attachments: attachments.isEmpty ? null : attachments,
        recentPrompts: priorContext,
        suggestionText: suggestionText,
        // AUDIENCE SCOPE (Phase 2): the surface tab this edit addresses.
        audience: _audienceOverride,
        targetNid: targetNid,
        source: source,
        card: card,
        // AI-DOOR-PLAN: the phase tab the host is standing on. An add lands
        // there and a move reorders within it – the block list's rule.
        phaseTab: _editMode && !_previewMode ? _phaseTab : kDeclaredTab,
        asAdd: asAdd,
      );
      if (mounted && boxAsk) {
        final token = reply?['ask']?.toString();
        setState(() {
          _askToken = token;
          // A new ask puts the last reply away; its own replaces it.
          _askReplyClosed = svc.askReply?['ask']?.toString();
          if (token != null && reply?['status'] == 'evolving') _askPending.add((token: token, prompt: prompt));
          _askLocalSeq = svc.askReplySeq;
          _askLocalReply = reply?['status'] == 'adding'
              ? {
                  'ask': token,
                  'lines': [
                    reply?['started'] == true
                        ? "Adding it – it appears when it's ready."
                        : 'Mimi is busy adding other things – ask again in a moment.',
                  ],
                  'status': reply?['started'] == true ? 'done' : 'failed',
                }
              : null;
        });
      }
      _recentEdits.add(prompt);
      if (_recentEdits.length > 10) {
        _recentEdits.removeRange(0, _recentEdits.length - 10);
      }
    } catch (e) {
      widget.userChannelSvc.clearEvolving(widget.buildId);
      rethrow;
    }
  }

  double _appChromeMaxWidth(Map<String, dynamic>? ast) {
    final screens = ast?['screens'];
    // Default to the shared platform column so app chrome sits on the same
    // alignment as the renderer's _page default and the platform screens.
    if (screens is! Map) return kChromeInnerWidth;
    final initial = ast?['initial_screen']?.toString();
    final screen = initial == null ? null : screens[initial];
    final width = screen is Map ? screen['max_width'] : null;
    // Same snap the renderer applies: baked default-ish widths (~1120) ride
    // the platform column; deliberately narrow/wider declarations win.
    return (width is num
            ? astSnapContentWidth(width.toDouble())
            : kChromeInnerWidth)
        .clamp(720.0, 1600.0)
        .toDouble();
  }

  // Profile settings – THE ONE You screen every door opens (you_screen.dart,
  // owner Sep 27 2026). A pushed route keeps the event mounted underneath, so
  // back restores the exact screen, scroll position and edit state the owner
  // left behind (which is why this was a modal before).
  void _openProfileSettings(BuildContext context) {
    openYouScreen(context, widget.userChannelSvc);
  }

  // START NEXT ROUND (events pivot): confirm, then let the server archive the
  // declared per-round state and reset it to seeds. The fresh state arrives
  // on the normal state push — nothing optimistic here.
  Future<void> _confirmEpochRollover(BuildChannelService svc) async {
    final ok = await confirmNextRound(context, svc);
    if (!ok || !mounted) return;

    final err = await svc.epochRollover();
    if (!mounted) return;
    // GAP-PLAN B2: the rollover suggests the "next round" blast — one tap
    // on the snackbar opens the composer prefilled; nothing sends itself.
    final suggested = err == null ? svc.lastSuggestedBlast : null;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(
        content: Text(
          err == null
              ? nextRoundDoneLine(svc)
              : (err == 'no_epochs'
                  ? 'This event has no per-round state to reset.'
                  : err),
        ),
        action: suggested == null
            ? null
            : SnackBarAction(
                // "Blast", the host's word for it (owner, Sep 29 2026).
                label: 'Blast',
                onPressed: () => showAlertsComposeDialog(
                  context,
                  svc,
                  initialMessage: suggested,
                  suggested: true,
                  door: 'next_round',
                ),
              ),
      ),
    );
  }

  // =====================================================================
  // AUDIENCE SURFACE TABS (Phase 2 — SPEC_audience_tiers.md) — DORMANT
  // (Phase 6r): the Private/Internal/External editor strip is no longer
  // rendered anywhere; kept (with fork/relink handlers below) so the
  // surface machinery can be rewired later. Do not delete.
  // =====================================================================


  // Surface the latest "what changed" bubbles once, then auto-dismiss. Driven off
  // the channel's monotonic changesSeq so a rebuild never re-shows the same set.
  // ignore: unused_element
  void _maybeShowChanges(BuildChannelService svc) {
    if (svc.changesSeq == _shownChangesSeq) return;
    _shownChangesSeq = svc.changesSeq;
    final ch = svc.lastChanges;
    if (ch == null || !mounted) return;
    setState(() => _activeChanges = ch);
    _changesDismissTimer?.cancel();
    _changesDismissTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _activeChanges = null);
    });
  }

  // Readable edit history: every version with its plain-language change summary,
  // newest first, and a one-tap jump back (reuses select_version).
  void _showHistory(BuildContext context, BuildChannelService svc) {
    showAdaptiveSheet<void>(
      context: context,
      showDragHandle: true,
      maxWidth: 460,
      builder: (ctx) => _HistorySheet(
        svc: svc,
        onJump: (index) {
          svc.selectVersion(index);
          Navigator.pop(ctx);
        },
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    // UX-AUDIT-4 M6: the event is read by a screen reader on the web too
    // (services/accessibility.dart says why it is on here and not everywhere).
    EventAccessibility.ensureOn();
    // Device-local recency stamp behind the launcher tiles' "opened … ago"
    // caption. Fire-and-forget; every entry point funnels through here.
    AppOpenTracker.record(widget.buildId);
    widget.userChannelSvc.addListener(_syncEvolveSnackBar);
    _letInSub = widget.userChannelSvc.joinedBuilds.listen((id) {
      if (id == widget.buildId && mounted && _channel?.deniedViewer != null) _retryJoin();
    });
    widget.userChannelSvc.addListener(_maybeRefreshOwnerFill);
    widget.userChannelSvc.addListener(_maybeRefreshAfterEvolve);
    _initialize();
  }

  // OWNER-FILL LIVE REFRESH: the rendered surface binds $profile.owner.<handle>
  // from the build channel's join-time snapshot (svc.ownerSocials). When the
  // OWNER edits their handles in settings (a user-channel updateProfile), that
  // snapshot goes stale. We overlay the live user-channel profile in the merged
  // state (see the $profile assembly) and rebuild here — but only when the
  // owner's handle set actually changed, so unrelated user-channel notifications
  // (invites, badges, …) don't churn the whole renderer.
  String _ownerFillSig = '';

  String _computeOwnerFillSig() {
    final p = widget.userChannelSvc.myProfile;
    if (p == null) return '';
    return '${p.socials}|${p.payments}';
  }

  void _maybeRefreshOwnerFill() {
    final sig = _computeOwnerFillSig();
    if (sig != _ownerFillSig) {
      _ownerFillSig = sig;
      if (mounted) setState(() {});
    }
  }

  // COMPLETION BACKSTOP: when a generation/evolve for THIS build finishes
  // (the user-channel evolving marker for it clears), force the tab-switch-
  // equivalent full re-pull. The push-based hot swap (build_updated) is the
  // fast path and usually lands first; this guarantees the visible tree can
  // never stay on a stale CTA/spinner if any widget-layer gate missed it.
  bool _wasEvolvingHere = false;

  void _maybeRefreshAfterEvolve() {
    final evolving = widget.userChannelSvc.evolvingBuilds.containsKey(
      widget.buildId,
    );
    if (_wasEvolvingHere && !evolving && mounted) {
      _channel?.refreshFullState();
      setState(() {});
    }
    _wasEvolvingHere = evolving;
  }

  @override
  void didUpdateWidget(covariant MiniappScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userChannelSvc != widget.userChannelSvc ||
        oldWidget.buildId != widget.buildId) {
      oldWidget.userChannelSvc.removeListener(_syncEvolveSnackBar);
      oldWidget.userChannelSvc.removeListener(_maybeRefreshOwnerFill);
      oldWidget.userChannelSvc.removeListener(_maybeRefreshAfterEvolve);
      widget.userChannelSvc.addListener(_syncEvolveSnackBar);
      widget.userChannelSvc.addListener(_maybeRefreshOwnerFill);
      widget.userChannelSvc.addListener(_maybeRefreshAfterEvolve);
      _dismissEvolveSnackBar();
      _syncEvolveSnackBar();
    }
  }

  // The pipeline phase the visible snackbar was built for — when the phase
  // advances under it (generating → publishing), the copy is stale: replace
  // the snackbar instead of letting it lie for the rest of its life.
  String? _evolveSnackPhase;

  void _syncEvolveSnackBar() {
    if (!mounted) return;

    final isEvolving = widget.userChannelSvc.evolvingBuilds.containsKey(
      widget.buildId,
    );
    if (!isEvolving) {
      _dismissEvolveSnackBar();
      return;
    }

    final phase = widget.userChannelSvc.evolvePhaseFor(widget.buildId);
    if (_evolveSnack != null && phase != _evolveSnackPhase) {
      // Phase transition while shown — swap the copy.
      _dismissEvolveSnackBar();
    }

    if (_evolveSnack != null || _evolveSnackScheduled) return;
    _evolveSnackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _evolveSnackScheduled = false;
      if (!mounted ||
          _evolveSnack != null ||
          !widget.userChannelSvc.evolvingBuilds.containsKey(widget.buildId)) {
        return;
      }

      // PHASE-HONEST COPY (Phase 6r3): "publishing" means the owner already
      // saw the result and we're shipping it — never re-dress that as
      // generation (the "updating snackbar after success" bug).
      final showPhase = widget.userChannelSvc.evolvePhaseFor(widget.buildId);
      final message = showPhase == 'publishing'
          ? 'Saving your changes'
          : 'Improving your event';
      _evolveSnackPhase = showPhase;

      // mimiVoice (uncapped, own controller): Mimi narrating her own work is
      // exactly the assistant-voice contract — but this must outlive the 5s
      // cap, so it wraps directly instead of going through capped.
      //
      // LIFETIME = the evolving marker's lifetime: dismissal is driven by the
      // marker clearing (evolution_complete / build_updated / the service's
      // 4-minute stall auto-expiry). The duration below is only the outer
      // bound behind all of those — never the thing that dismisses a healthy
      // run, and never left counting after the work already finished.
      final controller = ScaffoldMessenger.of(context).showSnackBar(
        mimiVoice(
          SnackBar(
            content: _EvolveSnackContent(
              start: widget.userChannelSvc.evolvingBuilds[widget.buildId],
              message: message,
            ),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(minutes: 5),
          ),
          // Mimi, at work on the change the host asked for.
          mimi: MimiPose.working,
        ),
      );
      _evolveSnack = controller;
      controller.closed.whenComplete(() {
        if (_evolveSnack == controller) _evolveSnack = null;
      });
    });
  }

  void _dismissEvolveSnackBar() {
    _evolveSnackScheduled = false;
    final controller = _evolveSnack;
    _evolveSnack = null;
    controller?.close();
  }

  /// TEAMS-PLAN §1: the door for a signed-in person. An address that is
  /// already the account's own sign-in address is confirmed the way Profile
  /// settings confirms it; any other goes on as an added address.
  Widget _domainDoor(String domain) {
    final auth = context.read<AuthState>();
    String? attempt;
    var ownAddress = false;
    final profile = widget.userChannelSvc.myProfile;
    return DomainDoorScreen(
      domain: domain,
      askName: false,
      eventTitle: widget.titleHint,
      initialEmail: (profile != null && _atDomain(profile.email, domain)) ? profile.email : null,
      sendCode: (_, email) async {
        ownAddress = profile != null && profile.email.toLowerCase() == email.toLowerCase();
        if (ownAddress) {
          await auth.sendMagicLink(email);
        } else {
          attempt = await auth.startAddEmail(email);
        }
        FunnelClient.instance.track('door_code_sent', buildId: widget.buildId, props: {'subject': 'account', 'own': ownAddress});
        return email;
      },
      verify: (_, code) async {
        if (ownAddress) {
          await auth.confirmEmailWithCode(code);
        } else {
          await auth.confirmAddEmail(attempt ?? '', code);
        }
        FunnelClient.instance.track('door_account_confirmed', buildId: widget.buildId, props: {'own': ownAddress});
        await widget.userChannelSvc.getMyProfile();
        if (!mounted) return;
        _retryJoin();
      },
      otherWayLabel: 'Ask to join',
      otherWayDone: 'Request sent',
      onOtherWay: () async {
        try {
          await _requestJoin();
        } catch (_) {
          // Best-effort — the button still settles.
        }
      },
    );
  }

  /// Ask the hosts to let this account in. A NEW ACCOUNT WITH NO NAME is
  /// asked it first (walk, Journey 67): the request reached the host as
  /// "Mimi user asked to join", the same ask an RSVP makes before it puts
  /// the name on a guest list.
  Future<void> _requestJoin() async {
    final me = widget.userChannelSvc;
    if (me.myProfile?.hasDisplayName == false && mounted) {
      await askAccountName(context, (name) => me.updateProfile({'signature_name': name}));
    }
    await me.requestJoin(widget.buildId);
  }

  bool _atDomain(String email, String domain) {
    final at = email.trim().toLowerCase().split('@');
    return at.length == 2 && (at[1] == domain || at[1].endsWith('.$domain'));
  }

  /// Open the event again after the door let this person in.
  void _retryJoin() {
    setState(() {
      _error = null;
      _channel = null;
      _initializing = true;
    });
    _initialize();
  }

  /// Try again after a join nobody chose to fail – the button, and the quiet
  /// retry behind it. The can't-connect screen stays up while it runs.
  void _retryAfterFailure() {
    if (_joinRetrying) return;
    FunnelClient.instance.track('event_join_retry', buildId: widget.buildId, props: {'attempt': _joinAttempt});
    final failed = _channel;
    setState(() {
      _joinRetrying = true;
      _channel = null;
    });
    if (failed != null && failed != widget.channelForTest) failed.dispose();
    _initialize();
  }

  Future<void> _initialize() async {
    final injected = widget.channelForTest;
    final svc = injected ??
        BuildChannelService(
          socketClient: widget.socketClient,
          buildId: widget.buildId,
          callerId: context.read<AuthState>().current?.userId,
          inviteCode: widget.inviteCode,
          shareToken: widget.shareToken,
        );
    try {
      if (injected == null) {
        await svc.join();
        // UX-AUDIT-12 M5: the opening screen (the event's own artwork) stays
        // up a moment longer while the page's fonts land, so they swap in
        // behind it rather than re-wrapping the page. Capped: a slow network
        // gets the page in its stand-in face, as before.
        await svc.fontsSettled();
      }
      if (!mounted) return;
      setState(() {
        _channel = svc;
        _initializing = false;
        _error = null;
        _joinRetrying = false;
        _joinAttempt = 0;
      });

      // PER-SURFACE STATE (Phase 2): report the tab we land on so the server
      // starts routing this surface's state from the first interaction.
      svc.setActiveSurface('internal');

      // First-build hint also applies when the user's first build finished
      // while the app was closed and they open it manually from the grid
      // (isNewBuild is false there, but it's still their first-ever build).
      final firstBuildPending =
          !(widget.userChannelSvc.myProfile?.seenFirstBuildHint ?? true);

      if (widget.isNewBuild) {
        _triggerOnboarding();
      } else if (firstBuildPending && svc.role == 'owner' && widget.openGap != 'invite') {
        _triggerOnboarding();
      } else if (svc.inviteNotice != null ||
          (svc.needsOnboarding && svc.identityMatters)) {
        // Long-tail onboarding: an account-less visitor on an identity-bearing app
        // (name-bearing UI) names themselves and becomes a
        // first-class member. Always dismissible — "Just looking" browses
        // read-only; the dialog also offers cross-device rejoin via claim code.
        //
        // UX-AUDIT-3 H1: an invitation link says whose it is FIRST ("You're
        // invited as Ana · Not Ana?", or "I'm Ana / I'm someone else" when
        // another device holds it). Somebody who becomes the invitee already
        // has a name, so the name prompt only follows for everyone else.
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          final isInvitee = await showInviteNotice(context, svc, tokens: _lastTokens);
          if (isInvitee || !svc.needsOnboarding || !svc.identityMatters) return;
          if (mounted) {
            OnboardingDialog.show(
              context,
              svc,
              title: svc.appTitle != null
                  ? 'Join ${svc.appTitle}'
                  : "What's your name?",
              subtitle: 'Add your name so the host knows who you are.',
            );
          }
        });
      }

      // UX-AUDIT-4 M2: the address this guest gave bounced – said at the top
      // of their event, with the fix one tap away (nothing for accounts: the
      // server sends it for a guest's own record only).
      if (svc.contactBounced != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showBounceNotice(context, svc);
        });
      }

      // UX-AUDIT-5 M5: the owner offered this co-host the event. The push
      // opens the event, so the question is asked here, once per open.
      if (svc.hostOffer?['for_you'] == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showHostOfferAnswer(context, svc);
        });
      }
      // The event changed hands under this viewer and the channel reopened
      // with the new role: say what they are now.
      svc.hostChanged.addListener(() {
        final role = svc.hostChanged.value;
        if (!mounted || role == null) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(
          SnackBar(
            content: Text(role == 'owner' ? "It's yours now – you're the host." : "You handed it on – you're a co-host now."),
          ),
        );
      });

      final revisionToSample = svc.floorRevision;
      if (revisionToSample != null) {
        Future.delayed(const Duration(milliseconds: 2500), () {
          if (mounted) _sampleDesign(svc, revisionToSample);
        });
      } else if (widget.isNewBuild && _viewerIsOwner && svc.floorSample) {
        Future.delayed(const Duration(milliseconds: 2500), () {
          if (mounted) _captureFloorSample(svc);
        });
      }

      // GAP-PLAN B2: a suggested blast opens the composer prefilled.
      final blastPrefill = widget.openBlastComposerWith;
      if (blastPrefill != null && (_viewerIsOwner || svc.isHost)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            showAlertsComposeDialog(
              context,
              svc,
              initialMessage: blastPrefill,
              initialAudience: widget.openBlastAudience,
              suggested: true,
              door: 'reminder',
            );
          }
        });
      }

      // HOST-PLAN §3c: the day-before brief opens the DESK for a host, with the
      // question asked (RUN-IT-PLAN §1) – the brief's rows are the answer.
      final ask = widget.openAssistantWith;
      if (ask != null && ask.trim().isNotEmpty && (_viewerIsOwner || svc.isHost)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openHostDesk(context, svc, initialQuestion: ask);
        });
      }

      // ASSISTANT-BLUEPRINT: a notification about the desk opens it on the
      // tab it is about; one about ONE decision opens that decision over the
      // event (owner ruling: no buttons on the notification – the tap is the
      // door, and the door goes straight to the thing).
      final deskTab = widget.openDesk;
      final decision = widget.openDecision;
      if ((_viewerIsOwner || svc.isHost) && (deskTab != null || decision != null)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final concern = decision?['concern'];
          if (concern != null && concern.isNotEmpty && _sideColumnOn(context, svc)) {
            // THE DESK STANDS BESIDE A WIDE EVENT (Sep 29 2026): a popup over
            // it repeated the row the column already shows, with an "Open the
            // desk" for a desk already open. The tap turns the column to the
            // desk, on that row. How it went is Done's.
            if (_peopleInColumn) setState(() => _peopleInColumn = false);
            _setHostColumn(true, 'decision', svc);
            svc.deskFocus.value = '${concern.startsWith('closing') ? 'done' : 'needs'}#$concern';
            FunnelClient.instance.track('decision_opened', buildId: svc.buildId, props: {'kind': 'concern', 'frame': 'column'});
          } else if (decision != null) {
            showMimiDecision(
              context,
              svc,
              intent: decision['intent'],
              concern: decision['concern'],
              tokens: _lastTokens,
              onOpenDesk: () {
                if (mounted) _showDeskOn(context, svc, 'needs');
              },
            );
          } else if (deskTab != null) {
            _showDeskOn(context, svc, deskTab);
          }
        });
      }

      // A message's push lands on the message: Messages, on the conversation
      // it came from (the dialog itself falls back to Everyone when a
      // co-hosts room has closed since).
      final messagesTab = widget.openMessagesTab;
      if (messagesTab != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openPeople(context, svc, tab: messagesTab, door: 'notification');
        });
      }

      // The home card's gap lands where it is filled.
      final gap = widget.openGap;
      if (gap != null && (_viewerIsOwner || svc.isHost)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (gap == 'invite') {
            showEventPanel<void>(context: context, tokens: _lastTokens, builder: (_) => _invitePage(svc));
          } else if (gap == 'share') {
            _openPeople(context, svc, section: PeopleSection.guests, door: 'home_gap');
          } else if (_viewerEdits) {
            _openEditMode(door: 'home_gap', at: PanelPage.details);
          }
        });
      }

      // RUN IT: the badge on the host bar.
      if (_viewerIsOwner || svc.isHost) _refreshDesk(svc, fresh: false);

      // WALK 2026-10-09 F01: the guestbook words written before signing in.
      _replayGuestbookDraft(svc);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _error = e.toString();
        if (_joinRetrying) _joinAttempt++;
        _joinRetrying = false;
        // A tier-table denial never sets _channel (join threw) — keep the
        // failed service so the error view can tell an uninvited authed
        // user (request-to-join landing) from a real failure.
        _channel ??= svc;
      });
    }
  }

  /// WALK 2026-10-09 F01 – a guest wrote in the guestbook, tapped Sign, and
  /// was sent to make an account; this is the event they came back to. The
  /// tap was the decision, so the words are signed now, as them. One try per
  /// open: words that could not go up are kept for the next (half an hour,
  /// [GuestbookDraft.ttl]), never dropped.
  ///
  /// A review rides the same way (walk Oct 10 2026, F20).
  Future<void> _replayGuestbookDraft(BuildChannelService svc) async {
    final draft = await GuestbookDraft.take(widget.buildId);
    if (draft == null || !mounted) return;
    final ok = draft.isReview
        ? await svc.reviewSubmit(draft.collection, draft.stars, draft.text) == null
        : await svc.guestbookSign(draft.collection, draft.text);
    FunnelClient.instance.track('guestbook_draft_replayed', buildId: widget.buildId, props: {
      'ok': ok,
      'kind': draft.isReview ? 'review' : 'guestbook',
    });
    if (!ok) {
      await GuestbookDraft.save(buildId: widget.buildId, collection: draft.collection, text: draft.text, stars: draft.stars);
    }
    if (!mounted) return;
    final String line;
    if (draft.isReview) {
      line = ok
          ? 'Your review is up – thank you.'
          : "Couldn't post your review yet – it's kept, and goes up next time you open the event.";
    } else {
      line = ok
          ? 'Signed the guestbook – your words are up.'
          : "Couldn't sign the guestbook yet – your words are kept, and go up next time you open the event.";
    }
    ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(line)));
  }

  /// Once per page: [_leaveRemoved] runs from a post-frame callback on every
  /// rebuild while the removed line is showing.
  bool _leftRemoved = false;

  /// A host took this viewer off the event (the server's "removed" push; the
  /// channel is already closed). Close anything opened over the page, then
  /// the page, and say the calm line where they land.
  void _leaveRemoved(BuildChannelService svc) {
    if (_leftRemoved || !mounted) return;
    _leftRemoved = true;
    final nav = Navigator.of(context);
    final route = ModalRoute.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final line = svc.removedMessage ?? EventRemovedScreen.fallback;
    if (route != null && route.isActive) nav.popUntil((r) => r == route);
    if (nav.canPop()) {
      nav.pop();
      messenger?.showSnackBarCapped(SnackBar(content: Text(line)));
    }
  }

  void _triggerOnboarding() {
    final profile = widget.userChannelSvc.myProfile;
    final isFirstBuildEver = profile != null && !profile.seenFirstBuildHint;

    if (isFirstBuildEver) {
      // UX-AUDIT H2/M10: THE FIRST-EVENT SHEET IS RETIRED. It opened on a
      // host's very first event with "Your event is live. Evolve to edit or
      // set up custom notifications.", an AI example of "add a dark mode
      // toggle" and a pitch for custom alerts — software words, in front of
      // the page, before the host had seen it. Make it yours is the first
      // step now, and its first Save leads straight to sharing it. The flag
      // is still set, so nothing that reads it changes.
      widget.userChannelSvc.markFirstBuildHintSeen();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _viewerIsOwner) _openEditMode(door: 'first_open', first: true);
      });
    } else {
      // The moment a build lands: MAKE IT YOURS opens by itself
      // (ONE-PANEL-PLAN §1) – what Mimi read on its first screen, the look,
      // the ideas and the fixes one tap away – as a bar on a device.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _viewerIsOwner) _openEditMode(door: 'first_open', first: true);
      });
    }
  }

  // =====================================================================
  // ACTION DISPATCH
  // =====================================================================

  // BRAND (owner, Sep 22 2026): the owner's own logo, LIVE from their
  // profile – the same reason socials and payments are merged over the join
  // snapshot here: a logo added from the event's "Add your logo" tile has to
  // show without reopening the event.
  Map<String, dynamic> _ownerBrandFill() {
    final p = widget.userChannelSvc.myProfile;
    if (p == null) return const {};
    return {'logo': p.brandLogo, 'logo_dark': p.brandLogoDark};
  }

  // The renderer's merged state shape ($state/$local/$context/$members/$profile).
  // Extracted so overlay sheets render against the EXACT same state as the main
  // body — one source of truth, no drift.
  Map<String, dynamic> _buildMergedState(
    BuildChannelService svc,
    Object? userId,
    Map<String, dynamic> ownerFill,
  ) {
    return <String, dynamic>{
      // NO bare-root spread of shared state: StateResolver only ever
      // dereferences $-rooted paths and bare keys deliberately resolve to null.
      r'$state': {...svc.state, ...svc.derived},
      r'$local': svc.localState,
      r'$members': svc.memberFacetDirectory,
      // HOST-PLAN §1: the RSVP fact for the Rsvp component ($rsvp).
      r'$rsvp': svc.rsvp ?? const <String, dynamic>{},
      // UX-AUDIT-5 H2: a Going tapped on the home screen or an invitation
      // that this event's Going step has to finish – the RSVP card opens on
      // it picked, never sent, exactly as it does for an email's button.
      r'$email_answer': StepAnswer.pendingFor(widget.buildId),
      // PHOTO APPROVAL: which pictures are still waiting for a host. Mounted
      // like $rsvp rather than added to the $context vocabulary, because it is
      // a per-viewer platform fact and not something a page ever binds. ALWAYS
      // EMPTY except for a host — the server answers for nobody else — which
      // is why the renderer needs no role check of its own.
      // `hidden` (kept hidden or taken back) and `approved` (let through on a
      // gated event) are the same answer from the same host-only read.
      r'$media': {
        'pending': svc.pendingMediaRefs.toList(),
        'hidden': svc.hiddenMediaRefs.toList(),
        'approved': svc.approvedMediaRefs.toList(),
      },
      // FACTS-HANDOFF §1: the platform's own leave-behind home. Mounted like
      // \$rsvp and for the same reason — a per-viewer platform fact the page
      // never binds, carrying its own rows because they are not page state.
      r'$memories': svc.memories,
      // CROSS-EVENT AVAILABILITY: what this viewer already has on, so the
      // grid and the poll can grey a day and say why. Per viewer, mounted
      // like $rsvp — it is a note in one person's margin and never enters the
      // marks everybody shares.
      r'$commitments': svc.commitments,
      r'$context': svc.contextMap(fallbackCallerId: userId, ownerFill: ownerFill),
      r'$profile': {'owner': ownerFill},
    };
  }

  // Present a present:"sheet" screen as an adaptive overlay OVER the current
  // surface — a right-side panel on wide, a bottom sheet on mobile — so a
  // focused create/edit/detail task keeps its parent in place and returns to it
  // on close. Wired to the service via svc.onPresentSheet.
  Future<void> _presentScreenSheet(
    BuildChannelService svc,
    String screen,
    Map<String, dynamic> params,
  ) async {
    // Leaf-task semantics: replace any open transient sheet rather than stack.
    if (_transientSheetOpen) _dismissTransientSheets();

    // Close any open Modal FIRST. A sheet screen is a screen, and a screen
    // stacked on a dialog is a dead end: the sheet is presented from THIS
    // (host) context, which lives outside the modal's hoisted OverlayEntry, so
    // it would paint behind the modal card and read as "the button did
    // nothing" -- the same class of bug as a date picker opening behind a
    // modal, but one no nested Navigator can reach, because the call site was
    // never inside the modal to begin with.
    //
    // Safe to close: renderer-owned modal state is just the 'modal_open#<id>'
    // ephemeral flag, while anything the user typed lives in $local on the
    // service. Drafts survive; reopening the modal shows them again. A modal
    // driven by an explicit "is_open" binding is deliberately left alone --
    // that one is the AST's to control, not ours to override.
    _screenEphemeral.clearPrefix('modal_open#');

    if (!mounted) return;
    _transientSheetOpen = true;
    await showAdaptiveSheet<void>(
      context: context,
      wideMode: AdaptiveWideMode.sidePanel,
      // A focused task panel — narrower than the full browse column on purpose
      // (focus, not a second full screen). Forms self-cap near the reading
      // measure, so this comfortably holds them without stretching.
      sidePanelWidth: 560,
      sheetHeightFactor: 0.94,
      showDragHandle: true,
      builder: (ctx) => _sheetScreenBody(svc, screen, params),
    );
    _transientSheetOpen = false;
  }

  // Pop any open overlay sheet. Called when an in-place navigation happens
  // underneath it (e.g. a form submit's "then":"<parent>") so the sheet closes
  // and the parent lands on the navigated screen.
  void _dismissTransientSheets() {
    if (_transientSheetOpen && mounted) {
      Navigator.of(context).pop();
      _transientSheetOpen = false;
    }
  }

  // The body of an overlay sheet: the target screen rendered by a nested
  // AstRenderer bound to the SAME service/state, with screenOverride so it shows
  // its target while the parent behind keeps its own __screen__. Rebuilds on
  // every service change so it stays live. Runtime callbacks only (no owner
  // edit-mode chrome — focused tasks are end-user surfaces).
  Widget _sheetScreenBody(
    BuildChannelService svc,
    String screen,
    Map<String, dynamic> params,
  ) {
    final tokens = _lastTokens;
    if (tokens == null) return const SizedBox.shrink();
    final userId = context.read<AuthState>().current?.userId;
    return ListenableBuilder(
      listenable: svc,
      builder: (ctx, _) {
        final ownerFill = svc.isOwner
            ? <String, dynamic>{
                ...svc.ownerSocials,
                ...?widget.userChannelSvc.myProfile?.socials,
                ...?widget.userChannelSvc.myProfile?.payments,
                ..._ownerBrandFill(),
              }
            : svc.ownerSocials;
        final base = _buildMergedState(svc, userId, ownerFill);
        // Overlay the sheet's OWN screen params without touching the parent's.
        final localWithParams = <String, dynamic>{
          ...(base[r'$local'] as Map? ?? const {}),
          '__screen_params__': params,
        };
        final sheetState = <String, dynamic>{
          ...base,
          r'$local': localWithParams,
        };
        // The sheet panel gives the body a BOUNDED height (Expanded in the
        // side panel / a height-factored bottom sheet), so a tall screen must
        // scroll — mirror the main body's SingleChildScrollView. Without this
        // a form taller than the panel throws a RenderFlex overflow.
        //
        // HORIZONTAL GUTTER: the Page render path only insets bare content on
        // wide viewports by CENTERING it under a ~1120px cap (isWide keys off
        // the window width, so it reads "wide" even inside this narrow side
        // panel). The panel is far narrower than that cap, so centering leaves
        // no gutter and content runs to the panel edges. Add the same `relaxed`
        // gutter the renderer's phone path uses, so a sheet-hosted screen lines
        // up on the same inset as the rest of the app instead of bleeding out.
        //
        // CONTENT WIDTH: tell the renderer the width it ACTUALLY has (measured,
        // not the 560 constant, so the mobile bottom-sheet case is honest too).
        // An overlay is a focused task surface: always one column.
        final gutter = tokens.space('relaxed');
        return LayoutBuilder(
          builder: (lctx, constraints) {
            final inner = constraints.maxWidth - gutter * 2;
            // Unbounded (or absurdly narrow) constraints: pass null and let the
            // renderer fall back to its own default rather than pin a bad cap.
            final panelWidth =
                (constraints.maxWidth.isFinite && inner > 0) ? inner : null;
            return SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: AstRenderer(
                ast: svc.ast,
                state: sheetState,
                tokens: tokens,
                onRenderProblem: (p) => reportRenderProblem(widget.buildId, p, svc.isOwner ? 'owner' : 'member'),
                pageMaxWidthOverride: panelWidth,
                screenOverride: screen,
                audience: _audienceOverride,
                onAction: (a, p) => _onAction(svc, a, p),
                onPickFile: _pickAndUploadFile,
                onPickPicture: _viewerEdits ? () => _pickPictureForPage(svc) : null,
                onUploadAudio: (bytes, mime, ext) =>
                    _uploadAudio(svc, bytes, mime, ext),
                onUploadVideo: _pickAndUploadVideo,
                onImportCsv: (collection, url, mode) =>
                    svc.ingestCsv(collection, url, mode),
                onListMembers: () => svc.listMembers(),
                onPlaceSearch: (q) => svc.searchPlaces(q),
              ),
            );
          },
        );
      },
    );
  }

  /// HOST-PLAN §3b: run a manager action the assistant proposed. Nothing
  /// here is new authority — every branch calls a host-gated channel event
  /// the hub already exposes; a blast still goes through the composer.
  Future<void> _runManagerAction(
    BuildContext context,
    BuildChannelService svc,
    Map<String, dynamic> action,
  ) async {
    final kind = (action['kind'] ?? '').toString();
    final messenger = ScaffoldMessenger.of(context);

    // (blast / remind / chat went with the floating assistant card: the desk
    // runs those kinds itself – CLEANUP-PLAN §9 row 3.)
    switch (kind) {
      case 'close_rsvp':
      case 'open_rsvp':
        final err = kind == 'close_rsvp' ? await svc.rsvpClose() : await svc.rsvpOpen();
        messenger.showSnackBarCapped(
          SnackBar(content: Text(err ?? (kind == 'close_rsvp' ? 'RSVPs are closed.' : 'RSVPs are open again.'))),
        );
        return;

      case 'lock_date':
        final date = action['date']?.toString() ?? '';
        if (date.isEmpty) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Lock in this date?'),
            content: Text('The event becomes a dated event on $date – countdowns and reminders start from it.'),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Lock it in')),
            ],
          ),
        );
        if (ok != true) return;
        final err = await svc.datePollLock(date);
        messenger.showSnackBarCapped(SnackBar(content: Text(err ?? lockedInLine(date))));
        return;

      // MANAGER-PLAN §2: the assistant's proposals run through the same
      // closed verbs the desk uses (server-gated to hosts). Each is a tap
      // — the assistant never sends or changes anything itself.
      case 'details':
        final fields = action['fields'] is Map ? Map<String, dynamic>.from(action['fields']) : <String, dynamic>{};
        if (fields.isEmpty) return;
        final details = <String, dynamic>{
          for (final e in fields.entries)
            if (e.key != 'place' && e.key != 'address' && e.key != 'cost') e.key: e.value,
          if (fields.containsKey('place') || fields.containsKey('address'))
            'location': {
              if (fields['place'] != null) 'name': fields['place'],
              if (fields['address'] != null) 'address': fields['address'],
            },
          // The currency is the server's to stamp, from the host's own locale.
          if (fields.containsKey('cost')) 'cost_per_person': '${fields['cost']}'.replaceAll(RegExp(r'[^0-9.]'), ''),
        };
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Update the details?'),
            content: Text(fields.entries.map((e) => '${e.key.replaceAll('_', ' ')}: ${e.value}').join('\n')),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Update')),
            ],
          ),
        );
        if (ok != true) return;
        try {
          final summary = await svc.managerAct('set_event_details', {'details': details});
          messenger.showSnackBarCapped(SnackBar(content: Text(summary)));
        } catch (e) {
          messenger.showSnackBarCapped(SnackBar(content: Text('$e'), backgroundColor: Colors.red));
        }
        return;

      case 'when':
        final date = action['date']?.toString() ?? '';
        if (date.isEmpty) return;
        final recurring = svc.build?['lifecycle'] == 'recurring';
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(recurring ? 'Set the next one for $date?' : 'Move it to $date?'),
            content: const Text('Reminders, the calendar file and the countdown all follow this.'),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Set it')),
            ],
          ),
        );
        if (ok != true) return;
        // ONE-PANEL-PLAN §4: a card's change to the day waits for Save.
        final err = recurring ? await svc.setWhen(nextDate: date, stage: true) : await svc.setWhen(date: date, stage: true);
        messenger.showSnackBarCapped(SnackBar(
          content: Text(err ??
              (svc.lastSaveStaged
                  ? 'Waiting in your edits – guests see it once you save.'
                  : 'Set – everyone\'s reminders follow it.')),
          backgroundColor: err == null ? null : Colors.red,
        ));
        return;

      case 'admit_next':
        try {
          final summary = await svc.managerAct('admit_next', const {});
          messenger.showSnackBarCapped(SnackBar(content: Text(summary)));
        } catch (e) {
          messenger.showSnackBarCapped(SnackBar(content: Text('$e'), backgroundColor: Colors.red));
        }
        return;

      case 'next_round':
        final ok = await confirmNextRound(context, svc);
        if (!ok) return;
        final err = await svc.epochRollover();
        if (err == null && svc.lastSuggestedBlast != null && mounted) {
          messenger.showSnackBarCapped(
            SnackBar(
              content: Text(nextRoundDoneLine(svc)),
              action: SnackBarAction(
                label: 'Blast',
                onPressed: () => showAlertsComposeDialog(context, svc, initialMessage: svc.lastSuggestedBlast, suggested: true, door: 'next_round'),
              ),
            ),
          );
        } else {
          messenger.showSnackBarCapped(SnackBar(content: Text(err == 'no_epochs' ? 'This event has no per-round state to reset.' : (err ?? nextRoundDoneLine(svc)))));
        }
        return;
    }
  }

  bool _guestWrite(BuildChannelService svc, String actionId) => editingRefuses(svc.ast?['actions'], actionId);

  Future<void> _onAction(
    BuildChannelService svc,
    String actionId,
    dynamic payload,
  ) async {
    // COMPONENT-CONTRACT-PLAN §4: a past round is read-only. Looking closer
    // (a photo full screen, a person's card, saving) is fine; nothing that
    // writes reaches the live event from here.
    if (_roundDate != null && !const {'__memory_open__', '__person_card__', '__memory_save_all__'}.contains(actionId)) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(
        const SnackBar(content: Text('This is a past round – open the event as it is now to join in.')),
      );
      return;
    }
    // Platform back. The renderer emits this when a PageHeader's back control
    // has no authored action_id — the app didn't declare a way out, so the
    // platform provides one by unwinding the screen trail. Falls through to the
    // host's own back only if there is nothing left to unwind.
    if (actionId == '__back__') {
      if (!svc.popScreen() && mounted) {
        final route = ModalRoute.of(context);
        if (route?.canPop == true) Navigator.of(context).maybePop();
      }
      return;
    }

    if (actionId == '__input_update__' && payload is Map) {
      final bind = payload['bind']?.toString();
      final value = payload['value'];
      if (bind != null && bind.isNotEmpty) {
        await svc.updateInput(bind, value);
      }
      return;
    }

    // UX-AUDIT-5 H2: the RSVP card reporting on the Going it was opened on
    // (see StepAnswer). The answer itself goes as an ordinary __rsvp_set__.
    if (actionId == '__email_answer__' && payload is Map) {
      final event = '${payload['event'] ?? ''}';
      if (event != 'shown') {
        if (StepAnswer.pendingFor(widget.buildId) != null) {
          FunnelClient.instance.track('rsvp_step_finished', props: {
            'build_id': widget.buildId,
            'outcome': event == 'sent' ? 'sent' : 'put_away',
            'answer': '${payload['answer'] ?? ''}',
          });
        }
        StepAnswer.clear(widget.buildId);
        if (mounted) setState(() {});
      }
      return;
    }

    // EDITING IS NOT TAKING PART (walk, Journey 35): in Make it yours a tap on
    // a marshal post claimed it for the host – a real record, and "You're on
    // it – thank you." What a GUEST does on the page (answer, claim, sign,
    // vote, any page action that writes) waits for Preview; moving around
    // the page and the host's own editing tools carry on.
    if (_editMode && !_previewMode && _viewerEdits && _guestWrite(svc, actionId)) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBarCapped(
        const SnackBar(content: Text("You're editing – tap Preview to try it as a guest.")),
      );
      return;
    }

    // HOST-PLAN §1: the Rsvp component's reserved intents (shared with the
    // guest screen; identity + capacity + deadline enforced server-side).
    if (actionId.startsWith('__rsvp_')) {
      await handlePlatformIntent(context, svc, actionId, payload);
      return;
    }

    // ROUNDS-PLAN §1/§2: the NextUp block's host affordances (the editor
    // for the next date / time / place, and "Start next round") — shared
    // with the guest screen, host-gated server-side.
    // CRUD-PLAN §4D: the host list editor (host-gated server-side).
    if (actionId == '__host_list_op__') {
      await handlePlatformIntent(context, svc, actionId, payload);
      return;
    }

    if (actionId == '__next_up_edit__' || actionId == '__epoch_rollover__' || actionId == '__epoch_history__') {
      await handlePlatformIntent(context, svc, actionId, payload);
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


    // BRAND (owner, Sep 22 2026): the owner tapped an empty logo block's "Add
    // your logo". The upload goes into their BRAND, not this page, so every
    // event that shows their logo fills at once; the rebuild picks it up
    // through the live owner fill (`_ownerBrandFill`).
    if (actionId == '__brand_logo__') {
      if (!svc.isOwner) return;
      FunnelClient.instance.track('logo_prompt_tapped', buildId: widget.buildId);
      final url = await uploadBrandLogo(context, widget.userChannelSvc, door: 'event');
      if (url != null && mounted) setState(() {});
      return;
    }

    // Owner-only durable write (VideoEmbed video URL). Server gates it to the
    // owner and reclaims a replaced Stream video, so a viewer can't overwrite it.
    if (actionId == '__owner_field_update__' && payload is Map) {
      final key = payload['key']?.toString();
      final value = payload['value'];
      if (key != null && key.isNotEmpty) {
        await svc.updateOwnerField(key, value);
      }
      return;
    }

    // Owner edit-mode collection row edit (Tier 2.5): insert/delete/set_field.
    if (actionId == '__owner_collection_op__' && payload is Map) {
      final undoable = await svc.ownerCollectionOp(
        Map<String, dynamic>.from(payload),
      );
      if (undoable && mounted) _showUndoSnack(svc);
      return;
    }

    // Guestbook sign (Guestbook component). Identity is stamped server-side;
    // the renderer only sends the text. Errors surface as a snackbar so a
    // signed-out visitor learns why nothing happened.
    if (actionId == '__qa_submit__' && payload is Map) {
      final collection = payload['collection']?.toString() ?? '';
      final question = payload['question']?.toString() ?? '';
      if (collection.isEmpty || question.trim().isEmpty) return;
      final ok = await svc.qaSubmit(collection, question);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(ok
                ? 'Question sent – it shows up once it\'s answered.'
                : "Couldn't send that – are you signed in?"),
          ),
        );
      }
      return;
    }
    if (actionId == '__guestbook_sign__' && payload is Map) {
      final collection = payload['collection']?.toString() ?? '';
      final text = payload['text']?.toString() ?? '';
      if (collection.isEmpty || text.trim().isEmpty) return;
      var ok = await svc.guestbookSign(collection, text);
      // A link guest signs under a name: ask once, then retry.
      if (!ok && svc.lastRsvpErrorCode == 'name_required' && mounted) {
        await OnboardingDialog.show(
          context,
          svc,
          title: "What's your name?",
          subtitle: 'Add your name so people know who signed.',
          actionLabel: 'Sign',
          skipLabel: 'Cancel',
        );
        if (svc.needsOnboarding || !mounted) return;
        ok = await svc.guestbookSign(collection, text);
      }
      if (!ok && mounted) {
        // WALK 2026-10-09 F16: say what actually went wrong. A member whose
        // connection dropped was asked whether they were signed in, a minute
        // after signing it as themselves. The words stay in the box.
        final code = svc.lastRsvpErrorCode;
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(code == 'sign_in_required'
                ? 'Sign in to sign the guestbook.'
                : code == null
                    ? "Couldn't sign the guestbook – check your connection and try again. Your words are still there."
                    : "Couldn't sign the guestbook."),
          ),
        );
      }
      return;
    }

    // Remove one sticker from a StickerWall. The server authorizes it (the
    // owner may remove any; a placer only their own) and stashes the removed
    // row for a one-tap undo.
    if (actionId == '__sticker_remove__' && payload is Map) {
      final collection = payload['collection']?.toString() ?? '';
      final id = payload['id']?.toString() ?? '';
      if (collection.isEmpty || id.isEmpty) return;
      final undoable = await svc.stickerRemove(collection, id);
      if (undoable && mounted) _showUndoSnack(svc);
      return;
    }

    // PROFILE PRIMITIVES (Phase 3): the needing-action chip's deep link —
    // "Add your Venmo" opens the platform profile settings. Owner-only by
    // construction (only the owner ever sees the chip), but gate anyway.
    if (actionId == '__open_profile_settings__') {
      if (_viewerIsOwner && mounted) {
        _openProfileSettings(context);
      }
      return;
    }

    // PHOTO APPROVAL: the host lets one picture through from the album
    // itself. Host-gated on the server; the reply carries what is still
    // waiting, so the markers and the desk's count move together.
    if (actionId == '__approve_memory__' && payload is Map) {
      await svc.approveMemory(payload['media_ref']?.toString() ?? '');
      // The event's tile wears approved photographs only, and its cache
      // never expires — drop it so the wall asks again.
      widget.userChannelSvc.forgetArchiveArt(widget.buildId);
      if (mounted) setState(() {});
      return;
    }

    // The twin: keep a waiting photograph hidden, or take an approval back.
    // Host-gated on the server; never a delete.
    if (actionId == '__hide_memory__' && payload is Map) {
      await svc.hideMemory(payload['media_ref']?.toString() ?? '');
      widget.userChannelSvc.forgetArchiveArt(widget.buildId);
      if (mounted) setState(() {});
      return;
    }

    // Currently component: owner adds a {kind, title} entry; the server
    // resolves real cover art and appends to the bound array.
    if (actionId == '__currently_add__' && payload is Map) {
      final err = await svc.currentlyAdd(
        payload['key']?.toString() ?? '',
        payload['kind']?.toString() ?? 'other',
        payload['title']?.toString() ?? '',
      );
      if (err != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(err), backgroundColor: Colors.red),
        );
      }
      return;
    }

    // Reserved: resolve a pasted media link (MediaCard). The server names the
    // provider, fetches the metadata and decides what can play — the client
    // deliberately learns none of that.
    if (actionId == '__media_link_resolve__' && payload is Map) {
      final key = payload['key']?.toString() ?? '';
      final input = payload['input']?.toString() ?? '';
      if (key.isEmpty || input.isEmpty) return;
      final err = await svc.resolveMediaLink(
        key,
        input,
        payload['hint']?.toString() ?? 'music',
      );
      if (err != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(err), backgroundColor: Colors.red),
        );
      }
      return;
    }

    // Reserved: report a guestbook entry (visitor-facing moderation hook on
    // the Guestbook component). Flags the entry id for review server-side.
    if (actionId == '__report_guestbook__' && payload is Map) {
      final id = payload['id']?.toString() ?? '';
      if (id.isEmpty) return;
      // UX-AUDIT-6 M2: to the hosts' review screen, and the platform's copy.
      final err = await svc.reportItem('guestbook', id, collection: payload['collection']?.toString());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(err ?? 'Thanks – the hosts will take a look.')),
        );
      }
      return;
    }

    // Review submit (Reviews component). Identity is stamped and stars are
    // clamped server-side; the renderer only sends the caller's stars + text.
    // Errors surface as a snackbar (rate limit, signed-out visitor).
    if (actionId == '__review_submit__' && payload is Map) {
      final collection = payload['collection']?.toString() ?? '';
      final stars = payload['stars'] is int
          ? payload['stars'] as int
          : int.tryParse(payload['stars']?.toString() ?? '') ?? 0;
      final text = payload['text']?.toString() ?? '';
      if (collection.isEmpty || stars <= 0 || text.trim().isEmpty) return;
      var err = await svc.reviewSubmit(collection, stars, text);
      // A link guest reviews under a name: ask once, then retry.
      if (err != null && svc.lastRsvpErrorCode == 'name_required' && mounted) {
        await OnboardingDialog.show(
          context,
          svc,
          title: "What's your name?",
          subtitle: 'Add your name so the host knows who wrote this.',
          actionLabel: 'Post',
          skipLabel: 'Cancel',
        );
        if (svc.needsOnboarding || !mounted) return;
        err = await svc.reviewSubmit(collection, stars, text);
      }
      if (err != null && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBarCapped(SnackBar(content: Text(err)));
      }
      return;
    }

    // Reserved: report a review (visitor-facing moderation hook on the
    // Reviews component). Flags the entry id for review server-side.
    if (actionId == '__report_review__' && payload is Map) {
      final id = payload['id']?.toString() ?? '';
      if (id.isEmpty) return;
      // UX-AUDIT-6 M2: to the hosts' review screen, and the platform's copy.
      final err = await svc.reportItem('review', id, collection: payload['collection']?.toString());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(err ?? 'Thanks – the hosts will take a look.')),
        );
      }
      return;
    }

    // Waitlist join (Waitlist component). Identity + customer_token are
    // stamped and one-spot-per-person is enforced server-side; the renderer
    // only sends the optional note.
    if (actionId == '__waitlist_join__' && payload is Map) {
      final collection = payload['collection']?.toString() ?? '';
      if (collection.isEmpty) return;
      final err = await svc.waitlistJoin(
        collection,
        payload['note']?.toString() ?? '',
        // DAYS-AND-SLOTS-PLAN §A2: a place in line for full days.
        days: payload['days'] is List
            ? (payload['days'] as List).map((e) => e is int ? e : int.tryParse('$e')).whereType<int>().toList()
            : null,
        party: payload['party'] is Map ? Map<String, dynamic>.from(payload['party'] as Map) : null,
      );
      if (err != null && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBarCapped(SnackBar(content: Text(err)));
      }
      return;
    }

    // Waitlist leave — the caller's own row only (own_only server-side).
    // Rejoining is the undo, so no undo snack.
    if (actionId == '__waitlist_leave__' && payload is Map) {
      final collection = payload['collection']?.toString() ?? '';
      final id = payload['id']?.toString() ?? '';
      if (collection.isEmpty || id.isEmpty) return;
      final ok = await svc.waitlistLeave(collection, id);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          const SnackBar(content: Text("Couldn't leave the waitlist.")),
        );
      }
      return;
    }

    // DatePoll vote toggle (events pivot). Identity is stamped and
    // one-vote-per-person-per-date is enforced server-side; the renderer only
    // sends the date and the desired on/off.
    if (actionId == '__date_poll_vote__' && payload is Map) {
      final collection = payload['collection']?.toString() ?? '';
      final date = payload['date']?.toString() ?? '';
      if (collection.isEmpty || date.isEmpty) return;
      final err = await svc.datePollVote(
        collection,
        date,
        payload['on'] != false,
      );
      if (err != null && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBarCapped(SnackBar(content: Text(err)));
      }
      return;
    }

    // DatePoll lock-in — owner-only server-side. Upgrades the page's platform
    // lifecycle to dated through the guarded set_lifecycle path; the fresh
    // build shape comes back on the build_updated push.
    if (actionId == '__date_poll_lock__' && payload is Map) {
      final date = payload['date']?.toString() ?? '';
      if (date.isEmpty) return;
      final err = await svc.datePollLock(date);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(
              err ?? lockedInLine(date),
            ),
          ),
        );
      }
      return;
    }

    // AvailabilityGrid lock-in — host-only server-side. Settles the event's
    // weekly cadence from the slot's DAY through the same guarded
    // set_lifecycle path the date lock uses; the fresh build shape comes back
    // on the build_updated push.
    if (actionId == '__slot_lock__' && payload is Map) {
      final slot = payload['slot']?.toString() ?? '';
      if (slot.isEmpty) return;
      final err = await svc.slotLock(slot);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(err ?? 'Settled – this event now repeats on $slot.'),
          ),
        );
      }
      return;
    }

    // The page's vote settling the event's PLACE — host-only server-side. The
    // option id is all that travels; the server reads the place off the row
    // the pointer declares and writes it through set_event_details, so the
    // change notice, the revision bump and the .ics all follow from the one
    // write. The fresh build shape comes back on the build_updated push.
    if (actionId == '__poll_lock__' && payload is Map) {
      final option = payload['option']?.toString() ?? '';
      final poll = payload['poll']?.toString() ?? '';
      if (option.isEmpty || poll.isEmpty) return;
      final pollErr = await svc.pollLock(option, poll);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(pollErr ?? 'Settled – everyone can see where it is now.'),
          ),
        );
      }
      return;
    }

    // Reserved: a built-in "Report" on an AudioPlayer clip. Moderation is a
    // platform capability, so the app never wires this — the renderer fires it
    // and we flag the content server-side.
    if (actionId == '__report_audio__') {
      final url = (payload is Map) ? payload['url']?.toString() : null;
      if (url != null && url.isNotEmpty) {
        final ok = await svc.reportContent('audio', url);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBarCapped(
            SnackBar(
              content: Text(
                ok
                    ? 'Thanks – this clip has been reported for review.'
                    : "Couldn't submit the report.",
              ),
            ),
          );
        }
      }
      return;
    }

    // Every OTHER reserved platform intent goes through the shared handler.
    // This screen routes intents one by one above, and each intent added to
    // kPlatformIntents after that list was written — __memory_add__,
    // __memory_remove__, __person_card__, __claim_assign__, __pay_member__ —
    // fell through to dispatchAction and died as action_not_found. The
    // intents with member-specific handling above still win; this only
    // catches what they don't.
    if (await handlePlatformIntent(context, svc, actionId, payload)) return;

    // Show a thin top progress bar for the duration of the round-trip, so any
    // action (especially fetch_data / llm_prompt) reads as "working", not frozen.
    var undoable = false;
    if (mounted) setState(() => _actionBusy = true);
    try {
      undoable = await svc.dispatchAction(
        actionId,
        payload: payload,
        // Editor surface tab (owner only): resolve + execute against the
        // surface being edited, so a fork's actions work while editing it.
        audience: _audienceOverride,
      );
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
    // The action deleted collection rows (swipe-away, a delete button, a
    // clear-all) — offer the one-tap restore while the moment is fresh.
    if (undoable && mounted) _showUndoSnack(svc);
  }

  // "Deleted · UNDO": the safety net for collection deletes. The rows are
  // stashed server-side for ~30s; undo re-inserts them with their original
  // ids. Deliberately a snackbar, not a trash surface — recovery lives in
  // the moment the mistake happens, then gets out of the way.
  void _showUndoSnack(BuildChannelService svc) {
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(
        content: const Text('Deleted'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'UNDO',
          onPressed: () async {
            final ok = await svc.undoLastDelete();
            if (!ok && mounted) {
              ScaffoldMessenger.of(context).showSnackBarCapped(
                const SnackBar(content: Text("Couldn't undo that one.")),
              );
            }
          },
        ),
      ),
    );
  }

  // =====================================================================
  // EFFECT HANDLING
  // =====================================================================

  void _handlePendingEffects(BuildChannelService svc) {
    if (svc.pendingEffects.isEmpty) return;

    final effects = List<Map<String, dynamic>>.from(svc.pendingEffects);
    svc.clearPendingEffects();

    for (final effect in effects) {
      _runEffect(svc, effect);
    }
  }

  // Native share dialog — how things spread phone-to-phone. Text + optional
  // url joined; empty content no-ops quietly.
  Future<void> _shareSheet(Map<String, dynamic> effect) async {
    final text = effect['text']?.toString() ?? '';
    final url = effect['url']?.toString() ?? '';
    final content = [
      text,
      url,
    ].where((s) => s.trim().isNotEmpty).join('\n').trim();
    if (content.isEmpty) return;
    try {
      await Share.share(content);
    } catch (e) {
      debugPrint('share_sheet failed: $e');
    }
  }

  // Confetti burst via a self-removing OverlayEntry — no permanent widget
  // tree surgery, safe to fire repeatedly, ignores input while playing.
  void _celebrate(Map<String, dynamic> effect) {
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final controller = ConfettiController(
      duration: const Duration(milliseconds: 1200),
    );
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => IgnorePointer(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConfettiWidget(
            confettiController: controller,
            blastDirectionality: BlastDirectionality.explosive,
            numberOfParticles: 32,
            maxBlastForce: 26,
            minBlastForce: 8,
            emissionFrequency: 0.0001,
            gravity: 0.32,
            shouldLoop: false,
          ),
        ),
      ),
    );
    overlay.insert(entry);
    controller.play();
    // Guarded teardown. This used to be a bare Future.delayed that called
    // entry.remove() three seconds later with no mounted check and nothing
    // holding the entry: navigating away, leaving the app, or firing a second
    // celebrate inside the window left it removing an entry already gone or
    // whose Overlay had been disposed — a throw from a timer callback, which
    // surfaces as an unhandled framework error rather than anything the user
    // can act on. `celebrate` is typically the second-to-last step of a
    // sequence that then navigates, so that race is the normal path here.
    _celebrateEntries.add(entry);
    Future.delayed(const Duration(seconds: 3), () {
      if (_celebrateEntries.remove(entry) && entry.mounted) entry.remove();
      controller.dispose();
    });
  }

  // Confetti overlays still in flight, so teardown can reclaim them.
  final List<OverlayEntry> _celebrateEntries = [];

  // The one "Added to your event" notice on screen (a newer landing replaces
  // it), so teardown can take it down with the page.
  AdditionLandedNotice? _landedNotice;

  // An accepted addition is live. Mark the block (the renderer draws the glow
  // and registers kAddedAnchor on the node with this nid), and say so with an
  // Undo. The server sends this BEFORE the page that contains the block, so
  // the rebuild below usually finds the node already there; when the page
  // lands a beat later, that render reads the same spotlight.
  void _onAdditionLanded(BuildChannelService svc, Map<String, dynamic> effect) {
    final id = effect['id']?.toString() ?? '';
    if (id.isEmpty || !mounted) return;
    final nid = effect['nid']?.toString();
    if (nid != null && nid.isNotEmpty) {
      setState(() => _anchors.spotlightNid = nid);
    }
    final label = (effect['label']?.toString().trim().isNotEmpty ?? false)
        ? effect['label'].toString()
        : 'Something new';

    _landedNotice?.dismiss();

    // AI-DOOR-PLAN: guests have the event, so the idea landed in the host's
    // DRAFT, not on the page. NO POP-UP for it (owner, Sep 24 2026 – WALK-LOG
    // journey 7): the desk's own row already says "… is waiting in your edits
    // · Look" and stays until they decide, and the pop-up saying it again
    // landed under the open desk, out of reach. In edit mode the block's glow
    // (the spotlight above) is the word. AdditionLandedNotice keeps its
    // `waiting` form, unused – hidden, not deleted, per the house rule.
    if (effect['lane'] == 'draft') return;

    _landedNotice = AdditionLandedNotice.show(
      context,
      label: label,
      tokens: _lastTokens,
      onUndo: () => svc.undoAddition(id),
      onShow: (nid == null || nid.isEmpty) ? null : () => _showJustAdded(),
    );
  }

  // "Show me": close whatever is over the page (the desk sheet, on a device),
  // then bring the block into view and glow it again.
  void _showJustAdded() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      Navigator.of(context).popUntil((r) => r == route);
    }
    _scrollToAnchor(kAddedAnchor);
    _anchors.spotlightPulse.value++;
  }

  void _disposeCelebrations() {
    for (final e in _celebrateEntries) {
      if (e.mounted) e.remove();
    }
    _celebrateEntries.clear();
  }

  void _runEffect(BuildChannelService svc, Map<String, dynamic> effect) {
    final type = effect['type'];

    switch (type) {
      case 'toast':
        _showToast(effect, svc);
        break;
      // TIME-SHAPE-PLAN §1: a fact change typed into the edit box – staged
      // in the draft, or the one-tap card outside one.
      case 'edit_facts':
        // AI-DOOR audit: an ask from the box has its own reply, which says
        // what was staged – the snackbar would say it twice.
        handleEditFactsEffect(context, svc, effect, quiet: _editMode && _askToken != null);
        break;
      case 'haptic':
        _triggerHaptic(effect);
        break;
      case 'copy':
        _copyToClipboard(effect);
        break;
      case 'open_url':
        _openExternalUrl(effect);
        break;
      case 'scroll_to_top':
        _scrollToTop();
        break;
      case 'scroll_to':
        _scrollToAnchor(effect['anchor']?.toString());
        break;
      case 'start_timer':
        _startTimer(svc, effect);
        break;
      case 'stop_timer':
        _stopTimer(effect);
        break;
      case 'export':
        _exportFile(effect);
        break;
      case 'share_sheet':
        _shareSheet(effect);
        break;
      case 'celebrate':
        _celebrate(effect);
        break;
      // PLATFORM, not from the page: an addition the host accepted on the desk
      // is live (the server sends it to the owner alone).
      case 'addition_landed':
        _onAdditionLanded(svc, effect);
        break;
      // CAPABILITY LAYER (Phase 5): mediated pay/contact/share. The server has
      // already authorized and resolved the target(s); we build the branded deep
      // link and open it (deep-link only — never execute a transfer).
      case 'pay_member':
        _payMember(effect);
        break;
      case 'contact_member':
        _contactMember(effect);
        break;
      case 'share_to_member':
        _shareToMember(effect);
        break;
      default:
        debugPrint('Unhandled effect: $type');
    }
  }

  // ---- CAPABILITY LAYER (Phase 5) effect handlers ----

  // A plain amount string ("12", "12.50") for a deep link, or '' when absent.
  String _amountStr(dynamic v) {
    if (v == null) return '';
    if (v is num) return v == v.roundToDouble() ? v.toInt().toString() : v.toString();
    final n = num.tryParse(v.toString());
    return n == null ? '' : _amountStr(n);
  }

  // Build a provider deep link (web-openable) from a handle. Returns null for an
  // unknown provider. mode "request" flips Venmo to a charge.
  String? _paymentDeepLink(String provider, String handle, String amount, String memo, String mode) {
    final h = handle.replaceFirst('@', '').replaceFirst(RegExp(r'^\$'), '');
    final enc = Uri.encodeComponent(memo);
    switch (provider) {
      case 'venmo':
        final txn = mode == 'request' ? 'charge' : 'pay';
        final q = StringBuffer('txn=$txn&recipients=$h');
        if (amount.isNotEmpty) q.write('&amount=$amount');
        if (memo.isNotEmpty) q.write('&note=$enc');
        return 'https://venmo.com/?$q';
      case 'cashapp':
        return amount.isNotEmpty ? 'https://cash.app/\$$h/$amount' : 'https://cash.app/\$$h';
      case 'paypal':
        return amount.isNotEmpty ? 'https://paypal.me/$h/$amount' : 'https://paypal.me/$h';
      default:
        return null;
    }
  }

  Future<void> _payMember(Map<String, dynamic> effect) async {
    final name = effect['member_name']?.toString() ?? 'this member';
    final handles = (effect['handles'] as Map?) ?? const {};
    if (effect['available'] != true || handles.isEmpty) {
      _showToast({'message': '$name has no payment method set up', 'variant': 'warning'});
      return;
    }
    final amount = _amountStr(effect['amount']);
    final memo = effect['memo']?.toString() ?? '';
    final mode = effect['mode']?.toString() ?? 'pay';

    final options = <MapEntry<String, String>>[];
    handles.forEach((provider, handle) {
      final url = _paymentDeepLink(provider.toString(), (handle ?? '').toString(), amount, memo, mode);
      if (url != null) options.add(MapEntry(provider.toString(), url));
    });
    if (options.isEmpty) {
      _showToast({'message': '$name has no supported payment method', 'variant': 'warning'});
      return;
    }
    if (options.length == 1) {
      await _openOrCopy(options.first.value, handles[options.first.key]?.toString() ?? '');
      return;
    }
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                mode == 'request' ? 'Request from $name' : 'Pay $name',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: MimiType.lead),
              ),
            ),
            for (final o in options)
              ListTile(
                leading: const Icon(Icons.account_balance_wallet_outlined),
                title: Text(_providerLabel(o.key)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _openOrCopy(o.value, handles[o.key]?.toString() ?? '');
                },
              ),
          ],
        ),
      ),
    );
  }

  String _providerLabel(String p) => switch (p) {
        'venmo' => 'Venmo',
        'cashapp' => 'Cash App',
        'paypal' => 'PayPal',
        _ => p,
      };

  Future<void> _contactMember(Map<String, dynamic> effect) async {
    final name = effect['member_name']?.toString() ?? 'this member';
    final channels = (effect['channels'] as Map?) ?? const {};
    if (effect['available'] != true || channels.isEmpty) {
      _showToast({'message': "Can't reach $name", 'variant': 'warning'});
      return;
    }
    final hint = effect['hint']?.toString();
    final email = channels['email']?.toString() ?? '';
    final phone = channels['phone']?.toString() ?? '';

    // Honor a channel hint when the target has it; else prefer email, then phone.
    String? url;
    String? raw;
    if (hint == 'sms' && phone.isNotEmpty) {
      url = 'sms:$phone';
      raw = phone;
    } else if ((hint == 'email' || hint == null) && email.isNotEmpty) {
      url = 'mailto:$email';
      raw = email;
    } else if (phone.isNotEmpty) {
      url = hint == 'call' ? 'tel:$phone' : 'sms:$phone';
      raw = phone;
    } else if (email.isNotEmpty) {
      url = 'mailto:$email';
      raw = email;
    }
    if (url == null) {
      _showToast({'message': "Can't reach $name", 'variant': 'warning'});
      return;
    }
    await _openOrCopy(url, raw ?? '');
  }

  Future<void> _shareToMember(Map<String, dynamic> effect) async {
    final name = effect['member_name']?.toString() ?? 'a member';
    if (effect['available'] != true) {
      _showToast({'message': "Can't share to $name", 'variant': 'warning'});
      return;
    }
    final payload = effect['payload'];
    final text = payload is String ? payload : (payload?.toString() ?? '');
    try {
      await Share.share(text.isEmpty ? 'Shared with $name' : text);
    } catch (_) {
      _showToast({'message': "Couldn't open share", 'variant': 'warning'});
    }
  }

  // Open a deep link; on failure fall back to copying the raw handle so the tap
  // never dead-ends (the mediated capability's graceful degradation).
  Future<void> _openOrCopy(String url, String rawHandle) async {
    final ok = await openExternalUrl(url);
    if (!ok) {
      if (rawHandle.isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: rawHandle));
        if (mounted) _showToast({'message': 'Copied $rawHandle', 'variant': 'info'});
      } else if (mounted) {
        _showToast({'message': "Couldn't open", 'variant': 'warning'});
      }
    }
  }

  void _showToast(Map<String, dynamic> effect, [BuildChannelService? svc]) {
    final message = effect['message']?.toString() ?? '';
    final variant = effect['variant']?.toString() ?? 'info';
    final color = _toastColor(variant);
    final icon = switch (variant) {
      'success' => Icons.check_circle_rounded,
      'danger' => Icons.error_rounded,
      'warning' => Icons.warning_amber_rounded,
      _ => Icons.info_rounded,
    };

    // Optional action button (e.g. "Undo"). Dispatches the carried action.
    final actionLabel = effect['action_label']?.toString();
    final actionId = effect['action_id']?.toString();
    final hasPageAction =
        actionLabel != null &&
        actionLabel.isNotEmpty &&
        actionId != null &&
        svc != null;
    // A platform surface the toast offers, rather than a page action: the
    // Saved note after a background publish carries "Play it through", as
    // the quick Save's own note does (WALK-LOG journey 7).
    final opener = effect['open'] == 'play_run' ? _playRunOpener : null;
    final openLabel = effect['open_label']?.toString() ?? '';
    final hasAction = hasPageAction || (opener != null && openLabel.isNotEmpty);

    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBarCapped(
      SnackBar(
        // Styled for MIMI'S CLOUD (snackbar_ext re-voices every snackbar):
        // tone shows on the icon + cloud border, text is ink on white.
        content: GestureDetector(
          // Tap anywhere on the toast to dismiss (swipe also works).
          behavior: HitTestBehavior.opaque,
          onTap: () => messenger.hideCurrentSnackBar(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 18),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  message,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
        action: hasPageAction
            ? SnackBarAction(
                label: actionLabel,
                onPressed: () => svc.dispatchAction(
                  actionId,
                  payload: effect['action_payload'],
                ),
              )
            : hasAction
                ? SnackBarAction(label: openLabel, onPressed: () => opener!('saved'))
                : null,
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        elevation: 8,
        // Give a beat longer to tap the action.
        duration: Duration(seconds: hasAction ? 6 : 3),
        dismissDirection: DismissDirection.horizontal,
        margin: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }

  Color _toastColor(String variant) {
    switch (variant) {
      case 'success':
        return context.house.good;
      case 'danger':
        return context.house.danger;
      case 'warning':
        return context.house.headsUp;
      default:
        return context.house.text;
    }
  }

  void _triggerHaptic(Map<String, dynamic> effect) {
    final pattern = effect['pattern']?.toString();
    switch (pattern) {
      case 'success':
        HapticFeedback.lightImpact();
        break;
      case 'warning':
        HapticFeedback.mediumImpact();
        break;
      case 'error':
        HapticFeedback.heavyImpact();
        break;
      default:
        HapticFeedback.selectionClick();
    }
  }

  void _exportFile(Map<String, dynamic> effect) {
    final filename = effect['filename']?.toString() ?? 'export.csv';
    final mime = effect['mime']?.toString() ?? 'text/csv';
    final content = effect['content']?.toString() ?? '';
    final ok = downloadTextFile(filename, mime, content);
    if (!ok) {
      // Non-web fallback: stash on the clipboard so nothing is lost.
      Clipboard.setData(ClipboardData(text: content));
      _showToast({'message': 'Export copied to clipboard', 'variant': 'info'});
    } else {
      _showToast({'message': 'Exported $filename', 'variant': 'success'});
    }
  }

  void _copyToClipboard(Map<String, dynamic> effect) {
    final text = effect['text']?.toString() ?? '';
    Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      const SnackBar(content: Text('Copied'), duration: Duration(seconds: 1)),
    );
  }

  // open_url effect — launch the source/article link (sanitized to http(s) in
  // openExternalUrl). A refused/failed launch surfaces a toast so the tap never
  // feels dead.
  Future<void> _openExternalUrl(Map<String, dynamic> effect) async {
    final url = effect['url']?.toString() ?? '';
    final ok = await openExternalUrl(url);
    if (!ok && mounted) {
      _showToast({'message': "Couldn't open link", 'variant': 'warning'});
    }
  }

  void _scrollToTop() {
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  // scroll_to: animate the page so the node tagged with this anchor is visible.
  // The target may have just been revealed (e.g. an action toggled a section
  // shown), so we wait a frame for it to mount before measuring. Falls back to
  // a no-op if the anchor never mounts (e.g. it's on a different screen).
  void _scrollToAnchor(String? anchor) {
    if (anchor == null || anchor.isEmpty) return;

    void attempt(int triesLeft) {
      final ctx = _anchors.contextFor(anchor);
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeInOut,
          alignment: 0.1, // leave a little headroom above the target
        );
        return;
      }
      if (triesLeft > 0) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => attempt(triesLeft - 1),
        );
      }
    }

    // Retry across a few frames so a just-revealed section has time to lay out.
    attempt(5);
  }

  void _startTimer(BuildChannelService svc, Map<String, dynamic> effect) {
    final actionId = effect['action_id']?.toString();
    final intervalMs = effect['interval_ms'];
    if (actionId == null || intervalMs is! int) return;

    // The tick budget belongs to the SERVER — it stops emitting this effect
    // once the chain is spent, and that refusal is what ends the loop.
    // Honouring the last remaining count here only saves a round-trip that
    // would be refused anyway; it is not the bound. Absent => schedule as before.
    final remaining = effect['ticks_remaining'];
    if (remaining is int && remaining <= 0) {
      _activeTimers.remove(actionId)?.cancel();
      return;
    }

    _activeTimers[actionId]?.cancel();
    _activeTimers[actionId] = Timer(Duration(milliseconds: intervalMs), () {
      _activeTimers.remove(actionId);
      if (!mounted) return;
      svc.dispatchAction(actionId);
    });
  }

  // The OFF switch for a tick chain: cancel the pending one-shot so the
  // already-scheduled dispatch never fires. The server has cleared the chain's
  // durable budget by the time this effect arrives, so a later start_timer
  // begins a fresh run. Cancelling a timer that isn't running is a no-op —
  // a Finish button is safe to press twice.
  void _stopTimer(Map<String, dynamic> effect) {
    final actionId = effect['action_id']?.toString();
    if (actionId == null) return;
    _activeTimers.remove(actionId)?.cancel();
  }

  // =====================================================================
  // LIFECYCLE
  // =====================================================================

  @override
  void dispose() {
    _letInSub?.cancel();
    _peopleRequest.dispose();
    // The palette belongs to this event; a panel opened after it is gone must
    // not wear it.
    if (identical(EventPanel.ambientTokens, _lastTokens)) {
      EventPanel.ambientTokens = null;
    }
    if (identical(EventSettingsDoor.open, _settingsDoor)) {
      EventSettingsDoor.open = null;
      EventSettingsDoor.accessPage = null;
      EventSettingsDoor.accessSummary = null;
      EventSettingsDoor.accessRung = null;
      EventSettingsDoor.accessOptions = null;
      EventSettingsDoor.hostTeams = null;
      EventSettingsDoor.setAccess = null;
      EventSettingsDoor.hosts = null;
    }
    _phaseTabView.dispose();
    _panelSide.dispose();
    _panelFixes.dispose();
    widget.userChannelSvc.removeListener(_syncEvolveSnackBar);
    widget.userChannelSvc.removeListener(_maybeRefreshOwnerFill);
    widget.userChannelSvc.removeListener(_maybeRefreshAfterEvolve);
    _dismissEvolveSnackBar();
    _disposeCelebrations();
    _landedNotice?.dismiss();
    _changesDismissTimer?.cancel();
    for (final t in _activeTimers.values) {
      t.cancel();
    }
    _activeTimers.clear();
    _scrollController.dispose();
    _screenEphemeral.dispose();
    _channel?.dispose();
    // WALK (Sep 23 2026): a host moved Taco Night to today from inside it and
    // came back to a home rail that still had it on Oct 10 with the old
    // headcount – a detail change tells the event's own screens, never a
    // rail. Whatever changed in there, the rail is re-read on the way out:
    // one list, and every door that opens an event closes through here.
    unawaited(Future.microtask(() => widget.userChannelSvc.listBuilds()).catchError((_) {}));
    super.dispose();
  }

  // ── ACTIVITY TAB ─────────────────────────────────────────────────────────
  //
  // What actually went out. Used to be a collapsed accordion above the list,
  // which gave the panel's best position to a closed drawer.
  Widget _activityTab(
    BuildContext ctx, {
    required List<NotificationItem> history,
    required bool filteredToRule,
    required VoidCallback onClearFilter,
    required String Function(DateTime) formatTime,
    required Future<void> Function(int id) onRead,
  }) {
    final t = EventPanelScope.maybeOf(ctx)?.tokens ?? _lastTokens ?? _mimiPanelTokens;

    if (history.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              filteredToRule
                  ? "This one hasn't fired yet."
                  : 'Nothing has run yet – alerts and reminders show up here '
                        'once they do.',
              textAlign: TextAlign.center,
              style: TextStyle(color: t.textMuted, fontSize: MimiType.body),
            ),
            if (filteredToRule) ...[
              const SizedBox(height: 10),
              TextButton(
                onPressed: onClearFilter,
                style: eventPanelLinkStyle(t, house: context.house),
                child: const Text('Show everything'),
              ),
            ],
          ],
        ),
      );
    }

    // ONE CARD for what went out, lines split by its hairlines (it used to be
    // loose tiles under a plain divider).
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      children: [
        if (filteredToRule)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Showing one alert',
                    style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
                  ),
                ),
                TextButton(
                  onPressed: onClearFilter,
                  style: eventPanelLinkStyle(t, house: context.house).copyWith(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('Show everything'),
                ),
              ],
            ),
          ),
        EventPanelCard(
          children: [
            for (final alert in history)
              ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                leading: Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 8),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: alert.isUnread ? t.accent : t.border,
                  ),
                ),
                title: Text(
                  alert.message,
                  style: TextStyle(
                    fontSize: MimiType.body,
                    color: t.text,
                    fontWeight: alert.isUnread ? FontWeight.w700 : FontWeight.normal,
                  ),
                ),
                trailing: Text(
                  formatTime(alert.insertedAt),
                  style: TextStyle(fontSize: MimiType.caption, color: t.textFaint),
                ),
                onTap: alert.isUnread ? () => onRead(alert.id) : null,
              ),
          ],
        ),
      ],
    );
  }

  // THE BOLT IS HISTORY ONLY – what reached me (owner ruling, Sep 16 2026).
  // Its management half (the Alerts tab, "Add an alert", "Message people", the
  // edit and add dialogs) duplicated the desk and sat hidden behind a flag
  // since; it went on Sep 26 2026 (UX-AUDIT-12, owner: "clean the leftovers").
  // Running on the desk is the one surface for what acts by itself.
  void _showAppNotificationsDialog(BuildContext context) {
    widget.userChannelSvc.refreshNotifications();
    widget.userChannelSvc.markBuildRead(widget.buildId);

    String formatAlertTime(DateTime t) {
      final now = DateTime.now();
      final diff = now.difference(t);
      if (diff.inSeconds < 60) return 'just now';
      if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
      if (diff.inHours < 24) return '${diff.inHours}h ago';
      return '${t.month}/${t.day}';
    }

    showEventPanel<void>(
      context: context,
      tokens: _lastTokens,
      barrierLabel: 'Alerts',
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) {
          final history = widget.userChannelSvc.alertDeliveries.where((n) => n.buildId == widget.buildId).toList();
          return EventPanelPage(
            title: 'Alerts',
            scroll: false,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: _activityTab(
                      context,
                      history: history,
                      filteredToRule: false,
                      onClearFilter: () {},
                      formatTime: formatAlertTime,
                      onRead: (id) async {
                        await widget.userChannelSvc.markNotificationRead(id);
                        if (context.mounted) setState(() {});
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // THE EVENT WALL (HOUSE-PALETTE-PLAN): everything in here, and every
  // route opened from here, is inside the event – the house's dark mode
  // never reaches it.
  @override
  Widget build(BuildContext context) => EventWallScope(child: Builder(builder: _buildEvent));

  Widget _buildEvent(BuildContext context) {
    if (_initializing) {
      // The way in wears the EVENT – its artwork, name and colours – not
      // Mimi's own loading screen (owner, Sep 25 2026).
      return EventOpening(
        svc: widget.userChannelSvc,
        buildId: widget.buildId,
        title: widget.titleHint,
        icon: widget.appIcon,
        event: widget.eventCard,
      );
    }

    if (_error != null) {
      // No longer on this event (a host removed them). The server's calm
      // line, and no ask-to-join door below.
      if (_channel?.removedMessage != null) {
        return EventRemovedScreen(message: _channel!.removedMessage);
      }

      // PUBLIC-MEMORIES-PLAN: over, and this viewer was not there – the
      // public memory instead of the page, or the calm line.
      if (_channel?.memoryOnly == true) {
        return MemoryDoorScreen(
          shareToken: widget.shareToken ?? '',
          available: _channel!.publicMemoryAvailable,
          askToJoin: _requestJoin,
        );
      }

      // TEAMS-PLAN §1 – ANYONE AT LINCOLN.EDU: a signed-in person not (yet)
      // at the domain confirms an address there onto their account – the same
      // code Profile settings uses – and the event opens. Ask to join stays
      // under it for somebody who is not there at all.
      final door = _channel?.deniedDomain;
      if (_channel?.deniedViewer == 'authed' && door != null) {
        return _domainDoor(door);
      }

      // REQUEST-TO-JOIN (Phase 6r2): an authed user holding a link they
      // weren't invited to gets a landing with an ask-to-join CTA (the
      // owner receives a notification), not a raw error.
      if (_channel?.deniedViewer == 'authed') {
        return Scaffold(
          appBar: AppBar(),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    (widget.appIcon?.isNotEmpty ?? false)
                        ? widget.appIcon!
                        : '🔒',
                    style: const TextStyle(fontSize: 44),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    widget.titleHint == null || widget.titleHint!.isEmpty
                        ? "You're not in this event yet"
                        : "You're not in “${widget.titleHint}” yet",
                    textAlign: TextAlign.center,
                    style: roleStyle(TextRole.section, house: context.house),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'This event is invite-only. Ask the host to let you in – '
                    "they'll get a notification with your name on it.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    icon: Icon(
                      _joinRequested ? Icons.check : Icons.waving_hand_outlined,
                    ),
                    label: Text(
                      _joinRequested ? 'Request sent' : 'Ask to join',
                    ),
                    onPressed: _joinRequested
                        ? null
                        : () async {
                            try {
                              await _requestJoin();
                            } catch (_) {
                              // Best-effort — the CTA still settles below.
                            }
                            if (mounted) {
                              setState(() => _joinRequested = true);
                            }
                          },
                  ),
                ],
              ),
            ),
          ),
        );
      }

      // Anything else is a join nobody chose to fail – no answer in time, or
      // a fault on our side – and it reads as that, never as the exception's
      // own words (walk, Journey 34: a host opening a past trip from
      // Memories got "Exception: Failed to join: Instance of
      // 'ChannelTimeoutException'" in red on a blank page). The same screen
      // a guest's link gets, with its quiet retry, and a way back.
      return CantConnectScreen(
        onRetry: _retryAfterFailure,
        attempt: _joinAttempt,
        retrying: _joinRetrying,
        onBack: () => Navigator.of(context).maybePop(),
      );
    }

    return ChangeNotifierProvider.value(
      value: _channel!,
      child: Consumer<BuildChannelService>(
        builder: (context, svc, _) {
          // A host took this viewer off the event while it was open. Leave
          // it: close whatever sheet is over the page, take the page itself
          // off the stack, and say the calm line. When there is nowhere to
          // go back to (a deep link), the line stays on screen instead.
          if (svc.removedMessage != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _leaveRemoved(svc));
            return EventRemovedScreen(message: svc.removedMessage);
          }

          final title =
              svc.build?['title'] ??
              widget.titleHint ??
              'Miniapp';

          WidgetsBinding.instance.addPostFrameCallback((_) {
            _handlePendingEffects(svc);
            // THE NOTE (owner, Sep 30 2026) replaced the coloured "what changed"
            // pills: the Ask box's reply says what an edit did, in the
            // builder's own words. `_maybeShowChanges` and `_ChangeBubbles`
            // stay, unreached, per the house rule on hidden-but-plumbed code.
          });

          // The join can succeed with no AST (e.g. an app surfaced in your
          // community/activity feed that you aren't actually able to view).
          // Without this guard the renderer draws nothing on the theme's grey
          // fallback — a confusing blank screen. Show a clear message instead.
          final astMap = svc.ast;
          if (astMap == null || astMap.isEmpty) {
            return Scaffold(
              appBar: AppBar(
                backgroundColor: MimiLoading.brand,
                foregroundColor: Colors.white,
                surfaceTintColor: Colors.transparent,
                title: Text(title.toString()),
              ),
              body: const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock_outline, size: 48, color: Colors.grey),
                      SizedBox(height: 12),
                      Text(
                        "This app isn't available for you to view.",
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          final userId = context.read<AuthState>().current?.userId;

          // Owner-fill map for $profile.owner.<handle>. For the OWNER viewing
          // their own surface, overlay the LIVE user-channel profile (socials +
          // payments) on top of the build channel's join snapshot so a handle
          // just saved in settings renders immediately. Other viewers keep the
          // server-provided snapshot (they can't edit it).
          final ownerFill = svc.isOwner
              ? <String, dynamic>{
                  ...svc.ownerSocials,
                  ...?widget.userChannelSvc.myProfile?.socials,
                  ...?widget.userChannelSvc.myProfile?.payments,
                  ..._ownerBrandFill(),
                }
              : svc.ownerSocials;

          final mergedState = _onRound(svc, _buildMergedState(svc, userId, ownerFill));
          // PLAY-IT-THROUGH-PLAN: kept for the doors outside this builder (the
          // desk), and the first-time card's one read of this device.
          _lastMergedState = mergedState;
          if (!_introChecked && svc.isOwner) {
            _introChecked = true;
            phasesIntroDue(userId).then((due) {
              if (mounted && due) setState(() => _introDue = true);
            });
          }

          // AUDIENCE SURFACE (Phase 2): everything below — theme, nav, chrome,
          // pull-refresh — reads from the viewer's active surface. Non-owners
          // receive an already-resolved tree, so this is a pass-through for
          // them; for the owner it follows the editor tab / viewer tier.
          final activeSurface = astResolveSurface(
            svc.ast,
            mergedState,
            audienceOverride: _audienceOverride,
          );

          // Appearance is governed SOLELY by the app's AST theme block
          // (server-authoritative, shared across all collaborators). There is no
          // per-user override — it only ever recolored Material chrome (not the
          // rendered content) and broke the shared visual identity. A forked
          // surface may carry its own theme — the active surface's wins.
          final astTheme = activeSurface?['theme'] as Map<String, dynamic>?;
          // THEME IS OWNER-OWNED: the app renders from its AST theme for
          // every viewer — the owner restyles it in Edit Mode (vibe presets,
          // theme tokens, per-node styles) and that IS the app's look. The
          // old per-viewer personalization layer is gone; "auto" mode still
          // follows the viewer's platform brightness (an accessibility
          // setting, not theming). COVER-PLAN §3: a host who never chose
          // Light or Dark gets the cover's tone (`eventBrightness`).
          final brightness = eventBrightness(context, astTheme, svc.build);
          // A host's app reads a new cover's light or dark once and stores it
          // (a no-op for everyone else, and after the first read).
          svc.readCoverToneIfNeeded();
          final effectiveTheme = <String, dynamic>{...?astTheme};
          final tokens = DesignTokens.fromThemeBlock(
            effectiveTheme,
            brightness,
          );
          // Captured for overlay sheets (present:"sheet"), which mount outside
          // this build scope. The theme block is server-authoritative and rarely
          // changes mid-session, so a captured token set is safe for a sheet's
          // lifetime; the sheet rebuilds its STATE fresh from the service.
          _lastTokens = tokens;
          // And for event panels opened from a context that cannot see this
          // screen's theme (see EventPanel.ambientTokens).
          EventPanel.ambientTokens = tokens;
          // ONE-PANEL-PLAN: every door to Settings from outside a panel – the
          // desk, a snackbar's "Settings" – opens Make it yours on it, where
          // it waits for Save with everything else. A host's only.
          EventSettingsDoor.open = _viewerEdits ? _settingsDoor : null;
          // SETTINGS-PLAN §3: Settings lists "Who can get in" beside the other
          // guest settings, and opens People's own page for it – one editor,
          // two ways in. It writes at once, as it always has.
          EventSettingsDoor.accessPage = svc.isHost || _viewerIsOwner ? () => _accessPage(svc) : null;
          EventSettingsDoor.accessSummary = () => _accessSummary(svc);
          EventSettingsDoor.accessRung = () => _accessKey(svc);
          EventSettingsDoor.accessOptions = () => [for (final o in _accessOptionsFor(svc)) (o.$1, o.$3, o.$4)];
          EventSettingsDoor.hostTeams = _viewerIsOwner ? () => [for (final t in widget.userChannelSvc.hostingTeams) (t.id, t.name)] : null;
          EventSettingsDoor.setAccess = svc.isHost || _viewerIsOwner ? (ctx, rung) => _setAccess(ctx, svc, rung) : null;
          // HOSTS, BURIED AT THE FOOT OF WHO (owner, Sep 29 2026): People is
          // their door (leaving Make it yours first, as its button does);
          // the co-hosts Mimi read from the sentence wait here.
          EventSettingsDoor.hosts = _viewerEdits
              ? (ctx) => _HostsInWho(
                    svc: svc,
                    facts: _viewerIsOwner ? _panelFacts(svc) : const [],
                    busyKey: () => _busyFact,
                    allowShapeChange: widget.isNewBuild,
                    onEdit: (key, edit) => _editSetupFactBusy(svc, key, edit),
                    places: widget.userChannelSvc,
                    onPeople: () => _leaveEditThen(
                      svc,
                      () => _openPeople(context, svc, section: PeopleSection.guests, door: 'who'),
                    ),
                  )
              : null;
          // Wire overlay-sheet presentation. Idempotent; binds the current svc.
          // EDIT MODE: an owner editing the app needs present:"sheet" screens to
          // render as FULL, editable views (the edit dock, block toolbars and
          // screen switcher all live on the main scaffold, not inside an overlay
          // route). Leaving onPresentSheet null makes navigation fall back to a
          // full in-place swap — so tapping an "Add"/"Edit" affordance, or
          // picking the screen from the edit switcher, opens it editable. At
          // runtime (not editing) it presents as a sheet as normal.
          final editingSheets = _editMode && !_previewMode;
          svc.onPresentSheet = editingSheets
              ? null
              : (screen, params) => _presentScreenSheet(svc, screen, params);
          svc.onExitSheets = _dismissTransientSheets;
          // Mimi's tools on the event (the change bubbles, the capture
          // diagnosis) wore the brand's sky accent until Sep 27 2026; the
          // owner's rule is that everything inside an event is the event's,
          // host tools included, so they take `tokens` like the rest.
          // Every word on the event screen that names no face – the desk's
          // lines, a field, a chip – is in the event's body face, as the
          // panels' are (eventPanelTheme; owner, Sep 27 2026).
          final eventFace = tokens.inBodyFace(const TextStyle());
          return Theme(
            data: ThemeData(
              useMaterial3: true,
              fontFamily: eventFace.fontFamily,
              fontFamilyFallback: eventFace.fontFamilyFallback,
              colorScheme: ColorScheme.fromSeed(
                seedColor: tokens.accent,
                brightness: brightness,
              ),
              scaffoldBackgroundColor: tokens.bg,
              checkboxTheme: mimiCheckboxTheme(tokens: tokens),
              radioTheme: mimiRadioTheme(tokens: tokens),
            ),
            child: Builder(
              builder: (themedContext) {
                final compactChrome =
                    MediaQuery.sizeOf(themedContext).width < 600;
                // MOBILE IMMERSIVE CHROME: below the wide/rail breakpoint
                // (kWideBreakpoint = 760 — phones, half-screen, portrait
                // tablets), events drop the whole app-bar slab (title /
                // signature + action row) and float a bare back button
                // (top-left) plus the action cluster (top-right). Only true
                // desktop keeps the full bar.
                final floatingChrome =
                    MediaQuery.sizeOf(themedContext).width < kWideBreakpoint;

                // THE TOOLBAR SITS ON THE ARTWORK. On a narrow screen the
                // back button and the action cluster float; when the event
                // opens on its artwork band (motif, cover picture or band
                // ground) the page starts at the very top, under the status
                // bar and the buttons, and the band grows by exactly that
                // inset so none of the art it had is spent behind them. A
                // page that opens on text still starts below the buttons.
                final chromeInset = floatingChrome
                    ? MediaQuery.paddingOf(themedContext).top + 56
                    : 0.0;
                // …unless the host's edit tabs (and the first-time card) sit
                // ABOVE the page: then the art is not first, and the tabs
                // would be what went under the buttons (walk, Sep 22 2026).
                final artUnderChrome = floatingChrome &&
                    !(_editMode && !_previewMode && _viewerEdits) &&
                    (_motifSurface(svc, 'hero') != null ||
                        _coverImage(svc) != null ||
                        _groundBand(svc) != null);

                // THE DESKTOP EVENT PAGE IS STILL THE EVENT — her call, and
                // the correction to what I did first. I had borrowed the
                // home's NEUTRAL ground for the panes width, on the theory
                // that a band in the event's colour above them made the panes
                // look like they were inside the event. What that actually
                // produced was a grey shell holding a peach page beside a
                // Mimi-blue chat: three palettes in one window, and her word
                // for it was "ugly". Everything inside an event is the
                // event's theming; the panes wear it too (see [_withPanes]),
                // so the whole surface reads as one place and the panels
                // separate by ELEVATION — ground, surface, hairline — rather
                // than by belonging to different products.
                final panesNow = _sideColumnOn(themedContext, svc);
                final editDocked = _editToolsDocked(themedContext, svc);

                // MAKE IT YOURS – THE ONE PANEL (ONE-PANEL-PLAN, owner Sep 26
                // 2026): edit mode, the look, the details and Settings. Built
                // once and placed by width – standing in the desk's column on a
                // wide window, a bar and a sheet at the foot of a device.
                //
                // THE EVENT BESIDE IT IS BEING EDITED whatever page the panel
                // is on – its words, and every block's own toolbar – because
                // the panel IS edit mode (`_editMode`, the renderer's
                // `editing`). Add to it is only where new blocks come from.
                //
                // "Point at a problem" has no door any more (owner, Sep 26
                // 2026: "its not used at all really"); its plumbing below –
                // `_startCapture`, the selection overlay and the diagnosis
                // card – is kept, unreached.
                // PLAY-IT-THROUGH-PLAN: "How your event runs", with Guest view
                // – both showing the current edits (ONE-PANEL-PLAN §5). Every
                // host (owner's ruling, Sep 21 2026). Kept on the state so a
                // server toast (the Saved note) can offer it too.
                _playRunOpener = svc.isHost ? (door) => _openRun(themedContext, svc, tokens, mergedState, door) : null;

                Widget makeItYoursPanel({required bool docked}) => MakeItYoursPanel(
                      svc: svc,
                      tokens: tokens,
                      docked: docked,
                      first: _panelFirst,
                      folded: _panelFolded,
                      // Beside a wide event the panel folds the COLUMN (owner,
                      // Sep 27 2026) – the event centres and the bar holds
                      // Save – and the bar's Open brings the column back.
                      replyLine: () {
                        final lines = _askReplyFor(svc)?['lines'];
                        return lines is List && lines.isNotEmpty ? lines.first.toString() : null;
                      },
                      onFold: (fold) {
                        if (panesNow) _setHostColumn(!fold, fold ? 'fold' : 'bar', svc);
                        setState(() => _panelFolded = fold);
                      },
                      navigatorKey: _panelNav,
                      busy: () => widget.userChannelSvc.evolvingBuilds.containsKey(widget.buildId),
                      busyChanges: widget.userChannelSvc,
                      pendingCount: _panelPending(svc),
                      onPageChanged: (page) => setState(() => _panelPage = page),
                      onClose: () => _requestExitEditMode(svc),
                      onSave: () => _savePanel(svc),
                      onDiscard: () => _discardPanel(svc),
                      onHistory: () => _showHistory(themedContext, svc),
                      onPreview: _playRunOpener == null ? null : () => _playRunOpener?.call('edit_bar'),
                      rowInfo: (page) => _panelRowInfo(svc, page),
                      side: _panelSide,
                      // THE PAGE BEING EDITED – Plans ▾ – in the title row
                      // (owner, Sep 29 2026; it was a full-width switch over
                      // the first screen, Sep 27). A past event has one page:
                      // none.
                      pageMenu: _hostTabs(svc).length < 2
                          ? null
                          : ValueListenableBuilder<String>(
                              valueListenable: _phaseTabView,
                              builder: (context, tab, _) => PageMenuChip(
                                tokens: tokens,
                                tabs: _hostTabs(svc),
                                selected: tab,
                                onSelect: (t) {
                                  _pickPage(svc, t);
                                  FunnelClient.instance.track('panel_page_picked', buildId: widget.buildId, props: {'page': t});
                                },
                              ),
                            ),
                      // PLAY-IT-THROUGH's first-time card, under the side
                      // switch – the moment "what are Plans and Memories?"
                      // comes up.
                      intro: _hostTabs(svc).length < 2
                          ? null
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // The panel's first screen is built once (its
                                // own page stack), so the card hides itself
                                // the moment it is dismissed.
                                if (_introDue)
                                  StatefulBuilder(
                                    builder: (context, setLocal) => !_introDue
                                        ? const SizedBox.shrink()
                                        : Padding(
                                            padding: const EdgeInsets.only(top: 10),
                                            child: PhasesIntroCard(
                                              tokens: tokens,
                                              onPlay: () => _openRun(themedContext, svc, tokens, mergedState, 'intro'),
                                              onDismiss: () {
                                                setState(() => _introDue = false);
                                                setLocal(() {});
                                                markPhasesIntroDone(userId);
                                                FunnelClient.instance.track('run_intro_dismissed', buildId: widget.buildId);
                                              },
                                            ),
                                          ),
                                  ),
                              ],
                            ),
                      // On a device the panel holds the bottom edge the
                      // event's own tabs use: its screens, here instead.
                      screens: docked ? null : _PanelScreens(svc: svc, audience: _audienceOverride),
                      buildPage: (ctx, page, part) => _panelPageFor(ctx, svc, page, part),
                      // DETAILS: the settings summary, the event's name first.
                      details: _PanelDetails(
                        svc: svc,
                        facts: () => _panelFacts(svc),
                        ownerChips: _viewerEdits,
                        busyKey: () => _busyFact,
                        allowShapeChange: widget.isNewBuild,
                        onEdit: (key, edit) => _editSetupFactBusy(svc, key, edit),
                        places: widget.userChannelSvc,
                      ),
                      // DESIGN: the looks, then the catalogue itself, then
                      // the fixes while there are any.
                      theme: _pageLock(svc, tokens, note: true, PanelLook(
                        svc: svc,
                        mergedState: mergedState,
                        onPickPhoto: () => _pickAndUploadFile('image'),
                        looks: widget.userChannelSvc,
                        // The OWNER's brand: a co-host's own colours are not this event's.
                        brandColours: svc.isOwner ? widget.userChannelSvc.myProfile?.brandColors ?? const [] : const [],
                        part: PanelLookPart.looks,
                      )),
                      components: _pageLock(svc, tokens, AddBlockDock(
                        svc: svc,
                        tokens: tokens,
                        inline: true,
                        // TAP-TO-ADD appends to the end of the page showing;
                        // a drag is the precise version of the same action.
                        onSavedSections: () => _openSavedAtEnd(svc),
                        onTapInsert: (templateId) => _appendFromDock(svc, _lastMergedState, templateId),
                        // A block Mimi builds: its sentence goes to the Ask box.
                        onMimi: _prefillFromMimiTemplate,
                      )),
                      fixes: _pageLock(svc, tokens, PanelFixes(
                        svc: svc,
                        tokens: tokens,
                        memory: _panelFixes,
                        facts: _panelFacts(svc),
                        onEditFact: _viewerEdits ? (key, edit) => _editSetupFactBusy(svc, key, edit) : null,
                        places: widget.userChannelSvc,
                      )),
                      // ASK MIMI, one line at the foot; its first hint names
                      // the side showing.
                      ask: ValueListenableBuilder<PanelSide>(
                        valueListenable: _panelSide,
                        builder: (context, side, _) => ListenableBuilder(
                        listenable: svc,
                        builder: (context, _) => AskBox(
                        userChannelSvc: widget.userChannelSvc,
                        buildId: widget.buildId,
                        tokens: tokens,
                        atFoot: true,
                        lead: side == PanelSide.details ? 'Ask Mimi about the details…' : 'Ask Mimi about the design…',
                        onSend: (prompt, suggestion) {
                          FunnelClient.instance.track('panel_asked', buildId: widget.buildId, props: {
                            'page': _panelPage?.name ?? 'home',
                            'side': _panelSide.value.name,
                            'with_picture': _pendingEditAttachments.isNotEmpty,
                          });
                          // A block Mimi builds, still opening the host's words:
                          // an addition, sent as one.
                          final add = _prefillAsAdd;
                          _prefillAsAdd = null;
                          final head = add == null ? '' : add.text.trim().toLowerCase();
                          final asAdd = add != null &&
                                  _pendingEditAttachments.isEmpty &&
                                  prompt.trim().toLowerCase().startsWith(head.length > 14 ? head.substring(0, 14) : head)
                              ? add.label
                              : null;
                          return _sendEdit(svc, prompt, suggestionText: suggestion, asAdd: asAdd);
                        },
                        // AI-DOOR audit: the block the ask is about, the ask's
                        // reply, and the asks waiting their turn.
                        pin: _quickEditTargetNid == null ? null : _quickEditLabel,
                        onUnpin: () {
                          FunnelClient.instance.track('ask_pin_cleared', buildId: widget.buildId);
                          _pinAsk(null, null, 'chip');
                        },
                        reply: _askReplyFor(svc),
                        onUndo: () async {
                          final token = _askReplyFor(svc)?['ask']?.toString();
                          if (token == null || token.isEmpty) return;
                          final err = await svc.askUndo(token);
                          if (!mounted) return;
                          setState(() {
                            _askReplyClosed = token;
                            _askLocalSeq = svc.askReplySeq;
                            _askLocalReply = {
                              'lines': [err ?? 'Undone.'],
                              'status': err == null ? 'done' : 'failed',
                            };
                          });
                        },
                        onDesk: (words) {
                          FunnelClient.instance.track('ask_desk_handoff', buildId: widget.buildId);
                          _openHostDesk(context, svc, initialQuestion: words);
                        },
                        onDismissReply: () => setState(() {
                          _askReplyClosed = svc.askReply?['ask']?.toString();
                          _askLocalReply = null;
                          // A new event's note is put away for good.
                          if (_askReplyClosed == kBuildNoteAsk) svc.buildNoteSeen();
                        }),
                        // The first unanswered ask is the one running; the
                        // rest wait their turn on the server.
                        waiting: [for (final a in _unansweredAsks(svc).skip(1)) a.prompt],
                        onDropWaiting: (i) async {
                          final waiting = _unansweredAsks(svc).skip(1).toList();
                          if (i >= waiting.length) return;
                          final token = waiting[i].token;
                          final withdrawn = await svc.askCancel(token);
                          if (!mounted) return;
                          setState(() {
                            if (withdrawn) _askPending.removeWhere((a) => a.token == token);
                          });
                        },
                        // UX-AUDIT M10: the attach button ATTACHES – to the
                        // request being typed.
                        onAttach: _attachToEdit,
                        attachments: _pendingEditAttachments,
                        onRemoveAttachment: (i) => setState(() {
                          _pendingEditAttachments = [..._pendingEditAttachments]..removeAt(i);
                        }),
                        // AI-DOOR-PLAN: the hints follow the page tab the host
                        // is on – on the Design side. The Details side's hints
                        // are the details' own (AI-DOOR audit).
                        suggestions: side == PanelSide.details
                            ? _detailsHints
                            : svc.suggestionsFor(_editMode && !_previewMode ? _phaseTab : kDeclaredTab),
                        prefill: _pendingEditPrefill,
                        onPrefillConsumed: () {
                          if (mounted) setState(() => _pendingEditPrefill = null);
                        },
                        ),
                        ),
                      ),
                      // "WHAT MIMI READ" on a new event's first open – the
                      // owner's (the chips' door is theirs). Later it is the
                      // Details row.
                      // A template copy read no sentence: its first screen asks.
                      whatMimiReadTitle: widget.fromTemplate || svc.build?['retro'] == true ? 'Add the details' : 'What Mimi read',
                      whatMimiRead: _panelFirst && _viewerIsOwner && _panelFacts(svc).isNotEmpty
                          ? SetupFactsBlock(
                              facts: _panelFacts(svc),
                              busyKey: _busyFact,
                              onEdit: (key, edit) => _editSetupFactBusy(svc, key, edit),
                              // One question, one editor (pattern 8).
                              openSettings: openFactInSettings(svc, places: widget.userChannelSvc),
                              tokens: tokens,
                              places: widget.userChannelSvc,
                              searchPlaces: svc.searchPlaces,
                              dense: true,
                              showHeader: false,
                              // Only a build that just finished composing from a
                              // sentence may have its SHAPE corrected here; a
                              // clone's shape came from its template.
                              allowShapeChange: widget.isNewBuild,
                              loadShapeOptions: svc.shapeOptions,
                            )
                          : null,
                    );
                final chromeBg = tokens.bg;
                final chromeFg = tokens.textStrong;

                // Pinned app-shell nav (top-level ast['nav']): left rail on wide,
                // bottom bar on narrow. Null when the app declares no nav.
                final navWide =
                    MediaQuery.sizeOf(themedContext).width >= kWideBreakpoint;
                // THE APP'S OWN NAV WEARS ITS NARROW SHAPE WHEN THE PANES ARE
                // OPEN — her call, twice, and she is right about why. A left
                // rail is the wide idiom because a wide window has spare
                // HORIZONTAL room; the moment the panes take 340-400 of it and
                // the event drops into a panel, that spare room is gone, and
                // the rail was eating the panel's left edge to show four
                // labels. The floating dock costs the bottom 82 of a column
                // that is already scrolling, and it is the same control either
                // way. `navWide` still answers "is this a wide window" for
                // everything that genuinely means that; `navRail` answers "is
                // the nav drawn as a rail", which is the question every one of
                // these sites was actually asking.
                final navRail = navWide && !panesNow;
                // THE APP'S OWN NAV STAYS UP WHILE EDITING, on every width.
                //
                // It used to be suppressed on narrow, because the edit dock and
                // the nav would stack at the bottom. That reason is gone: there
                // is no platform dock any more. The app's own nav is
                // the opposite case: an app's screens are exactly what an owner
                // moves between while editing one, and without it the only way
                // to edit screen two was to leave edit mode, navigate, and come
                // back.
                final editingNow = _editMode && !_previewMode;
                // MAKE IT YOURS HAS THE BOTTOM EDGE of a device while it is up
                // (walk, Sep 22 2026, for the dock it replaced): the event's own
                // bottom tabs float above the whole page, and a book club's
                // Club · Shelf · Next read sat across the panel. The panel's
                // first screen carries the event's inner screens instead
                // ("Screens"), so every one stays reachable while editing; the
                // tabs come back when it closes. A side rail (wide) does not
                // overlap, so it stays.
                final dockHoldsBottom = _editMode && _viewerEdits && !navRail && !panesNow;                final rawPinnedNav = dockHoldsBottom ? null : buildPinnedNav(
                        ast: svc.ast,
                        state: mergedState,
                        tokens: tokens,
                        onAction: (a, p) => _onAction(svc, a, p),
                        rail: navRail,
                        audience: _audienceOverride,
                      );
                // YIELD THE BOTTOM EDGE WHILE A BLOCK IS SELECTED (narrow,
                // editing). Nav + block toolbar + edit bar is three layers of
                // chrome on the shortest screens we support, and the moment a
                // block is selected the nav is the one nobody is reaching for
                // — you are mid-gesture on a component, not changing screens.
                // It comes straight back on deselect, so this is a narrower
                // suppression than hiding it for all of edit mode.
                //
                // ListenableBuilder because selection lives in the renderer's
                // ephemeral store, which this build does not otherwise watch.
                final pinnedNav = (rawPinnedNav == null || navWide || !editingNow)
                    ? rawPinnedNav
                    : ListenableBuilder(
                        listenable: _screenEphemeral,
                        builder: (context, _) {
                          final selected = _screenEphemeral
                              .get<String>(kNodeSelectionKey, '')
                              .isNotEmpty;
                          return AnimatedSlide(
                            offset: selected ? const Offset(0, 1.4) : Offset.zero,
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOutCubic,
                            child: AnimatedOpacity(
                              opacity: selected ? 0 : 1,
                              duration: const Duration(milliseconds: 140),
                              child: IgnorePointer(
                                ignoring: selected,
                                child: rawPinnedNav,
                              ),
                            ),
                          );
                        },
                      );
                // One stable envelope for this app. It comes from the base AST,
                // not the active screen/surface, so toolbar controls never jump
                // when navigation or audience tabs change.
                final appChromeMaxWidth = _appChromeMaxWidth(svc.ast);

                // Circular-background floating chrome button (mobile immersive
                // bar). The icon sits on a translucent circle — an ICON
                // background, not a toolbar row — legible over hero bands.
                // The round buttons that float on the artwork. The recipe
                // is PageChromeButton (lib/widgets/page_chrome.dart) so the
                // guest page's back button is the same button this one is.
                Widget circleBtn({
                  required IconData icon,
                  required String tooltip,
                  VoidCallback? onPressed,
                  bool selected = false,
                  Color? color,
                  int badge = 0,
                  Widget? glyph,
                }) =>
                    PageChromeButton(
                      tokens: tokens,
                      icon: icon,
                      tooltip: tooltip,
                      onPressed: onPressed,
                      selected: selected,
                      color: color,
                      badge: badge,
                      glyph: glyph,
                    );

                // THE ACTION CLUSTER — one design for every width, organised
                // by JOB rather than by room:
                //
                //   Run it     the desk (hosts)      — a pane when panes are on
                //   Messages   Everyone · Co-hosts   — the conversations
                //   Alerts     the bolt (guests)     — a pane when panes are on
                //   Edit       the page (owner)
                //   People     who's in, getting more in
                //   Settings   the event's facts (hosts)
                //
                // WHAT LEFT, AND WHERE IT WENT (owner, Sep 25 2026). Messages
                // is conversations only: what reached a guest is the bolt
                // again (it was Messages' "Just you" tab), and what a host
                // sent is on the desk under Done, marked with who sent it.
                // Chat left the People hub, which is who is in and how to get
                // more in. "Notify others" is no longer its own button: a chat
                // message reaches the people who are not looking by itself
                // (push, or a batched email), and a one-way message to an
                // audience is the desk's megaphone, "Message people"
                // (MESSAGES-PLAN – there is no "To" picker in the chat). The
                // old Alerts dialog is still plumbed — the desk opens its
                // alerts half.
                //
                // A button never opens what is already standing open beside it
                // (`_sideColumnOn`), which is why Run it and Messages drop out on a
                // wide window.
                Widget appActionCluster() =>
                                  ListenableBuilder(
                                  // The event too: the co-hosts room's
                                  // unread lives on it.
                                  listenable: Listenable.merge([widget.userChannelSvc, svc]),
                                  builder: (context, _) {
                                    final host = _viewerIsOwner || svc.isHost;
                                    // The COLUMN, not the panes: in wide edit
                                    // mode the panes step aside, and their
                                    // buttons must not pop in to replace them.
                                    // A guest's column can be put away
                                    // (owner, Sep 25 2026): folded, its
                                    // doors come back to the toolbar.
                                    final framed =
                                        _sideColumnOn(themedContext, svc);
                                    final panes = framed &&
                                        (host ? _hostColumnOpen : _guestColumnOpen);
                                    final chatUnread = widget.userChannelSvc
                                        .unreadMessagesForBuild(widget.buildId);
                                    final alertsUnread = widget.userChannelSvc
                                        .unreadForBuild(widget.buildId);
                                    // The hosts' room, for a member of it.
                                    final cohostsUnread = svc.hostChatOpen
                                        ? svc.hostChatUnread
                                        : 0;
                                    // MESSAGES-PLAN: guests waiting on an
                                    // answer (Messages → Guests) – there is
                                    // no desk row for them, so the badge is
                                    // where a host sees them.
                                    final guestsWaiting = host ? svc.guestLinesWaiting : 0;
                                    // ONE COLUMN, ONE BUTTON EACH (owner, Sep
                                    // 28 2026). Every button is always there,
                                    // edit mode included. A button whose
                                    // surface stands in the column is lit, and
                                    // tapping it puts it away (the event
                                    // centres); tapping another switches the
                                    // column to that one – leaving Make it
                                    // yours first, and asking about Save when
                                    // changes are waiting. Nothing standing in
                                    // the column carries a close of its own.
                                    final editing = _editMode && _viewerEdits;
                                    final showing = !panes
                                        ? null
                                        : !host
                                            ? 'guest'
                                            : (editing && !_previewMode)
                                                ? 'edit'
                                                : (_peopleInColumn ? 'people' : 'desk');
                                    return AnimatedSize(
                                      duration: const Duration(
                                        milliseconds: 180,
                                      ),
                                      curve: Curves.easeOut,
                                      alignment: Alignment.centerRight,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                            // RUN IT — first: it is the host's
                                            // reason to open the event. The
                                            // badge is what still needs doing.
                                            if (host)
                                              circleBtn(
                                                icon: Icons.assistant_outlined,
                                                tooltip: "Mimi's Desk",
                                                selected: showing == 'desk',
                                                badge: showing == 'desk' ? 0 : _deskBadge,
                                                // THE STAR IS THE DESK'S DOOR
                                                // (mimi_star.dart): heads-up
                                                // while something waits.
                                                glyph: MimiStar(
                                                  pose: _deskBadge > 0 ? MimiPose.headsUp : MimiPose.calm,
                                                  size: 30,
                                                ),
                                                // Standing in the column, it
                                                // puts the desk away; anything
                                                // else there, it takes its place.
                                                onPressed: () {
                                                  if (showing == 'desk') {
                                                    _setHostColumn(false, 'star', svc);
                                                    return;
                                                  }
                                                  _leaveEditThen(svc, () {
                                                    if (!framed) {
                                                      _openHostDesk(themedContext, svc);
                                                      return;
                                                    }
                                                    if (_peopleInColumn) setState(() => _peopleInColumn = false);
                                                    _setHostColumn(true, 'desk', svc);
                                                  });
                                                },
                                              ),
                                            // PEOPLE — ONE DOOR (owner, Sep 28
                                            // 2026): Guests on top – the link,
                                            // the hosts, the guest list – and
                                            // Messages under it. One badge for
                                            // Everyone, the co-hosts room and
                                            // the guests waiting on an answer;
                                            // it opens on the half that has
                                            // something new.
                                            //
                                            // A GUEST'S ONE BUTTON (owner, Sep
                                            // 28 2026): Alerts and the chat,
                                            // two halves of one panel, with
                                            // Guests a page inside it. Beside
                                            // a wide event it puts that column
                                            // away or brings it back.
                                            circleBtn(
                                              icon: host ? Icons.people_outline : Icons.forum_outlined,
                                              tooltip: host ? 'People' : 'Alerts and chat',
                                              selected: showing == 'people' || showing == 'guest',
                                              // Conversations and who waits:
                                              // what reached a guest is the
                                              // bolt's, a host's the desk's.
                                              badge: _communityOpen || showing == 'people' || showing == 'guest'
                                                  ? 0
                                                  : chatUnread + cohostsUnread + guestsWaiting + (host ? 0 : alertsUnread),
                                              onPressed: () {
                                                if (!host && framed) {
                                                  _setGuestColumn(!_guestColumnOpen, 'people', svc);
                                                  return;
                                                }
                                                if (showing == 'people') {
                                                  setState(() => _peopleInColumn = false);
                                                  _setHostColumn(false, 'people', svc);
                                                  return;
                                                }
                                                _leaveEditThen(
                                                  svc,
                                                  () => _openPeople(
                                                    themedContext,
                                                    svc,
                                                    section: chatUnread + cohostsUnread > 0
                                                        ? PeopleSection.messages
                                                        : (guestsWaiting > 0 ? PeopleSection.guests : null),
                                                    tab: chatUnread == 0 && cohostsUnread > 0 ? kCohostsTab : 0,
                                                  ),
                                                );
                                              },
                                            ),
                                            // (THE BOLT – a guest's Alerts – is
                                            // the top half of the one button's
                                            // panel now; owner, Sep 28 2026.)
                                            if (_viewerEdits)
                                              circleBtn(
                                                // A pencil, not a sparkle:
                                                // editing by hand is not
                                                // Mimi, and the star sits
                                                // beside it on the desk.
                                                // MAKE IT YOURS – the one door
                                                // to the page, the look, the
                                                // details and Settings.
                                                icon: Icons.edit_outlined,
                                                tooltip: 'Make it yours',
                                                color: MimiBrand.skyBlue,
                                                selected: _editMode,
                                                // WHILE EDITING it puts the
                                                // panel away and editing goes on
                                                // – beside a wide event the event
                                                // centres, on a device the panel
                                                // folds to its bar – and brings
                                                // it back. Editing ends with Save,
                                                // the bar's close, or another
                                                // button.
                                                onPressed: () {
                                                  if (!_editMode) {
                                                    _openEditMode(door: 'pencil');
                                                  } else if (showing == 'edit' || (!framed && !_panelFolded)) {
                                                    if (framed) _setHostColumn(false, 'pencil', svc);
                                                    setState(() => _panelFolded = true);
                                                    FunnelClient.instance.track('make_it_yours_folded', buildId: widget.buildId, props: {'to': 'bar', 'door': 'pencil'});
                                                  } else {
                                                    _openEditMode(door: 'pencil');
                                                  }
                                                },
                                              ),
                                            // NO GEAR (owner, Sep 26 2026 –
                                            // ONE-PANEL-PLAN): the pencil opens
                                            // Make it yours, and Settings is
                                            // one of its rows, where it waits
                                            // for Save with everything else.
                                            // Every other door to Settings
                                            // lands there too
                                            // (`EventSettingsDoor`).
                                        ],
                                      ),
                                    );
                                  },
                                );

                // The floating overlay: a bare back button (only when this
                // screen was pushed) on the left, and the collapsed/expandable
                // settings cluster on the right. It uses the same app-stable
                // envelope as wide chrome and is omitted only on wide screens.
                final Widget? floatingChromeOverlay = !floatingChrome
                    ? null
                    : Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        // A GROUND ONCE THE PAGE MOVES (walk, Sep 28 2026).
                        // At the top the buttons sit on the artwork, as they
                        // should; scrolled, the page's own words ran under
                        // them ("Taking orders", "Pause" beneath the pencil).
                        // Past the first few points the row gets the event's
                        // own ground and a soft edge, and loses it at the top.
                        child: ListenableBuilder(
                          listenable: _scrollController,
                          builder: (context, row) {
                            final scrolled = _scrollController.hasClients &&
                                _scrollController.offset > 12;
                            return AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              decoration: BoxDecoration(
                                color: tokens.bg.withValues(alpha: scrolled ? 0.96 : 0),
                                boxShadow: scrolled
                                    ? [
                                        BoxShadow(
                                          color: Colors.black.withValues(alpha: 0.08),
                                          blurRadius: 10,
                                          offset: const Offset(0, 2),
                                        ),
                                      ]
                                    : const [],
                              ),
                              child: row,
                            );
                          },
                          child: SafeArea(
                          bottom: false,
                          child: Center(
                            child: ConstrainedBox(
                              // Cap AND gutter, as above.
                              constraints: BoxConstraints(
                                maxWidth: appChromeMaxWidth +
                                    (kChromeHorizontalPadding * 2),
                              ),
                              child: SizedBox(
                                width: double.infinity,
                                child: Padding(
                                  // Top 10 (not 2): with the 44px pill slot's
                                  // 2px centering slack this puts the trio
                                  // 12px under the safe area — the same
                                  // headroom as the house top row.
                                  // Horizontal is the PLATFORM gutter (was 12,
                                  // half of it), so the trio starts on the same
                                  // left edge as the page content under it.
                                  padding: const EdgeInsets.fromLTRB(
                                    kChromeHorizontalPadding,
                                    10,
                                    kChromeHorizontalPadding,
                                    2,
                                  ),
                                  child: Row(
                              // Center so the left pills/back and the right
                              // cluster share a baseline (the circle buttons
                              // carry a margin that otherwise sits them lower
                              // than the top-aligned pills).
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                if ((ModalRoute.of(context)?.canPop ?? false))
                                  circleBtn(
                                    icon: Icons.arrow_back,
                                    tooltip: 'Back',
                                    onPressed: () =>
                                        Navigator.of(context).maybePop(),
                                  ),
                                const Spacer(),
                                appActionCluster(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        ),
                      );

                final wideAppBar = !floatingChrome
                    ? AppBar(
                        automaticallyImplyLeading: false,
                        // FRAMED (the event drawn as a panel beside its
                        // panes): the bar is the window's own ground, so the
                        // back button and the cluster sit on the background
                        // like the home's chrome does. A band in the event's
                        // colour here stopped short of both edges and read
                        // as a stray strip. Full-bleed, it still continues
                        // the page's backdrop.
                        backgroundColor:
                            panesNow ? Colors.transparent : tokens.backdropTop,
                        surfaceTintColor: Colors.transparent,
                        elevation: 0,
                        scrolledUnderElevation: 0,
                        foregroundColor: tokens.textStrong,
                        centerTitle: true,
                        titleSpacing: 0,
                        // 64 (not the 56 default): the SAME 64px band as the
                        // platform top rows.
                        toolbarHeight: 64,
                        // CONTENT-ALIGNED chrome: the action cluster rides
                        // the content column's right edge (envelope ==
                        // platform column now), and the rail offset keeps the
                        // envelope centered on the BODY area when the app
                        // pins a wide nav rail (else it centers on the full
                        // window and drifts half a rail left of the content).
                        title: LayoutBuilder(builder: (context, titleBox) => Stack(
                          alignment: Alignment.center,
                          children: [
                            // Back stays in the WINDOW's rail slot; only the
                            // envelope shifts for a pinned nav rail.
                            if ((ModalRoute.of(context)?.canPop ?? false))
                              Align(
                                alignment: Alignment.centerLeft,
                                child: SizedBox(
                                  width: kPlatformRailWidth,
                                  // THE ROUND BACK (walk, Sep 28 2026): every
                                  // house screen's back is a round button,
                                  // and this one was a bare arrow. In the
                                  // event's colours, as a device's is.
                                  child: Center(
                                    child: EventPanelCircleButton(
                                      icon: Icons.arrow_back,
                                      tooltip: 'Back',
                                      tokens: tokens,
                                      onPressed: () => Navigator.of(context).maybePop(),
                                    ),
                                  ),
                                ),
                              ),
                            Padding(
                              padding: EdgeInsets.only(
                                left: (pinnedNav != null && navRail)
                                    ? kPlatformRailWidth
                                    : 0,
                              ),
                              child: Center(
                                child: ConstrainedBox(
                                  // CAP **AND** GUTTER. appChromeMaxWidth is the
                                  // INNER content width, so constraining to it
                                  // alone puts the chrome flush against the
                                  // window edge on any viewport narrower than
                                  // the cap — pill hard against the rail, action
                                  // cluster hard against the right edge, while
                                  // the body it is supposed to align with sits
                                  // 24px in. Above the cap both bind and the bug
                                  // is invisible, which is how it survived.
                                  // Same construction as the renderer's
                                  // capCenter and the platform screens'
                                  // CenteredContent + kChromeHorizontalPadding.
                                  constraints: BoxConstraints(
                                    maxWidth: appChromeMaxWidth +
                                        (kChromeHorizontalPadding * 2),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: kChromeHorizontalPadding,
                                    ),
                                    child: Row(
                                    children: [
                                      // THE EVENT'S NAME (owner, Sep 27 2026:
                                      // the top row "looks too empty"), where
                                      // every house screen says its name –
                                      // "You", "New event" – in the event's
                                      // own heading face. Everyone sees it,
                                      // guests too. A device keeps the bare
                                      // back button over the artwork.
                                      Expanded(
                                        child: Padding(
                                          // Clear of the back button: it
                                          // stands in the window's rail slot,
                                          // and below a wide margin the
                                          // envelope's left edge runs under it.
                                          padding: EdgeInsets.only(
                                            left: (ModalRoute.of(context)?.canPop ?? false)
                                                ? _titleClearOfBack(
                                                    titleBox.maxWidth,
                                                    (pinnedNav != null && navRail) ? kPlatformRailWidth : 0,
                                                    appChromeMaxWidth + (kChromeHorizontalPadding * 2),
                                                  )
                                                : 0,
                                          ),
                                          child: Text(
                                            svc.appTitle ?? widget.titleHint ?? '',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: roleStyle(TextRole.title, tokens: tokens, house: context.house),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      appActionCluster(),
                                    ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        )),
                      )
                    : null;

                return Scaffold(
                  backgroundColor: chromeBg,
                  // Immersive: the app bar blends into the page surface (no chrome
                  // slab), so the hero band reads as the top of a real app. On
                  // phones (regular apps) we drop the bar entirely — the floating
                  // chrome overlay below carries back + settings instead.
                  appBar: floatingChrome
                      ? null
                      : _framedBar(themedContext, svc, wideAppBar ?? AppBar(
                    backgroundColor: chromeBg,
                    surfaceTintColor: Colors.transparent,
                    elevation: 0,
                    scrolledUnderElevation: 0,
                    foregroundColor: chromeFg,
                    centerTitle: !compactChrome,
                    titleSpacing: compactChrome ? 8 : null,
                    toolbarHeight: kToolbarHeight,
                    title: ListenableBuilder(
                      listenable: widget.userChannelSvc,
                      builder: (context, _) {
                        return Row(
                          mainAxisSize: compactChrome
                              ? MainAxisSize.max
                              : MainAxisSize.min,
                          children: [
                            if (widget.appIcon != null &&
                                widget.appIcon!.isNotEmpty) ...[
                              Hero(
                                tag: 'app_icon_${widget.buildId}',
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: Text(
                                    widget.appIcon!,
                                    style: const TextStyle(fontSize: 24),
                                  ),
                                ),
                              ),
                              SizedBox(width: compactChrome ? 8 : 12),
                            ],
                            Flexible(
                              // (An inline rename TextField sat here behind a
                              // flag nothing set true; renaming lives on the
                              // home card's edit sheet – CLEANUP-PLAN §9 row 8.)
                              child: Text(
                                title.toString(),
                                style: mimiAppTitleStyle(
                                  TextStyle(color: tokens.textStrong),
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),

                            /*
                            // Live Ticking Timer via StreamBuilder
                            if (isEvolving && evolveStart != null) ...[
                              SizedBox(width: compactChrome ? 8 : 12),
                              const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              SizedBox(width: compactChrome ? 5 : 8),
                              StreamBuilder(
                                stream: Stream.periodic(
                                  const Duration(seconds: 1),
                                ),
                                builder: (context, _) {
                                  // Calculate live elapsed time
                                  final diff = DateTime.now().difference(
                                    evolveStart,
                                  );
                                  final m = diff.inMinutes.toString().padLeft(
                                    2,
                                    '0',
                                  );
                                  final s = (diff.inSeconds % 60)
                                      .toString()
                                      .padLeft(2, '0');

                                  return Flexible(
                                    child: Text(
                                      'Improving your event... $m:$s  ·  usually well under a minute',
                                      style: TextStyle(
                                        fontSize: MimiType.caption,
                                        fontStyle: FontStyle.italic,
                                        color: Theme.of(themedContext)
                                            .colorScheme
                                            .onSurface
                                            .withOpacity(0.6),
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  );
                                },
                              ),
                            ],
                            */
                          ],
                        );
                      },
                    ),
                    actions: [
                      // Top-level Alerts hub — its own
                      // button, carrying the unread notification badge.
                      ListenableBuilder(
                        listenable: widget.userChannelSvc,
                        builder: (context, _) {
                          final unread = widget.userChannelSvc.unreadForBuild(
                            widget.buildId,
                          );
                          return Badge(
                            isLabelVisible: unread > 0,
                            label: Text(unread > 99 ? '99+' : '$unread'),
                            child: IconButton(
                              tooltip: 'Alerts',
                              icon: const Icon(Icons.bolt_outlined),
                              onPressed: () =>
                                  _showAppNotificationsDialog(themedContext),
                            ),
                          );
                        },
                      ),
                      // Improve — opens Edit Mode: a persistent bar for asking
                      // for changes conversationally now that each one lands in
                      // seconds. The cheap path for "not quite what I wanted" is
                      // asking, so it gets front-door placement. Every host.
                      if (_viewerEdits)
                        IconButton(
                          tooltip: 'Edit this event',
                          isSelected: _editMode,
                          icon: const Icon(
                            Icons.edit_outlined,
                            color: MimiBrand.skyBlue,
                          ),
                          onPressed: () {
                            if (_editMode) {
                              // Leaving goes through the save question when
                              // changes are waiting.
                              _requestExitEditMode(svc);
                            } else {
                              _openEditMode(door: 'pencil');
                            }
                          },
                        ),
                      // People hub — chat, invites, the roster, and access.
                      ListenableBuilder(
                        listenable: widget.userChannelSvc,
                        builder: (context, _) {
                          final chat = widget.userChannelSvc
                              .unreadMessagesForBuild(widget.buildId);
                          return Badge(
                            isLabelVisible: chat > 0 && !_communityOpen,
                            label: Text(chat > 99 ? '99+' : '$chat'),
                            child: IconButton(
                              tooltip: 'People',
                              icon: const Icon(Icons.people_outline),
                              onPressed: () =>
                                  _openPeople(themedContext, svc),
                            ),
                          );
                        },
                      ),
                    ],
                  )),
                  body: _withPanes(
                    themedContext,
                    svc,
                    tokens: tokens,
                    editTools: editDocked ? makeItYoursPanel(docked: true) : null,
                    page: wrapWithPinnedNav(
                    // VISUAL-PLAN: the hero band is drawn by the renderer as the
                    // first child of the page's own content column, so it
                    // SCROLLS with the event instead of standing over it. The
                    // renderer knows nothing about builds or channels, so the
                    // motif reaches it through a scope, exactly as page width
                    // and edit state already do.
                    // VISUAL-PLAN / MOTION-PLAN section 11: the event's own
                    // artwork - the ground it stands in, the band the renderer
                    // draws its display word on, and the effect layer between
                    // them. Composed by PageArtwork so the GUEST page draws the
                    // same event the same way; it used to be assembled here and
                    // nowhere else, which is why a shared link showed a flatter
                    // page than the one its host was looking at.
                    //
                    // The hero band itself is drawn by the renderer as the first
                    // child of the page's content column, so it SCROLLS with the
                    // event instead of standing over it, and it reaches the
                    // renderer through PageArtwork's scope exactly as page width
                    // and edit state already do.
                    PageArtwork(
                      event: svc.build,
                      tokens: tokens,
                      theme: astTheme,
                      heroInset: artUnderChrome ? chromeInset : 0,
                      children: [
                        Column(
                          children: [
                            if (svc.isReconnecting) const ReconnectingBanner(),
                            // ANNOUNCE-PLAN §3: a guest who opens the link
                            // after it was called off has to be told by the
                            // page, not only by the message they may have
                            // missed. Above everything, host and guest alike:
                            // the page below is a true record of an event
                            // that is no longer happening.
                            if (svc.isCancelled) CalledOffBanner(reason: svc.cancelledReason),
                            // WALKS-37-40-PLAN §5: "Shh – it's a surprise."
                            if (!svc.isCancelled && svc.surpriseName != null) SurpriseBanner(name: svc.surpriseName!),
                            Expanded(
                              // Brand-tinted app backdrop behind the scrolling page
                              // (the AST Page is transparent, so this shows through).
                              // CAPTURE DIAGNOSIS: the snapshot boundary.
                              // The selection overlay mounts OUTSIDE this
                              // boundary (later in the outer Stack) so the
                              // scrim/handles are never in the capture.
                              child: RepaintBoundary(
                                key: _captureKey,
                                child: PageGround(
                                tokens: tokens,
                                ground: _groundMap(svc),
                                child: RefreshIndicator(
                                  color: tokens.accent,
                                  // Pull-to-refresh re-runs the app's on_mount actions
                                  // (re-fetch live data). Harmless on desktop.
                                  onRefresh: () async {
                                    final onMount =
                                        (activeSurface?['on_mount'] as List?)
                                            ?.whereType<String>()
                                            .toList() ??
                                        const [];
                                    for (final id in onMount) {
                                      await _onAction(svc, id, null);
                                    }
                                  },
                                  child: Scrollbar(
                                    controller: _scrollController,
                                    child: SingleChildScrollView(
                                      controller: _scrollController,
                                      // AlwaysScrollable so pull-to-refresh works even when
                                      // content is shorter than the viewport.
                                      physics:
                                          const AlwaysScrollableScrollPhysics(),
                                      // CHROME INSETS (mobile): the floating
                                      // tool row and the bottom dock
                                      // (extendBody) OVERLAY the page —
                                      // immersive by design, but without
                                      // scroll insets the banner collides
                                      // with the tool row and the last
                                      // content hides under the dock. Content
                                      // still paints full-bleed; it just
                                      // starts below the trio and can scroll
                                      // clear of the dock.
                                      padding: EdgeInsets.only(
                                        // Chrome inset: on narrow the tool row
                                        // (back + actions) FLOATS over the page,
                                        // so EVERY app insets its content below
                                        // it — otherwise the first band collides
                                        // with the tools. The breathing-room gap
                                        // below is added by the renderer's Page.
                                        top: artUnderChrome ? 0 : chromeInset,
                                        bottom: floatingChrome
                                            ? MediaQuery.paddingOf(
                                                    themedContext,
                                                  ).bottom +
                                                tokens.space('snug')
                                            : 0,
                                      ),
                                      // FULL-BLEED: no width cap, no Center, no padding.
                                      // Center handed the renderer LOOSE constraints (size
                                      // to content, not fill) and the padding put a gap
                                      // above hero bands. The AST's Page component owns
                                      // max-width + centering on wide screens; on phones
                                      // the app fills edge-to-edge like a real app.
                                      // Column so Edit Mode can add bottom room —
                                      // the docked bar must never cover the last of
                                      // the app's content.
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          // NO SUGGESTIONS OVER THE PAGE (owner,
                                          // Sep 17 2026). The "Want any of
                                          // these?" rail and the "Mimi is
                                          // building this" strip stood here;
                                          // both live on the desk now (Ideas,
                                          // and the row that was tapped). The
                                          // page only hears about an addition
                                          // when it LANDS – the notice and
                                          // the glow, see 'addition_landed'.
                                          // NOTHING ON THE PAGE BUT THE PAGE (owner, Sep 27
                                          // 2026). The Plans | Memories tabs and the first-
                                          // time card that stood here are in Make it yours
                                          // now (its pageSwitch), where the editing is.
                                          if (_roundDate != null)
                                            _roundBanner(svc),
                                          // A page tab draws that page's own
                                          // screen, at its moment (WALK-LOG
                                          // journey 7): no countdown and no
                                          // "Can you make it?" on Memories.
                                          _atTabMoment(mergedState, (tabState) => AstRenderer(
                                            ast: svc.ast,
                                            state: tabState,
                                            tokens: tokens,
                                            onRenderProblem: (p) => reportRenderProblem(
                                              widget.buildId,
                                              p,
                                              svc.isOwner ? 'owner' : 'member',
                                            ),
                                            // COMPONENT-CONTRACT-PLAN §1: the
                                            // tab makes this that page as a
                                            // guest sees it — the tab IS the
                                            // preview, not a second surface
                                            // that drifts from the editor.
                                            phaseTab: _editMode && !_previewMode
                                                ? _phaseTab
                                                : kDeclaredTab,
                                            anchors: _anchors,
                                            // Shared with the AstChrome below so
                                            // a pinned Fab/StickyBar and the
                                            // body see ONE ephemeral tier —
                                            // "opens_modal" from pinned chrome
                                            // must reach a Modal in the body.
                                            ephemeral: _screenEphemeral,
                                            // CAPTURE DIAGNOSIS: selection →
                                            // nid hit-testing (owner edit
                                            // mode registers; inert otherwise).
                                            nidGeometry: _nidGeometry,
                                            // DRAG AND DROP: shared with the
                                            // add dock below, so a palette
                                            // tile and a block on the canvas
                                            // resolve against one geometry.
                                            blockSlots: _blockSlots,
                                            pageScrollController:
                                                _scrollController,
                                            // The body scrolls UNDER the
                                            // floating top chrome, so the
                                            // scroll edge is the safe-area
                                            // inset — without this the page
                                            // creeps upward whenever the
                                            // pointer nears the status bar.
                                            dragTopInset: MediaQuery.paddingOf(
                                              context,
                                            ).top,
                                            audience: _audienceOverride,
                                            onAction: (actionId, payload) =>
                                                _onAction(
                                                  svc,
                                                  actionId,
                                                  payload,
                                                ),
                                            onPickFile: _pickAndUploadFile,
                                            onPickPicture: _viewerEdits ? () => _pickPictureForPage(svc) : null,
                                            onUploadAudio: (bytes, mime, ext) =>
                                                _uploadAudio(
                                                  svc,
                                                  bytes,
                                                  mime,
                                                  ext,
                                                ),
                                            onUploadVideo: _pickAndUploadVideo,
                                            onImportCsv:
                                                (collection, url, mode) =>
                                                    svc.ingestCsv(
                                                      collection,
                                                      url,
                                                      mode,
                                                    ),
                                            onListMembers: () =>
                                                svc.listMembers(),
                                            onPlaceSearch: (q) =>
                                                svc.searchPlaces(q),
                                            // A WHOLE-PAGE REWRITE owns the
                                            // page while it runs (owner, Sep
                                            // 29 2026): no hand edits until
                                            // it lands.
                                            editing: _editMode && !_previewMode && !svc.draftRewriting,
                                            // Lets the non-wide per-block ops
                                            // toolbar dock instead of chasing
                                            // the block off-viewport. Just the
                                            // edit bar to clear: the nav slides
                                            // away exactly when a block is
                                            // selected, which is exactly when
                                            // this toolbar exists, so the two
                                            // are never on screen together.
                                            // 0 in preview: no bar.
                                            editChromeInset:
                                                (_previewMode || editDocked)
                                                ? 0
                                                : _editBarHeight,
                                            // BRAND: the owner's colours lead
                                            // a block's colour row. A co-host's
                                            // own brand is not this event's.
                                            brandColours: svc.isOwner
                                                ? widget.userChannelSvc.myProfile?.brandColors ?? const []
                                                : const [],
                                            // LONG-PRESS QUICK EDIT (owner,
                                            // view mode, touch): hold a block
                                            // to open Edit Mode with it
                                            // already selected. The renderer
                                            // preselects before calling this.
                                            onQuickEdit:
                                                (_viewerEdits && !_editMode)
                                                ? (nid) {
                                                    // Pin the next ask to the
                                                    // pressed block – its chip
                                                    // shows over the Ask box.
                                                    _pinAsk(nid, nid == null ? null : _blockLabel(nid), 'long_press');
                                                    _openEditMode(door: 'long_press');
                                                  }
                                                : null,
                                            // Quick node ops (delete / reorder a
                                            // block) — owner-only, staged into
                                            // the draft like every other edit.
                                            // Export grant ops are the exception:
                                            // access control applies immediately,
                                            // never through the draft.
                                            // Passed OUTSIDE edit mode too so
                                            // block paths exist for the
                                            // long-press quick-edit gate (op
                                            // chrome still only mounts under
                                            // EditScope; the server owner-
                                            // gates every op regardless).
                                            onNodeOp:
                                                _viewerEdits
                                                ? (op, path, type, [props]) {
                                                    // GROUP-PICKS: a vote tile
                                                    // dropped on the page
                                                    // switches the event fact;
                                                    // the platform places it.
                                                    if (op == 'insert' &&
                                                        _groupPickTiles.contains(type)) {
                                                      _groupPickFromCatalog(svc, type);
                                                      return;
                                                    }
                                                    // EDIT WITH AI (block
                                                    // toolbar, wide + touch):
                                                    // pin the edit bar to
                                                    // this block; the next
                                                    // instruction runs the
                                                    // targeted lane. Never a
                                                    // draft op — return.
                                                    if (op == 'save_section') {
                                                      final nid = props?['nid'];
                                                      if (nid is String && nid.isNotEmpty) {
                                                        showEventPanel<void>(context: context, tokens: _lastTokens,
                                                          builder: (_) => SaveSectionPanel(save: (name) => svc.saveSection(nid, path, name)));
                                                      }
                                                      return;
                                                    }
                                                    if (op == 'ai_edit') {
                                                      final nid =
                                                          props?['nid'];
                                                      final anchor =
                                                          props?['anchor'];
                                                      // AI-DOOR audit: the pin
                                                      // is a chip on the Ask
                                                      // box now, not a
                                                      // snackbar pointing at
                                                      // an edit bar.
                                                      if (nid is String && nid.isNotEmpty) {
                                                        _pinAsk(
                                                          nid,
                                                          anchor is String && anchor.isNotEmpty
                                                              ? '\u201c$anchor\u201d'
                                                              : _blockLabel(nid) ?? 'the ${type.toLowerCase()}',
                                                          'block_button',
                                                        );
                                                      }
                                                      return;
                                                    }
                                                    // Any other node op means
                                                    // the owner moved on from
                                                    // the pinned block — drop
                                                    // the stale pin.
                                                    if (_quickEditTargetNid != null) _pinAsk(null, null, 'moved_on');
                                                    if (op ==
                                                            'add_after' ||
                                                        op == 'add_into') {
                                                      // ADD PALETTE: never a
                                                      // direct draft op — the
                                                      // host opens the sheet
                                                      // and sends the real
                                                      // insert after a pick.
                                                      _handleAddRequest(
                                                        svc,
                                                        op,
                                                        path,
                                                        props,
                                                      );
                                                    } else {
                                                      svc.draftNodeOp(
                                                        op,
                                                        path,
                                                        type,
                                                        props,
                                                      );
                                                    }
                                                  }
                                                : null,
                                          )),
                                          // UX-AUDIT-6 H1: over, or waiting
                                          // for a spot – "Hear about <host>'s
                                          // next events" (never to a host).
                                          if (!_editMode &&
                                              hostFollowMoment(svc))
                                            HostFollowCard(
                                              svc: svc,
                                              tokens: tokens,
                                            ),
                                          if (_editMode && _viewerEdits)
                                            const SizedBox(height: 172),

                                          // Reserve room so a pinned StickyBar never
                                          // covers the last of the app's content.
                                          if (astHasStickyBar(
                                            svc.ast,
                                            mergedState,
                                            audience: _audienceOverride,
                                          ))
                                            const SizedBox(height: 96),
                                          // The floating nav dock OVERLAYS the
                                          // body on narrow — clear its footprint
                                          // so the tail of content scrolls out
                                          // from under it.
                                          if (pinnedNav != null && !navRail)
                                            const SizedBox(
                                              height: kPinnedNavClearance,
                                            ),
                                        ],
                                      ),
                                    ), // SingleChildScrollView
                                  ), // Scrollbar
                                ), // RefreshIndicator
                                ), // DecoratedBox (backdrop)
                                ), // RepaintBoundary (capture)
                            ), // Expanded
                          ],
                        ),
                        // Pinned app chrome (StickyBar / Fab) — fixed to the
                        // viewport above the scrolling body, below owner chrome
                        // (edit bar / assistant paint on top). Renders nothing and
                        // passes taps through when the screen declares no chrome.
                        // Lifted above the floating nav dock when one overlays
                        // the body (narrow), so the two never stack.
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: (pinnedNav != null && !navRail) ? 82 : 0,
                          child: AstChrome(
                            ast: svc.ast,
                            state: mergedState,
                            tokens: tokens,
                            audience: _audienceOverride,
                            onAction: (actionId, payload) =>
                                _onAction(svc, actionId, payload),
                            ephemeral: _screenEphemeral,
                            onRenderProblem: (p) => reportRenderProblem(
                              widget.buildId,
                              p,
                              svc.isOwner ? 'owner' : 'member',
                            ),
                          ),
                        ),
                        // Floating mobile chrome (bare back + expandable
                        // settings cluster). Above the scrolling body, below the
                        // progress bar / assistant / edit chrome that follow.
                        if (floatingChromeOverlay != null) floatingChromeOverlay,
                        // Thin top progress bar while an action round-trips.
                        if (_actionBusy)
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: LinearProgressIndicator(
                              minHeight: 2.5,
                              backgroundColor: Colors.transparent,
                              valueColor: AlwaysStoppedAnimation(tokens.accent),
                            ),
                          ),
                        // CHAT is People → Messages now, not a card parked on
                        // the app — see _openPeople.
                        // UNPUBLISHED DRAFT banner — the owner left an edit
                        // session with staged changes (closed the app mid-edit).
                        // Never silently publish or drop them: offer the choice.
                        // AI-DOOR-PLAN (owner, Sep 22 2026): the floating
                        // "unpublished changes" bar that sat here is gone –
                        // "its not a snackbar its literally a request for
                        // input". The same request is the desk's first row
                        // ("Your edits aren't live yet · Look", EventBrief's
                        // unpublished_row), and Look opens edit mode, where
                        // Save and Discard already are. `_DraftBanner` stays
                        // in drafts_history_alerts.dart, unused, per the
                        // house rule on hidden-but-plumbed code.
                        // The "what changed" bubbles are retired (owner, Sep 30
                        // 2026): the Ask box's reply carries the builder's note.
                        // MAKE IT YOURS on a device — the bar, or the panel it
                        // opens into, at the foot of the event (on a wide window
                        // it stands in the side column instead, [_withPanes]).
                        if (_editMode && _viewerEdits && !editDocked)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            // Re-measure whenever the bar changes height (a
                            // suggestion row arriving, the field wrapping) so
                            // the docked block toolbar above it tracks it
                            // instead of drifting into or off of it.
                            child: NotificationListener<
                                SizeChangedLayoutNotification>(
                              onNotification: (_) {
                                _measureEditBar();
                                return true;
                              },
                              child: SizeChangedLayoutNotifier(
                                key: _editBarKey,
                                // MEASURED, the bar or the open panel alike:
                                // the docked block toolbar positions itself
                                // off this height, so a selected block's
                                // tools sit just above whatever the panel is
                                // showing.
                                // Beside a wide event whose column is put away,
                                // the bar sits under the event at its width.
                                child: panesNow
                                    ? Align(
                                        alignment: Alignment.bottomCenter,
                                        heightFactor: 1,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(maxWidth: 560),
                                          child: makeItYoursPanel(docked: false),
                                        ),
                                      )
                                    : makeItYoursPanel(docked: false),
                              ),
                            ),
                          ),
                        // CAPTURE DIAGNOSIS result / progress — floats above
                        // the edit bar; "Fix it" prefills the bar (with the
                        // capture attached) and the card dismisses.
                        if (_editMode &&
                            _viewerEdits &&
                            (_diagnosing || _diagnosis != null))
                          Positioned(
                            left: 12,
                            right: 12,
                            bottom: 200,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 480,
                                ),
                                child: DiagnosisResultCard(
                                  tokens: tokens,
                                  loading: _diagnosing,
                                  error: _diagnosis?['error']?.toString(),
                                  severity: _diagnosis?['severity']
                                      ?.toString(),
                                  diagnosis: _diagnosis?['diagnosis']
                                      ?.toString(),
                                  fixPrompt: _diagnosis?['fix_prompt']
                                      ?.toString(),
                                  onFix: _applyDiagnosisFix,
                                  onDismiss: () => setState(() {
                                    _diagnosing = false;
                                    _diagnosis = null;
                                    _diagnosisImageUrl = null;
                                  }),
                                ),
                              ),
                            ),
                          ),
                        // CAPTURE DIAGNOSIS selection overlay — topmost while
                        // active (covers the edit bar too: drag anywhere over
                        // the app). Mounted OUTSIDE the RepaintBoundary, so
                        // the scrim never appears in the capture itself.
                        if (_editMode && _viewerEdits && _captureMode)
                          Positioned.fill(
                            child: CaptureSelectionOverlay(
                              tokens: tokens,
                              onCancel: () =>
                                  setState(() => _captureMode = false),
                              onConfirm: (rect, note) =>
                                  _onCaptureConfirmed(svc, rect, note),
                            ),
                          ),
                      ],
                    ),
                    pinnedNav,
                    rail: navRail,
                    // Ride above the edit bar rather than under it. Same
                    // measured height the docked block toolbar uses, so the
                    // three stack in a single predictable column: nav, block
                    // toolbar, edit bar.
                    bottomInset:
                        (editingNow && !editDocked) ? _editBarHeight : 0,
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


  // (The OWNER APP-THEME sheet – edit mode's "Colors & fonts" – and its saved
  // look tap moved into Make it yours' Look page, whole, with Mimi's picks
  // for the event leading the strip: widgets/make_it_yours/panel_look.dart,
  // ONE-PANEL-PLAN §2.)
  /// THE INVITE PAGE, pushed from the guest list's Invite (owner, Sep 28
  /// 2026 – the first Save's invite opens People on Guests). NOT TABBED:
  /// "By email" and "Community" were two answers
  /// to one question – who do you want in here – and the tab bar made you
  /// pick a strategy before you could type a name. One lookup: it filters
  /// your community as you type, and recognises an email address as "this
  /// person isn't here yet". The other ways in are rows under it.
  Widget _invitePage(BuildChannelService svc) {
    // A PAST EVENT invites the people who were there, to add what they took
    // (owner, Sep 27 2026).
    final retro = svc.build?['retro'] == true;
    return EventPanelPage(
      title: retro ? 'Invite who was there' : 'Invite',
      scroll: false,
      child: ListenableBuilder(
        listenable: svc,
        builder: (context, _) => _InvitePanel(
          svc: svc,
          userChannelSvc: widget.userChannelSvc,
          lead: retro ? 'Everyone adds the photos they took.' : null,
          onPickList: () => _pickAndUploadFile('csv'),
          onCopyLink: () => _copyEventLink(svc),
          onOpenShareables: _canOpenShareables(svc) ? () => _openShareables(context, svc) : null,
        ),
      ),
    );
  }

  bool _canOpenShareables(BuildChannelService svc) =>
      _viewerIsOwner || svc.isHost || _rungOf(svc) == 'link';

  Future<void> _openShareables(BuildContext context, BuildChannelService svc) {
    final tokens = EventPanelScope.maybeOf(context)?.tokens ?? _lastTokens ?? _mimiPanelTokens;
    return showEventPanel<void>(
      context: context,
      builder: (_) => ShareablesScreen(
        svc: svc,
        tokens: tokens,
        buildId: widget.buildId,
        onPickPhoto: () => _pickAndUploadFile('image'),
      ),
    );
  }

  // ADDRESS-PLAN telemetry: which way the address left, and which kind it
  // was – whether hosts send custom addresses or handle paths, and whether a
  // /e/ fallback is still going out anywhere.
  void _trackAddressShared(BuildChannelService svc, String how, String address) {
    FunnelClient.instance.track(
      'address_shared',
      buildId: widget.buildId,
      props: {
        'how': how,
        'kind': svc.slug != null
            ? 'custom'
            : (address.contains('/#/e/') || Uri.tryParse(address)?.pathSegments.firstOrNull == 'e' ? 'token' : 'handle'),
      },
    );
  }

  // The link on the clipboard, for the invite panel's empty community – the
  // same address and the same telemetry as the share sheet's Copy.
  void _copyEventLink(BuildChannelService svc) {
    final url = _shareUrlFor(svc);
    _trackAddressShared(svc, 'copy', url);
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('Link copied – paste it in the group chat'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  // THE EVENT'S ADDRESS (ADDRESS-PLAN): its custom address, else
  // mimi.example/<handle>/<event>. The server builds it (it owns the handle
  // and the path's history) and every build_updated carries it fresh; the
  // /#/e/ form is only the fallback for a payload that has none yet.
  String _shareUrlFor(BuildChannelService svc) {
    final address = svc.eventAddress;
    if (address != null) return address;
    final slugUrl = svc.slugUrl;
    if (slugUrl != null) return slugUrl;
    String base;
    try {
      final b = Uri.base;
      base = (b.scheme == 'http' || b.scheme == 'https')
          ? b.origin
          : Config.webOrigin.origin;
    } catch (_) {
      base = Config.webOrigin.origin;
    }
    // The join key, never the raw id — ids are enumerable.
    final token = svc.build?['share_token']?.toString();
    final param = (token != null && token.isNotEmpty) ? token : '${widget.buildId}';
    // The /e/ PATH (EVENT-PAGE-PLAN §1): a hash link never reaches the server,
    // so it could never open on the event's own loading screen.
    return '$base/e/$param';
  }

  // ==========================================================================
  // THE DESKTOP EVENT PAGE'S RIGHT COLUMN
  // ==========================================================================
  //
  // SHELL-PLAN §12 opened the home's two doors on a wide window; this is the
  // same move on an event, and her brief for it: "something like the home rail
  // where the desk and the chat is always open ... both less emphasized than
  // the primary item on the UI, the event page".
  //
  // THE PAGE IS THE PRIMARY COLUMN and everything here is subordinate to it:
  // the panes are a fixed width, so every pixel a wider window adds goes to
  // the event; they wear PLATFORM chrome rather than the event's generated
  // theme, which is what keeps "which of these is the event" answerable at a
  // glance; and they
  // are the two rooms the host already had behind buttons rather than any new
  // surface.
  //
  // A GUEST GETS ALERTS WHERE A HOST GETS THE DESK — her call. There is no
  // guest desk and there is not going to be one (ALERTS-PLAN: the desk's shape
  // exists because a host has WORK), but "what reached me about this event" is
  // a real thing a guest has, and it is already one tap away behind the bolt.
  //
  // WHILE EDITING the column stays and holds the edit tools instead (see
  // [_editToolsDocked]).
  //
  // A button never opens what is already on screen beside it — that teaches
  // people the chrome is decorative — so the chrome asks the same predicate
  // the column does.
  // ══ COMPONENT-CONTRACT-PLAN §4 — a past round's Memories page ═══════════

  /// The round being looked at (null: the live event), and what the server
  /// kept of it. Fetched once the channel is joined.
  late String? _roundDate = widget.roundDate;
  Map<String, dynamic>? _roundView;
  bool _roundLoading = false;

  void _loadRound(BuildChannelService svc) {
    final date = _roundDate;
    if (date == null || _roundView != null || _roundLoading) return;
    _roundLoading = true;
    svc.roundView(date).then((v) {
      _roundLoading = false;
      if (!mounted || v == null) return; // not joined yet – the next build asks again
      setState(() => _roundView = v);
    });
  }

  /// The live state with the round laid over it (`stateForRound`).
  Map<String, dynamic> _onRound(BuildChannelService svc, Map<String, dynamic> state) {
    if (_roundDate == null) return state;
    _loadRound(svc);
    return stateForRound(state, _roundView ?? const <String, dynamic>{});
  }

  /// The line over a past round: which one, and the way to the live event.
  Widget _roundBanner(BuildChannelService svc) {
    final noun = '${svc.build?['round_label'] ?? ''}'.trim();
    final n = _roundView?['round'];
    final which = [noun.isEmpty ? 'Round' : noun, if (n is int) '$n'].join(' ');
    final missing = _roundView?['missing'] == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Material(
        color: context.house.ink.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
          child: Row(
            children: [
              Icon(Icons.history_rounded, size: 18, color: context.house.ink),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  missing ? "That round isn't here any more." : '$which – looking back',
                  style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: context.house.text),
                ),
              ),
              TextButton(
                key: const ValueKey('round-to-live'),
                onPressed: () => setState(() {
                  _roundDate = null;
                  _roundView = null;
                }),
                child: const Text('Next round'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ══ COMPONENT-CONTRACT-PLAN §1 — the page tabs ══════════════════════════

  /// The page guests are seeing now – Plans or Memories.
  String _livePage() {
    final page = '${_channel?.build?['page'] ?? ''}';
    if (page == 'before' || page == 'after') return page;
    return '${_channel?.build?['page_phase'] ?? ''}' == 'after' ? 'after' : 'before';
  }

  /// Which pages the host is offered, as the SERVER decided (`host_tabs`).
  /// Falls back to the two that are always right if an older server sent
  /// nothing.
  List<String> _hostTabs(BuildChannelService svc) {
    final raw = svc.build?['host_tabs'];
    if (raw is! List || raw.isEmpty) return const ['before', 'after'];
    return [for (final p in raw) '$p'];
  }

  /// The page in the tab the host is on: that page's own screen
  /// ([stateOnPage]), drawn at its moment ([phaseTabMoment]) with a private
  /// copy of the state; the page as it is everywhere else.
  Widget _atTabMoment(Map<String, dynamic> state, Widget Function(Map<String, dynamic>) page) {
    final tab = _editMode && !_previewMode ? _phaseTab : kDeclaredTab;
    if (tab.isEmpty) return page(state);
    final onPage = stateOnPage(state, tab);
    final ctx = onPage[r'$context'];
    final event = ctx is Map && ctx['event'] is Map ? Map<String, dynamic>.from(ctx['event'] as Map) : const <String, dynamic>{};
    final at = phaseTabMoment(event, tab, DateTime.now());
    if (at == null) return page(onPage);
    return RendererClock(at: at, child: page(stateAtPhaseMoment(onPage, tab, at)));
  }

  /// DOES THE WINDOW HAVE THE RIGHT-HAND COLUMN AT ALL — whatever is standing
  /// in it. The page's frame, its width and the chrome that must not jump all
  /// ask THIS: entering edit mode swaps what the column holds
  /// (the panes step aside for the edit tools) but must not reflow the page
  /// under the owner, and must not pop Run it and Messages into the toolbar
  /// because the panes that stood for them went away.
  bool _sideColumnOn(BuildContext ctx, BuildChannelService? svc) {
    final size = MediaQuery.sizeOf(ctx);

    return size.width >= kEventPanesBreakpoint &&
        size.height >= kEventPanesMinHeight;
  }

  /// The edit tools stand in the right-hand column instead of across the
  /// bottom of the page.
  bool _editToolsDocked(BuildContext ctx, BuildChannelService? svc) =>
      _sideColumnOn(ctx, svc) && _editMode && !_previewMode && _viewerEdits && _hostColumnOpen;

  /// THE TOP ROW, CAPPED AND INSET TO THE SAME COLUMN AS THE BODY.
  ///
  /// The home has no app bar at all: its chrome row lives INSIDE the centred
  /// column so the wordmark lands on the same left edge as the content, and
  /// that alignment is a rule of hers rather than a detail. An event page's
  /// bar is a real AppBar carrying a back button, an editable title and an
  /// action cluster, so it stays an AppBar — capped and inset to the frame
  /// instead of being rebuilt inside the body. The 16 comes off because the
  /// bar already carries that much leading inset of its own.
  PreferredSizeWidget _framedBar(
    BuildContext ctx,
    BuildChannelService svc,
    PreferredSizeWidget bar,
  ) {
    if (!_sideColumnOn(ctx, svc)) return bar;

    return PreferredSize(
      preferredSize: bar.preferredSize,
      child: CenteredContent(
        maxWidth: kChromeMaxWidth,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: kChromeHorizontalPadding - 16,
          ),
          child: bar,
        ),
      ),
    );
  }

  // ══ THE GUEST'S COLUMN, PUT AWAY (owner, Sep 25 2026) ═══════════════════
  //
  // The layout and the default live in guest_column_frame.dart; this is the
  // visit's state: the saved choice, the default, and the guest's taps.

  /// Null until this visit has decided (a saved choice, else the default).
  bool? _guestColumn;
  bool _guestColumnAsked = false;

  /// Set only by the guest's own tap: the first decision draws in place.
  bool _guestColumnAnimate = false;

  /// Folding: the column stays in the tree while it slides out.
  bool _guestColumnLeaving = false;

  /// How the column began this visit, for the funnel.
  String _guestColumnStart = 'folded';

  bool get _guestColumnOpen => _guestColumn == true;

  String get _guestColumnKey => 'event_side_column_${widget.buildId}';

  void _resolveGuestColumn(BuildChannelService svc) {
    if (_guestColumn != null || _guestColumnAsked || !svc.isJoined) return;
    _guestColumnAsked = true;
    () async {
      String? saved;
      try {
        saved = (await SharedPreferences.getInstance()).getString(_guestColumnKey);
      } catch (_) {}
      final alerts = widget.userChannelSvc.alertDeliveries.any((n) => n.buildId == widget.buildId);
      // One message is enough to know the chat has something in it.
      if (saved == null && !alerts && svc.chatMessages.isEmpty) await svc.loadMessages(limit: 1);
      final open = guestColumnStartsOpen(
        saved: saved,
        hasAlerts: alerts,
        hasMessages: svc.chatMessages.isNotEmpty,
      );
      if (!mounted) return;
      setState(() {
        _guestColumn = open;
        _guestColumnStart = open ? 'open' : 'folded';
      });
    }();
  }

  void _setGuestColumn(bool open, String door, BuildChannelService svc) {
    if (_guestColumn == open) return;
    setState(() {
      _guestColumn = open;
      _guestColumnAnimate = true;
      _guestColumnLeaving = !open;
    });
    if (!open) {
      Future.delayed(kGuestColumnSlide + const Duration(milliseconds: 40), () {
        if (mounted && _guestColumnLeaving) setState(() => _guestColumnLeaving = false);
      });
    }
    () async {
      try {
        await (await SharedPreferences.getInstance()).setString(_guestColumnKey, open ? 'open' : 'folded');
      } catch (_) {}
    }();
    svc.trackEvents([
      {
        'event': open ? 'side_column_opened' : 'side_column_folded',
        'props': {'door': door, 'started': _guestColumnStart},
      },
    ]);
  }

  // ══ THE HOST'S COLUMN, PUT AWAY TOO (owner, Sep 27 2026) ══════════════════
  //
  // The desk – or Make it yours while it is up – stands beside a wide event,
  // and like a guest's column it can be put away: the event slides back to the
  // middle at the same width. Open unless this host put it away on this event
  // before. The star in the toolbar brings the desk back; the bar brings Make
  // it yours back.
  bool? _hostColumn;
  bool _hostColumnAsked = false;

  bool get _hostColumnOpen => _hostColumn ?? true;

  String get _hostColumnKey => 'event_host_column_${widget.buildId}';

  void _resolveHostColumn() {
    if (_hostColumnAsked) return;
    _hostColumnAsked = true;
    () async {
      String? saved;
      try {
        saved = (await SharedPreferences.getInstance()).getString(_hostColumnKey);
      } catch (_) {}
      if (!mounted || saved != 'folded' || _hostColumn != null) return;
      setState(() => _hostColumn = false);
    }();
  }

  void _setHostColumn(bool open, String door, BuildChannelService svc) {
    if (_hostColumnOpen == open) return;
    setState(() {
      _hostColumn = open;
      // Back in the column, Make it yours stands open there.
      if (open) _panelFolded = false;
      _guestColumnAnimate = true;
      _guestColumnLeaving = !open;
    });
    if (!open) {
      Future.delayed(kGuestColumnSlide + const Duration(milliseconds: 40), () {
        if (mounted && _guestColumnLeaving) setState(() => _guestColumnLeaving = false);
      });
    }
    () async {
      try {
        await (await SharedPreferences.getInstance()).setString(_hostColumnKey, open ? 'open' : 'folded');
      } catch (_) {}
    }();
    svc.trackEvents([
      {
        'event': open ? 'side_column_opened' : 'side_column_folded',
        'props': {'door': door, 'who': 'host', 'editing': _editMode},
      },
    ]);
  }

  Widget _hostSplit({Key? key, required Widget main, required Widget side}) => GuestColumnFrame(
        open: _hostColumnOpen,
        animate: _guestColumnAnimate,
        leaving: _guestColumnLeaving,
        main: main,
        side: side,
      );

  // The same shape as FrameSplit's constructor, so `_withPanes` picks one.
  Widget _guestSplit({Key? key, required Widget main, required Widget side}) => GuestColumnFrame(
        open: _guestColumnOpen,
        animate: _guestColumnAnimate,
        leaving: _guestColumnLeaving,
        main: main,
        side: side,
      );

  Widget _withPanes(
    BuildContext ctx,
    BuildChannelService svc, {
    required DesignTokens tokens,
    required Widget page,
    Widget? editTools,
  }) {
    if (!_sideColumnOn(ctx, svc)) return page;

    final host = _viewerIsOwner || svc.isHost;
    final guestFolds = !host && !(editTools != null && _editToolsDocked(ctx, svc));
    if (guestFolds) _resolveGuestColumn(svc);
    if (host) _resolveHostColumn();

    // THE HOME'S FRAME, and this is the answer to "why is it spaced out like
    // this when the home screen is like this": the same centred cap, the same
    // 24pt gutters, and the event drawn as a PANEL rather than bleeding to
    // the window edges. Below the breakpoint the page is still full-bleed and
    // still the whole screen — this is what it becomes when it has room and
    // company beside it.
    //
    // THE EVENT KEEPS ITS OWN COLOUR INSIDE ITS PANEL. That is the whole
    // trick: the platform's ground and frame hold three things, and the one
    // in the middle is unmistakably the event.
    return CenteredContent(
      maxWidth: kChromeMaxWidth,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          kChromeHorizontalPadding,
          0,
          kChromeHorizontalPadding,
          16,
        ),
        // THE SHARED DESKTOP SPLIT (centered_content.dart) — the home's
        // columns, exactly, so opening an event does not move them. A
        // guest's column can be put away (`GuestColumnFrame`).
        child: (guestFolds ? _guestSplit : host ? _hostSplit : FrameSplit.new)(
              main: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: tokens.border),
                ),
                clipBehavior: Clip.antiAlias,
                // The app's own nav rail rides inside the panel, which is also
                // what stops it hanging off the window's left edge with
                // nothing under it. It is still a rail: 84pt against a bottom
                // bar's cost of the page's whole bottom edge, and a bottom bar
                // is a device idiom on a surface that has a pointer.
                child: page,
              ),
              // MAKE IT YOURS TAKES THE COLUMN (owner, Sep 26 2026) while it
              // is up: same width, same place, so the event does not reflow
              // when the host starts making it theirs, and it stands whole
              // beside the panel – being edited. The desk comes back when the
              // panel closes.
              side: (editTools != null && _editToolsDocked(ctx, svc))
                  ? Container(
                      decoration: BoxDecoration(
                        color: tokens.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: paneEdge(tokens)),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: editTools,
                    )
                  // A HOST'S COLUMN IS THE DESK, WHOLE (2026-09-13, owner) —
                  // the same move as the home giving Alerts its column. The
                  // desk is what a host opens the event to act on, and at 4/9
                  // of the height it scrolled inside a letterbox. PEOPLE TAKES
                  // IT while open (owner, Sep 28 2026), as Make it yours does.
                  // A GUEST'S COLUMN is one panel the same way: Alerts over
                  // the chat as two halves, one open at a time, and Guests a
                  // page its header opens (owner, Sep 28 2026) – it was two
                  // panes splitting the height, Alerts over People.
                  : host
                      ? (_peopleInColumn ? _peoplePane(ctx, svc, tokens, host: true) : _deskPane(ctx, svc, tokens))
                      : _peoplePane(ctx, svc, tokens, host: false),
            ),
      ),
    );
  }

  /// ONE LINK OUT OF EVERY PANE — her point, and the home's own rule that I
  /// had only half applied: taking the button OUT of the chrome (because it
  /// opened what was already on screen) does not mean there is no way to the
  /// full surface. The home's alerts pane keeps "Open" and its memories pane
  /// keeps "See all" for exactly this. A pane is a quick view of a room, not
  /// the room.
  ///
  /// A ROUND BUTTON (walk, Sep 28 2026), like every other button in a pane's
  /// top row – it was the one text link among them.
  Widget _paneOpen(VoidCallback tap, DesignTokens tokens, {String tooltip = 'Open it full size'}) =>
      EventPanelCircleButton(
        icon: Icons.open_in_full_rounded,
        tooltip: tooltip,
        tokens: tokens,
        onPressed: tap,
      );

  /// The desk, standing open. Same widget as the sheet, minus the sheet's own
  /// chrome; every row, intent and switch is the one implementation.
  Widget _deskPane(
    BuildContext ctx,
    BuildChannelService svc,
    DesignTokens tokens,
  ) =>
      paneSection(
        ctx,
        title: "Mimi's Desk",
        fill: true,
        bodyPadding: EdgeInsets.zero,
        tokens: tokens,
        actions: [
          // Preview – icons only: this column's header stays one line
          // (deskToolButton). "Message people" left Sep 25 2026; the chat
          // schedules and reaches the group now.
          DeskPreviewButton(svc: svc, tokens: tokens),
          // AUTOPILOT (owner, Sep 28 2026): up from the switch's row, where
          // this header had room; the switch takes the full width.
          // (No put-away here: the star in the toolbar puts the desk away and
          // brings it back – owner, Sep 28 2026.)
          DeskAutopilotButton(svc: svc, tokens: tokens),
          // OPEN IT FULL SIZE, LAST (owner, Sep 29 2026): on the right, as
          // the Rundown's Open sits in its corner.
          _paneOpen(() => _openHostDeskFull(ctx, svc), tokens, tooltip: 'Open the whole desk'),
        ],
        child: HostDeskPanel(
          svc: svc,
          tokens: tokens,
          autopilotInHeader: true,
          onIntent: (intent) => _runDeskIntent(ctx, svc, intent),
          onWatch: _deskWatch,
          userSvc: widget.userChannelSvc,
        ),
      );

  // ===========================================================================
  // PEOPLE — Guests on top, Messages under it, one open at a time (owner,
  // Sep 28 2026). The guest list and Invite were the old panel's two header
  // buttons; they are the Guests half now, and the People button is the one
  // door. The rules for getting in – who can get in, where it's shown,
  // whether guests invite – live in Settings › Who; the link's "More ways to
  // share" page says them and opens them.
  // ===========================================================================

  /// Open PEOPLE on [section] – or, with none, on the half the event's state
  /// calls for (`EventPeoplePage`). [tab] is a conversation – Everyone (0) or
  /// [kCohostsTab] – and the old tabs' routes land where those conversations
  /// live now: [kGuestsTab] (a guest wrote to a host) on Guests, whose "Wrote
  /// to you" answers them; [kHostLineTab] (a host answered a guest) on the
  /// guest's own line.
  ///
  /// Beside a wide event it stands in the column (a host's, in the desk's
  /// place; a guest's, under Alerts); anywhere else it slides in over the
  /// event. `_communityOpen` keeps the toolbar's badge down while it shows.
  Future<void> _openPeople(
    BuildContext hostContext,
    BuildChannelService svc, {
    PeopleSection? section,
    int tab = 0,
    String door = 'toolbar',
  }) async {
    if (tab == kHostLineTab) return showHostThread(hostContext, svc);
    if (tab == kGuestsTab) {
      section = PeopleSection.guests;
      tab = 0;
    }
    final host = _viewerIsOwner || svc.isHost;
    if (mounted && _sideColumnOn(hostContext, svc) && !_editToolsDocked(hostContext, svc)) {
      final ask = section == null ? null : PeopleRequest(section, tab: tab);
      if (host) {
        if (!_hostColumnOpen) _setHostColumn(true, 'people', svc);
        if (_peopleInColumn) {
          // Already standing: back to its first page, then the half asked for.
          _peopleNav.currentState?.popUntil((r) => r.isFirst);
          if (ask != null) _peopleRequest.value = ask;
        } else {
          _peopleRequest.value = ask;
          setState(() {
            _peopleInColumn = true;
            _peopleColumnDoor = door;
          });
        }
        return;
      }
      if (!_guestColumnOpen) _setGuestColumn(true, 'people', svc);
      _guestPeopleNav.currentState?.popUntil((r) => r.isFirst);
      if (ask != null) _peopleRequest.value = ask;
      return;
    }
    final me = context.read<AuthState>().current?.userId ?? -1;
    if (mounted) setState(() => _communityOpen = true);
    // INSIDE AN EVENT, so it wears the event. `_lastTokens` is the palette the
    // page last built with; before the first build there is none, and Mimi's
    // own is the only sensible answer.
    await showEventPeople(
      context: hostContext,
      channel: svc,
      userChannelSvc: widget.userChannelSvc,
      buildId: widget.buildId,
      tokens: _lastTokens ?? _mimiPanelTokens,
      currentUserId: me,
      guests: (ctx, directory, onDirectory) => _peopleGuests(ctx, svc, directory, onDirectory),
      onCopyLink: () => _copyEventLink(svc),
      section: section,
      messagesTab: tab,
      door: door,
    );
    if (mounted) setState(() => _communityOpen = false);
  }

  /// SWITCHING AWAY FROM MAKE IT YOURS (owner, Sep 28 2026): another
  /// toolbar button ends editing first – asking about Save when changes are
  /// waiting – and [then] opens only once it has. Staying (the host chose to
  /// keep editing) opens nothing.
  Future<void> _leaveEditThen(BuildChannelService svc, VoidCallback then) async {
    if (_editMode && _viewerEdits) {
      await _requestExitEditMode(svc);
      if (!mounted || _editMode) return;
    }
    then();
  }

  /// PEOPLE STANDING IN THE COLUMN – framed as Make it yours is there, its
  /// pages its own stack. No close of its own: the People button puts it
  /// away (owner, Sep 28 2026). A close asked for from inside walks back to
  /// the first page, or for a host gives the column back to the desk.
  Widget _peoplePane(BuildContext ctx, BuildChannelService svc, DesignTokens tokens, {required bool host}) {
    final nav = host ? _peopleNav : _guestPeopleNav;
    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: paneEdge(tokens)),
      ),
      clipBehavior: Clip.antiAlias,
      child: EventPanelEmbed(
        key: ValueKey(host ? 'people-column-host' : 'people-column-guest'),
        tokens: tokens,
        navigatorKey: nav,
        closeButton: false,
        close: ([_]) {
          if (host) {
            if (mounted) setState(() => _peopleInColumn = false);
          } else {
            nav.currentState?.popUntil((r) => r.isFirst);
          }
        },
        root: (_) => EventPeoplePage(
          channel: svc,
          userChannelSvc: widget.userChannelSvc,
          buildId: widget.buildId,
          tokens: tokens,
          currentUserId: context.read<AuthState>().current?.userId ?? -1,
          guests: (c, directory, onDirectory) => _peopleGuests(c, svc, directory, onDirectory),
          onCopyLink: () => _copyEventLink(svc),
          request: _peopleRequest,
          closable: false,
          door: host ? _peopleColumnDoor : 'column',
        ),
      ),
    );
  }

  /// THE GUESTS HALF of People (owner, Sep 28 2026): the link first – Copy
  /// is on the half's own row – then the hosts, then the guest list, with
  /// Invite and Check in on its title.
  Widget _peopleGuests(
    BuildContext context,
    BuildChannelService svc,
    Map<String, dynamic>? directory,
    ValueChanged<Map<String, dynamic>> onDirectory,
  ) {
    final t = EventPanelScope.maybeOf(context)?.tokens ?? _lastTokens ?? _mimiPanelTokens;
    final isHost = _viewerIsOwner || svc.isHost;
    // Hosts always; everyone on the list unless the host said hosts only
    // (invite_policy) – the server answers it (`may_invite`) and enforces it.
    final canInvite = isHost || svc.mayInvite;
    final url = _shareUrlFor(svc);
    final options = _accessOptionsFor(svc);
    final access = options.firstWhere((o) => o.$1 == _accessKey(svc), orElse: () => options.first);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const EventPanelSection('The link'),
        EventPanelCard(
          children: [
            // The address and what it lets in, with Share – the OS sheet,
            // the invite line over the link.
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              child: Row(
                children: [
                  eventPanelIconDot(t, svc.slug != null ? Icons.public : Icons.link, house: context.house),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          url.replaceFirst(RegExp(r'^https?://'), ''),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house),
                        ),
                        const SizedBox(height: 2),
                        Text(access.$5, maxLines: 2, overflow: TextOverflow.ellipsis, style: roleStyle(TextRole.rowLine, tokens: t, house: context.house)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  // COPY HERE TOO (owner, Sep 28 2026): with Guests open its
                  // row – and the Copy link on it – is not there.
                  TextButton(
                    key: const ValueKey('people-link-copy'),
                    onPressed: () {
                      FunnelClient.instance.track('people_link_copied', buildId: widget.buildId, props: {
                        'from': 'card',
                        'who': isHost ? 'host' : 'guest',
                      });
                      _copyEventLink(svc);
                    },
                    style: eventPanelLinkStyle(t, compact: true, house: context.house),
                    child: const Text('Copy'),
                  ),
                  Builder(
                    builder: (anchor) => EventPanelCircleButton(
                      key: const ValueKey('people-share'),
                      tokens: t,
                      tooltip: 'Share',
                      icon: Icons.ios_share,
                      onPressed: () => _shareEvent(anchor, svc),
                    ),
                  ),
                ],
              ),
            ),
            EventPanelRow(
              key: const ValueKey('people-more-ways'),
              tokens: t,
              icon: Icons.qr_code_2,
              title: 'More ways to share',
              subtitle: isHost
                  ? 'QR code, poster, a custom address, who can get in'
                  : (_rungOf(svc) == 'link' ? 'QR code, poster, who can get in' : 'QR code, who can get in'),
              onTap: () => showEventPanel<void>(context: context, builder: (_) => _peoplePage(svc)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _MemberRoster(
          svc: svc,
          userChannelSvc: widget.userChannelSvc,
          directory: directory,
          onDirectory: onDirectory,
          onInvite: canInvite ? () => showEventPanel<void>(context: context, builder: (_) => _invitePage(svc)) : null,
          // CHECK-IN: with the guest list – not only on the day, because a
          // host tests it the night before.
          onCheckIn: isHost && svc.eventDetails['check_in'] == true ? () => showCheckInDoor(context, svc) : null,
        ),
      ],
    );
  }

  /// SHARE ALWAYS MEANS THE OS SHARE SHEET, with the first-person invite
  /// line over the link (GAP-PLAN A4), anchored on the button that asked
  /// ([anchor]). A platform that cannot open one still hands over the link,
  /// and says so.
  Future<void> _shareEvent(BuildContext anchor, BuildChannelService svc) async {
    final url = _shareUrlFor(svc);
    final box = anchor.findRenderObject() as RenderBox?;
    final origin = (box != null && box.hasSize) ? box.localToGlobal(Offset.zero) & box.size : null;
    final messenger = ScaffoldMessenger.maybeOf(anchor);
    try {
      final inviteText = svc.shareText;
      _trackAddressShared(svc, 'share', url);
      await Share.share(
        inviteText == null ? url : '$inviteText\n$url',
        sharePositionOrigin: origin,
      );
    } catch (e, st) {
      debugPrint('share sheet failed: $e\n$st');
      FunnelClient.instance.track(
        'share_sheet_failed',
        buildId: widget.buildId,
        props: {'error': e.runtimeType.toString()},
      );
      await Clipboard.setData(ClipboardData(text: url));
      messenger?.showSnackBarCapped(
        const SnackBar(
          content: Text(
            "Couldn't open the share sheet. Your link is copied "
            'instead – paste it anywhere.',
          ),
        ),
      );
    }
  }

  /// MORE WAYS TO SHARE: the link, what it lets in, the QR code, a custom
  /// address, Share, the poster and the website code. Pushed from Guests'
  /// link card; on its own when the desk's share sheet could not open.
  Future<void> _showBringPeople(BuildContext rootContext, BuildChannelService svc, {required String door}) {
    FunnelClient.instance.track('invite_page_opened', buildId: widget.buildId, props: {'door': door});
    return showEventPanel<void>(
      context: rootContext,
      tokens: _lastTokens,
      barrierLabel: 'Invite people',
      builder: (_) => _peoplePage(svc),
    );
  }

  // The create sheet's two choices, in its order and its words, mapped onto
  // the server's ladder (Autogenesis.Visibility). (value, icon, label, what it
  // does, the one-line version for the People row.) ADDRESS-PLAN folded
  // Public into "Anyone with the link": who is SHOWN the event is "Show it to
  // people you know", and a memorable address is its own option.
  static const _accessOptions = <(String, IconData, String, String, String)>[
    (
      'link',
      Icons.link,
      'Anyone with the link',
      'Anyone who has the link is in – no account needed.',
      'Anyone with the link is in – no account needed.',
    ),
    (
      'private',
      Icons.lock_outline,
      'Invite-only',
      'Only people you invite can open it. Anyone else with the link lands on '
          'an ask-to-join screen, and you decide.',
      'Only people you invite. Anyone else with the link asks to join.',
    ),
  ];

  /// The access rung, with the legacy spellings folded in
  /// (sharable → private, unlisted and public → link).
  String _rungOf(BuildChannelService svc) {
    final v = svc.build?['visibility']?.toString() ?? 'private';
    if (v == 'sharable') return 'private';
    if (v == 'unlisted' || v == 'public') return 'link';
    return v;
  }

  /// TEAMS-PLAN §1: which choice is in force, as the choices name it – the
  /// rung, or `domain:lincoln.edu` on the domain door.
  String _accessKey(BuildChannelService svc) {
    final rung = _rungOf(svc);
    if (rung != 'domain') return rung;
    return 'domain:${svc.build?['door_domain'] ?? ''}';
  }

  /// Every choice this viewer may pick: the link and invite-only, and – TEAMS-
  /// PLAN §1 – "Anyone at lincoln.edu" for each domain they have a confirmed
  /// address at, plus the one the event already opens to (a co-host without
  /// that address can come back to it, never pick a new one).
  List<(String, IconData, String, String, String)> _accessOptionsFor(BuildChannelService svc) {
    final domains = <String>[
      ...?widget.userChannelSvc.myProfile?.doorDomains,
    ];
    final current = svc.build?['door_domain']?.toString() ?? '';
    if (_rungOf(svc) == 'domain' && current.isNotEmpty && !domains.contains(current)) domains.add(current);
    return [
      ..._accessOptions,
      for (final d in domains)
        (
          'domain:$d',
          Icons.school_outlined,
          'Anyone at $d',
          'People with a $d address are in. Anyone else asks to join, and you decide.',
          'People with a $d address are in. Anyone else asks to join.',
        ),
    ];
  }

  /// "Anyone with the link · guests can invite" – the one line People's row
  /// and Settings' row both say.
  String _accessSummary(BuildChannelService svc) {
    final options = _accessOptionsFor(svc);
    final key = _accessKey(svc);
    final access = options.firstWhere((o) => o.$1 == key, orElse: () => options.first);
    final guestsInvite = svc.eventDetails['invite_policy'] != 'hosts';
    return '${access.$3} · ${guestsInvite ? 'guests can invite' : 'only hosts invite'}';
  }

  /// One choice's write: the rung, and for the domain door which domain.
  Future<int> _writeAccess(String key) {
    if (key.startsWith('domain:')) {
      return widget.userChannelSvc.setVisibility(widget.buildId, 'domain', domain: key.substring(7));
    }
    return widget.userChannelSvc.setVisibility(widget.buildId, key);
  }

  /// Who can get in, from Settings' Who page: the same write and the same
  /// "keep the people who came by the link?" question as People's page.
  Future<void> _setAccess(BuildContext context, BuildChannelService svc, String rung) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final cameByLink = await _writeAccess(rung);
      if (!context.mounted) return;
      // TEAMS-PLAN §1: the domain door asks too, about the ones not at it.
      if ((rung == 'private' || rung.startsWith('domain:')) && cameByLink > 0) {
        await showLinkKeepSheet(context, svc, count: cameByLink, door: 'settings');
      }
    } catch (e) {
      messenger.showSnackBarCapped(SnackBar(content: Text('$e'), backgroundColor: Colors.red));
    }
  }

  /// MORE WAYS TO SHARE – the link, what it lets in, Share, and the other
  /// ways to hand it out. Sending invitations is the guest list's Invite; this
  /// page keeps the row only to say why somebody cannot.
  Widget _peoplePage(BuildChannelService svc) {
    return StatefulBuilder(
      builder: (context, setLocal) => ListenableBuilder(
        listenable: svc,
        builder: (context, _) {
          final t = EventPanelScope.maybeOf(context)?.tokens ??
              _lastTokens ??
              _mimiPanelTokens;
          final isOwner = _viewerIsOwner;
          final isHost = isOwner || svc.isHost;
          // Hosts always; everyone on the list unless the host said hosts only
          // (invite_policy) – a signed-in guest who came by the link once
          // they've taken part (Sep 16 2026). The server answers it
          // (`may_invite`, pushed again the moment they join the list) and
          // enforces it, with a daily cap for link guests.
          final guestsInvite = svc.eventDetails['invite_policy'] != 'hosts';
          final canInvite = isHost || svc.mayInvite;
          final rung = _rungOf(svc);
          final options = _accessOptionsFor(svc);
          final access = options.firstWhere(
            (o) => o.$1 == _accessKey(svc),
            orElse: () => options.first,
          );
          // ONE ADDRESS (ADDRESS-PLAN): the one Share sends, the QR encodes
          // and Copy copies – the custom address when the host claimed one,
          // else mimi.example/<handle>/<event>. Every older link keeps
          // opening, so there is nothing to explain about which to send.
          final url = _shareUrlFor(svc);
          final hasCustom = svc.slug != null;

          void copy(String u, [String what = 'Link']) {
            _trackAddressShared(svc, 'copy', u);
            Clipboard.setData(ClipboardData(text: u));
            ScaffoldMessenger.of(context).showSnackBarCapped(
              SnackBar(
                content: Text('$what copied'),
                duration: const Duration(seconds: 1),
              ),
            );
          }

          Future<void> share() => _shareEvent(_shareBtnKey.currentContext ?? context, svc);

          void refresh([_]) {
            if (context.mounted) setLocal(() {});
          }

          return EventPanelPage(
            title: 'More ways to share',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ---- THE LINK ---------------------------------------------
                // ONE CARD: the event's address; under it (owner only) the
                // custom address – the door to one, or the one they have –
                // and who the link lets in, which is what the link DOES.
                const EventPanelSection('The link'),
                EventPanelCard(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
                      child: Row(
                        children: [
                          eventPanelIconDot(t, hasCustom ? Icons.public : Icons.link, house: context.house),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Text(
                              url.replaceFirst(RegExp(r'^https?://'), ''),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: MimiType.body, color: t.text),
                            ),
                          ),
                          const SizedBox(width: 6),
                          // The QR is the address in a form a camera reads.
                          EventPanelCircleButton(
                            tooltip: 'QR code',
                            icon: Icons.qr_code_2,
                            onPressed: () {
                              _trackAddressShared(svc, 'qr', url);
                              showEventPanel<void>(
                                context: context,
                                builder: (_) => _qrPage(url),
                              );
                            },
                          ),
                          TextButton(
                            onPressed: () => copy(url),
                            style: eventPanelLinkStyle(t, house: context.house),
                            child: const Text('Copy'),
                          ),
                        ],
                      ),
                    ),
                    // THE CUSTOM ADDRESS (ADDRESS-PLAN), for the owner: an option
                    // on any rung, never a rung of its own. Claimed, the address
                    // above IS it, so this row only offers to change it.
                    if (isOwner)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => showDialog<void>(
                              context: context,
                              builder: (_) => SlugDialog(svc: svc),
                            ).then(refresh),
                            style: eventPanelLinkStyle(t, house: context.house),
                            icon: Icon(
                              hasCustom
                                  ? Icons.edit_outlined
                                  : Icons.auto_awesome_outlined,
                              size: 16,
                            ),
                            label: Text(hasCustom
                                ? 'Change the custom address'
                                : 'Get a custom address'),
                          ),
                        ),
                      ),
                    // WHO THE LINK LETS IN. The rules – who can get in, where
                    // it's shown, whether guests invite – are Settings › Who's
                    // (owner, Sep 27 2026: settings live in Settings); this row
                    // says them and, for a host, opens them.
                    if (_designSample != null && svc.floorRevision == _designSample!.revision)
                      EventPanelRow(
                        icon: Icons.image_outlined,
                        title: 'Share a design review',
                        subtitle: 'Review a screenshot before sending it to Mimi.',
                        onTap: _sendingDesignSample ? null : () => _offerDesignReview(svc, t),
                      ),
                    EventPanelRow(
                      key: const ValueKey('people-access'),
                      icon: access.$2,
                      title: 'Who can get in',
                      subtitle: _accessSummary(svc),
                      onTap: !isHost
                          ? null
                          : () => showEventSettingsSection(
                                context,
                                svc,
                                EventSettingsSection.who,
                              ).then(refresh),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // Share is the page's one main action, on its own (pattern 6:
                // it was half of a Share | Invite pair). Invite is a door, and
                // sits with the other doors below.
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: _shareBtnKey,
                    onPressed: share,
                    style: eventPanelPrimaryStyle(t, house: context.house),
                    icon: const Icon(Icons.ios_share, size: 18),
                    label: const Text('Share'),
                  ),
                ),
                const SizedBox(height: 8),
                // ONE ALTITUDE PER LIST (pattern 2, UX-AUDIT-13 X8): the ways
                // to hand it out, each a door of the same size. Only when
                // there is one: a guest who invites from the guest list, on
                // an invite-only event, has none here.
                if (!canInvite || isHost || rung == 'link') ...[
                const EventPanelSection('Ways to share'),
                EventPanelCard(
                  children: [
                    // Sending invitations is the guest list's Invite (owner,
                    // Sep 28 2026); the row stays for whoever cannot, to say
                    // why.
                    if (!canInvite)
                      EventPanelRow(
                        key: const ValueKey('people-invite'),
                        icon: Icons.person_add_alt,
                        title: 'Send invitations',
                        subtitle: !guestsInvite
                            ? 'The host is doing the inviting for this one.'
                            : 'Share the link to bring someone – once you’ve answered, you can send invitations too.',
                      ),
                    // PUBLIC-PAGE-PLAN: this event on the host's own website –
                    // a club's site wants that club and nothing else. Quiet on
                    // purpose: most events never need it.
                    if (isHost)
                      EventPanelRow(
                        icon: Icons.code,
                        title: 'Put it on a website',
                        subtitle: 'The code to show this event on your own site',
                        onTap: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          final embed = await svc.eventEmbed();
                          if (!context.mounted) return;
                          if (embed == null) {
                            messenger.showSnackBarCapped(
                              const SnackBar(content: Text("Couldn't get the code just now – try again in a moment.")),
                            );
                            return;
                          }
                          await showWebsiteEmbedSheet(
                            context,
                            kind: 'one',
                            code: '${embed['embed_code'] ?? ''}',
                            preview: '${embed['embed_preview'] ?? ''}',
                            public: embed['public'] != false,
                            buildId: widget.buildId,
                            tokens: t,
                          );
                        },
                      ),
                    // MEDIA-AUDIT U4: on an event anyone with the link may open,
                    // guests are how it spreads – they get the poster and the
                    // flyer too (the email header and the artwork stay hosts').
                    if (_canOpenShareables(svc))
                      EventPanelRow(
                        icon: Icons.photo_library_outlined,
                        title: isHost ? 'Shareables' : 'Poster and flyer',
                        subtitle: isHost
                            ? 'Poster, flyer, link preview and invite message'
                            : 'A picture of this event to post or print',
                        onTap: () => _openShareables(context, svc).then(refresh),
                      ),
                  ],
                ),
                ],
                // (Why a guest can't invite says so on the Send invitations
                // row.)
              ],
            ),
          );
        },
      ),
    );
  }

  /// WHO CAN GET IN — the three choices as full rows, each saying what it
  /// does, so nothing truncates and nothing needs an info button. Choosing
  /// applies it and goes back. Settings › Who opens it (`EventSettingsDoor`).
  Widget _accessPage(BuildChannelService svc) {
    var busy = '';

    return StatefulBuilder(
      builder: (context, setLocal) {
        final t = EventPanelScope.maybeOf(context)?.tokens ??
            _lastTokens ??
            _mimiPanelTokens;
        final rung = _accessKey(svc);

        Future<void> choose((String, IconData, String, String, String) o) async {
          if (o.$1 == rung || busy.isNotEmpty) return;
          final back = EventPanel.popper(context);
          final messenger = ScaffoldMessenger.of(context);
          setLocal(() => busy = o.$1);
          try {
            final cameByLink = await _writeAccess(o.$1);
            if (!context.mounted) return;
            // THE SWITCH IS A DECISION: people who only came by the link stop
            // getting in the moment it is invite-only, so ask about them
            // before going back. Closing the sheet decides nothing – People
            // still marks them "came by link", and the desk keeps the row.
            // TEAMS-PLAN §1: the domain door, about the ones not at it.
            if ((o.$1 == 'private' || o.$1.startsWith('domain:')) && cameByLink > 0) {
              await showLinkKeepSheet(
                context,
                svc,
                count: cameByLink,
                door: 'people_sheet',
              );
              if (!context.mounted) return;
            }
            back();
            messenger.showSnackBarCapped(
              SnackBar(
                content: Text('Now: ${o.$3}'),
                duration: const Duration(milliseconds: 1500),
              ),
            );
          } catch (e) {
            if (!context.mounted) return;
            setLocal(() => busy = '');
            messenger.showSnackBarCapped(
              SnackBar(content: Text('$e'), backgroundColor: Colors.red),
            );
          }
        }

        return EventPanelPage(
          title: 'Who can get in',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ONE CARD for the two choices, split by its hairlines. The
              // chosen one is tinted and ticked rather than given a border of
              // its own — no bordered box per row.
              EventPanelCard(
                children: [
                  for (final o in _accessOptionsFor(svc))
                  InkWell(
                    onTap: busy.isEmpty ? () => choose(o) : null,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
                      color: o.$1 == rung
                          ? t.accent.withValues(alpha: 0.08)
                          : Colors.transparent,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          eventPanelIconDot(
                            t,
                            o.$2,
                            color: o.$1 == rung ? eventPanelInk(t, house: context.house) : t.textMuted, house: context.house,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  o.$3,
                                  style: TextStyle(
                                    fontSize: MimiType.rowTitle,
                                    fontWeight: FontWeight.w700,
                                    color: t.textStrong,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  o.$4,
                                  style: TextStyle(
                                    fontSize: MimiType.rowLine,
                                    height: 1.35,
                                    color: t.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 22,
                            height: 22,
                            child: busy == o.$1
                                ? const CircularProgressIndicator(strokeWidth: 2)
                                : (o.$1 == rung
                                    ? Icon(Icons.check_circle, size: 22, color: eventPanelInk(t, house: context.house))
                                    : null),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'A change applies straight away, to anyone who opens the link.',
                style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
              ),
              const SizedBox(height: 18),
              // WHO CAN BRING SOMEONE: the other half of who gets in.
              ListenableBuilder(
                listenable: svc,
                builder: (context, _) {
                  final guestsInvite = svc.eventDetails['invite_policy'] != 'hosts';
                  // THE ONE SETTING ROW (UX-AUDIT-13 X3), the same row Settings
                  // → Who draws for this switch – it was a row with a stock
                  // Material switch in it.
                  return EventPanelCard(children: [EventPanelSwitchRow(
                    icon: Icons.person_add_alt,
                    title: 'Guests can invite others',
                    subtitle: guestsInvite
                        ? 'How a night gets bigger than the list you started with'
                        : 'Guests can come, but only you and your co-hosts invite',
                    value: guestsInvite,
                    onChanged: (v) => svc.setEventDetails({'invite_policy': v ? 'members' : 'hosts'}),
                  )]);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  /// The QR, big enough to scan off a laptop screen.
  Widget _qrPage(String data) {
    return EventPanelPage(
      title: 'QR code',
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: QrImageView(
              data: data,
              version: QrVersions.auto,
              size: 240,
              backgroundColor: Colors.white,
              gapless: true,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'Scan to open the event on another device.',
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // PEOPLE HUB — the app's social surface, one scroll, two sections:
  //
  //   ACCESS   The visibility ladder and activity sharing. First
  //            because it is two chips and a line of text — short, fixed
  //            height, and the thing an owner comes here to check.
  //   PEOPLE   Chat and Invite side by side — peers, neither nested under the
  //            other — then the member roster, inline and collapsible.
  //
  // The roster used to sit behind a summary card in a stacked overlay, which
  // made "who is in this app" a second click and left the hub reading as a
  // share sheet.
  //
  // Notes left the UI entirely (the plumbing stays): a per-build note thread
  // competed with Chat for the same slot and lost.
  // ===========================================================================
  // (`_openSettings` went with the gear: every door to Settings opens Make
  // it yours on it now – `EventSettingsDoor`, ONE-PANEL-PLAN.)

  // REMOVED: _visibilityLabel / _visibilityIcon / _showVisibilityDialog.
  // Callerless since the Share hub absorbed visibility, and they were the last
  // place still speaking the three-rung vocabulary ("Link – signed-in users
  // with the link"). Leaving them would have let the retired link-less rung
  // back into the UI the moment anyone re-wired them. The People hub's ladder
  // is now the only visibility surface.

  // In-app file upload for the FileInput component: pick → presign → PUT,
  // returns the hosted URL (or null on cancel/failure). Same validated
  // presign flow as prompt attachments — user-namespaced keys, pinned
  // content types, server-side re-verification on any later fetch.
  // THE PICTURE DOOR FOR A BLOCK (Journey 17): the cover's picker – search
  // Photos, GIFs and named things, or Upload, which runs the one upload every
  // image goes through.
  Future<String?> _pickPictureForPage(BuildChannelService svc) async {
    String? picked;
    final result = await showPicturePicker(context, svc: svc, door: 'block', onPicture: (url) => picked = url);
    return switch (result) {
      PicturePickerResult.picked => picked,
      PicturePickerResult.upload => await _pickAndUploadFile('image'),
      null => null,
    };
  }

  Future<String?> _pickAndUploadFile(String accept) async {
    const extsByAccept = {
      'image': ['png', 'jpg', 'jpeg', 'webp', 'gif', 'heic', 'heif'],
      'pdf': ['pdf'],
      'csv': ['csv', 'tsv', 'txt'],
      'audio': ['mp3', 'm4a', 'aac', 'wav', 'ogg'],
    };
    const mimeByExt = {
      'png': 'image/png',
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'webp': 'image/webp',
      'gif': 'image/gif',
      'pdf': 'application/pdf',
      'csv': 'text/csv',
      'tsv': 'text/csv',
      'txt': 'text/csv',
      'mp3': 'audio/mpeg',
      'm4a': 'audio/mp4',
      'aac': 'audio/aac',
      'wav': 'audio/wav',
      'ogg': 'audio/ogg',
    };

    final exts =
        extsByAccept[accept] ?? extsByAccept.values.expand((e) => e).toList();

    // Tracks how far we got, folded into the failure line so ONE log entry is
    // self-diagnosing even in a minified build where the exception is opaque.
    var stage = 'pick';
    try {
      // FileType.image is the reliable path for images on web; FileType.custom
      // + allowedExtensions has known web quirks (and can throw opaquely).
      final isImagePick = accept == 'image';
      debugPrint(
        'FileInput[$accept]: opening picker '
        '(${isImagePick ? "image" : "custom exts=$exts"})',
      );
      final result = await FilePicker.platform.pickFiles(
        type: isImagePick ? FileType.image : FileType.custom,
        allowedExtensions: isImagePick ? null : exts,
        withData: true,
      );
      if (result == null || result.files.isEmpty) {
        debugPrint('FileInput: picker returned nothing (cancelled)');
        return null;
      }
      final file = result.files.first;
      debugPrint(
        'FileInput: picked "${file.name}" '
        'ext=${file.extension} bytes=${file.bytes?.length ?? -1}',
      );
      if (file.bytes == null) {
        debugPrint('FileInput: file.bytes is null (web withData failed?)');
        return null;
      }

      final ext = (file.extension ?? '').toLowerCase();
      final kind = extsByAccept['image']!.contains(ext)
          ? 'image'
          : ext == 'pdf'
          ? 'pdf'
          : 'csv';
      var picked = file.bytes!;
      var name = file.name;
      // An iPhone HEIC photo goes up as a JPEG (MEDIA-AUDIT U7).
      if (isHeicExt(ext)) {
        final heic = await uploadableHeic(picked, name);
        if (heic == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBarCapped(const SnackBar(content: Text(kHeicUnreadable)));
          }
          return null;
        }
        (picked, name) = heic;
      }
      final contentType = isHeicExt(ext) ? 'image/jpeg' : (mimeByExt[ext] ?? 'application/octet-stream');

      // Shrunk BEFORE the cap, so a photo too big as taken but fine once
      // shrunk is accepted (services/image_shrink.dart).
      final bytes = kind == 'image'
          ? await shrinkImageForUpload(picked, contentType)
          : picked;

      final cap = kind == 'image'
          ? 4500000
          : kind == 'pdf'
          ? 8000000
          : 2000000;
      if (bytes.length > cap) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBarCapped(
            SnackBar(
              content: Text('File too large (max ${cap ~/ 1000000}MB)'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return null;
      }

      stage = 'presign';
      debugPrint(
        'FileInput: requesting presigned URL (type=$contentType kind=$kind)',
      );
      final urls = await widget.userChannelSvc.requestPromptUploadUrl(
        name,
        contentType,
        kind,
        size: bytes.length,
      );

      stage = 'put';
      debugPrint('FileInput: presign OK, PUTting ${bytes.length} bytes');
      await UserChannelService.uploadBytesToUrl(
        urls['upload_url']!,
        bytes,
        contentType,
      );
      debugPrint('FileInput: upload complete → ${urls['file_url']}');
      return urls['file_url'];
    } catch (e, st) {
      // Log the real error (visible in the browser/console) — in a minified
      // release build e.toString() can be useless ("Instance of 'minified:…'").
      // The [stage] makes this ONE line tell us where it broke.
      debugPrint('FileInput upload failed at [$stage]: $e\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(
              _friendlyError(
                e,
                "Couldn't upload that file – check your connection, or a browser extension (ad/privacy blocker) may be blocking it.",
              ),
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
      return null;
    }
  }

  // In-app VIDEO upload for the VideoEmbed component. Pick a video from any
  // device, hand the bytes to Cloudflare Stream's one-time upload URL (which
  // transcodes for cross-device playback and auto-generates a poster), and
  // return {playback_url, thumbnail_url} for the component to store. The user
  // does nothing technical — no hosting, no links. Returns null on cancel/fail.
  Future<Map<String, String>?> _pickAndUploadVideo() async {
    // Capture the app-level messenger up front so the timer snackbar survives
    // even after this dialog/screen context changes.
    final messenger = ScaffoldMessenger.of(context);
    try {
      // NATIVE streams from DISK (withData: false — a 2GB 4K clip never sits
      // whole in RAM); web has no file paths, so it keeps in-memory bytes.
      final result = await FilePicker.platform.pickFiles(
        type: FileType.video,
        withData: kIsWeb,
      );
      if (result == null || result.files.isEmpty) return null;
      final file = result.files.first;

      // NATIVE: silently compress large videos first (web/small → original). We
      // await this so the size check + any denial happen BEFORE we bind a video,
      // never leaving a broken "processing" placeholder. During this the caller's
      // dialog shows "Preparing video…" — the upload snackbar comes AFTER, so the
      // two never overlap. Compression yields a PATH; the source below reads
      // chunks from it on demand.
      VideoByteSource? source;
      if (kIsWeb) {
        if (file.bytes != null) source = MemoryVideoSource(file.bytes!);
      } else {
        final compressedPath = await maybeCompressVideo(file.path, file.size);
        source = await fileVideoSource(compressedPath ?? file.path);
        // Rare pickers hand back bytes but no usable path — degrade to memory.
        if (source == null && file.bytes != null) {
          source = MemoryVideoSource(file.bytes!);
        }
      }
      if (source == null) return null;

      // Cap on the FINAL (post-compression) size — a big 4K source that shrinks
      // under 200MB is allowed; only a genuinely-too-large clip is refused.
      const cap = 200 * 1000 * 1000; // 200 MB
      if (source.length > cap) {
        messenger.showSnackBarCapped(
          const SnackBar(
            content: Text(
              'That video is too large (over 200MB even after compression). Please trim it or lower its resolution.',
            ),
            backgroundColor: Colors.red,
            duration: Duration(seconds: 7),
          ),
        );
        return null;
      }

      // RESUMABLE (tus) upload first: chunked with real progress, and it
      // survives network drops / app backgrounding by resuming from the
      // server's confirmed byte offset. Falls back to the legacy one-shot
      // multipart POST when the server doesn't offer tus.
      final src = source;
      final tus = await widget.userChannelSvc.requestVideoTusUpload(src.length);
      final urls = tus ?? await widget.userChannelSvc.requestVideoUploadUrl();
      if (urls == null) {
        messenger.showSnackBarCapped(
          const SnackBar(
            content: Text("Video uploads aren't set up on this platform yet"),
            backgroundColor: Colors.red,
          ),
        );
        return null;
      }

      // Hand off to the BACKGROUND upload with a live percent snackbar and return
      // the (deterministic) playback URL now. The caller's dialog closes as we
      // return, so this snackbar is the ONLY indicator from here — no overlap.
      // (Notifier intentionally not disposed — tiny, and the snackbar may still
      // be animating out when we finish.)
      final progressValue = ValueNotifier<double>(0);
      // mimiVoice (uncapped): live progress must outlive the 5s cap.
      final progress = messenger.showSnackBar(
        mimiVoice(
          SnackBar(
            content: VideoUploadSnack(progress: progressValue),
            duration: const Duration(hours: 2), // until we close it
          ),
        ),
      );

      final uploadFuture = tus != null
          ? TusVideoUploader.upload(
              urls['tus_url']!,
              src,
              onProgress: (p) => progressValue.value = p,
            ).then((r) => (ok: r.ok, status: null as int?, error: r.error))
          // Legacy one-shot fallback needs the whole file in one request —
          // read it once here (only on this rare path).
          : src
                .read(0, src.length)
                .then(
                  (all) => UserChannelService.uploadVideoMultipart(
                    urls['upload_url']!,
                    all,
                    file.name,
                    onProgress: (p) => progressValue.value = p,
                  ),
                );

      uploadFuture.then((res) {
        progress.close();
        messenger.showSnackBarCapped(
          SnackBar(
            content: Text(
              res.ok
                  ? 'Video uploaded – it may take a moment to finish processing.'
                  : "Video upload failed – ${res.error}. Tap Change video to retry.",
            ),
            backgroundColor: res.ok ? null : Colors.red,
            duration: Duration(seconds: res.ok ? 4 : 7),
          ),
        );
      });

      return {
        'playback_url': urls['playback_url'] ?? '',
        'thumbnail_url': urls['thumbnail_url'] ?? '',
      };
    } catch (e) {
      debugPrint('video upload failed: $e');
      return null;
    }
  }

  // In-app voice upload for the VoiceRecorder component: presign (BUILD-scoped,
  // so the server can enforce the per-app audio quota) → PUT the recorded bytes
  // → return the hosted URL (or null on failure). Mirrors _pickAndUploadFile but
  // for raw recorded bytes rather than a picked file.
  Future<String?> _uploadAudio(
    BuildChannelService svc,
    List<int> bytes,
    String mime,
    String ext,
  ) async {
    var stage = 'cap';
    try {
      if (bytes.length > 2000000) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBarCapped(
            const SnackBar(
              content: Text('Recording too large (max ~60s)'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return null;
      }
      final name = 'voice_${DateTime.now().millisecondsSinceEpoch}.$ext';

      stage = 'presign';
      final urls = await svc.requestAudioUploadUrl(name, mime, size: bytes.length);
      if (urls == null) {
        // Server refused (quota reached, or uploads unconfigured) — it already
        // returns a message we surface.
        return null;
      }

      stage = 'put';
      await UserChannelService.uploadBytesToUrl(
        urls['upload_url']!,
        bytes,
        mime,
      );
      return urls['file_url'];
    } catch (e, st) {
      debugPrint('VoiceRecorder upload failed at [$stage]: $e\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(
              _friendlyError(
                e,
                "Couldn't save that recording – check your connection.",
              ),
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
      return null;
    }
  }

  // Show a clean "Exception: message" if we have one; otherwise (minified or
  // opaque throwable) fall back to a human message instead of "Instance of …".
  String _friendlyError(Object e, String fallback) {
    final s = e.toString();
    if (s.startsWith('Exception: ')) return s.replaceFirst('Exception: ', '');
    if (s.startsWith('Instance of') || s.length > 140) return fallback;
    return s;
  }

  /// UX-AUDIT M10: pick a photo and put it on the request being typed. The
  /// send consumes it (`_sendEdit`), exactly like the capture tool's crop.
  Future<void> _attachToEdit() async {
    final url = await _pickAndUploadFile('image');
    if (url == null || url.isEmpty || !mounted) return;
    setState(() {
      _pendingEditAttachments = [
        ..._pendingEditAttachments,
        {'kind': 'image', 'url': url, 'name': 'Photo ${_pendingEditAttachments.length + 1}'},
      ];
    });
  }

}


// EDITING IS NOT TAKING PART (walk, Journey 35) – what `_onAction` holds back
// while the host is in Make it yours and not in Preview.
//
// What a guest does that writes: their answer, a claim, a signature, a vote
// – and any page action whose steps write (`_actionWrites`).
const _guestIntents = {
  '__rsvp_set__', '__rsvp_answer__', '__claim_assign__', '__pay_member__', '__guestbook_sign__',
  '__review_submit__', '__qa_submit__', '__waitlist_join__', '__waitlist_leave__', '__date_poll_vote__',
  '__place_vote_vote__', '__place_vote_suggest__', '__currently_add__', '__memory_add__', '__game_move__',
};

// The step kinds that never write (the server's `@client_only_types`, plus
// the client's own local writes).
const _noWriteTypes = {
  'show_toast', 'trigger_haptic', 'scroll_to_top', 'scroll_to', 'celebrate', 'copy_to_clipboard',
  'share_sheet', 'open_url', 'navigate', 'start_timer', 'stop_timer', 'set_local_fields',
};

/// Whether tapping [actionId] while editing is a guest's write, held for
/// Preview. [actions] is the page's `actions` table.
@visibleForTesting
bool editingRefuses(Object? actions, String actionId) {
  if (actionId.startsWith('__')) return _guestIntents.contains(actionId);
  final action = actions is Map ? actions[actionId] : null;
  // THE HOST'S OWN TOOLS ARE NOT TAKING PART (walk Oct 10 2026, F24): the
  // save behind an inline editor – the pitch, the tagline – is a host-only
  // `update_state`, so it read as a guest's write and was refused here, and
  // the words a host typed in Make it yours went back to the template's when
  // they left the field. The server stages those for Save
  // (`Writes.stage_host_words`); nothing a guest can fire is host-only.
  if (action is Map && (action['host_only'] == true || action['owner_only'] == true)) return false;
  return _actionWrites(actions, action, 0);
}

bool _actionWrites(Object? actions, Object? a, int depth) {
  if (depth > 6) return true;
  if (a is String) return _actionWrites(actions, actions is Map ? actions[a] : null, depth + 1);
  if (a is! Map) return false;
  final type = '${a['type'] ?? ''}';
  if (_noWriteTypes.contains(type)) return false;
  if (type == 'update_state') return !'${a['target'] ?? ''}'.startsWith(r'$local.');
  if (type == 'sequence') {
    final steps = a['steps'];
    return steps is List && steps.any((s) => _actionWrites(actions, s, depth + 1));
  }
  if (type == 'conditional') {
    bool branch(Object? b) => b is List ? b.any((s) => _actionWrites(actions, s, depth + 1)) : _actionWrites(actions, b, depth + 1);
    return branch(a['then']) || branch(a['else']);
  }
  return true;
}
