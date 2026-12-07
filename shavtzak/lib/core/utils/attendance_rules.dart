// Pure rules of the event attendance screen ("נוכחות באירועים", 02/12/2026):
// which events are open for marking today, one row per assigned member, the
// "X מתוך Y" counts and the screen's filter.
import 'package:equatable/equatable.dart';

import '../../domain/entities/assignment.dart';
import '../../domain/entities/category.dart';
import '../../domain/entities/event.dart';
import '../../domain/entities/event_attendance.dart';
import '../../domain/entities/team_member.dart';
import 'event_stretch.dart';
import 'one_time_contact.dart';
import 'search_utils.dart';

DateTime _day(DateTime moment) => DateTime(moment.year, moment.month, moment.day);

/// Whether [now]'s calendar day is one of [event]'s days, from the start of
/// the day (not from the report time). An end before the start = one day.
bool isEventOnDay(Event event, DateTime now) {
  final today = _day(now);
  final first = _day(event.startDate);
  var last = _day(event.endDate);
  if (last.isBefore(first)) last = first;
  return !today.isBefore(first) && !today.isAfter(last);
}

/// Whether [event]'s first day has come (the managers screen's meter).
bool hasEventDayCome(Event event, DateTime now) =>
    !_day(now).isBefore(_day(event.startDate));

/// The events open for marking at [now]: today is one of their days, they
/// have not ended yet ([hasEventEnded], Omer msg 10146) and they are not on
/// hold. Earliest start first, then by name.
List<Event> attendanceEvents(List<Event> events, DateTime now) => events
    .where((event) =>
        !event.isDeactivated &&
        isEventOnDay(event, now) &&
        !hasEventEnded(event, now))
    .toList()
  ..sort((a, b) {
    final byStart = a.startDate.compareTo(b.startDate);
    if (byStart != 0) return byStart;
    final byTime = a.startTime.compareTo(b.startTime);
    return byTime != 0 ? byTime : a.name.compareTo(b.name);
  });

/// Whether [event]'s last day is before [now]'s day (the "אירועי עבר"
/// section, read only, msg 8616). An end before the start = one day.
bool isPastAttendanceEvent(Event event, DateTime now) {
  final first = _day(event.startDate);
  var last = _day(event.endDate);
  if (last.isBefore(first)) last = first;
  return last.isBefore(_day(now));
}

/// The past events (not on hold): those whose last day has passed and, since
/// msg 10146, today's that already ended ([hasEventEnded]); the latest last
/// day first, then the latest start, then by name.
List<Event> pastAttendanceEvents(List<Event> events, DateTime now) => events
    .where((event) =>
        !event.isDeactivated &&
        (isPastAttendanceEvent(event, now) || hasEventEnded(event, now)))
    .toList()
  ..sort((a, b) {
    final byEnd = _day(b.endDate).compareTo(_day(a.endDate));
    if (byEnd != 0) return byEnd;
    final byStart = b.startDate.compareTo(a.startDate);
    return byStart != 0 ? byStart : a.name.compareTo(b.name);
  });

/// The future events (not on hold): those whose first day is after [now]'s
/// day ("אירועים עתידיים", read only, Omer 06/12/2026). An event already on
/// one of its days is today's, not future. The nearest first: the earliest
/// start, then the earliest start time, then by name.
List<Event> futureAttendanceEvents(List<Event> events, DateTime now) => events
    .where((event) =>
        !event.isDeactivated && _day(event.startDate).isAfter(_day(now)))
    .toList()
  ..sort((a, b) {
    final byDay = _day(a.startDate).compareTo(_day(b.startDate));
    if (byDay != 0) return byDay;
    final byTime = a.startTime.compareTo(b.startTime);
    return byTime != 0 ? byTime : a.name.compareTo(b.name);
  });

/// When the open list must be judged again after [now]: the next end of one
/// of [today]'s events ([nextEventEnd]) or, with [future] events, the next
/// midnight, when the nearest of them becomes today's. Wall-clock fields
/// (see [asWallFields]); null = nothing will move.
DateTime? nextAttendanceListChange(
    Iterable<Event> today, Iterable<Event> future, DateTime now) {
  final end = nextEventEnd(today, now);
  if (future.isEmpty) return end;
  final wall = asWallFields(now);
  final midnight = DateTime.utc(wall.year, wall.month, wall.day + 1);
  return end == null || midnight.isBefore(end) ? midnight : end;
}

