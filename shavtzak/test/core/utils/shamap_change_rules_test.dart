import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/shamap_change_rules.dart';
import 'package:shavtzak/domain/entities/shamap_change.dart';

ShamapChange change(
  String id, {
  String eventId = 'e1',
  ShamapChangeKind kind = ShamapChangeKind.assigned,
  DateTime? at,
  bool handled = false,
  ShamapDays? days = const ShamapDays('2026-12-10', '2026-12-12'),
  ShamapDays? prevDays,
  String location = 'היכל התרבות',
  String? prevLocation,
}) =>
    ShamapChange(
      id: id,
      eventId: eventId,
      eventName: 'אירוע $eventId',
      memberId: 'm$id',
      memberName: 'חבר $id',
      kind: kind,
      days: days,
      prevDays: prevDays,
      location: location,
      prevLocation: prevLocation,
      at: at,
      byName: 'עומר',
      handled: handled,
    );

void main() {
  group('formatting', () {
    test('days read dd/MM/yyyy, one day alone', () {
      expect(formatShamapDays(const ShamapDays('2026-12-10', '2026-12-12')),
          '10/12/2026 - 12/12/2026');
      expect(formatShamapDays(const ShamapDays('2026-12-10', '2026-12-10')),
          '10/12/2026');
    });

    test('each kind has its title', () {
      expect(shamapChangeTitle(change('1')), 'שובץ/ה לאירוע');
      expect(shamapChangeTitle(change('1', kind: ShamapChangeKind.unassigned)),
          'הוסר/ה מהאירוע');
      expect(
          shamapChangeTitle(change('1', kind: ShamapChangeKind.eventDeleted)),
          'האירוע נמחק');
      expect(
        shamapChangeTitle(change('1',
            kind: ShamapChangeKind.days,
            prevDays: const ShamapDays('2026-12-10', '2026-12-12'),
            days: const ShamapDays('2026-12-11', '2026-12-11'))),
        'הימים השתנו: 10/12/2026 - 12/12/2026 ← 11/12/2026',
      );
      expect(
        shamapChangeTitle(change('1',
            kind: ShamapChangeKind.location, prevLocation: '', location: 'ב')),
        'המיקום השתנה: ללא מיקום ← ב',
      );
    });

    test('details: days + place to enter, or what was entered for a removal', () {
      expect(shamapChangeDetails(change('1')),
          'ימים: 10/12/2026 - 12/12/2026 · מיקום: היכל התרבות');
      expect(
        shamapChangeDetails(change('1',
            kind: ShamapChangeKind.unassigned,
            days: null,
            prevDays: const ShamapDays('2026-12-10', '2026-12-10'))),
        'היה/תה רשום/ה ל: 10/12/2026',
      );
    });

    test('meta: time and who changed it', () {
      expect(shamapChangeMeta(change('1', at: DateTime(2026, 12, 2, 9, 5))),
          '02/12 09:05 · עומר');
    });
  });

  group('groupShamapChanges', () {
    final t1 = DateTime(2026, 12, 2, 9);
    final t2 = DateTime(2026, 12, 2, 10);
    final t3 = DateTime(2026, 12, 2, 11);

    test('open rows by event, the event with the newest row first', () {
      final groups = groupShamapChanges([
        change('a', eventId: 'e1', at: t1),
        change('b', eventId: 'e2', at: t2),
        change('c', eventId: 'e1', at: t3),
        change('d', eventId: 'e2', at: t3, handled: true),
      ], showHandled: false);
      expect(groups.map((g) => g.eventId), ['e1', 'e2']);
      expect(groups.first.changes.map((c) => c.id), ['c', 'a']);
      expect(groups.last.changes.map((c) => c.id), ['b']);
    });

    test('showHandled adds the handled rows', () {
      final groups = groupShamapChanges(
          [change('a', at: t1), change('b', at: t2, handled: true)],
          showHandled: true);
      expect(groups.single.changes.map((c) => c.id), ['b', 'a']);
    });

    test('a row ticked here is hidden before the stream catches up', () {
      final rows = [change('a', at: t1), change('b', at: t2)];
      final groups =
          groupShamapChanges(rows, showHandled: false, pending: {'a': true});
      expect(groups.single.changes.map((c) => c.id), ['b']);
      expect(openShamapCount(rows, pending: {'a': true}), 1);
    });

    test('an undo shows the row again even if the stream says handled', () {
      final rows = [change('a', at: t1, handled: true)];
      final groups =
          groupShamapChanges(rows, showHandled: false, pending: {'a': false});
      expect(groups.single.changes.single.handled, isFalse);
      expect(openShamapCount(rows, pending: {'a': false}), 1);
    });

    test('a row without a server time yet sorts first', () {
      final groups = groupShamapChanges(
          [change('a', at: t3), change('b')], showHandled: false);
      expect(groups.single.changes.map((c) => c.id), ['b', 'a']);
    });
  });
}
