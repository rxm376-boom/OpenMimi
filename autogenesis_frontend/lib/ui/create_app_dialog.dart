import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/template.dart';
import '../services/device_locale.dart';
import '../services/user_channel_service.dart';
import '../services/funnel_client.dart';
import '../widgets/cadence_picker.dart';
import '../widgets/motif_background.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/mimi_wordmark.dart';
import '../widgets/centered_content.dart';
import '../widgets/event_panel.dart';
import '../widgets/mimi_star.dart';
import '../widgets/prompt_attachment_picker.dart';
import '../widgets/voice_input_button.dart';
import '../widgets/house_palette.dart';
import '../models/user_profile.dart' show TeamSummary;

/// Result of the create dialog: the prompt plus any uploaded attachments
/// (already sitting in S3 — only {kind, url, name} descriptors travel with
/// the create_build push), plus the creation contract's two declared
/// parameters (events pivot):
///   timeShape  {"lifecycle": "dated"|"recurring"|"tbd",
///               "param": ISO date | cadence} — null = "didn't say",
///               intake classifies as before
///   audience   "invite_only" | "link" — null = the default rung
///   details    HOST-PLAN §2 — the optional "More details" declarations
///              (start_time, end_time, location, cost_per_person,
///              cost_currency, capacity, plus_ones_max, rsvp_deadline); the
///              platform stamps them on the event row and acts on them
///   cohostEmails  people invited as co-hosts the moment the event exists
class CreateAppRequest {
  final String prompt;
  final List<Map<String, dynamic>> attachments;
  final Map<String, dynamic>? timeShape;
  final String? audience;
  final Map<String, dynamic>? details;
  final List<String> cohostEmails;

  /// TEAMS-PLAN §2 – "Host as": the team the event is made for, or null for
  /// the person making it.
  final int? teamId;

  /// THE NAME the host typed on the gallery's details step, or null.
  ///
  /// Only that step sets it: on the prompt lane the title comes back from
  /// generation, while a clone used to take the template's own — so every
  /// bake sale anyone ever made was called "Bake Sale" on the rail, on the
  /// share card, in the .ics and in the subject line of every email about it.
  final String? name;

  /// The group picks the PLACE. The other half of "let guests pick", which
  /// until now only ever meant the date — a generation-time constraint like
  /// the look, not a stored column: it tells the builder to design the vote
  /// the platform can already settle.
  final bool placeVote;

  /// THE PAST-EVENT LANE (PAST-PLAN). The host is recording something that
  /// already happened, so this is cloned from the record exemplar with no
  /// model call rather than generated — the caller sends it to
  /// `createPastEvent` instead of `create`/`cloneTemplate`.
  final bool past;
  const CreateAppRequest(
    this.prompt,
    this.attachments, {
    this.timeShape,
    this.audience,
    this.details,
    this.cohostEmails = const [],
    this.placeVote = false,
    this.name,
    this.past = false,
    this.teamId,
  });
}

class CreateAppDialog extends StatefulWidget {
  /// The account's channel. NULL IS THE SIGNED-OUT SHEET (CREATE-PLAN §16,
  /// owner Sep 21 2026): somebody who has not signed in yet can describe what
  /// they are planning first, and sign in on Build. The sheet is the same one —
  /// the sentence and the When chips — minus the three things that need an
  /// account: attachments (they upload), Browse (the occasion wall and its
  /// clone), and the desktop split that holds Browse. See
  /// `signed_out_create.dart` for what happens to the request.
  final UserChannelService? svc;

  /// "I have an account" on the signed-out sheet. Null hides it.
  final VoidCallback? onSignInInstead;
  final VoidCallback? onStartBlank;

  /// Invoked when a template is chosen from the inline rail. The dialog closes
  /// itself first, then this runs (the host opens the read-only preview whose
  /// "Use this template" clones + opens it). When null, the rail is hidden.
  final void Function(AppTemplate template)? onUseTemplate;

  /// THE GALLERY'S DETAILS STEP (the third shell).
  ///
  /// NO LONGER OPENED (owner, Sep 26 2026): "Use this template" makes the
  /// event and opens it in Make it yours, which asks all of this on the real
  /// event. Kept, plumbed, because the past lane ([past]) shares this shell.
  ///
  /// "Use this template" answers WHAT, so this asks the other three questions
  /// with the SAME controls, the same payload getters and the same server
  /// whitelist the create page uses. A clone used to land with no date, no
  /// place, no capacity and no audience rung while the prompt lane collected
  /// every one of them — and a second form would only be a second place for a
  /// declaration to go missing.
  final AppTemplate? detailsFor;

  /// UX-AUDIT-8 M2 — THE SENTENCE THEY ALREADY TYPED, when the last attempt
  /// failed. The failed build itself is still deleted and still never reaches
  /// the rail – a failure is a moment, not a state – but their WORDS are not
  /// the platform's to lose. It comes back in the box they would otherwise be
  /// retyping it into.
  final String? initialPrompt;

  /// The When they had picked, beside [initialPrompt] – the shape
  /// `_timeShapeValue` sends (`{'lifecycle', 'param'}`). Signed out, backing
  /// out of sign-in returns to the sheet with both (the walk, Sep 23 2026).
  /// A single day and a repeat come back; anything fancier is re-picked.
  final Map<String, dynamic>? initialTimeShape;

  /// ADD PAST EVENT (PAST-PLAN §1).
  ///
  /// The same walkthrough as the gallery's details step, for an occasion that
  /// has already happened: a name, the day it was on, where and who. There is
  /// no WHAT step because there is nothing to generate — the record page is
  /// cloned — and no time-shape chips, because a thing that happened happened
  /// on a day.
  ///
  /// The one question that is NOT skippable anywhere else in this dialog is
  /// the day: a record with no date is not a record, and the server refuses it
  /// at the door.
  final bool past;

  /// CREATE-PLAN §11 — RENDER AS A PANE, not as a screen.
  ///
  /// On a desktop-width preview the occasion is drawn in the frame it will
  /// have as an event — the page panelled on the left, its own column on the
  /// right — and this form goes in that column, where the DESK will be once
  /// the thing exists. So the host sizes up the page and fills its details
  /// side by side, and the slot they were typing into becomes the slot that
  /// chases whatever they left.
  ///
  /// No Scaffold, no app bar, no route: a pane hands its answer back through
  /// [onSubmit] because there is nothing to pop.
  final bool pane;

  /// Where the request goes when there is no route to return it on. Set with
  /// [pane]; when null the shells pop as they always have.
  final void Function(CreateAppRequest request)? onSubmit;

  /// CREATE-PLAN §12 — WHAT THE PAGE BESIDE THIS FORM SHOULD BE SHOWING.
  ///
  /// Her ask: "while a user types in the form, the sections she fills can
  /// overwrite whats in the template live". The pane publishes its current
  /// answers here and the preview resolves them as `$context.event`, which is
  /// the whole mechanism — after the masthead rebind a page BINDS the event's
  /// day, venue and address rather than seeding them, so a preview does not
  /// have to rewrite anything to show them. It only has to be told.
  ///
  /// Carries `{details, build}` in the shapes `eventContextFrom` takes.
  final ValueNotifier<Map<String, dynamic>>? live;

  /// CREATE-PLAN §13 — does the occasion beside this form DRAW any of it?
  ///
  /// 45 of 85 templates bind a `$context.event` key and the other 40 bind
  /// none, so on nearly half the gallery a host can fill in a day and a venue
  /// and watch nothing happen. The facts are still being set — they are simply
  /// not on THAT page — and a form that silently does nothing reads as broken.
  /// So it says so, once, quietly.
  final bool previewDrawsFacts;

  const CreateAppDialog({
    super.key,
    required this.svc,
    this.onSignInInstead,
    this.onStartBlank,
    this.onUseTemplate,
    this.detailsFor,
    this.initialPrompt,
    this.initialTimeShape,
    this.past = false,
    this.pane = false,
    this.onSubmit,
    this.live,
    this.previewDrawsFacts = true,
  });

  @override
  State<CreateAppDialog> createState() => _CreateAppDialogState();
}

// The page's two jobs. Describing an event and browsing occasions are not two
// halves of one screen — each reads better with the whole width — so they are
// one toggle rather than two panes.
enum _CreateMode { describe, browse }

/// One question on the details screen: what it is called and what it draws.
///
/// It kept an `answered` predicate while there was a stepper to label — "Next"
/// once there was an answer, "Skip" while there was not. Nothing here was ever
/// REQUIRED (bar the day on a record, which its own button gates), so the
/// label was the only thing that ever read it and it went with the rail.
class _WizardStep {
  final String label;
  final Widget Function() block;

  const _WizardStep(this.label, this.block);
}

class _CreateAppDialogState extends State<CreateAppDialog> {
  _CreateMode _mode = _CreateMode.describe;

  // ── THE WALKTHROUGH ──────────────────────────────────────────────────────
  //
  // One question at a time instead of one long form. The four questions and
  // the fields under them are UNCHANGED — this is a shell over the same
  // blocks, which is why the create contract, the whitelist and the server
  // are all untouched by it.
  //
  // WHAT IS STILL THE ONLY REQUIRED ANSWER. Generation needs a sentence and
  // nothing else; When, Where and Who are things the platform can ACT on when
  // they are there and simply does without when they are not. So every step
  // after the first offers Skip in the same place the primary button sits,
  // and the desk's first-word row chases whatever was left blank.
  /// The details screen's questions, in order. The prompt lane never renders
  /// this list (it asks a sentence and nothing else); the clone and past lanes
  /// lay all of it out on one screen.
  List<_WizardStep> get _wizardSteps => [
    if (_offersWhat)
      _WizardStep('What', _whatBlock)
    else
      _WizardStep('Name', _nameBlock),
    // WHEN, and in the past lane it is the only required answer on the screen
    // — its own button is the gate. See `_whenPastBlock`.
    if (_pastMode)
      _WizardStep('When', _whenPastBlock)
    else
      _WizardStep('When', _whenBlock),
    // A RECORD ASKS FOR A RECORD'S FACTS (2026-09-13, owner). Everything the
    // full Where and Who blocks carry beyond the place and the audience is
    // about people still COMING — plus-ones, spots, cost, a joining link,
    // indoors or out for the weather — and none of it is a fact about last
    // Saturday. The full blocks are untouched for the other lanes.
    if (_pastMode) ...[
      _WizardStep('Where', _wherePastBlock),
      _WizardStep('Who', _whoPastBlock),
    ] else ...[
      _WizardStep('Where', _whereBlock),
      _WizardStep('Who', _whoBlock),
    ],
  ];

