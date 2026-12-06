import '../../domain/entities/assignment.dart';
import '../../core/constants/role_types.dart';
import '../data_sources/database_interface.dart';
import '../../domain/entities/event_attendance.dart';
import '../../domain/entities/shamap_change.dart';

/// Repository for assignment operations
/// This is the CRITICAL repository that fixes the V1 sync problem
/// by maintaining proper FK relationships between events and team members
class AssignmentRepository {
  final DatabaseInterface _database;

  // Cache for current assignments to support real-time updates
  List<Assignment> _cachedAssignments = [];

  AssignmentRepository(this._database);

  /// Watch all assignments in real-time
  Stream<List<Assignment>> watchAssignments() => _database.watchAssignments();

  /// Watch assignments for a specific event in real-time
  Stream<List<Assignment>> watchAssignmentsByEvent(String eventId) =>
      _database.watchAssignmentsByEvent(eventId);

  /// The attendance documents of one event, live ("נוכחות באירועים").
  Stream<List<EventAttendance>> watchEventAttendance(String eventId) =>
      _database.watchEventAttendance(eventId);

  /// Every attendance document, live (the managers screen's meters).
  Stream<List<EventAttendance>> watchAllAttendance() =>
      _database.watchAllAttendance();

  /// [memberId]'s own attendance documents, live (self check-in).
  Stream<List<EventAttendance>> watchMemberAttendance(String memberId) =>
      _database.watchMemberAttendance(memberId);

  /// The signed-in member marks themself arrived at [eventId] (no unmark).
  Future<void> markSelfArrived(String eventId) =>
      _database.markSelfArrived(eventId);

  /// Mark or unmark that [memberId] arrived at [eventId].
  Future<void> setAttendance({
    required String eventId,
    required String memberId,
    required bool arrived,
    String? assignmentId,
  }) =>
      _database.setAttendance(
          eventId: eventId,
          memberId: memberId,
          arrived: arrived,
          assignmentId: assignmentId);

  /// Every row of the שמ"פ changes feed, live.
  Stream<List<ShamapChange>> watchShamapChanges() =>
      _database.watchShamapChanges();

  /// Tick or untick a row of the שמ"פ changes feed, for everyone.
  Future<void> setShamapChangeHandled(String changeId, bool handled) =>
      _database.setShamapChangeHandled(changeId, handled);

  /// Watch assignments for a specific team member in real-time
  Stream<List<Assignment>> watchAssignmentsByPerson(String teamMemberId) =>
      _database.watchAssignmentsByPerson(teamMemberId);

  /// Get all assignments
  Future<List<Assignment>> getAllAssignments() async {
    return await _database.getAssignments();
  }

  /// Get assignment by ID
  Future<Assignment?> getAssignmentById(String id) async {
    return await _database.getAssignmentById(id);
  }

  /// Get assignments for a specific event
  /// Returns assignments with populated team member data
  Future<List<Assignment>> getAssignmentsByEvent(String eventId) async {
    return await _database.getAssignmentsByEvent(eventId);
  }

  /// Get assignments for a specific team member
  /// Returns assignments with populated event data
  Future<List<Assignment>> getAssignmentsByPerson(String teamMemberId) async {
    return await _database.getAssignmentsByPerson(teamMemberId);
  }

  /// Get assignments by date range
  Future<List<Assignment>> getAssignmentsByDateRange(
    DateTime start,
    DateTime end,
  ) async {
    return await _database.getAssignmentsByDateRange(start, end);
  }

  /// Get assignments within a time window (optimized for pagination)
  /// First fetches events in the window, then fetches matching assignments
  /// This is more efficient than fetching all assignments when you only need a subset
  Future<List<Assignment>> getAssignmentsInTimeWindow({
    required DateTime windowStart,
    required DateTime windowEnd,
  }) async {
    return await _database.getAssignmentsInTimeWindow(windowStart, windowEnd);
  }

  /// Get all assignments for the given event ids (populated relations).
  Future<List<Assignment>> getAssignmentsByEventIds(List<String> eventIds) {
    return _database.getAssignmentsByEventIds(eventIds);
  }

