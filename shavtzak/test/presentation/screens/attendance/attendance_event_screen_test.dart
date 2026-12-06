import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/constants/role_types.dart';
import 'package:shavtzak/data/data_sources/database_interface.dart';
import 'package:shavtzak/data/repositories/assignment_repository.dart';
import 'package:shavtzak/data/repositories/event_repository.dart';
import 'package:shavtzak/domain/entities/assignment.dart';
import 'package:shavtzak/domain/entities/event.dart';
import 'package:shavtzak/domain/entities/event_attendance.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/bloc/role/role_bloc.dart';
import 'package:shavtzak/presentation/bloc/role/role_event.dart';
import 'package:shavtzak/presentation/bloc/role/role_state.dart';
import 'package:shavtzak/presentation/screens/attendance/attendance_event_screen.dart';

import '../../../support/task_fixtures.dart';

class _MockRoleBloc extends MockBloc<RoleEvent, RoleState> implements RoleBloc {}

class _FakeDb extends Fake implements DatabaseInterface {
  final event = buildEvent(id: 'e1', name: 'ערב הוקרה', startDate: DateTime(2026, 12, 2));
  final attendance = StreamController<List<EventAttendance>>.broadcast();
  final sets = <(String, bool)>[];
  List<EventAttendance> current = const [];

  Assignment _assign(String memberId, String name, {String role = 'medic', bool permanent = false}) =>
      Assignment(
        id: 'a-$memberId-$role',
        eventId: 'e1',
        teamMemberId: memberId,
        roleType: role,
        slotIndex: 0,
        status: AssignmentStatus.confirmed,
        notes: '',
        createdAt: DateTime(2026, 12, 1),
        updatedAt: DateTime(2026, 12, 1),
        teamMember: buildMember(id: memberId, name: name, isPermanent: permanent),
      );

  @override
  Stream<List<Event>> watchEvents() => Stream.value([event]);

  List<Assignment>? assignments;

  @override
  Stream<List<Assignment>> watchAssignmentsByEvent(String eventId) =>
      Stream.value(assignments ?? [
        _assign('p1', 'רון לוי', permanent: true),
        _assign('p1', 'רון לוי', role: 'driver', permanent: true),
        _assign('p2', 'אבי כהן'),
      ]);

  @override
  Stream<List<EventAttendance>> watchEventAttendance(String eventId) async* {
    yield current;
    yield* attendance.stream;
  }

  @override
  Future<void> setAttendance({
    required String eventId,
    required String memberId,
    required bool arrived,
    String? assignmentId,
  }) async {
    sets.add((memberId, arrived));
    setAssignmentIds.add(assignmentId);
  }

  final setAssignmentIds = <String?>[];
}

