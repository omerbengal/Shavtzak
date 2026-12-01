import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/constants/role_types.dart';
import 'package:shavtzak/domain/entities/assignment.dart';
import 'package:shavtzak/domain/entities/custom_hours_resolution.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/core/utils/custom_hours_follow.dart';
import 'package:shavtzak/core/utils/event_stretch.dart';
import 'package:shavtzak/domain/entities/event.dart';

WallInterval _w(String start, String end) =>
    WallInterval(parseWallMoment(start)!, parseWallMoment(end)!);

final DateTime _stamp = DateTime(2026, 11, 1);

Event _event({
  DateTime? startDate,
  DateTime? endDate,
  String assemblyTime = '08:00',
  String startTime = '09:00',
  String actualShowStartTime = '',
  String endTime = '17:00',
  String teamEndTime = '18:00',
}) =>
    Event(
      id: 'e1',
      name: 'אירוע',
      startDate: startDate ?? DateTime(2026, 12, 6),
      endDate: endDate ?? DateTime(2026, 12, 6),
      startTime: startTime,
      actualShowStartTime: actualShowStartTime,
      endTime: endTime,
      teamEndTime: teamEndTime,
      assemblyTime: assemblyTime,
      requiresArmed: false,
      roleRequirements: const {},
      createdAt: _stamp,
      updatedAt: _stamp,
    );

