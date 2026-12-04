import '../config.dart';
// lib/ui/profile_screen.dart
//
// PROFILE SETTINGS, in the You screen and sheet. Since Sep 27 2026 (owner:
// "the same treatment event settings got") it is a SUMMARY and its pages:
//
//   - the identity card: photo, username, signature, pronouns;
//   - About you: Email · Payments · Dietary & access · Social links ·
//     Privacy (who sees your email, found by email, blocked users) ·
//     Language & region;
//   - Your events: how your events look (brand + saved looks, one page) ·
//     places · public page · Zoom;
//   - Account: password, privacy policy, support, log out, delete.
//
// Each row says what is set and opens its page in place (`_page`), with a
// back to the summary. Friends live in their own FriendsScreen.

import 'agent_connection_screen.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../adaptive_modal.dart';
import '../auth/auth_state.dart';
import '../services/open_external_url.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import '../widgets/mimi_wordmark.dart';
import '../widgets/signature_text.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/event_panel.dart'
    show EventPanelCard, EventPanelRow, EventPanelSwitchRow, PanelOption, eventPanelPillStyle, pickPanelOption;
import '../widgets/public_page_card.dart';
import '../widgets/brand_kit.dart';
import '../widgets/saved_looks.dart';
import '../widgets/saved_places_card.dart';
import '../widgets/zoom_connection_card.dart';
import '../services/funnel_client.dart';
import '../theme/theme_provider.dart';
import '../widgets/house_palette.dart';
import '../services/host_scope.dart' show TeamScope;
import '../widgets/team_settings.dart';
import '../models/user_profile.dart' show TeamSummary;

enum _SaveState { idle, saving, saved }

class ProfileScreen extends StatefulWidget {
  final UserChannelService userChannelSvc;

  // The adaptive settings overlay owns the modal chrome. Embedded mode drops
  // this screen's route-level AppBar and renders only the settings body.
  final bool embedded;

  /// False inside the You screen, whose top row or pane already says
  /// "Profile settings": only the save indicator is drawn above the cards.
  final bool showTitle;

  /// ONE BACK, ONE NAME (walk, Sep 28 2026). Given, a page's name goes to the
  /// screen's own top row (null back on the summary) and the page draws no
  /// back-and-title row of its own: "How your events look" stood under
  /// "← Profile settings" with a second arrow, and the top row's back already
  /// returns to the summary. Null – a column beside another – keeps the
  /// page's own row, the column's top.
  final ValueChanged<String?>? onPageTitle;

  /// TEAMS-PLAN §2: open straight onto this team's page (a push about it).
  final int? openTeamId;

  const ProfileScreen({
    super.key,
    required this.userChannelSvc,
    this.embedded = false,
    this.showTitle = true,
    this.onPageTitle,
    this.openTeamId,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _usernameCtrl = TextEditingController();
  Timer? _availabilityDebounce;
  bool? _usernameAvailable;
  bool _checkingUsername = false;
  String? _usernameError;
  String? _signatureFont;

  bool _savingUsername = false;
  bool _savingAvatar = false;
  bool _deletingAccount = false;
  bool _changingPassword = false;
  bool _sendingVerify = false;
  bool _verifySent = false;
  bool _verifyingCode = false;
  final _verifyCodeCtrl = TextEditingController();

  // Another address on this account: the typed address, the attempt the
  // server opened for it, and the code that proves the inbox.
  final _addEmailCtrl = TextEditingController();
  final _addEmailCodeCtrl = TextEditingController();
  String? _addEmailAttempt;
  bool _addingEmail = false;

  // Identity card starts collapsed (display: avatar + handle + signature with an
  // edit pencil); tapping edit reveals the username + signature controls inline.
  bool _editingIdentity = false;

  // THE SUMMARY AND ITS PAGES (owner, Sep 27 2026: "the same treatment event
  // settings got" – it was one long list). The summary is a card of rows per
  // group, each saying what is set; a row opens its page in place, with a
  // back to the summary. Null is the summary.
  String? _page;

  // TEAMS-PLAN §2: the team open in Profile settings, and the page within it.
  TeamScope? _team;
  String? _teamSub;
  String? _teamName;

  String _teamTitle() => '${_team?.detail?['name'] ?? _teamName ?? 'Team'}';
  // Per-row edit state for the Payments / Social handle rows: a field key is
  // present only while its row is being edited. Collapsed rows show the saved
  // value + an edit pencil (like the username field); editing shows the input.
  final Set<String> _editingHandles = {};

  // A single, screen-wide autosave indicator replaces the old per-section
  // "Save" buttons: text handles save on blur, toggles/dropdowns on change,
  // and the header pill reflects saving/saved for the whole page.
  _SaveState _saveState = _SaveState.idle;
  Timer? _savedResetTimer;

  // PROFILE PRIMITIVES (Phase 3): social LINKS only. Venmo + Cash App used to
  // live here too, but they're payment destinations (Phase 5) — the server
  // reads them from the `payments` map (owner_primitives merges payments OVER
  // socials, and pay_member resolves payments), so a handle typed here was a
  // dead duplicate. They now live once, in the Payments card below. Legacy
  // `socials` venmo/cashapp values are preserved untouched on save (see
  // _saveSocials) so no existing tip link breaks.
  static const _socialFields = <(String, String, String, IconData)>[
    ('instagram', 'Instagram', 'yourhandle', Icons.photo_camera_outlined),
    ('twitter', 'X', 'yourhandle', Icons.alternate_email),
    ('tiktok', 'TikTok', 'yourhandle', Icons.music_note_outlined),
    ('linkedin', 'LinkedIn', 'your-profile', Icons.work_outline),
  ];

  final Map<String, TextEditingController> _socialCtrls = {
    for (final f in _socialFields) f.$1: TextEditingController(),
  };
  final Map<String, FocusNode> _socialFocus = {
    for (final f in _socialFields) f.$1: FocusNode(),
  };

  // CAPABILITY LAYER (Phase 3): pronouns (identity group).
  final _pronounsCtrl = TextEditingController();
  final _pronounsFocus = FocusNode();
  // YOUR NAME (owner, Oct 1 2026): what the welcome sheet asked – "What should
  // people call you?" – and every guest list shows. It had no way back in.
  final _nameCtrl = TextEditingController();
  final _nameFocus = FocusNode();
  // CARE-PLAN §1: the needs note (chips save on tap; the note saves on blur).
  final _needsNoteCtrl = TextEditingController();
  final _needsNoteFocus = FocusNode();
  bool _needsNoteSynced = false;
  /// The note field, opened from its "Add …" line.
  bool _needsNoteOpen = false;

  // CAPABILITY LAYER (Phase 5): payment destinations (payments group). THE home
  // for Venmo + Cash App now. `payments` (client model) already merges legacy
  // socials venmo/cashapp, so these controllers prefill even for users who only
  // ever set them under the old Links & handles section.
  static const _paymentFields = <(String, String, String, IconData)>[
    ('venmo', 'Venmo', 'your-venmo', Icons.payments_outlined),
    ('cashapp', 'Cash App', 'yourcashtag', Icons.attach_money),
    ('paypal', 'PayPal', 'your-paypal-me', Icons.account_balance_wallet_outlined),
  ];
  final Map<String, TextEditingController> _paymentCtrls = {
    for (final f in _paymentFields) f.$1: TextEditingController(),
  };
  final Map<String, FocusNode> _paymentFocus = {
    for (final f in _paymentFields) f.$1: FocusNode(),
  };

  List<Map<String, dynamic>> _blockedUsers = [];
  bool _loadedBlocked = false;

  /// Redraws the Blocked users sheet when its list changes.
  final _blockedTick = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    // TEAMS-PLAN §2: a push about a team opens it here.
    final teamId = widget.openTeamId;
    if (teamId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final t = widget.userChannelSvc.teams.where((t) => t.id == teamId);
        if (t.isEmpty) return;
        setState(() {
          _team = TeamScope(widget.userChannelSvc, teamId);
          _teamName = t.first.name;
          _page = 'team';
        });
        widget.onPageTitle?.call(t.first.name);
      });
    }
    FunnelClient.instance.screen('profile_settings');
    final profile = widget.userChannelSvc.myProfile;
    if (profile?.username != null) {
      _usernameCtrl.text = profile!.username!;
    }
    _signatureFont = kSignatureFonts.contains(profile?.signatureFont)
        ? profile?.signatureFont
        : kSignatureFonts.first;
    final socials = profile?.socials ?? const {};
    _socialCtrls.forEach((field, ctrl) {
      ctrl.text = (socials[field] ?? '').toString();
    });
    _pronounsCtrl.text = profile?.pronouns ?? '';
    // signature_name falls back to the handle on the server, so it is only
    // the person's own name when they set one.
    _nameCtrl.text = (profile?.hasDisplayName ?? false) ? (profile?.signatureName ?? '') : '';
    final payments = profile?.payments ?? const {};
    _paymentCtrls.forEach((field, ctrl) {
      ctrl.text = (payments[field] ?? '').toString();
    });

