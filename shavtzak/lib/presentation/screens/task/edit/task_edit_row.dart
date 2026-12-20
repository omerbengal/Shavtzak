import 'package:flutter/material.dart';

import '../../../../domain/entities/subtask.dart';
import '../../../../domain/entities/task_item.dart';
import '../../../../domain/entities/team_member.dart';
import '../task_style.dart';
import '../widgets/hidden_task_badge.dart';
import 'edit_context.dart';
import 'edit_rules.dart';
import 'editable_value.dart';
import 'task_drag.dart';
import 'value_editors.dart';

/// The editable values of one task, shared by the wide row and the phone
/// card so both edit the same way.
class _TaskValues {
  const _TaskValues(this.task, this.ctx);

  final TaskItem task;
  final EditContext ctx;

  /// [field] can be dragged onto the same value of another task of the
  /// event, in any stage, and takes one dropped from another. With [drag] false it only
  /// takes one: on a phone the time sits in the line whose long press picks
  /// up the whole task.
  Widget Function(Widget child) _draggable(TaskField field,
          {bool drag = true}) =>
      (child) => TaskFieldDropTarget(
            task: task,
            field: field,
            ctx: ctx,
            child: drag
                ? TaskFieldDragSource(
                    task: task,
                    field: field,
                    ctx: ctx,
                    child: child,
                  )
                : child,
          );