/// "X מתוך Y": [arrived] of the [total] distinct assigned members.
class AttendanceCount extends Equatable {
  final int arrived;
  final int total;

  const AttendanceCount({required this.arrived, required this.total});

  static const zero = AttendanceCount(arrived: 0, total: 0);

  /// 0..1; an event with nobody assigned reads 0.
  double get fraction => total == 0 ? 0 : arrived / total;

  @override
  List<Object?> get props => [arrived, total];
}

/// One row of the attendance screen: an assigned member, once per event with
/// every role they hold. A "שיבוץ מרובה" member (`allowMultipleAssignments`,
/// one name standing for several people) holding several assignments gets a
/// row per assignment instead (Omer, 06/12/2026), each ticked on its own
/// ([assignmentId]).
class AttendanceRow extends Equatable {
  final String memberId;
  final TeamMember? member;
  final List<String> roleKeys;

  /// The assignment this row stands for: set only on a "שיבוץ מרובה"
  /// member's per-assignment row.
  final String? assignmentId;

  /// The member's own hours in the event, when set on any of their
  /// assignments (one set per member per event, see `assignment_hours.ts`);
  /// a per-assignment row's own.
  final WallInterval? customWindow;

  final EventAttendance? attendance;

  /// Whom the row's call button calls (see [memberCallTargets]): the
  /// assignments' one-time contacts, else the member. Empty = no button.
  final List<CallTarget> callTargets;

  /// The row's one-time contact name(s), shown under it next to the call
  /// button (its number is not written: the button calls it); several are
  /// joined by " | ".
  final String? contactName;

  /// The assignment's notes (הערות לשיבוץ), shown in the row as on "מי איתי"
  /// (Omer, 06/12/2026); a member's several assignments are joined by " | ".
  final String? notes;

  const AttendanceRow({
    required this.memberId,
    required this.member,
    required this.roleKeys,
    this.assignmentId,
    this.customWindow,
    this.attendance,
    this.callTargets = const [],
    this.contactName,
    this.notes,
  });

  /// Unique on the screen: the member, plus the assignment on a
  /// per-assignment row.
  String get key => attendanceRowKey(memberId, assignmentId);

  String get name => member?.name ?? '';
  bool get arrived => attendance?.arrived == true;

  @override
  List<Object?> get props => [
        memberId,
        member,
        roleKeys,
        assignmentId,
        customWindow,
        attendance,
        callTargets,
        contactName,
        notes,
      ];
}

/// A row's key, and the key an attendance document answers to.
String attendanceRowKey(String memberId, String? assignmentId) =>
    assignmentId == null ? memberId : '${memberId}_$assignmentId';

/// Whether [member], holding [count] assignments in one event, is shown (and
/// ticked) per assignment.
bool splitsAttendanceRows(TeamMember? member, int count) =>
    count > 1 && member?.allowMultipleAssignments == true;

