import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/admin_event_order.dart';
import 'package:shavtzak/domain/entities/event.dart';

void main() {
  final created = DateTime(2026, 1, 1);
  Event ev(String name, DateTime start, [DateTime? end]) => Event(
        id: name,
        name: name,
        startDate: start,
        endDate: end ?? start,
        startTime: '',
        assemblyTime: '',
        endTime: '',
        requiresArmed: false,
        roleRequirements: const {},
        createdAt: created,
        updatedAt: created,
      );

  final a = ev('א', DateTime(2026, 11, 1));
  final b = ev('ב', DateTime(2026, 11, 20));
  final long = ev('ג', DateTime(2026, 11, 10), DateTime(2026, 11, 25));
  final sameDay = ev('ד', DateTime(2026, 11, 20));

  test('default: the earliest start first, then by name', () {
    expect(sortAdminEvents([long, sameDay, b, a]).map((e) => e.name),
        ['א', 'ג', 'ב', 'ד']);
  });

  test('"עברו": the event that ended last on top (Omer 07/12/2026)', () {
    expect(
        sortAdminEvents([a, b, long, sameDay], latestFirst: true)
            .map((e) => e.name),
        ['ג', 'ב', 'ד', 'א']);
  });

  test('a past event = its last day is before today', () {
    final now = DateTime(2026, 11, 20, 23, 0);
    expect(isAdminPastEvent(a, now), isTrue);
    expect(isAdminPastEvent(b, now), isFalse);
    expect(isAdminPastEvent(long, now), isFalse);
  });
}
