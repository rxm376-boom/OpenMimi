// HOST-PLAN §2 — the "Event details" card: the facts the platform acts on
// (time, place, cost, capacity, plus-ones, RSVP deadline), editable by a
// host after creation. Every field is optional and written through the
// server's guarded details path; the RSVP open/close switch rides the same
// card because "when do answers stop" is a detail of the event.

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/build.dart' show Build;
import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import '../services/device_locale.dart';
import '../services/funnel_client.dart';
import '../services/open_external_url.dart';
import '../services/time_zones.dart';
import '../snackbar_ext.dart';
import 'cadence_picker.dart';
import 'chip_in_handles.dart' show kChipInHandleFields;
import 'plan_move_prompt.dart';
import 'stale_words_prompt.dart';
import 'event_panel.dart';
import 'round_off_sheet.dart';
import 'slug_dialog.dart';
import 'surprise_page.dart';
import 'host_offer_sheets.dart';
import 'setup_facts_block.dart' show confirmVoteRemoval;
import 'time_shape_flows.dart';
import '../services/user_channel_service.dart';
import 'where_editor.dart' show AddressSearchField;
import 'mimi_ui.dart';

/// Open the editor. Returns when the sheet closes; the fresh build lands on
/// the service (reply + build_updated push), so callers just repaint.
/// An event's settings, as ONE dedicated page.
///
/// It used to be a 400px dialog called "Event details", reachable only from a
/// pencil inside the People hub — while the rest of an event's settings sat in
/// the hub, the link overlay, the theme sheet (edit mode only), the desk
/// switches and Shareables. Six surfaces, no door marked settings.
///
/// `onOpenAccess` is the ACCESS rung's existing editor, passed in rather than
/// rebuilt here. That editor handles the legacy visibility spellings, and a
/// second copy of it is exactly the
/// drift this codebase keeps paying for — so this page is the DOOR to it and
/// shows what it is currently set to. One editor, two ways in.
Future<void> showEventDetailsSheet(
  BuildContext context,
  BuildChannelService svc, {
  UserChannelService? places,
}) {
  // ONE-PANEL-PLAN: Settings lives in Make it yours now, where it waits for
  // Save with everything else – every door that opens it lands there.
  final door = EventSettingsDoor.open;
  if (door != null && !EventPanel.isIn(context) && svc.isHost) return door(null);
  // THE EVENT PANEL, like every other second layer inside an event. The root
  // is a summary; each row opens one section as its own page.
  return showEventPanel<void>(
    context: context,
    barrierLabel: 'Settings',
    builder: (_) => _EventDetailsDialog(svc: svc, places: places),
  );
}

/// The pieces of an event's settings, each its own page.
///
/// SETTINGS-PLAN §3 (owner, Sep 27 2026, second pass): Event settings is ONE
/// card – When, Where, Who, Memories, Messages – and one card of bigger
/// changes. [who] is everything about the guests on one page (getting in,
/// RSVPs, who sees what, payment, check-in, the goal), most of it off until
/// the host turns it on. People opens [reach] and Messages' ⚙ opens [chat] as
/// shortcuts. The occasion's shape is Mimi's and is not a host setting.
enum EventSettingsSection {
  when,
  where,
  who,
  memories,
  chat,
  reuse,
  reach,
}

/// ONE QUESTION, ONE EDITOR (DESIGN-SYSTEM pattern 8, Sep 27 2026): the Settings
/// page a "What Mimi read" chip opens inside an event, by the fact's key. The
/// chips used to open their own sheets for the same questions – a second
/// Where editor, a second When. Null: the fact has no Settings page (the
/// event's name, co-hosts) and keeps its own editor.
EventSettingsSection? eventSettingsSectionForFact(String key) => switch (key) {
      'when' || 'time' || 'series_end' || 'last_day' => EventSettingsSection.when,
      'place' || 'address' || 'link' || 'channel' || 'setting' => EventSettingsSection.where,
      'audience' || 'plus_ones' || 'capacity' || 'cost' || 'rsvp_by' => EventSettingsSection.who,
      _ => null,
    };

/// The door a chip strip inside an event hands [SetupFactsBlock.openSettings]:
/// the fact's Settings page when it has one, else false (its own editor).
Future<bool> Function(BuildContext, String) openFactInSettings(
  BuildChannelService svc, {
  UserChannelService? places,
}) =>
    (context, key) async {
      final section = eventSettingsSectionForFact(key);
      if (section == null) return false;
      await showEventSettingsSection(context, svc, section, places: places);
      return true;
    };

/// Open one section of an event's settings as a panel page — pushed onto the
/// panel it is opened from.
Future<void> showEventSettingsSection(
  BuildContext context,
  BuildChannelService svc,
  EventSettingsSection section, {
  UserChannelService? places,
}) {
  // ONE-PANEL-PLAN: from outside any panel (a snackbar's "Settings", the
  // desk), the section opens inside Make it yours. From inside a panel it is
  // pushed onto that panel, as it always was.
  final door = EventSettingsDoor.open;
  if (door != null && !EventPanel.isIn(context) && svc.isHost) return door(section);
  return showEventPanel<void>(
    context: context,
    builder: (_) => _EventDetailsDialog(svc: svc, section: section, places: places),
  );
}

/// ONE-PANEL-PLAN (owner, Sep 26 2026): Settings as a page of Make it yours
/// – the summary, or one [section] – for the panel's own stack. The same page
/// a sliding panel shows; inside the panel every save it makes waits for Save.
Widget eventSettingsPage(
  BuildChannelService svc, {
  EventSettingsSection? section,
  UserChannelService? places,
}) =>
    _EventDetailsDialog(svc: svc, section: section, places: places);

/// MAKE IT YOURS' DETAILS SIDE (owner, Sep 29 2026): the settings summary
/// drawn straight onto the panel's first screen, not as a page of its own.
/// Details and Event settings were two lists opening the same When, Where and
/// Who pages, each with its own line under them; now there is one. [leading]
/// rows go first in its card (the event's name, a place Mimi suggests).
Widget eventSettingsSummary(
  BuildChannelService svc, {
  UserChannelService? places,
  List<Widget> leading = const [],
}) =>
    _EventDetailsDialog(svc: svc, places: places, embedded: true, leading: leading);

/// WHERE SETTINGS OPENS while an event screen is up. The gear went (the pencil
/// opens Make it yours, and Settings is one of its rows), so the doors that
/// used to open the Settings sheet from outside any panel – the desk's
/// details row, a snackbar's "Settings", a shape the server locked – ask the
/// event screen to open the panel on it instead. The screen sets this while
/// it is showing; null (every other surface, and tests) keeps the sheet.
class EventSettingsDoor {
  EventSettingsDoor._();

  static Future<void> Function(EventSettingsSection? section)? open;

  /// HOSTS, AT THE FOOT OF WHO (owner, Sep 29 2026): People is where co-hosts
  /// are added, and this is its second, buried door – the rows the event
  /// screen draws for it (the co-hosts Mimi read from the sentence, and the
  /// way to People). Null where no event screen is up – the group is left
  /// out.
  static Widget? Function(BuildContext context)? hosts;

  /// SETTINGS-PLAN §3: "Who can get in" is People's own page (the event
  /// screen's), and Settings opens that same page rather than a copy of it.
  /// Null where no event screen is up – the row is left out.
  static Widget Function()? accessPage;

  /// The line that page's row says ("Anyone with the link · guests can
  /// invite").
  static String Function()? accessSummary;

  /// Who can get in, drawn inline on Who: the rung in force ('link' |
  /// 'private'), and the event screen's own switch for it – the same write
  /// People's page makes, with its "keep the people who came by the link?"
  /// question. Written at once, as it always was.
  static String Function()? accessRung;

  /// TEAMS-PLAN §1: the choices this viewer has, as (key, title, meaning) –
  /// the link, invite-only, and "Anyone at lincoln.edu" per domain they may
  /// offer. `accessRung` answers in the same keys.
  static List<(String, String, String)> Function()? accessOptions;

  /// TEAMS-PLAN §2 – HOSTED BY: the teams the viewer may put the event on
  /// (id, name), for its owner; null for everyone else, and the row is left
  /// out.
  static List<(int, String)> Function()? hostTeams;
  static Future<void> Function(BuildContext context, String rung)? setAccess;
}

String _clock(String hhmm) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(hhmm.trim());
  if (m == null) return hhmm;
  final h = int.parse(m.group(1)!);
  final min = m.group(2)!;
  final suffix = h >= 12 ? 'PM' : 'AM';
  var h12 = h % 12;
  if (h12 == 0) h12 = 12;
  return min == '00' ? '$h12 $suffix' : '$h12:$min $suffix';
}

// THE HOUSE BUTTONS IN THE EVENT'S COLOURS (DESIGN-SYSTEM.md). Settings is
// inside an event, so it wears the event's palette in the house shapes: one
// accent-filled main action, everyday actions on the quiet ground, links in ink.

ButtonStyle _primaryStyle(DesignTokens t) => FilledButton.styleFrom(
      backgroundColor: t.accent,
      foregroundColor: t.onAccent,
      disabledBackgroundColor: eventPanelGround(t),
      disabledForegroundColor: t.textFaint,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      minimumSize: const Size(0, 38),
      shape: const StadiumBorder(),
      textStyle: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800),
    );

ButtonStyle _pillStyle(DesignTokens t) => FilledButton.styleFrom(
      backgroundColor: eventPanelGround(t),
      foregroundColor: eventPanelInk(t),
      disabledBackgroundColor: eventPanelGround(t),
      disabledForegroundColor: t.textFaint,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      minimumSize: const Size(0, 38),
      shape: const StadiumBorder(),
      textStyle: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w800),
    );

ButtonStyle _linkStyle(DesignTokens t) => TextButton.styleFrom(
      foregroundColor: eventPanelInk(t),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      shape: const StadiumBorder(),
      textStyle: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w700),
    );

class _EventDetailsDialog extends StatefulWidget {
  const _EventDetailsDialog({
    required this.svc,
    this.section,
    this.places,
    this.embedded = false,
    this.leading = const [],
  });
  final BuildChannelService svc;

  /// Drawn inside another surface rather than as a page: the summary on
  /// Make it yours' Details side, a section inside another (Messages inside
  /// Who). A section keeps its own saving.
  final bool embedded;

  /// The summary's first rows ([eventSettingsSummary]).
  final List<Widget> leading;

  /// SAVED PLACES (owner, Sep 26 2026): the host's places, one tap to fill
  /// the Where section, and their recent streets in the address search.
  final UserChannelService? places;

  /// null = the summary; otherwise the one section this page edits.
  final EventSettingsSection? section;

  @override
  State<_EventDetailsDialog> createState() => _EventDetailsDialogState();
}

class _EventDetailsDialogState extends State<_EventDetailsDialog> {
  final TextEditingController _place = TextEditingController();
  final TextEditingController _address = TextEditingController();
  // How to get IN once you are there: the wifi password, the gate code, which
  // entrance. Behind the same gate as the street, so it is safe to type here
  // and never safe to type into the page.
  final TextEditingController _arrival = TextEditingController();

  /// The pin a picked address brought (a saved place, a recent street or a
  /// search result), kept only while the address still reads what was picked
  /// – a street typed by hand is looked up when it is saved.
  Map<String, dynamic>? _addressPin;
  // VIRTUAL-PLAN §1: the join link, a `set_event_details` column like every
  // other field on this sheet.
  final TextEditingController _join = TextEditingController();
  final TextEditingController _cost = TextEditingController();
  // SETTINGS-PLAN §4: CHIP-IN – 'chip_in' or '' – and whether a guest's spot
  // waits for it. The amount is `_cost`.
  String _payment = '';
  bool _paymentRequired = false;
  // The OWNER's own handles, edited here and saved to their profile – so
  // every event they host sends chip-ins to the same place. Account-level,
  // so they are written at once, never staged. The list is shared with the
  // desk's door (`chip_in_handles.dart`).
  static const _handleFields = kChipInHandleFields;
  final Map<String, TextEditingController> _handles = {
    for (final f in _handleFields) f.$1: TextEditingController(),
  };
  final TextEditingController _capacity = TextEditingController();
  TimeOfDay? _start;
  TimeOfDay? _end;
  int? _plusOnesMax;
  bool _plusOnesTouched = false;
  DateTime? _deadline;
  bool _clearDeadline = false;
  bool _rsvpClosed = false;
  // CHECK-IN (Sep 17 2026): the host's door record. Off by default.
  bool _checkIn = false;
  bool _checkInPublic = false;
  // DAYS-AND-SLOTS-PLAN §A: an event that runs several days, each day with
  // what the host chose for it – its own door, its own limit – and nothing
  // chosen until they choose it ("maybe day 3 has a count but day 2 doesn't").
  // `_days` is the server's list of the span's days (`per_day`); [] on one day.
  List<Map<String, dynamic>> _days = const [];
  final Map<int, bool> _dayDoor = {};
  final Map<int, int> _dayCap = {};
  // Guest privacy (who sees the address + who's going) and share_with (who
  // is shown the event on their home without an invite) – both event-detail
  // columns.
  String _privacy = 'open';
  bool _hasRsvp = true;
  // OCCASION-PLAN §2: the LIST gate, kept separate from the address one.
  // '' means "same as the address" — the fourth state, and the one every
  // event that already exists is in. It must round-trip as '' rather than
  // being pre-selected to the resolved value, or opening the sheet and
  // saving would silently split two gates the host never separated.
  String _guestList = '';

  /// THE THIRD GATE: whether a guest's photograph waits for a host before
  /// anybody else sees it. Off by default and unimportant on most events —
  /// which is exactly why it sits here as one switch and not a rung ladder.
  bool _photoApproval = false;
  bool _photoDrop = true;
  // The host's option (Oct 10 2026): guests with no account add photos too.
  bool _guestPhotos = false;
  // PUBLIC-MEMORIES-PLAN: the host's memory switch, as it stands. Sent only
  // once the host touches it – untouched, the server keeps following who the
  // event is shown to, which is what "not set" means.
  bool _memoryPublic = false;
  bool _memoryPublicTouched = false;
  bool _chatClosed = false;
  // UX-AUDIT M2: guests' email replies to the owner's inbox (true) or into
  // Mimi. Saved on the switch itself, owner only.
  bool _repliesToHost = false;
  bool _replyBusy = false;
  // The address's time term: a UTC instant, composed from the host's own
  // local pick.
  DateTime? _revealAt;
  bool _clearReveal = false;
  // The guest list's own reveal (owner, Sep 27 2026), beside the address's.
  DateTime? _listRevealAt;
  bool _clearListReveal = false;
  // CARE-PLAN §2a: where it happens — the weather/daylight readers key on it.
  String _setting = 'unknown';
  // 'in_person' | 'virtual' | 'hybrid' | '' (unsaid — what every event that
  // predates this axis reads, and it behaves exactly as it always has).
  String _channel = '';
  // VIRTUAL-PLAN §M2: the event's own clock, or '' for floating (which is
  // what every in-person event is and should stay — 6pm is 6pm where you are
  // standing, and a calendar that helpfully shifted it would be wrong). Only
  // an event people join on a link needs one, and there it is the difference
  // between a right calendar entry and a confidently wrong one.
  String _timeZone = '';
  // SKELETON §2: the occasion's shape. '' = unclassified (a pre-pivot event,
  // or intake had no opinion) and no chip is selected.
  String _archetype = '';
  // SKELETON §6: what done looks like. '' means "whatever this shape
  // implies" — the effective kind comes back from the server so the chip
  // can show the fallback selected without ever writing it to the row.
  String _outcomeKind = '';
  String _outcomeEffective = '';
  final TextEditingController _outcomeTarget = TextEditingController();

  /// THE FLOOR — the number under which the event does not happen. Its pair
  /// is `_outcomeTarget` and the difference is the whole point: the target is
  /// what the host hopes for, this is the line Mimi calls it off under.
  final TextEditingController _outcomeFloor = TextEditingController();

  /// The cached forecast for the date (server-read, inside the 7-day window).
  String? get _forecastLine {
    final c = widget.svc.eventDetails['conditions'];
    if (c is! Map) return null;
    final w = c['weather'];
    if (w is! Map) return null;
    final label = '${w['label'] ?? ''}';
    if (label.isEmpty) return null;
    final sunset = '${w['sunset'] ?? ''}';
    return 'Forecast: $label${sunset.isNotEmpty ? ' · sunset $sunset' : ''}';
  }
  String _shareWith = 'none';
  // OCCASION-PLAN §3: the ids `share_with: 'people'` means, and who may bring
  // someone. `_friends` is fetched lazily — the picker is the only thing that
  // needs it, and most hosts never open it.
  List<int> _openTo = [];
  String _invitePolicy = 'members';
  List<Map<String, dynamic>> _friends = [];
  bool _friendsLoading = false;
  bool _saving = false;
  // ROUNDS-PLAN §1: the platform's time fact, edited here for the first
  // time — a dated event's date, a series' cadence and moved next one.
  String _lifecycle = '';

  // GROUP-PICKS (2026-09-13): "the group picks" the day (or night) and the
  // place, as switches on the event. The AtOpen copies are what the event
  // was when the sheet opened, so a save writes only what the host changed.
  // While the day is the group's, `_lifecycle` holds the shape it will go
  // BACK to (`_tbdTarget`), so the date controls are ready the moment the
  // switch goes off.
  bool _dayVote = false;
  bool _dayVoteAtOpen = false;
  String _tbdTarget = 'dated';
  // ROUND-DAY-PLAN: when the day is not fixed, WHO fixes it – 'guests' vote
  // or the 'host' announces it. On an undecided event it splits the one
  // "not set yet" state into its two switches; on a series whose day changes
  // it says who sets each round's day. null where the day is fixed.
  String? _dayBy;
  String? _dayByAtOpen;
  bool _placeVote = false;
  bool _placeVoteAtOpen = false;
  DateTime? _when; // dated: the date; recurring: the next one
  // WALK (Sep 23 2026): the date this sheet OPENED with. Save writes the date
  // only when the host changed it here – compared with the event as it now
  // stands, a night called off (or a date Mimi moved) while the sheet was
  // open read as the host picking the old day, and Save put it back.
  DateTime? _whenAtOpen;
  String? _cadence;
  bool _backToUsual = false;
  // SERIES-END: the last day of a repeat. null = it runs on, which is what
  // every recurring event does until somebody says otherwise.
  DateTime? _endsOn;
  bool _endCleared = false;
  // ROUNDS-PLAN §2: when a round ends by itself. UX-AUDIT-3 H2: every
  // recurring event has rounds, so this shows for every series (the two
  // uses below also check `_lifecycle == 'recurring'`).
  String _roundReset = 'next_day';
  bool get _hasEpochs => true;

  // TIME-SHAPE-PLAN §3: what this event's shape can become (`shape_options`),
  // read when the When page opens. Null until the server answers.
  ShapeOptions? _shapeOpts;
  bool _shapeLoading = false;

