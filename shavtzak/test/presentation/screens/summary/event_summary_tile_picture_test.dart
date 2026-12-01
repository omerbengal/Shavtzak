// מסך מנהלים, "אירועים": the 👥 of an event card opens the new "תמונת
// שיבוצים" window (the one of "מי איתי באירוע?" and the team tasks 👥), not
// the old list, and the card shows "מה יש באירוע" (Omer, msg 7850).
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/repositories/assignment_label_repository.dart';
import 'package:shavtzak/domain/entities/assignment_label.dart';
import 'package:shavtzak/domain/entities/event.dart';
import 'package:shavtzak/domain/entities/event_item.dart';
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
import 'package:shavtzak/presentation/bloc/team/team_bloc.dart';
import 'package:shavtzak/presentation/bloc/team/team_event.dart';
import 'package:shavtzak/presentation/bloc/team/team_state.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_event.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_state.dart';
import 'package:shavtzak/presentation/screens/event/widgets/event_assignments_dialog.dart';
import 'package:shavtzak/presentation/screens/summary/widgets/event_summary_tile.dart';
import 'package:shavtzak/presentation/widgets/event_team_members_dialog.dart';

class _MockRoleBloc extends MockBloc<RoleEvent, RoleState>
    implements RoleBloc {}

class _MockTeamBloc extends MockBloc<TeamEvent, TeamState>
    implements TeamBloc {}

class _MockEventItemBloc extends MockBloc<EventItemEvent, EventItemState>
    implements EventItemBloc {}

class _MockUserBloc extends MockBloc<UserSelectionEvent, UserSelectionState>
    implements UserSelectionBloc {}

class _MockAssignmentBloc extends MockBloc<AssignmentEvent, AssignmentState>
    implements AssignmentBloc {}

class _NoLabels implements AssignmentLabelRepository {
  @override
  Stream<List<AssignmentLabel>> watchAssignmentLabels() =>
      Stream.value(const <AssignmentLabel>[]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final now = DateTime(2026, 1, 1);
  final day = DateTime(2026, 12, 10);

  EventItem item(String id, String name, String? emoji, int order) => EventItem(
        id: id,
        name: name,
        emoji: emoji,
        sortOrder: order,
        isArchived: false,
        createdAt: now,
        updatedAt: now,
      );

  final event = Event(
    id: 'e1',
    name: 'טקס חנוכה',
    startDate: day,
    endDate: day,
    assemblyTime: '17:00',
    startTime: '19:00',
    endTime: '21:00',
    requiresArmed: false,
    roleRequirements: const {'medic': 1},
    items: const [
      EventItemChoice(itemId: 'band'),
      EventItemChoice(itemId: 'menorah'),
    ],
    createdAt: now,
    updatedAt: now,
  );

  final viewer = TeamMember(
    id: 'me',
    name: 'עומר',
    isActive: true,
    isAdmin: true,
    constraints: const [],
    roleCapabilities: const {},
    createdAt: now,
    updatedAt: now,
    uniqueKey: 'uk-me',
  );

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final roleBloc = _MockRoleBloc();
    whenListen(roleBloc, const Stream<RoleState>.empty(),
        initialState: const RolesLoaded([]));
    final teamBloc = _MockTeamBloc();
    whenListen(teamBloc, const Stream<TeamState>.empty(),
        initialState: TeamLoaded([viewer]));
    final itemBloc = _MockEventItemBloc();
    whenListen(itemBloc, const Stream<EventItemState>.empty(),
        initialState: EventItemsLoaded(activeItems: [
          item('menorah', 'חנוכייה', '🕎', 1),
          item('band', 'להקה', null, 2),
        ], archivedItems: const []));
    final userBloc = _MockUserBloc();
    whenListen(userBloc, const Stream<UserSelectionState>.empty(),
        initialState: UserAuthenticated(viewer));
    final assignmentBloc = _MockAssignmentBloc();
    whenListen(assignmentBloc, const Stream<AssignmentState>.empty(),
        initialState: const AssignmentsEmpty(''));

    await tester.pumpWidget(
      RepositoryProvider<AssignmentLabelRepository>.value(
        value: _NoLabels(),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<RoleBloc>.value(value: roleBloc),
            BlocProvider<TeamBloc>.value(value: teamBloc),
            BlocProvider<EventItemBloc>.value(value: itemBloc),
            BlocProvider<UserSelectionBloc>.value(value: userBloc),
          ],
          child: MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: SingleChildScrollView(
                  child: EventSummaryTile(
                    data: EventSummaryData(
                      event: event,
                      filledSlots: 0,
                      totalSlots: 1,
                      missingRoles: const {'medic': 1},
                    ),
                    allAssignments: const [],
                    allEvents: [event],
                    assignmentsWindowBloc: assignmentBloc,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('the 👥 opens the new picture window, not the old list',
      (tester) async {
    await pump(tester);
    await tester.tap(find.byIcon(Icons.people_outline));
    await tester.pumpAndSettle();

    expect(find.byType(EventTeamMembersDialog), findsOneWidget);
    expect(find.byType(EventAssignmentsDialog), findsNothing);
    expect(find.text('שיבוצים לטקס חנוכה'), findsOneWidget);
    // Its share button, as on the team tasks 👥.
    expect(find.byKey(const Key('event-team-members-share')), findsOneWidget);
    expect(find.text('אין עדיין שיבוצים לאירוע'), findsOneWidget);
  });

  testWidgets('the card shows what the event has: emoji, or the name',
      (tester) async {
    await pump(tester);
    // Collapsed card, catalogue order: the menorah's emoji, then the band's
    // name (it has no emoji), right to left.
    final menorah = find.text('🕎');
    final band = find.text('להקה');
    expect(menorah, findsOneWidget);
    expect(band, findsOneWidget);
    expect(tester.getTopRight(menorah).dx,
        greaterThan(tester.getTopRight(band).dx));
  });
}
