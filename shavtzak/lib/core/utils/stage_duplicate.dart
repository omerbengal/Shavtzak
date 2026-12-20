import 'package:uuid/uuid.dart';

import '../../domain/entities/imported_stage.dart';
import '../../domain/entities/stage.dart';
import '../../domain/entities/subtask.dart';
import '../../domain/entities/task_item.dart';
import 'task_utils.dart';

/// "שכפול" on the דו יומי editing screen: a copy of one stage with all its
/// tasks, or of one task, inside the same event. Pure functions; a stage is
/// saved in one go through the backend's `stage.duplicate`, a task through
/// `task.insert`.

/// How far the assembly times move, in minutes: the new start minus the old
/// one. The end times never count. Null when either side has no start, and
/// then nothing moves.
int? startShift(String? oldStart, String? newStart) {
  final from = minutesOfDay(oldStart);
  final to = minutesOfDay(newStart);
  return from == null || to == null ? null : to - from;
}

/// [time] (`HH:mm`) moved by [minutes], or null when that leaves the day.
String? shiftTime(String time, int minutes) {
  final from = minutesOfDay(time);
  if (from == null) return null;
  final to = from + minutes;
  if (to < 0 || to >= 24 * 60) return null;
  return '${(to ~/ 60).toString().padLeft(2, '0')}:'
      '${(to % 60).toString().padLeft(2, '0')}';
}

/// A copied task the person should look at: clock times written in its
/// description, which were not changed, or an assembly time left empty
/// because it moved out of the day.
class CopiedTaskCheck {
  const CopiedTaskCheck({
    required this.title,
    this.timeTexts = const [],
    this.emptiedTime,
  });

  final String title;

  /// The text round each time, as [timeTexts] cuts it.
  final List<String> timeTexts;

  /// The source's assembly time, when the copy has none because of the move.
  final String? emptiedTime;
}

/// A copied stage, ready to save, and what to check in it afterwards.
class StageCopy {
  const StageCopy({required this.copy, required this.toCheck});

  final ImportedStage copy;
  final List<CopiedTaskCheck> toCheck;
}

/// Why [tasks] cannot be copied, or null when they can: every task needs an
/// assignee who still exists ([TaskItem.assignees] holds only those), and
/// nobody is picked in their place.
String? duplicateBlocker(List<TaskItem> tasks) {
  final orphans = [
    for (final task in tasks)
      if (task.assignees.isEmpty) '"${task.title}"',
  ];
  if (orphans.isEmpty) return null;
  return 'אין אחראי קיים ל${orphans.length == 1 ? 'משימה' : 'משימות'} '
      '${orphans.join(', ')}. יש לבחור אחראי ואז לשכפל.';
}

/// [source] with all its [tasks] (in screen order) as a new stage of the
/// same event, on [day] at the given hours.
StageCopy copyStage(
  Stage source, {
  required List<TaskItem> tasks,
  required DateTime day,
  required String? startTime,
  required String? endTime,
  required String currentUserId,
  required DateTime now,
  String Function()? newId,
}) {
  final makeId = newId ?? const Uuid().v4;
  final stage = Stage(
    id: makeId(),
    eventId: source.eventId,
    title: source.title,
    date: day,
    startTime: startTime,
    endTime: endTime,
    requirements: source.requirements,
    hotelLocation: source.hotelLocation,
    notes: source.notes,
    contacts: [
      for (final contact in source.contacts) contact.copyWith(id: makeId()),
    ],
    isHidden: source.isHidden,
    // Placeholders: the backend stamps the real times.
    createdAt: now,
    createdById: currentUserId,
    updatedAt: now,
  );
  final shift = startShift(source.startTime, startTime) ?? 0;
  final copies = <TaskItem>[];
  final toCheck = <CopiedTaskCheck>[];
  for (final task in tasks) {
    final time = task.assemblyTime;
    final moves = shift != 0 && task.hasAssemblyTime;
    final moved = moves ? shiftTime(time!, shift) : time;
    copies.add(_copy(
      task,
      stage: stage,
      assemblyTime: moved,
      // The backend numbers them the same way, by their place in the list.
      order: copies.length,
      currentUserId: currentUserId,
      now: now,
      makeId: makeId,
    ));
    final texts = timeTexts(task.description);
    final emptied = moves && moved == null ? time : null;
    if (texts.isNotEmpty || emptied != null) {
      toCheck.add(CopiedTaskCheck(
        title: task.title,
        timeTexts: texts,
        emptiedTime: emptied,
      ));
    }
  }
  return StageCopy(
    copy: ImportedStage(stage: stage, tasks: List.unmodifiable(copies)),
    toCheck: List.unmodifiable(toCheck),
  );
}

/// [source] as a new task under [to], its assembly time as it is.
TaskItem copyTask(
  TaskItem source, {
  required Stage to,
  required String currentUserId,
  required DateTime now,
  String Function()? newId,
}) =>
    _copy(
      source,
      stage: to,
      assemblyTime: source.assemblyTime,
      order: null,
      currentUserId: currentUserId,
      now: now,
      makeId: newId ?? const Uuid().v4,
    );

/// Built field by field rather than with `copyWith`, so ticks, the
/// assignees' update and the stamps are never carried over.
TaskItem _copy(
  TaskItem source, {
  required Stage stage,
  required String? assemblyTime,
  required int? order,
  required String currentUserId,
  required DateTime now,
  required String Function() makeId,
}) =>
    TaskItem(
      id: makeId(),
      eventId: source.eventId,
      stageId: stage.id,
      title: source.title,
      description: source.description,
      subtasks: [
        for (final subtask in source.subtasks)
          Subtask(id: makeId(), title: subtask.title),
      ],
      assemblyTime: assemblyTime,
      order: order,
      // Someone deleted since is left out: the backend refuses them.
      assigneeIds: [for (final member in source.assignees) member.id],
      isHidden: source.isHidden,
      createdAt: now,
      createdById: currentUserId,
      updatedAt: now,
      event: source.event,
      stage: stage,
      assignees: source.assignees,
    );

/// "8:30", "08:30"; or after the word "שעה", "8" and "9.30" too. No
/// lookbehind: Safari before 16.4 refuses the whole expression.
final RegExp _clockTime = RegExp(
  r'(?:^|[^\d:./])(?:[01]?\d|2[0-3]):[0-5]\d(?![\d:])'
  r'|שע(?:ה|ות)\s+(?:[01]?\d|2[0-3])(?:\.[0-5]\d)?(?![\d:./])',
);

/// How much of a long line is shown on each side of its time.
const int _around = 35;

/// The places in [description] where a clock time is written: the whole line
/// when it is short, else the words round its first time.
List<String> timeTexts(String description) {
  final found = <String>[];
  for (final raw in description.split('\n')) {
    final line = raw.trim();
    final match = _clockTime.firstMatch(line);
    if (match == null) continue;
    if (line.length <= 2 * _around) {
      found.add(line);
      continue;
    }
    var from = match.start - _around;
    var to = match.end + _around;
    // Cut at a space, so no word is shown in half.
    if (from > 0) {
      final space = line.indexOf(' ', from);
      from = space < 0 || space >= match.start ? match.start : space + 1;
    } else {
      from = 0;
    }
    if (to < line.length) {
      final space = line.lastIndexOf(' ', to);
      to = space <= match.end ? match.end : space;
    } else {
      to = line.length;
    }
    found.add('${from > 0 ? '…' : ''}${line.substring(from, to)}'
        '${to < line.length ? '…' : ''}');
  }
  return found;
}