  /// The event's palette — never the platform's; everything here is inside
  /// an event.
  DesignTokens get _t =>
      EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);

  /// The line under a control, in the event's muted ink.
  Color get _muted => _t.textMuted;

  // ---- how a section saves ----------------------------------------------
  //
  // TYPED sections carry a Save: a half-typed address must not go out as it
  // is typed. Every other section is choices, and a choice APPLIES when it is
  // tapped — Save on a switch is a second tap for nothing.
  static const _typed = {
    EventSettingsSection.when,
    EventSettingsSection.where,
    EventSettingsSection.who,
  };

  /// What each section may write. A section sends ONLY its own columns, so a
  /// page opened from People or Messages can never write back a stale copy of
  /// something another page changed.
  static const _sectionKeys = <EventSettingsSection, Set<String>>{
    EventSettingsSection.when: {'start_time', 'end_time', 'round_reset'},
    // `setting` rides along: going online clears it.
    EventSettingsSection.where: {'location', 'arrival_note', 'channel', 'join_url', 'time_zone', 'setting'},
    // WHO: everything about the guests, one page. The server writes the
    // parts that do not change the event page at once (SETTINGS-PLAN §2).
    EventSettingsSection.who: {
      'share_with', 'open_to_ids',
      'capacity', 'plus_ones_max', 'rsvp_deadline',
      'guest_privacy', 'guest_list', 'reveal_at', 'list_reveal_at',
      'cost_per_person', 'cost_currency', 'payment', 'payment_required',
      'check_in', 'check_in_public', 'per_day',
      // Setting an aim or a minimum makes a headcount what done looks like
      // (_saveSection).
      'outcome_kind', 'outcome_target', 'outcome_floor',
    },
    EventSettingsSection.memories: {'photo_drop', 'photo_approval', 'guest_photos', 'memory_public'},
    EventSettingsSection.reuse: <String>{},
    EventSettingsSection.reach: {'share_with', 'open_to_ids'},
    EventSettingsSection.chat: {'chat_closed'},
  };

  /// SETTINGS-PLAN §2: pages whose every setting leaves the event page as it
  /// is, so they write at once even inside the panel – and say so.
  static const _liveSections = {
    EventSettingsSection.reach,
    EventSettingsSection.chat,
  };

  /// Off until the host opens them (owner: most of Who is off by default).
  late bool _paymentOpen;
  bool _arrivalOpen = false;
  bool _addressOpen = false;
  bool _cadenceOpen = false;
  bool _spotsOpen = false;
  late bool _goalOpen;

  bool _ready = false;
  bool _inSave = false;
  bool _applyQueued = false;

  bool get _autoApply {
    final s = widget.section;
    return s != null && !_typed.contains(s);
  }

  /// What the server TOLD the sheet (a friends list, whether the public page
  /// is on) – drawn, never saved. Through [setState] a load on a choice
  /// section counted as the host choosing and saved the section on open.
  void _showLoaded(VoidCallback fn) => super.setState(fn);

  /// A choice on a choice section is its own save. Hooked here rather than at
  /// each chip so no control on those pages can forget to.
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    if (!_autoApply || !_ready || _inSave || _applyQueued) return;
    _applyQueued = true;
    scheduleMicrotask(() {
      _applyQueued = false;
      if (mounted && !_inSave) _save(leave: false);
    });
  }
  bool get _moved => widget.svc.build?['next_is_override'] == true;

  /// ONE-PANEL-PLAN §4: opened inside the panel (this screen is in the edit
  /// session), every save here is held for the panel's Save – except the
  /// settings that leave the event page as it is (SETTINGS-PLAN §2), which
  /// the server writes at once.
  bool get _waitsForSave => widget.svc.editSession;

  // ---- chip-in's handles (SETTINGS-PLAN §4) --------------------------------

  /// The owner's handles as they are saved: their own profile when they are
  /// the one looking (it moves the moment they change it), else the handles
  /// the event carries for its guests' Chip in button.
  Map<String, String> get _savedHandles {
    final mine = widget.svc.isOwner ? widget.places?.myProfile?.payments : null;
    final src = mine ?? widget.svc.ownerSocials;
    return {
      for (final f in _handleFields)
        if ('${src[f.$1] ?? ''}'.trim().isNotEmpty) f.$1: '${src[f.$1]}'.trim(),
    };
  }

  /// Somewhere to send a chip-in – what the owner has typed here, or what a
  /// co-host can see is saved.
  bool get _hasHandle => widget.svc.isOwner && widget.places != null
      ? _handles.values.any((c) => c.text.trim().isNotEmpty)
      : _savedHandles.isNotEmpty;

  /// The owner's handles to their profile, when they changed here. Written at
  /// once – they are the account's, used by every event the owner hosts.
  /// Null on success (or nothing to do), else what went wrong.
  Future<String?> _saveHandles() async {
    final places = widget.places;
    if (!widget.svc.isOwner || places == null) return null;
    final saved = _savedHandles;
    final typed = {for (final f in _handleFields) f.$1: _handles[f.$1]!.text.trim()};
    final changed = [for (final f in _handleFields) if ((saved[f.$1] ?? '') != typed[f.$1]) f.$1];
    if (changed.isEmpty) return null;
    try {
      await places.updateProfile({
        // The whole map, as Profile settings sends it: a blank clears.
        'payments': {...?places.myProfile?.payments, ...typed},
      });
      for (final p in changed) {
        FunnelClient.instance.track('chip_in_handle_set', buildId: widget.svc.buildId, props: {'provider': p});
      }
      return null;
    } catch (_) {
      return "Couldn't save where chip-ins go – try again.";
    }
  }

  static const _plusOnesChoices = <(int?, String)>[
    (null, 'Any +1s'),
    (0, 'No +1s'),
    (1, 'Up to 1'),
    (2, 'Up to 2'),
    (4, 'Up to 4'),
  ];

  @override
  void initState() {
    super.initState();
    _readFromSvc();
    final cost = _cost.text.trim();
    _paymentOpen = _payment == 'chip_in' || (cost.isNotEmpty && num.tryParse(cost) != 0);
    _goalOpen = _outcomeTarget.text.trim().isNotEmpty || _outcomeFloor.text.trim().isNotEmpty;
    if (_shareWith == 'people') _loadFriends();
    if (widget.svc.isHost &&
        (widget.section == null || widget.section == EventSettingsSection.who || widget.section == EventSettingsSection.reach)) {
      _loadPageOn();
    }
    if (widget.section == EventSettingsSection.when && widget.svc.isHost) _loadShapeOptions();
    // CALLS-PLAN §3: only where the joining link is edited, and only for an
    // event people join online – nothing else on this sheet needs Zoom.
    if (widget.svc.isHost &&
        (widget.section == null || widget.section == EventSettingsSection.where) &&
        (_channel == 'virtual' || _channel == 'hybrid')) {
      _loadCall();
    }
    _ready = true;
  }

  // CALLS-PLAN §3: what this host can do about the event's Zoom meeting.
  Map<String, dynamic>? _call;
  bool _callBusy = false;

  Future<void> _loadCall() async {
    final c = await widget.svc.callStatus();
    if (mounted) setState(() => _call = c);
  }

  Future<void> _createCall() async {
    setState(() => _callBusy = true);
    final err = await widget.svc.callCreate(door: 'settings');
    if (!mounted) return;
    setState(() {
      _callBusy = false;
      if (err == null) _join.text = '${widget.svc.eventDetails['join_url'] ?? ''}';
    });
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text(err ?? 'Zoom meeting created. It moves with the event.')),
    );
    _loadCall();
  }

  Future<void> _setRecordings(bool on) async {
    final rec = _call?['recordings'];
    setState(() => _call = {...?_call, 'recordings': {if (rec is Map) ...rec, 'on': on}});
    final err = await widget.svc.callRecordingsSet(on);
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(err)));
      _loadCall();
    }
  }

  /// Under the joining link: Mimi can make the Zoom meeting, or already did.
  /// Zoom first, with its reason in one line (owner, Sep 26 2026): recordings
  /// land in Memories.
  List<Widget> _callRows() {
    final c = _call;
    if (c == null) return const [];
    final offer = c['offer']?.toString();
    final rec = c['recordings'] is Map ? c['recordings'] as Map : const {};
    final small = TextStyle(fontSize: MimiType.caption, color: _muted);

    if (offer == 'create' && _join.text.trim().isEmpty) {
      return [
        const SizedBox(height: 8),
        EventPanelCard(children: [
          EventPanelRow(
            icon: Icons.videocam_outlined,
            title: _callBusy ? 'Creating…' : 'Create the Zoom meeting',
            subtitle: 'Mimi makes it on your Zoom and keeps it in step with the event. Recordings land in Memories.',
            onTap: _callBusy || _saving ? null : _createCall,
          ),
        ]),
      ];
    }
    if (offer == 'connect' && _join.text.trim().isEmpty) {
      return [
        const SizedBox(height: 6),
        Text('Connect Zoom in Profile settings and Mimi makes the meeting for you – recordings land in Memories.', style: small),
      ];
    }
    if (offer == 'created') {
      return [
        const SizedBox(height: 6),
        Text(
          c['sync_failed'] == true
              ? "Zoom didn't take the last change – Mimi keeps trying."
              : 'Zoom meeting made by Mimi – it moves with the event, and is deleted if you call it off.',
          style: small,
        ),
        if (rec['available'] == true) ...[
          const SizedBox(height: 8),
          EventPanelCard(children: [
            EventPanelSwitchRow(
              title: 'Add Zoom recordings to Memories',
              subtitle: 'Recordings you make on Zoom appear on the Memories page, for the people on the event only.',
              value: rec['on'] == true,
              onChanged: _setRecordings,
            ),
          ]),
        ],
      ];
    }
    return const [];
  }

  Future<void> _loadShapeOptions() async {
    _shapeLoading = true;
    final m = await widget.svc.shapeOptions();
    if (!mounted) return;
    setState(() {
      _shapeOpts = ShapeOptions.from(m);
      _shapeLoading = false;
    });
  }

  /// Every field from what the event holds now. The summary runs it on each
  /// rebuild, so a row always says what was saved; a section page runs it
  /// once and then owns its edits.
  void _readFromSvc() {
    final d = widget.svc.eventDetails;
    final loc = d['location'];
    _place.text = loc is Map ? '${loc['name'] ?? ''}' : '';
    _address.text = loc is Map ? '${loc['address'] ?? ''}' : '';
    // The pin the event already has goes back with an unchanged street.
    _addressPin = loc is Map && loc['lat'] is num && loc['lon'] is num
        ? {'lat': loc['lat'], 'lon': loc['lon'], 'address': _address.text.trim()}
        : null;
    _arrival.text = '${d['arrival_note'] ?? ''}';
    _join.text = '${d['join_url'] ?? ''}';
    _cost.text = d['cost_per_person']?.toString() ?? '';
    _payment = d['payment'] == 'chip_in' ? 'chip_in' : '';
    _paymentRequired = d['payment_required'] == true;
    final handles = _savedHandles;
    for (final f in _handleFields) {
      _handles[f.$1]!.text = handles[f.$1] ?? '';
    }
    _capacity.text = d['capacity']?.toString() ?? '';
    _start = _parseTime(d['start_time']?.toString());
    _end = _parseTime(d['end_time']?.toString());
    final p = d['plus_ones_max'];
    _plusOnesMax = p is int ? p : null;
    _deadline = DateTime.tryParse(d['rsvp_deadline']?.toString() ?? '');
    _rsvpClosed = d['rsvp_closed'] == true;
    _checkIn = d['check_in'] == true;
    _checkInPublic = d['check_in_public'] == true;
    final perDay = d['per_day'];
    _days = perDay is List ? perDay.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList() : const [];
    _dayDoor.clear();
    _dayCap.clear();
    for (final m in _days) {
      final n = (m['n'] as num?)?.toInt();
      if (n == null) continue;
      if (m['door'] == true) _dayDoor[n] = true;
      final c = (m['capacity'] as num?)?.toInt();
      if (c != null && c > 0) _dayCap[n] = c;
    }
    _privacy = const ['open', 'rsvp', 'approval'].contains(d['guest_privacy']) ? '${d['guest_privacy']}' : 'open';
    _guestList = const ['open', 'rsvp', 'approval', 'hosts'].contains(d['guest_list']) ? '${d['guest_list']}' : '';
    _photoApproval = d['photo_approval'] == true;
    // FACTS-HANDOFF §1: absent means ON. The column defaults to true and an
    // older payload that predates it must not read as a host having turned the
    // drop off — that would take the photo block off every event on the first
    // save from a stale sheet.
    _photoDrop = d['photo_drop'] != false;
    _guestPhotos = d['guest_photos'] == true;
    _memoryPublic = d['memory_public'] == true;
    _chatClosed = d['chat_closed'] == true;
    _repliesToHost = d['replies_to_host'] == true;
    _revealAt = DateTime.tryParse(d['reveal_at']?.toString() ?? '')?.toLocal();
    _listRevealAt = DateTime.tryParse(d['list_reveal_at']?.toString() ?? '')?.toLocal();
    // The last day is a BUILD fact (`lifecycle_end`), not a details column –
    // reading it from details alone left "Until …" and "Keep going" unable to
    // show a series' end, so an end could be set but never seen or cleared.
    //
    // MULTIDAY-PLAN §1: the same column is a dated event's LAST day. Read
    // through the server's `last_day` when the payload has it, which is nil
    // unless the end lands after the first day.
    final b = widget.svc.build;
    final datedEnd = b != null && b['lifecycle'] == 'dated' && b.containsKey('last_day');
    _endsOn = DateTime.tryParse(
      (datedEnd ? b['last_day'] : (b?['lifecycle_end'] ?? d['lifecycle_end']))?.toString() ?? '',
    );
    _setting = const ['outdoor', 'indoor', 'mixed', 'unknown'].contains(d['setting']) ? '${d['setting']}' : 'unknown';
    _channel = const ['in_person', 'virtual', 'hybrid'].contains(d['channel']) ? '${d['channel']}' : '';
    _timeZone = '${d['time_zone'] ?? ''}';
    _archetype = const ['gathering', 'series', 'trip', 'day_of', 'decision'].contains(d['archetype'])
        ? '${d['archetype']}'
        : '';
    _outcomeKind = const ['ready', 'headcount', 'amount', 'decided', 'kept'].contains(d['outcome_kind'])
        ? '${d['outcome_kind']}'
        : '';
    _outcomeEffective = '${d['outcome_kind_effective'] ?? ''}';
    _outcomeTarget.text = '${d['outcome_target'] ?? ''}';
    _outcomeFloor.text = '${d['outcome_floor'] ?? ''}';
    _shareWith = const ['none', 'friends', 'mutuals', 'everyone', 'people'].contains(d['share_with']) ? '${d['share_with']}' : 'none';
    _openTo = [for (final v in (d['open_to_ids'] is List ? d['open_to_ids'] as List : const [])) if (v is int) v];
    _invitePolicy = const ['hosts', 'members'].contains(d['invite_policy']) ? '${d['invite_policy']}' : 'members';
    _lifecycle = widget.svc.build?['lifecycle']?.toString() ?? '';
    _when = _whenAtOpen = DateTime.tryParse(widget.svc.build?['lifecycle_next']?.toString() ?? '');
    final param = widget.svc.build?['lifecycle_param']?.toString();
    _cadence = _lifecycle == 'recurring' ? param : null;
    _dayVoteAtOpen = _dayVote = _lifecycle == 'tbd';
    _dayByAtOpen = _dayBy = widget.svc.build?['day_by']?.toString();
    _tbdTarget = _lifecycle == 'recurring' || (_lifecycle == 'tbd' && param == 'recurring')
        ? 'recurring'
        : 'dated';
    if (_lifecycle == 'tbd') {
      _lifecycle = _tbdTarget;
      _when = _whenAtOpen = null;
    }
    _placeVoteAtOpen = _placeVote = widget.svc.build?['place_vote'] == true;
    _roundReset = d['round_reset'] == 'manual' ? 'manual' : 'next_day';
    _hasRsvp = _findRsvp(widget.svc.ast?['screens']);
  }

  // BOTH GATED RUNGS ARE UNLOCKED BY AN RSVP ROW, and the only thing that can
  // write one is the platform Rsvp block on the page (rsvp_set is not an
  // authorable intent, and no other surface offers it). So on a page without
  // one, "After they RSVP" locks every guest out of the address for good -
  // while the copy the page is told to show them says "Address after you
  // RSVP". Found by a route-test build that omitted the Rsvp on a goal page.
  // Unknown tree means do not block the host: this only ever removes a choice
  // we are certain cannot work.
  static bool _findRsvp(dynamic node) {
    if (node is Map) {
      if (node['type'] == 'Rsvp') return true;
      for (final v in node.values) {
        if (_findRsvp(v)) return true;
      }
      return false;
    }
    if (node is List) {
      for (final v in node) {
        if (_findRsvp(v)) return true;
      }
    }
    return false;
  }

  Future<void> _pickWhen() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // A round with no day yet opens on that round's own window ("Set
    // November's day" opened on October – walk, Journey 33).
    final roundStarts = DateTime.tryParse(widget.svc.build?['round_starts']?.toString() ?? '');
    final fallback = (_floating && roundStarts != null && roundStarts.isAfter(today)) ? roundStarts : today;
    final picked = await showDatePicker(
      context: context,
      initialDate: (_when != null && !_when!.isBefore(today)) ? _when! : fallback,
      firstDate: today,
      lastDate: now.add(const Duration(days: 365 * 2)),
      helpText: _lifecycle == 'recurring' ? 'The next one is on' : 'It happens on',
    );
    if (picked == null || !mounted) return;
    setState(() {
      // MULTIDAY-PLAN §1: a moved first day CARRIES the last day, so a Fri–Sun
      // weekend moved a week is still Fri–Sun – the server's own rule
      // (`Occurrence.carried_end`), shown here before Save so the host sees
      // where Sunday went instead of finding out afterwards.
      final before = _when;
      final end = _endsOn;
      if (_lifecycle == 'dated' && before != null && end != null && !_endCleared) {
        final length = _dayCount(before, end);
        _endsOn = DateTime(picked.year, picked.month, picked.day + length);
      }
      _when = picked;
      _backToUsual = false;
    });
  }

  /// Whole calendar days from [a] to [b], counted on UTC dates so a
  /// daylight-saving change between them cannot lose one.
  static int _dayCount(DateTime a, DateTime b) => DateTime.utc(b.year, b.month, b.day)
      .difference(DateTime.utc(a.year, a.month, a.day))
      .inDays;

  /// The longest a dated event runs, first day to last inclusive – the
  /// server's `Build.max_span_days`. The picker stops there rather than
  /// offering a day the save would refuse.
  static const _maxSpanDays = 62;

  /// MULTIDAY-PLAN §1 — a dated event's LAST day. After the first day (an
  /// end on it is simply one day) and at most [_maxSpanDays] from it.
  ///
  /// NOT CLAMPED TO TODAY, the same rule the facts sheet follows: an event
  /// RECORDED after it happened still ran the days it ran, and a trip whose
  /// first day is in the past had no reachable last day at all – the clamp
  /// put `earliest` after `latest`, so the tap returned in silence.
  Future<void> _pickLastDay() async {
    final first = _when;
    if (first == null) return;
    final earliest = DateTime(first.year, first.month, first.day + 1);
    final latest = DateTime(first.year, first.month, first.day + _maxSpanDays - 1);
    final current = _endCleared ? null : _endsOn;
    var initial = current ?? DateTime(first.year, first.month, first.day + 2);
    if (initial.isBefore(earliest)) initial = earliest;
    if (initial.isAfter(latest)) initial = latest;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: earliest,
      lastDate: latest,
      helpText: 'The last day is',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _endsOn = picked;
      _endCleared = false;
    });
  }

  Future<void> _pickEnd() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: (_endsOn != null && !_endsOn!.isBefore(today)) ? _endsOn! : today,
      firstDate: today,
      lastDate: now.add(const Duration(days: 365 * 3)),
      helpText: 'The last one is on or before',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _endsOn = picked;
      _endCleared = false;
    });
  }

  /// Leave Settings altogether — after Run it again, Start it over or Call it
  /// off, the host is done here, not one page back.
  VoidCallback _closePanel() {
    final scope = EventPanelScope.find(context);
    final popper = EventPanel.popper(context);
    return () => scope != null ? scope.close() : popper();
  }

  String _prettyDay(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return '${days[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
  }

  TimeOfDay? _parseTime(String? hhmm) {
    if (hhmm == null || hhmm.isEmpty) return null;
    final parts = hhmm.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  String _hhmm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  // WALK (Sep 23 2026): the kind card said "One day · Saturday, Oct 10" after
  // Sep 23 was picked below it. The lines about the day read the one picked
  // here, and the saved one only until something is.
  String get _shownNext => _whenTouched ? _iso(_when!) : (widget.svc.build?['lifecycle_next']?.toString() ?? '');

  bool get _whenTouched => _when != null && (_whenAtOpen == null || _iso(_when!) != _iso(_whenAtOpen!));

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The host's saved places as one-tap chips over the Where fields.
  Widget _savedPlaceChips(UserChannelService places) => ListenableBuilder(
        listenable: places,
        builder: (context, _) {
          if (!places.placesLoaded) places.listPlaces();
          final saved = [for (final p in places.places) if (p['id'] is int) p];
          if (saved.isEmpty) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in saved)
                  ActionChip(
                    key: ValueKey('settings-place-${p['id']}'),
                    avatar: const Icon(Icons.bookmark_outline, size: 15),
                    label: Text('${p['name']}', style: const TextStyle(fontSize: MimiType.rowLine)),
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                              _place.text = '${p['name']}';
                              _address.text = '${p['address'] ?? ''}';
                              _addressPin = p['lat'] is num && p['lon'] is num
                                  ? {'lat': p['lat'], 'lon': p['lon'], 'address': _address.text.trim()}
                                  : null;
                              final note = '${p['arrival_note'] ?? ''}'.trim();
                              if (note.isNotEmpty) _arrival.text = note;
                            }),
                  ),
              ],
            ),
          );
        },
      );

  @override
  void dispose() {
    _place.dispose();
    _address.dispose();
    _arrival.dispose();
    _join.dispose();
    _cost.dispose();
    for (final c in _handles.values) {
      c.dispose();
    }
    _capacity.dispose();
    _outcomeTarget.dispose();
    _outcomeFloor.dispose();
    super.dispose();
  }

  Future<void> _pickTime(bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start
          ? (_start ?? const TimeOfDay(hour: 18, minute: 0))
          : (_end ?? _start ?? const TimeOfDay(hour: 21, minute: 0)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (start) {
        _start = picked;
      } else {
        _end = picked;
      }
    });
  }

  Future<void> _pickDeadline() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _deadline ?? now.add(const Duration(days: 3)),
      firstDate: DateTime(now.year - 1),
      lastDate: now.add(const Duration(days: 365 * 2)),
      helpText: 'RSVPs close on',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _deadline = picked;
      _clearDeadline = false;
    });
  }

  // OCCASION-PLAN §2: the address's reveal. Composed here in the host's own
  // local time and sent as a UTC instant — a reveal is a moment in real
  // time that everyone crosses together, unlike `start_time`, which is a
  // wall-clock fact about a place.
  // [list]: the guest list's own reveal (Sep 27 2026), the same picker.
  Future<void> _pickReveal({bool list = false}) async {
    final now = DateTime.now();
    final seed = (list ? _listRevealAt : _revealAt) ?? now.add(const Duration(hours: 2));
    final what = list ? 'Show who\'s coming' : 'Reveal the address';
    final day = await showDatePicker(
      context: context,
      initialDate: seed,
      firstDate: DateTime(now.year - 1),
      lastDate: now.add(const Duration(days: 365 * 2)),
      helpText: '$what on',
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(seed),
      helpText: '$what at',
    );
    if (time == null || !mounted) return;
    setState(() {
      final at = DateTime(day.year, day.month, day.day, time.hour, time.minute);
      if (list) {
        _listRevealAt = at;
        _clearListReveal = false;
      } else {
        _revealAt = at;
        _clearReveal = false;
      }
    });
  }

  /// "10/3 at 6:00 PM" – a reveal's moment on its row.
  String _revealWhen(DateTime at) =>
      '${at.month}/${at.day} at ${_clock('${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}')}';

  Future<void> _loadFriends() async {
    if (_friendsLoading || _friends.isNotEmpty) return;
    _showLoaded(() => _friendsLoading = true);
    final list = await widget.svc.listFriends();
    if (!mounted) return;
    _showLoaded(() {
      _friends = list;
      _friendsLoading = false;
    });
  }



  // A fresh event with the same page. The copy lands on the owner's home
  // rail (the user channel pushes it), so we confirm, close, and say where
  // it went rather than navigating — the host is usually mid-thought about
  // THIS event and being thrown into another one is jarring.
  //
  // RUN-IT-AGAIN: the confirm is the one shared question — who comes along —
  // the same page the desk's "Do it again" opens (run_it_again_sheet.dart).
  //
  // TIME-SHAPE-PLAN §3: [shape] makes the copy a different kind of event
  // ("Run it again as a regular thing") – the flow collects what that shape
  // needs first. It is shared with the NextUp editor and the desk
  // (time_shape_flows.dart), so every door runs the same act.
  Future<void> _runItAgain({String? shape}) async {
    await runItAgainFlow(
      context,
      widget.svc,
      shape: shape,
      options: _shapeOpts,
      close: _closePanel(),
      onBusy: (busy) {
        if (mounted) setState(() => _saving = busy);
      },
    );
  }

  /// Change what kind of event this is, in place, then back to the summary –
  /// which re-reads the event, so it says what the event now is.
  Future<void> _changeShape(String to) async {
    final opts = _shapeOpts;
    if (opts == null) return;
    final back = EventPanel.popper(context);
    final changed = await changeShapeFlow(context, widget.svc, opts, to);
    if (changed && mounted) back();
  }

  /// A SERIES ENDS: the next meeting becomes the last one. Its memories stay,
  /// and a later last day brings it back.
  Future<void> _lastOneIsNext() async {
    final next = widget.svc.build?['lifecycle_next']?.toString() ?? '';
    if (next.length < 10) return;
    final back = EventPanel.popper(context);
    final changed = await applyFactChangeFlow(context, widget.svc, {'ends_on': next.substring(0, 10)});
    if (changed && mounted) back();
  }

  /// A one-day event whose day has passed (and was not added as a past
  /// event): the day is what its memories are about, so the date does not
  /// move. Before the server answers, a day before today reads as passed, so
  /// the picker never offers a move that would be refused.
  bool get _dayLocked {
    // An event added as a past one keeps its day editable – known from the
    // event itself, not only once the server's shape answer is in.
    if (_retro || _lifecycle != 'dated' || _dayVote) return false;
    final o = _shapeOpts;
    if (o != null) return o.dayPassed;
    // MULTIDAY-PLAN §2: "passed" is the platform's `over` (the rule the rail
    // reads), so day two of a weekend away is not locked as a day gone by.
    final b = widget.svc.build;
    final last = b?['last_day']?.toString() ?? '';
    return Build.dayIsOver(
      over: b?['over'] is bool ? b!['over'] as bool : null,
      first: DateTime.tryParse(b?['lifecycle_next']?.toString() ?? ''),
      last: last.isEmpty ? null : DateTime.tryParse(last),
    );
  }

  // Destructive and unrecoverable, so the confirm says exactly what goes.
  Future<void> _startItOver() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Start it over?'),
        content: const Text(
          'Clears this event: every RSVP, everything people have added, the whole chat, and everyone on the guest list except you. The page itself stays exactly as it is. This cannot be undone.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: eventPanelDangerStyle(),
            onPressed: () => Navigator.of(dctx).pop(true),
            child: const Text('Clear it'),
          ),
        ],
      ),
    );

    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = _closePanel();
    setState(() => _saving = true);
    final err = await widget.svc.resetEvent();
    if (!mounted) return;
    setState(() => _saving = false);

    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err)));
      return;
    }

    navigator();
    messenger.showSnackBarCapped(
      const SnackBar(content: Text('Cleared – the event is ready to go again.')),
    );
  }

  // ANNOUNCE-PLAN §1 — THE CONFIRM AT THE POINT OF CHANGE.
  //
  // The host authored the change; they did not author the telling, and those
  // are different acts — editing a field is private, and this is a push and
  // an email to everyone invited. So it is asked, not assumed. But it is
  // asked HERE, on the save that caused it, with Send as the default and the
  // words already written, because that is where the host's attention already
  // is. A proposal waiting on a desk hours later is a second errand, and the
  // guest turning up at the old address is what that costs.
  //
  // "Not now" is not a dismissal: the desk row picks it up, and anything that
  // does reach the guests clears both.
  //
  // The dialog itself is [askToTellEveryone] (time_shape_flows.dart), so a
  // shape change, an Ask Mimi card and this save all ask in the same words.
  Future<void> _askToTell() => askToTellEveryone(context, widget.svc);

  // ANNOUNCE-PLAN §3 — called off. The platform had no word for this: the
  // only way to stop an event was to delete it, which turns everyone's link
  // into a 404 instead of telling them. Nothing here is destroyed, which is
  // why the confirm can promise it back.
  Future<void> _callItOff() async {
    final reason = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Call it off?'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Everyone on it gets told straight away, and their calendars strike it through. Everything stays exactly as it is – the answers, the chat and the guest list – and you can put it back on any time.',
                style: TextStyle(fontSize: MimiType.rowLine),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: reason,
                maxLines: 2,
                style: const TextStyle(fontSize: MimiType.body),
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  labelText: 'Why, if you want to say (optional)',
                  hintText: 'Goes out in your words – Mimi adds nothing.',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dctx).pop(false), child: const Text('Keep it on')),
          FilledButton(
            style: eventPanelDangerStyle(),
            onPressed: () => Navigator.of(dctx).pop(true),
            child: const Text('Call it off'),
          ),
        ],
      ),
    );

    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = _closePanel();
    setState(() => _saving = true);
    final err = await widget.svc.cancelEvent(reason: reason.text);
    if (!mounted) return;
    setState(() => _saving = false);

    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
      return;
    }

    navigator();
    messenger.showSnackBarCapped(
      const SnackBar(content: Text('Called off – everyone on it has been told.')),
    );
  }

  Future<void> _putItBackOn() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('Put it back on?'),
        content: const Text(
          "Everyone gets told it's back on, with the date and time as they stand now.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dctx).pop(false), child: const Text('Leave it off')),
          FilledButton(onPressed: () => Navigator.of(dctx).pop(true), child: const Text('Back on')),
        ],
      ),
    );

    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    final err = await widget.svc.restoreEvent();
    if (!mounted) return;
    setState(() => _saving = false);

    messenger.showSnackBarCapped(
      err == null
          ? const SnackBar(content: Text('Back on – everyone has been told.'))
          : SnackBar(content: Text(err), backgroundColor: Colors.red),
    );
  }

  Future<void> _save({bool leave = true}) async {
    _inSave = true;
    try {
      await _saveSection(leave: leave);
    } finally {
      _inSave = false;
    }
  }

  Future<void> _saveSection({required bool leave}) async {
    final section = widget.section;

    // WHAT DONE LOOKS LIKE IS NOT ASKED ANY MORE — intake sets it and the
    // occasion's shape defaults it. But a host who says "aiming for 20" or
    // "only if 8 come" on the RSVP page has just told us: done is a
    // headcount. Only the floor's two kinds obey a floor (Outcome.floor_for),
    // so a minimum typed onto a `ready` event would otherwise be silently
    // ignored — the one direction this must never fail quietly in.
    if (section == EventSettingsSection.who &&
        _effectiveKind != 'headcount' &&
        _effectiveKind != 'amount' &&
        (_outcomeTarget.text.trim().isNotEmpty || _outcomeFloor.text.trim().isNotEmpty)) {
      _outcomeKind = 'headcount';
    }
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    final nav = EventPanel.popper(context);

    // SETTINGS-PLAN §4: chip-in needs somewhere to send the money. The owner's
    // handles go to their profile first – at once, being the account's.
    if (section == EventSettingsSection.who && _payment == 'chip_in') {
      final handleErr = await _saveHandles();
      if (!mounted) return;
      final missing = _payment == 'chip_in' && !_hasHandle;
      if (handleErr != null || missing) {
        setState(() => _saving = false);
        messenger.showSnackBarCapped(SnackBar(
          content: Text(handleErr ??
              (widget.svc.isOwner
                  ? 'Add your Venmo, Cash App or PayPal so chip-ins have somewhere to go.'
                  : "The host hasn't added a Venmo, Cash App or PayPal yet, so there's nowhere to send a chip-in."))));
        return;
      }
    }

    // "" clears a field server-side; absent leaves it alone.
    final details = <String, dynamic>{
      'start_time': _start == null ? '' : _hhmm(_start!),
      'end_time': _end == null ? '' : _hhmm(_end!),
      'location': (_place.text.trim().isEmpty && _address.text.trim().isEmpty)
          ? ''
          : {
              if (_place.text.trim().isNotEmpty) 'name': _place.text.trim(),
              if (_address.text.trim().isNotEmpty) 'address': _address.text.trim(),
              if (_addressPin != null && _addressPin!['address'] == _address.text.trim()) ...{
                'lat': _addressPin!['lat'],
                'lon': _addressPin!['lon'],
              },
            },
      'cost_per_person': _cost.text.trim().replaceAll(RegExp(r'[^0-9.]'), ''),
      // Only the CLEAR is the client's to send: a cost that is gone takes its
      // currency with it. Setting one is the server's, from the owner's locale.
      if (_cost.text.trim().isEmpty) 'cost_currency': '',
      'capacity': _capacity.text.trim(),
      if (_plusOnesTouched) 'plus_ones_max': _plusOnesMax ?? '',
      'rsvp_deadline': _clearDeadline || _deadline == null ? '' : _iso(_deadline!),
      'arrival_note': _arrival.text.trim(),
      'guest_privacy': _privacy,
      // '' clears it back to "same as the address" (blank_to_nil on the
      // server turns it into the NULL that means exactly that).
      'guest_list': _guestList,
      'photo_approval': _photoApproval,
      'check_in': _checkIn,
      'check_in_public': _checkInPublic,
      // §A: every day of the span, with only what is set; the server keeps
      // what it holds for any day past the span.
      if (_days.isNotEmpty) 'per_day': _perDayPayload(),
      'photo_drop': _photoDrop,
      'guest_photos': _guestPhotos,
      if (_memoryPublicTouched) 'memory_public': _memoryPublic,
      'chat_closed': _chatClosed,
      'reveal_at': _clearReveal || _revealAt == null ? '' : _revealAt!.toUtc().toIso8601String(),
      'list_reveal_at': _clearListReveal || _listRevealAt == null ? '' : _listRevealAt!.toUtc().toIso8601String(),
      'share_with': _shareWith,
      'open_to_ids': _shareWith == 'people' ? _openTo : const <int>[],
      'invite_policy': _invitePolicy,
      'setting': _setting,
      // '' clears the channel back to unsaid, exactly as it does for every
      // other field on this sheet. The link goes through the same door: it is
      // on Build.details_fields, and this path already bumps the announce
      // watermark — which is what makes a link that CHANGES after the invite
      // went out something the guests are told about.
      'channel': _channel,
      'join_url': _join.text.trim(),
      // '' clears it back to floating, the same way every other field on this
      // sheet clears.
      'time_zone': _timeZone,
      // SETTINGS-PLAN §4: the gate means nothing without chip-in, so it goes
      // off with it rather than lying in wait.
      'payment': _payment,
      'payment_required': _payment == 'chip_in' && _paymentRequired,
      'archetype': _archetype,
      'outcome_kind': _outcomeKind,
      'outcome_target': _outcomeTarget.text.trim(),
      'outcome_floor': _outcomeFloor.text.trim(),
    };

    if (section != null) {
      final keys = _sectionKeys[section]!;
      details.removeWhere((k, _) => !keys.contains(k));
      // UX-AUDIT-6 L2: the one question the reach page asks about the guest
      // list, answered when the host put the event on their public page.
      if (_listAskedOnPublic) details['guest_list'] = _guestList;
    }

    // GROUP-PICKS FIRST: whether the day and the place are the group's decides
    // what every write below means (a day typed while the vote is on is not
    // the event's day), so the switches land before anything else.
    String? err;
    final whenScope = section == null || section == EventSettingsSection.when;
    final whereScope = section == null || section == EventSettingsSection.where;
    final dayChanged = whenScope && _dayVote != _dayVoteAtOpen;
    final placeChanged = whereScope && _placeVote != _placeVoteAtOpen;
    // ROUND-DAY-PLAN: who picks a day that stays open – written with the
    // switch that opens it, or on its own (a vote becoming an announcement).
    final dayByChanged = whenScope && (_dayVote || _floating) && _dayBy != null && _dayBy != _dayByAtOpen;
    if (dayByChanged && !dayChanged && !placeChanged) {
      err = await widget.svc.setGroupPicks(
        dayBy: _dayBy,
        confirmVoteRemoval: (kind, votes) => confirmVoteRemoval(context, kind, votes),
      );
      if (err != null) {
        if (!mounted) return;
        setState(() => _saving = false);
        messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
        return;
      }
    }
    if (dayChanged || placeChanged) {
      if (dayChanged && !_dayVote) {
        final hasDay = _lifecycle == 'recurring'
            ? (_cadence != null && _cadence!.isNotEmpty)
            : _when != null;
        if (!hasDay) {
          setState(() => _saving = false);
          messenger.showSnackBarCapped(SnackBar(
            content: Text(_lifecycle == 'recurring' ? 'Set the rhythm first.' : 'Pick the day first.'),
          ));
          return;
        }
      }
      err = await widget.svc.setGroupPicks(
        day: dayChanged ? _dayVote : null,
        place: placeChanged ? _placeVote : null,
        dayBy: dayByChanged ? _dayBy : null,
        date: dayChanged && !_dayVote && _lifecycle != 'recurring' ? _iso(_when!) : null,
        cadence: dayChanged && !_dayVote && _lifecycle == 'recurring' ? _cadence : null,
        confirmVoteRemoval: (kind, votes) => confirmVoteRemoval(context, kind, votes),
      );
      if (err != null) {
        if (!mounted) return;
        setState(() => _saving = false);
        messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
        return;
      }
    }
    // The vote owns these while it is on; nothing below may write them.
    if (_placeVote) details.remove('location');

    // The platform's time fact (ROUNDS-PLAN §1): only what changed.
    final currentNext = widget.svc.build?['lifecycle_next']?.toString() ?? '';
    final currentCadence = widget.svc.build?['lifecycle_param']?.toString() ?? '';
    final timeSection = section == null || section == EventSettingsSection.when;
    // Leaving the group's vote, the switch above wrote the day or the rhythm
    // – and nothing else. A first meeting moved off the usual day and a last
    // day are still this page's to write (MANUAL-LIFECYCLE-AUDIT F52: TBD to
    // weekly with an October 31 first meeting saved as the plain Monday).
    if (!timeSection || _dayVote) {
      // Nothing about the date is this page's to write.
    } else if (_lifecycle == 'dated' && _when != null) {
      var declined = false;
      if (!dayChanged && _iso(_when!) != currentNext && _whenTouched) {
        // TIME-SHAPE-PLAN §1: through the one fact writer, which holds the
        // line that a day already past does not move (an event added as a
        // past one excepted) – the same rule Ask Mimi's card meets. It
        // carries a last day along with it (MULTIDAY-PLAN §1).
        final r = await widget.svc.applyFactChange(
          {'date': _iso(_when!)},
          confirmVoteRemoval: (kind, votes) => confirmVoteRemoval(context, kind, votes),
        );
        declined = r['code'] == 'declined';
        if (r['ok'] != true && !declined) {
          err = '${r['message'] ?? "Couldn't save when it happens."}';
        }
      }
      // MULTIDAY-PLAN §1: the LAST day, through set_when's "ends_on" ("" =
      // one day again) – only when it differs from what the event holds, so
      // an ordinary save writes nothing. Not after a declined move: the
      // carried end the sheet shows belongs to a date that did not happen.
      if (err == null && !declined) {
        final b = widget.svc.build;
        final currentEnd = (b != null && b.containsKey('last_day') ? b['last_day'] : b?['lifecycle_end'])?.toString() ?? '';
        final wantEnd = (_endCleared || _endsOn == null) ? '' : _iso(_endsOn!);
        if (wantEnd != currentEnd) err = await widget.svc.setWhen(endsOn: wantEnd);
      }
    } else if (_lifecycle == 'recurring') {
      final cadenceChanged = !dayChanged && _cadence != null && _cadence!.isNotEmpty && _cadence != currentCadence;
      // `currentNext` is the build from before the switch wrote the rhythm,
      // so after it only the host's own pick counts.
      final nextChanged = _backToUsual || (_when != null && _whenTouched && (dayChanged || _iso(_when!) != currentNext));
      final currentEnd = widget.svc.build?['lifecycle_end']?.toString() ?? '';
      final endChanged =
          _endCleared ? currentEnd.isNotEmpty : (_endsOn != null && _iso(_endsOn!) != currentEnd);
      if (cadenceChanged || nextChanged || endChanged) {
        err = await widget.svc.setWhen(
          cadence: cadenceChanged ? _cadence : null,
          nextDate: _backToUsual ? '' : (nextChanged ? _iso(_when!) : null),
          endsOn: endChanged ? (_endCleared ? '' : _iso(_endsOn!)) : null,
        );
      }
    }
    // WALK-LOG Journey 31: a refused day used to stop the save here, before
    // the start time below was ever sent – the panel still showed "Starts ·
    // 5:00 PM" and Save published a trip with no time. The rest of the page
    // still saves; the day's refusal is said after it.
    final whenErr = err;
    err = null;

    if (timeSection && _hasEpochs && _lifecycle == 'recurring') details['round_reset'] = _roundReset;
    if (details.isNotEmpty) err = await widget.svc.setEventDetails(details);
    err ??= whenErr;
    final rsvpSection = section == null || section == EventSettingsSection.who;
    if (err == null && rsvpSection && _rsvpClosed != (widget.svc.eventDetails['rsvp_closed'] == true)) {
      err = _rsvpClosed ? await widget.svc.rsvpClose() : await widget.svc.rsvpOpen();
    }

    if (!mounted) return;
    setState(() => _saving = false);
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: Colors.red));
      return;
    }

    // ONE-PANEL-PLAN §4: IN THE PANEL THIS WAITS FOR SAVE. The server held
    // it (the page and every row already show it), so nothing has happened
    // that guests could be told about or the plan could follow – Save runs
    // those moments for the whole of the host's changes at once
    // (`afterDraftPublish`). The page goes back without a "Saved": the
    // panel's Save is the one that saves.
    if (_waitsForSave) {
      if (leave) nav();
      return;
    }

    // THE PLAN FOLLOWS THE EVENT, and this runs BEFORE the announce on
    // purpose: get the page right, then tell people about it. Both say
    // nothing at all when there is nothing owed, so an ordinary save is
    // unchanged by either.
    await askToMovePlan(context, widget.svc);
    if (!mounted) return;
    // WALK (Sep 23 2026): the event's own words, before anybody is told.
    await askToUpdateWords(context, widget.svc);
    if (!mounted) return;

    // ANNOUNCE-PLAN §1: before the sheet closes, and only when the save
    // actually moved something a guest has to act on. `_askToTell` says
    // nothing at all when nothing is owed, so an ordinary save is unchanged.
    if (widget.svc.pendingAnnounce != null) {
      await _askToTell();
      if (!mounted) return;
      if (leave) nav();
      return;
    }

    // A choice that applied as it was tapped says nothing: the chip moving
    // IS the confirmation. A page that was saved goes back and says so.
    if (!leave) return;
    nav();
    messenger.showSnackBarCapped(const SnackBar(content: Text('Saved')));
  }

  // A called-off event says so before anything else.
  List<Widget> _bannerSection() => <Widget>[
            // ANNOUNCE-PLAN §3: a called-off event says so before anything
            // else on this sheet — every field below it is about an event
            // that is not currently happening.
            if (widget.svc.isCancelled) ...[
              // One card on the event's own surface — a pale red box would
              // put the event's muted ink on a ground it was never picked
              // for. The red stays where it means something: the icon and
              // the line that says so.
              EventPanelCard(
                divided: false,
                padding: const EdgeInsets.all(14),
                children: [
                  Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(color: eventPanelGround(_t, house: context.house), shape: BoxShape.circle),
                          child: Icon(Icons.event_busy, size: 18, color: Colors.red.shade700),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            'This event is called off',
                            style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: Colors.red.shade700),
                          ),
                        ),
                      ],
                    ),
                    if (widget.svc.cancelledReason != null) ...[
                      const SizedBox(height: 8),
                      Text(widget.svc.cancelledReason!, style: TextStyle(fontSize: MimiType.body, color: _t.text)),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      'Everyone on it was sent the news, and nothing was lost – the answers, the chat and the guest list are all still here.',
                      style: TextStyle(fontSize: MimiType.caption, color: _muted),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: _saving ? null : _putItBackOn,
                      style: _pillStyle(_t),
                      icon: const Icon(Icons.undo, size: 16),
                      label: const Text('Put it back on', style: TextStyle(fontSize: MimiType.caption)),
                    ),
                  ],
                ),
                ],
              ),
              const SizedBox(height: 14),
            ],
      ];

  // GROUP-PICKS — the two switches. Each is the EVENT fact, written through
  // `set_group_picks` on Save; the platform puts the vote on the page (or
  // takes its own back). Only shapes that have a day to decide are offered
  // the day switch — which, since `goal` went (UX-AUDIT-9, Sep 20 2026), is
  // every shape but an always-on event, and that one counts to nothing.
  List<Widget> _dayVoteSwitch() {
    if (!(_dayVoteAtOpen || _lifecycle == 'dated' || _lifecycle == 'recurring' || _lifecycle.isEmpty)) {
      return const [];
    }
    // TIME-SHAPE-PLAN §3: an event that has had its day handing the next one
    // to the group is a new occasion – "Run it again, day to be picked" below.
    if (!_dayVoteAtOpen && _shapeOpts?.isCopy('tbd') == true) return const [];
    // ROUND-DAY-PLAN: a series whose day changes each round has its own
    // "who sets it" choice under the rhythm – the day is never left open
    // for the whole series.
    if (_floating) return const [];
    final night = _tbdTarget == 'recurring';
    final announcing = _dayVote && _dayBy == 'host';
    return [
      EventPanelCard(children: [
      EventPanelSwitchRow(
        title: night ? 'Let the group pick the night' : 'Let the group pick the day',
        subtitle: _dayVote && !announcing
            ? 'Everyone votes on the page and you lock one in. Reminders and the calendar file wait for it.'
            : (_dayVoteAtOpen
                ? (night ? 'Set the rhythm below to decide it yourself.' : 'Pick the day below to decide it yourself.')
                : 'A vote goes at the top of the page.'),
        value: _dayVote && !announcing,
        onChanged: _saving
            ? null
            : (v) => setState(() {
                  _dayVote = v;
                  if (v) _dayBy = 'guests';
                }),
      ),
      // ROUND-DAY-PLAN §2: the other way a date is left open – the host
      // announces it. No vote goes on the page.
      if (!night)
        EventPanelSwitchRow(
          title: 'Date to be announced',
          subtitle: announcing
              ? "Guests can say they're in now. When you set the date, everyone hears it – and anyone who said yes is asked if it still works."
              : "You'll set the date yourself later – nobody votes.",
          value: announcing,
          onChanged: _saving
              ? null
              : (v) => setState(() {
                    _dayVote = v;
                    if (v) _dayBy = 'host';
                  }),
        ),
      ]),
      const SizedBox(height: 12),
    ];
  }

  /// ROUND-DAY-PLAN: a series whose day changes each round.
  bool get _floating => _lifecycle == 'recurring' && CadencePicker.floating(_cadence);

  /// "week" or "month" – what one round of it is called.
  String get _roundNoun => _cadence == 'monthly:any' ? 'month' : 'week';

  /// The open round's day by its own window ("November's day" – walk,
  /// Journey 16), from the server; "this month's day" until it says.
  String get _roundDay {
    final s = widget.svc.build?['round_day']?.toString() ?? '';
    return s.isNotEmpty ? s : "this $_roundNoun's day";
  }

  /// Who sets each round's day on a series whose day changes.
  List<Widget> _roundDayBy() => [
        const SizedBox(height: 8),
        EventPanelSection("Who sets each $_roundNoun's day"),
        EventPanelChoice<String>(
          question: "Who sets each $_roundNoun's day",
          value: _dayBy ?? 'host',
          options: [
            PanelOption('host', "I'll announce it",
                meaning: "Set it when you know and everyone hears the day. A $_roundNoun with no day set is marked as not happening – nobody is told."),
            PanelOption('guests', 'Everyone votes',
                meaning: "A vote goes on the event each $_roundNoun with the days that are left – you lock the winner in, and everyone hears the day."),
          ],
          onChanged: _saving ? null : (v) => setState(() => _dayBy = v),
        ),
        const SizedBox(height: 8),
      ];

  /// ROUND-DAY-PLAN §1: one of them is off – the static door beside Ask
  /// Mimi's card. Any host, on a series that is not called off as a whole.
  List<Widget> _callOffOne() {
    final off = widget.svc.build?['off_dates'];
    final days = [
      for (final d in (off is List ? off : const []))
        if (DateTime.tryParse('$d') != null) _prettyDay(DateTime.parse('$d')),
    ];
    return [
      const SizedBox(height: 10),
      EventPanelCard(children: [
        EventPanelRow(
          key: const ValueKey('when-call-off-one'),
          icon: Icons.event_busy_outlined,
          title: 'Call off one of them',
          subtitle: days.isEmpty
              ? 'For a night that is not happening while the series carries on – everyone on it is told.'
              : 'Off: ${days.join(', ')}.',
          onTap: _saving
              ? null
              : () async {
                  final done = await showRoundOffSheet(context, widget.svc);
                  // The next one is the day after the one called off now.
                  if (done == true && mounted) {
                    setState(() => _when = _whenAtOpen = DateTime.tryParse(widget.svc.build?['lifecycle_next']?.toString() ?? ''));
                  }
                },
        ),
      ]),
    ];
  }

  List<Widget> _placeVoteSwitch() => [
        const SizedBox(height: 8),
        EventPanelCard(children: [
          EventPanelSwitchRow(
            title: 'Let the group pick the place',
            subtitle: _placeVote
                ? 'Everyone suggests places and votes on the page, and you lock one in.'
                : 'A vote goes at the top of the page.',
            value: _placeVote,
            onChanged: _saving ? null : (v) => setState(() => _placeVote = v),
          ),
        ]),
      ];

  // KIND OF EVENT (TIME-SHAPE-PLAN §3) — what it is, and only the moves the
  // server allows (`shape_options`): the ones that change THIS event, then
  // the ones that are a new occasion and make a copy. "The group picks" is
  // the switch below it, as before. Shape moves and copies are the owner's;
  // a co-host sees what the event is.
  List<Widget> _kindOfEvent() {
    final o = _shapeOpts;
    final current = o?.shape ?? (widget.svc.build?['lifecycle']?.toString() ?? '');
    final owner = widget.svc.isOwner;
    final inPlace = [
      if (o != null && owner)
        for (final s in kTimeShapes)
          if (o.changesInPlace(s)) s,
    ];
    final copies = [
      if (o != null && owner)
        for (final s in kTimeShapes)
          if (o.isCopy(s)) s,
    ];
    final next = widget.svc.build?['lifecycle_next']?.toString() ?? '';
    final canEnd = o != null &&
        owner &&
        current == 'recurring' &&
        widget.svc.build?['ended'] != true &&
        next.length >= 10;

    return [
      // SETTINGS-PLAN §3: not "Kind of event" – that is What it is now, and
      // two things called "kind" in one Settings was the confusion.
      const EventPanelSection('How often'),
      EventPanelCard(
        children: [
          EventPanelRow(
            icon: shapeIcon(current),
            title: shapeTitle(current),
            subtitle: o == null ? (_shapeLoading ? 'Checking what it can become…' : null) : _shapeStatus(o),
          ),
          for (final s in inPlace)
            EventPanelRow(
              icon: shapeIcon(s),
              title: changeShapeLabel(s),
              subtitle: _changeLine(o!, s),
              onTap: _saving ? null : () => _changeShape(s),
            ),
          if (canEnd)
            EventPanelRow(
              icon: Icons.last_page,
              title: 'Make the next one the last',
              subtitle: 'The series ends after ${longDay(next)} – its memories stay, and a later last day brings it back.',
              onTap: _saving ? null : _lastOneIsNext,
            ),
        ],
      ),
      if (copies.isNotEmpty) ...[
        const SizedBox(height: 14),
        const EventPanelSection('As a new event'),
        EventPanelCard(
          children: [
            for (final s in copies)
              EventPanelRow(
                icon: Icons.copy_all_outlined,
                title: copyShapeLabel(s),
                onTap: _saving ? null : () => _runItAgain(shape: s),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'A different kind of occasion gets its own event, so this one and its memories stay as they are.',
          style: TextStyle(fontSize: MimiType.caption, color: _muted),
        ),
      ],
      const SizedBox(height: 16),
    ];
  }

  /// The line under the current shape: its day, its rhythm, whether it is
  /// over, and whether it is still free to change.
  String? _shapeStatus(ShapeOptions o) {
    final b = widget.svc.build;
    final next = _shownNext;
    final end = b?['lifecycle_end']?.toString() ?? '';
    final label = b?['lifecycle_label']?.toString() ?? '';
    // MULTIDAY-PLAN §2: the server's own range words for a several-day event –
    // about the SAVED day, so not once another one has been picked here.
    final range = _whenTouched ? '' : b?['range_label']?.toString() ?? '';
    final day = range.isNotEmpty ? range : (next.isEmpty ? '' : longDay(next));
    final parts = <String>[
      if (o.shape == 'dated' && next.isNotEmpty)
        // A range already carries a dash; a second one would read as a
        // third date.
        o.dayPassed ? (range.isNotEmpty ? '$day · already happened' : '$day – already happened') : day,
      if (o.shape == 'recurring' && label.isNotEmpty) label,
      if (o.shape == 'recurring' && b?['ended'] == true) end.isNotEmpty ? 'ended ${longDay(end)}' : 'ended',
      if (o.fresh) 'nobody has been told yet, so it can still change',
    ];
    if (parts.isEmpty) return null;
    final line = parts.join(' · ');
    return line[0].toUpperCase() + line.substring(1);
  }

  /// What a move in place keeps, said before the host taps it. The confirm
  /// that follows is the server's own words.
  String? _changeLine(ShapeOptions o, String to) {
    if (o.move(to) != 'in_place' || to != 'recurring') return null;
    final day = _shownNext;
    if (day.isEmpty) return 'Same event, same people – one memory that grows.';
    return o.over
        ? 'Same people, one memory that grows – ${longDay(day)} becomes the first round.'
        : 'Same people, one memory that grows – ${longDay(day)} is the first one.';
  }

  /// The date control of a one-day event whose day has passed: the two ways
  /// to go again, instead of a picker that would erase the day.
  List<Widget> _pastDayChoices() {
    if (_shapeOpts == null && _shapeLoading) {
      return const [LinearProgressIndicator(minHeight: 2), SizedBox(height: 14)];
    }
    final day = widget.svc.build?['lifecycle_next']?.toString() ?? '';
    // A weekend away that is over names its whole range (MULTIDAY-PLAN §2).
    final range = widget.svc.build?['range_label']?.toString() ?? '';
    final owner = widget.svc.isOwner;
    final canRepeat = owner && _shapeOpts?.move('recurring') == 'in_place';
    return [
      Text(
        day.isEmpty
            ? 'The day already happened.'
            : '${range.isNotEmpty ? range : longDay(day)} already happened.',
        style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w600, color: _t.text),
      ),
      const SizedBox(height: 4),
      Text(
        'Its date stays what its memories are about. To go again, run it again on a new day – or make it a regular thing, and this day becomes the first round.',
        style: TextStyle(fontSize: MimiType.caption, color: _muted),
      ),
      const SizedBox(height: 10),
      if (owner)
        EventPanelCard(children: [
          EventPanelRow(
            icon: Icons.copy_all_outlined,
            title: 'Run it again',
            subtitle: 'A new event on a new day – this one stays as it was.',
            onTap: _saving ? null : () => _runItAgain(shape: 'dated'),
          ),
          if (canRepeat)
            EventPanelRow(
              icon: Icons.event_repeat_outlined,
              title: 'Make it repeat',
              subtitle: 'This day becomes the first round.',
              onTap: _saving ? null : () => _changeShape('recurring'),
            ),
        ])
      else
        Text(
          'The host who made the event can run it again or make it repeat.',
          style: TextStyle(fontSize: MimiType.caption, color: _muted),
        ),
      const SizedBox(height: 14),
    ];
  }

  /// MULTIDAY-PLAN §1 — a dated event's LAST DAY: set it, change it, or make
  /// it one day again. The same chip pair a series has for its end ("Set a
  /// last day" / "Keep going"), because it is the same column and the same
  /// kind of question: until when.
  List<Widget> _lastDayRow() {
    final has = _endsOn != null && !_endCleared;
    final first = _when;
    final days = has && first != null ? _dayCount(first, _endsOn!) + 1 : 1;
    return [
      EventPanelRow(
        key: const ValueKey('when-last-day'),
        icon: Icons.last_page,
        title: has ? 'Last day · ${_prettyDay(_endsOn!)}' : 'Last day · Just one day',
        subtitle: has && first != null
            ? 'Runs $days days, ${_prettyDay(first)} – ${_prettyDay(_endsOn!)}. It stays on everyone\'s home until the last day is over, and moving the first day moves the last one with it.'
            : 'For a trip, a festival or a long weekend. Give it a last day and it stays on everyone\'s home every day it runs.',
        // Counted from the first day, so it waits for one.
        onTap: _saving || first == null ? null : _pickLastDay,
        trailing: has ? _clearButton('Just one day', _saving ? null : () => setState(() => _endCleared = true)) : null,
      ),
    ];
  }

  /// The ✕ on a value row: takes the answer back to none.
  Widget _clearButton(String tooltip, VoidCallback? onPressed) =>
      EventPanelCircleButton(icon: Icons.close, tooltip: tooltip, size: 30, onPressed: onPressed);

  // WHEN — the date or rhythm, the rounds, the time.
  List<Widget> _whenSection() => <Widget>[
            // A past event is one day (or a run of them) that happened: no
            // other kind, no vote on it.
            if (!_retro) ...[
              ..._kindOfEvent(),
              ..._dayVoteSwitch(),
            ],
            // THE DEADLINE CHIPS WERE HERE and went with the `goal` shape
            // (UX-AUDIT-9, Sep 20 2026). Their own help text is the argument
            // for the removal, read back: "clearing it takes those away and
            // the target stands on its own" — no countdown, no place on the
            // date rail, no calendar file. That is not an event anybody can
            // turn up to. The target itself is untouched and still lives
            // below under "What done looks like"; what a fundraiser gets now
            // is the ordinary date control every other event has.
            if (!_dayVote && (_lifecycle == 'dated' || _lifecycle == 'recurring')) ...[
              if (_lifecycle == 'recurring') ...[
                // THE RHYTHM: the picker while it has no answer or the host
                // asked to change it; otherwise a value row (pattern 3).
                if (_cadenceOpen || _cadence == null || _cadence!.isEmpty)
                  CadencePicker(
                    value: _cadence,
                    enabled: !_saving,
                    onChanged: (v) => setState(() {
                      _cadence = v ?? _cadence;
                      if (_floating) _dayBy ??= 'host';
                    }),
                  )
                else
                  EventPanelCard(children: [
                    EventPanelRow(
                      key: const ValueKey('when-change-rhythm'),
                      icon: Icons.event_repeat_outlined,
                      title: 'Rhythm',
                      subtitle: '${widget.svc.build?['lifecycle_label'] ?? 'Change the rhythm'}',
                      onTap: _saving ? null : () => setState(() => _cadenceOpen = true),
                    ),
                  ]),
                if (_floating) ..._roundDayBy(),
                const SizedBox(height: 8),
              ],
              if (_dayLocked)
                ..._pastDayChoices()
              else ...[
              // THE DAY, THE LAST DAY, THE END: value rows in one card, each
              // with its answer and a ✕ to take it back.
              EventPanelCard(children: [
                EventPanelRow(
                  key: const ValueKey('when-date'),
                  icon: Icons.event_outlined,
                  title: _backToUsual
                      ? 'Back to the usual day'
                      : _when == null
                          ? (_floating
                              ? 'Set $_roundDay'
                              : (_lifecycle == 'recurring' ? 'Set the next one' : 'Pick the date'))
                          : (_lifecycle == 'recurring' ? 'Next · ${_prettyDay(_when!)}' : 'Date · ${_prettyDay(_when!)}'),
                  subtitle: _floating
                      ? "There's no usual day – this one's day is the one you set, and reminders and the calendar file follow it."
                      : _lifecycle == 'recurring'
                      ? (_moved
                          ? 'This one was moved off the usual day. Reminders, the calendar file and the reset follow it.'
                          : 'Moving one meeting leaves the rhythm alone – reminders, the calendar file and the reset follow the date you pick.')
                      : _retro
                      ? 'The day it happened – your memories are filed under it.'
                      : 'Reminders count down again from a moved date.',
                  onTap: _saving ? null : _pickWhen,
                ),
                if (_lifecycle == 'recurring' && !_floating && (_moved || (_when != null && !_backToUsual)))
                  EventPanelRow(
                    key: const ValueKey('when-usual-day'),
                    icon: Icons.undo,
                    title: 'Usual day',
                    subtitle: 'Put this one back on the rhythm.',
                    onTap: _saving || _backToUsual ? null : () => setState(() => _backToUsual = true),
                  ),
                if (_lifecycle == 'dated') ..._lastDayRow(),
                // SERIES-END: a repeat that stops. Beside the rhythm rather
                // than inside the picker, because it is a different question:
                // the picker says how often, this says until when.
                if (_lifecycle == 'recurring')
                  EventPanelRow(
                    key: const ValueKey('when-series-end'),
                    icon: Icons.event_busy_outlined,
                    title: _endsOn == null || _endCleared ? 'Last one · Keeps going' : 'Last one · Until ${_prettyDay(_endsOn!)}',
                    subtitle:
                        // SERIES-END, extended: a series that already ended can
                        // be given a later last day or kept going, and it comes
                        // back.
                        _endsOn != null && !_endCleared && widget.svc.build?['ended'] == true &&
                                _iso(_endsOn!) == (widget.svc.build?['lifecycle_end']?.toString() ?? '')
                            ? 'It ended on ${_prettyDay(_endsOn!)}. Pick a later last day or keep it going – it comes back to your home and its memories keep growing.'
                            : _endsOn != null && !_endCleared
                            ? 'The last one is on or before this day. After it the event folds into your past events – nothing is deleted.'
                            : 'Runs until you call it off. Give it a last day if the series has an end in sight.',
                    onTap: _saving ? null : _pickEnd,
                    trailing: _endsOn != null && !_endCleared
                        ? _clearButton('Keep going', _saving ? null : () => setState(() => _endCleared = true))
                        : null,
                  ),
              ]),
              if (_lifecycle == 'recurring' && widget.svc.build?['cancelled'] != true && widget.svc.build?['lifecycle'] == 'recurring')
                ..._callOffOne(),
              ],
              if (_lifecycle == 'recurring' && _hasEpochs) ...[
                const SizedBox(height: 12),
                const EventPanelSection('Rounds'),
                // Long answers, so a value row that opens the two (pattern 3).
                EventPanelChoice<String>(
                  question: 'When a round ends',
                  rowKey: const ValueKey('when-rounds'),
                  value: _roundReset == 'manual' ? 'manual' : 'next_day',
                  options: const [
                    PanelOption('next_day', 'Resets the morning after',
                        meaning: "Each round's entries are archived and the event opens fresh for the next one; the roster and anything durable stay put."),
                    PanelOption('manual', 'Only when I start the next round',
                        meaning: 'Nothing is archived until you tap Start next round on the event.'),
                  ],
                  onChanged: _saving ? null : (v) => setState(() => _roundReset = v),
                ),
              ],
              const SizedBox(height: 14),
            ],
            // No clock on a past event: the day is what its memory is filed by.
            if (!_retro) ...[
            const EventPanelSection('Time'),
            // Value rows (pattern 3): the start, and once there is one, the
            // end – each with its ✕.
            EventPanelCard(children: [
              EventPanelRow(
                key: const ValueKey('when-start-time'),
                icon: Icons.schedule,
                title: _start == null ? 'Start time · Not set' : 'Starts · ${_start!.format(context)}',
                onTap: _saving ? null : () => _pickTime(true),
                trailing: _start == null
                    ? null
                    : _clearButton('Clear time', _saving ? null : () => setState(() { _start = null; _end = null; })),
              ),
              if (_start != null)
                EventPanelRow(
                  key: const ValueKey('when-end-time'),
                  icon: Icons.schedule_outlined,
                  title: _end == null ? 'End time · Not set' : 'Ends · ${_end!.format(context)}',
                  onTap: _saving ? null : () => _pickTime(false),
                  trailing: _end == null ? null : _clearButton('No end time', _saving ? null : () => setState(() => _end = null)),
                ),
            ]),
            const SizedBox(height: 12),
            ],
            // The host's own calendar. Guests get "Add to calendar" on the
            // event itself; this is the date's business, not People's.
            if (widget.svc.icsUrl != null && !_retro) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: _linkStyle(_t),
                  onPressed: () => openExternalUrl(widget.svc.icsUrl!),
                  icon: const Icon(Icons.event_available_outlined, size: 18),
                  label: const Text('Add to your calendar'),
                ),
              ),
            ],
      ];

  // WHERE — in person or online, the place, getting in.
  List<Widget> _whereSection() => <Widget>[
            // VIRTUAL-PLAN §1. The channel decides what the rest of this
            // block should ask for, so it comes first. An event that has not
            // declared one keeps every field it always had.
            const EventPanelSection('How people get there'),
            // THE ONE SWITCH (pattern 3). "Not said" stays an answer: an event
            // that never declared keeps every field it always had.
            EventPanelChoice<String>(
              question: 'How people get there',
              value: _channel.isEmpty ? null : _channel,
              clearLabel: 'Not said',
              onClear: () => setState(() => _channel = ''),
              options: const [
                PanelOption('in_person', 'In person', key: ValueKey('where-channel-in_person')),
                PanelOption('virtual', 'Online', key: ValueKey('where-channel-virtual')),
                PanelOption('hybrid', 'Both', meaning: 'A place and a link – the RSVP asks each guest which way they are coming.', key: ValueKey('where-channel-hybrid')),
              ],
              onChanged: _saving
                  ? null
                  : (v) => setState(() {
                        _channel = v;
                        // Clear what the new answer cannot mean, the same
                        // rule the create sheet follows: a street left
                        // behind on an online event still gets announced,
                        // geocoded and put in the calendar file.
                        if (_channel == 'virtual') {
                          _place.clear();
                          _address.clear();
                          _arrival.clear();
                          _setting = 'unknown';
                        }
                        if (_channel == 'in_person') {
                          _join.clear();
                          // Back in a room, back to the wall clock.
                          _timeZone = '';
                        }
                        // An event people join on a link is the one shape
                        // a floating time cannot describe, so it arrives
                        // with the host's own zone already filled in —
                        // stated on the row below, and one tap to clear.
                        if ((_channel == 'virtual' || _channel == 'hybrid') && _timeZone.isEmpty) {
                          _timeZone = DeviceLocale.ianaTimezone() ?? '';
                        }
                      }),
            ),
            if (_channel == 'virtual' || _channel == 'hybrid') ...[
              const SizedBox(height: 8),
              TextField(
                controller: _join,
                enabled: !_saving,
                decoration: const InputDecoration(
                  labelText: 'Joining link',
                  hintText: 'Zoom, Meet, Discord – wherever people join',
                  // The FLOOR, in the host's language. It is not a switch, so
                  // it is stated rather than offered: a link leak is worse
                  // than an address leak, because a stranger is in the room
                  // instantly and, on a recurring event, forever.
                  helperText: 'Only people who have answered see this – and never before you reveal the details.',
                  helperMaxLines: 2,
                  isDense: true,
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.videocam_outlined, size: 18),
                ),
              ),
              ..._callRows(),
              const SizedBox(height: 8),
              // THE EVENT'S OWN CLOCK, said in a sentence with one button. It
              // fills itself with the host's zone where the device can name it
              // (picking Online, above), and it is the host's to change: a class
              // run for another city keeps that city's time, and a device that
              // cannot name its zone picks it here. Walk, Oct 9 2026 (F13): a
              // browser dropped the zone, nothing could set one, and London,
              // Los Angeles and New York each read 4 PM as their own – three
              // different classes. Each guest's page already shows the time in
              // their own clock beside the host's (`viewerWhen`).
              Row(
                children: [
                  Icon(Icons.schedule, size: 16, color: _muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _timeZone.isEmpty
                          ? 'Times are local – 6pm means 6pm wherever each person is.'
                          : 'Times are ${zoneCity(_timeZone)} time – each guest sees their own too, and calendars convert.',
                      style: TextStyle(fontSize: MimiType.caption, color: _muted),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('where-zone'),
                    style: _linkStyle(_t),
                    onPressed: _saving ? null : _pickZone,
                    child: Text(
                      _timeZone.isEmpty ? 'Set a zone' : 'Change',
                      style: const TextStyle(fontSize: MimiType.caption),
                    ),
                  ),
                ],
              ),
            ],
            // Nobody votes on where a past event was.
            if (_channel != 'virtual' && !_retro) ..._placeVoteSwitch(),
            if (_channel != 'virtual' && !_placeVote) ...[
            const SizedBox(height: 8),
            // YOUR PLACES (owner, Sep 26 2026): one tap fills the name, the
            // street and how to get in; Save still saves the page.
            if (widget.places != null) _savedPlaceChips(widget.places!),
            TextField(
              controller: _place,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Where',
                hintText: "University Center, Sam's place…",
                isDense: true,
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.place_outlined, size: 18),
              ),
            ),
            const SizedBox(height: 8),
            // OPTIONAL THINGS STAY CLOSED UNTIL USED (pattern 4): the street and
            // how to get in are "Add …" rows until asked for, open once they
            // hold something.
            if (!_addressOpen && _address.text.trim().isEmpty && !_arrivalOpen && _arrival.text.trim().isEmpty)
              EventPanelCard(children: [
                EventPanelRow.add(
                  key: const ValueKey('where-add-address'),
                  icon: Icons.map_outlined,
                  title: 'Add the address',
                  subtitle: 'Guests get a map and directions',
                  onTap: _saving ? null : () => setState(() => _addressOpen = true),
                ),
                EventPanelRow.add(
                  key: const ValueKey('where-add-getting-in'),
                  icon: Icons.vpn_key_outlined,
                  title: 'Add how to get in',
                  subtitle: 'A door, a gate code, the wifi, parking',
                  onTap: _saving ? null : () => setState(() => _arrivalOpen = true),
                ),
              ])
            else ...[
            if (!_addressOpen && _address.text.trim().isEmpty)
              EventPanelCard(children: [
                EventPanelRow.add(
                  key: const ValueKey('where-add-address'),
                  icon: Icons.map_outlined,
                  title: 'Add the address',
                  subtitle: 'Guests get a map and directions',
                  onTap: _saving ? null : () => setState(() => _addressOpen = true),
                ),
              ])
            else
            // THE ADDRESS SEARCHES: recent streets first, then real places.
            AddressSearchField(
              controller: _address,
              enabled: !_saving,
              label: 'Address',
              search: widget.svc.searchPlaces,
              recent: widget.places?.recentPlaces ?? const [],
              onPicked: (r, how) => setState(() {
                _addressPin = {'lat': r['lat'], 'lon': r['lon'], 'address': _address.text.trim()};
                final n = '${r['name'] ?? ''}'.trim();
                // Only a named place's name (WALK-LOG Journey 31: picking a
                // street address put the street into the place's name).
                if (r['poi'] == true && _place.text.trim().isEmpty && n.isNotEmpty && n != _address.text.trim()) _place.text = n;
              }),
            ),
            const SizedBox(height: 8),
            if (!_arrivalOpen && _arrival.text.trim().isEmpty)
              EventPanelCard(children: [
                EventPanelRow.add(
                  key: const ValueKey('where-add-getting-in'),
                  icon: Icons.vpn_key_outlined,
                  title: 'Add how to get in',
                  subtitle: 'A door, a gate code, the wifi, parking',
                  onTap: _saving ? null : () => setState(() => _arrivalOpen = true),
                ),
              ])
            else
            TextField(
              controller: _arrival,
              enabled: !_saving,
              maxLines: 3,
              minLines: 2,
              maxLength: 400,
              decoration: const InputDecoration(
                labelText: 'Getting in (optional)',
                hintText: 'Wifi password, gate code, which door, where to park…',
                helperText: 'Shown to the same people who can see the address, and no earlier.',
                helperMaxLines: 2,
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            ],
            // SAVE TO MY PLACES – from the Where sheet the setup chips used to
            // open (pattern 8: the editor that stays gains what the other
            // had). Saving a place is the host's own list, not the page, so
            // it writes at once.
            if (_canSaveToMyPlaces) ...[
              const SizedBox(height: 8),
              EventPanelCard(children: [
                EventPanelRow(
                  key: const ValueKey('where-save-to-mine'),
                  icon: Icons.bookmark_add_outlined,
                  title: 'Save to my places',
                  subtitle: 'One tap to use it on your next event',
                  onTap: _saving || _savingPlace ? null : _saveToMyPlaces,
                  trailing: _savingPlace
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : null,
                ),
              ]),
            ],
            ],
            // The weather question, for somewhere people go. Under the place
            // rather than between the channel and it (WALK-LOG Journey 31):
            // its note changes height with the answer, and above the fields
            // it moved them under the pointer.
            if (_inPerson && !_retro) ..._weatherSection(),
      ];

  /// A place worth offering to keep: named, and not already one of theirs.
  bool get _canSaveToMyPlaces {
    final places = widget.places;
    final name = _place.text.trim();
    if (places == null || name.isEmpty || _channel == 'virtual') return false;
    final address = _address.text.trim();
    return !places.places.any((p) =>
        '${p['name'] ?? ''}'.trim().toLowerCase() == name.toLowerCase() &&
        '${p['address'] ?? ''}'.trim().toLowerCase() == address.toLowerCase());
  }

  bool _savingPlace = false;

  Future<void> _saveToMyPlaces() async {
    final places = widget.places;
    if (places == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final name = _place.text.trim();
    final address = _address.text.trim();
    final pin = _addressPin != null && _addressPin!['address'] == address ? _addressPin : null;
    setState(() => _savingPlace = true);
    final err = await places.savePlace({
      'name': name,
      if (address.isNotEmpty) 'address': address,
      if (pin != null) 'lat': pin['lat'],
      if (pin != null) 'lon': pin['lon'],
      if (_arrival.text.trim().isNotEmpty) 'arrival_note': _arrival.text.trim(),
    });
    if (!mounted) return;
    setState(() => _savingPlace = false);
    messenger?.showSnackBarCapped(SnackBar(content: Text(err ?? 'Saved to your places.')));
  }

  /// Somewhere people go: said in person (or both), or – on an event that
  /// never said – it has a place or the group is picking one.
  bool get _inPerson =>
      _channel == 'in_person' ||
      _channel == 'hybrid' ||
      (_channel.isEmpty && (_placeVote || _place.text.trim().isNotEmpty || _address.text.trim().isNotEmpty));

  // RSVPS AND SPOTS — capacity, plus-ones, the deadline, open or closed. (The
  // cost moved to What it is, beside chip-in; check-in and the goal have
  // their own rows – SETTINGS-PLAN §3.)
  List<Widget> _rsvpsSection() => <Widget>[
            const SizedBox(height: 4),
            if (!_spotsOpen && _capacity.text.trim().isEmpty)
              EventPanelCard(children: [
                EventPanelRow.add(
                  key: const ValueKey('who-set-limit'),
                  icon: Icons.event_seat_outlined,
                  title: 'Add a limit on spots',
                  subtitle: 'No limit now',
                  onTap: _saving ? null : () => setState(() => _spotsOpen = true),
                ),
              ])
            else
            TextField(
              controller: _capacity,
              enabled: !_saving,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Spots (capacity)',
                hintText: 'No limit',
                // UX-AUDIT-8 M3: SAY WHICH SPOTS. Every number the platform
                // derives about size comes from RSVP rows, and a host has no
                // row unless they think to make one - so "Spots" meant
                // seats-in-the-room to one host and seats-for-guests to the
                // next, and the platform never stated its own reading. A
                // table booked for 12 with 12 spots set fills at twelve guests
                // and seats fourteen, because the host is bringing their
                // partner. One line, on the field where the decision is made.
                helperText: "Guests only – you aren't counted until you answer",
                helperMaxLines: 3,
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            // DAYS-AND-SLOTS-PLAN §A2: a day's own limit, on the days the host
            // gives one. Read only while the RSVP asks which days – without
            // the question everyone comes every day, and the event's number
            // above is the one that means anything.
            if (_days.isNotEmpty) ...[
              const SizedBox(height: 18),
              const EventPanelSection("Each day's limit"),
              EventPanelCard(children: [
                for (final d in _days)
                  EventPanelRow(
                    key: ValueKey('who-day-limit-${d['n']}'),
                    icon: Icons.today_outlined,
                    title: '${d['label']} · ${_dayCap[(d['n'] as num).toInt()] == null ? 'No limit of its own' : 'Up to ${_dayCap[(d['n'] as num).toInt()]}'}',
                    subtitle: _daysAsked ? null : "Counts once your RSVP asks which days they're coming",
                    onTap: _saving ? null : () => _pickDayLimit(d),
                  ),
              ]),
            ],
            const SizedBox(height: 12),
            // ONE CARD for the rest of the RSVP's rules: plus-ones and the
            // deadline as value rows, answers open or closed as a switch.
            EventPanelCard(
              children: [
                EventPanelRow(
                  key: const ValueKey('who-plus-ones'),
                  icon: Icons.person_add_alt_outlined,
                  title: 'Plus-ones · ${_plusOnesChoices.firstWhere((c) => c.$1 == _plusOnesMax, orElse: () => _plusOnesChoices.first).$2}',
                  onTap: _saving ? null : _pickPlusOnes,
                ),
                EventPanelRow(
                  key: const ValueKey('who-deadline'),
                  icon: Icons.event_busy_outlined,
                  title: (_deadline == null || _clearDeadline)
                      ? 'RSVP deadline · None'
                      : 'RSVPs close · ${_deadline!.month}/${_deadline!.day}',
                  onTap: _saving ? null : _pickDeadline,
                  trailing: _deadline != null && !_clearDeadline
                      ? _clearButton('No deadline', _saving ? null : () => setState(() => _clearDeadline = true))
                      : null,
                ),
                // Once the event itself has closed answers, the switch would do
                // nothing – so it is a line that says why instead (note 13).
                if (_closedByEvent case final why?)
                  EventPanelRow(
                    icon: Icons.lock_outline,
                    title: why,
                    subtitle: "Guests can't answer any more; you can still answer for someone.",
                  )
                else
                  EventPanelSwitchRow(
                    title: 'RSVPs closed',
                    subtitle: "A late yes or a bigger party comes to you to let in – anyone already in can still say they can't make it or bring fewer. You can still answer for someone.",
                    value: _rsvpClosed,
                    onChanged: _saving ? null : (v) => setState(() => _rsvpClosed = v),
                  ),
              ],
            ),
            const SizedBox(height: 10),
      ];

  /// The event's clock: the host's zone, a list of cities, any IANA name
  /// typed whole, or none (local times). '' is none.
  Future<void> _pickZone() async {
    final picked = await showEventPanel<Object>(
      context: context,
      builder: (ctx) => _ZonePage(current: _timeZone, detected: DeviceLocale.ianaTimezone() ?? ''),
    );
    if (picked is! (String, String) || !mounted) return;
    final (zone, door) = picked;
    if (zone == _timeZone) return;
    FunnelClient.instance.track('event_zone_set', props: {'door': zone.isEmpty ? 'cleared' : door});
    setState(() => _timeZone = zone);
  }

  /// Plus-ones: five answers, so a list (pattern 3).
  Future<void> _pickPlusOnes() async {
    final picked = await showEventPanel<Object>(
      context: context,
      builder: (ctx) => EventPanelPage(
        title: 'Plus-ones',
        child: EventPanelCard(
          indent: 0,
          children: [
            for (final c in _plusOnesChoices)
              EventPanelRow(
                key: ValueKey('who-plus-ones-${c.$1 ?? 'any'}'),
                title: c.$2,
                onTap: () => Navigator.of(ctx).pop(c.$1 ?? 'any'),
                trailing: _plusOnesMax == c.$1
                    ? Icon(Icons.check_rounded, size: 20, color: eventPanelInk(_t, house: context.house))
                    : const SizedBox(width: 20),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _plusOnesMax = picked is int ? picked : null;
      _plusOnesTouched = true;
    });
  }

  // CHECK-IN — its own row now (SETTINGS-PLAN §3). A record of who arrived,
  // never a gate – the subtitle says so, because "check in" reads like
  // tickets to anybody who has bought one.
  List<Widget> _checkInSection() => <Widget>[
            const SizedBox(height: 8),
            EventPanelCard(
              children: [
                EventPanelSwitchRow(
                  title: 'Check people in at the door',
                  subtitle: _checkIn
                      ? 'Each guest gets a code with their RSVP. Scan it, or tick them off the list – nobody is turned away, and who came is what the memory keeps.'
                      : 'Track who actually arrives: a code for each guest, and a scanner for you and your co-hosts.',
                  value: _checkIn,
                  onChanged: _saving ? null : (v) => setState(() => _checkIn = v),
                ),
                // Under check-in, and only while it is on: whether guests see
                // who has arrived. Never past the guest-list gate.
                if (_checkIn)
                  EventPanelSwitchRow(
                    title: "Show guests who's here",
                    subtitle: _checkInPublic
                        ? 'A mark beside each arrived guest in the RSVP list, for anyone who can see the guest list.'
                        : 'Only you and your co-hosts see who has arrived.',
                    value: _checkInPublic,
                    onChanged: _saving ? null : (v) => setState(() => _checkInPublic = v),
                  ),
              ],
            ),
            // DAYS-AND-SLOTS-PLAN §A1: a several-day event's door, counted on
            // its own on the days the host picks. Any day left off is part of
            // the one door the event already has.
            if (_checkIn && _days.isNotEmpty) ...[
              const SizedBox(height: 18),
              const EventPanelSection("Each day's door"),
              EventPanelCard(children: [
                for (final d in _days)
                  EventPanelSwitchRow(
                    key: ValueKey('who-day-door-${d['n']}'),
                    title: 'Count ${d['label']} on its own',
                    subtitle: _dayDoor[(d['n'] as num).toInt()] == true
                        ? "Everyone checks in again that day – you'll see who came on ${d['label']}."
                        : null,
                    value: _dayDoor[(d['n'] as num).toInt()] == true,
                    onChanged: _saving
                        ? null
                        : (v) => setState(() {
                              final n = (d['n'] as num).toInt();
                              if (v) {
                                _dayDoor[n] = true;
                              } else {
                                _dayDoor.remove(n);
                              }
                            }),
                  ),
              ]),
            ],
            const SizedBox(height: 10),
      ];

  /// Does the page's RSVP ask "Which days?" (the rsvp payload says so)?
  bool get _daysAsked {
    final days = widget.svc.rsvp?['days'];
    return days is Map && days['asked'] == true;
  }

  /// `per_day` as the server takes it: every day of the span, only what is set.
  Map<String, dynamic> _perDayPayload() => {
        for (final d in _days)
          '${d['n']}': {
            if (_dayDoor[(d['n'] as num).toInt()] == true) 'door': true,
            if (_dayCap[(d['n'] as num).toInt()] case final c?) 'capacity': c,
          },
      };

  /// A day's own limit: a number, or none of its own. The page owns its
  /// field's controller – disposing one here while the page animates out is a
  /// crash.
  Future<void> _pickDayLimit(Map<String, dynamic> day) async {
    final n = (day['n'] as num).toInt();
    final picked = await showEventPanel<Object>(
      context: context,
      builder: (ctx) => _DayLimitPage(label: '${day['label']}', current: _dayCap[n]),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (picked is int && picked > 0) {
        _dayCap[n] = picked;
      } else {
        _dayCap.remove(n);
      }
    });
  }

  // WHO (SETTINGS-PLAN §3, owner, Sep 27 2026): everything about the guests
  // on ONE page – getting in, RSVPs, who sees what, payment, check-in, the
  // goal. Most of it is off, so what is off is one line or one chip until
  // the host opens it. Every group titled, in the order a host thinks it.
  List<Widget> _whoSection() => <Widget>[
        if (!_retro) ...[
          ..._gettingIn(),
          const SizedBox(height: 18),
          const EventPanelSection('RSVPs'),
          ..._rsvpsSection(),
          const SizedBox(height: 8),
        ],
        ...(_retro ? _whoWasThereSection() : _privacySection()),
        if (!_retro) ...[
          const SizedBox(height: 6),
          ..._paymentSection(),
          const SizedBox(height: 6),
          const EventPanelSection('Check-in'),
          ..._checkInSection(),
          const SizedBox(height: 8),
          const EventPanelSection('The goal'),
          if (_goalOpen)
            ..._goalNumbers(people: _effectiveKind != 'amount')
          else
            EventPanelCard(children: [
              EventPanelRow.add(
                key: const ValueKey('who-set-goal'),
                icon: Icons.flag_outlined,
                title: 'Set a goal or a minimum',
                subtitle: 'It happens whoever comes',
                onTap: _saving ? null : () => setState(() => _goalOpen = true),
              ),
            ]),
        ],
        const SizedBox(height: 18),
        // Who is shown it without an invite – already titled inside.
        ..._reachSection(),
        // MESSAGES, MOVED IN (owner, Sep 29 2026): the chat's two switches, as
        // their own section still – they write at once, as they always did.
        const SizedBox(height: 6),
        _EventDetailsDialog(svc: widget.svc, section: EventSettingsSection.chat, places: widget.places, embedded: true),
        // HOSTS, BURIED (owner, Sep 29 2026): People is their door; this is
        // the second one, last on the page.
        ...() {
          final hosts = EventSettingsDoor.hosts?.call(context);
          return hosts == null ? const <Widget>[] : <Widget>[const EventPanelSection('Hosts'), hosts];
        }(),
        const SizedBox(height: 12),
      ];

  /// Who can get in – People's own choice, drawn inline and written at once
  /// through the event screen (`EventSettingsDoor.setAccess`) – and whether
  /// guests may invite.
  List<Widget> _gettingIn() {
    final set = EventSettingsDoor.setAccess;
    return [
      const EventPanelSection('Who can get in'),
      if (set != null && EventSettingsDoor.accessRung != null) ...[
        // Repaints when the event says the rung moved.
        ListenableBuilder(
          listenable: widget.svc,
          builder: (context, _) => _accessChoices(set, EventSettingsDoor.accessRung?.call() ?? 'link'),
        ),
        const SizedBox(height: 8),
      ],
      // TEAMS-PLAN §2 – HOSTED BY, for the event's owner once they are on a
      // team (or while a team hosts it): them, or a team. Its organizers run
      // it with them and guests see the team; the old address keeps opening
      // it. Written at once, like the address.
      if (widget.svc.isOwner && ((EventSettingsDoor.hostTeams?.call() ?? const []).isNotEmpty || widget.svc.team != null)) ...[
        _hostChoice(),
        const SizedBox(height: 8),
      ],
      EventPanelCard(children: [
        EventPanelSwitchRow(
          key: const ValueKey('who-guests-invite'),
          title: 'Guests can invite others',
          subtitle: _invitePolicy == 'hosts' ? 'Only you and your co-hosts invite.' : 'How a night gets bigger than the list you started with.',
          value: _invitePolicy != 'hosts',
          // Nothing on the event page changes with it, so it writes now.
          onChanged: _saving
              ? null
              : (v) {
                  setState(() => _invitePolicy = v ? 'members' : 'hosts');
                  widget.svc.setEventDetails({'invite_policy': _invitePolicy});
                },
        ),
        // WALKS-37-40-PLAN §5 – "IT'S A SURPRISE FOR…", any host. A guard, so
        // it writes at once like the rest of this card (its own page).
        if (widget.svc.isHost)
          ListenableBuilder(
            listenable: widget.svc,
            builder: (context, _) {
              final who = widget.svc.surpriseName;
              return EventPanelRow(
                key: const ValueKey('who-surprise'),
                icon: Icons.cake_outlined,
                title: who == null ? "It's a surprise" : 'A surprise for $who',
                subtitle: who == null
                    ? "Keep it from the person it's for"
                    : "Guests are asked not to share the link · their address is kept off",
                onTap: _saving
                    ? null
                    : () async {
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        final line = await showSurprisePage(context, widget.svc);
                        if (line != null) messenger?.showSnackBarCapped(SnackBar(content: Text(line)));
                      },
              );
            },
          ),
        // THE CUSTOM ADDRESS (owner, Sep 27 2026: "a place people would
        // look"), for the owner – the same editor as the link on Invite
        // people, one editor with two doors. It changes no page, so it saves
        // in its own dialog, at once.
        if (widget.svc.isOwner)
          EventPanelRow(
            key: const ValueKey('who-custom-address'),
            icon: widget.svc.slug != null ? Icons.public : Icons.auto_awesome_outlined,
            title: 'Custom address',
            subtitle: widget.svc.slug != null
                ? (widget.svc.slugUrl ?? widget.svc.slug!).replaceFirst(RegExp(r'^https?://'), '')
                : 'None yet – get a link that is easy to say and type',
            onTap: _saving
                ? null
                : () => showDialog<void>(
                      context: context,
                      builder: (_) => SlugDialog(svc: widget.svc),
                    ).then((_) {
                      if (mounted) setState(() {});
                    }),
          ),
      ]),
    ];
  }

  /// TEAMS-PLAN §2: who hosts it – you, or one of your teams (0 is you).
  Widget _hostChoice() {
    final teams = EventSettingsDoor.hostTeams?.call() ?? const <(int, String)>[];
    final raw = widget.svc.team?['id'];
    final current = raw is int ? raw : 0;
    final currentName = '${widget.svc.team?['name'] ?? ''}';
    return EventPanelChoice<int>(
      question: 'Hosted by',
      value: current,
      options: [
        const PanelOption(0, 'You', meaning: 'Under your name and your address.', key: ValueKey('who-host-you')),
        for (final t in teams)
          PanelOption(t.$1, t.$2,
              meaning: 'Guests see the team, and its organizers run it with you.', key: ValueKey('who-host-${t.$1}')),
        // A team hosting it that this owner is no longer on stays shown.
        if (current != 0 && !teams.any((t) => t.$1 == current))
          PanelOption(current, currentName.isEmpty ? 'A team' : currentName, key: ValueKey('who-host-$current')),
      ],
      onChanged: _saving ? null : (v) => v == current ? null : _setHost(v == 0 ? null : v, teams),
    );
  }

  Future<void> _setHost(int? teamId, List<(int, String)> teams) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final problem = await widget.svc.setEventTeam(teamId);
    if (!mounted) return;
    if (problem == null) {
      FunnelClient.instance.track('event_hosted_as', buildId: widget.svc.buildId, props: {'door': 'settings', 'to': teamId == null ? 'person' : 'team'});
    }
    messenger?.showSnackBarCapped(SnackBar(
      content: Text(problem ??
          (teamId == null
              ? "It's yours again – the old address still opens it."
              : "${teams.firstWhere((t) => t.$1 == teamId, orElse: () => (teamId, 'The team')).$2} hosts it now – its organizers run it with you.")),
    ));
    setState(() {});
  }

  Widget _accessChoices(Future<void> Function(BuildContext, String) set, String rung) => EventPanelChoice<String>(
        question: 'Who can get in',
        value: rung,
        options: [
          const PanelOption('link', 'Anyone with the link',
              meaning: 'Anyone who has the link is in – no account needed.', key: ValueKey('who-access-link')),
          const PanelOption('private', 'Invite-only',
              meaning: 'Only people you invite. Anyone else with the link asks to join, and you decide.', key: ValueKey('who-access-private')),
          // TEAMS-PLAN §1: "Anyone at lincoln.edu", per domain this host has.
          for (final o in EventSettingsDoor.accessOptions?.call() ?? const <(String, String, String)>[])
            if (o.$1.startsWith('domain:'))
              PanelOption(o.$1, o.$2, meaning: o.$3, key: ValueKey('who-access-${o.$1}')),
        ],
        onChanged: _saving ? null : (v) => v == rung ? null : set(context, v),
      );

  // MEMORIES — the photo drop, whether a host sees photos first, and who the
  // finished memory is for.
  List<Widget> _memoriesSection() => <Widget>[
        const SizedBox(height: 4),
        const EventPanelSection('Photos'),
        ..._photosSection(),
        const EventPanelSection('Public memory'),
        ..._memorySection(),
      ];

  // PAYMENT (SETTINGS-PLAN §4). Mimi never touches the money: chip-in sends a
  // guest to the owner's own Venmo, Cash App or PayPal with the amount filled
  // in, and the host ticks who it reached. Tickets and memberships are named
  // and greyed – coming later.
  List<Widget> _paymentSection() {
    final on = _payment == 'chip_in';
    final owner = widget.svc.isOwner && widget.places != null;
    final saved = _savedHandles;
    const names = {'venmo': 'Venmo', 'cashapp': 'Cash App', 'paypal': 'PayPal'};
    final hostName = (widget.svc.ownerSignatureName ?? '').trim();

    // Most events are free: one line and one chip until the host asks for
    // money (owner, Sep 27 2026).
    if (!_paymentOpen) {
      return [
        const EventPanelSection('Payment'),
        EventPanelCard(children: [
          EventPanelRow.add(
            key: const ValueKey('who-add-cost'),
            icon: Icons.payments_outlined,
            title: 'Add a cost or a chip-in',
            subtitle: 'Free now',
            onTap: _saving ? null : () => setState(() => _paymentOpen = true),
          ),
        ]),
        const SizedBox(height: 4),
        Text('Tickets and memberships are coming later.', style: TextStyle(fontSize: MimiType.caption, color: _t.textFaint)),
        const SizedBox(height: 8),
      ];
    }

    return [
      const EventPanelSection('Payment'),
      TextField(
        controller: _cost,
        enabled: !_saving,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: on ? 'Chip-in per person' : 'Cost per person',
          hintText: on ? 'Guests choose' : 'Free',
          prefixText: '\$ ',
          helperText: on
              ? 'Leave it empty and each guest chooses what to send.'
              : 'Shown where guests say yes. Turn on chip-in to collect it through the event.',
          helperMaxLines: 2,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 10),
      EventPanelCard(
        children: [
          EventPanelSwitchRow(
            key: const ValueKey('settings-chip-in'),
            icon: Icons.volunteer_activism_outlined,
            title: 'Chip-in',
            subtitle: on
                ? 'Once they say Going, guests get a Chip in button to your ${owner ? 'handle' : 'host\'s handle'} below. You tick who has paid in People.'
                : 'Guests send it straight to Venmo, Cash App or PayPal from their RSVP. Mimi never holds the money.',
            value: on,
            onChanged: _saving ? null : (v) => setState(() => _payment = v ? 'chip_in' : ''),
          ),
          if (on)
            EventPanelSwitchRow(
              key: const ValueKey('settings-chip-in-gate'),
              icon: Icons.lock_clock_outlined,
              title: 'Hold their spot until it arrives',
              subtitle: _paymentRequired
                  ? "A Going waits until you mark their chip-in as arrived – one tap on your desk lets them in. People already coming keep their place."
                  : "Nobody's place depends on it.",
              value: _paymentRequired,
              onChanged: _saving ? null : (v) => setState(() => _paymentRequired = v),
            ),
          // Named and not offered yet (owner, Sep 27 2026).
          for (final c in const [
            (Icons.confirmation_number_outlined, 'Tickets'),
            (Icons.card_membership_outlined, 'Memberships'),
          ])
            EventPanelRow(
              icon: c.$1,
              iconColor: _t.textFaint,
              title: c.$2,
              titleColor: _t.textFaint,
              subtitle: 'Coming later',
              subtitleColor: _t.textFaint,
            ),
        ],
      ),
      if (on) ...[
        const SizedBox(height: 16),
        const EventPanelSection('Where chip-ins go'),
        if (owner) ...[
          for (final f in _handleFields) ...[
            TextField(
              key: ValueKey('settings-handle-${f.$1}'),
              controller: _handles[f.$1],
              enabled: !_saving,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: f.$2,
                hintText: f.$3,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Text(
            !_hasHandle
                ? 'Add at least one so the Chip in button has somewhere to go.'
                : 'Saved to your profile – every event you host sends chip-ins here.',
            style: TextStyle(
              fontSize: MimiType.caption,
              color: _hasHandle ? _muted : context.house.danger,
            ),
          ),
        ] else
          Text(
            saved.isEmpty
                ? "${hostName.isEmpty ? 'The host' : hostName} hasn't added a Venmo, Cash App or PayPal yet, so guests have nowhere to send it."
                : 'Goes to ${hostName.isEmpty ? "the host's" : "$hostName's"} ${saved.keys.map((k) => names[k]).join(' or ')}.',
            style: TextStyle(fontSize: MimiType.caption, color: _t.text),
          ),
      ],
      const SizedBox(height: 12),
    ];
  }

  // ("What done looks like" and a standalone Weather page opened from
  // nowhere and went: CLEANUP-PLAN §9 row 10. The numbers live on RSVPs and
  // spots and on When; the weather flag lives under Where.)

  // WEATHER — whether any of it is outside, which is what Mimi watches.
  List<Widget> _weatherSection() => <Widget>[
            const SizedBox(height: 14),
            // Renamed from "Where it happens", which now reads as the
            // channel question one section up. This one is and always was the
            // WEATHER flag — `Conditions.outdoors?/1` is its only real reader.
            if (_channel != 'virtual') ...[
            // A noun, like every section title (pattern 1): it was "Is any of
            // it outside?", the one question among labels.
            const EventPanelSection('Weather'),
            EventPanelChoice<String>(
              question: 'Is any of it outside?',
              value: const {'outdoor', 'indoor', 'mixed'}.contains(_setting) ? _setting : null,
              clearLabel: 'Not said',
              onClear: () => setState(() => _setting = 'unknown'),
              options: const [
                PanelOption('outdoor', 'Outdoors', meaning: 'Mimi watches the forecast, heat and sunset for you and flags anything worth telling the group.'),
                PanelOption('indoor', 'Indoors'),
                PanelOption('mixed', 'Both', meaning: 'Mimi watches the forecast, heat and sunset for you and flags anything worth telling the group.'),
              ],
              onChanged: _saving ? null : (v) => setState(() => _setting = v),
            ),
            // Only while it is not said: "Indoors" is the host telling Mimi.
            if (!const {'outdoor', 'mixed', 'indoor'}.contains(_setting)) ...[
              const SizedBox(height: 4),
              Text(
                'Tell Mimi if any of it is outside and it will watch the weather for you.',
                style: TextStyle(fontSize: MimiType.caption, color: _muted),
              ),
            ],
            if (_forecastLine != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.wb_cloudy_outlined, size: 14, color: _muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(_forecastLine!, style: TextStyle(fontSize: MimiType.caption, color: _t.text)),
                  ),
                ],
              ),
            ],
            ],
      ];

  // ADDRESS AND GUEST LIST — who sees them, and the reveal.
  List<Widget> _privacySection() => <Widget>[
            const SizedBox(height: 10),
            // One heading, one thing: "who's going" is the section below it
            // (walk, Sep 22), and the rest of the platform already calls this
            // setting "Who sees the address".
            const EventPanelSection('Who sees the address'),
            EventPanelChoice<String>(
              question: 'Who sees the address',
              value: _privacy,
              options: [
                const PanelOption('open', 'Anyone who opens it',
                    meaning: 'Everyone with the link sees the full address and the guest list.'),
                // The gated two need an RSVP for guests to answer.
                PanelOption('rsvp', 'After they RSVP',
                    enabled: _hasRsvp,
                    meaning: 'Guests see the place name until they answer. The calendar file shows the place name only.'),
                PanelOption('approval', 'After I approve them',
                    enabled: _hasRsvp,
                    // D6 (Sep 21 2026): the people a host invited by name
                    // are already chosen, so they come straight in.
                    meaning: 'People you invited by name come straight in. Everyone else waits for your yes – you\'ll get a nudge and an Approve on your desk. The calendar file shows the place name only.'),
              ],
              onChanged: _saving ? null : (v) => setState(() => _privacy = v),
            ),
            if (!_hasRsvp) ...[
              const SizedBox(height: 4),
              Text(
                _privacy == 'open'
                    ? 'The two gated options need an RSVP for guests to answer, and this page has none.'
                    : 'This page has no RSVP for guests to answer, so nobody can get past this gate. Switch to "Anyone who opens it", or add an RSVP to the page.',
                style: TextStyle(fontSize: MimiType.caption, color: _muted),
              ),
            ],
            // THE REVEAL, right under the answer it holds back (pattern 5):
            // a value row with its ✕.
            const SizedBox(height: 8),
            EventPanelCard(children: [
              EventPanelRow(
                key: const ValueKey('who-reveal'),
                icon: Icons.lock_clock_outlined,
                title: (_revealAt == null || _clearReveal)
                    ? 'Keep it secret until · No reveal'
                    : 'Reveals · ${_revealAt!.month}/${_revealAt!.day} at ${_clock('${_revealAt!.hour.toString().padLeft(2, '0')}:${_revealAt!.minute.toString().padLeft(2, '0')}')}',
                subtitle: 'Until then guests see the place name and when the address shows – no street, no map pin, and nothing on the calendar file either.',
                onTap: _saving ? null : _pickReveal,
                trailing: _revealAt != null && !_clearReveal
                    ? _clearButton('Clear', _saving ? null : () => setState(() => _clearReveal = true))
                    : null,
              ),
            ]),
            const SizedBox(height: 12),
            const EventPanelSection('Who sees who\'s coming'),
            // `approval` is a valid value on the column and deliberately not
            // offered here: it is an admission WORKFLOW for getting in, and as
            // an answer to "who sees the guest list" it says nothing "after
            // they RSVP" and "only me" do not already.
            EventPanelChoice<String>(
              question: 'Who sees who\'s coming',
              value: _guestList,
              options: const [
                PanelOption('', 'Same as the address', meaning: 'Whoever can see the address can see the guest list.'),
                PanelOption('open', 'Anyone who opens it', meaning: 'Set separately from the address.'),
                PanelOption('rsvp', 'After they RSVP', meaning: 'Set separately from the address.'),
                PanelOption('hosts', 'Only me and my co-hosts',
                    meaning: 'Guests see the headcount, never the names. You and your co-hosts see everyone.'),
              ],
              onChanged: _saving ? null : (v) => setState(() => _guestList = v),
            ),
            // THE GUEST LIST'S OWN REVEAL (owner, Sep 27 2026), right under the
            // answer it holds back (pattern 5) – the address's twin above.
            // Not under "Only me and my co-hosts": nobody else ever sees the
            // names there, so there is nothing to reveal.
            if (_guestList != 'hosts') ...[
              const SizedBox(height: 8),
              EventPanelCard(children: [
                EventPanelRow(
                  key: const ValueKey('who-list-reveal'),
                  icon: Icons.lock_clock_outlined,
                  title: (_listRevealAt == null || _clearListReveal)
                      ? 'Keep the names back until · No reveal'
                      : 'Names show · ${_revealWhen(_listRevealAt!)}',
                  subtitle: "Until then guests see how many are coming, not who – and when the names show.",
                  onTap: _saving ? null : () => _pickReveal(list: true),
                  trailing: _listRevealAt != null && !_clearListReveal
                      ? _clearButton('Clear', _saving ? null : () => setState(() => _clearListReveal = true))
                      : null,
                ),
              ]),
            ],
            // The lists a page keeps of people who took part follow this by
            // default (server: Autogenesis.GuestNames); a host changes one on
            // its own block, under "Who sees names".
            const SizedBox(height: 4),
            Text(
              "Lists on the event – sign-ups, date polls, who's bringing what – follow this too, unless you set one differently on its block.",
              style: TextStyle(fontSize: MimiType.caption, color: _muted),
            ),
            const SizedBox(height: 12),
      ];

  // WHO SEES WHO WAS THERE – a past event's whole privacy question. Nobody is
  // arriving, so there is no address to hold back and no RSVP to wait for.
  List<Widget> _whoWasThereSection() => <Widget>[
            const SizedBox(height: 10),
            const EventPanelSection('Who sees who was there'),
            EventPanelChoice<String>(
              question: 'Who sees who was there',
              value: _namesHidden ? 'hosts' : 'open',
              options: const [
                PanelOption('open', 'Anyone who opens it', meaning: 'Everyone who can open it sees who was there.'),
                PanelOption('hosts', 'Only me and my co-hosts',
                    meaning: 'Everyone sees how many were there, never the names. You and your co-hosts see everyone.'),
              ],
              onChanged: _saving ? null : (v) => setState(() => _guestList = v),
            ),
            const SizedBox(height: 12),
      ];

  // PHOTOS — the drop, and whether a host sees them first.
  List<Widget> _photosSection() => <Widget>[
            // FACTS-HANDOFF §1 — THE DROP ITSELF, above the gate on it, because
            // "should there be somewhere to put photos" comes before "who sees
            // them first". Only drawn for an occasion the platform offers one
            // to (a gathering, a trip, a day_of) and only when the page did not
            // build its own gallery — on every other event this is a switch for
            // something that is not there.
            // Both switches in ONE card, split by its hairline.
            const SizedBox(height: 8),
            EventPanelCard(
              children: [
            if (widget.svc.memories['on'] == true ||
                widget.svc.memories['offered'] == true)
              EventPanelSwitchRow(
                title: 'Let people add photos',
                subtitle: _photoDrop
                    ? 'A photo drop appears on the page from the day of the event, and Mimi asks for them afterwards.'
                    : 'Nobody can add more and Mimi will not ask for them. Photos already added stay.',
                value: _photoDrop,
                onChanged: _saving ? null : (v) => setState(() => _photoDrop = v),
              ),
            // Its follow-up, right under it and only while photos are on: who
            // may add them. Photos have always taken an account; this is the
            // host saying a named guest without one may too.
            if ((widget.svc.memories['on'] == true || widget.svc.memories['offered'] == true) && _photoDrop)
              EventPanelSwitchRow(
                title: 'Guests without an account can add photos',
                subtitle: _guestPhotos
                    ? 'Anyone who answered with their name can add photos from their device. Videos still need an account.'
                    : 'Adding photos takes an account.',
                value: _guestPhotos,
                onChanged: _saving ? null : (v) => setState(() => _guestPhotos = v),
              ),
            // THE THIRD GATE, next to the other two. The address gate and the
            // guest-list gate are three-rung ladders because there are real
            // intermediate positions; there is no interesting middle here.
            // Either a host reads the album before everyone else does or they
            // do not.
            EventPanelSwitchRow(
              title: 'Check photos before everyone sees them',
              subtitle: _photoApproval
                  ? 'New photos wait for you. Whoever added one still sees it – nobody else does until you say so.'
                  : 'Photos appear for everyone as soon as they are added.',
              value: _photoApproval,
              onChanged: _saving ? null : (v) => setState(() => _photoApproval = v),
            ),
              ],
            ),
            const SizedBox(height: 12),
      ];

  // PUBLIC-MEMORIES-PLAN — what the event becomes once it is over. Its own
  // row (SETTINGS-PLAN §3): the photo switches are about the drop, this is
  // about who the finished memory is for – and nothing on the event page
  // changes with it, so it writes at once.
  List<Widget> _memorySection() => <Widget>[
            const SizedBox(height: 8),
            EventPanelCard(
              children: [
                // The section says "Public memory"; the row says what it does.
                EventPanelSwitchRow(
                  title: 'Let people show it on their profile',
                  subtitle: _memoryPublic
                      ? "Once it has happened, people who went can show it on their profile. Your photos are in it; guests' stay private unless they share them."
                      : 'Once it has happened, the memory stays with the people who went.',
                  value: _memoryPublic,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() {
                            _memoryPublic = v;
                            _memoryPublicTouched = true;
                          }),
                ),
              ],
            ),
            const SizedBox(height: 12),
      ];

  // MESSAGES — the group chat's replies, and where guests' email replies go
  // (SETTINGS-PLAN §3: its own group, no longer tucked under the chat).
  // Messages' ⚙ opens this page too. Nothing here is on the event page.
  List<Widget> _chatSection() => <Widget>[
            // ALERTS-PLAN §2.6 — THE COMPOSER, NOT THE FEED. This is the case
            // for an event with a lot of guests nobody knows, and it must not
            // cost them the one surface where the event narrates itself: with
            // replies off they still read the room, and Mimi's own updates and
            // the host's word still land in it.
            const SizedBox(height: 8),
            const EventPanelSection('Group chat'),
            EventPanelCard(
              children: [
                EventPanelSwitchRow(
                  title: 'Turn off replies',
                  subtitle: _chatClosed
                      ? 'Guests read the chat but cannot post. You and Mimi still can.'
                      : 'Anyone at this event can post in the chat.',
                  value: _chatClosed,
                  onChanged: _saving ? null : (v) => setState(() => _chatClosed = v),
                ),
              ],
            ),
            if (widget.svc.isOwner) ...[
              const SizedBox(height: 14),
              const EventPanelSection('Email replies'),
              EventPanelCard(
                children: [
                  EventPanelSwitchRow(
                    title: 'Send them to my inbox',
                    subtitle: _repliesToHost
                        ? 'When a guest replies to an event email, it goes straight to your email – they\'ll see your address.'
                        : 'When a guest replies to an event email, it lands here in Mimi and your address stays private.',
                    value: _repliesToHost,
                    onChanged: _replyBusy
                        ? null
                        : (v) async {
                            setState(() => _replyBusy = true);
                            final settled = await widget.svc.setReplyRoute(v);
                            if (!mounted) return;
                            setState(() {
                              _replyBusy = false;
                              if (settled != null) _repliesToHost = settled;
                            });
                          },
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
      ];

  /// UX-AUDIT-6 L2: the host picked "Everyone – on my public page" while the
  /// guest list is open to anyone who opens the event – so strangers would
  /// read every guest's name. Making the EVENT public is not making the LIST
  /// public, so ask once, with "only people who've answered" picked. The
  /// answer is saved with the reach choice ([_listAskedOnPublic]).
  bool _listAskedOnPublic = false;

  /// The guest-list level to save with the public page, or null when the list
  /// is not open to everyone (nothing to ask).
  Future<String?> _askListOnPublic() async {
    final listOpen = _guestList == 'open' || (_guestList == '' && _privacy == 'open');
    if (!listOpen || !mounted) return null;
    var answeredOnly = true;
    await showDialog<bool>(
      context: context,
      // One answer or the other: dismissing would leave the question unsaid.
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text("Show who's coming to everyone?"),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "On your public page, anyone can open this event. Right now they'd all see your guests' names.",
                style: TextStyle(fontSize: MimiType.body, height: 1.35),
              ),
              const SizedBox(height: 8),
              RadioListTile<bool>(
                key: const ValueKey('public-list-answered'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: true,
                groupValue: answeredOnly,
                onChanged: (v) => setLocal(() => answeredOnly = v ?? true),
                title: const Text("Only people who've answered"),
              ),
              RadioListTile<bool>(
                key: const ValueKey('public-list-everyone'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: false,
                groupValue: answeredOnly,
                onChanged: (v) => setLocal(() => answeredOnly = v ?? true),
                title: const Text('Everyone who opens it'),
              ),
            ],
          ),
          actions: [
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Done')),
          ],
        ),
      ),
    );
    return answeredOnly ? 'rsvp' : 'open';
  }

  // THE PUBLIC PAGE IS SWITCHED ON (Sep 27 2026): "Everyone – on my public
  // page" is offered only while the event owner's page is on – most hosts
  // never want one. Null until the server answers; the option stays hidden
  // until then, unless the event is already on it.
  bool? _pageOn;

  Future<void> _loadPageOn() async {
    final r = await widget.svc.publicPageOn();
    if (!mounted || r == null) return;
    _showLoaded(() => _pageOn = r['on'] == true);
  }

  // SHOW IT TO PEOPLE YOU KNOW — their home rail, no invite. Opened from People.
  List<Widget> _reachSection() => <Widget>[
            // ONE NAME (pattern 8): People's row and this section both say
            // "Where it's shown" – it was also "Show it to people I know".
            const EventPanelSection("Where it's shown"),
            EventPanelChoice<String>(
              question: "Where it's shown",
              rowKey: const ValueKey('reach-choice'),
              value: _shareWith,
              options: [
                const PanelOption('none', 'Nobody',
                    meaning: "It isn't shown on anyone's home. People still get in by the link or an invite.", key: ValueKey('reach-none')),
                const PanelOption('friends', 'My friends',
                    meaning: 'Friends see it on their home, marked as from you – no notification, it just appears.', key: ValueKey('reach-friends')),
                const PanelOption('mutuals', 'Friends of friends',
                    meaning: 'Friends and their friends see it on their home – nobody gets a notification.', key: ValueKey('reach-mutuals')),
                // PUBLIC-PAGE-PLAN: the widest rung. Off until the host picks
                // it – never at create, never by Mimi on her own – and only
                // while the owner's public page is on (Sep 27 2026). An event
                // already on it keeps the choice, and says where it reaches
                // while the page is off.
                if (_pageOn == true)
                  const PanelOption('everyone', 'Everyone – on my public page',
                      meaning: 'Anyone can find it on your public page and your website, and friends and their friends see it on their home – nobody gets a notification. Your page link is in Profile settings.',
                      key: ValueKey('reach-everyone'))
                else if (_shareWith == 'everyone')
                  const PanelOption('everyone', 'Everyone – on my public page',
                      meaning: "Your public page is off, so for now friends and their friends see it on their home. It's back on your page when you switch the page on in Profile settings.",
                      key: ValueKey('reach-everyone')),
                const PanelOption('people', 'Only people I pick',
                    meaning: 'It shows up for the people you pick, whether or not you invite them. Being shown it is not the same as being asked – nobody gets a notification.',
                    key: ValueKey('reach-people')),
              ],
              onChanged: _saving
                  ? null
                  : (v) async {
                      // Asked BEFORE the pick lands: this page saves on
                      // every change, and the answer must ride the same
                      // save, not follow an instant of open names.
                      final list = v == 'everyone' && _shareWith != 'everyone' ? await _askListOnPublic() : null;
                      if (!mounted) return;
                      setState(() {
                        _shareWith = v;
                        if (list != null) {
                          _guestList = list;
                          _listAskedOnPublic = true;
                        }
                      });
                      if (v == 'people') _loadFriends();
                    },
            ),
            // ADDRESS-PLAN: showing is not letting in. On an invite-only
            // event nobody is shown it, whatever is picked here, because
            // they could not open it.
            if (_shareWith != 'none' && widget.svc.build?['visibility'] == 'private')
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Only while anyone with the link can get in – this event is invite-only.',
                  style: TextStyle(fontSize: MimiType.caption, color: _muted, fontWeight: FontWeight.w600),
                ),
              ),
            if (_shareWith == 'people') ...[
              const SizedBox(height: 8),
              if (_friendsLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: SizedBox(height: 14, width: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else if (_friends.isEmpty)
                Text(
                  'Nobody to pick yet – add a friend and they show up here.',
                  style: TextStyle(fontSize: MimiType.caption, color: _muted),
                )
              else
                // SEVERAL ALLOWED: checkboxes under the one question (pattern
                // 3), a row each in one card.
                EventPanelCard(
                  indent: 0,
                  children: [
                    for (final f in _friends)
                      if (f['user_id'] is int)
                        CheckboxListTile(
                          key: ValueKey('reach-pick-${f['user_id']}'),
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                          activeColor: _t.accent,
                          checkColor: _t.onAccent,
                          title: Text('${f['name'] ?? 'Someone'}', style: roleStyle(TextRole.rowTitle, tokens: _t, house: context.house)),
                          value: _openTo.contains(f['user_id']),
                          onChanged: _saving
                              ? null
                              : (on) => setState(() {
                                    final id = f['user_id'] as int;
                                    if (on == true) {
                                      if (!_openTo.contains(id)) _openTo.add(id);
                                    } else {
                                      _openTo.remove(id);
                                    }
                                  }),
                        ),
                  ],
                ),
            ],
            // WHO CAN INVITE moved to People's access page, beside the
            // choice it qualifies; "Invite all my friends" moved to Invite.
      ];

  // RUN IT AGAIN OR START OVER.
  // BIGGER CHANGES — one card: run it again, start it over (the owner's),
  // hand it over, call it off. Each confirms before it does anything.
  List<Widget> _reuseSection() => <Widget>[
            const SizedBox(height: 8),
            EventPanelCard(
              children: [
                // A past event is a record: running a record again makes
                // another record.
                if (!_retro && widget.svc.isOwner) ...[
                  EventPanelRow(
                    icon: Icons.copy_all_outlined,
                    title: 'Run it again',
                    subtitle: 'A fresh copy on your home – same page, same details, and you pick who gets invited. This one is left alone.',
                    onTap: _saving ? null : () => _runItAgain(),
                  ),
                  EventPanelRow(
                    icon: Icons.restart_alt,
                    title: 'Start it over',
                    subtitle: 'Clears this event: every answer, every row and everyone on the guest list.',
                    onTap: _saving ? null : _startItOver,
                  ),
                ],
                // UX-AUDIT-5 M5: the owner hands the event to a co-host; the
                // co-host it was offered to answers here too.
                if (widget.svc.isOwner)
                  EventPanelRow(
                    icon: Icons.swap_horiz,
                    title: 'Hand this event to…',
                    subtitle: hostOfferSummary(widget.svc),
                    onTap: () => showHandOverSheet(context, widget.svc),
                  )
                else if (widget.svc.hostOffer?['for_you'] == true)
                  EventPanelRow(
                    icon: Icons.swap_horiz,
                    title: 'Take this event over?',
                    subtitle: hostOfferSummary(widget.svc),
                    onTap: () => showHostOfferAnswer(context, widget.svc),
                  ),
                // Nothing to call off on a night that already happened.
                if (!widget.svc.isCancelled && !_retro)
                  EventPanelRow(
                    icon: Icons.event_busy_outlined,
                    title: 'Call it off',
                    titleColor: Colors.red.shade700,
                    iconColor: Colors.red.shade700,
                    onTap: _saving ? null : _callItOff,
                    trailing: const SizedBox.shrink(),
                  ),
              ],
            ),
      ];

  // ===========================================================================
  // THE PAGES
  // ===========================================================================

  static const _titles = <EventSettingsSection, String>{
    EventSettingsSection.when: 'When',
    EventSettingsSection.where: 'Where',
    EventSettingsSection.who: 'Who',
    EventSettingsSection.memories: 'Memories',
    EventSettingsSection.chat: 'Messages',
    EventSettingsSection.reuse: 'Bigger changes',
    EventSettingsSection.reach: "Where it's shown",
  };

  List<Widget> _bodyFor(EventSettingsSection s) => [
        ...switch (s) {
          EventSettingsSection.when => _whenSection(),
          // Indoors or out is a fact about the PLACE; the forecast watching it
          // switches on lives on the desk ("Runs by itself").
          EventSettingsSection.where => _whereSection(),
          EventSettingsSection.who => _whoSection(),
          EventSettingsSection.memories => _memoriesSection(),
          // Run it again and Start it over are the OWNER's (Sep 16 2026).
          EventSettingsSection.reuse => _reuseSection(),
          EventSettingsSection.reach => _reachSection(),
          EventSettingsSection.chat => _chatSection(),
        },
        // SETTINGS-PLAN §2: said where it is true, so a host in the panel is
        // not left wondering why this page did not wait for Save.
        if (_liveSections.contains(s) && _waitsForSave)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              "Changes here apply straight away – they don't change the event page, so they don't wait for Save.",
              key: const ValueKey('settings-live-line'),
              style: TextStyle(fontSize: MimiType.caption, color: _muted),
            ),
          ),
      ];

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    if (section == null) return _summaryPage();
    if (widget.embedded) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: _bodyFor(section));
    }

    return EventPanelPage(
      title: _titles[section]!,
      scroll: false,
      actions: [
        if (_typed.contains(section))
          // The page's one main action, in the event's accent. In the panel
          // it is "Done": the panel's Save is the one that saves
          // (ONE-PANEL-PLAN §4), and two Saves would be two meanings.
          FilledButton(
            onPressed: _saving ? null : () => _save(),
            style: _primaryStyle(_t),
            child: Text(_saving ? (_waitsForSave ? 'One moment…' : 'Saving…') : (_waitsForSave ? 'Done' : 'Save')),
          )
        else if (_saving)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          ),
      ],
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
        children: _bodyFor(section),
      ),
    );
  }

  String get _effectiveKind => _outcomeKind.isEmpty ? _outcomeEffective : _outcomeKind;

  /// THE TWO NUMBERS: what the host hopes for and the line under which it does
  /// not happen. SETTINGS-PLAN §3: one page for both, in people or in money –
  /// they used to sit on the RSVPs page for one and a drive's When for the
  /// other.
  List<Widget> _goalNumbers({required bool people}) {
    final hasFloor = _outcomeFloor.text.trim().isNotEmpty;
    // Outcome.decide_by: the RSVP deadline. (A second arm read a `goal`'s own
    // deadline and went with the shape — UX-AUDIT-9, Sep 20 2026.)
    final judgedOn = (_deadline != null && !_clearDeadline) ? _deadline : null;

    return [
      const SizedBox(height: 8),
      EventPanelSection(people ? 'How many people' : 'The target'),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _outcomeTarget,
              enabled: !_saving,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: people ? 'Aiming for (people)' : 'Raising toward (amount)',
                hintText: 'Optional',
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _outcomeFloor,
              enabled: !_saving,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: people ? "Can't go ahead under" : "Can't go ahead under (amount)",
                hintText: 'Optional',
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      Text(
        !hasFloor
            // The TARGET never calls anything off – only the second number
            // does, and the old line read as if a fundraising target missed
            // would cancel the sale (WALK-LOG Journey 40, Found broken 9).
            ? (people
                ? "The first is what you're hoping for – nothing happens if you fall short of it. Fill in the second only if it can't go ahead with fewer: then Mimi warns you while there's time, and calls it off if it's still short."
                : "The first is what you're raising toward – nothing happens if you fall short of it. Fill in the second only if it can't go ahead with less: then Mimi warns you while there's time, and calls it off if it's still short.")
            // ONE SENTENCE FOR BOTH KINDS NOW. The money branch used to say
            // "add a deadline", because a drive carried its own — and that
            // shape went (UX-AUDIT-9, Sep 20 2026), so `Outcome.decide_by/1`
            // is the RSVP deadline whatever the outcome measures. Naming the
            // wrong control is worse than naming none: the deadline the host
            // would have gone looking for no longer exists.
            : judgedOn == null
                ? 'Add an RSVP deadline too – without a day to decide on, nothing happens by itself.'
                : 'If it is short on ${judgedOn.month}/${judgedOn.day}, Mimi calls it off and tells everyone who answered. Nothing is deleted, and you can put it back on.',
        style: TextStyle(
          fontSize: MimiType.caption,
          color: hasFloor && judgedOn == null ? context.house.danger : _muted,
        ),
      ),
    ];
  }

  /// Push one section onto the panel. The summary re-reads the event when it
  /// comes back, so what it says is what was saved.
  void _open(EventSettingsSection s) {
    showEventPanel<void>(
      context: context,
      builder: (_) => _EventDetailsDialog(svc: widget.svc, section: s, places: widget.places),
    );
  }

  // ---- THE SUMMARY ----------------------------------------------------------

  /// Facts the desk counts as missing, so the summary can say "add" in the
  /// same breath the desk does.
  Set<String> get _missing {
    final setup = widget.svc.desk?['setup'];
    final facts = setup is Map ? setup['facts'] : null;
    if (facts is! List) return const {};
    return {
      for (final f in facts.whereType<Map>())
        if (f['value'] == null && f['optional'] != true) '${f['key']}',
    };
  }

  String _whenSummary() {
    final parts = <String>[];
    if (_dayVote) {
      parts.add(_dayBy == 'host' && _tbdTarget != 'recurring'
          ? 'Date to be announced'
          : (_tbdTarget == 'recurring' ? 'The group picks the night' : 'The group picks the day'));
      if (_start != null) parts.add(_clock(_hhmm(_start!)));
      return parts.join(' · ');
    }
    final label = widget.svc.build?['lifecycle_label']?.toString() ?? '';
    if (_lifecycle == 'recurring') {
      if (label.isNotEmpty) parts.add(label);
      if (_when != null) parts.add('next ${_prettyDay(_when!)}');
      if (_when == null && _floating) {
        parts.add((_dayBy ?? 'host') == 'guests' ? 'voting on $_roundDay' : '$_roundDay not set');
      }
      if (widget.svc.build?['ended'] == true) parts.add('ended');
    } else if (_when != null) {
      // MULTIDAY-PLAN §2: a several-day event says its range, in the house
      // long date the server's `range_label` uses ("Fri, Oct 3 – Sun, Oct 5").
      parts.add(_lifecycle == 'dated' && _endsOn != null && !_endCleared
          ? '${_prettyDay(_when!)} – ${_prettyDay(_endsOn!)}'
          : _prettyDay(_when!));
    } else if (label.isNotEmpty) {
      parts.add(label);
    }
    if (_start != null) {
      parts.add(_clock(_hhmm(_start!)));
    } else if (_lifecycle == 'dated' || _lifecycle == 'recurring') {
      parts.add('add a time');
    }
    return parts.isEmpty ? 'Add a day' : parts.join(' · ');
  }

  String _whereSummary() {
    if (_placeVote && _channel != 'virtual') return 'The group picks';
    final place = _place.text.trim();
    final link = _join.text.trim().isNotEmpty;
    final outside = _setting == 'outdoor' ? ' · outdoors' : (_setting == 'mixed' ? ' · partly outside' : '');
    switch (_channel) {
      case 'virtual':
        return link ? 'Online' : 'Online · add the joining link';
      case 'hybrid':
        return '${place.isEmpty ? 'Add a place' : place} · and online$outside';
      default:
        return place.isEmpty ? 'Add a place' : '$place$outside';
    }
  }

  /// WALK-LOG journey 6, note 13: answers the EVENT has closed, whatever the
  /// host's switch says. A finished event read "RSVPs and spots · Open"
  /// because the row read only `rsvp_closed`, the hand switch – while the
  /// server (`Rsvps.close_reason/2`, shipped as the RSVP payload's
  /// `closed_reason`) had already stopped taking answers. null when the
  /// switch is what decides: open, a deadline, or closed by hand.
  String? get _closedByEvent => switch ('${widget.svc.rsvp?['closed_reason'] ?? ''}') {
        'over' || 'ended' => "Closed – it's over",
        'cancelled' => 'Closed – called off',
        _ => null,
      };

  /// Who, in one line: who can get in, the spots, the money – the things a
  /// host would want to see without opening it.
  String _whoSummary() {
    if (_retro) return _namesHidden ? 'Only you and your co-hosts see who was there' : 'Anyone who opens it sees who was there';
    final rung = EventSettingsDoor.accessRung?.call();
    final cap = _capacity.text.trim();
    final cost = _cost.text.trim();
    final priced = cost.isNotEmpty && num.tryParse(cost) != 0;
    return [
      if (rung != null)
        rung == 'private'
            ? 'Invite-only'
            : rung.startsWith('domain:')
                ? 'Anyone at ${rung.substring(7)}'
                : 'Anyone with the link',
      cap.isEmpty ? 'no limit' : '$cap spots',
      if (_payment == 'chip_in')
        priced ? 'chip-in \$$cost' : 'chip-in'
      else
        priced ? '\$$cost' : 'free',
      // WALK-LOG journey 6, note 13: why answers are closed, when the event
      // closed them, not only the host's switch.
      if (_closedByEvent case final why?) why else if (_rsvpClosed) 'RSVPs closed',
      if (_checkIn) 'check-in on',
      // WALKS-37-40-PLAN §5.
      if (widget.svc.surpriseName case final who?) 'a surprise for $who',
    ].join(' · ').replaceFirstMapped(RegExp(r'^\w'), (m) => m[0]!.toUpperCase());
  }

  String _memoriesSummary() => '${_photosSummary()} · ${_memoryPublic ? 'public memory' : 'private memory'}';

  /// PAST-PLAN: an event added after it happened (owner, Sep 27 2026). Its
  /// Settings keep to what a night that already happened has: the day, the
  /// place, the photos, who sees who was there, and the handover.
  bool get _retro => widget.svc.build?['retro'] == true;

  /// Who sees who was there, on a past event – anyone who can open it, or
  /// only the hosts.
  bool get _namesHidden => _guestList == 'hosts';

  String _photosSummary() {
    final offered = widget.svc.memories['on'] == true || widget.svc.memories['offered'] == true;
    if (offered && !_photoDrop) return 'Off';
    return _photoApproval ? 'You check them first' : 'Shown as they are added';
  }

  /// What the Bigger changes row holds for this host, in its own words.
  List<String> get _biggerChanges => [
        if (!_retro && widget.svc.isOwner) 'run it again or start over',
        if (widget.svc.isOwner) 'hand it over' else if (widget.svc.hostOffer?['for_you'] == true) 'take it over',
        if (!widget.svc.isCancelled && !_retro) 'call it off',
      ];

  /// SETTINGS, AS A SUMMARY. Every row says what the event is set to now and
  /// opens one focused page; nothing on this page is a control. It used to be
  /// one scroll
  /// of twenty-five controls at the same weight — four screens with nowhere
  /// for the eye to land.
  Widget _summaryPage() {
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        // Re-read on every change: a section page saves and comes back, and
        // the row has to say what was saved.
        _readFromSvc();
        final missing = _missing;
        final attention = context.house.headsUp;

        final body = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              ..._bannerSection(),
              // SETTINGS-PLAN §3 (owner, Sep 27 2026): ONE card – the page is
              // the event's settings, so it needs no group titles of its own.
              // Make it yours' Details side (Sep 29 2026) puts the event's
              // name first in it.
              EventPanelCard(
                children: [
                  ...widget.leading,
                  EventPanelRow(
                    icon: Icons.event_outlined,
                    title: 'When',
                    subtitle: _whenSummary(),
                    subtitleColor: (missing.contains('when') || missing.contains('time')) ? attention : null,
                    onTap: () => _open(EventSettingsSection.when),
                  ),
                  EventPanelRow(
                    icon: _channel == 'virtual' ? Icons.videocam_outlined : Icons.place_outlined,
                    title: 'Where',
                    subtitle: _whereSummary(),
                    subtitleColor: (missing.contains('place') || missing.contains('link')) ? attention : null,
                    onTap: () => _open(EventSettingsSection.where),
                  ),
                  EventPanelRow(
                    icon: Icons.group_outlined,
                    title: 'Who',
                    subtitle: _whoSummary(),
                    onTap: () => _open(EventSettingsSection.who),
                  ),
                  EventPanelRow(
                    icon: Icons.photo_outlined,
                    title: 'Memories',
                    subtitle: _memoriesSummary(),
                    onTap: () => _open(EventSettingsSection.memories),
                  ),
                  // MESSAGES moved inside Who (owner, Sep 29 2026): the chat
                  // is People's, and its two switches sit at Who's foot.
                ],
              ),
              // THE BIGGER CHANGES, QUIET (owner, Sep 29 2026): run it again,
              // hand it over, call it off – things a host will hardly ever
              // use – are one muted line under the card, opening the same
              // page. They were a row among the settings.
              if (_biggerChanges.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: InkWell(
                    key: const ValueKey('settings-bigger-changes'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _open(EventSettingsSection.reuse),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                      child: Row(
                        children: [
                          Icon(Icons.more_horiz, size: 18, color: _muted),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _biggerChanges.join(', ').replaceFirstMapped(RegExp(r'^\w'), (m) => m[0]!.toUpperCase()),
                              style: roleStyle(TextRole.rowLine, tokens: _t, house: context.house),
                            ),
                          ),
                          Icon(Icons.chevron_right, size: 18, color: _muted),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        if (widget.embedded) return body;
        return EventPanelPage(title: 'Event settings', child: body);
      },
    );
  }
}

