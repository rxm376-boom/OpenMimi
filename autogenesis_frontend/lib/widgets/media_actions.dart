// THE THREE THINGS YOU CAN DO TO A PICTURE, the same everywhere it opens
// (Sep 16 2026): like it, make it the event's cover (hosts), and save it.
//
// Before this the heart and the cover lived only in the memory view, and
// nothing anywhere could be saved. The event's photos, the memory and the
// album each draw these controls from here, so one picture cannot have a
// heart in one place and none in another.
//
// Each surface supplies the CALLS (the event's own channel for its photos,
// the account's for the memory and the album); this file owns what the person
// sees: an optimistic heart corrected by the server's count, a cover that
// toggles, and a save that says where the file went.

import 'package:flutter/material.dart';

import '../services/funnel_client.dart';
import '../services/media_keep.dart';
import '../snackbar_ext.dart';
import 'mimi_ui.dart';

/// What a surface can do with its media. Every field is optional: a surface
/// that cannot like draws no heart, and so on.
class MediaHooks {
  const MediaHooks({
    this.onLike,
    this.onPin,
    this.downloadUrl,
    this.zipUrl,
    this.album,
    this.buildId,
    this.onReport,
  });

  /// UX-AUDIT-6 M2 – "Ask to take this down", for any picture somebody else
  /// added, for any reason (`reason` is the server's closed word, or null).
  /// Null on success – the picture is then gone for this person at once –
  /// else the words to show. Absent draws no control (hosts take things down
  /// themselves; a surface with no hosts to ask has no one to ask).
  final Future<String?> Function(Map<String, dynamic> item, String? reason)? onReport;

  /// Like or unlike one item. Answers `{likes, liked}` as the server has it,
  /// or null when the call failed.
  final Future<Map<String, dynamic>?> Function(Map<String, dynamic> item, bool liked)? onLike;

  /// Pin one item as the event's cover, or unpin with an empty ref. Answers
  /// the pin the server ended up with (empty for none), or null on failure.
  final Future<String?> Function(Map<String, dynamic> item, String ref)? onPin;

  /// What to fetch to keep a URL: `{url}`, `{pending: true}` for a clip whose
  /// MP4 is still being made, or null. Absent keeps the URL as it is.
  final Future<Map<String, dynamic>?> Function(String url)? downloadUrl;

  /// A browser's one-file download of the whole event, or null.
  final Future<String?> Function()? zipUrl;

  /// The event's name: the photo-library album things are saved into, and
  /// the start of every saved file's name.
  final String? album;

  /// The event, for telemetry (`media_saved`). The album passes none: its
  /// pictures come from many events.
  final int? buildId;
}

/// `media_saved` (Funnel): where a save went and how many landed.
void _trackSaved(MediaHooks hooks, Map<String, dynamic> props) {
  FunnelClient.instance.track('media_saved', buildId: hooks.buildId, props: props);
}

String mediaRef(Map<String, dynamic> item) => item['id']?.toString() ?? '';

bool _keepable(Map<String, dynamic> item) {
  final kind = item['kind']?.toString() ?? 'image';
  return (kind == 'image' || kind == 'video') && (item['url']?.toString() ?? '').isNotEmpty;
}

String _nameFor(Map<String, dynamic> item, String? album, int n) {
  final kind = item['kind']?.toString() ?? 'image';
  final url = item['url']?.toString() ?? '';
  final path = Uri.tryParse(url)?.path ?? '';
  final dot = path.lastIndexOf('.');
  final ext = kind == 'video'
      ? '.mp4'
      : (dot >= 0 && path.length - dot <= 5 ? path.substring(dot).toLowerCase() : '.jpg');
  final base = (album ?? '').trim().isEmpty ? 'Mimi' : album!.trim();
  return '$base ${n.toString().padLeft(3, '0')}$ext';
}

void _say(BuildContext context, String text, {bool error = false}) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBarCapped(
    SnackBar(content: Text(text), backgroundColor: error ? Colors.red : null),
  );
}

/// Resolve what to fetch. `null` with a message said, or the URL.
Future<String?> _resolve(BuildContext context, Map<String, dynamic> item, MediaHooks hooks) async {
  final url = item['url']?.toString() ?? '';
  final resolve = hooks.downloadUrl;
  if (resolve == null) return url;

  final answer = await resolve(url);
  if (answer == null) {
    if (context.mounted) _say(context, "Couldn't save that one – try again.", error: true);
    return null;
  }
  if (answer['pending'] == true) {
    if (context.mounted) {
      _say(context, 'That video is still getting ready to save – try again in a minute.');
    }
    return null;
  }
  return answer['url']?.toString();
}

