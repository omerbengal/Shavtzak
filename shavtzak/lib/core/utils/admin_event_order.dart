import '../../domain/entities/event.dart';

DateTime _day(DateTime moment) => DateTime(moment.year, moment.month, moment.day);

/// The admin events screen's order: the earliest start first, then by name.
/// On "עברו" ([latestFirst], Omer 07/12/2026) the event that ended last is on
/// top: the latest last day, then the latest start, then by name.
List<Event> sortAdminEvents(List<Event> events, {bool latestFirst = false}) {
  final sorted = [...events];
  sorted.sort((a, b) {
    if (latestFirst) {
      final byEnd = _day(b.endDate).compareTo(_day(a.endDate));
      if (byEnd != 0) return byEnd;
      final byStart = b.startDate.compareTo(a.startDate);
      if (byStart != 0) return byStart;
      return a.name.compareTo(b.name);
    }
    final byStart = a.startDate.compareTo(b.startDate);
    if (byStart != 0) return byStart;
    return a.name.compareTo(b.name);
  });
  return sorted;
}

/// Whether [event]'s last day is before [now]'s day: the "עברו" filter's
/// events, whose card opens the assignments picture with who was present.
bool isAdminPastEvent(Event event, DateTime now) =>
    _day(event.endDate).isBefore(_day(now));
