import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/mgr_task_stats.dart';
import 'package:shavtzak/core/utils/team_task_rules.dart';
import 'package:shavtzak/data/repositories/team_task_repository.dart';
import 'package:shavtzak/presentation/screens/summary/tasks/mgr_tasks_cubit.dart';

import '../../support/fake_team_task_repository.dart';
import '../../support/task_fixtures.dart';
import '../../support/team_task_fixtures.dart';

void main() {
  late FakeTeamTaskRepository repository;
  setUp(() => repository = FakeTeamTaskRepository());

  test('who reads every task in the managers screen', () {
    expect(canSeeAllTeamTasksInSummary(buildMember()), isFalse);
    expect(canSeeAllTeamTasksInSummary(buildMember(canAccessSummaryScreen: true)), isTrue);
    expect(canSeeAllTeamTasksInSummary(buildMember(canManageTeamTasks: true)), isTrue);
    expect(canSeeAllTeamTasksInSummary(buildMember(isAdmin: true)), isTrue);
    // The tasks screen's "כל המשימות" stays for managers only.
    expect(canManageTeamTasks(buildMember(canAccessSummaryScreen: true)), isFalse);
  });

  test('loads the board for the viewer', () async {
    final viewer = buildMember(canAccessSummaryScreen: true);
    final cubit = MgrTasksCubit(repository, viewer);
    expect(cubit.state.loading, isTrue);
    expect(repository.viewers, [viewer]);
    final board = TeamTaskBoard(tasks: [buildTeamTask()]);
    repository.controller.add(board);
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.board, board);
    expect(cubit.state.loading, isFalse);
    await cubit.close();
  });

  test('a permission-denied stream says so instead of spinning', () async {
    final cubit = MgrTasksCubit(repository, buildMember(canAccessSummaryScreen: true));
    repository.controller.addError(FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.denied, isTrue);
    expect(cubit.state.loading, isFalse);
    await cubit.close();
  });

  test('another error is a failure', () async {
    final cubit = MgrTasksCubit(repository, buildMember());
    repository.controller.addError(StateError('x'));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.failed, isTrue);
    expect(cubit.state.denied, isFalse);
    await cubit.close();
  });

  test('the filter: toggle twice clears, owner and link set and clear', () async {
    final cubit = MgrTasksCubit(repository, buildMember());
    cubit.toggle(MgrChart.late, 1);
    expect(cubit.state.filter.selected, {MgrChart.late: 1});
    cubit.toggle(MgrChart.late, 1);
    expect(cubit.state.filter, MgrTaskFilter.none);
    cubit.setOwners({'m2', 'm3'});
    cubit.setLinks({'topic:p1'});
    expect(cubit.state.filter.ownerIds, {'m2', 'm3'});
    expect(cubit.state.filter.linkKeys, {'topic:p1'});
    cubit.setOwners({});
    cubit.setLinks({});
    expect(cubit.state.filter, MgrTaskFilter.none);
    await cubit.close();
  });
}
