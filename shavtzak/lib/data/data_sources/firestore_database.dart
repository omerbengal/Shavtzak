import '../../core/utils/hold_cache_until_server.dart';
import 'dart:async';
import 'dart:developer' as developer;

import 'package:rxdart/rxdart.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../domain/entities/assignment.dart';
import '../../domain/entities/assignment_label.dart';
import '../../domain/entities/category.dart';
import '../../domain/entities/event_item.dart';
import '../../domain/entities/checklist_item.dart';
import '../../domain/entities/custom_hours_resolution.dart';
import '../../domain/entities/event.dart';
import '../../domain/entities/preset.dart';
import '../../domain/entities/role.dart';
import '../../domain/entities/slot_annotation.dart';
import '../../domain/entities/stage.dart';
import '../../domain/entities/task_item.dart';
import '../../domain/entities/team_member.dart';
import '../../core/constants/constraint_status.dart';
import '../../core/constants/calendar_constants.dart';
import '../../core/constants/role_types.dart';
import '../../core/services/backend_api_service.dart';
import '../../core/services/environment_service.dart';
import '../../core/utils/event_sorting.dart';
import '../../core/utils/firestore_snapshot_gate.dart';
import '../models/assignment_model.dart';
import '../models/assignment_label_model.dart';
import '../models/category_model.dart';
import '../models/checklist_item_model.dart';
import '../models/checklist_note_model.dart';
import '../models/event_model.dart';
import '../models/preset_model.dart';
import '../models/role_model.dart';
import '../models/stage_model.dart';
import '../models/task_item_model.dart';
import '../models/team_member_model.dart';
import '../../core/debug/debug_logger.dart';
import '../../core/debug/log_event.dart';
import 'database_interface.dart';
import '../../domain/entities/imported_stage.dart';
import '../../domain/entities/stage_sync_plan.dart';
import '../models/stage_import_model.dart';
import '../models/stage_sync_model.dart';
import '../models/team_task_model.dart';
import '../../domain/entities/task_topic.dart';
import '../../domain/entities/team_task.dart';
import '../../domain/entities/event_attendance.dart';
import '../models/event_attendance_model.dart';
import '../../domain/entities/shamap_change.dart';
import '../models/shamap_change_model.dart';

/// Firestore implementation of DatabaseInterface
class FirestoreDatabase implements DatabaseInterface {
  final FirebaseFirestore _firestore;

  // Lazily created so the database can be constructed in tests with a fake
  // Firestore without touching FirebaseAuth (BackendApiService's ctor reads
  // FirebaseAuth.instance). Production behaviour is unchanged — it is created on
  // the first mutation.
  BackendApiService? _backendApiServiceInstance;
  BackendApiService get _backendApiService =>
      _backendApiServiceInstance ??= BackendApiService();

  // Collection names with environment prefix
  String get _teamMembersCollection {
    return '${EnvironmentService.instance.collectionPrefix}teamMembers';
  }

  String get _eventsCollection {
    return '${EnvironmentService.instance.collectionPrefix}events';
  }

  String get _assignmentsCollection {
    return '${EnvironmentService.instance.collectionPrefix}assignments';
  }

  String get _assignmentLabelsCollection {
    return '${EnvironmentService.instance.collectionPrefix}assignmentLabels';
  }

  String get _tasksCollection {
    return '${EnvironmentService.instance.collectionPrefix}tasks';
  }

  String get _stagesCollection {
    return '${EnvironmentService.instance.collectionPrefix}stages';
  }

  String get _eventAttendanceCollection =>
      '${EnvironmentService.instance.collectionPrefix}eventAttendance';

  String get _shamapChangesCollection =>
      '${EnvironmentService.instance.collectionPrefix}shamapChanges';

  String get _teamTasksCollection {
    return '${EnvironmentService.instance.collectionPrefix}teamTasks';
  }

  String get _calendarSyncCollection {
    return '${EnvironmentService.instance.collectionPrefix}calendar_sync';
  }

  String get _eventCalendarSyncCollection {
    return '${EnvironmentService.instance.collectionPrefix}event_calendar_sync';
  }

  String get _checklistItemsCollection {
    return '${EnvironmentService.instance.collectionPrefix}checklist_items';
  }

  String get _presetsCollection {
    return '${EnvironmentService.instance.collectionPrefix}checklist_presets';
  }

