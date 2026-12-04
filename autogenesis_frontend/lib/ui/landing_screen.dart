import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/funnel_client.dart';
import 'auth_screen.dart';
import 'landing_pieces.dart';
import 'signed_out_create.dart';
import 'agent_connection_screen.dart';
import '../widgets/mimi_ui.dart';

/// The logged-out front door (FRONT-DOOR, Sep 18 2026).
///
/// "Plans for now. Memories for later." as one screen, split on a slant:
/// about 70% plans, 30% memories. The plans side is a slow wall of what Mimi
/// does – her notices and one-tap fixes, what she has already done, the
/// notifications, the widgets she builds – dissolving before it reaches the
/// headline. The memories side is an evening with two photo slots, each
/// rotating through its own group of events.
///
/// Wide screens set the two sides side by side; narrow ones (devices) stack
/// plans over memories and put a single "Get started" at the bottom, where
/// the thumb is. There is no second section: the owner ruled the page is the
/// one screen.
///
/// CREATE-PLAN §16: "Get started" and the wide hero's "Plan an event" open the
/// create sheet signed out (`signed_out_create.dart`), and sign-in comes on
/// Build. "Sign in" is the one door that goes straight to [AuthScreen].
///
/// Every account-boundary action pushes [AuthScreen]; after sign-in the root
/// router swaps to Home. The magic-link and native-handoff flows live in
/// AuthState and never depended on which screen was at the root.
class LandingScreen extends StatefulWidget {
  const LandingScreen({super.key});

  @override
  State<LandingScreen> createState() => _LandingScreenState();
}

