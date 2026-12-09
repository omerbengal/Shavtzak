import '../../../../core/utils/custom_hours.dart';
import '../../../../core/utils/one_time_contact.dart';
import '../../../../domain/entities/assignment.dart';
import '../../../../domain/entities/assignment_label.dart';
import '../../../../domain/entities/event.dart';
import '../../../../domain/entities/role.dart';
import '../../../widgets/map_location_picker.dart';
import 'event_assignments_share_models.dart';
import '../../../../domain/entities/event_item.dart';
import '../../../../core/utils/event_items.dart';

class EventAssignmentsShareDataBuilder {
  static EventAssignmentsShareData build({
    required Event event,
    required List<Assignment> assignments,
    required List<Role> activeRoles,
    required List<AssignmentLabel> labels,
    required EventAssignmentsGroupingMode groupingMode,
    List<EventItem> eventItems = const [],
  }) {
    EventAssignmentsShareRow buildRow(Assignment assignment) {
      final member = assignment.teamMember!;
      final target = assignmentCallTarget(assignment);
      return EventAssignmentsShareRow(
        memberName: member.name,
        noteText: _noteText(assignment, event),
        memberId: member.id,
        phoneNumber: target?.phone,
        assignmentId: assignment.id,
        callName: target != null && target.oneTime && target.name != member.name
            ? target.name
            : null,
        contactName: oneTimeContactName(assignment),
      );
    }

    final labeledAssignments = _applyAssignmentLabels(assignments, labels)
        .where((assignment) => assignment.teamMember != null)
        .toList();
    final sections = groupingMode == EventAssignmentsGroupingMode.label
        ? _buildLabelSections(
            activeRoles,
            labeledAssignments,
            buildRow,
          )
        : _buildRoleSections(
            activeRoles,
            labeledAssignments,
            buildRow,
          );

    return EventAssignmentsShareData(
      eventName: event.name,
      dateLine: _formatEventDatesHebrew(event),
      assemblyLine:
          event.assemblyTime.isEmpty ? '' : 'התייצבות - ${event.assemblyTime}',
      timeLine: _formatTimeFields(event),
      participantsLine: _formatParticipantsLine(event),
      locationLine: _formatLocationLine(event.location),
      eventNoteLine: event.comments.trim(),
      itemsLine: eventItemsSentence(eventItemsOf(
        event.items,
        eventItems,
        where: (choice) => choice.showInEventExport,
      )),
      missingRolesLine: missingRolesLine(event, assignments, activeRoles),
      sections: sections,
    );
  }

  /// A role's header in the picture with its head count, "נהג (3)": the
  /// people listed under it. Every place shows it (Yuval via Omer, msgs 8259
  /// and 8285).
  static String roleTitle(Role role, int count) =>
      '${role.hebrewName} ($count)';

  /// `תפקידים חסרים: 1 נהג | 3 צלם`: for each of [activeRoles], in their
  /// order, the event's quota minus the assignments in that role (every
  /// assignment holds a slot, populated or not), listed when above zero.
  /// Quotas of roles not in [activeRoles] are ignored. Null when nothing is
  /// missing.
  static String? missingRolesLine(
    Event event,
    List<Assignment> assignments,
    List<Role> activeRoles,
  ) {
    final assigned = <String, int>{};
    for (final assignment in assignments) {
      assigned.update(assignment.roleType, (count) => count + 1,
          ifAbsent: () => 1);
    }
    final parts = <String>[
      for (final role in activeRoles)
        if (event.getRequiredCountForRole(role.key) - (assigned[role.key] ?? 0)
            case final missing when missing > 0)
          '$missing ${role.hebrewName}',
    ];
    return parts.isEmpty ? null : 'תפקידים חסרים: ${parts.join(' | ')}';
  }

  /// The note shown right under [assignment]'s member in the picture, or
  /// null when there is nothing to say.
  ///
  /// A member with hours of their own gets a note even without one: 'שעות
  /// 14:00–23:00' (days by weekday, see [formatCustomHoursByWeekday]),
  /// followed by ' · ' and the assignment's note when it has one. Hours that
  /// cannot be read count as no hours.
  static String? _noteText(Assignment assignment, Event event) {
    final trimmedNote = assignment.notes.trim();
    final window = assignment.customWindow;
    if (window == null) {
      return trimmedNote.isEmpty ? null : trimmedNote;
    }

    final hours = 'שעות ${formatCustomHoursByWeekday(window, event)}';
    return trimmedNote.isEmpty ? hours : '$hours · $trimmedNote';
  }

