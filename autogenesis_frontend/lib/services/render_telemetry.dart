// RENDER TELEMETRY (Sep 18 2026).
//
// The renderer's error boundary ("This section hit a snag") and its
// unknown-component fallback (draws nothing) used to report only to the
// debug console. Nothing renders the pages the model writes before a person
// opens them – the tests draw the templates – so a generated event breaking a
// section on somebody's device was invisible. The event screens hand every
// such problem here, and it becomes one funnel row.
//
// Never content: the component type, the kind of failure, the error's type
// (not its message, which can quote the page's own data), the node path
// (indices only) and who was looking. The renderer reports each problem once
// per page, not once per rebuild.

import '../renderer/ast_renderer.dart' show RenderProblem;
import 'funnel_client.dart';

/// [viewer] is 'owner', 'member' or 'guest'.
void reportRenderProblem(int? buildId, RenderProblem problem, String viewer) {
  FunnelClient.instance.track(
    'render_failed',
    buildId: buildId,
    props: {
      'component': problem.component,
      'kind': problem.kind,
      if (problem.error.isNotEmpty) 'error': problem.error,
      'path': problem.path,
      'viewer': viewer,
    },
  );
}
