/// AN OLD HASH LINK BECOMES THE EVENT'S REAL ADDRESS, before anything routes.
///
/// Event links used to be `/#/e/<token>`; they are the `/e/<token>` PATH now
/// (EVENT-PAGE-PLAN §1 – nothing after a `#` reaches a server, so a hash link
/// could never get the event's own head from the edge). Links sent before the
/// switch still arrive, in old invitation emails and group chats. The app
/// reads the event from either form, but Flutter's hash routing then writes
/// its own "/" over the fragment – so a refresh, or back from anywhere, lost
/// the event, and every open logged an unknown-route error (walk, Sep 22).
///
/// Moving the fragment into the path first means the address the guest sees,
/// refreshes and goes back to IS the event, whichever link they were sent.
///
/// Only a fragment that is itself an address moves. A sign-in link carries
/// `#code=…` for `AuthState` to exchange, and that must stay where it is.
String? hashLinkPath(String path, String search, String hash) {
  // A real path already wins – it is the address.
  if (path.isNotEmpty && path != '/') return null;
  final frag = hash.startsWith('#') ? hash.substring(1) : hash;
  if (!frag.startsWith('/')) return null;

  final q = frag.indexOf('?');
  final route = q < 0 ? frag : frag.substring(0, q);
  final fragQuery = q < 0 ? '' : frag.substring(q + 1);
  final segs = route.split('/').where((s) => s.isNotEmpty).toList();
  // "#/" or "#/home" is the app's own routing, not an event's address.
  if (segs.length < 2) return null;

  final existing = search.startsWith('?') ? search.substring(1) : search;
  final query = [existing, fragQuery].where((s) => s.isNotEmpty).join('&');
  return '/${segs.join('/')}${query.isEmpty ? '' : '?$query'}';
}
