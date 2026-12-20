import 'package:flutter/material.dart';

import '../../../../core/utils/task_schedule.dart';
import '../../../../domain/entities/event.dart';
import '../../../../domain/entities/stage.dart';
import '../../../../domain/entities/task_item.dart';
import '../../../../domain/entities/team_member.dart';
import '../task_style.dart';
import '../widgets/hidden_task_badge.dart';
import 'edit_rules.dart';

/// What every card and row of the editing screen needs from the screen: the
/// layout, the event's facts, and where each change goes.
class EditContext {
  const EditContext({
    required this.wide,
    required this.event,
    required this.days,
    required this.stages,
    required this.eventAssignees,
    required this.onTaskCommit,
    required this.onStageCommit,
    required this.onMoveTask,
    required this.onReorder,
    required this.onCopyField,
    required this.onDeleteTask,
    required this.onToggleHidden,
    required this.onDeleteStage,
    required this.onToggleStageHidden,
    required this.onDuplicateStage,
    required this.onDuplicateTask,
    required this.onAddTask,
    required this.highlightId,
    required this.keyFor,
    required this.onDragMoved,
    required this.onDragDone,
  });

  final bool wide;
  final Event event;

  /// The event's days, the only ones a stage may sit on.
  final List<DateTime> days;

  /// The event's stages in screen order, for "העברה לשלב אחר".
  final List<Stage> stages;

  /// The members assigned to the event, who a task may be given to.
  final List<TeamMember> eventAssignees;

  final ValueChanged<TaskItem> onTaskCommit;
  final ValueChanged<Stage> onStageCommit;
  final void Function(TaskItem task, Stage to) onMoveTask;

  /// [moved] was dropped on [target], a task of its stage due at the same
  /// moment: it goes just before it, or just after when [after].
  final void Function(TaskItem moved, TaskItem target, bool after) onReorder;

  /// [from]'s [field] was dragged onto [to]'s.
  final void Function(TaskItem from, TaskItem to, TaskField field) onCopyField;
  final ValueChanged<TaskItem> onDeleteTask;

  /// Hides the task from team members, or shows it to them again.
  final ValueChanged<TaskItem> onToggleHidden;
  final void Function(Stage stage, int taskCount) onDeleteStage;

  /// Hides the stage with all its tasks, or shows it again.
  final ValueChanged<Stage> onToggleStageHidden;

  /// Opens the window that copies the stage with all its tasks.
  final ValueChanged<Stage> onDuplicateStage;

  /// Copies the task into the chosen stage, its own one included.
  final void Function(TaskItem task, Stage to) onDuplicateTask;
  final ValueChanged<Stage> onAddTask;

  /// The task or stage just edited, tinted for a moment.
  final String? highlightId;

  /// A stable key per task or stage, to scroll the one just edited into view.
  final GlobalKey Function(String id) keyFor;

  /// A task is being dragged, its pointer at this global position: near the
  /// list's top or bottom the screen scrolls.
  final ValueChanged<Offset> onDragMoved;

  /// The drag ended, dropped or not: scrolling stops.
  final VoidCallback onDragDone;
}

/// "יום ג׳ 20/10".
String editDayLabel(DateTime day) =>
    'יום ${hebrewWeekday(day)} ${day.day}/${day.month}';

/// A faint stand-in for an empty value, itself clickable.
Widget editPlaceholder(String text) => Text(
      text,
      style: const TextStyle(color: TaskStyle.editFaint),
    );

/// Asks which stage of the event a task moves to: the stages grouped by
/// day, each a row with its time and title. The task's own stage stays in
/// the list, marked and not choosable, so the order reads like the screen.
Future<Stage?> pickStage(
  BuildContext context, {
  required List<Stage> stages,
  required String currentStageId,
}) =>
    showDialog<Stage>(
      context: context,
      builder: (context) => _StagePicker(
        title: 'העברה לשלב אחר',
        question: 'לאיזה שלב להעביר את המשימה?',
        stages: stages,
        currentStageId: currentStageId,
      ),
    );

/// The same list for "שכפול": the task's own stage starts chosen, and a
/// button confirms, so a copy beside the source takes one press.
Future<Stage?> pickDuplicateStage(
  BuildContext context, {
  required List<Stage> stages,
  required TaskItem task,
}) =>
    showDialog<Stage>(
      context: context,
      builder: (context) => _StagePicker(
        title: 'שכפול המשימה "${task.title}"',
        question: 'לאיזה שלב לשכפל?',
        stages: stages,
        currentStageId: task.stageId,
        confirmLabel: 'שכפול',
      ),
    );

class _StagePicker extends StatefulWidget {
  const _StagePicker({
    required this.title,
    required this.question,
    required this.stages,
    required this.currentStageId,
    this.confirmLabel,
  });

  final String title;
  final String question;
  final List<Stage> stages;
  final String currentStageId;

  /// Null: a tap on a stage is the answer, and the current one cannot be
  /// tapped. Otherwise a tap marks a stage and this button gives it.
  final String? confirmLabel;

