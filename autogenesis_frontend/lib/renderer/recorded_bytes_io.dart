import 'dart:io';

/// Native (Android/iOS/desktop): the `record` package writes to a file path, so
/// read the bytes straight off disk.
Future<List<int>> readRecordingBytes(String pathOrUrl) async {
  return await File(pathOrUrl).readAsBytes();
}
