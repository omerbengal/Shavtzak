import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/entities/event_attendance.dart';

/// Reads an `eventAttendance` document (see [EventAttendance]).
abstract final class EventAttendanceModel {
  static EventAttendance fromMap(Map<String, dynamic> data) {
    final markedAt = data['markedAt'];
    return EventAttendance(
      eventId: data['eventId'] as String? ?? '',
      memberId: data['memberId'] as String? ?? '',
      assignmentId: data['assignmentId'] as String?,
      arrived: data['arrived'] == true,
      markedAt: markedAt is Timestamp ? markedAt.toDate() : null,
      markedById: data['markedById'] as String? ?? '',
      markedByName: data['markedByName'] as String? ?? '',
    );
  }

  static List<EventAttendance> fromSnapshot(
          QuerySnapshot<Map<String, dynamic>> snapshot) =>
      snapshot.docs.map((doc) => fromMap(doc.data())).toList();
}