/// Save ONE picture or clip.
Future<void> saveMedia(BuildContext context, Map<String, dynamic> item, MediaHooks hooks, {int number = 1}) async {
  if (!_keepable(item)) return;
  final kind = item['kind']?.toString() ?? 'image';
  final link = await _resolve(context, item, hooks);
  if (link == null || link.isEmpty) return;

  final err = await keepMediaFile(
    link,
    kind: kind,
    name: _nameFor(item, hooks.album, number),
    album: hooks.album,
  );
  _trackSaved(hooks, {
    'to': err != null ? 'failed' : (keepsToLibrary ? 'library' : 'download'),
    'kind': kind,
    'all': false,
    'count': err == null ? 1 : 0,
  });
  if (!context.mounted) return;
  if (err != null) {
    _say(context, err, error: true);
  } else if (keepsToLibrary) {
    _say(context, 'Saved to your photos.');
  }
}

/// Save EVERYTHING the viewer can see on this event.
///
/// A device saves them one by one into its library, with a running count, so
/// a slow connection shows progress and a failure part-way keeps what landed.
/// A browser has no library, so it gets one zip.
Future<void> saveAllMedia(BuildContext context, List<Map<String, dynamic>> items, MediaHooks hooks) async {
  final keep = items.where(_keepable).toList();
  if (keep.isEmpty) {
    _say(context, 'Nothing to save yet.');
    return;
  }

  if (!keepsToLibrary && hooks.zipUrl != null) {
    final url = await hooks.zipUrl!();
    final started = url != null && await openDownload(url, name: '${hooks.album ?? 'Photos'}.zip');
    _trackSaved(hooks, {'to': started ? 'download' : 'failed', 'all': true, 'count': keep.length});
    if (!started && context.mounted) {
      _say(context, "Couldn't start that download – try again.", error: true);
    }
    return;
  }

  final messenger = ScaffoldMessenger.of(context);
  final progress = ValueNotifier<int>(0);
  final bar = messenger.showSnackBar(
    mimiVoice(
      SnackBar(
        duration: const Duration(hours: 1),
        content: ValueListenableBuilder<int>(
          valueListenable: progress,
          builder: (_, n, __) => Text('Saving ${n + 1 > keep.length ? keep.length : n + 1} of ${keep.length}…'),
        ),
      ),
    ),
  );

  var saved = 0;
  var waiting = 0;
  String? lastError;
  for (var i = 0; i < keep.length; i++) {
    progress.value = i;
    final item = keep[i];
    final kind = item['kind']?.toString() ?? 'image';
    String? link = item['url']?.toString();
    if (hooks.downloadUrl != null) {
      final answer = await hooks.downloadUrl!(link ?? '');
      if (answer?['pending'] == true) {
        waiting++;
        continue;
      }
      link = answer?['url']?.toString();
    }
    if (link == null || link.isEmpty) {
      lastError = "Couldn't save some of them.";
      continue;
    }
    final err = await keepMediaFile(link, kind: kind, name: _nameFor(item, hooks.album, i + 1), album: hooks.album);
    if (err == null) {
      saved++;
    } else {
      lastError = err;
      // Permission refused: every later file would be refused the same way.
      if (err.startsWith('Allow Mimi')) break;
    }
  }

  bar.close();
  _trackSaved(hooks, {
    'to': saved > 0 ? 'library' : 'failed',
    'all': true,
    'count': saved,
    'waiting': waiting,
    'of': keep.length,
  });
  final parts = <String>[
    if (saved > 0) saved == 1 ? 'Saved 1 to your photos.' : 'Saved $saved to your photos.',
    if (waiting > 0) waiting == 1 ? '1 video is still getting ready – try it again in a minute.' : '$waiting videos are still getting ready – try them again in a minute.',
    if (saved == 0 && waiting == 0) lastError ?? "Couldn't save those.",
  ];
  messenger.showSnackBarCapped(
    SnackBar(
      content: Text(parts.join(' ')),
      backgroundColor: saved == 0 && waiting == 0 ? Colors.red : null,
    ),
  );
}

/// THE HEART. Moves under the thumb, then takes the server's count — somebody
/// else may have liked the same picture meanwhile — and goes back if the call
/// failed. Edits the item map in place, so the surface that owns the list sees
/// the same heart when it redraws.
///
/// The count shows only once somebody has liked it: a zero under every
/// photograph reads as a scoreboard nobody is winning.
class MediaHeart extends StatefulWidget {
  const MediaHeart({super.key, required this.item, required this.onLike, this.accent = const Color(0xFFFF6B8A)});

