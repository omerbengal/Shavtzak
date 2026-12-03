import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/shamap_change_rules.dart';
import 'package:shavtzak/data/models/shamap_change_model.dart';
import 'package:shavtzak/domain/entities/event.dart';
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
  List<List<String>> read(ShamapChange c) => [
        for (final line in shamapChangeLines(c))
          [line.label, line.before, line.after, shamapMarkLine(line.mark)],
      ];
  final at = DateTime(2026, 12, 2, 9, 5);

  group('change lines', () {
    test('header hours: report time and estimated team end, never gathering',
        () {
      Event event({String team = ''}) => Event(
            id: 'e',
            name: 'א',
            startDate: DateTime(2026, 12, 10),
            endDate: DateTime(2026, 12, 10),
            startTime: '19:00',
            endTime: '22:00',
            teamEndTime: team,
            assemblyTime: '17:00',
            requiresArmed: false,
            roleRequirements: const {},
            createdAt: DateTime(2026, 12, 1),
            updatedAt: DateTime(2026, 12, 1),
          );
      expect(shamapEventTimes(event(team: '23:00')),
          'התייצבות: 17:00 | סיום צוות משוער: 23:00');
      expect(shamapEventTimes(event()), 'התייצבות: 17:00');
    });

    test('days as the header writes them: d.M, a range with –', () {
      // Earlier day first, as a left-to-right island in the RTL row.
      expect(shortShamapDays(full), '\u206610.12–12.12\u2069');
      expect(shortShamapDays(oneDay), '11.12');
    });

    test('assigned, removed, event deleted: one line about the assignment', () {
      expect(read(change('1', at: at)), [
        [
          'שיבוץ',
          'לא משובץ/ת',
          'משובץ/ת \u206610.12–12.12\u2069',
          '(עומר · 02/12 09:05)'
        ],
      ]);
      final removed = change('1',
          prevAssigned: true, prevDays: full, assigned: false, days: null);
      expect(removed.kind, ShamapChangeKind.unassigned);
      expect(read(removed).single.sublist(0, 3),
          ['שיבוץ', 'משובץ/ת \u206610.12–12.12\u2069', 'הוסר/ה']);
      expect(
          read(change('1',
                  prevAssigned: true,
                  prevDays: full,
                  assigned: false,
                  days: null,
                  eventDeleted: true))
              .single[2],
          'האירוע נמחק');
    });

    // Omer, msg 8667: a deleted event is bigger than a removal.
    test('event deleted: one alarm line, the days the member had', () {
      final wasAssigned = shamapChangeLines(change('1',
              prevAssigned: true,
              prevDays: oneDay,
              assigned: false,
              days: oneDay,
              eventDeleted: true))
          .single;
      expect([wasAssigned.label, wasAssigned.before, wasAssigned.after],
          ['שיבוץ', 'משובץ/ת 11.12', 'האירוע נמחק']);
      expect(wasAssigned.alarm, isTrue);
      // Assigned only since the row opened: still the days they had.
      final newlyAssigned = shamapChangeLines(change('1',
              prevAssigned: false,
              assigned: false,
              days: full,
              eventDeleted: true))
          .single;
      expect(newlyAssigned.before, 'משובץ/ת \u206610.12–12.12\u2069');
      expect(newlyAssigned.alarm, isTrue);
      expect(shamapChangeLines(change('1', at: at)).single.alarm, isFalse);
    });

    test('a group whose rows say the event was deleted', () {
      final groups = groupShamapChanges([
        change('a', eventId: 'e1', eventDeleted: true, assigned: false),
        change('b', eventId: 'e2'),
      ], showHandled: false);
      expect({for (final g in groups) g.eventId: shamapGroupEventDeleted(g)},
          {'e1': true, 'e2': false});
    });

    test('a changed member: one line per change, each with its own who / when',
        () {
      final both = ShamapChange(
        id: '1',
        eventId: 'e1',
        eventName: 'א',
        memberId: 'm',
        memberName: 'חבר',
        prevAssigned: true,
        prevDays: full,
        prevLocation: '',
        assigned: true,
        days: oneDay,
        location: 'ב',
        at: at,
        byName: 'עומר',
        marks: {
          'days': ShamapMark(at: DateTime(2026, 12, 1, 8, 0), byName: 'דנה'),
        },
      );
      expect(both.kind, ShamapChangeKind.changed);
      expect(read(both), [
        ['ימים', '\u206610.12–12.12\u2069', '11.12', '(דנה · 01/12 08:00)'],
        // No mark stored for the place: the row's last change stands in.
        ['מיקום', 'ללא מיקום', 'ב', '(עומר · 02/12 09:05)'],
      ]);
    });

    test('assigned and moved while open: only the assignment, no place', () {
      expect(read(change('1', prevLocation: 'א', location: 'ב')).single[0],
          'שיבוץ');
    });

    test('a row from the first preview (one step in `kind`) still reads', () {
      final old = ShamapChangeModel.fromMap('r1', {
        'eventId': 'e1',
        'kind': 'location',
        'days': {'from': '2026-12-10', 'to': '2026-12-10'},
        'location': 'ב',
        'prevLocation': 'א',
      });
      expect(read(old).single.sublist(0, 3), ['מיקום', 'א', 'ב']);
      final added = ShamapChangeModel.fromMap('r2', {'kind': 'assigned'});
      expect(added.kind, ShamapChangeKind.assigned);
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
