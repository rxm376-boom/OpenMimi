import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import '../models/build.dart';
import '../renderer/design_tokens.dart';
import '../services/user_channel_service.dart';
import '../widgets/handle_all_sheet.dart' show showHandleAllSheet;
import '../widgets/mimi_ui.dart';
import '../widgets/mimi_star.dart';
import '../widgets/setup_facts_block.dart';
import '../widgets/motif_background.dart';
import '../widgets/theme_token_controls.dart';
import '../widgets/word_fit.dart';
import '../widgets/house_palette.dart';

/// The wait between tapping Build and the event existing.
///
/// OFF THE CREATE PATH SINCE ONE-PASS (the client half). A fresh event is
/// COMPOSED now — intake plus the copy pass, about five seconds — and nothing
/// pushes this screen any more: `home_screen` leaves the host on their rail
/// and `_maybeAutoOpenCompletedBuild` opens the event when it lands. The three
/// jobs below moved to Make it yours (`widgets/make_it_yours/`), on the page itself.
///
/// KEPT, NOT DELETED, and still drawn on the device matrix. The ESCALATION
/// lane is the same three minutes it always was, and the surface to stand in
/// front of it should not have to be written a second time.
///
/// WHAT IT SHOWS, and why it is this and not a progress bar: the event's own
/// SHARE CARD, assembling. Three things land at three different moments and
/// each one is a real change to that picture —
///
///   1. the card stands up with the type the platform already holds (the title
///      or, until intake writes one, the person's own words; the date and place
///      they declared on the create page), ALREADY WEARING ARTWORK — the bank
///      is a map read, so there is no longer a beat where the card is bare,
///   2. the PAGE lands, and the card repaints into the event's real theme,
///      artwork included, because every fill in a motif is a role name.
///
/// AND THE WAIT HAS A JOB NOW (ARTWORK-PLAN §2): a strip of other looks under
/// the card, one tap each. This is not decoration on a spinner — it is the
/// guard. Artwork the platform chose must never reach a guest unseen, and the
/// host looking at their own card while the page builds is the cheapest place
/// in the product to be sure of that.
///
/// PRE-SELECTED, NEVER REQUIRED. Somebody who taps nothing has lost nothing and
/// the create flow has not gained a step.
///
/// AND THE WAIT IS WHERE THE EVENT GETS ITS DETAILS (CREATE-PLAN §5). The
/// create sheet asks for a sentence; intake reads what it can out of it; this
/// screen shows the host what was read and lets them fix it. Same rule as the
/// looks strip and it is the whole point of putting it here: the time is being
/// spent anyway, so the choice costs nothing, and a host who taps nothing has
/// an event that still knows everything its sentence said.
///
/// The picture is rendered SERVER-SIDE and loaded as an image. There is exactly
/// one composition of a share card in this product and this screen is not a
/// second one — it holds no layout, no type scale and no knowledge of what a
/// card looks like.
///
/// DISMISSIBLE on purpose: generation can run a while, and a host who wants
/// their rail back should have it. Leaving loses nothing — the home rail's
/// in-flight row carries on, and HomeScreen opens the event on completion the
/// way it always has. This screen only takes that job while it is on top.
class BuildWaitScreen extends StatefulWidget {
  const BuildWaitScreen({
    super.key,
    required this.svc,
    this.pending,
    this.existing,
    this.fallbackWords = '',
    this.startedAt,
  });

  final UserChannelService svc;

  /// The in-flight create. Not awaited before this screen is pushed: the
  /// transition should happen on the tap, not after a round trip.
  /// Null when re-entering from the rail, where the build already exists.
  final Future<Build>? pending;

  /// The build, when this screen is re-entered from a still-building row
  /// rather than opened on the create.
  final Build? existing;

  /// The person's own words, shown while the server has not answered yet.
  final String fallbackWords;

  /// When the build started, for the clock. Null = no clock.
  final DateTime? startedAt;

  @override
  State<BuildWaitScreen> createState() => _BuildWaitScreenState();
}

