import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/custom_hours.dart';
import 'package:shavtzak/core/utils/event_stretch.dart';

import '../../support/task_fixtures.dart';

/// Omer, 06/12/2026: in every Hebrew line, custom hours read with the START
/// on the LEFT and the END on the RIGHT.
void main() {
  double xOf(String text, int index) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: const TextStyle(fontSize: 14)),
      textDirection: TextDirection.rtl,
    )..layout();
    final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: index, extentOffset: index + 1));
    return boxes.first.left;
  }

  test('a range inside a Hebrew line: the start is left of the end', () {
    final line = 'שעות ${ltrHours('20:00–00:00')} · הערה';
    final start = line.indexOf('20:00');
    final end = line.indexOf('00:00', start + 5);
    expect(xOf(line, start), lessThan(xOf(line, end)));
  });

  test('without the isolate the order flips (why it is there)', () {
    const line = 'שעות 20:00–00:00 · הערה';
    final start = line.indexOf('20:00');
    final end = line.indexOf('00:00', start + 5);
    expect(xOf(line, start), greaterThan(xOf(line, end)));
  });

  test('weekdays on both ends keep the start on the left', () {
    final event = buildEvent(
        id: 'e', name: 'א', startDate: DateTime(2026, 10, 27), endDate: DateTime(2026, 10, 28));
    final window = WallInterval(DateTime.utc(2026, 10, 27, 22), DateTime.utc(2026, 10, 28, 2));
    final line = 'שעות מותאמות: ${formatCustomHoursByWeekday(window, event)}';
    final start = line.indexOf('22:00');
    final end = line.indexOf('02:00');
    expect(xOf(line, start), lessThan(xOf(line, end)));
  });

  test('one weekday, then the times left to right', () {
    final event = buildEvent(
        id: 'e', name: 'א', startDate: DateTime(2026, 10, 27), endDate: DateTime(2026, 10, 28));
    final window = WallInterval(DateTime.utc(2026, 10, 27, 14), DateTime.utc(2026, 10, 27, 23));
    final line = 'שעות מותאמות: ${formatCustomHoursByWeekday(window, event)}';
    expect(xOf(line, line.indexOf('14:00')), lessThan(xOf(line, line.indexOf('23:00'))));
  });
}
