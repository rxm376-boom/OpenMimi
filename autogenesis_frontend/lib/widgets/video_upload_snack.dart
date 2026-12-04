import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Snackbar content for a background video upload. Driven by a [progress]
/// listenable: a negative value means the "preparing" phase (on-device
/// compression, no byte progress yet — show a spinner), and 0..1 is real upload
/// progress (show a percent + bar). The user can keep working while it runs; the
/// caller closes it and shows a result snackbar when done.
class VideoUploadSnack extends StatelessWidget {
  final ValueListenable<double> progress;
  const VideoUploadSnack({super.key, required this.progress});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      builder: (context, value, _) {
        final preparing = value < 0;
        final pct = (value.clamp(0.0, 1.0) * 100).round();
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // Styled for Mimi's cloud (light surface — see snackbar_ext).
                if (preparing)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: MimiBrand.skyBlue),
                  )
                else
                  Icon(Icons.cloud_upload_outlined,
                      size: 18, color: context.house.muted),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(preparing
                      ? 'Optimizing video…'
                      : 'Uploading video…  $pct%'),
                ),
              ],
            ),
            if (!preparing) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: value.clamp(0.0, 1.0),
                  minHeight: 4,
                  backgroundColor: context.house.soft,
                  color: MimiBrand.skyBlue,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
