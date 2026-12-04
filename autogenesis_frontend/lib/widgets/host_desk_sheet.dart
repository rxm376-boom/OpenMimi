// RUN IT — the host desk (owner only). Mimi the event manager.
//
// ASSISTANT-BLUEPRINT (Sep 21 2026): how much Mimi is handling on top, then
// Needs you · Coming up · Done as tabs (the whole desk as three columns when
// "Open" is tapped on a wide window), and everything the desk opens opening
// inside it. The server decides every position, time and control; this
// draws them. The parts: desk_tabs (the tabs), desk_pages (what opens inside),
// desk_jobs (Mimi's jobs and the saved answers).
//
// Not a chatbox. The sheet leads with the DETERMINISTIC brief the server
// computes for the event's current phase (just created → invited →
// closing in → day of → after; always-on events get activity only), as
// rows that each carry their own action. The model is used in exactly
// two places: drafting the words of a nudge the owner edits and sends, and
// the approve-once auto-chase template.
//
// RUN-IT-PLAN: the ask box at the bottom no longer leaves. Asking turns the
// desk itself into the conversation (a back arrow returns to the rows), and
// whatever Mimi proposes is drawn as a desk row with its one button — the
// same card, the same confirms, the same verbs.
// "Tell Mimi what to watch" is the same box: the request comes back as a row
// with the host's sentence, and nothing is set up until they tap it.
//
// Every action here calls an existing host-gated channel event; the desk
// adds no authority of its own.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../renderer/design_tokens.dart';
import '../renderer/export_download_stub.dart'
    if (dart.library.js_interop) '../renderer/export_download_web.dart';
import '../services/build_channel_service.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import 'relative_time.dart';
import '../ui/event_alert_form.dart';
import '../ui/alerts_compose_screen.dart' show showAlertsComposeDialog;
import 'send_time_picker.dart';
import 'brand_kit.dart' show offerColoursFromSavedLogo, pickPictureBytes;
import 'event_details_sheet.dart' show openFactInSettings;
import 'chip_in_handles.dart' show askChipInHandles;
import 'mimi_ui.dart' show MimiGroupLabel, MimiSegment, MimiSwitch, MimiToggle, TextRole, roleStyle, MimiType, kMimiGood, withoutLeadingEmoji;
import 'desk_view_sheet.dart';
import 'mimi_decision.dart';
import '../services/funnel_client.dart';
import 'centered_content.dart';
import 'review_sheet.dart';
import 'event_panel.dart';
import 'handle_all_sheet.dart' show showHandleAllSheet;
import 'idea_groups.dart';
import 'host_thread_panel.dart' show showHostThread;
import 'link_keep_sheet.dart' show showLinkKeepSheet;
import 'setup_facts_block.dart';
import 'mimi_panel_theme.dart';
import 'mimi_star.dart';
import 'round_off_sheet.dart' show roundOffDoneLine;
import 'stale_words_prompt.dart' show askToUpdateWords;
import 'run_it_again_sheet.dart';
import 'text_invites_panel.dart' show showTextInvites;
import 'time_shape_flows.dart' show afterFactChange, runItAgainFlow;
import 'house_palette.dart';

part 'host_desk_sheet/nudge_chase_sheets.dart';
part 'host_desk_sheet/words_sheet.dart';
part 'host_desk_sheet/approvals_sheet.dart';
part 'host_desk_sheet/photos_waiting_sheet.dart';
part 'host_desk_sheet/alert_activity_pages.dart';
part 'host_desk_sheet/desk_tabs.dart';
part 'host_desk_sheet/desk_pages.dart';
part 'host_desk_sheet/desk_jobs.dart';

/// "just now" / "12 minutes ago" / "3 hours ago" / "2 days ago" – the
/// server's `relative_since` words (event_brief.ex), counted on the device so
/// they keep time while the desk stays open.
String sinceWords(DateTime since, DateTime now) {
  final mins = now.difference(since).inMinutes;
  if (mins < 2) return 'just now';
  if (mins < 60) return '$mins minutes ago';
  final hours = mins ~/ 60;
  if (hours < 24) return '$hours ${hours == 1 ? 'hour' : 'hours'} ago';
  final days = mins ~/ 1440;
  return '$days ${days == 1 ? 'day' : 'days'} ago';
}

/// A desk row's "From 4 minutes ago – …" line that keeps time (WALK-LOG
/// journey 7: it said 4 for as long as the desk stayed open).
class SinceLine extends StatefulWidget {
  const SinceLine({super.key, required this.since, required this.rest, this.style, this.maxLines, this.clock});

  final DateTime since;
  final String rest;
  final TextStyle? style;
  final int? maxLines;

  /// The time now; the device's when null. A test's hook.
  final DateTime Function()? clock;

  @override
  State<SinceLine> createState() => _SinceLineState();
}

class _SinceLineState extends State<SinceLine> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
        'From ${sinceWords(widget.since, (widget.clock ?? DateTime.now)())} – ${widget.rest}',
        style: widget.style,
        maxLines: widget.maxLines,
        overflow: TextOverflow.ellipsis,
      );
}

/// What the host tapped. The screen maps each to its existing surface
/// (share sheet, event details, reminders, the Blast composer, …).
class HostDeskIntent {
  final String kind;
  final Map<String, dynamic> action;
  const HostDeskIntent(this.kind, this.action);
}

/// Open the desk. `onIntent` receives the intents the sheet does not handle
/// itself (share, details, reminders, blast, open_rsvp_list, open_poll,
/// open_orders, ask). Nudges (draft → edit → send), close_rsvp and the auto-chase setup
/// are handled inside.
Future<void> showHostDeskSheet(
  BuildContext context,
  BuildChannelService svc, {
  required Future<void> Function(HostDeskIntent intent) onIntent,
  DesignTokens? tokens,
  Future<String?> Function(String prompt, List<String> channels)? onWatch,
  String? initialQuestion,
  UserChannelService? userSvc,
  String? initialTab,
}) {
  // THE EVENT PANEL, like every other second layer inside an event: a panel
  // from the right on a wide window, a tall sheet on a narrow one, in the
  // event's own palette. Everything the desk opens from here (a nudge, the
  // approvals, the auto-chase, Settings) pushes onto the same panel.
  return showEventPanel<void>(
    context: context,
    tokens: tokens,
    builder: (panelCtx) => EventPanelPage(
      title: "Mimi's Desk",
      titleWidget: _DeskTitle(svc: svc),
      // The host's door to their own Preview. Icons only here: the panel is
      // the narrow desk. (The set-up and "Message people" buttons left the
      // header on Sep 25 2026 and their classes went on Sep 26.)
      actions: [
        DeskPreviewButton(svc: svc, tokens: tokens),
      ],
      scroll: false,
      child: _HostDeskSheet(
        svc: svc,
        onIntent: onIntent,
        tokens: tokens ?? EventPanelScope.maybeOf(panelCtx)?.tokens,
        embedded: true,
        onDismiss: () => EventPanel.close(panelCtx),
        onWatch: onWatch,
        initialQuestion: initialQuestion,
        userSvc: userSvc,
        initialTab: initialTab,
      ),
    ),
  );
}

