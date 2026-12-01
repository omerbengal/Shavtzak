import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/custom_hours_follow.dart';
import 'package:shavtzak/core/utils/event_stretch.dart';

WallInterval _w(String start, String end) =>
    WallInterval(parseWallMoment(start)!, parseWallMoment(end)!);

void main() {
  final oldStretch = _w('2026-12-06T08:00', '2026-12-06T18:00');

  HoursFollow follow(
    WallInterval current,
    WallInterval newStretch, {
    WallInterval? old,
    int shiftDays = 0,
  }) =>
      followEventTimes(
        current: current,
        oldStretch: old ?? oldStretch,
        newStretch: newStretch,
        shiftDays: shiftDays,
      );

  group('followEventTimes', () {
    test("Omer's example: a start at the old assembly moves to the new one",
        () {
      final result = follow(
        _w('2026-12-06T08:00', '2026-12-06T12:00'),
        _w('2026-12-06T08:30', '2026-12-06T18:00'),
      );
      expect(result.outcome, HoursFollowOutcome.followed);
      expect(result.window, _w('2026-12-06T08:30', '2026-12-06T12:00'));
    });

    test('an end at the old team end moves to the new one', () {
      final result = follow(
        _w('2026-12-06T13:00', '2026-12-06T18:00'),
        _w('2026-12-06T08:00', '2026-12-06T19:30'),
      );
      expect(result.window, _w('2026-12-06T13:00', '2026-12-06T19:30'));
    });

    test('both ends matched: the hours become the new event times', () {
      final result = follow(
        _w('2026-12-06T08:00', '2026-12-06T18:00'),
        _w('2026-12-06T07:00', '2026-12-06T17:00'),
      );
      expect(result.window, _w('2026-12-06T07:00', '2026-12-06T17:00'));
    });

    test('neither end matched: unmatched, nothing to follow', () {
      final result = follow(
        _w('2026-12-06T10:00', '2026-12-06T14:00'),
        _w('2026-12-06T08:30', '2026-12-06T18:00'),
      );
      expect(result.outcome, HoursFollowOutcome.unmatched);
      expect(result.window, isNull);
    });

    test('a match on an end the event did not change keeps that end', () {
      // The start moved; the hours ended with the event, whose end stayed.
      final result = follow(
        _w('2026-12-06T13:00', '2026-12-06T18:00'),
        _w('2026-12-06T08:30', '2026-12-06T18:00'),
      );
      expect(result.window, _w('2026-12-06T13:00', '2026-12-06T18:00'));
    });

    test('a start moved to or past the hours end is invalid', () {
      expect(
        follow(
          _w('2026-12-06T08:00', '2026-12-06T09:00'),
          _w('2026-12-06T10:00', '2026-12-06T18:00'),
        ).outcome,
        HoursFollowOutcome.invalid,
      );
      expect(
        follow(
          _w('2026-12-06T08:00', '2026-12-06T09:00'),
          _w('2026-12-06T09:00', '2026-12-06T18:00'),
        ).outcome,
        HoursFollowOutcome.invalid,
      );
    });

    test('an end moved before the hours start is invalid', () {
      final result = follow(
        _w('2026-12-06T16:00', '2026-12-06T18:00'),
        _w('2026-12-06T08:00', '2026-12-06T15:00'),
      );
      expect(result.outcome, HoursFollowOutcome.invalid);
      expect(result.window, isNull);
    });

    test('a move of days carries the unmatched end along', () {
      // Event 6.12 08:00 → 8.12 08:30; hours 6.12 08:00–12:00.
      final result = follow(
        _w('2026-12-06T08:00', '2026-12-06T12:00'),
        _w('2026-12-08T08:30', '2026-12-08T18:00'),
        shiftDays: 2,
      );
      expect(result.window, _w('2026-12-08T08:30', '2026-12-08T12:00'));
    });

    test('multi-day: an end on the last day follows the new last day', () {
      final old = _w('2026-12-06T08:00', '2026-12-08T20:00');
      final result = follow(
        _w('2026-12-07T09:00', '2026-12-08T20:00'),
        _w('2026-12-06T08:00', '2026-12-09T21:00'),
        old: old,
      );
      expect(result.window, _w('2026-12-07T09:00', '2026-12-09T21:00'));
    });

    test('same clock time on another day is not a match', () {
      final old = _w('2026-12-06T08:00', '2026-12-08T20:00');
      final result = follow(
        _w('2026-12-07T08:00', '2026-12-07T20:00'),
        _w('2026-12-06T08:30', '2026-12-08T20:30'),
        old: old,
      );
      expect(result.outcome, HoursFollowOutcome.unmatched);
    });

    test('an overnight event end (next day) matches and follows', () {
      final old = _w('2026-12-06T20:00', '2026-12-07T02:00');
      final result = follow(
        _w('2026-12-06T23:00', '2026-12-07T02:00'),
        _w('2026-12-06T20:00', '2026-12-07T03:00'),
        old: old,
      );
      expect(result.window, _w('2026-12-06T23:00', '2026-12-07T03:00'));
    });
  });
}
