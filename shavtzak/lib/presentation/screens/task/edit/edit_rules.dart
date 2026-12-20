import '../../../../core/utils/task_progress.dart';
import '../../../../core/utils/team_task_rules.dart';
import '../../../../core/utils/task_utils.dart';
import '../../../../core/utils/validators.dart';
import '../../../../domain/entities/stage.dart';
import '../../../../domain/entities/subtask.dart';
import '../../../../domain/entities/task_item.dart';
import '../../../../domain/entities/team_member.dart';

/// The editing screen's rules, as pure functions.

/// Why a stage's start and end cannot be saved, or null when they can. The
/// same messages as the stage form.
String? validateStageTimes(String start, String end) {
  if (start.isNotEmpty && !isValidDueTime(start)) {
    return 'שעת ההתחלה אינה תקינה. יש להזין שעה כמו 08:00, או להשאיר ריק.';
  }
  if (end.isNotEmpty && !isValidDueTime(end)) {
    return 'שעת הסיום אינה תקינה. יש להזין שעה כמו 10:45, או להשאיר ריק.';
  }
  if (end.isNotEmpty && start.isEmpty) return 'שעת סיום דורשת שעת התחלה.';
  if (end.isNotEmpty && end.compareTo(start) <= 0) {
    return 'שעת הסיום חייבת להיות אחרי שעת ההתחלה.';
  }
  return null;
}

/// Why an assembly time cannot be saved, or null.
String? validateAssemblyTime(String time) {
  if (time.isEmpty || isValidDueTime(time)) return null;
  return 'שעת ההתייצבות אינה תקינה. יש להזין שעה כמו 08:30, או להשאיר ריק.';
}

/// Why a list of contacts cannot be saved, or null.
String? validateContacts(List<StageContact> contacts) {
  for (final contact in contacts) {
    if (contact.name.trim().isEmpty) return 'לכל איש קשר נדרש שם.';
    final phoneError = Validators.validatePhoneNumber(contact.phone);
    if (phoneError != null) return 'הטלפון של ${contact.name}: $phoneError';
  }
  return null;
}

String? validateRequiredText(String text, String what) =>
    text.trim().isEmpty ? 'חובה להזין $what' : null;

String? validateAssignees(List<String> ids) =>
    ids.isEmpty ? 'חובה לבחור לפחות אחראי אחד' : null;

/// Who the "אחראי" filter offers: the event's assignees now, and anyone named
/// on one of its tasks, so a task still held by someone taken off the event
/// can be found. By name.
List<TeamMember> assigneeFilterMembers(
  EventTaskBoard board,
  List<TeamMember> eventAssignees,
) {
  final byId = {for (final member in eventAssignees) member.id: member};
  for (final task in board.tasks) {
    for (final member in task.assignees) {
      byId.putIfAbsent(member.id, () => member);
    }
  }
  return byId.values.toList()..sort((a, b) => a.name.compareTo(b.name));
}

/// Everything the editing screen's search looks in for [stage], normalized
/// like the team tasks search (case, Hebrew points, quotes): its title, its
/// time, the hotel location, the hotel requirements, the notes and every
/// contact (name, role, phone, the phone also as bare digits).
String stageSearchText(Stage stage) => normalizeTeamTaskSearch([
      stage.title,
      stage.startTime ?? '',
      stage.endTime ?? '',
      stage.hotelLocation,
      stage.requirements,
      stage.notes,
      for (final contact in stage.contacts) ...[
        contact.name,
        contact.role,
        contact.phone,
        _digits(contact.phone),
      ],
    ].join(' | '));

/// Everything the editing screen's search looks in for [task]: its title,
/// description, assembly time, subtasks, assignees' names and the
/// assignees' update (its text and writer).
String taskSearchText(TaskItem task) => normalizeTeamTaskSearch([
      task.title,
      task.description,
      task.assemblyTime ?? '',
      for (final subtask in task.subtasks) subtask.title,
      for (final member in task.assignees) member.name,
      task.assigneeUpdate ?? '',
      task.assigneeUpdateByName ?? '',
    ].join(' | '));

String _digits(String text) => text.replaceAll(RegExp(r'[^0-9]'), '');