class _LandingScreenState extends State<LandingScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(vsync: this, duration: kLandingClock);

  @override
  void initState() {
    super.initState();
    // Queued in FunnelClient until (unless) this visitor signs in – the
    // pre-auth journey only becomes attributable once there is a user.
    FunnelClient.instance.screen('landing');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce motion stops the wall and the photo rotation where they stand.
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.stop();
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  void _signIn(String cta, bool wide) {
    FunnelClient.instance.track('landing_cta_tapped', props: {'cta': cta, 'layout': wide ? 'wide' : 'narrow'});
    // CREATE-PLAN §16 (owner, Sep 21 2026): the doors that START something open
    // the create sheet signed out – say what you're planning, sign in on Build.
    // Only "Sign in" goes straight to sign-in. The FRONT-DOOR ruling that every
    // door here leads to sign-in rested on create being sign-in gated; it no
    // longer is, so a create door now earns its place on the wide hero too.
    if (cta != 'sign_in') {
      startSignedOutCreate(context, door: 'landing_$cta');
      return;
    }
    // The heading follows the door: "Get started" gets the plain welcome.
    final (title, subtitle) = switch (cta) {
      'sign_in' => ('Welcome back', 'New here? Signing in with any of these creates your account.'),
      _ => (null, null),
    };
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => AuthScreen(title: title, subtitle: subtitle)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kLandingPaper,
      body: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 900 && c.maxWidth >= c.maxHeight;
          return wide ? _wide(c) : _narrow(c);
        },
      ),
    );
  }

  // ---- wide --------------------------------------------------------------

  static Path _dayRegion(Size s) => Path()
    ..moveTo(0, 0)
    ..lineTo(s.width * 0.76, 0)
    ..lineTo(s.width * 0.66, s.height)
    ..lineTo(0, s.height)
    ..close();

  static Path _duskRegion(Size s) => Path()
    ..moveTo(s.width * 0.76, 0)
    ..lineTo(s.width, 0)
    ..lineTo(s.width, s.height)
    ..lineTo(s.width * 0.66, s.height)
    ..close();

  Widget _wide(BoxConstraints c) {
    final w = c.maxWidth;
    final h = math.max(c.maxHeight, 640.0);
    final inset = MediaQuery.paddingOf(context).top;
    final pad = (w * 0.05).clamp(40.0, 72.0);
    final plans = (w * 0.083).clamp(72.0, 120.0);
    final memories = (w * 0.047).clamp(42.0, 64.0);
    final photo = (w * 0.13).clamp(120.0, 190.0);

    final dayContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        LandingHeadline(first: 'Plans', lead: 'for ', word: 'now.', size: plans, color: kLandingInk, gradient: kLandingNowGradient),
        SizedBox(height: plans * 0.22),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: const Text(
            "Describe what you're planning. Mimi builds its event page, then coordinates it with you "
            "– who's coming, what's still missing, who needs a reminder.",
            style: TextStyle(fontSize: MimiType.section, height: 1.5, fontWeight: FontWeight.w500, color: kLandingBody),
          ),
        ),
        const SizedBox(height: 26),
        // The owner took Create off this hero because it could only lead to
        // sign-in. CREATE-PLAN §16 changed that: it now opens the sentence,
        // signed out, so it is the primary door and Sign in sits beside it.
        Wrap(
          spacing: 14,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton(
              onPressed: () => _signIn('plan', true),
              style: FilledButton.styleFrom(
                backgroundColor: kLandingInk,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 20),
                shape: const StadiumBorder(),
                elevation: 6,
                shadowColor: kLandingInk.withValues(alpha: 0.4),
                textStyle: const TextStyle(fontSize: MimiType.section, fontWeight: FontWeight.w700),
              ),
              child: const Text('Plan an event'),
            ),
            TextButton(
              onPressed: () => showAgentConnection(context),
              child: const Text('Connect your agent'),
            ),
            TextButton(
              onPressed: () => _signIn('sign_in', true),
              style: TextButton.styleFrom(
                foregroundColor: kLandingInk,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(fontSize: MimiType.section, fontWeight: FontWeight.w700),
              ),
              child: const Text('Sign in'),
            ),
          ],
        ),
      ],
    );

    final duskContent = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        LandingMemoryPair(clock: _clock, photo: photo),
        const SizedBox(height: 22),
        LandingHeadline(
          first: 'Memories',
          lead: 'for ',
          word: 'later.',
          size: memories,
          color: Colors.white,
          gradient: kLandingLaterGradient,
          italic: true,
          textAlign: TextAlign.end,
        ),
        const SizedBox(height: 14),
        Text(
          "Events aren't forgotten – every event has a collective hub in your memories gallery.",
          textAlign: TextAlign.end,
          style: TextStyle(fontSize: MimiType.lead, height: 1.5, fontWeight: FontWeight.w500, color: Colors.white.withValues(alpha: 0.85)),
        ),
      ],
    );

    return SingleChildScrollView(
      child: SizedBox(
        width: w,
        height: h,
        child: Stack(
          children: [
            // The plans side: the wall, and the words with the wall dissolving
            // behind them. Clipped to the day's slant, so the dissolve never
            // spills onto the evening.
            Positioned.fill(
              child: ClipPath(
                clipper: _RegionClipper(_dayRegion),
                child: Stack(
                  children: [
                    Positioned.fill(child: LandingWall(clock: _clock, columnWidth: 236, gap: 16)),
                    Positioned(
                      left: pad,
                      bottom: pad,
                      width: math.min(w * 0.58, 660),
                      child: LandingDissolve(fade: 200, feather: 240, reach: pad + 40, child: dayContent),
                    ),
                  ],
                ),
              ),
            ),
            Positioned.fill(
              child: CustomPaint(
                painter: LandingDuskPainter(
                  region: _duskRegion,
                  seamA: (s) => Offset(s.width * 0.76, -10),
                  seamB: (s) => Offset(s.width * 0.66, s.height + 10),
                  swags: 5,
                  sag: const Offset(22, 0),
                ),
              ),
            ),
            Positioned(left: 48, top: inset + 24, child: const LandingWordmarkPill(fontSize: 28)),
            Positioned(
              right: pad * 0.7,
              bottom: pad,
              width: (w * 0.27).clamp(260.0, 380.0),
              child: duskContent,
            ),
          ],
        ),
      ),
    );
  }

  // ---- narrow ------------------------------------------------------------

  Widget _narrow(BoxConstraints c) {
    final w = c.maxWidth;
    final pads = MediaQuery.paddingOf(context);
    // Short devices (an SE, older Androids) get a tighter set so "Get
    // started" stays on the first screen.
    final compact = c.maxHeight < 740;
    final slant = w * 0.13;
    // The evening is about a third of the screen: the photos and the words
    // share one row, "Get started" under them. The photos take what the row
    // and that third allow, the words keep at least 150.
    final content = math.min(w - 40, 720.0);
    final photo = LandingMemoryPair.photoFor(
      math.min(content * 0.56, content - 162),
      c.maxHeight * 0.3,
    ).clamp(64.0, 170.0);
    final words = content - LandingMemoryPair.widthFor(photo) - 12;

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ColoredBox(
          color: kLandingPaper,
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, pads.top + 12, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // A Wrap, so "Sign in" drops under the wordmark at the largest
                // text sizes rather than overflowing.
                // Full width, or spaceBetween has nothing to spread across
                // and "Sign in" sits against the wordmark.
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    runSpacing: 10,
                    children: [
                      const LandingWordmarkPill(fontSize: MimiType.panelTitle),
                      TextButton(
                        onPressed: () => _signIn('sign_in', false),
                        style: TextButton.styleFrom(
                          backgroundColor: kChromeButtonGround,
                          foregroundColor: kMimiInk,
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                          textStyle: const TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700),
                        ),
                        child: const Text('Sign in'),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: compact ? 14 : 30),
                LandingHeadline(first: 'Plans', lead: 'for ', word: 'now.', size: compact ? 48 : 58, color: kLandingInk, gradient: kLandingNowGradient, screenBound: true),
                SizedBox(height: compact ? 8 : 12),
                Text(
                  'Mimi builds its event page, then coordinates it with you.',
                  style: TextStyle(fontSize: compact ? MimiType.body : MimiType.lead, height: 1.45, fontWeight: FontWeight.w500, color: kLandingBody),
                ),
              ],
            ),
          ),
        ),
        // The dissolve: the wall fades out before it reaches the words.
        Container(
          height: compact ? 40 : 72,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [kLandingPaper, Color(0x00F3FAFD)],
            ),
          ),
        ),
      ],
    );

    final dusk = Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: -slant,
          bottom: 0,
          child: CustomPaint(
            painter: LandingDuskPainter(
              region: (s) => Path()
                ..moveTo(0, slant)
                ..lineTo(s.width, 0)
                ..lineTo(s.width, s.height)
                ..lineTo(0, s.height)
                ..close(),
              seamA: (s) => Offset(-10, slant + 1),
              seamB: (s) => Offset(s.width + 10, -1),
              swags: 3,
              sag: const Offset(0, 20),
              stars: 18,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(20, compact ? 10 : 16, 20, pads.bottom + (compact ? 12 : 18)),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  LandingMemoryPair(clock: _clock, photo: photo),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        LandingHeadline(
                          first: 'Memories',
                          lead: 'for ',
                          word: 'later.',
                          size: (words * 0.2).clamp(26.0, 44.0),
                          color: Colors.white,
                          gradient: kLandingLaterGradient,
                          italic: true,
                          textAlign: TextAlign.end,
                          // Measured against this column, not the screen.
                          screenBound: true,
                          gutter: w - words,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          "Events aren't forgotten – every event has a collective hub in your memories gallery.",
                          textAlign: TextAlign.end,
                          style: TextStyle(
                            fontSize: compact ? MimiType.rowLine : MimiType.body,
                            height: 1.4,
                            fontWeight: FontWeight.w500,
                            color: Colors.white.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              SizedBox(height: compact ? 12 : 16),
              SizedBox(
                height: compact ? 52 : 56,
                child: FilledButton(
                  onPressed: () => _signIn('get_started', false),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: kLandingInk,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    textStyle: const TextStyle(fontSize: MimiType.section, fontWeight: FontWeight.w800),
                  ),
                  child: const Text('Get started'),
                ),
              ),
              TextButton(
                onPressed: () => showAgentConnection(context),
                style: TextButton.styleFrom(foregroundColor: kLandingPaper),
                child: const Text('Connect your agent'),
              ),
            ],
          ),
            ),
          ),
        ),
      ],
    );

    // Fills the screen, and scrolls instead of overflowing at the largest
    // text sizes.
    return CustomScrollView(
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  alignment: Alignment.topCenter,
                  children: [
                    Positioned.fill(child: LandingWall(clock: _clock, columnWidth: 200, gap: 12)),
                    header,
                  ],
                ),
              ),
              dusk,
            ],
          ),
        ),
      ],
    );
  }
}

class _RegionClipper extends CustomClipper<Path> {
  const _RegionClipper(this.region);

  final Path Function(Size) region;

  @override
  Path getClip(Size size) => region(size);

  @override
  bool shouldReclip(_RegionClipper old) => false;
}