  /// [expand] false sizes it to the time itself, as on the phone card.
  Widget time({bool expand = true}) {
    final time = task.assemblyTime ?? '';
    return EditableValue<String>(
      key: Key('edit-task-time-${task.id}'),
      value: time,
      wide: ctx.wide,
      expand: expand,
      inDialog: true,
      wrapIdle: _draggable(TaskField.time, drag: ctx.wide),
      sheetTitle: 'שעת התייצבות',
      display: time.isEmpty
          ? editPlaceholder('—')
          : Text(
              time,
              maxLines: 1,
              softWrap: false,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
      validate: validateAssemblyTime,
      editor: (context, draft, onChanged, _) => TimeValueEditor(
        initial: draft,
        onChanged: onChanged,
        label: 'שעת התייצבות',
      ),
      onCommit: (value) => ctx.onTaskCommit(value.isEmpty
          ? task.copyWith(clearAssemblyTime: true)
          : task.copyWith(assemblyTime: value)),
    );
  }

  Widget title() => EditableValue<String>(
        key: Key('edit-task-title-${task.id}'),
        value: task.title,
        wide: ctx.wide,
        sheetTitle: 'שם המשימה',
        display: task.isHidden
            ? Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(task.title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w500,
                          color: TaskStyle.faintText)),
                  HiddenBadge.task(key: Key('edit-task-hidden-${task.id}')),
                ],
              )
            : Text(task.title,
                style: const TextStyle(fontWeight: FontWeight.w500)),
        validate: (value) => validateRequiredText(value, 'שם למשימה'),
        editor: (context, draft, onChanged, onSubmit) => TextValueEditor(
          initial: draft,
          onChanged: onChanged,
          onSubmit: onSubmit,
        ),
        onCommit: (value) =>
            ctx.onTaskCommit(task.copyWith(title: value.trim())),
      );

  Widget description() => EditableValue<String>(
        key: Key('edit-task-description-${task.id}'),
        value: task.description,
        wide: ctx.wide,
        wrapIdle: _draggable(TaskField.description),
        sheetTitle: 'תיאור',
        display: task.description.isEmpty
            ? editPlaceholder('הוספת תיאור')
            : Text(task.description,
                style: const TextStyle(color: TaskStyle.editMuted)),
        editor: (context, draft, onChanged, onSubmit) => TextValueEditor(
          initial: draft,
          onChanged: onChanged,
          onSubmit: onSubmit,
          multiline: true,
        ),
        onCommit: (value) =>
            ctx.onTaskCommit(task.copyWith(description: value.trim())),
      );

  Widget assignees() => EditableValue<List<String>>(
        key: Key('edit-task-assignees-${task.id}'),
        value: task.assigneeIds,
        wide: ctx.wide,
        wrapIdle: _draggable(TaskField.assignees),
        sheetTitle: 'אחראים',
        display: task.assignees.isEmpty
            ? editPlaceholder('בחירת אחראים')
            : AssigneeFaces(members: task.assignees),
        validate: validateAssignees,
        editor: (context, draft, onChanged, _) => AssigneesEditor(
          initial: draft,
          offered: ctx.eventAssignees,
          current: task.assignees,
          onChanged: onChanged,
        ),
        onCommit: (ids) => ctx.onTaskCommit(task.copyWith(assigneeIds: ids)),
      );

  Widget subtasks({ValueChanged<bool>? onEditingChanged}) =>
      EditableValue<List<Subtask>>(
        key: Key('edit-task-subtasks-${task.id}'),
        value: task.subtasks,
        wide: ctx.wide,
        onEditingChanged: onEditingChanged,
        wrapIdle: _draggable(TaskField.subtasks),
        sheetTitle: 'תתי-משימות',
        display: task.subtasks.isEmpty
            ? editPlaceholder('הוספת תתי-משימות')
            : BulletList(items: [for (final s in task.subtasks) s.title]),
        editor: (context, draft, onChanged, _) => SubtasksEditor(
          initial: draft,
          onChanged: onChanged,
        ),
        onCommit: (list) => ctx.onTaskCommit(task.copyWith(subtasks: list)),
      );

  Widget menu(BuildContext context) => PopupMenuButton<String>(
        key: Key('edit-task-menu-${task.id}'),
        tooltip: 'פעולות',
        icon: const Icon(Icons.more_horiz, color: TaskStyle.editMuted),
        onSelected: (choice) async {
          if (choice == 'delete') {
            ctx.onDeleteTask(task);
            return;
          }
          if (choice == 'hide') {
            ctx.onToggleHidden(task);
            return;
          }
          if (choice == 'duplicate') {
            final to = await pickDuplicateStage(
              context,
              stages: ctx.stages,
              task: task,
            );
            if (to != null) ctx.onDuplicateTask(task, to);
            return;
          }
          final to = await pickStage(
            context,
            stages: ctx.stages,
            currentStageId: task.stageId,
          );
          if (to != null) ctx.onMoveTask(task, to);
        },
        itemBuilder: (context) => [
          const PopupMenuItem(
            value: 'move',
            key: Key('edit-task-move'),
            child: ListTile(
              leading: Icon(Icons.swap_horiz),
              title: Text('העברה לשלב אחר…'),
              dense: true,
            ),
          ),
          const PopupMenuItem(
            value: 'duplicate',
            key: Key('edit-task-duplicate'),
            child: ListTile(
              leading: Icon(Icons.content_copy),
              title: Text('שכפול'),
              dense: true,
            ),
          ),
          PopupMenuItem(
            value: 'hide',
            key: const Key('edit-task-hide'),
            child: ListTile(
              // The icon is the state (msg 6357); the text is the action.
              leading: Icon(
                  task.isHidden ? Icons.visibility_off : Icons.visibility),
              title: Text(task.isHidden ? 'הצגה לצוות' : 'הסתרה מהצוות'),
              dense: true,
            ),
          ),
          const PopupMenuItem(
            value: 'delete',
            key: Key('edit-task-delete'),
            child: ListTile(
              leading: Icon(Icons.delete_outline, color: Colors.red),
              title: Text('מחיקה', style: TextStyle(color: Colors.red)),
              dense: true,
            ),
          ),
        ],
      );
}

/// The column headings above a wide stage's rows.
class TaskEditHeader extends StatelessWidget {
  const TaskEditHeader({super.key});

