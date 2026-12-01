// The default the custom-hours dialog offers when an event's times move:
// hours that began or ended with the event follow its new times.
import 'event_stretch.dart';

/// What [followEventTimes] made of one member's hours.
enum HoursFollowOutcome {
  /// The start equalled the old event start, or the end the old end, and the
  /// hours after the move are a usable window ([HoursFollow.window]).
  followed,

  /// Neither end equalled the event's: nothing to follow, the admin decides.
  unmatched,

  /// An end matched, but following it would end the hours at or before their
  /// start (e.g. 08:00–09:00 with the event start moved to 10:00).
  invalid,
}

class HoursFollow {
  const HoursFollow._(this.outcome, this.window);

  const HoursFollow.unmatched() : this._(HoursFollowOutcome.unmatched, null);

  const HoursFollow.invalid() : this._(HoursFollowOutcome.invalid, null);

  const HoursFollow.followed(WallInterval window)
      : this._(HoursFollowOutcome.followed, window);

  final HoursFollowOutcome outcome;

  /// The hours after the move; set only when [outcome] is followed.
  final WallInterval? window;
}

/// Hours that began with the event, or ended with it, follow its new times
/// (Omer, 01/12/2026: event at 08:00, hours 08:00–12:00, the event moved to
/// 08:30 → 08:30–12:00).
///
/// Judged on wall-clock moments, so a multi-day event or a move of days works
/// the same way:
/// - a start equal to [oldStretch]'s start becomes [newStretch]'s start;
/// - an end equal to [oldStretch]'s end becomes [newStretch]'s end;
/// - an end that did not match shifts by [shiftDays] whole days (the days the
///   event's first day moved; 0 when only times changed), so it stays beside
///   the end that did.
///
/// Neither end matching = [HoursFollowOutcome.unmatched]; a result that does
/// not end after it starts = [HoursFollowOutcome.invalid].
HoursFollow followEventTimes({
  required WallInterval current,
  required WallInterval oldStretch,
  required WallInterval newStretch,
  required int shiftDays,
}) {
  final startMatched = current.start == oldStretch.start;
  final endMatched = current.end == oldStretch.end;
  if (!startMatched && !endMatched) return const HoursFollow.unmatched();
  final shift = Duration(days: shiftDays);
  final start = startMatched ? newStretch.start : current.start.add(shift);
  final end = endMatched ? newStretch.end : current.end.add(shift);
  if (!end.isAfter(start)) return const HoursFollow.invalid();
  return HoursFollow.followed(WallInterval(start, end));
}
