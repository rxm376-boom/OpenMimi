// lib/widgets/make_it_yours/panel_background.dart
//
// THE BACKGROUND, in Make it yours → Look (COVER-PLAN §2, owner Sep 28 2026).
//
// What is behind the whole page, and how it shows. It offered subtle / vivid
// / off only once a SEPARATE photo was added; with the cover behind the page
// – the ordinary case – it showed "ground on / flat page", as if the cover
// were the drawn background, and nothing said the cover was there. Make it
// yours is edit mode, and its job is the host's full control of the page, so:
//
//   * WHAT: Your cover, Your photo, The drawing, or A flat colour – said in
//     words, and lit from what the page actually wears (the server's ground);
//   * STRENGTH: a slider from a hint of the picture to the full picture (the
//     platform keeps a floor so the page's text reads – `PageGround.washFor`);
//     on the drawing, how strongly it shows;
//   * BLUR: a slider from sharp to very soft, on a picture;
//   * moving / still, as before.
//
// subtle and vivid are positions on the Strength slider now, and "off" /
// "flat page" is A flat colour. Every tap stages into the draft; a slider
// shows on the page as it moves and is staged when the host lets go.

import 'package:flutter/material.dart';

import '../../renderer/design_tokens.dart';
import '../../services/build_channel_service.dart';
import '../../services/funnel_client.dart';
import '../event_panel.dart';
import '../mimi_ui.dart';
import '../motif_background.dart';
import '../page_artwork.dart';
import '../picture_picker.dart';

class PanelBackground extends StatefulWidget {
  const PanelBackground({super.key, required this.svc, required this.onPickPhoto});

  final BuildChannelService svc;

  /// The event screen's own picker, for an uploaded photo.
  final Future<String?> Function() onPickPhoto;

  @override
  State<PanelBackground> createState() => _PanelBackgroundState();
}

class _PanelBackgroundState extends State<PanelBackground> {
  // A slider being dragged: its value, until the draft has it.
  double? _dragStrength;
  double? _dragBlur;

  Map<String, dynamic> get _theme =>
      widget.svc.ast?['theme'] is Map ? Map<String, dynamic>.from(widget.svc.ast!['theme'] as Map) : <String, dynamic>{};

  String _cur(String k) => '${_theme[k] ?? ''}';

  void _track(String what, Object value) => FunnelClient.instance.track(
        'background_set',
        buildId: widget.svc.buildId,
        props: {'what': what, 'value': value, 'door': 'make_it_yours'},
      );

  /// The cover, when it can stand behind the page: a still picture. A GIF is
  /// a fine banner and a bad room (`Ground.still_cover/1`).
  String? get _stillCover {
    final url = eventCoverImage(widget.svc.build);
    if (url == null) return null;
    final lower = url.toLowerCase().split('?').first;
    if (lower.endsWith('.gif') || coverNeedsGiphyMark(url)) return null;
    return url;
  }

  /// What the page wears now – read off the ground the server worked out, so
  /// the lit chip is always what is on the page.
  String _source() {
    final g = eventGroundMap(widget.svc.build);
    if (g == null) return 'flat';
    if (g['kind'] == 'art') return 'art';
    final photo = _cur('background_image');
    if (photo.isNotEmpty && g['url'] == photo) return 'photo';
    return 'cover';
  }

  /// A source chosen: staged, with the flat page switched off if it was on.
  void _choose(String source, [Map<String, dynamic> extra = const {}]) {
    final off = _cur('background_treatment') == 'none';
    widget.svc.draftTheme({
      'background_source': source,
      if (off) 'background_treatment': 'vivid',
      ...extra,
    });
    _track('source', source);
  }

  Future<void> _pickPhoto() async {
    String? picked;
    final result = await showPicturePicker(
      context,
      svc: widget.svc,
      door: 'background',
      onBackground: (url) => picked = url,
    );
    if (!mounted) return;
    final url = switch (result) {
      PicturePickerResult.picked => picked,
      PicturePickerResult.upload => await widget.onPickPhoto(),
      null => null,
    };
    if (url != null && url.isNotEmpty) _choose('photo', {'background_image': url});
  }

