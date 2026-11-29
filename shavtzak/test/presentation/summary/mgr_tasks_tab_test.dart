import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/services/task_import_files.dart';
import 'package:shavtzak/core/utils/mgr_task_stats.dart';
import 'package:shavtzak/data/repositories/team_task_repository.dart';
import 'package:shavtzak/domain/entities/team_task.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_export_actions.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_tasks_cubit.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_tasks_tab.dart';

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

void main() {
  late FakeTeamTaskRepository repository;
  late MgrTasksCubit cubit;
  late _Files files;

  setUp(() => files = _Files());

  Future<void> pumpTab(WidgetTester tester, {Size size = const Size(420, 900), bool board = true}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Made inside the test's zone, so its stream events are pumped.
    repository = FakeTeamTaskRepository();
    cubit = MgrTasksCubit(repository, buildMember(canAccessSummaryScreen: true), clock: () => now);
    addTearDown(cubit.close);
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: BlocProvider.value(
            value: cubit,
            child: MgrTasksView(viewer: buildMember(canAccessSummaryScreen: true), files: files),
          ),
        ),
      ),
    ));
    if (board) {
      repository.controller.add(TeamTaskBoard(tasks: fixture()));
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
    expect(find.text('המשימות שבסינון (1)'), findsOneWidget);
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

  test('fixture sanity: a done task is not open', () {
    expect(fixture().where((t) => t.status == TeamTaskStatus.done).length, 3);
  });
}
