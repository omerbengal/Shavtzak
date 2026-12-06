import 'package:equatable/equatable.dart';

import '../../domain/entities/assignment.dart';
import '../../domain/entities/team_member.dart';

/// The one-time contact of an assignment ("פרטי איש קשר חד-פעמי לשיבוץ",
/// 06/12/2026): an optional name and phone set in the assignment's notes
/// dialog, for this assignment only.
///
/// The text shown wherever it appears: "name · phone", or whichever of the
/// two is set; null when neither is.
String? oneTimeContactText(Assignment assignment) {
  final name = assignment.alternativeContactName?.trim() ?? '';
  final phone = assignment.alternativePhoneNumber?.trim() ?? '';
  if (name.isEmpty && phone.isEmpty) return null;
  if (name.isEmpty) return phone;
  if (phone.isEmpty) return name;
  return '$name · $phone';
}

/// The one-time contact's name alone, for screens with a call button
/// (Omer, 06/12/2026: the call icon calls the one-time phone, so its number
/// is not written, only the name, when there is one). Null = none.
String? oneTimeContactName(Assignment assignment) {
  final name = assignment.alternativeContactName?.trim() ?? '';
  return name.isEmpty ? null : name;
}

/// Someone to call from a row: the name the confirm shows and the number.
class CallTarget extends Equatable {
  final String name;
  final String phone;

  /// True when it is an assignment's one-time contact, not the member.
  final bool oneTime;

  const CallTarget({
    required this.name,
    required this.phone,
    this.oneTime = false,
  });

  @override
  List<Object?> get props => [name, phone, oneTime];
}

/// Whom a call about [assignment] goes to, wherever the app calls for an
/// assignment ("מי איתי", the event's assignments, the attendance screen):
/// its one-time contact when it has a phone, named by its one-time name or
/// else the member's (Omer, 06/12/2026: the one-time contact comes first
/// everywhere), else the member's own phone. Null = nothing to call.
CallTarget? assignmentCallTarget(Assignment assignment) {
  final member = assignment.teamMember;
  final memberName = member?.name ?? '';
  final phone = assignment.alternativePhoneNumber?.trim() ?? '';
  if (phone.isNotEmpty) {
    final name = assignment.alternativeContactName?.trim() ?? '';
    return CallTarget(
      name: name.isEmpty ? memberName : name,
      phone: phone,
      oneTime: true,
    );
  }
  final own = member?.phoneNumber?.trim() ?? '';
  return own.isEmpty ? null : CallTarget(name: memberName, phone: own);
}

/// Whom a row of one member in one event calls ([assignments] = that member's
/// assignments there). The one-time contacts come first, when any has a
/// phone (Omer: "הטלפון החד פעמי, אם יש"): one per distinct number, in the
/// assignments' order, named by its one-time name, else the member's. With
/// none, the member's own phone. Empty = nothing to call.
List<CallTarget> memberCallTargets(
  TeamMember? member,
  List<Assignment> assignments,
) {
  final memberName = member?.name ?? '';
  final targets = <CallTarget>[];
  final seen = <String>{};
  for (final assignment in assignments) {
    final phone = assignment.alternativePhoneNumber?.trim() ?? '';
    if (phone.isEmpty || !seen.add(phone)) continue;
    final name = assignment.alternativeContactName?.trim() ?? '';
    targets.add(CallTarget(
      name: name.isEmpty ? memberName : name,
      phone: phone,
      oneTime: true,
    ));
  }
  if (targets.isNotEmpty) return targets;
  final own = member?.phoneNumber?.trim() ?? '';
  return own.isEmpty ? const [] : [CallTarget(name: memberName, phone: own)];
}
