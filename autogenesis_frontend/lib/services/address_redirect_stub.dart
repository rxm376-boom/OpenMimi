// Non-web platforms: an address opens inside the app, and there is no
// address bar to move. The web build swaps in address_redirect_web.dart via
// the conditional import in slug_resolver_screen.dart, keeping package:web
// out of native builds (the clear_url_* pattern).
bool replaceBrowserLocation(String url) => false;