/// THE WHOLE DESK ("Open" on a wide window): the event's frame, with Needs
/// you, Coming up and Done side by side (desk-wide-drafts.html, last
/// drawing; owner, Sep 21 2026). The standing column is the same desk as
/// tabs; this is the one layout only a wide screen gets. Back returns to the
/// event.
Future<void> showHostDeskFull(
  BuildContext context,
  BuildChannelService svc, {
  required Future<void> Function(HostDeskIntent intent) onIntent,
  DesignTokens? tokens,
  Future<String?> Function(String prompt, List<String> channels)? onWatch,
  UserChannelService? userSvc,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (routeCtx) {
        final t = tokens;
        final desk = _HostDeskSheet(
          svc: svc,
          onIntent: onIntent,
          tokens: t,
          embedded: true,
          console: true,
          onDismiss: () => Navigator.of(routeCtx).pop(),
          onWatch: onWatch,
          userSvc: userSvc,
        );
        // ON THE PANEL'S OWN GROUND, not a panel on the page (draft A, Sep 28
        // 2026): the columns stood in a bordered panel with their cards
        // inside it – a card in a card. The ground is the one the desk's
        // cards sit on in the event's column, so they read the same.
        return Scaffold(
          backgroundColor: t?.surface ?? context.house.ground,
          body: SafeArea(
            child: CenteredContent(
              maxWidth: kChromeMaxWidth,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(kChromeHorizontalPadding, 0, kChromeHorizontalPadding, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 64,
                      child: Row(
                        children: [
                          EventPanelCircleButton(
                            tokens: t,
                            icon: Icons.arrow_back,
                            tooltip: 'Back to the event',
                            onPressed: () => Navigator.of(routeCtx).pop(),
                          ),
                          const SizedBox(width: 12),
                          // MIMI BETWEEN THE TWO NAMES (owner, Sep 28 2026:
                          // "cleaner" than the dot) – her calm face, as beside
                          // the Rundown's title. A SCREEN'S TITLE, the size
                          // every top row's is, in the event's heading face;
                          // the event's name gives way first.
                          Expanded(
                            child: Semantics(
                              header: true,
                              label: "Mimi's Desk, ${svc.appTitle ?? 'your event'}",
                              excludeSemantics: true,
                              child: Row(
                                children: [
                                  Text(
                                    "Mimi's Desk",
                                    maxLines: 1,
                                    style: roleStyle(TextRole.title, tokens: t, house: context.house),
                                  ),
                                  const SizedBox(width: 10),
                                  const MimiStar(pose: MimiPose.calm, size: 30),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      svc.appTitle ?? 'your event',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: roleStyle(TextRole.title, tokens: t, house: context.house),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          // Preview – on every frame of the desk, and NAMED
                          // here: the whole desk only opens on a wide window
                          // (deskToolButton).
                          DeskPreviewButton(svc: svc, tokens: t, labelled: true),
                          const SizedBox(width: 8),
                          // Mimi's jobs, on the title row: it turns the desk
                          // below to the jobs screen the way a notification
                          // turns a desk (BuildChannelService.deskFocus).
                          DeskAutopilotButton(svc: svc, tokens: t, labelled: true),
                        ],
                      ),
                    ),
                    Expanded(
                      child: t == null ? MimiPanelTheme(child: desk) : desk,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// THE SAME DESK, STANDING OPEN — the desktop event page keeps it in a pane
/// beside the event rather than behind a button.
///
/// One implementation, two frames. A sheet is something you summon and
/// dismiss, so it carries a grab handle, a title and a close button; a pane
/// is already open and its section header says what it is, so it carries
/// none of them. Everything below that line — the rows, the manager's read,
/// the nudges, the switches, every intent — is the same code, because a desk
/// that differed by where it was drawn is two desks to keep in step.
class HostDeskPanel extends StatelessWidget {
  const HostDeskPanel({
    super.key,
    required this.svc,
    required this.onIntent,
    this.tokens,
    this.onWatch,
    this.userSvc,
    this.autopilotInHeader = false,
  });

  /// The frame's header carries Autopilot ([DeskAutopilotButton]), so the
  /// switch's row does not (the column beside a wide event, owner, Sep 28
  /// 2026).
  final bool autopilotInHeader;

  final BuildChannelService svc;
  final Future<void> Function(HostDeskIntent intent) onIntent;

  /// Set up one of Mimi's watch proposals (see [_HostDeskSheet.onWatch]).
  final Future<String?> Function(String prompt, List<String> channels)? onWatch;

  /// The host's alerts live on the USER channel (see [_HostDeskSheet.userSvc]).
  final UserChannelService? userSvc;

  /// The EVENT's palette, when the desk is standing beside an event. Null on
  /// any surface that isn't one, and then Mimi's own panel theme is used —
  /// which is also why the wrapper is conditional rather than always on:
  /// [MimiPanelTheme] re-inks every inherited text and icon style to its own
  /// near-black, which is exactly right over Mimi blue and exactly wrong over
  /// a dark event.
  final DesignTokens? tokens;

  @override
  Widget build(BuildContext context) {
    final desk = _HostDeskSheet(
      svc: svc,
      onIntent: onIntent,
      embedded: true,
      tokens: tokens,
      onWatch: onWatch,
      userSvc: userSvc,
      autopilotInHeader: autopilotInHeader,
    );

    return tokens == null ? MimiPanelTheme(child: desk) : desk;
  }
}

/// AUTOPILOT, IN A FRAME'S HEADER – the whole desk's title row, named, and
/// the column beside a wide event, as a round button at the header's end
/// (owner, Sep 28 2026: up from the switch's row, where the header had room).
/// It turns the desk below to Autopilot the way a notification turns a desk
/// (BuildChannelService.deskFocus); green "Auto" while every job is Mimi's.
class DeskAutopilotButton extends StatelessWidget {
  const DeskAutopilotButton({super.key, required this.svc, this.tokens, this.labelled = false});

  final BuildChannelService svc;
  final DesignTokens? tokens;
  final bool labelled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: svc,
        builder: (_, _) => _JobsPill(
          tokens: tokens,
          auto: svc.desk?['handling'] is Map && (svc.desk!['handling'] as Map)['all'] == true,
          compact: !labelled,
          // The header's other round buttons are 38.
          size: 38,
          onTap: () => svc.deskFocus.value = 'jobs',
        ),
      );
}

/// ONE LOOK FOR THE DESK'S HEADER BUTTONS (owner, Sep 25 2026: "on wide
/// screens all the toolbar names show up, on non-wide only the icon – they
/// should be consistent"). Every button in a frame's header is drawn the
/// same way: named on the whole desk, which only a wide window opens; the
/// round icon everywhere narrower – the panel on a device and the column
/// beside a wide event, whose header stays one line. The name is the
/// tooltip when it is not shown.
Widget deskToolButton({
  required Key key,
  required String label,
  required IconData icon,
  required VoidCallback onPressed,
  required bool labelled,
  DesignTokens? tokens,
  String? tooltip,
}) {
  if (!labelled) {
    return EventPanelCircleButton(key: key, tokens: tokens, tooltip: tooltip ?? label, icon: icon, onPressed: onPressed);
  }
  return Builder(
    builder: (context) => FilledButton.icon(
    key: key,
    style: eventPanelPillStyle(tokens, compact: true, house: context.house),
    onPressed: onPressed,
    icon: Icon(icon, size: 17),
    label: Text(label),
    ),
  );
}

/// PREVIEW (owner, Sep 25 2026: a button up top, not a row in Coming up) –
/// Play it through, from every frame of the desk. It turns the desk that is
/// showing to it (BuildChannelService.deskFocus), which runs the desk's own
/// `play_run` intent, the same one the row ran.
class DeskPreviewButton extends StatelessWidget {
  const DeskPreviewButton({super.key, required this.svc, this.tokens, this.labelled = false});

  final BuildChannelService svc;
  final DesignTokens? tokens;
  final bool labelled;

  @override
  Widget build(BuildContext context) {
    return deskToolButton(
      key: const ValueKey('desk-preview'),
      tokens: tokens,
      label: 'Preview',
      tooltip: 'Preview – everything that goes out, with the page beside it',
      icon: Icons.play_arrow_rounded,
      labelled: labelled,
      onPressed: () => svc.deskFocus.value = 'preview',
    );
  }
}

/// The desk's title with Mimi beside it: heads-up while something waits in
/// Needs you, calm otherwise – the same count the event's desk button wears.
class _DeskTitle extends StatelessWidget {
  const _DeskTitle({required this.svc});

  final BuildChannelService svc;

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) => Row(
        children: [
          MimiStar(pose: deskNeedsCount(svc.desk, holding: svc.setupHolds) > 0 ? MimiPose.headsUp : MimiPose.calm, size: 34),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              "Mimi's Desk",
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.headingStyle('h3').copyWith(
                    fontSize: MimiType.panelTitle,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: t.textStrong,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HostDeskSheet extends StatefulWidget {
  const _HostDeskSheet({
    required this.svc,
    required this.onIntent,
    this.embedded = false,
    this.onDismiss,
    this.tokens,
    this.onWatch,
    this.initialQuestion,
    this.userSvc,
    this.console = false,
    this.initialTab,
    this.autopilotInHeader = false,
  });
  final BuildChannelService svc;

  /// Autopilot rides the frame's header, not the switch's row.
  final bool autopilotInHeader;
  final Future<void> Function(HostDeskIntent intent) onIntent;

  /// RUN-IT-PLAN §3: set up a watch the host confirmed on its row — the
  /// host's own sentence through the automation router, on the USER channel,
  /// which this widget does not hold. Returns the router's summary of what it
  /// made; throws with a sentence when it could not. Null hides the button.
  /// [channels] are the opt-ins the host picked on the row ("push", "email");
  /// in-app is implied and the server re-adds it.
  final Future<String?> Function(String prompt, List<String> channels)? onWatch;

  /// RUN-IT-PLAN §3: the host's own alerts are notification rules on the USER
  /// channel — their delivery, pause, test, change and delete all live there.
  /// Null (no user channel) leaves each alert row with its pause only.
  final UserChannelService? userSvc;

  /// Open straight into the conversation with this already asked (the
  /// day-before brief's tap-through).
  final String? initialQuestion;

  /// The event's palette, or null for Mimi's own.
  final DesignTokens? tokens;

  /// Drawn INSIDE a pane that already has a header and no way to be
  /// dismissed, so the sheet's own chrome (the drag handle, the title row and
  /// the close button) would each be a lie about what this is.
  final bool embedded;

  /// THE WHOLE DESK ("Open" on a wide window): Needs you, Coming up and Done
  /// side by side instead of as tabs. Everything else is the same desk.
  final bool console;

  /// Open on this tab ("needs" | "coming" | "done" | "jobs") instead of the
  /// one the desk would choose.
  final String? initialTab;

  /// Leave the desk before an intent that takes the host somewhere else (into
  /// edit mode, onto the page). A pane passes nothing: it is not going
  /// anywhere, and popping from inside one used to pop the EVENT SCREEN.
  final VoidCallback? onDismiss;

  @override
  State<_HostDeskSheet> createState() => _HostDeskSheetState();
}

class _HostDeskSheetState extends State<_HostDeskSheet> {
  Map<String, dynamic>? _desk;
  bool _loading = true;
  final _ask = TextEditingController();

  /// The setup fact being written from the details row, so its chip can say so.
  String? _busyFact;

  // ── THE TABS, AND WHAT OPENS INSIDE THE DESK (ASSISTANT-BLUEPRINT) ───────

  /// The tab the host picked; null lets the desk choose (Needs you when
  /// anything waits, else Coming up).
  String? _tab;

  /// What is open inside the desk, deepest last (`kind`: line | fix | answer
  /// | jobs | answers | ideas | alerts). See host_desk_sheet/desk_pages.dart.
  final List<Map<String, dynamic>> _pages = [];

  /// The Needs-you row whose words are being rewritten in place.
  String? _editingRow;
  final _rowEdit = TextEditingController();

  /// Rows, lines and jobs with a call on the wire.
  final Set<String> _busy = {};

  /// A question's answer being written, and whether to keep it for next time.
  final _answerEdit = TextEditingController();
  bool _saveAnswer = true;

  /// A Coming-up line (or a Done line's Fix) being rewritten, and "always".
  String? _editingLine;
  final _lineEdit = TextEditingController();
  bool _lineAlways = false;

  bool _jobsBusy = false;
  bool _openedTracked = false;

  /// Lines and rows whose "See who" is open (by key).
  final Set<String> _seeWho = {};

  /// The row a notification turned the desk to ("needs#<id>" on
  /// [BuildChannelService.deskFocus]), tinted until the host changes tab.
  String? _focusRow;

  /// setState for the part files' extensions (setState is protected).
  void _update(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  /// A notification asked the desk to look somewhere (BuildChannelService
  /// .deskFocus): turn to it, and clear the ask.
  void _onFocus() {
    final f = widget.svc.deskFocus.value;
    if (f == null || !mounted) return;
    // The header's door. Only the desk ON TOP answers it: the column beside
    // a wide event stays mounted under the whole desk and the panel, and one
    // tap must not open Play it through twice.
    if (f == 'preview') {
      if (ModalRoute.of(context)?.isCurrent ?? true) {
        widget.onIntent(const HostDeskIntent('play_run', <String, dynamic>{}));
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.svc.deskFocus.value = null);
      // Preview changes nothing on this desk, so nothing else asks for the
      // frame that clears the ask.
      WidgetsBinding.instance.ensureVisualUpdate();
      return;
    }
    // "needs#<row id>": the tab, and the row on it a notification is about.
    final hash = f.indexOf('#');
    setState(() {
      _asking = false;
      _pages.clear();
      _focusRow = hash < 0 ? null : f.substring(hash + 1);
      if (f == 'jobs') {
        _pages.add({'kind': 'jobs'});
      } else {
        _tab = hash < 0 ? f : f.substring(0, hash);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.svc.deskFocus.value = null);
  }

  // THE DESK WEARS THE EVENT IT IS RUNNING.
  //
  // These were five compile-time constants, which is why every style in this
  // file was `const` — and why the desk stayed Mimi blue inside a peach
  // event. They are the same five roles, resolved against the event's tokens
  // when there are any and falling back to the exact values they used to
  // hold when there are not. Three more join them for literals that were
  // repeated inline: the card ground, body ink, and field hairline.
  //
  // The STATUS colours below (green / amber / red, the icon-bubble chips)
  // deliberately do NOT move: those carry meaning — on track, needs you,
  // cancelled — and re-tinting them to the brand would spend the one signal
  // in here that has to survive every theme.
  DesignTokens? get _t => widget.tokens;
  Color get _ink => _t?.accent ?? context.house.text;
  Color get _onInk => _t?.onAccent ?? Colors.white;
  // TRANSPARENT INSIDE A PANE: the pane already painted a ground (the event's
  // `surface`), and the desk repainting `bg` over it would put a second,
  // slightly different colour inside a rounded box that has its own. The
  // SHEET still paints — it is the surface, not a guest on one.
  Color get _bg => _t == null
      ? context.house.ground
      : (widget.embedded ? Colors.transparent : _t!.bg);
  Color get _border => _t?.border ?? context.house.hairline;
  Color get _field => _t?.border ?? context.house.field;
  Color get _body => _t?.textStrong ?? context.house.text;
  Color get _muted => _t?.textMuted ?? context.house.muted;
  Color get _outline => _t?.textFaint ?? context.house.faint;

  // THE HOUSE SHAPES (DESIGN-SYSTEM.md) in the event's colours, from the ONE
  // copy in widgets/event_panel.dart. Those helpers take the tokens explicitly
  // — the standing pane is not inside a panel, so nothing could be read from a
  // panel scope — and a null `_t` draws the platform house colours. These thin
  // wrappers only fix the desk's density (compact) so every call site reads
  // as it did.
  Color get _ground => eventPanelGround(_t, house: context.house);
  Color get _houseInk => eventPanelInk(_t, house: context.house);
  Color get _cardFill => eventPanelCardColor(_t, house: context.house);

  /// A text role (text_roles.dart) in the event's faces and colours – how the
  /// desk sizes its words, instead of a number per line.
  TextStyle _role(TextRole role, {Color? color}) => roleStyle(role, tokens: _t, color: color, house: context.house);

  /// RENDER-PLAN part 2: a line cap is set for 1x text, where it keeps a row
  /// compact. At iOS's 3.1x the same three lines hold a third of the words,
  /// and "If Turkey is still unclaimed on Fri 18 Sep" drew as "If Turkey is
  /// still unclaimed …" — the date, which is the point, cut off. A cap now
  /// holds the same amount of WORDS at every size.
  int _lines(int atOneX) => (atOneX * MediaQuery.textScalerOf(context).scale(1)).ceil();

  /// A section heading: the event's heading face, 17, heavy — not small caps.
  ///
  /// RENDER-PLAN part 2: the same rule as a desk row — on a narrow desk at a
  /// large font the trailing control left the heading less than nothing
  /// (243px over at iOS's 3.1x), so there it drops under the heading.
  Widget _section(String label, {Widget? trailing, EdgeInsets padding = const EdgeInsets.only(top: 6, bottom: 10)}) {
    final heading = Text(label, style: _role(TextRole.section));
    return Padding(
      padding: padding,
      child: trailing == null
          ? Row(children: [Expanded(child: heading)])
          : LayoutBuilder(
              builder: (context, c) {
                final scale = MediaQuery.textScalerOf(context).scale(1);
                if (c.maxWidth < 280 * scale) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [heading, const SizedBox(height: 4), trailing],
                  );
                }
                return Row(children: [Expanded(child: heading), trailing]);
              },
            ),
    );
  }

  /// ONE CARD per group, rows split by hairlines. [indent] clears a row's icon
  /// dot (14 + 36 + 14); rows without one pass 0.
  Widget _houseCard(List<Widget> rows, {double indent = 64}) =>
      EventPanelCard(tokens: _t, platform: _t == null, indent: indent, children: rows);

  /// An icon in a circle on the quiet ground.
  Widget _dot(IconData icon, {Color? color, double size = 36}) =>
      eventPanelIconDot(_t, icon, color: color, size: size, house: context.house);

  /// Icon-only: a round button on the quiet ground.
  Widget _circleButton({required IconData icon, String? tooltip, required VoidCallback? onPressed, double size = 38}) =>
      EventPanelCircleButton(tokens: _t, icon: icon, tooltip: tooltip, onPressed: onPressed, size: size);

  /// The ONE main action on a row: a stadium in the event's accent.
  ButtonStyle _primaryStyle({double height = 36}) =>
      eventPanelPrimaryStyle(_t, compact: true, height: height, house: context.house);

  /// An everyday action: a stadium on the quiet ground with the ink.
  ButtonStyle _pillStyle({double height = 36}) =>
      eventPanelPillStyle(_t, compact: true, height: height, house: context.house);

  /// A quiet link: ink, no ground.
  ButtonStyle _linkStyle({EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 6)}) =>
      eventPanelLinkStyle(_t, compact: true, padding: padding, house: context.house);

  /// An on/off switch in the event's accent.
  Widget _toggle({required bool value, required ValueChanged<bool>? onChanged}) =>
      MimiToggle(value: value, onChanged: onChanged, tokens: _t);

  @override
  void initState() {
    super.initState();
    _desk = widget.svc.desk;
    widget.svc.addListener(_onSvc);
    // APPEARING is not a reason to re-read. The desktop pane mounts on the
    // same open that the event screen reads the desk for its badge, and a
    // sheet usually opens moments after that read — so take the read already
    // on the wire, or one that just landed. Every act below re-reads fresh.
    if (widget.initialTab == 'jobs') {
      _pages.add({'kind': 'jobs'});
    } else {
      _tab = widget.initialTab;
    }
    widget.svc.deskFocus.addListener(_onFocus);
    // A column that opened FOR the ask (a notification on a wide event, the
    // desk put away) mounts after it was made.
    if (widget.svc.deskFocus.value != null) WidgetsBinding.instance.addPostFrameCallback((_) => _onFocus());
    _load(fresh: false);
    _startHints();
    final q = widget.initialQuestion?.trim();
    if (q != null && q.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _askNow(q);
      });
    }
  }

  // Any desk read that lands — the screen's badge refresh after an RSVP, the
  // manager's read arriving a moment after the rows — replaces what is drawn.
  // This used to compare only the note, so a standing pane kept showing the
  // rows from when it mounted while the badge beside it moved on.
  void _onSvc() {
    if (!mounted) return;
    // An add finished (landed, or was cleared): the row it answered may be
    // gone now, so re-read rather than show "Add it" on a page that has it.
    final pending = {for (final p in widget.svc.pendingAdds) '${p['id']}'};
    final finished = _seenPending.difference(pending).isNotEmpty;
    _seenPending = pending;
    if (finished) _load();
    final d = widget.svc.desk;
    if (d == null) return;
    if (!identical(d, _desk)) setState(() => _desk = d);
  }

  /// The adds that were building when the event last changed.
  Set<String> _seenPending = const {};

  @override
  void dispose() {
    widget.svc.removeListener(_onSvc);
    widget.svc.deskFocus.removeListener(_onFocus);
    _hintTimer?.cancel();
    _rowEdit.dispose();
    _answerEdit.dispose();
    _lineEdit.dispose();
    _ask.dispose();
    _askFocus.dispose();
    _askScroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool fresh = true}) async {
    final d = await (fresh ? widget.svc.hostDesk() : widget.svc.currentDesk());
    if (!mounted) return;
    setState(() {
      _desk = d ?? _desk;
      _loading = false;
    });
    _trackOpened();
  }

  Future<void> _tap(Map<String, dynamic> row) async {
    final action = row['action'] is Map ? Map<String, dynamic>.from(row['action']) : <String, dynamic>{};
    final kind = (action['kind'] ?? '').toString();
    switch (kind) {
      // ONE COMPOSER (MESSAGES-PLAN): a row's "Nudge" opens "Message people"
      // on the row's own audience, with the people it is about and the row's
      // written-out words (`draft`, from the server – never a model call),
      // ready to edit.
      case 'nudge':
        await showAlertsComposeDialog(
          context,
          widget.svc,
          initialAudience: (action['audience'] ?? 'everyone').toString(),
          initialMessage: action['draft']?.toString(),
          items: (action['items'] is List) ? (action['items'] as List).map((e) => '$e').toList() : const [],
          title: _composeTitle(action, row),
          // UX-AUDIT-5 M3: an audience the RSVP counts don't carry (who
          // hasn't picked days) brings its own number on the row.
          reach: action['count'] is num ? (action['count'] as num).toInt() : null,
          suggested: true,
          door: 'row',
        );
        if (mounted) _load();
        return;
      // CARE-PLAN §3: a watcher's proposal. A blast opens the composer
      // seeded with the watcher's words (the host still taps Send); a chat
      // proposal with a draft posts to the group chat after a confirm; one
      // without a draft (a waiting question) opens the chat to reply.
      case 'blast':
        if (action['draft'] != null) {
          await showAlertsComposeDialog(
            context,
            widget.svc,
            initialAudience: (action['audience'] ?? 'everyone').toString(),
            initialMessage: action['draft']?.toString(),
            title: '${row['title'] ?? ''}',
            suggested: true,
            door: 'row',
            writtenBy: action['voice'] == 'mimi' ? 'mimi' : null,
          );
          if (mounted) _load();
          return;
        }
        _dismissFor(kind);
        await widget.onIntent(HostDeskIntent(kind, action));
        return;
      case 'chat':
        final draft = action['draft']?.toString();
        if (draft != null && draft.trim().isNotEmpty) {
          final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Post this to the chat?'),
              content: Text(draft, style: const TextStyle(fontSize: MimiType.body, height: 1.4)),
              actions: [
                TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Not now')),
                FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Post')),
              ],
            ),
          );
          if (ok == true) {
            final err = await widget.svc.sendMessage(draft.trim());
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBarCapped(
              SnackBar(content: Text(err ?? 'Posted to the chat.'), backgroundColor: err == null ? null : Colors.red),
            );
            _load();
          }
          return;
        }
        _dismissFor(kind);
        await widget.onIntent(HostDeskIntent(kind, action));
        return;
      // MANAGER-PLAN §2: a verb proposal — the platform's own action, run
      // as this host's tap. The row's args ride along untouched.
      case 'act':
        final verb = '${action['verb'] ?? ''}';
        if (verb.isEmpty) return;
        final args = action['args'] is Map ? Map<String, dynamic>.from(action['args']) : <String, dynamic>{};
        // FACTS-HANDOFF §3: an answer proposal with no draft is a question the
        // event's own details could not answer, so the host writes it. The row
        // already carries WHICH question; this supplies only the words.
        // UX-AUDIT-2 M5: a guest's private question opens their thread – the
        // whole conversation, and the host's answer written under it – rather
        // than a bare box. Answered from there; the row settles on reload.
        if (verb == 'reply_private') {
          final key = args['key']?.toString() ?? '';
          if (key.isEmpty) return;
          await showHostThread(context, widget.svc, memberKey: key, name: args['name']?.toString());
          if (mounted) _load();
          return;
        }
        if (verb == 'answer_question' && (args['text']?.toString() ?? '').trim().isEmpty) {
          final typed = await _composeAnswer(context, '${row['detail'] ?? ''}');
          if (typed == null || !mounted) return;
          args['text'] = typed;
        }
        // Words to guests are always shown before they go, even approved ones.
        // An answer posted in the Q&A box is read by everyone who opens the
        // page afterwards, so it belongs in this list beside the blast and the
        // chat post rather than going out on one tap.
        if ((verb == 'send_blast' || verb == 'post_chat' || verb == 'answer_question') &&
            (args['text']?.toString() ?? '').isNotEmpty) {
          final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(verb == 'post_chat'
                  ? 'Post this in the chat?'
                  : verb == 'answer_question'
                      ? 'Answer this on the page?'
                      : 'Send this?'),
              content: Text('${args['text']}', style: const TextStyle(fontSize: MimiType.body, height: 1.4)),
              actions: [
                TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Not now')),
                FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: Text(verb == 'post_chat'
                        ? 'Post'
                        : verb == 'answer_question'
                            ? 'Answer'
                            : 'Send')),
              ],
            ),
          );
          if (ok != true) return;
        }
        // Some verbs are the owner's alone. Checked here as well as on the
        // channel so a co-host gets a plain sentence, not an error toast.
        if (action['owner_only'] == true && !widget.svc.isOwner) {
          ScaffoldMessenger.of(context).showSnackBarCapped(
            const SnackBar(content: Text('Only the owner can run it again.')),
          );
          return;
        }
        // A verb that brings something into existence confirms first, in the
        // SERVER's words — the same words the event details sheet uses for
        // the same operation, so two doors into one action cannot end up
        // describing it differently. Distinct from the draft confirm above,
        // which is about the words going to guests rather than the act.
        final confirmSpec = action['confirm'];
        // RUN-IT-AGAIN: a confirm that asks WHO COMES ALONG is a choice, not a
        // yes/no — the same page Settings' "Run it again" opens, in the
        // server's words, and the pick rides to the verb as `people`.
        if (confirmSpec is Map && confirmSpec['choose_people'] == true) {
          if (!mounted) return;
          final pick = await showRunItAgainSheet(
            context,
            widget.svc,
            title: confirmSpec['title']?.toString(),
            body: confirmSpec['body']?.toString(),
            ok: confirmSpec['ok']?.toString(),
            tokens: widget.tokens,
          );
          if (pick == null || !mounted) return;
          args['people'] = pick.people;
          // UX-AUDIT-6 H1: and the people who waited, when the host said so.
          if (pick.waitlist) args['waitlist'] = true;
          if (pick.stock == 'left') args['stock'] = 'left';
          if (pick.lots == 'none') args['lots'] = 'none';
        } else if (confirmSpec is Map) {
          final agreed = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('${confirmSpec['title'] ?? 'Are you sure?'}'),
              content: Text('${confirmSpec['body'] ?? ''}', style: const TextStyle(fontSize: MimiType.body, height: 1.4)),
              actions: [
                TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('${confirmSpec['ok'] ?? 'Do it'}')),
              ],
            ),
          );
          if (agreed != true || !mounted) return;
        }
        try {
          final reply = await widget.svc.managerActFull(verb, args, concern: row['id']?.toString());
          if (!mounted) return;
          // DESK-PLAN §5: WHAT FOLLOWS, offered with the result. Moving a date
          // is private until somebody is told, and the telling was a row the
          // host had to notice on a desk they had just closed. The change
          // notice is still that row — this is the same act, at the moment it
          // is obviously wanted. Declining it loses nothing.
          final summary = reply['summary']?.toString() ?? 'Done.';
          final next = reply['next'];
          final nextAction = (next is Map && next['action'] is Map)
              ? Map<String, dynamic>.from(next['action'] as Map)
              : null;
          ScaffoldMessenger.of(context).showSnackBarCapped(
            SnackBar(
              content: Text(summary),
              duration: Duration(seconds: nextAction == null ? 4 : 8),
              action: nextAction == null
                  ? null
                  : SnackBarAction(
                      label: '${(next as Map)['label'] ?? 'Next'}',
                      onPressed: () {
                        if (!mounted) return;
                        _tap(<String, dynamic>{
                          'id': row['id'],
                          'title': row['title'],
                          'action': nextAction,
                        });
                      },
                    ),
            ),
          );
        } catch (e) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text('$e'), backgroundColor: Colors.red));
        }
        _load();
        return;
      // MANAGER-PLAN §3: a page change. A tidy is applied here (owner).
      // An add is ACCEPTED IN THE BACKGROUND (Sep 17 2026) – the same lane as
      // an Idea: the row shows it building, the host stays on the desk, and
      // the page says "Added … · Undo" when it lands. It used to take over
      // the screen with edit mode and a draft.
      case 'tidy':
        if (!_editsPage) {
          ScaffoldMessenger.of(context).showSnackBarCapped(const SnackBar(content: Text('Only a host can change the event.')));
          return;
        }
        try {
          // THE SAVE RULE: it waits in the host's edits (owner, Sep 26 2026),
          // and the line says so – the event they are looking at is the live
          // one, which has not changed yet.
          final summary = await widget.svc.managerShape(
            nid: '${action['nid'] ?? ''}',
            prop: '${action['prop'] ?? ''}',
            value: action['value'],
            stage: true,
          );
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBarCapped(
            SnackBar(content: Text(widget.svc.lastWriteWaiting ? '$summary. $_kWaitingLine' : summary)),
          );
        } catch (e) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text('$e'), backgroundColor: Colors.red));
        }
        _load();
        return;
      // AI-DOOR-PLAN: the row that replaced the floating "unpublished changes"
      // bar. Look opens the edits, where Save and Discard already are.
      // WALK (Sep 23 2026): the event's words still name the old details.
      // The lines ride the row; the prompt is the save's own.
      case 'words':
        final lines = [
          for (final l in (action['lines'] is List ? action['lines'] as List : const []))
            if (l is Map) Map<String, dynamic>.from(l),
        ];
        await askToUpdateWords(context, widget.svc, lines: lines);
        if (mounted) _load();
        return;
      case 'draft':
        FunnelClient.instance.track('draft_reviewed', buildId: widget.svc.buildId, props: {
          'waiting': widget.svc.draftWaitingCount,
        });
        _dismissFor(kind);
        await widget.onIntent(HostDeskIntent(kind, action));
        return;
      case 'add':
        if (!_editsPage) {
          ScaffoldMessenger.of(context).showSnackBarCapped(const SnackBar(content: Text('Only a host can add to the event.')));
          return;
        }
        final card = action['card']?.toString() ?? '';
        if (card.isEmpty) return;
        await widget.svc.acceptAddition(card, door: 'gap');
        return;
      // ANNOUNCE-PLAN §3: the one row a called-off event's desk offers.
      // Owner-only server-side; the confirm's words ride with the row so
      // this door and the event details sheet say the same thing.
      case 'restore':
        final spec = action['confirm'];
        if (spec is Map) {
          // NOT `agreed` — Dart's switch cases share one scope, and the
          // 'act' case above already declares that name.
          final agreedRestore = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('${spec['title'] ?? 'Put it back on?'}'),
              content: Text('${spec['body'] ?? ''}', style: const TextStyle(fontSize: MimiType.body, height: 1.4)),
              actions: [
                TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Leave it off')),
                FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('${spec['ok'] ?? 'Back on'}')),
              ],
            ),
          );
          if (agreedRestore != true || !mounted) return;
        }
        final restoreErr = await widget.svc.restoreEvent();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(restoreErr ?? 'Back on – everyone has been told.'),
            backgroundColor: restoreErr == null ? null : Colors.red,
          ),
        );
        _load();
        return;
      // "N PEOPLE CAME BY THE LINK – KEEP THEM?" – the question a door that
      // went invite-only could not ask (or a sheet closed without an answer).
      // The same page every door opens, on top of the desk.
      case 'link_review':
        final linkCount = action['count'];
        await showLinkKeepSheet(
          context,
          widget.svc,
          count: linkCount is num && linkCount > 0 ? linkCount.toInt() : 1,
          door: 'desk_row',
          tokens: widget.tokens,
        );
        if (mounted) _load();
        return;
      // "N photos waiting for you": the pictures, each Show everyone or Keep
      // hidden, on top of the desk. The host decides every one.
      case 'review_photos':
        await showPhotosWaitingSheet(context, widget.svc);
        if (mounted) _load();
        return;
      // UX-AUDIT-2 H3: the same invitation again, to everyone who has not
      // opened it – emails at the sending domain's pace, account holders by
      // push. Held to once in two days by the server.
      case 'resend_invites':
        final resendCount = action['count'];
        final agreedResend = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Send the invitation again?'),
            content: Text(
              resendCount is num && resendCount > 0
                  ? '${resendCount.toInt()} people haven\'t opened it yet. They get the same invitation, in your words, once more.'
                  : 'Everyone who hasn\'t opened it gets the same invitation, in your words, once more.',
              style: const TextStyle(fontSize: MimiType.body, height: 1.4),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Not now')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Resend')),
            ],
          ),
        );
        if (agreedResend != true || !mounted) return;
        final resendErr = await widget.svc.resendInvites();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(
            content: Text(resendErr ?? 'On its way again.'),
            backgroundColor: resendErr == null ? null : Colors.red,
          ),
        );
        _load();
        return;
      case 'close_rsvp':
        final err = await widget.svc.rsvpClose();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(err ?? 'RSVPs are closed. You can still answer for someone.')),
        );
        _load();
        return;
      // UX-AUDIT-6 M2: the one row for everything reported or flagged.
      case 'review':
        await showReviewSheet(context, widget.svc, tokens: widget.tokens);
        if (mounted) _load();
        return;
      // UX-AUDIT-6 M3: the host's tick that somebody's money went back.
      case 'paid_back':
        final paidErr = await widget.svc.rsvpPaidBack('${action['member_key'] ?? ''}');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(paidErr ?? 'Marked as paid back.')),
        );
        _load();
        return;
      // …and when more than a few are owed: the list, marked "to pay back".
      case 'guest_list':
        final list = await widget.svc.exportGuestList(door: 'desk');
        if (!mounted) return;
        if (list == null) {
          ScaffoldMessenger.of(context).showSnackBarCapped(
            SnackBar(content: Text(widget.svc.lastGuestListError ?? "Couldn't get the list – try again.")),
          );
          return;
        }
        downloadTextFile(
          list['filename']?.toString() ?? 'guest-list.csv',
          list['mime']?.toString() ?? 'text/csv',
          list['content']?.toString() ?? '',
        );
        return;
      default:
        // share / details / reminders / blast / open_rsvp_list / open_poll /
        // open_orders —
        // the screen owns those surfaces.
        _dismissFor(kind);
        await widget.onIntent(HostDeskIntent(kind, action));
        return;
    }
  }

  /// FACTS-HANDOFF §3 — the host's own words for a question the event's
  /// details could not answer. Returns the trimmed text, or null if they
  /// backed out.
  ///
  /// A DIALOG RATHER THAN THE NUDGE SHEET, deliberately: the nudge sheet exists
  /// to draft, re-draft and address a message to a group of people, and none of
  /// those questions apply here — the audience is whoever opens the page, and
  /// the words are the host's own. Anonymity holds: the question is shown, the
  /// asker is not, because the server never sent one.
  Future<String?> _composeAnswer(BuildContext context, String question) async {
    final field = TextEditingController();
    final typedAnswer = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Answer on the event'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (question.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(question,
                    style: const TextStyle(fontSize: MimiType.body, height: 1.35, fontStyle: FontStyle.italic)),
              ),
            TextField(
              controller: field,
              autofocus: true,
              minLines: 2,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'Everyone who opens the page will see this',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Not now')),
          FilledButton(
            onPressed: () {
              final v = field.text.trim();
              if (v.isEmpty) return;
              Navigator.of(ctx).pop(v);
            },
            child: const Text('Answer'),
          ),
        ],
      ),
    );
    field.dispose();
    final out = typedAnswer?.trim();
    return (out == null || out.isEmpty) ? null : out;
  }

  // ASKING-PLAN: when Mimi asks the people who haven't answered – the days
  // that fit this event, each switchable and movable. Any host: it moves a
  // message, it hands nothing to Mimi.
  Future<void> _openAsking() async {
    await showAskingSheet(context, widget.svc);
    if (mounted) _load();
  }

  /// Intents that take the host OUT of the desk close it first; everything
  /// else opens on top of it (in the same panel) and comes back to it.
  // 'draft' (AI-DOOR-PLAN): "Your edits aren't live yet · Look" opens edit
  // mode on the event, so the desk gets out of the way.
  static const _leavesTheDesk = {'add', 'ask', 'open_rsvp_list', 'open_poll', 'open_orders', 'check_in', 'draft'};

  void _dismissFor(String kind) {
    if (!_leavesTheDesk.contains(kind)) return;
    if (widget.onDismiss != null) {
      widget.onDismiss!();
    } else if (!widget.embedded) {
      Navigator.of(context).pop();
    }
  }

  // ── ASK MIMI, ON THE DESK (RUN-IT-PLAN §1) ──────────────────────────────
  //
  // The question used to close the desk and open a floating card over the
  // page, whose buttons knew nothing about the desk they came from. Now the
  // desk BECOMES the conversation: the same panel, the same palette, and
  // every proposal drawn as a desk row. The thread is the server's per-host
  // history, the same one the floating card read, so nothing was lost.

  final _askFocus = FocusNode();
  final _askScroll = ScrollController();

  /// The desk is showing the conversation rather than the rows.
  bool _asking = false;
  bool _historyLoaded = false;
  bool _askSending = false;

  /// {role, content, actions?, pending?, error?} — actions only on live replies.
  final List<Map<String, dynamic>> _thread = [];

  /// A proposal the host already acted on, keyed "message:action", with the
  /// line to show in place of its button.
  final Map<String, String> _proposalDone = {};
  String? _proposalBusy;

  /// Email opt-in per watch proposal row. In-app and push are not a choice
  /// (see [_channelChips]); email starts off, as it did in the old dialog.
  final Map<String, Set<String>> _proposalChannels = {};

  /// EVENT-ALERTS-PLAN §3.4: how Mimi READ each watch proposal, fetched when
  /// the row first draws — `{state: reading|ready|refused|offline, reply?,
  /// message?}`. The row shows the platform's sentence before the host taps,
  /// and "Watch it" saves exactly that preview.
  final Map<String, Map<String, dynamic>> _watchPreview = {};

  /// What the host actually typed, per watch row, when the server sent it
  /// with the card (one alert from one message). Saved as "You asked"
  /// (WALK-LOG journey 4: the row and the alert quoted Mimi's rewording).
  final Map<String, String> _watchSaid = {};

  void _ensurePreview(String key, String prompt, String said) {
    if (_watchPreview.containsKey(key)) return;
    _watchPreview[key] = {'state': 'reading'};
    if (said.isNotEmpty) _watchSaid[key] = said;
    _readWatch(key, prompt);
  }

  Future<void> _readWatch(String key, String prompt) async {
    Map<String, dynamic> next;
    try {
      final reply = await widget.svc.previewWatch(prompt, said: _watchSaid[key]);
      next = {'state': 'ready', 'reply': reply};
    } on TimeoutException {
      // No reading came back: the row falls back to the host's own words and
      // the general route, exactly as it worked before the preview existed.
      next = {'state': 'offline'};
    } catch (e) {
      final msg = '$e'.replaceFirst('Exception: ', '');
      next = msg == "Mimi isn't connected right now."
          ? {'state': 'offline'}
          : {'state': 'refused', 'message': msg};
    }
    if (!mounted) return;
    setState(() => _watchPreview[key] = next);
  }

  /// "Watch it" on a previewed row: commit the held reading. A lapsed preview
  /// is read again silently and committed; with no reading at all, the old
  /// router path ([_HostDeskSheet.onWatch]) sets it up from the host's words.
  Future<String> _commitWatch(String key, String prompt) async {
    final channels = (_proposalChannels[key] ?? const <String>{}).toList();
    final preview = _watchPreview[key];
    if (preview?['state'] == 'offline' || preview?['reply'] is! Map) {
      final summary = await widget.onWatch!(prompt, channels);
      return 'Set up – ${summary ?? "it's under Coming up"}';
    }

    Map<String, dynamic> saved;
    try {
      saved = await widget.svc.commitWatch(
        '${(preview!['reply'] as Map)['token']}',
        channels: channels,
      );
    } on WatchPreviewExpired {
      final again = await widget.svc.previewWatch(prompt, said: _watchSaid[key]);
      if (mounted) setState(() => _watchPreview[key] = {'state': 'ready', 'reply': again});
      saved = await widget.svc.commitWatch('${again['token']}', channels: channels);
    }
    // Every previewed row already shows what Mimi read as its title, so the
    // line says only what happened.
    if (saved['status'] == 'existing') return 'You were already watching this';
    // AUTOMATIONS (Sep 25 2026): the host's alerts and the automations they
    // set up are one list, under Coming up – whichever store it landed in.
    // (It used to split: alerts under "Your alerts", the rest in Mimi's jobs.)
    if (saved['rule_id'] == null && saved['kind'] != null) return "Set up – it's under Coming up";
    return "Watching – it's under Coming up";
  }

  /// Ideas, the same way: three until asked.
  bool _allIdeas = false;

  // ── IDEAS AND ADDS IN FLIGHT (Sep 17 2026) ─────────────────────────────
  //
  // Everything the host can ADD from the desk runs through one lane (the
  // background addition: accept_addition), whichever door they used – an
  // Idea, or a "still needs doing" row's "Add it". The work shows where they
  // tapped; the page shows only the landing.

  /// The accepted addition building (or failed) for this card, if any.
  Map<String, dynamic>? _pendingFor(String? card) {
    if (card == null || card.isEmpty) return null;
    for (final p in widget.svc.pendingAdds) {
      if (p['card'] == card) return p;
    }
    return null;
  }

  /// In place of a row's button: "Adding…" while it builds, or Try again /
  /// clear when it did not work. Never a progress bar – one model call either
  /// comes back or it does not.
  Widget _addingStatus(Map<String, dynamic> rec, {required String door}) {
    if (rec['status'] != 'failed') {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, valueColor: AlwaysStoppedAnimation<Color>(_ink)),
          ),
          const SizedBox(width: 8),
          Text('Adding…', style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w700, color: _muted)),
        ],
      );
    }
    final id = rec['id']?.toString();
    final card = rec['card']?.toString() ?? '';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Retry only when the card is known: the planner is given the CARD's
        // own prompt, and the words on the row are not that prompt.
        if (id != null && card.isNotEmpty)
          TextButton(
            style: _linkStyle(),
            onPressed: () async {
              await widget.svc.dismissAddition(id);
              await widget.svc.acceptAddition(card, door: door);
            },
            child: const Text('Try again'),
          ),
        if (id != null)
          _circleButton(
            icon: Icons.close,
            size: 30,
            tooltip: 'Clear',
            onPressed: () => widget.svc.dismissAddition(id),
          ),
      ],
    );
  }

  /// IDEAS FOR THIS EVENT: the wants (server-computed, gaps excluded – those
  /// are rows above), plus any accepted idea still building or failed. A gap
  /// row's own add shows on that row instead, so it is not listed twice.
  /// Every host changes the page (UX-AUDIT-12, owner Sep 26 2026) – the
  /// server's `Writes.editor?`.
  bool get _editsPage => widget.svc.isOwner || widget.svc.isHost;

  /// The ideas as groups of the Needs you card (draft A, Sep 28 2026): each
  /// group's name a label inside it ("Being added", "Add to Plans", "Add to
  /// Memories"), not a section title over a card of its own. Read inside the
  /// column's own ListenableBuilder on the service.
  List<Widget> _ideaGroups(List<Map<String, dynamic>> rows) {
    if (!_editsPage) return const [];
    final onRows = <String>{
      for (final r in rows)
        if (r['action'] is Map && (r['action'] as Map)['kind'] == 'add') '${(r['action'] as Map)['card']}',
    };
    final building = widget.svc.pendingAdds.where((p) => !onRows.contains('${p['card']}')).toList();
    final ideas = widget.svc.additions;
    if (building.isEmpty && ideas.isEmpty) return const [];

    // TWO GROUPS, by the page an idea lands on (owner, Sep 25 2026): "Add
    // to Plans" and "Add to Memories" – they were four, named for the old
    // phases. Folded, a group shows its first two; "Show N more" opens
    // them all.
    // ONCE IT HAS HAPPENED, ONLY MEMORIES (walk, Journey 14): the day after
    // the dinner the desk still offered "The playlist for the night · Add".
    // Plans ideas are for a night still ahead.
    final over = '${_desk?['phase'] ?? ''}' == 'after';
    final groups = groupIdeas(ideas).where((g) => !over || g.key == 'memories').toList();
    const perGroup = 2;
    final hidden = _allIdeas
        ? 0
        : groups.fold<int>(0, (n, g) => n + (g.value.length > perGroup ? g.value.length - perGroup : 0));

    Widget ideaRow(Map<String, dynamic> a) => _ideaRow(
          lead: _emojiDot('${a['icon'] ?? ''}'),
          title: '${a['title'] ?? 'Something new'}',
          detail: '${a['blurb'] ?? ''}',
          actions: [
            FilledButton(
              style: _pillStyle(),
              onPressed: '${a['card'] ?? ''}'.isEmpty
                  ? null
                  : () => widget.svc.acceptAddition('${a['card']}', door: 'idea'),
              child: const Text('Add'),
            ),
          ],
          putDown: _circleButton(
            icon: Icons.close,
            size: 30,
            tooltip: 'Not for this event',
            onPressed: '${a['card'] ?? ''}'.isEmpty ? null : () => widget.svc.declineIdea('${a['card']}'),
          ),
        );

    return [
      if (building.isNotEmpty) ...[
        MimiGroupLabel('Being added', tokens: _t),
        for (final p in building)
          _ideaRow(
            lead: p['status'] == 'failed'
                ? _dot(Icons.refresh)
                : const MimiStar(pose: MimiPose.working, size: 36),
            title: (p['label']?.toString().trim().isNotEmpty ?? false) ? '${p['label']}' : 'Something new',
            detail: p['status'] == 'failed' ? "That didn't work – try again?" : 'Mimi is adding this to your event',
            actions: [_addingStatus(p, door: 'idea')],
          ),
      ],
      for (final g in groups) ...[
        MimiGroupLabel(ideaGroupTitle(g.key), tokens: _t),
        for (final a in (_allIdeas ? g.value : g.value.take(perGroup))) ideaRow(a),
      ],
      if (_allIdeas || hidden > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
          child: _jobLink(
            _allIdeas ? 'Show fewer' : 'Show $hidden more',
            () => setState(() => _allIdeas = !_allIdeas),
          ),
        ),
    ];
  }

  /// An idea's icon is the card's emoji, on the same quiet dot a row's has.
  Widget _emojiDot(String emoji) => emoji.isEmpty
      ? _dot(Icons.add)
      : Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: _ground, shape: BoxShape.circle),
          child: Text(emoji, style: const TextStyle(fontSize: MimiType.section)),
        );

  /// One idea row: the desk row's shape – dot, words, the pill under them
  /// and the ✕ on the right (draft A, Sep 28 2026, as Needs you's rows).
  Widget _ideaRow({required Widget lead, required String title, required String detail, required List<Widget> actions, Widget? putDown}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          lead,
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: _body)),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(detail, style: TextStyle(fontSize: MimiType.rowLine, color: _muted), maxLines: _lines(2), overflow: TextOverflow.ellipsis),
                ],
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
                ],
              ],
            ),
          ),
          if (putDown != null) ...[const SizedBox(width: 6), putDown],
        ],
      ),
    );
  }

  void _submitAsk() {
    final q = _ask.text.trim();
    if (q.isEmpty) return;
    _askNow(q);
  }

  Future<void> _openAsk() async {
    setState(() => _asking = true);
    if (_historyLoaded) return;
    _historyLoaded = true;
    try {
      final msgs = await widget.svc.loadAssistantHistory();
      if (!mounted || msgs.isEmpty) return;
      setState(() {
        // Restored turns carry no buttons — a proposal from last week is not
        // something to tap today.
        _thread.insertAll(0, [
          for (final m in msgs)
            if ((m['content'] ?? '').isNotEmpty)
              {'role': m['role'] ?? 'assistant', 'content': m['content']},
        ]);
      });
      _scrollThread();
    } catch (_) {
      // No history yet.
    }
  }

  Future<void> _askNow(String question) async {
    if (_askSending) return;
    await _openAsk();
    if (!mounted) return;

    final recent = _thread
        .where((m) => m['pending'] != true && m['error'] != true)
        .toList();
    final history =
        (recent.length > 8 ? recent.sublist(recent.length - 8) : recent)
            .map((m) => {'role': '${m['role']}', 'content': '${m['content']}'})
            .toList();

    final picture = _askPicture;
    setState(() {
      _thread.add({'role': 'user', 'content': question, if (picture != null) 'picture': picture});
      _thread.add({'role': 'assistant', 'content': '', 'pending': true});
      _askSending = true;
      _ask.clear();
      _askPicture = null;
    });
    _scrollThread();

    Map<String, dynamic> reply;
    try {
      final res = await widget.svc.askAssistant(
        question,
        history: history,
        picture: picture,
        // ASSISTANT-BLUEPRINT §3.5: her words arrive as she writes them.
        onDelta: (piece) {
          if (!mounted) return;
          setState(() {
            final i = _thread.lastIndexWhere((m) => m['pending'] == true);
            if (i != -1) _thread[i] = {..._thread[i], 'content': '${_thread[i]['content'] ?? ''}$piece'};
          });
          _scrollThread();
        },
      );
      reply = {
        'role': 'assistant',
        'content': res.answer,
        'actions': res.actions,
        'plan': res.plan,
      };
    } catch (_) {
      reply = {
        'role': 'assistant',
        'content': "Mimi couldn't answer that just now. Try again in a moment.",
        'error': true,
      };
    }
    if (!mounted) return;
    setState(() {
      final i = _thread.lastIndexWhere((m) => m['pending'] == true);
      if (i == -1) {
        _thread.add(reply);
      } else {
        _thread[i] = reply;
      }
      _askSending = false;
    });
    _scrollThread();
  }

  void _clearThread() {
    setState(() {
      _thread.clear();
      _proposalDone.clear();
      // Keyed by position in the thread, which a new thread reuses.
      _watchPreview.clear();
    });
    widget.svc.clearAssistantHistory();
  }

  void _scrollThread() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_askScroll.hasClients) {
        _askScroll.animateTo(
          _askScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  /// A chip over the box: a question is asked; a watch request FILLS the box,
  /// because the number in "tell me when __ are going" is the host's.
  void _useChip(Map<String, dynamic> chip) {
    final prompt = '${chip['prompt'] ?? ''}';
    if (prompt.trim().isEmpty) return;
    if (chip['kind'] == 'watch') {
      _ask.text = prompt;
      _ask.selection = TextSelection.collapsed(offset: prompt.length);
      _askFocus.requestFocus();
      setState(() {});
      return;
    }
    _askNow(prompt);
  }

  /// "Set up an alert or automation": the ask box, primed with "When " – an
  /// alert or something Mimi does, the host's sentence says which. Closes any
  /// page open inside the desk so the box is the thing in view.
  void _startWatch() {
    FunnelClient.instance.track('automation_add_opened', buildId: widget.svc.buildId);
    setState(() => _pages.clear());
    _useChip(const {'kind': 'watch', 'prompt': 'When '});
  }

  /// WHERE AN ALERT REACHES THE HOST, as delivery actually works.
  ///
  /// REACH (WORDS-PLAN): `Notifications.pick_channels/3` sends every alert
  /// in-app AND to the device whenever the person has the app, whatever the
  /// rule's channels say — the only choice a rule's channels still make is
  /// EMAIL. So this is one fixed statement and one toggle. The first cut drew
  /// a Push toggle, which was a control that changed nothing.
  ///
  /// [value] and [onChanged] carry the opt-ins ("email"), as the old dialog's
  /// `DeliveryChannels` did; in-app is implied and the server re-adds it.
  Widget _channelChips(
    Set<String> value,
    ValueChanged<Set<String>>? onChanged, {
    bool guests = false,
  }) {
    final email = value.contains('email');
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.notifications_active_outlined, size: 14, color: _outline),
            const SizedBox(width: 4),
            // RENDER-PLAN: wraps at a large font instead of running off the row.
            Flexible(
              child: Text(
                guests ? 'Guests get it in the event and on their device' : 'In-app and on your device',
                style: TextStyle(fontSize: MimiType.caption, color: _muted),
              ),
            ),
          ],
        ),
        InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onChanged == null
              ? null
              : () => onChanged(email ? <String>{} : {'email'}),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: email ? _cardFill : Colors.transparent,
              border: Border.all(
                color: email ? _houseInk.withValues(alpha: 0.35) : _border,
              ),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  email ? Icons.check : Icons.mail_outline,
                  size: 13,
                  color: email ? _houseInk : _outline,
                ),
                const SizedBox(width: 4),
                Text(
                  guests ? 'Email them too' : 'Email too',
                  style: TextStyle(
                    fontSize: MimiType.caption,
                    fontWeight: FontWeight.w700,
                    color: email ? _houseInk : _muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// AUTOMATIONS (owner, Sep 25 2026): WHAT THE HOST SET UP – their alerts
  /// and the automations they asked for, one list whichever store holds it
  /// (the server files both under area "yours"). Drawn as its own group
  /// under Coming up; the header's add button is how a new one starts.
  ///
  /// And the event's own automations that SPEAK to somebody (walk, Journey 36:
  /// the Meal Train's morning check and its "tomorrow is your night" ran
  /// under "Nothing set up yet" – a host never saw the words their neighbours
  /// would get). They follow the host's own, marked as built in.
  List<Map<String, dynamic>> _mine(Map<String, dynamic> desk) {
    final rows = _mapList(desk['running']);
    return [
      ...rows.where((r) => r['area'] == 'yours' || r['kind'] == 'alert'),
      ...rows.where((r) => r['area'] == 'built' && r['kind'] == 'automation' && (r['audience'] == 'guests' || r['audience'] == 'you')),
    ];
  }

  /// One of them: on or paused, when it last did something, and its page.
  Widget _mineRow(Map<String, dynamic> r) {
    final alert = r['kind'] == 'alert';
    final on = r['enabled'] == true;
    final last = r['last_run'] is Map ? (r['last_run'] as Map)['at'] : null;
    return InkWell(
      onTap: () => alert ? _openAlert(r) : _openAutomation(r),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(
          children: [
            _dot(
              on
                  ? (alert ? Icons.notifications_active_outlined : Icons.auto_mode_outlined)
                  : Icons.notifications_paused_outlined,
              size: 30,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${r['title']}',
                    maxLines: _lines(2),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w600, color: on ? _body : _muted),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    (!on
                            ? 'Paused'
                            : last != null
                                ? (alert ? 'Last told you ${_ago('$last')}' : 'Last ran ${_ago('$last')}')
                                : (alert ? 'Not triggered yet' : '${r['cadence'] ?? 'Not run yet'}')) +
                        (r['area'] == 'built' ? ' · built into your event' : ''),
                    style: TextStyle(fontSize: MimiType.rowLine, color: _muted),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: _outline),
          ],
        ),
      ),
    );
  }

  /// One of the host's page automations: the same page an alert gets.
  Future<void> _openAutomation(Map<String, dynamic> row) async {
    final user = widget.userSvc;
    if (user == null) return;
    await showEventPanel<void>(
      context: context,
      tokens: widget.tokens,
      builder: (_) => _AutomationPage(
        user: user,
        svc: widget.svc,
        rowId: '${row['id']}',
        tokens: widget.tokens,
        title: '${row['title'] ?? ''}',
      ),
    );
    if (mounted) _load();
  }

  /// One alert's page: where it reaches the host, pause, change it in words,
  /// send a test, delete. Everything the old Alerts panel's row menu did for
  /// a rule, on the calls it used.
  Future<void> _openAlert(Map<String, dynamic> row) async {
    final user = widget.userSvc;
    final id = int.tryParse('${row['id']}'.replaceFirst('alert:', ''));
    if (user == null || id == null) return;
    await showEventPanel<void>(
      context: context,
      tokens: widget.tokens,
      builder: (_) => _AlertPage(
        user: user,
        svc: widget.svc,
        ruleId: id,
        tokens: widget.tokens,
        rsvpActs: _alertsActs,
        onRsvpActs: widget.svc.isHost ? _setAlertsActs : null,
        chips: _channelChips,
      ),
    );
    if (mounted) _load();
  }

  static const _audienceNames = {
    'everyone': 'everyone',
    'going': "who's going",
    'maybe': 'the maybes',
    'coming': "who's coming",
    'not_responded': "who hasn't answered",
    // UX-AUDIT-3 M7.
    'unpaid': "who hasn't paid",
    // UX-AUDIT-5 M2.
    'unconfirmed': "who hasn't said since the move",
    'not_voted': "who hasn't voted",
    'not_voted_place': "who hasn't voted on the place",
    'waitlist': 'the waitlist',
    'guests': 'guests',
    'members': 'members',
  };

  /// A row's composer says what it is for, as the nudge sheet did: "Nudge
  /// the 5", "Ask the 3 again", else the row's own title.
  String _composeTitle(Map<String, dynamic> action, Map<String, dynamic> row) {
    final count = action['count'] is num ? (action['count'] as num).toInt() : null;
    final topic = '${action['topic'] ?? ''}';
    final audience = '${action['audience'] ?? ''}';
    if ((topic == 'chase' || audience == 'not_responded' || audience == 'not_voted' || audience == 'not_voted_place') &&
        count != null &&
        count > 0) {
      return 'Nudge the $count';
    }
    if (topic == 'moved' || audience == 'unconfirmed') {
      final n = widget.svc.unconfirmedCount;
      return n > 0 ? 'Ask the $n again' : 'Ask them again';
    }
    return '${row['title'] ?? ''}';
  }

  /// A proposal from the assistant, as the desk row it would have been:
  /// (icon, title, detail, button). Null for a kind this desk cannot run.
  (String, String, String, String)? _proposalShape(Map<String, dynamic> a) {
    final kind = '${a['kind'] ?? ''}';
    final owner = widget.svc.isOwner;
    switch (kind) {
      case 'remind':
      case 'automation':
        if (widget.onWatch == null || '${a['prompt'] ?? ''}'.trim().isEmpty)
          return null;
        return ('bell', '${a['prompt']}', '', 'Watch it');
      case 'blast':
        final who =
            _audienceNames['${a['audience'] ?? 'everyone'}'] ??
            '${a['audience']}';
        return ('megaphone', 'Message $who', '${a['message'] ?? ''}', 'Draft');
      case 'chat':
        return ('chat', 'Post in the chat', '${a['message'] ?? ''}', 'Post');
      // TWO DOORS (Sep 17 2026): a settings change – who sees what, who can
      // invite, the chat, photos, the RSVP rules – as the server checked it,
      // with the Settings page's own words for before → after.
      case 'details':
        final fields = a['fields'] is Map ? (a['fields'] as Map) : const {};
        if (fields.isEmpty) return null;
        if (a['confirm'] is Map) {
          final keys = fields.keys.map((k) => '$k').toSet();
          return _cardShape(
            keys.any(const {'photo_drop', 'photo_approval'}.contains)
                ? 'camera'
                : keys.contains('chat_closed')
                ? 'chat'
                : keys.any(const {'guest_privacy', 'guest_list', 'reveal_at', 'list_reveal_at'}.contains)
                ? 'eye-off'
                : keys.contains('invite_policy')
                ? 'users'
                : 'pin',
            a,
            fallbackTitle: 'Change the settings?',
          );
        }
        return (
          'pin',
          'Update the details',
          fields.entries
              .map((e) => '${'${e.key}'.replaceAll('_', ' ')}: ${e.value}')
              .join(' · '),
          'Update',
        );
      // Called off / back on: any host, and the card says everyone is told.
      case 'call_off':
        return _cardShape('calendar-x', a, fallbackTitle: 'Call it off?');
      // ROUND-DAY-PLAN §1: one of them, while the series carries on. The
      // card's confirm carries the exact words guests will get.
      case 'round_off':
        return _cardShape('calendar-x', a, fallbackTitle: 'Call this one off?');
      case 'back_on':
        return _cardShape('undo', a, fallbackTitle: 'Put it back on?');
      // UX-AUDIT M6: the guest list as a file – any host.
      case 'guest_list':
        return _cardShape('download', a, fallbackTitle: 'Download the guest list?');
      // CALLS-PLAN §3.2: the event's Zoom meeting, on the asking host's Zoom.
      case 'zoom':
        return _cardShape('link', a, fallbackTitle: 'Create the Zoom meeting?');
      // UX-AUDIT-4 M4: somebody onto the list by name – any host. The card's
      // words are the server's, checked as People's form checks them.
      case 'add_guest':
        if ('${a['name'] ?? ''}'.trim().isEmpty) return null;
        return _cardShape('user-check', a, fallbackTitle: 'Add them to the list?');
      // The owner's own: who co-hosts, the artwork, the event's own address.
      case 'cohost':
        if (!owner || '${a['user_id'] ?? ''}'.isEmpty) return null;
        return _cardShape('users', a, fallbackTitle: 'Change the co-hosts?');
      // UX-AUDIT-5 M5: hand the event to a co-host – the owner's, and only
      // ever because they asked.
      case 'hand_over':
        if (!owner || '${a['user_id'] ?? ''}'.isEmpty) return null;
        return _cardShape('users', a, fallbackTitle: 'Hand this event on?');
      // TEAMS-PLAN §2: who hosts it – the owner or one of their teams.
      case 'team':
        if (!owner) return null;
        return _cardShape('users', a, fallbackTitle: 'Change who hosts it?');
      // UX-AUDIT-12: the artwork and a saved look are every host's.
      case 'artwork':
        if (!_editsPage) return null;
        return _cardShape('party', a, fallbackTitle: 'Change the artwork?');
      // BRAND (owner, Sep 22 2026): colours and a logo onto the owner's
      // profile – account-level, like the public page.
      case 'brand':
        if (!owner) return null;
        return _cardShape('palette', a, fallbackTitle: 'Save to your brand?');
      case 'custom_address':
        if (!owner) return null;
        return _cardShape('link', a, fallbackTitle: 'Change its address?');
      // MODERATION RULES (owner, Sep 25 2026): what Mimi keeps out, in the
      // host's words – any host, the second door beside the job's rules box.
      case 'rules':
        return _cardShape('shield', a, fallbackTitle: 'Change what Mimi keeps out?');
      // UX-AUDIT-12: one of Mimi's messages – its words, on or off, when it
      // goes. Any host, like the words sheet.
      case 'message':
        if ('${a['line'] ?? ''}'.isEmpty) return null;
        return _cardShape('megaphone', a, fallbackTitle: 'Change one of Mimi\'s messages?');
      // UX-AUDIT-12 M3: the place vote's lock-in, beside the date's.
      case 'lock_place':
        if (a['collection'] == null || a['option'] == null) return null;
        return _cardShape('pin', a, fallbackTitle: 'Lock in ${a['place'] ?? 'the place'}?');
      // SAVED LOOKS: one of the owner's own looks, by name. Owner only – the
      // server never offers it to a co-host, and this desk never draws it for
      // one either.
      case 'look':
        if (!_editsPage || _lookId(a) == null) return null;
        return _cardShape('palette', a, fallbackTitle: 'Put on ${a['name'] ?? 'your look'}?');
      // PUBLIC-PAGE-PLAN part 2: the owner's public page – look, words,
      // layout, pins. Account-level, so the owner's alone.
      case 'page':
        if (!owner || a['params'] is! Map) return null;
        return _cardShape('globe', a, fallbackTitle: 'Change your public page?');
      case 'when':
        return (
          'calendar',
          'Set it for ${a['date'] ?? 'that date'}',
          'Reminders and the calendar follow it',
          'Set it',
        );
      // TIME-SHAPE-PLAN §1: a change to the event's facts, as the server
      // already checked it – its own confirm words and every before → after
      // line, one button.
      case 'change':
        final confirm = a['confirm'] is Map
            ? Map<String, dynamic>.from(a['confirm'] as Map)
            : const <String, dynamic>{};
        if (a['change'] is! Map) return null;
        final lines = _mapList(confirm['lines']);
        final keys = lines.map((l) => '${l['key']}').toSet();
        return (
          keys.any(const {'date', 'next_date', 'cadence', 'ends_on', 'deadline', 'start_time', 'end_time', 'shape'}.contains)
              ? 'calendar'
              : keys.any(const {'place', 'address'}.contains)
              ? 'pin'
              : keys.contains('cost')
              ? 'coins'
              : 'users',
          '${confirm['title'] ?? 'Change the event?'}',
          [
            if ('${confirm['body'] ?? ''}'.isNotEmpty) '${confirm['body']}',
            for (final l in lines) '${l['label']}: ${l['from']} → ${l['to']}',
          ].join('\n'),
          '${confirm['ok'] ?? 'Change it'}',
        );
      // A different occasion: the copy, not a change (owner only).
      case 'again':
        if (!owner) return null;
        final confirm = a['confirm'] is Map ? (a['confirm'] as Map) : const {};
        return (
          'restart',
          '${confirm['title'] ?? 'Run it again?'}',
          '${confirm['body'] ?? ''}',
          '${confirm['ok'] ?? 'Run it again'}',
        );
      case 'lock_date':
        return (
          'calendar',
          'Lock in ${a['date'] ?? 'the date'}',
          'The countdown starts from it',
          'Lock it in',
        );
      case 'close_rsvp':
        return (
          'user-check',
          'Close RSVPs',
          'You can still answer for someone',
          'Close',
        );
      case 'open_rsvp':
        return ('user-check', 'Reopen RSVPs', '', 'Reopen');
      case 'admit_next':
        return (
          'user-check',
          'Let the next person in',
          'First in line on the waitlist',
          'Let them in',
        );
      case 'next_round':
        return (
          'restart',
          'Start the next round',
          "This round's answers are archived",
          'Start',
        );
      // One of Mimi's jobs moving: the same switch as the jobs screen.
      case 'job':
        final to = '${a['to'] ?? ''}';
        if ('${a['id'] ?? ''}'.isEmpty || to.isEmpty) return null;
        const names = {'off': 'Off', 'ask': 'Ask me', 'handle': 'Handle it', 'on': 'On'};
        return (
          'tune',
          '${a['title'] ?? 'An Autopilot job'}',
          'From ${names['${a['from']}'] ?? 'where it is'} to ${names[to] ?? to}',
          switch (to) {
            'handle' => 'Hand it to Mimi',
            'ask' => 'Ask me first',
            'off' => 'Turn it off',
            _ => 'Change it',
          },
        );
      // Any change to the page – an addition, a reword, a new look – so the
      // card names none of them: the request is the detail.
      case 'edit':
        if (!_editsPage || '${a['prompt'] ?? ''}'.trim().isEmpty) return null;
        // WALK-LOG journey 4: "add live Lakers scores" for a private alert –
        // the card did not say guests would see it.
        return ('plus', 'Change the event', '${a['prompt']}\nIt goes on the event your guests see.', 'Do it');
    }
    return null;
  }

  /// A card the server already wrote: its title, body and before → after
  /// lines, one button.
  (String, String, String, String) _cardShape(
    String icon,
    Map<String, dynamic> a, {
    required String fallbackTitle,
  }) {
    final confirm = a['confirm'] is Map
        ? Map<String, dynamic>.from(a['confirm'] as Map)
        : const <String, dynamic>{};
    return (
      icon,
      '${confirm['title'] ?? fallbackTitle}',
      [
        if ('${confirm['body'] ?? ''}'.isNotEmpty) '${confirm['body']}',
        for (final l in _mapList(confirm['lines']))
          '${l['label']}: ${l['from']} → ${l['to']}',
      ].join('\n'),
      '${confirm['ok'] ?? 'Do it'}',
    );
  }

  Future<void> _runProposal(String key, Map<String, dynamic> a) async {
    if (_proposalBusy != null) return;
    final kind = '${a['kind'] ?? ''}';
    final messenger = ScaffoldMessenger.of(context);
    FunnelClient.instance.track('ask_mimi_card_tapped', buildId: widget.svc.buildId, props: {'kind': kind});

    switch (kind) {
      // BRAND (owner, Sep 22 2026): the owner's brand, through `set_brand`.
      // A logo with no brand colours yet then offers the logo's own colours –
      // the moment Profile settings offers them too.
      case 'brand':
        final colors = [
          for (final c in (a['colors'] is List ? a['colors'] as List : const []))
            if ('$c'.isNotEmpty) '$c',
        ];
        final logo = '${a['logo'] ?? ''}';
        await _runCard(
          key,
          () => widget.svc.setBrand(colors: colors, logo: logo),
          done: 'Saved to your brand',
        );
        final user = widget.userSvc;
        if (user != null && mounted && _proposalDone.containsKey(key)) {
          if (logo.isNotEmpty) {
            await offerColoursFromSavedLogo(context, user, logo, door: 'ask_mimi');
          } else {
            await user.getMyProfile();
          }
        }
        return;
      // MODERATION RULES: the job's own rules box's write, and – when the card
      // says checking is off – the jobs screen's own switch to Ask me, so a
      // rule never sits on an event nobody is checking.
      // THE MESSAGE CARD: each op is the static door's own write – the words
      // sheet's, the countdown's switch, "When Mimi asks", and the one door
      // for a message's time.
      case 'message':
        final line = '${a['line']}';
        final op = '${a['op'] ?? ''}';
        await _runCard(
          key,
          () async {
            switch (op) {
              case 'words':
                return (await widget.svc.wordsSet(line, '${a['text'] ?? ''}')).error;
              case 'reset':
                return (await widget.svc.wordsReset(line)).error;
              case 'on':
              case 'off':
                final on = op == 'on';
                if (line == 'countdown') return widget.svc.runningSet('arc', on);
                if (line == 'asks') return widget.svc.setAsking({'off': on ? <String>[] : const ['early', 'halfway', 'last']});
                return (await widget.svc.wordsSetOn(line, on)).error;
              case 'at':
                return widget.svc.setMessageTime(line, at: '${a['at']}');
              case 'time':
                return widget.svc.setMessageTime(line, minute: a['minute'] is int ? a['minute'] as int : null);
              case 'time_reset':
                return widget.svc.setMessageTime(line, reset: true);
              // DAYS-AND-SLOTS-PLAN §B9: how long before each person's own time.
              case 'lead':
                return widget.svc.setMessageTime(line, lead: a['lead'] is int ? a['lead'] as int : null);
              default:
                return "That didn't come through.";
            }
          },
          done: switch (op) {
            'words' => 'Saved – guests get these words',
            'reset' => "Mimi's words are back",
            'on' => 'Turned on',
            'off' => 'Turned off',
            'time_reset' => "Back on Mimi's time",
            _ => 'Changed – it goes at the new time',
          },
        );
        return;
      // The vote's own lock-in write; the change notice then waits on the
      // desk's announce row like any change of place.
      case 'lock_place':
        await _runCard(
          key,
          () => widget.svc.placeVoteLock('${a['collection']}', '${a['option']}'),
          done: 'Locked in – ${a['place'] ?? 'the place'} is the place',
        );
        return;
      case 'rules':
        // BLUR (Sep 27 2026): the same card turns blur on or off.
        final blur = a['blur'];
        await _runCard(
          key,
          () async {
            final err = blur is bool ? await widget.svc.setScreenBlur(blur) : await widget.svc.setScreenRules('${a['text'] ?? ''}');
            if (err != null || a['turn_on'] != true) return err;
            return widget.svc.mimiJobSet('watch:screen', 'ask');
          },
          done: blur is bool
              ? (blur ? 'Saved – Mimi blurs what breaks a rule' : 'Saved – pictures that break a rule stay out')
              : '${a['text'] ?? ''}'.trim().isEmpty
              ? 'Rules cleared'
              : (a['turn_on'] == true ? 'Saved – Mimi checks what guests add now' : 'Saved – from the next thing a guest adds'),
        );
        return;
      // ASSISTANT-BLUEPRINT §3.5: "handle the chase from now on" – the same
      // one write the jobs screen makes.
      case 'job':
        final to = '${a['to'] ?? ''}';
        await _runCard(
          key,
          () => widget.svc.mimiJobSet('${a['id']}', to),
          done: switch (to) {
            'handle' => 'Done – Mimi handles it now',
            'ask' => 'Done – Mimi asks you first',
            'on' => 'Done – turned on',
            'off' => 'Done – turned off',
            _ => 'Done',
          },
        );
        return;
      case 'remind':
      case 'automation':
        // NO TRIGGER (Sep 30 2026): Mimi read it as a change to the event
        // now, not something to watch – the tap is the desk's own edit card,
        // the same page edit Make it yours' Ask box runs (AskDoors).
        final now = _watchPreview[key]?['reply'];
        if (now is Map && now['kind'] == 'edit_now') {
          _dismissFor('add');
          await widget.onIntent(HostDeskIntent('add', {'prompt': '${now['edit'] ?? a['prompt']}'}));
          return;
        }
        // THE COUNTDOWN ALREADY SAYS IT (owner, Oct 1 2026): words for a
        // moment Mimi's countdown marks change that message's words – the
        // words sheet's own write – rather than add a second message.
        if (now is Map && now['kind'] == 'countdown_words') {
          await _runCard(
            key,
            () async => (await widget.svc.wordsSet('${now['line']}', '${now['words'] ?? ''}')).error,
            done: 'Done – guests get these words in its place',
          );
          return;
        }
        setState(() => _proposalBusy = key);
        try {
          final line = await _commitWatch(key, '${a['prompt']}');
          if (!mounted) return;
          setState(() => _proposalDone[key] = line);
          _load();
        } catch (e) {
          if (!mounted) return;
          final msg = '$e'.replaceFirst('Exception: ', '');
          messenger.showSnackBarCapped(SnackBar(content: Text(msg)));
        } finally {
          if (mounted) setState(() => _proposalBusy = null);
        }
        return;
      // Words to guests the host ASKED Mimi for: the one composer, with her
      // words and on the audience she picked (which may be one the host's
      // own list does not offer) – the host still reads them and taps Send.
      case 'blast':
        await showAlertsComposeDialog(
          context,
          widget.svc,
          initialAudience: '${a['audience'] ?? 'everyone'}',
          // Everyone is a Blast, the composer's own title (owner, Sep 29 2026).
          title: '${a['audience'] ?? 'everyone'}' == 'everyone'
              ? null
              : 'Message ${_audienceNames['${a['audience']}'] ?? ''}'.trim(),
          initialMessage: a['message']?.toString(),
          suggested: true,
          door: 'mimi',
          writtenBy: 'mimi',
        );
        if (mounted) _load();
        return;
      // The desk's own verb path, with its "Post this in the chat?" confirm.
      case 'chat':
        await _tap({
          'title': 'Post in the chat',
          'action': {
            'kind': 'act',
            'verb': 'post_chat',
            'args': {'text': '${a['message'] ?? ''}'},
          },
        });
        return;
      // TIME-SHAPE-PLAN §1: the tap IS the confirm – the card already showed
      // before → after. Votes at stake ask first, as Settings does; after it,
      // the plan and the telling are offered the way a Settings save offers
      // them.
      case 'change':
        final change = a['change'] is Map
            ? Map<String, dynamic>.from(a['change'] as Map)
            : const <String, dynamic>{};
        if (change.isEmpty) return;
        setState(() => _proposalBusy = key);
        // ONE-PANEL-PLAN §4 (owner, Sep 26 2026): a card that changes a
        // detail WAITS FOR SAVE, like a page fix – the host stays on the live
        // event and the card says where the change went.
        final result = await widget.svc.applyFactChange(
          change,
          confirmVoteRemoval: (kind, votes) =>
              confirmVoteRemoval(context, kind, votes),
          door: 'ask_mimi',
          stage: true,
        );
        if (!mounted) return;
        setState(() => _proposalBusy = null);
        if (result['ok'] != true) {
          // The host kept the vote: nothing changed and nothing to say.
          if (result['code'] == 'declined') return;
          // The event moved on since Mimi answered and this is now a new
          // occasion: offer the copy rather than a dead end.
          if (result['code'] == 'clone' && widget.svc.isOwner) {
            await runItAgainFlow(
              context,
              widget.svc,
              shape: result['shape']?.toString(),
              door: 'ask_mimi',
            );
            return;
          }
          messenger.showSnackBarCapped(
            SnackBar(
              content: Text('${result['message'] ?? "Couldn't change that."}'),
            ),
          );
          return;
        }
        setState(
          () => _proposalDone[key] = result['staged'] == true
              ? _kWaitingLine
              : result['rebuilding'] == true
                  ? 'Done – Mimi is updating the event to match'
                  : 'Done',
        );
        // The same after-save moments Settings runs: the rebuild note, who
        // came by the link (made invite-only), the plan, then the telling.
        await afterFactChange(context, widget.svc, result, door: 'ask_mimi');
        if (mounted) _load();
        return;
      // TWO DOORS: each of these is the static door's own call – the tap on
      // the card is the confirm, and the server gates it exactly as it gates
      // Settings, People and the artwork sheet. `door` is telemetry only.
      case 'details':
        final fields = a['fields'] is Map
            ? Map<String, dynamic>.from(a['fields'] as Map)
            : const <String, dynamic>{};
        // An answer from before the settings card carried its own words
        // still runs the old confirm on the screen.
        if (fields.isEmpty || a['confirm'] is! Map) break;
        // CHIP-IN WITH NOWHERE TO SEND IT (Sep 30 2026): the card asks where
        // chip-ins go first – the settings sheet's own question, beside the
        // switch there – filled in with any handle the host named. Put
        // away, nothing turns on.
        if (a['needs_handle'] == true) {
          final user = widget.userSvc;
          if (user == null) {
            messenger.showSnackBarCapped(
              const SnackBar(content: Text('Add your Venmo, Cash App or PayPal in Make it yours → Details first.')),
            );
            return;
          }
          final named = a['handles'] is Map
              ? {for (final e in (a['handles'] as Map).entries) '${e.key}': '${e.value}'}
              : const <String, String>{};
          final saved = await askChipInHandles(context, userSvc: user, buildId: widget.svc.buildId, prefill: named);
          if (!saved || !mounted) return;
        }
        // ONE-PANEL-PLAN §4: held for Save, like every detail change.
        await _runCard(
          key,
          () => widget.svc.setEventDetails(fields, door: 'ask_mimi', stage: true),
          done: 'Done',
          doneAfter: () => widget.svc.lastSaveStaged ? _kWaitingLine : 'Done',
        );
        return;
      case 'call_off':
        await _runCard(
          key,
          () => widget.svc.cancelEvent(
            reason: a['reason']?.toString(),
            door: 'ask_mimi',
          ),
          done: 'Called off – everyone on it has been told',
        );
        return;
      case 'round_off':
        await _runCard(
          key,
          () => widget.svc.callOffRound(
            date: a['date']?.toString(),
            note: a['note']?.toString(),
            text: a['text']?.toString(),
            door: 'ask_mimi',
          ),
          done: a['text'] == null ? 'Marked as called off' : 'Called off – everyone on it has been told',
          // What the reply says it reached, not what was hoped.
          doneAfter: a['text'] == null ? null : () => roundOffDoneLine(widget.svc, ahead: true),
        );
        return;
      case 'back_on':
        await _runCard(
          key,
          () => widget.svc.restoreEvent(door: 'ask_mimi'),
          done: 'Back on – everyone has been told',
        );
        return;
      case 'zoom':
        await _runCard(key, () => widget.svc.callCreate(door: 'ask_mimi'), done: 'Zoom meeting created');
        return;
      case 'guest_list':
        await _runCard(key, () async {
          final r = await widget.svc.exportGuestList(door: 'ask_mimi');
          if (r == null) return widget.svc.lastGuestListError ?? "Couldn't get the list – try again.";
          downloadTextFile(
            r['filename']?.toString() ?? 'guest-list.csv',
            r['mime']?.toString() ?? 'text/csv',
            r['content']?.toString() ?? '',
          );
          return null;
        }, done: 'Downloaded');
        return;
      // UX-AUDIT-4 M4: the tap is People's own `add_by_name`, door ask_mimi.
      case 'add_guest':
        await _runCard(key, () async {
          final party = a['party'];
          final r = await widget.svc.addByName(
            name: '${a['name'] ?? ''}',
            party: party is num ? party.toInt() : int.tryParse('$party') ?? 1,
            answer: '${a['answer'] ?? 'going'}',
            contact: '${a['contact'] ?? ''}',
            door: 'ask_mimi',
          );
          if (r['ok'] != true) return r['message']?.toString() ?? "Couldn't add them – try again.";
          // A number: the host sends the text from their own device.
          if (r['sent'] == 'text' && r['text'] is Map && mounted) {
            await showTextInvites(context, [Map<String, dynamic>.from(r['text'] as Map)]);
          }
          return null;
        }, done: 'On the list');
        return;
      case 'cohost':
        final on = a['on'] != false;
        await _runCard(
          key,
          () => widget.svc.setCohost('${a['user_id']}', on, door: 'ask_mimi'),
          done: on ? "Done – they've been told" : 'Done',
        );
        return;
      // TEAMS-PLAN §2: the tap is Event settings' own "Hosted by" write.
      case 'team':
        await _runCard(
          key,
          () => widget.svc.setEventTeam(a['team_id'] is int ? a['team_id'] as int : null),
          done: a['team_id'] == null ? "Done – it's yours again" : 'Done – the team hosts it',
        );
        return;
      // The tap is Settings' own offer, door ask_mimi.
      case 'hand_over':
        await _runCard(
          key,
          () => widget.svc.offerHost(
            '${a['user_id']}',
            a['then'] == 'leave' ? 'leave' : 'cohost',
            door: 'ask_mimi',
          ),
          done: "Sent – they're asked inside the event",
        );
        return;
      case 'artwork':
        // UX-AUDIT-12: a saved drawing back on, or one removed – the artwork
        // sheet's own two writes.
        final pickId = a['pick_id']?.toString();
        if (pickId != null && pickId.isNotEmpty) {
          await _runCard(key, () => widget.svc.pickMotif(pickId), done: 'Put on – it shows once you save');
          return;
        }
        final removeId = a['remove_id']?.toString();
        if (removeId != null && removeId.isNotEmpty) {
          await _runCard(key, () => widget.svc.dismissMotif(removeId), done: 'Removed – there is room for a new one');
          return;
        }
        // FRAMING AND ZOOM (COVER-PLAN §5): the photo's point and zoom, or
        // the framing handed back to Mimi's own look – Frame's own write.
        final focus = a['focus'];
        if (focus == 'auto') {
          await _runCard(
            key,
            () => widget.svc.setCoverFocusAuto(door: 'ask_mimi'),
            done: 'Done',
            doneAfter: _waitingOr('Done'),
          );
          return;
        }
        if (focus is Map && focus['x'] is num && focus['y'] is num) {
          await _runCard(
            key,
            () => widget.svc.setCoverFocus(
              (focus['x'] as num).toDouble(),
              (focus['y'] as num).toDouble(),
              zoom: focus['zoom'] is num ? (focus['zoom'] as num).toDouble() : 1,
              door: 'ask_mimi',
            ),
            done: 'Done',
            doneAfter: _waitingOr('Done'),
          );
          return;
        }
        final look = a['look']?.toString();
        // COVER HEIGHT (owner, Sep 22 2026): a height card is a write too.
        final height = a['height']?.toString();
        if (height != null && height.isNotEmpty) {
          await _runCard(
            key,
            () => widget.svc.setCoverHeight(height, door: 'ask_mimi'),
            done: 'Done',
            doneAfter: _waitingOr('Done'),
          );
          return;
        }
        await _runCard(
          key,
          () => look != null && look.isNotEmpty
              ? widget.svc.setMotifVariant(look, door: 'ask_mimi')
              : widget.svc.regenerateMotif(
                  prompt: '${a['prompt'] ?? ''}'.trim().isEmpty
                      ? null
                      : '${a['prompt']}',
                  door: 'ask_mimi',
                ),
          done: look != null && look.isNotEmpty
              ? 'Done'
              // New artwork lands in the draft too (UX-AUDIT-11).
              : 'New artwork is on its way – it waits in your edits',
          doneAfter: look != null && look.isNotEmpty ? _waitingOr('Done') : null,
        );
        return;
      case 'look':
        final lookId = _lookId(a);
        if (lookId == null) return;
        var waited = false;
        await _runCard(key, () async {
          final r = await widget.svc.applyLook(lookId, door: 'ask_mimi');
          waited = r.waiting;
          return r.error;
        }, done: 'Done', doneAfter: () => waited ? _kWaitingLine : 'Done');
        return;
      case 'page':
        final params = a['params'];
        if (params is! Map) return;
        await _runCard(
          key,
          () => widget.svc.setPublicPage(Map<String, dynamic>.from(params)),
          done: 'Done – your page and website show it',
        );
        return;
      case 'custom_address':
        await _runCard(key, () async {
          final r = await widget.svc.setSlug(
            '${a['slug'] ?? ''}',
            door: 'ask_mimi',
          );
          return r['ok'] == true
              ? null
              : (r['message']?.toString() ?? "Couldn't change the address.");
        }, done: 'Done');
        return;
      case 'again':
        final made = await runItAgainFlow(
          context,
          widget.svc,
          shape: a['shape']?.toString(),
          door: 'ask_mimi',
        );
        if (made && mounted) {
          setState(() => _proposalDone[key] = "Copied – it's on your home");
        }
        return;
      case 'edit':
        _dismissFor('add');
        await widget.onIntent(
          HostDeskIntent('add', {'prompt': '${a['prompt']}'}),
        );
        return;
      default:
        break;
    }
    // details (old shape) / when / lock_date / rsvp / admit_next /
    // next_round: the screen's existing handlers, each with its own confirm.
    await widget.onIntent(HostDeskIntent('assistant_action', a));
    if (mounted) _load();
  }

  /// NOTHING ON THE PAGE IS LIVE UNTIL SAVED (owner, Sep 24 2026): a change to
  /// the event's look made from a card waits in the host's edits, so the card
  /// says where it went instead of "Done" (UX-AUDIT-11 H1).
  static const _kWaitingLine = 'Waiting in your edits – guests see it once you save';

  String Function() _waitingOr(String done) =>
      () => widget.svc.lastWriteWaiting ? _kWaitingLine : done;

  /// One card's tap: busy while the static door's call runs, then its done
  /// line on the card, or the server's own refusal in a snackbar.
  Future<void> _runCard(
    String key,
    Future<String?> Function() call, {
    required String done,
    String Function()? doneAfter,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _proposalBusy = key);
    final err = await call();
    if (!mounted) return;
    setState(() {
      _proposalBusy = null;
      if (err == null) _proposalDone[key] = doneAfter?.call() ?? done;
    });
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err)));
      return;
    }
    _load();
  }

  static Color? _hexOrNull(String v) {
    final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(v.trim());
    return m == null ? null : Color(int.parse(m.group(1)!, radix: 16) | 0xFF000000);
  }

  // A PICTURE FOR MIMI (owner, Sep 22 2026) — one, uploaded the moment it is
  // picked so the ask carries only its address; shown over the box until it
  // is sent or taken off.
  String? _askPicture;
  bool _askPictureBusy = false;

  Future<void> _attachPicture() async {
    final user = widget.userSvc;
    if (user == null || _askPictureBusy) return;
    final messenger = ScaffoldMessenger.of(context);
    final picked = await pickPictureBytes(context, files: true);
    if (picked == null || !mounted) return;
    setState(() => _askPictureBusy = true);
    try {
      final n = picked.name.toLowerCase();
      final type = n.endsWith('.png')
          ? 'image/png'
          : n.endsWith('.webp')
          ? 'image/webp'
          : n.endsWith('.gif')
          ? 'image/gif'
          : 'image/jpeg';
      final bytes = await UserChannelService.prepareUploadBytes(picked.bytes, type);
      final urls = await user.requestPromptUploadUrl(picked.name, type, 'image', size: bytes.length);
      await UserChannelService.uploadBytesToUrl(urls['upload_url']!, bytes, type);
      if (mounted) setState(() => _askPicture = urls['file_url']);
    } catch (_) {
      messenger.showSnackBarCapped(const SnackBar(content: Text("Couldn't attach that picture – try again.")));
    } finally {
      if (mounted) setState(() => _askPictureBusy = false);
    }
  }

  /// A look card's saved look, as the int the build channel sends back.
  int? _lookId(Map<String, dynamic> a) {
    final raw = a['look_id'];
    return raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
  }

  /// Keeps the key's reference stable for [_proposalDone] lookups.
  String _proposalKey(int message, int action) => '$message:$action';

  // RUN-IT-PLAN §2: THE EXAMPLES LIVE IN THE BOX. A row of chips over it
  // spent the desk's height and the host's attention; the placeholder
  // teaches the same thing one line at a time. The server writes them from
  // this event's own facts ("Tell me if nobody claims turkey by Friday"); the
  // plain invitation comes first and between each.
  static const _hintInvite = 'Ask Mimi, or tell her what to watch';
  Timer? _hintTimer;
  int _hintTick = 0;

  List<String> _hints(Map<String, dynamic>? desk) => desk?['hints'] is List
      ? (desk!['hints'] as List)
            .map((e) => '$e')
            .where((e) => e.isNotEmpty)
            .toList()
      : const [];

  String _hint(Map<String, dynamic>? desk) {
    final hints = _hints(desk);
    if (hints.isEmpty || _hintTick.isEven) return _hintInvite;
    return hints[(_hintTick ~/ 2) % hints.length];
  }

  /// Turn only while nobody is typing and the desk is showing its rows.
  void _startHints() {
    _hintTimer?.cancel();
    _hintTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted || _asking || _ask.text.isNotEmpty || _hints(_desk).isEmpty)
        return;
      setState(() => _hintTick++);
    });
  }

  /// THE CONVERSATION, in the desk's own frame: a back arrow to the rows,
  /// the host's lines on the quiet ground, Mimi's plain, and each proposal
  /// under its answer as a desk row on one card.
  Widget _threadView(Map<String, dynamic> desk) {
    return ListView(
      controller: _askScroll,
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
      children: [
        Row(
          children: [
            _circleButton(
              tooltip: 'Back to the desk',
              icon: Icons.arrow_back,
              onPressed: () => setState(() => _asking = false),
            ),
            const SizedBox(width: 10),
            // Working while she writes, calm once the answer is in.
            MimiStar(pose: _askSending ? MimiPose.working : MimiPose.calm, size: 48),
            const SizedBox(width: 8),
            Expanded(child: _section('Ask Mimi', padding: EdgeInsets.zero)),
            if (_thread.isNotEmpty && !_askSending)
              TextButton(
                style: _linkStyle(),
                onPressed: _clearThread,
                child: const Text('Clear', style: TextStyle(fontSize: MimiType.rowLine)),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (_thread.isEmpty) ...[
          Text(
            "Ask anything about this event – who's coming, what's missing, what to do next. "
            'Or tell Mimi what to watch for you.',
            style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.4),
          ),
          // RUNNING-PLAN §3b: the empty state IS what Mimi already watches, so
          // a host never asks for a watch a watcher already runs. The desk
          // reply has carried this list (`watched`) since RUNNING-PLAN; the
          // old "Add custom alert" panel was its only reader.
          if (_mapList(desk['watched']).isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Mimi already watches: ${_mapList(desk['watched']).map((w) => '${w['title']}'.toLowerCase()).join(', ')}.',
              style: TextStyle(fontSize: MimiType.rowLine, color: _outline, height: 1.4),
            ),
          ],
        ],
        for (final (i, m) in _thread.indexed) ..._message(i, m),
      ],
    );
  }

  List<Widget> _message(int i, Map<String, dynamic> m) {
    if (m['role'] == 'user') {
      final picture = '${m['picture'] ?? ''}';
      return [
        // The picture the host sent with it, over their words.
        if (picture.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.network(
                  picture,
                  width: 120,
                  height: 120,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(bottom: 10, left: 40),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: _ground,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              '${m['content']}',
              style: TextStyle(fontSize: MimiType.body, height: 1.4, color: _body),
            ),
          ),
        ),
      ];
    }

    if (m['pending'] == true) {
      final so = '${m['content'] ?? ''}';
      final soStyle = TextStyle(fontSize: MimiType.body, height: 1.45, color: _body);
      return [
        if (so.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6, right: 12),
            child: MarkdownBody(
              data: so,
              styleSheet: MarkdownStyleSheet(p: soStyle, strong: soStyle.copyWith(fontWeight: FontWeight.w700), listBullet: soStyle),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: _outline,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                so.trim().isEmpty ? 'Mimi is thinking…' : 'Still working…',
                style: TextStyle(fontSize: MimiType.rowLine, color: _muted),
              ),
            ],
          ),
        ),
      ];
    }

    final text = TextStyle(
      fontSize: MimiType.body,
      height: 1.45,
      color: m['error'] == true ? _muted : _body,
    );
    final proposals = <Widget>[
      for (final (j, a) in _mapList(m['actions']).indexed)
        if (_proposalShape(a) case final shape?)
          _proposalRow(_proposalKey(i, j), a, shape),
    ];

    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 10, right: 12),
        child: MarkdownBody(
          data: '${m['content']}',
          styleSheet: MarkdownStyleSheet(
            p: text,
            strong: text.copyWith(fontWeight: FontWeight.w700),
            listBullet: text,
          ),
        ),
      ),
      // A PLAN: more than one card from one request, confirmed together or
      // one by one. Each still runs through its own door and its own confirm.
      if (m['plan'] == true && proposals.length > 1 && _mapList(m['actions']).indexed.any((e) => _proposalShape(e.$2) != null && !_proposalDone.containsKey(_proposalKey(i, e.$1))))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Expanded(child: Text("Mimi's plan – ${proposals.length} steps", style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w700, color: _muted))),
              FilledButton(
                style: _primaryStyle(),
                onPressed: _proposalBusy != null ? null : () => _doAll(i, _mapList(m['actions'])),
                child: const Text('Do all'),
              ),
            ],
          ),
        ),
      if (proposals.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: _houseCard(proposals),
        ),
    ];
  }

  /// "Do all" on a plan: each card in turn, through its own door – a card
  /// that asks (a confirm, a choice of people) still asks.
  Future<void> _doAll(int i, List<Map<String, dynamic>> actions) async {
    FunnelClient.instance.track('ask_mimi_do_all', buildId: widget.svc.buildId, props: {'cards': actions.length});
    for (final (j, a) in actions.indexed) {
      final key = _proposalKey(i, j);
      if (_proposalDone.containsKey(key) || _proposalShape(a) == null) continue;
      await _runProposal(key, a);
      if (!mounted) return;
    }
  }

  /// One proposal as a desk row. A watch the host has set up keeps its row
  /// and swaps the button for what the router made of it.
  Widget _proposalRow(
    String key,
    Map<String, dynamic> a,
    (String, String, String, String) shape,
  ) {
    var (icon, title, detail, label) = shape;
    final done = _proposalDone[key];
    final isWatch = a['kind'] == 'remind' || a['kind'] == 'automation';

    // EVENT-ALERTS-PLAN §3.4: a watch row reads back what Mimi UNDERSTOOD —
    // the platform's sentence as the title, the host's own words under it —
    // before anything is set up. A refusal says why and offers no button.
    var refused = false;
    var reading = false;
    final prompt = '${a['prompt']}';
    final preview = _watchPreview[key];
    final reply = preview?['reply'] is Map
        ? Map<String, dynamic>.from(preview!['reply'] as Map)
        : const <String, dynamic>{};
    // A general-route reading ('none') is understood too now: the server reads
    // it before the tap and sends what it will do, and `words` is the exact
    // message guests would get. The server saves it as READ, so it is drawn
    // below in full – never inside the title or detail, which both clip.
    final understood = reply['sentence'] != null;
    final guestWords =
        isWatch && done == null ? '${reply['words'] ?? ''}'.trim() : '';
    // Once it is watching, the title stays what Mimi understood.
    if (isWatch && done != null && understood) title = '${reply['sentence']}';
    if (isWatch && done == null) {
      if (preview == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _ensurePreview(key, prompt, '${a['said'] ?? ''}'.trim()));
        });
      }
      switch (preview?['state']) {
        case null || 'reading':
          reading = true;
          detail = 'Mimi is reading that…';
        case 'ready' when understood:
          title = '${reply['sentence']}';
          final said = '${a['said'] ?? ''}'.trim();
          detail = [
            // The host's words when the card carries them; otherwise it is
            // Mimi's reading of a longer message, and says so.
            said.isNotEmpty ? 'You said: "$said"' : 'Mimi read this as: "$prompt"',
            if ('${reply['detail'] ?? ''}'.isNotEmpty) '${reply['detail']}',
            // AUTOMATIONS: the change the page gets, as the edit lane worked
            // it out – read before the tap, like the words guests get.
            if ('${reply['edit'] ?? ''}'.isNotEmpty) '${reply['edit']}',
            // The event's switch for closing RSVPs is off: the alert will
            // tell them and leave RSVPs alone, and they read that first.
            if ('${reply['warning'] ?? ''}'.isNotEmpty) '${reply['warning']}',
          ].join('\n');
        case 'refused':
          refused = true;
          detail = '${preview!['message']}';
        default:
          detail = 'Mimi sets this up when you tap';
      }
    }

    final line = done ?? detail;
    final watch = done == null && isWatch && !refused;
    // A message the page will send to guests is not one of the host's
    // alerts: the chips choose how GUESTS get it, and the tap sets up a send,
    // it watches nothing (WALK-LOG journey 4 – "Email too" here emails every
    // guest, and read as the host's own setting).
    if (guestWords.isNotEmpty) label = 'Set it up';
    // AUTOMATIONS: anything that DOES something by itself is set up, not
    // watched – "Watch it" on "change the header when we're full" undersold it.
    if (isWatch && done == null && reply['acts'] == true) label = 'Set it up';
    // A change to the event now reads as the desk's edit card does.
    if (isWatch && done == null && reply['kind'] == 'edit_now') label = 'Do it';
    if (isWatch && done == null && reply['kind'] == 'countdown_words') label = 'Change the words';
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: _lines(3),
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: MimiType.rowTitle,
            fontWeight: FontWeight.w700,
            color: _body,
          ),
        ),
        if (line.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            line,
            // A watch row carries the host's words AND the
            // reading's detail ("23 are going now – …").
            // …and a change card carries a line per fact it moves.
            maxLines: _lines(isWatch || a['kind'] == 'change' || a['kind'] == 'brand' ? 7 : 3),
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.35),
          ),
        ],
        // A brand card SHOWS its colours: a hex code is not a colour anyone
        // can check by reading it.
        if (a['kind'] == 'brand' && done == null && a['colors'] is List && (a['colors'] as List).isNotEmpty) ...[
          const SizedBox(height: 6),
          ExcludeSemantics(
            child: Row(
              children: [
                for (final c in (a['colors'] as List).take(2))
                  Container(
                    width: 22,
                    height: 22,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      color: _hexOrNull('$c'),
                      shape: BoxShape.circle,
                      border: Border.all(color: _field),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (guestWords.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: _muted, width: 2)),
            ),
            // No maxLines: these are the words the tap approves.
            child: Text(
              guestWords,
              style: TextStyle(fontSize: MimiType.body, color: _body, height: 1.35),
            ),
          ),
        ],
      ],
    );
    // A pill, not a fill (pattern 7): a plan's steps stand in a list, and
    // "Do all" above them is its one main action.
    final button = done == null && !refused
        ? FilledButton(
            style: _pillStyle(),
            onPressed: _proposalBusy != null || reading
                ? null
                : () => _runProposal(key, a),
            child: _proposalBusy == key
                ? SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: _houseInk,
                    ),
                  )
                : Text(label),
          )
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // RENDER-PLAN part 2: the same rule as a desk row — on a narrow
          // desk at iOS's largest text the button beside the words left them
          // less than nothing (72px over), so there it drops under them.
          LayoutBuilder(
            builder: (context, c) {
              final scale = MediaQuery.textScalerOf(context).scale(1);
              final stack = button != null && c.maxWidth < 280 * scale;
              return Row(
                children: [
                  _iconBubble(done != null ? 'check' : icon, primary: false),
                  const SizedBox(width: 14),
                  Expanded(
                    child: stack
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [text, const SizedBox(height: 8), button],
                          )
                        : text,
                  ),
                  if (button != null && !stack) ...[
                    const SizedBox(width: 8),
                    button,
                  ],
                ],
              );
            },
          ),
          // Where it will reach the host, across the row's full width.
          if (watch)
            Padding(
              padding: const EdgeInsets.only(left: 50, top: 8),
              child: _channelChips(
                _proposalChannels[key] ?? const <String>{},
                (next) => setState(() => _proposalChannels[key] = next),
                guests: guestWords.isNotEmpty,
              ),
            ),
        ],
      ),
    );
  }

  /// The page declares per-round state, so there is a round to roll over.
  bool get _hasRounds => widget.svc.ast?['epochs'] is Map || widget.svc.ast?['epochs'] is List;

  // An everyday action: the house stadium on the quiet ground.
  @override
  Widget build(BuildContext context) {
    final desk = _desk;

    // THE SHEET'S OWN CHROME, and nothing else, is what `embedded` removes.
    Widget panel(ScrollController? scroll) => Container(
      decoration: BoxDecoration(
        color: _bg,
        borderRadius: widget.embedded
            ? BorderRadius.zero
            : const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: Column(
        children: [
          if (!widget.embedded) ...[
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: _border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
              child: Row(
                children: [
                  MimiStar(pose: deskNeedsCount(desk, holding: widget.svc.setupHolds) > 0 ? MimiPose.headsUp : MimiPose.calm, size: 36),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          "Mimi's Desk",
                          style: _role(TextRole.section, color: _body).copyWith(
                            letterSpacing: -0.3,
                          ),
                        ),
                        Text(
                          '${desk?['subtitle'] ?? (widget.svc.appTitle ?? '')}',
                          maxLines: _lines(1),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: MimiType.rowLine, color: _muted),
                        ),
                      ],
                    ),
                  ),
                  _circleButton(
                    tooltip: 'Close',
                    icon: Icons.close,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
          ],
          Expanded(
            child: _asking && desk != null
                ? (widget.console
                    ? Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: _threadView(desk)))
                    : _threadView(desk))
                : _deskView(desk, scroll),
          ),
          // THE ASK BOX BELONGS TO THE DESK AND ITS CONVERSATION; a page
          // opened inside the desk has its own buttons and a way back.
          if (_asking || _pages.isEmpty)
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.console ? 720 : double.infinity),
            child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_askPicture != null || _askPictureBusy)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: _askPicture == null
                                ? const Center(
                                    child: SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    ),
                                  )
                                : Image.network(_askPicture!, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _askPicture == null ? 'Attaching…' : 'Mimi will see this picture',
                            style: TextStyle(fontSize: MimiType.rowLine, color: _muted),
                          ),
                        ),
                        if (_askPicture != null)
                          IconButton(
                            tooltip: 'Take the picture off',
                            onPressed: () => setState(() => _askPicture = null),
                            icon: Icon(Icons.close, size: 18, color: _muted),
                          ),
                      ],
                    ),
                  ),
                Container(
                  height: 44,
                  padding: EdgeInsets.only(left: widget.userSvc == null ? 16 : 4, right: 4),
                  decoration: BoxDecoration(
                    color: _cardFill,
                    border: Border.all(color: _field),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Row(
                    children: [
                      if (widget.userSvc != null)
                        IconButton(
                          tooltip: 'Attach a picture',
                          visualDensity: VisualDensity.compact,
                          onPressed: _askSending || _askPictureBusy ? null : _attachPicture,
                          icon: Icon(Icons.add_photo_alternate_outlined, size: 20, color: _muted),
                        ),
                      Expanded(
                        child: TextField(
                          controller: _ask,
                          focusNode: _askFocus,
                          enabled: !_askSending,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _submitAsk(),
                          decoration: InputDecoration(
                            isCollapsed: true,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            disabledBorder: InputBorder.none,
                            hintText: _asking ? 'Ask a follow-up' : _hint(desk),
                            hintStyle: TextStyle(color: _outline, fontSize: MimiType.body),
                          ),
                          style: const TextStyle(fontSize: MimiType.body),
                        ),
                      ),
                      _circleButton(
                        icon: Icons.arrow_forward,
                        size: 34,
                        onPressed: _submitAsk,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                // Owner, Sep 25 2026: the box reads like a chat, so this line
                // says it also does things – and that nothing happens unread.
                Text(
                  'Ask anything, change the page, or set something to run by itself – Mimi reads it back before anything happens',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: MimiType.caption, color: _outline),
                ),
              ],
            ),
          ),
          ),
        ],
      ),
    );

    // A PANE IS ALREADY OPEN, so there is nothing to drag it to. The sheet
    // keeps its three sizes; the pane takes the height its column gives it.
    if (widget.embedded) return panel(null);

    return DraggableScrollableSheet(
      initialChildSize: 0.86,
      minChildSize: 0.5,
      maxChildSize: 0.96,
      expand: false,
      builder: (context, scroll) => panel(scroll),
    );
  }

  /// The facts the details row is about: still empty, not optional, and not
  /// access — an event always has an access setting, and it lives in People.
  List<Map<String, dynamic>> _missingFacts(Map<String, dynamic>? desk) {
    final setup = desk?['setup'];
    final facts = setup is Map ? setup['facts'] : null;
    if (facts is! List) return const [];
    return [
      for (final f in facts.whereType<Map>())
        if (f['key'] != 'audience' && f['value'] == null && f['optional'] != true)
          Map<String, dynamic>.from(f),
    ];
  }

  Widget _factChips(List<Map<String, dynamic>> facts) => SetupFactsBlock(
        dense: true,
        showHeader: false,
        // The page edits the day, not the shape — see SetupFactsBlock — unless
        // the server says the event is still fresh (TIME-SHAPE-PLAN §3).
        allowShapeChange: false,
        loadShapeOptions: widget.svc.shapeOptions,
        facts: facts,
        busyKey: _busyFact,
        // One question, one editor (pattern 8): a chip opens its Settings page.
        openSettings: openFactInSettings(widget.svc, places: widget.userSvc),
        tokens: _t,
        // SAVED PLACES: the Where editor offers the host's places first and
        // searches the address (owner, Sep 26 2026).
        places: widget.userSvc,
        searchPlaces: widget.svc.searchPlaces,
        onEdit: (key, edit) async {
          setState(() => _busyFact = key);
          await widget.onIntent(HostDeskIntent('set_fact', {'key': key, 'edit': edit}));
          if (!mounted) return;
          setState(() => _busyFact = null);
          await _load();
        },
      );

  /// [actionsBelow]: the row's pill goes under its words and only the ✕
  /// stays on the right – Needs you's rows (draft A, Sep 28 2026), where a
  /// pill beside the words cut them short in a third of a wide window.
  Widget _row(BuildContext context, Map<String, dynamic> r, {bool tappable = true, Widget? below, bool actionsBelow = false}) {
    final primary = r['primary'] == true;
    final label = '${r['label'] ?? ''}';
    var detail = '${r['detail'] ?? ''}';
    // HOST AS SENSOR: a row that ASKS. Its answers go UNDER the text rather
    // than on the trailing edge — three of them will not fit beside a title
    // at device width, and the text column is the part that has to stay
    // readable. The options come from the server with the row; this never
    // holds a copy of that vocabulary.
    final action = r['action'] is Map ? Map<String, dynamic>.from(r['action']) : const <String, dynamic>{};
    // THE CHAT'S REPORTS ride the same shape: answers under the text, from
    // the server, sent with the message id to `resolve_report` instead.
    final isReport = action['kind'] == 'report';
    // SCREENING: something Mimi flagged — the same shape again, answered
    // through `screen_decide` with the screening id.
    final isScreen = action['kind'] == 'screen';
    // ASKING TO JOIN: Let them in / Not this time, sent to
    // `join_request_answer` with the person's account id.
    final isJoin = action['kind'] == 'join_request';
    final isCheck = action['kind'] == 'check' || isReport || isScreen || isJoin;
    final screenImage = isScreen ? '${action['image'] ?? ''}' : '';
    // BLUR (Sep 27 2026): the copy Mimi blurred, beside the one as it was added.
    final blurredImage = isScreen ? '${action['blurred_image'] ?? ''}' : '';
    final checkOptions = (isCheck && action['options'] is List)
        ? (action['options'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : const <Map<String, dynamic>>[];
    // DESK-PLAN §1/§2: some rows can SHOW the facts behind the sentence. The
    // row's own button keeps doing what it always did — tapping the body is
    // the new door, which is the pattern every list on every device already
    // teaches (tap the row to see, tap the button to do).
    final hasView = tappable && _viewFor(r) != null;
    // THE MAP ASKS WHERE FIRST, here as in Make it yours' Fixes (owner, Oct 1
    // 2026): "Hide the map?" treats the symptom. The row asks for the
    // address, and hiding stays the answer for an event with none.
    final asksAddress = action['kind'] == 'tidy' && action['asks'] == 'address';
    final title = asksAddress ? 'Where is it?' : '${r['title'] ?? ''}';
    if (asksAddress) detail = 'Add the address and the map shows guests the way. No address? Hide the map instead.';

    final textColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: _body)),
        if (detail.isNotEmpty) ...[
          const SizedBox(height: 2),
          // "From 4 minutes ago" said 4 for as long as the desk stayed open
          // (WALK-LOG journey 7). A row that sends its `since` keeps its own
          // time; the server's words stand for everything else.
          if (DateTime.tryParse('${action['since'] ?? ''}') != null && action['after_since'] is String)
            SinceLine(
              since: DateTime.parse('${action['since']}'),
              rest: '${action['after_since']}',
              style: TextStyle(fontSize: MimiType.rowLine, color: _muted),
              maxLines: _lines(2),
            )
          else
            Text(detail, style: TextStyle(fontSize: MimiType.rowLine, color: _muted), maxLines: _lines(2), overflow: TextOverflow.ellipsis),
        ],
        // A held-back photo, so the host can look before deciding — they are
        // the one person who may. Small, and it fails quietly.
        if (tappable && screenImage.isNotEmpty && blurredImage.isEmpty) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.network(
              screenImage,
              height: 96,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ],
        // Both, labelled, so the host sees what the blur covers before
        // sharing it.
        if (tappable && blurredImage.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (label, url) in [('As added', screenImage), ('Blurred', blurredImage)])
                if (url.isNotEmpty)
                  Column(
                    key: ValueKey('screen-image-$label'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.network(
                          url,
                          height: 96,
                          width: 128,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox(height: 96, width: 128),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(label, style: TextStyle(fontSize: MimiType.caption, color: _muted)),
                    ],
                  ),
            ],
          ),
        ],
        if (tappable && checkOptions.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final o in checkOptions)
                FilledButton(
                  style: _pillStyle(height: 32).copyWith(
                    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
                    textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w800)),
                  ),
                  onPressed: () => isScreen
                      ? _screenDecide(action, '${o['value'] ?? ''}')
                      : isJoin
                      ? _answerJoin(action, '${o['value'] ?? ''}')
                      : isReport
                      ? _resolveReport(action, '${o['value'] ?? ''}')
                      : _answerCheck(
                          '${action['check'] ?? ''}',
                          '${o['value'] ?? ''}',
                        ),
                  child: Text('${o['label'] ?? ''}'),
                ),
              // The person, on the roster — where Remove and "don't let back
              // in" already live. The row never says who reported it.
              if ((isReport || isScreen) && '${action['member_key'] ?? ''}'.isNotEmpty && action['member_key'] != 'mimi')
                TextButton(
                  style: eventPanelLinkStyle(_t, compact: true, house: context.house),
                  onPressed: () => widget.onIntent(HostDeskIntent('people', {'member_key': action['member_key']})),
                  child: Text(isScreen && action['subject'] == 'photo' ? 'See who added it' : 'See who sent it'),
                ),
            ],
          ),
        ],
        if (below != null) ...[
          const SizedBox(height: 10),
          below,
        ],
      ],
    );

    // AN ADD THAT IS BUILDING says so where it was tapped, in place of its
    // button: the desk is where the host said yes, so it is where the work
    // shows. The page only hears about it when it lands.
    final adding = tappable && action['kind'] == 'add' ? _pendingFor(action['card']?.toString()) : null;

    // A ROW ON THE DESK'S ONE CARD: no box of its own, the card's hairlines
    // split it from its neighbours.
    final mainActions = adding != null
        ? <Widget>[_addingStatus(adding, door: 'gap')]
        : asksAddress && tappable
        ? <Widget>[
            FilledButton(
              key: const ValueKey('desk-map-address'),
              style: _pillStyle(),
              onPressed: () => widget.onIntent(const HostDeskIntent('details', {'section': 'where'})),
              child: const Text('Add the address'),
            ),
            TextButton(
              key: const ValueKey('desk-map-hide'),
              style: eventPanelLinkStyle(_t, compact: true, house: context.house),
              onPressed: () => _tap(r),
              child: const Text('Hide the map'),
            ),
          ]
        : <Widget>[
      if (tappable && label.isNotEmpty && !isCheck)
        // AN EVERYDAY PILL (DESIGN-SYSTEM pattern 7, Sep 27 2026): a list of
        // rows each with a filled button was three or four "main actions" on
        // one desk. The fill is kept for a page's one main action.
        FilledButton(
          style: _pillStyle(),
          onPressed: () => _tap(r),
          child: Text(label),
        ),
    ];
    final putDown = <Widget>[
      // ANNOUNCE-PLAN §4: put it down. Only on a watcher's row — a phase
      // row is a job, not an opinion — and it matters most here because
      // this sheet's badge says "3 things to sort", which stops being
      // true the moment one of them is something the host has answered.
      if (tappable && r['family'] != null && '${r['id'] ?? ''}'.isNotEmpty)
        _circleButton(
          icon: Icons.close,
          size: 30,
          tooltip: deskPutDownLabel(r),
          onPressed: () => _dismiss(r),
        ),
    ];
    final actions = adding != null ? mainActions : [...mainActions, ...putDown];

    final text = hasView
        ? InkWell(
            onTap: () => _openView(r),
            borderRadius: BorderRadius.circular(8),
            child: textColumn,
          )
        : textColumn;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      // RENDER-PLAN: on a narrow desk at a large font, the button and the ×
      // beside the text left it less than nothing and the row overflowed by
      // 53px. There, they drop under the text instead; everywhere else the
      // row reads exactly as it did.
      child: LayoutBuilder(
        builder: (context, c) {
          final scale = MediaQuery.textScalerOf(context).scale(1);
          final stack = actions.isNotEmpty && c.maxWidth < 280 * scale;
          if (actionsBelow && !stack) {
            return Row(
              // Its icon beside its title, the ✕ level with it.
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _iconBubble('${r['icon'] ?? ''}', primary: primary),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      text,
                      if (mainActions.isNotEmpty) ...[
                        const SizedBox(height: 9),
                        Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: mainActions),
                      ],
                    ],
                  ),
                ),
                if (hasView) ...[
                  const SizedBox(width: 2),
                  Icon(Icons.chevron_right, size: 18, color: _outline),
                ],
                if (adding == null)
                  for (final a in putDown) ...[const SizedBox(width: 6), a],
              ],
            );
          }
          return Row(
            // A row carrying something under its words (the setup chips)
            // keeps its icon beside its title, not halfway down the chips.
            crossAxisAlignment: below != null ? CrossAxisAlignment.start : CrossAxisAlignment.center,
            children: [
              _iconBubble('${r['icon'] ?? ''}', primary: primary),
              const SizedBox(width: 14),
              Expanded(
                child: stack
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          text,
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: actions,
                          ),
                        ],
                      )
                    : text,
              ),
              if (hasView) ...[
                const SizedBox(width: 2),
                Icon(Icons.chevron_right, size: 18, color: _outline),
              ],
              if (!stack)
                for (final (i, a) in actions.indexed) ...[
                  SizedBox(width: i == 0 && label.isNotEmpty && !isCheck && tappable ? 8 : 6),
                  a,
                ],
            ],
          );
        },
      ),
    );
  }

  /// DESK-PLAN §1/§2 — the row's widget.
  ///
  /// The sheet SHOWS. Whatever the host chooses inside it comes back as an
  /// action map of exactly the shape a row's own action has, and is run
  /// through `_tap` — the one switch this desk has always had — so a widget
  /// can never do something a desk row cannot, and a confirm riding on a
  /// server-built action is shown here exactly as it is for a row.
  Future<void> _openView(Map<String, dynamic> row) async {
    final view = _viewFor(row);
    if (view == null) return;
    final chosen = await showDeskViewSheet(
      context,
      view,
      // WHAT this row was about, inside a sheet several rows share.
      focus: row['view_focus']?.toString(),
      // The row's own sentence and its own button, passed through rather than
      // re-sent by the server: the sheet's last button IS this row's button.
      rowDetail: row['detail']?.toString(),
      rowLabel: row['label']?.toString(),
      rowAction: row['action'] is Map ? Map<String, dynamic>.from(row['action']) : null,
      tokens: widget.tokens,
    );
    if (chosen == null || !mounted) return;
    await _tap(<String, dynamic>{
      'id': row['id'],
      'title': row['title'],
      'family': row['family'],
      'action': chosen,
    });
  }

  /// The payload a row's `view` key names. They live ONCE on the desk (rain,
  /// heat and daylight are three rows of one family that all open the
  /// forecast), so this is a lookup rather than a field on the row.
  Map<String, dynamic>? _viewFor(Map<String, dynamic> row) {
    final key = row['view'];
    if (key is! String || key.isEmpty) return null;
    final views = _desk?['views'];
    if (views is! Map) return null;
    final view = views[key];
    return view is Map ? Map<String, dynamic>.from(view) : null;
  }

  // The host answers; the desk reloads, because the ANSWER is what decides
  // what the row becomes — "not everyone" turns the question into an ordinary
  // heads-up proposal, and the other two answers take it away for good.
  Future<void> _answerCheck(String check, String answer) async {
    if (check.isEmpty || answer.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.svc.hostCheck(check, answer);
    if (!mounted) return;

    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
      return;
    }

    _load();
  }

  // THE CHAT'S REPORTS: "Remove message" (confirmed — it goes for everyone)
  // or "Keep it". Either way the row leaves the desk on the reload.
  Future<void> _resolveReport(Map<String, dynamic> action, String decision) async {
    final raw = action['message_id'];
    final id = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
    if (id == null || decision.isEmpty) return;
    if (decision == 'remove') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Remove this message?'),
          content: const Text(
            "It goes from the chat for everyone, and nobody is told. This can't be undone.",
            style: TextStyle(fontSize: MimiType.body, height: 1.4),
          ),
          actions: [
            TextButton(
              style: eventPanelLinkStyle(_t, house: context.house),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: eventPanelDangerStyle(),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.svc.resolveReport(id, decision);
    if (!mounted) return;
    messenger.showSnackBarCapped(
      err == null
          ? SnackBar(content: Text(decision == 'remove' ? 'Removed from the chat.' : 'Kept – it stays in the chat.'))
          : SnackBar(content: Text(err), backgroundColor: Colors.red),
    );
    _load();
  }

  // SCREENING: the host's call on something Mimi flagged. "Remove message"
  // is confirmed like the report's (it goes for everyone); the rest are
  // reversible and run on the tap.
  Future<void> _screenDecide(Map<String, dynamic> action, String decision) async {
    final raw = action['screening_id'];
    final id = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
    if (id == null || decision.isEmpty) return;
    final entry = action['subject'] == 'entry';
    if (decision == 'remove') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(entry ? 'Take this down?' : 'Remove this message?'),
          content: Text(
            entry
                ? 'It comes off the page for everyone, and nobody is told.'
                : "It goes from the chat for everyone, and nobody is told. This can't be undone.",
            style: const TextStyle(fontSize: MimiType.body, height: 1.4),
          ),
          actions: [
            TextButton(
              style: eventPanelLinkStyle(_t, house: context.house),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: eventPanelDangerStyle(),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.svc.screenDecide(id, decision);
    if (!mounted) return;
    const done = {
      'show': 'Everyone can see it now.',
      'hide': "Kept hidden – they've been told it wasn't shared.",
      'remove': 'Removed from the chat.',
      'keep': 'Kept – it stays in the chat.',
      'blur': "Shared blurred – they've been told.",
    };
    const doneEntry = {'remove': 'Taken off the page.', 'keep': 'Kept – it stays on the page.'};
    messenger.showSnackBarCapped(
      err == null
          ? SnackBar(content: Text((entry ? doneEntry[decision] : null) ?? done[decision] ?? 'Done.'))
          : SnackBar(content: Text(err), backgroundColor: Colors.red),
    );
    _load();
  }

  // ASKING TO JOIN: the answer settles it for every host, and the row goes.
  Future<void> _answerJoin(Map<String, dynamic> action, String decision) async {
    final raw = action['requester_id'];
    final id = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
    if (id == null || decision.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final approve = decision == 'approve';
    final err = await widget.svc.joinRequestAnswer(id, approve);
    if (!mounted) return;
    messenger.showSnackBarCapped(
      err == null
          ? SnackBar(content: Text(approve ? "They're in – they've been told." : "Okay – they won't be let in."))
          : SnackBar(content: Text(err), backgroundColor: Colors.red),
    );
    _load();
  }

  // Put down AT the severity it has now, so the same concern getting worse
  // still comes back — and a change notice put down cannot silence the NEXT
  // change, whose id carries a different fingerprint.
  Future<void> _dismiss(Map<String, dynamic> r) async {
    final id = '${r['id']}';
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.svc.dismissConcern(id, severity: '${r['severity'] ?? 'attention'}');
    if (!mounted) return;

    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
      return;
    }

    messenger.showSnackBarCapped(
      SnackBar(
        content: Text(deskPutDownLine(r)),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            await widget.svc.undismissConcern(id);
            if (mounted) _load();
          },
        ),
      ),
    );
    _load();
  }

  // THE HOUSE DOT. The neutral and Mimi-blue bubbles sit on the event's quiet
  // ground in its ink; the tinted ones (green, amber, red, pink) keep their
  // own ground, because those tints are the status and have to read on any
  // theme (see the note on the palette above).
  Widget _iconBubble(String icon, {required bool primary}) {
    final (IconData data, Color bg, Color fg) = switch (icon) {
      'clock' => (Icons.schedule, context.house.headsUpGround, context.house.headsUp),
      'hand' => (Icons.front_hand_outlined, _ground, _houseInk),
      'users' => (Icons.people_outline, context.house.goodGround, context.house.good),
      'link' => (Icons.link, _ground, _houseInk),
      // UX-AUDIT-2 H3: invitations nobody has opened.
      'mail' => (Icons.mark_email_unread_outlined, context.house.headsUpGround, context.house.headsUp),
      // PUBLIC-PAGE-PLAN: put this event on the host's public page.
      'globe' => (Icons.public, _ground, _houseInk),
      'pin' => (Icons.place_outlined, _ground, _houseInk),
      'bell' => (Icons.notifications_none, _ground, _houseInk),
      'coins' => (Icons.payments_outlined, context.house.headsUpGround, context.house.headsUp),
      'heart' => (Icons.favorite_border, const Color(0xFFFCE4EC), const Color(0xFFB03A5B)),
      'camera' => (Icons.photo_camera_outlined, _ground, _houseInk),
      'party' => (Icons.celebration_outlined, context.house.goodGround, context.house.good),
      'chart' => (Icons.show_chart, _ground, _houseInk),
      'calendar' => (Icons.event_available, _ground, _houseInk),
      'check' => (Icons.check, context.house.goodGround, context.house.good),
      'user-check' => (Icons.how_to_reg_outlined, context.house.headsUpGround, context.house.headsUp),
      // CARE-PLAN: the day itself and the guests' needs.
      'cloud-rain' => (Icons.umbrella_outlined, _ground, _houseInk),
      'sun' => (Icons.wb_sunny_outlined, context.house.headsUpGround, context.house.headsUp),
      'heart-handshake' => (Icons.restaurant_outlined, const Color(0xFFFCE4EC), const Color(0xFFB03A5B)),
      // ANNOUNCE-PLAN: the change nobody has been told about, and called off.
      'megaphone' => (Icons.campaign_outlined, context.house.headsUpGround, context.house.headsUp),
      'calendar-x' => (Icons.event_busy_outlined, context.house.dangerGround, context.house.danger),
      'undo' => (Icons.undo, _ground, _houseInk),
      // ROUNDS-PLAN §2: the round a series is on.
      'restart' => (Icons.restart_alt, _ground, _houseInk),
      'plus' => (Icons.add_circle_outline, context.house.goodGround, context.house.good),
      'eye-off' => (Icons.visibility_off_outlined, _ground, _houseInk),
      // RUN-IT-PLAN: a proposal to post in the group chat.
      'chat' => (Icons.chat_bubble_outline, _ground, _houseInk),
      // THE CHAT'S REPORTS: somebody flagged a message.
      'flag' => (Icons.flag_outlined, context.house.headsUpGround, context.house.headsUp),
      // SAVED LOOKS: one of the owner's own looks.
      'palette' => (Icons.palette_outlined, _ground, _houseInk),
      // ASSISTANT-BLUEPRINT: one of Mimi's jobs.
      'tune' => (Icons.tune, _ground, _houseInk),
      // WALK (Sep 23 2026): names the server sends that fell to the empty
      // circle – the door's "Check people in", the page waiting in edits,
      // rides, the pulse, the wrap-up and six watcher concerns.
      // `desk_icons_test.dart` holds this table to the server's names.
      'people' => (Icons.how_to_reg_outlined, _ground, _houseInk),
      'edit' => (Icons.edit_outlined, _ground, _houseInk),
      'car' => (Icons.directions_car_outlined, _ground, _houseInk),
      'target' => (Icons.track_changes, _ground, _houseInk),
      'calendar-check' => (Icons.event_available, context.house.goodGround, context.house.good),
      'party-popper' => (Icons.celebration_outlined, context.house.goodGround, context.house.good),
      'alert-triangle' => (Icons.warning_amber_rounded, context.house.headsUpGround, context.house.headsUp),
      'circle-slash' => (Icons.block, context.house.headsUpGround, context.house.headsUp),
      'help-circle' => (Icons.help_outline, _ground, _houseInk),
      'wallet' => (Icons.account_balance_wallet_outlined, context.house.headsUpGround, context.house.headsUp),
      // DAYS-AND-SLOTS-PLAN §C: something sold out (the stock a checkout counts).
      'cart' => (Icons.shopping_basket_outlined, context.house.headsUpGround, context.house.headsUp),
      // Sep 25 2026: the moderation rules card.
      'shield' => (Icons.shield_outlined, _ground, _houseInk),
      _ => (Icons.circle_outlined, _ground, _houseInk),
    };
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Icon(data, size: 18, color: fg),
    );
  }

  // ── MANAGER-PLAN §1: the two switches ─────────────────────────────────
  //
  // "Let Mimi act" (messages, RSVP switches, waitlist, answering when/where)
  // and "Let Mimi shape the page" (add / hide), each with its families
  // underneath and a one-line disclosure of what it includes. Owner only;
  // co-hosts see the state. Under both: "What Mimi did".
  Future<void> _setManager(Map<String, dynamic> params) async {
    final err = await widget.svc.setManager(params);
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
    _load();
  }

  // ── RUNS BY ITSELF (RUNNING-PLAN §1) ────────────────────────────────────
  //
  // Four things could act on an event with nobody in the app — the platform's
  // watchers, the countdown, alerts the host wrote, and automations the model
  // baked into the page when they described it — and until now a host could
  // not see any of them in one place, or tell which could speak to their
  // guests. Each row says who set it up, what it does, when it last ran, and
  // has one switch.
  //
  // This doubles as the custom-alert composer's empty state: a host reads what
  // Mimi already watches BEFORE asking for something else, so they never write
  // an alert for a fact that is already covered.


  // "2d ago" from an ISO timestamp. Deliberately coarse: this line is there to
  // say a row is alive, not to be read as a clock.
  String _ago(String iso) {
    final t = DateTime.tryParse(iso);
    if (t == null) return 'recently';
    final d = DateTime.now().toUtc().difference(t.toUtc());
    if (d.inMinutes < 60) return '${d.inMinutes < 1 ? 1 : d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  Map<String, dynamic> _deskMap(Map<String, dynamic>? desk, String key) =>
      desk?[key] is Map ? Map<String, dynamic>.from(desk![key] as Map) : <String, dynamic>{};

  Map<String, dynamic> _act(Map<String, dynamic>? desk) => _deskMap(_deskMap(desk, 'manager'), 'act');
  Map<String, dynamic> _shape(Map<String, dynamic>? desk) => _deskMap(_deskMap(desk, 'manager'), 'shape');

  // (`_mayHandOver` and its refusal line lived here for the chase sheet's
  // "Turn it on". ASKING-PLAN made the asks an On/Off job any host moves, and
  // the jobs screen reads each job's positions from the server.)

  List<Map<String, dynamic>> _mapList(Object? v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : <Map<String, dynamic>>[];

  /// UX-AUDIT-10 H1 — call off a queued one-off. Asked first, because this one
  /// does not come back: a pause can be undone by tapping the switch again and
  /// this cannot be undone at all.
  Future<void> _cancelJob(String id, String title) async {
    if (_jobsBusy || !widget.svc.isHost) return;

    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Call this off?'),
        content: Text('“$title” is queued to happen once. Calling it off stops it for good.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Leave it')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Call it off')),
        ],
      ),
    );

    if (go != true || !mounted) return;
    setState(() => _jobsBusy = true);
    final err = await widget.svc.runningCancel(id);
    if (!mounted) return;
    setState(() => _jobsBusy = false);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
    await _load();
  }

  Future<void> _openHandleAll() async {
    final done = await showHandleAllSheet(
      context,
      tokens: widget.tokens,
      loadPreview: widget.svc.mimiHandleAllPreview,
      apply: () => widget.svc.mimiHandleAll(door: 'desk'),
    );
    if (!mounted) return;
    if (done) {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text("Mimi's handling it – she'll tell you what she did.")),
        mimi: MimiPose.happy,
      );
    }
    await _load();
  }

  Future<void> _stopHandling() async {
    if (_jobsBusy) return;
    setState(() => _jobsBusy = true);
    final err = await widget.svc.setManager({
      'act': {'on': false},
      // A co-host stops what they may start; the page switch is the owner's.
      if (widget.svc.isOwner) 'shape': {'on': false},
    });
    if (!mounted) return;
    setState(() => _jobsBusy = false);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
    await _load();
  }

  Future<void> _openActivity() async {
    final opened = await showEventPanel<String>(
      context: context,
      tokens: widget.tokens,
      builder: (_) => _ActivityPage(
        svc: widget.svc,
        userSvc: widget.userSvc,
        tokens: widget.tokens,
        owner: widget.svc.isOwner,
        onUndo: _undo,
      ),
    );
    if (!mounted) return;
    // An entry that belongs to a job or an alert opens it, on the desk.
    if (opened != null && opened.isNotEmpty) {
      final row = _mapList(_desk?['running']).where((r) => r['id'] == opened).toList();
      if (opened.startsWith('alert:') && row.isNotEmpty) {
        await _openAlert(row.first);
      } else if (row.isNotEmpty) {
        setState(() {
          _asking = false;
          _pages
            ..clear()
            ..add({'kind': 'jobs'});
        });
      }
    }
    _load();
  }

  Widget _jobSwitch({required bool on, required ValueChanged<bool>? onChanged}) => Transform.scale(
        scale: 0.78,
        child: _toggle(value: on, onChanged: widget.svc.isHost && !_jobsBusy ? onChanged : null),
      );

  Widget _jobLink(String label, VoidCallback onTap) => Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          style: _linkStyle(padding: EdgeInsets.zero).copyWith(
            minimumSize: const WidgetStatePropertyAll(Size(0, 28)),
          ),
          onPressed: onTap,
          child: Text(label, style: const TextStyle(fontSize: MimiType.rowLine)),
        ),
      );

  // MODERATION — "what isn't okay here", in the host's own words. Mimi
  // already flags what is never okay; these are the event's extras ("no
  // brands on clothing") or its allowances ("fake blood is fine").
  Widget _screenRulesLink() {
    final rules = '${_deskMap(_desk, 'manager')['screen_rules'] ?? ''}'.trim();
    if (rules.isEmpty) return _jobLink('Add your own rules for this event', _editScreenRules);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: InkWell(
        onTap: _editScreenRules,
        child: Text(
          'Your rules: “$rules”',
          maxLines: _lines(2),
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: MimiType.caption, color: _body, fontStyle: FontStyle.italic, height: 1.35),
        ),
      ),
    );
  }

  // BLUR (owner, Sep 27 2026): a picture that breaks a rule – a logo, a car
  // plate – shared with that part blurred instead of kept out. Any host; off
  // until one turns it on. A server without the means to blur says so.
  Widget _screenBlurRow() {
    final m = _deskMap(_desk, 'manager');
    final on = m['screen_blur'] == true;
    final works = m['screen_blur_works'] != false;
    return Padding(
      key: const ValueKey('screen-blur-row'),
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Blur instead of keeping out',
                  style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w700, color: _body),
                ),
                const SizedBox(height: 2),
                Text(
                  works
                      ? 'When a picture breaks a rule – a logo, a car plate – Mimi blurs that part and shares the rest.'
                      : "Mimi can't blur on this server yet – pictures that break a rule are kept out until she can.",
                  maxLines: _lines(3),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: MimiType.caption, color: _muted, height: 1.35),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _jobSwitch(on: on, onChanged: _setScreenBlur),
        ],
      ),
    );
  }

  Future<void> _setScreenBlur(bool on) async {
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.svc.setScreenBlur(on);
    if (!mounted) return;
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
    }
    await _load();
  }

  Future<void> _editScreenRules() async {
    final current = '${_deskMap(_desk, 'manager')['screen_rules'] ?? ''}';
    final controller = TextEditingController(text: current);
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Your rules for this event'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              "Mimi already keeps out what's never okay. Tell her anything else that isn't okay here – or anything that is.",
              style: TextStyle(fontSize: MimiType.body, height: 1.4),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: controller,
              autofocus: true,
              minLines: 3,
              maxLines: 6,
              maxLength: 1000,
              decoration: const InputDecoration(
                hintText: "No brands on people's clothing. Fake blood is fine – it's a Halloween party.",
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(style: eventPanelLinkStyle(_t, house: context.house), onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(style: _primaryStyle(), onPressed: () => Navigator.of(ctx).pop(controller.text), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (saved == null || !mounted) return;
    final err = await widget.svc.setScreenRules(saved);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(
        content: Text(err ?? (saved.trim().isEmpty ? 'Rules cleared.' : 'Saved – Mimi uses them from now on.')),
        backgroundColor: err == null ? null : Colors.red,
      ),
      mimi: err == null && saved.trim().isNotEmpty ? MimiPose.calm : null,
    );
    await _load();
  }

  Widget _shapeKind(String label, String kind, Map<String, dynamic> shape) => Row(
        children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: MimiType.rowLine, color: _body))),
          _jobSwitch(on: shape[kind] != false, onChanged: widget.svc.isOwner ? (v) => _setManager({'shape': {kind: v}}) : null),
        ],
      );

  /// The page's own sends, as the desk was handed them.
  List<Map<String, dynamic>> _pageWords(Map<String, dynamic> desk) {
    final raw = desk['page_words'];
    if (raw is! List) return const [];
    return [for (final w in raw) if (w is Map) Map<String, dynamic>.from(w)];
  }

  /// One row that opens the words sheet. Shared so the standing notices and
  /// the page's own sends cannot drift into looking like two features.
  Widget _wordsRow(String row, String title, String detail) => InkWell(
        onTap: () => showWordsSheet(context, widget.svc, rowId: row, title: title),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: _body)),
                    if (detail.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(detail, style: TextStyle(fontSize: MimiType.rowLine, color: _muted, height: 1.3)),
                    ],
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 20, color: _outline),
            ],
          ),
        ),
      );

  /// Undo one thing Mimi did. Shared by Latest and the Activity page.
  Future<void> _undo(Map<String, dynamic> u) async {
                // SCREENING: undo a call Mimi made on something a guest
                // added — show the photo, put the message back, or take a
                // kept one out.
                if (u['screening'] is num && u['decision'] is String) {
                  final err = await widget.svc.screenDecide((u['screening'] as num).toInt(), u['decision'] as String);
                  if (!mounted) return;
                  const done = {'show': 'Everyone can see it now.', 'keep': "It's back.", 'hold': 'Taken out of the chat.'};
                  ScaffoldMessenger.of(context).showSnackBarCapped(
                    SnackBar(content: Text(err ?? done[u['decision']] ?? 'Undone.'), backgroundColor: err == null ? null : Colors.red),
                  );
                  _load();
                  return;
                }
                // An add made in the background lane (Sep 17 2026) takes out
                // just that block; an older, full-evolve add is a version
                // rollback; a tidy's is the opposite op.
                if (u['addition'] is String && (u['addition'] as String).isNotEmpty) {
                  final err = await widget.svc.undoAddition(u['addition'] as String);
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBarCapped(
                    SnackBar(content: Text(err ?? 'Took it out.'), backgroundColor: err == null ? null : Colors.red),
                  );
                  _load();
                  return;
                }
                if (u['version_index'] is int) {
                  final err = await widget.svc.undoToVersion(u['version_index'] as int);
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBarCapped(
                    SnackBar(content: Text(err ?? 'Rolled the page back.'), backgroundColor: err == null ? null : Colors.red),
                  );
                  _load();
                  return;
                }
                try {
                  final summary = await widget.svc.managerShape(
                    nid: '${u['nid'] ?? ''}',
                    prop: '${u['prop'] ?? ''}',
                    value: u['value'],
                    was: u['was'],
                    undo: true,
                  );
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(summary)));
                } catch (err) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text('$err'), backgroundColor: Colors.red));
                }
                _load();
  }

}
