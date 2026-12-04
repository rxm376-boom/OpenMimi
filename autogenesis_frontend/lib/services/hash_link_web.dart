import 'package:web/web.dart' as web;

import 'hash_link.dart';

// Web only (selected by the conditional import in main.dart): rewrite an old
// `/#/e/<token>` link to `/e/<token>` in place – no reload, no new history
// entry – before the app reads its address.
void adoptHashLink() {
  final loc = web.window.location;
  final next = hashLinkPath(loc.pathname, loc.search, loc.hash);
  if (next != null) web.window.history.replaceState(null, '', next);
}
