import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/custom_hours.dart';
import 'package:shavtzak/core/utils/event_stretch.dart';

import '../../support/task_fixtures.dart';

/// Omer, 20/12/2026 (msg 15041): custom hours read right to left like the
/// Hebrew around them, the START on the RIGHT and the END on the LEFT.
void main() {
  setUpAll(() async {
    final bytes = File('assets/fonts/Rubik-Medium.ttf').readAsBytesSync();
    await (FontLoader('Rubik')
          ..addFont(Future.value(ByteData.sublistView(bytes))))
        .load();
  });

  /// Where [part] of [text] is painted: the box of its first character.
  TextBox boxOf(String text, String part,
      {TextDirection direction = TextDirection.rtl,
      double maxWidth = double.infinity}) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(fontFamily: 'Rubik', fontSize: 16),
      ),
      textDirection: direction,
    )..layout(maxWidth: maxWidth);
    addTearDown(painter.dispose);
    final index = text.indexOf(part);
    expect(index, isNonNegative, reason: '"$part" is not in "$text"');
    return painter
        .getBoxesForSelection(
            TextSelection(baseOffset: index, extentOffset: index + 1))
        .first;
  }

  /// [parts] follow each other from right to left on one line.
  void expectRightToLeft(String line, List<String> parts,
      {TextDirection direction = TextDirection.rtl}) {
    final boxes = [
      for (final part in parts) boxOf(line, part, direction: direction)
    ];
    for (var i = 1; i < boxes.length; i++) {
      expect(boxes[i].top, boxes[0].top);
      expect(boxes[i].left, lessThan(boxes[i - 1].left),
          reason: '"${parts[i]}" should be left of "${parts[i - 1]}"');
    }
  }

  // 22.12.2026 is a Tuesday.
  final event = buildEvent(
      id: 'e',
      name: 'א',
      startDate: DateTime(2026, 12, 22),
      endDate: DateTime(2026, 12, 23));
  final sameDay = WallInterval(
      DateTime.utc(2026, 12, 22, 8, 30), DateTime.utc(2026, 12, 22, 18, 45));
  final acrossDays = WallInterval(
      DateTime.utc(2026, 12, 22, 14), DateTime.utc(2026, 12, 23, 19));

  test('one day: the weekday, the start, the end, then the note', () {
    expectRightToLeft(
        'שעות ${formatCustomHoursByWeekday(sameDay, event)} · הערה',
        ['שעות', 'יום', '08:30', '18:45', 'הערה']);
  });

  test('across days: the first day and its time, then the second', () {
    expectRightToLeft(
        'שעות ${formatCustomHoursByWeekday(acrossDays, event)} · הערה',
        ['שעות', "ג'", '14:00', "ד'", '19:00', 'הערה']);
  });

  test('with dates: each date before its time, the start first', () {
    expectRightToLeft('שעות מותאמות: ${formatCustomHours(acrossDays)}',
        ['שעות', '22.12', '14:00', '23.12', '19:00']);
    expectRightToLeft('שעות מותאמות: ${formatCustomHours(sameDay)}',
        ['שעות', '22.12', '08:30', '18:45']);
  });

  test('the order holds inside a left-to-right paragraph too', () {
    expectRightToLeft(formatCustomHours(acrossDays),
        ['22.12', '14:00', '23.12', '19:00'],
        direction: TextDirection.ltr);
  });

  test('a narrow column wraps between the days, never inside one', () {
    final line = 'שעות ${formatCustomHoursByWeekday(acrossDays, event)}';
    final whole = formatCustomHoursByWeekday(acrossDays, event);
    // The chip of the two-column picture: too narrow for the whole range.
    for (final width in const [130.0, 150.0, 170.0, 185.0]) {
      TextBox at(String part) => boxOf(line, part, maxWidth: width);
      expect(at('14:00').top, at("ג'").top, reason: '$width: $whole');
      expect(at('19:00').top, at("ד'").top, reason: '$width: $whole');
      expect(at("ד'").top, greaterThan(at('14:00').top), reason: '$width');
      expect(at('19:00').left, lessThan(at("ד'").left), reason: '$width');
    }
  });

  test('a narrow column keeps the range of one day on one line', () {
    final line = 'שעות ${formatCustomHoursByWeekday(sameDay, event)} · הערה';
    for (final width in const [110.0, 130.0, 150.0, 170.0, 185.0]) {
      expect(boxOf(line, '18:45', maxWidth: width).top,
          boxOf(line, '08:30', maxWidth: width).top,
          reason: '$width');
    }
  });
}