/// Whether [text] (already a search text) holds [query]. A query of digits
/// and dashes / spaces also matches the bare digits, so "050-123" finds a
/// phone saved as 050123...
bool _searchHits(String text, String query) {
  final needle = normalizeTeamTaskSearch(query);
  if (needle.isEmpty) return true;
  if (text.contains(needle)) return true;
  final digits = _digits(needle);
  return RegExp(r'^[0-9\s\-+()]+$').hasMatch(needle) &&
      digits.isNotEmpty &&
      text.contains(digits);
}

/// Whether [stage]'s own text holds [query] (false for an empty query).
bool stageMatchesSearch(Stage stage, String query) =>
    normalizeTeamTaskSearch(query).isNotEmpty &&
    _searchHits(stageSearchText(stage), query);

/// The tasks of [stage] the filters keep. A stage whose own text matches the
/// query keeps all its tasks that pass the assignee filter; otherwise only
/// the tasks whose text matches.
List<TaskItem> visibleStageTasks(
  EventTaskBoard board,
  Stage stage, {
  required String query,
  required String? assigneeId,
  required DateTime now,
}) {
  final byAssignee = filterTasks(
    board.tasksOf(stage.id),
    now: now,
    onlyAssigneeId: assigneeId,
  );
  if (normalizeTeamTaskSearch(query).isEmpty ||
      stageMatchesSearch(stage, query)) {
    return byAssignee;
  }
  return byAssignee
      .where((task) => _searchHits(taskSearchText(task), query))
      .toList();
}

/// Whether [stage]'s card shows while filtering, given the tasks it kept.
/// A stage found by its own text shows even with no tasks, unless an
/// assignee is picked (then only stages with that person's tasks show).
bool showStageCard(
  Stage stage,
  List<TaskItem> visible, {
  required String query,
  required String? assigneeId,
}) {
  if (visible.isNotEmpty) return true;
  final filtering = query.trim().isNotEmpty || assigneeId != null;
  if (!filtering) return true;
  return assigneeId == null && stageMatchesSearch(stage, query);
}

/// The members' first names, for the assignees cell.
String firstName(String name) {
  final trimmed = name.trim();
  final space = trimmed.indexOf(' ');
  return space < 0 ? trimmed : trimmed.substring(0, space);
}

/// Up to two initials, for the assignee circle.
String initials(String name) {
  final parts =
      name.trim().split(RegExp(r'\s+')).where((part) => part.isNotEmpty);
  return parts.take(2).map((part) => part.substring(0, 1)).join();
}

/// How fast the list scrolls while a dragged task is held at [pointerY],
/// in px per second: negative (up) within [edge] of the list's [top],
/// positive (down) within [edge] of its [bottom], zero elsewhere. Faster
/// nearer the edge, up to [maxSpeed] at it or beyond.
double edgeScrollSpeed({
  required double pointerY,
  required double top,
  required double bottom,
  required double edge,
  required double maxSpeed,
}) {
  final fromTop = pointerY - top;
  if (fromTop < edge) {
    return -maxSpeed * ((edge - fromTop) / edge).clamp(0.0, 1.0);
  }
  final fromBottom = bottom - pointerY;
  if (fromBottom < edge) {
    return maxSpeed * ((edge - fromBottom) / edge).clamp(0.0, 1.0);
  }
  return 0;
}

// ---- order among tasks due at the same moment ----

/// Whether [moved] may be dropped beside [target] to change its place:
/// another task of the same stage, due at the same moment.
bool canReorderOnto(TaskItem moved, TaskItem target) =>
    moved.id != target.id &&
    moved.stageId == target.stageId &&
    moved.dueAt == target.dueAt;

/// [stageTasks] (in screen order) with [moved] put just before [target], or
/// just after it when [after], every task numbered by its new place.
///
/// Numbering the whole stage keeps it consistent: the tasks are sorted by
/// time first, so a number only decides among tasks due at the same moment.
List<TaskItem> reorderedStageTasks(
  List<TaskItem> stageTasks,
  TaskItem moved,
  TaskItem target, {
  required bool after,
}) {
  final rest = [
    for (final task in stageTasks)
      if (task.id != moved.id) task,
  ];
  final at = rest.indexWhere((task) => task.id == target.id);
  if (at < 0) return stageTasks;
  rest.insert(after ? at + 1 : at, moved);
  return [
    for (var i = 0; i < rest.length; i++) rest[i].copyWith(order: i),
  ];
}

