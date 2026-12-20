part of 'task_bloc.dart';

abstract class TaskEvent extends Equatable {
  const TaskEvent();

  @override
  List<Object?> get props => [];
}

/// Start watching every task. Ignored while a subscription is already live.
class LoadTasks extends TaskEvent {
  const LoadTasks();
}

class CreateStage extends TaskEvent {
  final Stage stage;
  final CrudActionCompleter? completion;

  const CreateStage(this.stage, {this.completion});

  @override
  List<Object?> get props => [stage];
}

class ImportStages extends TaskEvent {
  final String eventId;
  final List<ImportedStage> stages;
  final CrudActionCompleter? completion;

  const ImportStages(this.eventId, this.stages, {this.completion});

  @override
  List<Object?> get props => [eventId, stages];
}

/// Saves [copy], a copy of the stage [sourceStageId] with all its tasks.
class DuplicateStage extends TaskEvent {
  final String sourceStageId;
  final ImportedStage copy;
  final CrudActionCompleter? completion;

  const DuplicateStage(this.sourceStageId, this.copy, {this.completion});

  @override
  List<Object?> get props => [sourceStageId, copy];
}

/// Brings an event in line with an updated import file.
class SyncStages extends TaskEvent {
  final String eventId;
  final StageSyncPlan plan;
  final CrudActionCompleter? completion;

  const SyncStages(this.eventId, this.plan, {this.completion});

  @override
  List<Object?> get props => [eventId, plan];
}

class UpdateStage extends TaskEvent {
  final Stage stage;
  final CrudActionCompleter? completion;

  const UpdateStage(this.stage, {this.completion});

  @override
  List<Object?> get props => [stage];
}

/// Hide a stage with all its tasks, or show it again (managers only).
class SetStageHidden extends TaskEvent {
  final String stageId;
  final bool isHidden;
  final CrudActionCompleter? completion;

  const SetStageHidden({
    required this.stageId,
    required this.isHidden,
    this.completion,
  });

  @override
  List<Object?> get props => [stageId, isHidden];
}

/// Delete a stage and every task under it.
class DeleteStage extends TaskEvent {
  final String stageId;
  final CrudActionCompleter? completion;

  const DeleteStage(this.stageId, {this.completion});

  @override
  List<Object?> get props => [stageId];
}

/// Delete every stage of an event and every task under them.
class DeleteAllStages extends TaskEvent {
  final String eventId;
  final CrudActionCompleter? completion;

  const DeleteAllStages(this.eventId, {this.completion});

  @override
  List<Object?> get props => [eventId];
}

class CreateTask extends TaskEvent {
  final TaskItem task;
  final CrudActionCompleter? completion;

  const CreateTask(this.task, {this.completion});

  @override
  List<Object?> get props => [task];
}

class UpdateTask extends TaskEvent {
  final TaskItem task;
  final CrudActionCompleter? completion;

  const UpdateTask(this.task, {this.completion});

  @override
  List<Object?> get props => [task];
}

/// A stage's tasks in their new order, each already carrying its new
/// [TaskItem.order] (its place in the list).
class ReorderTasks extends TaskEvent {
  final String eventId;
  final String stageId;
  final List<TaskItem> tasks;
  final CrudActionCompleter? completion;

  const ReorderTasks(
    this.eventId,
    this.stageId,
    this.tasks, {
    this.completion,
  });

  @override
  List<Object?> get props => [eventId, stageId, tasks];
}

class DeleteTask extends TaskEvent {
  final String taskId;
  final CrudActionCompleter? completion;

  const DeleteTask(this.taskId, {this.completion});

  @override
  List<Object?> get props => [taskId];
}

class ToggleSubtask extends TaskEvent {
  final String taskId;
  final String subtaskId;
  final bool isDone;
  final CrudActionCompleter? completion;

  const ToggleSubtask({
    required this.taskId,
    required this.subtaskId,
    required this.isDone,
    this.completion,
  });

  @override
  List<Object?> get props => [taskId, subtaskId, isDone];
}

/// Complete or reopen a task that has no subtasks.
class SetTaskComplete extends TaskEvent {
  final String taskId;
  final bool isComplete;
  final CrudActionCompleter? completion;

  const SetTaskComplete({
    required this.taskId,
    required this.isComplete,
    this.completion,
  });

  @override
  List<Object?> get props => [taskId, isComplete];
}

/// Hide a task from team members, or show it again (managers only).
class SetTaskHidden extends TaskEvent {
  final String taskId;
  final bool isHidden;
  final CrudActionCompleter? completion;

  const SetTaskHidden({
    required this.taskId,
    required this.isHidden,
    this.completion,
  });

  @override
  List<Object?> get props => [taskId, isHidden];
}

/// Save the assignees' status note. An empty [text] clears it.
class SaveAssigneeUpdate extends TaskEvent {
  final String taskId;
  final String text;
  final CrudActionCompleter? completion;

  const SaveAssigneeUpdate({
    required this.taskId,
    required this.text,
    this.completion,
  });

  @override
  List<Object?> get props => [taskId, text];
}
