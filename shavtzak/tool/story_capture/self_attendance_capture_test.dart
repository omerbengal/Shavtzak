// Captures the REAL "האירועים שלי" card for the self-attendance story
// (V5.10.0, permanent members): "סימון הגעה" → confirm → the green line,
// then the 👮🏻 square → the marking list → another member marked.
// Made-up people. Not part of the test suite: run it on purpose, from
// shavtzak/, during the day (the event is today, its window opens an hour
// before now and ends at 23:00, so the button is live):
//
//   flutter test tool/story_capture/self_attendance_capture_test.dart --update-goldens
//
// The PNGs land in tool/story_capture/out/self_attendance/ (git-ignored);
// copy them to feature_stories/public/self_attendance/.
import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/constants/role_types.dart';
import 'package:shavtzak/core/theme/app_theme.dart';
import 'package:shavtzak/data/data_sources/database_interface.dart';
import 'package:shavtzak/data/repositories/assignment_repository.dart';
import 'package:shavtzak/domain/entities/assignment.dart';
import 'package:shavtzak/domain/entities/event.dart';
import 'package:shavtzak/domain/entities/event_attendance.dart';
import 'package:shavtzak/domain/entities/role.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/bloc/assignment/assignment_bloc.dart';
import 'package:shavtzak/presentation/bloc/assignment/assignment_event.dart';
import 'package:shavtzak/presentation/bloc/assignment/assignment_state.dart';
import 'package:shavtzak/presentation/bloc/event_item/event_item_bloc.dart';
import 'package:shavtzak/presentation/bloc/event_item/event_item_event.dart';
import 'package:shavtzak/presentation/bloc/event_item/event_item_state.dart';
import 'package:shavtzak/presentation/bloc/role/role_bloc.dart';
import 'package:shavtzak/presentation/bloc/role/role_event.dart';
import 'package:shavtzak/presentation/bloc/role/role_state.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_event.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_state.dart';
import 'package:shavtzak/presentation/screens/user/user_assignments_screen.dart';

import 'capture_support.dart';

class _AssignmentBloc extends MockBloc<AssignmentEvent, AssignmentState>
    implements AssignmentBloc {}

class _UserBloc extends MockBloc<UserSelectionEvent, UserSelectionState>
    implements UserSelectionBloc {}

class _RoleBloc extends MockBloc<RoleEvent, RoleState> implements RoleBloc {}

class _ItemBloc extends MockBloc<EventItemEvent, EventItemState> implements EventItemBloc {}

final _at = DateTime(2026, 1, 1);

TeamMember _member(String id, String name, {bool permanent = false}) => TeamMember(
      id: id,
      name: name,
      isActive: true,
      isPermanent: permanent,
      constraints: const [],
      roleCapabilities: const {},
      createdAt: _at,
      updatedAt: _at,
      uniqueKey: 'uk-$id',
    );

final _dana = _member('dana', 'דנה כהן', permanent: true);
final _uri = _member('uri', 'אורי מזרחי');
final _tal = _member('tal', 'טל ברק', permanent: true);

Role _role(String key, String name, int order) =>
    Role(id: key, key: key, hebrewName: name, sortOrder: order, createdAt: _at, updatedAt: _at);

String _two(int v) => v.toString().padLeft(2, '0');

/// The event: today, its window open from an hour ago to 23:00.
Event _event() {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return Event(
    id: 'e1',
    name: 'ערב הוקרה למתנדבים',
    startDate: today,
    endDate: today,
    assemblyTime: '${_two((now.hour - 1).clamp(0, 22))}:00',
    startTime: '18:00',
    actualShowStartTime: '19:00',
    endTime: '22:00',
    teamEndTime: '23:00',
    location: 'היכל התרבות, חיפה',
    requiresArmed: false,
    roleRequirements: const {'medic': 2, 'driver': 1},
    createdAt: _at,
    updatedAt: _at,
  );
}

Assignment _assign(Event event, TeamMember member, String role, int slot) => Assignment(
      id: 'a-${member.id}',
      eventId: event.id,
      teamMemberId: member.id,
      roleType: role,
      slotIndex: slot,
      status: AssignmentStatus.confirmed,
      notes: '',
      createdAt: _at,
      updatedAt: _at,
      event: event,
      teamMember: member,
    );

class _Db extends Fake implements DatabaseInterface {
  _Db(this.event);
  final Event event;
  final _marks = <String, EventAttendance>{};
  final _changed = StreamController<void>.broadcast();

  List<EventAttendance> get _all => _marks.values.toList();

