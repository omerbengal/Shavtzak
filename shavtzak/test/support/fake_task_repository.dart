import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/repositories/task_repository.dart';
import 'package:shavtzak/domain/entities/stage.dart';
import 'package:shavtzak/domain/entities/task_item.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_event.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_state.dart';
import 'package:shavtzak/domain/entities/imported_stage.dart';
import 'package:shavtzak/domain/entities/stage_sync_plan.dart';

class MockUserSelectionBloc
    extends MockBloc<UserSelectionEvent, UserSelectionState>
    implements UserSelectionBloc {}

/// A repository for the tasks screens' widget tests: the test pushes the board
/// through [controller], and records every mutation in [calls]. A mutation
/// throws [failWith] when it is set, and waits for [gate] while that is set.
class FakeTaskRepository extends Fake implements TaskRepository {
  StreamController<TaskBoard> controller = StreamController<TaskBoard>();
  int watchCalls = 0;
  final calls = <String>[];
  Object? failWith;

  /// While set, a mutation does not answer until the test completes it.
  Completer<void>? gate;

  /// Who is assigned to each event, as the task form sees it.
  Map<String, List<TeamMember>> assigneesByEvent = {};

  @override
  Stream<List<TeamMember>> watchEventAssignees(String eventId) =>
      Stream.value(assigneesByEvent[eventId] ?? const []);

  @override
  Stream<TaskBoard> watchBoard() {
    watchCalls++;
    return controller.stream;
  }

  Future<void> _record(String call) async {
    calls.add(call);
    await gate?.future;
    final failure = failWith;
    if (failure != null) throw failure;
  }

  @override
  Future<void> insertTask(TaskItem task) {
    insertedTasks.add(task);
    return _record('insert:${task.title}');
  }

  /// Every task sent to [insertTask], in order.
  final insertedTasks = <TaskItem>[];

  /// Every stage copy sent to [duplicateStage], in order.
  final duplicatedStages = <ImportedStage>[];

  @override
  Future<void> duplicateStage(String sourceStageId, ImportedStage copy) {
    duplicatedStages.add(copy);
    return _record('duplicateStage:$sourceStageId');
  }

  /// Every task sent to [updateTask], in order.
  final updatedTasks = <TaskItem>[];

  /// Every stage sent to [updateStage], in order.
  final updatedStages = <Stage>[];

  @override
  Future<void> updateTask(TaskItem task) {
    updatedTasks.add(task);
    return _record('update:${task.id}');
  }

  @override
  Future<void> deleteTask(String taskId) => _record('delete:$taskId');

  @override
  Future<void> reorderTasks(
    String eventId,
    String stageId,
    List<String> taskIds,
  ) =>
      _record('reorder:$stageId:${taskIds.join(',')}');

  @override
  Future<void> setSubtaskDone(String taskId, String subtaskId, bool isDone) =>
      _record('subtask:$taskId:$subtaskId:$isDone');

  @override
  Future<void> setTaskComplete(String taskId, bool isComplete) =>
      _record('complete:$taskId:$isComplete');

  @override
  Future<void> setTaskHidden(String taskId, bool isHidden) =>
      _record('hidden:$taskId:$isHidden');

  @override
  Future<void> setTaskAssigneeUpdate(String taskId, String text) =>
      _record('note:$taskId:$text');

  @override
  Future<void> insertStage(Stage stage) => _record('insertStage:${stage.title}');

  @override
  Future<void> updateStage(Stage stage) {
    updatedStages.add(stage);
    return _record('updateStage:${stage.id}');
  }

  @override
  Future<void> setStageHidden(String stageId, bool isHidden) =>
      _record('stageHidden:$stageId:$isHidden');

  @override
  Future<void> deleteStage(String stageId) => _record('deleteStage:$stageId');

  @override
  Future<void> deleteAllStages(String eventId) =>
      _record('deleteAllStages:$eventId');

  @override
  Future<void> importStages(String eventId, List<ImportedStage> stages) =>
      _record('importStages:$eventId:${stages.length}');

  @override
  Future<void> syncStages(String eventId, StageSyncPlan plan) =>
      _record('syncStages:$eventId');
}
