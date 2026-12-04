import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

/// A mic button that dictates speech into [controller] using the OS speech
/// recognizer (speech_to_text). Tap to start, tap again to stop; partial
/// results stream into the field live, appended after whatever was already
/// typed.
///
/// Cross-platform by design: the recognizer follows the device locale (or
/// [localeId] if given), so Spanish, etc. work with no extra config. Where
/// speech recognition is unavailable — notably Safari/Firefox on web — the
/// button renders NOTHING, so callers can drop it next to any TextField
/// unconditionally and it simply won't appear when it can't work.
class VoiceInputButton extends StatefulWidget {
  final TextEditingController controller;

  /// BCP-ish locale like "es_ES" / "en_US". Null → follow the device locale.
  final String? localeId;
  final Color? color;
  final double size;

  /// Longest single dictation (also our hard cap so it can't listen forever).
  final Duration listenFor;

  const VoiceInputButton({
    super.key,
    required this.controller,
    this.localeId,
    this.color,
    this.size = 22,
    this.listenFor = const Duration(seconds: 60),
  });

  @override
  State<VoiceInputButton> createState() => _VoiceInputButtonState();
}

class _VoiceInputButtonState extends State<VoiceInputButton> {
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _available = false;
  bool _initDone = false;
  bool _listening = false;

  // Snapshot of the field when dictation starts; recognized words are appended
  // to this so existing typed text is preserved and live partials don't stack.
  String _baseText = '';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final ok = await _speech.initialize(
        onStatus: (s) {
          final listening = s == 'listening';
          if (mounted && listening != _listening) {
            setState(() => _listening = listening);
          }
        },
        onError: (_) {
          if (mounted) setState(() => _listening = false);
        },
      );
      if (mounted) setState(() {
        _available = ok;
        _initDone = true;
      });
    } catch (_) {
      if (mounted) setState(() {
        _available = false;
        _initDone = true;
      });
    }
  }

  Future<void> _toggle() async {
    if (!_available) return;

    if (_listening || _speech.isListening) {
      await _speech.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }

    _baseText = widget.controller.text.trimRight();
    try {
      await _speech.listen(
        localeId: widget.localeId,
        listenFor: widget.listenFor,
        // A generous pause so a beat of thinking doesn't end a build prompt.
        pauseFor: const Duration(seconds: 6),
        listenOptions: stt.SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: stt.ListenMode.dictation,
        ),
        onResult: (r) {
          final words = r.recognizedWords;
          if (words.isEmpty) return;
          final joined = _baseText.isEmpty ? words : '$_baseText $words';
          widget.controller.value = TextEditingValue(
            text: joined,
            selection: TextSelection.collapsed(offset: joined.length),
          );
        },
      );
      if (mounted) setState(() => _listening = true);
    } catch (_) {
      if (mounted) setState(() => _listening = false);
    }
  }

  @override
  void dispose() {
    if (_speech.isListening) {
      _speech.stop();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Until init resolves, and on unsupported platforms, render nothing.
    if (!_initDone || !_available) return const SizedBox.shrink();

    final c = widget.color ?? Theme.of(context).colorScheme.primary;
    return IconButton(
      tooltip: _listening ? 'Stop dictation' : 'Dictate',
      visualDensity: VisualDensity.compact,
      iconSize: widget.size,
      color: _listening ? Colors.red : c,
      icon: Icon(_listening ? Icons.stop_circle : Icons.mic_none),
      onPressed: _toggle,
    );
  }
}