class _BuildWaitScreenState extends State<BuildWaitScreen> {
  int? _buildId;
  String? _error;
  String? _imageError;
  String? _shownUrl;
  String? _loadingUrl;
  bool _leaving = false;
  Timer? _tick;

  // The strip. Fetched once the build id exists and left alone after that: the
  // list is deterministic per event server-side, so re-fetching would return
  // the same looks in the same order and only risk reordering under a thumb
  // mid-scroll.
  List<Map<String, dynamic>> _looks = const [];
  bool _looksAsked = false;
  String? _picked;

  /// CREATE-PLAN §5 — the fact currently being written, so its chip says so.
  String? _busyFact;

  /// HOW MANY FACT EDITORS ARE OPEN, and whether the page landed while one
  /// was. The screen leaves 900ms after the build arrives, and a host typing
  /// an address at that moment would have it taken out from under them
  /// mid-word. So the pop WAITS, and fires when the sheet closes.
  int _editorsOpen = 0;
  bool _pendingPop = false;

  /// Has the host changed anything here? Decides whether the page landing
  /// takes them in (they were only watching) or waits for them (see
  /// [_leaveWith]).
  bool _touched = false;

  /// The page has landed while a working host is still here.
  bool _ready = false;
  bool _picking = false;
  bool _uploading = false;

  // Whether this event is wearing the host's own picture.
  //
  // LOCAL, and it starts false even on re-entry, because the rail's `Build`
  // model does not carry `cover_image` - it is a motif-column fact and the rail
  // has never needed it. The cost of that is one wrong word ("Or wear a
  // different look" instead of "Your picture is on it") for a host who uploaded,
  // left, and came back mid-build; the alternative is widening the rail's
  // payload for a label on one screen, and the rail is on the path of every
  // home paint.
  bool _hasCover = false;

  // ── WAIT-SCREEN THEME (2026-09-13) ──────────────────────────────────────
  //
  // The artwork, the band's height and the presets, read once per build id
  // (and again after the artwork changes). `_theme` is what the event wears,
  // held HERE so a tap repaints at once: every colour in the artwork is a role
  // name and the title is set in the theme's own face, so a restyle is a
  // repaint on this device, and the write follows behind it.
  Map<String, dynamic>? _look;
  Map<String, dynamic> _theme = const {};
  bool _moreStyle = false;

  @override
  void initState() {
    super.initState();
    widget.svc.addListener(_onSvc);

    _buildId = widget.existing?.id;
    _fetchLooks();
    widget.pending?.then((b) {
      if (!mounted) return;
      setState(() => _buildId = b.id);
      _fetchLooks();
      _onSvc();
    }).catchError((Object e) {
      if (!mounted) return;
      setState(() => _error = '$e');
      _bailOut();
    });

    // The clock. Its own ticker rather than the host's, because this screen
    // outlives no state of its own and a wait with no clock reads as a wait
    // with no end.
    if (widget.startedAt != null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }

    // A build that finished while nobody was watching must not strand this
    // screen on a spinner when it is re-entered.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSvc());
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.svc.removeListener(_onSvc);
    super.dispose();
  }

  Future<void> _fetchLook() async {
    final id = _buildId;
    if (id == null) return;
    final look = await widget.svc.buildLook(id);
    if (!mounted || look == null) return;
    setState(() {
      _look = look;
      final t = look['theme'];
      _theme = t is Map ? Map<String, dynamic>.from(t) : const {};
    });
  }

