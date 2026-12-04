// lib/widgets/series_rounds_screen.dart
//
// COMPONENT-CONTRACT-PLAN §4 (owner, Sep 24 2026) – A SERIES IN THE MEMORIES
// GALLERY. A repeating event is ONE tile on the wall (MEMORIES-PLAN §5).
// Tapping it opens this: the rounds, big, one after another – swipe through
// them, or jump to one from the row underneath – and tapping a round opens
// THAT round's Memories page, filled from what its reset kept.
//
// Everything here is the memory payload the gallery already reads
// (`archive_memory`): the rounds newest first with their day and headcount,
// and each photograph tagged with the round it was taken in. A round's cover
// is its first photograph; a round with none wears the event's own colour.

import 'package:flutter/material.dart';

import '../services/photo_urls.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

class SeriesRoundsScreen extends StatefulWidget {
  const SeriesRoundsScreen({
    super.key,
    required this.title,
    required this.memory,
    required this.onOpenRound,
    required this.onOpenLive,
  });

  final String title;

  /// The `archive_memory` payload: `rounds` (newest first), `media` (each
  /// with its `round`), `round_label`.
  final Map<String, dynamic> memory;

  /// Open one round's Memories page, by the day it closed on.
  final void Function(String date) onOpenRound;

  /// The event as it is now – the next round's page.
  final VoidCallback onOpenLive;

  @override
  State<SeriesRoundsScreen> createState() => _SeriesRoundsScreenState();
}

class _SeriesRoundsScreenState extends State<SeriesRoundsScreen> {
  late final PageController _pages = PageController(viewportFraction: 0.86);
  int _index = 0;

  /// The rounds that happened, newest first. A called-off round is not a
  /// memory to open, so it is not a tile.
  List<Map<String, dynamic>> get _rounds => [
    for (final r in (widget.memory['rounds'] as List? ?? const []))
      if (r is Map && r['off'] == null && r['date'] != null)
        Map<String, dynamic>.from(r),
  ];

  String get _noun {
    final l = '${widget.memory['round_label'] ?? ''}'.trim();
    return l.isEmpty ? 'Round' : l;
  }

  List<Map> _photosOf(int? round) => [
    for (final m in (widget.memory['media'] as List? ?? const []))
      if (m is Map &&
          m['round'] == round &&
          '${m['kind'] ?? 'image'}' == 'image' &&
          '${m['url'] ?? ''}'.isNotEmpty)
        m,
  ];

  String _day(String? iso) {
    final d = DateTime.tryParse(iso ?? '');
    if (d == null) return '';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return '${days[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rounds = _rounds;
    return MimiScreen(
      title: widget.title,
      body: rounds.isEmpty
          ? Center(
              child: Text(
                'No rounds to look back on yet.',
                style: TextStyle(color: context.house.muted),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                MimiHeading(
                  'Every ${_noun.toLowerCase()} so far',
                  hint: '${rounds.length}',
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 360,
                  child: PageView.builder(
                    key: const ValueKey('series-rounds-pager'),
                    controller: _pages,
                    itemCount: rounds.length,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: _bigTile(rounds[i]),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                MimiHeading('Go to a ${_noun.toLowerCase()}'),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < rounds.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        _chip(rounds, i),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Align(
                  alignment: Alignment.centerLeft,
                  child: MimiLink(
                    label: 'Open the event as it is now',
                    onPressed: widget.onOpenLive,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _chip(List<Map<String, dynamic>> rounds, int i) {
    final r = rounds[i];
    return ChoiceChip(
      label: Text('$_noun ${r['round'] ?? ''} · ${_day('${r['date']}')}'),
      selected: i == _index,
      onSelected: (_) => _pages.animateToPage(
        i,
        duration: MediaQuery.of(context).disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Widget _bigTile(Map<String, dynamic> r) {
    final n = r['round'];
    final photos = _photosOf(n is int ? n : null);
    final count = r['count'];
    final cover = photos.isEmpty
        ? null
        : thumbnailUrl('${photos.first['url']}');
    final label = '$_noun ${n ?? ''}'.trim();
    return Semantics(
      button: true,
      label: '$label, ${_day('${r['date']}')}',
      child: Material(
        color: context.house.circle,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => widget.onOpenRound('${r['date']}'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (cover != null)
                Image.network(
                  cover,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                )
              else
                Center(
                  child: Icon(
                    Icons.photo_library_outlined,
                    size: 48,
                    color: context.house.faint,
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 28, 16, 16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0),
                        Colors.black.withValues(alpha: 0.6),
                      ],
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: MimiType.panelTitle,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          _day('${r['date']}'),
                          if (count is int && count > 0) '$count came',
                          if (photos.isNotEmpty)
                            '${photos.length} photo${photos.length == 1 ? '' : 's'}',
                        ].join(' · '),
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.9),
                          fontSize: MimiType.body,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