void main() {
  late _FakeDb db;
  late _MockRoleBloc roles;
  DateTime? now;

  setUp(() {
    db = _FakeDb();
    now = null;
    roles = _MockRoleBloc();
    whenListen(roles, const Stream<RoleState>.empty(), initialState: const RolesLoaded([]));
  });

  Widget app() => MultiRepositoryProvider(
        providers: [
          RepositoryProvider(create: (_) => AssignmentRepository(db)),
          RepositoryProvider(create: (_) => EventRepository(db)),
        ],
        child: BlocProvider<RoleBloc>.value(
          value: roles,
          child: MaterialApp(
              home: AttendanceEventScreen(
                  eventId: 'e1', now: () => now ?? DateTime(2026, 12, 2, 9))),
        ),
      );

  testWidgets('one row per member, the counter, and a mark goes out at once',
      (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('ערב הוקרה'), findsOneWidget);
    expect(find.text('0 מתוך 2 הגיעו'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2)); // רון is assigned twice
    expect(find.byIcon(Icons.verified_user), findsOneWidget); // permanent shield

    await tester.tap(find.text('אבי כהן'));
    await tester.pump();
    expect(db.sets, [('p2', true)]);
    expect(find.text('1 מתוך 2 הגיעו'), findsOneWidget); // optimistic

    db.attendance.add([
      EventAttendance(
        eventId: 'e1',
        memberId: 'p2',
        arrived: true,
        markedAt: DateTime(2026, 12, 2, 15, 42),
        markedByName: 'דנה',
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('הגיע ב-15:42 · דנה'), findsOneWidget);
  });

  testWidgets('a call button calls the one-time contact, else the member (06/12/2026)',
      (tester) async {
    db.assignments = [
      db._assign('p1', 'רון לוי'), // no phone at all: no button
      db._assign('p2', 'תגבורת').copyWith(
        alternativePhoneNumber: () => '0521111111',
        alternativeContactName: () => 'דני',
      ),
    ];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('attendance-call-p1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('attendance-call-p2')));
    await tester.pumpAndSettle();
    expect(find.text('להתקשר לדני?'), findsOneWidget);
    expect(find.text('0521111111'), findsOneWidget);
    expect(db.sets, isEmpty); // the call button never ticks the row

    await tester.tap(find.text('ביטול'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('confirm-call')), findsNothing);
  });

  testWidgets('a regular member with different one-time contacts = a list to pick from',
      (tester) async {
    db.assignments = [
      db._assign('p2', 'אבי כהן').copyWith(
        alternativePhoneNumber: () => '0521111111',
        alternativeContactName: () => 'דני',
      ),
      db._assign('p2', 'אבי כהן', role: 'driver').copyWith(
        alternativePhoneNumber: () => '0532222222',
        alternativeContactName: () => 'רותי',
      ),
    ];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('attendance-call-p2')));
    await tester.pumpAndSettle();
    expect(find.text('למי להתקשר?'), findsOneWidget);
    expect(find.text('דני'), findsOneWidget);
    expect(find.text('רותי'), findsOneWidget);
  });

  testWidgets('a "שיבוץ מרובה" member: a row per assignment, ticked on its own (06/12/2026)',
      (tester) async {
    TeamMember multi() => buildMember(id: 'p3', name: 'תגבורת חתומכ"א')
        .copyWith(allowMultipleAssignments: true);
    Assignment row(String id, String role, int slot, String name, String phone) =>
        db._assign('p3', 'x', role: role).copyWith(
          id: id,
          slotIndex: slot,
          notes: 'הערה ${name == 'דני' ? 'א' : 'ב'}',
          teamMember: multi(),
          alternativeContactName: () => name,
          alternativePhoneNumber: () => phone,
        );
    db.assignments = [
      row('a1', 'medic', 0, 'דני', '0521111111'),
      row('a2', 'medic', 1, 'רותי', '0532222222'),
    ];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('0 מתוך 2 הגיעו'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2));
    // The one-time name is written, its number is not (the icon calls it).
    expect(find.textContaining('דני', findRichText: true), findsOneWidget);
    expect(find.textContaining('רותי', findRichText: true), findsOneWidget);
    expect(find.textContaining('0521111111', findRichText: true), findsNothing);
    // Each row shows its own assignment's notes (06/12/2026).
    expect(find.text('הערה א'), findsOneWidget);
    expect(find.text('הערה ב'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('attendance-call-p3_a1')));
    await tester.pumpAndSettle();
    expect(find.text('להתקשר לדני?'), findsOneWidget);
    await tester.tap(find.text('ביטול'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('attendance-row-p3_a2')));
    await tester.pump();
    expect(db.sets, [('p3', true)]);
    expect(db.setAssignmentIds, ['a2']);
    expect(find.text('1 מתוך 2 הגיעו'), findsOneWidget);
  });

  testWidgets('a member who marked himself shows "(סימון עצמי)"', (tester) async {
    db.current = [
      EventAttendance(
        eventId: 'e1',
        memberId: 'p2',
        arrived: true,
        markedAt: DateTime(2026, 12, 2, 8, 10),
        markedById: 'p2',
        markedByName: 'אבי כהן',
      ),
    ];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('הגיע ב-08:10 · אבי כהן (סימון עצמי)'), findsOneWidget);
  });

  testWidgets('unmarking asks first; "לא" sends nothing', (tester) async {
    db.current = [
      EventAttendance(
        eventId: 'e1',
        memberId: 'p2',
        arrived: true,
        markedAt: DateTime(2026, 12, 2, 9, 5),
        markedByName: 'דנה',
      ),
    ];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('1 מתוך 2 הגיעו'), findsOneWidget);

    await tester.tap(find.text('אבי כהן'));
    await tester.pumpAndSettle();
    expect(find.text('לבטל את סימון ההגעה של אבי כהן?'), findsOneWidget);
    await tester.tap(find.text('לא'));
    await tester.pumpAndSettle();
    expect(db.sets, isEmpty);

    await tester.tap(find.text('אבי כהן'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('בטל סימון'));
    await tester.pump();
    expect(db.sets, [('p2', false)]);
  });

  testWidgets('"רק מי שעוד לא הגיע" hides who arrived', (tester) async {
    db.current = [EventAttendance(eventId: 'e1', memberId: 'p2', arrived: true)];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('רק מי שעוד לא הגיע (1)'));
    await tester.pumpAndSettle();
    expect(find.text('אבי כהן'), findsNothing);
    expect(find.text('רון לוי'), findsOneWidget);
  });

  testWidgets('a past event is read only: who arrived, no ticks (msg 8616)', (tester) async {
    now = DateTime(2026, 12, 5, 9);
    db.current = [
      EventAttendance(
        eventId: 'e1',
        memberId: 'p2',
        arrived: true,
        markedAt: DateTime(2026, 12, 2, 9, 5),
        markedByName: 'דנה',
      ),
    ];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('האירוע הסתיים, לצפייה בלבד'), findsOneWidget);
    expect(find.text('1 מתוך 2 הגיעו'), findsOneWidget);
    expect(find.text('הגיע ב-09:05 · דנה'), findsOneWidget);

    await tester.tap(find.text('רון לוי'));
    await tester.tap(find.text('אבי כהן'));
    await tester.pumpAndSettle();
    expect(db.sets, isEmpty);
    expect(find.text('לבטל את סימון ההגעה של אבי כהן?'), findsNothing);
    expect(tester.widgetList<Checkbox>(find.byType(Checkbox)).every((c) => c.onChanged == null), isTrue);
  });

  testWidgets('the "פקח" dialog is the same list, and a tick is sent (msg 8641)', (tester) async {
    await tester.pumpWidget(MultiRepositoryProvider(
      providers: [
        RepositoryProvider(create: (_) => AssignmentRepository(db)),
        RepositoryProvider(create: (_) => EventRepository(db)),
      ],
      child: BlocProvider<RoleBloc>.value(
        value: roles,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAttendanceCheckerDialog(context, db.event),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('ערב הוקרה'), findsOneWidget); // its title
    expect(find.text('0 מתוך 2 הגיעו'), findsOneWidget);
    expect(find.byIcon(Icons.verified_user), findsOneWidget);
    // "העתקה לדוח 1" is for the attendance screen only.
    expect(find.byKey(const Key('attendance-copy-report1')), findsNothing);

    await tester.tap(find.text('אבי כהן'));
    await tester.pump();
    expect(db.sets, [('p2', true)]);

    await tester.tap(find.byTooltip('סגירה'));
    await tester.pumpAndSettle();
    expect(find.text('0 מתוך 2 הגיעו'), findsNothing);
  });

  testWidgets('"העתקה לדוח 1" copies the report with who arrived and who did not (msg 9908)',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    db.current = [
      EventAttendance(eventId: 'e1', memberId: 'p2', arrived: true),
    ];
    now = DateTime(2026, 12, 2, 9, 5);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('attendance-copy-report1')));
    await tester.pumpAndSettle();
    expect(copied, '*דוח 1 - אירוע ערב הוקרה*\n'
        'בחיפה, 2.12.2026, נכון לשעה 09:05:\n'
        '\n'
        '———————\n'
        '\n'
        '*נוכחים באירוע:*\n'
        'אבי כהן\n'
        '\n'
        '———————\n'
        '\n'
        '*לא נוכחים באירוע:*\n'
        'רון לוי\n'
        '\n'
        '———————');
    expect(find.text('דוח 1 הועתק, אפשר להדביק בוואטסאפ'), findsOneWidget);
  });
}
