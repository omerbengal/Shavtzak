import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/constants/role_types.dart';
import 'package:shavtzak/core/utils/one_time_contact.dart';
import 'package:shavtzak/domain/entities/assignment.dart';

import '../../support/task_fixtures.dart';

Assignment _a(String id, {String? phone, String? name}) => Assignment(
      id: id,
      eventId: 'e1',
      teamMemberId: 'm1',
      roleType: 'medic',
      slotIndex: 0,
      status: AssignmentStatus.confirmed,
      notes: '',
      alternativePhoneNumber: phone,
      alternativeContactName: name,
      createdAt: DateTime(2026, 12, 1),
      updatedAt: DateTime(2026, 12, 1),
    );

void main() {
  group('oneTimeContactText', () {
    test('name and phone, or whichever is set, or null', () {
      expect(oneTimeContactText(_a('1', phone: '050-1234567', name: 'דני')),
          'דני · 050-1234567');
      expect(oneTimeContactText(_a('1', phone: '050-1234567')), '050-1234567');
      expect(oneTimeContactText(_a('1', name: ' דני ')), 'דני');
      expect(oneTimeContactText(_a('1', phone: ' ', name: '')), isNull);
      expect(oneTimeContactText(_a('1')), isNull);
    });
  });

  group('memberCallTargets', () {
    final member = buildMember(id: 'm1', name: 'תגבורת', phoneNumber: '0500000000');

    test('the one-time phone wins over the member\'s own', () {
      expect(memberCallTargets(member, [_a('1', phone: '0521111111', name: 'דני')]),
          [const CallTarget(name: 'דני', phone: '0521111111', oneTime: true)]);
    });

    test('a one-time phone with no name is named by the member', () {
      expect(memberCallTargets(member, [_a('1', phone: '0521111111')]),
          [const CallTarget(name: 'תגבורת', phone: '0521111111', oneTime: true)]);
    });

    test('several assignments: one per distinct number, in order', () {
      expect(
        memberCallTargets(member, [
          _a('1', phone: '0521111111', name: 'דני'),
          _a('2'),
          _a('3', phone: '0521111111', name: 'דני'),
          _a('4', phone: '0532222222', name: 'רותי'),
        ]).map((t) => t.name),
        ['דני', 'רותי'],
      );
    });

    test('a one-time name alone does not call; the member\'s phone does', () {
      expect(memberCallTargets(member, [_a('1', name: 'דני')]),
          [const CallTarget(name: 'תגבורת', phone: '0500000000')]);
    });

    test('nothing to call = empty', () {
      expect(memberCallTargets(buildMember(id: 'm1'), [_a('1')]), isEmpty);
      expect(memberCallTargets(null, const []), isEmpty);
    });
  });

  group('assignmentCallTarget', () {
    final member = buildMember(id: 'm1', name: 'רותי', phoneNumber: '0500000000');
    test('the one-time phone first, named by its name or the member', () {
      expect(assignmentCallTarget(_a('1', phone: '0521111111', name: 'דני')
              .copyWith(teamMember: member)),
          const CallTarget(name: 'דני', phone: '0521111111', oneTime: true));
      expect(assignmentCallTarget(_a('1', phone: '0521111111').copyWith(teamMember: member)),
          const CallTarget(name: 'רותי', phone: '0521111111', oneTime: true));
    });
    test('else the member, else nothing', () {
      expect(assignmentCallTarget(_a('1', name: 'דני').copyWith(teamMember: member)),
          const CallTarget(name: 'רותי', phone: '0500000000'));
      expect(assignmentCallTarget(_a('1')), isNull);
    });
  });

  test('oneTimeContactName: the name alone, or null', () {
    expect(oneTimeContactName(_a('1', phone: '0521111111', name: ' דני ')), 'דני');
    expect(oneTimeContactName(_a('1', phone: '0521111111')), isNull);
  });
}