  @override
  Widget build(BuildContext context) {
    Widget label(String text) => Text(
          text,
          style: const TextStyle(
            fontSize: 11.5,
            color: TaskStyle.editLabel,
            fontWeight: FontWeight.w500,
          ),
        );
    const inset = TaskStyle.editTaskCardMargin + TaskStyle.editTaskCardPadding;
    return Padding(
      padding: const EdgeInsets.fromLTRB(inset, 10, inset, 6),
      child: Row(
        children: [
          const SizedBox(width: TaskStyle.editHandleWidth),
          SizedBox(width: TaskStyle.editTimeWidth, child: label('התייצבות')),
          Expanded(flex: 3, child: label('משימה')),
          const SizedBox(width: 12),
          Expanded(flex: 4, child: label('תיאור')),
          const SizedBox(width: 12),
          // One group, as in the rows (see _AssigneesAndSubtasks).
          Expanded(
            flex: 6,
            child: Row(
              children: [
                Expanded(child: label('אחראים')),
                const SizedBox(width: 12),
                Expanded(child: label('תת-משימות')),
              ],
            ),
          ),
          const SizedBox(width: TaskStyle.editMenuWidth),
        ],
      ),
    );
  }
}

/// One task as a table row, on a wide window; its ⋮⋮ drags it, or its ⋯
/// menu moves it, to another stage. Each row is a white card of its own, with a gap to the next, so
/// where a task starts and ends is plain.
class TaskEditRow extends StatelessWidget {
  const TaskEditRow({super.key, required this.task, required this.ctx});

  final TaskItem task;
  final EditContext ctx;

  @override
  Widget build(BuildContext context) {
    final values = _TaskValues(task, ctx);
    return TaskReorderTarget(
      task: task,
      ctx: ctx,
      child: _row(context, values),
    );
  }

  Widget _row(BuildContext context, _TaskValues values) {
    return _TaskCardBox(
      task: task,
      ctx: ctx,
      child: Padding(
        key: Key('edit-task-row-${task.id}'),
        padding: const EdgeInsets.symmetric(
            horizontal: TaskStyle.editTaskCardPadding, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: TaskStyle.editHandleWidth,
              child: Draggable<TaskItem>(
                key: Key('edit-task-drag-${task.id}'),
                data: task,
                dragAnchorStrategy: pointerDragAnchorStrategy,
                feedback: _DragFeedback(title: task.title),
                onDragUpdate: (details) =>
                    ctx.onDragMoved(details.globalPosition),
                onDragEnd: (_) => ctx.onDragDone(),
                child: const MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Icon(Icons.drag_indicator,
                        size: 18, color: TaskStyle.editFaint),
                  ),
                ),
              ),
            ),
            SizedBox(width: TaskStyle.editTimeWidth, child: values.time()),
            Expanded(flex: 3, child: values.title()),
            const SizedBox(width: 12),
            Expanded(flex: 4, child: values.description()),
            const SizedBox(width: 12),
            Expanded(flex: 6, child: _AssigneesAndSubtasks(values: values)),
            SizedBox(
                width: TaskStyle.editMenuWidth, child: values.menu(context)),
          ],
        ),
      ),
    );
  }
}

/// The assignees and subtasks columns of a wide row. While the subtasks are
/// edited, their editor spreads over the assignees column too (Omer,
/// 18/11/2026: the list was as narrow as its column); shown, each keeps its
/// own column.
///
/// Two layers of the same two columns: the bottom one holds the assignees,
/// the top one the subtasks. Only the top layer's first slots come and go,
/// so the subtasks value keeps its state (its open editor and draft) when it
/// widens. An empty slot takes no clicks, so the assignees under it still do.
class _AssigneesAndSubtasks extends StatefulWidget {
  const _AssigneesAndSubtasks({required this.values});

  final _TaskValues values;

  @override
  State<_AssigneesAndSubtasks> createState() => _AssigneesAndSubtasksState();
}

class _AssigneesAndSubtasksState extends State<_AssigneesAndSubtasks> {
  bool _editingSubtasks = false;

