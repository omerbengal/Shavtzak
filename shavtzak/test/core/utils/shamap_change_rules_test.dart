import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/shamap_change_rules.dart';
import 'package:shavtzak/data/models/shamap_change_model.dart';
import 'package:shavtzak/domain/entities/shamap_change.dart';

const full = ShamapDays('2026-12-10', '2026-12-12');
const oneDay = ShamapDays('2026-12-11', '2026-12-11');

ShamapChange change(
  String id, {
  String eventId = 'e1',
  DateTime? at,
  bool handled = false,
  bool prevAssigned = false,
  ShamapDays? prevDays,
  String prevLocation = 'היכל התרבות',
  bool assigned = true,
  ShamapDays? days = full,
  String location = 'היכל התרבות',
  bool eventDeleted = false,
}) =>
    ShamapChange(
      id: id,
      eventId: eventId,
      eventName: 'אירוע $eventId',
      memberId: 'm$id',
      memberName: 'חבר $id',
      prevAssigned: prevAssigned,
      prevDays: prevDays,
      prevLocation: prevLocation,
      assigned: assigned,
      days: days,
      location: location,
      eventDeleted: eventDeleted,
      at: at,
      byName: 'עומר',
      handled: handled,
    );

void main() {
  group('formatting', () {
    test('days read dd/MM/yyyy, one day alone', () {
      expect(formatShamapDays(full), '10/12/2026 - 12/12/2026');
      expect(formatShamapDays(oneDay), '11/12/2026');
    });

    test('the bottom line: assigned, removed, event deleted', () {
      expect(shamapChangeTitle(change('1')), 'שובץ/ה לאירוע');
      final removed = change('1',
          prevAssigned: true, prevDays: full, assigned: false, days: null);
      expect(removed.kind, ShamapChangeKind.unassigned);
      expect(shamapChangeTitle(removed), 'הוסר/ה מהאירוע');
      expect(shamapChangeDetails(removed), 'היה/תה רשום/ה ל: 10/12/2026 - 12/12/2026');
      expect(
          shamapChangeTitle(change('1',
              prevAssigned: true,
              prevDays: full,
              assigned: false,
              days: null,
              eventDeleted: true)),
          'האירוע נמחק');
    });

    test('a changed member: only what differs between the start and now', () {
      final days = change('1', prevAssigned: true, prevDays: full, days: oneDay);
      expect(days.kind, ShamapChangeKind.changed);
      expect(shamapChangeTitle(days),
          'הימים: 10/12/2026 - 12/12/2026 ← 11/12/2026');
      final both = change('1',
          prevAssigned: true,
          prevDays: full,
          days: oneDay,
          prevLocation: '',
          location: 'ב');
      expect(shamapChangeTitle(both),
          'הימים: 10/12/2026 - 12/12/2026 ← 11/12/2026 · המיקום: ללא מיקום ← ב');
      expect(shamapChangeDetails(both), 'ימים: 11/12/2026 · מיקום: ב');
    });

    test('assigned and moved while open still reads "assigned", with the current place', () {
      final row = change('1', prevLocation: 'א', location: 'ב');
      expect(shamapChangeTitle(row), 'שובץ/ה לאירוע');
      expect(shamapChangeDetails(row), 'ימים: 10/12/2026 - 12/12/2026 · מיקום: ב');
    });

    test('a row from the first preview (one step in `kind`) still reads', () {
      final old = ShamapChangeModel.fromMap('r1', {
        'eventId': 'e1',
        'kind': 'location',
        'days': {'from': '2026-12-10', 'to': '2026-12-10'},
        'location': 'ב',
        'prevLocation': 'א',
      });
      expect(shamapChangeTitle(old), 'המיקום: א ← ב');
      final added = ShamapChangeModel.fromMap('r2', {'kind': 'assigned'});
      expect(added.kind, ShamapChangeKind.assigned);
    });

    test('meta: time and who changed it last', () {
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