  /// THE PROGRESS RAIL IS RETIRED (CREATE-PLAN §4, then §9). Every lane is one
  /// screen.
  ///
  /// It was four steps with Skip under each. Nothing was ever required but the
  /// first, so the walkthrough did not GATE anything — it read as four
  /// obligations the host was ducking, which is worse than a long form and was
  /// the actual complaint. And in the prompt lane it asked for facts the
  /// platform reads out of the sentence anyway: intake returns the time shape,
  /// its parameter, the setting, the channel and the occasion's shape, and now
  /// the place, the start time, the cost and the headcount as well.
  ///
  /// So in the PROMPT lane the questions did not move to a different screen —
  /// they stopped being questions. What is left of them is the confirm on the
  /// wait screen, where most of the answers arrive already filled in.
  ///
  /// The CLONE and PAST lanes still ask, because there is no sentence to read
  /// an answer out of and no wait to confirm on — but they ask it all at once,
  /// and §9's strip on the event page catches whatever is left blank.
  Widget _wizardBody() {
    if (_offersWhat) return _sentenceBody();

    // CREATE-PLAN §9 — AND THE TEMPLATE ROUTE IS ONE SCREEN TOO.
    //
    // Flattening the prompt lane left the GALLERY as the longest path in the
    // product: pick an occasion, preview it, then four steps with Skip under
    // each — the route for people who did not want to write a sentence had
    // become the one with the most screens. The rail is retired here for the
    // same reason it went there: nothing in it was ever required, and a
    // stepper over optional questions reads as obligations rather than as
    // offers.
    //
    // NOTHING WAS TAKEN OUT OF IT. The same blocks in the same order, the
    // locked time shape and its one line still exactly as they were, and "Set
    // this up later" still under the button. What is gone is the machinery
    // between the host and the answers — and whatever they leave blank is now
    // waiting on the event's own page (§9's strip) rather than nowhere.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, step) in _wizardSteps.indexed) ...[
          if (i > 0) SizedBox(height: _page ? 26 : 18),
          step.block(),
        ],
      ],
    );
  }

  Widget _sentenceBody() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _whatBlock(),
      // TEAMS-PLAN §2 – HOST AS, once this person is on a team: themselves or
      // the team, the last pick remembered.
      if ((widget.svc?.hostingTeams ?? const []).isNotEmpty) ...[
        SizedBox(height: _page ? 26 : 18),
        _hostAsBlock(),
      ],
      // THE WHEN CHIPS ARE OFF THIS SCREEN (owner, Sep 26 2026). They sat
      // right under the box and read as the next thing to fill in, so hosts
      // wrote a title ("im throwing a halloween party") and picked the day by
      // hand – the habit the owner wanted gone. The sentence carries the when
      // now, and the line under the box says so. A guess that came out wrong
      // is corrected in Make it yours, where the day AND its kind can be
      // changed on a fresh event (Make it yours' `allowShapeChange`), so the old
      // reason for asking here – "a correction after generation lands too
      // late" – no longer holds. `_sentenceWhenBlock` is kept, unused.
    ],
  );

  // WHEN, on the prompt lane: the SHAPE only. No date picker, cadence or clock
  // here – intake fills the parameter from the sentence when the declaration
  // has none, and the wait screen confirms it. Nothing selected is a real
  // answer ("read it from what I wrote"), so a second tap clears the chip.
  // No Ongoing chip (owner, Sep 15): this is a platform for making gatherings
  // happen.
  //
  // CORRECTION (owner, Sep 15, seeing it on screen): "it doesn't always say the
  // exact date and not having that as a follow-up feels like a gap." So the
  // chip ASKS. Picking "One day" opens the date picker the way the gallery lane
  // does (`_selectTimeShape`), the chip then reads the day it got, and a repeat
  // gets its rhythm underneath. Both stay OPTIONAL — dismiss the picker and the
  // declaration is still just the shape, with the sentence carrying the day.
  // The rest of the When facts (start/end time, RSVP by, runs-until) stay on the
  // wait screen's form: they are facts the page binds, not structure the model
  // builds from, and the sheet is not the form.
  //
  // HIDDEN, NOT DELETED (owner, Sep 26 2026): off the sentence screen – see
  // `_sentenceBody`. Kept for the house rule on hidden-but-plumbed code.
  // ignore: unused_element
  Widget _sentenceWhenBlock() => _section(
    'When',
    'Optional – Mimi reads it from your sentence if you skip it.',
    Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final s in _timeShapes)
              ChoiceChip(
                avatar: Icon(s.$3, size: 15),
                // The chip keeps its own icon when lit; the fill says it is
                // picked. Material's checkmark drew over the icon as a dark
                // disc, which read as a different control (the walk, Sep 23).
                showCheckmark: false,
                // The picked day IS the chip's label once there is one, so the
                // answer is visible without a second row.
                label: Text(
                  _chipLabel(s),
                  style: const TextStyle(fontSize: MimiType.rowLine),
                ),
                visualDensity: VisualDensity.compact,
                selected: _chipKey == s.$1,
                onSelected: (sel) => _selectTimeShape(sel ? s.$1 : null),
              ),
          ],
        ),
        // SEVERAL DAYS — the first and the last day, on their own row (see
        // `_spanRow`).
        if (_timeShape == 'dated' && _severalDays) ...[
          const SizedBox(height: 8),
          _spanRow(),
        ],
        // ONE DAY — which day. Tapping the chip already opened this picker; the
        // row is how a host reopens it after dismissing, and how they take the
        // day back off without losing the shape.
        if (_timeShape == 'dated' && !_severalDays) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ActionChip(
                avatar: Icon(Icons.event_outlined, size: 15, color: context.house.body),
                label: Text(
                  _date == null ? 'Pick the day' : 'Change the day',
                  style: const TextStyle(fontSize: MimiType.caption),
                ),
                visualDensity: VisualDensity.compact,
                backgroundColor: context.house.card,
                side: BorderSide(color: context.house.hairline),
                onPressed: _pickDate,
              ),
              if (_date != null)
                ActionChip(
                  avatar: const Icon(Icons.close, size: 15),
                  label: const Text('No day yet', style: TextStyle(fontSize: MimiType.caption)),
                  visualDensity: VisualDensity.compact,
                  backgroundColor: context.house.card,
                  side: BorderSide(color: context.house.hairline),
                  onPressed: () => setState(() => _date = null),
                ),
            ],
          ),
        ],
        // REPEATS — the rhythm, the same picker and the same closed grammar the
        // gallery lane writes (`CadencePicker` → "weekly:wed").
        if (_timeShape == 'recurring') ...[
          const SizedBox(height: 8),
          CadencePicker(
            value: _cadence,
            compact: true,
            guessDay: false,
            onChanged: (v) => setState(() => _cadence = v),
          ),
        ],
        if (_timeBlurbs[_chipKey] != null) _chipLine(_timeBlurbs[_chipKey]!),
      ],
    ),
  );

  // "9/26/2026" — one spelling of a picked day, shared by the chips that show
  // one, so two rows can never format the same date two ways.
  String _dayLabel(DateTime d) => '${d.month}/${d.day}/${d.year}';

  /// SEVERAL DAYS (MULTIDAY-PLAN): two small chips, first day and last day,
  /// in the same register as "Pick the day". A Wrap, so at the largest text
  /// the second drops under the first instead of running off a small device.
  Widget _spanRow() => Wrap(
    spacing: 8,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      ActionChip(
        avatar: Icon(Icons.event_outlined, size: 15, color: context.house.body),
        label: Text(
          _date == null ? 'First day' : 'From ${_dayLabel(_date!)}',
          style: const TextStyle(fontSize: MimiType.caption),
        ),
        visualDensity: VisualDensity.compact,
        backgroundColor: context.house.card,
        side: BorderSide(color: context.house.hairline),
        onPressed: _pickFirstOfSpan,
      ),
      ActionChip(
        avatar: Icon(Icons.last_page, size: 15, color: context.house.body),
        label: Text(
          _lastDay == null ? 'Last day' : 'Until ${_dayLabel(_lastDay!)}',
          style: const TextStyle(fontSize: MimiType.caption),
        ),
        visualDensity: VisualDensity.compact,
        backgroundColor: context.house.card,
        side: BorderSide(color: context.house.hairline),
        // The last day is counted from the first, so it waits for one.
        onPressed: _date == null ? null : _pickLastDay,
      ),
    ],
  );

  /// The longest span the platform keeps: first day to last, inclusive
  /// (`Build.max_span_days`, 62). The picker stops there rather than letting
  /// the server refuse it.
  static const _maxSpanDays = 62;

  // The first day of a span. Moving it keeps the length, the same rule the
  // server applies to a moved start (`Occurrence.carried_end`): a Fri–Sun
  // weekend moved a week is still Fri–Sun.
  Future<void> _pickFirstOfSpan() async {
    final before = _date;
    await _pickDate();
    final after = _date;
    if (!mounted || after == null) return;
    final last = _lastDay;
    if (before != null && last != null && after != before) {
      final length = _daysBetween(before, last);
      setState(() => _lastDay = DateTime(after.year, after.month, after.day + length));
    } else if (before == null && last == null) {
      // The first pass through: straight on to the last day, the way One day
      // walks straight into its picker.
      await _pickLastDay();
    }
  }

  Future<void> _pickLastDay() async {
    final first = _date;
    if (first == null) return;
    final earliest = DateTime(first.year, first.month, first.day + 1);
    final latest = DateTime(first.year, first.month, first.day + _maxSpanDays - 1);
    final current = _lastDay;
    final initial = current != null && !current.isBefore(earliest) && !current.isAfter(latest)
        ? current
        : DateTime(first.year, first.month, first.day + 2);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(latest) ? latest : initial,
      firstDate: earliest,
      lastDate: latest,
      helpText: 'The last day is',
    );
    if (picked != null && mounted) setState(() => _lastDay = picked);
  }

  /// Whole calendar days from [a] to [b], on UTC dates so a daylight-saving
  /// change between them cannot lose one.
  static int _daysBetween(DateTime a, DateTime b) =>
      DateTime.utc(b.year, b.month, b.day)
          .difference(DateTime.utc(a.year, a.month, a.day))
          .inDays;

  Widget _chipLine(String text) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      text,
      style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: context.house.muted),
    ),
  );

  /// The footer. `primary` is what the LAST step submits with — the create
  /// lane's Build button, or the details step's own — so the walkthrough
  /// never grows a second way to make an event.
  ///
  /// ONE BUTTON, NOT TWO. Skip and Next would do exactly the same thing, and
  /// two buttons with one effect is a question about the interface rather than
  /// about the event. The label carries the meaning instead.
  Widget _wizardNav({required Widget primary, Widget? tertiary, bool wide = false}) {
    // Every lane is one screen now, so there is one footer: the way out, the
    // escape, and the way on. `wide` is still taken because the shells pass
    // it and the primary they hand in is already styled for their width.
    //
    // STACKED AT LARGE TEXT. On one row, Cancel, "Set this up later" and the
    // primary ran 194px off a 320px device at 3.1x (the gallery lane – found
    // when the multiday tests moved there, Sep 26 2026). The way on goes on
    // top, full width; the two ways out wrap under it.
    if (MediaQuery.textScalerOf(context).scale(14) / 14 >= 1.6) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          primary,
          const SizedBox(height: 6),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            children: [
              MimiLink(
                onPressed: () => Navigator.of(context).pop(),
                label: 'Cancel',
              ),
              ?tertiary,
            ],
          ),
        ],
      );
    }
    return Row(
      children: [
        MimiLink(
          onPressed: () => Navigator.of(context).pop(),
          label: 'Cancel',
        ),
        if (tertiary != null) ...[const SizedBox(width: 4), tertiary],
        const SizedBox(width: 10),
        Expanded(child: primary),
      ],
    );
  }

  // The details step gets the page's layout for the same reason the page has
  // it: tiles with a sentence on them beat chips with a word.
  //
  // NOT IN A PANE. A tile is a word plus a sentence, and seven of them stacked
  // one-per-row in a 340pt column is a scroll where a form should be. The pane
  // takes the chip layout and the questions stay the same questions. (Every
  // other shell is a page: the compact 480px dialog had no caller and went,
  // CLEANUP-PLAN §9 row 6.)
  bool get _page => !widget.pane;

  /// The signed-out sheet (see [CreateAppDialog.svc]).
  bool get _signedOut => widget.svc == null;

  /// Recording something that already happened.
  bool get _pastMode => widget.past;

  AppTemplate? get _details => widget.detailsFor;

  // WHAT is the one question a template has already answered, so the details
  // step does not ask it — which is also why the cost field, which lives under
  // WHAT on the create page, moves to WHO there.
  bool get _offersWhat => _details == null && !_pastMode;

  // THE TIME SHAPE COMES WITH THE OCCASION. Every template declares its
  // category, which IS its archetype, and the server resolves that to a shape
  // — so the gallery already knows a book club repeats and a date poll is
  // waiting on a vote. The details step states it and asks only for its
  // PARAMETER, which is the half a host supplies.
  //
  // The other three stay on screen, greyed: they are what Mimi builds
  // elsewhere, and a host should know they exist. Changing THIS page's shape
  // is not what the control would do — the page's own copy is written for one
  // Saturday, so a host who wants a monthly bake sale is better served by
  // describing one on the create page, which will build a page that repeats.
  bool get _shapeLocked => _details?.timeShape != null;

  String get _whenHint {
    if (!_shapeLocked) return 'One day, several days, a repeat, or a target – and the group can pick the day.';
    // The occasion decides the day WITH its guests: the shape underneath is
    // still dated (or recurring), which is what the tiles now show.
    if (_decideTogether) {
      return _timeShape == 'recurring'
          ? 'This one repeats – the group picks which night.'
          : 'Guests vote on the day and you lock one in.';
    }
    switch (_timeShape) {
      case 'recurring':
        return 'This one repeats – set the rhythm.';
      default:
        return 'This one happens on a day – pick it.';
    }
  }

  // What each contract answer MEANS. On a 380px dialog there is room for a
  // word; on the page there is room for the sentence that stops somebody
  // guessing, which is the whole reason the page is worth having.
  static const Map<String, String> _timeBlurbs = {
    'dated': 'A single date. Mimi counts down to it.',
    'several': 'A trip, a festival, a long weekend – on everyone\'s home every day it runs.',
    'recurring': 'Every week or month. Each round resets itself.',
  };

  static const Map<String, String> _audienceBlurbs = {
    'invite_only': 'Only people you invite. A link-holder has to ask.',
    'link': 'Anyone holding the link is in. The usual choice.',
  };

  final _ctrl = TextEditingController();
  final _pickerKey = GlobalKey<PromptAttachmentPickerState>();
  List<Map<String, dynamic>> _attachments = [];
  bool _attachmentUploading = false;

  // CREATION CONTRACT (events pivot): prompt + time shape + audience shape.
  // Both are optional one-tap declarations that travel as structured params
  // (create_build's time_shape / audience) — the platform stamps lifecycle
  // and visibility from them and intake stops guessing its hardest fields.
  // The date also still folds into the prompt ("Happening on …"), which the
  // engine reads well; headcount stays a prompt-only modifier.
  DateTime? _date;
  String? _timeShape; // 'dated' | 'recurring' | null
  // ROUND-DAY-PLAN: the other way a date is left open – the host announces
  // it later, and nobody votes. Mutually exclusive with `_decideTogether`.
  bool _announceLater = false;
  // Who sets each round's day on a repeat whose day changes ('host' |
  // 'guests'); read only while the cadence is weekly:any / monthly:any.
  String _roundDayBy = 'host';
  // MULTIDAY-PLAN: "Several days" – a dated event with a LAST day. The first
  // day is `_date`; `_lastDay` is inclusive and always after it.
  bool _severalDays = false;
  DateTime? _lastDay;
  // The value is the group's to pick. Rides ON a shape rather than replacing
  // one: dated + decide = which DAY (a DatePoll settles it), recurring +
  // decide = which repeating SLOT (an AvailabilityGrid does). Both go to the
  // server as lifecycle "tbd" with the shape as the param.
  bool _decideTogether = false;
  // ROUNDS-PLAN §1: the whole closed cadence grammar (CadencePicker), not
  // just daily/weekly — a monthly book club used to have no chip to tap.
  String? _cadence;
  String? _audience; // 'invite_only' | 'link' | 'domain:<domain>' | null

  /// TEAMS-PLAN §2 – "Host as": a team id, or null for yourself.
  int? _hostAs;

  // HOST-PLAN §2: every one of these exists because the platform ACTS on it
  // (.ics, share card, the Rsvp primitive, reminders). They used to sit
  // together behind one collapsed "More details" — a grouping by how optional
  // a field is, which is the platform's concern. They are now grouped by the
  // question they answer, and the three most events never use open in place.
  bool _showCost = false;
  bool _showAddress = false;
  // WHERE: the place is known, or the group decides. The second is a
  // declaration the builder acts on, not a field left blank.
  bool _placeVote = false;
  // VIRTUAL-PLAN §5.4. 'in_person' | 'virtual' | 'hybrid' | null (unsaid,
  // which the server reads as in_person and every event before this axis has).
  String? _channel;
  // SERIES-END: the last day of a repeat, when the host already knows it.
  DateTime? _seriesEnd;
  bool _showCapacity = false;
  bool _showCohosts = false;

  // An optional field is "open" if it was asked for OR already carries text —
  // so a form rebuilt from state never hides a value the host typed.
  bool get _costOpen => _showCost || _costCtrl.text.trim().isNotEmpty;
  bool get _addressOpen => _showAddress || _addressCtrl.text.trim().isNotEmpty;
  bool get _capacityOpen =>
      _showCapacity || _capacityCtrl.text.trim().isNotEmpty;
  bool get _cohostsOpen => _showCohosts || _cohostsCtrl.text.trim().isNotEmpty;

  // The readable form of MimiBrand.skyBlue. The brand blue is #87CEEB, which
  // is ~1.8:1 on white — fine as a wash behind something, invisible as a
  // 16px icon. Field icons and "Add" chips use this so they READ as the
  // interactive part of the row instead of dissolving into the label grey.
  Color get _accent => context.house.ink;
  TimeOfDay? _startTime;
  TimeOfDay? _endTime;
  final _placeCtrl = TextEditingController();
  final _joinCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _costCtrl = TextEditingController();
  final _capacityCtrl = TextEditingController();
  final _cohostsCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  int? _plusOnesMax; // null = unlimited, 0 = none
  // CARE-PLAN §2a: where it happens (outdoor | indoor | mixed); null = let
  // intake guess from the prompt.
  String? _setting;
  DateTime? _rsvpDeadline;

  static const _plusOnesChoices = <(int?, String)>[
    (null, 'Any +1s'),
    (0, 'No +1s'),
    (1, 'Up to 1'),
    (2, 'Up to 2'),
  ];

  String _hhmm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The declared details as the server whitelists them; null when the
  /// section was left untouched.
  Map<String, dynamic>? get _detailsPayload {
    final m = <String, dynamic>{};
    if (_startTime != null) m['start_time'] = _hhmm(_startTime!);
    if (_endTime != null) m['end_time'] = _hhmm(_endTime!);
    final place = _placeCtrl.text.trim();
    final address = _addressCtrl.text.trim();
    if (place.isNotEmpty || address.isNotEmpty) {
      m['location'] = {
        if (place.isNotEmpty) 'name': place,
        if (address.isNotEmpty) 'address': address,
      };
    }
    final cost = _costCtrl.text.trim().replaceAll(RegExp(r'[^0-9.]'), '');
    if (cost.isNotEmpty) {
      // NO CURRENCY HERE. This used to send a hardcoded "USD" — in three files
      // — so an event was denominated by the code rather than by its host, and
      // a host in London got a "$" on their own page. The server stamps it
      // from the host's own locale, which is the table $context.caller_currency
      // already comes from.
      m['cost_per_person'] = cost;
    }
    final cap = int.tryParse(_capacityCtrl.text.trim());
    if (cap != null && cap > 0) m['capacity'] = cap;
    if (_plusOnesMax != null) m['plus_ones_max'] = _plusOnesMax;
    if (_rsvpDeadline != null) m['rsvp_deadline'] = _iso(_rsvpDeadline!);
    // CARE-PLAN §2a: a declared setting beats intake's guess.
    if (_setting != null) m['setting'] = _setting;
    // VIRTUAL-PLAN §1: same rule for the channel and the link. Both are
    // already on Build.details_fields, so this needed no new server door —
    // `apply_creation_declarations` writes them through set_event_details
    // like every other declared detail.
    if (_channel != null) m['channel'] = _channel;
    final join = _joinCtrl.text.trim();
    if (join.isNotEmpty) m['join_url'] = join;
    // VIRTUAL-PLAN §M2, and the ONE inference on this sheet. An event people
    // join on a link has no local wall clock — 6pm means six o'clock where
    // each guest is standing — so a floating calendar entry is not neutral,
    // it is confidently wrong for everybody in another zone. The creator's
    // own zone is the one the time was typed in. Visible and clearable
    // afterwards on the details sheet; an in-person event sends nothing and
    // keeps the floating times it has always had.
    if (_channel == 'virtual' || _channel == 'hybrid') {
      final tz = DeviceLocale.ianaTimezone();
      if (tz != null && tz.isNotEmpty) m['time_zone'] = tz;
    }
    return m.isEmpty ? null : m;
  }

  List<String> get _cohostEmails => _cohostsCtrl.text
      .split(RegExp(r'[,\s;]+'))
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.contains('@'))
      .toSet()
      .take(5)
      .toList();

  Future<void> _pickTime(bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start
          ? (_startTime ?? const TimeOfDay(hour: 18, minute: 0))
          : (_endTime ?? _startTime ?? const TimeOfDay(hour: 21, minute: 0)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (start) {
        _startTime = picked;
      } else {
        _endTime = picked;
      }
    });
  }

  Future<void> _pickDeadline() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _rsvpDeadline ?? (_date ?? now.add(const Duration(days: 3))),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365 * 2)),
      helpText: 'RSVPs close on',
    );
    if (picked == null || !mounted) return;
    setState(() => _rsvpDeadline = picked);
  }

  // ── the four questions ─────────────────────────────────────────────────────
  //
  // Everything a host declares here answers WHAT, WHEN, WHERE or WHO, so the
  // form is those four and nothing else. A start time is not a "more detail"
  // — it is part of WHEN. The old collapsed block grouped fields by how
  // optional they were; every field it held is still here, under the question
  // it actually answers.
  //
  // Three inputs most events never use (an exact address, a cost, co-hosts)
  // stay behind an "Add …" until asked for — inside their own section, and
  // already open if they carry text.

  Widget _section(String label, String? hint, Widget child) {
    if (!_page) {
      // 380px has room for a word, not a sentence — same rule as the chips.
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FieldLabel(label),
          const SizedBox(height: 6),
          child,
        ],
      );
    }
    // The house section heading (widgets/mimi_ui.dart): brand face, 17.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MimiHeading(label, hint: hint),
        const SizedBox(height: 10),
        child,
      ],
    );
  }

  // A FIELD, MADE LIGHT.
  //
  // An underline and a coloured icon instead of a full box. Five outlined
  // boxes down a page read as paperwork; the same five facts on hairlines read
  // as lines of a poster, which is what they will become. The floating label
  // stays — dropping it the way Partiful does works at six fields and stops
  // working at ours, because a filled-in "20" with no label is a number
  // nobody can name.
  Widget _lightField({
    required TextEditingController controller,
    required IconData icon,
    required String label,
    String? hint,
    String? helper,
    String? prefixText,
    TextInputType? keyboard,
    bool notify = false,
    double? width,
  }) {
    final field = TextField(
      controller: controller,
      keyboardType: keyboard,
      onChanged: notify ? (_) => setState(() {}) : null,
      style: const TextStyle(fontSize: MimiType.rowTitle),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        prefixText: prefixText,
        isDense: true,
        contentPadding: const EdgeInsets.fromLTRB(2, 10, 0, 8),
        prefixIcon: Icon(icon, size: 18, color: context.house.body),
        prefixIconConstraints: const BoxConstraints(minWidth: 30),
        labelStyle: TextStyle(color: context.house.faint, fontSize: MimiType.body),
        helperStyle: TextStyle(color: context.house.faint, fontSize: MimiType.caption),
        border: UnderlineInputBorder(
          borderSide: BorderSide(color: context.house.hairline),
        ),
        enabledBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: context.house.hairline),
        ),
        focusedBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: _accent, width: 1.6),
        ),
      ),
    );

    if (width == null) return field;
    return Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(width: width, child: field),
    );
  }

  // "+ Spots"  "+ Co-hosts" — one row of small pills per section, rather than
  // a sentence-long link per field. A field that is off by default opens from
  // here and never closes: clearing it is how you take it back.
  // The house pill, small: grey ground, blue ink, no outline.
  // WHAT — the sentence the page is generated from, plus the one number that
  // belongs to the occasion itself rather than to its clock or its people.
  // No hint beside "What" (walk, Sep 28 2026): the intro above says "describe
  // it in a sentence" and the line under the box says what to put in it – a
  // third way of saying the same thing sat between them.
  /// TEAMS-PLAN §2: who the event is made for – you, or a team you organize
  /// for. The team's look, colours and starting place come with it, guests see
  /// the team as the host, and its organizers run it with you.
  Widget _hostAsBlock() => _section(
    'Host as',
    null,
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          key: const ValueKey('create-host-as-you'),
          avatar: const Icon(Icons.person_outline, size: 15),
          showCheckmark: false,
          label: const Text('You', style: TextStyle(fontSize: MimiType.rowLine)),
          visualDensity: VisualDensity.compact,
          selected: _hostAs == null,
          onSelected: (_) => _pickHostAs(null),
        ),
        for (final t in widget.svc?.hostingTeams ?? const <TeamSummary>[])
          ChoiceChip(
            key: ValueKey('create-host-as-${t.id}'),
            avatar: const Icon(Icons.groups_outlined, size: 15),
            showCheckmark: false,
            label: Text(t.name, style: const TextStyle(fontSize: MimiType.rowLine)),
            visualDensity: VisualDensity.compact,
            selected: _hostAs == t.id,
            onSelected: (_) => _pickHostAs(t.id),
          ),
      ],
    ),
  );

  void _pickHostAs(int? teamId) {
    setState(() => _hostAs = teamId);
    widget.svc?.rememberHostAs(teamId);
  }

  Widget _whatBlock() => _section(
    'What',
    null,
    Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _promptField(),
        // SAY WHEN IN THE SENTENCE (owner, Sep 26 2026). What and when only:
        // "who" is hard to say in plain words, and a place needs an exact
        // address nobody types into a sentence – Make it yours asks for both.
        Padding(
          padding: const EdgeInsets.only(top: 8, left: 4),
          child: Text(
            'Say what it is and when – Mimi fills in the rest.',
            style: TextStyle(fontSize: _page ? MimiType.body : MimiType.rowLine, color: context.house.muted),
          ),
        ),
        SizedBox(height: _page ? 12 : 10),
        // No look picker and no past-event door here. Mimi chooses the look
        // and the host restyles on the wait screen, where the event's own
        // artwork repaints under every tap (Autogenesis.DeclaredTheme); past
        // events are added from the memories wall. Cost is a stored fact the
        // confirm shows, and intake reads "$10 a head" out of the sentence.
      ],
    ),
  );

  // Cost per person sits under WHO, next to the other conditions on coming, on
  // every lane that renders WHO. It used to sit under WHAT on the create page
  // as well; CREATE-PLAN §4 moved that copy to the confirm on the wait screen,
  // where a cost intake read out of the sentence is already filled in.
  Widget _costField() => _lightField(
    controller: _costCtrl,
    icon: Icons.payments_outlined,
    label: 'Cost per person',
    prefixText: '\$ ',
    keyboard: const TextInputType.numberWithOptions(decimal: true),
    notify: true,
    width: 220,
  );

  // WHERE — the place guests read, whether it is outside, and (rarely) the
  // address a map app opens. The two are separate fields on purpose:
  // "Sam's place" is the answer; 114 Elm St is the direction.
  // Same rule the time-shape tiles follow: the STATE is cleared with the
  // choice, so a host who typed an address and then handed the place to the
  // group cannot still ship the address.
  void _setPlaceVote(bool v) {
    setState(() {
      _placeVote = v;
      if (v) {
        // Both, and for the same reason: a venue and an address typed before
        // the vote would ship as the event's settled place, which is the one
        // thing the host has just said is not decided.
        _placeCtrl.clear();
        _addressCtrl.clear();
        _showAddress = false;
      }
    });
  }

  /// IS THE CHANNEL QUESTION LIVE — VIRTUAL-PLAN §5.2.
  ///
  /// In the PROMPT lane there is no occasion yet, so there is nothing to hide
  /// it on: the chips are what make the rest of this block ask the right
  /// question, and a host describing a call from scratch would otherwise be
  /// asked for a street and given nowhere to put the link. Intake reads the
  /// prompt as a second chance, not a first one.
  ///
  /// In the CLONE lane the occasion is known, so the corpus answers: asked on
  /// the eleven the answer changes (`channel_flexible`), silent on the
  /// co-located ones where the room is the point and on the tools where
  /// nobody attends anything. A template that DECLARES a channel has already
  /// answered and is not asked either.
  bool get _asksChannel => _offersWhat || (_details?.channelFlexible ?? false);

  /// There is a place to be at. Unsaid counts, which is what keeps every
  /// event created before the channel axis behaving exactly as it did.
  bool get _hasPlace => _channel != 'virtual';

  /// There is a link to be at.
  bool get _hasLink => _channel == 'virtual' || _channel == 'hybrid';

  void _setChannel(String? v) => setState(() {
        _channel = v;
        // Same rule the time-shape tiles and the place vote follow: the
        // STATE is cleared with the choice, so a host who typed an address and
        // then said "online" cannot still ship the address, and one who typed
        // a link and then said "in person" cannot ship the link.
        if (!_hasPlace) {
          _placeCtrl.clear();
          _addressCtrl.clear();
          _showAddress = false;
          _setting = null;
          _placeVote = false;
        }
        if (!_hasLink) _joinCtrl.clear();
      });

  Widget _whereBlock() => _section(
    'Where',
    // The subtitle answers the question the block is actually asking. On an
    // occasion where the channel is not in question, offering "a link" in the
    // sentence and then not offering the field is the sheet contradicting
    // itself.
    _asksChannel
        ? 'A place, a link, or both.'
        : (_hasLink ? 'Where people join.' : 'Where it happens.'),
    Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // VIRTUAL-PLAN §1: the channel comes FIRST because it decides what the
        // rest of this block should even ask for. A virtual event has no
        // street, no map and no weather, and asking for them is how a host
        // ends up typing "Zoom" into a field the platform announces,
        // geocodes and privacy-gates as an address — which is exactly what
        // the field's own hint used to invite.
        // THE ONE SWITCH (pattern 3), "Not said" still an answer.
        if (_asksChannel)
          EventPanelChoice<String>(
            platform: true,
            question: 'How people get there',
            value: _channel,
            clearLabel: 'Not said',
            onClear: () => _setChannel(null),
            options: [
              for (final c in _channels) PanelOption(c.$1, c.$2, key: ValueKey('create-channel-${c.$1}')),
            ],
            onChanged: _setChannel,
          ),
        if (_asksChannel) SizedBox(height: _page ? 12 : 10),
        if (_hasLink) ...[
          _lightField(
            controller: _joinCtrl,
            icon: Icons.videocam_outlined,
            label: 'Joining link',
            hint: 'Zoom, Meet, Discord – wherever people join',
            notify: true,
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: Text(
              // The floor, said in the host's language rather than the
              // platform's. It is not a setting they can turn off, so it is
              // stated as a fact about the page, not offered as a choice.
              'Only people who have answered see the link – and never before '
              'you reveal the details.',
              style: TextStyle(fontSize: MimiType.caption, color: context.house.muted, height: 1.35),
            ),
          ),
          SizedBox(height: _page ? 12 : 10),
        ],
        // Everything below is about a STREET, so a virtual event is not asked
        // any of it. `_hasPlace` is true when the host has not said, which is
        // what makes this block identical to what it was for every event that
        // predates the channel axis.
        if (_hasPlace) ...[
        // THE PLACE VOTE WAS A GENERATION-TIME CONSTRAINT, and a clone never
        // generates, so this was the prompt lane's alone. Not any more
        // (GROUP-PICKS, 2026-09-13): the platform puts the vote on the page
        // itself, so a gallery clone takes one exactly as a generated page
        // does. Never on a record — nobody votes on where last Saturday was.
        if (!_pastMode) ...[
          EventPanelChoice<bool>(
            platform: true,
            question: 'Where',
            value: _placeVote,
            options: const [
              PanelOption(false, 'I know where', key: ValueKey('create-place-known')),
              PanelOption(true, 'Let the group decide', key: ValueKey('create-place-vote')),
            ],
            onChanged: _setPlaceVote,
          ),
          SizedBox(height: _page ? 12 : 10),
        ],
        if (_placeVote)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              // A clone has no description to seed from; only the prompt
              // lane can say "name them up there".
              _offersWhat
                  ? "Guests vote on where, and you lock one in. Name any options up "
                      "in the description – Mimi seeds the vote with them, and anyone "
                      "can add more."
                  : "Guests suggest places and vote, and you lock one in.",
              style: TextStyle(fontSize: MimiType.caption, color: context.house.muted, height: 1.35),
            ),
          )
        else
          _lightField(
            controller: _placeCtrl,
            icon: Icons.place_outlined,
            label: 'Where',
            hint: "Sam's place, the park pavilion, the community hall…",
            notify: true,
          ),
        SizedBox(height: _page ? 12 : 10),
        // An exact address for a place nobody has picked is a field that can
        // only be wrong, so it is not offered while the group is deciding.
        if (_placeVote)
          const SizedBox.shrink()
        else if (_addressOpen)
          _lightField(
            controller: _addressCtrl,
            icon: Icons.map_outlined,
            label: 'Address',
            hint: 'What a map app opens',
            // CREATE-PLAN §12: so the page beside the pane can show it as it
            // is typed. Costs a rebuild per keystroke on a form that is
            // already rebuilding for the venue in the field above.
            notify: true,
          )
        else
          EventPanelCard(platform: true, children: [
            EventPanelRow.add(
              platform: true,
              key: const ValueKey('create-add-address'),
              icon: Icons.map_outlined,
              title: 'Add the address',
              subtitle: 'What a map app opens',
              onTap: () => setState(() => _showAddress = true),
            ),
          ]),
        SizedBox(height: _page ? 12 : 10),
        // Is any of it outside – the one switch, "Not said" still an answer.
        EventPanelChoice<String>(
          platform: true,
          question: 'Is any of it outside?',
          value: _setting,
          clearLabel: 'Not said',
          onClear: () => setState(() => _setting = null),
          options: const [
            PanelOption('outdoor', 'Outdoors', meaning: 'Mimi watches the forecast, heat and sunset for you.'),
            PanelOption('indoor', 'Indoors'),
            PanelOption('mixed', 'Both', meaning: 'Mimi watches the forecast, heat and sunset for you.'),
          ],
          onChanged: (v) => setState(() => _setting = v),
        ),
        ],
      ],
    ),
  );


  // WHERE, in the past lane: the place, and only the place. No address (a map
  // to somewhere you have already been), no indoors/outdoors (it feeds the
  // weather watch, and the weather has happened), no channel or joining link
  // (nobody is joining). The same controller the full block drives, so the
  // payload getter is unchanged.
  Widget _wherePastBlock() => _section(
    'Where',
    'Where it was.',
    _lightField(
      controller: _placeCtrl,
      icon: Icons.place_outlined,
      label: 'Where',
      hint: "Sam's place, the park pavilion, the community hall…",
    ),
  );

  // WHO, in the past lane: the audience rung and nothing else. It is still a
  // real question on a record — it decides who can see the event and its
  // photos — but plus-ones, spots, cost and co-hosts are all about people
  // who are still to come.
  static const Map<String, String> _pastAudienceBlurbs = {
    'invite_only': 'Only people you invite can see it.',
    'link': 'Anyone holding the link can see it.',
    'domain': 'Anyone with a {domain} address can see it.',
  };

  Widget _whoPastBlock() => _section(
    'Who',
    'Who can see it.',
    _audienceChoice(_pastAudienceBlurbs),
  );

  /// Who can get in, as the one switch with the answer's meaning under it –
  /// both lanes, page and dialog alike. "Not said" is still an answer.
  Widget _audienceChoice(Map<String, String> blurbs) => EventPanelChoice<String>(
        platform: true,
        question: 'Who can get in',
        value: _audience,
        clearLabel: 'Not said',
        onClear: () => setState(() => _audience = null),
        options: [
          for (final a in _audiences) PanelOption(a.$1, a.$2, meaning: blurbs[a.$1], key: ValueKey('create-audience-${a.$1}')),
          // TEAMS-PLAN §1: "Anyone at lincoln.edu", for each domain this host
          // has a confirmed address at. The server reads `domain:<domain>`.
          for (final d in widget.svc?.myProfile?.doorDomains ?? const <String>[])
            PanelOption('domain:$d', 'Anyone at $d',
                meaning: blurbs['domain']?.replaceAll('{domain}', d),
                key: ValueKey('create-audience-domain-$d')),
        ],
        onChanged: (v) => setState(() => _audience = v),
      );

  // DECIDE TOGETHER IS NOT A SHAPE. "Let guests pick" used to sit here as a
  // fourth peer, which said that an event either happens on a day, or repeats,
  // or is a goal, or is decided by the group — as if the last were a different
  // KIND of thing. It is not: it is the parameter being missing, and it can be
  // missing from more than one shape. "We're doing this on a day, the group
  // picks which" and "we repeat weekly, the group picks which night" are the
  // same sentence about two different shapes, and only the first was sayable.
  // So the shapes are three, and not knowing the value yet is an option ON
  // one (see _decideTogether).
  //
  // MULTIDAY-PLAN (owner, Sep 19 2026) added "Several days"; UX-AUDIT-9 (Sep 20
  // 2026) retired `goal` as a shape, so its chip went with it. THREE chips –
  // One day · Several days · Repeats. "Several days" is not a separate shape:
  // it is `dated` with a last day, so it keys the chip as 'several' and
  // everything that asks "is this dated?" still reads `_timeShape == 'dated'`
  // (see `_chipKey`).
  static const _timeShapes = <(String, String, IconData)>[
    ('dated', 'One day', Icons.event),
    ('several', 'Several days', Icons.date_range),
    ('recurring', 'Repeats', Icons.repeat),
  ];

  /// The chip that is lit: the shape, except that a dated event with a last
  /// day wanted lights "Several days" rather than "One day".
  String? get _chipKey =>
      _timeShape == 'dated' && _severalDays ? 'several' : _timeShape;

  /// The shape a chip stands for – "Several days" is a dated event.
  static String _shapeOfChip(String key) => key == 'several' ? 'dated' : key;

  /// A chip's label: the picked day on One day, the picked span on Several
  /// days, otherwise its name.
  String _chipLabel((String, String, IconData) s) {
    if (s.$1 == 'dated' && !_severalDays && _date != null) return _dayLabel(_date!);
    return s.$2;
  }
  // VIRTUAL-PLAN §5.4: THREE chips, not two. "Both" means the event carries a
  // place AND a link, and the platform plans for both cohorts — the RSVP asks
  // each guest which way they are coming and the split lands on the desk. An
  // earlier draft shipped "Both" without that split and called it an
  // acceptable cost; it was a hole described as a trade-off, because the
  // in-room number IS the planning (the catering count, the chairs, the room).
  static const _channels = <(String, String, IconData)>[
    ('in_person', 'In person', Icons.place_outlined),
    ('virtual', 'Online', Icons.videocam_outlined),
    ('hybrid', 'Both', Icons.groups_outlined),
  ];
  static const _audiences = <(String, String, IconData)>[
    ('invite_only', 'Invite-only', Icons.lock_outline),
    ('link', 'Anyone with the link', Icons.link),
  ];

  @override
  void initState() {
    super.initState();
    // Funnel: the top of the creation funnel — how many people OPEN the
    // create dialog vs how many builds get submitted (the server emits the
    // generation_* events; this is the missing client-side head).
    //
    // NOT from the details step: that is the gallery lane, whose head is the
    // template preview and whose tail the server records as `build_cloned`.
    // Counting it here would put two different funnels in one number.
    if (_offersWhat) FunnelClient.instance.track('create_app_started');
    // UX-AUDIT-8 M2: their own words back, when the last one did not come out.
    // Only in the prompt lane - the gallery's details step is answering a
    // different question and a stale sentence there would be noise.
    final again = widget.initialPrompt?.trim() ?? '';
    if (_offersWhat && again.isNotEmpty) _ctrl.text = again;
    // TEAMS-PLAN §2: "Host as" starts on the last pick.
    widget.svc?.rememberedHostAs().then((id) {
      if (mounted && id != null) setState(() => _hostAs = id);
    });
    final shape = widget.initialTimeShape;
    if (_offersWhat && shape != null) {
      final param = shape['param'] as String?;
      switch (shape['lifecycle']) {
        case 'dated':
          _timeShape = 'dated';
          _date = param == null ? null : DateTime.tryParse(param);
        case 'recurring':
          _timeShape = 'recurring';
          _cadence = param;
      }
    }
    // The occasion's own shape, declared before the host sees the form.
    // A template that declares `tbd` (date-poll, reunion) is a DATED occasion
    // whose day is the group's to pick — which is what the two controls now
    // say, so it lands as the shape plus the option rather than as a shape of
    // its own.
    final declared = _details?.timeShape;
    _timeShape = declared == 'tbd' ? 'dated' : declared;
    _decideTogether = declared == 'tbd';
    // The exemplar's own channel, on the same rule: a declared value beats the
    // inference, so a host cloning the fundraiser is not asked to tell the
    // platform something the template already knows. Left null in the prompt
    // lane, where intake reads it off the description instead.
    _channel = _details?.channel;
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _placeCtrl.dispose();
    _joinCtrl.dispose();
    _addressCtrl.dispose();
    _costCtrl.dispose();
    _capacityCtrl.dispose();
    _cohostsCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  static String _isoDay(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  // WHEN, in the past lane. No time-shape tiles: a thing that happened
  // happened on a day, and offering "Repeats" or "Let the group pick the day"
  // for last Saturday would be the form contradicting itself.
  //
  // The day is REQUIRED here, which it is nowhere else in this dialog — every
  // other question is optional by design and the desk's first-word row chases
  // what was left blank. A record with no date has nothing to be a record OF:
  // it would not fold into the past river, the archive wall could not date its
  // tile, and the server refuses it at the door.
  Widget _whenPastBlock() => _section(
    'When',
    'The day it happened.',
    Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.event_outlined, size: 18),
            label: Text(
              _date == null
                  ? 'Pick the day'
                  : '${_date!.month}/${_date!.day}/${_date!.year}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ),
        if (_date == null) ...[
          const SizedBox(height: 8),
          Text(
            'Today counts – add this afternoon\'s brunch while it is still today.',
            style: TextStyle(
              fontSize: MimiType.caption,
              height: 1.35,
              color: context.house.muted,
            ),
          ),
        ],
        // NO CLOCK HERE, deliberately. The start-time fields live inside
        // `_whenBlock`'s own tree rather than in a helper, and a record does
        // not need the hour — the day is what the archive wall dates the tile
        // by and what the rail buckets on. A host who wants the hour has the
        // same fields in Event details afterwards.
      ],
    ),
  );


  // Everything the past shell collected. No `skipped` twin: the day is
  // required, so there is no version of this that answers nothing.
  void _submitPast() {
    if (_date == null) return;
    final name = _nameCtrl.text.trim();

    FunnelClient.instance.track(
      'past_event_submitted',
      props: {
        'audience': _audience ?? 'none',
        'details': _detailsPayload?.length ?? 0,
        'cohosts': _cohostEmails.length,
      },
    );

    _hand(
      CreateAppRequest(
        'A past event',
        const [],
        past: true,
        name: name.isEmpty ? null : name,
        timeShape: _timeShapePayload,
        audience: _audience,
        details: _detailsPayload,
        cohostEmails: _cohostEmails,
        teamId: _hostAs,
      ),
    );
  }

  Future<void> _pickSeriesEnd() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _seriesEnd ?? now.add(const Duration(days: 30)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365 * 3)),
      helpText: 'The last one is on or before',
    );
    if (picked != null && mounted) setState(() => _seriesEnd = picked);
  }

  // `firstDate: now` was the ONE hard block on recording a past event: the
  // server has always accepted a past `dated` param (it slices it to 80 chars
  // and checks nothing else), so this picker was the whole of the refusal.
  //
  // In the past lane the window is the mirror image — two years back, ending
  // TODAY, because a brunch added the same afternoon really did happen and
  // `Build.day_has_passed?/1` accepts today for that reason.
  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? (_pastMode ? now : now.add(const Duration(days: 7))),
      firstDate: _pastMode ? now.subtract(const Duration(days: 365 * 2)) : now,
      lastDate: _pastMode ? now : now.add(const Duration(days: 365 * 2)),
      helpText: _pastMode ? 'When did it happen?' : null,
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  // Selecting a time shape: "One day" walks straight into the date picker
  // (the date IS the answer); deselecting clears its parameter state so a
  // changed mind never leaks a stale param into the declaration.
  //
  // [key] is the CHIP, not the shape: "Several days" ('several') is a dated
  // event with a last day. Moving between One day and Several days keeps the
  // day already picked (it becomes the first day, or the one day) and drops
  // only the last day.
  Future<void> _selectTimeShape(String? key) async {
    final shape = key == null ? null : _shapeOfChip(key);
    final several = key == 'several';
    setState(() {
      _timeShape = shape;
      _severalDays = several;
      if (!several) _lastDay = null;
      // A fresh shape starts with a value; "let the group pick" is a choice
      // made ON it, the same clearing rule the date and cadence follow.
      _decideTogether = false;
      _announceLater = false;
      if (shape != 'dated') _date = null;
      if (shape != 'recurring') {
        _cadence = null;
        // Only a repeat can stop repeating; the same clearing rule the date
        // and the clock chips already follow.
        _seriesEnd = null;
      }
      // Same rule the date and the cadence already follow: a shape that cannot
      // carry a fact does not get to keep one. The start/end half of this went
      // with `goal` (UX-AUDIT-9, Sep 20 2026) — it was the only shape with no
      // clock, and clearing a time the host had already typed was only ever
      // needed because that shape could not carry it.
      if (!_shapeHasRsvpBy(shape)) _rsvpDeadline = null;
    });
    if (several) {
      // Straight into the pickers, as One day walks into its one: the first
      // day (then the last), or – with a day already picked – just the last.
      if (_date == null) {
        await _pickFirstOfSpan();
      } else {
        await _pickLastDay();
      }
    } else if (shape == 'dated') {
      await _pickDate();
    }
  }

  // `_shapeHasClock` WAS HERE and is gone with the shape it existed for
  // (UX-AUDIT-9, Sep 20 2026). It answered "can this shape carry a start
  // time", and `goal` was the only one that could not — it had a target
  // rather than a moment, which is the whole reason it is no longer a shape.
  // Every remaining one has a clock, including "let guests pick": that votes
  // on the DAY, so "whichever day, 7pm" is a real and useful answer.

  // An RSVP deadline is a date, and there is no date to count back from while
  // the group is still picking one. (This is what the old "let guests pick"
  // tile answered; the answer did not change, only where it is read from.)
  bool _shapeHasRsvpBy(String? shape) =>
      !_decideTogether && (shape == null || shape == 'dated');

  /// The declared time shape as the wire map, or null when nothing (usable)
  /// was picked. A "One day" tap whose date picker was dismissed still
  /// declares dated — the prompt may carry the date in words.
  Map<String, dynamic>? get _timeShapePayload {
    // A RECORD HAS ONE TIME SHAPE and no chips to pick it with: `dated`, on
    // the day it happened. `past` is sent as well as the date, but the server
    // does not depend on it — `create_past_event` forces the declaration at
    // the door rather than trusting a flag off the wire (it is read by
    // `declared_retro/1` for the other doors, which is why it travels here).
    if (_pastMode) {
      final d = _date;
      return {
        'lifecycle': 'dated',
        if (d != null) 'param': _isoDay(d),
        'past': true,
      };
    }
    // The value is undecided: the shape travels as the PARAM of tbd, which is
    // what tells the platform which instrument the page owes — a DatePoll for
    // a day, an AvailabilityGrid for a repeating slot.
    if (_decideTogether && (_timeShape == 'dated' || _timeShape == 'recurring')) {
      // MULTIDAY-PLAN §5: several days, the group picks which – the server's
      // tbd "several", whose vote offers runs of days (a weekend) to pick.
      final target = _timeShape == 'dated' && _severalDays ? 'several' : _timeShape;
      return {'lifecycle': 'tbd', 'param': target, 'day_by': 'guests'};
    }
    // ROUND-DAY-PLAN §2: undecided too, but the host will announce it.
    if (_announceLater && _timeShape == 'dated') {
      return {'lifecycle': 'tbd', 'param': _severalDays ? 'several' : 'dated', 'day_by': 'host'};
    }
    switch (_timeShape) {
      case 'dated':
        final d = _date;
        final last = _severalDays ? _lastDay : null;
        return {
          'lifecycle': 'dated',
          if (d != null)
            'param': '${d.year.toString().padLeft(4, '0')}-'
                '${d.month.toString().padLeft(2, '0')}-'
                '${d.day.toString().padLeft(2, '0')}',
          // MULTIDAY-PLAN: the last day rides the key "Runs until…" already
          // sends for a series – a second fact about the same time shape, so
          // a second key. Only with a first day to count it from, and only
          // when it lands after it (the picker cannot offer anything else).
          if (d != null && last != null && last.isAfter(d)) 'ends_on': _isoDay(last),
        };
      case 'recurring':
        return {
          'lifecycle': 'recurring',
          // A kind with no day picked yet ("weekly") is not a cadence: the
          // sentence fills the day (CadencePicker.guessDay).
          if (CadencePicker.complete(_cadence)) 'param': _cadence,
          // ROUND-DAY-PLAN: who sets each round's day, when it changes.
          if (CadencePicker.floating(_cadence)) 'day_by': _roundDayBy,
          // SERIES-END: a second fact about the repeat, so a second key —
          // `param` is the cadence and cannot carry two answers.
          if (_seriesEnd != null) 'ends_on': _isoDay(_seriesEnd!),
        };
      default:
        return null;
    }
  }

  // Picking a template hands off to the host, which pushes the read-only
  // preview (and then the built app) on top of THIS dialog. We deliberately do
  // NOT pop the dialog: the app runs on a single root navigator, so the preview
  // stacks above the dialog and pressing back from the built app returns here —
  // to "Create a new page" — instead of skipping out to the home.
  void _useTemplate(AppTemplate t) {
    widget.onUseTemplate?.call(t);
  }

  // ── the pieces, so one set of fields can wear two shells ────────────────────
  //
  // Extracted verbatim from the dialog's single build method. Nothing about
  // what these draw changed; they were pulled apart so the FULL-SCREEN create
  // page and the dialog can compose the same controls differently. Every
  // controller, every payload and every funnel call is untouched.

  Widget _promptField() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: _ctrl,
        autofocus: true,
        maxLines: _page ? 5 : 3,
        style: _page ? const TextStyle(fontSize: MimiType.section, height: 1.4) : null,
        decoration: InputDecoration(
          // A WHOLE SENTENCE WITH A DAY IN IT (owner, Sep 26 2026): the old
          // four-word example taught people to write a title.
          hintText: 'e.g. "Taco night with the cousins this Saturday at 7 – everyone brings a dish"',
          hintMaxLines: 3,
          hintStyle: TextStyle(color: context.house.faint),
          // A card, not a box. The heaviest thing on the old form was five
          // OutlineInputBorders stacked down the page; this one keeps a hairline
          // so the target is obvious and drops the rest.
          filled: true,
          fillColor: context.house.card,
          contentPadding: EdgeInsets.fromLTRB(16, _page ? 16 : 12, 4, _page ? 16 : 12),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: context.house.hairline),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: context.house.hairline),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: _accent, width: 1.6),
          ),
          // Attach + dictate ride inside the field — icons carry the
          // meaning; no button rows, no captions.
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // An attachment uploads, and an upload needs an account: the
              // signed-out sheet keeps the mic and drops the paperclip.
              if (_signedOut)
                const SizedBox.shrink()
              else
              _attachmentUploading
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : IconButton(
                      tooltip: 'Attach a file',
                      icon: Icon(
                        Icons.attach_file,
                        size: 20,
                        color: context.house.body,
                      ),
                      onPressed: () => _pickerKey.currentState?.pick(),
                    ),
              VoiceInputButton(controller: _ctrl, color: context.house.body),
            ],
          ),
        ),
      ),
      // Attached-file chips (zero height until one exists).
      if (!_signedOut)
      PromptAttachmentPicker(
        key: _pickerKey,
        svc: widget.svc!,
        compact: true,
        onUploadingChanged: (u) {
          if (mounted) setState(() => _attachmentUploading = u);
        },
        onChanged: (a) => setState(() => _attachments = a),
      ),
    ],
  );

  // WHEN — one tap sets the page's time shape (its lifecycle) so the platform
  // schedules around it. The creation contract's first declared parameter: the
  // tap stamps the platform lifecycle before generation even starts. The clock
  // facts belong to the same question, so they are in the same section — and
  // only the ones the declared shape can carry are offered at all.
  Widget _whenBlock() => _section(
    'When',
    _whenHint,
    Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // THE SHAPE, AS THE ONE SWITCH (DESIGN-SYSTEM pattern 3, Sep 27
        // 2026) – on the page and in the dialog alike. It was a tile per
        // shape on the page (a card per answer) and chips in the dialog. The
        // shape's meaning is the line under it; the day, the span and the
        // rhythm are the rows under that.
        EventPanelChoice<String>(
          platform: true,
          question: 'When',
          value: _chipKey,
          clearLabel: 'Not said',
          // Locked, a shape can't be taken back – only its day changed.
          onClear: _shapeLocked ? null : () => _selectTimeShape(null),
          options: [
            for (final s in _timeShapes)
              PanelOption(
                s.$1,
                s.$2,
                meaning: _timeBlurbs[s.$1],
                // Locked: the occasion's own shape stays live and the rest
                // are dimmed. A dated occasion keeps both its answers live: a
                // reunion is one day or a weekend, and that is the host's.
                enabled: !_shapeLocked || _timeShape == _shapeOfChip(s.$1),
                key: ValueKey('create-shape-${s.$1}'),
              ),
          ],
          onChanged: (key) {
            if (!_shapeLocked) {
              _selectTimeShape(key);
              return;
            }
            // The date picker IS the parameter being asked for – unless the
            // group is picking it, in which case there is no value to set.
            if (_decideTogether) return;
            if (key == 'dated') {
              setState(() {
                _severalDays = false;
                _lastDay = null;
              });
              _pickDate();
            } else if (key == 'several' && _timeShape == 'dated') {
              setState(() => _severalDays = true);
              if (_date == null) {
                _pickFirstOfSpan();
              } else {
                _pickLastDay();
              }
            }
          },
        ),
        // Why some of them are dimmed.
        if (_shapeLocked) ...[
          const SizedBox(height: 6),
          Text(
            'The shape comes with the occasion – the others are what Mimi '
            'builds elsewhere.',
            style: TextStyle(fontSize: MimiType.caption, height: 1.35, color: context.house.muted),
          ),
        ],
        // LET THE GROUP PICK – the VALUE, not the shape: a second question
        // about the shape already chosen. Two yes/no rows in one card
        // (pattern 3), each with what it means under it.
        if (_timeShape == 'dated' || _timeShape == 'recurring') ...[
          const SizedBox(height: 10),
          EventPanelCard(
            platform: true,
            children: [
              EventPanelSwitchRow(
                platform: true,
                icon: Icons.how_to_vote_outlined,
                title: _timeShape == 'recurring'
                    ? 'Let the group pick the night'
                    : _severalDays
                        ? 'Let the group pick the days'
                        : 'Let the group pick the day',
                subtitle: _decideTogether
                    ? (_timeShape == 'recurring'
                        ? "Everyone marks when they're free and you settle the slot."
                        : 'Everyone votes on a day and you lock one in.')
                    : null,
                value: _decideTogether,
                onChanged: _shapeLocked
                    ? null
                    : (v) => setState(() {
                        _decideTogether = v;
                        if (v) _announceLater = false;
                        // A value nobody has picked yet is a value the form
                        // must not still be holding.
                        if (v) {
                          _date = null;
                          _lastDay = null;
                          _cadence = null;
                          _seriesEnd = null;
                          _rsvpDeadline = null;
                        }
                      }),
              ),
              // ROUND-DAY-PLAN §2: the date is open because the HOST will say.
              if (_timeShape == 'dated')
                EventPanelSwitchRow(
                  platform: true,
                  icon: Icons.campaign_outlined,
                  title: 'Date to be announced',
                  subtitle: _announceLater
                      ? "Guests can say they're in now – when you set the date, everyone hears it."
                      : null,
                  value: _announceLater,
                  onChanged: _shapeLocked
                      ? null
                      : (v) => setState(() {
                          _announceLater = v;
                          if (v) {
                            _decideTogether = false;
                            _date = null;
                            _lastDay = null;
                            _rsvpDeadline = null;
                          }
                        }),
                ),
            ],
          ),
        ],
        // THE DAY, THE SPAN – value rows (pattern 3), each with its ✕.
        if (_timeShape == 'dated' && !_decideTogether && !_announceLater) ...[
          const SizedBox(height: 10),
          EventPanelCard(
            platform: true,
            children: [
              if (!_severalDays)
                EventPanelRow(
                  platform: true,
                  key: const ValueKey('create-day'),
                  icon: Icons.event_outlined,
                  title: _date == null ? 'Pick the day' : 'Date · ${_dayLabel(_date!)}',
                  onTap: _pickDate,
                  trailing: _date == null ? null : _clearX('No day yet', () => setState(() => _date = null)),
                )
              else ...[
                EventPanelRow(
                  platform: true,
                  key: const ValueKey('create-first-day'),
                  icon: Icons.event_outlined,
                  title: _date == null ? 'First day' : 'From · ${_dayLabel(_date!)}',
                  onTap: _pickFirstOfSpan,
                ),
                EventPanelRow(
                  platform: true,
                  key: const ValueKey('create-last-day'),
                  icon: Icons.last_page,
                  title: _lastDay == null ? 'Last day' : 'Until · ${_dayLabel(_lastDay!)}',
                  // The last day is counted from the first, so it waits for one.
                  onTap: _date == null ? null : _pickLastDay,
                ),
              ],
            ],
          ),
        ],
        // Cadence – only while "Repeats" is selected AND the rhythm is the
        // host's to set.
        if (_timeShape == 'recurring' && !_decideTogether) ...[
          const SizedBox(height: 8),
          CadencePicker(
            value: _cadence,
            compact: true,
            guessDay: false,
            onChanged: (v) => setState(() => _cadence = v),
          ),
          // ROUND-DAY-PLAN: a repeat whose day changes – who sets each one.
          if (CadencePicker.floating(_cadence)) ...[
            const SizedBox(height: 8),
            EventPanelChoice<String>(
              platform: true,
              question: 'Who sets each day',
              value: _roundDayBy,
              options: const [
                PanelOption('host', "I'll announce each day"),
                PanelOption('guests', 'Everyone votes each time'),
              ],
              onChanged: (v) => setState(() => _roundDayBy = v),
            ),
          ],
        ],
        // THE CLOCK, THE DEADLINE, THE END – value rows in one card (pattern
        // 3); every shape has a clock (UX-AUDIT-9). The deadline keeps its
        // own guard, and only a repeat can stop repeating.
        SizedBox(height: _page ? 12 : 8),
        EventPanelCard(
          platform: true,
          children: [
            EventPanelRow(
              platform: true,
              key: const ValueKey('create-start-time'),
              icon: Icons.schedule,
              title: _startTime == null ? 'Start time' : 'Starts · ${_startTime!.format(context)}',
              onTap: () => _pickTime(true),
              trailing: _startTime == null
                  ? null
                  : _clearX('Clear time', () => setState(() {
                        _startTime = null;
                        _endTime = null;
                      })),
            ),
            if (_startTime != null)
              EventPanelRow(
                platform: true,
                key: const ValueKey('create-end-time'),
                icon: Icons.schedule_outlined,
                title: _endTime == null ? 'End time' : 'Ends · ${_endTime!.format(context)}',
                onTap: () => _pickTime(false),
                trailing: _endTime == null ? null : _clearX('No end time', () => setState(() => _endTime = null)),
              ),
            if (_shapeHasRsvpBy(_timeShape))
              EventPanelRow(
                platform: true,
                key: const ValueKey('create-deadline'),
                icon: Icons.event_busy_outlined,
                title: _rsvpDeadline == null
                    ? 'RSVP deadline'
                    : 'RSVPs close · ${_rsvpDeadline!.month}/${_rsvpDeadline!.day}',
                onTap: _pickDeadline,
                trailing: _rsvpDeadline == null ? null : _clearX('No deadline', () => setState(() => _rsvpDeadline = null)),
              ),
            // SERIES-END: optional – most repeats have no end in sight.
            if (_timeShape == 'recurring' && !_decideTogether)
              EventPanelRow(
                platform: true,
                key: const ValueKey('create-series-end'),
                icon: Icons.event_busy_outlined,
                title: _seriesEnd == null
                    ? 'Runs until…'
                    : 'Until · ${_seriesEnd!.month}/${_seriesEnd!.day}/${_seriesEnd!.year}',
                onTap: _pickSeriesEnd,
                trailing: _seriesEnd == null ? null : _clearX('No end', () => setState(() => _seriesEnd = null)),
              ),
          ],
        ),
      ],
    ),
  );

  /// The ✕ on a value row: takes the answer back to none.
  Widget _clearX(String tooltip, VoidCallback onPressed) =>
      EventPanelCircleButton(icon: Icons.close, tooltip: tooltip, size: 30, onPressed: onPressed);


  // WHO — the audience shape is the second declared parameter: it sets the
  // visibility rung at birth and constrains intake's who-uses-this read.
  // Everything else about people sits with it — plus-ones, how many spots
  // there are, and who else can run the thing.
  Widget _whoBlock() => _section(
    'Who',
    'Who can join, and who helps you run it.',
    Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // WHO CAN GET IN – the one switch with its meaning under it, on the
        // page and in the dialog alike (it was a tile each, and chips).
        _audienceChoice(_audienceBlurbs),
        SizedBox(height: _page ? 12 : 8),
        // PLUS-ONES – five answers, so a value row that opens them.
        EventPanelChoice<int>(
          platform: true,
          question: 'Plus-ones',
          rowKey: const ValueKey('create-plus-ones'),
          // -1 stands for "any": the list's own null means "none picked".
          value: _plusOnesMax ?? -1,
          options: [
            for (final c in _plusOnesChoices) PanelOption(c.$1 ?? -1, 'Plus-ones · ${c.$2}'),
          ],
          onChanged: (v) => setState(() => _plusOnesMax = v == -1 ? null : v),
        ),
        if (_capacityOpen) ...[
          SizedBox(height: _page ? 12 : 10),
          _lightField(
            controller: _capacityCtrl,
            icon: Icons.event_seat_outlined,
            label: 'Spots',
            hint: 'How many can come',
            keyboard: TextInputType.number,
            notify: true,
            width: 200,
          ),
        ],
        if (_cohostsOpen) ...[
          SizedBox(height: _page ? 12 : 10),
          _lightField(
            controller: _cohostsCtrl,
            icon: Icons.group_add_outlined,
            label: 'Co-hosts (emails)',
            helper: 'They run it with you – blasts, the guest list, the event itself, calling it off',
          ),
        ],
        if (_costOpen) ...[
          SizedBox(height: _page ? 12 : 10),
          _costField(),
        ],
        // OPTIONAL THINGS STAY CLOSED UNTIL USED (pattern 4): "Add …" rows.
        if (!_capacityOpen || !_cohostsOpen || !_costOpen) ...[
          SizedBox(height: _page ? 12 : 10),
          EventPanelCard(platform: true, children: [
            if (!_capacityOpen)
              EventPanelRow.add(
                platform: true,
                key: const ValueKey('create-add-spots'),
                icon: Icons.event_seat_outlined,
                title: 'Add a limit on spots',
                onTap: () => setState(() => _showCapacity = true),
              ),
            if (!_cohostsOpen)
              EventPanelRow.add(
                platform: true,
                key: const ValueKey('create-add-cohosts'),
                icon: Icons.group_add_outlined,
                title: 'Add co-hosts',
                onTap: () => setState(() => _showCohosts = true),
              ),
            if (!_costOpen)
              EventPanelRow.add(
                platform: true,
                key: const ValueKey('create-add-cost'),
                icon: Icons.payments_outlined,
                title: 'Add a cost per person',
                onTap: () => setState(() => _showCost = true),
              ),
          ]),
        ],
      ],
    ),
  );


  Future<void> _submit() async {
    var prompt = _ctrl.text.trim();
    if (prompt.isEmpty) return;
    // MULTIDAY-PLAN: "Several days" with the last-day picker dismissed used to
    // make a ONE-DAY event while the chip still said several – the one fact
    // the host is looking at, quietly untrue. Ask for the day they skipped.
    if (_timeShape == 'dated' && _severalDays && _date != null && _lastDay == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pick the last day, or choose One day.')),
      );
      return;
    }
    // (Public, and the username it asked for here, went with ADDRESS-PLAN:
    // who can get in is invite-only or anyone with the link, and a host with
    // no username is given one when their event first needs an address.)
    // Fold the structured fields into the prompt — intake extracts the date
    // into the platform lifecycle and reads the headcount as topology.
    if (_date != null) {
      final d = _date!;
      final iso =
          '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
      final last = _severalDays ? _lastDay : null;
      prompt = last != null && last.isAfter(d)
          ? '$prompt\nHappening $iso to ${_isoDay(last)}.'
          : '$prompt\nHappening on $iso.';
    }
    // Counts + shape only, never prompt content — props are whitelisted
    // scalars by contract.
    FunnelClient.instance.track(
      'build_prompt_submitted',
      props: {
        'chars': prompt.length,
        'attachments': _attachments.length,
        // The chip, so "Several days" counts apart from "One day".
        'time_shape': _chipKey ?? 'none',
        'audience': _audience ?? 'none',
        'channel': _channel ?? 'none',
        // CREATE-PLAN §16: typed before signing in.
        'signed_in': !_signedOut,
      },
    );
    Navigator.of(context).pop(
      CreateAppRequest(
        prompt,
        List.of(_attachments),
        timeShape: _timeShapePayload,
        audience: _audience,
        details: _detailsPayload,
        cohostEmails: _cohostEmails,
        placeVote: _placeVote,
        teamId: _hostAs,
      ),
    );
  }

  // The details step's own first question. WHAT is already answered by the
  // template, so the walkthrough opens on the one thing the gallery lane
  // never asked and every bake sale anyone ever made was called "Bake Sale"
  // for want of: a name.
  Widget _nameBlock() => _section(
    'Name',
    'What people see on the invite.',
    _lightField(
      controller: _nameCtrl,
      icon: Icons.drive_file_rename_outline,
      label: 'Name',
      hint: _details?.title,
      // CREATE-PLAN §12: the name is the most visible thing a live preview can
      // show, and it was the one field that did not rebuild as it was typed.
      notify: true,
    ),
  );

  // DEAD UNTIL THERE IS A SENTENCE. It was always the case that `_submit`
  // returns on an empty prompt, but Build used to be the LAST step's button —
  // now it is the first thing on the page, and a primary button that does
  // nothing when tapped is the worst thing on any screen.
  //
  // A ValueListenableBuilder rather than a listener on the controller: this
  // rebuilds ONE button per keystroke instead of a 3,000-line dialog holding a
  // template wall and a looks strip.
  Widget _buildButton({bool wide = false}) => ValueListenableBuilder<TextEditingValue>(
    valueListenable: _ctrl,
    builder: (context, value, _) => _buildButtonFor(value.text, wide: wide),
  );

  // The screen's ONE main action — the house primary button on the page, the
  // theme's filled button (same colours) in the compact dialog.
  Widget _buildButtonFor(String prompt, {bool wide = false}) => wide
      ? MimiPrimaryButton(
          large: true,
          onPressed: prompt.trim().isEmpty ? null : _submit,
          icon: Icons.auto_awesome,
          label: 'Build it',
        )
      : FilledButton.icon(
          onPressed: prompt.trim().isEmpty ? null : _submit,
          icon: const Icon(Icons.auto_awesome, size: 18),
          label: const Text('Build'),
        );

  @override
  Widget build(BuildContext context) {
    // A pane is not a screen and must be asked for first: it has no Scaffold
    // of its own, because the thing it sits inside already is one.
    if (widget.pane) return _paneShell(context);
    if (_details != null || _pastMode) return _detailsShell(context);
    return _fullScreen(context);
  }

  /// CREATE-PLAN §11 — THE FORM AS THE EVENT'S OWN RIGHT COLUMN.
  ///
  /// The same blocks the details screen renders, in the width and the position
  /// the DESK will occupy the moment this occasion becomes an event. Two
  /// things come free from that: the page beside it is sized as it will really
  /// be (a preview that lies about the shape of the thing is the one thing a
  /// preview must not do), and the answers are given while looking at what
  /// they are answers about.
  ///
  /// It is still SKIPPABLE, in the same words and for the same reason — and
  /// skipping is cheaper than it has ever been, because the strip on the
  /// event's own page (§9) is waiting for whatever is left.
  Widget _paneShell(BuildContext context) {
    // After the frame this build belongs to, so the getters read the state
    // that caused it and nothing notifies mid-build.
    if (widget.live != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _emitLive();
      });
    }

    return MimiPanelTheme(
      child: Container(
        decoration: BoxDecoration(
          color: context.house.ground,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.house.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Set it up',
                    style: TextStyle(
                      fontSize: MimiType.lead,
                      fontWeight: FontWeight.w800,
                      color: context.house.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    widget.previewDrawsFacts
                        ? 'Fill in what you know – the page shows it as you '
                          'type, and the rest waits for you on the event.'
                        : 'Fill in what you know – this occasion\'s page does '
                          'not show these, so they will be on your event '
                          'rather than in the preview.',
                    style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
                  ),
                ],
              ),
            ),
            // The questions scroll; the two ways out stay put, exactly as they
            // do on the screen this is standing in for.
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: _wizardBody(),
              ),
            ),
            Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: context.house.hairline)),
              ),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    onPressed: () => _submitDetails(),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      textStyle: const TextStyle(
                        fontSize: MimiType.rowTitle,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    icon: const Icon(Icons.check_rounded, size: 17),
                    label: const Text('Create event'),
                  ),
                  const SizedBox(height: 2),
                  TextButton(
                    onPressed: () => _submitDetails(skipped: true),
                    child: const Text('Set this up later'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── THE DETAILS STEP ───────────────────────────────────────────────────────
  //
  // Between "Use this template" and landing in the event. It exists because
  // the gallery lane asked for NOTHING: a cloned event had no date, no time,
  // no place, no capacity, no cost, no RSVP deadline and no audience rung,
  // while the prompt lane collected all of them and handed them to the builder
  // as declared details. The template's demo seed used to hide it by stating a
  // date the host never picked.
  //
  // AFTER the preview, never before: browsing should not cost a form. And
  // SKIPPABLE, because a host who has not decided yet should still get their
  // event — an empty answer clones exactly what this button cloned before, and
  // the desk's first-word row chases what is missing.
  //
  // THE PAST LANE SHARES THIS SHELL (PAST-PLAN §1) rather than getting a
  // fourth one: it is the same four questions with the same controls, the same
  // payload getters and the same server whitelist, minus WHAT. What differs is
  // the words, and one button — a record cannot be "set up later", because the
  // day it happened is the whole of what makes it a record.
  Widget _detailsShell(BuildContext context) {
    final t = _details;

    // THE HOUSE FRAME (widgets/mimi_ui.dart): title row, the questions in a
    // 720 column, and the footer pinned on a hairline.
    return MimiPanelTheme(
      child: MimiScreen(
        title: _pastMode ? 'Add past event' : (t?.title ?? 'New event'),
        backTooltip: _pastMode ? 'Cancel' : 'Back to the preview',
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(0, 6, 0, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MimiHeading(
                    _pastMode ? 'Something that happened' : 'Make it yours',
                    chapter: true,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _pastMode
                        ? 'Name it and say when it was, then invite the people '
                              'who were there – everyone adds the photos they took.'
                        : 'Your page fills these in as you answer – and everything '
                              'here can be changed later.',
                    style: TextStyle(
                      fontSize: MimiType.body,
                      height: 1.45,
                      color: context.house.muted,
                    ),
                  ),
                  const SizedBox(height: 22),
                  _wizardBody(),
                ],
              ),
            ),
          ),
        ),
        footer: Align(
          alignment: Alignment.center,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _wizardNav(
              wide: true,
              // The escape from ANY step, kept because a host who has not
              // decided yet should still get their event — and skipping
              // one question at a time is not the same offer.
              //
              // NOT OFFERED IN THE PAST LANE: "later" on a record means an
              // event with no day, which cannot be dated on the archive
              // wall or bucketed into the past river, and which the server
              // refuses at the door anyway.
              tertiary: _pastMode
                  ? null
                  : MimiLink(
                      onPressed: () => _submitDetails(skipped: true),
                      label: 'Set this up later',
                    ),
              primary: MimiPrimaryButton(
                large: true,
                // The day is the one gate in this screen, so the button is
                // dead until it is answered rather than failing at the
                // server with a sentence about it.
                onPressed: _pastMode
                    ? (_date == null ? null : _submitPast)
                    : () => _submitDetails(),
                icon: _pastMode ? Icons.history_rounded : Icons.check_rounded,
                label: _pastMode ? 'Add it' : 'Create event',
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Both buttons on the details step return the SAME shape: skipping is
  // answering nothing, not a different kind of answer, so the clone lane has
  // one path and the server one whitelist. Backing out returns null instead,
  // and nothing is cloned at all.
  Future<void> _submitDetails({bool skipped = false}) async {
    final name = _nameCtrl.text.trim();

    _hand(
      CreateAppRequest(
        _details!.title,
        const [],
        // "Set this up later" defers the WHEN / WHERE / WHO declarations. It
        // does NOT throw away a name the host has already typed: naming the
        // thing is not scheduling it, and silently dropping a word somebody
        // wrote is worse than either button.
        name: name.isEmpty ? null : name,
        timeShape: skipped ? null : _timeShapePayload,
        audience: skipped ? null : _audience,
        details: skipped ? null : _detailsPayload,
        cohostEmails: skipped ? const [] : _cohostEmails,
        placeVote: !skipped && _placeVote,
        teamId: _hostAs,
      ),
    );
  }

  /// CREATE-PLAN §12 — publish what the page beside this form should show.
  ///
  /// FROM `build`, NOT FROM EVERY FIELD. There are a dozen places a value can
  /// change here and a call at each is a dozen chances to add a thirteenth and
  /// forget — so this reads the same payload getters the SUBMIT reads, after
  /// the frame that changed one, and stays quiet when the map is identical.
  /// (Three fields already rebuild on every keystroke; the name and the street
  /// were given `notify: true` for this.)
  void _emitLive() {
    final live = widget.live;
    if (live == null) return;

    final shape = _timeShapePayload;
    final name = _nameCtrl.text.trim();

    final next = <String, dynamic>{
      'details': _detailsPayload ?? const <String, dynamic>{},
      'build': <String, dynamic>{
        'title': name,
        'lifecycle': shape?['lifecycle'] ?? '',
        'lifecycle_param': shape?['param'] ?? '',
        // A several-day event's last day, as the server's build payload
        // names it (`last_day`), so the preview's `$context.event.end_date`
        // and `days` read what the real event will. A series' `ends_on` is
        // its end, not a last day, and stays out.
        if (shape?['lifecycle'] == 'dated' && shape?['ends_on'] != null)
          'last_day': shape!['ends_on'],
      },
    };

    // A cheap deep compare: every value in both maps is channel payload and
    // therefore JSON by construction. Without it the post-frame callback
    // notifies on every rebuild, including the ones the preview itself caused.
    if (jsonEncode(next) == jsonEncode(live.value)) return;
    live.value = next;
  }

  /// THE ONE EXIT. A screen pops its answer onto the route that pushed it; a
  /// pane has no route, so it calls back. Every shell goes through here rather
  /// than knowing which of the two it is.
  void _hand(CreateAppRequest request) {
    final onSubmit = widget.onSubmit;

    if (onSubmit != null) {
      onSubmit(request);
      return;
    }

    Navigator.of(context).pop(request);
  }

  // ── THE PAGE ───────────────────────────────────────────────────────────────
  //
  // Create outgrew a 480px dialog. It has to hold a prompt, a time shape, an
  // audience, five more detail fields AND 67 occasions, and the last of those
  // wants a canvas while the rest want a column — which is why the occasion
  // wall was rendering one card at a time in a single column nobody could
  // browse.
  //
  // So the two jobs get their own screens behind ONE toggle, and each gets the
  // whole width — BELOW THE DESKTOP SPLIT. Above it (2026-09-13, owner) they
  // stand side by side in the shared frame instead: describing is the primary
  // column, the occasions the side column, the same split the home and the
  // event page draw. The worry that kept them apart (the questions falling back
  // into chips) does not arise: the primary column is 710, where the
  // describe lane was already capped at 720.
  Widget _fullScreen(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    if (_signedOut) return _signedOutScreen(context);
    if (size.width >= kFrameSplitBreakpoint) return _splitScreen(context);

    final narrow = mimiNarrow(context);
    final describing = _mode == _CreateMode.describe;

    // THE HOUSE FRAME (widgets/mimi_ui.dart). The Describe / Browse switch is
    // the house switch in the top row; Build it is the screen's one primary
    // action, pinned in the footer only on the lane it belongs to.
    //
    // CREATE-PLAN §16: ON A DEVICE the switch sits under the top row instead.
    // Beside it, at 320px, the back button and the two segments left the title
    // "New event" about 20px and it rendered as "Ne…"
    // (surface_create_page_small-phone.png, Sep 15). Under the row, the title
    // reads whole and the switch gets the full width.
    final modeSwitch = MimiSwitch<_CreateMode>(
      value: _mode,
      segments: [
        MimiSegment(
          _CreateMode.describe,
          narrow ? 'Describe' : 'Describe it',
          icon: Icons.auto_awesome_outlined,
          // Describing it is telling Mimi: her star.
          glyph: const MimiStar(size: 18),
        ),
        MimiSegment(
          _CreateMode.browse,
          narrow ? 'Browse' : 'Browse occasions',
          icon: Icons.grid_view_rounded,
        ),
      ],
      onChanged: (m) => setState(() => _mode = m),
    );
    final pane = describing ? _describePane() : _browsePane();

    return MimiPanelTheme(
      child: MimiScreen(
        title: 'New event',
        backTooltip: 'Cancel',
        actions: narrow ? const [] : [modeSwitch],
        body: narrow
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Slides rather than squeezes: at 3.1x text the two segments
                  // are wider than a 320px device.
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: modeSwitch,
                    ),
                  ),
                  Expanded(child: pane),
                ],
              )
            : pane,
        // The action stays pinned: on a page the prompt can scroll a long way
        // and Build must never be the thing you have to hunt for.
        footer: describing
            ? Align(
                alignment: Alignment.center,
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: _wizardNav(wide: true, primary: _buildButton(wide: true)),
                ),
              )
            : null,
      ),
    );
  }

  /// THE SIGNED-OUT SHEET (CREATE-PLAN §16). Describing only, at every width:
  /// Browse clones an occasion into an account that does not exist yet, so it
  /// is not offered here (the gallery is one tap away once they are in). The
  /// footer says what Build does next, because "Build it" on a screen with no
  /// account behind it would otherwise read as a promise it cannot keep.
  Widget _signedOutScreen(BuildContext context) {
    return MimiPanelTheme(
      child: MimiScreen(
        title: 'New event',
        backTooltip: 'Cancel',
        body: _describePane(),
        footer: Align(
          alignment: Alignment.center,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Text(
                    'You’ll sign in next – Mimi sets up your event the moment you’re in.',
                    style: TextStyle(color: context.house.muted, fontSize: MimiType.rowLine, height: 1.35),
                  ),
                ),
                _wizardNav(wide: true, primary: _buildButton(wide: true)),
                if (widget.onSignInInstead != null)
                  Align(
                    alignment: Alignment.center,
                    child: MimiLink(
                      onPressed: widget.onSignInInstead!,
                      label: 'I have an account – sign in',
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// THE DESKTOP SPLIT — describing and browsing side by side, in the frame
  /// the home and the event page share (`FrameSplit`).
  ///
  /// BOTH COLUMNS ARE PANES. The home learned this one the hard way: a bare
  /// column beside a framed pane reads as the unfinished half, not the
  /// dominant one (see `_railSection`). Weight comes from the width and from
  /// Build it living in the primary column, not from withholding a box.
  ///
  /// No Describe / Browse switch in the top row: a switch between two things
  /// that are both on screen is chrome that does nothing. `_mode` is left
  /// alone, so narrowing the window returns to whichever lane was last chosen.
  Widget _splitScreen(BuildContext context) {
    return MimiPanelTheme(
      child: MimiScreen(
        title: 'New event',
        backTooltip: 'Cancel',
        // The home's pane insets: the same top row above, the same 12 off it.
        body: Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 16),
          // UNFRAMED (owner, Sep 27 2026), like the home and You: each
          // column names itself with the house column title.
          child: FrameSplit(
            main: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const MimiColumnTitle('Describe it'),
                        const SizedBox(height: 6),
                        _describeColumn(),
                      ],
                    ),
                  ),
                ),
                // Pinned at the foot of the column it belongs to, on the same
                // hairline the full-width footer draws.
                Container(
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: context.house.hairline)),
                  ),
                  padding: const EdgeInsets.fromLTRB(0, 12, 0, 14),
                  child: _wizardNav(
                    wide: true,
                    primary: _buildButton(wide: true),
                  ),
                ),
              ],
            ),
            side: _browsePane(
              padding: const EdgeInsets.only(bottom: 16),
              // Two across in the 460 column: 460 over a 200 minimum plus the
              // 14 gap. The full-width wall keeps its 236.
              cardMin: 200,
              title: 'Browse occasions',
            ),
          ),
        ),
      ),
    );
  }

  Widget _describePane() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(0, 6, 0, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _describeColumn(),
        ),
      ),
    );
  }

  Widget _describeColumn() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // CREATE-PLAN §16: the old last clause ("you check it all while it
        // builds") described the wait screen, which the composed page retired —
        // the event is up in seconds and every detail stays changeable on it.
        Text(
          'Describe it in a sentence. Mimi sets up the event in seconds, '
          'picks up the details as you said them, and helps you run it – '
          'you can change anything once it’s up.',
          style: TextStyle(color: context.house.muted, fontSize: MimiType.body, height: 1.45),
        ),
        const SizedBox(height: 22),
        // The four questions, one at a time. Everything the
        // platform acts on is an answer to one of them, so the
        // walkthrough IS them.
        _wizardBody(),
        if (widget.onStartBlank != null)
          Align(
            alignment: Alignment.centerLeft,
            child: MimiLink(label: 'Start a blank event', icon: Icons.add, onPressed: widget.onStartBlank),
          ),
      ],
    );
  }

  Widget _browsePane({
    EdgeInsets padding = const EdgeInsets.fromLTRB(0, 2, 0, 28),
    double cardMin = 236,
    String? title,
  }) {
    if (widget.onUseTemplate == null) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Text(
            'Occasions open from the home screen.',
            style: TextStyle(color: context.house.muted),
          ),
        ),
      );
    }
    // The frame carries the gutter now, so the wall carries none of its own.
    final svc = widget.svc;
    // The signed-out sheet never draws Browse (see `_signedOutScreen`); this is
    // the belt to that brace.
    if (svc == null) return const SizedBox.shrink();
    return _TemplatesRail(
      svc: svc,
      onUse: _useTemplate,
      padding: padding,
      cardMin: cardMin,
      title: title,
    );
  }
}

