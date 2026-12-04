part of '../ast_renderer.dart';

// Chart, stat, timeline, definition list, chips, list row.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _ChartListBuilders on _RenderNode {

  /// Which views this data can honestly support.
  ///
  /// The rule is that an offered view must not lie. A pie of values that can go
  /// negative has no meaning; a pie of forty categories is unreadable; a scatter
  /// of points with no x/y is just a worse line chart. Those aren't offered and
  /// then rendered badly — they're absent from the switcher, so the only views a
  /// viewer can reach are the ones that tell the truth about the numbers.
  List<String> _chartViews(List<Map> points, int seriesCount) {
    // Multi-series: only the views that can show more than one series at once.
    if (seriesCount > 1) return const ['bar', 'line', 'area'];

    final views = <String>['bar', 'hbar', 'line', 'area'];

    final anyNegative = points.any((p) => (_optDouble(p['value']) ?? 0) < 0);
    if (!anyNegative && points.length <= 12) {
      views.addAll(const ['donut', 'pie']);
    }

    if (points.any(
      (p) => _optDouble(p['x']) != null && _optDouble(p['y']) != null,
    )) {
      views.add('scatter');
    }
    return views;
  }

  /// The view switcher — a compact icon segmented control, spreadsheet-style.
  /// Only rendered when there is more than one honest view to switch to.
  Widget _chartSwitcher(
    BuildContext context,
    List<String> views,
    String current,
    String slot,
  ) {
    final tok = t(context);
    return Container(
      padding: EdgeInsets.all(tok.space('xtight')),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final v in views)
            Tooltip(
              message: _RenderNode._chartViewLabels[v] ?? v,
              child: Semantics(
                button: true,
                selected: v == current,
                label: '${_RenderNode._chartViewLabels[v] ?? v} view',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => ephemeral.set(slot, v),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: EdgeInsets.symmetric(
                      horizontal: tok.space('tight'),
                      vertical: tok.space('xtight'),
                    ),
                    decoration: BoxDecoration(
                      color: v == current ? tok.surface : Colors.transparent,
                      borderRadius: tok.brFor('control'),
                    ),
                    child: Icon(
                      _RenderNode._chartViewIcons[v] ?? Icons.bar_chart,
                      size: 16,
                      color: v == current ? tok.accentInk : tok.textMuted,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Legend as an ALIGNED GRID, not a ragged Wrap.
  ///
  /// A Wrap packs entries by measured width, so a six-category legend breaks
  /// into rows whose swatches never line up and whose values land at a
  /// different x on every line — the eye has to re-find the column on each row,
  /// which is exactly what a legend exists to avoid. Laying entries into
  /// equal-width cells gives swatch, label and value one column each.
  ///
  /// Entries are {label: String, color: Color, value: String?}.
  Widget _chartLegend(
    BuildContext context,
    List<Map<String, dynamic>> entries, {
    int? forceColumns,
  }) {
    final tok = t(context);
    if (entries.isEmpty) return const SizedBox.shrink();

    Widget cell(Map<String, dynamic> e) {
      final value = e['value'] as String?;
      return Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: e['color'] as Color,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          SizedBox(width: tok.space('xtight')),
          Expanded(
            child: Text(
              e['label'] as String,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          ),
          if (value != null) ...[
            SizedBox(width: tok.space('tight')),
            Text(value, style: tok.bodyStyle('sm', weight: 'semibold')),
          ],
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        final maxW = c.maxWidth.isFinite ? c.maxWidth : 320.0;
        // ~170px is the narrowest a swatch + label + value stays readable.
        final int columns = forceColumns ?? (maxW ~/ 170).clamp(1, 3).toInt();
        final rows = <Widget>[];
        for (var i = 0; i < entries.length; i += columns) {
          final slice = entries.skip(i).take(columns).toList();
          rows.add(
            Padding(
              padding: EdgeInsets.only(bottom: tok.space('xtight')),
              child: Row(
                children: [
                  for (var j = 0; j < columns; j++) ...[
                    if (j > 0) SizedBox(width: tok.space('normal')),
                    Expanded(
                      child: j < slice.length
                          ? cell(slice[j])
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: rows,
        );
      },
    );
  }

  Widget _chart(BuildContext context) {
    final tok = t(context);
    final height = _optDouble(node['height']) ?? 220;
    final tone = node['tone'] as String? ?? 'accent';
    final color = tok.toneColor(tone);

    double valOf(Map p) => _optDouble(p['value']) ?? 0;
    String labOf(Map p) => StateResolver.resolveString(p['label'], state);
    // Tooltip number: drop the ".0" on whole numbers, keep one decimal otherwise.
    String chartNum(double v) =>
        v % 1 == 0 ? v.toInt().toString() : v.toStringAsFixed(1);

    // Either an inline aggregation (`source` + group_by/bucket) or the classic
    // data_source binding to a pre-aggregated derived key.
    final points = _seriesRows();

    // Multi-series: "series" is a list of {label, data_source|source, tone}.
    // Aligned by LABEL where labels exist (see below), else by index.
    final seriesSpec = node['series'];
    final series = <Map<String, dynamic>>[
      if (seriesSpec is List)
        for (final s in seriesSpec.whereType<Map>())
          {
            'label': StateResolver.resolveString(s['label'], state),
            'color': tok.toneColor(s['tone'] as String? ?? 'accent'),
            // Each series takes the same two shapes as the node itself: an
            // inline aggregation, or a pre-aggregated data_source. Without this
            // a two-line comparison chart ("mine vs the club") still needed a
            // derived key per line, which is where the single-use keys came
            // from in the first place.
            'points':
                (s['source'] != null ? _seriesSource(s) : null) ??
                StateResolver.resolveList(
                  s['data_source'],
                  state,
                ).whereType<Map>().toList(),
          },
    ];

    // ALIGN BY LABEL, NOT BY INDEX.
    //
    // Series used to be zipped positionally: point 0 of "Earned" was drawn
    // against point 0 of "Spent". That only holds when every series has the
    // same categories in the same order — true for two hand-built derived keys
    // over identical buckets, and FALSE the moment either series is a grouped
    // aggregation, because a group with no rows simply isn't there. Ava earns
    // and spends, Ben only earns: "Spent" has one point, and Ben's spending
    // gets drawn under Ava's name. A chart that mislabels whose number is whose
    // is worse than no chart, and it reports nothing.
    //
    // So: when every point in every series carries a label, build the axis as
    // the first-seen UNION of labels and re-key each series onto it, filling
    // absent categories with 0 — which is also the honest reading ("Ben spent
    // nothing"). Index alignment stays for label-less numeric series.
    if (series.length > 1) {
      final labelled = series.every(
        (s) => (s['points'] as List).every(
          (p) => p is Map && '${p['label'] ?? ''}'.isNotEmpty,
        ),
      );
      if (labelled) {
        final axisLabels = <String>[];
        for (final s in series) {
          for (final p in (s['points'] as List).cast<Map>()) {
            final l = '${p['label']}';
            if (!axisLabels.contains(l)) axisLabels.add(l);
          }
        }
        for (final s in series) {
          final byLabel = <String, Map>{
            for (final p in (s['points'] as List).cast<Map>()) '${p['label']}': p,
          };
          s['points'] = [
            for (final l in axisLabels)
              byLabel[l] ?? <String, dynamic>{'label': l, 'value': 0},
          ];
        }
      }
    }

    final multi = series.isNotEmpty;
    final axis = multi
        ? (series.first['points'] as List).cast<Map>()
        : points;

    if (axis.isEmpty) {
      final e = _inlineEmpty(context, node['empty']);
      if (e != null) return e;
    }

    // Drill-down: tapping a bar/slice/point fires the action with that datum,
    // so a chart can filter a dashboard or open a detail view.
    final actionId = node['action_id'] as String?;
    void drill(int i) {
      if (actionId == null || i < 0 || i >= axis.length) return;
      onAction?.call(actionId, {
        'label': labOf(axis[i]),
        'value': valOf(axis[i]),
      });
    }

    // VIEW SELECTION. `variant` is the author's starting view; the ephemeral
    // slot is the viewer's. A stored view that the data no longer supports
    // (categories grew past a readable pie, a value went negative) falls back
    // rather than rendering a chart that lies.
    final views = _chartViews(axis, multi ? series.length : 1);
    final declared = node['variant'] as String? ?? 'line';
    final initial = views.contains(declared) ? declared : views.first;
    final slot = '$path#chartview';
    var view = ephemeral.get<String>(slot, initial);
    if (!views.contains(view)) view = initial;

    // ---- bodies -----------------------------------------------------------

    Widget emptyBody() => Center(
      child: Text('No data', style: tok.bodyStyle('sm', color: tok.textFaint)),
    );

    Widget multiBody() {
      if (view == 'bar') {
        // "stacked": true → one rod per group split into colored segments;
        // otherwise grouped (clustered) bars side by side.
        final stacked = node['stacked'] == true;
        double seriesVal(Map s, int i) {
          final pts = s['points'] as List;
          return i < pts.length ? valOf(pts[i] as Map) : 0;
        }

        return BarChart(
          BarChartData(
            alignment: BarChartAlignment.spaceAround,
            borderData: FlBorderData(show: false),
            gridData: _chartGrid(tok),
            titlesData: _axisTitles(context, axis, labOf),
            barTouchData: BarTouchData(
              touchTooltipData: BarTouchTooltipData(
                getTooltipColor: (_) => const Color(0xFF1F2937),
                tooltipRoundedRadius: 8,
                getTooltipItem: (group, _, rod, __) {
                  final i = group.x.toInt();
                  final label = (i >= 0 && i < axis.length)
                      ? labOf(axis[i])
                      : '';
                  return BarTooltipItem(
                    label.isEmpty ? '' : '$label\n',
                    const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                    children: [
                      TextSpan(
                        text: chartNum(rod.toY),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            barGroups: [
              for (var i = 0; i < axis.length; i++)
                BarChartGroupData(
                  x: i,
                  barRods: stacked
                      ? [
                          () {
                            var from = 0.0;
                            final items = <BarChartRodStackItem>[];
                            for (final s in series) {
                              final v = seriesVal(s, i);
                              items.add(
                                BarChartRodStackItem(
                                  from,
                                  from + v,
                                  s['color'] as Color,
                                ),
                              );
                              from += v;
                            }
                            return BarChartRodData(
                              toY: from,
                              rodStackItems: items,
                              width: 16,
                              borderRadius: BorderRadius.circular(3),
                            );
                          }(),
                        ]
                      : [
                          for (final s in series)
                            BarChartRodData(
                              toY: seriesVal(s, i),
                              color: s['color'] as Color,
                              width: 10,
                              borderRadius: BorderRadius.circular(3),
                            ),
                        ],
                ),
            ],
          ),
        );
      }

      return LineChart(
        LineChartData(
          borderData: FlBorderData(show: false),
          gridData: _chartGrid(tok),
          titlesData: _axisTitles(context, axis, labOf),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (_) => const Color(0xFF1F2937),
              tooltipRoundedRadius: 8,
              getTooltipItems: (spots) => [
                for (final s in spots)
                  LineTooltipItem(
                    chartNum(s.y),
                    TextStyle(
                      color: s.bar.color ?? Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
              ],
            ),
          ),
          lineBarsData: [
            for (final s in series)
              LineChartBarData(
                isCurved: true,
                color: s['color'] as Color,
                barWidth: 3,
                dotData: const FlDotData(show: false),
                belowBarData: BarAreaData(
                  show: view == 'area',
                  color: (s['color'] as Color).withOpacity(0.12),
                ),
                spots: [
                  for (var i = 0; i < (s['points'] as List).length; i++)
                    FlSpot(
                      i.toDouble(),
                      valOf((s['points'] as List)[i] as Map),
                    ),
                ],
              ),
          ],
        ),
      );
    }

    // Horizontal bars — best for ranked categories with long labels. fl_chart
    // has no native horizontal mode, so this is a lightweight custom widget,
    // sized to its content (not the fixed chart-canvas height).
    Widget hbarBody() {
      final maxV = points.fold<double>(
        0,
        (m, p) => valOf(p) > m ? valOf(p) : m,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < points.length; i++)
            Padding(
              padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
              child: Row(
                children: [
                  SizedBox(
                    width: 88,
                    child: Text(
                      labOf(points[i]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tok.bodyStyle('sm', color: tok.textMuted),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      onTap: () => drill(i),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: maxV > 0 ? valOf(points[i]) / maxV : 0,
                          minHeight: 18,
                          backgroundColor: tok.surfaceInset,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            tok.chartColor(i),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: tok.space('snug')),
                  Text(
                    chartNum(valOf(points[i])),
                    style: tok.bodyStyle('sm', weight: 'semibold'),
                  ),
                ],
              ),
            ),
        ],
      );
    }

    Widget singleBody() {
      switch (view) {
        case 'pie':
        case 'donut':
          final total = points.fold<double>(0, (s, p) => s + valOf(p));
          final isDonut = view == 'donut';
          final pie = PieChart(
            PieChartData(
              sectionsSpace: 2,
              // Donut = a bigger center hole (and a thinner ring) than pie.
              centerSpaceRadius: isDonut ? 58 : 36,
              pieTouchData: actionId == null
                  ? null
                  : PieTouchData(
                      touchCallback: (event, resp) {
                        if (event is FlTapUpEvent &&
                            resp?.touchedSection != null) {
                          drill(resp!.touchedSection!.touchedSectionIndex);
                        }
                      },
                    ),
              sections: [
                for (var i = 0; i < points.length; i++)
                  PieChartSectionData(
                    value: valOf(points[i]),
                    title: total > 0
                        ? '${(valOf(points[i]) / total * 100).round()}%'
                        : '',
                    color: tok.chartColor(i),
                    radius: isDonut ? 42 : 56,
                    titleStyle: tok.bodyStyle('sm', color: tok.onAccent),
                  ),
              ],
            ),
          );
          // Donut shows the running total in the hole.
          return isDonut
              ? Stack(
                  alignment: Alignment.center,
                  children: [
                    pie,
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(chartNum(total), style: tok.headingStyle('h3')),
                        Text(
                          'total',
                          style: tok.bodyStyle('sm', color: tok.textMuted),
                        ),
                      ],
                    ),
                  ],
                )
              : pie;

        case 'bar':
          return BarChart(
            BarChartData(
              alignment: BarChartAlignment.spaceAround,
              borderData: FlBorderData(show: false),
              gridData: _chartGrid(tok),
              titlesData: _axisTitles(context, points, labOf),
              extraLinesData: _targetLine(context),
              barTouchData: BarTouchData(
                touchCallback: actionId == null
                    ? null
                    : (event, resp) {
                        if (event is FlTapUpEvent && resp?.spot != null) {
                          drill(resp!.spot!.touchedBarGroupIndex);
                        }
                      },
                touchTooltipData: BarTouchTooltipData(
                  getTooltipColor: (_) => const Color(0xFF1F2937),
                  tooltipRoundedRadius: 8,
                  getTooltipItem: (group, _, rod, __) {
                    final i = group.x.toInt();
                    final label = (i >= 0 && i < points.length)
                        ? labOf(points[i])
                        : '';
                    return BarTooltipItem(
                      label.isEmpty ? '' : '$label\n',
                      const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                      children: [
                        TextSpan(
                          text: chartNum(rod.toY),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              barGroups: [
                for (var i = 0; i < points.length; i++)
                  BarChartGroupData(
                    x: i,
                    barRods: [
                      BarChartRodData(
                        toY: valOf(points[i]),
                        color: color,
                        width: 14,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ],
                  ),
              ],
            ),
          );

        case 'scatter':
          // Correlation plot. Each point may carry numeric "x" and "y"; falls
          // back to index for x and "value" for y.
          return ScatterChart(
            ScatterChartData(
              scatterSpots: [
                for (var i = 0; i < points.length; i++)
                  ScatterSpot(
                    _optDouble(points[i]['x']) ?? i.toDouble(),
                    _optDouble(points[i]['y']) ?? valOf(points[i]),
                  ),
              ],
              borderData: FlBorderData(show: false),
              gridData: _chartGrid(tok),
              scatterTouchData: ScatterTouchData(
                enabled: true,
                touchTooltipData: ScatterTouchTooltipData(
                  getTooltipColor: (_) => const Color(0xFF1F2937),
                  getTooltipItems: (spot) => ScatterTooltipItem(
                    '${_axisNum(spot.x)}, ${_axisNum(spot.y)}',
                    textStyle: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
              titlesData: const FlTitlesData(
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                rightTitles: AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
              ),
            ),
          );

        case 'area':
        case 'line':
        default:
          final spots = [
            for (var i = 0; i < points.length; i++)
              FlSpot(i.toDouble(), valOf(points[i])),
          ];
          return LineChart(
            LineChartData(
              borderData: FlBorderData(show: false),
              gridData: _chartGrid(tok),
              titlesData: _axisTitles(context, points, labOf),
              extraLinesData: _targetLine(context),
              lineTouchData: LineTouchData(
                touchCallback: actionId == null
                    ? null
                    : (event, resp) {
                        if (event is FlTapUpEvent &&
                            resp?.lineBarSpots != null &&
                            resp!.lineBarSpots!.isNotEmpty) {
                          drill(resp.lineBarSpots!.first.spotIndex);
                        }
                      },
                touchTooltipData: LineTouchTooltipData(
                  getTooltipColor: (_) => const Color(0xFF1F2937),
                  tooltipRoundedRadius: 8,
                  // Value only — the x-axis already shows the date, so repeating
                  // it in the tooltip is noise.
                  getTooltipItems: (spots) => [
                    for (final s in spots)
                      LineTooltipItem(
                        chartNum(s.y),
                        const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
              lineBarsData: [
                LineChartBarData(
                  spots: spots,
                  isCurved: true,
                  color: color,
                  barWidth: 3,
                  dotData: const FlDotData(show: false),
                  belowBarData: BarAreaData(
                    show: view == 'area',
                    color: color.withOpacity(0.15),
                  ),
                ),
              ],
            ),
          );
      }
    }

    // ---- assembly ---------------------------------------------------------

    final bool partToWhole = !multi && (view == 'pie' || view == 'donut');
    final bool contentSized = !multi && view == 'hbar';

    final Widget body = axis.isEmpty
        ? SizedBox(height: height, child: emptyBody())
        : contentSized
        ? hbarBody()
        : SizedBox(
            height: height,
            child: multi ? multiBody() : singleBody(),
          );

    // Legend entries. Series get label↔color; slices additionally carry their
    // value, because a percentage on the slice doesn't tell you the count.
    final List<Map<String, dynamic>> legendEntries = multi
        ? [
            for (final s in series)
              {'label': s['label'] as String, 'color': s['color'] as Color},
          ]
        : partToWhole
        ? [
            for (var i = 0; i < points.length; i++)
              {
                'label': labOf(points[i]),
                'color': tok.chartColor(i),
                'value': chartNum(valOf(points[i])),
              },
          ]
        : const [];

    Widget content;
    if (legendEntries.isEmpty || axis.isEmpty) {
      content = body;
    } else if (partToWhole) {
      // Part-to-whole: the legend IS the reading key for the slices, so it sits
      // BESIDE them when there's room and under them when there isn't. It used
      // to be crammed into the header row, where six categories ragged-wrapped
      // into three unaligned lines above the chart.
      content = LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth.isFinite && c.maxWidth >= 520;
          if (!wide) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                body,
                SizedBox(height: tok.space('snug')),
                _chartLegend(context, legendEntries),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: body),
              SizedBox(width: tok.space('relaxed')),
              SizedBox(
                width: 220,
                child: _chartLegend(context, legendEntries, forceColumns: 1),
              ),
            ],
          );
        },
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          body,
          SizedBox(height: tok.space('snug')),
          _chartLegend(context, legendEntries),
        ],
      );
    }

    final title = node['title'];
    final showSwitcher = views.length > 1 && axis.isNotEmpty;

    return _finiteWidth(
      context,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null || showSwitcher) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (title != null)
                  Expanded(
                    child: Text(
                      StateResolver.resolveString(title, state),
                      style: tok.headingStyle('h3'),
                    ),
                  )
                else
                  const Spacer(),
                if (showSwitcher) ...[
                  SizedBox(width: tok.space('snug')),
                  _chartSwitcher(context, views, view, slot),
                ],
              ],
            ),
            SizedBox(height: tok.space('snug')),
          ],
          content,
        ],
      ),
    );
  }

  // Bottom-axis labels shared by line/bar.
  // Subtle horizontal gridlines so values are readable against the plot.
  FlGridData _chartGrid(DesignTokens tok) => FlGridData(
    show: true,
    drawVerticalLine: false,
    getDrawingHorizontalLine: (value) =>
        FlLine(color: tok.hairline, strokeWidth: 1),
  );

  // Optional reference/target line: node["target"] (a number) draws a dashed
  // horizontal goal line; node["target_label"] labels it. Empty when no target.
  ExtraLinesData _targetLine(BuildContext context) {
    final tgt = _optDouble(node['target']);
    if (tgt == null) return ExtraLinesData();
    final tok = t(context);
    final lbl = StateResolver.resolveString(node['target_label'], state);
    return ExtraLinesData(
      horizontalLines: [
        HorizontalLine(
          y: tgt,
          color: tok.toneColor('warning'),
          strokeWidth: 1.5,
          dashArray: const [6, 4],
          label: HorizontalLineLabel(
            show: lbl.isNotEmpty,
            alignment: Alignment.topRight,
            style: tok.bodyStyle('sm', color: tok.toneInk('warning')),
            labelResolver: (_) => lbl,
          ),
        ),
      ],
    );
  }

  // Compact axis/tooltip number: 1.2k, 3M, 42, 4.5.
  String _axisNum(num v) {
    final a = v.abs();
    if (a >= 1000000) {
      return '${(v / 1000000).toStringAsFixed(a % 1000000 == 0 ? 0 : 1)}M';
    }
    if (a >= 1000)
      return '${(v / 1000).toStringAsFixed(a % 1000 == 0 ? 0 : 1)}k';
    return v == v.truncate() ? v.truncate().toString() : v.toStringAsFixed(1);
  }

  FlTitlesData _axisTitles(
    BuildContext context,
    List<Map> points,
    String Function(Map) labOf,
  ) {
    final tok = t(context);
    return FlTitlesData(
      // Left value axis — gives charts a readable scale (analytical, not toy).
      leftTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 34,
          getTitlesWidget: (value, meta) {
            // Skip the topmost gridline label so it doesn't clip the edge.
            if (value >= meta.max) return const SizedBox.shrink();
            return Padding(
              padding: EdgeInsets.only(right: tok.space('xtight')),
              child: Text(
                _axisNum(value),
                style: tok.bodyStyle('sm', color: tok.textFaint),
              ),
            );
          },
        ),
      ),
      topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
      bottomTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 28,
          // interval:1 + integer guard so each category label shows ONCE (not
          // repeated at fractional x). Thin out to ~6 labels max so dense
          // series (weeks/days) don't overlap into mush.
          interval: 1,
          getTitlesWidget: (value, meta) {
            if (value % 1 != 0) return const SizedBox.shrink();
            final i = value.toInt();
            if (i < 0 || i >= points.length) return const SizedBox.shrink();
            final step = (points.length / 6).ceil().clamp(1, 9999);
            if (i % step != 0) return const SizedBox.shrink();
            return Padding(
              padding: EdgeInsets.only(top: tok.space('xtight')),
              child: Text(
                labOf(points[i]),
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
            );
          },
        ),
      ),
    );
  }

  // ==========================================================================
  // STAT — value + optional delta (↑/↓ tinted) + optional caption
  // ==========================================================================
  Widget _stat(BuildContext context) {
    final tok = t(context);
    final label = node['label'];
    final value = node['value'];
    // Coerce a list/map value to its size — a Stat is a single scalar, so a
    // value bound to a filter derivation shows the count, not a record dump.
    final rawValue = StateResolver.resolve(value, state);
    final valueText = rawValue is List
        ? '${rawValue.length}'
        : (rawValue is Map
              ? '${rawValue.length}'
              : StateResolver.resolveString(value, state));
    final delta = StateResolver.resolve(node['delta'], state);
    final caption = node['caption'];

    Widget? deltaChip;
    if (delta != null && delta.toString().isNotEmpty) {
      final num? dn = delta is num
          ? delta
          : num.tryParse(delta.toString().replaceAll(RegExp(r'[^0-9.\-]'), ''));
      final up = (dn ?? 0) >= 0;
      final tone = up ? 'success' : 'danger';
      deltaChip = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            up ? Icons.arrow_upward : Icons.arrow_downward,
            size: 13,
            color: tok.toneInk(tone),
          ),
          const SizedBox(width: 2),
          Text(
            delta.toString(),
            style: tok.bodyStyle('sm', color: tok.toneText(tone)),
          ),
        ],
      );
    }

    final on = SurfaceScope.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null)
          _maybeEditableText(
            context,
            display: StateResolver.resolveString(label, state),
            style: tok.bodyStyle('sm', color: tok.mutedContent(on)),
            expr: label,
            slot: 'label',
          ),
        SizedBox(height: tok.space('xtight')),
        _safeRow(crossAxisAlignment: CrossAxisAlignment.end, [
          // RENDER-PLAN part 2: a number cannot wrap, and at iOS's 3.1x an h1
          // value in a narrow cell ran 12px past it (momentum-habits). It
          // shrinks to its cell only when it does not fit; the illegibility
          // check holds the floor.
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.bottomLeft,
              child: Text(
                valueText,
                style: tok.headingStyle(
                  'h1',
                  color: on ? tok.onAccent : (_hasOwnAccent ? tok.accentInk : null),
                ),
              ),
            ),
          ),
          if (deltaChip != null) ...[
            SizedBox(width: tok.space('snug')),
            Padding(
              padding: EdgeInsets.only(bottom: tok.space('xtight')),
              child: deltaChip,
            ),
          ],
        ]),
        if (caption != null) ...[
          SizedBox(height: tok.space('xtight')),
          _maybeEditableText(
            context,
            display: StateResolver.resolveString(caption, state),
            style: tok.bodyStyle('sm', color: tok.faintContent(on)),
            expr: caption,
            slot: 'caption',
          ),
        ],
      ],
    );
  }

  // ==========================================================================
  // TIMELINE — vertical activity feed. data_source -> list of
  // {"title","time","description","icon","tone"}. Or children of nodes.
  //
  // MANUAL-LIFECYCLE-AUDIT F88 (Journey 67): a trip's Memories bound its
  // stops – {name, date, address} – and drew three blank dots, and eight
  // other templates bound rows of their own shape the same way. The row's
  // fields are named like Agenda's ("title", "subtitle", "time_field"), else
  // read from the common spellings, and a date is shown as a day and a clock,
  // never an ISO string.
  // ==========================================================================
  static const _timelineTitleKeys = ['title', 'name', 'label'];
  static const _timelineTimeKeys = ['time', 'at', 'date', 'when'];
  static const _timelineDescKeys = ['description', 'detail', 'address', 'text', 'notes', 'blurb', 'note'];

  static String? _timelineKey(Map row, Object? declared, List<String> common) {
    if (declared is String && declared.isNotEmpty && row[declared] != null) return declared;
    for (final k in common) {
      final v = row[k];
      if (v != null && '$v'.trim().isNotEmpty) return k;
    }
    return null;
  }

  /// A row's time as a reader says it: a clock when every row is one day, a
  /// day and a clock across several, a day for a bare date, else as written.
  static String _timelineWhen(String raw, bool severalDays) {
    final v = raw.trim();
    final dt = RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(v) ? DateTime.tryParse(v) : null;
    if (dt == null) return v.isEmpty ? '' : Formatters.apply(v, 'date:time');
    final day = Formatters.apply(v.substring(0, 10), 'date:weekday_date');
    final clocked = v.contains('T') && (dt.hour != 0 || dt.minute != 0);
    if (!clocked) return day;
    final clock = Formatters.apply(v, 'date:time');
    return severalDays ? '$day · $clock' : clock;
  }

  Widget _timeline(BuildContext context) {
    final tok = t(context);
    // A list of words (a shelf of past topics) is a row each, its title.
    final rows = _shapeRows(
        StateResolver.resolveList(node['data_source'], state),
    ).map((e) => e is Map ? e : (e is String && e.trim().isNotEmpty ? {'title': e} : null)).whereType<Map>().toList();
    final days = <String>{
      for (final r in rows)
        if (_timelineKey(r, node['time_field'], _timelineTimeKeys) case final k?)
          if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch('${r[k]}')) '${r[k]}'.substring(0, 10),
    };
    final data = [
      for (final r in rows)
        {
          ...r,
          'title': switch (_timelineKey(r, node['title'], _timelineTitleKeys)) {
            final k? => r[k],
            null => null,
          },
          'time': switch (_timelineKey(r, node['time_field'], _timelineTimeKeys)) {
            final k? => _timelineWhen(StateResolver.resolveString(r[k], state), days.length > 1),
            null => null,
          },
          'description': switch (_timelineKey(r, node['subtitle'], _timelineDescKeys)) {
            final k? => r[k],
            null => null,
          },
        },
    ];

    if (data.isEmpty) {
      // Loading beats empty: shimmer rows while the source is still landing.
      if (_pendingSource(context, node['data_source'])) {
        return _skeletonRows(t(context));
      }
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < data.length; i++)
          IntrinsicHeight(
            // Plain Rows, NOT _safeRow: IntrinsicHeight must measure its child's
            // intrinsic height, but a LayoutBuilder (inside _safeRow) throws on
            // any intrinsic query. A plain Row supports intrinsics — the standard
            // equal-height pattern that lets the connector line stretch to the
            // entry height. Width here is always bounded, so there is no unbounded
            // overflow for _safeRow to guard against.
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: tok.toneColor(
                          data[i]['tone'] as String? ?? 'accent',
                        ),
                        shape: BoxShape.circle,
                      ),
                    ),
                    if (i != data.length - 1)
                      Expanded(child: Container(width: 2, color: tok.border)),
                  ],
                ),
                SizedBox(width: tok.space('snug')),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: tok.space('normal')),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Text(
                                StateResolver.resolveString(
                                  data[i]['title'],
                                  state,
                                ),
                                style: tok.bodyStyle('md', weight: 'bold'),
                              ),
                            ),
                            if ('${data[i]['time'] ?? ''}'.isNotEmpty)
                              Text(
                                StateResolver.resolveString(
                                  data[i]['time'],
                                  state,
                                ),
                                style: tok.bodyStyle(
                                  'sm',
                                  color: tok.textFaint,
                                ),
                              ),
                          ],
                        ),
                        if ('${data[i]['description'] ?? ''}'.isNotEmpty) ...[
                          SizedBox(height: tok.space('xtight')),
                          Text(
                            StateResolver.resolveString(
                              data[i]['description'],
                              state,
                            ),
                            style: tok.bodyStyle('sm', color: tok.textMuted),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // ==========================================================================
  // DEFINITION LIST — label/value rows. items: [{"label","value"}]
  // ==========================================================================
  Widget _definitionList(BuildContext context) {
    final tok = t(context);
    final items = (node['items'] as List?)?.whereType<Map>().toList() ?? [];
    // ADAPTIVE LABEL COLUMN: a fixed 140px label overflows narrow containers
    // (a 119px Grid rail → 21px right-overflow, and the Expanded value column
    // collapses to ~0px, wrapping one character per line). Measure once and
    // either shrink the label column or stack label-over-value when the row
    // is too tight for two columns at all.
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final bounded = w.isFinite;
        final stacked = bounded && w < 240;
        final labelWidth = bounded ? math.min(140.0, w * 0.38) : 140.0;

        Widget row(Map it, int index) {
          final label = _maybeEditableText(
            context,
            display: StateResolver.resolveString(it['label'], state),
            style: tok.bodyStyle('sm', color: tok.textMuted),
            expr: it['label'],
            slot: 'items_${index}_label',
          );
          final value = _maybeEditableText(
            context,
            display: StateResolver.resolveString(it['value'], state),
            style: tok.bodyStyle('md'),
            expr: it['value'],
            slot: 'items_${index}_value',
            multiline: true,
          );

          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                label,
                SizedBox(height: tok.space('xtight')),
                value,
              ],
            );
          }

          return _safeRow(crossAxisAlignment: CrossAxisAlignment.start, [
            SizedBox(width: labelWidth, child: label),
            Expanded(child: value),
          ]);
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < items.length; i++)
              Padding(
                padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
                child: row(items[i], i),
              ),
          ],
        );
      },
    );
  }

  // ==========================================================================
  // CHIP / CHIPGROUP — tags, optionally removable (action_id + payload).
  // ==========================================================================
  /// Resolve a component's tone, supporting CONDITIONAL styling via a lookup map
  /// instead of logic in the tree:
  ///   {"tone": "success"}                                  // static
  ///   {"tone_source": "$item.status",                      // data-driven
  ///    "tone_map": {"done":"success","todo":"warning","_default":"neutral"}}
  /// The map is a fixed dictionary — a declarative lookup, never an expression.
  String _resolveTone(Map node, {String fallback = 'neutral'}) {
    final src = node['tone_source'];
    final map = node['tone_map'];
    if (src != null && map is Map) {
      final key = StateResolver.resolveString(src, state);
      final mapped = map[key] ?? map['_default'];
      if (mapped is String && mapped.isNotEmpty) return mapped;
    }
    final direct = node['tone'];
    if (direct is String && direct.isNotEmpty) return direct;
    // Owner picked a color on this node: its tone-driven surface shows it
    // (toneColor('accent') is the picked hex under the node's TokenScope).
    if (_parseHexColor(node['accent']) != null) return 'accent';
    return fallback;
  }

  // A chip wears three hats depending on which keys are set:
  //   • static tag/badge      → just a "label" (+ tone). Not tappable.
  //   • tap-to-act chip       → "action_id" makes the WHOLE pill tappable
  //     (suggestion that fills a field, a filter, a choice). No × — an action_id
  //     is NOT a delete affordance.
  //   • removable token       → "remove_action" adds a × that fires it. This is
  //     the only thing that draws a close icon; it can coexist with action_id.
  //   • "selected":true        → filled (accent) styling for an active filter/choice.
  //   • optional leading "icon" (e.g. "plus") to signal "add this".
  Widget _chip(BuildContext context) {
    final tok = t(context);
    final tone = _resolveTone(node, fallback: 'accent');
    final actionId = node['action_id'] as String?;
    final payload = StateResolver.resolve(node['action_payload'], state);
    final removeAction = node['remove_action'] as String?;
    final selected = StateResolver.resolveBool(node['selected'], state);
    final iconRaw = node['icon']?.toString() ?? '';
    final fg = selected ? tok.onAccent : tok.toneText(tone);

    Widget chip = Container(
      padding: EdgeInsets.symmetric(
        horizontal: tok.space('snug'),
        vertical: tok.space('xtight'),
      ),
      decoration: BoxDecoration(
        color: selected ? tok.toneColor(tone) : tok.toneSoft(tone),
        borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
      ),
      child: _inlineRun(tok, [
        if (iconRaw.isNotEmpty) _glyph(iconRaw, size: 14, color: fg),
        _maybeEditableText(
          context,
          display: StateResolver.resolveString(node['label'], state),
          style: tok.bodyStyle('sm', color: fg),
          expr: node['label'],
          slot: 'label',
        ),
        if (removeAction != null)
          InkWell(
            onTap: () => onAction?.call(removeAction, payload),
            child: Icon(Icons.close, size: 14, color: fg),
          ),
      ]),
    );

    // Whole-pill tap for suggestion / filter / choice chips.
    if (actionId != null) {
      chip = InkWell(
        borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
        onTap: () => onAction?.call(actionId, payload),
        child: chip,
      );
    }
    return chip;
  }

  // ==========================================================================
  // LISTROW — the universal mobile list atom: a leading visual (emoji/icon in a
  // tinted tile, or an image circle) + title + subtitle/meta + an optional
  // trailing value (e.g. "70 PTS") and/or a progress meter, optionally tappable.
  // One node for task rows, reward rows, settings rows, ranking rows. Responsive
  // by contract: the middle column is Expanded so title/subtitle truncate on a
  // narrow rail instead of overflowing.
  // ==========================================================================
  Widget _listRow(BuildContext context) {
    final tok = t(context);
    final tone = _resolveTone(node, fallback: 'accent');
    // `title` accepts a STRING (the normal case) or ONE inline component node
    // — the rename-in-row pattern: an EditInline as the title so a roster row
    // edits in place. Models compose this unprompted (observed on build 424,
    // where the node was stringified onto the screen as "{action_id: ...}");
    // the composition is coherent — mount it instead of printing it. The node
    // renders through _child, so it gets the full row state ($item scoping),
    // ephemeral store, and action wiring like any other child.
    final titleRaw = node['title'];
    final titleNode =
        (titleRaw is Map && titleRaw['type'] is String) ? titleRaw : null;
    final title =
        titleNode != null ? '' : StateResolver.resolveString(titleRaw, state);
    final subtitle = StateResolver.resolveString(
      node['subtitle'] ?? node['meta'],
      state,
    );
    // F63 (Journey 60): a row a host added in Make it yours and never named
    // is not a card for guests – an empty tick under "What's included".
    // Edit mode keeps it, with "Tap to edit" where its title goes.
    final editing = EditScope.of(context) && _hostViewer(state);
    if (!editing && titleNode == null && title.trim().isEmpty && subtitle.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    // `trailing` is a SCALAR slot. A node put here (typically a Chip) used to
    // reach resolveString -> toString() and print the literal Dart map text
    // "{type: Chip, label: Applied, tone_source: ...}" into the row. Fall back
    // to the node's own label so the row still reads correctly on builds
    // already in the wild; AstRepair rewrites the AST properly on the next
    // generation or edit.
    final trailingRaw = node['trailing'];
    final trailingNode = trailingRaw is Map ? trailingRaw : null;
    final trailing = (trailingRaw is Map || trailingRaw is List)
        ? ''
        : StateResolver.resolveString(trailingRaw, state);
    final image = StateResolver.resolveString(node['image'], state);
    // Resolve the icon through bindings (like StatCard does) so a row template
    // can show a PER-ITEM glyph/emoji, e.g. "$item.icon". A plain icon-name or
    // emoji literal has no "$" and passes through unchanged, so this is safe.
    final iconRaw = StateResolver.resolveString(node['icon'], state);
    // A literal, or a binding to the row's own number ("$i._fill").
    final progress = _optDouble(node['progress']) ??
        (node['progress'] is String ? double.tryParse(StateResolver.resolveString(node['progress'], state)) : null);
    final actionId = node['action_id'] as String?;
    final payload = _resolvePayload(node['action_payload']);

    // Optional leading checkbox (task / shopping / checklist rows): a tappable
    // circle firing check_action. checked → filled tick + struck-through title.
    // "checked" reads a $state/$local bool so completion is real, shared data.
    final checkable = node['checkable'] == true;
    final checked = StateResolver.resolveBool(node['checked'], state);
    final checkAction = node['check_action'] as String?;
    Widget? checkbox;
    if (checkable) {
      checkbox = _Pressable(
        ephemeral: ephemeral,
        pathKey: '$path#check',
        onTap: (checkAction == null || checkAction.isEmpty)
            ? null
            : () => onAction?.call(checkAction, payload),
        builder: (_, __) => Icon(
          checked ? Icons.check_circle : Icons.radio_button_unchecked,
          color: checked ? tok.toneInk(tone) : tok.textFaint,
          size: 26,
        ),
      );
    }

    // Leading: image circle > emoji/icon in a tinted round tile > nothing.
    Widget? leading;
    if (image.isNotEmpty) {
      leading = ClipOval(
        child: _netImage(
          image,
          width: 44,
          height: 44,
          fit: BoxFit.cover,
          placeholder: Container(
            width: 44,
            height: 44,
            color: tok.surfaceInset,
          ),
          error: Container(width: 44, height: 44, color: tok.surfaceInset),
        ),
      );
    } else if (iconRaw.isNotEmpty) {
      leading = Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tok.toneSoft(tone),
          shape: BoxShape.circle,
        ),
        child: _glyph(iconRaw, size: 20, color: tok.toneInk(tone)),
      );
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (titleNode != null)
          _child(context, titleNode, 0)
        else
          // A list row's two lines are the platform's row roles in this
          // event's faces – one row style for the page and the host tools
          // beside it (DESIGN-SYSTEM.md, "The event page").
          //
          // F63: both are the host's to retype in edit mode, like a Text
          // over the row (`$inc.label` on a host's own list) – the walk's
          // "What's included" could add and delete its ticks but never name
          // one, so the host rebuilt the list as prose.
          _maybeEditableText(
            context,
            display: title,
            style: roleStyle(TextRole.rowTitle, tokens: tok).copyWith(
              decoration: checked ? TextDecoration.lineThrough : null,
              color: checked ? tok.textMuted : null,
            ),
            // A row the platform builds may ask for a second line (a slot
            // board's times – `__title_lines`, never authored).
            maxLines: node['__title_lines'] is int ? node['__title_lines'] as int : 1,
            overflow: TextOverflow.ellipsis,
            expr: titleRaw,
            slot: 'title',
          ),
        if (subtitle.isNotEmpty) ...[
          SizedBox(height: tok.space('xtight')),
          _maybeEditableText(
            context,
            display: subtitle,
            style: roleStyle(TextRole.rowLine, tokens: tok),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            expr: node['subtitle'] ?? node['meta'],
            slot: 'subtitle',
          ),
        ],
        if (progress != null) ...[
          SizedBox(height: tok.space('tight')),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: tok.surfaceInset,
              valueColor: AlwaysStoppedAnimation(tok.toneColor(tone)),
            ),
          ),
        ],
      ],
    );

    // Trailing: a value ("70 PTS") + optional pill badge + optional assignee
    // bubble (photo/emoji/initials), else a chevron when the row is tappable.
    // trailing_image accepts a url OR an emoji/icon glyph (family "who" avatars).
    final trailingImage = StateResolver.resolveString(
      node['trailing_image'],
      state,
    );
    final trailingBadge = StateResolver.resolveString(
      node['trailing_badge'] ??
          trailingNode?['label'] ??
          trailingNode?['content'] ??
          trailingNode?['title'],
      state,
    );
    final trailBits = <Widget>[];
    if (trailing.isNotEmpty) {
      trailBits.add(
        Text(
          trailing,
          style: tok.bodyStyle(
            'sm',
            weight: 'semibold',
            color: tok.toneInk(tone),
          ),
        ),
      );
    }
    // When badge_when is DECLARED, it gates the pill too — not just the icon
    // mark below. trailing_badge used to render unconditionally, so every
    // template that wrote {trailing_badge: "Low", badge_when: "$g.low"}
    // (gear-locker did; game-night did) got the pill on EVERY row and the
    // author's conditional intent was silently ignored — "Solved" on a lost
    // round. Both-props-present is unambiguous intent, so the renderer honors
    // it for every app at once; no badge_when keeps the old unconditional pill.
    final badgeGateRaw = node['badge_when'];
    final badgeGateOpen =
        badgeGateRaw == null || StateResolver.resolveBool(badgeGateRaw, state);
    if (trailingBadge.isNotEmpty && badgeGateOpen) {
      if (trailBits.isNotEmpty) {
        trailBits.add(SizedBox(width: tok.space('xtight')));
      }
      trailBits.add(
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: tok.space('tight'),
            vertical: tok.space('xtight') * 0.6,
          ),
          decoration: BoxDecoration(
            color: tok.toneSoft(tone),
            borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
          ),
          child: Text(
            trailingBadge,
            style: tok.bodyStyle(
              'xs',
              weight: 'semibold',
              color: tok.toneInk(tone),
            ),
          ),
        ),
      );
    }
    if (trailingImage.isNotEmpty) {
      if (trailBits.isNotEmpty) {
        trailBits.add(SizedBox(width: tok.space('tight')));
      }
      trailBits.add(
        _avatarCircle(context, trailingImage, size: 28, tone: tone),
      );
    }
    // Optional per-row MARK — "badge_icon" (default a crown) shown when
    // "badge_when" resolves truthy for THIS row. The declarative "crown the
    // winner / flag the featured row" a List template otherwise can't express
    // (there's no conditional-string derivation): pair it with an is_leader-style
    // 1/0 flag column (array_compute_field eq). Rendered in the row's tone.
    if (badgeGateRaw != null &&
        StateResolver.resolveBool(badgeGateRaw, state)) {
      final markIconRaw = (node['badge_icon'] as String?)?.trim();
      final markIcon = (markIconRaw == null || markIconRaw.isEmpty)
          ? 'crown'
          : markIconRaw;
      if (trailBits.isNotEmpty) {
        trailBits.add(SizedBox(width: tok.space('tight')));
      }
      trailBits.add(_glyph(markIcon, size: 20, color: tok.toneInk(tone)));
    }
    // Per-row ACTIONS — compact, always-visible tap targets on the right
    // (restock, delete, edit). Prefer these over a bare Menu for a row's
    // controls: a label-less Menu renders a kebab, and a row's actions should be
    // obvious. items: [{icon?, label?, action_id, action_payload?, tone?}].
    Widget? rowActions;
    final acts = node['actions'];
    if (acts is List) {
      final btns = <Widget>[];
      var rowActSeq = 0;
      for (final a in acts.whereType<Map>()) {
        final aSeq = rowActSeq++;
        final aId = a['action_id']?.toString();
        // Zero-plumbing modal triggers on a row action, exactly like Button:
        // a row's Edit / Record button can open (or close) a Modal by "id" with
        // no declared $local bool and no set-true/false action. Composes with
        // action_id — both run on tap — so the universal pattern of "stage the
        // row into $local, then open the edit modal" works from a ListRow just
        // as it does from a Button (previously the modal never opened here).
        final aOpensModal = (a['opens_modal'] as String?)?.trim();
        final aClosesModal = (a['closes_modal'] as String?)?.trim();
        final aHasModal =
            (aOpensModal != null && aOpensModal.isNotEmpty) ||
            (aClosesModal != null && aClosesModal.isNotEmpty);
        // Skip only when there is nothing to do at all; a modal-only trigger
        // (no action_id) is still a valid tap target.
        if ((aId == null || aId.isEmpty) && !aHasModal) continue;
        // Author-guarded row actions (delete/edit of member content).
        if (!_ownOnlyAllowed(a)) continue;
        // ...and the entry's OWN gates. Until this line the loop built each
        // button inline and never went through the node gate, so a
        // `visible_when` on an actions[] entry was silently dropped: 25 gated
        // row actions across 15 corpus templates rendered to every viewer.
        // Most were backstopped by an owner_only/own_only on the action, so
        // the symptom was a control that refuses -- but camping-weekend's
        // remove_cost carried no server guard at all and its $c.is_mine gate
        // was the only thing standing between a guest and anyone's row.
        // Reuses nodeVisible so a row action gates by exactly the same rule as
        // every other node; two copies of a visibility rule is the drift that
        // leaves one surface showing what another withholds.
        if (!_RenderNode.nodeVisible(context, a, state)) continue;
        final aTone = a['tone']?.toString() ?? 'muted';
        final glyphColor = aTone == 'muted'
            ? tok.textMuted
            : tok.toneInk(aTone);
        final aIcon = a['icon']?.toString() ?? '';
        final aLabel = StateResolver.resolveString(a['label'], state);
        final aPayload = _resolvePayload(a['action_payload']);
        // Optional per-action confirm (string or {title,message,confirm_label}),
        // same shape Button uses — so a destructive CRUD row (delete a member,
        // remove a project) can guard itself and ListRow can be the universal
        // manage/CRUD row without falling back to a hand-built Card.
        final aConfirm = a['confirm'];
        void fireAction() {
          if (aOpensModal != null && aOpensModal.isNotEmpty) {
            ephemeral.set('modal_open#$aOpensModal', true);
          }
          if (aClosesModal != null && aClosesModal.isNotEmpty) {
            ephemeral.set('modal_open#$aClosesModal', false);
          }
          if (aId != null && aId.isNotEmpty) onAction?.call(aId, aPayload);
        }
        final Widget inner = aIcon.isNotEmpty
            ? Container(
                padding: EdgeInsets.all(tok.space('tight')),
                decoration: BoxDecoration(
                  color: tok.surfaceInset,
                  shape: BoxShape.circle,
                ),
                child: _glyph(aIcon, size: 18, color: glyphColor),
              )
            : Container(
                padding: EdgeInsets.symmetric(
                  horizontal: tok.space('snug'),
                  vertical: tok.space('xtight'),
                ),
                decoration: BoxDecoration(
                  color: tok.surfaceInset,
                  borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
                ),
                child: Text(
                  aLabel,
                  style: tok.bodyStyle(
                    'sm',
                    weight: 'semibold',
                    color: glyphColor,
                  ),
                ),
              );
        if (btns.isNotEmpty) btns.add(SizedBox(width: tok.space('xtight')));
        final VoidCallback tap = aConfirm != null
            ? () => _showConfirm(context, aConfirm, fireAction)
            : fireAction;
        final Widget pressable = _Pressable(
          ephemeral: ephemeral,
          pathKey: '$path#rowact#${aId ?? aOpensModal ?? aClosesModal ?? aSeq}',
          onTap: tap,
          builder: (_, __) => inner,
        );
        // An icon-only action still says what it does (MANUAL-LIFECYCLE-AUDIT
        // Journey 51: the auction's Close, Reopen and Mark paid were three
        // unnamed circles): its label is the screen reader's name and the
        // hover/long-press tooltip. The tooltip stays out of the semantics,
        // or the name is read twice ("Close Close", Journey 52).
        btns.add(
          aIcon.isNotEmpty && aLabel.isNotEmpty
              ? Tooltip(
                  message: aLabel,
                  excludeFromSemantics: true,
                  waitDuration: const Duration(milliseconds: 400),
                  child: Semantics(
                    button: true,
                    label: aLabel,
                    onTap: tap,
                    excludeSemantics: true,
                    child: pressable,
                  ),
                )
              : pressable,
        );
      }
      if (btns.isNotEmpty) {
        // A Wrap, not a Row (RENDER-PLAN): capped to part of the row below,
        // two action pills that do not fit side by side stack instead of
        // running off the card.
        rowActions = Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: tok.space('xtight'),
          children: btns,
        );
      }
    }

    Widget? trail;
    if (trailBits.isNotEmpty) {
      trail = Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: trailBits,
      );
    } else if (actionId != null && rowActions == null) {
      trail = Icon(Icons.chevron_right, color: tok.textFaint);
    }

    // "disabled_when": greys the row and makes it inert (a sold-out shop row, a
    // locked item). Declarative, truthy-only, like every other gate.
    final disabled =
        node['disabled_when'] != null &&
        StateResolver.resolveGate(node['disabled_when'], state, orElse: false);

    // Optional accent stripe: a colored bar down the leading edge (status / owner
    // color), the signature of task & shopping rows. Off by default (opt-in).
    final stripe = node['stripe'] == true;

    // Inside a grouped List the parent paints the one card, so a row painting
    // its own surface + border + shadow would nest a card in a card. Drop the
    // chrome and keep everything else — this is the same row, differently
    // framed, not a second implementation of it.
    final groupedRow = _GroupedRowScope.of(context);
    final row = Container(
      padding: EdgeInsets.symmetric(
        horizontal: tok.space('normal'),
        vertical: tok.space('snug'),
      ),
      decoration: groupedRow
          ? null
          : BoxDecoration(
              color: tok.surface,
              borderRadius: tok.brFor('card'),
              border: Border.all(color: tok.hairline),
              boxShadow: tok.elevation(1),
            ),
      // RENDER-PLAN: the trailing value and the row actions are CAPPED to a
      // share of the row. They used to take their full natural width and leave
      // the Expanded title whatever remained — on a 320px phone, or at 2.0x
      // text, that was less than nothing and the row overflowed by up to 54px.
      // Capped, they wrap inside their share and the title keeps the rest.
      // LayoutBuilder is safe here: ListRow is never under an intrinsic query
      // (see _EqualHeightRow, which exists for exactly that reason).
      child: LayoutBuilder(
        builder: (context, c) {
          // One share for everything on the right: a row with BOTH a trailing
          // value and actions splits it, or together they took 90%.
          final rightSide = (trail != null ? 1 : 0) + (rowActions != null ? 1 : 0);
          final cap = c.maxWidth.isFinite && rightSide > 0
              ? c.maxWidth * 0.45 / rightSide
              : double.infinity;
          Widget capped(Widget w) => ConstrainedBox(
            constraints: BoxConstraints(maxWidth: cap),
            child: w,
          );
          return Row(
            children: [
              if (stripe) ...[
                Container(
                  width: 4,
                  height: 34,
                  decoration: BoxDecoration(
                    color: tok.toneColor(tone),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                SizedBox(width: tok.space('snug')),
              ],
              if (checkbox != null) ...[
                checkbox,
                SizedBox(width: tok.space('snug')),
              ],
              if (leading != null) ...[leading, SizedBox(width: tok.space('snug'))],
              Expanded(child: body),
              if (trail != null) ...[SizedBox(width: tok.space('snug')), capped(trail)],
              if (rowActions != null) ...[
                SizedBox(width: tok.space('snug')),
                capped(rowActions),
              ],
            ],
          );
        },
      ),
    );

    Widget result = row;
    if (actionId != null && !disabled) {
      result = _Pressable(
        ephemeral: ephemeral,
        pathKey: '$path#listrow',
        onTap: () => onAction?.call(actionId, payload),
        builder: (_, __) => row,
      );
    }
    if (disabled) {
      result = Opacity(opacity: 0.55, child: IgnorePointer(child: result));
    }
    return result;
  }

  Widget _chipGroup(BuildContext context) {
    final tok = t(context);

    // STATIC MODE (no "items"): a plain wrap of declared Chip children — the
    // original behavior, untouched for backward compatibility.
    final itemsExpr = node['items'];
    if (itemsExpr == null) {
      return Wrap(
        spacing: tok.space('tight'),
        runSpacing: tok.space('tight'),
        children: _children(context),
      );
    }

    // DATA-BOUND MODE: pills come from an array (strings, or {label|name} maps).
    // When the viewer is the owner in edit mode AND the array is a simple
    // owner-writable $state.<key>, the set becomes editable: each pill gets a ×
    // and an inline "add" field appends — every change is a durable, owner-gated
    // whole-array write (__owner_field_update__). Visitors and non-$state binds
    // render read-only pills.
    final tone = _resolveTone(node, fallback: 'accent');
    final labels = StateResolver.resolveList(itemsExpr, state)
        .map((e) => e is Map ? '${e['label'] ?? e['name'] ?? ''}' : '$e')
        .where((s) => s.isNotEmpty)
        .toList();

    final ownerKey = _stateOwnerKey(itemsExpr);
    final editable =
        ownerKey != null &&
        EditScope.of(context) &&
        _hostViewer(state);

    void writeList(List<String> next) {
      onAction?.call('__owner_field_update__', {
        'key': ownerKey,
        'value': next,
      });
    }

    // Pill styled like _chip. The remove control uses _Pressable (NOT InkWell)
    // for the same size-assertion reason documented in _maybeEditableText.
    Widget pill(String label, {VoidCallback? onRemove}) {
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('xtight'),
        ),
        decoration: BoxDecoration(
          color: tok.toneSoft(tone),
          borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
        ),
        child: _inlineRun(tok, [
          Text(label, style: tok.bodyStyle('sm', color: tok.toneText(tone))),
          if (onRemove != null)
            _Pressable(
              ephemeral: ephemeral,
              pathKey: '$path#cgrm#$label',
              onTap: onRemove,
              builder: (_, __) =>
                  Icon(Icons.close, size: 14, color: tok.toneText(tone)),
            ),
        ]),
      );
    }

    final pills = <Widget>[
      for (var i = 0; i < labels.length; i++)
        pill(
          labels[i],
          onRemove: editable ? () => writeList([...labels]..removeAt(i)) : null,
        ),
    ];

    final wrap = Wrap(
      spacing: tok.space('tight'),
      runSpacing: tok.space('tight'),
      children: pills,
    );

    if (!editable) {
      // OWNER GHOST AFFORDANCE (outside Edit Mode): an empty owner-writable
      // set renders an inviting ghost pill instead of NOTHING — without it
      // the section's label dangles over blank space on the owner's own
      // page. Same doctrine as the ProfileHeader mood chip: the empty state
      // IS the affordance. Tap reveals the compact add field; writes go
      // through the owner-gated __owner_field_update__ path. Visitors still
      // see nothing (an empty set is not their affordance).
      final ownerGhost =
          labels.isEmpty &&
          ownerKey != null &&
          onAction != null &&
          _hostViewer(state);
      if (!ownerGhost) return wrap;

      final ghostPlaceholder = StateResolver.resolveString(
        node['placeholder'],
        state,
      );
      final addingKey = '$path#cgadding';
      final adding = ephemeral.get<bool>(addingKey, false);

      if (!adding) {
        return Align(
          alignment: Alignment.centerLeft,
          child: _Pressable(
            ephemeral: ephemeral,
            pathKey: '$path#cgghost',
            onTap: () => ephemeral.set(addingKey, true),
            builder: (_, hovered) => Container(
              padding: EdgeInsets.symmetric(
                horizontal: tok.space('snug'),
                vertical: tok.space('xtight'),
              ),
              decoration: BoxDecoration(
                color: tok.toneSoft(tone).withOpacity(hovered ? 1.0 : 0.55),
                borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
              ),
              child: _inlineRun(tok, [
                Icon(Icons.add, size: 14, color: tok.toneText(tone)),
                Text(
                  ghostPlaceholder.isEmpty ? 'Add…' : ghostPlaceholder,
                  style: tok.bodyStyle('sm', color: tok.toneText(tone)),
                ),
              ]),
            ),
          ),
        );
      }

      final ghostDraftKey = '$path#cgdraft';
      final ghostDraft = ephemeral.get<String>(ghostDraftKey, '');

      void ghostAdd(String v) {
        final tv = v.trim();
        ephemeral.set(ghostDraftKey, '');
        ephemeral.set(addingKey, false);
        if (tv.isEmpty || labels.contains(tv)) return;
        writeList([...labels, tv]);
      }

      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: TextField(
                key: ValueKey('$ghostDraftKey#ghost'),
                autofocus: true,
                onChanged: (v) => ephemeral.set(ghostDraftKey, v),
                onSubmitted: ghostAdd,
                style: tok.bodyStyle('sm'),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: ghostPlaceholder.isEmpty ? 'Add…' : ghostPlaceholder,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            SizedBox(width: tok.space('tight')),
            _Pressable(
              ephemeral: ephemeral,
              pathKey: '$ghostDraftKey#ghostadd',
              onTap: () => ghostAdd(ghostDraft),
              builder: (_, hovered) => Container(
                padding: EdgeInsets.symmetric(
                  horizontal: tok.space('snug'),
                  vertical: tok.space('xtight'),
                ),
                decoration: BoxDecoration(
                  color: tok.accent.withOpacity(hovered ? 1.0 : 0.9),
                  borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
                ),
                child: Text(
                  'Add',
                  style: tok.bodyStyle(
                    'sm',
                    color: tok.onAccent,
                    weight: 'semibold',
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Owner add affordance: a compact de-duped inline field that appends a pill.
    final draftKey = '$path#cgdraft';
    final draft = ephemeral.get<String>(draftKey, '');
    final placeholder = StateResolver.resolveString(node['placeholder'], state);

    void addPill(String v) {
      final tv = v.trim();
      ephemeral.set(draftKey, '');
      if (tv.isEmpty || labels.contains(tv)) return;
      writeList([...labels, tv]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (pills.isNotEmpty) ...[wrap, SizedBox(height: tok.space('snug'))],
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: TextField(
                  key: ValueKey('$draftKey#${labels.length}'),
                  onChanged: (v) => ephemeral.set(draftKey, v),
                  onSubmitted: addPill,
                  style: tok.bodyStyle('sm'),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: placeholder.isEmpty ? 'Add…' : placeholder,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(width: tok.space('tight')),
              _Pressable(
                ephemeral: ephemeral,
                pathKey: '$draftKey#addbtn',
                onTap: () => addPill(draft),
                builder: (_, hovered) => Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: tok.space('snug'),
                    vertical: tok.space('xtight'),
                  ),
                  decoration: BoxDecoration(
                    color: tok.accent.withOpacity(hovered ? 1.0 : 0.9),
                    borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
                  ),
                  child: Text(
                    'Add',
                    style: tok.bodyStyle(
                      'sm',
                      color: tok.onAccent,
                      weight: 'semibold',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
