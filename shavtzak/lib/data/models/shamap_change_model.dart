import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/entities/shamap_change.dart';

/// Reads a `shamapChanges` document (see [ShamapChange]).
abstract final class ShamapChangeModel {
  static ShamapDays? _days(Object? raw) {
    if (raw is! Map) return null;
    final from = raw['from'];
    final to = raw['to'];
    if (from is! String || to is! String) return null;
    return ShamapDays(from, to);
  }

  static DateTime? _time(Object? raw) => raw is Timestamp ? raw.toDate() : null;

  static Map<String, ShamapMark> _marks(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is Map)
          entry.key as String: ShamapMark(
            at: _time((entry.value as Map)['at']),
            byName: (entry.value as Map)['byName'] as String? ?? '',
          ),
    };
  }

  static ShamapChange fromMap(String id, Map<String, dynamic> data) {
    // A row from the first preview (02/12) held one step in `kind`.
    final kind = data['kind'];
    if (kind is String && !data.containsKey('prevAssigned')) {
      data = {
        ...data,
        'prevAssigned': kind != 'assigned',
        'assigned': kind == 'days' || kind == 'location' || kind == 'assigned',
        'eventDeleted': kind == 'eventDeleted',
      };
    }
    return _read(id, data);
  }

  static ShamapChange _read(String id, Map<String, dynamic> data) =>
      ShamapChange(
        id: id,
        eventId: data['eventId'] as String? ?? '',
        eventName: data['eventName'] as String? ?? '',
        categoryId: data['categoryId'] as String?,
        memberId: data['memberId'] as String? ?? '',
        memberName: data['memberName'] as String? ?? '',
        prevAssigned: data['prevAssigned'] == true,
        prevDays: _days(data['prevDays']),
        prevLocation: data['prevLocation'] as String? ?? '',
        assigned: data['assigned'] == true,
        days: _days(data['days']),
        location: data['location'] as String? ?? '',
        eventDeleted: data['eventDeleted'] == true,
        at: _time(data['at']),
        byName: data['byName'] as String? ?? '',
        marks: _marks(data['marks']),
        handled: data['handled'] == true,
        handledAt: _time(data['handledAt']),
        handledByName: data['handledByName'] as String? ?? '',
      );

  static List<ShamapChange> fromSnapshot(
          QuerySnapshot<Map<String, dynamic>> snapshot) =>
      snapshot.docs.map((doc) => fromMap(doc.id, doc.data())).toList();
}
