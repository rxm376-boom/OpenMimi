// EVENT-PAGE-PLAN §1b – SCREENS WHOSE CODE ARRIVES ON FIRST USE.
//
// On the web a guest opening an event link used to download the whole app –
// the home, create, the host's desk, sign-in – before seeing the event. Those
// screens are now `deferred` imports: their code is a separate file the
// browser fetches the first time one is opened. A guest who only looks at the
// event never downloads them. On devices a deferred import loads at once, so
// nothing changes there.
//
// Two shapes, one rule for failure: a network that cannot fetch the code gets
// the same "can't connect" screen (with Try again) as any other failed open.

import 'package:flutter/material.dart';

import 'cant_connect.dart';
import 'mimi_loading.dart';

/// A screen from a deferred library. [name] identifies the library (one load
/// per name per run); [load] is its `loadLibrary`; [builder] builds the screen
/// once the code is here. Build it wherever the screen itself would go – as a
/// route's page or as a root.
class DeferredScreen extends StatefulWidget {
  final String name;
  final Future<void> Function() load;
  final WidgetBuilder builder;

  const DeferredScreen({
    super.key,
    required this.name,
    required this.load,
    required this.builder,
  });

  static final Set<String> _loaded = {};
  static final Map<String, Future<void>> _loading = {};

  /// Load [name] (once) – for a caller about to open it some other way.
  static Future<void> ensure(String name, Future<void> Function() load) {
    if (_loaded.contains(name)) return Future.value();
    return _loading.putIfAbsent(name, () async {
      try {
        await load();
        _loaded.add(name);
      } finally {
        _loading.remove(name);
      }
    });
  }

  @override
  State<DeferredScreen> createState() => _DeferredScreenState();
}

class _DeferredScreenState extends State<DeferredScreen> {
  bool _failed = false;
  bool _retrying = false;
  int _attempt = 0;

  bool get _ready => DeferredScreen._loaded.contains(widget.name);

  @override
  void initState() {
    super.initState();
    if (!_ready) _fetch();
  }

  Future<void> _fetch() async {
    try {
      await DeferredScreen.ensure(widget.name, widget.load);
      if (mounted) setState(() {
        _failed = false;
        _retrying = false;
      });
    } catch (_) {
      if (mounted) setState(() {
        if (_retrying) _attempt++;
        _failed = true;
        _retrying = false;
      });
    }
  }

  void _retry() {
    if (_retrying) return;
    setState(() => _retrying = true);
    _fetch();
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.builder(context);
    if (_failed) return CantConnectScreen(onRetry: _retry, attempt: _attempt, retrying: _retrying);
    return const MimiLoading();
  }
}

/// Run [action] once the deferred library [name] is loaded. For doors that are
/// not a screen (a sheet, a flow). A fetch that fails says so in one line
/// rather than silently doing nothing.
Future<void> runDeferred(
  BuildContext context,
  String name,
  Future<void> Function() load,
  void Function() action,
) async {
  try {
    await DeferredScreen.ensure(name, load);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text("Couldn't open that – check your connection and try again.")),
      );
    }
    return;
  }
  if (context.mounted) action();
}
