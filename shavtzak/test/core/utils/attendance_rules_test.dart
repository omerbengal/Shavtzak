import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/constants/role_types.dart';
import 'package:shavtzak/core/utils/attendance_rules.dart';
import 'package:shavtzak/domain/entities/assignment.dart';
import 'package:shavtzak/domain/entities/category.dart';
import 'package:shavtzak/domain/entities/event_attendance.dart';

import '../../support/task_fixtures.dart';

Assignment _assign(
  String memberId, {
  String eventId = 'e1',
  String role = 'medic',
  String name = '',
  String? start,
  String? end,
}) =>
    Assignment(
      id: '$eventId-$memberId-$role',
      eventId: eventId,
      teamMemberId: memberId,
      roleType: role,
      slotIndex: 0,
      status: AssignmentStatus.confirmed,
      notes: '',
      customStartAt: start,
      customEndAt: end,
      createdAt: DateTime(2026, 12, 1),
      updatedAt: DateTime(2026, 12, 1),
      teamMember: buildMember(id: memberId, name: name.isEmpty ? memberId : name),
    );

EventAttendance _mark(String memberId, {bool arrived = true, String eventId = 'e1'}) =>
    EventAttendance(eventId: eventId, memberId: memberId, arrived: arrived);

void main() {
  group('which events are open for marking', () {
    final oneDay = buildEvent(id: 'a', name: 'א', startDate: DateTime(2026, 12, 2));
    final twoDays = buildEvent(
        id: 'b', name: 'ב', startDate: DateTime(2026, 12, 1), endDate: DateTime(2026, 12, 2));
    final tomorrow = buildEvent(id: 'c', name: 'ג', startDate: DateTime(2026, 12, 3));
    final yesterday = buildEvent(id: 'd', name: 'ד', startDate: DateTime(2026, 12, 1));
    final onHold =
        buildEvent(id: 'e', name: 'ה', startDate: DateTime(2026, 12, 2), isDeactivated: true);

    test('from the very start of the day, not from the report time', () {
      expect(isEventOnDay(oneDay, DateTime(2026, 12, 2, 0, 1)), isTrue);
      expect(isEventOnDay(oneDay, DateTime(2026, 12, 2, 23, 59)), isTrue);
      expect(isEventOnDay(oneDay, DateTime(2026, 12, 3, 0, 0)), isFalse);
    });

    test('a multi-day event on every one of its days', () {
      expect(isEventOnDay(twoDays, DateTime(2026, 12, 1, 9)), isTrue);
      expect(isEventOnDay(twoDays, DateTime(2026, 12, 2, 9)), isTrue);
      expect(isEventOnDay(twoDays, DateTime(2026, 11, 30, 23)), isFalse);
    });

    test('today only: no past, no future, nothing on hold', () {
      final shown = attendanceEvents(
          [tomorrow, oneDay, yesterday, onHold, twoDays], DateTime(2026, 12, 2, 8));
      expect(shown.map((e) => e.id), ['b', 'a']);
    });

    test('the meter shows once the first day has come', () {
      expect(hasEventDayCome(tomorrow, DateTime(2026, 12, 2, 23)), isFalse);
      expect(hasEventDayCome(tomorrow, DateTime(2026, 12, 3)), isTrue);
      expect(hasEventDayCome(yesterday, DateTime(2026, 12, 2)), isTrue);
    });
  });

  group('rows', () {
    test('a member assigned twice is one row with both roles, counted once', () {
      final rows = attendanceRows([
        _assign('p1', role: 'medic', name: 'רון'),
        _assign('p1', role: 'driver', name: 'רון'),
        _assign('p2', name: 'אבי'),
      ], [_mark('p1')]);
      expect(rows.map((r) => r.memberId), ['p2', 'p1']); // by name
      expect(rows.last.roleKeys, ['medic', 'driver']);
      expect(rows.last.arrived, isTrue);
      expect(countRows(rows), const AttendanceCount(arrived: 1, total: 2));
    });

    test('custom hours come from the assignment that has them', () {
      final rows = attendanceRows([
        _assign('p1', role: 'medic'),
        _assign('p1', role: 'driver', start: '2026-12-02T14:00', end: '2026-12-02T20:00'),
      ], const []);
      expect(rows.single.customWindow, isNotNull);
      expect(rows.single.customWindow!.start.hour, 14);
    });

    test('a member marked then removed from the event is neither row nor count', () {
      final rows = attendanceRows([_assign('p2')], [_mark('p1'), _mark('p2', arrived: false)]);
      expect(rows.map((r) => r.memberId), ['p2']);
      expect(countRows(rows), const AttendanceCount(arrived: 0, total: 1));
    });

    test('search by name and "only who has not arrived"', () {
      final rows = attendanceRows([
        _assign('p1', name: 'רון לוי'),
        _assign('p2', name: 'אבי כהן'),
      ], [_mark('p1')]);
      expect(filterAttendanceRows(rows, query: 'לוי').map((r) => r.memberId), ['p1']);
      expect(filterAttendanceRows(rows, onlyMissing: true).map((r) => r.memberId), ['p2']);
      expect(filterAttendanceRows(rows, query: 'לוי', onlyMissing: true), isEmpty);
    });
  });

  test('per-event counts for the managers screen', () {
    final counts = attendanceByEvent([
      _assign('p1'),
      _assign('p1', role: 'driver'),
      _assign('p2'),
      _assign('p3', eventId: 'e2'),
    ], [
      _mark('p1'),
      _mark('p9'), // no longer assigned
      _mark('p3', eventId: 'e2', arrived: false),
    ]);
    expect(counts['e1'], const AttendanceCount(arrived: 1, total: 2));
    expect(counts['e2'], const AttendanceCount(arrived: 0, total: 1));
    expect(counts['e3'], isNull);
  });

  group('the events list: categories and search', () {
    Category cat(String id, String name, int order) => Category(
          id: id,
          name: name,
          sortOrder: order,
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
        );
    final shows = cat('c1', 'מופעים', 2);
    final tours = cat('c2', 'סיורים', 1);

    test('events sit under their category, in the categories order, the rest last', () {
      final a = buildEvent(id: 'a', categoryId: 'c1');
      final b = buildEvent(id: 'b', categoryId: 'c2');
      final c = buildEvent(id: 'c', categoryId: null);
      final d = buildEvent(id: 'd', categoryId: 'gone');
      final groups = groupAttendanceEvents([a, b, c, d], [shows, tours]);
      expect(groups.map((g) => g.title), ['סיורים', 'מופעים', 'אירועים ללא קטגוריה']);
      expect(groups.last.events.map((e) => e.id), ['c', 'd']);
    });

    test('a category with no event today has no section', () {
      final groups = groupAttendanceEvents([buildEvent(id: 'a', categoryId: 'c1')], [shows, tours]);
      expect(groups.map((g) => g.title), ['מופעים']);
    });

    test('search matches the name, the category or the location', () {
      final event = buildEvent(name: 'ערב הוקרה');
      bool hit(String q) => attendanceEventMatches(event,
          query: q, categoryName: 'מופעים', location: 'היכל התרבות, חיפה');
      expect(hit(''), isTrue);
      expect(hit('הוקרה'), isTrue);
      expect(hit('מופע'), isTrue);
      expect(hit('חיפה'), isTrue);
      expect(hit('אילת'), isFalse);
    });
  });

  group('self check-in in השיבוצים שלי', () {
    // Assembly 16:00, team end 23:00, on 03/12.
    final event = buildEvent(startDate: DateTime(2026, 12, 3)).copyWith(teamEndTime: '23:00');
    DateTime at(int day, int hour, [int minute = 0]) => DateTime.utc(2026, 12, day, hour, minute);

    test('the button is there from two hours before assembly up to the team end', () {
      expect(selfCheckInState(event, null, at(3, 13, 59)), SelfCheckInState.hidden);
      expect(selfCheckInState(event, null, at(3, 14)), SelfCheckInState.open);
      expect(selfCheckInState(event, null, at(3, 16)), SelfCheckInState.open);
      expect(selfCheckInState(event, null, at(3, 22, 59)), SelfCheckInState.open);
      expect(selfCheckInState(event, null, at(3, 23)), SelfCheckInState.hidden);
    });

    test('marked arrived (by himself or a manager) shows the arrived line, any time', () {
      final mark = _mark('m1');
      expect(selfCheckInState(event, mark, at(3, 17)), SelfCheckInState.arrived);
      expect(selfCheckInState(event, mark, at(4, 9)), SelfCheckInState.arrived);
    });

    test("a manager's unmark opens the button again inside the window", () {
      final unmarked = _mark('m1', arrived: false);
      expect(selfCheckInState(event, unmarked, at(3, 17)), SelfCheckInState.open);
    });

    test('an event on hold never opens', () {
      final onHold = event.copyWith(isDeactivated: true);
      expect(selfCheckInState(onHold, null, at(3, 17)), SelfCheckInState.hidden);
    });

    test('a multi-day event is open through the nights, to the last day team end', () {
      final twoDays = event.copyWith(endDate: DateTime(2026, 12, 4), teamEndTime: '12:00');
      expect(selfCheckInState(twoDays, null, at(4, 2)), SelfCheckInState.open);
      expect(selfCheckInState(twoDays, null, at(4, 11, 59)), SelfCheckInState.open);
      expect(selfCheckInState(twoDays, null, at(4, 12)), SelfCheckInState.hidden);
    });

    test('the next moment the button appears or goes', () {
      expect(nextSelfCheckInChange(event, at(3, 10)), at(3, 14));
      expect(nextSelfCheckInChange(event, at(3, 14)), at(3, 23));
      expect(nextSelfCheckInChange(event, at(3, 17)), at(3, 23));
      expect(nextSelfCheckInChange(event, at(3, 23)), isNull);
    });

    test('a self mark is one the member made for himself', () {
      const self = EventAttendance(eventId: 'e1', memberId: 'p1', arrived: true, markedById: 'p1');
      const byManager = EventAttendance(eventId: 'e1', memberId: 'p1', arrived: true, markedById: 'm9');
      expect(isSelfMark(self), isTrue);
      expect(isSelfMark(byManager), isFalse);
    });
  });

  group('past events (read only, msg 8616)', () {
    final now = DateTime(2026, 12, 3, 9);
    final today = buildEvent(id: 't', name: 'היום', startDate: DateTime(2026, 12, 3));
    final yesterday = buildEvent(id: 'y', name: 'אתמול', startDate: DateTime(2026, 12, 2));
    final spanning = buildEvent(
        id: 's', name: 'עד היום', startDate: DateTime(2026, 12, 1), endDate: DateTime(2026, 12, 3));
    final lastWeek = buildEvent(
        id: 'w', name: 'שבוע שעבר', startDate: DateTime(2026, 11, 24), endDate: DateTime(2026, 11, 26));
    final older = buildEvent(id: 'o', name: 'ישן', startDate: DateTime(2026, 11, 25));
    final onHold = buildEvent(
        id: 'h', name: 'בהמתנה', startDate: DateTime(2026, 12, 1), isDeactivated: true);
    final future = buildEvent(id: 'f', name: 'מחר', startDate: DateTime(2026, 12, 4));

    test('only events whose last day has passed, latest end first, nothing on hold', () {
      final past = pastAttendanceEvents(
          [older, today, lastWeek, yesterday, spanning, onHold, future], now);
      expect(past.map((e) => e.id), ['y', 'w', 'o']);
    });

    test('an event is past from the day after its last day', () {
      expect(isPastAttendanceEvent(yesterday, now), isTrue);
      expect(isPastAttendanceEvent(spanning, now), isFalse);
      expect(isPastAttendanceEvent(future, now), isFalse);
    });
  });

  group('future events (read only, 06/12/2026)', () {
    final now = DateTime(2026, 12, 3, 9);
    final today = buildEvent(id: 't', name: 'היום', startDate: DateTime(2026, 12, 3));
    final spanning = buildEvent(
        id: 's', name: 'עד מחר', startDate: DateTime(2026, 12, 2), endDate: DateTime(2026, 12, 4));
    final yesterday = buildEvent(id: 'y', name: 'אתמול', startDate: DateTime(2026, 12, 2));
    final tomorrow = buildEvent(id: 'f1', name: 'מחר', startDate: DateTime(2026, 12, 4));
    final tomorrowB = buildEvent(id: 'f0', name: 'א מחר', startDate: DateTime(2026, 12, 4));
    final nextWeek = buildEvent(
        id: 'f2', name: 'שבוע הבא', startDate: DateTime(2026, 12, 10), endDate: DateTime(2026, 12, 11));
    final onHold = buildEvent(
        id: 'h', name: 'בהמתנה', startDate: DateTime(2026, 12, 5), isDeactivated: true);

    test('only events starting after today, nearest first, nothing on hold', () {
      final future = futureAttendanceEvents(
          [nextWeek, today, tomorrow, spanning, yesterday, onHold, tomorrowB], now);
      expect(future.map((e) => e.id), ['f0', 'f1', 'f2']);
    });

    test("an event on its day (also one that started earlier) is today's, not future", () {
      final at = DateTime(2026, 12, 3, 0, 0);
      expect(futureAttendanceEvents([today, spanning], at), isEmpty);
      expect(attendanceEvents([today, spanning], at).map((e) => e.id), ['s', 't']);
    });

    test('the list is judged again at midnight while future events wait', () {
      final at = DateTime(2026, 12, 3, 23, 0);
      // Today's event ended at 22:00, so only midnight is left.
      expect(nextAttendanceListChange(const [], [tomorrow], at),
          DateTime.utc(2026, 12, 4));
      expect(nextAttendanceListChange([today], const [], at), isNull);
      // 09:00: today's end (22:00) comes before midnight.
      expect(nextAttendanceListChange([today], [tomorrow], now),
          DateTime.utc(2026, 12, 3, 22));
    });
  });

  group('a "שיבוץ מרובה" member is a row per assignment (06/12/2026)', () {
    Assignment multi(String id, int slot, {String role = 'medic'}) =>
        _assign('p3', role: role, name: 'תגבורת').copyWith(
          id: id,
          slotIndex: slot,
          teamMember: buildMember(id: 'p3', name: 'תגבורת')
              .copyWith(allowMultipleAssignments: true),
        );

    test('several assignments split; one stays a single row', () {
      final rows = attendanceRows([
        multi('a2', 1),
        multi('a1', 0),
        _assign('p1', name: 'אבי'),
        _assign('p1', name: 'אבי', role: 'driver'),
      ], [
        const EventAttendance(eventId: 'e1', memberId: 'p3', assignmentId: 'a1', arrived: true),
        // The member's whole-event mark does not tick a split row.
        const EventAttendance(eventId: 'e1', memberId: 'p3', arrived: true),
      ]);
      expect(rows.map((r) => r.key), ['p1', 'p3_a1', 'p3_a2']);
      expect(rows[0].roleKeys, ['medic', 'driver']); // a regular member: one row
      expect(rows[1].arrived, isTrue);
      expect(rows[2].arrived, isFalse);
      expect(attendanceRows([multi('a1', 0)], const []).single.key, 'p3');
    });

    test('the managers screen counts the same rows', () {
      final counts = attendanceByEvent(
        [multi('a1', 0), multi('a2', 1), _assign('p1')],
        const [
          EventAttendance(eventId: 'e1', memberId: 'p3', assignmentId: 'a2', arrived: true),
          EventAttendance(eventId: 'e1', memberId: 'p1', arrived: true),
        ],
      );
      expect(counts['e1']!.arrived, 2);
      expect(counts['e1']!.total, 3);
    });
  });

  group('report1 (העתקה לדוח 1, msg 9908)', () {
    test('nobody absent = no absent section (msg 9917); no location = the date first', () {
      final text = report1Text(
        eventName: 'ערב הוקרה',
        location: '',
        now: DateTime(2026, 12, 6, 17, 3),
        present: const ['א', 'ב'],
        absent: const [],
      );
      expect(text.split('\n'), [
        '*דוח 1 - אירוע ערב הוקרה*',
        '6.12.2026, נכון לשעה 17:03:',
        '',
        report1Separator,
        '',
        '*נוכחים באירוע:*',
        'א',
        'ב',
        '',
        report1Separator,
      ]);
    });

    test('nobody present reads אין; the location has no ב before it (msg 9917)', () {
      final text = report1Text(
        eventName: 'ערב הוקרה',
        location: 'היכל מנורה',
        now: DateTime(2026, 12, 6, 17, 3),
        present: const [],
        absent: const ['ג'],
      );
      expect(text.split('\n'), [
        '*דוח 1 - אירוע ערב הוקרה*',
        'היכל מנורה, 6.12.2026, נכון לשעה 17:03:',
        '',
        report1Separator,
        '',
        '*נוכחים באירוע:*',
        'אין',
        '',
        report1Separator,
        '',
        '*לא נוכחים באירוע:*',
        'ג',
        '',
        report1Separator,
      ]);
    });

    test('a "שיבוץ מרובה" row carries its role, a regular row only the name', () {
      String role(String key) => key == 'medic' ? 'חובש' : key;
      final regular = AttendanceRow(
          memberId: 'p1',
          member: buildMember(id: 'p1', name: 'רון לוי'),
          roleKeys: const ['medic', 'driver']);
      final split = AttendanceRow(
          memberId: 'p3',
          member: buildMember(id: 'p3', name: 'תגבורת'),
          roleKeys: const ['medic'],
          assignmentId: 'a1');
      expect(report1RowLine(regular, role), 'רון לוי');
      expect(report1RowLine(split, role), 'תגבורת (חובש)');
    });
  });

  group('an event leaves "אירועים קרובים" when it ends (msg 10143)', () {
    DateTime at(int day, int hour, [int minute = 0]) => DateTime.utc(2026, 12, day, hour, minute);
    // מדעטק, 06/12: assembly 08:30, show end 16:00, team end 17:00.
    final event = buildEvent(startDate: DateTime(2026, 12, 6))
        .copyWith(assemblyTime: '08:30', endTime: '16:00', teamEndTime: '17:00');

    test('ends at the estimated team end, not at midnight', () {
      expect(hasEventEnded(event, at(6, 16, 59)), isFalse);
      expect(hasEventEnded(event, at(6, 17)), isTrue);
      expect(hasEventEnded(event, at(6, 18, 58)), isTrue);
    });

    test('no team end: the show end', () {
      final noTeamEnd = event.copyWith(teamEndTime: '');
      expect(hasEventEnded(noTeamEnd, at(6, 15, 59)), isFalse);
      expect(hasEventEnded(noTeamEnd, at(6, 16)), isTrue);
    });

    test('no end time at all: midnight after the last day, as before', () {
      final noEnd = event.copyWith(teamEndTime: '', endTime: '');
      expect(hasEventEnded(noEnd, at(6, 23, 59)), isFalse);
      expect(hasEventEnded(noEnd, at(7, 0)), isTrue);
    });

    test('an end past midnight stays until then', () {
      final late = event.copyWith(assemblyTime: '20:00', teamEndTime: '01:30');
      expect(hasEventEnded(late, at(7, 0, 30)), isFalse);
      expect(hasEventEnded(late, at(7, 1, 30)), isTrue);
    });

    test('a multi-day event ends on its last day', () {
      final twoDays = buildEvent(startDate: DateTime(2026, 12, 6), endDate: DateTime(2026, 12, 7))
          .copyWith(teamEndTime: '17:00');
      expect(hasEventEnded(twoDays, at(6, 18)), isFalse);
      expect(hasEventEnded(twoDays, at(7, 17)), isTrue);
    });

    test('the next end is the earliest one still ahead', () {
      final later = buildEvent(id: 'e2', startDate: DateTime(2026, 12, 8)).copyWith(teamEndTime: '23:00');
      expect(nextEventEnd([later, event], at(6, 12)), at(6, 17));
      expect(nextEventEnd([later, event], at(6, 17)), at(8, 23));
      expect(nextEventEnd([event], at(6, 17)), isNull);
    });
  });

  group('the attendance list: an event that ended today is past (msg 10146)', () {
    // Assembly 16:00, show end 22:00, no team end, on 02/12.
    final today = buildEvent(id: 't', startDate: DateTime(2026, 12, 2));
    final withTeamEnd = buildEvent(id: 'u', startDate: DateTime(2026, 12, 2))
        .copyWith(teamEndTime: '23:00');

    test('before its end it is today\'s, after it it is past', () {
      final before = DateTime(2026, 12, 2, 21, 59);
      expect(attendanceEvents([today], before), [today]);
      expect(pastAttendanceEvents([today], before), isEmpty);
      final after = DateTime(2026, 12, 2, 22);
      expect(attendanceEvents([today], after), isEmpty);
      expect(pastAttendanceEvents([today], after), [today]);
    });

    test('the team end wins over the show end', () {
      final at = DateTime(2026, 12, 2, 22, 30);
      expect(attendanceEvents([today, withTeamEnd], at), [withTeamEnd]);
      expect(pastAttendanceEvents([today, withTeamEnd], at), [today]);
    });

    test('a local clock and a wall clock read the same', () {
      expect(hasEventEnded(today, DateTime(2026, 12, 2, 22)), isTrue);
      expect(hasEventEnded(today, DateTime.utc(2026, 12, 2, 22)), isTrue);
      expect(hasEventEnded(today, DateTime(2026, 12, 2, 21, 59)), isFalse);
    });

    test('an event on hold is in neither list', () {
      final onHold = today.copyWith(isDeactivated: true);
      expect(pastAttendanceEvents([onHold], DateTime(2026, 12, 2, 23)), isEmpty);
    });
  });

  group('the past event picture ticks (Omer 07/12/2026)', () {
    test('arrivedRowKeys keeps only the marked-present', () {
      final keys = arrivedRowKeys(const [
        EventAttendance(eventId: 'e1', memberId: 'p1', arrived: true),
        EventAttendance(eventId: 'e1', memberId: 'p2', arrived: false),
        EventAttendance(
            eventId: 'e1', memberId: 'p3', assignmentId: 'x', arrived: true),
      ]);
      expect(keys, {'p1', 'p3_x'});
    });

    test('isRowArrived: the whole-event mark, or that assignment mark', () {
      final keys = {'p1', 'p3_x'};
      expect(isRowArrived(keys, 'p1', 'any'), isTrue);
      expect(isRowArrived(keys, 'p3', 'x'), isTrue);
      expect(isRowArrived(keys, 'p3', 'y'), isFalse);
      expect(isRowArrived(keys, 'p2', 'a'), isFalse);
      expect(isRowArrived(keys, null, 'x'), isFalse);
    });
  });
}