  void _onEditingChanged(bool editing) {
    if (!mounted || editing == _editingSubtasks) return;
    setState(() => _editingSubtasks = editing);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: widget.values.assignees()),
            const SizedBox(width: 12),
            const Expanded(child: SizedBox()),
          ],
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!_editingSubtasks) ...[
              const Expanded(key: ValueKey('cover'), child: SizedBox()),
              const SizedBox(key: ValueKey('gap'), width: 12),
            ],
            Expanded(
              key: const ValueKey('subtasks'),
              child: widget.values.subtasks(onEditingChanged: _onEditingChanged),
            ),
          ],
        ),
      ],
    );
  }
}

/// One task as a small card, on a phone: every detail stacked.
class TaskEditCard extends StatelessWidget {
  const TaskEditCard({super.key, required this.task, required this.ctx});

  final TaskItem task;
  final EditContext ctx;

  /// A long press on the top line (time and name) picks the whole task up,
  /// to drop it on another stage or beside a task due at the same moment; a
  /// long press on any other value picks up just that value. A tap still
  /// edits the value under it, and a swipe still scrolls.
  @override
  Widget build(BuildContext context) {
    return TaskReorderTarget(task: task, ctx: ctx, child: _card(context));
  }

  Widget _card(BuildContext context) {
    final values = _TaskValues(task, ctx);
    final top = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        values.time(expand: false),
        Expanded(child: values.title()),
        values.menu(context),
      ],
    );
    return _TaskCardBox(
      task: task,
      ctx: ctx,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
        child: Column(
          key: Key('edit-task-card-${task.id}'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LongPressDraggable<TaskItem>(
              key: Key('edit-task-longdrag-${task.id}'),
              data: task,
              dragAnchorStrategy: pointerDragAnchorStrategy,
              feedback: _DragFeedback(title: task.title),
              childWhenDragging: Opacity(opacity: 0.4, child: top),
              onDragUpdate: (details) =>
                  ctx.onDragMoved(details.globalPosition),
              onDragEnd: (_) => ctx.onDragDone(),
              child: top,
            ),
            values.description(),
            values.assignees(),
            values.subtasks(),
          ],
        ),
      ),
    );
  }
}

/// The white card one task sits in, on both layouts; it turns yellow while
/// the task is highlighted after a change.
class _TaskCardBox extends StatelessWidget {
  const _TaskCardBox({
    required this.task,
    required this.ctx,
    required this.child,
  });

  final TaskItem task;
  final EditContext ctx;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final highlighted = ctx.highlightId == task.id;
    return AnimatedContainer(
      key: ctx.keyFor(task.id),
      duration: const Duration(milliseconds: 300),
      margin: const EdgeInsets.fromLTRB(
        TaskStyle.editTaskCardMargin,
        TaskStyle.editTaskCardGap / 2,
        TaskStyle.editTaskCardMargin,
        TaskStyle.editTaskCardGap / 2,
      ),
      decoration: BoxDecoration(
        color: highlighted
            ? TaskStyle.editHighlight
            : (task.isHidden ? TaskStyle.hiddenRow : TaskStyle.editTaskCard),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: TaskStyle.editTaskCardBorder),
        boxShadow: TaskStyle.editTaskCardShadow,
      ),
      child: child,
    );
  }
}

class _DragFeedback extends StatelessWidget {
  const _DragFeedback({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(title),
        ),
      ),
    );
  }
}

/// The assignees as coloured initial circles, with their first names.
class AssigneeFaces extends StatelessWidget {
  const AssigneeFaces({super.key, required this.members});

  final List<TeamMember> members;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final member in members)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: TaskStyle.editAvatarSize,
                height: TaskStyle.editAvatarSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: TaskStyle.editAvatarColor(member.id),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  initials(member.name),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                firstName(member.name),
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(width: 6),
            ],
          ),
      ],
    );
  }
}

/// Lines with a bullet each.
class BulletList extends StatelessWidget {
  const BulletList({super.key, required this.items});

  final List<String> items;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in items)
          Text('• $item',
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF4B5563))),
      ],
    );
  }
}
