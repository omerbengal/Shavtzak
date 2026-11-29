import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/mgr_task_stats.dart';
import 'package:shavtzak/domain/entities/team_task.dart';

import '../../support/mgr_task_fixture.dart';
import '../../support/team_task_fixtures.dart';

void main() {
  final tasks = fixture();
  List<int> counts(MgrChart chart, [MgrTaskFilter filter = MgrTaskFilter.none]) =>
      mgrCounts(chart, tasks, filter, now);
  List<String> ids(List<TeamTask> rows) => rows.map((t) => t.id).toList();

  group('counts with no filter', () {
    test('every chart', () {
      expect(counts(MgrChart.created), [1, 2, 4, 6]);
      expect(counts(MgrChart.statusUpdate), [1, 4, 6, 4, 2]);
      expect(counts(MgrChart.byUrgency), [5, 2, 1]);
      expect(counts(MgrChart.highQuiet), [1, 2, 1, 1]);
      expect(counts(MgrChart.late), [1, 1, 2, 2, 1]);
      expect(counts(MgrChart.closed), [1, 1, 1, 2]);
    });

    test('a high task updated today is in no "גבוהה, בלי עדכון" column', () {
      final fresh = [buildTeamTask(id: 'x', createdAt: now, urgency: TeamTaskUrgency.high)];
      expect(mgrCounts(MgrChart.highQuiet, fresh, MgrTaskFilter.none, now), [0, 0, 0, 0]);
      expect(mgrCounts(MgrChart.statusUpdate, fresh, MgrTaskFilter.none, now), [1, 1, 1, 0, 0]);
    });

    test('a log entry counts, a status change does not', () {
      final logged = buildTeamTask(
          id: 'y',
          createdAt: ago(20),
          statusChangedAt: now,
          urgency: TeamTaskUrgency.high,
          updates: [TaskUpdateEntry(id: 'u', text: 'ok', at: ago(1), byId: 'm1')]);
      expect(mgrInColumn(MgrChart.highQuiet, 0, logged, now), isTrue);
    });

    test('no deadline, or a deadline today, is never late', () {
      final t = [buildTeamTask(id: 'n'), buildTeamTask(id: 't', deadline: '2026-11-15')];
      expect(mgrCounts(MgrChart.late, t, MgrTaskFilter.none, now), [0, 0, 0, 0, 0]);
    });
  });

  group('cross-filter', () {
    test("another chart's selection filters, the chart's own does not", () {
      final filter = MgrTaskFilter.none.toggle(MgrChart.highQuiet, 1); // b, d
      expect(counts(MgrChart.late, filter), [0, 1, 1, 0, 0]);
      expect(counts(MgrChart.highQuiet, filter), [1, 2, 1, 1]);
      expect(ids(mgrFilteredTasks(tasks, filter, now)), unorderedEquals(['b', 'd']));
    });

    test('a selection on "משימות שנסגרו" empties every open chart', () {
      final filter = MgrTaskFilter.none.toggle(MgrChart.closed, 3);
      for (final chart in MgrChart.values.where((c) => !c.onClosed)) {
        expect(counts(chart, filter).every((n) => n == 0), isTrue, reason: chart.name);
      }
      expect(mgrOpenTotal(tasks, filter, now), 0);
      final both = filter.toggle(MgrChart.late, 0);
      expect(mgrFilteredTasks(tasks, both, now), isEmpty);
      expect(counts(MgrChart.late, both.clear(MgrChart.closed)), [1, 1, 2, 2, 1]);
    });

    test('toggle twice clears; clear removes', () {
      final once = MgrTaskFilter.none.toggle(MgrChart.late, 2);
      expect(once.selected, {MgrChart.late: 2});
      expect(once.toggle(MgrChart.late, 2), MgrTaskFilter.none);
      expect(once.toggle(MgrChart.late, 1).selected, {MgrChart.late: 1});
      expect(once.clear(MgrChart.late), MgrTaskFilter.none);
    });

    test('the owner dropdown matches any owner of a task', () {
      final filter = MgrTaskFilter.none.copyWith(ownerId: () => 'm2');
      expect(counts(MgrChart.late, filter), [0, 1, 0, 0, 0]);
    });

    test('the link dropdown matches every event of a task', () {
      final several = buildTeamTask(
          id: 's',
          link: const TaskLink(TaskLinkType.event, 'e1'),
          eventIds: const ['e1', 'e2'],
          createdAt: now);
      final filter = MgrTaskFilter.none.copyWith(linkKey: () => 'event:e2');
      expect(mgrFilteredTasks([several, ...tasks], filter, now).map((t) => t.id), ['s']);
      final none = MgrTaskFilter.none.copyWith(linkKey: () => mgrNoLinkKey);
      expect(mgrFilteredTasks([several, ...tasks], none, now).length, tasks.length);
    });
  });

  group('rows', () {
    test('the table: every task with no filter, open first, high and quiet first', () {
      final rows = mgrFilteredTasks(tasks, MgrTaskFilter.none, now);
      expect(rows.length, tasks.length);
      expect(ids(rows).take(5), ['g', 'f', 'd', 'b', 'h']);
      expect(ids(rows).sublist(8).toSet(), {'i', 'j', 'k', 'l'});
    });

    test('a card with nothing selected stands for its tasks', () {
      List<String> rows(MgrCard card) => ids(mgrCardRows(card, tasks, MgrTaskFilter.none, now));
      expect(rows(MgrCard.late).toSet(), {'a', 'b', 'c', 'd', 'e', 'f', 'g'});
      expect(rows(MgrCard.closed).toSet(), {'i', 'j'});
      const open = {'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'};
      expect(rows(MgrCard.open).toSet(), open);
      expect(rows(MgrCard.statusUpdate).toSet(), open);
      expect(rows(MgrCard.urgency).toSet(), open);
    });

    test("a card with a selected column holds only it, under the others' selections", () {
      final filter = MgrTaskFilter.none.toggle(MgrChart.late, 2); // c, d
      expect(ids(mgrCardRows(MgrCard.late, tasks, filter, now)).toSet(), {'c', 'd'});
      final both = filter.toggle(MgrChart.byUrgency, 0); // + high
      expect(ids(mgrCardRows(MgrCard.urgency, tasks, both, now)), ['d']);
    });

    test('the open total ignores its own chart', () {
      expect(mgrOpenTotal(tasks, MgrTaskFilter.none, now), 8);
      expect(mgrOpenTotal(tasks, MgrTaskFilter.none.toggle(MgrChart.created, 0), now), 8);
      expect(mgrOpenTotal(tasks, MgrTaskFilter.none.toggle(MgrChart.byUrgency, 0), now), 5);
    });
  });
}
