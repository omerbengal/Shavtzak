import '../../domain/entities/imported_stage.dart';
import 'stage_model.dart';
import 'task_item_model.dart';

/// The payload of the backend's `stage.import`: each stage and its tasks in
/// exactly the shape `stage.insert` and `task.insert` take.
class StageImportModel {
  static Map<String, dynamic> toMutationPayload(
    String eventId,
    List<ImportedStage> stages,
  ) {
    return {
      'eventId': eventId,
      'stages': [for (final imported in stages) _stageWithTasks(imported)],
    };
  }

  /// The payload of `stage.duplicate`: one new stage with its tasks, and the
  /// stage it was copied from. The backend numbers the tasks as listed.
  static Map<String, dynamic> toDuplicatePayload(
    String sourceStageId,
    ImportedStage copy,
  ) =>
      {'sourceStageId': sourceStageId, ..._stageWithTasks(copy)};

  static Map<String, dynamic> _stageWithTasks(ImportedStage imported) => {
        'stage': StageModel.toMutationPayload(imported.stage),
        'tasks': [
          for (final task in imported.tasks)
            TaskItemModel.toMutationPayload(task),
        ],
      };
}