  FirestoreDatabase({
    FirebaseFirestore? firestore,
    BackendApiService? backendApiService,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _backendApiServiceInstance = backendApiService;

  @override
  Future<void> initialize() async {
    // Firestore doesn't require explicit initialization
    // Connection is established automatically
  }

  @override
  Future<void> close() async {
    await _eventsCacheSub?.cancel();
    await _membersCacheSub?.cancel();
    await _labelsCacheSub?.cancel();
  }

  // ===== Live relation cache =====
  // Related entities (events, team members, labels) are held in memory and kept
  // current by long-lived listeners, so relation population is a synchronous
  // in-memory join — NO per-read one-shot `.get()`s (which on this web setup can
  // park ~20-30s and freeze the populating stream). Each backing stream reads
  // the FULL collection (snapshots + orderBy, no where), so the cache is
  // complete: a join never misses a doc a one-shot get would have found.
  bool _relationCacheStarted = false;
  Map<String, Event> _eventsById = const {};
  Map<String, TeamMember> _membersById = const {};
  Map<String, AssignmentLabel> _labelsById = const {};
  StreamSubscription<List<Event>>? _eventsCacheSub;
  StreamSubscription<List<TeamMember>>? _membersCacheSub;
  StreamSubscription<List<AssignmentLabel>>? _labelsCacheSub;
  final Completer<void> _eventsCacheReady = Completer<void>();
  final Completer<void> _membersCacheReady = Completer<void>();
  final Completer<void> _labelsCacheReady = Completer<void>();

  /// Start the relation-cache listeners once. Each updates its map on every
  /// emit (stays live) and completes its `ready` Completer on the first emit
  /// (or on error, so population never hangs waiting on a dead stream).
  void _startRelationCache() {
    if (_relationCacheStarted) return;
    _relationCacheStarted = true;

    void markReady(Completer<void> c) {
      if (!c.isCompleted) c.complete();
    }

    _eventsCacheSub = watchEvents().listen(
      (events) {
        _eventsById = {for (final e in events) e.id: e};
        _logDb(LogEventType.dbStreamEmit, 'relationCache:events',
            {'count': _eventsById.length});
        markReady(_eventsCacheReady);
      },
      onError: (_) => markReady(_eventsCacheReady),
    );
    _membersCacheSub = watchTeamMembers().listen(
      (members) {
        _membersById = {for (final m in members) m.id: m};
        _logDb(LogEventType.dbStreamEmit, 'relationCache:members',
            {'count': _membersById.length});
        markReady(_membersCacheReady);
      },
      onError: (_) => markReady(_membersCacheReady),
    );
    _labelsCacheSub = watchAssignmentLabels().listen(
      (labels) {
        _labelsById = {for (final l in labels) l.id: l};
        _logDb(LogEventType.dbStreamEmit, 'relationCache:labels',
            {'count': _labelsById.length});
        markReady(_labelsCacheReady);
      },
      onError: (_) => markReady(_labelsCacheReady),
    );
  }

  /// Finer-grained DB tracing for things the [LoggingDatabase] wrapper cannot
  /// see because they happen INSIDE this class — the raw snapshot arriving in a
  /// stream's asyncMap (`*:raw`, before relation population), the live relation
  /// cache's emits (`relationCache:*`), and any unresolved relation
  /// (`populate:cacheMiss`).
  void _logDb(
    LogEventType type,
    String op,
    Map<String, Object?> ctx, [
    Duration? duration,
  ]) {
    DebugLogger.instance.record(LogEvent(
      timestamp: DateTime.now().toUtc(),
      type: type,
      name: op,
      context: ctx,
      duration: duration,
    ));
  }

  Future<Map<String, dynamic>> _invokeMutation(
    String operation, {
    Map<String, dynamic>? payload,
  }) async {
    try {
      return await _backendApiService.mutate(
        operation,
        payload: payload,
      );
    } catch (e) {
      throw DatabaseException('Failed backend mutation $operation: $e');
    }
  }

  Map<String, dynamic> _teamMemberEntityToMap(TeamMember member) {
    return TeamMemberModel.fromEntity(member).toJson();
  }

  Map<String, dynamic> _eventEntityToMap(Event event) {
    return EventModel.fromEntity(event).toJson();
  }

  Map<String, dynamic> _assignmentEntityToMap(Assignment assignment) {
    return AssignmentModel.fromEntity(assignment).toJson();
  }

  Map<String, dynamic> _assignmentLabelEntityToMap(AssignmentLabel label) {
    return AssignmentLabelModel.fromEntity(label).toJson();
  }

  Map<String, dynamic> _constraintEntityToMap(DateConstraint constraint) {
    return DateConstraintModel.fromEntity(constraint).toJson();
  }

  Map<String, dynamic> _checklistItemEntityToMap(ChecklistItem item) {
    return {
      'id': item.id,
      'eventId': item.eventId,
      'name': item.name,
      'responsibleId': item.responsibleId,
      'notes': item.notes.map(ChecklistNoteModel.toMap).toList(),
      'ccIds': item.ccIds,
      'status': item.status,
      'createdAt': item.createdAt.toIso8601String(),
      'updatedAt': item.updatedAt.toIso8601String(),
      'statusLastUpdatedAt': item.statusLastUpdatedAt.toIso8601String(),
      'createdByAdminId': item.createdByAdminId,
    };
  }

  Map<String, dynamic> _presetEntityToMap(Preset preset) {
    return {
      'id': preset.id,
      'name': preset.name,
      'items': preset.items
          .map((item) => {
                'name': item.name,
                'responsibleId': item.responsibleId,
                'ccIds': item.ccIds,
                'adminNote': item.adminNote,
              })
          .toList(),
      'createdAt': preset.createdAt.toIso8601String(),
      'updatedAt': preset.updatedAt.toIso8601String(),
    };
  }

  Map<String, dynamic> _roleEntityToMap(Role role) {
    return RoleModel.fromEntity(role).toJson();
  }

  Map<String, dynamic> _categoryEntityToMap(Category category) {
    return CategoryModel.fromEntity(category).toJson();
  }

  // ========== Team Members ==========

  @override
  Future<List<TeamMember>> getTeamMembers() async {
    try {
      final snapshot = await _firestore
          .collection(_teamMembersCollection)
          .orderBy('name')
          .get();

      final teamMembers = snapshot.docs
          .map((doc) => TeamMemberModel.fromFirestore(doc).toEntity())
          .toList();

      return teamMembers;
    } catch (e) {
      throw DatabaseException('Failed to get team members: $e');
    }
  }

  /// Watch team members in real-time
  @override
  Stream<List<TeamMember>> watchTeamMembers() {
    return _firestore
        .collection(_teamMembersCollection)
        .orderBy('name')
        .snapshots()
        .map((snapshot) {
      // Diagnostic: cache vs server for this relation-cache source (see
      // watchAssignmentsByPerson:raw note on the ~30s first-paint park).
      _logDb(LogEventType.dbStreamEmit, 'watchTeamMembers:meta', {
        'count': snapshot.docs.length,
        'isFromCache': snapshot.metadata.isFromCache,
      });
      return snapshot.docs
          .map((doc) => TeamMemberModel.fromFirestore(doc).toEntity())
          .toList();
    });
  }

  @override
  Future<TeamMember?> getTeamMemberById(String id) async {
    try {
      final doc =
          await _firestore.collection(_teamMembersCollection).doc(id).get();

      if (!doc.exists) return null;

      return TeamMemberModel.fromFirestore(doc).toEntity();
    } catch (e) {
      throw DatabaseException('Failed to get team member: $e');
    }
  }

  @override
  Future<TeamMember?> getTeamMemberByUniqueKey(String uniqueKey) async {
    try {
      final snapshot = await _firestore
          .collection(_teamMembersCollection)
          .where('uniqueKey', isEqualTo: uniqueKey)
          .limit(1)
          .get();

      if (snapshot.docs.isEmpty) return null;

      return TeamMemberModel.fromFirestore(snapshot.docs.first).toEntity();
    } catch (e) {
      throw DatabaseException('Failed to get team member by unique key: $e');
    }
  }

  @override
  Future<void> insertTeamMember(TeamMember member) async {
    try {
      await _invokeMutation(
        'teamMember.insert',
        payload: {'member': _teamMemberEntityToMap(member)},
      );
    } catch (e) {
      throw DatabaseException('Failed to insert team member: $e');
    }
  }

  @override
  Future<void> updateTeamMember(TeamMember member) async {
    try {
      await _invokeMutation(
        'teamMember.update',
        payload: {'member': _teamMemberEntityToMap(member)},
      );
    } catch (e) {
      throw DatabaseException('Failed to update team member: $e');
    }
  }

  @override
  Future<void> updateTeamMemberPasscode(
      String id, String passcode, int length) async {
    try {
      await _invokeMutation(
        'teamMember.updatePasscode',
        payload: {
          'memberId': id,
          'passcode': passcode,
          'length': length,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to update team member passcode: $e');
    }
  }

  @override
  Future<void> clearTeamMemberPasscode(String id) async {
    try {
      await _invokeMutation(
        'teamMember.clearPasscode',
        payload: {'memberId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to clear team member passcode: $e');
    }
  }

  @override
  Future<String> ensureCalendarFeedToken(String id) async {
    try {
      final result = await _invokeMutation(
        'teamMember.ensureCalendarFeedToken',
        payload: {'memberId': id},
      );
      final token = result['token'] as String?;
      if (token == null || token.isEmpty) {
        throw DatabaseException('Backend returned no calendar feed token');
      }
      return token;
    } catch (e) {
      throw DatabaseException('Failed to ensure calendar feed token: $e');
    }
  }

  @override
  Future<String> rotateCalendarFeedToken(String id) async {
    try {
      final result = await _invokeMutation(
        'teamMember.rotateCalendarFeedToken',
        payload: {'memberId': id},
      );
      final token = result['token'] as String?;
      if (token == null || token.isEmpty) {
        throw DatabaseException('Backend returned no calendar feed token');
      }
      return token;
    } catch (e) {
      throw DatabaseException('Failed to rotate calendar feed token: $e');
    }
  }

  @override
  Future<void> updateConstraintStatus(
    String teamMemberIdOrConstraintId,
    int? constraintIndex,
    ConstraintStatus newStatus, {
    String? note,
    bool? wasAutoRejectedFromCalendar,
  }) async {
    try {
      await _invokeMutation(
        'constraint.updateStatus',
        payload: {
          'teamMemberIdOrConstraintId': teamMemberIdOrConstraintId,
          'constraintIndex': constraintIndex,
          'newStatus': newStatus.name,
          if (note != null) 'note': note,
          if (wasAutoRejectedFromCalendar != null)
            'wasAutoRejectedFromCalendar': wasAutoRejectedFromCalendar,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to update constraint status: $e');
    }
  }

  @override
  Future<void> addConstraint(
    String teamMemberId,
    DateConstraint newConstraint,
  ) async {
    try {
      await _invokeMutation(
        'constraint.add',
        payload: {
          'teamMemberId': teamMemberId,
          'constraint': _constraintEntityToMap(newConstraint),
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to add constraint: $e');
    }
  }

  @override
  Future<void> editConstraintById(
    String teamMemberId,
    String constraintId,
    DateConstraint updatedConstraint,
  ) async {
    try {
      await _invokeMutation(
        'constraint.edit',
        payload: {
          'teamMemberId': teamMemberId,
          'constraintId': constraintId,
          'constraint': _constraintEntityToMap(updatedConstraint),
        },
      );
    } catch (e) {
      if (e is DatabaseException) rethrow;
      throw DatabaseException('Failed to edit constraint: $e');
    }
  }

  @override
  Future<DateConstraint?> removeConstraintById(
    String teamMemberId,
    String constraintId,
  ) async {
    try {
      final doc = await _firestore
          .collection(_teamMembersCollection)
          .doc(teamMemberId)
          .get();

      if (!doc.exists) {
        throw DatabaseException('Team member not found: $teamMemberId');
      }

      final data = doc.data() as Map<String, dynamic>;
      final constraints = (data['constraints'] as List<dynamic>?) ?? [];

      // Find the constraint by ID
      final constraintIndex = constraints.indexWhere(
        (c) => c['id'] == constraintId,
      );

      if (constraintIndex == -1) {
        return null; // Constraint already removed (idempotent)
      }

      // Parse the constraint before removing so we can return it
      final removedConstraintData =
          constraints[constraintIndex] as Map<String, dynamic>;
      final removedConstraint =
          DateConstraintModel.fromJson(removedConstraintData).toEntity();
      await _invokeMutation(
        'constraint.remove',
        payload: {
          'teamMemberId': teamMemberId,
          'constraintId': constraintId,
        },
      );

      return removedConstraint;
    } catch (e) {
      if (e is DatabaseException) rethrow;
      throw DatabaseException('Failed to remove constraint: $e');
    }
  }

  @override
  Future<void> deleteTeamMember(String id) async {
    try {
      await _invokeMutation(
        'teamMember.delete',
        payload: {'memberId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete team member: $e');
    }
  }

  @override
  Future<void> insertTeamMembersBatch(List<TeamMember> members) async {
    try {
      await _invokeMutation(
        'teamMember.insertBatch',
        payload: {
          'members': members.map(_teamMemberEntityToMap).toList(),
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to insert team members batch: $e');
    }
  }

  // ========== Events ==========

  /// Watch events in real-time
  @override
  Stream<List<Event>> watchEvents() {
    return _firestore
        .collection(_eventsCollection)
        .orderBy('startDate', descending: true)
        // includeMetadataChanges so the cache->server transition is delivered:
        // for a genuinely-empty collection the empty *server* snapshot is a
        // metadata-only change (same empty doc set), which the default
        // .snapshots() would suppress — leaving the gate below with nothing to
        // forward and hanging every consumer (incl. the relation cache).
        .snapshots(includeMetadataChanges: true)
        .where((snapshot) => shouldEmitFirestoreSnapshot(
              isFromCache: snapshot.metadata.isFromCache,
              isEmpty: snapshot.docs.isEmpty,
            ))
        .map((snapshot) {
      // Diagnostic: is this relation-cache source served locally or from the
      // server? A cold source's first server snapshot is where the ~30s park
      // hides (see watchAssignmentsByPerson:raw note).
      _logDb(LogEventType.dbStreamEmit, 'watchEvents:meta', {
        'count': snapshot.docs.length,
        'isFromCache': snapshot.metadata.isFromCache,
      });
      final events = snapshot.docs
          .map((doc) => EventModel.fromFirestore(doc).toEntity())
          .toList();
      events.sort(compareEventsChronologicallyDescending);
      return events;
    });
  }

  @override
  Future<List<Event>> getEvents() async {
    try {
      final snapshot = await _firestore
          .collection(_eventsCollection)
          .orderBy('startDate', descending: true)
          .get();

      final events = snapshot.docs
          .map((doc) => EventModel.fromFirestore(doc).toEntity())
          .toList();
      events.sort(compareEventsChronologicallyDescending);
      return events;
    } catch (e) {
      throw DatabaseException('Failed to get events: $e');
    }
  }

  @override
  Future<Event?> getEventById(String id) async {
    try {
      final doc = await _firestore.collection(_eventsCollection).doc(id).get();

      if (!doc.exists) return null;

      return EventModel.fromFirestore(doc).toEntity();
    } catch (e) {
      throw DatabaseException('Failed to get event: $e');
    }
  }

  @override
  Future<void> insertEvent(Event event) async {
    try {
      await _invokeMutation(
        'event.insert',
        payload: {'event': _eventEntityToMap(event)},
      );
    } catch (e) {
      throw DatabaseException('Failed to insert event: $e');
    }
  }

  @override
  Future<void> updateEvent(
    Event event, {
    List<CustomHoursResolution> customHoursResolutions = const [],
  }) async {
    try {
      await _invokeMutation(
        'event.update',
        payload: {
          'event': _eventEntityToMap(event),
          // Only when there are some: a save that moves nothing sends exactly
          // what it sent before hours existed.
          if (customHoursResolutions.isNotEmpty)
            'customHoursResolutions':
                customHoursResolutions.map((r) => r.toJson()).toList(),
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to update event: $e');
    }
  }

  @override
  Future<void> updateEventSlotAnnotation(
    String eventId,
    String key,
    SlotAnnotation? value, {
    String? staleKey,
  }) async {
    try {
      await _invokeMutation(
        'event.updateSlotAnnotation',
        payload: {
          'eventId': eventId,
          'key': key,
          'note': value?.note ?? '',
          'labelId': value?.labelId,
          'staleKey': staleKey,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to update slot annotation: $e');
    }
  }

  @override
  Future<void> deleteEvent(String id) async {
    try {
      await _invokeMutation(
        'event.delete',
        payload: {'eventId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete event: $e');
    }
  }

  @override
  Future<List<Event>> getUpcomingEvents() async {
    try {
      final now = Timestamp.now();
      final snapshot = await _firestore
          .collection(_eventsCollection)
          .where('startDate', isGreaterThan: now)
          .orderBy('startDate')
          .get();

      final events = snapshot.docs
          .map((doc) => EventModel.fromFirestore(doc).toEntity())
          .toList();
      events.sort(compareEventsChronologically);
      return events;
    } catch (e) {
      throw DatabaseException('Failed to get upcoming events: $e');
    }
  }

  @override
  Future<List<Event>> getEventsByDateRange(DateTime start, DateTime end) async {
    try {
      final startTimestamp = Timestamp.fromDate(start);
      final endTimestamp = Timestamp.fromDate(end);

      final snapshot = await _firestore
          .collection(_eventsCollection)
          .where('startDate', isGreaterThanOrEqualTo: startTimestamp)
          .where('startDate', isLessThanOrEqualTo: endTimestamp)
          .orderBy('startDate')
          .get();

      final events = snapshot.docs
          .map((doc) => EventModel.fromFirestore(doc).toEntity())
          .toList();
      events.sort(compareEventsChronologically);
      return events;
    } catch (e) {
      throw DatabaseException('Failed to get events by date range: $e');
    }
  }

  @override
  Future<List<Event>> getEventsBeforeDate(DateTime cursor,
      {required int limit}) async {
    try {
      final cursorTimestamp = Timestamp.fromDate(cursor);
      final snapshot = await _firestore
          .collection(_eventsCollection)
          .where('startDate', isLessThan: cursorTimestamp)
          .orderBy('startDate', descending: true)
          .limit(limit)
          .get();

      final events = snapshot.docs
          .map((doc) => EventModel.fromFirestore(doc).toEntity())
          .toList();
      // Newest-of-the-older first so the caller can append them below the window.
      events.sort(compareEventsChronologicallyDescending);
      return events;
    } catch (e) {
      throw DatabaseException('Failed to get events before date: $e');
    }
  }

  @override
  Stream<List<Event>> watchEventsByDateRange(DateTime start, DateTime end) {
    final startTimestamp = Timestamp.fromDate(start);
    final endTimestamp = Timestamp.fromDate(end);

    return _firestore
        .collection(_eventsCollection)
        .where('startDate', isGreaterThanOrEqualTo: startTimestamp)
        .where('startDate', isLessThanOrEqualTo: endTimestamp)
        .orderBy('startDate')
        .snapshots()
        .map((snapshot) {
      final events = snapshot.docs
          .map((doc) => EventModel.fromFirestore(doc).toEntity())
          .toList();
      events.sort(compareEventsChronologically);
      return events;
    });
  }

  @override
  Future<void> insertEventsBatch(List<Event> events) async {
    try {
      await _invokeMutation(
        'event.insertBatch',
        payload: {
          'events': events.map(_eventEntityToMap).toList(),
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to insert events batch: $e');
    }
  }

  @override
  Future<bool> isDuplicateEvent(String name, DateTime startDate,
      {String? excludeEventId}) async {
    try {
      // Normalize the date to midnight for comparison
      final normalizedDate =
          DateTime(startDate.year, startDate.month, startDate.day);
      final startOfDay = Timestamp.fromDate(normalizedDate);
      final endOfDay =
          Timestamp.fromDate(normalizedDate.add(const Duration(days: 1)));

      // Query by the day-range on `startDate` only, then match `name` in
      // memory. A single-field range is served by Firestore's automatic
      // single-field index, so this needs no composite index.
      //
      // The previous query also filtered `name` server-side
      // (.where('name', isEqualTo: name)), pairing an equality filter with a
      // range filter on a *different* field. Firestore can only serve that from
      // a composite (name, startDate) index, which this project never created —
      // so the query threw FAILED_PRECONDITION on every save. Both createEvent
      // and updateEvent catch and swallow that error ("continue if the
      // duplicate check fails"), which silently disabled duplicate detection.
      // A single day holds very few events, so filtering the name here is cheap.
      final snapshot = await _firestore
          .collection(_eventsCollection)
          .where('startDate', isGreaterThanOrEqualTo: startOfDay)
          .where('startDate', isLessThan: endOfDay)
          .get();

      return snapshot.docs.any((doc) {
        // Editing an event is not a self-collision.
        if (excludeEventId != null && doc.id == excludeEventId) return false;
        return (doc.data()['name'] as String?) == name;
      });
    } catch (e) {
      throw DatabaseException('Failed to check for duplicate event: $e');
    }
  }

  // ========== Assignments ==========

  /// Watch all assignments in real-time
  @override
  Stream<List<Assignment>> watchAssignments() {
    // NOTE: intentionally NOT gated with shouldEmitFirestoreSnapshot. The gate
    // is only applied to watchEvents, whose consumers (EventBloc, relation
    // cache) tolerate/recover from a suppressed cold-empty snapshot. AssignmentBloc
    // consumes this stream with no watchdog, so gating here could leave it stuck
    // on AssignmentLoading instead of resolving to AssignmentsEmpty.
    return _firestore
        .collection(_assignmentsCollection)
        .snapshots()
        .asyncMap((snapshot) async {
      final assignments = snapshot.docs
          .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
          .toList();

      // Populate relations
      return await _populateAssignmentRelations(assignments);
    });
  }

  /// Watch assignments for a specific event in real-time
  @override
  Stream<List<Assignment>> watchAssignmentsByEvent(String eventId) {
    // A first answer from this device's cache is usually partial (a member's
    // device holds mostly their own assignments): hold it until the server
    // confirms, so the list never flashes "only you" before the real one.
    return holdCacheUntilServer<QuerySnapshot<Map<String, dynamic>>>(
      _firestore
          .collection(_assignmentsCollection)
          .where('eventId', isEqualTo: eventId)
          .snapshots(includeMetadataChanges: true),
      isFromCache: (snapshot) => snapshot.metadata.isFromCache,
      isMetadataOnly: (snapshot) => snapshot.docChanges.isEmpty,
    ).asyncMap((snapshot) async {
      // Raw snapshot arrived, BEFORE populate. Distinguishes "listen target
      // wedged" (this never logs) from "populate get hung" (this logs but the
      // wrapper's DB_STREAM_EMIT never does).
      _logDb(LogEventType.dbStreamEmit, 'watchAssignmentsByEvent:raw', {
        'collection': 'assignments',
        'eventId': eventId,
        'count': snapshot.docs.length,
      });
      final assignments = snapshot.docs
          .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
          .toList();

      return await _populateAssignmentRelations(assignments);
    });
  }

  @override
  Stream<List<String>> watchAssignedMemberIds(String eventId) {
    return _firestore
        .collection(_assignmentsCollection)
        .where('eventId', isEqualTo: eventId)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs
          .map((doc) => doc.data()['teamMemberId'])
          .whereType<String>()
          .toSet()
          .toList();
    });
  }

  /// Watch assignments for a specific team member in real-time
  @override
  Stream<List<Assignment>> watchAssignmentsByPerson(String teamMemberId) {
    return _firestore
        .collection(_assignmentsCollection)
        .where('teamMemberId', isEqualTo: teamMemberId)
        .snapshots()
        .asyncMap((snapshot) async {
      _logDb(LogEventType.dbStreamEmit, 'watchAssignmentsByPerson:raw', {
        'collection': 'assignments',
        'teamMemberId': teamMemberId,
        'count': snapshot.docs.length,
        // Diagnostic: distinguish a local cache hit from a server round-trip.
        // A ~30s park on a first paint is the server round-trip stalling; the
        // cached reads that mask it show isFromCache:true.
        'isFromCache': snapshot.metadata.isFromCache,
      });
      final assignments = snapshot.docs
          .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
          .toList();

      return await _populateAssignmentRelations(assignments);
    });
  }

  @override
  Future<List<Assignment>> getAssignments() async {
    try {
      final snapshot =
          await _firestore.collection(_assignmentsCollection).get();

      final assignments = snapshot.docs
          .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
          .toList();

      // Populate relations
      return await _populateAssignmentRelations(assignments);
    } catch (e) {
      throw DatabaseException('Failed to get assignments: $e');
    }
  }

  @override
  Future<Assignment?> getAssignmentById(String id) async {
    try {
      final doc =
          await _firestore.collection(_assignmentsCollection).doc(id).get();

      if (!doc.exists) return null;

      final assignment = AssignmentModel.fromFirestore(doc).toEntity();

      // Populate relations
      final populated = await _populateAssignmentRelations([assignment]);
      return populated.firstOrNull;
    } catch (e) {
      throw DatabaseException('Failed to get assignment: $e');
    }
  }

  @override
  Future<List<Assignment>> getAssignmentsByEvent(String eventId) async {
    try {
      final snapshot = await _firestore
          .collection(_assignmentsCollection)
          .where('eventId', isEqualTo: eventId)
          .get();

      final assignments = snapshot.docs
          .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
          .toList();

      return await _populateAssignmentRelations(assignments);
    } catch (e) {
      throw DatabaseException('Failed to get assignments by event: $e');
    }
  }

  @override
  Future<List<Assignment>> getAssignmentsByPerson(String teamMemberId) async {
    try {
      final snapshot = await _firestore
          .collection(_assignmentsCollection)
          .where('teamMemberId', isEqualTo: teamMemberId)
          .get();

      final assignments = snapshot.docs
          .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
          .toList();

      return await _populateAssignmentRelations(assignments);
    } catch (e) {
      throw DatabaseException('Failed to get assignments by person: $e');
    }
  }

  @override
  Future<List<Assignment>> getAssignmentsByDateRange(
    DateTime start,
    DateTime end,
  ) async {
    try {
      // First get all events in the date range
      final events = await getEventsByDateRange(start, end);
      final eventIds = events.map((e) => e.id).toList();

      if (eventIds.isEmpty) return [];

      // Then get assignments for those events
      final snapshot = await _firestore
          .collection(_assignmentsCollection)
          .where('eventId', whereIn: eventIds)
          .get();

      final assignments = snapshot.docs
          .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
          .toList();

      return await _populateAssignmentRelations(assignments);
    } catch (e) {
      throw DatabaseException('Failed to get assignments by date range: $e');
    }
  }

  @override
  Future<List<Assignment>> getAssignmentsInTimeWindow(
    DateTime windowStart,
    DateTime windowEnd,
  ) async {
    try {
      // Step 1: Get events in the time window
      final events = await getEventsByDateRange(windowStart, windowEnd);
      if (events.isEmpty) return [];

      final eventIds = events.map((e) => e.id).toList();

      // Step 2: Batch fetch assignments (Firestore limits whereIn to 30 items)
      final assignments = <Assignment>[];
      for (int i = 0; i < eventIds.length; i += 30) {
        final chunk = eventIds.skip(i).take(30).toList();
        final snapshot = await _firestore
            .collection(_assignmentsCollection)
            .where('eventId', whereIn: chunk)
            .get();

        final chunkAssignments = snapshot.docs
            .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
            .toList();

        assignments.addAll(chunkAssignments);
      }

      // Step 3: Populate relations using optimized batch method
      return await _populateAssignmentRelations(assignments);
    } catch (e) {
      throw DatabaseException('Failed to get assignments in time window: $e');
    }
  }

  @override
  Future<List<Assignment>> getAssignmentsByEventIds(
      List<String> eventIds) async {
    try {
      if (eventIds.isEmpty) return [];
      final assignments = <Assignment>[];
      for (int i = 0; i < eventIds.length; i += 30) {
        final chunk = eventIds.skip(i).take(30).toList();
        final snapshot = await _firestore
            .collection(_assignmentsCollection)
            .where('eventId', whereIn: chunk)
            .get();
        assignments.addAll(snapshot.docs
            .map((doc) => AssignmentModel.fromFirestore(doc).toEntity()));
      }
      return await _populateAssignmentRelations(assignments);
    } catch (e) {
      throw DatabaseException('Failed to get assignments by event ids: $e');
    }
  }

  @override
  Stream<List<Assignment>> watchAssignmentsInTimeWindow(
    DateTime windowStart,
    DateTime windowEnd,
  ) {
    // Follows the window's events LIVE rather than reading their ids once:
    // with a frozen id set, an event created (or moved into the window) after
    // subscribing never had its assignments streamed, so a saved event kept
    // showing empty slots and a re-entry was rejected as a duplicate.
    //
    // Assignments are listened to in `whereIn` chunks of at most 30 event ids.
    // A new id gets a new chunk; existing chunks are left alone (no re-listen,
    // no flash of missing rows); a chunk whose events have all left the
    // window is cancelled, and rows of events no longer in it are filtered out.
    late final StreamController<List<Assignment>> controller;
    StreamSubscription<List<Event>>? eventsSubscription;
    final chunkSubscriptions = <List<String>, StreamSubscription>{};
    final latestByChunk = <List<String>, List<Assignment>>{};
    var windowEventIds = <String>{};

    void addError(Object error) {
      if (!controller.isClosed) {
        controller.addError(
          DatabaseException(
              'Failed to watch assignments in time window: $error'),
        );
      }
    }

    // Emits every chunk that has delivered so far -- not waiting for all of
    // them, so the first paint comes from the first chunk.
    void emitCombined() {
      if (controller.isClosed) return;
      controller.add([
        for (final rows in latestByChunk.values)
          ...rows.where((a) => windowEventIds.contains(a.eventId)),
      ]);
    }

    void listenToChunk(List<String> chunk) {
      chunkSubscriptions[chunk] = _firestore
          .collection(_assignmentsCollection)
          .where('eventId', whereIn: chunk)
          .snapshots()
          .asyncMap((snapshot) async {
        final assignments = snapshot.docs
            .map((doc) => AssignmentModel.fromFirestore(doc).toEntity())
            .toList();
        return _populateAssignmentRelations(assignments);
      }).listen(
        (rows) {
          if (!chunkSubscriptions.containsKey(chunk)) return;
          latestByChunk[chunk] = rows;
          emitCombined();
        },
        onError: addError,
      );
    }

    void onWindowEvents(List<Event> events) {
      windowEventIds = events.map((e) => e.id).toSet();

      for (final chunk in chunkSubscriptions.keys.toList()) {
        if (!chunk.any(windowEventIds.contains)) {
          chunkSubscriptions.remove(chunk)!.cancel();
          latestByChunk.remove(chunk);
        }
      }

      final listened = {for (final chunk in chunkSubscriptions.keys) ...chunk};
      final newIds =
          windowEventIds.where((id) => !listened.contains(id)).toList();
      for (int i = 0; i < newIds.length; i += 30) {
        listenToChunk(newIds.skip(i).take(30).toList());
      }

      // A new chunk emits once it delivers; otherwise emit now, so an empty
      // window still paints and a shrunk one drops the rows that left it.
      if (newIds.isEmpty) emitCombined();
    }

    controller = StreamController<List<Assignment>>(
      onListen: () {
        eventsSubscription = watchEventsByDateRange(windowStart, windowEnd)
            .listen(onWindowEvents, onError: addError);
      },
      onCancel: () async {
        await eventsSubscription?.cancel();
        for (final subscription in chunkSubscriptions.values) {
          await subscription.cancel();
        }
        chunkSubscriptions.clear();
        latestByChunk.clear();
      },
    );

    return controller.stream;
  }

  @override
  Future<void> insertAssignment(
    Assignment assignment, {
    bool bypassAvailability = false,
  }) async {
    try {
      await _invokeMutation(
        'assignment.insert',
        payload: {
          'assignment': _assignmentEntityToMap(assignment),
          if (bypassAvailability) 'bypassAvailability': true,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to insert assignment: $e');
    }
  }

  @override
  Future<void> updateAssignment(
    Assignment assignment, {
    bool bypassAvailability = false,
  }) async {
    try {
      await _invokeMutation(
        'assignment.update',
        payload: {
          'assignment': _assignmentEntityToMap(assignment),
          if (bypassAvailability) 'bypassAvailability': true,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to update assignment: $e');
    }
  }

  @override
  Future<void> updateAssignmentMetadata(
    String assignmentId, {
    required String notes,
    String? semanticLabelId,
    String? alternativePhoneNumber,
    String? alternativeContactName,
  }) async {
    try {
      await _invokeMutation(
        'assignment.updateMetadata',
        payload: {
          'assignmentId': assignmentId,
          'notes': notes,
          'semanticLabelId': semanticLabelId,
          'alternativePhoneNumber': alternativePhoneNumber,
          'alternativeContactName': alternativeContactName,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to update assignment metadata: $e');
    }
  }

  @override
  Future<void> deleteAssignment(String id) async {
    try {
      await _invokeMutation(
        'assignment.delete',
        payload: {'assignmentId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete assignment: $e');
    }
  }

  @override
  Future<void> deleteAssignmentsByEvent(String eventId) async {
    try {
      await _invokeMutation(
        'assignment.deleteByEvent',
        payload: {'eventId': eventId},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete assignments by event: $e');
    }
  }

  @override
  Future<void> deleteAssignmentsByPerson(String teamMemberId) async {
    try {
      await _invokeMutation(
        'assignment.deleteByPerson',
        payload: {'teamMemberId': teamMemberId},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete assignments by person: $e');
    }
  }

  @override
  Future<void> deleteAssignmentsBatch(List<String> assignmentIds) async {
    try {
      if (assignmentIds.isEmpty) return;
      await _invokeMutation(
        'assignment.deleteBatch',
        payload: {'assignmentIds': assignmentIds},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete assignments batch: $e');
    }
  }

  @override
  Future<void> insertAssignmentsBatch(
    List<Assignment> assignments, {
    bool bypassAvailability = false,
  }) async {
    try {
      await _invokeMutation(
        'assignment.insertBatch',
        payload: {
          'assignments': assignments.map(_assignmentEntityToMap).toList(),
          if (bypassAvailability) 'bypassAvailability': true,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to insert assignments batch: $e');
    }
  }

  @override
  Future<void> saveAssignmentsBatch({
    required List<Assignment> creates,
    required List<Assignment> updates,
    required List<String> deletes,
    List<EventQuotaBump> eventQuotaBumps = const [],
    List<EventQuotaSet> eventQuotaSets = const [],
  }) async {
    if (creates.isEmpty &&
        updates.isEmpty &&
        deletes.isEmpty &&
        eventQuotaBumps.isEmpty &&
        eventQuotaSets.isEmpty) {
      return;
    }
    try {
      await _invokeMutation(
        'assignment.saveBatch',
        payload: {
          'creates': creates.map(_assignmentEntityToMap).toList(),
          'updates': updates.map(_assignmentEntityToMap).toList(),
          'deletes': deletes,
          'eventQuotaBumps': eventQuotaBumps
              .map((b) => {
                    'eventId': b.eventId,
                    'roleType': b.roleType,
                    'count': b.count,
                  })
              .toList(),
          'eventQuotaSets': eventQuotaSets
              .map((s) => {
                    'eventId': s.eventId,
                    'roleType': s.roleType,
                    'target': s.target,
                    'expected': s.expected,
                  })
              .toList(),
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to save assignments batch: $e');
    }
  }

  // ========== Assignment Labels ==========

  @override
  Future<List<AssignmentLabel>> getAssignmentLabels() async {
    try {
      final snapshot = await _firestore
          .collection(_assignmentLabelsCollection)
          .orderBy('sortOrder')
          .get();

      return snapshot.docs
          .map((doc) => AssignmentLabelModel.fromFirestore(doc).toEntity())
          .toList();
    } catch (e) {
      throw DatabaseException('Failed to get assignment labels: $e');
    }
  }

  @override
  Future<void> insertAssignmentLabel(AssignmentLabel label) async {
    try {
      await _invokeMutation(
        'assignmentLabel.insert',
        payload: {'label': _assignmentLabelEntityToMap(label)},
      );
    } catch (e) {
      throw DatabaseException('Failed to insert assignment label: $e');
    }
  }

  @override
  Future<void> updateAssignmentLabel(AssignmentLabel label) async {
    try {
      await _invokeMutation(
        'assignmentLabel.update',
        payload: {'label': _assignmentLabelEntityToMap(label)},
      );
    } catch (e) {
      throw DatabaseException('Failed to update assignment label: $e');
    }
  }

  @override
  Future<void> archiveAssignmentLabel(String id) async {
    try {
      await _invokeMutation(
        'assignmentLabel.archive',
        payload: {'labelId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to archive assignment label: $e');
    }
  }

  @override
  Future<void> restoreAssignmentLabel(String id) async {
    try {
      await _invokeMutation(
        'assignmentLabel.restore',
        payload: {'labelId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to restore assignment label: $e');
    }
  }

  @override
  Future<void> deleteAssignmentLabel(String id) async {
    try {
      await _invokeMutation(
        'assignmentLabel.delete',
        payload: {'labelId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete assignment label: $e');
    }
  }

  @override
  Future<void> updateAssignmentLabelsSortOrder(
    Map<String, int> labelIdToSortOrder,
  ) async {
    try {
      await _invokeMutation(
        'assignmentLabel.reorder',
        payload: {'labelIdToSortOrder': labelIdToSortOrder},
      );
    } catch (e) {
      throw DatabaseException(
        'Failed to update assignment labels sort order: $e',
      );
    }
  }

  @override
  Stream<List<AssignmentLabel>> watchAssignmentLabels() {
    return _firestore
        .collection(_assignmentLabelsCollection)
        .orderBy('sortOrder')
        .snapshots()
        .map((snapshot) {
      // Diagnostic: labels is a small, rarely-touched collection — the prime
      // suspect for a COLD first-paint source whose server round-trip parks
      // ~30s (see watchAssignmentsByPerson:raw note).
      _logDb(LogEventType.dbStreamEmit, 'watchAssignmentLabels:meta', {
        'count': snapshot.docs.length,
        'isFromCache': snapshot.metadata.isFromCache,
      });
      return snapshot.docs
          .map((doc) => AssignmentLabelModel.fromFirestore(doc).toEntity())
          .toList();
    });
  }

  // ========== Utility ==========

  @override
  Future<void> clearAllData() async {
    try {
      await _invokeMutation('utility.clearAllData');
    } catch (e) {
      throw DatabaseException('Failed to clear all data: $e');
    }
  }

  // ========== Private Helper Methods ==========

  /// Populate assignment relations (event, team member, and semantic label)
  /// OPTIMIZED: Uses batch queries (whereIn) instead of N+1 sequential queries
  /// Firestore allows up to 30 items in a single whereIn clause
  Future<List<Assignment>> _populateAssignmentRelations(
      List<Assignment> assignments) async {
    if (assignments.isEmpty) return assignments;

    // Hydrate relations from the live in-memory cache (kept current by
    // long-lived listeners) — a synchronous join, NO one-shot gets. Awaiting
    // each cache's first emit is a fast, reliable LISTENER wait (~10ms), not a
    // server `.get()`, so it cannot park the way the old per-read whereIn gets
    // could (the ~20-30s freezes seen in prod).
    _startRelationCache();
    await Future.wait([
      _eventsCacheReady.future,
      _membersCacheReady.future,
      _labelsCacheReady.future,
    ]);

    var missed = 0;
    final populated = assignments.map((assignment) {
      final event = _eventsById[assignment.eventId];
      final member = _membersById[assignment.teamMemberId];
      if (event == null) missed++;
      if (member == null) missed++;
      return assignment.withRelations(
        event: event,
        teamMember: member,
        semanticLabel: () => assignment.semanticLabelId == null
            ? null
            : _labelsById[assignment.semanticLabelId!],
      );
    }).toList();

    if (missed > 0) {
      // A relation id absent from a full-collection cache means a dangling FK
      // (referenced doc deleted) — or, if this ever spikes, cache
      // incompleteness worth investigating.
      _logDb(LogEventType.warning, 'populate:cacheMiss',
          {'missed': missed, 'assignments': assignments.length});
    }
    return populated;
  }

  // ========== Calendar Sync State ==========

  @override
  Future<void> saveCalendarSyncState({
    required String constraintId,
    required String calendarEventId,
    required String teamMemberId,
    required CalendarSyncStatus status,
  }) async {
    try {
      await _invokeMutation(
        'calendar.saveSyncState',
        payload: {
          'constraintId': constraintId,
          'calendarEventId': calendarEventId,
          'teamMemberId': teamMemberId,
          'status': status.name,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to save calendar sync state: $e');
    }
  }

  @override
  Future<String?> getCalendarEventId(String constraintId) async {
    try {
      final doc = await _firestore
          .collection(_calendarSyncCollection)
          .doc(constraintId)
          .get();

      if (!doc.exists) return null;

      return doc.data()?['calendarEventId'] as String?;
    } catch (e) {
      throw DatabaseException('Failed to get calendar event ID: $e');
    }
  }

  @override
  Future<Map<String, dynamic>?> getCalendarSyncState(
      String constraintId) async {
    try {
      final doc = await _firestore
          .collection(_calendarSyncCollection)
          .doc(constraintId)
          .get();

      if (!doc.exists) return null;

      final data = doc.data();
      if (data == null) return null;

      return {
        'constraintId': constraintId,
        'calendarEventId': data['calendarEventId'],
        'teamMemberId': data['teamMemberId'],
        'status': data['status'],
        'syncedAt': data['syncedAt'],
        'updatedAt': data['updatedAt'],
        'retryCount': data['retryCount'] ?? 0,
        'errorMessage': data['errorMessage'],
      };
    } catch (e) {
      throw DatabaseException('Failed to get calendar sync state: $e');
    }
  }

  @override
  Future<void> updateCalendarSyncStatus(
    String constraintId,
    CalendarSyncStatus status, {
    String? errorMessage,
    int? retryCount,
  }) async {
    try {
      await _invokeMutation(
        'calendar.updateSyncStatus',
        payload: {
          'constraintId': constraintId,
          'status': status.name,
          if (errorMessage != null) 'errorMessage': errorMessage,
          if (retryCount != null) 'retryCount': retryCount,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to update calendar sync status: $e');
    }
  }

  @override
  Future<void> removeCalendarSyncState(String constraintId) async {
    try {
      await _invokeMutation(
        'calendar.removeSyncState',
        payload: {'constraintId': constraintId},
      );
    } catch (e) {
      throw DatabaseException('Failed to remove calendar sync state: $e');
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getFailedSyncStates() async {
    try {
      final snapshot = await _firestore
          .collection(_calendarSyncCollection)
          .where('status', isEqualTo: CalendarSyncStatus.failed.name)
          .get();

      return snapshot.docs.map((doc) {
        final data = doc.data();
        return {
          'constraintId': doc.id,
          'calendarEventId': data['calendarEventId'],
          'teamMemberId': data['teamMemberId'],
          'status': data['status'],
          'syncedAt': data['syncedAt'],
          'updatedAt': data['updatedAt'],
          'retryCount': data['retryCount'] ?? 0,
          'errorMessage': data['errorMessage'],
        };
      }).toList();
    } catch (e) {
      throw DatabaseException('Failed to get failed sync states: $e');
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getSyncedConstraintsForMember(
      String teamMemberId) async {
    try {
      final snapshot = await _firestore
          .collection(_calendarSyncCollection)
          .where('teamMemberId', isEqualTo: teamMemberId)
          .where('status', isEqualTo: CalendarSyncStatus.synced.name)
          .get();

      return snapshot.docs.map((doc) {
        final data = doc.data();
        return {
          'constraintId': doc.id,
          'calendarEventId': data['calendarEventId'],
          'teamMemberId': data['teamMemberId'],
          'status': data['status'],
          'syncedAt': data['syncedAt'],
          'updatedAt': data['updatedAt'],
        };
      }).toList();
    } catch (e) {
      throw DatabaseException(
          'Failed to get synced constraints for member: $e');
    }
  }

  @override
  Future<Map<String, dynamic>?> atomicCheckAndSetSyncState(
    String constraintId,
    String teamMemberId,
  ) async {
    try {
      return await _invokeMutation(
        'calendar.atomicCheckAndSetSyncState',
        payload: {
          'constraintId': constraintId,
          'teamMemberId': teamMemberId,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to atomic check and set sync state: $e');
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getSyncedConstraintsForAllMembers() async {
    try {
      final snapshot = await _firestore
          .collection(_calendarSyncCollection)
          .where('status', isEqualTo: CalendarSyncStatus.synced.name)
          .get();

      return snapshot.docs.map((doc) {
        final data = doc.data();
        final result = {
          'constraintId': doc.id,
          'calendarEventId': data['calendarEventId'],
          'teamMemberId': data['teamMemberId'],
          'status': data['status'],
          'syncedAt': data['syncedAt'],
          'updatedAt': data['updatedAt'],
        };
        return result;
      }).toList();
    } catch (e) {
      throw DatabaseException('Failed to get synced constraints: $e');
    }
  }

  // ========== Event Calendar Sync State ==========

  @override
  Future<void> saveEventCalendarSyncState({
    required String eventId,
    required String assemblyCalendarEventId,
    required String mainCalendarEventId,
    required CalendarSyncStatus status,
  }) async {
    try {
      await _invokeMutation(
        'calendar.saveEventSyncState',
        payload: {
          'eventId': eventId,
          'assemblyCalendarEventId': assemblyCalendarEventId,
          'mainCalendarEventId': mainCalendarEventId,
          'status': status.name,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to save event calendar sync state: $e');
    }
  }

  @override
  Future<Map<String, dynamic>?> getEventCalendarSyncState(
      String eventId) async {
    try {
      final doc = await _firestore
          .collection(_eventCalendarSyncCollection)
          .doc(eventId)
          .get();

      if (!doc.exists) return null;

      final data = doc.data();
      if (data == null) return null;

      return {
        'eventId': eventId,
        'assemblyCalendarEventId': data['assemblyCalendarEventId'],
        'mainCalendarEventId': data['mainCalendarEventId'],
        'status': data['status'],
        'syncedAt': data['syncedAt'],
        'updatedAt': data['updatedAt'],
      };
    } catch (e) {
      throw DatabaseException('Failed to get event calendar sync state: $e');
    }
  }

  @override
  Stream<Map<String, CalendarSyncStatus>> watchEventCalendarSyncStates() {
    return _firestore
        .collection(_eventCalendarSyncCollection)
        .snapshots()
        .map((snapshot) {
      final result = <String, CalendarSyncStatus>{};
      for (final doc in snapshot.docs) {
        final data = doc.data();
        final statusRaw = data['status'];
        result[doc.id] = statusRaw is String
            ? CalendarSyncStatusExtension.fromString(statusRaw)
            : CalendarSyncStatus.pending;
      }
      return result;
    });
  }

  @override
  Future<void> removeEventCalendarSyncState(String eventId) async {
    try {
      await _invokeMutation(
        'calendar.removeEventSyncState',
        payload: {'eventId': eventId},
      );
    } catch (e) {
      throw DatabaseException('Failed to remove event calendar sync state: $e');
    }
  }

  @override
  Future<Map<String, String?>?> getGoogleCalendarConfig() async {
    // Google Calendar config is backend-only. The client should never read it.
    return null;
  }

  @override
  Future<Map<String, String?>?> getDriveConfig() async {
    // Google Drive config is backend-only. The client should never read it.
    return null;
  }

  // ========== Checklist Items Implementation ==========

  @override
  Future<List<ChecklistItem>> getChecklistItems() async {
    try {
      final snapshot =
          await _firestore.collection(_checklistItemsCollection).get();
      final items = <ChecklistItem>[];

      for (final doc in snapshot.docs) {
        final data = doc.data();

        // Get related data
        final event = await getEventById(data['eventId'] as String);
        final responsibleId = (data['responsibleId'] as String?) ?? '';
        final responsible = responsibleId.trim().isEmpty
            ? null
            : await getTeamMemberById(responsibleId);

        // Get CC members
        final ccIds =
            (data['ccIds'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final ccMembers = <TeamMember>[];
        for (final ccId in ccIds) {
          final member = await getTeamMemberById(ccId);
          if (member != null) ccMembers.add(member);
        }

        items.add(ChecklistItemModel.fromFirestore(
            doc, event, responsible, ccMembers));
      }

      return items;
    } catch (e) {
      throw DatabaseException('Failed to fetch checklist items: $e');
    }
  }

  @override
  Future<ChecklistItem?> getChecklistItemById(String id) async {
    try {
      final doc =
          await _firestore.collection(_checklistItemsCollection).doc(id).get();
      if (!doc.exists) return null;

      final data = doc.data() as Map<String, dynamic>;

      // Get related data
      final event = await getEventById(data['eventId'] as String);
      final responsibleId = (data['responsibleId'] as String?) ?? '';
      final responsible = responsibleId.trim().isEmpty
          ? null
          : await getTeamMemberById(responsibleId);

      // Get CC members
      final ccIds =
          (data['ccIds'] as List?)?.map((e) => e.toString()).toList() ?? [];
      final ccMembers = <TeamMember>[];
      for (final ccId in ccIds) {
        final member = await getTeamMemberById(ccId);
        if (member != null) ccMembers.add(member);
      }

      return ChecklistItemModel.fromFirestore(
          doc, event, responsible, ccMembers);
    } catch (e) {
      throw DatabaseException('Failed to fetch checklist item by ID: $e');
    }
  }

  @override
  Future<List<ChecklistItem>> getChecklistItemsByEvent(String eventId) async {
    try {
      final snapshot = await _firestore
          .collection(_checklistItemsCollection)
          .where('eventId', isEqualTo: eventId)
          .get();
      final items = <ChecklistItem>[];

      // Get related data once for efficiency
      final event = await getEventById(eventId);
      final allTeamMembers = await getTeamMembers();
      final memberMap = {for (var member in allTeamMembers) member.id: member};

      for (final doc in snapshot.docs) {
        final data = doc.data();

        final responsibleId = data['responsibleId'] as String;
        final responsible = memberMap[responsibleId];

        // Get CC members
        final ccIds =
            (data['ccIds'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final ccMembers = ccIds
            .map((id) => memberMap[id])
            .where((member) => member != null)
            .cast<TeamMember>()
            .toList();

        items.add(ChecklistItemModel.fromFirestore(
            doc, event, responsible, ccMembers));
      }

      return items;
    } catch (e) {
      throw DatabaseException('Failed to fetch checklist items by event: $e');
    }
  }

  @override
  Future<List<ChecklistItem>> getChecklistItemsForTeamMember(
      String teamMemberId) async {
    try {
      // Query where team member is either responsible or CC'd
      final responsibleSnapshot = await _firestore
          .collection(_checklistItemsCollection)
          .where('responsibleId', isEqualTo: teamMemberId)
          .get();

      final ccSnapshot = await _firestore
          .collection(_checklistItemsCollection)
          .where('ccIds', arrayContains: teamMemberId)
          .get();

      final items = <ChecklistItem>[];
      final allDocs = [...responsibleSnapshot.docs, ...ccSnapshot.docs];
      final seenIds = <String>{};

      // Get all related data once
      final allTeamMembers = await getTeamMembers();
      final memberMap = {for (var member in allTeamMembers) member.id: member};
      final allEvents = await getEvents();
      final eventMap = {for (var event in allEvents) event.id: event};

      for (final doc in allDocs) {
        if (seenIds.contains(doc.id)) continue; // Avoid duplicates
        seenIds.add(doc.id);

        final data = doc.data();

        final eventId = data['eventId'] as String;
        final event = eventMap[eventId];

        final responsibleId = data['responsibleId'] as String;
        final responsible = memberMap[responsibleId];

        // Get CC members
        final ccIds =
            (data['ccIds'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final ccMembers = ccIds
            .map((id) => memberMap[id])
            .where((member) => member != null)
            .cast<TeamMember>()
            .toList();

        items.add(ChecklistItemModel.fromFirestore(
            doc, event, responsible, ccMembers));
      }

      return items;
    } catch (e) {
      throw DatabaseException(
          'Failed to fetch checklist items for team member: $e');
    }
  }

  @override
  Future<List<ChecklistItem>> getChecklistItemsWhereResponsible(
      String teamMemberId) async {
    try {
      final snapshot = await _firestore
          .collection(_checklistItemsCollection)
          .where('responsibleId', isEqualTo: teamMemberId)
          .get();
      final items = <ChecklistItem>[];

      // Get all related data once
      final allTeamMembers = await getTeamMembers();
      final memberMap = {for (var member in allTeamMembers) member.id: member};
      final allEvents = await getEvents();
      final eventMap = {for (var event in allEvents) event.id: event};

      for (final doc in snapshot.docs) {
        final data = doc.data();

        final eventId = data['eventId'] as String;
        final event = eventMap[eventId];

        final responsibleId = data['responsibleId'] as String;
        final responsible = memberMap[responsibleId];

        // Get CC members
        final ccIds =
            (data['ccIds'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final ccMembers = ccIds
            .map((id) => memberMap[id])
            .where((member) => member != null)
            .cast<TeamMember>()
            .toList();

        items.add(ChecklistItemModel.fromFirestore(
            doc, event, responsible, ccMembers));
      }

      return items;
    } catch (e) {
      throw DatabaseException(
          'Failed to fetch checklist items where responsible: $e');
    }
  }

  @override
  Future<List<ChecklistItem>> getChecklistItemsWhereCc(
      String teamMemberId) async {
    try {
      final snapshot = await _firestore
          .collection(_checklistItemsCollection)
          .where('ccIds', arrayContains: teamMemberId)
          .get();
      final items = <ChecklistItem>[];

      // Get all related data once
      final allTeamMembers = await getTeamMembers();
      final memberMap = {for (var member in allTeamMembers) member.id: member};
      final allEvents = await getEvents();
      final eventMap = {for (var event in allEvents) event.id: event};

      for (final doc in snapshot.docs) {
        final data = doc.data();

        final eventId = data['eventId'] as String;
        final event = eventMap[eventId];

        final responsibleId = data['responsibleId'] as String;
        final responsible = memberMap[responsibleId];

        // Get CC members
        final ccIds =
            (data['ccIds'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final ccMembers = ccIds
            .map((id) => memberMap[id])
            .where((member) => member != null)
            .cast<TeamMember>()
            .toList();

        items.add(ChecklistItemModel.fromFirestore(
            doc, event, responsible, ccMembers));
      }

      return items;
    } catch (e) {
      throw DatabaseException('Failed to fetch checklist items where CC: $e');
    }
  }

  @override
  Future<void> insertChecklistItem(ChecklistItem item) async {
    try {
      await _invokeMutation(
        'checklist.insert',
        payload: {'item': _checklistItemEntityToMap(item)},
      );
    } catch (e) {
      throw DatabaseException('Failed to insert checklist item: $e');
    }
  }

  @override
  Future<void> updateChecklistItem(ChecklistItem item) async {
    try {
      await _invokeMutation(
        'checklist.update',
        payload: {'item': _checklistItemEntityToMap(item)},
      );
    } catch (e) {
      throw DatabaseException('Failed to update checklist item: $e');
    }
  }

  @override
  Future<void> deleteChecklistItem(String id) async {
    try {
      await _invokeMutation(
        'checklist.delete',
        payload: {'itemId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete checklist item: $e');
    }
  }

  @override
  Future<void> deleteChecklistItemsByEvent(String eventId) async {
    try {
      await _invokeMutation(
        'checklist.deleteByEvent',
        payload: {'eventId': eventId},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete checklist items by event: $e');
    }
  }

  @override
  Future<void> addNoteToChecklistItem(
      String checklistItemId, Map<String, dynamic> noteData) async {
    try {
      await _invokeMutation(
        'checklist.addNote',
        payload: {
          'checklistItemId': checklistItemId,
          'noteData': noteData,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to add note to checklist item: $e');
    }
  }

  // ========== Checklist Presets ==========

  @override
  Future<List<Preset>> getPresets() async {
    try {
      final snapshot =
          await _firestore.collection(_presetsCollection).orderBy('name').get();

      return snapshot.docs
          .map((doc) => PresetModel.fromFirestore(doc))
          .toList();
    } catch (e) {
      throw DatabaseException('Failed to get presets: $e');
    }
  }

  @override
  Future<Preset?> getPresetById(String id) async {
    try {
      final doc = await _firestore.collection(_presetsCollection).doc(id).get();
      if (!doc.exists) return null;
      return PresetModel.fromFirestore(doc);
    } catch (e) {
      throw DatabaseException('Failed to get preset by ID: $e');
    }
  }

  @override
  Future<void> insertPreset(Preset preset) async {
    try {
      await _invokeMutation(
        'preset.insert',
        payload: {'preset': _presetEntityToMap(preset)},
      );
    } catch (e) {
      throw DatabaseException('Failed to insert preset: $e');
    }
  }

  @override
  Future<void> updatePreset(Preset preset) async {
    try {
      await _invokeMutation(
        'preset.update',
        payload: {'preset': _presetEntityToMap(preset)},
      );
    } catch (e) {
      throw DatabaseException('Failed to update preset: $e');
    }
  }

  @override
  Future<void> deletePreset(String id) async {
    try {
      await _invokeMutation(
        'preset.delete',
        payload: {'presetId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete preset: $e');
    }
  }

  @override
  Future<void> loadPresetIntoEvent(
      String presetId, String eventId, String creatorAdminId) async {
    try {
      await _invokeMutation(
        'preset.loadIntoEvent',
        payload: {
          'presetId': presetId,
          'eventId': eventId,
          'creatorAdminId': creatorAdminId,
        },
      );
    } catch (e) {
      throw DatabaseException('Failed to load preset into event: $e');
    }
  }

  // ========== Roles ==========
  // Roles are stored in utilities/Lists document, Roles field (array)

  @override
  Future<List<Role>> getRoles() async {
    try {
      final doc = await _firestore.collection('utilities').doc('Lists').get();

      if (!doc.exists || doc.data() == null) {
        developer.log(
            'FirestoreDatabase.getRoles: utilities/Lists document does not exist',
            name: 'Firestore');
        return [];
      }

      final data = doc.data()!;
      final rolesArray = data['Roles'] as List<dynamic>?;

      if (rolesArray == null || rolesArray.isEmpty) {
        developer.log(
            'FirestoreDatabase.getRoles: Roles array is empty or null',
            name: 'Firestore');
        return [];
      }

      final roles = rolesArray
          .map((roleData) =>
              RoleModel.fromJson(roleData as Map<String, dynamic>).toEntity())
          .toList();

      // Sort by sortOrder
      roles.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

      return roles;
    } catch (e) {
      throw DatabaseException('Failed to get roles: $e');
    }
  }

  @override
  Future<Role?> getRoleById(String id) async {
    try {
      final roles = await getRoles();
      try {
        return roles.firstWhere((role) => role.id == id);
      } catch (e) {
        return null;
      }
    } catch (e) {
      throw DatabaseException('Failed to get role by ID: $e');
    }
  }

  @override
  Future<Role?> getRoleByKey(String key) async {
    try {
      final roles = await getRoles();
      try {
        return roles.firstWhere((role) => role.key == key);
      } catch (e) {
        return null;
      }
    } catch (e) {
      throw DatabaseException('Failed to get role by key: $e');
    }
  }

  @override
  Future<void> insertRole(Role role) async {
    try {
      await _invokeMutation(
        'role.insert',
        payload: {'role': _roleEntityToMap(role)},
      );
    } catch (e) {
      throw DatabaseException('Failed to insert role: $e');
    }
  }

  @override
  Future<void> updateRole(Role role) async {
    try {
      await _invokeMutation(
        'role.update',
        payload: {'role': _roleEntityToMap(role)},
      );
    } catch (e) {
      throw DatabaseException('Failed to update role: $e');
    }
  }

  @override
  Future<void> archiveRole(String id) async {
    try {
      await _invokeMutation(
        'role.archive',
        payload: {'roleId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to archive role: $e');
    }
  }

  @override
  Future<void> restoreRole(String id) async {
    try {
      await _invokeMutation(
        'role.restore',
        payload: {'roleId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to restore role: $e');
    }
  }

  @override
  Future<void> deleteRole(String id) async {
    try {
      await _invokeMutation(
        'role.delete',
        payload: {'roleId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete role: $e');
    }
  }

  @override
  Stream<List<Role>> watchRoles() {
    try {
      return _firestore
          .collection('utilities')
          .doc('Lists')
          .snapshots()
          .map((doc) {
        if (!doc.exists || doc.data() == null) {
          return <Role>[];
        }

        final data = doc.data()!;
        final rolesArray = data['Roles'] as List<dynamic>?;

        if (rolesArray == null || rolesArray.isEmpty) {
          return <Role>[];
        }

        final roles = rolesArray
            .map((roleData) =>
                RoleModel.fromJson(roleData as Map<String, dynamic>).toEntity())
            .toList();

        // Sort by sortOrder
        roles.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

        return roles;
      });
    } catch (e) {
      throw DatabaseException('Failed to watch roles: $e');
    }
  }

  @override
  Future<void> seedRolesFromEnum() async {
    try {
      final now = DateTime.now();
      int sortOrder = 0;
      final roles = <Map<String, dynamic>>[];

      for (final roleType in RoleType.values) {
        final role = Role(
          id: roleType.key,
          key: roleType.key,
          hebrewName: roleType.hebrewName,
          isVisible: true,
          isArchived: false,
          sortOrder: sortOrder++,
          createdAt: now,
          updatedAt: now,
        );

        roles.add(_roleEntityToMap(role));
      }
      await _invokeMutation(
        'role.seed',
        payload: {'roles': roles},
      );
    } catch (e) {
      throw DatabaseException('Failed to seed roles from enum: $e');
    }
  }

  @override
  Future<void> updateRolesSortOrder(Map<String, int> roleIdToSortOrder) async {
    try {
      await _invokeMutation(
        'role.reorder',
        payload: {'roleIdToSortOrder': roleIdToSortOrder},
      );
    } catch (e) {
      throw DatabaseException('Failed to update roles sort order: $e');
    }
  }

  // ========== Categories ==========
  // Categories are stored in utilities/Lists document, Categories field (array)

  @override
  Future<List<Category>> getCategories() async {
    try {
      final doc = await _firestore.collection('utilities').doc('Lists').get();

      if (!doc.exists || doc.data() == null) {
        developer.log(
            'FirestoreDatabase.getCategories: utilities/Lists document does not exist',
            name: 'Firestore');
        return [];
      }

      final data = doc.data()!;
      final categoriesArray = data['Categories'] as List<dynamic>?;

      if (categoriesArray == null || categoriesArray.isEmpty) {
        developer.log(
            'FirestoreDatabase.getCategories: Categories array is empty or null',
            name: 'Firestore');
        return [];
      }

      final categories = categoriesArray
          .map((categoryData) =>
              CategoryModel.fromJson(categoryData as Map<String, dynamic>)
                  .toEntity())
          .toList();

      // Sort by sortOrder
      categories.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

      return categories;
    } catch (e) {
      throw DatabaseException('Failed to get categories: $e');
    }
  }

  @override
  Future<List<Category>> getActiveCategories() async {
    try {
      final allCategories = await getCategories();
      final activeCategories =
          allCategories.where((cat) => !cat.isArchived).toList();
      return activeCategories;
    } catch (e) {
      throw DatabaseException('Failed to get active categories: $e');
    }
  }

  @override
  Future<Category?> getCategoryById(String id) async {
    try {
      final categories = await getCategories();
      try {
        return categories.firstWhere((category) => category.id == id);
      } catch (e) {
        return null;
      }
    } catch (e) {
      throw DatabaseException('Failed to get category: $e');
    }
  }

  @override
  Future<void> insertCategory(Category category) async {
    try {
      await _invokeMutation(
        'category.insert',
        payload: {'category': _categoryEntityToMap(category)},
      );
    } catch (e) {
      throw DatabaseException('Failed to insert category: $e');
    }
  }

  @override
  Future<void> updateCategory(Category category) async {
    try {
      await _invokeMutation(
        'category.update',
        payload: {'category': _categoryEntityToMap(category)},
      );
    } catch (e) {
      throw DatabaseException('Failed to update category: $e');
    }
  }

  @override
  Future<void> deleteCategory(String id) async {
    try {
      await _invokeMutation(
        'category.delete',
        payload: {'categoryId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to delete category: $e');
    }
  }

  @override
  Future<void> permanentlyDeleteCategory(String id) async {
    try {
      await _invokeMutation(
        'category.permanentlyDelete',
        payload: {'categoryId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to permanently delete category: $e');
    }
  }

  @override
  Future<void> restoreCategory(String id) async {
    try {
      await _invokeMutation(
        'category.restore',
        payload: {'categoryId': id},
      );
    } catch (e) {
      throw DatabaseException('Failed to restore category: $e');
    }
  }

  @override
  Stream<List<Category>> watchCategories() {
    return _firestore
        .collection('utilities')
        .doc('Lists')
        .snapshots()
        .map<List<Category>>((snapshot) {
      if (!snapshot.exists || snapshot.data() == null) {
        developer.log(
            'FirestoreDatabase.watchCategories: Document does not exist',
            name: 'Firestore');
        return <Category>[];
      }

      final data = snapshot.data()!;
      final categoriesArray = data['Categories'] as List<dynamic>?;

      if (categoriesArray == null || categoriesArray.isEmpty) {
        developer.log(
            'FirestoreDatabase.watchCategories: Categories array is empty or null',
            name: 'Firestore');
        return <Category>[];
      }

      final categories = categoriesArray
          .map((categoryData) =>
              CategoryModel.fromJson(categoryData as Map<String, dynamic>)
                  .toEntity())
          .toList();

      // Sort by sortOrder
      categories.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

      return categories;
    }).handleError((error) {
      throw DatabaseException('Failed to watch categories: $error');
    });
  }

  @override
  Stream<List<Category>> watchActiveCategories() {
    return watchCategories().map((categories) {
      final activeCategories =
          categories.where((cat) => !cat.isArchived).toList();
      return activeCategories;
    });
  }

  // ========== Event items ("מה יש באירוע") ==========
  // Stored like the categories: utilities/Lists, EventItems field (array).

  @override
  Stream<List<EventItem>> watchEventItems() {
    return _firestore
        .collection('utilities')
        .doc('Lists')
        .snapshots()
        .map<List<EventItem>>((snapshot) =>
            EventItem.listFromJson(snapshot.data()?['EventItems']))
        .handleError((error) {
      throw DatabaseException('Failed to watch event items: $error');
    });
  }

  @override
  Future<void> insertEventItem(EventItem item) =>
      _eventItemMutation('eventItem.insert', {'eventItem': item.toJson()});

  @override
  Future<void> updateEventItem(EventItem item) =>
      _eventItemMutation('eventItem.update', {'eventItem': item.toJson()});

  @override
  Future<void> deleteEventItem(String id) =>
      _eventItemMutation('eventItem.delete', {'eventItemId': id});

  @override
  Future<void> permanentlyDeleteEventItem(String id) =>
      _eventItemMutation('eventItem.permanentlyDelete', {'eventItemId': id});

  @override
  Future<void> restoreEventItem(String id) =>
      _eventItemMutation('eventItem.restore', {'eventItemId': id});

  Future<void> _eventItemMutation(
    String operation,
    Map<String, dynamic> payload,
  ) async {
    try {
      await _invokeMutation(operation, payload: payload);
    } catch (e) {
      throw DatabaseException('Failed $operation: $e');
    }
  }

  // ========== Team tasks ("משימות") ==========

  List<TeamTask> _teamTasksFrom(QuerySnapshot<Map<String, dynamic>> snapshot) =>
      snapshot.docs.map((doc) => TeamTaskModel.fromMap(doc.id, doc.data())).toList();

  @override
  Stream<List<EventAttendance>> watchEventAttendance(String eventId) => _firestore
      .collection(_eventAttendanceCollection)
      .where('eventId', isEqualTo: eventId)
      .snapshots()
      .map(EventAttendanceModel.fromSnapshot);

  @override
  Stream<List<EventAttendance>> watchAllAttendance() => _firestore
      .collection(_eventAttendanceCollection)
      .snapshots()
      .map(EventAttendanceModel.fromSnapshot);

  @override
  Stream<List<EventAttendance>> watchMemberAttendance(String memberId) => _firestore
      .collection(_eventAttendanceCollection)
      .where('memberId', isEqualTo: memberId)
      .snapshots()
      .map(EventAttendanceModel.fromSnapshot);

  @override
  Future<void> markSelfArrived(String eventId) async {
    try {
      await _backendApiService.mutate('attendance.selfMark', payload: {'eventId': eventId});
    } on BackendApiException catch (error) {
      // The server's Hebrew reason (outside the window, not assigned) is
      // what the member should read.
      throw DatabaseException(error.message);
    } catch (error) {
      throw DatabaseException('Failed backend mutation attendance.selfMark: $error');
    }
  }

  @override
  Future<void> setAttendance({
    required String eventId,
    required String memberId,
    required bool arrived,
    String? assignmentId,
  }) async {
    await _invokeMutation('attendance.set', payload: {
      'eventId': eventId,
      'memberId': memberId,
      'arrived': arrived,
      if (assignmentId != null) 'assignmentId': assignmentId,
    });
  }

  @override
  Stream<List<ShamapChange>> watchShamapChanges() => _firestore
      .collection(_shamapChangesCollection)
      .snapshots()
      .map(ShamapChangeModel.fromSnapshot);

  @override
  Future<void> setShamapChangeHandled(String changeId, bool handled) async {
    await _invokeMutation('shamapChange.setHandled', payload: {
      'changeId': changeId,
      'handled': handled,
    });
  }

  @override
  Stream<List<TeamTask>> watchAllTeamTasks() =>
      _firestore.collection(_teamTasksCollection).snapshots().map(_teamTasksFrom);

  @override
  Stream<List<TeamTask>> watchOwnedTeamTasks(String memberId) {
    final collection = _firestore.collection(_teamTasksCollection);
    final owned =
        collection.where('ownerIds', arrayContains: memberId).snapshots().map(_teamTasksFrom);
    // The tasks they are tagged in ("@", 19/11/2026). A refusal (rules from
    // before the tags) must not blank their own tasks: it reads as none.
    final tagged = collection
        .where('mentionIds', arrayContains: memberId)
        .snapshots()
        .map(_teamTasksFrom)
        .onErrorReturn(const []);
    return Rx.combineLatest2<List<TeamTask>, List<TeamTask>, List<TeamTask>>(
      owned,
      tagged,
      (owned, tagged) {
        final ids = {for (final task in owned) task.id};
        return [...owned, ...tagged.where((task) => !ids.contains(task.id))];
      },
    );
  }

  @override
  Future<void> insertTeamTask(TeamTask task) async {
    await _invokeMutation('teamTask.insert',
        payload: {'task': TeamTaskModel.toMutationPayload(task)});
  }

  @override
  Future<void> updateTeamTask(TeamTask task) async {
    await _invokeMutation('teamTask.update',
        payload: {'task': TeamTaskModel.toMutationPayload(task)});
  }

  @override
  Future<void> deleteTeamTask(String id) async {
    await _invokeMutation('teamTask.delete', payload: {'id': id});
  }

  @override
  Future<void> setTeamTaskStatus(
    String id,
    TeamTaskStatus status, {
    String? duplicateOfId,
    String? subtaskId,
  }) async {
    await _invokeMutation('teamTask.setStatus', payload: {
      'id': id,
      'status': status.key,
      'duplicateOfId': duplicateOfId,
      if (subtaskId != null) 'subtaskId': subtaskId,
    });
  }

  @override
  Future<void> setTeamSubtaskDone(String id, String subtaskId, bool isDone) async {
    await _invokeMutation('teamTask.setSubtaskDone',
        payload: {'id': id, 'subtaskId': subtaskId, 'isDone': isDone});
  }

  @override
  Future<void> addTeamTaskUpdate(String id, String text,
      {String? subtaskId, List<String> mentionIds = const []}) async {
    await _invokeMutation('teamTask.addUpdate', payload: {
      'id': id,
      'text': text,
      if (subtaskId != null) 'subtaskId': subtaskId,
      if (mentionIds.isNotEmpty) 'mentionIds': mentionIds,
    });
  }

  @override
  Future<void> setTeamTaskMentionDone(String id, String updateId, String text) async {
    await _invokeMutation('teamTask.setMentionDone', payload: {
      'id': id,
      if (updateId.isNotEmpty) 'updateId': updateId,
      'text': text,
    });
  }

  @override
  Future<void> editTeamTaskUpdate(String id, String updateId, String text,
      {String? subtaskId, List<String>? mentionIds}) async {
    await _invokeMutation('teamTask.editUpdate', payload: {
      'id': id,
      'updateId': updateId,
      'text': text,
      if (subtaskId != null) 'subtaskId': subtaskId,
      if (mentionIds != null) 'mentionIds': mentionIds,
    });
  }

  @override
  Future<void> deleteTeamTaskUpdate(String id, String updateId, {String? subtaskId}) async {
    await _invokeMutation('teamTask.deleteUpdate', payload: {
      'id': id,
      'updateId': updateId,
      if (subtaskId != null) 'subtaskId': subtaskId,
    });
  }

  @override
  Stream<List<TaskTopic>> watchPendingEvents() {
    return _firestore
        .collection('utilities')
        .doc('Lists')
        .snapshots()
        .map<List<TaskTopic>>(
            (snapshot) => TaskTopic.listFromJson(snapshot.data()?['PendingEvents']))
        .handleError((error) {
      throw DatabaseException('Failed to watch pending events: $error');
    });
  }

  @override
  Future<void> insertPendingEvent(TaskTopic pendingEvent) async {
    await _invokeMutation('pendingEvent.insert',
        payload: {'pendingEvent': pendingEvent.toJson()});
  }

  @override
  Future<void> updatePendingEvent(TaskTopic pendingEvent) async {
    await _invokeMutation('pendingEvent.update',
        payload: {'pendingEvent': pendingEvent.toJson()});
  }

  @override
  Future<void> deletePendingEvent(String id) async {
    await _invokeMutation('pendingEvent.permanentlyDelete', payload: {'pendingEventId': id});
  }

  @override
  Future<void> linkPendingEvent(String id, String eventId) async {
    await _invokeMutation('pendingEvent.link',
        payload: {'pendingEventId': id, 'eventId': eventId});
  }

  @override
  Stream<List<TaskTopic>> watchTaskTopics() {
    return _firestore
        .collection('utilities')
        .doc('Lists')
        .snapshots()
        .map<List<TaskTopic>>(
            (snapshot) => TaskTopic.listFromJson(snapshot.data()?['TaskTopics']))
        .handleError((error) {
      throw DatabaseException('Failed to watch task topics: $error');
    });
  }

  @override
  Future<void> insertTaskTopic(TaskTopic topic) async {
    await _invokeMutation('taskTopic.insert', payload: {'topic': topic.toJson()});
  }

  @override
  Future<void> updateTaskTopic(TaskTopic topic) async {
    await _invokeMutation('taskTopic.update', payload: {'topic': topic.toJson()});
  }

  @override
  Future<void> archiveTaskTopic(String id) async {
    await _invokeMutation('taskTopic.delete', payload: {'topicId': id});
  }

  @override
  Future<void> restoreTaskTopic(String id) async {
    await _invokeMutation('taskTopic.restore', payload: {'topicId': id});
  }

  @override
  Future<void> permanentlyDeleteTaskTopic(String id) async {
    await _invokeMutation('taskTopic.permanentlyDelete', payload: {'topicId': id});
  }

  // ========== Tasks ==========

  @override
  Stream<List<TaskItem>> watchTasks() {
    return _firestore.collection(_tasksCollection).snapshots().map((snapshot) {
      return snapshot.docs
          .map((doc) => TaskItemModel.fromMap(doc.id, doc.data()))
          .toList();
    });
  }

  @override
  Future<void> insertTask(TaskItem task) async {
    await _invokeMutation(
      'task.insert',
      payload: {'task': TaskItemModel.toMutationPayload(task)},
    );
  }

  @override
  Future<void> updateTask(TaskItem task) async {
    await _invokeMutation(
      'task.update',
      payload: {'task': TaskItemModel.toMutationPayload(task)},
    );
  }

  @override
  Future<void> deleteTask(String taskId) async {
    await _invokeMutation('task.delete', payload: {'taskId': taskId});
  }

  @override
  Future<void> reorderTasks(
    String eventId,
    String stageId,
    List<String> taskIds,
  ) async {
    await _invokeMutation('task.reorder', payload: {
      'eventId': eventId,
      'stageId': stageId,
      'taskIds': taskIds,
    });
  }

  @override
  Future<void> setSubtaskDone(
    String taskId,
    String subtaskId,
    bool isDone,
  ) async {
    await _invokeMutation(
      'task.setSubtaskDone',
      payload: {'taskId': taskId, 'subtaskId': subtaskId, 'isDone': isDone},
    );
  }

  @override
  Future<void> setTaskComplete(String taskId, bool isComplete) async {
    await _invokeMutation(
      'task.setComplete',
      payload: {'taskId': taskId, 'isComplete': isComplete},
    );
  }

  @override
  Future<void> setTaskHidden(String taskId, bool isHidden) async {
    await _invokeMutation(
      'task.setHidden',
      payload: {'taskId': taskId, 'isHidden': isHidden},
    );
  }

  @override
  Future<void> setTaskAssigneeUpdate(String taskId, String text) async {
    await _invokeMutation(
      'task.setAssigneeUpdate',
      payload: {'taskId': taskId, 'text': text},
    );
  }

  // ========== Stages ==========

  @override
  Stream<List<Stage>> watchStages() {
    return _firestore.collection(_stagesCollection).snapshots().map((snapshot) {
      return snapshot.docs
          .map((doc) => StageModel.fromMap(doc.id, doc.data()))
          .toList();
    });
  }

  @override
  Future<void> insertStage(Stage stage) async {
    await _invokeMutation(
      'stage.insert',
      payload: {'stage': StageModel.toMutationPayload(stage)},
    );
  }

  @override
  Future<void> updateStage(Stage stage) async {
    await _invokeMutation(
      'stage.update',
      payload: {'stage': StageModel.toMutationPayload(stage)},
    );
  }

  @override
  Future<void> setStageHidden(String stageId, bool isHidden) async {
    await _invokeMutation(
      'stage.setHidden',
      payload: {'stageId': stageId, 'isHidden': isHidden},
    );
  }

  @override
  Future<void> deleteStage(String stageId) async {
    await _invokeMutation('stage.delete', payload: {'stageId': stageId});
  }

  @override
  Future<void> deleteAllStages(String eventId) async {
    await _invokeMutation('stage.deleteAll', payload: {'eventId': eventId});
  }

  @override
  Future<void> importStages(String eventId, List<ImportedStage> stages) async {
    await _invokeMutation(
      'stage.import',
      payload: StageImportModel.toMutationPayload(eventId, stages),
    );
  }

  @override
  Future<void> duplicateStage(String sourceStageId, ImportedStage copy) async {
    await _invokeMutation(
      'stage.duplicate',
      payload: StageImportModel.toDuplicatePayload(sourceStageId, copy),
    );
  }

  @override
  Future<void> syncStages(String eventId, StageSyncPlan plan) async {
    await _invokeMutation(
      'stage.sync',
      payload: StageSyncModel.toMutationPayload(eventId, plan),
    );
  }
}

/// Custom exception for database errors
class DatabaseException implements Exception {
  final String message;
  DatabaseException(this.message);

  @override
  String toString() => 'DatabaseException: $message';
}