/// One row per member assigned in [assignments] (one event's), or per
/// assignment for a "שיבוץ מרובה" member ([splitsAttendanceRows]), joined with
/// that event's [attendance], by name (then role, then slot). Attendance of a
/// member no longer assigned is left out.
List<AttendanceRow> attendanceRows(
  List<Assignment> assignments,
  List<EventAttendance> attendance,
) {
  final marks = {
    for (final a in attendance) attendanceRowKey(a.memberId, a.assignmentId): a,
  };
  final order = <String>[];
  final own = <String, List<Assignment>>{};
  for (final assignment in assignments) {
    final id = assignment.teamMemberId;
    if (!own.containsKey(id)) order.add(id);
    own.putIfAbsent(id, () => []).add(assignment);
  }
  final rows = <AttendanceRow>[];
  for (final id in order) {
    final list = own[id]!;
    final member =
        list.map((a) => a.teamMember).firstWhere((m) => m != null, orElse: () => null);
    if (splitsAttendanceRows(member, list.length)) {
      final sorted = [...list]..sort((a, b) {
          final byRole = a.roleType.compareTo(b.roleType);
          return byRole != 0 ? byRole : a.slotIndex.compareTo(b.slotIndex);
        });
      for (final assignment in sorted) {
        final target = assignmentCallTarget(assignment);
        rows.add(AttendanceRow(
          memberId: id,
          member: member,
          roleKeys: List.unmodifiable([assignment.roleType]),
          assignmentId: assignment.id,
          customWindow: assignment.customWindow,
          attendance: marks[attendanceRowKey(id, assignment.id)],
          callTargets: target == null ? const [] : List.unmodifiable([target]),
          contactName: oneTimeContactName(assignment),
          notes: assignment.notes.trim().isEmpty ? null : assignment.notes.trim(),
        ));
      }
      continue;
    }
    final roles = <String>[];
    for (final a in list) {
      if (!roles.contains(a.roleType)) roles.add(a.roleType);
    }
    final contacts = <String>[];
    for (final a in list) {
      final text = oneTimeContactName(a);
      if (text != null && !contacts.contains(text)) contacts.add(text);
    }
    final notes = <String>[];
    for (final a in list) {
      final note = a.notes.trim();
      if (note.isNotEmpty && !notes.contains(note)) notes.add(note);
    }
    rows.add(AttendanceRow(
      memberId: id,
      member: member,
      roleKeys: List.unmodifiable(roles),
      customWindow: list
          .map((a) => a.customWindow)
          .firstWhere((w) => w != null, orElse: () => null),
      attendance: marks[id],
      callTargets: List.unmodifiable(memberCallTargets(member, list)),
      contactName: contacts.isEmpty ? null : contacts.join(' | '),
      notes: notes.isEmpty ? null : notes.join(' | '),
    ));
  }
  // Stable: a member's per-assignment rows keep their role order.
  final indexed = rows.indexed.toList()
    ..sort((a, b) {
      final byName = a.$2.name.compareTo(b.$2.name);
      return byName != 0 ? byName : a.$1.compareTo(b.$1);
    });
  return [for (final entry in indexed) entry.$2];
}

/// The counts of [rows].
AttendanceCount countRows(List<AttendanceRow> rows) => AttendanceCount(
      arrived: rows.where((row) => row.arrived).length,
      total: rows.length,
    );

/// "X מתוך Y" per event id, from every assignment and every attendance
/// document: Y = the event's attendance rows (a member, or a "שיבוץ מרובה"
/// member's assignment, see [attendanceRows]), X = those of them marked
/// arrived.
Map<String, AttendanceCount> attendanceByEvent(
  List<Assignment> assignments,
  List<EventAttendance> attendance,
) {
  final byEvent = <String, List<Assignment>>{};
  for (final assignment in assignments) {
    byEvent.putIfAbsent(assignment.eventId, () => []).add(assignment);
  }
  final arrived = <String, Set<String>>{};
  for (final mark in attendance) {
    if (mark.arrived) {
      arrived
          .putIfAbsent(mark.eventId, () => {})
          .add(attendanceRowKey(mark.memberId, mark.assignmentId));
    }
  }
  return {
    for (final entry in byEvent.entries)
      entry.key: () {
        final keys = <String>{};
        final byMember = <String, List<Assignment>>{};
        for (final a in entry.value) {
          byMember.putIfAbsent(a.teamMemberId, () => []).add(a);
        }
        for (final member in byMember.entries) {
          final list = member.value;
          final teamMember = list
              .map((a) => a.teamMember)
              .firstWhere((m) => m != null, orElse: () => null);
          if (splitsAttendanceRows(teamMember, list.length)) {
            for (final a in list) {
              keys.add(attendanceRowKey(member.key, a.id));
            }
          } else {
            keys.add(member.key);
          }
        }
        return AttendanceCount(
          arrived: keys.intersection(arrived[entry.key] ?? const {}).length,
          total: keys.length,
        );
      }(),
  };
}

/// The rows the screen shows: matching [query] by name, and only those not
/// yet arrived when [onlyMissing].
List<AttendanceRow> filterAttendanceRows(
  List<AttendanceRow> rows, {
  String query = '',
  bool onlyMissing = false,
}) =>
    rows
        .where((row) => !onlyMissing || !row.arrived)
        .where((row) => nameMatchesSearch(row.name, query))
        .toList();

