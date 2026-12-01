// The default the custom-hours dialog offers when an event's assembly time or
// estimated team end time changes: hours that began at the old assembly, or
// ended at the old team end, follow the new one.
import '../../domain/entities/event.dart';
import 'event_stretch.dart';

/// What [followEventTimes] made of one member's hours.
enum HoursFollowOutcome {
  /// The start equalled the old assembly, or the end the old team end, and
  /// the hours after the change are a usable window ([HoursFollow.window]).
  followed,

  /// Nothing to follow: neither end matched a changed field, or the save
  /// changed something else (the days). The admin decides, as before.
  unmatched,

  /// An end matched, but following it would end the hours at or before their
  /// start (e.g. 08:00–09:00 with the assembly moved to 10:00).
  invalid,
}

class HoursFollow {
  const HoursFollow._(this.outcome, this.window);

  const HoursFollow.unmatched() : this._(HoursFollowOutcome.unmatched, null);

  const HoursFollow.invalid() : this._(HoursFollowOutcome.invalid, null);

  const HoursFollow.followed(WallInterval window)
      : this._(HoursFollowOutcome.followed, window);

  final HoursFollowOutcome outcome;

  /// The hours after the change; set only when [outcome] is followed.
  final WallInterval? window;
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Whether [field] of the two events holds two different, readable times.
bool _fieldMoved(String before, String after) {
  final oldMinutes = wallTimeMinutes(before.trim());
  final newMinutes = wallTimeMinutes(after.trim());
  return oldMinutes != null && newMinutes != null && oldMinutes != newMinutes;
}

/// Only "שעת התייצבות" (`assemblyTime`) and "שעת סיום משוערת של הצוות"
/// (`teamEndTime`) trigger it (Omer, 01/12/2026, msgs 7780 / 7790: event at
/// 08:00, hours 08:00–12:00, assembly moved to 08:30 → 08:30–12:00):
/// - the assembly changed (both old and new readable): a start equal to the
///   old assembly on the first day becomes the new assembly;
/// - the team end changed (both readable): an end equal to the old team end on
///   the last day becomes the new team end (an overnight one-day event's end
///   on the next day counts, as [eventStretch] reads it);
/// - the other end stays as it is.
///
/// Moved days (first or last) = no default at all, whatever else changed: the
/// dialog's "להזיז עם האירוע" handles a move of days. Nothing matched =
/// [HoursFollowOutcome.unmatched]; a result that does not end after it starts
/// = [HoursFollowOutcome.invalid].
HoursFollow followEventTimes({
  required WallInterval current,
  required Event oldEvent,
  required Event newEvent,
}) {
  if (!_sameDay(oldEvent.startDate, newEvent.startDate) ||
      !_sameDay(oldEvent.endDate, newEvent.endDate)) {
    return const HoursFollow.unmatched();
  }
  final oldStretch = eventStretch(oldEvent);
  final newStretch = eventStretch(newEvent);
  // With a readable assembly / team end, the stretch starts / ends exactly on
  // it, so its ends are those fields as wall-clock moments.
  final startMatched =
      _fieldMoved(oldEvent.assemblyTime, newEvent.assemblyTime) &&
          current.start == oldStretch.start;
  final endMatched =
      _fieldMoved(oldEvent.teamEndTime, newEvent.teamEndTime) &&
          current.end == oldStretch.end;
  if (!startMatched && !endMatched) return const HoursFollow.unmatched();
  final start = startMatched ? newStretch.start : current.start;
  final end = endMatched ? newStretch.end : current.end;
  if (!end.isAfter(start)) return const HoursFollow.invalid();
  return HoursFollow.followed(WallInterval(start, end));
}
