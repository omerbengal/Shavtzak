import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/services/task_import_files.dart';
import 'package:shavtzak/core/utils/mgr_task_stats.dart';
import 'package:shavtzak/data/repositories/team_task_repository.dart';
import 'package:shavtzak/domain/entities/team_task.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/bloc/team_task/team_task_bloc.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_export_actions.dart';
import 'package:shavtzak/presentation/screens/team_task/widgets/team_task_sheet.dart';
import 'package:shavtzak/presentation/screens/team_task/widgets/team_task_style.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_tasks_cubit.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_tasks_tab.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_team_overview_image.dart';

import '../../support/fake_team_task_repository.dart';
import '../../support/mgr_task_fixture.dart';
import '../../support/task_fixtures.dart';
import '../../support/team_task_fixtures.dart';

class _Files implements TaskImportFiles {
  final saved = <String>[];

  @override
  Future<PickedImportFile?> pickXlsx() async => null;

  @override
  void saveXlsx(List<int> bytes, String filename) => saved.add(filename);
}

final members = [
  buildMember(id: 'm1', name: 'דנה', isPermanent: true),
  buildMember(id: 'm2', name: 'אבי'),
  buildMember(id: 'm3', name: 'גיל'),
];

void main() {
  late FakeTeamTaskRepository repository;
  late MgrTasksCubit cubit;
  late TeamTaskBloc tasksBloc;
  late _Files files;

  setUp(() => files = _Files());

  Future<void> pumpTab(WidgetTester tester,
      {Size size = const Size(420, 900),
      bool board = true,
      TeamTaskBoard? with_,
      TeamMember? as}) async {
    final viewer = as ?? buildMember(canAccessSummaryScreen: true);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Made inside the test's zone, so its stream events are pumped.
    repository = FakeTeamTaskRepository();
    cubit = MgrTasksCubit(repository, viewer, clock: () => now);
    addTearDown(cubit.close);
    tasksBloc = TeamTaskBloc(repository: repository, clock: () => now, readAllForSummary: true)
      ..add(TeamTasksSubscribe(viewer));
    addTearDown(tasksBloc.close);
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: cubit),
              BlocProvider.value(value: tasksBloc),
            ],
            child: MgrTasksView(viewer: viewer, files: files),
          ),
        ),
      ),
    ));
    if (board) {
      repository.controller.add(with_ ?? TeamTaskBoard(tasks: fixture(), members: members));
      await tester.pump();
      await tester.pump();
    }
  }

  testWidgets('the five cards in Yuval\'s order', (tester) async {
    await pumpTab(tester, size: const Size(420, 6000));
    final tops = [
      for (final card in MgrCard.values) tester.getTopLeft(find.byKey(Key('mgr-card-${card.name}'))).dy,
    ];
    expect([...tops]..sort(), tops);
    expect(find.text('משימות פתוחות'), findsWidgets);
    expect(find.text('גבוהה, בלי עדכון ביומן'), findsOneWidget);
    expect(find.text('כל המשימות (12)'), findsOneWidget);
  });

  testWidgets('a column filters the table; its chip\'s ✕ clears it', (tester) async {
    await pumpTab(tester, size: const Size(420, 6000));
    await tester.tap(find.byKey(const Key('mgr-col-highQuiet-2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mgr-chip-highQuiet')), findsOneWidget);
    expect(find.text('דחיפות: 7-29 ימים'), findsOneWidget);
    expect(find.text('1 משימות בסינון'), findsOneWidget);
    expect(cubit.state.filter.selected, {MgrChart.highQuiet: 2});

    await tester.tap(find.descendant(
        of: find.byKey(const Key('mgr-chip-highQuiet')), matching: find.byIcon(Icons.close)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mgr-chip-highQuiet')), findsNothing);
    expect(find.text('כל המשימות (12)'), findsOneWidget);
  });

  testWidgets('a closed selection dims the open cards and says why', (tester) async {
    await pumpTab(tester, size: const Size(420, 6000));
    cubit.toggle(MgrChart.closed, 0);
    await tester.pumpAndSettle();
    expect(find.text('יש סינון על משימות שנסגרו, ולכן הכרטיס הזה ריק'), findsNWidgets(4));
  });

  testWidgets('wide: the table stands beside the cards', (tester) async {
    await pumpTab(tester, size: const Size(1200, 900));
    final cards = tester.getRect(find.byKey(const Key('mgr-cards-column')));
    final table = tester.getRect(find.byKey(const Key('mgr-table-column')));
    // Right to left: the cards on the right, the table on their left.
    expect(table.right, lessThanOrEqualTo(cards.left));
    expect(table.top, cards.top);
  });

  testWidgets('a refused read shows a notice, not a spinner', (tester) async {
    await pumpTab(tester, board: false);
    repository.controller
        .addError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
    await tester.pumpAndSettle();
    expect(find.text('אין לך עדיין הרשאה לראות את כל המשימות'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('the table\'s image holds exactly the filtered rows', (tester) async {
    await pumpTab(tester, size: const Size(1200, 900));
    cubit.toggle(MgrChart.late, 2); // c, d
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('mgr-image-table')));
    await tester.pumpAndSettle();
    final image = tester.widget<MgrTableImage>(find.byType(MgrTableImage));
    expect(image.data.rows.map((t) => t.id).toSet(), {'c', 'd'});
    expect(image.data.title, 'כל המשימות');
    expect(find.text('עבר הדדליין: 8-14 ימים · 2 משימות'), findsOneWidget);
  });

  testWidgets('a card\'s Excel saves a file named by the card and the date', (tester) async {
    await pumpTab(tester, size: const Size(1200, 3000));
    await tester.tap(find.byKey(const Key('mgr-excel-late')));
    await tester.pump();
    expect(files.saved, ['עבר הדדליין 15.11.2026.xlsx']);
  });

  testWidgets('the image is one picture as tall as its rows', (tester) async {
    Future<double> heightOf(int count) async {
      final rows = [for (var i = 0; i < count; i++) buildTeamTask(id: 't$i', title: 'משימה $i')];
      await tester.pumpWidget(MaterialApp(
        home: SingleChildScrollView(
          child: MgrTableImage(
              data: MgrExport(title: 'כל המשימות', filterLabel: 'בלי סינון', rows: rows), now: now),
        ),
      ));
      return tester.getSize(find.byType(MgrTableImage)).height;
    }

    final short = await heightOf(25);
    final long = await heightOf(60);
    expect(long, greaterThan(short * 2));
    expect(find.byKey(const Key('mgr-image-table')), findsOneWidget);
  });

  testWidgets('owners: several, a search, a member with no task greyed (msg 7355)', (tester) async {
    await pumpTab(tester, size: const Size(420, 900));
    await tester.tap(find.byKey(const Key('mgr-filter-owner')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mgr-owner-search')), findsOneWidget);
    // Permanent on top; the others in a closed fold at the bottom (msg 7372).
    expect(find.byKey(const Key('mgr-owner-m1')), findsOneWidget);
    expect(find.byKey(const Key('mgr-owner-m2')), findsNothing);
    expect(
        find.descendant(
            of: find.byType(ExpansionTile), matching: find.byType(Checkbox, skipOffstage: false)),
        findsNothing,
        reason: 'the fold has no select-all box');
    expect(tester.getTopLeft(find.byKey(const Key('mgr-owner-others'))).dy,
        greaterThan(tester.getTopLeft(find.byKey(const Key('mgr-owner-m1'))).dy));
    await tester.tap(find.byKey(const Key('mgr-owner-others')));
    await tester.pumpAndSettle();
    // גיל owns nothing: shown, greyed, not pickable.
    final gil = tester.widget<CheckboxListTile>(find.byKey(const Key('mgr-owner-m3')));
    expect(gil.onChanged, isNull);
    expect(find.text('אין משימות'), findsOneWidget);
    await tester.tap(find.byKey(const Key('mgr-owner-m1')));
    await tester.tap(find.byKey(const Key('mgr-owner-m2')));
    await tester.pump();
    expect(cubit.state.filter.ownerIds, {'m1', 'm2'});
    await tester.enterText(find.byKey(const Key('mgr-owner-search')), 'אב');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mgr-owner-m1')), findsNothing);
    expect(find.byKey(const Key('mgr-owner-m2')), findsOneWidget);
    await tester.tap(find.byKey(const Key('mgr-picker-done')));
    await tester.pumpAndSettle();
    expect(find.text('אחראים (2)'), findsOneWidget);
  });

  testWidgets('links: a fold per category, the whole of it or one event, and a search', (tester) async {
    final cat = buildCategory(id: 'c1', name: 'חנוכה');
    final e1 = buildEvent(id: 'e1', name: 'הדלקה', categoryId: 'c1');
    final e2 = buildEvent(id: 'e2', name: 'מסיבה', categoryId: 'c1');
    final tasks = [
      buildTeamTask(id: 'a', link: const TaskLink(TaskLinkType.event, 'e1'), event: e1, events: [e1], createdAt: now),
      buildTeamTask(id: 'b', link: const TaskLink(TaskLinkType.event, 'e2'), event: e2, events: [e2], createdAt: now),
      buildTeamTask(id: 'c', link: const TaskLink(TaskLinkType.category, 'c1'), category: cat, createdAt: now),
      buildTeamTask(id: 'd', createdAt: now),
    ];
    await pumpTab(tester,
        with_: TeamTaskBoard(tasks: tasks, members: members, categories: [cat]));
    await tester.tap(find.byKey(const Key('mgr-filter-link')));
    await tester.pumpAndSettle();
    // The fold's box ticks the category and every event in it.
    await tester.tap(find.byKey(const Key('mgr-link-group-box-0')));
    await tester.pump();
    expect(cubit.state.filter.linkKeys, {'category:c1', 'event:e1', 'event:e2'});
    await tester.tap(find.byKey(const Key('mgr-link-group-box-0')));
    await tester.pump();
    expect(cubit.state.filter.linkKeys, isEmpty);
    // Search "מסיב": the fold stays, open, with only that event.
    await tester.enterText(find.byKey(const Key('mgr-link-search')), 'מסיב');
    await tester.pumpAndSettle();
    expect(find.text('חנוכה'), findsOneWidget);
    expect(find.text('אירוע - הדלקה'), findsNothing);
    await tester.tap(find.text('אירוע - מסיבה'));
    await tester.pump();
    expect(cubit.state.filter.linkKeys, {'event:e2'});
    await tester.tap(find.byKey(const Key('mgr-picker-done')));
    await tester.pumpAndSettle();
    expect(find.text('1 משימות בסינון'), findsOneWidget);
  });

  testWidgets("a row opens the task's own card; editing only with ניהול משימות", (tester) async {
    await pumpTab(tester, size: const Size(1200, 900));
    await tester.tap(find.text('להזמין אולם').first);
    await tester.pumpAndSettle();
    expect(tester.widget<TeamTaskSheet>(find.byType(TeamTaskSheet)).taskId, isNotEmpty);
    expect(find.text('פתיחה במשימות'), findsNothing);
    expect((tasksBloc.state as TeamTasksLoaded).canManage, isFalse);
  });

  testWidgets('a manager gets the same card, editable', (tester) async {
    await pumpTab(tester,
        size: const Size(1200, 900), as: buildMember(id: 'boss', name: 'בוס', canManageTeamTasks: true));
    await tester.tap(find.text('להזמין אולם').first);
    await tester.pumpAndSettle();
    expect(find.byType(TeamTaskSheet), findsOneWidget);
    expect((tasksBloc.state as TeamTasksLoaded).canManage, isTrue);
  });

  testWidgets('a permanent member has the blue shield in the owner filter and the table (msg 7365)',
      (tester) async {
    final dana = members.first;
    final tasks = [
      buildTeamTask(id: 'x', title: 'משימה של דנה', assigneeIds: ['m1'], createdAt: now)
          .copyWith(owners: [dana]),
      buildTeamTask(id: 'y', title: 'משימה של אבי', assigneeIds: ['m2'], createdAt: now)
          .copyWith(owners: [members[1]]),
    ];
    await pumpTab(tester,
        size: const Size(1200, 900), with_: TeamTaskBoard(tasks: tasks, members: members));
    // The table: one shield, דנה's.
    expect(
        find.descendant(
            of: find.byKey(const Key('mgr-tasks-table')), matching: find.byType(PermanentMemberMark)),
        findsOneWidget);
    await tester.tap(find.byKey(const Key('mgr-filter-owner')));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byKey(const Key('mgr-owner-m1')), matching: find.byType(PermanentMemberMark)),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const Key('mgr-owner-m2')), matching: find.byType(PermanentMemberMark)),
        findsNothing);
  });

  testWidgets('a search for a member who is not permanent opens their fold', (tester) async {
    await pumpTab(tester);
    await tester.tap(find.byKey(const Key('mgr-filter-owner')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mgr-owner-m2')), findsNothing);
    await tester.enterText(find.byKey(const Key('mgr-owner-search')), 'אבי');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mgr-owner-m2')), findsOneWidget);
  });

  testWidgets('"ללא שיוך" lines up with the boxes of the folds (msg 7372)', (tester) async {
    final cat = buildCategory(id: 'c1', name: 'חנוכה');
    final e1 = buildEvent(id: 'e1', name: 'הדלקה', categoryId: 'c1');
    await pumpTab(tester,
        with_: TeamTaskBoard(tasks: [
          buildTeamTask(id: 'a', link: const TaskLink(TaskLinkType.event, 'e1'), event: e1, events: [e1], createdAt: now),
          buildTeamTask(id: 'b', createdAt: now),
        ], members: members, categories: [cat]));
    await tester.tap(find.byKey(const Key('mgr-filter-link')));
    await tester.pumpAndSettle();
    final head = tester.getRect(find.byKey(const Key('mgr-link-group-box-0')));
    final none = tester.getRect(find.byKey(const Key('mgr-link-box-none')));
    expect(none.right, head.right);
    expect(none.width, head.width);
    final headText = tester.widget<Text>(find.text('חנוכה'));
    final noneText = tester.widget<Text>(find.text('ללא שיוך').last);
    expect(noneText.style?.fontWeight, headText.style?.fontWeight);
    await tester.tap(find.byKey(const Key('mgr-link-box-none')));
    await tester.pump();
    expect(cubit.state.filter.linkKeys, {'none'});
  });

  testWidgets('"תמונת מצב לצוות" makes one picture of the live tasks (msg 7378)', (tester) async {
    await pumpTab(tester, size: const Size(1200, 900));
    await tester.tap(find.byKey(const Key('mgr-overview-button')));
    await tester.pumpAndSettle();
    final image = tester.widget<MgrTeamOverviewImage>(find.byType(MgrTeamOverviewImage));
    expect(image.overview, mgrTeamOverview(fixture(), MgrTaskFilter.none, now));
    expect(find.byKey(const Key('mgr-overview-table')), findsOneWidget);
    expect(find.text('כל הצוות'), findsOneWidget);
    // דנה (m1) is permanent: her line has the shield.
    expect(
        find.descendant(
            of: find.byKey(const Key('mgr-overview-image')),
            matching: find.byType(PermanentMemberMark)),
        findsOneWidget);
    expect(find.textContaining('15/11/2026 12:00'), findsOneWidget);
  });

  test('fixture sanity: a done task is not open', () {
    expect(fixture().where((t) => t.status == TeamTaskStatus.done).length, 3);
  });
}