/// Today's events under one category on the list (null = "אירועים ללא
/// קטגוריה": no category, or one that is archived or gone).
class AttendanceEventGroup extends Equatable {
  final Category? category;
  final List<Event> events;

  const AttendanceEventGroup({required this.category, required this.events});

  String get title => category?.name ?? 'אירועים ללא קטגוריה';

  @override
  List<Object?> get props => [category, events];
}

/// [events] (already in list order) under their [categories], in the
/// categories' order; events without a known active category last.
List<AttendanceEventGroup> groupAttendanceEvents(
  List<Event> events,
  List<Category> categories,
) {
  final sorted = List<Category>.from(categories)
    ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  final known = {for (final c in sorted) c.id};
  final groups = <AttendanceEventGroup>[
    for (final category in sorted)
      AttendanceEventGroup(
        category: category,
        events: events.where((e) => e.categoryId == category.id).toList(),
      ),
  ]..removeWhere((group) => group.events.isEmpty);
  final rest = events.where((e) => !known.contains(e.categoryId)).toList();
  if (rest.isNotEmpty) groups.add(AttendanceEventGroup(category: null, events: rest));
  return groups;
}

/// Whether [query] matches [event]'s name, its [categoryName] or its
/// [location] (as shown, without coordinates). Empty matches everything.
bool attendanceEventMatches(
  Event event, {
  required String query,
  String? categoryName,
  required String location,
}) =>
    nameMatchesSearch(event.name, query) ||
    (categoryName != null && nameMatchesSearch(categoryName, query)) ||
    (location.isNotEmpty && nameMatchesSearch(location, query));

// ---- Self check-in ("סימון הגעה" in השיבוצים שלי, 03/12/2026, Omer msg 8581) ----

/// What a member's own event card shows about their arrival.
enum SelfCheckInState {
  /// Nothing: outside the window and not marked.
  hidden,

  /// The "סימון הגעה" button.
  open,

  /// The green "הגעת ב-HH:mm" line (marked by himself or by a manager).
  arrived,
}

/// How long before the event's assembly the "סימון הגעה" button and the 👮🏻
/// square appear (Omer, 06/12/2026: two hours). Twin of
/// `SELF_CHECK_IN_LEAD_MINUTES` in `functions/src/attendance.ts`.
const selfCheckInLead = Duration(hours: 2);

/// The card's arrival state at [nowWall] (Israel wall clock, a `DateTime.utc`
/// holding its fields, see `event_stretch.dart`). The button is open from
/// [selfCheckInLead] before the event's assembly up to its estimated team
/// end, its [eventStretch], also for a member with hours of their own (Omer's
/// choice, button selfatt_hours:event). A member cannot unmark, so a mark
/// shows from then on.
SelfCheckInState selfCheckInState(Event event, EventAttendance? mark, DateTime nowWall) {
  if (mark?.arrived == true) return SelfCheckInState.arrived;
  if (event.isDeactivated) return SelfCheckInState.hidden;
  final stretch = eventStretch(event);
  final opensAt = stretch.start.subtract(selfCheckInLead);
  final open = !nowWall.isBefore(opensAt) && nowWall.isBefore(stretch.end);
  return open ? SelfCheckInState.open : SelfCheckInState.hidden;
}

/// The next wall-clock moment after [nowWall] at which the button appears
/// ([selfCheckInLead] before the assembly) or goes (the team end); null once
/// the window is over.
DateTime? nextSelfCheckInChange(Event event, DateTime nowWall) {
  final stretch = eventStretch(event);
  final opensAt = stretch.start.subtract(selfCheckInLead);
  if (nowWall.isBefore(opensAt)) return opensAt;
  if (nowWall.isBefore(stretch.end)) return stretch.end;
  return null;
}

// ---- "האירועים שלי": an event leaves "אירועים קרובים" when it ends ----
// (Omer msg 10143, 06/12/2026: an event that ended still showed until midnight.)

