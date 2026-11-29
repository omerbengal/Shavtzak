import 'package:flutter/material.dart';

import '../../../../core/utils/mgr_task_stats.dart';

/// The colours of each chart's columns (the prototype's, from the app's
/// palette: blue = updated, reds = quiet / late, green = done).
const Map<MgrChart, List<Color>> mgrChartColors = {
  MgrChart.created: [Color(0xFFFB8C00)],
  MgrChart.statusUpdate: [
    Color(0xFF1976D2),
    Color(0xFF1976D2),
    Color(0xFF1976D2),
    Color(0xFFE53935),
    Color(0xFFB71C1C),
  ],
  MgrChart.byUrgency: [Color(0xFFC62828), Color(0xFF90A4AE), Color(0xFF039BE5)],
  MgrChart.highQuiet: [Color(0xFFC62828)],
  MgrChart.late: [
    Color(0xFFFFB74D),
    Color(0xFFFB8C00),
    Color(0xFFF4511E),
    Color(0xFFE53935),
    Color(0xFFB71C1C),
  ],
  MgrChart.closed: [Color(0xFF43A047)],
};

/// Vertical columns with the count above each one. A tap selects a column
/// (again = clears); the selected one is outlined and the others dimmed.
class MgrColumnChart extends StatelessWidget {
  const MgrColumnChart({
    super.key,
    required this.chart,
    required this.counts,
    required this.selected,
    required this.onTap,
  });

  final MgrChart chart;
  final List<int> counts;
  final int? selected;
  final void Function(int column) onTap;

  static const double barArea = 105;

  @override
  Widget build(BuildContext context) {
    final colors = mgrChartColors[chart]!;
    final max = counts.fold<int>(1, (m, n) => n > m ? n : m);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: barArea + 30,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < counts.length; i++)
                Expanded(
                  child: Opacity(
                    opacity: selected != null && selected != i ? 0.3 : 1,
                    child: InkWell(
                      key: Key('mgr-col-${chart.name}-$i'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => onTap(i),
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        padding: const EdgeInsets.only(bottom: 2, left: 1, right: 1),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: selected == i ? const Color(0xFF0D47A1) : Colors.transparent,
                            width: 2,
                          ),
                          color: selected == i ? const Color(0xFFE3F2FD) : null,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text('${counts[i]}',
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                            const SizedBox(height: 2),
                            Container(
                              constraints: const BoxConstraints(maxWidth: 44),
                              height: (barArea * counts[i] / max).clamp(3, barArea).toDouble(),
                              decoration: BoxDecoration(
                                color: colors[i < colors.length ? i : 0],
                                borderRadius: const BorderRadius.vertical(top: Radius.circular(5)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final label in chart.columns)
              Expanded(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: Color(0xFF424242), height: 1.2),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
