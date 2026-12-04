import 'package:flutter/material.dart';

import 'mimi_wordmark.dart';
import 'mimi_ui.dart';

/// The brand loading screen. Matches web/index.html's first-paint splash exactly
/// (#87CEEB sky-blue, white italic "Mimi", white spinner) so every wait — the
/// web bootstrap, auth init, opening a shared app — reads as one continuous
/// branded moment instead of a jarring blank-then-content jump.
class MimiLoading extends StatefulWidget {
  final String? message;
  const MimiLoading({super.key, this.message});

  /// The Mimi brand sky-blue (kept in lockstep with web/index.html's #87CEEB).
  static const Color brand = MimiBrand.skyBlue;

  /// How many loading screens are on screen right now. EVENT-PAGE-PLAN §1:
  /// the web page keeps its own loading screen up until this reaches zero
  /// (`PageReady`), because every wait on the way into an event is one of
  /// these and every place the way ends is not.
  static final ValueNotifier<int> showing = ValueNotifier<int>(0);

  @override
  State<MimiLoading> createState() => _MimiLoadingState();
}

class _MimiLoadingState extends State<MimiLoading> {
  @override
  void initState() {
    super.initState();
    MimiLoading.showing.value++;
  }

  @override
  void dispose() {
    MimiLoading.showing.value--;
    super.dispose();
  }

  String? get message => widget.message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: MimiLoading.brand,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MimiWordmark(fontSize: 56, textAlign: TextAlign.center),
            const SizedBox(height: 28),
            const SizedBox(
              width: 34,
              height: 34,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                valueColor: AlwaysStoppedAnimation(Colors.white),
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: 18),
              Text(
                message!,
                style: const TextStyle(color: Colors.white, fontSize: MimiType.body),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