/// Whether [reordered] puts any task in another place than [before] had it.
bool orderChanged(List<TaskItem> before, List<TaskItem> reordered) {
  if (before.length != reordered.length) return true;
  for (var i = 0; i < before.length; i++) {
    if (before[i].id != reordered[i].id) return true;
  }
  return false;
}

// ---- copying one value from a task to another ----

/// The values of a task that can be dragged onto another task.
enum TaskField {
  time('שעת התייצבות', 'שעת ההתייצבות'),
  description('תיאור', 'התיאור'),
  assignees('אחראים', 'האחראים'),
  subtasks('תתי-משימות', 'תתי-המשימות');

  const TaskField(this.label, this.definite);

  /// The value's Hebrew name: "תיאור".
  final String label;

  /// The same with "the": "התיאור".
  final String definite;
}

/// Whether [task] has nothing in [field].
bool isTaskFieldEmpty(TaskItem task, TaskField field) {
  switch (field) {
    case TaskField.time:
      return (task.assemblyTime ?? '').isEmpty;
    case TaskField.description:
      return task.description.trim().isEmpty;
    case TaskField.assignees:
      return task.assigneeIds.isEmpty;
    case TaskField.subtasks:
      return task.subtasks.isEmpty;
  }
}

/// Whether [a] and [b] already hold the same [field]: assignees in any
/// order, subtasks by their titles.
bool sameTaskField(TaskItem a, TaskItem b, TaskField field) {
  switch (field) {
    case TaskField.time:
      return (a.assemblyTime ?? '') == (b.assemblyTime ?? '');
    case TaskField.description:
      return a.description == b.description;
    case TaskField.assignees:
      return a.assigneeIds.toSet().length == b.assigneeIds.toSet().length &&
          a.assigneeIds.toSet().containsAll(b.assigneeIds);
    case TaskField.subtasks:
      if (a.subtasks.length != b.subtasks.length) return false;
      for (var i = 0; i < a.subtasks.length; i++) {
        if (a.subtasks[i].title != b.subtasks[i].title) return false;
      }
      return true;
  }
}

/// Whether [from] may hand its [field] to [to]: any other task of the event
/// (the screen shows one event), in its stage or another, with something to
/// hand over.
bool canCopyField(TaskItem from, TaskItem to, TaskField field) =>
    from.id != to.id && !isTaskFieldEmpty(from, field);

/// [to] with [from]'s [field] in place of its own. Copied subtasks are new
/// ones ([newId] for each) and not ticked, so ticking one never ticks the
/// other.
TaskItem copyTaskField(
  TaskItem from,
  TaskItem to,
  TaskField field, {
  required String Function() newId,
}) {
  switch (field) {
    case TaskField.time:
      return to.copyWith(assemblyTime: from.assemblyTime);
    case TaskField.description:
      return to.copyWith(description: from.description);
    case TaskField.assignees:
      return to.copyWith(
        assigneeIds: [...from.assigneeIds],
        assignees: [...from.assignees],
      );
    case TaskField.subtasks:
      return to.copyWith(subtasks: [
        for (final subtask in from.subtasks)
          Subtask(id: newId(), title: subtask.title),
      ]);
  }
}

/// "12 שלבים · 80 משימות": what the team sees, as every count in the app;
/// then what is hidden, a hidden stage's tasks included.
String editSummary(EventTaskBoard board) {
  final hiddenStageIds = {
    for (final stage in board.stages)
      if (stage.isHidden) stage.id,
  };
  final hiddenTasks = board.tasks
      .where((task) =>
          task.isHidden || hiddenStageIds.contains(task.stageId))
      .length;
  final hidden = [
    if (hiddenStageIds.isNotEmpty)
      hebrewCount(hiddenStageIds.length, one: 'שלב אחד', many: 'שלבים'),
    if (hiddenTasks > 0)
      hebrewCount(hiddenTasks, one: 'משימה אחת', many: 'משימות'),
  ];
  return [
    '${board.stages.length - hiddenStageIds.length} שלבים',
    '${board.tasks.length - hiddenTasks} משימות',
    if (hidden.isNotEmpty) 'מוסתרים: ${hidden.join(', ')}',
  ].join(' · ');
}