  /// Watch assignments within a time window in real-time (optimized for pagination)
  /// Returns a stream that emits updated assignment lists for events in the time window
  /// This is more efficient than watching all assignments when you only need a subset
  Stream<List<Assignment>> watchAssignmentsInTimeWindow({
    required DateTime windowStart,
    required DateTime windowEnd,
  }) =>
      _database.watchAssignmentsInTimeWindow(windowStart, windowEnd);

  /// Create a new assignment
  /// Validates FK relationships and checks for conflicts
  Future<void> createAssignment(Assignment assignment) async {
    // Validate that event and team member exist (handled by FirestoreDatabase)
    // Check for conflicts before inserting
    final conflicts = await checkConflicts(assignment);

    if (conflicts.isNotEmpty) {
      throw AssignmentConflictException(
        'Assignment has conflicts',
        conflicts,
      );
    }

    await _database.insertAssignment(assignment);
  }

  /// Create assignment without conflict checking (for imports)
  Future<void> createAssignmentUnchecked(Assignment assignment) async {
    await _database.insertAssignment(assignment);
  }

  /// Create assignment bypassing availability checks (for forced assignments)
  Future<void> createAssignmentWithBypass(Assignment assignment) async {
    await _database.insertAssignment(
      assignment,
      bypassAvailability: true,
    );
  }

  /// Update an existing assignment
  ///
  /// An update that keeps the stored member and event is not a new decision
  /// about who may be placed where, so it is never re-refused on availability
  /// (the rule may have grown stricter since the row was made, and editing
  /// only its notes or label must not be blocked by that). The backend's
  /// `assignment.update` applies the same rule. Qualification and the other
  /// checks still run.
  Future<void> updateAssignment(Assignment assignment) async {
    final stored = await _database.getAssignmentById(assignment.id);
    final unchanged = stored != null &&
        stored.teamMemberId == assignment.teamMemberId &&
        stored.eventId == assignment.eventId;
    final conflicts =
        await checkConflicts(assignment, skipAvailability: unchanged);

    if (conflicts.isNotEmpty) {
      throw AssignmentConflictException(
        'Assignment has conflicts',
        conflicts,
      );
    }

    await _database.updateAssignment(assignment);
  }

  /// Update assignment without conflict checking (for internal operations like slot reassignment)
  ///
  /// "Unchecked" has to hold on the BACKEND too, not just here. The only
  /// callers are the post-quota-reduction compaction loops in
  /// `event_form_modal.dart`, which rewrite nothing but `slotIndex` to close a
  /// gap. Those rows already exist, and one of them may have been
  /// force-assigned on purpose ("שבץ בכל זאת") to a member who is not
  /// available for the event. Omitting `bypassAvailability` left it false, so
  /// `assignment.update` re-ran `memberAvailableForEvent` against that
  /// untouched row and failed the whole reduction with
  /// 'חבר/ת הצוות לא זמין/ה לאירוע זה'.
  Future<void> updateAssignmentUnchecked(Assignment assignment) async {
    await _database.updateAssignment(
      assignment,
      bypassAvailability: true,
    );
  }

  /// Update assignment bypassing availability checks (for forced reassignments)
  Future<void> updateAssignmentWithBypass(Assignment assignment) async {
    await _database.updateAssignment(
      assignment,
      bypassAvailability: true,
    );
  }

  /// Delete an assignment
  Future<void> deleteAssignment(String id) async {
    await _database.deleteAssignment(id);
  }

  /// Delete multiple assignments in a single batch operation
  Future<void> deleteAssignmentsBatch(List<String> assignmentIds) async {
    await _database.deleteAssignmentsBatch(assignmentIds);
  }

  /// Atomically persist a staged batch of staged assignment changes.
  ///
  /// Deliberately does NOT clear `_cachedAssignments` (the live windowed
  /// slot-build snapshot that `getCurrentAssignments()` returns). The
  /// `watchAssignmentsInTimeWindow` stream keeps it fresh and re-emits this
  /// batch's own writes. Clearing it here emptied the cache in the window
  /// between the write and the next stream emit — so the post-save
  /// `RebuildAssignmentSlots` (windowed Path A reads `getCurrentAssignments()`)
  /// rendered an all-empty grid ("0 משובצים") that never recovered once the DB
  /// had settled.
  Future<void> saveAssignmentsBatch({
    required List<Assignment> creates,
    required List<Assignment> updates,
    required List<String> deletes,
    List<EventQuotaBump> eventQuotaBumps = const [],
    List<EventQuotaSet> eventQuotaSets = const [],
  }) async {
    await _database.saveAssignmentsBatch(
      creates: creates,
      updates: updates,
      deletes: deletes,
      eventQuotaBumps: eventQuotaBumps,
      eventQuotaSets: eventQuotaSets,
    );
  }