    // Autosave on blur: leaving a handle field commits the whole group (a no-op
    // when nothing changed — see the dirty guards in each save method).
    _socialFocus.forEach((field, node) {
      node.addListener(() {
        if (!node.hasFocus) {
          _saveSocials();
          _collapseHandle(field);
        }
      });
    });
    _paymentFocus.forEach((field, node) {
      node.addListener(() {
        if (!node.hasFocus) {
          _savePayments();
          _collapseHandle(field);
        }
      });
    });
    _nameFocus.addListener(() {
      if (!_nameFocus.hasFocus) _saveName();
    });
    _pronounsFocus.addListener(() {
      if (!_pronounsFocus.hasFocus) _savePronouns();
    });
    _needsNoteFocus.addListener(() {
      if (!_needsNoteFocus.hasFocus) _saveNeedsNote();
    });
  }

  @override
  void dispose() {
    _blockedTick.dispose();
    _verifyCodeCtrl.dispose();
    _addEmailCtrl.dispose();
    _addEmailCodeCtrl.dispose();
    _team?.dispose();
    _availabilityDebounce?.cancel();
    _savedResetTimer?.cancel();
    _usernameCtrl.dispose();
    for (final c in _socialCtrls.values) {
      c.dispose();
    }
    for (final n in _socialFocus.values) {
      n.dispose();
    }
    _pronounsCtrl.dispose();
    _pronounsFocus.dispose();
    _nameCtrl.dispose();
    _nameFocus.dispose();
    _needsNoteCtrl.dispose();
    _needsNoteFocus.dispose();
    for (final c in _paymentCtrls.values) {
      c.dispose();
    }
    for (final n in _paymentFocus.values) {
      n.dispose();
    }
    super.dispose();
  }

  // ---- AUTOSAVE PLUMBING ----------------------------------------------------

  // Run a profile write and drive the header save indicator (saving → saved →
  // idle). Errors surface as a snackbar and reset the indicator.
  Future<void> _autosave(Future<void> Function() op) async {
    _savedResetTimer?.cancel();
    setState(() => _saveState = _SaveState.saving);
    try {
      await op();
      if (!mounted) return;
      setState(() => _saveState = _SaveState.saved);
      _savedResetTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _saveState = _SaveState.idle);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _saveState = _SaveState.idle);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  bool _handlesDirty(
    Map<String, TextEditingController> ctrls,
    Map<dynamic, dynamic> current,
  ) =>
      ctrls.entries
          .any((e) => e.value.text.trim() != (current[e.key] ?? '').toString());

  // Whether the account's email is confirmed (magic-link verified).
  bool get _emailVerified =>
      widget.userChannelSvc.myProfile?.emailVerified ?? false;

  // Send (or resend) the verification email. Reuses the magic-link machinery:
  // the email carries a confirmation LINK and a 6-DIGIT CODE. The code is the
  // primary path here — typed right into this card, it confirms in place with
  // no navigation, no session churn, and no dependence on where the link
  // opens. The link still works: confirming no longer revokes sessions
  // (login_user_by_magic_link), and the web/native handlers land back signed
  // in as the same account.
  Future<void> _sendVerification() async {
    if (_sendingVerify) return;
    final email = widget.userChannelSvc.myProfile?.email.trim() ?? '';
    if (email.isEmpty) return;

    setState(() => _sendingVerify = true);
    try {
      await context.read<AuthState>().sendMagicLink(email);
      if (!mounted) return;
      setState(() => _verifySent = true);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text('Verification link sent to $email.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _sendingVerify = false);
    }
  }

  // ANOTHER ADDRESS: send the code to the address being added, then take it
  // back. Neither call touches the session – the code proves an inbox, and
  // that is all it does.
  Future<void> _sendAddEmailCode() async {
    final email = _addEmailCtrl.text.trim();
    if (email.isEmpty || _addingEmail) return;
    setState(() => _addingEmail = true);
    try {
      final attempt = await context.read<AuthState>().startAddEmail(email);
      if (!mounted) return;
      setState(() => _addEmailAttempt = attempt);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text('Code sent to $email.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _addingEmail = false);
    }
  }

  Future<void> _submitAddEmailCode() async {
    final attempt = _addEmailAttempt;
    final code = _addEmailCodeCtrl.text.trim();
    if (attempt == null || code.length != 6 || _addingEmail) return;
    setState(() => _addingEmail = true);
    try {
      final added = await context.read<AuthState>().confirmAddEmail(attempt, code);
      if (!mounted) return;
      _addEmailCtrl.clear();
      _addEmailCodeCtrl.clear();
      setState(() => _addEmailAttempt = null);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text('$added is on your account – invitations sent to it open here now.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _addingEmail = false);
    }
  }

  // Confirm with the emailed 6-digit code, in place. Uses the auth attempt
  // created by _sendVerification; on success the account is confirmed
  // server-side and we just refetch the profile — the live session was never
  // touched, so the socket and channels don't blink.
  Future<void> _submitVerifyCode() async {
    final code = _verifyCodeCtrl.text.trim();
    if (code.length != 6) return;
    if (_verifyingCode) return;
    setState(() => _verifyingCode = true);

    try {
      await context.read<AuthState>().confirmEmailWithCode(code);
      await widget.userChannelSvc.getMyProfile();
      if (!mounted) return;
      _verifyCodeCtrl.clear();
      setState(() => _verifySent = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Email verified – you\'re all set!')),
      );
    } catch (e) {
      if (!mounted) return;
      final raw = e.toString();
      final msg = raw.startsWith('Exception: ')
          ? raw.substring('Exception: '.length)
          : raw;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted) setState(() => _verifyingCode = false);
    }
  }



  // Save the social links in one write: blanks CLEAR a handle (the server drops
  // empty values). We START from the profile's existing socials map and overlay
  // only the fields we render, so legacy venmo/cashapp values that no longer
  // have an input here are preserved (never silently dropped).
  Future<void> _saveSocials() async {
    final current = widget.userChannelSvc.myProfile?.socials ?? const {};
    if (!_handlesDirty(_socialCtrls, current)) return;
    final base = <String, String>{
      for (final e in current.entries) e.key.toString(): e.value.toString(),
    };
    for (final e in _socialCtrls.entries) {
      base[e.key] = e.value.text.trim();
    }
    await _autosave(
      () => widget.userChannelSvc.updateProfile({'socials': base}),
    );
  }

  void _onUsernameChanged(String value) {
    _availabilityDebounce?.cancel();
    setState(() {
      _usernameAvailable = null;
      _usernameError = null;
      _checkingUsername = value.trim().isNotEmpty;
    });

    final trimmed = value.trim();

    // Client-side validation feedback before hitting the network.
    if (trimmed.isEmpty) {
      setState(() => _checkingUsername = false);
      return;
    }
    if (trimmed.length < 3) {
      setState(() {
        _checkingUsername = false;
        _usernameError = 'Must be at least 3 characters.';
      });
      return;
    }
    if (!RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(trimmed)) {
      setState(() {
        _checkingUsername = false;
        _usernameError = 'Only letters, numbers, and underscores allowed.';
      });
      return;
    }

    _availabilityDebounce = Timer(const Duration(milliseconds: 400), () async {
      final available = await widget.userChannelSvc.checkUsernameAvailable(
        trimmed,
      );
      if (!mounted) return;
      setState(() {
        _usernameAvailable = available;
        _checkingUsername = false;
        // Only show "taken" when the user typed a valid-format username
        // that returned unavailable. This is the missing message you
        // flagged — previously we showed the red icon with no text.
        _usernameError = available
            ? null
            : (trimmed == widget.userChannelSvc.myProfile?.username
                  ? null
                  : 'This username is already taken.');
      });
    });
  }

  Future<void> _saveUsername() async {
    final value = _usernameCtrl.text.trim();
    setState(() => _savingUsername = true);
    try {
      await widget.userChannelSvc.setUsername(value);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBarCapped(const SnackBar(content: Text('Username updated')));
    } catch (e) {
      if (!mounted) return;
      // Surface server-side validation errors inline.
      setState(() {
        _usernameError = e.toString().replaceAll('Exception: ', '');
        _usernameAvailable = false;
      });
    } finally {
      if (mounted) setState(() => _savingUsername = false);
    }
  }

  // Open the signature font picker in a dialog (so the font samples aren't shown
  // until the user wants to change them). The dialog shows a live preview of the
  // signature in the highlighted font; tapping a font updates the preview, and
  // "Use this font" applies it.
  Future<void> _pickFont() async {
    final profile = widget.userChannelSvc.myProfile;
    final previewName = identityName(
      username: profile?.username,
      email: profile?.email,
      fallback: profile?.displayName ?? 'Signature',
    );
    String selected = _signatureFont ?? kSignatureFonts.first;

    final result = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final scheme = Theme.of(dialogCtx).colorScheme;
          return AlertDialog(
            title: const Text('Choose a signature font'),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Live preview of your signature in the highlighted font.
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 16,
                    ),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: scheme.surfaceContainerHighest,
                    ),
                    child: Column(
                      children: [
                        SignatureText(
                          name: previewName,
                          font: selected,
                          style: const TextStyle(fontSize: 30),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          selected,
                          style: TextStyle(fontSize: MimiType.micro, color: scheme.outline),
                        ),
                      ],
                    ),
                  ),
                  SignatureFontPicker(
                    fonts: kSignatureFonts,
                    selectedFont: selected,
                    onSelected: (font) => setDialogState(() => selected = font),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogCtx).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogCtx).pop(selected),
                child: const Text('Use this font'),
              ),
            ],
          );
        },
      ),
    );

    if (result != null && result != _signatureFont) {
      setState(() => _signatureFont = result);
      // Autosave the pick (the section no longer has its own Save button).
      _saveSignature();
    }
  }

  // Pick a photo, upload it via the existing presign flow, and save its hosted
  // URL as the account avatar (profile_icon_url). Feeds the ProfileHeader.
  Future<void> _pickAndUploadAvatar() async {
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        imageQuality: 85,
      );
      if (file == null) return;
      setState(() => _savingAvatar = true);

      final name = file.name.isNotEmpty ? file.name : 'avatar.jpg';
      final contentType = _imageContentType(name);
      // Prepared BEFORE the presign: the link is signed for exactly these bytes.
      final bytes = await UserChannelService.prepareUploadBytes(await file.readAsBytes(), contentType);

      final urls = await widget.userChannelSvc
          .requestPromptUploadUrl(name, contentType, 'image', size: bytes.length);
      await UserChannelService.uploadBytesToUrl(
        urls['upload_url']!,
        bytes,
        contentType,
      );
      await widget.userChannelSvc
          .updateProfile({'profile_icon_url': urls['file_url']});

      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBarCapped(const SnackBar(content: Text('Photo updated')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBarCapped(SnackBar(content: Text(e.toString())));
    } finally {
      if (mounted) setState(() => _savingAvatar = false);
    }
  }

  String _imageContentType(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.png')) return 'image/png';
    if (n.endsWith('.webp')) return 'image/webp';
    if (n.endsWith('.gif')) return 'image/gif';
    return 'image/jpeg';
  }

  String _avatarInitials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }

  Future<void> _saveSignature() async {
    await _autosave(
      () => widget.userChannelSvc.updateProfile({
        // THE FONT ONLY (walk, Oct 1 2026). This used to send a blank
        // signature_name as well, from when the name was always the
        // username – but the welcome sheet asks "What should people call
        // you?" and keeps the answer there, so picking a font silently
        // erased the name every guest list showed.
        'signature_font': _signatureFont ?? kSignatureFonts.first,
      }),
    );
  }

  Future<void> _saveContactVisibility(String value) async {
    await _autosave(
      () => widget.userChannelSvc.updateProfile({'contact_visibility': value}),
    );
  }

  // The switch reads the POSITIVE ("let people find me"); the column stores the
  // negative, so this inverts. Worth the inversion: "Hide my email from other
  // users" sat next to "Who can see my email" and the two read as the same
  // question answered twice.
  // DARK MODE (HOUSE-PALETTE-PLAN): the account's, so it is saved on the
  // profile and follows the person to every device. The look changes at once
  // and goes back if the save fails.
  bool? _darkShown;

  Future<void> _setDarkMode(bool on) async {
    final theme = context.read<ThemeProvider>();
    final was = theme.darkMode;
    setState(() => _darkShown = on);
    theme.setDarkMode(on);
    FunnelClient.instance.track('dark_mode_set', props: {'on': on, 'door': 'profile'});
    await _autosave(() async {
      try {
        await widget.userChannelSvc.updateProfile({'dark_mode': on});
      } catch (_) {
        theme.setDarkMode(was);
        rethrow;
      }
    });
    if (mounted) setState(() => _darkShown = null);
  }

  Future<void> _toggleFindableByEmail(bool findable) async {
    await _autosave(
      () => widget.userChannelSvc
          .updateProfile({'hide_email_from_others': !findable}),
    );
  }

  // Supported content languages (mirrors Autogenesis.Language on the server).
  // {code, label} — code is the ISO 639-1 stored value; label is what's shown.
  static const List<Map<String, String>> _languageOptions = [
    {'code': 'en', 'label': 'English'},
    {'code': 'es', 'label': 'Español (Spanish)'},
    {'code': 'fr', 'label': 'Français (French)'},
    {'code': 'de', 'label': 'Deutsch (German)'},
    {'code': 'pt', 'label': 'Português (Portuguese)'},
    {'code': 'it', 'label': 'Italiano (Italian)'},
    {'code': 'nl', 'label': 'Nederlands (Dutch)'},
    {'code': 'ja', 'label': '日本語 (Japanese)'},
    {'code': 'ko', 'label': '한국어 (Korean)'},
    {'code': 'zh', 'label': '中文 (Chinese)'},
    {'code': 'hi', 'label': 'हिन्दी (Hindi)'},
    {'code': 'ar', 'label': 'العربية (Arabic)'},
    {'code': 'ru', 'label': 'Русский (Russian)'},
    {'code': 'tr', 'label': 'Türkçe (Turkish)'},
    {'code': 'pl', 'label': 'Polski (Polish)'},
    {'code': 'vi', 'label': 'Tiếng Việt (Vietnamese)'},
  ];

  Future<void> _saveContentLanguage(String code) async {
    await _autosave(() async {
      await widget.userChannelSvc.updateProfile({'content_language': code});
    });
  }

  // CAPABILITY LAYER (Phase 2): locale (formatting) + timezone (published clock).
  // "" clears the field back to the auto/session-derived default server-side.
  //
  // A curated shortlist — the derivation covers every country, this is just the
  // common set worth an explicit override. "Auto" is the empty value.
  static const List<Map<String, String>> _localeOptions = [
    {'code': '', 'label': 'Auto (detect)'},
    {'code': 'en-US', 'label': 'English (US)'},
    {'code': 'en-GB', 'label': 'English (UK)'},
    {'code': 'en-CA', 'label': 'English (Canada)'},
    {'code': 'en-AU', 'label': 'English (Australia)'},
    {'code': 'es-ES', 'label': 'Español (España)'},
    {'code': 'es-MX', 'label': 'Español (México)'},
    {'code': 'fr-FR', 'label': 'Français (France)'},
    {'code': 'de-DE', 'label': 'Deutsch (Deutschland)'},
    {'code': 'pt-BR', 'label': 'Português (Brasil)'},
    {'code': 'it-IT', 'label': 'Italiano (Italia)'},
    {'code': 'nl-NL', 'label': 'Nederlands'},
    {'code': 'ja-JP', 'label': '日本語 (Japan)'},
    {'code': 'zh-CN', 'label': '中文 (China)'},
    {'code': 'in-IN', 'label': 'India (English)'},
  ];

  // WHO MAY SEE MY EMAIL. Mimi reaches you whatever this says – it is about
  // who is HANDED the address, never about whether the event can tell you it
  // moved.
  static const List<Map<String, String>> _contactVisibilityOptions = [
    {'code': 'everyone', 'label': 'Anyone on an event with me'},
    {'code': 'friends', 'label': 'Only my friends'},
    {'code': 'nobody', 'label': 'No one'},
  ];

  static String _contactVisibilityNote(String v) {
    switch (v) {
      case 'everyone':
        return 'Anyone on the same event can see it, and you can be found by it.';
      case 'nobody':
        return "No one is given your address. Mimi still emails you about your events.";
      default:
        return "Only people you're friends with. Mimi still emails you about your events.";
    }
  }

  static const List<Map<String, String>> _timezoneOptions = [
    {'code': '', 'label': 'Auto (detect)'},
    {'code': 'America/New_York', 'label': 'New York (Eastern)'},
    {'code': 'America/Chicago', 'label': 'Chicago (Central)'},
    {'code': 'America/Denver', 'label': 'Denver (Mountain)'},
    {'code': 'America/Los_Angeles', 'label': 'Los Angeles (Pacific)'},
    {'code': 'America/Sao_Paulo', 'label': 'São Paulo'},
    {'code': 'Europe/London', 'label': 'London'},
    {'code': 'Europe/Paris', 'label': 'Paris / Madrid / Berlin'},
    {'code': 'Europe/Athens', 'label': 'Athens / Helsinki'},
    {'code': 'Africa/Cairo', 'label': 'Cairo'},
    {'code': 'Asia/Dubai', 'label': 'Dubai'},
    {'code': 'Asia/Kolkata', 'label': 'India (Kolkata)'},
    {'code': 'Asia/Singapore', 'label': 'Singapore'},
    {'code': 'Asia/Tokyo', 'label': 'Tokyo / Seoul'},
    {'code': 'Australia/Sydney', 'label': 'Sydney'},
  ];

  Future<void> _saveLocale(String code) async {
    await _autosave(
      () => widget.userChannelSvc.updateProfile({'locale': code}),
    );
  }

  Future<void> _saveTimezone(String tz) async {
    await _autosave(
      () => widget.userChannelSvc.updateProfile({'timezone': tz}),
    );
  }

  // CAPABILITY LAYER (Phase 5): save payment destinations. Blank fields clear.
  Future<void> _savePayments() async {
    final current = widget.userChannelSvc.myProfile?.payments ?? const {};
    if (!_handlesDirty(_paymentCtrls, current)) return;
    final payments = <String, String>{
      for (final f in _paymentFields) f.$1: _paymentCtrls[f.$1]!.text.trim(),
    };
    await _autosave(
      () => widget.userChannelSvc.updateProfile({'payments': payments}),
    );
  }

  // ---- Handle-row edit toggling (Payments / Social links) ----
  // Reveal a row's input and focus it. Saving + collapsing happen on blur (the
  // focus listeners) or when the row's Done/Enter unfocuses it.
  void _beginEditHandle(String field, FocusNode focus) {
    setState(() => _editingHandles.add(field));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) focus.requestFocus();
    });
  }

  void _collapseHandle(String field) {
    if (_editingHandles.remove(field) && mounted) setState(() {});
  }

  // Done / Enter: drop focus, which triggers the group save + collapse.
  void _finishEditHandle() => FocusScope.of(context).unfocus();

  // Your name, saved on leaving the field. Blank clears it, and people see
  // the @handle instead.
  Future<void> _saveName() async {
    final profile = widget.userChannelSvc.myProfile;
    final current = (profile?.hasDisplayName ?? false) ? (profile?.signatureName ?? '') : '';
    final name = _nameCtrl.text.trim();
    if (name == current.trim()) return;
    await _autosave(() => widget.userChannelSvc.updateProfile({'signature_name': name}));
  }

  // CAPABILITY LAYER (Phase 3): save pronouns (identity group). Blank clears.
  // The whole identity map is sent (pronouns is its only field in v1).
  Future<void> _savePronouns() async {
    final current = widget.userChannelSvc.myProfile?.pronouns ?? '';
    if (_pronounsCtrl.text.trim() == current.trim()) return;
    await _autosave(
      () => widget.userChannelSvc.updateProfile({
        'identity': {'pronouns': _pronounsCtrl.text.trim()},
      }),
    );
  }

  // CARE-PLAN §1: the needs note saves on blur; chips save on tap (see
  // needsCard). The whole map is sent, like identity/payments.
  Future<void> _saveNeedsNote() async {
    final needs = widget.userChannelSvc.myProfile?.needs ?? const {};
    final current = '${needs['note'] ?? ''}';
    if (_needsNoteCtrl.text.trim() == current.trim()) return;
    await _autosave(() => widget.userChannelSvc.updateProfile({
          'needs': {
            'dietary': (needs['dietary'] as List?) ?? const [],
            'access': (needs['access'] as List?) ?? const [],
            'note': _needsNoteCtrl.text.trim(),
          },
        }));
  }

  Future<void> _loadBlocked() async {
    final list = await widget.userChannelSvc.listBlockedUsers();
    if (!mounted) return;
    setState(() {
      _blockedUsers = list;
      _loadedBlocked = true;
    });
    _blockedTick.value++;
  }

  /// BLOCKED USERS as their own sheet (UX-AUDIT-13 X8): a row like its
  /// neighbours opens it – it was the platform's only accordion.
  Future<void> _openBlocked() async {
    if (!_loadedBlocked) unawaited(_loadBlocked());
    await showAdaptiveSheet<void>(
      context: context,
      backgroundColor: context.house.ground,
      builder: (ctx) => MimiPanelTheme(
        child: ValueListenableBuilder<int>(
          valueListenable: _blockedTick,
          builder: (ctx, _, _) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Blocked users', style: roleStyle(TextRole.panelTitle, house: context.house)),
                  const SizedBox(height: 12),
                  if (!_loadedBlocked)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                    )
                  else if (_blockedUsers.isEmpty)
                    Text('No blocked users.', style: roleStyle(TextRole.body, color: context.house.muted, house: context.house))
                  else
                    MimiCard(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final u in _blockedUsers)
                            _BlockedRow(userData: u, onUnblock: () => _unblock(u['id'] as int)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _unblock(int userId) async {
    try {
      await widget.userChannelSvc.unblockUser(userId);
      setState(() {
        _blockedUsers.removeWhere((u) => u['id'] == userId);
      });
      _blockedTick.value++;
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBarCapped(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _openPage(String url) async {
    final opened = await openExternalUrl(url);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        const SnackBar(content: Text('Could not open this page.')),
      );
    }
  }

  Future<void> _changePassword() async {
    final currentController = TextEditingController();
    final newController = TextEditingController();
    final confirmController = TextEditingController();
    String? errorText;

    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          // Client-side gate; the server re-validates length and the current
          // password. Current password is optional here because magic-link-only
          // accounts set one for the first time with no existing password.
          final canSubmit = newController.text.length >= 8 &&
              newController.text == confirmController.text;

          return AlertDialog(
            title: const Text('Change password'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Leave "Current password" blank if you sign in with a magic link and are setting a password for the first time.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: currentController,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'Current password (if you have one)',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: newController,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'New password (min 8 characters)',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: confirmController,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      labelText: 'Confirm new password',
                      errorText: confirmController.text.isNotEmpty &&
                              newController.text != confirmController.text
                          ? 'Passwords do not match'
                          : null,
                    ),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      errorText!,
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: canSubmit
                    ? () => Navigator.of(dialogContext).pop(true)
                    : null,
                child: const Text('Save password'),
              ),
            ],
          );
        },
      ),
    );

    if (submitted != true || !mounted) {
      currentController.dispose();
      newController.dispose();
      confirmController.dispose();
      return;
    }

    setState(() => _changingPassword = true);
    final messenger = ScaffoldMessenger.of(context);

    try {
      await widget.userChannelSvc.changePassword(
        newPassword: newController.text,
        currentPassword: currentController.text,
      );
      if (mounted) {
        messenger.showSnackBarCapped(
          const SnackBar(content: Text('Password updated.')),
        );
      }
    } catch (e) {
      if (mounted) {
        messenger.showSnackBarCapped(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      currentController.dispose();
      newController.dispose();
      confirmController.dispose();
      if (mounted) setState(() => _changingPassword = false);
    }
  }

  Future<void> _deleteAccount() async {
    // THE TOLL FIRST (Sep 2026): the server's own plan for this deletion –
    // which events pass to whom, which stay as memories, what leaves other
    // people's events – so the warning says what will actually happen to
    // everyone else. A failed read falls back to the general warning.
    setState(() => _deletingAccount = true);
    final preview = await widget.userChannelSvc.deleteAccountPreview();
    if (!mounted) return;
    setState(() => _deletingAccount = false);
    final toll = _deletionToll(preview);

    final confirmationController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Delete account permanently?'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'This deletes your account, your messages, your community and everything you uploaded. It cannot be undone.',
                ),
                for (final section in toll) ...[
                  const SizedBox(height: 14),
                  if (section.heading != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        section.heading!,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: context.house.text,
                        ),
                      ),
                    ),
                  for (final line in section.lines)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(line, style: TextStyle(color: context.house.body)),
                    ),
                ],
                const SizedBox(height: 16),
                const Text('Type DELETE to confirm.'),
                const SizedBox(height: 8),
                TextField(
                  controller: confirmationController,
                  autofocus: true,
                  autocorrect: false,
                  textCapitalization: TextCapitalization.characters,
                  onChanged: (_) => setDialogState(() {}),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: 'DELETE',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: confirmationController.text == 'DELETE'
                  ? () => Navigator.of(dialogContext).pop(true)
                  : null,
              style: mimiDangerStyle(),
              icon: const Icon(Icons.delete_forever),
              label: const Text('Delete account'),
            ),
          ],
        ),
      ),
    );
    confirmationController.dispose();

    if (confirmed != true || !mounted) return;

    setState(() => _deletingAccount = true);
    final auth = context.read<AuthState>();
    final navigator = Navigator.of(context);

    try {
      await widget.userChannelSvc.deleteAccount();
      await auth.logout();
      if (mounted) navigator.popUntil((route) => route.isFirst);
    } catch (e) {
      // The server tears down this socket immediately after deleting the
      // account (UserChannel broadcasts "disconnect"), so the ack can race the
      // teardown, or a subsequent handler reports "account_deleted". Either way
      // the account IS gone — log out rather than stranding the user on a dead
      // session. Only a real failure (still-existing account) shows an error.
      if (_isAccountGone(e)) {
        await auth.logout();
        if (mounted) navigator.popUntil((route) => route.isFirst);
        return;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _deletingAccount = false);
    }
  }

  /// The toll as sections of plain lines, from `delete_account_preview`.
  /// Empty when there is nothing beyond the general warning to say (or the
  /// preview could not be read).
  List<_TollSection> _deletionToll(Map<String, dynamic>? p) {
    if (p == null) return const [];
    int n(String k) => (p[k] as num?)?.toInt() ?? 0;
    String things(int count, String one, String many) =>
        count == 1 ? '1 $one' : '$count $many';
    final sections = <_TollSection>[];

    final events = (p['events'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    if (n('hosting') > 0) {
      const shown = 5;
      final lines = <String>[];
      for (final e in events.take(shown)) {
        final title = (e['title'] as String?)?.trim();
        final name = (title == null || title.isEmpty) ? 'Untitled event' : title;
        final to = (e['to'] as String?)?.trim();
        switch (e['outcome']) {
          case 'to_cohost':
            lines.add('$name – passes to your co-host${to == null || to.isEmpty ? '' : ' $to'}');
          case 'to_member':
            lines.add('$name – passes to ${to == null || to.isEmpty ? 'the first person who joined' : '$to, who joined first'}');
          case 'memory':
            lines.add('$name – nobody can take it over, so it stays as a memory for the people who were there');
          case 'called_off':
            lines.add('$name – nobody can take it over, so it is called off for the people on it');
          default:
            lines.add('$name – deleted, nobody else was on it');
        }
      }
      final more = n('hosting') - lines.length;
      if (more > 0) lines.add('and ${things(more, 'more event', 'more events')}');
      sections.add(_TollSection(
        heading: n('hosting') == 1 ? 'The event you host' : 'The ${n('hosting')} events you host',
        lines: lines,
      ));
    }

    final elsewhere = <String>[];
    if (n('media_elsewhere') > 0) {
      elsewhere.add(
        '${things(n('media_elsewhere'), 'photo or video', 'photos and videos')} you added to other people\'s events ${n('media_elsewhere') == 1 ? 'is' : 'are'} removed.',
      );
    }
    if (n('other_additions_elsewhere') > 0) {
      elsewhere.add(
        '${things(n('other_additions_elsewhere'), 'other thing', 'other things')} you added there – guestbook lines, answers to their forms – ${n('other_additions_elsewhere') == 1 ? 'is' : 'are'} removed.',
      );
    }
    if (n('answers_elsewhere') > 0) {
      elsewhere.add(
        'Your answers to ${things(n('answers_elsewhere'), 'event', 'events')} are removed, so you no longer count as going.',
      );
    }
    if (n('media_in_own_events') > 0) {
      elsewhere.add(
        '${things(n('media_in_own_events'), 'photo or video', 'photos and videos')} you added to the events you pass on ${n('media_in_own_events') == 1 ? 'is' : 'are'} removed.',
      );
    }
    if (elsewhere.isNotEmpty) {
      sections.add(_TollSection(heading: 'What you added', lines: elsewhere));
    }
    return sections;
  }

  /// A delete-time error that means the account is already gone (session torn
  /// down / channel closed / server reported "account_deleted"), as opposed to
  /// a genuine failure where the account still exists and deletion should retry.
  bool _isAccountGone(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('account_deleted') ||
        s.contains('not connected') ||
        s.contains('channel') && s.contains('closed');
  }

  @override
  Widget build(BuildContext context) {
    final body = ListenableBuilder(
      listenable: widget.userChannelSvc,
      builder: (context, _) {
        final profile = widget.userChannelSvc.myProfile;

        if (profile == null) {
          return const Center(child: CircularProgressIndicator());
        }

        // The name others see – the one asked on the welcome sheet ("What
        // should people call you?") and shown on every guest list – in the
        // chosen signature font, with the @handle under it. It used to skip
        // the name, so a new account read "host5533 / @host5533" here while
        // its events said "Sam Rivera" (walk, Oct 1 2026).
        final shownName = identityName(
          signatureName: profile.signatureName,
          username: profile.username,
          email: profile.email,
          fallback: profile.displayName,
        );

        final scheme = Theme.of(context).colorScheme;

        // The card paints its own surface, and ListTiles inside it paint
        // their ink on the nearest Material – which used to be ABOVE this
        // Container, so Flutter's debug assertion ("ListTile background
        // color or ink splashes may be invisible") fired on every list card.
        // A transparent Material inside the decoration gives the tiles a
        // surface to splash on without changing the look.
        // The house card (widgets/mimi_ui.dart): 18 radius, one hairline.
        Widget card(Widget child, {EdgeInsets? padding}) => MimiCard(
              padding: padding ?? const EdgeInsets.all(18),
              child: child,
            );

        // On its own page a card's name is the page's title, so the card says
        // only its line (and its trailing mark) – one name, not two.
        Widget cardHeader(String title, {String? subtitle, Widget? trailing}) {
          final line = subtitle == null
              ? null
              : Text(subtitle, style: TextStyle(fontSize: MimiType.caption, color: scheme.onSurfaceVariant));
          if (_page != null) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: line ?? const SizedBox.shrink()),
                if (trailing != null) ...[const SizedBox(width: 8), trailing],
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                // The house section heading: brand face, heavy, 17.
                Expanded(child: MimiHeading(title)),
                if (trailing != null) trailing,
              ]),
              if (line != null) ...[const SizedBox(height: 4), line],
            ],
          );
        }

        List<Widget> spaced(List<Widget> items, {double gap = 8}) {
          final out = <Widget>[];
          for (var i = 0; i < items.length; i++) {
            if (i > 0) out.add(SizedBox(height: gap));
            out.add(items[i]);
          }
          return out;
        }

        // A single handle row (Venmo, Instagram, …). Collapsed it shows the
        // saved value (or a muted "Add") as static text with an edit pencil —
        // the same shape as the username field, so it never looks like an
        // always-open input. Tapping edit reveals the field; blur / Done saves
        // and collapses it back.
        Widget handleRow({
          required String field,
          required IconData icon,
          required String label,
          required TextEditingController controller,
          required FocusNode focus,
          String? prefix,
          String? hint,
        }) {
          final editing = _editingHandles.contains(field);
          final value = controller.text.trim();
          final hasValue = value.isNotEmpty;
          // NOT A BOX INSIDE THE CARD (DESIGN-SYSTEM.md). A settled value is a
          // plain row with the house icon dot; only the row being EDITED
          // draws an outline, in the blue ink, because that one is a field.
          return AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: editing ? context.house.ink : Colors.transparent,
                width: 1.4,
              ),
            ),
            child: Row(children: [
              MimiIconDot(icon, size: 32),
              const SizedBox(width: 12),
              SizedBox(
                width: 78,
                child: Text(label,
                    style: TextStyle(
                        fontSize: MimiType.rowLine, color: scheme.onSurfaceVariant)),
              ),
              if (prefix != null && editing)
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: Text(prefix,
                      style: TextStyle(
                          fontSize: MimiType.body, color: scheme.onSurfaceVariant)),
                ),
              Expanded(
                child: editing
                    ? TextField(
                        controller: controller,
                        focusNode: focus,
                        autofocus: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        style: const TextStyle(fontSize: MimiType.body),
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _finishEditHandle(),
                        decoration: InputDecoration(
                          isCollapsed: true,
                          border: InputBorder.none,
                          hintText: hint,
                        ),
                      )
                    : GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _beginEditHandle(field, focus),
                        child: Text(
                          // EMPTY IS AN "ADD" LINE IN INK, and nothing else
                          // (UX-AUDIT-13 X4): it showed "Add" AND a pencil
                          // for one field.
                          hasValue ? '${prefix ?? ''}$value' : 'Add',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: MimiType.body,
                            color: hasValue ? scheme.onSurface : context.house.ink,
                            fontWeight: hasValue ? FontWeight.w400 : FontWeight.w700,
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 4),
              if (editing || hasValue)
              IconButton(
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                tooltip: editing ? 'Done' : 'Edit',
                icon: Icon(
                  editing ? Icons.check_rounded : Icons.edit_outlined,
                  size: 18,
                  color: editing ? context.house.ink : scheme.onSurfaceVariant,
                ),
                onPressed: editing
                    ? _finishEditHandle
                    : () => _beginEditHandle(field, focus),
              ),
            ]),
          );
        }

        Widget avatar() {
          final hasIcon = profile.profileIconUrl != null &&
              profile.profileIconUrl!.isNotEmpty;
          return GestureDetector(
            onTap: _savingAvatar ? null : _pickAndUploadAvatar,
            child: Stack(children: [
              CircleAvatar(
                radius: 30,
                backgroundColor: scheme.surfaceContainerHighest,
                backgroundImage:
                    hasIcon ? NetworkImage(profile.profileIconUrl!) : null,
                child: hasIcon
                    ? null
                    : Text(_avatarInitials(shownName),
                        style: const TextStyle(
                            fontSize: MimiType.heading, fontWeight: FontWeight.w600)),
              ),
              Positioned(
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                    border: Border.all(color: scheme.surface, width: 2),
                  ),
                  child: _savingAvatar
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.camera_alt,
                          size: 12, color: Colors.white),
                ),
              ),
            ]),
          );
        }

        Widget usernameField() => TextField(
              controller: _usernameCtrl,
              onChanged: _onUsernameChanged,
              style: const TextStyle(fontSize: MimiType.body),
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                hintText: 'alice42',
                prefixText: '@',
                errorText: _usernameError,
                helperText: _usernameAvailable == true && _usernameError == null
                    ? 'Available'
                    : null,
                helperStyle: const TextStyle(color: Colors.green),
                suffixIcon: _checkingUsername
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                            width: 16,
                            height: 16,
                            child:
                                CircularProgressIndicator(strokeWidth: 2)))
                    : _usernameAvailable == true
                        ? const Icon(Icons.check_circle, color: Colors.green)
                        : _usernameAvailable == false
                            ? const Icon(Icons.error, color: kHouseDangerFill)
                            : null,
              ),
            );

        Widget usernameSaveButton() => Padding(
              padding: const EdgeInsets.only(top: 2),
              child: FilledButton(
                style: eventPanelPillStyle(null, house: context.house),
                onPressed: (_savingUsername ||
                        _usernameAvailable != true ||
                        _usernameCtrl.text.trim() == profile.username)
                    ? null
                    : _saveUsername,
                child: _savingUsername
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: context.house.ink))
                    : const Text('Save'),
              ),
            );

        Widget signaturePreview() => InkWell(
              onTap: _pickFont,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Row(children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_signatureFont ?? kSignatureFonts.first,
                            style:
                                TextStyle(fontSize: MimiType.micro, color: scheme.outline)),
                        const SizedBox(height: 2),
                        SignatureText(
                            name: shownName,
                            font: _signatureFont,
                            style: const TextStyle(fontSize: MimiType.title)),
                      ],
                    ),
                  ),
                  Icon(Icons.arrow_drop_down, color: scheme.outline),
                ]),
              ),
            );

        // Collapsed: avatar + @handle + signature preview on one row, with an
        // edit pencil. Tapping the avatar still changes the photo.
        Widget identityDisplay() => card(Row(
              children: [
                avatar(),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    // NAME FIRST, THEN @HANDLE (walk, Sep 28 2026) – the order
                    // the You sheet and every person card use; this card had
                    // them the other way up.
                    children: [
                      SignatureText(
                        name: shownName,
                        font: _signatureFont,
                        style: const TextStyle(fontSize: MimiType.panelTitle),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          profile.username != null && profile.username!.isNotEmpty
                              ? '@${profile.username}'
                              : 'Add a username',
                          // Pronouns are who you are, so they sit with the name.
                          if (_pronounsCtrl.text.trim().isNotEmpty) _pronounsCtrl.text.trim(),
                        ].join(' · '),
                        style: TextStyle(fontSize: MimiType.rowLine, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Edit',
                  icon: Icon(Icons.edit_outlined,
                      size: 20, color: scheme.onSurfaceVariant),
                  onPressed: () => setState(() => _editingIdentity = true),
                ),
              ],
            ));

        // Expanded: the username field (with availability + Save) and the
        // signature font picker, plus a Done control to collapse back.
        Widget identityEdit() => card(Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    avatar(),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Your name',
                              style: TextStyle(
                                  fontSize: MimiType.caption,
                                  color: scheme.onSurfaceVariant)),
                          const SizedBox(height: 6),
                          TextField(
                            key: const ValueKey('profile-name'),
                            controller: _nameCtrl,
                            focusNode: _nameFocus,
                            textCapitalization: TextCapitalization.words,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _saveName(),
                            // The server's limit (User changeset).
                            maxLength: 40,
                            style: const TextStyle(fontSize: MimiType.body),
                            decoration: const InputDecoration(
                              counterText: '',
                              isDense: true,
                              border: OutlineInputBorder(),
                              hintText: 'What people call you',
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text('Username',
                              style: TextStyle(
                                  fontSize: MimiType.caption,
                                  color: scheme.onSurfaceVariant)),
                          const SizedBox(height: 6),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: usernameField()),
                              const SizedBox(width: 8),
                              usernameSaveButton(),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Text('Signature',
                        style: TextStyle(
                            fontSize: MimiType.caption, color: scheme.onSurfaceVariant)),
                    const Spacer(),
                    TextButton(
                      onPressed: () =>
                          setState(() => _editingIdentity = false),
                      child: const Text('Done'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                signaturePreview(),
                // PRONOUNS, with the name and the signature (they were a row
                // in Preferences, between the language and the timezone).
                const SizedBox(height: 16),
                Text('Pronouns', style: TextStyle(fontSize: MimiType.caption, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('profile-pronouns'),
                  controller: _pronounsCtrl,
                  focusNode: _pronounsFocus,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _savePronouns(),
                  maxLength: 40,
                  style: const TextStyle(fontSize: MimiType.body),
                  decoration: const InputDecoration(
                    counterText: '',
                    isDense: true,
                    border: OutlineInputBorder(),
                    hintText: 'she/her, they/them',
                  ),
                ),
              ],
            ));

        Widget identityCard() =>
            _editingIdentity ? identityEdit() : identityDisplay();

        Widget paymentsCard() => card(Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                cardHeader('Payments',
                    subtitle:
                        'Where people pay you inside events. Events open your payment app for the sender – your handle is never shown.',
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.lock_outline,
                          size: 13, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Text('private',
                          style: TextStyle(
                              fontSize: MimiType.micro, color: scheme.onSurfaceVariant)),
                    ])),
                const SizedBox(height: 12),
                ...spaced([
                  for (final f in _paymentFields)
                    handleRow(
                      field: f.$1,
                      icon: f.$4,
                      label: f.$2,
                      controller: _paymentCtrls[f.$1]!,
                      focus: _paymentFocus[f.$1]!,
                      prefix: f.$1 == 'cashapp' ? r'$' : null,
                      hint: f.$3,
                    ),
                ]),
              ],
            ));

        // CARE-PLAN §1: dietary + access needs — the slow-changing fact an
        // event takes care of. Saved on every tap; hosts of events you
        // answer see it, nobody else.
        Widget needsCard() {
          final profile = widget.userChannelSvc.myProfile;
          final needs = profile?.needs ?? const {};
          final vocab = profile?.needsVocabulary ?? const [];
          final dietary = Set<String>.from(((needs['dietary'] as List?) ?? const []).map((e) => '$e'));
          final access = Set<String>.from(((needs['access'] as List?) ?? const []).map((e) => '$e'));
          final noteCtrl = _needsNoteCtrl;
          if (!_needsNoteSynced) {
            noteCtrl.text = '${needs['note'] ?? ''}';
            _needsNoteSynced = true;
          }

          Future<void> save({Set<String>? d, Set<String>? a, String? note}) async {
            await _autosave(() => widget.userChannelSvc.updateProfile({
                  'needs': {
                    'dietary': (d ?? dietary).toList(),
                    'access': (a ?? access).toList(),
                    'note': (note ?? noteCtrl.text).trim(),
                  },
                }));
            if (mounted) setState(() {});
          }

          Widget chips(String group, Set<String> picked) => Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final it in vocab.where((e) => e['group'] == group))
                    FilterChip(
                      label: Text('${it['label']}', style: const TextStyle(fontSize: MimiType.rowLine)),
                      selected: picked.contains('${it['key']}'),
                      visualDensity: VisualDensity.compact,
                      onSelected: (on) {
                        final next = Set<String>.from(picked);
                        if (on) {
                          next.add('${it['key']}');
                        } else {
                          next.remove('${it['key']}');
                        }
                        if (group == 'dietary') {
                          save(d: next);
                        } else {
                          save(a: next);
                        }
                      },
                    ),
                ],
              );

          return card(Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              cardHeader('Dietary & access',
                  subtitle:
                      'Prefills your RSVPs so you never repeat yourself. Only the hosts of events you answer see it – never the guest list.',
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.lock_outline, size: 13, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Text('private', style: TextStyle(fontSize: MimiType.micro, color: scheme.onSurfaceVariant)),
                  ])),
              const SizedBox(height: 12),
              if (vocab.isEmpty)
                Text('Loading…', style: TextStyle(fontSize: MimiType.rowLine, color: scheme.onSurfaceVariant))
              else ...[
                // A group's name inside a card is small caps (DESIGN-SYSTEM rule 5).
                const RoleLabel('Food'),
                const SizedBox(height: 6),
                chips('dietary', dietary),
                const SizedBox(height: 12),
                const RoleLabel('Access'),
                const SizedBox(height: 6),
                chips('access', access),
                const SizedBox(height: 12),
                // OPTIONAL INPUT STAYS CLOSED (pattern 4, UX-AUDIT-13 X4)
                // behind its "Add …" line until wanted – it was an
                // always-open "(optional)" field.
                if (!_needsNoteOpen && noteCtrl.text.trim().isEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('needs-add-note'),
                      onPressed: () => setState(() => _needsNoteOpen = true),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add anything hosts should know'),
                    ),
                  )
                else
                  TextField(
                    controller: noteCtrl,
                    focusNode: _needsNoteFocus,
                    autofocus: _needsNoteOpen,
                    maxLength: 200,
                    decoration: const InputDecoration(
                      isDense: true,
                      counterText: '',
                      hintText: 'Anything hosts should know',
                      border: OutlineInputBorder(),
                    ),
                    style: const TextStyle(fontSize: MimiType.body),
                    onSubmitted: (_) => save(),
                  ),
                if (dietary.isNotEmpty || access.isNotEmpty || noteCtrl.text.trim().isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () {
                        noteCtrl.clear();
                        save(d: {}, a: {}, note: '');
                      },
                      child: const Text('Clear'),
                    ),
                  ),
                ],
              ],
            ],
          ));
        }

        Widget socialCard() => card(Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                cardHeader('Social links',
                    subtitle:
                        'Events you host can show these to guests. Leave blank to hide.'),
                const SizedBox(height: 12),
                ...spaced([
                  for (final f in _socialFields)
                    handleRow(
                      field: f.$1,
                      icon: f.$4,
                      label: f.$2,
                      controller: _socialCtrls[f.$1]!,
                      focus: _socialFocus[f.$1]!,
                      prefix: f.$1 == 'linkedin' ? null : '@',
                      hint: f.$3,
                    ),
                ]),
              ],
            ));

        // Shown only when the account is unconfirmed — the path to any
        // verified-only action.
        Widget emailVerifyCard() {
          final email = widget.userChannelSvc.myProfile?.email ?? '';
          return card(Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              cardHeader('Verify your email',
                  subtitle:
                      'Confirm your address to unlock trusted features.'),
              const SizedBox(height: 12),
              Row(children: [
                Icon(Icons.mark_email_unread_outlined,
                    size: 20, color: scheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _verifySent
                        ? 'Check $email – enter the 6-digit code from the '
                            'email below (or tap its link).'
                        : "We'll email a 6-digit code and a link to $email.",
                    style: TextStyle(
                        fontSize: MimiType.rowLine, color: scheme.onSurfaceVariant),
                  ),
                ),
              ]),
              if (_verifySent) ...[
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _verifyCodeCtrl,
                      enabled: !_verifyingCode,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: MimiType.heading,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 8,
                      ),
                      decoration: const InputDecoration(
                        counterText: '',
                        hintText: '••••••',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) {
                        if (v.trim().length == 6 && !_verifyingCode) {
                          _submitVerifyCode();
                        }
                      },
                      onSubmitted: (_) => _submitVerifyCode(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    style: eventPanelPillStyle(null, house: context.house),
                    onPressed: _verifyingCode ? null : _submitVerifyCode,
                    child: _verifyingCode
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Verify'),
                  ),
                ]),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: _verifySent
                    ? TextButton.icon(
                        onPressed: _sendingVerify ? null : _sendVerification,
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('Resend email'),
                      )
                    : FilledButton.icon(
                        // An everyday action on the grey pill (pattern 7:
                        // one fill per screen – Profile had five).
                        style: eventPanelPillStyle(null, house: context.house),
                        onPressed: _sendingVerify ? null : _sendVerification,
                        icon: _sendingVerify
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.send_outlined, size: 18),
                        label: const Text('Send verification email'),
                      ),
              ),
            ],
          ));
        }

        final saving = _saveState == _SaveState.saving;

        Widget dropdownRow({
          required IconData icon,
          required String title,
          required String value,
          required List<Map<String, String>> options,
          required ValueChanged<String?>? onChanged,
          // Optional, and added for "Who can see my email": a choice whose
          // consequence is not obvious from its label needs one line saying
          // what it does NOT do - here, that Mimi still writes to you.
          String? subtitle,
        }) {
          // A VALUE ROW (pattern 3, UX-AUDIT-13 X2): the answer in force on
          // the row, the list a tap away – these were dropdowns. The line
          // saying what the answer does NOT do sits under the row.
          String labelOf(String code) {
            for (final o in options) {
              if (o['code'] == code) return o['label'] ?? code;
            }
            return code;
          }

          final row = EventPanelRow(
            platform: true,
            icon: icon,
            title: title,
            subtitle: labelOf(value),
            onTap: onChanged == null
                ? null
                : () => pickPanelOption<String>(
                      context,
                      question: title,
                      value: value,
                      options: [for (final o in options) PanelOption(o['code'] ?? '', o['label'] ?? '')],
                      onPicked: (v) => onChanged(v),
                    ),
          );
          if (subtitle == null) return row;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              row,
              Padding(
                padding: const EdgeInsets.fromLTRB(64, 0, 14, 12),
                child: Text(subtitle, style: roleStyle(TextRole.caption, color: context.house.muted, house: context.house)),
              ),
            ],
          );
        }

        // THE ONE SETTING ROW (pattern 3, UX-AUDIT-13 X3) – this was a
        // hand-built copy with the platform's adaptive switch.
        Widget switchRow({
          required IconData icon,
          required String title,
          String? subtitle,
          required bool value,
          required ValueChanged<bool> onChanged,
        }) =>
            EventPanelSwitchRow(
              platform: true,
              icon: icon,
              title: title,
              subtitle: subtitle,
              value: value,
              onChanged: onChanged,
            );

        // A card of house rows split by its hairlines – Event settings' shape.
        Widget rowsCard(List<Widget> rows) => EventPanelCard(platform: true, children: rows);

        // PRIVACY, its own page (it was the tail of "Preferences"): who may
        // see your email, being found by it, and the people you've blocked
        // (which was in Help & account).
        Widget privacyCard() => rowsCard([
              // WHO MAY SEE MY EMAIL (owner, Sep 20 2026). This replaced a
              // "Hide my email from other users" switch, which could only say
              // everybody or nobody – and the middle answer is the one people
              // want. You can be on an open event where the host does not know
              // you and you do not know the room; your address was never that
              // event's to hand out, because you gave it to Mimi and not to them.
              //
              // It governs the event surfaces AND people search, so there is one
              // control rather than two that nearly agree.
              dropdownRow(
                icon: Icons.alternate_email,
                title: 'Who can see my email',
                subtitle: _contactVisibilityNote(profile.contactVisibility),
                value: _contactVisibilityOptions
                        .any((o) => o['code'] == profile.contactVisibility)
                    ? profile.contactVisibility
                    : 'friends',
                options: _contactVisibilityOptions,
                onChanged: saving
                    ? null
                    : (v) {
                        if (v != null) _saveContactVisibility(v);
                      },
              ),
              // TWO CONTROLS, TWO QUESTIONS. Being FINDABLE by an address
              // somebody already knows is how a friend request gets sent; being
              // DISCLOSED to a room you are in is the row above. Folding them
              // into one setting made the default ("friends") block the friend
              // requests the "friends" tier depends on – so they stay apart, and
              // this one is relabelled to say which question it answers.
              switchRow(
                icon: Icons.person_search_outlined,
                title: 'Let people find me by my email',
                // Says the switch's own state (WALK-LOG journey 6: it read
                // "Off" beside a switch that was on).
                subtitle: !profile.hideEmailFromOthers
                    ? 'On – people who know your email can find you and send a friend request.'
                    : profile.hasUsername
                        ? 'Off – people can still find you by username.'
                        : 'Off – set a username so people can still find you.',
                value: !profile.hideEmailFromOthers,
                onChanged: (v) => _toggleFindableByEmail(v),
              ),
              // A ROW LIKE ITS NEIGHBOURS (pattern 2, UX-AUDIT-13 X8): it was
              // the platform's only accordion. The list opens as its own sheet.
              EventPanelRow(
                key: const ValueKey('profile-blocked'),
                platform: true,
                icon: Icons.block,
                title: 'Blocked users',
                subtitle: "People who can't message you or find you",
                onTap: _openBlocked,
              ),
            ]);

        // LANGUAGE & REGION, its own page (the head of "Preferences").
        Widget languageCard() => rowsCard([
              dropdownRow(
                icon: Icons.translate,
                title: 'Content language',
                value: _languageOptions
                        .any((o) => o['code'] == profile.contentLanguage)
                    ? profile.contentLanguage
                    : 'en',
                options: _languageOptions,
                onChanged: saving
                    ? null
                    : (v) {
                        if (v != null) _saveContentLanguage(v);
                      },
              ),
              dropdownRow(
                icon: Icons.public,
                title: 'Region & formatting',
                value: _localeOptions
                        .any((o) => o['code'] == (profile.locale ?? ''))
                    ? (profile.locale ?? '')
                    : '',
                options: _localeOptions,
                onChanged: saving
                    ? null
                    : (v) {
                        if (v != null) _saveLocale(v);
                      },
              ),
              dropdownRow(
                icon: Icons.schedule,
                title: 'Timezone',
                value: _timezoneOptions
                        .any((o) => o['code'] == (profile.timezone ?? ''))
                    ? (profile.timezone ?? '')
                    : '',
                options: _timezoneOptions,
                onChanged: saving
                    ? null
                    : (v) {
                        if (v != null) _saveTimezone(v);
                      },
              ),
            ]);

        Widget spinner18() => const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2));

        // ACCOUNT: signing in, help, and the session – one card of rows (it
        // was "Help & account" and "Session", two cards of list tiles).
        // Delete wears the one danger red, as every destructive act does.
        Widget accountCard() => rowsCard([
              EventPanelRow(
                platform: true,
                icon: Icons.lock_outline,
                title: _changingPassword ? 'Saving password…' : 'Change password',
                trailing: _changingPassword ? spinner18() : null,
                onTap: _changingPassword ? null : _changePassword,
              ),
              EventPanelRow(
                platform: true,
                icon: Icons.privacy_tip_outlined,
                title: 'Privacy policy',
                trailing: Icon(Icons.open_in_new, size: 18, color: context.house.faint),
                onTap: () => _openPage(Config.webOrigin.resolve('/privacy/').toString()),
              ),
              EventPanelRow(
                platform: true,
                icon: Icons.help_outline,
                title: 'Support',
                trailing: Icon(Icons.open_in_new, size: 18, color: context.house.faint),
                onTap: () => _openPage(Config.webOrigin.resolve('/support/').toString()),
              ),
              EventPanelRow(
                key: const ValueKey('profile-log-out'),
                platform: true,
                icon: Icons.logout,
                title: 'Log out',
                trailing: const SizedBox.shrink(),
                // Dismiss this settings modal (and anything stacked on it)
                // BEFORE flipping auth: swapping the root `home` to the
                // sign-in screen does not pop modal routes, so without this
                // the previous account's settings sheet kept floating over
                // the sign-in screen. Same discipline as _deleteAccount.
                onTap: () {
                  final auth = context.read<AuthState>();
                  Navigator.of(context).popUntil((route) => route.isFirst);
                  auth.logout();
                },
              ),
              EventPanelRow(
                key: const ValueKey('profile-delete'),
                platform: true,
                icon: Icons.delete_outline,
                title: _deletingAccount ? 'Deleting account…' : 'Delete account',
                titleColor: context.house.danger,
                iconColor: context.house.danger,
                trailing: _deletingAccount ? spinner18() : const SizedBox.shrink(),
                onTap: _deletingAccount ? null : _deleteAccount,
              ),
            ]);

        Widget saveIndicator() {
          switch (_saveState) {
            case _SaveState.saving:
              return Row(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Text('Saving…',
                    style: TextStyle(
                        fontSize: MimiType.caption, color: scheme.onSurfaceVariant)),
              ]);
            case _SaveState.saved:
              return Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_circle,
                    size: 15, color: Colors.green.shade600),
                const SizedBox(width: 6),
                Text('Saved',
                    style:
                        TextStyle(fontSize: MimiType.caption, color: Colors.green.shade700)),
              ]);
            case _SaveState.idle:
              return const SizedBox.shrink();
          }
        }

        // ANOTHER ADDRESS YOU OWN (audit review, Sep 19 2026). An invitation
        // sent to a work address, or an old one, could not be opened by the
        // account you actually use: the verified set invitations resolve
        // against had no writer at all. Same proof as the card above, pointed
        // at the address being added – a code that lands in that inbox.
        Widget otherEmailsCard() {
          return card(Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              cardHeader('Your other email addresses',
                  subtitle:
                      'Add an address you also use, and invitations sent to it open on this account.'),
              const SizedBox(height: 12),
              if (_addEmailAttempt == null) ...[
                TextField(
                  controller: _addEmailCtrl,
                  enabled: !_addingEmail,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email address',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: const ValueKey('add-email-send'),
                    style: eventPanelPillStyle(null, house: context.house),
                    onPressed: _addingEmail ? null : _sendAddEmailCode,
                    icon: _addingEmail
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send_outlined, size: 18),
                    label: const Text('Send a code to it'),
                  ),
                ),
              ] else ...[
                Text(
                  'Check ${_addEmailCtrl.text.trim()} – enter the 6-digit code from that email.',
                  style: TextStyle(fontSize: MimiType.rowLine, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('add-email-code'),
                      controller: _addEmailCodeCtrl,
                      enabled: !_addingEmail,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: MimiType.heading, fontWeight: FontWeight.w700, letterSpacing: 8),
                      decoration: const InputDecoration(counterText: '', border: OutlineInputBorder(), isDense: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    style: eventPanelPillStyle(null, house: context.house),
                    onPressed: _addingEmail ? null : _submitAddEmailCode,
                    child: _addingEmail
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Add it'),
                  ),
                ]),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _addingEmail ? null : () => setState(() => _addEmailAttempt = null),
                    child: const Text('Use a different address'),
                  ),
                ),
              ],
            ],
          ));
        }

        // ── THE SUMMARY AND ITS PAGES (owner, Sep 27 2026) ───────────────────
        //
        // It was one long run of cards – every handle, chip and dropdown open
        // at once. Now, the Event settings shape: the identity card, then a
        // card of rows per group, each row saying what is set; a row opens
        // its page in place. Nothing went: every control is on one page.
        String orNone(List<String> set, String none) => set.isEmpty ? none : set.join(' · ');
        String labelIn(List<Map<String, String>> options, String? code, String fallback) {
          for (final o in options) {
            if (o['code'] == (code ?? '')) return o['label'] ?? fallback;
          }
          return fallback;
        }

        final paymentsSet = [
          for (final f in _paymentFields)
            if (_paymentCtrls[f.$1]!.text.trim().isNotEmpty) f.$2,
        ];
        final socialsSet = [
          for (final f in _socialFields)
            if (_socialCtrls[f.$1]!.text.trim().isNotEmpty) f.$2,
        ];
        final needsSet = () {
          final needs = profile.needs;
          final picked = <String>{
            ...((needs['dietary'] as List?) ?? const []).map((e) => '$e'),
            ...((needs['access'] as List?) ?? const []).map((e) => '$e'),
          };
          return [
            for (final it in profile.needsVocabulary)
              if (picked.contains('${it['key']}')) '${it['label']}',
          ];
        }();
        final looksN = widget.userChannelSvc.looks.length;
        final placesN = widget.userChannelSvc.places.length;

        // Each page: its row's icon, its title, the row's line saying what
        // is set, and what the page holds.
        final pages = <String, (IconData, String, String, List<Widget> Function())>{
          'agents': (Icons.hub_outlined, 'Personal agents', 'Connect an agent or manage its access', () => [const AgentConnectionPanel()]),
          'email': (
            Icons.alternate_email,
            'Email',
            _emailVerified ? profile.email : '${profile.email} · not verified yet',
            () => [if (!_emailVerified) emailVerifyCard() else otherEmailsCard()],
          ),
          'payments': (Icons.payments_outlined, 'Payments', orNone(paymentsSet, 'None yet – where people pay you inside events'), () => [paymentsCard()]),
          'needs': (Icons.restaurant_outlined, 'Dietary & access', orNone(needsSet, 'None – set once and your RSVPs fill it in'), () => [needsCard()]),
          'social': (Icons.link, 'Social links', orNone(socialsSet, 'None yet'), () => [socialCard()]),
          'privacy': (
            Icons.shield_outlined,
            'Privacy',
            'Your email: ${labelIn(_contactVisibilityOptions, profile.contactVisibility, 'Only my friends').toLowerCase()}',
            () => [privacyCard()],
          ),
          'language': (
            Icons.translate,
            'Language & region',
            [
              labelIn(_languageOptions, profile.contentLanguage, 'English'),
              labelIn(_timezoneOptions, profile.timezone, 'Auto (detect)'),
            ].join(' · '),
            () => [languageCard()],
          ),
          // ONE QUESTION, ONE PAGE (owner, Sep 27 2026: "why did you separate
          // your brand and your looks?"): both answer how your events look.
          // Each card keeps its own heading – they are the page's two groups.
          'look': (
            Icons.palette_outlined,
            'How your events look',
            () {
              final parts = [
                if (profile.hasBrandLogo) 'Your logo',
                if (profile.brandColors.isNotEmpty) '${profile.brandColors.length} brand colour${profile.brandColors.length == 1 ? '' : 's'}',
                if (looksN > 0) '$looksN saved look${looksN == 1 ? '' : 's'}',
              ];
              return parts.isEmpty ? 'Your logo, brand colours and saved looks' : parts.join(' · ');
            }(),
            // TITLES ABOVE THE CARDS (walk, Sep 28 2026), as the summary
            // titles its groups ("About you") – they were inside them.
            () => [
              const Padding(padding: EdgeInsets.fromLTRB(4, 0, 4, 10), child: MimiHeading('Your brand')),
              BrandCard(svc: widget.userChannelSvc, showHeading: false),
              const Padding(padding: EdgeInsets.fromLTRB(4, 20, 4, 10), child: MimiHeading('Your looks')),
              SavedLooksCard(looks: widget.userChannelSvc, showHeading: false),
            ],
          ),
          'places': (
            Icons.place_outlined,
            'Your places',
            placesN == 0 ? 'None yet – the places you run events at' : '$placesN saved',
            () => [SavedPlacesCard(places: widget.userChannelSvc, showHeading: false)],
          ),
          // Off until the host turns it on (Sep 27 2026) – the row says who it
          // is for, so a friend throwing a party can pass it by.
          'public': (Icons.public, 'Your public page', 'A link and website list for your events – for businesses and clubs', () => [PublicPageCard(svc: widget.userChannelSvc, showHeading: false)]),
          'zoom': (Icons.videocam_outlined, 'Zoom', 'For the meetings of online events', () => [const ZoomConnectionCard(showHeading: false)]),
        };

        void openPage(String key) {
          FunnelClient.instance.track('profile_section_opened', props: {'section': key});
          setState(() => _page = key);
          widget.onPageTitle?.call(key == 'team_new' ? 'Make a team' : pages[key]?.$2);
        }

        // TEAMS-PLAN §2: a team is a page with pages of its own, so back
        // steps out of the team's page first, then out of the team.
        void closePage() {
          if (_page == 'team' && _teamSub != null) {
            setState(() => _teamSub = null);
            widget.onPageTitle?.call(_teamTitle());
            return;
          }
          final gone = _team;
          setState(() {
            _page = null;
            _team = null;
            _teamSub = null;
          });
          if (gone != null) WidgetsBinding.instance.addPostFrameCallback((_) => gone.dispose());
          widget.onPageTitle?.call(null);
        }

        void openTeam(TeamSummary t) {
          FunnelClient.instance.track('team_section_opened', props: {'state': t.state, 'role': t.role});
          final old = _team;
          setState(() {
            _team = TeamScope(widget.userChannelSvc, t.id);
            _teamName = t.name;
            _teamSub = null;
            _page = 'team';
          });
          if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
          widget.onPageTitle?.call(t.name);
        }

        void openTeamSub(String sub) {
          FunnelClient.instance.track('team_page_opened', props: {'page': sub});
          setState(() => _teamSub = sub);
          widget.onPageTitle?.call(teamPageTitles[sub]);
        }

        Widget pageRow(String key) {
          final p = pages[key]!;
          return EventPanelRow(
            key: ValueKey('profile-row-$key'),
            platform: true,
            icon: p.$1,
            title: p.$2,
            subtitle: p.$3,
            onTap: () => openPage(key),
          );
        }

        // Every group titled (the owner, twice): the house section heading.
        Widget section(String text) => Padding(
              padding: const EdgeInsets.fromLTRB(4, 20, 4, 10),
              child: MimiHeading(text),
            );

        List<Widget> summary() => [
              identityCard(),
              // The one thing here that asks something of you.
              if (!_emailVerified) ...[const SizedBox(height: 12), emailVerifyCard()],
              section('About you'),
              rowsCard([for (final k in const ['email', 'payments', 'needs', 'social', 'privacy', 'language']) pageRow(k)]),
              section('Your events'),
              rowsCard([for (final k in const ['agents', 'look', 'places', 'public', 'zoom']) pageRow(k)]),
              // TEAMS-PLAN §2 (owner, Sep 29 2026): a host kept by a group –
              // the same things as "Your events", belonging to a team.
              section('Teams'),
              teamRowsCard(
                context,
                teams: widget.userChannelSvc.teams,
                onOpen: openTeam,
                onNew: () => openPage('team_new'),
              ),
              // How Mimi's own screens look to you – never an event's, which
              // wears its host's theme.
              section('Appearance'),
              rowsCard([
                switchRow(
                  icon: Icons.dark_mode_outlined,
                  title: 'Dark mode',
                  subtitle: 'For your home, Memories and settings, on every device you sign in on. Events keep their own look.',
                  value: _darkShown ?? widget.userChannelSvc.myProfile?.darkMode ?? false,
                  onChanged: (on) => _setDarkMode(on),
                ),
              ]),
              section('Account'),
              accountCard(),
            ];

        List<Widget> page(String key) {
          // TEAMS-PLAN §2: a new team, and one team (with its own pages).
          final String? title = switch (key) {
            'team_new' => 'Make a team',
            'team' => _teamSub != null ? teamPageTitles[_teamSub] : _teamTitle(),
            _ => pages[key]?.$2,
          };
          final List<Widget> Function()? body = switch (key) {
            'team_new' => () => [
                  NewTeamPage(svc: widget.userChannelSvc, onMade: openTeam),
                ],
            'team' => _team == null
                ? null
                : () => [
                      TeamPage(
                        key: ValueKey('team-page-${_team!.teamId}'),
                        svc: widget.userChannelSvc,
                        team: _team!,
                        sub: _teamSub,
                        openSub: openTeamSub,
                        onGone: closePage,
                        onBackToTeam: closePage,
                      ),
                    ],
            _ => pages[key]?.$4,
          };
          if (body == null || title == null) return summary();
          final p = (null, title, null, body);
          return [
            // The page's own top: back to the summary, and its name – unless
            // the screen's top row carries both ([onPageTitle]).
            if (widget.onPageTitle == null) ...[
            Row(children: [
              MimiCircleButton(
                key: const ValueKey('profile-page-back'),
                icon: Icons.arrow_back,
                tooltip: 'Profile settings',
                onPressed: closePage,
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(p.$2, style: roleStyle(TextRole.panelTitle, house: context.house))),
            ]),
            const SizedBox(height: 16),
            ],
            ...p.$4(),
          ];
        }

        final showing = _page;
        // Back on a page is back to the summary, not out of the screen.
        return PopScope(
          canPop: showing == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _page != null) closePage();
          },
          child: SingleChildScrollView(
            key: ValueKey('profile-scroll-${showing ?? 'summary'}'),
            // A COLUMN (You, wide): on the column's own edges, under its
            // title, like the home's columns – no inset of its own.
            padding: widget.showTitle
                ? const EdgeInsets.fromLTRB(0, 0, 0, 40)
                : const EdgeInsets.fromLTRB(16, 12, 16, 40),
            child: Align(
              alignment: widget.showTitle ? Alignment.topLeft : Alignment.topCenter,
              child: ConstrainedBox(
                // One column, the measure of a settings page.
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      // The column's title, the house one (MimiColumnTitle:
                      // it takes the room and wraps), the save state at its
                      // end.
                      child: widget.embedded && widget.showTitle && showing == null
                          ? MimiColumnTitle('Profile settings', actions: [saveIndicator()])
                          : Row(children: [const Spacer(), saveIndicator()]),
                    ),
                    ...(showing == null ? summary() : page(showing)),
                  ],
                ),
              ),
            ),
          ),
        );
        },
      );

    if (widget.embedded) return body;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: MimiBrand.skyBlue,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        centerTitle: true,
        leadingWidth: 132,
        leading: MimiHomeLeading(onTap: () => Navigator.of(context).pop()),
        title: Text(
          'Settings',
          style: mimiHeaderStyle(
            const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: MimiType.heading,
            ),
          ),
        ),
      ),
      body: body,
    );
  }
}

// ============================================================================
// HELPER WIDGETS
// ============================================================================

class _BlockedRow extends StatelessWidget {
  final Map<String, dynamic> userData;
  final VoidCallback onUnblock;

  const _BlockedRow({required this.userData, required this.onUnblock});

  @override
  Widget build(BuildContext context) {
    final handle = (userData['display_handle'] as String?) ?? 'user';
    final username = userData['username'] as String?;
    final signatureName = userData['signature_name']?.toString();
    final signatureFont = userData['signature_font']?.toString();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: SignatureText(
              name: identityName(
                signatureName: signatureName,
                username: username,
                fallback: handle,
              ),
              font: signatureFont,
              style: const TextStyle(fontSize: MimiType.heading),
            ),
          ),
          OutlinedButton(
            onPressed: onUnblock,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            child: const Text('Unblock', style: TextStyle(fontSize: MimiType.caption)),
          ),
        ],
      ),
    );
  }
}

/// One block of the account-deletion toll: an optional heading over lines.
class _TollSection {
  final String? heading;
  final List<String> lines;
  const _TollSection({this.heading, required this.lines});
}
