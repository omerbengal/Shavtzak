import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/models/team_member_model.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/widgets/member_bar_buttons.dart';

TeamMember _member({bool attendance = false}) => TeamMember(
      id: 'm1',
      name: 'דנה',
      isActive: true,
      constraints: const [],
      roleCapabilities: const {},
      createdAt: DateTime(2026, 12, 1),
      updatedAt: DateTime(2026, 12, 1),
      uniqueKey: 'm1',
      isAdmin: false,
      canAccessAttendance: attendance,
    );

void main() {
  test('"גישה למסך נוכחות" survives the device snapshot and the server write',
      () {
    final model = TeamMemberModel.fromEntity(_member(attendance: true));
    expect(TeamMemberModel.fromJson(model.toJson()).toEntity().canAccessAttendance,
        isTrue);
    expect(model.toFirestore()['canAccessAttendance'], isTrue);
  });

  test('a document from before the switch reads as no access', () {
    final json = TeamMemberModel.fromEntity(_member()).toJson()
      ..remove('canAccessAttendance');
    expect(TeamMemberModel.fromJson(json).toEntity().canAccessAttendance,
        isFalse);
  });

  test('the switch alone gives a member the choice home', () {
    expect(hasChoiceScreen(_member()), isFalse);
    expect(hasChoiceScreen(_member(attendance: true)), isTrue);
  });

  test('turning the switch makes a different member (screens rebuild)', () {
    expect(_member(attendance: true), isNot(_member()));
  });
}