  static List<Assignment> _applyAssignmentLabels(
    List<Assignment> assignments,
    List<AssignmentLabel> labels,
  ) {
    if (assignments.isEmpty || labels.isEmpty) {
      return assignments;
    }

    final labelsById = {
      for (final label in labels) label.id: label,
    };

    return assignments.map((assignment) {
      return assignment.copyWith(
        semanticLabel: () => assignment.semanticLabelId == null
            ? null
            : labelsById[assignment.semanticLabelId!],
      );
    }).toList();
  }

  static List<EventAssignmentsShareSection> _buildRoleSections(
    List<Role> activeRoles,
    List<Assignment> assignments,
    EventAssignmentsShareRow Function(Assignment assignment) buildRow,
  ) {
    final assignmentsByRole = <String, List<Assignment>>{};
    for (final assignment in assignments) {
      assignmentsByRole.putIfAbsent(assignment.roleType, () => []);
      assignmentsByRole[assignment.roleType]!.add(assignment);
    }

    final sections = <EventAssignmentsShareSection>[];
    for (final role in activeRoles) {
      final roleAssignments = assignmentsByRole[role.key];
      if (roleAssignments == null || roleAssignments.isEmpty) {
        continue;
      }

      sections.add(
        EventAssignmentsShareSection(
          title: roleTitle(role, roleAssignments.length),
          rows: _sortAssignmentsWithinRoleGroup(roleAssignments)
              .map(buildRow)
              .toList(),
        ),
      );
    }

    return sections;
  }

  static List<EventAssignmentsShareSection> _buildLabelSections(
    List<Role> activeRoles,
    List<Assignment> assignments,
    EventAssignmentsShareRow Function(Assignment assignment) buildRow,
  ) {
    final assignmentsByLabel = <AssignmentLabel, List<Assignment>>{};
    final unlabeledAssignments = <Assignment>[];

    for (final assignment in assignments) {
      final label = assignment.semanticLabel;
      if (label == null) {
        unlabeledAssignments.add(assignment);
        continue;
      }

      assignmentsByLabel.putIfAbsent(label, () => []);
      assignmentsByLabel[label]!.add(assignment);
    }

    final orderedLabels = assignmentsByLabel.keys.toList()
      ..sort((a, b) {
        final bySortOrder = a.sortOrder.compareTo(b.sortOrder);
        if (bySortOrder != 0) return bySortOrder;
        return a.hebrewName.compareTo(b.hebrewName);
      });

    final sections = <EventAssignmentsShareSection>[
      for (final label in orderedLabels)
        _buildLabelSection(
          title: label.hebrewName,
          colorHex: label.color,
          assignments: assignmentsByLabel[label]!,
          activeRoles: activeRoles,
          buildRow: buildRow,
        ),
    ];

    if (unlabeledAssignments.isNotEmpty) {
      sections.add(
        _buildLabelSection(
          title: 'ללא לייבל',
          assignments: unlabeledAssignments,
          activeRoles: activeRoles,
          buildRow: buildRow,
        ),
      );
    }

    return sections
        .where(
            (section) => section.children.isNotEmpty || section.rows.isNotEmpty)
        .toList();
  }

  static EventAssignmentsShareSection _buildLabelSection({
    required String title,
    String? colorHex,
    required List<Assignment> assignments,
    required List<Role> activeRoles,
    required EventAssignmentsShareRow Function(Assignment assignment) buildRow,
  }) {
    final roleSections = <EventAssignmentsShareSection>[];

    for (final role in activeRoles) {
      final roleAssignments = assignments
          .where((assignment) => assignment.roleType == role.key)
          .toList();
      if (roleAssignments.isEmpty) {
        continue;
      }

      roleSections.add(
        EventAssignmentsShareSection(
          title: roleTitle(role, roleAssignments.length),
          rows: _sortAssignmentsAlphabetically(roleAssignments)
              .map(buildRow)
              .toList(),
        ),
      );
    }

    return EventAssignmentsShareSection(
      title: title,
      children: roleSections,
      colorHex: colorHex,
    );
  }

