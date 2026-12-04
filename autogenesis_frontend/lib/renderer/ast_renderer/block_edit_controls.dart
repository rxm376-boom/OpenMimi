part of '../ast_renderer.dart';

// The edit-mode block controls: per-block ops, the style sheet, drag handles.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

/// Edit-mode overlay for BLOCK-level nodes: a compact pill of quick ops
/// (move up, move down, delete) floating at the block's top-right, plus a
/// subtle outline on hover so the block's bounds read clearly. Purely
/// ephemeral chrome — never synced, never rendered outside Edit Mode. The
/// ops themselves stage into the owner's draft (previewable, discardable),
/// which is why delete needs no confirmation dialog – except for the RSVP
/// (see `_remove`).
/// The words to preview a font with: this node's own content when it is a
/// literal, and a neutral sample when it is a binding, empty, or long enough
/// that every row would truncate to the same thing. Seeing "Bad Bunny Night"
/// in six faces is a choice; seeing "The quick brown fox" is homework.
String _fontSample(Map<String, dynamic> node) {
  final raw = '${node['content'] ?? ''}'.trim();
  if (raw.isEmpty || raw.contains(r'$')) return 'The quick brown fox';
  return raw.length > 28 ? raw.substring(0, 28) : raw;
}

/// UX-AUDIT-9 M1 — how many STORED rows this block is the page's view of.
///
/// Asked of the BINDING, never of the component type. A block that draws rows
/// somebody put there is the same problem whatever it is called, and a type
/// list would be a second vocabulary to keep in step with the first — it would
/// have been wrong the day a new list component shipped.
///
/// Literal rows written into the node are deliberately NOT counted: those are
/// the host's own words, they travel with the block into the draft, and undo
/// covers them. What counts is rows that live in state or a collection, which
/// is where a guest's answer goes.
int _recordsBehind(Map<String, dynamic> node, Map<String, dynamic> state) {
  for (final prop in const ['data_source', 'collection', 'source', 'bind']) {
    final raw = node[prop];
    if (raw is! String) continue;
    final name = raw.trim();
    if (name.isEmpty) continue;
    // A bare name is a collection; anything starting with $ is already a path.
    final v = StateResolver.resolve(
      name.startsWith(r'$') ? name : '\$state.$name',
      state,
    );
    if (v is List && v.isNotEmpty) return v.length;
  }
  return 0;
}

/// What to CALL a block where a host reads its name – the docked toolbar's
/// caption, its button names, the drag label. Same rule as [_blockNoun]:
/// never the component name. WALK-LOG journey 7: selecting a name field
/// captioned the toolbar "TextInput", and a screen reader said "Remove
/// TextInput". Types not listed read as their words ("PhotoGallery" →
/// "Photo gallery").
/// A block's name inside a sentence – "Style picture", "Remove RSVP". The
/// name drops to lower case, except an acronym, which keeps its capitals: the
/// sheet used to say "Style rsvp".
String blockNameInSentence(String name) {
  final first = name.split(' ').first;
  if (first.length > 1 && first == first.toUpperCase()) return name;
  return name.toLowerCase();
}

/// The block's name as a host reads it, from the block itself where its type
/// alone says too little (journey 10: the event's name read "Style edit
/// inline"). The event's name line – an EditInline drawn as a heading – is the
/// "Title", a plain editable line is "Text", and the banner the event opens on
/// (it carries the artwork) is the "Top banner".
String blockNameFor(Map node) {
  final type = '${node['type'] ?? ''}';
  if (type == 'EditInline') return '${node['variant'] ?? ''}'.isNotEmpty ? 'Title' : 'Text';
  if (type == 'Band' && node['__masthead'] == true) return 'Top banner';
  return blockDisplayName(type);
}

/// An EditInline drawn as a heading, in six steps, smallest first. "Biggest"
/// is the invitation-scale name: "Huge" alone never got there (WALK-LOG
/// Journey 37, Part 1 #5).
const kTitleSteps = [('h4', 'Small'), ('h3', 'Medium'), ('h2', 'Large'), ('h1', 'Extra large'), ('display2', 'Huge'), ('display1', 'Biggest')];

/// Which of [kTitleSteps] a stored variant is. "display" and "heading" are
/// older spellings (100+ templates carry "display"), drawn as h1 and h2 –
/// the renderer's `_editInline` reads them the same way.
String titleStepOf(String variant) => const {'display': 'h1', 'heading': 'h2'}[variant] ?? variant;

String blockDisplayName(String type) {
  const names = {
    'Band': 'Banner',
    'HeroCard': 'Cover',
    'Flex': 'Group',
    'Stack': 'Group',
    'Match': 'Group',
    'Card': 'Card',
    'Text': 'Text',
    'Overline': 'Small heading',
    'TextInput': 'Text box',
    'TextArea': 'Text box',
    'NumberInput': 'Number box',
    'Image': 'Picture',
    'Rsvp': 'RSVP',
    'QABox': 'Questions box',
    'ListRow': 'Row',
    'KeyValue': 'Details',
    'StatRow': 'Numbers',
    'FileInput': 'File upload',
    'Spacer': 'Space',
    'Agenda': 'Schedule',
    'Settlement': 'Settle-up',
    'SlotBoard': 'Sign-up list',
    'SlotPicker': 'Sign-up list',
  };
  final named = names[type];
  if (named != null) return named;
  final words = type
      .replaceAllMapped(RegExp(r'(?<=[a-z0-9])(?=[A-Z])'), (_) => ' ')
      .trim()
      .toLowerCase();
  if (words.isEmpty) return 'Block';
  return words[0].toUpperCase() + words.substring(1);
}

/// What only works before the event, so it never goes to Memories – the
/// server's `EventPages.plans_only?/1` list, which reads this one to stay in
/// step (block_to_page_test.exs).
const kPlansOnlyTypes = {'Rsvp', 'DatePoll', 'PlaceVote', 'Countdown'};

/// Whether a block – or anything inside it – stays on Plans.
bool blockStaysOnPlans(Object? node) {
  if (node is Map) {
    if (kPlansOnlyTypes.contains(node['type'])) return true;
    return node.values.any(blockStaysOnPlans);
  }
  if (node is List) return node.any(blockStaysOnPlans);
  return false;
}

/// The four type steps a Text's size and a section's title size share, in the
/// host's words, smallest first.
const kTypeSizeSteps = [('sm', 'Small'), ('md', 'Medium'), ('lg', 'Large'), ('xl', 'Extra large')];

/// A style chip's value in the host's words (WALK-LOG journey 7, ruled Sep 24
/// 2026). The style sheet's rows were the renderer's token names – "snug",
/// "accent-soft", "between" – which say nothing to somebody choosing a look.
/// Keyed by the prop, because one word means different things on different
/// rows ("inset" is a background on one and a card style on another). A value
/// with no entry reads as itself, capitalised.
String styleChipWords(String prop, String value) {
  const space = {
    'tight': 'Tightest',
    'snug': 'Tight',
    'normal': 'Normal',
    'relaxed': 'Roomy',
    'loose': 'Roomiest',
  };
  const words = <String, Map<String, String>>{
    'background': {
      'surface': 'Plain',
      'alt': 'Shaded',
      'inset': 'Deeper shade',
      'accent': 'Event colour',
      'accent-soft': 'Soft event colour',
      'none': 'None',
    },
    'size': {'sm': 'Small', 'md': 'Medium', 'lg': 'Large', 'xl': 'Extra large'},
    'variant': {
      // Cards
      'surface': 'Plain',
      'elevated': 'Raised',
      'outlined': 'Outline',
      'ghost': 'No border',
      'inset': 'Sunken',
      'accent': 'Event colour',
      'gradient': 'Gradient',
      'tile': 'Tile',
      'glass': 'Frosted',
      // Buttons
      'primary': 'Filled',
      'secondary': 'Second colour',
      'subtle': 'Soft',
      'dashed': 'Dashed',
      'danger': 'Red',
    },
    'gap': space,
    'spacing': space,
    'padding': space,
    'pad_y': space,
    'justify': {
      'start': 'Start',
      'center': 'Center',
      'end': 'End',
      'between': 'Spread to the edges',
      'around': 'Spaced around',
      'evenly': 'Evenly spaced',
    },
    // A group's cross-axis: which way that is depends on DIRECTION, so the
    // words cannot say top or left.
    'align': {'start': 'Start', 'center': 'Center', 'end': 'End', 'stretch': 'Stretch'},
    'direction': {'row': 'Side by side', 'column': 'Stacked'},
  };
  final named = words[prop]?[value];
  if (named != null) return named;
  return value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);
}

/// What to call this block in a sentence a host reads. Falls back to the plain
/// word "block", never to a component name — "Remove the QABox?" is the
/// platform's vocabulary leaking into the product's.
String _blockNoun(String type) {
  const names = {
    'List': 'list',
    'Table': 'table',
    'Checklist': 'checklist',
    'SlotBoard': 'sign-up list',
    'SlotPicker': 'sign-up list',
    'AvailabilityGrid': 'availability grid',
    'DatePoll': 'date poll',
    'PlaceVote': 'place vote',
    'Poll': 'poll',
    'QABox': 'questions box',
    'Guestbook': 'guestbook',
    'PhotoDrop': 'photo drop',
    'Reviews': 'reviews',
    'StickerWall': 'sticker wall',
    'CollectionForm': 'form',
    'Form': 'form',
    'Leaderboard': 'leaderboard',
    'Kanban': 'board',
    'Agenda': 'schedule',
    'Timeline': 'timeline',
    'PhotoGallery': 'gallery',
    'Collage': 'collage',
    'CommentThread': 'comments',
    'Waitlist': 'waitlist',
    'SeatingChart': 'seating chart',
    'Settlement': 'settle-up',
    'Cart': 'cart',
    'Scoreboard': 'scoreboard',
  };
  return names[type] ?? 'block';
}

class _BlockEditControls extends StatefulWidget {
  final String typeLabel;
  final bool canMoveUp;
  final bool canMoveDown;
  final void Function(String op) onOp;
  final Widget child;

  /// The node's current props (for the style sheet's selected states) and the
  /// per-node restyle callback — sends a validated props map through the
  /// set_style draft op.
  final Map<String, dynamic> node;
  final void Function(Map<String, dynamic> props)? onStyle;

  /// Touch-mode plumbing: [compact] switches the affordance from hover pills
  /// (desktop) to tap-to-select (phones — no hover exists, and five tiny
  /// buttons on every block is clutter). Selection is a single slot in
  /// [ephemeral], keyed by the node's nid (stable across move ops) with the
  /// render [path] as fallback.
  final String path;
  final EphemeralStore ephemeral;
  final bool compact;

  /// LAYOUT-AWARE OPS: siblings flow horizontally at this viewport → the
  /// move affordance reads ←/→ (same sibling-swap ops underneath).
  final bool horizontal;

  /// Direct Grid child → the style sheet offers WIDTH (span).
  final bool inGrid;

  /// Op-wrapped ancestor chain (type → selection id, nearest last) for the
  /// compact selection breadcrumb.
  final List<MapEntry<String, String>> ancestors;

  /// DRAG AND DROP: the block's server addressing and its place among its
  /// siblings, published to [BlockSlotRegistry] so the canvas-wide drop
  /// target can resolve a pointer position to an insertion slot without
  /// touching the AST. Null jsonPath = this block isn't addressable and
  /// therefore isn't draggable either (the same rule that governs every
  /// other node op).
  final List<Object>? jsonPath;

  /// May this block RECEIVE a dragged block? Mirrors the server's host list;
  /// the client's copy only decides whether to OFFER the nest, never whether
  /// to allow it.
  final bool hostsChildren;

  /// Does this block show a people list (a DatePoll, an AvailabilityGrid, or
  /// a List / Table / Leaderboard the server named one)? Then the style sheet
  /// offers "Who sees names" – the block's `identity`.
  final bool namesBlock;

  /// UX-AUDIT-9 M1: how many stored rows this block is the view of, counted
  /// at the render site from state the client already holds (see
  /// [_recordsBehind]). Above zero, delete asks first and says the number.
  final int records;

  /// A List's or Table's row fields, for the host's Order and Group by.
  final List<String> rowKeys;

  const _BlockEditControls({
    required this.typeLabel,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onOp,
    required this.child,
    required this.path,
    required this.ephemeral,
    this.compact = false,
    this.node = const {},
    this.onStyle,
    this.horizontal = false,
    this.inGrid = false,
    this.ancestors = const [],
    this.jsonPath,
    this.hostsChildren = false,
    this.namesBlock = false,
    this.records = 0,
    this.rowKeys = const [],
    this.onToPage,
    this.eventDays = 1,
  });

  /// How many days the event runs. On a one-day event the RSVP's "Which
  /// days" choice has nothing to ask (walk, Journey 35: offered on a race).
  final int eventDays;

  /// A block sent to the event's OTHER page (Plans ↔ Memories), moved or
  /// copied – the server's `to_page` op. Null where it isn't offered.
  final void Function(String page, bool copy)? onToPage;

  @override
  State<_BlockEditControls> createState() => _BlockEditControlsState();
}

class _BlockEditControlsState extends State<_BlockEditControls> {
  /// The block's name as a host reads it (see [blockDisplayName]).
  String get _name => widget.typeLabel == '${widget.node['type'] ?? ''}'
      ? blockNameFor(widget.node)
      : blockDisplayName(widget.typeLabel);

