import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';

const chartColors = [
  Color(0xFF6366F1), Color(0xFFF59E0B), Color(0xFF10B981), Color(0xFFEF4444), Color(0xFF8B5CF6),
  Color(0xFF06B6D4), Color(0xFFF97316), Color(0xFF84CC16), Color(0xFFEC4899), Color(0xFF14B8A6),
];

String formatAxisINR(double v) {
  if (v >= 10000000) return '₹${(v / 10000000).toStringAsFixed(1)}Cr';
  if (v >= 100000) return '₹${(v / 100000).toStringAsFixed(1)}L';
  if (v >= 1000) return '₹${(v / 1000).toStringAsFixed(0)}K';
  return '₹${v == v.roundToDouble() ? v.toInt() : v.toStringAsFixed(1)}';
}

const _small = TextStyle(fontSize: 10, color: Color(0xFF666666));
TextStyle get _tip => TextStyle(fontSize: 12, color: AppColors.foreground);
BorderSide get _tipBorder => BorderSide(color: AppColors.border);

class ChartSeries {
  ChartSeries(this.name, this.color, this.values, {this.fill = false, this.dashed = false});
  final String name;
  final Color color;
  final List<double?> values;
  final bool fill;
  final bool dashed;
}

double _scaleOf(BuildContext context) => math.min(MediaQuery.textScalerOf(context).scale(10) / 10, 1.3);

/// Axis text grows with the system setting only up to 1.3x, so labels still fit.
Widget _clampText(Widget child) => Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(_scaleOf(context))),
        child: child,
      ),
    );

/// Round axis steps, as the website's charts: (min, max, step) with about 4 intervals.
(double, double, double) _scale(Iterable<double> values) {
  var lo = 0.0, hi = 0.0;
  for (final v in values) {
    lo = math.min(lo, v);
    hi = math.max(hi, v);
  }
  if (hi == lo) hi = lo + 4;
  final raw = (hi - lo) / 4;
  final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final step = mag * const [1.0, 2.0, 2.5, 5.0, 10.0].firstWhere((n) => n >= raw / mag - 1e-9, orElse: () => 10.0);
  return ((lo / step).floor() * step, (hi / step).ceil() * step, step);
}

FlTitlesData _titles(BuildContext context, List<String> labels, double width, bool currency, int every, double step) {
  final scale = _scaleOf(context);
  final slot = (width - 48 * scale) / math.max(1, (labels.length / every).ceil());
  return FlTitlesData(
    topTitles: const AxisTitles(),
    rightTitles: const AxisTitles(),
    leftTitles: AxisTitles(
      sideTitles: SideTitles(
        showTitles: true,
        reservedSize: (currency ? 52 : 34) * scale,
        interval: step,
        getTitlesWidget: (v, meta) =>
            SideTitleWidget(meta: meta, space: 4, child: Text(currency ? formatAxisINR(v) : meta.formattedValue, style: _small, maxLines: 1)),
      ),
    ),
    bottomTitles: AxisTitles(
      sideTitles: SideTitles(
        showTitles: true,
        interval: 1,
        reservedSize: 32 * scale,
        getTitlesWidget: (v, meta) {
          final i = v.round();
          if (i < 0 || i >= labels.length || (v - i).abs() > 0.01 || i % every != 0) return const SizedBox.shrink();
          return SideTitleWidget(
            meta: meta,
            space: 4,
            fitInside: SideTitleFitInsideData.fromTitleMeta(meta, distanceFromEdge: 0),
            child: SizedBox(
              width: math.max(16, slot - 2),
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(labels[i], style: _small)),
            ),
          );
        },
      ),
    ),
  );
}

FlLine _dash(double _) => FlLine(color: AppColors.border, strokeWidth: 1, dashArray: [3, 3]);

class TrendChart extends StatelessWidget {
  const TrendChart({super.key, required this.labels, required this.series, this.counts, this.height = 220});
  final List<String> labels;
  final List<ChartSeries> series;
  final List<int>? counts;
  final double height;