  static List<Assignment> _sortAssignmentsWithinRoleGroup(
    List<Assignment> assignments,
  ) {
    final sortedAssignments = List<Assignment>.from(assignments);
    sortedAssignments.sort((a, b) {
      final aLabel = a.semanticLabel;
      final bLabel = b.semanticLabel;

      if (aLabel == null && bLabel != null) return 1;
      if (aLabel != null && bLabel == null) return -1;
      if (aLabel != null && bLabel != null) {
        final bySortOrder = aLabel.sortOrder.compareTo(bLabel.sortOrder);
        if (bySortOrder != 0) return bySortOrder;

        final byLabelName = aLabel.hebrewName.compareTo(bLabel.hebrewName);
        if (byLabelName != 0) return byLabelName;
      }

      final byName = a.teamMember!.name.compareTo(b.teamMember!.name);
      if (byName != 0) return byName;

      final bySlotIndex = a.slotIndex.compareTo(b.slotIndex);
      if (bySlotIndex != 0) return bySlotIndex;

      return a.id.compareTo(b.id);
    });
    return sortedAssignments;
  }

  static List<Assignment> _sortAssignmentsAlphabetically(
    List<Assignment> assignments,
  ) {
    final sortedAssignments = List<Assignment>.from(assignments);
    sortedAssignments.sort((a, b) {
      final byName = a.teamMember!.name.compareTo(b.teamMember!.name);
      if (byName != 0) return byName;

      final byRole = a.roleType.compareTo(b.roleType);
      if (byRole != 0) return byRole;

      final bySlotIndex = a.slotIndex.compareTo(b.slotIndex);
      if (bySlotIndex != 0) return bySlotIndex;

      return a.id.compareTo(b.id);
    });
    return sortedAssignments;
  }

  static String _formatEventDatesHebrew(Event event) {
    final isSameDay = event.startDate.year == event.endDate.year &&
        event.startDate.month == event.endDate.month &&
        event.startDate.day == event.endDate.day;

    if (isSameDay) {
      return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} '
          '${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)}';
    }

    return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} '
        '${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)} - '
        'יום ${_getFullHebrewDayName(event.endDate.weekday)} '
        '${event.endDate.day} ב${_getHebrewMonthName(event.endDate.month)}';
  }

  static String _formatTimeFields(Event event) {
    // The assembly time is on the first line, with the date (assemblyLine).
    final parts = <String>[];

    if (event.startTime.isNotEmpty) {
      parts.add('התכנסות קהל - ${event.startTime}');
    }
    if (event.actualShowStartTime.isNotEmpty) {
      parts.add('תחילת מופע - ${event.actualShowStartTime}');
    }
    if (event.endTime.isNotEmpty) {
      parts.add('סיום מופע משוער - ${event.endTime}');
    }
    if (event.teamEndTime.isNotEmpty) {
      parts.add('סיום צוות משוער - ${event.teamEndTime}');
    }

    return parts.join(' | ');
  }

  static String _formatParticipantsLine(Event event) {
    final summary = event.participantsSummary;
    if (summary == null) {
      return '';
    }
    return 'כמות משתתפים: $summary';
  }

  static String _getFullHebrewDayName(int weekday) {
    const days = [
      '',
      'שני',
      'שלישי',
      'רביעי',
      'חמישי',
      'שישי',
      'שבת',
      'ראשון',
    ];
    return days[weekday];
  }

  static String _getHebrewMonthName(int month) {
    const months = [
      '',
      'ינואר',
      'פברואר',
      'מרץ',
      'אפריל',
      'מאי',
      'יוני',
      'יולי',
      'אוגוסט',
      'ספטמבר',
      'אוקטובר',
      'נובמבר',
      'דצמבר',
    ];
    return months[month];
  }

  static String _formatLocationLine(String location) {
    final displayLocation = _formatLocationForDisplay(location).trim();
    if (displayLocation.isEmpty) {
      return '';
    }
    return 'מיקום: $displayLocation';
  }

  static String _formatLocationForDisplay(String location) {
    if (location.contains('||')) {
      final strippedLocation = MapLocationResult.stripCoordinates(location);
      return strippedLocation.isNotEmpty ? strippedLocation : location;
    }
    return location;
  }
}