Color? _parseHex(String? value) {
  final v = (value ?? '').replaceFirst('#', '').trim();
  if (v.length != 6) return null;
  final n = int.tryParse(v, radix: 16);
  return n == null ? null : Color(0xFF000000 | n);
}

class _TemplatesRail extends StatefulWidget {
  final UserChannelService svc;
  final void Function(AppTemplate template) onUse;
  final EdgeInsets padding;

  /// The wall's narrowest card. The grid still decides its own columns from
  /// the width; a side pane lowers this so 460 holds two.
  final double cardMin;

  /// The column's title when the wall stands as a column (New event, wide).
  final String? title;

  const _TemplatesRail({
    required this.svc,
    required this.onUse,
    this.padding = EdgeInsets.zero,
    this.cardMin = 236,
    this.title,
  });

  @override
  State<_TemplatesRail> createState() => _TemplatesRailState();
}

class _TemplatesRailState extends State<_TemplatesRail> {
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  // Name first, then what it is for - somebody looking for "poker" should not
  // have to out-rank a description that happens to mention cards.
  //
  // THE WORDS PEOPLE SEARCH WITH (walk, Journeys 11 and 12): "cleanup" found
  // nothing because the template says "clean-up", and "restaurant", "beach"
  // and "community" found nothing at all. Spaces and dashes don't count, and
  // a few occasion words also look for the words the templates use.
  static const _also = <String, List<String>>{
    'restaurant': ['dinner', 'supper', 'opening', 'launch', 'tasting'],
    'cafe': ['supper', 'opening', 'popup'],
    'bar': ['crawl', 'opening', 'launch'],
    'beach': ['cleanup', 'clean-up', 'tidy', 'volunteer', 'outdoor'],
    'cleanup': ['volunteer', 'tidy'],
    'litter': ['cleanup', 'clean-up', 'volunteer'],
    'community': ['volunteer', 'fundraiser', 'open house', 'bake sale', 'yard sale', 'street'],
    'neighborhood': ['street', 'yard sale', 'open house', 'volunteer'],
    'neighbourhood': ['street', 'yard sale', 'open house', 'volunteer'],
    'charity': ['fundraiser', 'volunteer', 'auction'],
    'nonprofit': ['fundraiser', 'volunteer', 'auction'],
    'opening': ['launch'],
    'housewarming': ['open house'],
    'meetup': ['club', 'gathering'],
    // WALK-LOG Journeys 30–32.
    'cabin': ['camping', 'weekend', 'trip', 'getaway'],
    'getaway': ['trip', 'weekend', 'camping'],
    'tickets': ['dinner', 'supper', 'tasting', 'fundraiser', 'show'],
    'ticket': ['dinner', 'supper', 'tasting', 'fundraiser', 'show'],
    'paid': ['dinner', 'supper', 'tasting', 'fundraiser'],
  };