  /// Check for conflicts in an assignment
  /// Returns list of conflict messages
  ///
  /// With [skipAvailability] only the availability message is skipped; "not
  /// found", qualification, active and duplicate checks still run.
  Future<List<String>> checkConflicts(
    Assignment assignment, {
    bool skipAvailability = false,
  }) async {
    final conflicts = <String>[];

    // Get full assignment data with relations
    final event = await _database.getEventById(assignment.eventId);
    final member = await _database.getTeamMemberById(assignment.teamMemberId);

    if (event == null) {
      conflicts.add('אירוע לא נמצא');
      return conflicts;
    }

    if (member == null) {
      conflicts.add('חבר צוות לא נמצא');
      return conflicts;
    }

    // Check availability conflict for the assignment's own window: its custom
    // hours when it has them, else the event's whole stretch (with time-based
    // detection). Skip for members with allowMultipleAssignments
    final window = assignment.windowIn(event);
    if (!skipAvailability &&
        !member.allowMultipleAssignments &&
        !member.isAvailableForEventWithTime(event, window: window)) {
      final dateRange = _isSameDay(event.startDate, event.endDate)
          ? _formatDate(event.startDate)
          : '${_formatDate(event.startDate)} - ${_formatDate(event.endDate)}';

      if (member.isPermanent) {
        final blockers = member.constraintsBlockingWindow(window);
        final onlyPending = blockers.isNotEmpty &&
            blockers.every((constraint) => constraint.isPending());
        final reason =
            onlyPending ? 'יש הגבלה הממתינה לאישור' : 'יש הגבלה מאושרת';
        conflicts.add('${member.name} לא זמין/ה בתאריכים $dateRange ($reason)');
      } else {
        conflicts.add(
            '${member.name} לא ציין/ה זמינות בתאריכים $dateRange (יש להוסיף זמינות)');
      }
    }

    // Check qualification conflict
    if (!member.canPerformRole(assignment.roleType)) {
      conflicts.add(
        '${member.name} לא מוסמך/ת לתפקיד ${assignment.roleType}', // Use role key instead of Hebrew name
      );
    }

    // Check if member is active
    if (!member.isActive) {
      conflicts.add('${member.name} אינו/ה פעיל/ה');
    }

    // Check for duplicate assignments (same person, same event, same role)
    // Skip for members with allowMultipleAssignments
    if (!member.allowMultipleAssignments) {
      final existingAssignments =
          await getAssignmentsByEvent(assignment.eventId);
      final duplicate = existingAssignments.any(
        (a) =>
            a.id != assignment.id && // Don't check against itself
            a.teamMemberId == assignment.teamMemberId &&
            a.roleType == assignment.roleType,
      );

      if (duplicate) {
        conflicts.add(
          '${member.name} כבר משובץ/ת לתפקיד ${assignment.roleType} באירוע זה', // Use role key instead of Hebrew name
        );
      }
    }

    return conflicts;
  }

  /// Get assignment statistics for an event
  Future<Map<String, AssignmentStats>> getEventAssignmentStats(
    String eventId,
  ) async {
    final event = await _database.getEventById(eventId);
    if (event == null) {
      return {};
    }

    final assignments = await getAssignmentsByEvent(eventId);
    final stats = <String, AssignmentStats>{};

    for (final roleKey in event.requiredRoleKeys) {
      final required = event.roleRequirements[roleKey] ?? 0;
      final assigned = assignments
          .where((a) =>
              a.roleType == roleKey && a.status != AssignmentStatus.declined)
          .length;

      stats[roleKey] = AssignmentStats(
        required: required,
        assigned: assigned,
        remaining: required - assigned,
      );
    }

    return stats;
  }