/// DAYS-AND-SLOTS-PLAN §A2: one day's own limit – spots that day, or none of
/// its own. Pops the number, or 'none'.
class _DayLimitPage extends StatefulWidget {
  const _DayLimitPage({required this.label, required this.current});

  final String label;
  final int? current;

  @override
  State<_DayLimitPage> createState() => _DayLimitPageState();
}

class _DayLimitPageState extends State<_DayLimitPage> {
  late final TextEditingController _ctl = TextEditingController(text: widget.current?.toString() ?? '');

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop(int.tryParse(_ctl.text.trim()) ?? 'none');

  @override
  Widget build(BuildContext context) {
    return EventPanelPage(
      title: widget.label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('who-day-limit-field'),
            controller: _ctl,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Spots that day',
              helperText: 'Guests only. A full day shows as full on its chip, and people can wait for a spot.',
              helperMaxLines: 3,
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _done(),
          ),
          const SizedBox(height: 14),
          MimiPrimaryButton(label: 'Done', onPressed: _done),
          if (widget.current != null)
            MimiLink(label: 'No limit of its own', onPressed: () => Navigator.of(context).pop('none')),
        ],
      ),
    );
  }
}

/// WALK 2026-10-09 F13 – the event's clock, picked. Pops `(zone, door)`:
/// zone '' for local times; door says which row it came from.
class _ZonePage extends StatefulWidget {
  const _ZonePage({required this.current, required this.detected});

