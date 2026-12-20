import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/debug/logger.dart';
import '../../../core/services/task_import_files.dart';
import '../../../core/utils/crud_action_result.dart';
import '../../../core/utils/task_cycle_copy.dart';
import '../../../core/utils/task_import/task_import_template.dart';
import '../../../core/utils/task_progress.dart';
import '../../../data/repositories/task_repository.dart';
import '../../../domain/entities/event.dart';
import '../../../domain/entities/stage.dart';
import '../../../domain/entities/subtask.dart';
import '../../../domain/entities/task_item.dart';
import '../../../domain/entities/team_member.dart';
import '../../bloc/task/task_bloc.dart';
import 'widgets/assignee_update_dialog.dart';
import 'widgets/confirm_delete_dialog.dart';
import 'widgets/stage_form_modal.dart';
import 'widgets/task_cycle_copy_dialog.dart';
import 'widgets/task_form_modal.dart';
import 'widgets/task_import_dialog.dart';
import 'widgets/task_sync_dialog.dart';

/// The tasks screen's actions: each sends one [TaskBloc] event. The forms
/// and dialogs show their own outcome; a tick that fails is reported in a
/// red snackbar.
mixin TaskScreenActions<T extends StatefulWidget> on State<T> {
  /// The screen's ticking "now", handed to the forms.
  DateTime get actionTime;

  /// Picking the import file and saving the template; faked in tests.
  TaskImportFiles get importFiles;

  /// Whether this screen shows hidden stages and tasks (only the editing
  /// screen does). Where it does not, hiding one makes it vanish, so the
  /// message says where it went.
  bool get showsHidden;

  Future<CrudActionResult> sendTaskEvent(
    TaskEvent Function(CrudActionCompleter completion) build,
  ) {
    final completion = CrudActionCompleter();
    context.read<TaskBloc>().add(build(completion));
    return completion.future;
  }

  /// For the ticks, which have no dialog: a failure goes to a snackbar.
  Future<void> dispatchTaskEvent(
    TaskEvent Function(CrudActionCompleter completion) build,
  ) async {
    final result = await sendTaskEvent(build);
    if (!mounted || result.isSuccess) return;
    _showError(result.message ?? 'הפעולה נכשלה. נסו שוב.');
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: Colors.red.shade700,
        ),
      );
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> createStage(Event event, TeamMember user) async {
    Logger.action('tap:stageAdd');
    var savedHidden = false;
    await showStageFormModal(
      context,
      event: event,
      onSave: (stage) async {
        final result = await sendTaskEvent(
            (completion) => CreateStage(stage, completion: completion));
        savedHidden = result.isSuccess && stage.isHidden;
        return result;
      },
      currentUserId: user.id,
      now: actionTime,
    );
    if (!mounted || !savedHidden || showsHidden) return;
    _showMessage('השלב נשמר מוסתר. הוא מופיע רק במסך "עריכה"');
  }

  Future<void> editStage(Stage stage, Event event, TeamMember user) {
    Logger.action('tap:stageEdit');
    return showStageFormModal(
      context,
      existing: stage,
      event: event,
      onSave: (next) =>
          sendTaskEvent((completion) => UpdateStage(next, completion: completion)),
      currentUserId: user.id,
      now: actionTime,
    );
  }

  Future<void> importFromExcel(Event event, TeamMember user) async {
    Logger.action('tap:tasksImport');
    final PickedImportFile? file;
    try {
      file = await importFiles.pickXlsx();
    } catch (error) {
      Logger.warning('tasksImport:readFailed', {'error': '$error'});
      if (mounted) _showError(importFileReadError);
      return;
    }
    if (file == null || !mounted) return;
    final result = await showTaskImportDialog(
      context,
      file: file,
      event: event,
      files: importFiles,
      assignees: context.read<TaskRepository>().watchEventAssignees(event.id),
      onImport: (stages) => sendTaskEvent(
        (completion) => ImportStages(event.id, stages, completion: completion),
      ),
      currentUserId: user.id,
      now: actionTime,
    );
    if (result == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(
          'יובאו ${result.stages.length} שלבים ו-${result.taskCount} משימות',
        ),
      ));
  }

  /// "העתקה ממחזור קודם": fills [event], which has no stages yet, with every
  /// stage and task of an earlier דו יומי event the person picks.
  Future<void> copyFromCycle(Event event, TeamMember user) async {
    Logger.action('tap:tasksCopyCycle');
    final state = context.read<TaskBloc>().state;
    if (state is! TasksLoaded) return;
    final sources = cycleSources(
      events: state.events,
      stages: state.stages,
      tasks: state.tasks,
      targetEventId: event.id,
    );
    final result = await showTaskCycleCopyDialog(
      context,
      target: event,
      sources: sources,
      assignees: context.read<TaskRepository>().watchEventAssignees(event.id),
      currentUser: user,
      now: actionTime,
      onImport: (stages) => sendTaskEvent(
        (completion) => ImportStages(event.id, stages, completion: completion),
      ),
    );
    if (result == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(
          'הועתקו ${result.stages.length} שלבים ו-${result.taskCount} משימות',
        ),
      ));
  }

  /// An updated import file for an event that already has stages: shows the
  /// difference against [board] and, on confirm, saves it.
  Future<void> updateFromExcel(EventTaskBoard board, TeamMember user) async {
    Logger.action('tap:tasksSync');
    final PickedImportFile? file;
    try {
      file = await importFiles.pickXlsx();
    } catch (error) {
      Logger.warning('tasksSync:readFailed', {'error': '$error'});
      if (mounted) _showError(importFileReadError);
      return;
    }
    if (file == null || !mounted) return;
    final eventId = board.event.id;
    final diff = await showTaskSyncDialog(
      context,
      file: file,
      board: board,
      files: importFiles,
      assignees: context.read<TaskRepository>().watchEventAssignees(eventId),
      onSync: (plan) => sendTaskEvent(
        (completion) => SyncStages(eventId, plan, completion: completion),
      ),
      currentUserId: user.id,
      now: actionTime,
    );
    if (diff == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('האירוע עודכן לפי הקובץ')));
  }

  void downloadTemplate(Event event) {
    Logger.action('tap:tasksImportTemplate');
    importFiles.saveXlsx(
      buildTaskImportTemplate(event),
      taskImportTemplateFileName,
    );
  }

  /// The event's stages and tasks, in the import file's format.
  void downloadExport(EventTaskBoard board) {
    Logger.action('tap:tasksExport', {
      'stages': board.stages.length,
      'tasks': board.tasks.length,
    });
    importFiles.saveXlsx(
      buildTaskExport(board),
      taskExportFileName(board.event),
    );
  }

  /// [taskCount] is every task of the stage; [hiddenCount] of them do not
  /// show on this screen, and the warning says so.
  Future<void> deleteStage(Stage stage, int taskCount, {int hiddenCount = 0}) {
    Logger.action('tap:stageDelete', {'tasks': taskCount});
    final hidden = hiddenCount == 0
        ? ''
        : taskCount == 1
            ? ' (מוסתרת)'
            : ' (כולל מוסתרות: $hiddenCount)';
    final tasksLine = switch (taskCount) {
      0 => '',
      1 => ' תימחק גם המשימה שבו$hidden.',
      _ => ' יימחקו גם $taskCount המשימות שבו$hidden.',
    };
    return showConfirmDeleteDialog(
      context,
      title: 'מחיקת שלב',
      message: 'למחוק את השלב "${stage.title}"?$tasksLine לא ניתן לשחזר.',
      keyPrefix: 'stage-delete',
      onDelete: () =>
          sendTaskEvent((completion) => DeleteStage(stage.id, completion: completion)),
    );
  }

  /// Deletes every stage and task of [board]'s event, the hidden ones too,
  /// behind two warnings.
  Future<void> deleteAllStages(EventTaskBoard board) async {
    Logger.action('tap:stagesDeleteAll', {
      'stages': board.stages.length,
      'tasks': board.tasks.length,
    });
    final anyHidden = board.stages.any((stage) => stage.isHidden) ||
        board.tasks.any((task) => task.isHidden);
    final first = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('מחיקת כל השלבים והמשימות'),
          content: Text(
            'למחוק את כל ${board.stages.length} השלבים ואת כל '
            '${board.tasks.length} המשימות של "${board.event.name}"'
            '${anyHidden ? ', כולל המוסתרים' : ''}? '
            'לא ניתן לשחזר.',
          ),
          actions: [
            TextButton(
              key: const Key('stages-delete-all-first-cancel'),
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('ביטול'),
            ),
            FilledButton(
              key: const Key('stages-delete-all-first-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('המשך'),
            ),
          ],
        ),
      ),
    );
    if (first != true || !mounted) return;
    final eventId = board.event.id;
    await showConfirmDeleteDialog(
      context,
      title: 'אישור אחרון',
      message: 'האם את/ה בטוח בטוח מאוד מאוד שצריך למחוק את כל המידע על '
          'המחזור הזה?',
      keyPrefix: 'stages-delete-all',
      onDelete: () => sendTaskEvent(
        (completion) => DeleteAllStages(eventId, completion: completion),
      ),
    );
  }

  Future<void> createTask(Event event, Stage stage, TeamMember user) async {
    Logger.action('tap:taskAdd');
    var savedHidden = false;
    await showTaskFormModal(
      context,
      event: event,
      stage: stage,
      watchEventAssignees: context.read<TaskRepository>().watchEventAssignees,
      onSave: (task) async {
        final result = await sendTaskEvent(
            (completion) => CreateTask(task, completion: completion));
        savedHidden = result.isSuccess && task.isHidden;
        return result;
      },
      currentUserId: user.id,
      now: actionTime,
    );
    if (mounted && savedHidden) _saidTaskHidden();
  }

  /// After a form saved a task as hidden.
  void _saidTaskHidden() {
    if (showsHidden) return;
    _showMessage('המשימה נשמרה מוסתרת. היא מופיעה רק במסך "עריכה"');
  }

  Future<void> editTask(
    TaskItem existing,
    Event event,
    Stage stage,
    TeamMember user,
  ) async {
    Logger.action('tap:taskEdit');
    var savedHidden = false;
    await showTaskFormModal(
      context,
      existing: existing,
      event: event,
      stage: stage,
      watchEventAssignees: context.read<TaskRepository>().watchEventAssignees,
      onSave: (task) async {
        final result = await sendTaskEvent(
            (completion) => UpdateTask(task, completion: completion));
        savedHidden = result.isSuccess && task.isHidden;
        return result;
      },
      currentUserId: user.id,
      now: actionTime,
    );
    if (mounted && savedHidden) _saidTaskHidden();
  }

  Future<void> deleteTask(TaskItem task) {
    Logger.action('tap:taskDelete');
    return showConfirmDeleteDialog(
      context,
      title: 'מחיקת משימה',
      message: 'למחוק את "${task.title}"? לא ניתן לשחזר.',
      keyPrefix: 'task-delete',
      onDelete: () =>
          sendTaskEvent((completion) => DeleteTask(task.id, completion: completion)),
    );
  }

  Future<void> editUpdate(TaskItem task) {
    Logger.action('tap:taskUpdate');
    return showAssigneeUpdateDialog(
      context,
      initialText: task.assigneeUpdate,
      onSave: (text) => sendTaskEvent(
        (completion) => SaveAssigneeUpdate(
          taskId: task.id,
          text: text,
          completion: completion,
        ),
      ),
    );
  }

  void toggleSubtask(TaskItem task, Subtask subtask, bool isDone) {
    Logger.action('toggle:subtask', {'on': isDone});
    dispatchTaskEvent(
      (completion) => ToggleSubtask(
        taskId: task.id,
        subtaskId: subtask.id,
        isDone: isDone,
        completion: completion,
      ),
    );
  }

  void setComplete(TaskItem task, bool isComplete) {
    Logger.action('toggle:taskComplete', {'on': isComplete});
    dispatchTaskEvent(
      (completion) => SetTaskComplete(
        taskId: task.id,
        isComplete: isComplete,
        completion: completion,
      ),
    );
  }

  /// Hides [task], so only the editing screen shows it, or shows it again.
  Future<void> setHidden(TaskItem task, bool isHidden) async {
    Logger.action('toggle:taskHidden', {'on': isHidden});
    final result = await sendTaskEvent(
      (completion) => SetTaskHidden(
        taskId: task.id,
        isHidden: isHidden,
        completion: completion,
      ),
    );
    if (!mounted) return;
    if (!result.isSuccess) {
      _showError(result.message ?? 'הפעולה נכשלה. נסו שוב.');
      return;
    }
    _showMessage(!isHidden
        ? 'המשימה גלויה שוב לחברי הצוות'
        : showsHidden
            ? 'המשימה הוסתרה. היא מופיעה רק במסך הזה'
            : 'המשימה הוסתרה. אפשר להציג אותה שוב במסך "עריכה"');
  }

  /// Hides [stage] with all its tasks, or shows it again.
  Future<void> setStageHidden(Stage stage, bool isHidden) async {
    Logger.action('toggle:stageHidden', {'on': isHidden});
    final result = await sendTaskEvent(
      (completion) => SetStageHidden(
        stageId: stage.id,
        isHidden: isHidden,
        completion: completion,
      ),
    );
    if (!mounted) return;
    if (!result.isSuccess) {
      _showError(result.message ?? 'הפעולה נכשלה. נסו שוב.');
      return;
    }
    _showMessage(isHidden
        ? 'השלב הוסתר. הוא והמשימות שלו מופיעים רק במסך הזה'
        : 'השלב גלוי שוב לחברי הצוות');
  }

  Future<void> callPhone(String phone) async {
    Logger.action('tap:stageContactCall');
    final uri =
        Uri(scheme: 'tel', path: phone.replaceAll(RegExp(r'[-\s()]'), ''));
    final launched = await canLaunchUrl(uri) && await launchUrl(uri);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('טלפון: $phone')));
    }
  }
}