  void _put(String memberId, TeamMember by) {
    _marks[memberId] = EventAttendance(
      eventId: event.id,
      memberId: memberId,
      arrived: true,
      markedAt: DateTime.now(),
      markedById: by.id,
      markedByName: by.name,
    );
    _changed.add(null);
  }

  @override
  Stream<List<EventAttendance>> watchMemberAttendance(String memberId) async* {
    yield _all.where((m) => m.memberId == memberId).toList();
    await for (final _ in _changed.stream) {
      yield _all.where((m) => m.memberId == memberId).toList();
    }
  }

  @override
  Stream<List<EventAttendance>> watchEventAttendance(String eventId) async* {
    yield _all;
    await for (final _ in _changed.stream) {
      yield _all;
    }
  }

  @override
  Stream<List<Assignment>> watchAssignmentsByEvent(String eventId) => Stream.value([
        _assign(event, _dana, 'medic', 0),
        _assign(event, _uri, 'medic', 1),
        _assign(event, _tal, 'driver', 0),
      ]);

  @override
  Future<void> markSelfArrived(String eventId) async => _put('dana', _dana);

  @override
  Future<void> setAttendance({
    required String eventId,
    required String memberId,
    required bool arrived,
    String? assignmentId,
  }) async =>
      _put(memberId, _dana);
}

void main() {
  setUpAll(() async {
    await loadStoryFonts();
    final emoji = File('C:/Windows/Fonts/seguiemj.ttf').readAsBytesSync();
    await (FontLoader('StoryEmoji')..addFont(Future.value(ByteData.view(emoji.buffer)))).load();
  });

  testWidgets('self attendance: check in, then the 👮🏻 list', (tester) async {
    debugDisableShadows = false;
    addTearDown(() => debugDisableShadows = true);
    await phone(tester);
    addTearDown(tester.view.reset);

    final event = _event();
    final db = _Db(event);
    final assignmentBloc = _AssignmentBloc();
    final userBloc = _UserBloc();
    final roleBloc = _RoleBloc();
    final itemBloc = _ItemBloc();
    whenListen(assignmentBloc, const Stream<AssignmentState>.empty(),
        initialState: AssignmentsLoaded([_assign(event, _dana, 'medic', 0)]));
    whenListen(userBloc, const Stream<UserSelectionState>.empty(),
        initialState: UserAuthenticated(_dana));
    whenListen(roleBloc, const Stream<RoleState>.empty(),
        initialState: RolesLoaded([_role('medic', 'חובש/ת', 0), _role('driver', 'נהג/ת', 1)]));
    whenListen(itemBloc, const Stream<EventItemState>.empty(),
        initialState: const EventItemsLoaded(activeItems: [], archivedItems: []));

    await tester.pumpWidget(RepositoryProvider<AssignmentRepository>.value(
      value: AssignmentRepository(db),
      child: MultiBlocProvider(
        providers: [
          BlocProvider<AssignmentBloc>.value(value: assignmentBloc),
          BlocProvider<UserSelectionBloc>.value(value: userBloc),
          BlocProvider<RoleBloc>.value(value: roleBloc),
          BlocProvider<EventItemBloc>.value(value: itemBloc),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme.copyWith(
            textTheme:
                AppTheme.lightTheme.textTheme.apply(fontFamilyFallback: const ['StoryEmoji']),
          ),
          debugShowCheckedModeBanner: false,
          home: const UserAssignmentsScreen(),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    const button = ValueKey('selfCheckInButton');
    const square = ValueKey('attendanceCheckerButton');
    await capture(tester, 'self_attendance/01_card');
    mark(tester, 'checkin', find.byKey(button));
    mark(tester, 'square', find.byKey(square));

    await tester.tap(find.byKey(button));
    await tester.pumpAndSettle();
    await capture(tester, 'self_attendance/02_confirm');
    mark(tester, 'confirm_ok', find.text('הגעתי'));

    await tester.tap(find.text('הגעתי'));
    await tester.pumpAndSettle();
    await capture(tester, 'self_attendance/03_arrived');
    mark(tester, 'arrived', find.byKey(const ValueKey('selfCheckInArrived')));
    mark(tester, 'square_after', find.byKey(square));

    await tester.tap(find.byKey(square));
    await tester.pumpAndSettle();
    await capture(tester, 'self_attendance/04_list');
    mark(tester, 'row_uri', find.text('אורי מזרחי'));

    await tester.tap(find.text('אורי מזרחי'));
    await tester.pumpAndSettle();
    await capture(tester, 'self_attendance/05_marked');
    writePoints('self_attendance');
  });
}
