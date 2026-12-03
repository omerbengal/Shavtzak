// The rules of the "שינויים לשמ"פ" screen (02/12/2026; spec
// docs/superpowers/specs/2026-12-02-shmp-changes-design.md): how a change
// reads and how the rows group by event. Pure functions.
import '../../domain/entities/category.dart';
import '../../domain/entities/event.dart';
import '../../domain/entities/shamap_change.dart';

/// Whether the event's category has its שמ"פ switch on (Omer, msg 8697):
/// then the category tracks the event and the event's own switch is shown on
/// and locked. Twin of `categoryTracksShamap` in functions/src/shamap_category.ts.
bool categoryTracksShamap(List<Category> categories, String? categoryId) {
  if (categoryId == null || categoryId.isEmpty) return false;
  for (final category in categories) {
    if (category.id == categoryId) return category.trackShamapChanges;
  }
  return false;
}

String _place(String location) => location.isEmpty ? 'ללא מיקום' : location;

/// One change in a row (Omer, msgs 8497 / 8502): what changed, the value
/// before and after, and who made it and when.
class ShamapChangeLine {
  final String label;
  final String before;
  final String after;
  final ShamapMark mark;

  /// The after value is bad news, shown red (the event was deleted, Omer,
  /// msg 8667); otherwise the usual green.
  final bool alarm;

  const ShamapChangeLine(this.label, this.before, this.after, this.mark,
      {this.alarm = false});
}

/// `yyyy-MM-dd` as `d.M`, the event header's day format.
String _shortDay(String day) {
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(day);
  if (match == null) return day;
  return '${int.parse(match[3]!)}.${int.parse(match[2]!)}';
}

/// [text] as a left-to-right island inside Hebrew text (U+2066 … U+2069),
/// so a range reads "1.12–2.12", earlier day on the left (Omer, msg 8515);
/// without it the RTL layout shows "2.12–1.12".
String shamapLtr(String text) => '\u2066$text\u2069';

/// One day, or `from–to` kept left to right, as the event header writes them.
String shortShamapDays(ShamapDays days) => days.from == days.to
    ? _shortDay(days.from)
    : shamapLtr('${_shortDay(days.from)}–${_shortDay(days.to)}');

String _assignedFor(ShamapDays? days) =>
    days == null ? 'משובץ/ת' : 'משובץ/ת ${shortShamapDays(days)}';

/// The row's changes, one per line. The event's place is in the header, so a
/// place line shows only when it changed for a member who stayed assigned.
List<ShamapChangeLine> shamapChangeLines(ShamapChange change) {
  final fallback = ShamapMark(at: change.at, byName: change.byName);
  ShamapMark mark(String aspect) => change.marks[aspect] ?? fallback;
  switch (change.kind) {
    case ShamapChangeKind.assigned:
      return [
        ShamapChangeLine(
            'שיבוץ', 'לא משובץ/ת', _assignedFor(change.days), mark('assigned')),
      ];
    case ShamapChangeKind.unassigned:
      return [
        ShamapChangeLine(
            'שיבוץ', _assignedFor(change.prevDays), 'הוסר/ה', mark('assigned')),
      ];
    case ShamapChangeKind.eventDeleted:
      return [
        // The days the member had: before the row opened, else at the
        // deletion (assigned only since the row opened).
        ShamapChangeLine(
            'שיבוץ',
            _assignedFor(change.prevAssigned ? change.prevDays : change.days),
            'האירוע נמחק',
            mark('assigned'),
            alarm: true),
      ];
    case ShamapChangeKind.changed:
      final before = change.prevDays;
      final after = change.days;
      return [
        if (before != null && after != null && before != after)
          ShamapChangeLine('ימים', shortShamapDays(before),
              shortShamapDays(after), mark('days')),
        if (change.prevLocation != change.location)
          ShamapChangeLine('מיקום', _place(change.prevLocation),
              _place(change.location), mark('location')),
      ];
  }
}

/// The hours in the event header: report time and the estimated team end
/// only, what the home unit needs (Omer, msg 8521; never the gathering time).
String shamapEventTimes(Event event) => [
      if (event.assemblyTime.isNotEmpty) 'התייצבות: ${event.assemblyTime}',
      if (event.teamEndTime.isNotEmpty) 'סיום צוות משוער: ${event.teamEndTime}',
    ].join(' | ');

/// `(name · dd/MM HH:mm)` under a change line.
String shamapMarkLine(ShamapMark mark) {
  final at = mark.at;
  final parts = [
    if (mark.byName.isNotEmpty) mark.byName,
    if (at != null) formatShamapMoment(at),
  ];
  return parts.isEmpty ? '' : '(${parts.join(' · ')})';
}

String _two(int value) => value.toString().padLeft(2, '0');

/// `dd/MM HH:mm`.
String formatShamapMoment(DateTime moment) =>
    '${_two(moment.day)}/${_two(moment.month)} ${_two(moment.hour)}:${_two(moment.minute)}';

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

/// Whether [group]'s event was deleted (its rows say so), for the header.
bool shamapGroupEventDeleted(ShamapEventGroup group) =>
    group.changes.any((change) => change.eventDeleted);

/// How many rows still wait for someone.
int openShamapCount(List<ShamapChange> changes,
        {Map<String, bool> pending = const {}}) =>
    changes.where((change) => !shamapHandled(change, pending)).length;
