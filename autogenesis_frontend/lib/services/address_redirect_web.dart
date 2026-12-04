import 'package:web/web.dart' as web;

// Web only: send the browser to [url] in place of the page it is on, so an
// old custom address lands on the address its event lives at now – a real
// redirect, back button and all, rather than a second address showing the
// same event. Always true: the navigation is underway.
bool replaceBrowserLocation(String url) {
  web.window.location.replace(url);
  return true;
}
