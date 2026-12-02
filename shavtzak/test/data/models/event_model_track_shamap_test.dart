import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/models/event_model.dart';

Map<String, dynamic> _baseJson() => {
      'id': 'event-1',
      'name': 'טקס פתיחה',
      'startDate': '2026-07-20',
      'endDate': '2026-07-20',
      'startTime': '18:00',
      'endTime': '22:00',
      'assemblyTime': '17:00',
      'requiresArmed': false,
      'roleRequirements': <String, dynamic>{},
      'createdAt': DateTime.utc(2026, 7, 14).toIso8601String(),
      'updatedAt': DateTime.utc(2026, 7, 14).toIso8601String(),
    };

void main() {
  test('trackShamapChanges: missing = off, and a save always carries it', () {
    final off = EventModel.fromJson(_baseJson()).toEntity();
    expect(off.trackShamapChanges, isFalse);

    final on = EventModel.fromJson({..._baseJson(), 'trackShamapChanges': true})
        .toEntity();
    expect(on.trackShamapChanges, isTrue);
    expect(EventModel.fromEntity(on).toJson()['trackShamapChanges'], isTrue);
    expect(on.copyWith(name: 'x').trackShamapChanges, isTrue);
    expect(on == off.copyWith(trackShamapChanges: true), isTrue);
  });
}
