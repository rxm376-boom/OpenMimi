import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../config.dart';

/// What a provider flow yields: a signed ID token for the server to verify.
/// Nothing else crosses this boundary — no email, no name, no "is verified"
/// flag. Every one of those is a claim the SERVER reads out of the token after
/// checking the signature, because anything the client asserts is unverifiable.
class FederatedCredential {
  final String provider; // "google" | "apple"
  final String idToken;

  /// The value the provider was asked to embed in the token's `nonce` claim,
  /// echoed to our server so it can confirm the token was minted for THIS
  /// sign-in attempt rather than replayed from an earlier one.
  final String? nonce;

  const FederatedCredential({
    required this.provider,
    required this.idToken,
    this.nonce,
  });
}

/// The user closed the sheet / cancelled. Not an error — callers should fall
/// silent rather than show a failure.
class FederatedSignInCancelled implements Exception {}

/// Sign in with Google / Sign in with Apple.
///
/// This class owns ONLY the provider handshake. It never talks to our backend
/// and never decides who anyone is; it hands a token to `AuthService`, which
/// posts it to `/auth/oauth`, where `Accounts.OAuth` verifies it. Keeping the
/// trust decision on the server is the whole design — a compromised client can
/// obtain a token, but it cannot forge one that passes signature and audience
/// checks.
///
/// ## Google, and why web is shaped differently
/// google_sign_in 7.x split the flow in two. On iOS/Android
/// `authenticate()` opens the native sheet and returns the account. On WEB it
/// throws: Google requires that sign-in be initiated by a button their SDK
/// renders, not by app-provided UI. So web calls `renderButton()` (see
/// `google_web_button_web.dart`) and the result arrives asynchronously on
/// `authenticationEvents`. `listenForGoogle` covers that path; `google()`
/// covers the native one. `supportsAuthenticate()` is the runtime switch.
class FederatedSignIn {
  static bool _googleReady = false;
  static StreamSubscription<GoogleSignInAuthenticationEvent>? _googleSub;

  /// Is federated sign-in configured at all? With no client ids compiled in,
  /// the buttons must not render — a button that always fails is worse than no
  /// button, and the server refuses these tokens anyway (audiences fail closed).
  static bool get googleConfigured => Config.googleClientId.isNotEmpty ||
      Config.googleServerClientId.isNotEmpty;

  static bool get appleConfigured =>
      !kIsWeb || Config.appleServicesId.isNotEmpty;

  static Future<void> ensureGoogleInitialized() async {
    if (_googleReady) return;
    await GoogleSignIn.instance.initialize(
      // Web + iOS identify themselves with their own client id.
      clientId: Config.googleClientId.isEmpty ? null : Config.googleClientId,
      // NATIVE ONLY. serverClientId names the web client as the audience a
      // native app wants its ID token minted for, so one server-side audience
      // covers every platform. The WEB plugin asserts outright on it
      // ("serverClientId is not supported on Web") — on web the page's own
      // client id already IS the audience, so passing it is both meaningless
      // and fatal.
      serverClientId: kIsWeb || Config.googleServerClientId.isEmpty
          ? null
          : Config.googleServerClientId,
    );
    _googleReady = true;
  }

  /// Whether this platform can drive Google sign-in from our own button.
  /// False on web, where the SDK must render it.
  static bool get googleUsesOwnButton =>
      !kIsWeb && GoogleSignIn.instance.supportsAuthenticate();

  /// Native (iOS/Android) Google sign-in.
  static Future<FederatedCredential> google() async {
    await ensureGoogleInitialized();

    if (!GoogleSignIn.instance.supportsAuthenticate()) {
      throw StateError(
        'Google sign-in on this platform must use the SDK-rendered button.',
      );
    }

    try {
      final account = await GoogleSignIn.instance.authenticate();
      final idToken = account.authentication.idToken;

      if (idToken == null || idToken.isEmpty) {
        throw Exception('Google did not return an ID token.');
      }

      return FederatedCredential(provider: 'google', idToken: idToken);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) {
        throw FederatedSignInCancelled();
      }
      rethrow;
    }
  }

  /// Web path: results arrive here after the user clicks the SDK's button.
  /// Idempotent — safe to call from more than one screen.
  static void listenForGoogle(void Function(FederatedCredential) onCredential) {
    _googleSub ??= GoogleSignIn.instance.authenticationEvents.listen((event) {
      if (event is GoogleSignInAuthenticationEventSignIn) {
        final idToken = event.user.authentication.idToken;
        if (idToken != null && idToken.isNotEmpty) {
          onCredential(
            FederatedCredential(provider: 'google', idToken: idToken),
          );
        }
      }
    });
  }

  static Future<void> disposeGoogleListener() async {
    await _googleSub?.cancel();
    _googleSub = null;
  }

  /// Sign in with Apple.
  ///
  /// The nonce is generated raw, hashed with SHA-256, and only the HASH is
  /// given to Apple — Apple echoes that hash into the token's `nonce` claim.
  /// We send the same hash to our server, which checks the two match, so a
  /// token captured from one attempt cannot be replayed into another.
  ///
  /// Worth being straight about the limit: because this client both generates
  /// and echoes the nonce, it binds the token to a SESSION, not to a
  /// server-issued challenge. A server-minted, single-use nonce would be
  /// strictly stronger. The token is still signature- and audience-checked
  /// server-side, which is what actually establishes identity.
  static Future<FederatedCredential> apple() async {
    final rawNonce = _randomNonce();
    final hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();

    try {
      final credential = await SignInWithApple.getAppleIDCredential(
        scopes: const [
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
        nonce: hashedNonce,
        // Native iOS uses the system sheet and needs none of this. Web and
        // Android go through Apple's web flow, which needs the Services ID and
        // a return URL registered against it in the Apple developer portal.
        webAuthenticationOptions: _needsWebFlow
            ? WebAuthenticationOptions(
                clientId: Config.appleServicesId,
                redirectUri: Uri.parse(Config.appleRedirectUri),
              )
            : null,
      );

      final idToken = credential.identityToken;

      if (idToken == null || idToken.isEmpty) {
        throw Exception('Apple did not return an identity token.');
      }

      return FederatedCredential(
        provider: 'apple',
        idToken: idToken,
        nonce: hashedNonce,
      );
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) {
        throw FederatedSignInCancelled();
      }
      rethrow;
    }
  }

  /// Apple's native sheet exists on iOS/macOS only. Everywhere else the
  /// package falls back to the browser flow, which needs the Services ID.
  static bool get _needsWebFlow =>
      kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.iOS &&
          defaultTargetPlatform != TargetPlatform.macOS);

  /// Is the Apple button worth showing? Apple's own availability check covers
  /// the OS-version floor on Apple platforms; elsewhere it depends on the web
  /// flow being configured.
  static Future<bool> appleAvailable() async {
    if (!appleConfigured) return false;
    if (_needsWebFlow) return Config.appleServicesId.isNotEmpty;
    return SignInWithApple.isAvailable();
  }

  static String _randomNonce([int length = 32]) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._';
    final rand = Random.secure();
    return List.generate(length, (_) => chars[rand.nextInt(chars.length)]).join();
  }
}
