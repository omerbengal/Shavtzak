import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/constants/role_types.dart';
import 'package:shavtzak/domain/entities/assignment.dart';
import 'package:shavtzak/domain/entities/assignment_label.dart';
import 'package:shavtzak/domain/entities/event.dart';
import 'package:shavtzak/domain/entities/event_item.dart';
import 'package:shavtzak/domain/entities/participant_group.dart';
import 'package:shavtzak/domain/entities/role.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/screens/event/widgets/event_assignments_share_data_builder.dart';
import 'package:shavtzak/presentation/screens/event/widgets/event_assignments_share_models.dart';

EventItem _catalogueItem(String id, String name, String? emoji, int order) =>
    EventItem(
      id: id,
      name: name,
      emoji: emoji,
      sortOrder: order,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );

final _catalogue = [
  _catalogueItem('scan', 'סריקה', '🤳🏻', 0),
  _catalogueItem('menorah', 'חנוכייה', '🕎', 1),
  _catalogueItem('band', 'להקה', null, 2),
];

void main() {
  group('EventAssignmentsShareDataBuilder', () {
    test('the one-time contact comes first: called, named and shown',
        () {
      final now = DateTime(2026, 5, 4, 10);
      final data = EventAssignmentsShareDataBuilder.build(
        event: _event(now),
        assignments: [
          _assignment(
            id: 'a1',
            roleType: 'medic',
            slotIndex: 0,
            member: _member('m1', 'תגבורת'),
            alternativePhoneNumber: '0521111111',
            alternativeContactName: 'דני',
          ),
          _assignment(
            id: 'a2',
            roleType: 'medic',
            slotIndex: 1,
            member: _member('m2', 'רותי', phoneNumber: '0501111111'),
            alternativePhoneNumber: '0532222222',
            alternativeContactName: 'יוסי',
          ),
        ],
        activeRoles: [_role('medic', 'חובשים', 0)],
        labels: const [],
        groupingMode: EventAssignmentsGroupingMode.role,
      );
      final rows = data.sections.single.rows;
      final byName = {for (final row in rows) row.memberName: row};
      expect(byName['תגבורת']!.phoneNumber, '0521111111');
      expect(byName['תגבורת']!.callName, 'דני');
      expect(byName['תגבורת']!.contactName, 'דני'); // no number: the icon calls it
      // Even with a phone of her own, the one-time contact wins (06/12/2026).
      expect(byName['רותי']!.phoneNumber, '0532222222');
      expect(byName['רותי']!.callName, 'יוסי');
      expect(byName['רותי']!.contactName, 'יוסי');
    });

    group('items and missing roles', () {
      final roles = [
        _role('commander', 'מפקד אירוע', 0),
        _role('medic', 'חובשים', 1),
        _role('driver', 'נהג', 2),
      ];

      EventAssignmentsShareData build(Event event, List<Assignment> list) =>
          EventAssignmentsShareDataBuilder.build(
            event: event,
            assignments: list,
            activeRoles: roles,
            labels: const [],
            groupingMode: EventAssignmentsGroupingMode.role,
            eventItems: _catalogue,
          );

      test('lists the event items and what each role still misses', () {
        final event = _event(DateTime(2026, 5, 4, 10)).copyWith(
          roleRequirements: const {
            'commander': 1,
            'medic': 3,
            'driver': 1,
            'archived': 2,
          },
          // חנוכייה is switched off for this picture.
          items: const [
            EventItemChoice(itemId: 'band', showInCalendarExport: false),
            EventItemChoice(itemId: 'menorah', showInEventExport: false),
            EventItemChoice(itemId: 'scan'),
          ],
        );
        final data = build(event, [
          _assignment(
              id: 'a1',
              roleType: 'commander',
              slotIndex: 0,
              member: _member('m1', 'נועה כהן')),
          _assignment(
              id: 'a2',
              roleType: 'medic',
              slotIndex: 0,
              member: _member('m2', 'אורי ברק')),
        ]);

        expect(data.itemsLine, 'באירוע זה יש: סריקה 🤳🏻, להקה');
        expect(data.missingRolesLine, 'תפקידים חסרים: 2 חובשים | 1 נהג');
      });

      test('every role header carries its head count, "נהג (2)"', () {
        final event = _event(DateTime(2026, 5, 4, 10))
            .copyWith(roleRequirements: const {'commander': 1, 'medic': 4});
        final list = [
          _assignment(
              id: 'a1',
              roleType: 'commander',
              slotIndex: 0,
              member: _member('m1', 'נועה כהן')),
          _assignment(
              id: 'a2',
              roleType: 'medic',
              slotIndex: 0,
              member: _member('m2', 'אורי ברק')),
          _assignment(
              id: 'a3',
              roleType: 'medic',
              slotIndex: 1,
              member: _member('m3', 'דנה לוי')),
        ];

        expect(build(event, list).sections.map((s) => s.title),
            ['מפקד אירוע (1)', 'חובשים (2)']);

        // Grouped by label, the role headers under each label count too.
        final byLabel = EventAssignmentsShareDataBuilder.build(
          event: event,
          assignments: list,
          activeRoles: roles,
          labels: const [],
          groupingMode: EventAssignmentsGroupingMode.label,
        );
        expect(byLabel.sections.single.children.map((s) => s.title),
            ['מפקד אירוע (1)', 'חובשים (2)']);
      });

      test('no lines when nothing is missing and the event has no items', () {
        final event = _event(DateTime(2026, 5, 4, 10))
            .copyWith(roleRequirements: const {'commander': 1});
        final data = build(event, [
          _assignment(
              id: 'a1',
              roleType: 'commander',
              slotIndex: 0,
              member: _member('m1', 'נועה כהן')),
          _assignment(
              id: 'a2',
              roleType: 'commander',
              slotIndex: 1,
              member: _member('m2', 'אורי ברק')),
        ]);

        expect(data.itemsLine, isNull);
        expect(data.missingRolesLine, isNull);
      });
    });

    test('builds role-grouped data with full numbered notes in visual order',
        () {
      final now = DateTime(2026, 5, 4, 10);
      final event = _event(now);
      final roles = [
        _role('commander', 'מפקד אירוע', 0),
        _role('medic', 'חובשים', 1),
      ];
      final assignments = [
        _assignment(
          id: 'a2',
          roleType: 'medic',
          slotIndex: 0,
          member: _member('m2', 'מיכל ישראלי', phoneNumber: '0501111111'),
          notes: 'הערה מלאה שלא מתקצרת גם כאשר היא ארוכה יחסית.',
          alternativePhoneNumber: '0502222222',
          status: AssignmentStatus.pending,
        ),
        _assignment(
          id: 'a1',
          roleType: 'commander',
          slotIndex: 0,
          member: _member('m1', 'נועה כהן'),
          notes: 'מגיעה מהכניסה הראשית.',
        ),
        _assignment(
          id: 'a3',
          roleType: 'medic',
          slotIndex: 1,
          member: _member('m3', 'אורי ברק'),
        ),
      ];

      final data = EventAssignmentsShareDataBuilder.build(
        event: event,
        assignments: assignments,
        activeRoles: roles,
        labels: const [],
        groupingMode: EventAssignmentsGroupingMode.role,
      );

      expect(data.eventName, 'טקס פתיחה');
      expect(data.dateLine, 'יום שני 4 במאי');
      expect(data.assemblyLine, 'התייצבות - 17:00');
      expect(data.timeLine,
          'התכנסות קהל - 18:00 | תחילת מופע - 19:30 | סיום מופע משוער - 22:00');
      expect(data.locationLine, 'מיקום: היכל התרבות');
      // Line 1: date | assembly | location; line 2: the other times.
      expect(data.detailLines, [
        'יום שני 4 במאי | התייצבות - 17:00 | מיקום: היכל התרבות',
        'התכנסות קהל - 18:00 | תחילת מופע - 19:30 | סיום מופע משוער - 22:00',
      ]);
      expect(data.eventNoteLine, 'נא להביא חולצות ייצוגיות.');
      expect(data.sections.map((section) => section.title),
          ['מפקד אירוע (1)', 'חובשים (2)']);
      expect(data.sections[0].rows.single.memberName, 'נועה כהן');
      expect(data.sections[0].rows.single.noteText, 'מגיעה מהכניסה הראשית.');
      expect(data.sections[1].rows.map((row) => row.memberName),
          ['אורי ברק', 'מיכל ישראלי']);
      expect(data.sections[1].rows.first.noteText, isNull);
      expect(data.sections[1].rows.last.noteText,
          'הערה מלאה שלא מתקצרת גם כאשר היא ארוכה יחסית.');
    });

    test('builds label-grouped data with unlabeled assignments last', () {
      final now = DateTime(2026, 5, 4, 10);
      final roles = [_role('medic', 'חובשים', 0)];
      final vip = AssignmentLabel(
        id: 'label-vip',
        key: 'label-vip',
        hebrewName: 'כניסה ראשית',
        color: '#2563EB',
        sortOrder: 0,
        createdAt: now,
        updatedAt: now,
      );
      final assignments = [
        _assignment(
          id: 'a1',
          roleType: 'medic',
          slotIndex: 0,
          member: _member('m1', 'נועה כהן'),
          semanticLabelId: vip.id,
        ),
        _assignment(
          id: 'a2',
          roleType: 'medic',
          slotIndex: 1,
          member: _member('m2', 'אורי ברק'),
        ),
      ];

      final data = EventAssignmentsShareDataBuilder.build(
        event: _event(now),
        assignments: assignments,
        activeRoles: roles,
        labels: [vip],
        groupingMode: EventAssignmentsGroupingMode.label,
      );

      expect(data.sections.map((section) => section.title),
          ['כניסה ראשית', 'ללא לייבל']);
      expect(data.sections.first.children.single.title, 'חובשים (1)');
      expect(data.sections.first.children.single.rows.single.memberName,
          'נועה כהן');
      expect(data.sections.last.children.single.rows.single.memberName,
          'אורי ברק');
    });

    test('participants line lists every סבב', () {
      final event = _event(DateTime(2026, 5, 4, 10)).copyWith(
        participantGroups: const [
          ParticipantGroup(label: 'בוקר', count: 500),
          ParticipantGroup(count: 700),
        ],
      );

      final data = EventAssignmentsShareDataBuilder.build(
        event: event,
        assignments: const [],
        activeRoles: const [],
        labels: const [],
        groupingMode: EventAssignmentsGroupingMode.role,
      );

      expect(data.participantsLine, 'כמות משתתפים: בוקר: 500, סבב 2: 700');
    });

    group('custom hours', () {
      final roles = [_role('medic', 'חובשים', 0)];

      EventAssignmentsShareData buildFor(List<Assignment> assignments) =>
          EventAssignmentsShareDataBuilder.build(
            event: _event(DateTime(2026, 5, 4, 10)).copyWith(
              startDate: DateTime(2026, 10, 27),
              endDate: DateTime(2026, 10, 27),
            ),
            assignments: assignments,
            activeRoles: roles,
            labels: const [],
            groupingMode: EventAssignmentsGroupingMode.role,
          );

      test('a member with hours and notes gets both in one note', () {
        final data = buildFor([
          _assignment(
            id: 'a1',
            roleType: 'medic',
            slotIndex: 0,
            member: _member('m1', 'דנה כהן'),
            notes: ' מביא ציוד ',
            customStartAt: '2026-10-27T14:00',
            customEndAt: '2026-10-27T23:00',
          ),
        ]);

        expect(data.sections.single.rows.single.noteText,
            'שעות \u206714:00–\u206023:00\u2069 · מביא ציוד');
      });

      test('a member with hours but no notes still gets a note', () {
        final data = buildFor([
          _assignment(
            id: 'a1',
            roleType: 'medic',
            slotIndex: 0,
            member: _member('m1', 'דנה כהן'),
            customStartAt: '2026-10-27T14:00',
            customEndAt: '2026-10-28T02:00',
          ),
        ]);

        expect(data.sections.single.rows.single.noteText, 'שעות \u206714:00–\u206002:00\u2069');
      });

      test(
          'each member carries their own note, and a member without hours '
          'keeps their note as is', () {
        final data = buildFor([
          _assignment(
            id: 'a1',
            roleType: 'medic',
            slotIndex: 0,
            member: _member('m1', 'אורי ברק'),
            notes: 'מגיע מוקדם',
          ),
          _assignment(
            id: 'a2',
            roleType: 'medic',
            slotIndex: 1,
            member: _member('m2', 'גל לוי'),
          ),
          _assignment(
            id: 'a3',
            roleType: 'medic',
            slotIndex: 2,
            member: _member('m3', 'דנה כהן'),
            customStartAt: '2026-10-27T14:00',
            customEndAt: '2026-10-27T23:00',
          ),
        ]);

        expect(
          data.sections.single.rows
              .map((row) => '${row.memberName}:${row.noteText}'),
          ['אורי ברק:מגיע מוקדם', 'גל לוי:null', 'דנה כהן:שעות \u206714:00–\u206023:00\u2069'],
        );
      });

      test('hours that cannot be read add nothing', () {
        final data = buildFor([
          _assignment(
            id: 'a1',
            roleType: 'medic',
            slotIndex: 0,
            member: _member('m1', 'דנה כהן'),
            customStartAt: '2026-10-27T23:00',
            customEndAt: '2026-10-27T14:00',
          ),
          _assignment(
            id: 'a2',
            roleType: 'medic',
            slotIndex: 1,
            member: _member('m2', 'אורי ברק'),
            notes: 'מגיע מוקדם',
            customStartAt: 'garbage',
            customEndAt: '2026-10-27T14:00',
          ),
        ]);

        expect(data.sections.single.rows.map((row) => row.noteText),
            ['מגיע מוקדם', null]);
      });
    });

    test('participants line is empty when no groups are set', () {
      final data = EventAssignmentsShareDataBuilder.build(
        event: _event(DateTime(2026, 5, 4, 10)),
        assignments: const [],
        activeRoles: const [],
        labels: const [],
        groupingMode: EventAssignmentsGroupingMode.role,
      );

      expect(data.participantsLine, '');
    });

    group('share text (the WhatsApp message with the picture)', () {
      EventAssignmentsShareData build(Event event) =>
          EventAssignmentsShareDataBuilder.build(
            event: event,
            assignments: const [],
            activeRoles: const [],
            labels: const [],
            groupingMode: EventAssignmentsGroupingMode.role,
          );

      test('a one-day event: its name, then its day and date', () {
        final data = build(_event(DateTime(2026, 5, 4, 10)));

        expect(data.shareText, 'שיבוצים לטקס פתיחה\nיום שני 4 במאי');
      });

      test('a multi-day event: both days and dates', () {
        final data = build(_event(DateTime(2026, 5, 4, 10)).copyWith(
          startDate: DateTime(2026, 5, 7),
          endDate: DateTime(2026, 5, 9),
        ));

        expect(data.shareText,
            'שיבוצים לטקס פתיחה\nיום חמישי 7 במאי - יום שבת 9 במאי');
      });

      test('no date line: the name only', () {
        const data = EventAssignmentsShareData(
          eventName: 'טקס פתיחה',
          dateLine: ' ',
          timeLine: '',
          locationLine: '',
          sections: [],
        );

        expect(data.shareText, 'שיבוצים לטקס פתיחה');
      });
    });
  });
}

