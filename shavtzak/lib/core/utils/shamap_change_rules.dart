// The rules of the "שינויים לשמ"פ" screen (02/12/2026; spec
// docs/superpowers/specs/2026-12-02-shmp-changes-design.md): how a change
// reads and how the rows group by event. Pure functions.
import '../../domain/entities/shamap_change.dart';

/// `yyyy-MM-dd` as `dd/MM/yyyy` (the old sheet line's format); anything else
/// as it is.
String formatShamapDay(String day) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(day);
  if (match == null) return day;
  return '${match[3]}/${match[2]}/${match[1]}';
}

/// One day, or `from - to`.
String formatShamapDays(ShamapDays days) => days.from == days.to
    ? formatShamapDay(days.from)
    : '${formatShamapDay(days.from)} - ${formatShamapDay(days.to)}';

String _place(String location) => location.isEmpty ? 'ללא מיקום' : location;

/// The bottom line, in one line: what the home unit has to be told.
String shamapChangeTitle(ShamapChange change) {
  switch (change.kind) {
    case ShamapChangeKind.assigned:
      return 'שובץ/ה לאירוע';
    case ShamapChangeKind.unassigned:
      return 'הוסר/ה מהאירוע';
    case ShamapChangeKind.eventDeleted:
      return 'האירוע נמחק';
    case ShamapChangeKind.changed:
      final before = change.prevDays;
      final after = change.days;
      final parts = [
        if (before != null && after != null && before != after)
          'הימים: ${formatShamapDays(before)} ← ${formatShamapDays(after)}',
        if (change.prevLocation != change.location)
          'המיקום: ${_place(change.prevLocation)} ← ${_place(change.location)}',
      ];
      return parts.isEmpty ? 'עודכן/ה' : parts.join(' · ');
  }
}

/// The details under the title: the days and the place to enter now, or, for
/// a removal, what was entered before.
String shamapChangeDetails(ShamapChange change) {
  switch (change.kind) {
    case ShamapChangeKind.unassigned:
    case ShamapChangeKind.eventDeleted:
      final before = change.prevDays;
      return before == null ? '' : 'היה/תה רשום/ה ל: ${formatShamapDays(before)}';
    case ShamapChangeKind.assigned:
    case ShamapChangeKind.changed:
      final days = change.days;
      return [
        if (days != null) 'ימים: ${formatShamapDays(days)}',
        'מיקום: ${_place(change.location)}',
      ].join(' · ');
  }
}

String _two(int value) => value.toString().padLeft(2, '0');

/// `dd/MM HH:mm`.
String formatShamapMoment(DateTime moment) =>
    '${_two(moment.day)}/${_two(moment.month)} ${_two(moment.hour)}:${_two(moment.minute)}';

/// Who made the last change and when.
String shamapChangeMeta(ShamapChange change) {
  final at = change.at;
  return [
    if (at != null) formatShamapMoment(at),
    if (change.byName.isNotEmpty) change.byName,
  ].join(' · ');
}

/// Who handled it and when, for the handled rows.
String shamapHandledLine(ShamapChange change) {
  final at = change.handledAt;
  return [
    'טופל',
    if (change.handledByName.isNotEmpty) 'ע"י ${change.handledByName}',
    if (at != null) formatShamapMoment(at),
  ].join(' ');
}

/// The rows of one event, newest first.
class ShamapEventGroup {
  final String eventId;
  final String eventName;
  final String? categoryId;
  final List<ShamapChange> changes;

  const ShamapEventGroup({
    required this.eventId,
    required this.eventName,
    required this.categoryId,
    required this.changes,
  });
}

int _newestFirst(ShamapChange a, ShamapChange b) {
  final at = a.at;
  final bt = b.at;
  // A row whose server time has not arrived yet is the newest.
  if (at == null && bt == null) return b.id.compareTo(a.id);
  if (at == null) return -1;
  if (bt == null) return 1;
  final byTime = bt.compareTo(at);
  return byTime != 0 ? byTime : a.memberName.compareTo(b.memberName);
}

/// Whether [change] counts as handled, with [pending] (ticks and unticks
/// made on this screen that the stream has not brought back yet) laid over it.
bool shamapHandled(ShamapChange change, Map<String, bool> pending) =>
    pending[change.id] ?? change.handled;

/// The rows to show grouped by event: open rows only, or also the handled
/// ones ([showHandled]), with [pending] laid over the stream. Groups: the
/// event with the newest row first; an event's name is the one on its newest
/// row.
List<ShamapEventGroup> groupShamapChanges(
  List<ShamapChange> changes, {
  required bool showHandled,
  Map<String, bool> pending = const {},
}) {
  final visible = <ShamapChange>[
    for (final change in changes)
      if (showHandled || !shamapHandled(change, pending))
        shamapHandled(change, pending) == change.handled
            ? change
            : change.copyWith(handled: shamapHandled(change, pending)),
  ]..sort(_newestFirst);
  final byEvent = <String, List<ShamapChange>>{};
  for (final change in visible) {
    byEvent.putIfAbsent(change.eventId, () => []).add(change);
  }
  return [
    for (final entry in byEvent.entries)
      ShamapEventGroup(
        eventId: entry.key,
        eventName: entry.value.first.eventName,
        categoryId: entry.value.first.categoryId,
        changes: entry.value,
      ),
  ];
}

/// How many rows still wait for someone.
int openShamapCount(List<ShamapChange> changes,
        {Map<String, bool> pending = const {}}) =>
    changes.where((change) => !shamapHandled(change, pending)).length;
