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

    test('assigned, removed, event deleted: one before/after line', () {
      expect(shamapChangeLines(change('1')),
          ['- לפני: לא משובץ/ת ----> אחרי: משובץ/ת ל-10/12/2026 - 12/12/2026']);
      final removed = change('1',
          prevAssigned: true, prevDays: full, assigned: false, days: null);
      expect(removed.kind, ShamapChangeKind.unassigned);
      expect(shamapChangeLines(removed),
          ['- לפני: משובץ/ת ל-10/12/2026 - 12/12/2026 ----> אחרי: לא משובץ/ת']);
      expect(
          shamapChangeLines(change('1',
              prevAssigned: true,
              prevDays: full,
              assigned: false,
              days: null,
              eventDeleted: true)),
          [
            '- לפני: משובץ/ת ל-10/12/2026 - 12/12/2026 ----> אחרי: האירוע נמחק'
          ]);
    });

    test('a changed member: a list, one line per change', () {
      final both = change('1',
          prevAssigned: true,
          prevDays: full,
          days: oneDay,
          prevLocation: '',
          location: 'ב');
      expect(both.kind, ShamapChangeKind.changed);
      expect(shamapChangeLines(both), [
        '- לפני: 10/12/2026 - 12/12/2026 ----> אחרי: 11/12/2026',
        '- לפני: ללא מיקום ----> אחרי: ב',
      ]);
    });

    test('assigned and moved while open: only the assignment, no place', () {
      expect(shamapChangeLines(change('1', prevLocation: 'א', location: 'ב')),
          ['- לפני: לא משובץ/ת ----> אחרי: משובץ/ת ל-10/12/2026 - 12/12/2026']);
    });

    test('a row from the first preview (one step in `kind`) still reads', () {
      final old = ShamapChangeModel.fromMap('r1', {
        'eventId': 'e1',
        'kind': 'location',
        'days': {'from': '2026-12-10', 'to': '2026-12-10'},
        'location': 'ב',
        'prevLocation': 'א',
      });
      expect(shamapChangeLines(old), ['- לפני: א ----> אחרי: ב']);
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
      final groups = groupShamapChanges([change('a', at: t3), change('b')],
          showHandled: false);
      expect(groups.single.changes.map((c) => c.id), ['b', 'a']);
    });
  });
}
