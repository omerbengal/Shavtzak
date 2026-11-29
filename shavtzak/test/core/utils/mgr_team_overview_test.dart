import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/mgr_task_stats.dart';
import 'package:shavtzak/domain/entities/team_task.dart';

import '../../support/team_task_fixtures.dart';

/// The team overview picture ("תמונת מצב לצוות", Omer msg 7378): per member,
/// past deadline / no log update for more than 3 days / high urgency / total.
void main() {
  final now = DateTime.utc(2026, 11, 15, 10); // 12:00 in Israel
  DateTime ago(int days) => now.subtract(Duration(days: days));
  TaskUpdateEntry entry(DateTime at) => TaskUpdateEntry(id: 'u', text: 'x', at: at, byId: 'm1');

  final tasks = [
    // m1: late + quiet + high (one task, three columns).
    buildTeamTask(id: 'a', assigneeIds: ['m1'], deadline: '2026-11-10', createdAt: ago(10),
        urgency: TeamTaskUrgency.high),
    // m1 + m2: quiet only (4 days, empty log counts from creation).
    buildTeamTask(id: 'b', assigneeIds: ['m1', 'm2'], createdAt: ago(4)),
    // m2: exactly 3 quiet days is not "more than 3".
    buildTeamTask(id: 'c', assigneeIds: ['m2'], createdAt: ago(3)),
    // m2: updated yesterday, old task: fits no column.
    buildTeamTask(id: 'd', assigneeIds: ['m2'], createdAt: ago(30), updates: [entry(ago(1))]),
    // m3: done, never counted.
    buildTeamTask(id: 'e', assigneeIds: ['m3'], status: TeamTaskStatus.done, completedAt: now,
        createdAt: ago(40)),
    // m3: high, updated today.
    buildTeamTask(id: 'f', assigneeIds: ['m3'], createdAt: ago(1), urgency: TeamTaskUrgency.high),
  ];

  test('per member: each column, each task once in the total; sorted by total', () {
    final o = mgrTeamOverview(tasks, MgrTaskFilter.none, now);
    expect([for (final r in o.rows) (r.id, r.late, r.quiet, r.high, r.total)], [
      ('m1', 1, 2, 1, 2),
      ('m2', 0, 1, 0, 1),
      ('m3', 0, 0, 1, 1),
    ]);
    // "כל הצוות": distinct tasks (b has two owners, counted once).
    expect((o.team.late, o.team.quiet, o.team.high, o.team.total), (1, 2, 2, 3));
  });

  test('a member with nothing to show is left out', () {
    final o = mgrTeamOverview([tasks[3]], MgrTaskFilter.none, now);
    expect(o.rows, isEmpty);
    expect(o.team.total, 0);
  });

  test('the owner filter keeps only the picked members, the link filter the tasks', () {
    final mine = mgrTeamOverview(tasks, MgrTaskFilter.none.copyWith(ownerIds: {'m2'}), now);
    expect(mine.rows.map((r) => r.id), ['m2']);
    expect(mine.team.total, 1);
    final linked = [
      buildTeamTask(id: 'g', assigneeIds: ['m4'], createdAt: ago(9),
          link: const TaskLink(TaskLinkType.topic, 'p1')),
      ...tasks,
    ];
    final byLink =
        mgrTeamOverview(linked, MgrTaskFilter.none.copyWith(linkKeys: {'topic:p1'}), now);
    expect(byLink.rows.map((r) => r.id), ['m4']);
  });

  test('chart selections do not narrow the picture', () {
    final o = mgrTeamOverview(tasks, MgrTaskFilter.none.toggle(MgrChart.closed, 0), now);
    expect(o.team.total, 3);
  });
}
