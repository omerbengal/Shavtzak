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

  /// Null for a document of an unknown kind (a newer backend).
  static ShamapChange? fromMap(String id, Map<String, dynamic> data) {
    final kind = ShamapChangeKind.values
        .where((value) => value.name == data['kind'])
        .firstOrNull;
    if (kind == null) return null;
    return ShamapChange(
      id: id,
      eventId: data['eventId'] as String? ?? '',
      eventName: data['eventName'] as String? ?? '',
      categoryId: data['categoryId'] as String?,
      memberId: data['memberId'] as String? ?? '',
      memberName: data['memberName'] as String? ?? '',
      kind: kind,
      days: _days(data['days']),
      prevDays: _days(data['prevDays']),
      location: data['location'] as String? ?? '',
      prevLocation: data['prevLocation'] as String?,
      at: _time(data['at']),
      byId: data['byId'] as String? ?? '',
      byName: data['byName'] as String? ?? '',
      handled: data['handled'] == true,
      handledAt: _time(data['handledAt']),
      handledByName: data['handledByName'] as String? ?? '',
    );
  }

  static List<ShamapChange> fromSnapshot(
          QuerySnapshot<Map<String, dynamic>> snapshot) =>
      snapshot.docs
          .map((doc) => fromMap(doc.id, doc.data()))
          .whereType<ShamapChange>()
          .toList();
}
