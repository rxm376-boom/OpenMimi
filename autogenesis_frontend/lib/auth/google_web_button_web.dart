import 'package:flutter/widgets.dart';
// The web-only entrypoint exposes renderButton() as a plain top-level
// function, so no platform-interface import and no cast to the plugin type.
import 'package:google_sign_in_web/web_only.dart' as google_web;

/// Google requires that web sign-in be started from a button THEIR SDK draws,
/// so this is not stylable to match the rest of the sheet. The click result
/// does not come back here — it arrives on `authenticationEvents`, which
/// `FederatedSignIn.listenForGoogle` subscribes to.
Widget googleWebButton() {
  // Google allows a fixed set of presentation options and nothing more — no
  // custom colours, no custom copy. Match what we can (pill shape, outline
  // theme, large size, "Continue with" wording) so it reads as one of four
  // peers rather than the odd one out. LayoutBuilder feeds it the real column
  // width; without a minimumWidth it sizes to its label and sits noticeably
  // narrower than the buttons above and below it.
  return LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
      return google_web.renderButton(
        configuration: google_web.GSIButtonConfiguration(
          theme: google_web.GSIButtonTheme.outline,
          size: google_web.GSIButtonSize.large,
          shape: google_web.GSIButtonShape.pill,
          text: google_web.GSIButtonText.continueWith,
          logoAlignment: google_web.GSIButtonLogoAlignment.left,
          minimumWidth: width,
        ),
      );
    },
  );
}
