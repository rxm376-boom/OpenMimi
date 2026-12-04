// lib/services/tus_video_uploader.dart
//
// Minimal tus 1.0 client for Cloudflare Stream video uploads.
//
// Why tus instead of the one-shot multipart POST: a multipart upload that
// dies at 95% — network blip, the user backgrounds the app and the OS kills
// the socket — starts over from zero (in practice: fails). tus uploads in
// chunks and, after ANY interruption, asks the server where it left off
// (HEAD → Upload-Offset) and resumes from that byte. The retry budget resets
// on every successful chunk, so long uploads survive repeated flaky patches;
// only sustained failure gives up.
//
// Cloudflare Stream specifics honored here:
//   * chunk size must be a multiple of 256 KiB and ≥ 5,242,880 bytes
//     (unless the whole file is smaller) — we use 8 MiB
//   * PATCH with Content-Type: application/offset+octet-stream and the
//     current Upload-Offset; success returns the new offset
//   * 409 = our offset is stale → HEAD to resync, keep going
//
// Deliberate scope: resumes while the Dart isolate is alive (foreground
// return, network recovery). True OS-level background transfer
// (NSURLSession / WorkManager) is a separate project.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'video_byte_source.dart';

class TusVideoUploader {
  // 8 MiB: 32 × 256 KiB, above Stream's 5 MiB minimum, small enough that a
  // retry never re-sends much.
  static const int _chunkSize = 8 * 1024 * 1024;

  // Consecutive failures before giving up (resets on any successful chunk).
  static const int _maxConsecutiveFailures = 8;

  /// Upload [source] to a tus endpoint, one chunk at a time (on native the
  /// source reads each chunk from DISK, so the video never sits whole in
  /// RAM). Returns ok/error; [onProgress] gets the fraction of bytes the
  /// SERVER has confirmed (real progress, not request-buffer progress).
  static Future<({bool ok, String? error})> upload(
    String tusUrl,
    VideoByteSource source, {
    void Function(double fraction)? onProgress,
  }) async {
    final total = source.length;
    if (total == 0) return (ok: false, error: 'empty file');

    int offset = 0;
    int failures = 0;

    while (offset < total) {
      final end = math.min(offset + _chunkSize, total);
      try {
        final req = http.Request('PATCH', Uri.parse(tusUrl))
          ..headers.addAll({
            'Tus-Resumable': '1.0.0',
            'Upload-Offset': '$offset',
            'Content-Type': 'application/offset+octet-stream',
          })
          ..bodyBytes = await source.read(offset, end);

        // Generous per-chunk timeout: 8 MiB on a slow uplink takes minutes,
        // but a HUNG chunk shouldn't stall the whole upload for 30.
        final streamed = await req.send().timeout(const Duration(minutes: 10));
        // Drain the (tiny) response body so the connection is reusable.
        final body = await streamed.stream
            .bytesToString()
            .timeout(const Duration(seconds: 10), onTimeout: () => '');

        if (streamed.statusCode == 204 || streamed.statusCode == 200) {
          offset =
              int.tryParse(streamed.headers['upload-offset'] ?? '') ?? end;
          failures = 0;
          onProgress?.call(offset / total);
        } else if (streamed.statusCode == 409) {
          // Offset mismatch — resync with the server's truth and continue.
          failures++;
          offset = await _serverOffset(tusUrl) ?? offset;
        } else if (streamed.statusCode >= 400 && streamed.statusCode < 500) {
          // Definitive rejection (expired URL, bad request) — retrying the
          // same request can't succeed.
          debugPrint(
              'tus PATCH rejected HTTP ${streamed.statusCode}: ${body.substring(0, body.length.clamp(0, 300))}');
          return (
            ok: false,
            error: 'the video service rejected it (HTTP ${streamed.statusCode})'
          );
        } else {
          failures++;
          debugPrint('tus PATCH HTTP ${streamed.statusCode}, retrying');
        }
      } on TimeoutException {
        failures++;
        debugPrint('tus chunk timed out at offset $offset, resyncing');
        offset = await _serverOffset(tusUrl) ?? offset;
      } catch (e) {
        failures++;
        debugPrint('tus chunk error at offset $offset: $e');
        offset = await _serverOffset(tusUrl) ?? offset;
      }

      if (failures > 0) {
        if (failures >= _maxConsecutiveFailures) {
          return (
            ok: false,
            error: 'the connection kept dropping – check your network and '
                'tap Change video to try again'
          );
        }
        // Exponential backoff, capped at ~30s.
        await Future.delayed(
            Duration(seconds: math.min(1 << failures, 30)));
      }
    }

    onProgress?.call(1.0);
    return (ok: true, error: null);
  }

  /// Ask the server how many bytes it has (tus HEAD). Null if unreachable.
  static Future<int?> _serverOffset(String tusUrl) async {
    try {
      final resp = await http.head(
        Uri.parse(tusUrl),
        headers: {'Tus-Resumable': '1.0.0'},
      ).timeout(const Duration(seconds: 20));
      if (resp.statusCode == 200) {
        return int.tryParse(resp.headers['upload-offset'] ?? '');
      }
    } catch (e) {
      debugPrint('tus HEAD failed: $e');
    }
    return null;
  }
}