  final String current;

  /// The zone this device names, '' when it cannot.
  final String detected;

  @override
  State<_ZonePage> createState() => _ZonePageState();
}

class _ZonePageState extends State<_ZonePage> {
  final TextEditingController _q = TextEditingController();

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _pick(String zone, String door) => Navigator.of(context).pop((zone, door));

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens;
    final ink = eventPanelInk(t, house: context.house);
    final q = _q.text.trim().toLowerCase();
    bool hit(String zone) => q.isEmpty || zone.toLowerCase().replaceAll('_', ' ').contains(q);
    final cities = [
      for (final z in kCommonTimeZones)
        if (z != widget.detected && hit(z)) z,
    ];
    final typed = _q.text.trim();
    final offerTyped = looksLikeZone(typed) && !kCommonTimeZones.contains(typed) && typed != widget.detected;
    Widget tick(String zone) => widget.current == zone
        ? Icon(Icons.check_rounded, size: 20, color: ink)
        : const SizedBox(width: 20);

    return EventPanelPage(
      title: 'Time zone',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('zone-search'),
            controller: _q,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'Find a city',
              prefixIcon: Icon(Icons.search, size: 18),
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          EventPanelCard(
            indent: 0,
            children: [
              if (q.isEmpty)
                EventPanelRow(
                  key: const ValueKey('zone-local'),
                  title: 'Local times',
                  subtitle: '6pm means 6pm wherever each person is – for an event in a room',
                  onTap: () => _pick('', 'list'),
                  trailing: tick(''),
                ),
              if (widget.detected.isNotEmpty && hit(widget.detected))
                EventPanelRow(
                  key: const ValueKey('zone-mine'),
                  title: zoneCity(widget.detected),
                  subtitle: 'Your zone · ${widget.detected}',
                  onTap: () => _pick(widget.detected, 'detected'),
                  trailing: tick(widget.detected),
                ),
              if (offerTyped)
                EventPanelRow(
                  key: const ValueKey('zone-typed'),
                  title: 'Use $typed',
                  onTap: () => _pick(typed, 'typed'),
                  trailing: tick(typed),
                ),
              for (final z in cities)
                EventPanelRow(
                  key: ValueKey('zone-$z'),
                  title: zoneCity(z),
                  subtitle: zoneRegion(z).isEmpty ? null : zoneRegion(z),
                  onTap: () => _pick(z, 'list'),
                  trailing: tick(z),
                ),
              if (cities.isEmpty && !offerTyped && !(widget.detected.isNotEmpty && hit(widget.detected)))
                const EventPanelRow(
                  title: 'No city by that name',
                  subtitle: 'Try a bigger city in the same zone, or type its full name – Pacific/Fiji',
                ),
            ],
          ),
        ],
      ),
    );
  }
}
