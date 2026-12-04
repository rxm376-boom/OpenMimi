import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show kReleaseMode, debugPrintStack, kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../auth/auth_state.dart';
import '../auth/federated_sign_in.dart';
// Google's SDK-rendered button exists on web only; the stub keeps
// google_sign_in_web out of native builds entirely (same pattern as clear_url_*).
import '../auth/google_web_button_stub.dart'
    if (dart.library.js_interop) '../auth/google_web_button_web.dart';
import '../widgets/mimi_wordmark.dart';
import '../services/funnel_client.dart';
import '../widgets/mimi_ui.dart';
import 'landing_pieces.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, this.title, this.subtitle, this.onConnectAsGuest});

  /// The heading, when the door the person came through has something better
  /// to say than "Welcome to Mimi" ("Let's make your first event", "Sign in
  /// to ask to join").
  final String? title;
  final String? subtitle;
  final VoidCallback? onConnectAsGuest;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> with TickerProviderStateMixin {
  // Drives the wall and the photo slots (the landing's clock).
  late final AnimationController _clock = AnimationController(vsync: this, duration: kLandingClock);
  // A wide screen's art alternates between the two halves of the slogan,
  // nine seconds each: its own clock, so it can never fall out of step with
  // the photos' three-second rotation.
  late final AnimationController _scenes = AnimationController(vsync: this, duration: _kSceneCycle);
  static const _kSceneCycle = Duration(seconds: 18);
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  String? _error;
  bool _submitting = false;
  bool _emailSent = false; // Tracks if the magic link was sent
  bool _usePassword = false; // Password mode vs magic-link mode
  // The chooser shows four options and no input. Picking "Continue with
  // Email" opens the email step; an address field sitting above four buttons
  // implies it applies to all of them, which it does not.
  bool _emailMode = false;
  bool _signUp = false; // Within password mode: create-account vs sign-in
  bool _obscure = true;
  bool _verifyingCode = false;
  bool _resent = false;
  // Resolved async: Apple's availability depends on the OS version on Apple
  // platforms and on the Services ID being configured everywhere else.
  bool _appleAvailable = false;
  // Non-null when Google's SDK failed to initialise. Shown in debug only: the
  // cause is almost always a console misconfiguration (unregistered origin,
  // wrong client id), which is a developer problem, not a user-facing one.
  String? _googleInitError;

  @override
  void initState() {
    super.initState();
    // Queued until sign-in succeeds (the funnel transport is the user
    // channel); a visitor who never converts is deliberately untracked.
    FunnelClient.instance.screen('sign_in');
    // Resume an in-flight code attempt restored from a previous launch (the
    // OS killed the app while the user was off reading the email). Lands
    // straight on the code-entry step so the emailed code still has a home.
    final auth = context.read<AuthState>();
    final pendingId = auth.pendingAttemptId;
    if (pendingId != null && pendingId.isNotEmpty) {
      _emailSent = true;
      _emailCtrl.text = auth.pendingEmail ?? '';
    }

    _initFederated();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce motion: everything stands still, on the evening.
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.stop();
      _scenes
        ..stop()
        ..value = 0;
    } else {
      if (!_clock.isAnimating) _clock.repeat();
      if (!_scenes.isAnimating) _scenes.repeat();
    }
  }

  /// Prepare the provider buttons. On web the Google result does NOT come back
  /// from a button callback — the SDK renders its own button and delivers the
  /// account on a stream — so the listener is wired here, before anything is
  /// drawn.
  Future<void> _initFederated() async {
    if (FederatedSignIn.googleConfigured) {
      // Split deliberately: initialize() and authenticationEvents fail for
      // different reasons, and lumping them in one try only told us "Google
      // broke" without saying which half. The stage label is what makes a
      // minified release stack actionable.
      var stage = 'initialize';
      try {
        await FederatedSignIn.ensureGoogleInitialized();
        stage = 'authenticationEvents';
        FederatedSignIn.listenForGoogle(_exchange);
        stage = 'done';
      } catch (e, st) {
        debugPrint('[auth] Google sign-in failed at stage: $stage');
        // Email sign-in must still work, so this is caught rather than
        // thrown — but it is NOT swallowed. Silently eating it leaves the web
        // button stuck on Google's "Getting ready" placeholder with no clue
        // why, which is exactly the dead end this comment exists to prevent.
        debugPrint('[auth] Google sign-in init failed: $e');
        debugPrintStack(stackTrace: st);
        if (mounted) {
          setState(() => _googleInitError = e.toString());
        }
      }
    }

    final apple = await FederatedSignIn.appleAvailable();
    if (mounted) setState(() => _appleAvailable = apple);
  }

  /// The single funnel every provider result flows through: hand the signed
  /// token to the server and let it decide who this is.
  Future<void> _exchange(FederatedCredential credential) async {
    if (!mounted) return;
    setState(() {
      _error = null;
      _submitting = true;
    });

    try {
      await context.read<AuthState>().signInWithProvider(
            provider: credential.provider,
            idToken: credential.idToken,
            nonce: credential.nonce,
          );
    } catch (e) {
      if (mounted) setState(() => _error = _cleanError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _providerSignIn(Future<FederatedCredential> Function() flow) async {
    setState(() => _error = null);
    try {
      final credential = await flow();
      await _exchange(credential);
    } on FederatedSignInCancelled {
      // Backing out is not a failure — say nothing.
    } catch (e) {
      if (mounted) setState(() => _error = _cleanError(e));
    }
  }

  /// Turn whatever was thrown into something worth showing a person.
  ///
  /// Server-authored messages are already written for humans, so they pass
  /// through untouched. Provider SDK errors are not: they surface as things
  /// like `SignInWithAppleCredentialsException(... UNKNOWN_SIWA_ERROR)`, which
  /// tells the user nothing and looks like a crash. Those get mapped; anything
  /// unrecognised falls back to a plain apology rather than leaking a Dart
  /// exception into the UI.
  String _cleanError(Object e) {
    final raw = e.toString().replaceFirst('Exception: ', '').trim();

    if (raw.contains('UNKNOWN_SIWA_ERROR') ||
        raw.contains('SignInWithApple') ||
        raw.contains('AuthorizationErrorCode')) {
      return "Apple sign-in didn't finish. Please try again.";
    }

    if (raw.contains('GoogleSignInException') ||
        raw.contains('popup_closed') ||
        raw.contains('idpiframe')) {
      return "Google sign-in didn't finish. Please try again.";
    }

    if (raw.contains('SocketException') ||
        raw.contains('Failed host lookup') ||
        raw.contains('ClientException') ||
        raw.contains('TimeoutException')) {
      return "Couldn't reach the server. Check your connection and try again.";
    }

    // A message the server wrote for a person: short, no type names, no stack.
    final looksHumanWritten = !raw.contains('Exception') &&
        !raw.contains('Error:') &&
        raw.length < 200;

    return looksHumanWritten && raw.isNotEmpty
        ? raw
        : 'Something went wrong. Please try again.';
  }

  /// Errors sat as bare red text, which read as a stack trace bolted to the
  /// form. A contained banner separates "what went wrong" from the fields.
  Widget _errorBanner(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: kMimiDangerGround,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: kMimiDanger.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 18, color: kMimiDanger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: kMimiDanger,
                fontSize: MimiType.body,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Google's rendered button is the ONE element here we cannot restyle, so the
  // other three are matched to IT rather than the other way round. These are
  // its actual values: a #dadce0 hairline, 40pt tall at size "large", and
  // Roboto 14 medium. Chasing our old 48pt / grey.shade400 styling would have
  // left Google's looking permanently wrong no matter what we did to ours.
  static const Color _gsiBorder = Color(0xFFDADCE0);
  // Google's logo box and its inset from the button edge. Ours copy both so
  // all four glyphs sit on one vertical line.
  static const double _gsiLogoSlot = 20;
  static const double _gsiLogoInset = 12;
  // One height for all four. Google's rendered pill came out taller than its
  // nominal "large" size, so this matches THAT rather than the spec — it is
  // the row we cannot resize, so it sets the rhythm.
  static const double _optionHeight = 48;

  /// Google renders its label in Roboto 14 / #3C4043 with 0.25 letter spacing
  /// and gives us no way to change it, so ours copy that — except the weight.
  ///
  /// Google's spec weight is 500, but its button is REAL DOM TEXT rasterised
  /// by the browser, while Flutter web paints text to canvas. The same nominal
  /// weight comes out visibly heavier in Flutter, so a matching w500 read as
  /// bolder than Google's beside it. w400 is the weight that LOOKS equal,
  /// which is the only thing that matters here — if it ever reads too light,
  /// this single value is the dial.
  ///
  /// Plain 'Roboto', not GoogleFonts.roboto: it is already the web engine's
  /// default face and Android's system face, and on iOS Google's rendered
  /// button never appears (native sign-in draws ours), so there is nothing to
  /// match. Fetching a font over the network on the signed-out path bought
  /// nothing and failed whenever the fetch did (FRONT-DOOR, Sep 18 2026).
  TextStyle _gsiTextStyle() => const TextStyle(
        fontFamily: 'Roboto',
        fontSize: MimiType.body,
        fontWeight: FontWeight.w400,
        letterSpacing: 0.25,
        color: Color(0xFF3C4043),
      );

  /// One shape for every sign-in option, so no route looks more "correct"
  /// than another. Height tracks Google's on web; native keeps the roomier
  /// 48pt touch target, where their web button never appears.
  Widget _optionButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    bool busy = false,
  }) {
    // NOT OutlinedButton.icon: that centres icon+label as a single group, so
    // every button's glyph lands at a different x depending on how long its
    // label is — which is why the column of logos looked ragged. Google's
    // button pins its logo to the left and centres the text in what's left, so
    // this mirrors that: fixed-width logo slot at a fixed inset, label centred
    // in the remainder, and a matching spacer on the right so the centring is
    // true rather than optical.
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(_optionHeight),
        foregroundColor: const Color(0xFF3C4043),
        side: const BorderSide(color: _gsiBorder),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: _gsiLogoInset),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _gsiLogoSlot,
            height: _gsiLogoSlot,
            child: busy
                ? const Padding(
                    padding: EdgeInsets.all(1),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(icon, size: 20),
          ),
          // Centred in the space AFTER the logo — which is exactly what
          // Google's button does. An earlier version added a balancing spacer
          // on the right to centre the label across the FULL button width;
          // that is a different centre, and it sat every label a few pixels
          // left of Google's. No spacer, same centre.
          Expanded(
            child: Center(
              child: Text(label, style: _gsiTextStyle()),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    final email = _emailCtrl.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = "Please enter a valid email");
      return;
    }

    setState(() {
      _error = null;
      _submitting = true;
    });

    try {
      // We call a new 'sendMagicLink' method in your AuthState
      await context.read<AuthState>().sendMagicLink(email);

      // Update UI to show the code-entry step
      _codeCtrl.clear();
      if (mounted) setState(() => _emailSent = true);
    } catch (e) {
      setState(() => _error = _readableError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // The 6-digit code is the RELIABLE completion path: it finishes sign-in in
  // this app no matter where the emailed link opened (another browser, another
  // device) or whether a mail scanner visited it first. The link is just the
  // faster alternative when it happens to open here.
  Future<void> _submitCode() async {
    final code = _codeCtrl.text.trim();
    if (code.length != 6) {
      setState(() => _error = 'Enter the 6-digit code from the email');
      return;
    }

    setState(() {
      _error = null;
      _verifyingCode = true;
    });

    try {
      await context.read<AuthState>().verifyPendingCode(code);
      // Auth state flips; the root router swaps to HomeScreen.
    } catch (e) {
      setState(() => _error = _readableError(e));
    } finally {
      if (mounted) setState(() => _verifyingCode = false);
    }
  }

  Future<void> _resend() async {
    final email = context.read<AuthState>().pendingEmail ?? _emailCtrl.text.trim();
    if (email.isEmpty) {
      setState(() {
        _emailSent = false;
        _error = null;
      });
      return;
    }

    setState(() {
      _error = null;
      _submitting = true;
    });

    try {
      await context.read<AuthState>().sendMagicLink(email);
      _codeCtrl.clear();
      if (mounted) setState(() => _resent = true);
    } catch (e) {
      setState(() => _error = _readableError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitPassword() async {
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = "Please enter a valid email");
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = "Please enter your password");
      return;
    }

    setState(() {
      _error = null;
      _submitting = true;
    });

    try {
      await context.read<AuthState>().loginWithPassword(email, password);
    } catch (e) {
      setState(() => _error = _readableError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitSignUp() async {
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    final confirm = _confirmCtrl.text;
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = "Please enter a valid email");
      return;
    }
    if (password.length < 8) {
      setState(() => _error = "Password must be at least 8 characters");
      return;
    }
    if (password != confirm) {
      setState(() => _error = "Passwords don't match");
      return;
    }

    setState(() {
      _error = null;
      _submitting = true;
    });

    try {
      await context.read<AuthState>().registerWithPassword(email, password);
    } catch (e) {
      setState(() => _error = _readableError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  String _readableError(Object e) {
    final raw = e.toString();
    if (raw.startsWith('Exception: '))
      return raw.substring('Exception: '.length);
    return raw;
  }

  @override
  void dispose() {
    // The Google web listener outlives a single build, so it has to be
    // cancelled here or a rebuilt sign-in screen stacks a second subscription
    // and exchanges the same credential twice.
    FederatedSignIn.disposeGoogleListener();
    _clock.dispose();
    _scenes.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  // ---- the look (FRONT-DOOR, Sep 18 2026) ----------------------------------
  //
  // The landing's evening carries on here, so signing in reads as the same
  // place rather than a form on a flat blue page. Wide screens split: the
  // evening on the left, the form on white on the right. Devices put a short
  // evening on top and the form in a sheet under it. The heading follows the
  // door the person came through (AuthScreen.title).

  static const Color _ink = kLandingInk;

  // Google's rendered web button is never wider than 400, and centres itself
  // when its column is wider – so the column never is, and every other
  // option lines up with it.
  static const double _formWidth = 400;

  Widget _primary(String label, VoidCallback? onPressed, {bool busy = false}) {
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: _ink,
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(_optionHeight),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w700),
      ),
      child: busy
          ? const SizedBox(
              height: 18,
              width: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
            )
          : Text(label),
    );
  }

  InputDecoration _fieldDecoration(String label, {String? helper, Widget? suffix}) {
    OutlineInputBorder edge(Color c, [double w = 1.5]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: c, width: w),
        );
    return InputDecoration(
      labelText: label,
      helperText: helper,
      suffixIcon: suffix,
      filled: true,
      fillColor: Colors.white,
      border: edge(kMimiField),
      enabledBorder: edge(kMimiField),
      focusedBorder: edge(kMimiInk, 2),
    );
  }

  Widget _textLink(String label, VoidCallback? onPressed) => Center(
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: kMimiInk,
            textStyle: const TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700),
          ),
          child: Text(label),
        ),
      );

  Widget _heading(String title, String? subtitle, bool wide) => Column(
        crossAxisAlignment: wide ? CrossAxisAlignment.start : CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: mimiHeaderStyle(TextStyle(
              fontSize: wide ? 34 : 28,
              fontWeight: FontWeight.w900,
              height: 1.1,
              letterSpacing: wide ? -1 : -0.8,
              color: _ink,
            )),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 8),
            Text(subtitle, style: const TextStyle(fontSize: MimiType.lead, height: 1.45, color: kMimiMuted)),
          ],
        ],
      );

  /// Apple first on Apple's own devices, Google first everywhere else – a
  /// fixed order per platform, never ranked by use.
  List<Widget> _providers() {
    final apple = _appleAvailable
        ? _optionButton(
            icon: Icons.apple,
            label: 'Continue with Apple',
            onPressed: _submitting ? null : () => _providerSignIn(FederatedSignIn.apple),
          )
        : null;
    // Google's button is only offered when its SDK actually came up.
    // renderButton() paints an empty platform-view slot when Identity Services
    // failed to load or initialise – a grey slab where a button should be.
    final google = FederatedSignIn.googleConfigured && _googleInitError == null
        ? (FederatedSignIn.googleUsesOwnButton
            ? _optionButton(
                icon: Icons.g_mobiledata,
                label: 'Continue with Google',
                onPressed: _submitting ? null : () => _providerSignIn(FederatedSignIn.google),
              )
            // Web only: Google mandates their own rendered button, so this one
            // cannot be restyled to match its neighbours. Boxed to the same
            // height so the column still lines up.
            : SizedBox(height: _optionHeight, child: googleWebButton()))
        : null;
    final appleFirst = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS);
    final ordered = [for (final b in appleFirst ? [apple, google] : [google, apple]) if (b != null) b];
    return [
      for (var i = 0; i < ordered.length; i++) ...[
        if (i > 0) const SizedBox(height: 10),
        ordered[i],
      ],
      // Developer diagnostic, not a user-facing error: muted and debug-only.
      if (_googleInitError != null && !kReleaseMode)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Google sign-in unavailable in this build – $_googleInitError',
            style: TextStyle(fontSize: MimiType.micro, color: Colors.grey.shade600),
            textAlign: TextAlign.center,
          ),
        ),
    ];
  }

  Widget _orDivider() => const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Row(children: [
          Expanded(child: Divider(color: kMimiHairline)),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Text('or', style: TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600, color: kMimiFaint)),
          ),
          Expanded(child: Divider(color: kMimiHairline)),
        ]),
      );

  Widget _emailField({required bool autofocus}) => TextField(
        controller: _emailCtrl,
        autofocus: autofocus,
        enabled: !_submitting,
        decoration: _fieldDecoration('Email'),
        keyboardType: TextInputType.emailAddress,
        autofillHints: const [AutofillHints.email],
        textInputAction: _usePassword ? TextInputAction.next : TextInputAction.done,
        onSubmitted: (_) => _usePassword ? null : _submit(),
      );

  /// Every step of the form: choose, email, password, and the code.
  List<Widget> _form(bool wide) {
    final auth = context.watch<AuthState>();

    if (_emailSent) {
      return [
        Align(
          alignment: wide ? Alignment.centerLeft : Alignment.center,
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: MimiBrand.skyBlue,
              borderRadius: BorderRadius.circular(22),
            ),
            child: const Icon(Icons.mark_email_read_outlined, size: 36, color: kMimiOnSky),
          ),
        ),
        const SizedBox(height: 20),
        _heading(
          _resent ? 'New code sent' : 'Check your email',
          'We emailed ${auth.pendingEmail ?? auth.pendingHint ?? _emailCtrl.text} a 6-digit code and a sign-in link. '
              'Enter the code here:',
          wide,
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _codeCtrl,
          enabled: !_verifyingCode,
          autofocus: true,
          keyboardType: TextInputType.number,
          autofillHints: const [AutofillHints.oneTimeCode],
          textAlign: TextAlign.center,
          maxLength: 6,
          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: 12, color: _ink),
          decoration: _fieldDecoration('Code').copyWith(counterText: '', hintText: '••••••'),
          onChanged: (v) {
            // Auto-submit the moment 6 digits are in — one fewer tap on the
            // critical path.
            if (v.trim().length == 6 && !_verifyingCode) {
              _submitCode();
            }
          },
          onSubmitted: (_) => _submitCode(),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          _errorBanner(_error!),
        ],
        const SizedBox(height: 16),
        _primary('Verify code', _verifyingCode ? null : _submitCode, busy: _verifyingCode),
        const SizedBox(height: 10),
        const Text(
          'Tapping the link in the email works too.',
          style: TextStyle(fontSize: MimiType.body, color: kMimiFaint),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        _textLink('Send a new code', _submitting ? null : _resend),
        _textLink(
          'Use a different email',
          () => setState(() {
            _emailSent = false;
            _resent = false;
            _error = null;
          }),
        ),
      ];
    }

    final (title, subtitle) = _usePassword
        ? (_signUp ? ('Create an account', null) : ('Sign in with a password', null))
        : (widget.title ?? 'Welcome to Mimi', widget.subtitle ?? 'One account for every event you host or go to.');

    return [
      if (auth.authNotice != null)
        Container(
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: Colors.orange.shade50,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.orange.shade200),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 20, color: Colors.orange.shade800),
              const SizedBox(width: 8),
              Expanded(
                child: Text(auth.authNotice!, style: TextStyle(fontSize: MimiType.body, color: Colors.orange.shade900)),
              ),
              GestureDetector(
                onTap: () => context.read<AuthState>().clearAuthNotice(),
                child: Icon(Icons.close, size: 18, color: Colors.orange.shade800),
              ),
            ],
          ),
        ),
      _heading(title, subtitle, wide),
      const SizedBox(height: 24),

      if (_usePassword) ...[
        // Password mode IS a form, so it keeps one clear primary action.
        _emailField(autofocus: true),
        const SizedBox(height: 12),
        TextField(
          controller: _passwordCtrl,
          enabled: !_submitting,
          obscureText: _obscure,
          autofillHints: [_signUp ? AutofillHints.newPassword : AutofillHints.password],
          decoration: _fieldDecoration(
            'Password',
            helper: _signUp ? 'At least 8 characters' : null,
            suffix: IconButton(
              icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
          textInputAction: _signUp ? TextInputAction.next : TextInputAction.done,
          onSubmitted: (_) => _signUp ? null : _submitPassword(),
        ),
        if (_signUp) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _confirmCtrl,
            enabled: !_submitting,
            obscureText: _obscure,
            decoration: _fieldDecoration('Confirm password'),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submitSignUp(),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          _errorBanner(_error!),
        ],
        const SizedBox(height: 18),
        _primary(
          _signUp ? 'Create account' : 'Sign in',
          _submitting ? null : (_signUp ? _submitSignUp : _submitPassword),
          busy: _submitting,
        ),
        const SizedBox(height: 6),
        _textLink(
          _signUp ? 'Already have an account? Sign in' : "Don't have an account? Create one",
          _submitting
              ? null
              : () => setState(() {
                    _signUp = !_signUp;
                    _error = null;
                  }),
        ),
        // No magic-link shortcut here: Back returns to the chooser, where that
        // option already sits. Two routes to the same place is more to read.
        _textLink(
          'Back',
          _submitting
              ? null
              : () => setState(() {
                    _usePassword = false;
                    _emailMode = false;
                    _signUp = false;
                    _error = null;
                  }),
        ),
      ] else if (_emailMode && !wide) ...[
        // A device's email step: one field, one primary action.
        _emailField(autofocus: true),
        if (_error != null) ...[
          const SizedBox(height: 12),
          _errorBanner(_error!),
        ],
        const SizedBox(height: 16),
        _primary(widget.onConnectAsGuest == null ? 'Send me a sign-in link' : 'Email me a code', _submitting ? null : _submit, busy: _submitting),
        const SizedBox(height: 4),
        _textLink(
          'Back',
          _submitting
              ? null
              : () => setState(() {
                    _emailMode = false;
                    _error = null;
                  }),
        ),
      ] else ...[
        ..._providers(),
        if (wide) ...[
          // Wide screens have the room to take the address right here – no
          // extra step before the field.
          _orDivider(),
          _emailField(autofocus: false),
          if (_error != null) ...[
            const SizedBox(height: 12),
            _errorBanner(_error!),
          ],
          const SizedBox(height: 12),
          _primary('Continue with email', _submitting ? null : _submit, busy: _submitting),
        ] else ...[
          const SizedBox(height: 10),
          _optionButton(
            icon: Icons.mail_outline,
            label: 'Continue with email',
            onPressed: _submitting
                ? null
                : () => setState(() {
                      _emailMode = true;
                      _error = null;
                    }),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            _errorBanner(_error!),
          ],
        ],
        const SizedBox(height: 8),
        _textLink(
          'Use a password instead',
          _submitting
              ? null
              : () => setState(() {
                    _usePassword = true;
                    _signUp = false;
                    _error = null;
                  }),
        ),
        if (widget.onConnectAsGuest != null)
          _textLink('Connect as an event guest', widget.onConnectAsGuest),
      ],
    ];
  }

  Widget _eveningPainter({bool lightsDown = false, double lightsAt = 0}) => CustomPaint(
        painter: LandingDuskPainter(
          region: (s) => Path()..addRect(Offset.zero & s),
          seamA: (s) => lightsDown ? Offset(s.width - 18, -10) : Offset(-10, s.height - lightsAt),
          seamB: (s) => lightsDown ? Offset(s.width - 18, s.height + 10) : Offset(s.width + 10, s.height - lightsAt),
          swags: lightsDown ? 5 : 3,
          sag: lightsDown ? const Offset(-18, 0) : const Offset(0, 14),
          stars: lightsDown ? 40 : 22,
        ),
      );

  Widget _wide(BoxConstraints c) {
    final photo = (c.maxWidth * 0.13).clamp(120.0, 190.0);
    final top = MediaQuery.paddingOf(context).top;
    final back = _back();
    final evening = Stack(
      children: [
        Positioned.fill(child: _eveningPainter(lightsDown: true)),
        Positioned(
          left: back != null ? 72 : 48,
          top: top + 36,
          child: const MimiWordmark(color: MimiBrand.skyBlue, fontSize: 32),
        ),
        Center(child: LandingMemoryPair(clock: _clock, photo: photo)),
        Positioned(
          left: 48,
          bottom: 44,
          right: 48,
          child: LandingHeadline(
            first: 'Memories',
            lead: 'for ',
            word: 'later.',
            size: (c.maxWidth * 0.052).clamp(48.0, 84.0),
            color: Colors.white,
            gradient: kLandingLaterGradient,
            italic: true,
          ),
        ),
      ],
    );
    // The landing's plans side: Mimi's wall, dissolving behind the words.
    final day = Stack(
      children: [
        const Positioned.fill(child: ColoredBox(color: kLandingPaper)),
        Positioned.fill(child: LandingWall(clock: _clock, columnWidth: 236, gap: 16)),
        // Clear of the back button (16 + 48), with the same gap the evening
        // side leaves; at 64 the pill's edge sat against the button's.
        Positioned(
          left: back != null ? 72 : 40,
          top: top + 28,
          child: const LandingWordmarkPill(fontSize: 28),
        ),
        Positioned(
          left: 48,
          right: 48,
          bottom: 44,
          child: LandingDissolve(
            fade: 180,
            // Out to the panel's edge, so no strip of wall shows beside the
            // words.
            feather: 60,
            reach: 48,
            child: LandingHeadline(
              first: 'Plans',
              lead: 'for ',
              word: 'now.',
              size: (c.maxWidth * 0.052).clamp(48.0, 84.0),
              color: kLandingInk,
              gradient: kLandingNowGradient,
            ),
          ),
        ),
      ],
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 11,
          child: ClipRect(
            child: Stack(
              children: [
                // Both scenes stay built and cross-fade, so the photos and the
                // wall keep their place while the other one shows.
                AnimatedBuilder(
                  animation: _scenes,
                  builder: (context, _) {
                    final showDay = _scenes.value >= 0.5;
                    return Stack(
                      children: [
                        Positioned.fill(
                          child: AnimatedOpacity(
                            opacity: showDay ? 0 : 1,
                            duration: const Duration(milliseconds: 900),
                            child: evening,
                          ),
                        ),
                        Positioned.fill(
                          child: AnimatedOpacity(
                            opacity: showDay ? 1 : 0,
                            duration: const Duration(milliseconds: 900),
                            child: day,
                          ),
                        ),
                      ],
                    );
                  },
                ),
                if (back != null) Positioned(left: 16, top: top + 28, child: back),
              ],
            ),
          ),
        ),
        Expanded(
          flex: 9,
          child: ColoredBox(
            color: Colors.white,
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 40),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _formWidth),
                  child: AutofillGroup(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _form(true),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _narrow(BoxConstraints c) {
    final pads = MediaQuery.paddingOf(context);
    final artHeight = math.max(190.0, c.maxHeight * 0.3) + pads.top;
    const overlap = 28.0;
    return SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: c.maxHeight),
        child: Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: artHeight + overlap,
              child: Stack(
                children: [
                  Positioned.fill(child: _eveningPainter(lightsAt: overlap + 22)),
                  if (_back() != null) Positioned(left: 8, top: pads.top + 8, child: _back()!),
                  Positioned(
                    left: 20,
                    right: 20,
                    top: pads.top,
                    bottom: overlap + 40,
                    // The art keeps to its band: at the largest text sizes it
                    // scales down rather than spilling into the form.
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const MimiWordmark(color: Colors.white, fontSize: 64, textAlign: TextAlign.center),
                        const SizedBox(height: 10),
                        Text.rich(
                          TextSpan(children: [
                            const TextSpan(text: 'Plans for now. '),
                            WidgetSpan(
                              alignment: PlaceholderAlignment.baseline,
                              baseline: TextBaseline.alphabetic,
                              child: LandingGradientText(
                                'Memories for later.',
                                textScaler: TextScaler.noScaling,
                                colors: kLandingLaterGradient,
                                style: mimiHeaderStyle(const TextStyle(
                                  fontSize: MimiType.lead,
                                  fontWeight: FontWeight.w700,
                                  fontStyle: FontStyle.italic,
                                  color: Colors.white,
                                )),
                              ),
                            ),
                          ]),
                          textAlign: TextAlign.center,
                          style: mimiHeaderStyle(const TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w700, color: Colors.white)),
                        ),
                      ],
                    ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.only(top: artHeight),
              child: Container(
                constraints: BoxConstraints(minHeight: c.maxHeight - artHeight),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                ),
                padding: EdgeInsets.fromLTRB(22, 28, 22, pads.bottom + 20),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: _formWidth),
                    child: AutofillGroup(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: _form(false),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // When pushed as a sign-in step from the landing/guest screens, pop once
    // auth completes so the now-authenticated root (HomeScreen) shows through.
    // On web the magic-link click reloads the app, so this mainly covers native
    // and is a harmless no-op when AuthScreen is the root with nothing to pop.
    if (context.watch<AuthState>().isAuthenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
    }

    return Scaffold(
      backgroundColor: Colors.white,
      body: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 900 && c.maxWidth >= c.maxHeight;
          return wide ? _wide(c) : _narrow(c);
        },
      ),
    );
  }

  /// A pushed step gets a way back, on the evening in both layouts.
  Widget? _back() => Navigator.of(context).canPop()
      ? IconButton(
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).maybePop(),
          style: IconButton.styleFrom(backgroundColor: kLandingInk.withValues(alpha: 0.45)),
          icon: const Icon(Icons.arrow_back, color: Colors.white),
        )
      : null;
}
