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

/// The events open for marking at [now]: today is one of their days and they
/// are not on hold. Earliest start first, then by name.
List<Event> attendanceEvents(List<Event> events, DateTime now) => events
    .where((event) => !event.isDeactivated && isEventOnDay(event, now))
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

/// The past events (not on hold): the latest last day first, then the
/// latest start, then by name.
List<Event> pastAttendanceEvents(List<Event> events, DateTime now) => events
    .where((event) => !event.isDeactivated && isPastAttendanceEvent(event, now))
    .toList()
  ..sort((a, b) {
    final byEnd = _day(b.endDate).compareTo(_day(a.endDate));
    if (byEnd != 0) return byEnd;
    final byStart = b.startDate.compareTo(a.startDate);
    return byStart != 0 ? byStart : a.name.compareTo(b.name);
  });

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

/// One assigned member on the attendance screen: a member assigned twice
/// (שיבוץ מרובה) is one row, with every role they hold.
class AttendanceRow extends Equatable {
  final String memberId;
  final TeamMember? member;
  final List<String> roleKeys;

  /// The member's own hours in the event, when set on any of their
  /// assignments (one set per member per event, see `assignment_hours.ts`).
  final WallInterval? customWindow;

  final EventAttendance? attendance;

  /// Whom the row's call button calls (see [memberCallTargets]): the
  /// assignments' one-time contacts, else the member. Empty = no button.
  final List<CallTarget> callTargets;

  const AttendanceRow({
    required this.memberId,
    required this.member,
    required this.roleKeys,
    this.customWindow,
    this.attendance,
    this.callTargets = const [],
  });

  String get name => member?.name ?? '';
  bool get arrived => attendance?.arrived == true;

  @override
  List<Object?> get props =>
      [memberId, member, roleKeys, customWindow, attendance, callTargets];
}

/// One row per member assigned in [assignments] (one event's), joined with
/// that event's [attendance], by name. Attendance of a member no longer
/// assigned is left out.
List<AttendanceRow> attendanceRows(
  List<Assignment> assignments,
  List<EventAttendance> attendance,
) {
  final byMember = {for (final a in attendance) a.memberId: a};
  final order = <String>[];
  final roles = <String, List<String>>{};
  final members = <String, TeamMember?>{};
  final windows = <String, WallInterval?>{};
  final own = <String, List<Assignment>>{};
  for (final assignment in assignments) {
    final id = assignment.teamMemberId;
    own.putIfAbsent(id, () => []).add(assignment);
    if (!roles.containsKey(id)) {
      order.add(id);
      roles[id] = [];
    }
    if (!roles[id]!.contains(assignment.roleType)) roles[id]!.add(assignment.roleType);
    members[id] ??= assignment.teamMember;
    windows[id] ??= assignment.customWindow;
  }
  final rows = [
    for (final id in order)
      AttendanceRow(
        memberId: id,
        member: members[id],
        roleKeys: List.unmodifiable(roles[id]!),
        customWindow: windows[id],
        attendance: byMember[id],
        callTargets: List.unmodifiable(memberCallTargets(members[id], own[id]!)),
      ),
  ];
  rows.sort((a, b) => a.name.compareTo(b.name));
  return rows;
}

/// The counts of [rows].
AttendanceCount countRows(List<AttendanceRow> rows) => AttendanceCount(
      arrived: rows.where((row) => row.arrived).length,
      total: rows.length,
    );

/// "X מתוך Y" per event id, from every assignment and every attendance
/// document: Y = distinct members assigned, X = those of them marked arrived.
Map<String, AttendanceCount> attendanceByEvent(
  List<Assignment> assignments,
  List<EventAttendance> attendance,
) {
  final assigned = <String, Set<String>>{};
  for (final assignment in assignments) {
    assigned.putIfAbsent(assignment.eventId, () => {}).add(assignment.teamMemberId);
  }
  final arrived = <String, Set<String>>{};
  for (final mark in attendance) {
    if (mark.arrived) arrived.putIfAbsent(mark.eventId, () => {}).add(mark.memberId);
  }
  return {
    for (final entry in assigned.entries)
      entry.key: AttendanceCount(
        arrived: entry.value.intersection(arrived[entry.key] ?? const {}).length,
        total: entry.value.length,
      ),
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

/// The card's arrival state at [nowWall] (Israel wall clock, a `DateTime.utc`
/// holding its fields, see `event_stretch.dart`). The button is open from the
/// event's assembly up to its estimated team end, its [eventStretch], also for
/// a member with hours of their own (Omer's choice, button selfatt_hours:event).
/// A member cannot unmark, so a mark shows from then on.
SelfCheckInState selfCheckInState(Event event, EventAttendance? mark, DateTime nowWall) {
  if (mark?.arrived == true) return SelfCheckInState.arrived;
  if (event.isDeactivated) return SelfCheckInState.hidden;
  final stretch = eventStretch(event);
  final open = !nowWall.isBefore(stretch.start) && nowWall.isBefore(stretch.end);
  return open ? SelfCheckInState.open : SelfCheckInState.hidden;
}

/// The next wall-clock moment after [nowWall] at which the button appears
/// (the assembly) or goes (the team end); null once the window is over.
DateTime? nextSelfCheckInChange(Event event, DateTime nowWall) {
  final stretch = eventStretch(event);
  if (nowWall.isBefore(stretch.start)) return stretch.start;
  if (nowWall.isBefore(stretch.end)) return stretch.end;
  return null;
}

/// Whether the member marked [mark] himself (shown "(סימון עצמי)" to managers).
bool isSelfMark(EventAttendance mark) =>
    mark.markedById.isNotEmpty && mark.markedById == mark.memberId;