void main() {
  final oldEvent = _event();

  HoursFollow follow(WallInterval current, Event newEvent, {Event? old}) =>
      followEventTimes(
        current: current,
        oldEvent: old ?? oldEvent,
        newEvent: newEvent,
      );

  group('followEventTimes', () {
    test("Omer's example: a start at the old assembly moves to the new one",
        () {
      final result = follow(
        _w('2026-12-06T08:00', '2026-12-06T12:00'),
        _event(assemblyTime: '08:30'),
      );
      expect(result.outcome, HoursFollowOutcome.followed);
      expect(result.window, _w('2026-12-06T08:30', '2026-12-06T12:00'));
    });

    test('an end at the old team end moves to the new one', () {
      final result = follow(
        _w('2026-12-06T13:00', '2026-12-06T18:00'),
        _event(teamEndTime: '19:30'),
      );
      expect(result.window, _w('2026-12-06T13:00', '2026-12-06T19:30'));
    });

    test('both fields changed and both ends matched: both follow', () {
      final result = follow(
        _w('2026-12-06T08:00', '2026-12-06T18:00'),
        _event(assemblyTime: '07:00', teamEndTime: '17:30'),
      );
      expect(result.window, _w('2026-12-06T07:00', '2026-12-06T17:30'));
    });

    test('only the changed field follows; a match on the other stays', () {
      // The hours ended with the team end, which did not change.
      final result = follow(
        _w('2026-12-06T08:00', '2026-12-06T18:00'),
        _event(assemblyTime: '08:30'),
      );
      expect(result.window, _w('2026-12-06T08:30', '2026-12-06T18:00'));
    });

    test('hours that matched neither changed field: unmatched', () {
      expect(
        follow(
          _w('2026-12-06T10:00', '2026-12-06T14:00'),
          _event(assemblyTime: '08:30'),
        ).outcome,
        HoursFollowOutcome.unmatched,
      );
      // The end matches the team end, but only the assembly changed.
      expect(
        follow(
          _w('2026-12-06T13:00', '2026-12-06T18:00'),
          _event(assemblyTime: '08:30'),
        ).outcome,
        HoursFollowOutcome.unmatched,
      );
    });

    test('other time fields never trigger it', () {
      for (final changed in [
        _event(startTime: '09:30'),
        _event(endTime: '16:00'),
        _event(actualShowStartTime: '10:00'),
      ]) {
        expect(
          follow(_w('2026-12-06T08:00', '2026-12-06T18:00'), changed).outcome,
          HoursFollowOutcome.unmatched,
        );
      }
    });

    test('moved days: no default, even with a new assembly', () {
      expect(
        follow(
          _w('2026-12-06T08:00', '2026-12-06T12:00'),
          _event(
            startDate: DateTime(2026, 12, 8),
            endDate: DateTime(2026, 12, 8),
            assemblyTime: '08:30',
          ),
        ).outcome,
        HoursFollowOutcome.unmatched,
      );
      // Only the last day moved.
      expect(
        follow(
          _w('2026-12-06T08:00', '2026-12-06T12:00'),
          _event(endDate: DateTime(2026, 12, 7), assemblyTime: '08:30'),
        ).outcome,
        HoursFollowOutcome.unmatched,
      );
    });

    test('an assembly added or removed is not a change to follow', () {
      final noAssembly = _event(assemblyTime: '');
      expect(
        follow(_w('2026-12-06T09:00', '2026-12-06T12:00'), _event(),
                old: noAssembly)
            .outcome,
        HoursFollowOutcome.unmatched,
      );
      expect(
        follow(_w('2026-12-06T08:00', '2026-12-06T12:00'), noAssembly)
            .outcome,
        HoursFollowOutcome.unmatched,
      );
    });

    test('a start moved to or past the hours end is invalid', () {
      expect(
        follow(
          _w('2026-12-06T08:00', '2026-12-06T09:00'),
          _event(assemblyTime: '10:00'),
        ).outcome,
        HoursFollowOutcome.invalid,
      );
      expect(
        follow(
          _w('2026-12-06T08:00', '2026-12-06T09:00'),
          _event(assemblyTime: '09:00'),
        ).outcome,
        HoursFollowOutcome.invalid,
      );
    });

    test('an end moved before the hours start is invalid', () {
      final result = follow(
        _w('2026-12-06T16:00', '2026-12-06T18:00'),
        _event(teamEndTime: '15:00'),
      );
      expect(result.outcome, HoursFollowOutcome.invalid);
      expect(result.window, isNull);
    });

    test('multi-day: the start is on the first day, the end on the last', () {
      final old = _event(endDate: DateTime(2026, 12, 8));
      final result = follow(
        _w('2026-12-06T08:00', '2026-12-08T18:00'),
        _event(
          endDate: DateTime(2026, 12, 8),
          assemblyTime: '07:30',
          teamEndTime: '20:00',
        ),
        old: old,
      );
      expect(result.window, _w('2026-12-06T07:30', '2026-12-08T20:00'));
      // The same clock time on another day is not the assembly.
      expect(
        follow(
          _w('2026-12-07T08:00', '2026-12-07T12:00'),
          _event(endDate: DateTime(2026, 12, 8), assemblyTime: '07:30'),
          old: old,
        ).outcome,
        HoursFollowOutcome.unmatched,
      );
    });

    test('an overnight team end (next day) matches and follows', () {
      final old = _event(assemblyTime: '20:00', teamEndTime: '02:00');
      final result = follow(
        _w('2026-12-06T23:00', '2026-12-07T02:00'),
        _event(assemblyTime: '20:00', teamEndTime: '03:00'),
        old: old,
      );
      expect(result.window, _w('2026-12-06T23:00', '2026-12-07T03:00'));
    });
  });

  group('splitHoursQuestion', () {
    TeamMember member(String id, {bool exempt = false}) => TeamMember(
          id: id,
          name: 'חבר $id',
          isActive: true,
          isPermanent: true,
          constraints: const [],
          roleCapabilities: const {},
          createdAt: _stamp,
          updatedAt: _stamp,
          uniqueKey: 'k-$id',
          allowMultipleAssignments: exempt,
        );

    Assignment hours(String id, TeamMember who, String start, String end,
            {String role = 'medic'}) =>
        Assignment(
          id: id,
          eventId: 'e1',
          teamMemberId: who.id,
          roleType: role,
          slotIndex: 0,
          status: AssignmentStatus.confirmed,
          notes: '',
          customStartAt: start,
          customEndAt: end,
          createdAt: _stamp,
          updatedAt: _stamp,
          teamMember: who,
        );

    List<String> ids(List<Assignment> list) =>
        list.map((assignment) => assignment.id).toList();

    test('nobody touched: no question, everyone keeps the stored hours', () {
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(assemblyTime: '08:30'),
        withHours: [
          hours('a1', member('m1'), '2026-12-06T10:00', '2026-12-06T14:00'),
        ],
      );
      expect(split.ask, isEmpty);
      expect(split.keep, const [
        CustomHoursResolution(
          assignmentId: 'a1',
          customStartAt: '2026-12-06T10:00',
          customEndAt: '2026-12-06T14:00',
        ),
      ]);
    });

    test('a touched member is asked, the others kept', () {
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(assemblyTime: '08:30'),
        withHours: [
          hours('a1', member('m1'), '2026-12-06T08:00', '2026-12-06T12:00'),
          hours('a2', member('m2'), '2026-12-06T10:00', '2026-12-06T14:00'),
        ],
      );
      expect(ids(split.ask), ['a1']);
      expect(split.keep.map((r) => r.assignmentId), ['a2']);
    });

    test('a follow that would be invalid still asks (the card says why)', () {
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(assemblyTime: '10:00'),
        withHours: [
          hours('a1', member('m1'), '2026-12-06T08:00', '2026-12-06T09:00'),
        ],
      );
      expect(ids(split.ask), ['a1']);
      expect(split.keep, isEmpty);
    });

    test('hours left outside the new event are asked, never kept silently',
        () {
      // The team end moved from 18:00 to 12:00; 13:00-17:00 no longer touches
      // the event, though it matched nothing.
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(teamEndTime: '12:00', endTime: '11:00'),
        withHours: [
          hours('a1', member('m1'), '2026-12-06T13:00', '2026-12-06T17:00'),
        ],
      );
      expect(ids(split.ask), ['a1']);
    });

    test('one touched role asks about all the roles of the member', () {
      final dana = member('m1');
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(assemblyTime: '08:30'),
        withHours: [
          hours('a1', dana, '2026-12-06T08:00', '2026-12-06T12:00'),
          hours('a2', dana, '2026-12-06T08:00', '2026-12-06T12:00',
              role: 'driver'),
        ],
      );
      expect(ids(split.ask), ['a1', 'a2']);
      expect(split.keep, isEmpty);
    });

    test('an exempt member is judged per assignment', () {
      final slot = member('m9', exempt: true);
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(assemblyTime: '08:30'),
        withHours: [
          hours('a1', slot, '2026-12-06T08:00', '2026-12-06T12:00'),
          hours('a2', slot, '2026-12-06T10:00', '2026-12-06T14:00'),
        ],
      );
      expect(ids(split.ask), ['a1']);
      expect(split.keep.map((r) => r.assignmentId), ['a2']);
    });

    test('moved days: everyone with hours is asked, as before', () {
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(
          startDate: DateTime(2026, 12, 7),
          endDate: DateTime(2026, 12, 7),
        ),
        withHours: [
          hours('a1', member('m1'), '2026-12-06T10:00', '2026-12-06T14:00'),
          hours('a2', member('m2'), '2026-12-06T08:00', '2026-12-06T12:00'),
        ],
      );
      expect(ids(split.ask), ['a1', 'a2']);
      expect(split.keep, isEmpty);
    });

    test('hours that cannot be read are in neither list', () {
      final split = splitHoursQuestion(
        oldEvent: oldEvent,
        newEvent: _event(assemblyTime: '08:30'),
        withHours: [hours('a1', member('m1'), 'bad', '2026-12-06T12:00')],
      );
      expect(split.ask, isEmpty);
      expect(split.keep, isEmpty);
    });
  });
}
