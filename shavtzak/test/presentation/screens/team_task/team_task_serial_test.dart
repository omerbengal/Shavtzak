import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/repositories/team_task_repository.dart';
import 'package:shavtzak/domain/entities/team_task.dart';
import 'package:shavtzak/presentation/screens/team_task/widgets/team_task_sheet.dart';

import '../../../support/task_fixtures.dart';
import '../../../support/team_task_fixtures.dart';
import '../../../support/team_tasks_harness.dart';

/// מס"ד (Yuval via Omer, 01/12/2026): every task's number "#47" before its
/// title on the row and in its card; the search finds it.
void main() {
  final omer = buildMember(id: 'o1', name: 'עומר בנגל', isAdmin: true);
  const topic = TaskLink(TaskLinkType.topic, 'p1');
  final numbered = buildTeamTask(id: 'a', serial: 47, title: 'להזמין אוטובוסים', link: topic, assigneeIds: ['o1'])
      .copyWith(owners: [omer], topic: () => buildTopic());
  final bare = buildTeamTask(id: 'b', title: 'לסדר ציוד', link: topic, assigneeIds: ['o1'])
      .copyWith(owners: [omer], topic: () => buildTopic());

  TeamTaskBoard board() => TeamTaskBoard(
        tasks: [numbered, bare],
        members: [omer],
        topics: [buildTopic()],
        categories: [buildCategory()],
      );

  testWidgets('the row shows "#47 " before the title; a task with no number shows none',
      (tester) async {
    await pumpTeamTasks(tester, user: omer, board: board());
    await tester.pumpAndSettle();
    final row = find.byKey(const Key('team-task-row-a'));
    expect(find.descendant(of: row, matching: find.text('#47 להזמין אוטובוסים')), findsOneWidget);
    final other = find.byKey(const Key('team-task-row-b'));
    expect(find.descendant(of: other, matching: find.text('לסדר ציוד')), findsOneWidget);
  });

  testWidgets('the card shows the number next to the title', (tester) async {
    await pumpTeamTasks(tester, user: omer, board: board());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('team-task-row-a')));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(TeamTaskSheet), matching: find.text('#47 להזמין אוטובוסים')),
        findsOneWidget);
  });

  testWidgets('"#47" in the search bar finds that task alone', (tester) async {
    await pumpTeamTasks(tester, user: omer, board: board());
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('team-filter-search')), '#47');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('team-task-row-a')), findsOneWidget);
    expect(find.byKey(const Key('team-task-row-b')), findsNothing);
  });
}
