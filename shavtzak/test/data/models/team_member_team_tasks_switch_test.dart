import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/models/team_member_model.dart';
import 'package:shavtzak/domain/entities/team_member.dart';

// "ניהול משימות" split into "ניהול משימות דו יומי" (canManageTasks) and
// "ניהול משימות צוות" (canManageTeamTasks), Omer 14/12/2026.
TeamMember _member({bool duYomi = false, bool team = false}) => TeamMember(
      id: 'm1',
      name: 'דנה',
      isActive: true,
      constraints: const [],
      roleCapabilities: const {},
      createdAt: DateTime(2026, 12, 1),
      updatedAt: DateTime(2026, 12, 1),
      uniqueKey: 'm1',
      canManageTasks: duYomi,
      canManageTeamTasks: team,
    );

void main() {
  test('both switches survive the device snapshot and the server write', () {
    final model = TeamMemberModel.fromEntity(_member(duYomi: true));
    final back = TeamMemberModel.fromJson(model.toJson()).toEntity();
    expect(back.canManageTasks, isTrue);
    expect(back.canManageTeamTasks, isFalse);
    expect(model.toFirestore()['canManageTasks'], isTrue);
    expect(model.toFirestore()['canManageTeamTasks'], isFalse);

    final team = TeamMemberModel.fromEntity(_member(team: true)).toJson();
    expect(TeamMemberModel.fromJson(team).toEntity().canManageTeamTasks, isTrue);
    expect(TeamMemberModel.fromJson(team).toEntity().canManageTasks, isFalse);
  });

  test('a member stored before the split gets both from the old switch', () {
    final on = TeamMemberModel.fromEntity(_member(duYomi: true)).toJson()
      ..remove('canManageTeamTasks');
    expect(TeamMemberModel.fromJson(on).toEntity().canManageTeamTasks, isTrue);

    final off = TeamMemberModel.fromEntity(_member()).toJson()
      ..remove('canManageTeamTasks');
    expect(TeamMemberModel.fromJson(off).toEntity().canManageTeamTasks, isFalse);
  });

  test('turning the team switch makes a different member (screens rebuild)', () {
    expect(_member(team: true), isNot(_member()));
  });
}
