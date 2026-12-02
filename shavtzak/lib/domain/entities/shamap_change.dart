import 'package:equatable/equatable.dart';

/// What changed for a member in an event ("שינויים לשמ"פ").
enum ShamapChangeKind { assigned, unassigned, days, location, eventDeleted }

/// The days a member comes to an event, both `yyyy-MM-dd`.
class ShamapDays extends Equatable {
  final String from;
  final String to;

  const ShamapDays(this.from, this.to);

  @override
  List<Object?> get props => [from, to];
}

/// One row of the שמ"פ changes feed (02/12/2026): a change in an event marked
/// "להתריע על שינויים בשיבוצים" that touches a non-permanent member. Written
/// only by the backend; ticking it ([handled]) hides it for everyone.
class ShamapChange extends Equatable {
  final String id;
  final String eventId;
  final String eventName;
  final String? categoryId;
  final String memberId;
  final String memberName;
  final ShamapChangeKind kind;

  /// The member's days after the change; null when they no longer come.
  final ShamapDays? days;

  /// The days before (a removal, moved days, a deleted event).
  final ShamapDays? prevDays;
  final String location;

  /// The location before (a location change only).
  final String? prevLocation;
  final DateTime? at;
  final String byId;
  final String byName;
  final bool handled;
  final DateTime? handledAt;
  final String handledByName;

  const ShamapChange({
    required this.id,
    required this.eventId,
    required this.eventName,
    this.categoryId,
    required this.memberId,
    required this.memberName,
    required this.kind,
    this.days,
    this.prevDays,
    this.location = '',
    this.prevLocation,
    this.at,
    this.byId = '',
    this.byName = '',
    this.handled = false,
    this.handledAt,
    this.handledByName = '',
  });

  ShamapChange copyWith({bool? handled}) => ShamapChange(
        id: id,
        eventId: eventId,
        eventName: eventName,
        categoryId: categoryId,
        memberId: memberId,
        memberName: memberName,
        kind: kind,
        days: days,
        prevDays: prevDays,
        location: location,
        prevLocation: prevLocation,
        at: at,
        byId: byId,
        byName: byName,
        handled: handled ?? this.handled,
        handledAt: handledAt,
        handledByName: handledByName,
      );

  @override
  List<Object?> get props => [
        id,
        eventId,
        eventName,
        categoryId,
        memberId,
        memberName,
        kind,
        days,
        prevDays,
        location,
        prevLocation,
        at,
        byId,
        byName,
        handled,
        handledAt,
        handledByName,
      ];
}