  @override
  Widget build(BuildContext context) {
    final panel = EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final source = _source();
        final cover = _stillCover;
        final photo = _cur('background_image');
        final picture = source == 'cover' || source == 'photo';
        final ground = eventGroundMap(widget.svc.build) ?? const {};

        // Where the sliders stand: the host's own values, else what the page
        // shows without them (the treatment's strength, the ground's blur).
        final setStrength = ground['strength'];
        final strength = _dragStrength ??
            (setStrength is num
                ? setStrength.toDouble()
                : source == 'art'
                    ? 1.0
                    : (ground['treatment'] == 'tint' ? 0.11 : 0.78));
        final setBlur = ground['blur_level'];
        final blur = _dragBlur ?? (setBlur is num ? setBlur.toDouble() : PageGround.blurFor(ground) / 40);

        Widget chip(String value, String label, VoidCallback onTap) => Padding(
              padding: const EdgeInsets.only(right: 6, bottom: 6),
              child: ChoiceChip(
                label: Text(label),
                selected: source == value,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onTap(),
              ),
            );

        Widget label(String text) => Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 2),
              child: Text(
                text,
                style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w600, color: panel.textMuted),
              ),
            );

        Widget slider({
          required String what,
          required double value,
          required String low,
          required String high,
          required ValueChanged<double> onDrag,
          required ValueChanged<double> onDone,
        }) =>
            Row(
              children: [
                Text(low, style: TextStyle(fontSize: MimiType.caption, color: panel.textMuted)),
                Expanded(
                  child: Slider(
                    value: value.clamp(0.0, 1.0),
                    onChanged: onDrag,
                    onChangeEnd: onDone,
                    semanticFormatterCallback: (v) => '$what ${(v * 100).round()}%',
                  ),
                ),
                Text(high, style: TextStyle(fontSize: MimiType.caption, color: panel.textMuted)),
              ],
            );

        final said = switch (source) {
          'cover' => 'Your cover, blurred, behind the whole page. Choose how much of it shows and how soft it is.',
          'photo' => 'Your photo behind the whole page. Choose how much of it shows and how soft it is.',
          'art' => "A drawing in the event's colours behind the whole page.",
          _ => "A plain page in the event's colour.",
        };

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(said, style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: panel.textMuted)),
            label("What's behind the page"),
            Wrap(
              children: [
                if (cover != null) chip('cover', 'Your cover', () => _choose('cover')),
                if (photo.isNotEmpty)
                  chip('photo', 'Your photo', () => _choose('photo'))
                else
                  chip('photo', 'A photo…', _pickPhoto),
                chip('art', 'The drawing', () => _choose('art')),
                chip('flat', 'A flat colour', () {
                  widget.svc.draftTheme({'background_treatment': 'none'});
                  _track('source', 'flat');
                }),
              ],
            ),
            if (photo.isNotEmpty)
              Wrap(
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
                    label: const Text('Change photo'),
                    onPressed: _pickPhoto,
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.close, size: 14),
                    label: const Text('Remove photo'),
                    onPressed: () {
                      widget.svc.draftTheme({
                        'background_image': '',
                        if (_cur('background_source') == 'photo') 'background_source': '',
                      });
                      _track('source', 'photo_removed');
                    },
                  ),
                ],
              ),
            if (source != 'flat') ...[
              label(picture ? 'How much of it shows' : 'How strongly the drawing shows'),
              slider(
                what: 'Strength',
                value: strength,
                low: 'A hint',
                high: picture ? 'Full picture' : 'Full',
                onDrag: (v) {
                  setState(() => _dragStrength = v);
                  widget.svc.previewGround({'strength': v});
                },
                onDone: (v) {
                  final value = double.parse(v.toStringAsFixed(2));
                  widget.svc.draftTheme({'background_strength': value}).whenComplete(() {
                    if (mounted) setState(() => _dragStrength = null);
                  });
                  _track('strength', value);
                },
              ),
            ],
            if (picture) ...[
              label('Blur'),
              slider(
                what: 'Blur',
                value: blur,
                low: 'Sharp',
                high: 'Very soft',
                onDrag: (v) {
                  setState(() => _dragBlur = v);
                  widget.svc.previewGround({'blur_level': v});
                },
                onDone: (v) {
                  final value = double.parse(v.toStringAsFixed(2));
                  widget.svc.draftTheme({'background_blur': value}).whenComplete(() {
                    if (mounted) setState(() => _dragBlur = null);
                  });
                  _track('blur', value);
                },
              ),
            ],
            label('Movement'),
            Wrap(
              children: [
                for (final (value, text) in const [('on', 'Moving'), ('off', 'Still')])
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: ChoiceChip(
                      label: Text(text),
                      selected: (_cur('motion').isEmpty ? 'on' : _cur('motion')) == value,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => widget.svc.draftTheme({'motion': value}),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}