  // Words too common to mean anything on their own in a search.
  static const _quiet = {'the', 'and', 'for', 'our', 'are', 'with', 'you', 'who', 'what', 'all', 'can'};

  static String _flat(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s\-–]+'), '');

  List<AppTemplate> _match(List<AppTemplate> all) {
    final q = _flat(_query.trim());
    if (q.isEmpty) return all;
    final also = [for (final w in _also[q] ?? const <String>[]) _flat(w)];
    // WALK-LOG Journeys 30–32: the whole phrase first, as before; then each
    // word on its own (and its other words), against the name, what it is
    // for AND the template's tags – "cabin weekend", "weekend away", "when
    // are we free" and "paid dinner" all found nothing as one phrase.
    final words = [
      for (final w in _query.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
        if (w.length >= 3 && !_quiet.contains(w)) w,
    ];
    final title = <AppTemplate>[];
    final rest = <AppTemplate>[];
    final near = <AppTemplate>[];
    final byWord = <(AppTemplate, int)>[];
    for (final t in all) {
      final name = _flat(t.title);
      final about = _flat(t.description);
      final tags = [for (final g in t.tags) _flat(g)];
      bool has(String w) => name.contains(w) || about.contains(w) || tags.any((g) => g.contains(w));
      if (name.contains(q)) {
        title.add(t);
      } else if (about.contains(q) || tags.any((g) => g.contains(q))) {
        rest.add(t);
      } else if (also.any(has)) {
        near.add(t);
      } else if (words.length > 1 || also.isEmpty) {
        final hits = words.where((w) => has(w) || (_also[w] ?? const <String>[]).any((x) => has(_flat(x)))).length;
        if (hits > 0) byWord.add((t, hits));
      }
    }
    byWord.sort((a, b) => b.$2.compareTo(a.$2));
    // Once per search that only the word-by-word match answered.
    if (title.isEmpty && rest.isEmpty && near.isEmpty && byWord.isNotEmpty && _query != _trackedWordQuery) {
      _trackedWordQuery = _query;
      FunnelClient.instance.track('template_search_by_word', props: {'words': words.length, 'results': byWord.length});
    }
    return [...title, ...rest, ...near, for (final e in byWord) e.$1];
  }

  String? _trackedWordQuery;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (widget.svc.templates.isEmpty) await widget.svc.listTemplates();
      // The pictures follow the names on their own round-trip, so the shelf
      // paints immediately and fills in behind itself.
      if (mounted) widget.svc.listTemplateArt();
    });
  }

  // A grid that decides its own columns from the width, so the same wall is
  // two columns on a device and four on a laptop without a breakpoint table.
  Widget _grid(List<AppTemplate> items, {double min = 236, double gap = 14}) =>
      LayoutBuilder(
        builder: (context, c) {
          final cols = (c.maxWidth / (min + gap)).floor().clamp(1, 5);
          final w = (c.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            clipBehavior: Clip.none,
            children: [
              for (final t in items)
                _TemplateRailCard(
                  key: ValueKey('tpl_${t.slug}'),
                  template: t,
                  width: w,
                  onUse: () => widget.onUse(t),
                ),
            ],
          );
        },
      );

  Widget _wall(
    BuildContext context,
    ColorScheme scheme,
    List<AppTemplate> items,
    int total,
  ) {
    return ListView(
      padding: widget.padding,
      children: [
        if (widget.title != null) ...[
          MimiColumnTitle(widget.title!),
          const SizedBox(height: 6),
        ],
        SizedBox(
          height: 42,
          child: TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _query = v),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Search occasions',
              prefixIcon: const Icon(Icons.search, size: 18),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _query = '');
                      },
                    ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(999),
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 4),
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 44),
            child: Center(
              child: Text(
                'Nothing matches that. Describe it instead - Mimi will build '
                'it from scratch.',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
          )
        else
          _grid(items, min: widget.cardMin),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild when the service loads/refreshes templates.
    return AnimatedBuilder(
      animation: widget.svc,
      builder: (context, _) {
        final templates = widget.svc.templates;
        if (templates.isEmpty) {
          // The wall IS the screen, and a screen that vanishes reads as broken
          // rather than as loading.
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(40),
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }

        final scheme = Theme.of(context).colorScheme;
        return _wall(context, scheme, _match(templates), templates.length);
      },
    );
  }
}

