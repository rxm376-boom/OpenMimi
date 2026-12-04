// lib/widgets/surprise_page.dart
//
// "IT'S A SURPRISE FOR…" (WALKS-37-40-PLAN §5) – Make it yours → Who.
//
// A name, and optionally their email. With it set the event shows guests
// "Shh – it's a surprise. Don't share this link with Elena.", that address is
// refused at every invitation and import, it meets a closed door if they sign
// in or name themselves with it, and Mimi never emails it. It writes at once,
// like Who can get in: it is a guard, not something guests see change on Save.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';

/// Open the surprise editor. Returns the line to tell the host afterwards
/// (null when they backed out).
Future<String?> showSurprisePage(BuildContext context, BuildChannelService svc, {DesignTokens? tokens}) {
  return showEventPanel<String>(
    context: context,
    tokens: tokens,
    builder: (_) => _SurprisePage(svc: svc),
  );
}

class _SurprisePage extends StatefulWidget {
  const _SurprisePage({required this.svc});

  final BuildChannelService svc;

  @override
  State<_SurprisePage> createState() => _SurprisePageState();
}

class _SurprisePageState extends State<_SurprisePage> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  bool _set = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await widget.svc.surpriseGet();
    if (!mounted) return;
    setState(() {
      _name.text = '${s?['name'] ?? ''}';
      _email.text = '${s?['email'] ?? ''}';
      _set = s != null;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _save({bool off = false}) async {
    setState(() {
      _saving = true;
      _problem = null;
    });
    final name = off ? '' : _name.text.trim();
    final (problem, alreadyOn) = await widget.svc.surpriseSet(name, email: off ? null : _email.text);
    if (!mounted) return;
    if (problem != null) {
      setState(() {
        _saving = false;
        _problem = problem;
      });
      return;
    }
    EventPanel.popper(context)(
      off
          ? "It's not a surprise any more."
          : alreadyOn
              ? "$name is already on the event – take them off in People to keep it a surprise."
              : "Kept from $name.",
    );
  }

  @override
  Widget build(BuildContext context) {
    final tok = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);

    return EventPanelPage(
      title: "It's a surprise",
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: FilledButton(
          key: const ValueKey('surprise-save'),
          style: eventPanelPrimaryStyle(tok, house: context.house),
          onPressed: _loading || _saving || _name.text.trim().isEmpty ? null : () => _save(),
          child: const Text('Save'),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            "Guests are asked not to share the link with them, and their address is kept off the event – "
            "it can't be invited, and Mimi never emails it.",
            style: roleStyle(TextRole.body, tokens: tok, color: tok.textMuted, house: context.house),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('surprise-name'),
            controller: _name,
            enabled: !_loading,
            textCapitalization: TextCapitalization.words,
            maxLength: 40,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Who is it a surprise for?',
              hintText: 'Elena',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('surprise-email'),
            controller: _email,
            enabled: !_loading,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Their email (optional)',
              helperText: 'Keeps that address off the event',
              border: OutlineInputBorder(),
            ),
          ),
          if (_problem != null) ...[
            const SizedBox(height: 10),
            Text(_problem!, style: roleStyle(TextRole.caption, tokens: tok, color: context.house.danger, house: context.house)),
          ],
          if (_set) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('surprise-off'),
                onPressed: _saving ? null : () => _save(off: true),
                style: eventPanelLinkStyle(tok, house: context.house),
                child: const Text('Not a surprise any more'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
