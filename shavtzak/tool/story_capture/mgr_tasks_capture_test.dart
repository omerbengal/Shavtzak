// Captures the REAL screens of the managers screen's "משימות" tab (V5.7.0)
// for its feature story, with made-up names and tasks. Not part of the test
// suite: run it on purpose, from shavtzak/:
//
//   flutter test tool/story_capture/mgr_tasks_capture_test.dart --update-goldens
//
// PNGs land in tool/story_capture/out/mgr_tasks/; copy them to
// feature_stories/public/mgr_tasks/. See .claude/skills/feature-story.
import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/theme/app_theme.dart';
import 'package:shavtzak/data/repositories/team_task_repository.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/domain/entities/team_task.dart';
import 'package:shavtzak/presentation/bloc/team_task/team_task_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_state.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_tasks_cubit.dart';
import 'package:shavtzak/core/utils/mgr_task_stats.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_tasks_tab.dart';

import '../../test/support/fake_task_repository.dart' show MockUserSelectionBloc;
import '../../test/support/fake_team_task_repository.dart';
import '../../test/support/task_fixtures.dart';
import '../../test/support/team_task_fixtures.dart';
import 'capture_support.dart';

/// מסך מנהלים as the app draws it: the app bar and the "אירועים | משימות"
/// switch (the same widget and style as summary_screen.dart), on "משימות".
class _ManagersScreen extends StatelessWidget {
  const _ManagersScreen({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('מסך מנהלים'),
            centerTitle: true,
            automaticallyImplyLeading: false,
            actions: const [
              Padding(padding: EdgeInsets.symmetric(horizontal: 14), child: Icon(Icons.calendar_month)),
              Padding(padding: EdgeInsets.symmetric(horizontal: 14), child: Icon(Icons.home)),
              Padding(padding: EdgeInsets.symmetric(horizontal: 14), child: Icon(Icons.logout)),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<bool>(
                      showSelectedIcon: false,
                      style: SegmentedButton.styleFrom(
                        selectedBackgroundColor: AppTheme.primaryDark,
                        selectedForegroundColor: Colors.white,
                        visualDensity: const VisualDensity(vertical: -4),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: const Size(0, 34),
                      ),
                      segments: const [
                        ButtonSegment(value: false, label: Text('אירועים')),
                        ButtonSegment(value: true, label: Text('משימות')),
                      ],
                      selected: const {true},
                      onSelectionChanged: (_) {},
                    ),
                  ),
                ),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      );
}