  /// Remove this block. An empty block goes straight to the draft (undo covers
  /// it). Two ask first, in the words of what they take away:
  ///
  ///   * THE RSVP, always. It is the only place guests answer, and a page
  ///     without one looks fine to its host and is a dead end to everyone
  ///     else. When the event's address or guest list waits on an answer, the
  ///     server refuses it outright and says what to change
  ///     (`Editing.rsvp_removal_ok/3`).
  ///   * ANY BLOCK HOLDING GUESTS' ANSWERS (UX-AUDIT-9 M1). The reasoning that
  ///     earned the RSVP its dialog applies word for word to a bring list with
  ///     nine claims, a date poll with fourteen votes, a sign-up sheet with
  ///     thirty names: each is work guests put in, and each used to delete on
  ///     one tap with no count and no sentence. The host is told the number,
  ///     because nine is the difference between tidying and throwing something
  ///     away, and only they can tell which this is.
  ///
  /// The count is free — [_recordsBehind] reads state the client already
  /// holds, so nothing waits on a round trip to ask a question about a tap.
  Future<void> _remove() async {
    final isRsvp = widget.typeLabel == 'Rsvp';
    final n = widget.records;

    if (!isRsvp && n <= 0) {
      widget.onOp('delete');
      return;
    }

    final noun = _blockNoun(widget.typeLabel);
    final entries = n == 1 ? '1 entry is' : '$n entries are';

    final tok = context.getInheritedWidgetOfExactType<TokenScope>()?.tokens;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: tok?.surface,
        surfaceTintColor: Colors.transparent,
        title: Text(isRsvp ? 'Remove the RSVP?' : 'Remove the $noun?'),
        content: Text(
          isRsvp
              ? 'Guests answer here. Without it they can’t say they’re coming, and Mimi can’t count them.'
              : '$entries on it. Take it off the page and guests will have no '
                    'way to see or change what they put in.',
          style: const TextStyle(fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(style: eventPanelLinkStyle(tok), onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep it')),
          FilledButton(style: eventPanelDangerStyle(), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true && mounted) widget.onOp('delete');
  }

  // CAPTURE DIAGNOSIS registration: expose this block's nid → mounted context
  // to the host's selection hit-testing (see [NidGeometryRegistry]). Only
  // blocks carrying a platform-stamped nid register (edit controls only mount
  // in owner Edit Mode, so viewers never pay for this). Provider identity
  // guards the unregister, mirroring AnchorRegistry.
  NidGeometryRegistry? _nidRegistry;
  String? _registeredNid;
  late final BuildContext Function() _ctxProvider = () => context;

  void _syncNidRegistration() {
    final nid = '${widget.node['nid'] ?? ''}';
    final reg = NidGeometryScope.maybeOf(context);
    final next = nid.isEmpty ? null : nid;
    if (identical(reg, _nidRegistry) && next == _registeredNid) return;
    if (_nidRegistry != null && _registeredNid != null) {
      _nidRegistry!.unregister(_registeredNid!, _ctxProvider);
    }
    _nidRegistry = reg;
    _registeredNid = next;
    if (_nidRegistry != null && _registeredNid != null) {
      _nidRegistry!.register(_registeredNid!, _ctxProvider);
    }
  }

  // DRAG GEOMETRY registration: the same nid → context trick, plus the AST
  // addressing the drop resolver needs. Kept as a second registry rather than
  // folded into the one above, because that one answers a question about
  // PIXELS ("what did the owner circle?") and this one about STRUCTURE
  // ("which children array, at which index?") — merging them would make every
  // capture-diagnosis caller carry fields it has no use for.
  //
  // Re-registered on every rebuild rather than diffed: the index and sibling
  // count change on every insert, delete and move, and a registry that lags
  // the tree by one op resolves drops into the wrong gap.
  BlockSlotRegistry? _slotRegistry;
  String? _registeredSlotNid;

  void _syncSlotRegistration() {
    final registry = BlockSlotScope.maybeOf(context);
    final nid = '${widget.node['nid'] ?? ''}';
    final path = widget.jsonPath;

    if (!identical(registry, _slotRegistry) && _registeredSlotNid != null) {
      _slotRegistry?.unregister(_registeredSlotNid!, _ctxProvider);
      _registeredSlotNid = null;
    }
    _slotRegistry = registry;

    if (registry == null || nid.isEmpty || path == null || path.isEmpty) {
      if (_registeredSlotNid != null) {
        registry?.unregister(_registeredSlotNid!, _ctxProvider);
        _registeredSlotNid = null;
      }
      return;
    }

    // A block's nid can CHANGE on the same State object: deleting a sibling
    // lets Flutter reuse the Element at index i for what is now a different
    // node. Registering the new nid without dropping the old one leaves a
    // phantom in the registry — its context is still mounted, so nothing
    // prunes it, and it resolves drops into a children array that moved.
    if (_registeredSlotNid != null && _registeredSlotNid != nid) {
      registry.unregister(_registeredSlotNid!, _ctxProvider);
    }

    registry.register(
      BlockSlot(
        jsonPath: path,
        nid: nid,
        index: path.last is int ? path.last as int : 0,
        horizontal: widget.horizontal,
        hosts: widget.hostsChildren,
        context: _ctxProvider,
      ),
    );
    _registeredSlotNid = nid;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncNidRegistration();
    _syncSlotRegistration();
  }

  @override
  void didUpdateWidget(covariant _BlockEditControls old) {
    super.didUpdateWidget(old);
    _syncNidRegistration();
    _syncSlotRegistration();
  }

  @override
  void dispose() {
    if (_nidRegistry != null && _registeredNid != null) {
      _nidRegistry!.unregister(_registeredNid!, _ctxProvider);
    }
    if (_slotRegistry != null && _registeredSlotNid != null) {
      _slotRegistry!.unregister(_registeredSlotNid!, _ctxProvider);
    }
    _hoverReleaseTimer?.cancel();
    // A block deleted mid-hover must not leave a stale deepest-hover claim.
    if (widget.ephemeral.get<String>(_hoverKey, '') == widget.path) {
      widget.ephemeral.set(_hoverKey, '');
    }
    super.dispose();
  }

  // Curated per-node accent swatches (any hex works via the custom field).
  static const _swatches = [
    '#4F46E5',
    '#0EA5E9',
    '#0891B2',
    '#16A34A',
    '#84CC16',
    '#F59E0B',
    '#EA580C',
    '#DC2626',
    '#E11D48',
    '#EC4899',
    '#8B5CF6',
    '#6D28D9',
    '#B45309',
    '#0D9488',
    '#1E3A8A',
    '#18181B',
  ];

  // PER-NODE STYLE SHEET: accent (node-scoped re-brand), tone, and — where
  // the component supports them — background / card variant. Every tap
  // applies immediately through the draft (live preview, undoable), so the
  // sheet stays open for rapid iteration.
  void _openStyleSheet(BuildContext context) {
    final tok = TokenScope.of(context);
    final type = '${widget.node['type'] ?? ''}';
    // BRAND (owner, Sep 22 2026): the owner's brand colours lead the swatch
    // row, marked apart, so colouring one heading in the brand navy is a tap
    // rather than a hex code typed into the wheel.
    final brand = [
      for (final hex in EditScope.brandColoursOf(context))
        if (RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(hex)) hex.toUpperCase(),
    ];
    var accent = '${widget.node['accent'] ?? ''}';
    var accent2 = '${widget.node['accent2'] ?? ''}';
    var size = '${widget.node['size'] ?? ''}';
    var level = '${widget.node['level'] ?? ''}';
    // PER-TEXT FONT: the one OPEN value in the style sheet. Every other control
    // here is a chip row over a closed vocabulary; a font is any family, so it
    // gets a picker (see `_pickFont`) behind a row that shows the current face
    // in the face itself.
    var font = '${widget.node['font'] ?? ''}';
    var tone = '${widget.node['tone'] ?? ''}';
    var background = '${widget.node['background'] ?? ''}';
    var variant = '${widget.node['variant'] ?? ''}';
    // LAYOUT STRUCTURE (tranche 2): closed renderer enums / clamped ints —
    // real structural control, zero pixels.
    var columns = '${widget.node['columns'] ?? ''}';
    var mobileColumns = '${widget.node['mobile_columns'] ?? ''}';
    var span = '${widget.node['span'] ?? ''}';
    var direction = '${widget.node['direction'] ?? ''}';
    var justify = '${widget.node['justify'] ?? ''}';
    var alignV = '${widget.node['align'] ?? ''}';
    var gap = '${widget.node['gap'] ?? ''}';
    var spacing = '${widget.node['spacing'] ?? ''}';
    var padding = '${widget.node['padding'] ?? ''}';
    var aspect = '${widget.node['aspect'] ?? ''}';
    var fullWidth = widget.node['full_width'] == true;
    // SIZE AND LOOK, BOTH DOORS (owner, Sep 22 2026) — props the model could
    // always write and the host could not reach. Named steps, never pixels;
    // the server checks each against the block's own value set.
    var width = '${widget.node['width'] ?? ''}';
    var fit = '${widget.node['fit'] ?? ''}';
    var radius = '${widget.node['radius'] ?? ''}';
    var weight = '${widget.node['weight'] ?? ''}';
    var display = widget.node['display'] == true;
    var height = '${widget.node['height'] ?? ''}';
    var scrim = '${widget.node['scrim'] ?? ''}';
    var padY = '${widget.node['pad_y'] ?? ''}';
    // COVER-PLAN §1: what is behind the OPENING banner's words under a cover.
    var fill = '${widget.node['fill'] ?? ''}';
    // COVER-PLAN §4: where its cover goes and how big it is ('' = Auto).
    var coverLayout = '${widget.node['cover_layout'] ?? ''}';
    var coverSize = '${widget.node['cover_size'] ?? ''}';
    // A Section's title size (owner, Sep 30 2026) – '' is the default step.
    var treatment = '${widget.node['treatment'] ?? 'plain'}';
    var titleSize = '${widget.node['title_size'] ?? ''}';
    // PHASE-PLAN §4 — the sub-feature switches (what a platform-backed block
    // ASKS and SHOWS) live in the Settings group below, read and written
    // through its one `settings` map; `false` there is a real value ("stop
    // asking"), and an absent prop shows as the component's own default.
    // MULTIDAY-PLAN §4: "Which days?" stays off by default and is offered
    // only when the event runs several days.
    // COMPONENT-CONTRACT-PLAN §4: the RSVP's look, then its successor, the part's preset – and
    // since §5 every platform part's (the date vote, the next meeting card,
    // the guestbook…). The look in force, read the way the renderer reads it
    // (an older tree's "layout" included).
    dynamic preset = partPreset(widget.node);
    // WHO SEES WHO DID IT on a Q&A box / sticker wall, and WHO SEES NAMES on
    // a people list – shown as the level in force, the component's own
    // default when the prop is absent (a people list follows the guest list).
    dynamic identity = widget.node['identity'] ??
        switch ('${widget.node['type'] ?? ''}') {
          'StickerWall' => 'everyone',
          'QABox' => 'hosts',
          _ => 'guest_list',
        };
    // ASKS-PLAN §1: the host's own questions. Structured, so it gets an
    // editor rather than a chip row — but it still writes through the same
    // set_style call every chip above uses.
    var asksList = widget.node['asks'] is List
        ? (widget.node['asks'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
        : <Map<String, dynamic>>[];

    // BELOW THE WIDE SPLIT, A THIRD OF THE SCREEN (owner, Oct 1 2026, journey
    // 10), as Make it yours' Design side is: a block's look is judged on the
    // page above it, so the sheet scrolls in a third and the page is dimmed
    // only lightly. Taller, it covered the block it was styling – and in a
    // short window ran off the screen's foot.
    // THE BLOCK'S SETTINGS AND WORDS as they stand: one map the Settings and
    // Words groups read and `setProp` writes (owner, Oct 10 2026).
    final settings = <String, dynamic>{
      for (final k in const [
        'needs', 'transport', 'days', 'days_label', 'plus_ones', 'show_list', 'teams',
        'per_person', 'going_only', 'mode', 'keep_on_no', 'identity', 'from_rsvp',
        'recorded_by', 'show_place', 'show_countdown', 'limit', 'advance_visible_to',
        'show_counts', 'searchable', 'paginate', 'sort', 'group_by', 'day_starts_at',
        'low_at', 'when_full', 'book_label', 'release_label', 'cta_label', 'note_label',
        'submit_label', 'total_label', 'label', 'open_label', 'closed_label', 'closed_message',
        'value_format', 'tone', 'tone_map',
      ])
        if (widget.node[k] != null) k: widget.node[k],
    };
    // The RSVP's answers: Going always, Maybe and Can't unless the host
    // dropped them.
    var rsvpOptions = widget.node['options'] is List
        ? (widget.node['options'] as List).map((e) => '$e').where((e) => const ['going', 'maybe', 'no'].contains(e)).toList()
        : <String>[];
    if (rsvpOptions.isEmpty) rsvpOptions = ['going', 'maybe', 'no'];
    var emptyTitle = switch (widget.node['empty']) {
      final Map m => '${m['title'] ?? ''}',
      final String line => line,
      _ => '',
    };
    // The lists people take things from (the page's claims pointer).
    final claimSources = ClaimsScope.sourcesOf(context);

    final narrow = MediaQuery.sizeOf(context).width < kWideBreakpoint;
    final bigText = MediaQuery.textScalerOf(context).scale(14) / 14 >= 1.6;
    showModalBottomSheet(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      backgroundColor: tok.surface,
      isScrollControlled: true,
      constraints: narrow && !bigText ? BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height / 3) : null,
      barrierColor: narrow ? Colors.black12 : null,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void apply(String key, String value) {
            // A COLOUR PICKED IS A COLOUR SHOWN. A tone the template set
            // (a grey countdown) beat the host's accent and the pick did
            // nothing (WALK-LOG Journey 39, Part 1 #3) – a colour picked
            // clears a tone that would hide it, in the same write.
            if (type != 'Agenda' && key == 'accent' && value.isNotEmpty && tone.isNotEmpty && tone != 'accent') {
              widget.onStyle?.call({key: value, 'tone': ''});
              setSheet(() {
                accent = value;
                tone = '';
              });
              return;
            }
            widget.onStyle?.call({key: value});
            if (key == 'fill') {
              FunnelClient.instance.track('banner_fill_set', props: {'fill': value, 'door': 'edit_mode'});
            }
            if (key == 'cover_layout') {
              FunnelClient.instance.track('banner_look_set', props: {'layout': value, 'door': 'edit_mode'});
            }
            if (key == 'cover_size') {
              FunnelClient.instance.track('cover_size_set', props: {'size': value, 'door': 'edit_mode'});
            }
            if (key == 'title_size') {
              FunnelClient.instance.track('section_title_size_set', props: {'size': value, 'door': 'edit_mode'});
            }
            if (const {
              'width', 'fit', 'radius', 'weight', 'height', 'scrim', 'pad_y',
              'size', 'level', 'align', 'variant', 'aspect', 'spacing',
            }.contains(key)) {
              FunnelClient.instance.track(
                'block_size_set',
                props: {'type': type, 'prop': key, 'value': value},
              );
            }
            setSheet(() {
              switch (key) {
                case 'accent':
                  accent = value;
                case 'accent2':
                  accent2 = value;
                case 'tone':
                  tone = value;
                case 'background':
                  background = value;
                case 'variant':
                  variant = value;
                case 'size':
                  size = value;
                case 'font':
                  font = value;
                case 'level':
                  level = value;
                case 'columns':
                  columns = value;
                case 'mobile_columns':
                  mobileColumns = value;
                case 'span':
                  span = value;
                case 'direction':
                  direction = value;
                case 'justify':
                  justify = value;
                case 'align':
                  alignV = value;
                case 'gap':
                  gap = value;
                case 'spacing':
                  spacing = value;
                case 'padding':
                  padding = value;
                case 'aspect':
                  aspect = value;
                case 'width':
                  width = value;
                case 'fit':
                  fit = value;
                case 'radius':
                  radius = value;
                case 'weight':
                  weight = value;
                case 'height':
                  height = value;
                case 'scrim':
                  scrim = value;
                case 'pad_y':
                  padY = value;
                case 'fill':
                  fill = value;
                case 'cover_layout':
                  coverLayout = value;
                case 'cover_size':
                  coverSize = value;
                case 'treatment':
                  treatment = value.isEmpty ? 'plain' : value;
                case 'title_size':
                  titleSize = value;
              }
            });
          }

          // A Heading's big display face: true sets, '' clears – the same
          // clear convention as full_width.
          void applyDisplay(bool on) {
            widget.onStyle?.call({'display': on ? true : ''});
            FunnelClient.instance.track(
              'block_size_set',
              props: {'type': type, 'prop': 'display', 'value': on},
            );
            setSheet(() => display = on);
          }

          // "start" is where an unaligned block already sits, so a block the
          // model wrote "start" on lights the same chip as one with nothing.
          final placed = alignV == 'start' ? '' : alignV;

          // Bool-valued style prop (full_width): true sets, '' clears back
          // to the default — same clear convention as every other prop.
          void applyFullWidth(bool on) {
            widget.onStyle?.call({'full_width': on ? true : ''});
            setSheet(() => fullWidth = on);
          }

          Widget label(String s) => Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 6),
            child: Text(
              s,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
                color: tok.textMuted,
              ),
            ),
          );

          Widget chip(String key, String value, String text, String current, {Color? dot}) {
            final selected = current == value;
            final words = Text(
              // A chip labelled with its own value is a token name ("snug",
              // "accent-soft") – say it in the host's words instead.
              text == value ? styleChipWords(key, value) : text,
              style: TextStyle(
                fontSize: 13,
                color: selected ? tok.accentInk : tok.text,
              ),
            );
            return Padding(
              padding: const EdgeInsets.only(right: 6, bottom: 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => apply(key, value),
                child: Container(
                  padding: EdgeInsets.fromLTRB(dot == null ? 12 : 8, 6, 12, 6),
                  decoration: BoxDecoration(
                    color: selected ? tok.accentSoft : Colors.transparent,
                    border: Border.all(
                      color: selected ? tok.accent : tok.border,
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: dot == null
                      ? words
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: dot,
                                shape: BoxShape.circle,
                                border: Border.all(color: tok.border),
                              ),
                            ),
                            const SizedBox(width: 6),
                            words,
                          ],
                        ),
                ),
              ),
            );
          }

          // THE TYPE SIZE ROWS (a Text, a Heading, a section's title): four
          // steps in words, smallest first. The block's own default is one of
          // the four – lit when the prop is absent, and tapping it clears the
          // prop – so no separate "Default" chip names a size twice.
          Widget typeSteps(String key, List<(String, String)> steps, String dflt, String current) => Wrap(
                children: [
                  for (final (v, words) in steps)
                    v == dflt ? chip(key, '', words, current == dflt ? '' : current) : chip(key, v, words, current),
                ],
              );

          // PHASE-PLAN §4: a switch prop carries true / false / a keyword, so
          // it cannot go through the string-based apply() above. Sends the
          // real value; the server's closed table refuses anything else.
          void applySwitch(String key, dynamic value) {
            widget.onStyle?.call({key: value});
            setSheet(() {
              if (key == 'preset') preset = value;
            });
          }


          // Same pill styling as chip(), for bool-valued props whose writer
          // isn't the string-based apply() (e.g. full_width).
          Widget boolChip(String text, bool sel, VoidCallback onTap) {
            return Padding(
              padding: const EdgeInsets.only(right: 6, bottom: 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: onTap,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: sel ? tok.accentSoft : Colors.transparent,
                    border: Border.all(color: sel ? tok.accent : tok.border),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    text,
                    style: TextStyle(
                      fontSize: 13,
                      color: sel ? tok.accentInk : tok.text,
                    ),
                  ),
                ),
              ),
            );
          }

          Widget swatch(String hex) {
            final selected = accent.toUpperCase() == hex;
            return Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 8),
              child: InkWell(
                onTap: () => apply('accent', hex),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(
                      int.parse(hex.substring(1), radix: 16) | 0xFF000000,
                    ),
                    border: Border.all(
                      color: selected ? tok.textStrong : tok.border,
                      width: selected ? 2.5 : 1,
                    ),
                  ),
                ),
              ),
            );
          }

          // THE BLOCK'S SETTINGS AND WORDS (owner, Oct 10 2026: the host gets
          // every option the platform has, the platform picks the default).
          // Two titled groups, each ONE card (DESIGN-SYSTEM patterns 3–6): a
          // yes/no is a switch row, two or three short answers the switch
          // under their question, more a value row that opens its list, and
          // a follow-up sits right under its answer. Words a guest reads but
          // the host cannot tap here – a button's, a closed sign's, an empty
          // board's – are value rows that open the words.
          void setProp(String key, dynamic value) {
            widget.onStyle?.call({key: value});
            setSheet(() => settings[key] = value);
          }

          dynamic cur(String key, dynamic dflt) {
            final v = settings[key];
            return v == null || v == '' ? dflt : v;
          }

          Widget sectionTitle(String s) => Padding(
                padding: const EdgeInsets.only(top: 22, bottom: 10),
                child: Text(s, style: roleStyle(TextRole.section, tokens: tok)),
              );

          // Two or three short answers: the switch, under its question.
          Widget choice<T>(String question, List<PanelOption<T>> options, T value, ValueChanged<T> onPick) => Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(question, style: roleStyle(TextRole.rowTitle, tokens: tok)),
                    const SizedBox(height: 8),
                    EventPanelChoice<T>(question: question, options: options, value: value, onChanged: onPick, tokens: tok),
                  ],
                ),
              );

          // Four or more: a value row – the question and the answer in force –
          // that opens the list.
          Widget valueRow<T>(String question, List<PanelOption<T>> options, T value, ValueChanged<T> onPick) {
            final chosen = options.where((o) => o.value == value).map((o) => o.label).firstOrNull ?? '';
            return EventPanelRow(
              tokens: tok,
              title: question,
              subtitle: chosen,
              onTap: () => pickPanelOption<T>(
                ctx,
                question: question,
                options: options,
                value: value,
                onPicked: onPick,
                tokens: tok,
              ),
            );
          }

          Widget yesNo(String title, bool value, ValueChanged<bool> onChanged, {String? subtitle}) =>
              EventPanelSwitchRow(title: title, subtitle: subtitle, value: value, onChanged: onChanged, tokens: tok);

          // A word value row: what guests read now, tap to change it, and
          // "Use the default" puts the block's own words back.
          Widget wordsRow(String title, String key, String fallback) {
            final now = '${settings[key] ?? ''}';
            return EventPanelRow(
              tokens: tok,
              title: title,
              subtitle: now.isEmpty ? fallback : now,
              onTap: () async {
                final v = await _promptBlockWords(ctx, tok, title: title, current: now, fallback: fallback);
                if (v != null) setProp(key, v);
              },
            );
          }

          final claimsList = (type == 'SlotBoard' && '${widget.node['who_key'] ?? ''}'.isNotEmpty) ||
              (const {'List', 'Checklist', 'Table', 'SeatingChart'}.contains(type) &&
                  claimSources.contains('${widget.node['data_source'] ?? ''}'.replaceFirst(r'$state.', '')));

          List<Widget> settingsRows() => [
                if (type == 'Rsvp') ...[
                  valueRow<dynamic>(
                    'What it asks about',
                    const [
                      PanelOption(true, 'Food and access'),
                      PanelOption('dietary', 'Food only'),
                      PanelOption('access', 'Access only'),
                      PanelOption(false, 'Nothing'),
                    ],
                    cur('needs', true),
                    (v) => setProp('needs', v),
                  ),
                  yesNo('Ask how they’re getting there', cur('transport', false) == true, (v) => setProp('transport', v)),
                  // Kept while it is on, so a host who set it can turn it off.
                  if (widget.eventDays > 1 || cur('days', false) == true)
                    yesNo('Ask which days', cur('days', false) == true, (v) => setProp('days', v),
                        subtitle: 'Off: one answer for the whole event'),
                  if (cur('days', false) == true) wordsRow('Heading over the days', 'days_label', 'Which days?'),
                  EventPanelRow(
                    tokens: tok,
                    title: 'Your own questions',
                    subtitle: asksList.isEmpty ? 'None' : (asksList.length == 1 ? '1 question' : '${asksList.length} questions'),
                    onTap: () async {
                      final edited = await showAsksEditor(ctx, tok, asksList);
                      if (edited == null) return;
                      widget.onStyle?.call({'asks': edited});
                      setSheet(() => asksList = edited);
                    },
                  ),
                  yesNo('Plus-ones', cur('plus_ones', true) != false, (v) => setProp('plus_ones', v)),
                  yesNo('Show who’s coming by name', cur('show_list', true) != false, (v) => setProp('show_list', v),
                      subtitle: 'Off: counts only'),
                  valueRow<dynamic>(
                    'Teams',
                    const [
                      PanelOption(false, 'Off'),
                      PanelOption(2, 'Pairs', meaning: 'Each answer is a team of two'),
                      PanelOption(3, 'Threes', meaning: 'Each answer is a team of three'),
                      PanelOption(4, 'Fours', meaning: 'Each answer is a team of four'),
                    ],
                    cur('teams', false),
                    (v) => setProp('teams', v),
                  ),
                  // The answers guests can give: Going always.
                  yesNo('Offer “Maybe”', rsvpOptions.contains('maybe'), (v) {
                    final next = ['going', if (v) 'maybe', if (rsvpOptions.contains('no')) 'no'];
                    setSheet(() => rsvpOptions = next);
                    setProp('options', next);
                  }),
                  yesNo('Offer “Can’t”', rsvpOptions.contains('no'), (v) {
                    final next = ['going', if (rsvpOptions.contains('maybe')) 'maybe', if (v) 'no'];
                    setSheet(() => rsvpOptions = next);
                    setProp('options', next);
                  }),
                  choice<String>(
                    'When it’s full',
                    const [
                      PanelOption('waitlist', 'Waiting list', meaning: 'People join a line, and you let them in.'),
                      PanelOption('closed', 'Closed', meaning: 'It says it’s full, and nobody can join a line.'),
                    ],
                    '${cur('when_full', 'waitlist')}',
                    (v) => setProp('when_full', v == 'waitlist' ? '' : v),
                  ),
                ],
                if (type == 'SlotBoard' && '${widget.node['who_key'] ?? ''}'.isNotEmpty) ...[
                  valueRow<dynamic>(
                    'Each person can book',
                    const [
                      PanelOption('', 'Any number'),
                      PanelOption(1, 'One'),
                      PanelOption(2, 'Two'),
                      PanelOption(3, 'Three'),
                    ],
                    cur('per_person', ''),
                    (v) => setProp('per_person', v),
                  ),
                  yesNo('Only people going can book', cur('going_only', false) == true, (v) => setProp('going_only', v),
                      subtitle: 'Someone on the waiting list waits to book'),
                ],
                if (type == 'SlotBoard')
                  choice<String>(
                    'Your view of it',
                    const [
                      PanelOption('', 'Manage it here', meaning: 'You see every booking; guests see the times they can book.'),
                      PanelOption('book', 'Booking only', meaning: 'Everyone sees the booking view. Change the times with Edit list.'),
                    ],
                    '${cur('mode', '')}',
                    (v) => setProp('mode', v),
                  ),
                if (claimsList)
                  choice<bool>(
                    'If someone says they can’t come',
                    const [
                      PanelOption(false, 'Free it up', meaning: 'What they took goes back on the list.'),
                      PanelOption(true, 'Keep it for them', meaning: 'It stays theirs until they or you change it.'),
                    ],
                    cur('keep_on_no', false) == true,
                    (v) => setProp('keep_on_no', v ? true : ''),
                  ),
                if (type == 'QABox') ...[
                  choice<String>(
                    'Who sees who asked',
                    const [
                      PanelOption('hosts', 'Hosts', meaning: 'Only you and your co-hosts. Guests are told before they ask.'),
                      PanelOption('everyone', 'Everyone', meaning: 'Everyone sees who asked. Guests are told before they ask.'),
                      PanelOption('anonymous', 'Nobody', meaning: 'Nobody sees who asked, you included.'),
                    ],
                    '${cur('identity', identity)}',
                    (v) => setProp('identity', v),
                  ),
                ],
                if (type == 'StickerWall') ...[
                  choice<String>(
                    'Who sees who left it',
                    const [
                      PanelOption('everyone', 'Everyone', meaning: 'Guests are told before they leave one.'),
                      PanelOption('hosts', 'Hosts', meaning: 'Only you and your co-hosts. Guests are told before they leave one.'),
                    ],
                    '${cur('identity', identity)}',
                    (v) => setProp('identity', v),
                  ),
                ],
                if (widget.namesBlock) ...[
                  valueRow<String>(
                    'Who sees names',
                    const [
                      PanelOption('guest_list', 'Follow the guest list', meaning: 'Whoever can see who’s coming'),
                      PanelOption('hosts', 'Hosts', meaning: 'Everyone else sees the counts'),
                      PanelOption('everyone', 'Everyone'),
                    ],
                    '${cur('identity', identity)}',
                    (v) => setProp('identity', v),
                  ),
                ],
                if (type == 'Bracket') ...[
                  choice<bool>(
                    'Who’s in the draw',
                    const [
                      PanelOption(true, 'Everyone going', meaning: 'Who’s coming, plus any names you add on the night.'),
                      PanelOption(false, 'Only names added'),
                    ],
                    cur('from_rsvp', false) == true,
                    (v) => setProp('from_rsvp', v),
                  ),
                  valueRow<String>(
                    'Who records the winner',
                    const [
                      PanelOption('players', 'The two playing', meaning: 'Hosts can always record a match'),
                      PanelOption('anyone', 'Anyone', meaning: 'Hosts can always record a match'),
                      PanelOption('hosts', 'Hosts only'),
                    ],
                    '${cur('recorded_by', 'players')}',
                    (v) => setProp('recorded_by', v),
                  ),
                ],
                if (type == 'NextUp') ...[
                  yesNo('Show the place', cur('show_place', true) != false, (v) => setProp('show_place', v)),
                  yesNo('Show the countdown', cur('show_countdown', true) != false, (v) => setProp('show_countdown', v)),
                ],
                if (type == 'Guestbook' || type == 'Reviews')
                  valueRow<dynamic>(
                    'How many it shows',
                    const [
                      PanelOption('', 'All of them'),
                      PanelOption(5, 'The newest 5'),
                      PanelOption(10, 'The newest 10'),
                      PanelOption(20, 'The newest 20'),
                      PanelOption(50, 'The newest 50'),
                    ],
                    cur('limit', ''),
                    (v) => setProp('limit', v),
                  ),
                if (type == 'StatusFlow') ...[
                  choice<String>(
                    'Who moves things along',
                    const [PanelOption('owner', 'Hosts'), PanelOption('members', 'Members'), PanelOption('all', 'Everyone')],
                    '${cur('advance_visible_to', 'owner')}',
                    (v) => setProp('advance_visible_to', v),
                  ),
                  yesNo('Show the counts', cur('show_counts', true) != false, (v) => setProp('show_counts', v)),
                ],
                if (type == 'Table') ...[
                  yesNo('A search box', cur('searchable', false) == true, (v) => setProp('searchable', v)),
                  valueRow<dynamic>(
                    'Rows per page',
                    const [
                      PanelOption('', 'All on one page'),
                      PanelOption(5, '5'),
                      PanelOption(10, '10'),
                      PanelOption(20, '20'),
                      PanelOption(50, '50'),
                    ],
                    cur('paginate', ''),
                    (v) => setProp('paginate', v),
                  ),
                ],
                if ((type == 'List' || type == 'Table') && widget.rowKeys.isNotEmpty) ...[
                  valueRow<String>(
                    'Order',
                    [
                      const PanelOption('', 'As they were added'),
                      for (final k in widget.rowKeys) ...[
                        PanelOption('$k|asc', '${blockFieldWords(k)}, A to Z'),
                        PanelOption('$k|desc', '${blockFieldWords(k)}, Z to A'),
                      ],
                    ],
                    switch (settings['sort']) {
                      {'by': final by, 'order': final order} => '$by|$order',
                      _ => '',
                    },
                    (v) {
                      if (v.isEmpty) return setProp('sort', '');
                      final parts = v.split('|');
                      setProp('sort', {'by': parts[0], 'order': parts[1]});
                    },
                  ),
                  if (type == 'List')
                    valueRow<String>(
                      'Group by',
                      [
                        const PanelOption('', 'No groups'),
                        for (final k in widget.rowKeys) PanelOption(k, blockFieldWords(k)),
                      ],
                      '${cur('group_by', '')}',
                      (v) => setProp('group_by', v),
                    ),
                ],
                if (type == 'Agenda') ...[
                  valueRow<String>(
                    'Color rows by',
                    [
                      const PanelOption('', 'Each row’s own color'),
                      for (final k in {...widget.rowKeys, if (tone.isNotEmpty) tone})
                        PanelOption(k, blockFieldWords(k)),
                    ],
                    '${cur('tone', '')}', (v) => setProp('tone', v),
                  ),
                  if (settings['tone_map'] case final Map colors)
                    for (final row in colors.entries)
                      valueRow<String>(
                        row.key == '_default' ? 'Other rows' : blockFieldWords('${row.key}'),
                        const [PanelOption('accent', 'Event color'), PanelOption('success', 'Green'),
                          PanelOption('warning', 'Amber'), PanelOption('danger', 'Red'),
                          PanelOption('info', 'Blue'), PanelOption('neutral', 'Grey'),
                          PanelOption('muted', 'Soft'), PanelOption('light', 'White')],
                        '${row.value}', (v) => setProp('tone_map', {...colors, row.key: v}),
                      ),
                ],
                if (type == 'Agenda')
                  valueRow<dynamic>(
                    'A day starts at',
                    const [
                      PanelOption('', 'Midnight'),
                      PanelOption(2, '2 AM', meaning: 'A night out past midnight stays one night'),
                      PanelOption(3, '3 AM'),
                      PanelOption(4, '4 AM'),
                      PanelOption(5, '5 AM'),
                      PanelOption(6, '6 AM'),
                    ],
                    cur('day_starts_at', ''),
                    (v) => setProp('day_starts_at', v),
                  ),
                if (type == 'Leaderboard')
                  choice<String>(
                    'Numbers',
                    const [
                      PanelOption('', 'Plain', meaning: 'Points, miles, books – a number as it is.'),
                      PanelOption('currency', 'Money', meaning: 'In the event’s currency.'),
                    ],
                    '${cur('value_format', '')}' == 'currency' ? 'currency' : '',
                    (v) => setProp('value_format', v),
                  ),
                if (type == 'Cart')
                  valueRow<dynamic>(
                    'Running low at',
                    const [
                      PanelOption(1, '1 left'),
                      PanelOption(2, '2 left'),
                      PanelOption('', '3 left'),
                      PanelOption(5, '5 left'),
                      PanelOption(10, '10 left'),
                    ],
                    cur('low_at', ''),
                    (v) => setProp('low_at', v),
                  ),
              ];

          List<Widget> wordsRows() => [
                if (type == 'SlotBoard') ...[
                  wordsRow('Book button', 'book_label', 'Book'),
                  wordsRow('Cancel button', 'release_label', 'Cancel booking'),
                ],
                if (type == 'Waitlist') ...[
                  wordsRow('Join button', 'cta_label', 'Join the waitlist'),
                  wordsRow('Note box', 'note_label', 'None'),
                ],
                if (type == 'Reviews') wordsRow('Review button', 'cta_label', 'Leave a review'),
                if (type == 'Cart') ...[
                  wordsRow('Checkout button', 'submit_label', 'Place order'),
                  wordsRow('Total', 'total_label', 'Total'),
                ],
                if (type == 'PayButton') wordsRow('Button', 'label', 'Pay'),
                if (type == 'OpenSign') ...[
                  wordsRow('Open sign', 'open_label', 'OPEN'),
                  wordsRow('Closed sign', 'closed_label', 'CLOSED'),
                  wordsRow('While it’s closed', 'closed_message', 'Nothing'),
                ],
                if (type == 'Rsvp') wordsRow('Note box', 'note_label', 'Anything else the host should know? (optional)'),
                // What it says while it has nothing – the board's own words,
                // or what this block already says.
                if (type == 'SlotBoard' || widget.node['empty'] is Map || widget.node['empty'] is String)
                  EventPanelRow(
                    tokens: tok,
                    title: 'When it’s empty',
                    subtitle: emptyTitle.isNotEmpty ? emptyTitle : (type == 'SlotBoard' ? 'No open times right now' : 'Nothing yet'),
                    onTap: () async {
                      final v = await _promptBlockWords(ctx, tok,
                          title: 'When it’s empty', current: emptyTitle, fallback: type == 'SlotBoard' ? 'No open times right now' : 'Nothing yet');
                      if (v == null) return;
                      widget.onStyle?.call({'empty': {'title': v}});
                      setSheet(() => emptyTitle = v);
                    },
                  ),
              ];

          final settingRows = settingsRows();
          final wordRows = wordsRows();
          final blockSettings = <Widget>[
            if (settingRows.isNotEmpty) ...[
              sectionTitle('Settings'),
              EventPanelCard(tokens: tok, indent: 0, children: settingRows),
            ],
            if (wordRows.isNotEmpty) ...[
              sectionTitle('Words'),
              EventPanelCard(tokens: tok, indent: 0, children: wordRows),
            ],
          ];

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 16,
                bottom: 16 + MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Style ${blockNameInSentence(blockNameFor(widget.node))}',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: tok.textStrong,
                      ),
                    ),
                    label('ACCENT COLOR'),
                    Wrap(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 8, bottom: 8),
                          child: Tooltip(
                            message: 'Use the event accent',
                            child: InkWell(
                              onTap: () => apply('accent', ''),
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: accent.isEmpty
                                        ? tok.accent
                                        : tok.border,
                                    width: accent.isEmpty ? 2 : 1,
                                  ),
                                ),
                                child: Icon(
                                  Icons.format_color_reset_outlined,
                                  size: 16,
                                  color: tok.textMuted,
                                ),
                              ),
                            ),
                          ),
                        ),
                        for (final hex in brand)
                          Tooltip(message: 'Your brand', child: swatch(hex)),
                        // A thin rule between the host's own colours and the
                        // house swatches, so the two never read as one list.
                        if (brand.isNotEmpty)
                          Container(
                            width: 1,
                            height: 34,
                            margin: const EdgeInsets.only(right: 8, bottom: 8),
                            color: tok.border,
                          ),
                        for (final hex in _swatches)
                          if (!brand.contains(hex)) swatch(hex),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () async {
                          final picked = await showWheelColorPicker(
                            ctx,
                            initial: _parseHexColor(accent) ?? tok.accent,
                          );
                          if (picked != null) {
                            apply('accent', _hexOfColor(picked));
                          }
                        },
                        icon: const Icon(Icons.colorize, size: 16),
                        label: const Text('Any color…'),
                      ),
                    ),
                    label('SECOND ACCENT'),
                    Row(
                      children: [
                        Tooltip(
                          message: 'Derive from the accent',
                          child: InkWell(
                            onTap: () => apply('accent2', ''),
                            borderRadius: BorderRadius.circular(999),
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: accent2.isEmpty
                                      ? tok.accent
                                      : tok.border,
                                  width: accent2.isEmpty ? 2 : 1,
                                ),
                              ),
                              child: Icon(
                                Icons.format_color_reset_outlined,
                                size: 14,
                                color: tok.textMuted,
                              ),
                            ),
                          ),
                        ),
                        if (accent2.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _parseHexColor(accent2),
                              border: Border.all(color: tok.textStrong),
                            ),
                          ),
                        ],
                        TextButton.icon(
                          onPressed: () async {
                            final picked = await showWheelColorPicker(
                              ctx,
                              initial:
                                  _parseHexColor(accent2) ??
                                  _parseHexColor(accent) ??
                                  tok.accent,
                            );
                            if (picked != null) {
                              apply('accent2', _hexOfColor(picked));
                            }
                          },
                          icon: const Icon(Icons.colorize, size: 16),
                          label: const Text('Pick…'),
                        ),
                      ],
                    ),
                    if (type != 'Agenda') ...[
                    label('TONE'),
                    // In the host's words, each with its colour (WALK-LOG
                    // journey 7) – the chips were the token names, and nobody
                    // picking a look knows "danger" is red. "Soft" is muted:
                    // the same grey ink as neutral on a quieter ground, so
                    // its dot is that ground.
                    Wrap(
                      children: [
                        chip('tone', '', 'Default', tone),
                        for (final (t, words) in const [
                          ('accent', 'Event colour'),
                          ('success', 'Green'),
                          ('warning', 'Amber'),
                          ('danger', 'Red'),
                          ('info', 'Blue'),
                          ('neutral', 'Grey'),
                          ('muted', 'Soft'),
                          // For words on a photograph (walk, Journey 35).
                          ('light', 'White'),
                        ])
                          chip('tone', t, words, tone, dot: t == 'muted' ? tok.toneSoft('muted') : tok.toneColor(t)),
                      ],
                    ),
                    ],
                    if (const {
                      'Band',
                      'Container',
                      'Section',
                    }.contains(type)) ...[
                      label('BACKGROUND'),
                      Wrap(
                        children: [
                          chip('background', '', 'Default', background),
                          for (final b in const [
                            'surface',
                            'alt',
                            'inset',
                            'accent',
                            'accent-soft',
                            'none',
                          ])
                            chip('background', b, b, background),
                        ],
                      ),
                    ],
                    // BEHIND THE WORDS (COVER-PLAN §1, owner Sep 28 2026) – on
                    // the opening banner under a cover. It sits on the page
                    // background by default, one picture and its blur; "Banner
                    // colour" paints the Background above under the picture.
                    if (type == 'Band' && widget.node['__masthead'] == true) ...[
                      label('BEHIND THE WORDS'),
                      Wrap(
                        children: [
                          chip('fill', 'page', 'Page background', fill == 'own' ? 'own' : 'page'),
                          chip('fill', 'own', 'Banner colour', fill),
                        ],
                      ),
                      // THE COVER (COVER-PLAN §4, owner Sep 29 2026): where it
                      // goes against the banner's words, and how big it is.
                      // Auto fits every screen. A photo keeps its shape at
                      // every size – a smaller one is narrower, never cut.
                      label('WHERE THE PICTURE GOES'),
                      Wrap(
                        children: [
                          for (final (v, words) in kCoverLayouts) chip('cover_layout', v, words, coverLayout),
                        ],
                      ),
                      if (coverLayout == 'left' || coverLayout == 'right')
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'On a device it goes on top – there is no room beside the words.',
                            style: TextStyle(fontSize: 12, color: tok.textMuted),
                          ),
                        ),
                      if (coverLayout != 'none') ...[
                        label('PICTURE SIZE'),
                        Wrap(
                          children: [
                            for (final (v, words) in kCoverSizes) chip('cover_size', v, words, coverSize),
                          ],
                        ),
                      ],
                    ],
                    if (type == 'Text') ...[
                      label('TEXT SIZE'),
                      typeSteps('size', kTypeSizeSteps, 'md', size),
                    ],
                    if (type == 'Heading') ...[
                      label('HEADING SIZE'),
                      // Level 1 is the BIGGEST, so the steps run 4 → 1.
                      typeSteps(
                        'level',
                        const [('4', 'Small'), ('3', 'Medium'), ('2', 'Large'), ('1', 'Extra large')],
                        '2',
                        level,
                      ),
                    ],
                    if (type == 'Text') ...[
                      label('WEIGHT'),
                      Wrap(
                        children: [
                          chip('weight', '', 'Regular', weight),
                          chip('weight', 'medium', 'Medium', weight),
                          chip('weight', 'semibold', 'Semibold', weight),
                          chip('weight', 'bold', 'Bold', weight),
                        ],
                      ),
                    ],
                    if (type == 'Heading') ...[
                      label('STYLE'),
                      Wrap(
                        children: [
                          boolChip('Standard', !display, () => applyDisplay(false)),
                          boolChip('Display', display, () => applyDisplay(true)),
                        ],
                      ),
                    ],
                    // THE EVENT'S NAME AND THE LINE ABOVE IT (journey 10): every
                    // top band is an EditInline title and an Overline, and
                    // neither had a size here while a Text and a Heading did.
                    if (type == 'EditInline' && variant.isNotEmpty) ...[
                      label('SIZE'),
                      Wrap(
                        children: [
                          for (final (v, words) in kTitleSteps) chip('variant', v, words, titleStepOf(variant)),
                        ],
                      ),
                    ],
                    if (type == 'EditInline' && variant.isEmpty) ...[
                      label('TEXT SIZE'),
                      typeSteps('size', kTypeSizeSteps, 'md', size),
                    ],
                    if (type == 'Overline') ...[
                      label('SIZE'),
                      typeSteps('size', kTypeSizeSteps, 'md', size),
                    ],
                    if (const {'Text', 'Heading', 'Overline', 'EditInline'}.contains(type)) ...[
                      label('ALIGNMENT'),
                      Wrap(
                        children: [
                          chip('align', '', 'Default', alignV),
                          chip('align', 'left', 'Left', alignV),
                          chip('align', 'center', 'Center', alignV),
                          chip('align', 'right', 'Right', alignV),
                        ],
                      ),
                    ],
                    // PER-TEXT FONT. Beside the size controls because that is
                    // where a host looking to change how words LOOK will go,
                    // and shaped like the accent picker above rather than like
                    // the chip rows: the value is open, so it needs somewhere
                    // to look around rather than six boxes.
                    //
                    // ON EVERY BLOCK THAT SHOWS TEXT since LLM-CALLS-PLAN E
                    // (Sep 26 2026): on the three text blocks it is those
                    // words' face; on any other it is the block's headline
                    // face – its title, its big numbers – and the row says so.
                    if (isFontBlock(type)) ...[
                      label(kOwnWordsFontBlocks.contains(type) ? 'FONT' : 'FONT – TITLES AND NUMBERS'),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              font.isEmpty ? "The page's font" : font,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: font.isEmpty
                                  ? TextStyle(color: tok.textMuted, fontSize: 13)
                                  : tok.bodyStyle(
                                      'md',
                                      family: tok.resolveNodeFont(font, display: type != 'Text'),
                                    ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: () async {
                              final picked = await showFontPicker(
                                ctx,
                                tok: tok,
                                current: font,
                                clearLabel: "page's font",
                                // The host's own words, so the preview is the
                                // thing itself rather than a pangram about a
                                // fox. Falls back when the text is a binding.
                                sample: _fontSample(widget.node),
                              );
                              if (picked != null) apply('font', picked);
                            },
                            icon: const Icon(Icons.text_fields, size: 16),
                            label: Text(font.isEmpty ? 'Choose…' : 'Change…'),
                          ),
                        ],
                      ),
                    ],
                    if (type == 'Card') ...[
                      label('CARD STYLE'),
                      Wrap(
                        children: [
                          chip('variant', '', 'Default', variant),
                          for (final v in const [
                            'surface',
                            'elevated',
                            'outlined',
                            'ghost',
                            'inset',
                            'accent',
                            'gradient',
                            'tile',
                            'glass',
                          ])
                            chip('variant', v, v, variant),
                        ],
                      ),
                    ],
                    // ---- LAYOUT STRUCTURE (tranche 2) — closed renderer
                    // vocabulary only; the platform keeps owning pixels. ----
                    if (type == 'Grid') ...[
                      label('COLUMNS'),
                      Wrap(
                        children: [
                          chip('columns', '', 'Default', columns),
                          for (final c in const ['1', '2', '3', '4'])
                            chip('columns', c, c, columns),
                        ],
                      ),
                      label('COLUMNS ON SMALL SCREENS'),
                      Wrap(
                        children: [
                          chip('mobile_columns', '', 'Default', mobileColumns),
                          chip('mobile_columns', '1', '1', mobileColumns),
                          chip('mobile_columns', '2', '2', mobileColumns),
                        ],
                      ),
                    ],
                    if (type == 'Grid' || type == 'Flex') ...[
                      label('GAP'),
                      Wrap(
                        children: [
                          chip('gap', '', 'Default', gap),
                          for (final g in const [
                            'tight',
                            'snug',
                            'normal',
                            'relaxed',
                            'loose',
                          ])
                            chip('gap', g, g, gap),
                        ],
                      ),
                    ],
                    if (type == 'Flex') ...[
                      label('DIRECTION'),
                      Wrap(
                        children: [
                          chip('direction', '', 'Default', direction),
                          chip('direction', 'row', 'row', direction),
                          chip('direction', 'column', 'column', direction),
                        ],
                      ),
                      label('DISTRIBUTION'),
                      Wrap(
                        children: [
                          chip('justify', '', 'Default', justify),
                          for (final j in const [
                            'start',
                            'center',
                            'end',
                            'between',
                            'around',
                            'evenly',
                          ])
                            chip('justify', j, j, justify),
                        ],
                      ),
                      label('ALIGNMENT'),
                      Wrap(
                        children: [
                          chip('align', '', 'Default', alignV),
                          for (final al in const [
                            'start',
                            'center',
                            'end',
                            'stretch',
                          ])
                            chip('align', al, al, alignV),
                        ],
                      ),
                    ],
                    // COMPONENT-CONTRACT-PLAN §4–§5: a platform part's
                    // presets, drawn small in the event's own colours. A look
                    // only – what it does, what it shows the host and every
                    // setting below stay put. First, because it is the most
                    // visible choice here. One section for every part, read
                    // from the one table (part_looks.dart).
                    if (kPartContracts[type] case final contract?) ...[
                      label('LOOK'),
                      Wrap(
                        children: [
                          for (final look in contract.looks)
                            _PresetThumb(
                              tok: tok,
                              part: type,
                              preset: look.id,
                              label: look.label,
                              selected: preset == look.id,
                              onTap: () => applySwitch('preset', look.id),
                            ),
                        ],
                      ),
                    ],
                    ...blockSettings,
                    if (type == 'Section') ...[
                      label('SECTION STYLE'),
                      Wrap(children: [
                        chip('treatment', 'plain', 'Plain', treatment),
                        chip('treatment', 'paper', 'Paper', treatment),
                        chip('treatment', 'accent', 'Event colour', treatment),
                      ]),
                      // Only a section with a title has one to size.
                      if ('${widget.node['title'] ?? ''}'.trim().isNotEmpty) ...[
                        label('TITLE SIZE'),
                        typeSteps('title_size', kTypeSizeSteps, 'md', titleSize),
                      ],
                      label('SPACING'),
                      Wrap(
                        children: [
                          chip('spacing', '', 'Default', spacing),
                          for (final sp in const [
                            'tight',
                            'snug',
                            'normal',
                            'relaxed',
                            'loose',
                          ])
                            chip('spacing', sp, sp, spacing),
                        ],
                      ),
                    ],
                    if (type == 'Card' || type == 'Container') ...[
                      label('PADDING'),
                      Wrap(
                        children: [
                          chip('padding', '', 'Default', padding),
                          for (final p in const [
                            'tight',
                            'snug',
                            'normal',
                            'relaxed',
                            'loose',
                          ])
                            chip('padding', p, p, padding),
                        ],
                      ),
                    ],
                    if (type == 'Image') ...[
                      label('SHAPE'),
                      Wrap(
                        children: [
                          chip('aspect', '', 'Default', aspect),
                          for (final a in const [
                            'square',
                            'wide',
                            'landscape',
                            'portrait',
                            'tall',
                          ])
                            chip('aspect', a, a, aspect),
                        ],
                      ),
                      // A share of the column, so it looks the same on a
                      // device and a laptop. A logo wants Small.
                      label('SIZE'),
                      Wrap(
                        children: [
                          chip('width', '', 'Full width', width),
                          chip('width', 'large', 'Large', width),
                          chip('width', 'medium', 'Medium', width),
                          chip('width', 'small', 'Small', width),
                        ],
                      ),
                      if (width.isNotEmpty) ...[
                        label('PLACEMENT'),
                        Wrap(
                          children: [
                            chip('align', '', 'Left', placed),
                            chip('align', 'center', 'Center', placed),
                            chip('align', 'end', 'Right', placed),
                          ],
                        ),
                      ],
                      // Only a picture with a shape crops; one without shows
                      // whole at its own proportions already.
                      if (aspect.isNotEmpty) ...[
                        label('FIT'),
                        Wrap(
                          children: [
                            chip('fit', '', 'Fill the shape', fit == 'cover' ? '' : fit),
                            chip('fit', 'contain', 'Show all of it', fit),
                          ],
                        ),
                      ],
                      label('CORNERS'),
                      Wrap(
                        children: [
                          chip('radius', '', 'Default', radius),
                          chip('radius', 'none', 'Square', radius),
                          chip('radius', 'small', 'Slight', radius),
                          chip('radius', 'large', 'Round', radius),
                          chip('radius', 'full', 'Fully round', radius),
                        ],
                      ),
                      // UX-AUDIT-4 M6: the picture's `alt`, in the host's
                      // words – what a guest who cannot see it is told.
                      label('DESCRIBE THIS PICTURE'),
                      _DescribePictureField(
                        tokens: tok,
                        alt: widget.node['alt'],
                        onSave: (v) => widget.onStyle?.call({'alt': v}),
                      ),
                    ],
                    if (type == 'Button') ...[
                      label('WIDTH'),
                      Wrap(
                        children: [
                          boolChip('Auto', !fullWidth,
                              () => applyFullWidth(false)),
                          boolChip('Full width', fullWidth,
                              () => applyFullWidth(true)),
                        ],
                      ),
                      if (!fullWidth) ...[
                        label('PLACEMENT'),
                        Wrap(
                          children: [
                            chip('align', '', 'Left', placed),
                            chip('align', 'center', 'Center', placed),
                            chip('align', 'end', 'Right', placed),
                          ],
                        ),
                      ],
                      label('SIZE'),
                      Wrap(
                        children: [
                          chip('size', '', 'Default', size == 'md' ? '' : size),
                          chip('size', 'sm', 'Small', size),
                          chip('size', 'lg', 'Large', size),
                          chip('size', 'xl', 'Extra large', size),
                        ],
                      ),
                      label('BUTTON STYLE'),
                      Wrap(
                        children: [
                          chip('variant', '', 'Default', variant),
                          for (final v in const [
                            'primary',
                            'secondary',
                            'subtle',
                            'ghost',
                            'outlined',
                            'gradient',
                            'dashed',
                            'danger',
                          ])
                            chip('variant', v, v, variant),
                        ],
                      ),
                    ],
                    if (type == 'Icon' || type == 'Avatar') ...[
                      label('SIZE'),
                      Wrap(
                        children: [
                          chip('size', '', 'Default', size == 'md' ? '' : size),
                          chip('size', 'sm', 'Small', size),
                          chip('size', 'lg', 'Large', size),
                          chip('size', 'xl', 'Extra large', size),
                        ],
                      ),
                    ],
                    if (type == 'Divider') ...[
                      label('SPACING'),
                      Wrap(
                        children: [
                          chip('spacing', '', 'Default', spacing),
                          for (final sp in const ['tight', 'snug', 'normal', 'relaxed', 'loose'])
                            chip('spacing', sp, sp, spacing),
                        ],
                      ),
                    ],
                    // A banner's height is the room inside it.
                    if (type == 'Band') ...[
                      label('SPACE INSIDE'),
                      Wrap(
                        children: [
                          chip('pad_y', '', 'Default', padY),
                          for (final sp in const ['tight', 'snug', 'normal', 'relaxed', 'loose'])
                            chip('pad_y', sp, sp, padY),
                        ],
                      ),
                    ],
                    if (type == 'HeroCard') ...[
                      label('HEIGHT'),
                      Wrap(
                        children: [
                          chip('height', '160', 'Short', height),
                          chip('height', '', 'Medium', height == '200' ? '' : height),
                          chip('height', '280', 'Tall', height),
                          chip('height', '360', 'Extra tall', height),
                        ],
                      ),
                      label('DARKEN THE PICTURE'),
                      Wrap(
                        children: [
                          chip('scrim', '0.3', 'A little', scrim),
                          chip('scrim', '', 'Medium', scrim == '0.55' ? '' : scrim),
                          chip('scrim', '0.75', 'A lot', scrim),
                        ],
                      ),
                    ],
                    if (type == 'Map') ...[
                      label('HEIGHT'),
                      Wrap(
                        children: [
                          chip('height', '180', 'Short', height),
                          chip('height', '', 'Medium', height == '280' ? '' : height),
                          chip('height', '400', 'Tall', height),
                        ],
                      ),
                    ],
                    // WIDTH IN GRID: the renderer already honors a per-child
                    // "span" — this just surfaces it. Values beyond the
                    // grid's column count clamp harmlessly.
                    if (widget.inGrid) ...[
                      label('WIDTH IN GRID'),
                      Wrap(
                        children: [
                          chip('span', '', 'Normal', span),
                          chip('span', '2', '2 wide', span),
                          chip('span', '3', '3 wide', span),
                          chip('span', '4', '4 wide', span),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// The page this block could go to – "after" (Memories) from Plans,
  /// "before" (Plans) from Memories – or null when it isn't offered: not one
  /// of a page's own blocks (a block inside a section goes with its
  /// section), or a block that stays on Plans.
  String? get _otherPage {
    if (widget.onToPage == null) return null;
    var p = widget.jsonPath ?? const <Object>[];
    if (p.length > 2 && p[0] == 'audiences') p = p.sublist(2);
    if (p.length != 4 || p[0] != 'screens' || p[2] != 'children') return null;
    if (p[1] == 'after') return 'before';
    return blockStaysOnPlans(widget.node) ? null : 'after';
  }

  static const _selKey = kNodeSelectionKey;

  // TAP-SELECT-EVERYTHING (compact edit mode): components whose PRIMARY
  // gesture is functional — buttons fire actions, inputs open keyboards.
  // While the owner is EDITING on touch, that native gesture is absorbed so
  // a tap selects the block like any other (before this, a Button block
  // could never be selected on a phone — its own InkWell always won the
  // arena). Function comes back the moment edit mode closes (or in
  // Preview). Constant per node type, so the wrap never flips mid-session.
  static const _absorbTypes = {
    'Button',
    'Link',
    'Tile',
    'PayButton',
    'Menu',
    'TextInput',
    'SearchInput',
    'NumberInput',
    'TextArea',
    'Select',
    'MultiSelect',
    'RadioGroup',
    'SegmentedControl',
    'Toggle',
    'Checkbox',
    'Slider',
    'Stepper',
    'Rating',
    'DatePicker',
    'DateRangePicker',
    'TagInput',
    'RangeSlider',
    'FileInput',
    'MapPicker',
    'SlotPicker',
    'VoiceRecorder',
    'BarcodeScanner',
    'SignaturePad',
    'PlaceInput',
  };

  String get _selId => '${widget.node['nid'] ?? widget.path}';

  bool get _selected => widget.ephemeral.get<String>(_selKey, '') == _selId;

  // The selected block's RENDER PATH, kept alongside the id in _selKey.
  //
  // _selId is nid-OR-path, so it cannot be used to ask "is the selection
  // inside me?" — a nid says nothing about ancestry. Paths are hierarchical
  // strings (the same property _deepestHover leans on), so a second slot
  // holding the path lets an ancestor answer that question. Without it, an
  // ancestor's selection tap kept stealing every tap aimed at a selected
  // DESCENDANT: tapping a Text inside a Card selected the Text, and the next
  // tap — meant for the inline editor — hit the Card's still-mounted detector
  // and selected the Card instead. Plain top-level text worked, anything
  // nested did not.
  static const _selPathKey = 'nodeops#selpath';

  bool get _descendantSelected {
    final p = widget.ephemeral.get<String>(_selPathKey, '');
    return p.isNotEmpty && p != widget.path && p.startsWith(widget.path);
  }

  void _toggleSelected() {
    final clearing = _selected;
    widget.ephemeral.set(_selKey, clearing ? '' : _selId);
    widget.ephemeral.set(_selPathKey, clearing ? '' : widget.path);
  }

  // DEEPEST-ONLY HOVER (desktop): with nested blocks (Band › Section › Grid
  // › Card), every level painting its own pill drowned the canvas. One
  // shared ephemeral slot holds the DEEPEST hovered block's render path;
  // only that block paints its pill + outline. Ancestors reclaim it via
  // their continuous onHover the moment the pointer leaves the child (their
  // onEnter never re-fires — the pointer never left their region).
  // Render paths are hierarchical strings, so "deeper" is just "longer".
  static const _hoverKey = 'nodeops#hover';

  String get _hoverPath => widget.ephemeral.get<String>(_hoverKey, '');

  bool get _deepestHover => _hoverPath == widget.path;

  void _claimHover() {
    _cancelHoverRelease();
    // The pointer reached a block outside the lifted one: the lift is over.
    final lift = _liftId;
    if (lift.isNotEmpty && lift != _selId && !widget.ancestors.any((a) => a.value == lift)) {
      widget.ephemeral.set(_liftKey, '');
    }
    final cur = _hoverPath;
    if (cur != widget.path && widget.path.length > cur.length) {
      widget.ephemeral.set(_hoverKey, widget.path);
    }
  }

  void _releaseHover() {
    if (_hoverPath == widget.path) widget.ephemeral.set(_hoverKey, '');
    if (_lifted) widget.ephemeral.set(_liftKey, '');
  }

  // THE CONTAINER, FROM A MOUSE (Journey 17: a Coloured section could not be
  // coloured on a laptop – its words cover every pixel of it, so the deepest
  // hover was always the words). The hover pill names the block's parent
  // ("↖ Coloured section"); a click LIFTS the pill to that parent and holds
  // it there while the pointer stays inside it, whatever its children claim.
  // The touch breadcrumb ([_buildCompact]) does the same through selection.
  // One slot, holding the lifted block's selection id; cleared when the
  // pointer leaves the lifted block (and its pill).
  static const _liftKey = 'nodeops#lift';

  String get _liftId => widget.ephemeral.get<String>(_liftKey, '');

  bool get _lifted => _liftId.isNotEmpty && _liftId == _selId;

  void _liftTo(MapEntry<String, String> ancestor) {
    widget.ephemeral.set(_liftKey, ancestor.value);
    FunnelClient.instance.track('block_parent_picked', props: {'door': 'hover', 'type': ancestor.key});
  }

  // ==================================================================
  // FLOATING OPS PILL (chrome/content separation)
  //
  // The pill used to render INSIDE the block's bounds (Positioned top-right),
  // which covered short blocks entirely — a one-line EditInline/TextInput
  // became uneditable because the pill sat on top of the very text the owner
  // was trying to click. Now the pill lives in the app OVERLAY, anchored just
  // ABOVE the block's top-right corner (outside its bounds; flipped below
  // when the block is at the viewport top), so edit chrome NEVER overlaps
  // the content it edits — on every block type, regardless of height.
  //
  // Hover lifecycle: the pill sits outside the block's MouseRegion, so
  // leaving the block toward the pill would have dismissed it instantly.
  // Release is therefore DEBOUNCED (_hoverGrace) and held while the pointer
  // is over the pill itself (_pillHovered). Ancestors reclaim exactly as
  // before, just one grace period later.
  // ==================================================================
  static const _hoverGrace = Duration(milliseconds: 200);
  // ONE CONTROLLER PER LAYOUT (walk, Oct 1 2026). The touch dock and the
  // hover pill are two OverlayPortals in two places in the tree; sharing one
  // controller, a resize that crossed from one layout to the other mounted
  // the new portal (which linked the controller) and THEN disposed the old
  // one, whose dispose clears the controller's link unconditionally – the
  // same mechanism journey 7 met inside one layout. The next reparent hit
  // Flutter's `_attachTarget == this` assertion and the page went red.
  final OverlayPortalController _pillPortal = OverlayPortalController();
  final OverlayPortalController _dockPortal = OverlayPortalController();
  Timer? _hoverReleaseTimer;
  bool _pillHovered = false;
  bool _menuOpen = false;

  void _cancelHoverRelease() {
    _hoverReleaseTimer?.cancel();
    _hoverReleaseTimer = null;
  }

  // Held for the duration of a grip drag. The pill lives in an OverlayPortal
  // whose mount is tied to the hover claim, and a drag started FROM the pill
  // immediately takes the pointer away from it — so without this the portal
  // unmounts a fifth of a second in, disposes the Draggable, and the drag
  // dies the moment it starts. Cleared on drag end, which then releases
  // normally.
  bool _dragHold = false;

  void _scheduleHoverRelease() {
    _cancelHoverRelease();
    _hoverReleaseTimer = Timer(_hoverGrace, () {
      if (mounted && !_pillHovered && !_dragHold && !_menuOpen) _releaseHover();
    });
  }

  // Show/hide the overlay pill to match [visible]. Deferred to post-frame:
  // OverlayPortalController must not mutate the overlay during build.
  void _syncPillPortal(bool visible, {required bool big}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final mine = big ? _dockPortal : _pillPortal;
      final other = big ? _pillPortal : _dockPortal;
      if (other.isShowing) other.hide();
      if (visible && !mine.isShowing) {
        mine.show();
      } else if (!visible && mine.isShowing) {
        mine.hide();
      }
    });
  }

  static const _textTypes = {'Text', 'Heading', 'Overline', 'EditInline'};
  bool get _canAlign => widget.onStyle != null && _textTypes.contains(widget.node['type']);

  void _selectParent(MapEntry<String, String> parent) {
    if (widget.compact) {
      widget.ephemeral.set(_selKey, parent.value);
      widget.ephemeral.set(_selPathKey, '');
    } else {
      _liftTo(parent);
    }
  }

  Widget _buildFloatingPill(BuildContext overlay, OverlayChildLayoutInfo info) {
    final media = MediaQuery.of(overlay);
    final block = MatrixUtils.transformRect(info.childPaintTransform, Offset.zero & info.childSize);
    final safe = _toolbarBounds(info.overlaySize, media, EditScope.bottomInsetOf(context));
    if (safe.width < 36 || safe.height < 34 || !block.overlaps(safe)) return const SizedBox.shrink();
    return CustomSingleChildLayout(
      delegate: _BlockToolbarPosition(block, safe),
      child: MouseRegion(
        onEnter: (_) {
          _pillHovered = true;
          _cancelHoverRelease();
        },
        onExit: (_) {
          _pillHovered = false;
          _scheduleHoverRelease();
        },
        child: _toolbar(TokenScope.of(context), safe.width, touch: false),
      ),
    );
  }

  // The same screen bounds protect a hovering pill and the one-row touch dock,
  // including display cutouts, the host's edit bar and the software keyboard.
  Rect _toolbarBounds(Size size, MediaQueryData media, double editorInset) => Rect.fromLTRB(
    media.padding.left + 8,
    media.padding.top + 4,
    size.width - media.padding.right - 8,
    size.height - math.max(media.viewInsets.bottom, media.padding.bottom) - editorInset - 6,
  );

  Widget _buildDockedBar(BuildContext overlay) {
    final media = MediaQuery.of(overlay);
    final safe = _toolbarBounds(media.size, media, EditScope.bottomInsetOf(context));
    if (safe.width < 50 || safe.height < 48) return const SizedBox.shrink();
    return Positioned(
      left: safe.left,
      right: media.size.width - safe.right,
      bottom: media.size.height - safe.bottom,
      child: Center(child: _toolbar(TokenScope.of(context), safe.width, touch: true)),
    );
  }

  Widget _toolbar(DesignTokens tok, double available, {required bool touch}) {
    final cell = touch ? 44.0 : 30.0;
    final width = math.min(available, touch ? 372.0 : 410.0);
    // Reserve space for the name and More. The touch dock also has Done.
    final slots = ((width - 66) / cell).floor() - (touch ? 2 : 1);
    final buttons = <Widget>[];
    final menu = <PopupMenuEntry<VoidCallback>>[];
    void menuItem(String label, VoidCallback? run) {
      menu.add(
        PopupMenuItem<VoidCallback>(
          value: run,
          enabled: run != null,
          height: 42,
          child: Text(label, style: tok.bodyStyle('sm', color: run != null ? tok.text : tok.textFaint)),
        ),
      );
    }

    void action(
      String label,
      IconData icon,
      VoidCallback? run, {
      bool direct = false,
      bool? selected,
      Color? color,
    }) {
      if (!direct) {
        menuItem(label, run);
        return;
      }
      buttons.add(
        Semantics(
          selected: selected,
          child: IconButton(
            tooltip: label,
            onPressed: run,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(width: cell, height: cell),
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size.square(cell),
              backgroundColor: selected == true ? tok.accentSoft : null,
              foregroundColor: color ?? (selected == true ? tok.accentInk : tok.textMuted),
            ),
            icon: Icon(icon, size: touch ? 20 : 16),
          ),
        ),
      );
    }

    final parent = widget.ancestors.lastOrNull;
    for (final ancestor in widget.ancestors.reversed) {
      menuItem('Select ${blockNameInSentence(blockDisplayName(ancestor.key))}', () => _selectParent(ancestor));
    }
    if (_repeatTemplateTypes.contains(widget.node['type']) && widget.node['template'] is Map &&
        widget.ephemeral.get<String>(_editingRowKey, '') != _selId) {
      menuItem('Edit row layout', () {
        widget.ephemeral.setQuiet(_selKey, '');
        widget.ephemeral.setQuiet(_selPathKey, '');
        widget.ephemeral.set(_editingRowKey, _selId);
      });
    }
    final surrounding = _EditInspection.of(context);
    final bothPanesVisible =
        widget.node['type'] == 'SplitView' && MediaQuery.sizeOf(context).width >= kWideBreakpoint;
    final ownOptions = bothPanesVisible ? const <String, String>{} : _inspectionLabels(widget.node);
    final inspect = ownOptions.isEmpty ? surrounding?.labels : ownOptions;
    final inspectId = ownOptions.isEmpty ? surrounding?.id : _selId;
    if (inspect != null && inspect.isNotEmpty && inspectId != null) {
      final current = widget.ephemeral.get<Map>(_inspectionKey, const {});
      void view(String? choice) {
        final changes = Map.of(current);
        if (choice == null) {
          changes.remove(inspectId);
        } else {
          changes[inspectId] = choice;
        }
        if (widget.compact) {
          widget.ephemeral.setQuiet(_selKey, inspectId);
          widget.ephemeral.setQuiet(_selPathKey, '');
        }
        widget.ephemeral.set(_inspectionKey, changes);
      }

      if (current.containsKey(inspectId)) menuItem('Show current result', () => view(null));
      for (final outcome in inspect.entries) {
        menuItem('View ${outcome.value}', current[inspectId] == outcome.key ? null : () => view(outcome.key));
      }
    }
    final payload = _dragPayload;
    if (!touch && payload != null && slots > 0) {
      buttons.add(
        Draggable<BlockDragPayload>(
          data: payload,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: _ghost(tok),
          onDragStarted: () {
            _dragHold = true;
            _cancelHoverRelease();
          },
          onDragEnd: (_) {
            _dragHold = false;
            _scheduleHoverRelease();
          },
          child: MouseRegion(
            cursor: SystemMouseCursors.grab,
            child: Tooltip(
              message: 'Drag to move',
              child: SizedBox.square(
                dimension: cell,
                child: Icon(Icons.drag_indicator_rounded, size: 16, color: tok.textMuted),
              ),
            ),
          ),
        ),
      );
    }
    if (_canAlign) {
      final direct = slots - buttons.length >= 3;
      for (final (value, label, icon) in const [
        ('left', 'Align left', Icons.format_align_left),
        ('center', 'Align center', Icons.format_align_center),
        ('right', 'Align right', Icons.format_align_right),
      ]) {
        action(
          label,
          icon,
          () => widget.onStyle!({'align': value}),
          direct: direct,
          selected: widget.node['align'] == value,
        );
      }
    }
    if (widget.onStyle != null) {
      action(
        'Style ${blockNameInSentence(_name)}',
        Icons.palette_outlined,
        () => _openStyleSheet(context),
        direct: buttons.length < slots,
      );
    }
    action(
      'Add below',
      Icons.add_rounded,
      () => widget.onOp('add_after'),
      direct: !_canAlign && buttons.length < slots,
    );
    action(
      widget.horizontal ? 'Move left' : 'Move up',
      widget.horizontal ? Icons.arrow_back_rounded : Icons.arrow_upward_rounded,
      widget.canMoveUp ? () => _move('move_up') : null,
      direct: !_canAlign && buttons.length < slots,
    );
    action(
      widget.horizontal ? 'Move right' : 'Move down',
      widget.horizontal ? Icons.arrow_forward_rounded : Icons.arrow_downward_rounded,
      widget.canMoveDown ? () => _move('move_down') : null,
      direct: !_canAlign && buttons.length < slots,
    );
    if (widget.onStyle != null) {
      final hidden = widget.node['hidden'] == true;
      menuItem(
        '${hidden ? 'Show' : 'Hide'} ${blockNameInSentence(_name)}',
        () => widget.onStyle!({'hidden': hidden ? '' : true}),
      );
    }
    menuItem('Ask Mimi to change ${_name.toLowerCase()}', () => widget.onOp('ai_edit'));
    if (_otherPage case final other?) {
      final page = other == 'after' ? 'Memories' : 'Plans';
      menuItem('Move to $page', () => widget.onToPage!(other, false));
      menuItem('Copy to $page', () => widget.onToPage!(other, true));
    }
    if (widget.node['type'] == 'Section' && '${widget.node['nid'] ?? ''}'.isNotEmpty) {
      menuItem('Save section', () => widget.onOp('save_section'));
    }
    menuItem('Remove ${blockNameInSentence(_name)}', _remove);
    final directDone = touch && width >= 2 * cell + 20;
    if (touch && !directDone) menuItem('Done', _toggleSelected);
    final media = MediaQuery.of(context);
    void closeMenu() {
      _menuOpen = false;
      if (!touch) _scheduleHoverRelease();
    }

    buttons.add(
      SizedBox.square(
        dimension: cell,
        child: PopupMenuButton<VoidCallback>(
          tooltip: 'More actions',
          icon: Icon(Icons.more_horiz, size: touch ? 22 : 18, color: tok.textMuted),
          padding: EdgeInsets.zero,
          color: tok.surface,
          constraints: BoxConstraints(
            maxWidth: math.min(240.0, width),
            maxHeight: math.min(
              252.0,
              (media.size.height - media.viewInsets.bottom - media.padding.vertical) * 0.45,
            ),
          ),
          itemBuilder: (_) => menu,
          onOpened: () {
            _menuOpen = true;
            _cancelHoverRelease();
          },
          onCanceled: closeMenu,
          onSelected: (run) {
            closeMenu();
            if (mounted) run();
          },
        ),
      ),
    );
    if (directDone) {
      action('Done', Icons.close_rounded, _toggleSelected, direct: true);
    }

    final name = ConstrainedBox(
      constraints: BoxConstraints(maxHeight: cell),
      child: Text(
        _name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tok.bodyStyle('sm', weight: 'semibold', color: tok.text),
      ),
    );
    final showParent = parent != null && media.textScaler.scale(12) <= 16;
    return Material(
      key: const ValueKey('block-toolbar'),
      color: tok.surface,
      elevation: touch ? 5 : 2,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 88),
                    child: showParent
                        ? Tooltip(
                            message: 'Select ${blockNameInSentence(blockDisplayName(parent.key))}',
                            child: InkWell(
                              key: const ValueKey('pill-parent'),
                              onTap: () => _selectParent(parent),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    blockDisplayName(parent.key),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tok.bodyStyle('xs', color: tok.textMuted),
                                  ),
                                  name,
                                ],
                              ),
                            ),
                          )
                        : name,
                  ),
                ),
              ),
              ...buttons,
            ],
          ),
        ),
      ),
    );
  }

  // TOUCH MODE: tap a block to select it (outline + one large-target
  // toolbar); Done dismisses it and a tap on another block moves
  // the single selection. Interactive elements inside NON-functional blocks
  // still win the gesture arena (tap-to-edit text, image upload fills stay
  // one tap away); blocks whose whole point is a gesture (_absorbTypes) get
  // their native gesture absorbed so a tap selects them too.
  Widget _buildCompact(BuildContext context, DesignTokens tok) {
    final selected = _selected;
    final absorb = _absorbTypes.contains('${widget.node['type'] ?? ''}');
    // Same chrome/content separation as the desktop hover pill: the selected
    // toolbar floats in the overlay ABOVE the block instead of covering its
    // top edge — on a one-line block the old in-bounds toolbar sat on the
    // very text the second tap was supposed to edit.
    _syncPillPortal(selected, big: true);
    // SELECTION TAP IS MOUNTED ONLY WHILE UNSELECTED.
    //
    // It used to wrap the block permanently, which made the block's own
    // content unreachable on touch: an editable Text sits under this
    // detector, and with two tap recognizers in one arena the block-selection
    // one kept taking the tap, so tap-to-edit worked on desktop (where the
    // compact path — and therefore this wrapper — does not exist at all) and
    // silently did nothing on a phone. Tapping the word just re-toggled the
    // block.
    //
    // Gating on `selected` gives each tap one unambiguous owner: the FIRST
    // tap selects the block (this detector), and every tap after that belongs
    // to the content, so inline editors, image fills and row controls behave
    // exactly as they do on desktop. Deselection moves to the ✕ already in
    // the docked toolbar (big mode appends one) or to selecting another
    // block — both more discoverable than tap-the-same-thing-again.
    //
    // _absorbTypes still absorbs INSIDE the stack, so a selected Button stays
    // inert rather than firing its action on the second tap.
    final body = Stack(
        clipBehavior: Clip.none,
        // EDIT MODE DRAWS THE PAGE GUESTS SEE (walk, Journeys 11 and 13): a
        // loose Stack gave every block on a device its own narrowest width,
        // so a centred date line or countdown shrank to the left edge while
        // guests – and the wide editor – saw it centred. The block keeps the
        // width its parent gives it.
        fit: StackFit.passthrough,
        children: [
          // Always-mounted decoration (transparent at rest) — same remount
          // hazard as the desktop hover outline: a null↔value flip changes
          // the Container's internal tree shape and remounts the whole block
          // on every select/deselect. Repaint, never remount.
          OverlayPortal(
              controller: _dockPortal,
              overlayChildBuilder: _buildDockedBar,
              child: Container(
                foregroundDecoration: BoxDecoration(
                  border: Border.all(
                    // The accent as it reads on the page (accentInk) – the raw
                    // accent vanished on a dark page (journey 10) – and a
                    // hairline on every top-level block at rest, so a host
                    // sees where one block ends before tapping.
                    color: selected
                        ? tok.accentInk.withOpacity(0.9)
                        : (widget.ancestors.isEmpty ? tok.accentInk.withOpacity(0.18) : Colors.transparent),
                    width: selected ? 2 : 1,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: _longPressDraggable(
                  tok,
                  (absorb || (_canAlign && !selected)) ? AbsorbPointer(child: widget.child) : widget.child,
                ),
              ),
          ),
        ],
      );

    // Stand down for a selected DESCENDANT too, not just for ourselves — see
    // _descendantSelected. An ancestor that keeps its detector mounted is
    // indistinguishable, from the finger's point of view, from the block
    // itself keeping one.
    //
    // MOUNTED ALWAYS, ARMED ONLY WHILE UNSELECTED (WALK-LOG journey 7). The
    // detector used to be added and removed around `body`, which changed the
    // tree's shape and remounted the OverlayPortal inside it – and Flutter's
    // `_OverlayPortalState.dispose` clears the controller's link
    // unconditionally, AFTER the new portal has linked itself. From then on
    // `_pillPortal` said "showing" and built nothing: "↖ Section" outlined
    // the section and no toolbar came, so a section (and every per-tab move
    // arrow) was out of reach on a device. With `onTap: null` a
    // GestureDetector registers no recognizer at all, so nothing competes
    // with the content's own taps – the reason it came off in the first place.
    final armed = !(selected || _descendantSelected);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: armed ? _toggleSelected : null,
      child: body,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tok = TokenScope.of(context);
    if (widget.compact) return _buildCompact(context, tok);

    // DEEPEST-ONLY chrome: outline + pill paint solely on the innermost
    // hovered block (see _claimHover). Rest state is a clean canvas — the
    // old always-visible 45% pills stacked up on nested layouts and drowned
    // the content. onHover (not just onEnter) keeps ancestors able to
    // reclaim when the pointer slides off a child without leaving them.
    // A lifted parent holds the pill and the outline while the pointer is
    // inside it; its children step back.
    final deepest = _liftId.isNotEmpty ? _lifted : _deepestHover;
    // The toolbar follows the block in the overlay and stays inside the viewport. Release is debounced so the pointer can cross
    // the gap from block to pill without dismissing it.
    _syncPillPortal(deepest, big: false);
    return MouseRegion(
      onEnter: (_) => _claimHover(),
      onHover: (_) => _claimHover(),
      onExit: (_) => _scheduleHoverRelease(),
      child: OverlayPortal.overlayChildLayoutBuilder(
          controller: _pillPortal,
          overlayChildBuilder: _buildFloatingPill,
          // Hover outline: shows the block's bounds without shifting layout.
          // ALWAYS-MOUNTED decoration with a transparent border at rest:
          // toggling foregroundDecoration between null and a value changes
          // the Container's internal tree SHAPE, which remounts the whole
          // block subtree on every hover flip — large blocks visibly flash
          // (the hero blanks for a beat) and leaf state inside dies. Keeping
          // the DecoratedBox layer permanent makes a hover a repaint, never
          // a remount. foregroundDecoration never affects layout.
          child: Container(
            foregroundDecoration: BoxDecoration(
              border: Border.all(
                // Readable accent, stronger than it was (journey 10: 45% of a
                // wine accent on a dark page was no outline at all), and a
                // hairline on every top-level block at rest – see the touch
                // outline.
                color: deepest
                    ? tok.accentInk.withOpacity(0.8)
                    : (widget.ancestors.isEmpty ? tok.accentInk.withOpacity(0.18) : Colors.transparent),
                width: deepest ? 2 : 1,
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            // No wrap on pointer viewports: the grip in the ops pill is the
            // drag source there (see _toolbar), leaving the block body free
            // for clicks and text selection.
            child: widget.child,
          ),
      ),
    );
  }

  /// Make this block draggable.
  ///
  /// Two gestures, because the two viewports have genuinely different
  /// constraints and one compromise would have served neither:
  ///
  ///   • TOUCH — long-press to lift. There is no hover, so a grab handle
  ///     would have to be permanently painted on every block, and a plain
  ///     drag is already spoken for by scrolling. Long-press is the one
  ///     gesture that is free, and it wins the arena over the scroll it
  ///     would otherwise fight.
  ///   • POINTER — the explicit grip in the ops pill (see `_toolbar`). A
  ///     long-press with a mouse is a strange thing to ask for, and the pill
  ///     is already on screen at the moment the owner wants to move
  ///     something. The block body stays free for text selection and clicks.
  ///
  /// Both use `pointerDragAnchorStrategy` so `DragTargetDetails.offset` is
  /// the pointer rather than the ghost's top-left corner — see `DragCanvas`
  /// for why that matters.
  Widget _longPressDraggable(DesignTokens tok, Widget child) {
    final payload = _dragPayload;
    if (payload == null) return child;
    return LongPressDraggable<BlockDragPayload>(
      data: payload,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _ghost(tok),
      // The vacated space stays visible but faded: collapsing it would
      // reflow the whole page under the pointer mid-drag, so every drop line
      // the owner was aiming at would move as they reached for it.
      childWhenDragging: Opacity(opacity: 0.25, child: child),
      onDragStarted: () => HapticFeedback.selectionClick(),
      child: child,
    );
  }

  /// MOVE: swap with the neighbour in the tree. Each page is its own screen
  /// (COMPONENT-CONTRACT-PLAN §1), so the tree's order IS the page's order –
  /// there is no per-page position to write any more.
  void _move(String op) => widget.onOp(op);

  BlockDragPayload? get _dragPayload {
    final path = widget.jsonPath;
    final nid = '${widget.node['nid'] ?? ''}';
    if (path == null || path.isEmpty || nid.isEmpty) return null;
    return BlockDragPayload(
      jsonPath: path,
      nid: nid,
      type: '${widget.node['type'] ?? ''}',
    );
  }

  Widget _ghost(DesignTokens tok) => DragGhost(
    label: widget.typeLabel.isEmpty ? 'Block' : _name,
    icon: Icons.drag_indicator_rounded,
    tokens: tok,
  );
}

/// Keeps the floating row inside the visible overlay as its block scrolls or resizes.
class _BlockToolbarPosition extends SingleChildLayoutDelegate {
  const _BlockToolbarPosition(this.block, this.safe);
  final Rect block, safe;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(safe.size);

  @override
  Offset getPositionForChild(Size size, Size child) {
    final above = block.top - child.height - 4;
    final y = above >= safe.top + kToolbarHeight ? above : math.max(block.top + 4, safe.top + kToolbarHeight);
    return Offset(
      (block.right - child.width).clamp(safe.left, safe.right - child.width).toDouble(),
      y.clamp(safe.top, safe.bottom - child.height).toDouble(),
    );
  }

  @override
  bool shouldRelayout(_BlockToolbarPosition old) => old.block != block || old.safe != safe;
}

/// UX-AUDIT-4 M6 — "DESCRIBE THIS PICTURE": an Image's `alt`, which is what a
/// screen reader says for it, in the host's own words.
///
/// It saves when the host is done (the keyboard's Done, or leaving the box)
/// through the same set_style writer every chip in the sheet uses; the server
/// trims and caps it (`Draft` `alt` → {:text, 150}). Empty is not "no
/// description": the renderer derives one (the image search's words, the list
/// row's title, the section's own words – `_pictureWords`), and this box is the
/// host overruling it. A description the page reads from its own data
/// (`"$item.caption"`) is not shown as a binding: the box starts empty, and
/// leaving it empty keeps what the page already says.
class _DescribePictureField extends StatefulWidget {
  const _DescribePictureField({
    required this.tokens,
    required this.alt,
    required this.onSave,
  });

  final DesignTokens tokens;
  final dynamic alt;
  final ValueChanged<String> onSave;

  @override
  State<_DescribePictureField> createState() => _DescribePictureFieldState();
}

class _DescribePictureFieldState extends State<_DescribePictureField> {
  late final bool _bound =
      widget.alt is String && (widget.alt as String).contains(r'$');
  late final TextEditingController _text = TextEditingController(
    text: _bound ? '' : '${widget.alt ?? ''}',
  );
  final FocusNode _focus = FocusNode();
  late String _saved = _text.text.trim();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    if (!_focus.hasFocus) _save();
  }

  void _save() {
    final v = _text.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (v == _saved) return;
    if (v.isEmpty && _bound) return;
    _saved = v;
    // Deferred: closing the sheet takes the focus away while the tree is
    // being torn down, and the write repaints the page behind it.
    final save = widget.onSave;
    Future.microtask(() => save(v));
  }

  @override
  void dispose() {
    _save();
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _text,
          focusNode: _focus,
          maxLength: 150,
          minLines: 1,
          maxLines: 3,
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.done,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            isDense: true,
            counterText: '',
            hintText: 'Ana blowing out the candles',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => _focus.unfocus(),
        ),
        const SizedBox(height: 6),
        Text(
          _bound
              ? "Right now the event's own words describe it. Type here to say it yourself."
              : "Read aloud to guests who can't see the screen. Left empty, it's described by the words around it.",
          style: TextStyle(fontSize: 12, color: tok.textMuted),
        ),
      ],
    );
  }
}

