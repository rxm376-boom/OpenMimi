// Non-web platforms (Android/iOS/desktop): there's no address bar to clean, so
// this is a no-op. The web build swaps in clear_url_web.dart via the conditional
// import in auth_state.dart, keeping package:web out of native builds.
void clearUrlToken([String path = '/']) {}

void rememberAgentSignInReturn(String email) {}
String? takeAgentSignInReturn(String email) => null;

void notifyEmailSignIn() {}