  @override
  State<_StagePicker> createState() => _StagePickerState();
}

class _StagePickerState extends State<_StagePicker> {
  late String _chosenId = widget.currentStageId;
  final GlobalKey _currentKey = GlobalKey();

  bool get _confirms => widget.confirmLabel != null;

  @override
  void initState() {
    super.initState();
    if (!_confirms) return;
    // The stage chosen in advance may be far down the list.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _currentKey.currentContext;
      if (row != null && row.mounted) {
        Scrollable.ensureVisible(row, alignment: 0.5);
      }
    });
  }

  void _tap(Stage stage) {
    if (_confirms) {
      setState(() => _chosenId = stage.id);
    } else {
      Navigator.of(context).pop(stage);
    }
  }

  void _confirm() => Navigator.of(context).pop(
        widget.stages.firstWhere((stage) => stage.id == _chosenId),
      );

  @override
  Widget build(BuildContext context) {
    final byDay = <DateTime, List<Stage>>{};
    for (final stage in widget.stages) {
      final day = DateTime(stage.date.year, stage.date.month, stage.date.day);
      byDay.putIfAbsent(day, () => []).add(stage);
    }
    final hasOthers =
        widget.stages.any((stage) => stage.id != widget.currentStageId);
    final confirmLabel = widget.confirmLabel;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Dialog(
        key: const Key('edit-move-dialog'),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(TaskStyle.editCardRadius)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440, maxHeight: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                child: Text(widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w600)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(widget.question,
                    style: const TextStyle(color: TaskStyle.editMuted)),
              ),
              const Divider(height: 1, color: TaskStyle.editTaskLine),
              Flexible(
                child: !_confirms && !hasOthers
                    ? const Padding(
                        padding: EdgeInsets.all(20),
                        child: Text('אין שלבים אחרים באירוע'),
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final entry in byDay.entries) ...[
                              _MoveDayHeading(day: entry.key),
                              for (final stage in entry.value) _option(stage),
                            ],
                          ],
                        ),
                      ),
              ),
              const Divider(height: 1, color: TaskStyle.editTaskLine),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      key: const Key('edit-move-cancel'),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('ביטול'),
                    ),
                    if (confirmLabel != null) ...[
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const Key('edit-duplicate-task-confirm'),
                        onPressed: _confirm,
                        child: Text(confirmLabel),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _option(Stage stage) {
    final current = stage.id == widget.currentStageId;
    final option = _MoveStageOption(
      stage: stage,
      current: current,
      chosen: _confirms ? stage.id == _chosenId : null,
      onTap: !_confirms && current ? null : () => _tap(stage),
    );
    return current ? KeyedSubtree(key: _currentKey, child: option) : option;
  }
}

/// A day's heading in the move list.
class _MoveDayHeading extends StatelessWidget {
  const _MoveDayHeading({required this.day});

  final DateTime day;

  @override
  Widget build(BuildContext context) => Container(
        color: TaskStyle.editRowStripe,
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Text(
          editDayLabel(day),
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: TaskStyle.editCardEdge,
          ),
        ),
      );
}

/// One stage in the move list: its time in a fixed column, then its title.
class _MoveStageOption extends StatelessWidget {
  const _MoveStageOption({
    required this.stage,
    required this.current,
    required this.onTap,
    this.chosen,
  });

  final Stage stage;

  /// The task's own stage.
  final bool current;

  /// Whether it is the marked one, in a list that has a confirm button; null
  /// in one where a tap is the answer.
  final bool? chosen;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final time = stageTimeLabel(stage);
    final faded = onTap == null ? TaskStyle.editFaint : null;
    final chosen = this.chosen;
    return InkWell(
      key: Key('edit-move-to-${stage.id}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
        decoration: BoxDecoration(
          color: chosen == true ? TaskStyle.editDropTarget : null,
          border:
              const Border(bottom: BorderSide(color: TaskStyle.editRowLine)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (chosen != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 10),
                child: Icon(
                  chosen
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  key: Key('edit-duplicate-mark-${stage.id}-$chosen'),
                  size: 20,
                  color: chosen
                      ? Theme.of(context).colorScheme.primary
                      : TaskStyle.editMuted,
                ),
              ),
            SizedBox(
              width: 96,
              child: Text(
                time.isEmpty ? '—' : time,
                style: TextStyle(
                  color: faded ?? TaskStyle.editMuted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Expanded(
              child: Text(
                stage.title,
                style: TextStyle(fontWeight: FontWeight.w500, color: faded),
              ),
            ),
            if (stage.isHidden)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: HiddenBadge.stage(
                    key: Key('edit-move-hidden-${stage.id}')),
              ),
            if (current)
              const Padding(
                padding: EdgeInsetsDirectional.only(start: 8),
                child: Text('השלב הנוכחי',
                    style: TextStyle(fontSize: 12, color: TaskStyle.editMuted)),
              ),
          ],
        ),
      ),
    );
  }
}