// A single template card: the occasion's OWN artwork, its own emoji, its name
// and what it is for — visible without a tap.
//
// It used to be a 188px sky-blue tile carrying a 64px emoji and a "Details"
// button that flowed the description in on tap. Two things were wrong with
// that. The description is how somebody decides whether a template is the one
// they want, so it belongs on the card rather than one tap away; and every
// template ships hand-authored artwork that nothing had ever drawn, so the
// shelf advertised the product instead of the occasions on it.
//
// Preserved from the old card: the hover lift, the emoji, the category pill
// behind its flag, and BOTH ways in — the whole art/title area is the primary
// tap target and the Preview button confirms.
class _TemplateRailCard extends StatefulWidget {
  final AppTemplate template;
  final VoidCallback onUse;

  /// Set by the wall, which sizes its own columns.
  final double width;

  const _TemplateRailCard({
    super.key,
    required this.template,
    required this.onUse,
    required this.width,
  });

  @override
  State<_TemplateRailCard> createState() => _TemplateRailCardState();
}

class _TemplateRailCardState extends State<_TemplateRailCard> {
  bool _hovered = false;

  Widget _band() {
    final t = widget.template;
    final art = t.art;
    final photo = t.photo;
    Widget fallback() => art == null
        ? Center(child: Text(t.icon, style: const TextStyle(fontSize: 46)))
        : MotifPreview(svg: art.card);

    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ColoredBox(
        color: _parseHex(art?.surface) ?? context.house.circle,
        child: photo == null || photo.isEmpty
            ? fallback()
            : Image.network(
                photo,
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => fallback(),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = widget.template;
    final hasDesc = t.description.trim().isNotEmpty;
    final accent = _parseHex(t.art?.accent) ?? MimiBrand.skyBlue;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 1.015 : 1,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: widget.width,
          decoration: BoxDecoration(
            color: context.house.card,
            borderRadius: BorderRadius.circular(18),
            // The border takes the OCCASION's accent on hover and stays quiet
            // otherwise, so a wall of cards reads as one shelf at rest and the
            // one under the cursor reads as itself.
            border: Border.all(
              color: _hovered
                  ? accent.withValues(alpha: 0.85)
                  : (context.house.dark ? context.house.hairline : Colors.black.withValues(alpha: 0.10)),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: context.house.dark ? 0 : (_hovered ? 0.15 : 0.07)),
                blurRadius: _hovered ? 18 : 12,
                offset: Offset(0, _hovered ? 6 : 3),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Artwork + name + description = the primary "preview" tap
              // target, exactly as the icon/title block used to be.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onUse,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // ONE MARK PER SURFACE. The emoji is the event's mark at
                    // small sizes and the artwork is its face at large ones —
                    // and on a card the title sits directly under the drawing,
                    // so a badge over it answers a question already answered.
                    // The emoji is still the FALLBACK when a template has no
                    // artwork (see _band), which is the case where a glyph is
                    // the only thing that reads.
                    _band(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.title,
                            style: mimiAppTitleStyle(
                              TextStyle(
                                color: scheme.onSurface,
                                fontSize: MimiType.lead,
                                height: 1.15,
                              ),
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (hasDesc) ...[
                            const SizedBox(height: 6),
                            Text(
                              t.description,
                              style: TextStyle(
                                fontSize: MimiType.rowLine,
                                color: scheme.onSurfaceVariant,
                                height: 1.38,
                              ),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                child: SizedBox(
                  width: double.infinity,
                  // AN EVERYDAY PILL, not the sky fill (DESIGN-SYSTEM.md
                  // rule 3): a wall of 64 filled buttons out-shouted "Build
                  // it", the one main action on the screen.
                  child: FilledButton(
                    style: MimiPill.styleOf(context).copyWith(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: widget.onUse,
                    child: Text('Preview', style: roleStyle(TextRole.button, house: context.house)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tiny overline that gives each declared-parameter chip row its context —
/// the chips alone read as decoration; four words make them a form. A group's
/// name inside a card: the house small-caps label (DESIGN-SYSTEM.md rule 5).
class _FieldLabel extends StatelessWidget {
  final String text;
  const _FieldLabel(this.text);

  @override
  Widget build(BuildContext context) => RoleLabel(text);
}