void main() {
  setUpAll(loadStoryFonts);

  // Sunday 15/11/2026, 12:00 in Israel.
  final now = DateTime.utc(2026, 11, 15, 10);
  DateTime ago(int days) => now.subtract(Duration(days: days));

  final members = [
    buildMember(id: 'm1', name: 'דנה לוי', isPermanent: true),
    buildMember(id: 'm2', name: 'יוסי כהן', isPermanent: true),
    buildMember(id: 'm3', name: 'נועה ברק', isPermanent: true),
    buildMember(id: 'm4', name: 'עמית שלום'),
    buildMember(id: 'm5', name: 'רוני אדלר', isPermanent: true),
  ];
  final byId = {for (final m in members) m.id: m};
  final logistics = buildTopic(id: 'p1', name: 'לוגיסטיקה');
  final budget = buildTopic(id: 'p2', name: 'תקציב');

  // title, owner, urgency, created (days ago), last update (days ago | null),
  // deadline (days from today | null), done (days ago | null), topic
  final raw = <(String, String, TeamTaskUrgency, int, int?, int?, int?, String)>[
    ('להזמין אולם לטקס', 'm1', TeamTaskUrgency.high, 20, 9, -6, null, 'p1'),
    ('לסגור הסעות לאימון', 'm1', TeamTaskUrgency.high, 14, 2, -2, null, 'p1'),
    ('לתאם מזרנים', 'm2', TeamTaskUrgency.normal, 12, 12, -10, null, 'p1'),
    ('רשימת משתתפים סופית', 'm2', TeamTaskUrgency.high, 9, 0, 3, null, 'p1'),
    ('אישור תקציב כיבוד', 'm3', TeamTaskUrgency.high, 33, 33, -20, null, 'p2'),
    ('חשבונית לספק', 'm3', TeamTaskUrgency.normal, 6, 1, 4, null, 'p2'),
    ('הזמנת חולצות', 'm4', TeamTaskUrgency.low, 40, 35, -31, null, 'p2'),
    ('שילוט לכנס', 'm4', TeamTaskUrgency.normal, 3, null, 7, null, 'p1'),
    ('ציוד עזרה ראשונה', 'm5', TeamTaskUrgency.high, 8, 8, -1, null, 'p1'),
    ('תיאום צלם', 'm5', TeamTaskUrgency.normal, 1, null, 10, null, 'p1'),
    ('בדיקת רכבים', 'm1', TeamTaskUrgency.normal, 18, 6, null, null, 'p1'),
    ('עדכון רשימת קשר', 'm2', TeamTaskUrgency.low, 25, 25, null, null, 'p2'),
    ('לוח זמנים לאימון', 'm3', TeamTaskUrgency.normal, 0, null, 5, null, 'p1'),
    ('סידור חדרי לינה', 'm4', TeamTaskUrgency.high, 15, 4, -3, null, 'p1'),
    ('מצגת סיכום רבעון', 'm5', TeamTaskUrgency.normal, 11, 11, -8, null, 'p2'),
    ('הזמנת אוטובוסים', 'm1', TeamTaskUrgency.high, 20, 0, null, 0, 'p1'),
    ('סגירת תקציב רבעון', 'm3', TeamTaskUrgency.normal, 30, 2, null, 2, 'p2'),
    ('הדרכת בטיחות', 'm2', TeamTaskUrgency.normal, 25, 5, null, 5, 'p1'),
    ('קניית ציוד שטח', 'm4', TeamTaskUrgency.normal, 40, 15, null, 15, 'p1'),
    ('פרסום סיכום', 'm5', TeamTaskUrgency.low, 60, 50, null, 50, 'p2'),
  ];
  String deadline(int days) {
    final d = DateTime(2026, 11, 15).add(Duration(days: days));
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  final tasks = [
    for (final (i, r) in raw.indexed)
      buildTeamTask(
        id: 't$i',
        title: r.$1,
        assigneeIds: [r.$2],
        urgency: r.$3,
        createdAt: ago(r.$4),
        updates: r.$5 == null
            ? const []
            : [TaskUpdateEntry(id: 'u$i', text: 'עדכון', at: ago(r.$5!), byId: r.$2)],
        deadline: r.$6 == null ? null : deadline(r.$6!),
        status: r.$7 == null ? TeamTaskStatus.open : TeamTaskStatus.done,
        completedAt: r.$7 == null ? null : ago(r.$7!),
        link: TaskLink(TaskLinkType.topic, r.$8),
      ).copyWith(
        owners: [byId[r.$2]!],
        topic: () => r.$8 == 'p1' ? logistics : budget,
      ),
  ];
  final board = TeamTaskBoard(tasks: tasks, members: members, topics: [logistics, budget]);

  testWidgets('mgr_tasks: the tab, a column, the table, the team picture', (tester) async {
    await phone(tester);
    addTearDown(tester.view.reset);
    final viewer = buildMember(id: 'boss', name: 'מנהלת', isAdmin: true);
    final repository = FakeTeamTaskRepository();
    final cubit = MgrTasksCubit(repository, viewer, clock: () => now);
    final tasksBloc = TeamTaskBloc(repository: repository, clock: () => now, readAllForSummary: true)
      ..add(TeamTasksSubscribe(viewer));
    final userBloc = MockUserSelectionBloc();
    whenListen(userBloc, const Stream<UserSelectionState>.empty(),
        initialState: UserAuthenticated(viewer));
    addTearDown(() {
      unawaited(cubit.close());
      unawaited(tasksBloc.close());
    });
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider.value(value: cubit),
        BlocProvider.value(value: tasksBloc),
        BlocProvider<UserSelectionBloc>.value(value: userBloc),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        debugShowCheckedModeBanner: false,
        home: _ManagersScreen(child: MgrTasksView(viewer: viewer)),
      ),
    ));
    repository.controller.add(board);
    await tester.pump();
    await tester.pumpAndSettle();
    await capture(tester, 'mgr_tasks/01_tab');
    mark(tester, 'overviewButton', find.byKey(const Key('mgr-overview-button')));

    // Scroll to "עדכון סטטוס" and tap "בלי עדכון מעל שבוע".
    await tester.drag(find.byType(ListView).first, const Offset(0, -360));
    await tester.pumpAndSettle();
    await capture(tester, 'mgr_tasks/02_status_card');
    mark(tester, 'quietColumn', find.byKey(const Key('mgr-col-statusUpdate-3')));
    await tester.tap(find.byKey(const Key('mgr-col-statusUpdate-3')));
    await tester.pumpAndSettle();
    await capture(tester, 'mgr_tasks/03_filtered');
    mark(tester, 'chip', find.byKey(const Key('mgr-chip-statusUpdate')));

    // Down to the table, filtered.
    await tester.dragUntilVisible(find.byKey(const Key('mgr-table-title')),
        find.byType(ListView).first, const Offset(0, -300));
    await tester.drag(find.byType(ListView).first, const Offset(0, -120));
    await tester.pumpAndSettle();
    await capture(tester, 'mgr_tasks/04_table');

    // Back to the top, the team picture.
    await tester.drag(find.byType(ListView).first, const Offset(0, 6000));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('mgr-chip-statusUpdate')).first, warnIfMissed: false);
    cubit.clear(MgrChart.statusUpdate);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('mgr-overview-button')));
    await tester.pumpAndSettle();
    await capture(tester, 'mgr_tasks/05_overview');
    writePoints('mgr_tasks');
  });
}