/// COMPONENT-CONTRACT-PLAN §4 – one of a platform part's presets, drawn small
/// in the event's own colours: the shape of the look, not a screenshot of it.
class _PresetThumb extends StatelessWidget {
  final DesignTokens tok;

  /// The part the look belongs to (COMPONENT-CONTRACT-PLAN §5): a tiny
  /// sketch of that part in that look, in the event's own colours.
  final String part;
  final String preset;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _PresetThumb({
    required this.tok,
    this.part = 'Rsvp',
    required this.preset,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  Widget _bar(double w, double h, Color c) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2)),
      );

  Widget _buttons(double h, Color fill, {int n = 3}) => Row(
        children: [
          for (var i = 0; i < n; i++) ...[
            Expanded(
              child: Container(
                height: h,
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: tok.border),
                ),
              ),
            ),
            if (i < n - 1) const SizedBox(width: 3),
          ],
        ],
      );

  Widget _names() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final w in const [34.0, 26.0, 30.0])
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: _bar(w, 3, tok.textMuted.withValues(alpha: 0.5)),
            ),
        ],
      );

  Widget _rows(int n, {double h = 7, double gap = 3}) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < n; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : gap),
              child: Container(
                height: h,
                decoration: BoxDecoration(
                  color: tok.surfaceInset,
                  borderRadius: BorderRadius.circular(2),
                  border: Border.all(color: tok.border, width: 0.5),
                ),
              ),
            ),
        ],
      );

  Widget _tile(double w, double h, Color c) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3), border: Border.all(color: tok.border, width: 0.5)),
      );

  Widget _dot(double d, Color c) => Container(width: d, height: d, decoration: BoxDecoration(color: c, shape: BoxShape.circle));

  /// The look's sketch and whether it sits on the event's colour.
  (List<Widget>, bool) _sketch() {
    final line = tok.textMuted.withValues(alpha: 0.5);
    switch ('$part/$preset') {
      case 'Rsvp/compact':
        return ([_buttons(12, tok.surfaceInset), const SizedBox(height: 5), _bar(40, 3, line)], false);
      case 'Rsvp/poster':
        return ([
          Center(child: _bar(44, 6, tok.text)),
          const SizedBox(height: 3),
          Center(child: _bar(28, 3, tok.accent)),
          const SizedBox(height: 5),
          _buttons(16, tok.surface),
        ], true);
      case 'Rsvp/list':
        return ([_bar(36, 4, tok.text), _names(), const SizedBox(height: 5), _buttons(12, tok.surfaceInset)], false);
      case 'DatePoll/calendar':
      case 'Guestbook/notes':
        return ([
          _bar(30, 4, tok.text),
          const SizedBox(height: 5),
          Row(children: [_tile(16, 18, tok.surfaceInset), const SizedBox(width: 3), _tile(16, 18, tok.toneSoft('accent')), const SizedBox(width: 3), _tile(16, 18, tok.surfaceInset)]),
        ], false);
      case 'DatePoll/poster':
        return ([Center(child: _bar(42, 6, tok.text)), const SizedBox(height: 3), Center(child: _bar(26, 3, tok.accent)), const SizedBox(height: 4), _rows(2, h: 6)], true);
      case 'DatePoll/compact':
      case 'QABox/list':
        return ([_bar(30, 3, tok.text), const SizedBox(height: 4), _rows(3, h: 5, gap: 2)], false);
      case 'NextUp/ticket':
        return ([
          Row(children: [
            Container(width: 18, height: 30, decoration: BoxDecoration(color: tok.accent, borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 4),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [_bar(28, 4, tok.text), const SizedBox(height: 3), _bar(20, 3, line)])),
          ]),
        ], false);
      case 'NextUp/banner':
      case 'Countdown/tile':
        return ([Center(child: _bar(20, 3, tok.accent)), const SizedBox(height: 4), Center(child: _bar(36, 9, tok.accent)), const SizedBox(height: 4), Center(child: _bar(30, 3, line))], true);
      case 'NextUp/line':
      case 'Countdown/line':
      case 'WeatherCard/strip':
      case 'AirQualityCard/strip':
      case 'PayButton/link':
        return ([const SizedBox(height: 14), Row(children: [_dot(6, tok.accent), const SizedBox(width: 4), _bar(40, 4, preset == 'link' ? tok.accent : tok.text)])], false);
      case 'Guestbook/open':
        return ([_bar(30, 4, tok.text), const SizedBox(height: 4), _bar(40, 3, line), const SizedBox(height: 3), Container(height: 0.5, color: tok.border), const SizedBox(height: 3), _bar(34, 3, line)], false);
      case 'QABox/card':
      case 'PayButton/card':
        return ([_bar(24, 7, tok.text), const SizedBox(height: 4), _bar(34, 3, line), const SizedBox(height: 5), Container(height: 10, decoration: BoxDecoration(color: tok.accent, borderRadius: BorderRadius.circular(3)))], false);
      case 'StickerWall/grid':
        return ([
          for (var r = 0; r < 2; r++)
            Padding(padding: const EdgeInsets.only(bottom: 4), child: Row(children: [for (var c = 0; c < 4; c++) ...[_dot(8, tok.accent), const SizedBox(width: 4)]])),
        ], false);
      case 'StickerWall/scatter':
      case 'StickerWall/band':
        return ([
          SizedBox(
            height: 34,
            child: Stack(children: [
              Positioned(left: 4, top: 2, child: _dot(9, tok.accent)),
              Positioned(left: 30, top: 14, child: _dot(9, tok.accentSecondary)),
              Positioned(left: 44, top: 0, child: _dot(9, tok.accent)),
              Positioned(left: 14, top: 22, child: _dot(9, tok.textMuted)),
            ]),
          ),
        ], preset == 'band');
      case 'PayButton/button':
        return ([const SizedBox(height: 10), Container(height: 14, width: 44, decoration: BoxDecoration(color: tok.accent, borderRadius: BorderRadius.circular(7)))], false);
      case 'Countdown/number':
      case 'WeatherCard/big':
      case 'AirQualityCard/big':
        return ([Center(child: _bar(26, 12, tok.accent)), const SizedBox(height: 4), Center(child: _bar(30, 3, line))], preset == 'big');
      case 'Scoreboard/rows':
        return ([_rows(4, h: 5, gap: 2)], false);
      case 'Scoreboard/hero':
        return ([Container(height: 18, decoration: BoxDecoration(color: tok.toneSoft('accent'), borderRadius: BorderRadius.circular(3), border: Border.all(color: tok.accent))), const SizedBox(height: 3), _rows(2, h: 4, gap: 2)], false);
      case 'Map/wide':
      case 'Map/tall':
      case 'Map/card':
        final h = preset == 'wide' ? 16.0 : (preset == 'tall' ? 40.0 : 28.0);
        return ([Container(height: h, decoration: BoxDecoration(color: tok.surfaceInset, borderRadius: BorderRadius.circular(3), border: Border.all(color: tok.border)), child: Center(child: _dot(6, tok.accent)))], false);
      case 'ProfileHeader/banner':
      case 'ProfileHeader/poster':
        return ([Center(child: _dot(14, tok.surface)), const SizedBox(height: 4), Center(child: _bar(32, 4, tok.onAccent))], true);
      case 'ProfileHeader/polaroid':
        return ([Center(child: Transform.rotate(angle: -0.12, child: Container(width: 24, height: 28, padding: const EdgeInsets.fromLTRB(2, 2, 2, 7), color: tok.surface, child: Container(color: tok.accent)))), const SizedBox(height: 3), Center(child: _bar(26, 3, line))], false);
      case 'ProfileHeader/minimal':
        return ([const SizedBox(height: 10), _bar(40, 6, tok.text), const SizedBox(height: 3), _bar(28, 3, line)], false);
      case 'ProfileHeader/centered':
        return ([Center(child: _dot(16, tok.accent)), const SizedBox(height: 4), Center(child: _bar(32, 4, tok.text)), const SizedBox(height: 3), Center(child: _bar(22, 3, line))], false);
      case 'ProfileHeader/compact':
        return ([const SizedBox(height: 10), Row(children: [_dot(12, tok.accent), const SizedBox(width: 4), _bar(32, 4, tok.text)])], false);
      case 'ProfileHeader/split':
        return ([Row(children: [Container(width: 22, height: 30, decoration: BoxDecoration(color: tok.accent, borderRadius: BorderRadius.circular(3))), const SizedBox(width: 4), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [_bar(26, 4, tok.text), const SizedBox(height: 3), _bar(20, 3, line)]))])], false);
      case 'DatePoll/list':
      case 'NextUp/card':
      case 'Guestbook/card':
      case 'QABox/open':
      case 'WeatherCard/card':
      case 'AirQualityCard/card':
      case 'Scoreboard/cards':
        return ([_bar(34, 4, tok.text), const SizedBox(height: 5), _rows(3, h: 6)], false);
      default:
        // The RSVP card (the default).
        return ([_bar(36, 4, tok.text), const SizedBox(height: 5), _buttons(12, tok.surfaceInset), _names()], false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (body, onColour) = _sketch();
    return Padding(
      padding: const EdgeInsets.only(right: 8, bottom: 8),
      child: Semantics(
        button: true,
        selected: selected,
        label: '$label look',
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 76,
                height: 64,
                padding: const EdgeInsets.all(8),
                clipBehavior: Clip.hardEdge,
                decoration: BoxDecoration(
                  color: onColour ? (part == 'ProfileHeader' ? tok.accent : tok.toneSoft('accent')) : tok.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: selected ? tok.accent : tok.border, width: selected ? 2 : 1),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: body,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? tok.accentInk : tok.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row field in the host's words: "pickup_window" → "Pickup window".
String blockFieldWords(String key) {
  final words = key.replaceAll('_', ' ').trim();
  if (words.isEmpty) return key;
  return words[0].toUpperCase() + words.substring(1);
}

/// THE WORDS PROMPT behind a Words row: what guests read now, in a field;
/// Save writes it, "Use the default" puts the block's own words back (''),
/// Cancel changes nothing (null). A plain dialog on the event's surface, the
/// way a page's own prompts are.
Future<String?> _promptBlockWords(
  BuildContext context,
  DesignTokens tok, {
  required String title,
  required String current,
  required String fallback,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _BlockWordsDialog(tok: tok, title: title, current: current, fallback: fallback),
  );
}

class _BlockWordsDialog extends StatefulWidget {
  const _BlockWordsDialog({required this.tok, required this.title, required this.current, required this.fallback});

  final DesignTokens tok;
  final String title;
  final String current;
  final String fallback;

  @override
  State<_BlockWordsDialog> createState() => _BlockWordsDialogState();
}

class _BlockWordsDialogState extends State<_BlockWordsDialog> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _save() {
    final v = _ctrl.text.trim();
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    return AlertDialog(
      backgroundColor: tok.surface,
      surfaceTintColor: Colors.transparent,
      title: Text(widget.title, style: roleStyle(TextRole.panelTitle, tokens: tok)),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLength: 160,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(hintText: widget.fallback, counterText: ''),
      ),
      actions: [
        if (widget.current.isNotEmpty)
          TextButton(
            style: eventPanelLinkStyle(tok),
            onPressed: () => Navigator.of(context).pop(''),
            child: const Text('Use the default'),
          ),
        TextButton(
          style: eventPanelLinkStyle(tok),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: eventPanelPrimaryStyle(tok),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