  /// Get assignments with conflicts
  Future<List<Assignment>> getAssignmentsWithConflicts() async {
    final all = await getAllAssignments();
    final withConflicts = <Assignment>[];

    for (final assignment in all) {
      if (assignment.hasAvailabilityConflict() ||
          assignment.hasQualificationConflict()) {
        withConflicts.add(assignment);
      }
    }

    return withConflicts;
  }

  /// Import assignments in batch (for V1 data import)
  Future<void> importAssignments(List<Assignment> assignments) async {
    await _database.insertAssignmentsBatch(assignments);
  }

  /// Get statistics
  Future<Map<String, int>> getStatistics() async {
    final all = await getAllAssignments();

    return {
      'total': all.length,
      'pending': all.where((a) => a.status == AssignmentStatus.pending).length,
      'confirmed':
          all.where((a) => a.status == AssignmentStatus.confirmed).length,
      'declined':
          all.where((a) => a.status == AssignmentStatus.declined).length,
      'with_conflicts': all
          .where(
            (a) => a.hasAvailabilityConflict() || a.hasQualificationConflict(),
          )
          .length,
    };
  }

  /// Update assignment status
  Future<void> updateAssignmentStatus(
    String id,
    AssignmentStatus status,
  ) async {
    final assignment = await getAssignmentById(id);
    if (assignment == null) {
      throw Exception('Assignment not found: $id');
    }

    final updated = Assignment(
      id: assignment.id,
      eventId: assignment.eventId,
      teamMemberId: assignment.teamMemberId,
      roleType: assignment.roleType,
      slotIndex: assignment.slotIndex,
      status: status,
      notes: assignment.notes,
      semanticLabelId: assignment.semanticLabelId,
      alternativePhoneNumber: assignment.alternativePhoneNumber,
      alternativeContactName: assignment.alternativeContactName,
      customStartAt: assignment.customStartAt,
      customEndAt: assignment.customEndAt,
      createdAt: assignment.createdAt,
      updatedAt: DateTime.now(),
      event: assignment.event,
      teamMember: assignment.teamMember,
      semanticLabel: assignment.semanticLabel,
    );

    await _database.updateAssignment(updated);
  }

  /// Confirm assignment
  Future<void> confirmAssignment(String id) async {
    await updateAssignmentStatus(id, AssignmentStatus.confirmed);
  }

  /// Decline assignment
  Future<void> declineAssignment(String id) async {
    await updateAssignmentStatus(id, AssignmentStatus.declined);
  }

  /// Update assignment notes and related admin metadata
  Future<void> updateAssignmentNotes(String id, String notes,
      {String? alternativePhoneNumber,
      String? alternativeContactName,
      String? semanticLabelId}) async {
    await _database.updateAssignmentMetadata(
      id,
      notes: notes,
      semanticLabelId: semanticLabelId,
      alternativePhoneNumber: alternativePhoneNumber,
      alternativeContactName: alternativeContactName,
    );
  }

  /// Cache current assignments for real-time updates
  void cacheCurrentAssignments(List<Assignment> assignments) {
    _cachedAssignments = assignments;
  }

  /// Clear cached assignments
  void clearCache() {
    _cachedAssignments = [];
  }

  /// Get currently cached assignments
  List<Assignment> getCurrentAssignments() {
    return _cachedAssignments;
  }
}

/// Statistics for a specific role in an event
class AssignmentStats {
  final int required;
  final int assigned;
  final int remaining;

  AssignmentStats({
    required this.required,
    required this.assigned,
    required this.remaining,
  });

  bool get isFilled => remaining == 0;
  bool get isOverfilled => remaining < 0;
  bool get needsMore => remaining > 0;
}

/// Helper method to format date for display
String _formatDate(DateTime date) {
  return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
}

/// Helper method to check if two dates are the same day
bool _isSameDay(DateTime date1, DateTime date2) {
  return date1.year == date2.year &&
      date1.month == date2.month &&
      date1.day == date2.day;
}

/// Exception thrown when assignment has conflicts
class AssignmentConflictException implements Exception {
  final String message;
  final List<String> conflicts;

  AssignmentConflictException(this.message, this.conflicts);

  @override
  String toString() {
    return '$message: ${conflicts.join(', ')}';
  }
}