  @override
  Widget build(BuildContext context) => _clampText(LayoutBuilder(builder: (context, box) {
        final every = math.max(1, (labels.length / math.max(2, box.maxWidth ~/ 56)).ceil());
        final (lo, hi, step) = _scale([for (final s in series) ...s.values.whereType<double>()]);
        return SizedBox(
          height: height,
          child: LineChart(LineChartData(
            minY: lo,
            maxY: hi,
            minX: 0,
            maxX: math.max(1, labels.length - 1).toDouble(),
            gridData: FlGridData(horizontalInterval: step, verticalInterval: every.toDouble(), getDrawingHorizontalLine: _dash, getDrawingVerticalLine: _dash),
            borderData: FlBorderData(show: false),
            titlesData: _titles(context, labels, box.maxWidth, true, every, step),
            lineTouchData: LineTouchData(
              touchTooltipData: LineTouchTooltipData(
                getTooltipColor: (_) => Colors.white,
                tooltipBorder: _tipBorder,
                fitInsideHorizontally: true,
                fitInsideVertically: true,
                maxContentWidth: 220,
                getTooltipItems: (spots) => [
                  for (var n = 0; n < spots.length; n++)
                    LineTooltipItem(
                      [
                        if (n == 0) labels[spots[n].x.toInt()],
                        '${series[spots[n].barIndex].name}: ${formatINR(spots[n].y)}',
                        if (n == spots.length - 1 && counts != null) 'Count: ${counts![spots[n].x.toInt()]}',
                      ].join('\n'),
                      _tip,
                    ),
                ],
              ),
            ),
            lineBarsData: [
              for (final s in series)
                LineChartBarData(
                  spots: [
                    for (var i = 0; i < s.values.length; i++)
                      s.values[i] == null ? FlSpot.nullSpot : FlSpot(i.toDouble(), s.values[i]!),
                  ],
                  color: s.color,
                  barWidth: s.dashed ? 1.5 : 2,
                  isCurved: true,
                  preventCurveOverShooting: true,
                  dashArray: s.dashed ? [4, 2] : null,
                  dotData: const FlDotData(show: false),
                  belowBarData: BarAreaData(
                    show: s.fill,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [s.color.withValues(alpha: s.dashed ? 0.15 : 0.25), s.color.withValues(alpha: 0)],
                      stops: const [0.05, 0.95],
                    ),
                  ),
                ),
            ],
          )),
        );
      }));
}

class ColumnChart extends StatelessWidget {
  const ColumnChart({super.key, required this.labels, required this.values, required this.tooltips, required this.color, this.currency = false, this.height = 180});
  final List<String> labels;
  final List<double> values;
  final List<String> tooltips;
  final Color color;
  final bool currency;
  final double height;

  @override
  Widget build(BuildContext context) => _clampText(LayoutBuilder(builder: (context, box) {
        final (lo, hi, step) = _scale(values);
        final width = math.max(6.0, math.min(36.0, (box.maxWidth - 60) / math.max(1, values.length) * 0.65));
        return SizedBox(
          height: height,
          child: BarChart(BarChartData(
            minY: lo,
            maxY: hi,
            alignment: BarChartAlignment.spaceAround,
            gridData: FlGridData(horizontalInterval: step, drawVerticalLine: false, getDrawingHorizontalLine: _dash),
            borderData: FlBorderData(show: false),
            titlesData: _titles(context, labels, box.maxWidth, currency, 1, step),
            barTouchData: BarTouchData(
              touchTooltipData: BarTouchTooltipData(
                getTooltipColor: (_) => Colors.white,
                tooltipBorder: _tipBorder,
                fitInsideHorizontally: true,
                fitInsideVertically: true,
                getTooltipItem: (group, _, _, _) => BarTooltipItem(tooltips[group.x], _tip),
              ),
            ),
            barGroups: [
              for (var i = 0; i < values.length; i++)
                BarChartGroupData(x: i, barRods: [
                  BarChartRodData(toY: values[i], color: color, width: width, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
                ]),
            ],
          )),
        );
      }));
}

/// The website's legend: round markers, text in the series colour.
class ChartLegend extends StatelessWidget {
  const ChartLegend({super.key, required this.items, this.fontSize = 10});
  final List<(String, Color)> items;
  final double fontSize;

  @override
  Widget build(BuildContext context) => Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 4, children: [
        for (final (label, color) in items)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 4),
            Flexible(child: Text(label, style: TextStyle(fontSize: fontSize, color: color))),
          ]),
      ]);
}

/// The website's vertical-layout bar charts: names on the left, amounts along the bottom.
class RankBars extends StatelessWidget {
  const RankBars({super.key, required this.items, this.labelWidth = 90, this.height = 220});
  final List<({String label, double value, Color color, String detail})> items;
  final double labelWidth;
  final double height;

