// WEB (and any non-dart:io platform): browsers have no practical on-device video
// transcoder, so we never compress here — the original bytes upload as-is
// (tus handles reliability). Returning null means "use the original".
Future<String?> compressVideoImpl(String? path, int originalBytes) async =>
    null;
