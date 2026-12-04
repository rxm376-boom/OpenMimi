/// No file system and no browser: nothing can be kept here.
library;

/// True where "save" puts the file in the device's photo library, one by one;
/// false where the whole event is better handed over as one download.
const bool keepsToLibrary = false;

/// Keep one file. Null on success, or the sentence to show.
Future<String?> keepMediaFile(
  String url, {
  required String kind,
  required String name,
  String? album,
}) async =>
    "Saving isn't available here.";

/// Hand the browser a download link (the whole event's zip).
Future<bool> openDownload(String url, {String? name}) async => false;