Event _event(DateTime now) {
  return Event(
    id: 'event-1',
    name: 'טקס פתיחה',
    startDate: DateTime(2026, 5, 4),
    endDate: DateTime(2026, 5, 4),
    startTime: '18:00',
    endTime: '22:00',
    assemblyTime: '17:00',
    actualShowStartTime: '19:30',
    location: 'היכל התרבות||32.1,34.8',
    comments: ' נא להביא חולצות ייצוגיות. ',
    requiresArmed: false,
    roleRequirements: const {'commander': 1, 'medic': 2},
    createdAt: now,
    updatedAt: now,
  );
}

Role _role(String key, String hebrewName, int sortOrder) {
  final now = DateTime(2026, 5, 4, 10);
  return Role(
    id: key,
    key: key,
    hebrewName: hebrewName,
    sortOrder: sortOrder,
    createdAt: now,
    updatedAt: now,
  );
}

TeamMember _member(String id, String name, {String? phoneNumber}) {
  final now = DateTime(2026, 5, 4, 10);
  return TeamMember(
    id: id,
    name: name,
    isActive: true,
    isPermanent: true,
    constraints: const [],
    roleCapabilities: const {},
    createdAt: now,
    updatedAt: now,
    uniqueKey: 'unique-$id',
    phoneNumber: phoneNumber,
  );
}

Assignment _assignment({
  required String id,
  required String roleType,
  required int slotIndex,
  required TeamMember member,
  String notes = '',
  String? semanticLabelId,
  String? alternativePhoneNumber,
  String? alternativeContactName,
  String? customStartAt,
  String? customEndAt,
  AssignmentStatus status = AssignmentStatus.confirmed,
}) {
  final now = DateTime(2026, 5, 4, 10);
  return Assignment(
    id: id,
    eventId: 'event-1',
    teamMemberId: member.id,
    roleType: roleType,
    slotIndex: slotIndex,
    status: status,
    notes: notes,
    semanticLabelId: semanticLabelId,
    alternativePhoneNumber: alternativePhoneNumber,
    alternativeContactName: alternativeContactName,
    customStartAt: customStartAt,
    customEndAt: customEndAt,
    createdAt: now,
    updatedAt: now,
    teamMember: member,
  );
}
