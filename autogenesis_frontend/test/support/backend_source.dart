import 'dart:io';

/// Both the paired repository checkout and the standalone GitHub repository
/// names are supported. CI can pin a different checkout explicitly.
String get backendSourceRoot {
  final configured = Platform.environment['MIMI_BACKEND_ROOT'];
  final candidates = configured != null && configured.isNotEmpty
      ? [configured]
      : ['../autogenesis', '../viber_p1'];
  for (final root in candidates) {
    if (File('$root/lib/autogenesis/component_reference.ex').existsSync())
      return root;
  }
  throw StateError(
    'Set MIMI_BACKEND_ROOT to the Phoenix checkout to run cross-runtime tests.',
  );
}
