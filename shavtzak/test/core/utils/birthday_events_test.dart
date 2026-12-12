import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/constants/role_types.dart';
import 'package:shavtzak/core/utils/birthday_events.dart';
import 'package:shavtzak/domain/entities/assignment.dart';
import 'package:shavtzak/domain/entities/team_member.dart';

import '../../support/task_fixtures.dart';

// December 2026: Sunday 6 - Saturday 12, Sunday 13 - Saturday 19,
// Sunday 20 - Saturday 26.
BirthdayCandidate _e(String id, DateTime start, [DateTime? end]) =>
    (id: id, start: start, end: end ?? start);

DateTime _d(int m, int d, [int y = 2026]) => DateTime(y, m, d);

void main() {
  final wed16 = DateTime(1995, 12, 16); // falls on Wednesday 16/12/2026

  group('birthdayEventIds', () {
    test('an event whose dates include the birthday wins', () {
      expect(
        birthdayEventIds(wed16, [
          _e('cover', _d(12, 15), _d(12, 17)),
          _e('after', _d(12, 17)),
        ]),
        {'cover'},
      );
    });

    test('nearest event after the birthday in the same week', () {
      expect(
        birthdayEventIds(wed16, [
          _e('mon', _d(12, 14)),
          _e('fri', _d(12, 18)),
          _e('thu', _d(12, 17)),
        ]),
        {'thu'},
      );
    });

    test('after in the week beats a nearer event before it', () {
      // Sunday 13 birthday: Saturday 12 is one day before but last week.
      expect(
        birthdayEventIds(DateTime(1990, 12, 13), [
          _e('sat12', _d(12, 12)),
          _e('fri18', _d(12, 18)),
        ]),
        {'fri18'},
      );
    });

    test('no event after in the week: nearest before in the same week', () {
      expect(
        birthdayEventIds(wed16, [
          _e('sun', _d(12, 13)),
          _e('mon', _d(12, 14)),
          _e('next', _d(12, 27)),
        ]),
        {'mon'},
      );
    });

    test('before in the week beats a nearer event next week', () {
      // Saturday 19 birthday: Sunday 20 is one day after but next week.
      expect(
        birthdayEventIds(DateTime(1990, 12, 19), [
          _e('sun13', _d(12, 13)),
          _e('sun20', _d(12, 20)),
        ]),
        {'sun13'},
      );
    });

    test('a multi-day event ending earlier in the week counts as before', () {
      expect(
        birthdayEventIds(wed16, [
          _e('long', _d(12, 10), _d(12, 14)),
          _e('far', _d(12, 30)),
        ]),
        {'long'},
      );
    });

    test('nothing in the week: nearest overall, before or after', () {
      expect(
        birthdayEventIds(wed16, [
          _e('before', _d(11, 30)),
          _e('after', _d(1, 10, 2027)),
        ]),
        {'before'},
      );
    });

    test('nearest overall: a tie goes to the event after', () {
      expect(
        birthdayEventIds(wed16, [
          _e('before', _d(12, 6)),
          _e('after', _d(12, 26)),
        ]),
        {'after'},
      );
    });

    test('one event per yearly birthday', () {
      expect(
        birthdayEventIds(wed16, [
          _e('y26a', _d(12, 17)),
          _e('y26b', _d(12, 18)),
          _e('y27', _d(12, 15, 2027)),
        ]),
        {'y26a', 'y27'},
      );
    });

    test('across new year: the event belongs to the nearest birthday', () {
      // 2 January 2027 is a Saturday; 24/12/2026 is the week before.
      expect(
        birthdayEventIds(DateTime(1993, 1, 2), [
          _e('dec24', _d(12, 24)),
          _e('mar', _d(3, 1, 2027)),
        ]),
        {'dec24'},
      );
    });

    test('a lone far event still gets the birthday once', () {
      expect(birthdayEventIds(wed16, [_e('june', _d(6, 15))]), {'june'});
    });

    test('29 February falls on 28 February in other years', () {
      expect(
        birthdayEventIds(DateTime(2000, 2, 29), [
          _e('feb28', _d(2, 28, 2027)),
          _e('mar2', _d(3, 2, 2027)),
        ]),
        {'feb28'},
      );
    });

    test('no events: nothing', () {
      expect(birthdayEventIds(wed16, const []), isEmpty);
    });
  });

  group('birthdayLabel', () {
    test('name then (DD/MM), zero-padded', () {
      expect(birthdayLabel('יוסי', DateTime(1990, 3, 5)), 'יוסי (05/03)');
      expect(birthdayLabel('דנה', DateTime(1995, 12, 16)), 'דנה (16/12)');
    });

    test('29 February keeps its own date', () {
      expect(birthdayLabel('רון', DateTime(1996, 2, 29)), 'רון (29/02)');
    });
  });

  group('eventBirthdayNames', () {
    test('assigned members only, one event each, names sorted', () {
      final events = [
        buildEvent(id: 'e1', startDate: _d(12, 14)),
        buildEvent(id: 'e2', startDate: _d(12, 17)),
        buildEvent(id: 'e3', startDate: _d(12, 18)),
      ];
      final dana = _member('m1', 'דנה', wed16);
      final avi = _member('m2', 'אבי', DateTime(1990, 12, 15));
      final noBirthday = buildMember(id: 'm3', name: 'רון');
      final assignments = [
        _a('a1', 'e1', dana),
        _a('a2', 'e2', dana),
        _a('a3', 'e3', dana),
        _a('a4', 'e2', avi),
        _a('a5', 'e2', avi), // a second role in the same event
        _a('a6', 'e1', noBirthday),
      ];
      expect(eventBirthdayNames(events, assignments), {
        'e2': ['אבי (15/12)', 'דנה (16/12)'],
      });
    });

    test('an event on hold never carries a birthday', () {
      final events = [
        buildEvent(id: 'held', startDate: _d(12, 16), isDeactivated: true),
        buildEvent(id: 'next', startDate: _d(12, 17)),
      ];
      final dana = _member('m1', 'דנה', wed16);
      expect(
        eventBirthdayNames(
            events, [_a('a1', 'held', dana), _a('a2', 'next', dana)]),
        {
          'next': ['דנה (16/12)'],
        },
      );
    });
  });
}

TeamMember _member(String id, String name, DateTime birthday) =>
    buildMember(id: id, name: name).copyWith(birthday: birthday);

Assignment _a(String id, String eventId, TeamMember member) {
  final now = DateTime(2026, 12, 1);
  return Assignment(
    id: id,
    eventId: eventId,
    teamMemberId: member.uniqueKey,
    roleType: 'driver',
    slotIndex: 0,
    status: AssignmentStatus.confirmed,
    notes: '',
    createdAt: now,
    updatedAt: now,
    teamMember: member,
  );
}