  final Map<String, dynamic> item;
  final Future<Map<String, dynamic>?> Function(Map<String, dynamic> item, bool liked) onLike;
  final Color accent;

  @override
  State<MediaHeart> createState() => _MediaHeartState();
}

class _MediaHeartState extends State<MediaHeart> {
  bool _busy = false;

  Future<void> _toggle() async {
    if (_busy || mediaRef(widget.item).isEmpty) return;
    final item = widget.item;
    final wasLiked = item['liked'] == true;
    final wasCount = (item['likes'] as num?)?.toInt() ?? 0;

    setState(() {
      _busy = true;
      item['liked'] = !wasLiked;
      item['likes'] = wasCount + (wasLiked ? -1 : 1);
    });

    final result = await widget.onLike(item, !wasLiked);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (result == null) {
        item['liked'] = wasLiked;
        item['likes'] = wasCount;
      } else {
        item['liked'] = result['liked'] == true;
        item['likes'] = (result['likes'] as num?)?.toInt() ?? item['likes'];
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final liked = widget.item['liked'] == true;
    final count = (widget.item['likes'] as num?)?.toInt() ?? 0;

    return Semantics(
      button: true,
      label: liked ? 'Unlike' : 'Like',
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: _toggle,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                liked ? Icons.favorite : Icons.favorite_border,
                size: 22,
                color: liked ? widget.accent : Colors.white.withValues(alpha: 0.75),
              ),
              if (count > 0) ...[
                const SizedBox(width: 6),
                Text('$count', style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: MimiType.body)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// THE COVER, for a host: "Make cover" on any picture, "Cover" on the one that
/// is. Tapping the cover again takes the pin off, which gives the event back
/// its automatic face (the most-liked photo, then the first).
class MediaCoverButton extends StatelessWidget {
  const MediaCoverButton({
    super.key,
    required this.pinned,
    required this.onTap,
    this.accent = Colors.white,
  });

  final bool pinned;
  final VoidCallback onTap;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: pinned ? accent : Colors.white.withValues(alpha: 0.75),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined, size: 16),
      label: Text(pinned ? 'Cover' : 'Make cover', style: const TextStyle(fontSize: MimiType.rowLine)),
    );
  }
}

/// UX-AUDIT-6 M2: the reasons a picture can be reported for, in the server's
/// closed vocabulary – "I'm in it" first, because it is the reason the person
/// who most needs this button has.
const List<(String, String)> kPhotoReportReasons = [
  ('in_it', "I'm in it and don't want it here"),
  ('inappropriate', 'Inappropriate'),
  ('harassment', 'Harassment or bullying'),
  ('spam', 'Spam'),
  ('other', 'Something else'),
];

/// Ask why, then ask the hosts. True when the report went; the caller then
/// takes the picture out of what this person sees.
Future<bool> askToTakeDown(BuildContext context, Map<String, dynamic> item, MediaHooks hooks) async {
  final report = hooks.onReport;
  if (report == null) return false;
  final reason = await showDialog<String>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Ask to take this down'),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            "The hosts decide. It's hidden for you now, and nobody is told who asked.",
            style: TextStyle(fontSize: MimiType.body, height: 1.35),
          ),
        ),
        for (final (key, label) in kPhotoReportReasons)
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, key), child: Text(label)),
      ],
    ),
  );
  if (reason == null || !context.mounted) return false;
  final err = await report(item, reason);
  if (!context.mounted) return err == null;
  _say(context, err ?? "Sent to the hosts – it's hidden for you.", error: err != null);
  return err == null;
}

/// The save control for a viewer's top bar: this one, or everything.
class MediaSaveMenu extends StatelessWidget {
  const MediaSaveMenu({
    super.key,
    required this.onSaveOne,
    this.onSaveAll,
    this.allCount = 0,
  });

  final VoidCallback? onSaveOne;
  final VoidCallback? onSaveAll;
  final int allCount;

  @override
  Widget build(BuildContext context) {
    // One thing to save: a plain button, no menu to open first.
    if (onSaveAll == null || allCount < 2) {
      return IconButton(
        tooltip: 'Save',
        icon: const Icon(Icons.download_rounded),
        onPressed: onSaveOne,
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Save',
      icon: const Icon(Icons.download_rounded),
      onSelected: (v) => v == 'all' ? onSaveAll!() : onSaveOne?.call(),
      itemBuilder: (_) => [
        if (onSaveOne != null) const PopupMenuItem(value: 'one', child: Text('Save this one')),
        PopupMenuItem(value: 'all', child: Text('Save all $allCount')),
      ],
    );
  }
}
