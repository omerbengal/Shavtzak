import 'package:equatable/equatable.dart';

/// The bottom line of a row ("שינויים לשמ"פ"): derived from where the member
/// stood when the row opened and where they stand now.
enum ShamapChangeKind { assigned, unassigned, changed, eventDeleted }

/// The days a member comes to an event, both `yyyy-MM-dd`.
class ShamapDays extends Equatable {
  final String from;
  final String to;

  const ShamapDays(this.from, this.to);

  @override
  List<Object?> get props => [from, to];
}

/// Who made one change of a row, and when (Omer, msg 8502).
class ShamapMark extends Equatable {
  final DateTime? at;
  final String byName;

  const ShamapMark({this.at, this.byName = ''});

  @override
  List<Object?> get props => [at, byName];
}

/// One row of the שמ"פ changes feed (02/12/2026): the NET change for one
/// non-permanent member in an event marked "להתריע על שינויים בשיבוצים"
/// (Omer, msgs 8487 / 8491: one row per member, the bottom line only). The
/// backend keeps one open row per member and moves it as further changes come;
/// a row that nets to nothing is deleted. Ticking it ([handled]) hides it for
/// everyone; the next change opens a new row.
class ShamapChange extends Equatable {
  final String id;
  final String eventId;
  final String eventName;
  final String? categoryId;
  final String memberId;
  final String memberName;

  /// Where the member stood when the row opened.
  final bool prevAssigned;
  final ShamapDays? prevDays;
  final String prevLocation;

  /// Where the member stands now.
  final bool assigned;
  final ShamapDays? days;
  final String location;
  final bool eventDeleted;

  /// The last change: when and by whom.
  final DateTime? at;
  final String byName;

  /// Per change ('assigned', 'days', 'location'): who and when. Rows from
  /// before 02/12 round 4 have none; the row's [at] / [byName] stand in.
  final Map<String, ShamapMark> marks;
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
    this.prevAssigned = false,
    this.prevDays,
    this.prevLocation = '',
    this.assigned = false,
    this.days,
    this.location = '',
    this.eventDeleted = false,
    this.at,
    this.byName = '',
    this.marks = const {},
    this.handled = false,
    this.handledAt,
    this.handledByName = '',
  });

  ShamapChangeKind get kind {
    if (eventDeleted) return ShamapChangeKind.eventDeleted;
    if (!prevAssigned && assigned) return ShamapChangeKind.assigned;
    if (prevAssigned && !assigned) return ShamapChangeKind.unassigned;
    return ShamapChangeKind.changed;
  }

  ShamapChange copyWith({bool? handled}) => ShamapChange(
        id: id,
        eventId: eventId,
        eventName: eventName,
        categoryId: categoryId,
        memberId: memberId,
        memberName: memberName,
        prevAssigned: prevAssigned,
        prevDays: prevDays,
        prevLocation: prevLocation,
        assigned: assigned,
        days: days,
        location: location,
        eventDeleted: eventDeleted,
        at: at,
        byName: byName,
        marks: marks,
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
        prevAssigned,
        prevDays,
        prevLocation,
        assigned,
        days,
        location,
        eventDeleted,
        at,
        byName,
        marks,
        handled,
        handledAt,
        handledByName,
      ];
}
