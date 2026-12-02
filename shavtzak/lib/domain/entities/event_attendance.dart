import 'package:equatable/equatable.dart';

/// Whether an assigned member arrived at an event ("נוכחות באירועים",
/// 02/12/2026): one per member per event, for the whole event (also a
/// multi-day one). Written only by the backend (`attendance.set`), which also
/// keeps a log of every mark and unmark; the app reads the current state.
class EventAttendance extends Equatable {
  final String eventId;
  final String memberId;
  final bool arrived;

  /// The last mark or unmark: when and by whom.
  final DateTime? markedAt;
  final String markedById;
  final String markedByName;

  const EventAttendance({
    required this.eventId,
    required this.memberId,
    required this.arrived,
    this.markedAt,
    this.markedById = '',
    this.markedByName = '',
  });

  @override
  List<Object?> get props =>
      [eventId, memberId, arrived, markedAt, markedById, markedByName];
}