  @override
  Widget build(BuildContext context) => _clampText(LayoutBuilder(builder: (context, box) {
        final scale = _scaleOf(context);
        final left = math.min(labelWidth * scale, box.maxWidth * 0.4);
        final plot = math.max(1.0, box.maxWidth - left - 24);
        final (_, hi, step) = _scale([for (final e in items) e.value]);
        final ticks = (hi / step).round();
        final axis = 18 * scale;
        final band = (height - axis) / math.max(1, items.length);
        final tickWidth = plot / math.max(1, ticks);
        return SizedBox(
          height: height,
          child: Stack(children: [
            Positioned(left: left, top: 0, width: plot + 1, bottom: axis, child: CustomPaint(painter: _DashedColumns(ticks))),
            for (var i = 0; i < items.length; i++)
              Positioned(
                left: 0,
                right: 0,
                top: band * i,
                height: band,
                child: Tooltip(
                  message: '${items[i].label}\n${items[i].detail}',
                  triggerMode: TooltipTriggerMode.tap,
                  showDuration: const Duration(seconds: 4),
                  decoration: BoxDecoration(color: Colors.white, border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(8)),
                  textStyle: _tip,
                  child: Row(children: [
                    SizedBox(
                      width: left,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Text(items[i].label,
                            textAlign: TextAlign.right, maxLines: band >= 28 * scale ? 2 : 1, overflow: TextOverflow.ellipsis, style: _small),
                      ),
                    ),
                    Container(
                      width: plot * (items[i].value / hi).clamp(0, 1),
                      height: band * 0.8,
                      decoration: BoxDecoration(color: items[i].color, borderRadius: const BorderRadius.horizontal(right: Radius.circular(3))),
                    ),
                  ]),
                ),
              ),
            for (var i = 0; i <= ticks; i++)
              Positioned(
                left: left + tickWidth * i - tickWidth / 2,
                width: tickWidth,
                bottom: 0,
                height: axis - 2,
                child: FittedBox(fit: BoxFit.scaleDown, child: Text(formatAxisINR(step * i), style: _small)),
              ),
          ]),
        );
      }));
}

class _DashedColumns extends CustomPainter {
  _DashedColumns(this.count);
  final int count;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.border
      ..strokeWidth = 1;
    for (var i = 0; i <= count; i++) {
      final x = count == 0 ? 0.0 : (size.width - 1) * i / count;
      for (var y = 0.0; y < size.height; y += 6) {
        canvas.drawLine(Offset(x, y), Offset(x, math.min(y + 3, size.height)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedColumns old) => old.count != count;
}

class PieSummary extends StatefulWidget {
  const PieSummary({super.key, required this.slices, this.donut = true, this.outer = 75, this.gap = 2, this.legendSize = 11});
  final List<({String label, double value, Color color, String detail})> slices;
  final bool donut;
  final double outer;
  final double gap;
  final double legendSize;

  @override
  State<PieSummary> createState() => _PieSummaryState();
}

class _PieSummaryState extends State<PieSummary> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    // Recharts runs anticlockwise from 3 o'clock, so draw the slices reversed.
    final shown = widget.slices.where((s) => s.value > 0).toList().reversed.toList();
    final selected = _selected != null && _selected! >= 0 && _selected! < shown.length ? shown[_selected!] : null;
    final inner = widget.donut ? 42.0 : 0.0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: 188,
        child: PieChart(PieChartData(
          centerSpaceRadius: inner,
          sectionsSpace: widget.gap,
          pieTouchData: PieTouchData(
            touchCallback: (event, response) {
              final i = response?.touchedSection?.touchedSectionIndex;
              if (i != null && i >= 0 && i != _selected) setState(() => _selected = i);
            },
          ),
          sections: [
            for (var i = 0; i < shown.length; i++)
              PieChartSectionData(
                value: shown[i].value,
                color: shown[i].color,
                showTitle: false,
                radius: widget.outer - inner + (i == _selected ? 6 : 0),
              ),
          ],
        )),
      ),
      if (selected != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('${selected.label}: ${selected.detail}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
        ),
      const SizedBox(height: 8),
      ChartLegend(items: [for (final s in widget.slices) (s.label, s.color)], fontSize: widget.legendSize),
    ]);
  }
}