  Future<void> _restyle(Map<String, dynamic> partial) async {
    final id = _buildId;
    if (id == null) return;
    _touched = true;
    setState(() => _theme = {..._theme, ...partial});

    final next = await widget.svc.setBuildTheme(id, partial);
    if (!mounted) return;
    if (next == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text("That style didn't save – try again.")),
      );
      return;
    }
    // The server's answer is the truth (it may have refused a value).
    setState(() => _theme = next);
  }

  Future<void> _fetchLooks() async {
    final id = _buildId;
    if (id == null || _looksAsked) return;
    _looksAsked = true;
    _fetchLook();

    final looks = await widget.svc.motifOptions(id);
    if (!mounted) return;
    setState(() => _looks = looks);
  }

  // A tap is a real write, and the card only changes once it lands — so the
  // tile marks itself immediately and the picture follows. Showing the tile as
  // unselected until the round trip returns reads as a tap that did nothing.
  Future<void> _pick(String id) async {
    final buildId = _buildId;
    if (buildId == null || _picking || id == _picked) return;
    _touched = true;

    setState(() {
      _picking = true;
      _picked = id;
    });

    final error = await widget.svc.pickMotif(buildId, id);
    if (!mounted) return;

    setState(() {
      _picking = false;
      if (error != null) _picked = null;
    });

    // The preview draws the artwork itself, so it has to read the new one.
    if (error == null) _fetchLook();

    if (error != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(error), backgroundColor: Colors.red),
      );
    }
  }

  // UPLOAD, the front door (ARTWORK-PLAN).
  //
  // Here rather than on the create sheet for one reason: the cover belongs to a
  // build, and this is the first moment a build id exists. The create sheet
  // would have to hold the bytes and apply them afterwards, which is a second
  // upload path for a picture that would land seconds later anyway.
  Future<void> _upload() async {
    final buildId = _buildId;
    if (buildId == null || _uploading) return;
    _touched = true;

    setState(() => _uploading = true);
    final picked = await widget.svc.pickAndUploadImage();
    if (!mounted) return;

    // Backed out of the picker: no error, no snackbar, nothing happened.
    if (picked.url == null && picked.error == null) {
      setState(() => _uploading = false);
      return;
    }

    final error = picked.error ?? await widget.svc.setCoverImage(buildId, picked.url!);
    if (!mounted) return;

    setState(() {
      _uploading = false;
      if (error == null) {
        _fetchLook();
        _hasCover = true;
        // Their own picture is now the cover, so nothing in the strip is on.
        _picked = null;
      }
    });

    if (error != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(error), backgroundColor: Colors.red),
      );
    }
  }

  String get _elapsed {
    final start = widget.startedAt;
    if (start == null) return '';
    final d = DateTime.now().difference(start);
    if (d.isNegative) return '';
    return '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  Build? get _build {
    final id = _buildId;
    if (id == null) return null;
    for (final b in widget.svc.builds) {
      if (b.id == id) return b;
    }
    return null;
  }

  // The page landed. Hand the finished build back to whoever pushed this route
  // and let THEM navigate — there is one way into an event on this screen's
  // caller and this is not a second one.
  //
  // This listener deliberately does NOT setState: the service notifies from
  // stream callbacks and completed futures, and one of those landing mid-build
  // would throw. The picture repaints through the ListenableBuilder below,
  // which is safe from any phase.
  // THE PICTURE NEVER GOES BACKWARDS.
  //
  // Each beat is a new URL, and swapping straight to a new Image.network means
  // the card blanks to the placeholder while the next one is fetched — and the
  // FIRST render of a card is uncached on the server, so that blank can be most
  // of the wait. Fetch the next one out of sight and only put it on screen once
  // it has decoded, so the card only ever gains detail.
  void _syncCard() {
    if (!mounted) return;
    final id = _buildId;
    if (id == null) return;
    final next = widget.svc.cardUrlFor(id);
    if (next == null || next == _shownUrl || next == _loadingUrl) return;

    _loadingUrl = next;
    precacheImage(NetworkImage(next), context).then((_) {
      if (!mounted || _loadingUrl != next) return;
      setState(() {
        _shownUrl = next;
        _loadingUrl = null;
        _imageError = null;
      });
    }).catchError((Object e) {
      if (!mounted || _loadingUrl != next) return;
      // Keep whatever is already on screen; a later beat may well succeed.
      setState(() {
        _loadingUrl = null;
        if (kDebugMode) _imageError = '$e';
      });
    });
  }

  void _onSvc() {
    if (!mounted) return;
    _syncCard();
    if (_leaving) return;
    final b = _build;
    if (b == null || b.isGenerating) return;
    // A failure is not this screen's to explain: the service already holds the
    // reason and HomeScreen is where a build failure is reported. Say so for a
    // moment, then give the rail back.
    if (b.failed) {
      _bailOut();
      return;
    }
    _leaveWith(b);
  }

  void _leaveWith(Build b) {
    if (_leaving) return;

    // CREATE-PLAN §5: not while the host is mid-edit. `_pendingPop` is what
    // makes the wait screen's exit the host's rather than the build's.
    if (_editorsOpen > 0) {
      _pendingPop = true;
      return;
    }

    // WAIT-SCREEN FORM (2026-09-13): A HOST WHO IS WORKING HERE LEAVES WHEN
    // THEY SAY SO. The screen is a form now, not a spinner with extras, and
    // somebody halfway down it when the page lands would lose their place to
    // a 900ms timer. So once they have touched anything, the page landing
    // puts a button up instead; a host who only watched still goes straight
    // in, exactly as before.
    if (_touched) {
      if (!_ready) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _ready = true);
          // The page has its own theme now; the preview wears it.
          _fetchLook();
        });
      }
      return;
    }

    _leaving = true;
    // A beat on the finished card first: the repaint into the event's own
    // colours is the last thing that happens here and it is worth seeing.
    Future.delayed(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      Navigator.of(context).pop(b);
    });
  }

  void _editorOpened() {
    _editorsOpen += 1;
    _touched = true;
  }

  void _editorClosed() {
    _editorsOpen -= 1;
    if (_editorsOpen < 0) _editorsOpen = 0;
    if (!mounted || _editorsOpen > 0 || !_pendingPop) return;

    _pendingPop = false;
    final b = _build;
    if (b != null && !b.isGenerating && !b.failed) _leaveWith(b);
  }

  /// One correction, straight to the server. Nothing is held here: the write
  /// lands before this returns, so leaving the screen at any moment leaves
  /// nothing behind.
  Future<void> _editFact(String key, FactEdit edit) async {
    final id = _buildId;
    if (id == null) return;

    setState(() => _busyFact = key);

    final error = await widget.svc.setBuildFacts(
      id,
      timeShape: edit.timeShape,
      audience: edit.audience,
      details: edit.details,
      placeVote: edit.placeVote,
      cohostEmails: edit.cohostEmails,
      clear: edit.clear,
      createCall: edit.createCall,
      name: edit.name,
      confirmVoteRemoval: (kind, votes) => confirmVoteRemoval(context, kind, votes),
    );

    if (!mounted) return;
    setState(() => _busyFact = null);

    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
    }
  }

  // Leave with nothing, so the caller navigates nowhere and whatever went
  // wrong is reported where failures are already reported.
  void _bailOut() {
    if (_leaving) return;
    _leaving = true;
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (!mounted) return;
      Navigator.of(context).pop();
    });
  }

  // Has intake named it yet? The row carries the placeholder until it has.
  bool get _named {
    final title = (_build?.title ?? '').trim();
    return title.isNotEmpty && !_placeholders.contains(title);
  }

  static const _placeholders = [
    'Building…',
    'Building...',
    'Building your page…',
  ];

  String get _status {
    if (_error != null) return "That didn't start";
    final b = _build;
    if (b != null && b.failed) return "That didn't work out";
    switch (widget.svc.cardBeatFor(_buildId ?? -1)) {
      case 'ready':
        return 'Ready';
      // 'artwork' is no longer a stage. The bank fills the motif columns at
      // intake, synchronously, so the card has never been bare by the time
      // anybody is looking — there is nothing to wait for and nothing to
      // announce. The case is kept because an event built before the flip can
      // still have that beat recorded against it.
      case 'artwork':
      case 'named':
        return 'Building the page';
      default:
        // No beat recorded. Either nothing has happened yet, or this screen was
        // RE-ENTERED after the beats it missed — in which case naming a stage
        // would be a guess, and the honest line is that it is still going.
        return _named ? 'Still building' : 'Reading your plan';
    }
  }

  String get _headline {
    final b = _build;
    final title = (b?.title ?? '').trim();
    if (title.isNotEmpty && !_placeholders.contains(title)) return title;
    final words = widget.fallbackWords.trim();
    if (words.isEmpty) return 'Your event';
    final firstLine = words.split('\n').first.trim();
    return firstLine.length > 60 ? '${firstLine.substring(0, 60)}…' : firstLine;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final done = widget.svc.cardBeatFor(_buildId ?? -1) == 'ready';

    // THE HOUSE FRAME (DESIGN-SYSTEM.md): wash, the grey round back button and
    // the brand-face title. The card, the strip and the clock below are this
    // screen's own and stay exactly as they were.
    return MimiScreen(
      title: _ready ? 'Your event is ready' : 'Making your event',
      backTooltip: 'Back to my events',
      onBack: () => Navigator.of(context).maybePop(),
      // The way in, once there is one and the host is still working here.
      footer: _ready
          ? Align(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: MimiPrimaryButton(
                  large: true,
                  icon: Icons.arrow_forward_rounded,
                  label: 'Open your event',
                  onPressed: () {
                    final b = _build;
                    if (b == null || _leaving) return;
                    _leaving = true;
                    Navigator.of(context).pop(b);
                  },
                ),
              ),
            )
          : null,
      body: SingleChildScrollView(
        // Scrollable so nothing can overflow: a short viewport, a long event
        // name and (in dev) a diagnostic line all land in the same column.
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // WAIT-SCREEN THEME: the event's own opening, painted here
                  // from its theme. The server-drawn share card (`_card`)
                  // stands in until the look has been read.
                  if (_look != null) _preview() else _card(cs),
                  _looksStrip(cs),
                  const SizedBox(height: 22),
                  // THE WAIT IS THE STAR'S FIRST BIG MOMENT: Mimi working while
                  // the event is built (it stands in for the spinner), happy
                  // when it is ready, heads-up if it did not start.
                  Center(
                    child: MimiStar(
                      pose: _error != null
                          ? MimiPose.headsUp
                          : done
                              ? MimiPose.happy
                              : MimiPose.working,
                      size: 72,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _headline,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: roleStyle(TextRole.section, house: context.house),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          _status,
                          style: TextStyle(fontSize: MimiType.body, color: context.house.muted),
                        ),
                      ),
                      if (_elapsed.isNotEmpty) ...[
                        const SizedBox(width: 9),
                        Text(
                          _elapsed,
                          style: TextStyle(
                            fontSize: MimiType.body,
                            color: context.house.muted,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (kDebugMode && _imageError != null) ...[
                    const SizedBox(height: 12),
                    // The URL is half the diagnosis: opening it says which end
                    // failed. A picture means the fetch failed here; an error
                    // page means the render did. Same move the Shareables
                    // fallback makes, for the same reason.
                    SelectableText(
                      "The card image didn't load: $_imageError\n"
                      "${_loadingUrl ?? _shownUrl ?? widget.svc.cardUrlFor(_buildId ?? -1) ?? 'no card url'}",
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: MimiType.caption, color: cs.error),
                    ),
                  ],
                  _factsBlock(),
                  _handleAllTile(),
                  _styleSection(),
                  const SizedBox(height: 22),
                  if (!_ready)
                  Text(
                    'You can leave this – it keeps building, and your event is '
                    'waiting on your home when it lands.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: MimiType.rowLine, color: context.house.muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // THE CONFIRM (CREATE-PLAN §5). Absent until intake has answered, because
  // before that there is nothing to confirm and an empty rail of chips under a
  // card reads as something broken — the same rule the looks strip follows.
  Widget _factsBlock() {
    final id = _buildId;
    if (id == null) return const SizedBox.shrink();

    final payload = widget.svc.factsFor(id);

    // WAIT-SCREEN FORM: the whole form when the server sends one; the chip
    // strip only for a server that predates it.
    final form = payload == null ? null : payload['form'];
    if (form is List && form.isNotEmpty) {
      return SetupFactsForm(
        form: [for (final f in form) Map<String, dynamic>.from(f as Map)],
        busyKey: _busyFact,
        onEdit: _editFact,
        onEditorOpen: _editorOpened,
        onEditorClose: _editorClosed,
      );
    }

    final raw = payload == null ? null : payload['facts'];
    if (raw is! List || raw.isEmpty) return const SizedBox.shrink();

    return SetupFactsBlock(
      facts: [for (final f in raw) Map<String, dynamic>.from(f as Map)],
      busyKey: _busyFact,
      onEdit: _editFact,
      onEditorOpen: _editorOpened,
      onEditorClose: _editorClosed,
    );
  }

  // LET MIMI HANDLE IT ALL (owner, Sep 17 2026) – the quick option for a
  // casual event: a central place, nothing to configure. Beside the form
  // because it answers the same kind of question ("how is this run?"), and
  // present only once the event exists to hand over. The sheet shows what
  // guests may get first, with the button at the top, so it costs one tap for
  // a host who already knows. Everything stays adjustable in Run it.
  bool _handedAll = false;

  Widget _handleAllTile() {
    final id = _buildId;
    if (id == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: MimiCard.rows(rows: [
        MimiRow(
          icon: Icons.auto_awesome,
          lead: MimiStar(pose: _handedAll ? MimiPose.happy : MimiPose.calm, size: 36),
          title: _handedAll ? "Mimi's handling it" : 'Let Mimi handle it all',
          subtitle: _handedAll
              ? 'She runs the reminders, the nudges and the page. Change any of it on Mimi\'s Desk.'
              : 'Reminders, nudges and the page – she does it and tells you. See what guests may get.',
          trailing: _handedAll ? Icon(Icons.check, size: 20, color: context.house.ink) : Icon(Icons.chevron_right, size: 20, color: context.house.muted),
          onTap: _handedAll
              ? null
              : () async {
                  _editorOpened();
                  final done = await showHandleAllSheet(
                    context,
                    loadPreview: () => widget.svc.mimiHandleAllPreview(id),
                    apply: () => widget.svc.mimiHandleAll(id),
                  );
                  _editorClosed();
                  if (mounted && done) setState(() => _handedAll = true);
                },
        ),
      ]),
    );
  }

  // THE STRIP (ARTWORK-PLAN §2).
  //
  // Under the card rather than instead of it: `build_wait_screen`'s own rule is
  // that there is exactly one composition of a share card in this product and
  // this screen is not a second one. So the card stays the hero and a tap
  // repaints it, through the same never-goes-backwards path every other beat
  // uses.
  //
  // Absent when there is nothing to offer, which is the honest empty state: an
  // empty rail of grey boxes under a card is worse than a card on its own.
  Widget _looksStrip(ColorScheme cs) {
    // Upload is offered even with nothing in the strip - "use your own picture"
    // is not a fallback for the bank being empty, it is the better answer.
    if (_looks.isEmpty && _buildId == null) return const SizedBox.shrink();

    // THE TILES AND THE CARD ABOVE ARE PAINTED FROM THE SAME DEFAULTS, and that
    // is not a coincidence to be grateful for — it is why this is correct.
    // `ShareCard.theme_of/1` reads the theme out of `raw_code`, which does not
    // exist until the page is generated, so while this screen is up the card is
    // rendered through `Palette.resolve(%{})`: the platform's own palette. Which
    // is exactly what `DesignTokens.fallback` gives these tiles.
    //
    // (A first mock gave the card a warm theme and the strip looked like it
    // belonged to a different product. That mismatch cannot happen here — the
    // mock was lying, not the code. When the page finally lands the card DOES
    // repaint into the event's real colours, and this screen pops 900ms later.)
    // WAIT-SCREEN THEME: the tiles wear the theme the host is choosing, the
    // same one the preview above wears, so the strip and the picture agree.
    // (Before the look is read this is still the platform fallback, which is
    // what the server-drawn card uses too — see the comment above.)
    final tokens = _look != null
        ? _tokens()
        : DesignTokens.fallback(Theme.of(context).brightness);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        // RENDER-PLAN part 3: at iOS's 3.1x the pill beside the heading took
        // nearly the whole row and the heading wrapped ONE LETTER PER LINE.
        // Below 280px × the text size the pill drops under the heading, the
        // desk row's rule; everywhere else the row is as it was.
        Builder(builder: (context) {
          final heading = MimiHeading(
            _hasCover ? 'Your picture is on it' : 'Or wear a different look',
          );
          // A PILL, not a tile in the strip. The strip is a row of
          // things this event could LOOK like and every tile in it is a
          // picture; "go and find a file" is a different kind of act and
          // sitting it among them would make the strip mean two things.
          // (The house pill's own style, spelled out here only because its
          // icon turns into a spinner mid-upload.)
          final pill = FilledButton.icon(
            onPressed: _uploading ? null : _upload,
            icon: _uploading
                ? SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 2, color: context.house.ink),
                  )
                : const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: Text(
              _hasCover ? 'Change' : 'Use my picture',
              style: mimiHeaderStyle(
                const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800),
              ),
            ),
            style: MimiPill.styleOf(context),
          );
          return LayoutBuilder(builder: (context, c) {
            if (c.maxWidth < 280 * MediaQuery.textScalerOf(context).scale(1)) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [heading, const SizedBox(height: 8), pill],
              );
            }
            return Row(children: [Expanded(child: heading), pill]);
          });
        }),
        const SizedBox(height: 10),
        if (_looks.isNotEmpty)
          SizedBox(
            height: 72,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _looks.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) => _lookTile(_looks[i], tokens, cs),
            ),
          ),
      ],
    );
  }

  Widget _lookTile(Map<String, dynamic> look, DesignTokens tokens, ColorScheme cs) {
    final id = look['id'];
    if (id is! String) return const SizedBox.shrink();

    final painted = MotifPaint.paint(look['preview'] as String?, tokens, motif: look);
    final selected = id == _picked;

    return Semantics(
      button: true,
      selected: selected,
      label: 'Try this artwork',
      child: InkWell(
        onTap: _picking ? null : () => _pick(id),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 122,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: tokens.bg,
            border: Border.all(
              color: selected ? context.house.ink : context.house.hairline,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: painted == null
              ? const SizedBox.shrink()
              : MotifPreview(svg: painted),
        ),
      ),
    );
  }

  DesignTokens _tokensFor(Map<String, dynamic> theme) {
    final mode = '${theme['mode'] ?? ''}';
    final brightness = mode == 'dark'
        ? Brightness.dark
        : mode == 'light'
            ? Brightness.light
            : MediaQuery.platformBrightnessOf(context);
    return DesignTokens.fromThemeBlock(theme, brightness);
  }

  DesignTokens _tokens() => _tokensFor(_theme);

  // THE OPENING OF THE PAGE, as the page will draw it: the band of artwork,
  // the event's display word over it, and the name underneath in the theme's
  // own heading face, on the theme's own ground. The same MotifHero the event
  // page renders — not a picture of it — so what the host styles here is what
  // the page is.
  Widget _preview() {
    final tokens = _tokens();
    final motif = _look?['motif'] is Map ? Map<String, dynamic>.from(_look!['motif'] as Map) : null;
    final artwork = _look?['artwork'] is Map ? Map<String, dynamic>.from(_look!['artwork'] as Map) : null;
    final height = (artwork?['hero_height'] as num?)?.toDouble() ?? 132;

    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        decoration: BoxDecoration(
          color: tokens.bg,
          border: Border.all(color: tokens.border),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MotifHero(
              svg: motif?['hero'] as String?,
              tokens: tokens,
              motif: motif,
              display: motif?['display'] is Map ? motif!['display'] as Map : null,
              cover: artwork?['cover_image'] as String?,
              height: height,
            ),
            // THE WHOLE NAME, as the page draws it (RENDER-PLAN part 4). Two
            // lines cut a real name to "Priya's surprise 40th birthday …" —
            // at 3.1x, "Priya's surp…" — in a preview whose whole promise is
            // "this is what the page is"; the page itself never cuts it.
            // WordFit keeps a long word whole at a large font.
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: WordFit(
                text: _headline,
                style: tokens.headingStyle('h1', color: tokens.textStrong),
                child: Text(
                  _headline,
                  style: tokens.headingStyle('h1', color: tokens.textStrong),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // STYLE — presets first (each one the event's own artwork in that preset's
  // colours, which is the question a host is actually asking), then the font,
  // the colour and light/dark, then everything else behind one tap.
  Widget _styleSection() {
    final look = _look;
    if (look == null) return const SizedBox.shrink();

    final motif = look['motif'] is Map ? Map<String, dynamic>.from(look['motif'] as Map) : null;
    final vibes = (look['vibes'] as List? ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();

    bool presetOn(Map<String, dynamic> t) => t.isNotEmpty &&
        t.entries.every((e) => '${e.value}'.toUpperCase() == '${_theme[e.key] ?? ''}'.toUpperCase());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 22),
        Padding(
          padding: EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            'Style',
            style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800, color: context.house.text),
          ),
        ),
        MimiCard(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Mimi picked a look – change anything and the preview follows.',
                style: TextStyle(fontSize: MimiType.rowLine, color: Colors.grey.shade700),
              ),
              if (vibes.isNotEmpty) ...[
                const SizedBox(height: 12),
                SizedBox(
                  height: 86,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: vibes.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, i) {
                      final v = vibes[i];
                      final t = v['theme'] is Map ? Map<String, dynamic>.from(v['theme'] as Map) : <String, dynamic>{};
                      final tokens = _tokensFor(t);
                      final painted = MotifPaint.paint(motif?['hero'] as String?, tokens, motif: motif);
                      final on = presetOn(t);
                      return Semantics(
                        button: true,
                        selected: on,
                        label: 'Style ${v['id']}',
                        child: InkWell(
                          onTap: () => _restyle(t),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            width: 104,
                            decoration: BoxDecoration(
                              color: tokens.bg,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: on ? context.house.ink : context.house.hairline, width: on ? 2 : 1),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (painted != null) MotifPreview(svg: painted),
                                Align(
                                  alignment: Alignment.bottomLeft,
                                  child: Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: Text(
                                      'Aa',
                                      style: tokens.headingStyle('h3', color: tokens.textStrong),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
              ThemeTokenControls(
                theme: _theme,
                onChange: _restyle,
                rows: _moreStyle
                    ? ThemeTokenControls.allRows
                    : const ['font', 'accent', 'mode'],
                brandColours: widget.svc.myProfile?.brandColors ?? const [],
                door: 'wait',
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _moreStyle = !_moreStyle),
                  child: Text(_moreStyle ? 'Fewer options' : 'More options'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // The card, at the proportions the server actually draws (1200x630).
  //
  // Only ever shows a picture that has already decoded (see _syncCard), so the
  // switch is a cross-fade between two real cards rather than a blink through
  // an empty box. A URL that fails leaves the last good one up.
  Widget _card(ColorScheme cs) {
    final url = _shownUrl;

    return AspectRatio(
      aspectRatio: 1200 / 630,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 420),
          child: url == null
              ? _placeholder(cs)
              : Image.network(
                  url,
                  key: ValueKey(url),
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, error, __) {
                    // A grey rectangle that never changes is the shape of a bug
                    // nobody can see — this end cannot tell a cold render from a
                    // renderer that is not running, and last time that stayed
                    // unfalsifiable for a whole session. Say what happened in
                    // dev; a guest never sees this.
                    if (kDebugMode && _imageError == null) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) setState(() => _imageError = '$error');
                      });
                    }
                    return _placeholder(cs);
                  },
                ),
        ),
      ),
    );
  }

  // Before the first picture arrives. Carries the event's own emoji rather
  // than being a bare grey slab — the icon is the one mark the platform has
  // from the moment the build row exists, and an empty rectangle reads as
  // something broken where a quiet mark reads as something coming.
  Widget _placeholder(ColorScheme cs) {
    final icon = (_build?.icon ?? '').trim();

    return Container(
      key: const ValueKey('placeholder'),
      decoration: BoxDecoration(
        color: context.house.circle,
        border: Border.all(color: context.house.hairline),
        borderRadius: BorderRadius.circular(18),
      ),
      child: icon.isEmpty || icon.startsWith('hero-')
          ? null
          : Center(
              child: Opacity(
                opacity: 0.35,
                child: Text(icon, style: const TextStyle(fontSize: 46)),
              ),
            ),
    );
  }
}
