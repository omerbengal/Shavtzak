import '../../domain/entities/assignment.dart';
import '../../domain/entities/event.dart';

/// An event a team member is assigned to, reduced to its dates.
typedef BirthdayCandidate = ({String id, DateTime start, DateTime end});

/// Which of the member's events carries the 🎂 for each yearly birthday.
///
/// Omer's rule (12/12/2026): every birthday is shown on ONE event.
/// 0. An event whose dates include the birthday.
/// 1. Else the nearest event starting after the birthday, in the same
///    calendar week (Sunday to Saturday).
/// 2. Else the nearest event ending before the birthday, in that week.
/// 3. Else the nearest event overall, before or after (after wins a tie).
///
/// A birthday comes every year, so each event belongs to the birthday
/// occurrence nearest to it (that keeps "nearest overall" within half a year
/// and never lets one event serve two years). A 29 February birthday falls on
/// 28 February in other years.
Set<String> birthdayEventIds(
  DateTime birthday,
  Iterable<BirthdayCandidate> events,
) {
  // Birthday occurrence (UTC date) -> its events with their signed distance.
  final byOccurrence = <DateTime, List<_Scored>>{};
  for (final event in events) {
    final start = _day(event.start);
    final end = _day(event.end);
    _Scored? best;
    DateTime? bestOccurrence;
    for (var year = start.year - 1; year <= end.year + 1; year++) {
      final occurrence = _occurrence(birthday, year);
      final scored = _Scored(event.id, start, end, _distance(occurrence, start, end));
      if (best == null || scored.distance.abs() < best.distance.abs()) {
        best = scored;
        bestOccurrence = occurrence;
      }
    }
    byOccurrence.putIfAbsent(bestOccurrence!, () => []).add(best!);
  }

  final result = <String>{};
  byOccurrence.forEach((occurrence, scored) {
    result.add(_pick(occurrence, scored).id);
  });
  return result;
}

/// Event id -> the assigned team members whose birthday it carries, each as
/// "name (DD/MM)" with the birthday's day and month (Omer, 12/12/2026), sorted.
/// Deactivated events ("on hold") are skipped.
Map<String, List<String>> eventBirthdayNames(
  List<Event> events,
  List<Assignment> assignments,
) {
  final eventsById = {
    for (final e in events)
      if (!e.isDeactivated) e.id: e,
  };
  final memberEvents = <String, Set<String>>{};
  final memberNames = <String, String>{};
  final memberBirthdays = <String, DateTime>{};
  for (final a in assignments) {
    final member = a.teamMember;
    final birthday = member?.birthday;
    if (member == null || birthday == null) continue;
    if (!eventsById.containsKey(a.eventId)) continue;
    memberEvents.putIfAbsent(member.uniqueKey, () => {}).add(a.eventId);
    memberNames[member.uniqueKey] = birthdayLabel(member.name, birthday);
    memberBirthdays[member.uniqueKey] = birthday;
  }

  final result = <String, List<String>>{};
  memberEvents.forEach((key, eventIds) {
    final candidates = eventIds.map((id) {
      final e = eventsById[id]!;
      return (id: e.id, start: e.startDate, end: e.endDate);
    });
    for (final id in birthdayEventIds(memberBirthdays[key]!, candidates)) {
      result.putIfAbsent(id, () => []).add(memberNames[key]!);
    }
  });
  for (final names in result.values) {
    names.sort();
  }
  return result;
}

/// "name (DD/MM)": the name followed by the birthday's day and month,
/// zero-padded.
String birthdayLabel(String name, DateTime birthday) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '$name (${two(birthday.day)}/${two(birthday.month)})';
}

class _Scored {
  _Scored(this.id, this.start, this.end, this.distance);
  final String id;
  final DateTime start;
  final DateTime end;

  /// 0 = the event includes the birthday, > 0 = days after it, < 0 = before.
  final int distance;
}

_Scored _pick(DateTime occurrence, List<_Scored> scored) {
  final week = _weekStart(occurrence);
  int byStart(_Scored a, _Scored b) {
    final c = a.start.compareTo(b.start);
    return c != 0 ? c : a.id.compareTo(b.id);
  }

  final covering = scored.where((s) => s.distance == 0).toList()..sort(byStart);
  if (covering.isNotEmpty) return covering.first;

  final afterInWeek = scored
      .where((s) => s.distance > 0 && _weekStart(s.start) == week)
      .toList()
    ..sort(byStart);
  if (afterInWeek.isNotEmpty) return afterInWeek.first;

  final beforeInWeek = scored
      .where((s) => s.distance < 0 && _weekStart(s.end) == week)
      .toList()
    // Nearest = the latest end; ties by start / id.
    ..sort((a, b) {
      final c = b.end.compareTo(a.end);
      return c != 0 ? c : byStart(a, b);
    });
  if (beforeInWeek.isNotEmpty) return beforeInWeek.first;

  final all = scored.toList()
    ..sort((a, b) {
      final c = a.distance.abs().compareTo(b.distance.abs());
      if (c != 0) return c;
      // Same distance: after wins over before.
      final side = b.distance.compareTo(a.distance);
      return side != 0 ? side : byStart(a, b);
    });
  return all.first;
}

/// Date-only, in UTC so day arithmetic never meets a DST shift.
DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);

DateTime _occurrence(DateTime birthday, int year) {
  if (birthday.month == 2 && birthday.day == 29) {
    final leap = DateTime.utc(year, 2, 29).month == 2;
    return DateTime.utc(year, 2, leap ? 29 : 28);
  }
  return DateTime.utc(year, birthday.month, birthday.day);
}

int _distance(DateTime occurrence, DateTime start, DateTime end) {
  if (occurrence.isBefore(start)) return start.difference(occurrence).inDays;
  if (occurrence.isAfter(end)) return -occurrence.difference(end).inDays;
  return 0;
}

/// The Sunday that opens [d]'s week (DateTime.weekday: Monday 1 .. Sunday 7).
DateTime _weekStart(DateTime d) => d.subtract(Duration(days: d.weekday % 7));