/// Whether [event] is over at [nowWall] (Israel wall clock, a `DateTime.utc`
/// holding its fields): its estimated team end, the end of [eventStretch],
/// has come. The same moment the "סימון הגעה" button and the 👮🏻 square
/// close. An event with no team end and no show end ends at midnight after
/// its last day, as before; one whose end rolls past midnight stays until
/// then. The member's own hours do not count: the event is over for him with
/// the team.
bool hasEventEnded(Event event, DateTime nowWall) =>
    !asWallFields(nowWall).isBefore(eventStretch(event).end);

/// [moment]'s own fields as a `DateTime.utc`, the form [eventStretch] uses.
/// A local `DateTime.now()` (the attendance list's clock) is compared by its
/// fields, as [isEventOnDay] does; a UTC value is taken as is.
DateTime asWallFields(DateTime moment) => moment.isUtc
    ? moment
    : DateTime.utc(moment.year, moment.month, moment.day, moment.hour,
        moment.minute, moment.second, moment.millisecond);

/// The next wall-clock moment after [nowWall] at which one of [events] ends
/// ([hasEventEnded]); null when every one of them has already ended.
DateTime? nextEventEnd(Iterable<Event> events, DateTime nowWall) {
  nowWall = asWallFields(nowWall);
  DateTime? next;
  for (final event in events) {
    final end = eventStretch(event).end;
    if (!end.isAfter(nowWall)) continue;
    if (next == null || end.isBefore(next)) next = end;
  }
  return next;
}

/// Whether the member marked [mark] himself (shown "(סימון עצמי)" to managers).
bool isSelfMark(EventAttendance mark) =>
    mark.markedById.isNotEmpty && mark.markedById == mark.memberId;

// ---- "העתקה לדוח 1" (06/12/2026, Omer msg 9908) ----

/// The separator line of the report, as Omer wrote it.
const report1Separator = '———————';

/// A row's line in the report: the name, and for a "שיבוץ מרובה" member's
/// per-assignment row also its role ([roleName]), so the lines tell apart.
String report1RowLine(AttendanceRow row, String Function(String key) roleName) {
  if (row.assignmentId == null || row.roleKeys.isEmpty) return row.name;
  return '${row.name} (${row.roleKeys.map(roleName).join(', ')})';
}

/// The WhatsApp text "העתקה לדוח 1" copies: the event's [eventName] and
/// [location] (as shown, may be empty), [now]'s date and time, then the
/// [present] lines ("אין" when empty) and the [absent] lines; nobody absent
/// = no absent section at all (Omer msg 9917). The location is written as
/// is, without a "ב" before it (msg 9917). `*` = bold in WhatsApp.
String report1Text({
  required String eventName,
  required String location,
  required DateTime now,
  required List<String> present,
  required List<String> absent,
}) {
  String two(int v) => v.toString().padLeft(2, '0');
  final date = '${now.day}.${now.month}.${now.year}';
  final time = '${two(now.hour)}:${two(now.minute)}';
  final where = location.trim().isEmpty ? '' : '${location.trim()}, ';
  String list(List<String> lines) => lines.isEmpty ? 'אין' : lines.join('\n');
  return [
    '*דוח 1 - אירוע ${eventName.trim()}*',
    '$where$date, נכון לשעה $time:',
    '',
    report1Separator,
    '',
    '*נוכחים באירוע:*',
    list(present),
    '',
    report1Separator,
    if (absent.isNotEmpty) ...[
      '',
      '*לא נוכחים באירוע:*',
      list(absent),
      '',
      report1Separator,
    ],
  ].join('\n');
}

/// The row keys ([attendanceRowKey]) of [attendance] marked arrived: what the
/// assignments picture of a past event ticks (admin events screen, "עברו",
/// Omer 07/12/2026).
Set<String> arrivedRowKeys(List<EventAttendance> attendance) => {
      for (final a in attendance)
        if (a.arrived) attendanceRowKey(a.memberId, a.assignmentId),
    };

/// Whether the assignments picture's row of [memberId] (holding
/// [assignmentId]) is ticked by [arrived] ([arrivedRowKeys]): the member's
/// whole-event mark, or a "שיבוץ מרובה" member's mark of that assignment.
bool isRowArrived(Set<String> arrived, String? memberId, String? assignmentId) {
  if (memberId == null) return false;
  if (arrived.contains(memberId)) return true;
  return assignmentId != null &&
      arrived.contains(attendanceRowKey(memberId, assignmentId));
}
