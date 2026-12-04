/// KEEPING A PHOTO OR A CLIP — the platform half of "save" (Sep 16 2026).
///
/// One question, answered per platform:
///
///   * A DEVICE with a photo library (iOS, Android, macOS, Windows) puts the
///     file IN it — the place a person looks for a picture from last night —
///     inside an album named after the event.
///   * A BROWSER downloads it. The server sends uploads as attachments
///     (`/files/…?download=1`), so the file lands in Downloads instead of
///     opening in a tab.
///   * Anything else gets the share sheet, which is where a file goes when
///     there is nowhere better.
///
/// The URL handed in is already the thing to keep (see `MediaExport` on the
/// server): an attachment link for an upload, an MP4 for a clip.
library;

export 'media_keep_stub.dart'
    if (dart.library.io) 'media_keep_io.dart'
    if (dart.library.js_interop) 'media_keep_web.dart';
