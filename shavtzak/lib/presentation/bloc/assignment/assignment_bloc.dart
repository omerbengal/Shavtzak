import 'dart:async';
import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:uuid/uuid.dart';
import '../../../core/constants/role_types.dart';
import '../../../core/debug/logger.dart';
import '../../../core/services/user_cache_service.dart';
import '../../../core/utils/crud_action_result.dart';
import '../../../core/utils/custom_hours.dart';
import '../../../core/utils/event_sorting.dart';
import '../../../core/utils/event_stretch.dart';
import '../../../core/utils/filter_persistence.dart';
import '../../../core/utils/same_day_assignments.dart';
import '../../../core/utils/slot_annotations.dart';
import '../../../data/repositories/assignment_repository.dart';
import '../../../data/repositories/event_repository.dart';
import '../../../data/repositories/team_repository.dart';
import '../../../data/repositories/role_repository.dart';
import '../../../domain/entities/assignment.dart';
import '../../../domain/entities/event.dart';
import '../../../domain/entities/role.dart';
import '../../../domain/entities/slot_annotation.dart';
import '../../../domain/entities/team_member.dart';
import 'assignment_event.dart';
import 'assignment_state.dart';
import 'models/assignment_conflict.dart';
import 'models/staged_assignment_change.dart';
import 'models/staged_slot_annotation.dart';
import '../../screens/assignment/models/assignment_slot.dart';
import '../../screens/assignment/models/assignment_slot_annotations.dart';
import '../../../core/constants/constraint_status.dart';
import '../calendar_sync/calendar_sync_bloc.dart';
import '../calendar_sync/calendar_sync_event.dart';

/// BLoC for managing assignments
/// This is the KEY BLoC that solves the V1 sync problem
class AssignmentBloc extends Bloc<AssignmentEvent, AssignmentState> {
  final AssignmentRepository _repository;
  final EventRepository _eventRepository;
  final TeamRepository _teamRepository;
  final RoleRepository _roleRepository;
  final CalendarSyncBloc? _calendarSyncBloc;

  // Stream subscriptions for manual control
  StreamSubscription? _assignmentSubscription;
  StreamSubscription? _teamMemberSubscription;
  StreamSubscription? _eventSubscription;
  StreamSubscription? _roleSubscription;

  // Stream subscriptions for user assignments view
  StreamSubscription? _userAssignmentSubscription;
  StreamSubscription? _userEventSubscription;

  // Stream plumbing for the "list" view modes (all / by-event / by-person).
  // These historically used emit.forEach directly, whose future never completes
  // for an infinite Firestore stream — so the subscription lived for the bloc's
  // whole lifetime and could clobber a later view (e.g. /user/assignments) with
  // the full assignments collection. We now feed the source stream through a
  // controller we OWN, so _cancelListSubscriptions() can close it and complete
  // the forEach on demand when switching modes.
  StreamSubscription? _listAssignmentSubscription;
  StreamController<List<Assignment>>? _listAssignmentController;

  // Keep the current event filter independent of state
  Set<String> _currentEventFilter = <String>{};

  // Cached roles for the slots grid. Seeded once at slots-load time and
  // refreshed by the watchRoles listener when roles actually change. The
  // RebuildAssignmentSlotsFromData handler reads this cache instead of
  // re-fetching getAllRoles() on every rebuild (the windowed assignment/team/
  // event/role stream listeners each trigger a rebuild on their initial emit,
  // which previously caused ~5 identical getAllRoles fetches per load).
  // watchRoles() emits the SAME role set as getAllRoles() (both read
  // utilities/Lists 'Roles' with identical mapping + sortOrder sort, no
  // filtering), so the listener can cache its stream payload directly.
  List<Role> _cachedRoles = const [];

  // --- Past-history pagination (load more) ---
  static const int _pastLoadMoreRowChunk = 25; // rows revealed per tap
  static const int _pastEventFetchBatch = 15; // events fetched per round-trip

  // Live 90-day window data, promoted to fields so the load-more handler can
  // trigger a rebuild that merges the extra-past cache on top.
  final Map<String, Event> _windowEventsMap = {};
  final Map<String, TeamMember> _windowMembersMap = {};
  DateTime?
      _slotsWindowStart; // now - 90d; boundary between window and "extra-past"

  // First-paint gate for the slots view. Each flag flips true when its stream
  // delivers its first emit during a (re)load; _onRebuildAssignmentSlotsFromData
  // suppresses the emit until all three are true, so the spinner clears
  // straight to a fully-populated grid instead of flashing an empty/partial
  // one while the streams arrive out of order. See _onLoadAssignmentSlots.
  bool _slotsRolesReady = false;
  bool _slotsEventsReady = false;
  bool _slotsAssignmentsReady = false;
  // Unlike the three above this is NOT a gate on the first emit — it is reported
  // on every slots state as `membersLoaded` so the screen can tell "members
  // not here yet" from "members here, all unavailable".
  bool _slotsMembersReady = false;

  // Events/assignments older than the window, loaded on demand.
  final Map<String, Event> _extraPastEventsMap = {};
  final List<Assignment> _extraPastAssignments = [];
  int _extraPastRowsRevealed = 0; // reveal cap for extra-past rows
  DateTime? _oldestLoadedEventStart; // pagination cursor
  bool _pastPagingExhausted = false; // reached the start of history
  bool _loadingMorePast =
      false; // authoritative in-flight guard (state field can be stomped by concurrent rebuilds)

  // Keep pending operations independent of state (survives error states)
  Map<String, PendingOperation> _pendingOperations = {};

  // --- Staged Save --------------------------------------------------------
  // Source of truth for unsaved slot edits, keyed by slotKey
  // ("${eventId}_${roleType}_${slotIndex}"). Mirrored to _userCache on every
  // change for crash recovery. Derived PendingOperations (tagged
  // `persistent: true`) are layered into _pendingOperations at the two
  // slots-view merge sites so the existing optimistic-merge machinery
  // renders them with no changes to the merge function itself.
  final Map<String, StagedAssignmentChange> _stagedChanges = {};

  /// Pending gap-annotation edits (note/label on empty slots), keyed by the
  /// same slotKey as _stagedChanges. Written on Save (see _onSaveStagedChanges
  /// phase 2); parallel to _stagedChanges, never routed through the assignment
  /// save partition.
  final Map<String, StagedSlotAnnotation> _stagedSlotAnnotations = {};

  // Baseline DB quota per "eventId_roleType", captured the first time a role
  // gets a staged quota-changing action. Conflict detection ONLY (type-G).
  final Map<String, int> _baselineQuota = {};

  // Slots of the last emitted AssignmentSlotsLoaded, kept live via onChange so
  // conflict classification has a robust slot source even when the currently
  // emitted state is NOT AssignmentSlotsLoaded (e.g. AssignmentOperating while
  // a save is in flight). Read via [lastLoadedSlots]. Never cleared back to
  // empty once slots have loaded — an empty grid genuinely emits an empty
  // AssignmentSlotsLoaded, which correctly updates this to empty.
  List<AssignmentSlot> _lastLoadedSlots = const [];

  final UserCacheService _userCache;

  /// True when there is at least one unsaved staged change (member/notes
  /// changes OR gap-annotation edits).
  bool get hasStagedChanges =>
      _stagedChanges.isNotEmpty || _stagedSlotAnnotations.isNotEmpty;

  /// Number of unsaved staged changes (member/notes changes PLUS
  /// gap-annotation edits). Unlike reading `state.stagedSlotKeys.length`,
  /// this is correct regardless of the bloc's currently emitted state (e.g.
  /// during `AssignmentOperating` while a save is in flight, when state is
  /// no longer `AssignmentSlotsLoaded`) — leave-guards must use this, not a
  /// state-type branch, to get an accurate count.
  int get stagedCount => _stagedChanges.length + _stagedSlotAnnotations.length;

  /// The current grid slots for conflict classification: the live
  /// `AssignmentSlotsLoaded.slots` when that is the emitted state, else the
  /// last-known slots cached by [onChange]. Callers (both Save paths) must
  /// use this rather than branching on `state` themselves — this bloc is the
  /// app-scoped singleton, so during a leave-guard its state may be
  /// `AssignmentOperating`/`AssignmentsLoaded`/etc. (not `AssignmentSlotsLoaded`),
  /// and a raw `state is AssignmentSlotsLoaded ? state.slots : []` branch
  /// would hand `classifyStagedConflicts` an EMPTY slot list — making every
  /// still-present staged slot fail the type-D containment check and get
  /// misclassified as `slotVanished` (a false conflict). See the identical
  /// caveat on [stagedCount].
  List<AssignmentSlot> get lastLoadedSlots => state is AssignmentSlotsLoaded
      ? (state as AssignmentSlotsLoaded).slots
      : _lastLoadedSlots;

  /// True while a SaveStagedChanges write is in flight. Guards against a
  /// second concurrent SaveStagedChanges dispatch (flutter_bloc runs
  /// same-type events concurrently by default) double-submitting the same
  /// staged changes as two separate batch writes.
  bool _saveInFlight = false;

  AssignmentBloc(
    this._repository,
    this._eventRepository,
    this._teamRepository,
    this._roleRepository,
    this._calendarSyncBloc, {
    UserCacheService? userCacheService,
  })  : _userCache = userCacheService ?? UserCacheService(),
        super(const AssignmentInitial()) {
    // Register event handlers
    on<LoadAssignments>(_onLoadAssignments);
    on<LoadAssignmentsByEvent>(_onLoadAssignmentsByEvent);
    on<LoadAssignmentsByPerson>(_onLoadAssignmentsByPerson);
    on<LoadAssignmentsByDateRange>(_onLoadAssignmentsByDateRange);
    on<LoadAssignmentById>(_onLoadAssignmentById);
    on<CreateAssignment>(_onCreateAssignment);
    on<CreateAssignmentWithBypass>(_onCreateAssignmentWithBypass);
    on<UpdateAssignment>(_onUpdateAssignment);
    on<DeleteAssignment>(_onDeleteAssignment);
    on<UpdateAssignmentStatus>(_onUpdateAssignmentStatus);
    on<ConfirmAssignment>(_onConfirmAssignment);
    on<DeclineAssignment>(_onDeclineAssignment);
    on<LoadAssignmentsWithConflicts>(_onLoadAssignmentsWithConflicts);
    on<LoadEventAssignmentStats>(_onLoadEventAssignmentStats);
    on<RefreshAssignments>(_onRefreshAssignments);
    on<LoadAssignmentSlots>(_onLoadAssignmentSlots);
    on<ApplyEventFilter>(_onApplyEventFilter);
    on<ClearEventFilter>(_onClearEventFilter);
    on<RebuildAssignmentSlots>(_onRebuildAssignmentSlots);
    on<RebuildAssignmentSlotsFromData>(_onRebuildAssignmentSlotsFromData);
    on<LoadUserAssignments>(_onLoadUserAssignments);
    on<RebuildUserAssignments>(_onRebuildUserAssignments);
    on<UpdateAssignmentNotes>(_onUpdateAssignmentNotes);
    on<OptimisticCreateAssignment>(_onOptimisticCreateAssignment);
    on<OptimisticUpdateAssignment>(_onOptimisticUpdateAssignment);
    on<OptimisticDeleteAssignment>(_onOptimisticDeleteAssignment);
    on<LoadMorePastAssignmentSlots>(_onLoadMorePastAssignmentSlots);
    on<ExternalExtraPastMutation>(_onExternalExtraPastMutation);
    on<StageMemberChange>(_onStageMemberChange);
    on<StageNotesChange>(_onStageNotesChange);
    on<StageSlotAnnotation>(_onStageSlotAnnotation);
    on<StageSlotDeletion>(_onStageSlotDeletion);
    on<ApplyCommittedRowRemoval>(_onApplyCommittedRowRemoval);
    on<StageManualAdd>(_onStageManualAdd);
    on<RebaselineQuotasForEvent>(_onRebaselineQuotasForEvent);
    on<DiscardStagedSlot>(_onDiscardStagedSlot);
    on<DiscardAllStagedChanges>(_onDiscardAllStagedChanges);
    on<RehydrateStagedChanges>(_onRehydrateStagedChanges);
    on<SaveStagedChanges>(_onSaveStagedChanges);
  }

  /// Load all assignments with real-time updates
  Future<void> _onLoadAssignments(
    LoadAssignments event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      // Stop slot-mode subscriptions to prevent mixed AssignmentSlotsLoaded
      // updates while in "all assignments" mode.
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();

      await _streamAssignmentsList(
        emit,
        _repository.watchAssignments(),
        (assignments) => assignments.isEmpty
            ? const AssignmentsEmpty('אין שיבוצים במערכת')
            : AssignmentsLoaded.withCounts(assignments, filterType: 'all'),
      );
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Subscribe a "list" view mode (all / by-event / by-person) to [source]
  /// through a controller we own, so the stream can be cancelled when the bloc
  /// switches to another view mode. A raw `emit.forEach` on an infinite
  /// Firestore stream can never be stopped, which previously let a stale
  /// list-mode subscription overwrite the /user/assignments (and slots) state.
  Future<void> _streamAssignmentsList(
    Emitter<AssignmentState> emit,
    Stream<List<Assignment>> source,
    AssignmentState Function(List<Assignment> assignments) onData,
  ) async {
    // Cancel any list-mode stream already running (also covers switching
    // between all/by-event/by-person without leaking the previous one).
    await _cancelListSubscriptions();

    final controller = StreamController<List<Assignment>>();
    _listAssignmentController = controller;
    _listAssignmentSubscription = source.listen(
      controller.add,
      onError: controller.addError,
    );

    // Closing the controller (via _cancelListSubscriptions) completes this
    // forEach cleanly, so the handler returns instead of emitting forever.
    await emit.forEach<List<Assignment>>(
      controller.stream,
      onData: onData,
      onError: (error, stackTrace) =>
          AssignmentError('שגיאה בטעינת שיבוצים: $error'),
    );
  }

  /// Load assignments for a specific event with real-time updates
  Future<void> _onLoadAssignmentsByEvent(
    LoadAssignmentsByEvent event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();

      await _streamAssignmentsList(
        emit,
        _repository.watchAssignmentsByEvent(event.eventId),
        (assignments) => assignments.isEmpty
            ? const AssignmentsEmpty('אין שיבוצים לאירוע זה')
            : AssignmentsLoaded.withCounts(
                assignments,
                filterType: 'event',
                filterId: event.eventId,
              ),
      );
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Load assignments for a specific team member with real-time updates
  Future<void> _onLoadAssignmentsByPerson(
    LoadAssignmentsByPerson event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();

      await _streamAssignmentsList(
        emit,
        _repository.watchAssignmentsByPerson(event.teamMemberId),
        (assignments) => assignments.isEmpty
            ? const AssignmentsEmpty('אין שיבוצים לחבר צוות זה')
            : AssignmentsLoaded.withCounts(
                assignments,
                filterType: 'person',
                filterId: event.teamMemberId,
              ),
      );
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Load assignments by date range
  Future<void> _onLoadAssignmentsByDateRange(
    LoadAssignmentsByDateRange event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();
      await _cancelListSubscriptions();

      final assignments = await _repository.getAssignmentsByDateRange(
        event.start,
        event.end,
      );

      if (assignments.isEmpty) {
        _emitOrLog(
            emit, const AssignmentsEmpty('אין שיבוצים בטווח תאריכים זה'));
      } else {
        _emitOrLog(
            emit,
            AssignmentsLoaded.withCounts(
              assignments,
              filterType: 'dateRange',
            ));
      }
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Load assignment by ID
  Future<void> _onLoadAssignmentById(
    LoadAssignmentById event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();
      await _cancelListSubscriptions();

      final assignment = await _repository.getAssignmentById(event.id);

      if (assignment == null) {
        _emitOrLog(emit, const AssignmentError('שיבוץ לא נמצא'));
      } else {
        _emitOrLog(emit, AssignmentDetailLoaded(assignment));
      }
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת פרטי השיבוץ: $e'));
    }
  }

  /// Create new assignment
  Future<void> _onCreateAssignment(
    CreateAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    // Store previous state BEFORE any emit
    final previousState = state;

    _emitOrLog(emit, const AssignmentOperating('creating'));

    try {
      // Check for conflicts before creating
      final conflicts = await _repository.checkConflicts(event.assignment);

      if (conflicts.isNotEmpty) {
        // Emit conflict warning but don't fail
        _emitOrLog(
            emit, AssignmentConflictWarning(conflicts, event.assignment));
        _completeActionFailure(event.completion, conflicts.join(', '));
        // Note: Real-time stream will automatically update UI, no manual reload needed
        return;
      }

      await _repository.createAssignment(event.assignment);
      _syncAttendeesForAffectedEvents(nextAssignment: event.assignment);
      await _refreshExtraPastEvent(event.assignment.eventId);
      _emitOrLog(emit, const AssignmentOperationSuccess('השיבוץ נוסף בהצלחה'));
      _completeActionSuccess(event.completion, 'השיבוץ נוסף בהצלחה');

      _reloadAfterCreate(previousState);
    } catch (e) {
      if (e is AssignmentConflictException) {
        _emitOrLog(
            emit, AssignmentConflictWarning(e.conflicts, event.assignment));
        _completeActionFailure(event.completion, e.conflicts.join(', '));
      } else {
        final message = 'שגיאה בהוספת שיבוץ: $e';
        _emitOrLog(emit, AssignmentError(message));
        _completeActionFailure(event.completion, message);
      }
    }
  }

  /// Re-dispatches the load that matches the view the bloc was in before a
  /// successful create, so the list the screen shows reflects the new row.
  /// Shared by the checked and the bypass create handlers.
  ///
  /// - List view (all / by event / by person): restart the listener with the
  ///   same filter.
  /// - Slots view: rebuild the slots, keeping the selected events.
  /// - Anything else: load all assignments.
  void _reloadAfterCreate(AssignmentState previousState) {
    if (previousState is AssignmentsLoaded) {
      // Restart real-time listener based on current filter
      if (previousState.filterType == 'event' &&
          previousState.filterId != null) {
        add(LoadAssignmentsByEvent(previousState.filterId!));
      } else if (previousState.filterType == 'person' &&
          previousState.filterId != null) {
        add(LoadAssignmentsByPerson(previousState.filterId!));
      } else {
        add(const LoadAssignments());
      }
    } else if (previousState is AssignmentSlotsLoaded) {
      add(RebuildAssignmentSlots(
        preservedFilter: previousState.selectedEventIds,
      ));
    } else {
      add(const LoadAssignments());
    }
  }

  /// Update assignment
  Future<void> _onUpdateAssignment(
    UpdateAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    // Store previous state BEFORE any emit
    final previousState = state;

    _emitOrLog(emit, const AssignmentOperating('updating'));

    try {
      final previousAssignment =
          await _repository.getAssignmentById(event.assignment.id);

      if (!event.bypassAvailability) {
        // An update that keeps the stored member and event is never re-refused
        // on availability (same rule as updateAssignment and the backend).
        final unchanged = previousAssignment != null &&
            previousAssignment.teamMemberId == event.assignment.teamMemberId &&
            previousAssignment.eventId == event.assignment.eventId;
        final conflicts = await _repository.checkConflicts(
          event.assignment,
          skipAvailability: unchanged,
        );

        if (conflicts.isNotEmpty) {
          _emitOrLog(
              emit, AssignmentConflictWarning(conflicts, event.assignment));
          _completeActionFailure(event.completion, conflicts.join(', '));
          // Note: Real-time stream will automatically update UI, no manual reload needed
          return;
        }
      }

      if (event.bypassAvailability) {
        await _repository.updateAssignmentWithBypass(event.assignment);
      } else {
        await _repository.updateAssignment(event.assignment);
      }
      _syncAttendeesForAffectedEvents(
        previousAssignment: previousAssignment,
        nextAssignment: event.assignment,
      );
      await _refreshExtraPastEvent(event.assignment.eventId);
      if (previousAssignment != null &&
          previousAssignment.eventId != event.assignment.eventId) {
        await _refreshExtraPastEvent(previousAssignment.eventId);
      }
      _emitOrLog(emit, const AssignmentOperationSuccess('השיבוץ עודכן בהצלחה'));
      _completeActionSuccess(event.completion, 'השיבוץ עודכן בהצלחה');

      // Check if we need to reload based on view type
      // For slots view: Real-time stream handles updates automatically
      // For list view: Need to restart the listener
      if (previousState is AssignmentsLoaded) {
        // Restart real-time listener based on current filter
        final currentState = previousState;
        if (currentState.filterType == 'event' &&
            currentState.filterId != null) {
          add(LoadAssignmentsByEvent(currentState.filterId!));
        } else if (currentState.filterType == 'person' &&
            currentState.filterId != null) {
          add(LoadAssignmentsByPerson(currentState.filterId!));
        } else {
          add(const LoadAssignments());
        }
      } else if (previousState is AssignmentSlotsLoaded) {
        add(RebuildAssignmentSlots(
          preservedFilter: previousState.selectedEventIds,
        ));
      } else {
        // Only reload if not in slots view (real-time stream handles slots view)
        add(const LoadAssignments());
      }
      // If previousState is AssignmentSlotsLoaded, do nothing - real-time stream will handle it
    } catch (e) {
      if (e is AssignmentConflictException) {
        _emitOrLog(
            emit, AssignmentConflictWarning(e.conflicts, event.assignment));
        _completeActionFailure(event.completion, e.conflicts.join(', '));
      } else {
        final message = 'שגיאה בעדכון שיבוץ: $e';
        _emitOrLog(emit, AssignmentError(message));
        _completeActionFailure(event.completion, message);
      }
    }
  }

  /// Delete assignment
  Future<void> _onDeleteAssignment(
    DeleteAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    // Store previous state BEFORE any emit
    final previousState = state;

    _emitOrLog(emit, const AssignmentOperating('deleting'));

    try {
      // Read before deletion so the extra-past event cache can be refreshed.
      final assignmentToDelete = await _repository.getAssignmentById(event.id);

      await _repository.deleteAssignment(event.id);

      _syncAttendeesForAffectedEvents(previousAssignment: assignmentToDelete);
      if (assignmentToDelete != null) {
        await _refreshExtraPastEvent(assignmentToDelete.eventId);
      }

      _emitOrLog(emit, const AssignmentOperationSuccess('השיבוץ נמחק בהצלחה'));
      _completeActionSuccess(event.completion, 'השיבוץ נמחק בהצלחה');

      // Check if we need to reload based on view type
      // For slots view: Real-time stream handles updates automatically
      // For list view: Need to restart the listener
      if (previousState is AssignmentsLoaded) {
        // Restart real-time listener based on current filter
        final currentState = previousState;
        if (currentState.filterType == 'event' &&
            currentState.filterId != null) {
          add(LoadAssignmentsByEvent(currentState.filterId!));
        } else if (currentState.filterType == 'person' &&
            currentState.filterId != null) {
          add(LoadAssignmentsByPerson(currentState.filterId!));
        } else {
          add(const LoadAssignments());
        }
      } else if (previousState is AssignmentSlotsLoaded) {
        add(RebuildAssignmentSlots(
          preservedFilter: previousState.selectedEventIds,
        ));
      } else {
        // Only reload if not in slots view (real-time stream handles slots view)
        add(const LoadAssignments());
      }
      // If previousState is AssignmentSlotsLoaded, do nothing - real-time stream will handle it
    } catch (e) {
      final message = 'שגיאה במחיקת שיבוץ: $e';
      _emitOrLog(emit, AssignmentError(message));
      _completeActionFailure(event.completion, message);
    }
  }

  /// Update assignment status
  Future<void> _onUpdateAssignmentStatus(
    UpdateAssignmentStatus event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentOperating('updating'));

    try {
      await _repository.updateAssignmentStatus(event.id, event.status);
      _emitOrLog(
          emit, const AssignmentOperationSuccess('סטטוס השיבוץ עודכן בהצלחה'));

      // Restart real-time listener based on current filter
      if (state is AssignmentsLoaded) {
        final currentState = state as AssignmentsLoaded;
        if (currentState.filterType == 'event' &&
            currentState.filterId != null) {
          add(LoadAssignmentsByEvent(currentState.filterId!));
        } else if (currentState.filterType == 'person' &&
            currentState.filterId != null) {
          add(LoadAssignmentsByPerson(currentState.filterId!));
        } else {
          add(const LoadAssignments());
        }
      } else {
        add(const LoadAssignments());
      }
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בעדכון סטטוס: $e'));
    }
  }

  /// Confirm assignment
  Future<void> _onConfirmAssignment(
    ConfirmAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    add(UpdateAssignmentStatus(event.id, AssignmentStatus.confirmed));
  }

  /// Decline assignment
  Future<void> _onDeclineAssignment(
    DeclineAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    add(UpdateAssignmentStatus(event.id, AssignmentStatus.declined));
  }

  /// Load assignments with conflicts
  Future<void> _onLoadAssignmentsWithConflicts(
    LoadAssignmentsWithConflicts event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();
      await _cancelListSubscriptions();

      final assignments = await _repository.getAssignmentsWithConflicts();

      if (assignments.isEmpty) {
        _emitOrLog(emit, const AssignmentsEmpty('אין שיבוצים עם קונפליקטים'));
      } else {
        _emitOrLog(emit, AssignmentsLoaded.withCounts(assignments));
      }
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Load event assignment statistics
  Future<void> _onLoadEventAssignmentStats(
    LoadEventAssignmentStats event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();
      await _cancelListSubscriptions();

      final stats = await _repository.getEventAssignmentStats(event.eventId);
      _emitOrLog(emit, EventAssignmentStatsLoaded(event.eventId, stats));
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת סטטיסטיקות: $e'));
    }
  }

  /// Refresh assignments
  Future<void> _onRefreshAssignments(
    RefreshAssignments event,
    Emitter<AssignmentState> emit,
  ) async {
    // Simply reload based on current state
    if (state is AssignmentsLoaded) {
      final currentState = state as AssignmentsLoaded;
      if (currentState.filterType == 'event' && currentState.filterId != null) {
        add(LoadAssignmentsByEvent(currentState.filterId!));
      } else if (currentState.filterType == 'person' &&
          currentState.filterId != null) {
        add(LoadAssignmentsByPerson(currentState.filterId!));
      } else {
        add(const LoadAssignments());
      }
    } else {
      add(const LoadAssignments());
    }
  }

  /// Load assignment slots for grid view with real-time updates
  /// Rebuilds slots whenever assignments, team members, OR events change
  Future<void> _onLoadAssignmentSlots(
    LoadAssignmentSlots event,
    Emitter<AssignmentState> emit,
  ) async {
    // Preserve the current filter from state BEFORE emitting loading
    final currentFilter = state is AssignmentSlotsLoaded
        ? (state as AssignmentSlotsLoaded).selectedEventIds
        : _currentEventFilter; // use remembered value as fallback

    // Keep the internal filter in sync
    _currentEventFilter = currentFilter;

    _emitOrLog(emit, const AssignmentLoading());

    try {
      // Cancel any existing subscriptions
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();
      await _cancelListSubscriptions();

      // OPTIMIZATION: Use time window instead of loading all events/assignments
      // This reduces initial load from 5000+ assignments to ~500 (90% reduction)
      const pastWindow = Duration(days: 90); // 3 months back
      const futureWindow = Duration(days: 180); // 6 months forward

      final now = DateTime.now();
      final windowStart = now.subtract(pastWindow);
      final windowEnd = now.add(futureWindow);

      // Stream-first load: do NOT seed these with awaited one-shot .get()s.
      // The first `.get()` on a cold Firestore WebChannel parks ~30s (see the
      // assignments note below); the watchX listeners subscribed just below
      // deliver the exact same data in ~100ms. Clear any stale data from a
      // previous load — the streams refill these on their first emit.
      _windowMembersMap.clear();
      _windowEventsMap.clear();
      _cachedRoles = const [];

      // Arm the first-paint gate. Held until the roles, events, AND assignments
      // streams have EACH delivered once, so the first AssignmentSlotsLoaded is
      // fully populated instead of flashing an empty/partial grid. (Members are
      // intentionally excluded — assignments carry populated teamMember
      // relations, so names render without the map; available-member lists fill
      // a beat later and aren't visible until a slot is tapped.) The three
      // stream listeners below flip these true.
      _slotsRolesReady = false;
      _slotsEventsReady = false;
      _slotsAssignmentsReady = false;
      _slotsMembersReady = false;

      // Reset past-history pagination on every (re)load, incl. toggling past.
      _slotsWindowStart = windowStart;
      _extraPastEventsMap.clear();
      _extraPastAssignments.clear();
      _extraPastRowsRevealed = 0;
      _oldestLoadedEventStart =
          windowStart; // fetch events strictly older than the window
      _pastPagingExhausted = false;

      // First paint comes from the assignments STREAM's first emit — NOT an
      // awaited one-shot getAssignmentsInTimeWindow(). A one-shot `.get()` can
      // park ~30s on this web setup (WebChannel handshake) while `.snapshots()`
      // returns the same data in ~90ms; gating first paint on the get froze the
      // spinner for the full park. `.snapshots()` fires immediately with current
      // data, and watchAssignmentsInTimeWindow emits on the first chunk (no
      // wait-for-all), so the listener below both paints initially and stays
      // live. See memory: firestore-stream-first-first-paint.
      //
      // Subscribe to real-time updates on assignments within time window
      _assignmentSubscription = _repository
          .watchAssignmentsInTimeWindow(
        windowStart: windowStart,
        windowEnd: windowEnd,
      )
          .listen(
        (assignments) {
          // Cache current assignments for rebuild purposes
          _repository.cacheCurrentAssignments(assignments);
          _slotsAssignmentsReady =
              true; // first-paint gate: assignments arrived
          // Rebuild slots using cached data - use _currentEventFilter to preserve user's filter
          add(RebuildAssignmentSlotsFromData(assignments, _windowEventsMap,
              _windowMembersMap, _currentEventFilter));
        },
        onError: (e) {
          _emitOrLog(emit, AssignmentError('שגיאה בהאזנה לשיבוצים: $e'));
        },
      );

      // Also listen for team member changes
      _teamMemberSubscription = _teamRepository.watchTeamMembers().listen(
        (updatedMembers) {
          // Update member cache
          _windowMembersMap.clear();
          _windowMembersMap.addAll({for (var tm in updatedMembers) tm.id: tm});
          // Reported on the state as `membersLoaded`. Set even when the list is
          // empty or every member is unavailable: the screen waits for the
          // stream to deliver, not for anyone to be available.
          _slotsMembersReady = true;
          // Assignments are kept live by the watchAssignmentsInTimeWindow listener
          // (the source of truth); reuse its cache instead of re-querying.
          final currentAssignments = _repository.getCurrentAssignments();
          add(RebuildAssignmentSlotsFromData(currentAssignments,
              _windowEventsMap, _windowMembersMap, _currentEventFilter));
        },
        onError: (e) {
          _emitOrLog(emit, AssignmentError('שגיאה בהאזנה לחברי צוות: $e'));
        },
      );

      // Also listen for event changes within time window
      _eventSubscription = _eventRepository
          .watchEventsByDateRange(
        windowStart,
        windowEnd,
      )
          .listen(
        (updatedEvents) {
          // Update event cache
          _windowEventsMap.clear();
          _windowEventsMap.addAll({for (var e in updatedEvents) e.id: e});
          _slotsEventsReady = true; // first-paint gate: events arrived

          // Assignments are kept live by the watchAssignmentsInTimeWindow listener
          // (the source of truth); reuse its cache instead of re-querying.
          final currentAssignments = _repository.getCurrentAssignments();
          add(RebuildAssignmentSlotsFromData(currentAssignments,
              _windowEventsMap, _windowMembersMap, _currentEventFilter));
        },
        onError: (e) {
          _emitOrLog(emit, AssignmentError('שגיאה בהאזנה לאירועים: $e'));
        },
      );

      // Also listen for role changes
      _roleSubscription = _roleRepository.watchRoles().listen(
        (updatedRoles) {
          // When roles change (rename/reorder/add/archive), refresh the cache
          // from the stream payload so the rebuild reflects the change. This is
          // the ONLY place roles are refreshed after the initial load; the
          // rebuild handler never re-fetches them. watchRoles() emits the same
          // set getAllRoles() returns, so caching the payload directly is safe.
          // Assignments are kept live by the watchAssignmentsInTimeWindow
          // listener (the source of truth); reuse its cache instead of
          // re-querying.
          _cachedRoles = updatedRoles;
          _slotsRolesReady = true; // first-paint gate: roles arrived
          final currentAssignments = _repository.getCurrentAssignments();
          add(RebuildAssignmentSlotsFromData(currentAssignments,
              _windowEventsMap, _windowMembersMap, _currentEventFilter));
        },
        onError: (e) {
          _emitOrLog(emit, AssignmentError('שגיאה בהאזנה לתפקידים: $e'));
        },
      );
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Keep [_lastLoadedSlots] in sync with every emitted
  /// `AssignmentSlotsLoaded` so [lastLoadedSlots] can serve the last-known
  /// grid even when the current state is something else (see that getter).
  @override
  void onChange(Change<AssignmentState> change) {
    super.onChange(change);
    final next = change.nextState;
    if (next is AssignmentSlotsLoaded) {
      _lastLoadedSlots = next.slots;
    }
  }

  @override
  Future<void> close() async {
    await _cancelSlotsSubscriptions();
    await _cancelUserAssignmentsSubscriptions();
    await _cancelListSubscriptions();
    return super.close();
  }

  Future<void> _cancelSlotsSubscriptions() async {
    await _assignmentSubscription?.cancel();
    _assignmentSubscription = null;
    await _teamMemberSubscription?.cancel();
    _teamMemberSubscription = null;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    await _roleSubscription?.cancel();
    _roleSubscription = null;
  }

  Future<void> _cancelUserAssignmentsSubscriptions() async {
    await _userAssignmentSubscription?.cancel();
    _userAssignmentSubscription = null;
    await _userEventSubscription?.cancel();
    _userEventSubscription = null;
  }

  /// Cancel the list-mode (all / by-event / by-person) stream. Closing the
  /// controller completes the pending emit.forEach in _streamAssignmentsList,
  /// so the corresponding load handler returns instead of emitting into a state
  /// that now belongs to a different view mode.
  Future<void> _cancelListSubscriptions() async {
    await _listAssignmentSubscription?.cancel();
    _listAssignmentSubscription = null;
    await _listAssignmentController?.close();
    _listAssignmentController = null;
  }

  void _completeActionSuccess(
    CrudActionCompleter? completion, [
    String? message,
  ]) {
    completeCrudAction(completion, CrudActionResult.success(message));
  }

  void _completeActionFailure(
    CrudActionCompleter? completion,
    String message,
  ) {
    completeCrudAction(completion, CrudActionResult.failure(message));
  }

  /// Emit [next] unless it is Equatable-equal to [state], in which case log
  /// a warning and skip — surfacing the silent-drop that flutter_bloc would
  /// otherwise perform invisibly.
  void _emitOrLog(Emitter<AssignmentState> emit, AssignmentState next) {
    if (next == state) {
      Logger.warning('AssignmentBloc no-emit', const {
        'reason': 'equatable-equal',
      });
      return;
    }
    emit(next);
  }

  /// Resolve a Role for an assignment's roleType key. Uses the roles cache
  /// (which includes archived roles). If the role was PERMANENTLY deleted,
  /// synthesize a display-only Role so the assignment still renders a name.
  Role _resolveRoleForKey(String key) {
    for (final role in _cachedRoles) {
      if (role.key == key) return role;
    }
    String hebrew;
    try {
      hebrew = RoleTypeExtension.fromString(key).hebrewName;
    } catch (_) {
      hebrew = key; // unknown key → show the raw key rather than crash
    }
    // Deterministic per key so two rebuilds produce an EQUAL synthesized Role
    // (Role.props includes createdAt/updatedAt); otherwise _emitOrLog's
    // no-op suppression breaks for any event with a deleted-role assignment.
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    return Role(
      id: key,
      key: key,
      hebrewName: hebrew,
      isVisible: false,
      isArchived: true,
      sortOrder: 1 << 20, // sort after all real roles
      createdAt: epoch,
      updatedAt: epoch,
    );
  }

  /// Build "off-quota" rows for every [eventAssignments] entry whose id is NOT
  /// in [placedAssignmentIds] (i.e. it never landed in a normal quota slot).
  List<AssignmentSlot> _buildOffQuotaSlots(
    Event event,
    List<Assignment> eventAssignments,
    Set<String> placedAssignmentIds,
  ) {
    final result = <AssignmentSlot>[];
    for (final assignment in eventAssignments) {
      if (placedAssignmentIds.contains(assignment.id)) continue;
      result.add(AssignmentSlot(
        event: event,
        role: _resolveRoleForKey(assignment.roleType),
        slotIndex: assignment.slotIndex,
        currentAssignment: assignment,
        availableMembers: const [],
        alreadyAssignedMembers: const [],
        isOffQuota: true,
      ));
    }
    return result;
  }

  /// Task 7 (SG7): synthesize a display-only, note-only row for each staged
  /// slot-annotation DELETE (`desired == null`) for [role] that has fallen
  /// out of the rendered range — `slotIndex >= renderCount`, so the per-role
  /// `for (i in [0, renderCount))` loop (just above each call site) never
  /// builds it a normal row. `_stageSlotAnnotationCleanup` (SG6) stages
  /// exactly this kind of entry when a quota reduction orphans a note (no
  /// surviving gap for it to drift onto via `computeSlotAnnotationNormalization`),
  /// but until now that made the pending removal invisible — nothing rendered
  /// at that slotIndex to show it on. This is the fix.
  ///
  /// Mirrors [_buildOffQuotaSlots]'s shape (`isOffQuota: true`, so it stays
  /// out of quota/double-assignment/same-day math exactly like a real
  /// off-quota row) but — unlike a real off-quota ASSIGNMENT row —
  /// `currentAssignment` stays null; the row exists only to show the
  /// `baseline` note via `gapAnnotation` so the admin can see and Save/Discard
  /// it. The screen (`_buildSlotRow`) intercepts `isOffQuota &&
  /// currentAssignment == null && gapAnnotation != null` BEFORE
  /// `_buildOffQuotaRow`, which force-unwraps `currentAssignment!` and would
  /// otherwise crash on this note-only slot.
  ///
  /// Two guards beyond the brief's literal `slotIndex >= requiredCount`, both
  /// defending against rendering the same slotIndex twice:
  /// - `renderCount` (not `requiredCount`) is the actual cutoff, so a
  ///   slotIndex a staged manual-add already extended the grid to cover
  ///   (which DOES get a normal row from the loop above) is never
  ///   double-rendered here too.
  /// - [roleAssignments] (this role's real, DB-backed assignments — filled OR
  ///   already off-quota) is checked too: a dormant carry-back note that goes
  ///   orphan on a slotIndex a REAL assignment still occupies must not spawn a
  ///   second row next to the one `_buildOffQuotaSlots` already renders for
  ///   that assignment.
  List<AssignmentSlot> _buildOrphanedAnnotationSlots(
    Event event,
    Role role,
    int renderCount,
    List<Assignment> roleAssignments,
  ) {
    // Every out-of-range slot this role has a note on — STORED or merely
    // STAGED. Both sources matter, and for different bugs:
    // - stored: an orphaned note must outlive any staged entry, or discarding
    //   the staged removal deletes the only thing drawing its row while the
    //   note stays in the DB (invisible, and back if the quota is raised).
    // - staged: a note typed onto a row that a LATER quota reduction removed
    //   has nothing stored behind it, and used to vanish while staying staged
    //   — a dirty screen with nothing to show for it.
    final indices = <int>{};
    event.slotAnnotations.forEach((key, stored) {
      final parsed = parseSlotAnnotationKey(key);
      if (parsed != null && parsed.roleKey == role.key && !stored.isEmpty) {
        indices.add(parsed.slotIndex);
      }
    });
    for (final s in _stagedSlotAnnotations.values) {
      if (s.eventId == event.id && s.roleType == role.key) {
        indices.add(s.slotIndex);
      }
    }

    final result = <AssignmentSlot>[];
    for (final slotIndex in indices.toList()..sort()) {
      if (slotIndex < renderCount) continue; // already has a normal row
      if (roleAssignments.any((a) => a.slotIndex == slotIndex)) {
        continue; // a real assignment already renders this slotIndex
      }
      final stored =
          event.slotAnnotations[slotAnnotationKey(role.key, slotIndex)];
      final staged = _stagedSlotAnnotations[
          StagedAssignmentChange.slotKeyFor(event.id, role.key, slotIndex)];
      // A staged EDIT shows its new text; a staged DELETE keeps showing the
      // note it is about to remove (that IS the pending-removal row); with
      // nothing staged the stored note shows as a plain out-of-quota row.
      final shown = staged == null ? stored : (staged.desired ?? stored);
      if (shown == null || shown.isEmpty) continue; // nothing to show
      result.add(AssignmentSlot(
        event: event,
        role: role,
        slotIndex: slotIndex,
        currentAssignment: null,
        availableMembers: const [],
        alreadyAssignedMembers: const [],
        isOffQuota: true,
        gapAnnotation: (
          annotation: shown,
          sourceKey: slotAnnotationKey(role.key, slotIndex),
        ),
      ));
    }
    return result;
  }

  int _compareAssignmentSlots(AssignmentSlot a, AssignmentSlot b) {
    // Past ON → newest→oldest so "load older" reads downward (like /db);
    // Past OFF (default/upcoming view) → oldest→newest, unchanged.
    final eventCompare = FilterPersistence.showPastEvents
        ? compareEventsChronologicallyDescending(a.event, b.event)
        : compareEventsChronologically(a.event, b.event);
    if (eventCompare != 0) {
      return eventCompare;
    }

    final eventNameCompare = a.event.name.compareTo(b.event.name);
    if (eventNameCompare != 0) {
      return eventNameCompare;
    }

    // Off-quota rows sort AFTER their event's normal rows.
    if (a.isOffQuota != b.isOffQuota) {
      return a.isOffQuota ? 1 : -1;
    }

    final roleOrderCompare = a.role.sortOrder.compareTo(b.role.sortOrder);
    if (roleOrderCompare != 0) {
      return roleOrderCompare;
    }

    final roleKeyCompare = a.role.key.compareTo(b.role.key);
    if (roleKeyCompare != 0) {
      return roleKeyCompare;
    }

    final slotIndexCompare = a.slotIndex.compareTo(b.slotIndex);
    if (slotIndexCompare != 0) {
      return slotIndexCompare;
    }

    final memberNameCompare = (a.currentAssignment?.teamMemberName ?? '')
        .compareTo(b.currentAssignment?.teamMemberName ?? '');
    if (memberNameCompare != 0) {
      return memberNameCompare;
    }

    return (a.currentAssignment?.id ?? '')
        .compareTo(b.currentAssignment?.id ?? '');
  }

  /// Get slot key for AssignmentSlot
  String _getSlotKey(AssignmentSlot slot) {
    return '${slot.event.id}_${slot.role.key}_${slot.slotIndex}';
  }

  /// Apply optimistic update to a specific slot only
  List<AssignmentSlot> _applyOptimisticUpdate(
    List<AssignmentSlot> slots,
    String targetSlotKey,
    Assignment? optimisticAssignment, {
    required bool isDelete,
  }) {
    return slots.map((slot) {
      if (slot.isOffQuota) return slot;

      // For all other slots, keep database state as-is
      if (_getSlotKey(slot) != targetSlotKey) return slot;

      // This is the target slot - apply the optimistic change.
      if (isDelete) return _emptied(slot);

      // The database member lists are deliberately carried over untouched.
      // sameDayOtherEvents is deliberately NOT: an update swaps the occupant,
      // and the mark on this slot belongs to the person on their way out —
      // carrying it over would pin their events on the incoming person. Cleared
      // here, then recomputed from the database on the next stream emit, exactly
      // as in _mergeSlotsWithOptimisticUpdates.
      return slot.copyWith(
        currentAssignment: optimisticAssignment,
        clearCurrentAssignment: optimisticAssignment == null,
        sameDayOtherEvents: const [],
      );
    }).toList();
  }

  /// Merge slots from database with pending optimistic operations
  /// Also recalculates member availability for affected events
  List<AssignmentSlot> _mergeSlotsWithOptimisticUpdates(
    List<AssignmentSlot> databaseSlots,
    Map<String, PendingOperation> pendingOperations,
  ) {
    if (pendingOperations.isEmpty) {
      return databaseSlots;
    }

    // Remove expired operations (older than 5 seconds)
    final activeOperations = Map<String, PendingOperation>.fromEntries(
      pendingOperations.entries.where((entry) => !entry.value.isExpired),
    );

    // CRITICAL FIX: Track slots with delete operations (including expired ones)
    // This ensures deleted slots stay empty even after operations expire
    // IMPORTANT: Only include a slot in deletedSlots if the CURRENT operation is DELETE
    // If a slot has CREATE/UPDATE, it's not deleted even if there was an old DELETE op
    final deletedSlots = <String>{}; // Set of slotKeys that were deleted
    for (final operation in pendingOperations.values) {
      if (operation.type == PendingOperationType.deleteAssignment) {
        deletedSlots.add(operation.slotKey);
      } else if (operation.type == PendingOperationType.createAssignment ||
          operation.type == PendingOperationType.updateAssignment) {
        // Slot has CREATE/UPDATE, so it's NOT deleted (remove from set if present)
        deletedSlots.remove(operation.slotKey);
      }
    }

    // Group pending operations by event ID (only active ones for processing)
    final operationsByEvent = <String, List<PendingOperation>>{};
    for (final operation in activeOperations.values) {
      final eventId = operation.slotKey.split('_')[0];
      operationsByEvent.putIfAbsent(eventId, () => []).add(operation);
    }

    // CRITICAL FIX: Also add events that have deleted slots, even if no active ops
    // This ensures member lists are recalculated even after operations expire
    for (final slotKey in deletedSlots) {
      final eventId = slotKey.split('_')[0];
      operationsByEvent.putIfAbsent(
          eventId, () => []); // Add empty list if not present
    }

    // Build a map of slots by event for efficient updates
    final slotsByEvent = <String, List<AssignmentSlot>>{};
    for (final slot in databaseSlots) {
      slotsByEvent.putIfAbsent(slot.event.id, () => []).add(slot);
    }

    // Process each event that has pending operations
    for (final entry in operationsByEvent.entries) {
      final eventId = entry.key;
      final operations = entry.value;
      final eventSlots = slotsByEvent[eventId] ?? [];

      if (eventSlots.isEmpty) continue;

      // CRITICAL FIX: Rebuild effectiveAssignedMemberIds from scratch to avoid cross-slot interference
      // Instead of modifying a set incrementally (which can remove members from wrong slots),
      // we build a fresh map of which member is assigned to which slot.

      // Map: slotKey -> member ID (null if empty)
      final slotAssignments = <String, String?>{};

      // Start with database assignments
      for (final slot in eventSlots) {
        if (slot.isOffQuota) continue;
        final slotKey = _getSlotKey(slot);
        slotAssignments[slotKey] = slot.currentAssignment?.teamMemberId;
      }

      // Apply pending operations (this overrides DB state for specific slots).
      //
      // A staged DELETION (StageSlotDeletion) is checked FIRST and frees the
      // slot HERE regardless of the operation's type. _stagedAsPendingOperations
      // deliberately keeps a staged deletion's PendingOperation as an
      // update/createAssignment with the ORIGINAL member as its
      // optimisticAssignment — that's what lets the row below (the
      // "apply optimistic currentAssignment changes" pass) keep rendering the
      // red-stripe/still-visible-until-Save state. But for THIS event's
      // assignedMemberIds (who counts as already assigned, gating every OTHER
      // slot's availableMembers/alreadyAssignedMembers split), a staged
      // deletion means the member will be gone at Save — exactly like a staged
      // clear — so they must be freed for reassignment within this event
      // immediately. Mirrors _stagedEffectiveAssignments' clear-or-
      // markedForDeletion exclusion (applied there to the raw assignment list
      // instead of this per-slot map).
      for (final operation in operations) {
        final slotKey = operation.slotKey;

        if (operation.type == PendingOperationType.deleteAssignment ||
            (_stagedChanges[slotKey]?.markedForDeletion ?? false)) {
          slotAssignments[slotKey] = null; // Slot is now empty (or will be at Save)
        } else if (operation.type == PendingOperationType.createAssignment ||
            operation.type == PendingOperationType.updateAssignment) {
          if (operation.optimisticAssignment != null) {
            slotAssignments[slotKey] =
                operation.optimisticAssignment!.teamMemberId;
          }
        }
      }

      // Collect all non-null member IDs
      final effectiveAssignedMemberIds = slotAssignments.values
          .where((id) => id != null)
          .cast<String>()
          .toSet();

      // Recalculate member availability for all slots in this event.
      // Indexed, not indexOf: AssignmentSlot is Equatable, so indexOf matches by
      // VALUE and would rewrite the wrong row the moment two slots compared
      // equal.
      for (var i = 0; i < eventSlots.length; i++) {
        final slot = eventSlots[i];
        if (slot.isOffQuota) continue;

        // Build new member lists based on effective assigned IDs
        final availableMembersMap = <String, TeamMember>{};
        final alreadyAssignedMembersMap = <String, TeamMember>{};

        // Combine all members from both lists
        final allMembers = [
          ...slot.availableMembers,
          ...slot.alreadyAssignedMembers,
        ];

        for (final member in allMembers) {
          // Check capability
          if (!member.canPerformRole(slot.role.key)) continue;

          // Available for the whole event, or blocked only by pending
          // constraints (offered with a "!")
          final isAvailable = member.isOfferableForEvent(slot.event);

          if (!member.allowMultipleAssignments && !isAvailable) {
            continue;
          }

          // Separate based on effective assignment status
          if (member.allowMultipleAssignments) {
            availableMembersMap[member.id] = member;
          } else if (effectiveAssignedMemberIds.contains(member.id)) {
            alreadyAssignedMembersMap[member.id] = member;
          } else {
            availableMembersMap[member.id] = member;
          }
        }

        // Update the slot with recalculated member lists.
        // Reset the double-assignment flags — annotateDoubleAssignments below
        // recomputes them (it only ever SETS the flag, never clears it, so the
        // reset here is what lets a no-longer-double assignment go back to
        // false).
        //
        // copyWith, never the raw constructor: a hand-rebuilt slot silently
        // drops every field the call forgets. This loop runs over EVERY slot of
        // any event with a pending operation, and the `operation == null` branch
        // below hands these rebuilt slots straight back — so a raw rebuild here
        // erased sameDayOtherEvents from every row of an event the moment
        // anyone in it was assigned.
        eventSlots[i] = slot.copyWith(
          availableMembers: availableMembersMap.values.toList(),
          alreadyAssignedMembers: alreadyAssignedMembersMap.values.toList(),
          hasDoubleAssignment: false,
          otherRoles: const [],
        );
      }
    }

    // Now apply the optimistic currentAssignment changes
    // After this, we need to re-run double assignment detection for affected events
    final resultSlots = databaseSlots.map((dbSlot) {
      if (dbSlot.isOffQuota) return dbSlot;
      final slotKey = _getSlotKey(dbSlot);
      final operation = activeOperations[slotKey];

      // CRITICAL FIX: Check if this slot was deleted (even if operation expired)
      if (deletedSlots.contains(slotKey)) {
        // This slot was deleted - keep it empty even if DB has old data
        final eventSlots = slotsByEvent[dbSlot.event.id];
        final baseSlot = eventSlots != null
            ? eventSlots.firstWhere(
                (s) =>
                    s.role.key == dbSlot.role.key &&
                    s.slotIndex == dbSlot.slotIndex,
                orElse: () => dbSlot,
              )
            : dbSlot;
        return _emptied(baseSlot);
      }

      if (operation == null) {
        // No pending operation - use updated slot (if it was recalculated) or original
        final eventSlots = slotsByEvent[dbSlot.event.id];
        if (eventSlots != null) {
          final updatedSlot = eventSlots.firstWhere(
            (s) =>
                s.role.key == dbSlot.role.key &&
                s.slotIndex == dbSlot.slotIndex,
            orElse: () => dbSlot,
          );
          return updatedSlot;
        }
        return dbSlot;
      }

      // Apply optimistic operation to this slot
      if (operation.type == PendingOperationType.deleteAssignment) {
        final eventSlots = slotsByEvent[dbSlot.event.id];
        final baseSlot = eventSlots != null
            ? eventSlots.firstWhere(
                (s) =>
                    s.role.key == dbSlot.role.key &&
                    s.slotIndex == dbSlot.slotIndex,
                orElse: () => dbSlot,
              )
            : dbSlot;
        return _emptied(baseSlot);
      } else {
        // Create or Update
        final eventSlots = slotsByEvent[dbSlot.event.id];
        final baseSlot = eventSlots != null
            ? eventSlots.firstWhere(
                (s) =>
                    s.role.key == dbSlot.role.key &&
                    s.slotIndex == dbSlot.slotIndex,
                orElse: () => dbSlot,
              )
            : dbSlot;
        final optimistic = operation.optimisticAssignment;
        // sameDayOtherEvents is cleared, not inherited: an UPDATE swaps the
        // occupant, and baseSlot's mark describes the person on their way OUT.
        // This function cannot recompute the incoming person's mark (it has no
        // access to the full event/assignment window), and inheriting the old
        // one would pin the wrong events on the wrong person. Empty is the
        // honest answer until the stream re-emits — see the note below.
        // hasDoubleAssignment/otherRoles need no such care: they are recomputed
        // wholesale by annotateDoubleAssignments below.
        //
        // gapAnnotation must honor its own "null when filled" invariant too:
        // an optimistic FILL (optimistic != null) clears it, since baseSlot's
        // gapAnnotation was populated from the (still-empty-in-DB) build and
        // would otherwise leak through onto a now-filled row. An optimistic
        // CLEAR-back-to-empty (optimistic == null) instead KEEPS baseSlot's
        // gapAnnotation (bare `null` param -> copyWith preserves it) so the
        // re-emptied slot still shows its annotation.
        return baseSlot.copyWith(
          currentAssignment: optimistic,
          clearCurrentAssignment: optimistic == null,
          sameDayOtherEvents: const [],
          gapAnnotation: optimistic != null ? () => null : null,
        );
      }
    }).toList();

    // Re-run double-assignment detection over the merged result, using the very
    // same pass the two slot-build paths run, so the grid cannot disagree with
    // itself about who is double-booked.
    //
    // Deliberately NOT recomputed here: sameDayOtherEvents. Deriving it needs
    // the full event + assignment window, which the merge does not have; all it
    // can do is carry through what the database slot already worked out (hence
    // the copyWith calls above — a raw rebuild drops it). The practical effect
    // is that a newly-assigned person's OWN mark appears one stream emit later,
    // while every already-marked row keeps its mark throughout. The same lag
    // has a symmetric half in the other direction: when M is instead REMOVED
    // from E (a delete, or an update that swaps M out), M's row in the OTHER
    // event O still names E until the stream re-emits — a stale mark, not a
    // missing one, and mildly worse. Both directions are bounded by the same
    // Firestore round-trip and the feature is advisory, so this is fine to
    // ship: the admin was already warned at assign time by the
    // "בעלי מגבלות / שבץ בכל זאת" dialog. Do not "fix" this by hand-rebuilding
    // slots here — that is exactly what dropped the field in the first place.
    return annotateDoubleAssignments(resultSlots);
  }

  /// A slot with its assignment removed, keeping everything the row still needs
  /// (member lists, same-day candidate info). The double-assignment flags and
  /// sameDayOtherEvents go with the person who left: both describe the occupant,
  /// and AssignmentSlot documents sameDayOtherEvents as empty on an unfilled
  /// slot, so keeping it would paint a mark on an empty row.
  AssignmentSlot _emptied(AssignmentSlot slot) => slot.copyWith(
        clearCurrentAssignment: true,
        hasDoubleAssignment: false,
        otherRoles: const [],
        sameDayOtherEvents: const [],
      );

  // ===========================================================================
  // Staged Save
  //
  // Edits are staged in _stagedChanges (not written through to the database)
  // until an explicit Save. Each staged change is keyed by slotKey and mirrored
  // to UserCacheService so an unsaved edit survives a crash/reload.
  // _stagedAsPendingOperations() converts the map to persistent PendingOperations
  // that are layered into _pendingOperations at the two slots-view merge sites
  // (see _syncPendingOperationsWithStaged), so the existing
  // _mergeSlotsWithOptimisticUpdates renders staged edits with no changes to
  // the merge function itself.
  // ===========================================================================

  String _slotKey(AssignmentSlot slot) => StagedAssignmentChange.slotKeyFor(
      slot.event.id, slot.role.key, slot.slotIndex);

  /// Seed a fresh staged change from the slot's current DB occupant, which
  /// becomes the baseline (null occupant => the slot started empty).
  StagedAssignmentChange _seedStaged(AssignmentSlot slot) {
    final db = slot.currentAssignment;
    return StagedAssignmentChange(
      slotKey: _slotKey(slot),
      eventId: slot.event.id,
      roleType: slot.role.key,
      slotIndex: slot.slotIndex,
      desiredMemberId: db?.teamMemberId,
      desiredNotes: db?.notes ?? '',
      desiredSemanticLabelId: db?.semanticLabelId,
      desiredAltPhone: db?.alternativePhoneNumber,
      desiredAltName: db?.alternativeContactName,
      // The hours go with the slot's occupant: desired starts as what is stored,
      // so a Save that did not touch them sends back exactly that. A new
      // occupant gets the hours chosen for them, or none
      // (see _upsertStagedMember).
      desiredCustomStartAt: db?.customStartAt,
      desiredCustomEndAt: db?.customEndAt,
      baselineAssignmentId: db?.id,
      baselineMemberId: db?.teamMemberId,
      baselineNotes: db?.notes ?? '',
      baselineSemanticLabelId: db?.semanticLabelId,
      baselineAltPhone: db?.alternativePhoneNumber,
      baselineAltName: db?.alternativeContactName,
      baselineCustomStartAt: db?.customStartAt,
      baselineCustomEndAt: db?.customEndAt,
      desiredAssignmentId: db?.id ?? const Uuid().v4(),
      stagedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// Store [change] under [key], or drop it if it reverts to baseline; then
  /// mirror to cache. Awaited by callers (never left fire-and-forget) so the
  /// cache reliably reflects the latest state for crash-recovery.
  ///
  /// Task 12 (carry): when a revert-to-baseline empties out the LAST staged
  /// change for [change]'s (event, role), also drop that role's captured
  /// `_baselineQuota` entry — mirroring the per-role clear
  /// [_onDiscardStagedSlot] already does. Without this, a stale baseline
  /// from this reverted session would leak into the next staging session on
  /// the same role (mis-deriving its quota / a phantom type-G conflict).
  Future<void> _commitStaged(String key, StagedAssignmentChange change) async {
    if (change.matchesBaseline) {
      _stagedChanges.remove(key);
      final roleStillStaged = _stagedChanges.values.any((c) =>
          c.eventId == change.eventId && c.roleType == change.roleType);
      if (!roleStillStaged) {
        _baselineQuota.remove(_eventRoleKey(change.eventId, change.roleType));
      }
    } else {
      _stagedChanges[key] = change;
    }
    await _persistStaged();
  }

  /// Stage a member fill/swap/clear (member == null => clear).
  ///
  /// The hours go with the occupant. When [setsHours] the slot gets
  /// [customStartAt] / [customEndAt] (both null = the event's own hours), and
  /// so do the incoming member's other slots in the event
  /// ([otherSlotsHeldBy]), each keeping its own notes, label and phone.
  /// Otherwise a different occupant (or none) starts without hours of their
  /// own: they are never inherited from the one before. Re-staging the same
  /// occupant keeps theirs, and the slot's stored occupant picked back gets
  /// their stored hours back when they share hours with no other role in the
  /// event (with other roles, the screen's hours step decides).
  Future<void> _upsertStagedMember(
    AssignmentSlot slot,
    TeamMember? member, {
    required bool setsHours,
    String? customStartAt,
    String? customEndAt,
    List<String> approveConstraintIds = const [],
  }) async {
    final memberId = member?.id;
    final key = _slotKey(slot);
    final existing = _stagedChanges[key];
    final base = existing ?? _seedStaged(slot);
    // Approvals belong to the member they were chosen for: a new pick
    // replaces them, a clear drops them.
    var next = base.copyWith(
      desiredMemberId: () => memberId,
      approveConstraintIds: memberId == null ? const [] : approveConstraintIds,
    );
    if (setsHours) {
      next = next.copyWith(
        desiredCustomStartAt: () => customStartAt,
        desiredCustomEndAt: () => customEndAt,
      );
    } else if (memberId != base.desiredMemberId) {
      // Picking the slot's stored occupant back, when they share hours with
      // no other role in the event, puts their stored hours back here.
      final storedOccupantBack = member != null &&
          memberId == base.baselineMemberId &&
          _rolesSharingHours(member, eventId: slot.event.id, ownKey: key)
              .isEmpty;
      next = next.copyWith(
        desiredCustomStartAt: () =>
            storedOccupantBack ? base.baselineCustomStartAt : null,
        desiredCustomEndAt: () =>
            storedOccupantBack ? base.baselineCustomEndAt : null,
      );
    }
    // Carry-over (spec §9): filling a previously-empty, annotated gap seeds the
    // job's note + label onto the new assignment. Only on the FIRST staging of
    // this slot (existing == null), when actually filling (memberId != null),
    // and the slot has no DB occupant.
    final ann = slot.gapAnnotation?.annotation;
    if (existing == null &&
        memberId != null &&
        slot.currentAssignment == null &&
        ann != null &&
        !ann.isEmpty) {
      next = next.copyWith(
        desiredNotes: ann.note,
        desiredSemanticLabelId: () => ann.labelId,
      );
    }
    await _commitStaged(key, next);

    if (setsHours && member != null) {
      await _stageHoursOn(
        _otherSlotsHeldBy(
          member.id,
          eventId: slot.event.id,
          ownKey: key,
          knownMember: member,
        ),
        customStartAt: customStartAt,
        customEndAt: customEndAt,
      );
    }
  }

  /// Stage [customStartAt] / [customEndAt] as the hours of each of [slots],
  /// leaving everything else on them (occupant, notes, label, phone) as staged
  /// or stored.
  Future<void> _stageHoursOn(
    List<AssignmentSlot> slots, {
    required String? customStartAt,
    required String? customEndAt,
  }) async {
    for (final slot in slots) {
      final key = _slotKey(slot);
      final base = _stagedChanges[key] ?? _seedStaged(slot);
      await _commitStaged(
        key,
        base.copyWith(
          desiredCustomStartAt: () => customStartAt,
          desiredCustomEndAt: () => customEndAt,
        ),
      );
    }
  }

  /// Who will hold [slot] once the staged changes are saved: the staged
  /// occupant when the slot has a staged change (none for a staged clear or a
  /// staged deletion), else the stored one.
  String? _effectiveOccupantId(AssignmentSlot slot) {
    final staged = _stagedChanges[_slotKey(slot)];
    if (staged == null) return slot.currentAssignment?.teamMemberId;
    return staged.markedForDeletion ? null : staged.desiredMemberId;
  }

  /// The other slots of [slot]'s event that [slot]'s occupant holds as well, by
  /// effective occupant (see [_effectiveOccupantId]), taken from the grid as
  /// last emitted.
  ///
  /// These are the slots whose custom hours must change together with [slot]'s:
  /// the backend refuses a Save that leaves one member with different hours in
  /// the roles they hold in one event. Empty when the slot has no occupant, and
  /// for a member who may hold several roles with hours of their own
  /// (`allowMultipleAssignments`).
  List<AssignmentSlot> otherSlotsOfSameMember(AssignmentSlot slot) {
    final memberId = _effectiveOccupantId(slot);
    if (memberId == null) return const [];
    return _otherSlotsHeldBy(
      memberId,
      eventId: slot.event.id,
      ownKey: _slotKey(slot),
      knownMember: slot.currentAssignment?.teamMember,
    );
  }

  /// The slots of [eventId], other than the one keyed [ownKey], whose
  /// effective occupant is [memberId]; empty for a member who may hold several
  /// roles with hours of their own. [knownMember] is looked at only when the
  /// window's member list does not have [memberId].
  List<AssignmentSlot> _otherSlotsHeldBy(
    String memberId, {
    required String eventId,
    required String ownKey,
    TeamMember? knownMember,
  }) {
    final member = _windowMembersMap[memberId] ??
        (knownMember?.id == memberId ? knownMember : null);
    if (member?.allowMultipleAssignments ?? false) return const [];

    final seenKeys = {ownKey};
    return [
      for (final other in lastLoadedSlots)
        if (other.event.id == eventId &&
            _effectiveOccupantId(other) == memberId &&
            seenKeys.add(_slotKey(other)))
          other,
    ];
  }

  /// The custom hours [slot]'s occupant will hold there once the staged
  /// changes are saved: the staged hours when the slot has a staged change,
  /// else the stored ones. Null when the slot will have no occupant, and when
  /// the hours are none or cannot be used.
  WallInterval? effectiveCustomWindow(AssignmentSlot slot) {
    if (_effectiveOccupantId(slot) == null) return null;
    final staged = _stagedChanges[_slotKey(slot)];
    if (staged != null) {
      return customHoursInterval(
          staged.desiredCustomStartAt, staged.desiredCustomEndAt);
    }
    return slot.currentAssignment?.customWindow;
  }

  /// The slots of [slot]'s event, other than [slot], that [member] will hold
  /// once the staged changes are saved: the roles whose hours change together
  /// with the hours [member] gets in [slot]. Empty for a member flagged
  /// `allowMultipleAssignments`, whose roles keep hours of their own.
  List<AssignmentSlot> otherSlotsHeldBy(
          TeamMember member, AssignmentSlot slot) =>
      _otherSlotsHeldBy(
        member.id,
        eventId: slot.event.id,
        ownKey: _slotKey(slot),
        knownMember: member,
      );

  /// The hours [member] already holds on another role of [slot]'s event once
  /// the staged changes are saved (see [_rolesSharingHours]): the first usable
  /// ones, or null when there are none, and for a member flagged
  /// `allowMultipleAssignments`.
  WallInterval? hoursHeldElsewhere(TeamMember member, AssignmentSlot slot) =>
      firstCustomWindow(_rolesSharingHours(member,
          eventId: slot.event.id, ownKey: _slotKey(slot)));

  /// The assignments [member] will hold in [eventId] once the staged changes
  /// are saved, other than the one in the slot keyed [ownKey]: the roles whose
  /// hours must equal theirs in that slot. Empty for a member flagged
  /// `allowMultipleAssignments`, whose roles keep hours of their own.
  ///
  /// Read from every stored row (not the grid, which the event filter can
  /// narrow to other events) with the staged changes laid over them.
  List<Assignment> _rolesSharingHours(
    TeamMember member, {
    required String eventId,
    required String ownKey,
  }) {
    final known = _windowMembersMap[member.id] ?? member;
    if (known.allowMultipleAssignments) return const [];
    final effective = _stagedEffectiveAssignments([
      ..._repository.getCurrentAssignments(),
      ..._extraPastAssignments,
    ]);
    return [
      for (final assignment in effective)
        if (assignment.eventId == eventId &&
            assignment.teamMemberId == member.id &&
            StagedAssignmentChange.slotKeyFor(assignment.eventId,
                    assignment.roleType, assignment.slotIndex) !=
                ownKey)
          assignment,
    ];
  }

  /// Stage a notes/label/alt-phone edit (member left unchanged). When
  /// [setsHours] the slot's custom hours are set to [customStartAt] /
  /// [customEndAt] (both null = no hours of their own) and so are those of the
  /// member's other slots in the event ([otherSlotsOfSameMember]): they change
  /// in the one staged Save, each keeping its own notes, label, phone and
  /// occupant.
  Future<void> _upsertStagedNotes(
    AssignmentSlot slot,
    String notes,
    String? labelId,
    String? altPhone,
    String? altName, {
    required bool setsHours,
    String? customStartAt,
    String? customEndAt,
  }) async {
    // Siblings are read before this slot is staged: they depend on the
    // occupant, which this edit does not change.
    final siblings =
        setsHours ? otherSlotsOfSameMember(slot) : const <AssignmentSlot>[];
    final key = _slotKey(slot);
    final base = _stagedChanges[key] ?? _seedStaged(slot);
    var next = base.copyWith(
      desiredNotes: notes,
      desiredSemanticLabelId: () => labelId,
      desiredAltPhone: () => altPhone,
      desiredAltName: () => altName,
    );
    if (setsHours) {
      next = next.copyWith(
        desiredCustomStartAt: () => customStartAt,
        desiredCustomEndAt: () => customEndAt,
      );
    }
    await _commitStaged(key, next);

    await _stageHoursOn(
      siblings,
      customStartAt: customStartAt,
      customEndAt: customEndAt,
    );
  }

  /// Task 12: persists BOTH the staged-change list and the derived-quota
  /// `_baselineQuota` snapshot, wrapped in one JSON object, so a reload can
  /// restore the REAL baseline captured at first quota-touch instead of
  /// re-deriving one from whatever the live DB quota happens to be later.
  Future<void> _persistStaged() async {
    final payload = jsonEncode({
      'changes': _stagedChanges.values.map((c) => c.toJson()).toList(),
      'baselineQuota': _baselineQuota,
      'slotAnnotations':
          _stagedSlotAnnotations.values.map((s) => s.toJson()).toList(),
    });
    await _userCache.savePendingAssignmentChanges(payload);
  }

  String _eventRoleKey(String eventId, String roleType) =>
      '${eventId}_$roleType';

  int _liveQuota(String eventId, String roleType) {
    final ev = _windowEventsMap[eventId] ?? _extraPastEventsMap[eventId];
    return ev?.roleRequirements[roleType] ?? 0;
  }

  int _baselineQuotaFor(String eventId, String roleType) {
    final key = _eventRoleKey(eventId, roleType);
    return _baselineQuota.putIfAbsent(key, () => _liveQuota(eventId, roleType));
  }

  /// The captured baseline quota if one was seeded, else the live DB quota.
  /// Read-only: unlike [_baselineQuotaFor] this does NOT seed the map, so the
  /// per-role derived-quota reads (called on every grid rebuild by Task 7)
  /// stay side-effect-free.
  int _resolvedBaseline(String eventId, String roleType) =>
      _baselineQuota[_eventRoleKey(eventId, roleType)] ??
      _liveQuota(eventId, roleType);

  /// Staged manual-adds (used by Task 7 rendering to know how many extra
  /// rows to draw for a role) — counted via the EXPLICIT
  /// [StagedAssignmentChange.isManualAdd] flag, never inferred from a slot's
  /// position relative to `_baselineQuota`.
  ///
  /// Returns 0 when `_baselineQuota` was never explicitly seeded for this
  /// (event, role) — i.e. neither `StageManualAdd` nor `StageSlotDeletion`
  /// has ever touched it. Kept as defense-in-depth even though a manual-add
  /// always seeds the baseline itself (`_onStageManualAdd` calls
  /// `_baselineQuotaFor` before staging), so this guard should never actually
  /// exclude a real manual-add in practice.
  ///
  /// A position-based heuristic (`baselineMemberId == null && slotIndex >=
  /// resolvedBaseline`) used to stand in for this flag, but it broke the
  /// moment a role's quota changed via the (immediate) event form while a
  /// staged change already existed on that role: the baseline snapshot goes
  /// stale, and a later ORDINARY `StageMemberChange` fill landing at/above
  /// the stale baseline was misclassified as a manual add — inflating the
  /// rendered slot count with a phantom row. See
  /// assignment_bloc_quota_staging_test.dart, "a quota raise via the event
  /// form during a staged deletion does not miscount the next ordinary fill
  /// as a manual add (no phantom row)".
  int _stagedAddCount(String eventId, String roleType) {
    final key = _eventRoleKey(eventId, roleType);
    if (_baselineQuota[key] == null) return 0;
    return _stagedChanges.values
        .where((c) =>
            c.eventId == eventId &&
            c.roleType == roleType &&
            !c.markedForDeletion &&
            c.isManualAdd)
        .length;
  }

  int _inQuotaDeletionCount(String eventId, String roleType) {
    final baseline = _resolvedBaseline(eventId, roleType);
    return _stagedChanges.values
        .where((c) =>
            c.eventId == eventId &&
            c.roleType == roleType &&
            c.markedForDeletion &&
            c.slotIndex < baseline)
        .length;
  }

  /// The admin's intended quota for a role = baseline + adds − in-quota
  /// deletions, clamped to a sane [0, 999] range. `.toInt()` is required
  /// because `num.clamp()` (inherited by `int`) returns `num`, not `int` —
  /// see the same pattern in CalendarSyncBloc's poll-backoff clamp.
  int derivedQuota(String eventId, String roleType) {
    final baseline = _resolvedBaseline(eventId, roleType);
    return (baseline +
            _stagedAddCount(eventId, roleType) -
            _inQuotaDeletionCount(eventId, roleType))
        .clamp(0, 999)
        .toInt();
  }

  /// Convert staged changes to persistent PendingOperations for the merge.
  /// Pure function of _stagedChanges — no side effects on _pendingOperations
  /// (see _syncPendingOperationsWithStaged for how the two are reconciled).
  Map<String, PendingOperation> _stagedAsPendingOperations() {
    final ops = <String, PendingOperation>{};
    _stagedChanges.forEach((key, c) {
      final PendingOperationType type;
      Assignment? optimistic;
      if (c.isClear) {
        type = PendingOperationType.deleteAssignment;
      } else {
        type = c.baselineMemberId == null
            ? PendingOperationType.createAssignment
            : PendingOperationType.updateAssignment;
        optimistic = Assignment(
          id: c.desiredAssignmentId,
          eventId: c.eventId,
          teamMemberId: c.desiredMemberId!,
          roleType: c.roleType,
          slotIndex: c.slotIndex,
          status: AssignmentStatus.confirmed,
          notes: c.desiredNotes,
          semanticLabelId: c.desiredSemanticLabelId,
          alternativePhoneNumber: c.desiredAltPhone,
          alternativeContactName: c.desiredAltName,
          customStartAt: c.desiredCustomStartAt,
          customEndAt: c.desiredCustomEndAt,
          createdAt: DateTime.fromMillisecondsSinceEpoch(c.stagedAtMillis),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(c.stagedAtMillis),
          teamMember: _windowMembersMap[c.desiredMemberId],
        );
      }
      ops[key] = PendingOperation(
        id: key,
        type: type,
        slotKey: key,
        optimisticAssignment: optimistic,
        timestamp: DateTime.fromMillisecondsSinceEpoch(c.stagedAtMillis),
        persistent: true,
      );
    });
    return ops;
  }

  /// The DB assignments with the in-memory staged changes applied, so cross-event
  /// availability (same-day booking) reflects the admin's unsaved edits. Used
  /// for the same-day availability computation in slot-building and for the
  /// roles a member's custom hours are shared across ([_rolesSharingHours]) —
  /// NOT for save/conflict logic, which compares staged desired vs the RAW DB.
  List<Assignment> _stagedEffectiveAssignments(List<Assignment> dbAssignments) {
    if (_stagedChanges.isEmpty) return dbAssignments;
    final stagedKeys = _stagedChanges.keys.toSet();
    final result = <Assignment>[
      // keep every DB assignment whose slot the admin did NOT stage
      for (final a in dbAssignments)
        if (!stagedKeys.contains(
            StagedAssignmentChange.slotKeyFor(a.eventId, a.roleType, a.slotIndex)))
          a,
    ];
    // add the desired assignment for every staged fill/swap (staged CLEARs and
    // staged DELETIONS add nothing — a staged deletion frees the member for
    // same-day availability, since the assignment will be gone at Save, even
    // though its desiredMemberId is still set (kept only for rendering the
    // red-stripe row) so isClear alone does not catch it).
    for (final c in _stagedChanges.values) {
      if (c.isClear || c.markedForDeletion) continue;
      result.add(Assignment(
        id: c.desiredAssignmentId,
        eventId: c.eventId,
        teamMemberId: c.desiredMemberId!,
        roleType: c.roleType,
        slotIndex: c.slotIndex,
        status: AssignmentStatus.confirmed,
        notes: c.desiredNotes,
        semanticLabelId: c.desiredSemanticLabelId,
        alternativePhoneNumber: c.desiredAltPhone,
        alternativeContactName: c.desiredAltName,
        customStartAt: c.desiredCustomStartAt,
        customEndAt: c.desiredCustomEndAt,
        createdAt: DateTime.fromMillisecondsSinceEpoch(c.stagedAtMillis),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(c.stagedAtMillis),
        teamMember: _windowMembersMap[c.desiredMemberId],
      ));
    }
    return result;
  }

  /// The gap annotation to render for a slot: the STAGED edit if one exists
  /// (so a pending edit shows immediately), else the reconciled DB value.
  ResolvedGapAnnotation? _effectiveGapAnnotation(
      String eventId, String roleKey, int slotIndex, ResolvedGapAnnotation? reconciled) {
    final key = StagedAssignmentChange.slotKeyFor(eventId, roleKey, slotIndex);
    final staged = _stagedSlotAnnotations[key];
    if (staged == null) {
      // Approach A: a stored note that a LIVE staged edit already owns via its
      // staleKey must NOT also render as its own gap. Repro: a drifted note is
      // edited on its drifted display slot (edit keyed there, staleKey = the
      // stored key), then a quota bump makes that stored key canonical again on
      // a DIFFERENT slot. Without this, the edit shows on the old slot AND the
      // original value resurfaces here — a phantom duplicate — and Save would
      // then delete THIS note via the (now cross-slot) stale key.
      if (reconciled != null &&
          _stagedEditClaimsSourceKey(eventId, reconciled.sourceKey)) {
        return null;
      }
      return reconciled;
    }
    if (staged.desired == null) return null; // staged delete → show nothing
    final ownKey = slotAnnotationKey(roleKey, slotIndex);
    return (annotation: staged.desired!, sourceKey: staged.staleKey ?? ownKey);
  }

  /// True when some LIVE staged annotation edit for [eventId] already owns the
  /// stored key [sourceKey] via its `staleKey` (a drifted note it will re-key
  /// or delete on Save). The staleKey encodes role#index, so a match is
  /// same-role by construction. See Approach A in [_effectiveGapAnnotation].
  bool _stagedEditClaimsSourceKey(String eventId, String sourceKey) {
    for (final s in _stagedSlotAnnotations.values) {
      if (s.eventId == eventId && s.staleKey == sourceKey) return true;
    }
    return false;
  }

  /// Reconcile `_pendingOperations` with the current staged-changes snapshot,
  /// called immediately before each slots-view merge call.
  ///
  /// This is NOT a blind `_pendingOperations = _stagedAsPendingOperations()`
  /// replace: the (dormant in production, but still exercised by
  /// assignment_bloc_slots_refetch_test.dart) Optimistic* handlers also live
  /// in `_pendingOperations`, tagged `persistent: false`. A blind replace
  /// would wipe their in-flight entries the moment any stream event triggers
  /// a rebuild while a write is in flight. Staged entries are tagged
  /// `persistent: true` (see _stagedAsPendingOperations), so reconciliation
  /// strips only previously-staged entries (preventing a discarded/changed
  /// staged slot from lingering) before overlaying the fresh snapshot —
  /// non-persistent (Optimistic*-owned) entries are left untouched. The two
  /// mechanisms coexist in the same map.
  void _syncPendingOperationsWithStaged() {
    _pendingOperations = Map<String, PendingOperation>.from(_pendingOperations)
      ..removeWhere((_, op) => op.persistent)
      ..addAll(_stagedAsPendingOperations());
  }

  Future<void> _onStageMemberChange(
      StageMemberChange event, Emitter<AssignmentState> emit) async {
    await _upsertStagedMember(
      event.slot,
      event.member,
      setsHours: event.setsCustomHours,
      customStartAt: event.customStartAt,
      customEndAt: event.customEndAt,
      approveConstraintIds: event.approveConstraintIds,
    );
    Logger.action('stage:member', {
      'slot': _slotKey(event.slot),
      'from': event.slot.currentAssignment?.teamMemberId ?? 'empty',
      'to': event.member?.id ?? 'CLEARED',
      'setsHours': event.setsCustomHours,
      'stagedCount': _stagedChanges.length,
    });
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  Future<void> _onStageNotesChange(
      StageNotesChange event, Emitter<AssignmentState> emit) async {
    await _upsertStagedNotes(
      event.slot,
      event.notes,
      event.semanticLabelId,
      event.alternativePhoneNumber,
      event.alternativeContactName,
      setsHours: event.setsCustomHours,
      customStartAt: event.customStartAt,
      customEndAt: event.customEndAt,
    );
    Logger.action('stage:notes', {
      'slot': _slotKey(event.slot),
      'setsHours': event.setsCustomHours,
      'stagedCount': _stagedChanges.length,
    });
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  Future<void> _onStageSlotAnnotation(
      StageSlotAnnotation event, Emitter<AssignmentState> emit) async {
    final slot = event.slot;
    final key = _slotKey(slot);
    final note = event.note.trim();
    final desired = (note.isEmpty && event.labelId == null)
        ? null
        : SlotAnnotation(note: note, labelId: event.labelId);
    final existing = _stagedSlotAnnotations[key];
    // Baseline + staleKey are captured ONCE, on the first stage of this slot,
    // from the slot's reconciled DB annotation (slot.gapAnnotation). On a
    // re-edit (existing != null) they are preserved — never re-read from the
    // now-overlaid display value (see Task 3). staleKey carries a drifted
    // source key so Save self-heals the DB key at the same time.
    final SlotAnnotation? baseline;
    final String? staleKey;
    if (existing != null) {
      baseline = existing.baseline;
      staleKey = existing.staleKey;
    } else {
      final resolved = slot.gapAnnotation;
      baseline = resolved?.annotation;
      final ownKey = slotAnnotationKey(slot.role.key, slot.slotIndex);
      staleKey = (resolved != null && resolved.sourceKey != ownKey)
          ? resolved.sourceKey
          : null;
    }
    final staged = StagedSlotAnnotation(
      eventId: slot.event.id, roleType: slot.role.key, slotIndex: slot.slotIndex,
      desired: desired, baseline: baseline, staleKey: staleKey,
      // A user's own edit is user-OWNED — even when it overwrites a prior
      // auto-staged entry (see the "don't clobber a user edit" guard in
      // _stageSlotAnnotationCleanup) — so editing a re-keyed/orphaned note
      // takes ownership of it and it will never be auto-retracted.
      auto: false);
    // isContentNoop (NOT isNoop): a user who opened the dialog and pressed Save
    // without changing the note/label staged nothing — drop it — even when the
    // stored key drifted (staleKey != null). Re-keying a drifted note is the
    // auto-cleanup's job (it runs on quota changes); it must never surface as a
    // phantom "dirty" mark the admin gets just by reopening + Saving unchanged.
    if (staged.isContentNoop) {
      _stagedSlotAnnotations.remove(key);
    } else {
      _stagedSlotAnnotations[key] = staged;
    }
    await _persistStaged();
    Logger.action('stage:slotAnnotation', {'slot': key, 'stagedCount': _stagedSlotAnnotations.length});
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Slot indices of (eventId, roleType) that carry an UNSAVED staged note —
  /// including a staged CLEAR, which [stagedNoteValuesFor] simply has no value
  /// for. Read by EventFormModal so a quota reduction counts a note the admin
  /// just typed as a note, instead of seeing a "clean" row and binning it.
  Set<int> stagedNoteIndicesFor(String eventId, String roleType) => {
        for (final s in _stagedSlotAnnotations.values)
          if (s.eventId == eventId && s.roleType == roleType) s.slotIndex,
      };

  /// The staged note VALUES for (eventId, roleType), by slot index. A staged
  /// clear is absent here (its slot appears only in [stagedNoteIndicesFor]).
  Map<int, SlotAnnotation> stagedNoteValuesFor(
          String eventId, String roleType) =>
      {
        for (final s in _stagedSlotAnnotations.values)
          if (s.eventId == eventId &&
              s.roleType == roleType &&
              s.desired != null)
            s.slotIndex: s.desired!,
      };

  /// See [ApplyCommittedRowRemoval]: rows are gone from the DB, so staging has
  /// to follow them — drop what sat on a deleted row, shift the rest.
  Future<void> _onApplyCommittedRowRemoval(
      ApplyCommittedRowRemoval event, Emitter<AssignmentState> emit) async {
    final gone = event.deletedIndices;
    if (gone.isEmpty) return;
    int shifted(int index) => index - gone.where((d) => d < index).length;

    bool matches(String eventId, String roleType) =>
        eventId == event.eventId && roleType == event.roleType;

    // Rebuild both staging maps under their new keys in one pass. Entries on a
    // deleted row are dropped; the rest move to their shifted slotIndex.
    final nextAnnotations = <String, StagedSlotAnnotation>{};
    _stagedSlotAnnotations.forEach((key, s) {
      if (!matches(s.eventId, s.roleType)) {
        nextAnnotations[key] = s;
        return;
      }
      if (gone.contains(s.slotIndex)) return; // its row is gone
      final index = shifted(s.slotIndex);
      nextAnnotations[
              StagedAssignmentChange.slotKeyFor(s.eventId, s.roleType, index)] =
          StagedSlotAnnotation(
        eventId: s.eventId,
        roleType: s.roleType,
        slotIndex: index,
        desired: s.desired,
        baseline: s.baseline,
        // The stale key would point at the pre-shift slot; the reindex the
        // event form just performed already moved the stored note.
        staleKey: null,
        auto: s.auto,
      );
    });
    _stagedSlotAnnotations
      ..clear()
      ..addAll(nextAnnotations);

    final nextChanges = <String, StagedAssignmentChange>{};
    _stagedChanges.forEach((key, c) {
      if (!matches(c.eventId, c.roleType)) {
        nextChanges[key] = c;
        return;
      }
      if (gone.contains(c.slotIndex)) return;
      final index = shifted(c.slotIndex);
      final nextKey =
          StagedAssignmentChange.slotKeyFor(c.eventId, c.roleType, index);
      // slotKey/slotIndex are identity, so copyWith deliberately can't move
      // them — rebuild the entry at its new row, everything else verbatim.
      nextChanges[nextKey] = StagedAssignmentChange(
        slotKey: nextKey,
        eventId: c.eventId,
        roleType: c.roleType,
        slotIndex: index,
        desiredMemberId: c.desiredMemberId,
        desiredNotes: c.desiredNotes,
        desiredSemanticLabelId: c.desiredSemanticLabelId,
        desiredAltPhone: c.desiredAltPhone,
        desiredAltName: c.desiredAltName,
        desiredCustomStartAt: c.desiredCustomStartAt,
        desiredCustomEndAt: c.desiredCustomEndAt,
        baselineAssignmentId: c.baselineAssignmentId,
        baselineMemberId: c.baselineMemberId,
        baselineNotes: c.baselineNotes,
        baselineSemanticLabelId: c.baselineSemanticLabelId,
        baselineAltPhone: c.baselineAltPhone,
        baselineAltName: c.baselineAltName,
        baselineCustomStartAt: c.baselineCustomStartAt,
        baselineCustomEndAt: c.baselineCustomEndAt,
        desiredAssignmentId: c.desiredAssignmentId,
        stagedAtMillis: c.stagedAtMillis,
        markedForDeletion: c.markedForDeletion,
        isManualAdd: c.isManualAdd,
      );
    });
    _stagedChanges
      ..clear()
      ..addAll(nextChanges);

    // The role's quota just changed under any captured baseline; re-seed it to
    // the post-removal value so a staged delta still derives correctly.
    final erk = _eventRoleKey(event.eventId, event.roleType);
    if (_baselineQuota.containsKey(erk)) {
      _baselineQuota[erk] =
          (_baselineQuota[erk]! - gone.length).clamp(0, 999).toInt();
    }

    await _persistStaged();
    Logger.action('stage:applyCommittedRowRemoval', {
      'event': event.eventId,
      'role': event.roleType,
      'deleted': (gone.toList()..sort()),
      'changes': _stagedChanges.length,
      'annotations': _stagedSlotAnnotations.length,
    });
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  Future<void> _onStageSlotDeletion(
      StageSlotDeletion event, Emitter<AssignmentState> emit) async {
    final slot = event.slot;
    // MINOR #4: only an IN-quota deletion changes the derived quota. Seeding the
    // baseline for an OFF-quota-only deletion would make the role type-G-eligible
    // and surface a phantom quota conflict on any concurrent DB quota change
    // (which, per the override default, would then 409). The off-quota delete
    // still applies at Save — the main loop deletes markedForDeletion entries
    // regardless of whether a baseline was seeded — and correctly makes no quota
    // change (derivedQuota falls back to the live quota).
    if (slot.slotIndex < _liveQuota(slot.event.id, slot.role.key)) {
      _baselineQuotaFor(slot.event.id, slot.role.key); // seed baseline (in-quota)
    }
    final key = _slotKey(slot);
    final base = _stagedChanges[key] ?? _seedStaged(slot);
    _stagedChanges[key] = base.copyWith(markedForDeletion: true);
    await _persistStaged();
    Logger.action('stage:delete', {'slot': key, 'stagedCount': _stagedChanges.length});
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  Future<void> _onStageManualAdd(
      StageManualAdd event, Emitter<AssignmentState> emit) async {
    final eventId = event.event.id;
    final role = event.roleType;
    _baselineQuotaFor(eventId, role); // seed baseline
    // Append at the first free index >= liveQuota. Every staged slotIndex for
    // this (event, role) is "used" — INCLUDING markedForDeletion rows: reusing
    // a marked row's index would overwrite its staged entry (losing the delete
    // and leaving two docs at the same event+role+slotIndex on Save), so the
    // deletion flag must NOT be filtered out here.
    final base = _liveQuota(eventId, role);
    final used = _stagedChanges.values
        .where((c) => c.eventId == eventId && c.roleType == role)
        .map((c) => c.slotIndex)
        .toSet();
    var slotIndex = base;
    while (used.contains(slotIndex)) {
      slotIndex++;
    }
    final key = StagedAssignmentChange.slotKeyFor(eventId, role, slotIndex);
    // A member holds one set of hours in an event (unless they may hold
    // several roles with hours of their own), and the backend refuses a Save
    // that splits them: the new slot takes the hours the member already holds
    // there, the same as a direct create inherits them on the backend. The
    // event may be one the screen's filter hides.
    final inherited = firstCustomWindow(
        _rolesSharingHours(event.member, eventId: eventId, ownKey: key));
    _stagedChanges[key] = StagedAssignmentChange(
      slotKey: key, eventId: eventId, roleType: role, slotIndex: slotIndex,
      desiredMemberId: event.member.id, desiredNotes: '',
      desiredSemanticLabelId: null, desiredAltPhone: null,
      desiredAltName: null,
      desiredCustomStartAt:
          inherited == null ? null : formatWallMoment(inherited.start),
      desiredCustomEndAt:
          inherited == null ? null : formatWallMoment(inherited.end),
      // A new slot has no stored hours.
      baselineAssignmentId: null, baselineMemberId: null, baselineNotes: '',
      baselineSemanticLabelId: null, baselineAltPhone: null,
      baselineAltName: null,
      baselineCustomStartAt: null, baselineCustomEndAt: null,
      desiredAssignmentId: const Uuid().v4(),
      stagedAtMillis: DateTime.now().millisecondsSinceEpoch,
      isManualAdd: true,
    );
    await _persistStaged();
    Logger.action('stage:manualAdd', {'slot': key, 'stagedCount': _stagedChanges.length});
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Re-sync `_baselineQuota` to the admin's OWN event-form quota edit so a
  /// staged deletion/add already touching that role applies as a DELTA on the
  /// NEW quota, instead of the stale baseline firing a SPURIOUS type-G "quota
  /// changed" conflict at Save. Dispatched right after the shared event-form
  /// modal saves an edit, from BOTH launch sites (via `EventFormModal.onEventSaved`):
  /// AssignmentListScreen._showEventFormModal and EventListScreen._showEventFormModal.
  ///
  /// For each (role → quota) in [RebaselineQuotasForEvent.newRoleRequirements]:
  /// if `_baselineQuota` ALREADY has an entry for this (event, role) — i.e. the
  /// admin has staged a quota-changing action on it — UPDATE that entry to the
  /// new quota. Roles WITHOUT an existing entry are left alone: their baseline
  /// seeds lazily (from the then-current quota) on first staging, so re-seeding
  /// here would wrongly make an untouched role type-G-eligible.
  ///
  /// The new quotas are taken EXPLICITLY from the event (the modal's saved
  /// `roleRequirements`), never read from `_liveQuota`/`_windowEventsMap`: the
  /// event-stream update that refreshes the live map is async and may not have
  /// landed when this fires, so reading the live map here would race. Using the
  /// inline values is race-free.
  ///
  /// A genuine co-admin quota change arrives via the DB stream WITHOUT this
  /// event, so its baseline stays put and type-G still fires — exactly the
  /// intended contrast.
  Future<void> _onRebaselineQuotasForEvent(
      RebaselineQuotasForEvent event, Emitter<AssignmentState> emit) async {
    var changed = false;
    event.newRoleRequirements.forEach((roleType, quota) {
      final key = _eventRoleKey(event.eventId, roleType);
      // Only re-sync a role that already has a captured baseline (staged
      // quota action). Do NOT seed a new entry for an untouched role.
      if (_baselineQuota.containsKey(key) && _baselineQuota[key] != quota) {
        _baselineQuota[key] = quota;
        changed = true;
      }
    });
    // Persist the re-synced baseline (Task 12 model) so a reload restores the
    // DELTA rather than the stale pre-edit baseline. Only when something moved.
    if (changed) {
      await _persistStaged();
    }

    // Issue-1 fix: STAGE the quota-cleanup deterministically, right here,
    // instead of waiting for the event-stream listener to re-deliver this
    // event with its new roleRequirements. Before this fix, an event-form
    // quota reduction only dispatched RebuildAssignmentSlots (this handler's
    // own trailing `add` below) — the OTHER rebuild handler
    // (_onRebuildAssignmentSlotsFromData) is the only one that calls the
    // cleanup, so the orphan/re-key normalization silently never ran until
    // the Firestore listener happened to re-emit later (Issue 1).
    //
    // Write the just-saved roleRequirements into the cached event ourselves
    // (rather than waiting for the event-stream update) so both the cleanup
    // below and the immediately-following rebuild see the reduced quota. This
    // is NOT the same race the class doc above warns about: that note is
    // about never DERIVING the baseline resync's "new quota" FROM the live
    // map (which may still be stale); here we WRITE the authoritative
    // just-saved values the modal handed us directly INTO the map, so there
    // is nothing to race — no read of the (possibly stale) live map involved.
    final cachedEvent =
        _windowEventsMap[event.eventId] ?? _extraPastEventsMap[event.eventId];
    if (cachedEvent != null) {
      final updatedEvent =
          cachedEvent.copyWith(roleRequirements: event.newRoleRequirements);
      if (_windowEventsMap.containsKey(event.eventId)) {
        _windowEventsMap[event.eventId] = updatedEvent;
      } else {
        _extraPastEventsMap[event.eventId] = updatedEvent;
      }
      final rawAssignmentsForEvent = <Assignment>[
        for (final a in _repository.getCurrentAssignments())
          if (a.eventId == event.eventId) a,
        for (final a in _extraPastAssignments)
          if (a.eventId == event.eventId) a,
      ];
      // Retract any auto-staged cleanup left over for this event (an older
      // build, or a rehydrated cache). Nothing is PROPOSED here any more: the
      // event form already decided which rows the reduction removes and
      // applied it, notes included, so there is no orphan left to clean up.
      await _stageSlotAnnotationCleanup(
          [updatedEvent], rawAssignmentsForEvent);
    }

    Logger.action('stage:rebaselineQuotas', {
      'event': event.eventId,
      'roles': event.newRoleRequirements.keys.toList(),
      'changed': changed,
    });
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Undoing one slot must not leave its member with different hours in the
  /// roles they hold in the event: the hours were staged on every one of them
  /// together (see [_upsertStagedNotes], [_upsertStagedMember]) and the
  /// backend refuses a Save that splits them. So when the [discarded] change
  /// had hours of its own to undo, put a different member on the slot, or
  /// deleted it (the member's other roles could take other hours meanwhile),
  /// each other slot of that member goes back to the member's stored hours,
  /// through [_commitStaged]: a slot with no other staged edit stops being
  /// dirty, one with its own notes / label / phone / occupant edit stays dirty
  /// with only the hours put back. A change that kept both the occupant and
  /// the hours, and a member who may hold several roles with hours of their
  /// own, touch nothing else.
  ///
  /// The member's stored hours on a slot they already held when it was first
  /// touched are that slot's own baseline hours. A slot the member was staged
  /// into since has no stored hours of theirs, and takes the hours the member
  /// holds in the event's stored rows ([_storedHoursOf]): none if they hold no
  /// stored row there.
  ///
  /// Both members the discarded slot could have been edited under are
  /// restored: the one it was staged to ([StagedAssignmentChange.desiredMemberId])
  /// and the one it goes back to ([StagedAssignmentChange.baselineMemberId]).
  /// They differ when the slot was staged as cleared or replaced; a
  /// replacement's chosen hours were staged on the incoming member's other
  /// roles too, and undoing the slot brings the original member back. A
  /// manual add is the exception: it took the member's hours and changed no
  /// other role, so the member it leaves is not restored.
  Future<void> _restoreSiblingHoursAfterDiscard(
      StagedAssignmentChange discarded) async {
    final hoursEdited =
        discarded.desiredCustomStartAt != discarded.baselineCustomStartAt ||
            discarded.desiredCustomEndAt != discarded.baselineCustomEndAt;
    final occupantChanged =
        discarded.desiredMemberId != discarded.baselineMemberId;
    // A staged deletion changes neither, but while it stood the member did
    // not hold the slot, so their other roles were free to take other hours.
    if (!hoursEdited && !occupantChanged && !discarded.markedForDeletion) {
      return;
    }

    final ownKey = discarded.slotKey;
    TeamMember? knownMember;
    for (final slot in lastLoadedSlots) {
      if (_slotKey(slot) == ownKey) {
        knownMember = slot.currentAssignment?.teamMember;
        break;
      }
    }
    final memberIds = <String>{
      // A manual add took the member's hours and pushed none onto their other
      // roles: taking it away leaves those as the admin staged them.
      if (discarded.desiredMemberId != null && !discarded.isManualAdd)
        discarded.desiredMemberId!,
      if (discarded.baselineMemberId != null) discarded.baselineMemberId!,
    };
    for (final memberId in memberIds) {
      final siblings = _otherSlotsHeldBy(
        memberId,
        eventId: discarded.eventId,
        ownKey: ownKey,
        knownMember: knownMember,
      );
      for (final sibling in siblings) {
        final siblingKey = _slotKey(sibling);
        // No staged change: the slot already shows its stored hours.
        final staged = _stagedChanges[siblingKey];
        if (staged == null) continue;
        final restored = staged.baselineMemberId == memberId
            ? (
                start: staged.baselineCustomStartAt,
                end: staged.baselineCustomEndAt,
              )
            : _storedHoursOf(memberId, discarded.eventId);
        await _commitStaged(
          siblingKey,
          staged.copyWith(
            desiredCustomStartAt: () => restored.start,
            desiredCustomEndAt: () => restored.end,
          ),
        );
      }
    }
  }

  /// The hours [memberId] holds in [eventId] as stored: those of the first of
  /// their stored assignments there, or none when they hold none.
  ({String? start, String? end}) _storedHoursOf(
      String memberId, String eventId) {
    for (final stored in [
      ..._repository.getCurrentAssignments(),
      ..._extraPastAssignments,
    ]) {
      if (stored.eventId == eventId && stored.teamMemberId == memberId) {
        return (start: stored.customStartAt, end: stored.customEndAt);
      }
    }
    return (start: null, end: null);
  }

  Future<void> _onDiscardStagedSlot(
      DiscardStagedSlot event, Emitter<AssignmentState> emit) async {
    // A discard must not race an in-flight Save: SaveStagedChanges already
    // captured its own snapshot of creates/updates/deletes before this event
    // is handled, so clearing _stagedChanges here would be silently
    // overridden the moment that write lands — the discard would appear to
    // succeed in the UI but the save writes anyway.
    if (_saveInFlight) return;
    final removed = _stagedChanges.remove(event.slotKey);
    // carry (a): once a role has no staged changes left, drop its captured
    // derived-quota baseline so a discarded session can't leak a stale baseline
    // into the next one (mis-deriving that role's quota). Derive the role from
    // the removed entry's real fields, not by splitting the slot key.
    if (removed != null) {
      final roleStillStaged = _stagedChanges.values.any((c) =>
          c.eventId == removed.eventId && c.roleType == removed.roleType);
      if (!roleStillStaged) {
        _baselineQuota.remove(_eventRoleKey(removed.eventId, removed.roleType));
      }
    }
    _stagedSlotAnnotations.remove(event.slotKey);
    if (removed != null) {
      await _restoreSiblingHoursAfterDiscard(removed);
    }
    await _persistStaged();
    Logger.action('stage:discardSlot', {
      'slot': event.slotKey,
      'changes': _stagedChanges.length,
      'annotations': _stagedSlotAnnotations.length,
    });
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  Future<void> _onDiscardAllStagedChanges(
      DiscardAllStagedChanges event, Emitter<AssignmentState> emit) async {
    // See _onDiscardStagedSlot: guard against discarding while a Save is
    // already converging its own captured snapshot to the DB.
    if (_saveInFlight) return;
    // Report BOTH staged maps: the UI's discard-dialog count is the union of
    // member changes AND slot annotations (stagedSlotKeys), so logging only
    // _stagedChanges here reads as a phantom desync (dialog "1" vs "had: 0")
    // when the sole staged item is an annotation — e.g. an auto re-key staged
    // by a quota change.
    Logger.action('stage:discardAll', {
      'changes': _stagedChanges.length,
      'annotations': _stagedSlotAnnotations.length,
    });
    _stagedChanges.clear();
    _stagedSlotAnnotations.clear();
    // carry (a): a full discard also clears every captured derived-quota
    // baseline, so the next staging session re-seeds from the live DB quota.
    _baselineQuota.clear();
    await _userCache.clearPendingAssignmentChanges();
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Task 12: decodes the persisted payload and restores BOTH the staged
  /// list and the real `_baselineQuota` snapshot captured at stage time — so
  /// a persisted manual-add/deletion survives a reload with the correct
  /// derived quota, without re-deriving a baseline from whatever the LIVE
  /// quota happens to be at reload time (that used to be Task 7's stopgap
  /// reseed loop; it is gone now that the real baseline round-trips).
  ///
  /// Tolerates the OLD format (a bare JSON list, no baseline ever
  /// persisted) for a smooth upgrade: `_baselineQuota` is simply left empty
  /// in that case — any quota-touching staged change in an old cache
  /// re-seeds its baseline from the current live quota the next time it's
  /// touched (StageSlotDeletion/StageManualAdd), same as a brand-new
  /// staging session would. There is nothing better to restore: the old
  /// format never captured a baseline to begin with.
  Future<void> _onRehydrateStagedChanges(
      RehydrateStagedChanges event, Emitter<AssignmentState> emit) async {
    final raw = await _userCache.getPendingAssignmentChanges();
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw);
    final List list;
    if (decoded is List) {
      list = decoded; // legacy format (bare list)
    } else {
      list = (decoded['changes'] as List?) ?? const [];
      _baselineQuota
        ..clear()
        ..addAll(Map<String, int>.from(
            (decoded['baselineQuota'] as Map?)?.cast<String, int>() ??
                const {}));
    }
    _stagedChanges
      ..clear()
      ..addEntries(list
          .map((e) =>
              StagedAssignmentChange.fromJson(e as Map<String, dynamic>))
          .map((c) => MapEntry(c.slotKey, c)));
    _stagedSlotAnnotations
      ..clear()
      ..addEntries(((decoded is Map ? decoded['slotAnnotations'] as List? : null) ?? const [])
          .map((e) => StagedSlotAnnotation.fromJson(e as Map<String, dynamic>))
          .map((s) => MapEntry(
              StagedAssignmentChange.slotKeyFor(s.eventId, s.roleType, s.slotIndex), s)));
    Logger.action('stage:rehydrate', {
      'changes': _stagedChanges.length,
      'annotations': _stagedSlotAnnotations.length,
    });
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Slot keys of dirty rows that would otherwise vanish from the grid
  /// because their underlying slot is gone. Two cases qualify (both require
  /// `desiredMemberId != null` — there is a visible row to keep; a staged
  /// CLEAR's intent IS to remove the row, so that case is always excluded):
  ///
  ///  1. DB-backed: the row WAS anchored to a real DB assignment at stage
  ///     time (`baselineMemberId != null`), but no assignment for that slot
  ///     exists in the current raw DB snapshot (`getCurrentAssignments()` +
  ///     paged extra-past, the same source `classifyStagedConflicts`/Save
  ///     read) — i.e. it was deleted remotely while the row stayed dirty.
  ///  2. Fresh-fill-vanished: the slot started empty (`baselineMemberId ==
  ///     null` — there was never a DB row to lose), but its slot key is no
  ///     longer present in [builtSlots] — e.g. a co-admin shrank the role's
  ///     quota below this slotIndex. A fresh fill whose slot still renders is
  ///     NOT gone — including a manual-add, which renders because the grid
  ///     grows via `_stagedAddCount` for that role; only a fresh fill whose
  ///     slot no longer renders at all qualifies.
  ///
  /// Either way, qualifying rows are kept visible (their staged state) and
  /// marked with the red diagonal-stripe "deleted upstream, kept because
  /// dirty" overlay instead of vanishing (see `_materializeGoneStagedRows`,
  /// which [builtSlots] must also be passed to).
  ///
  /// [builtSlots] must be the SAME built-but-not-yet-materialized slot list
  /// the caller is about to pass to `_materializeGoneStagedRows`, so case 2's
  /// "does it still render" check reflects the actual grid just built, not a
  /// stale or unrelated one.
  Set<String> _computeStagedGoneKeys(List<AssignmentSlot> builtSlots) {
    if (_stagedChanges.isEmpty) return const {};
    final dbKeys = <String>{
      for (final a in [
        ..._repository.getCurrentAssignments(),
        ..._extraPastAssignments,
      ])
        StagedAssignmentChange.slotKeyFor(a.eventId, a.roleType, a.slotIndex),
    };
    final presentKeys = builtSlots.map(_getSlotKey).toSet();
    final gone = <String>{};
    _stagedChanges.forEach((key, c) {
      if (c.desiredMemberId == null) return;
      final dbBackedAndDeleted =
          c.baselineMemberId != null && !dbKeys.contains(key);
      final freshFillVanished =
          c.baselineMemberId == null && !presentKeys.contains(key);
      if (dbBackedAndDeleted || freshFillVanished) {
        gone.add(key);
      }
    });
    return gone;
  }

  /// Slot keys of staged entries currently marked for deletion
  /// (`StageSlotDeletion`) — drives `AssignmentSlotsLoaded.stagedDeletionSlotKeys`.
  /// Pure function of `_stagedChanges`, mirroring `_computeStagedGoneKeys`.
  Set<String> _computeStagedDeletionKeys() {
    if (_stagedChanges.isEmpty) return const {};
    return _stagedChanges.entries
        .where((e) => e.value.markedForDeletion)
        .map((e) => e.key)
        .toSet();
  }

  /// Re-materialize dirty rows whose slot vanished (quota shrank / role removed
  /// under the staged edit) so a remotely-deleted staged change stays VISIBLE —
  /// with the red diagonal-stripe overlay — instead of silently dropping out of
  /// the grid. For each key in [goneKeys] not already represented in [slots],
  /// synthesize an off-quota row from the staged desired state, then re-sort.
  ///
  /// Off-quota (isOffQuota: true) keeps the phantom row OUT of the quota /
  /// double-assignment / availability math, exactly like real off-quota rows.
  /// It is added regardless of the event filter: an unresolved staged edit must
  /// stay reachable to discard or Save. Keys already present in [slots] (the
  /// in-quota case, where the empty quota slot survived + the overlay refilled
  /// it) are skipped — they already render.
  List<AssignmentSlot> _materializeGoneStagedRows(
      List<AssignmentSlot> slots, Set<String> goneKeys) {
    if (goneKeys.isEmpty) return slots;
    final presentKeys = slots.map(_getSlotKey).toSet();
    final synthesized = <AssignmentSlot>[];
    for (final key in goneKeys) {
      if (presentKeys.contains(key)) continue; // already rendered (in-quota)
      final c = _stagedChanges[key];
      if (c == null) continue;
      final event =
          _windowEventsMap[c.eventId] ?? _extraPastEventsMap[c.eventId];
      if (event == null) continue; // cannot render without the event
      final member = c.desiredMemberId == null
          ? null
          : _windowMembersMap[c.desiredMemberId];
      // Deterministic timestamps (the stage-time millis) so two rebuilds of an
      // unchanged staged edit produce an EQUAL synthesized slot — otherwise the
      // Equatable state differs every rebuild and _emitOrLog re-emits endlessly.
      final stagedTs = DateTime.fromMillisecondsSinceEpoch(c.stagedAtMillis);
      final assignment = _assignmentFromStaged(c,
              id: c.desiredAssignmentId,
              createdAt: stagedTs,
              updatedAt: stagedTs)
          .withRelations(event: event, teamMember: member);
      synthesized.add(AssignmentSlot(
        event: event,
        role: _resolveRoleForKey(c.roleType),
        slotIndex: c.slotIndex,
        currentAssignment: assignment,
        availableMembers: const [],
        alreadyAssignedMembers: const [],
        isOffQuota: true,
      ));
    }
    if (synthesized.isEmpty) return slots;
    return [...slots, ...synthesized]..sort(_compareAssignmentSlots);
  }

  /// (eventId, roleType) pairs whose `_baselineQuota` was seeded THIS session
  /// (i.e. touched by StageSlotDeletion/StageManualAdd) — the set of roles a
  /// per-role quota divergence (type-G, in [classifyStagedConflicts]) or a
  /// Save `eventQuotaSet` (in [_onSaveStagedChanges]) applies to. The real
  /// (eventId, roleType) pair for each candidate erk is read from
  /// `_stagedChanges.values`' own fields rather than by splitting the
  /// composite erk string — a role key CAN contain '_', which would make
  /// `erk.split('_')` ambiguous about where eventId ends and roleType
  /// begins. Shared by both call sites so they can never desync on which
  /// erks are "in play" for quota purposes.
  Map<String, ({String eventId, String roleType})> _quotaTouchedRoles() {
    final roles = <String, ({String eventId, String roleType})>{};
    for (final c in _stagedChanges.values) {
      final erk = _eventRoleKey(c.eventId, c.roleType);
      if (_baselineQuota.containsKey(erk)) {
        roles[erk] = (eventId: c.eventId, roleType: c.roleType);
      }
    }
    return roles;
  }

  /// Compare each staged change's baseline to the current DB slots and
  /// return the conflicts to resolve at Save. A slot conflicts when its
  /// current DB occupant/notes differ from the baseline captured at first
  /// touch.
  ///
  /// [currentSlots] (typically `AssignmentSlotsLoaded.slots`) is used ONLY to
  /// check whether the slot still exists in the grid (quota shrink -> D). It
  /// is deliberately NOT used to read the current DB member/notes: every
  /// staged slot renders its OPTIMISTIC (desired) value in `currentSlots`
  /// (see `_mergeSlotsWithOptimisticUpdates`/`_emptied`), which would mask
  /// genuine concurrent DB changes — a staged clear always shows an empty
  /// `currentAssignment` there regardless of what the DB actually holds. The
  /// real current-DB occupant is read from `_repository.getCurrentAssignments()`,
  /// the raw, un-staged snapshot the bloc already keeps live from the
  /// assignments stream.
  List<AssignmentConflict> classifyStagedConflicts(
      List<AssignmentSlot> currentSlots) {
    final slotKeysPresent = currentSlots.map(_getSlotKey).toSet();
    // Union of the live 90-day window cache AND the extra-past cache (rows
    // loaded via "load more history"). The window cache alone misses any
    // paginated-in past row, which would otherwise misclassify a staged edit
    // on that row as targetRemoved (B) and, on override, route it to
    // `creates` with the row's REAL existing id -> backend batch.create on an
    // existing doc -> ALREADY_EXISTS. _extraPastAssignments is strictly older
    // than the window, so no id collisions with getCurrentAssignments.
    final dbByKey = <String, Assignment>{
      for (final a in [
        ..._repository.getCurrentAssignments(),
        ..._extraPastAssignments,
      ])
        StagedAssignmentChange.slotKeyFor(a.eventId, a.roleType, a.slotIndex):
            a,
    };

    final conflicts = <AssignmentConflict>[];

    _stagedChanges.forEach((key, c) {
      // Context header for the conflict row: "<event name> · <role>" so the
      // admin can tell WHICH assignment each conflict is about (several
      // conflicts can otherwise read identically). The event may be out of the
      // live window if it was paged in, so fall back to the extra-past map.
      final conflictEvent =
          _windowEventsMap[c.eventId] ?? _extraPastEventsMap[c.eventId];
      final conflictRoleName = _resolveRoleForKey(c.roleType).hebrewName;
      final conflictTitle = conflictEvent != null
          ? '${conflictEvent.name} · $conflictRoleName'
          : conflictRoleName;

      // D: slot no longer exists (quota shrank / role removed). Two-button:
      // override = create off-quota (handled at Save), takeDb = discard.
      if (!slotKeysPresent.contains(key)) {
        conflicts.add(AssignmentConflict(
          slotKey: key,
          type: AssignmentConflictType.slotVanished,
          title: conflictTitle,
          description:
              'המכסה של "$conflictRoleName" באירוע קטנה, והמשרה ששיבצת אליה כבר לא קיימת.',
          discardOnly: false,
        ));
        return;
      }

      final dbAssignment = dbByKey[key];
      final dbMemberId = dbAssignment?.teamMemberId;
      final dbNotes = dbAssignment?.notes ?? '';
      final dbLabel = dbAssignment?.semanticLabelId;
      final dbAltPhone = dbAssignment?.alternativePhoneNumber;
      final dbAltName = dbAssignment?.alternativeContactName;
      final baselineMember = c.baselineMemberId;

      // No divergence from baseline (member + notes + label + altPhone +
      // hours) => no conflict. Label/altPhone/hours must be included: a
      // concurrent DB change to only one of those (notes/member unchanged) is
      // a real divergence that would otherwise be classified no-conflict and
      // silently overwritten at Save (a Save always sends the hours pair).
      final memberDiverged = dbMemberId != baselineMember;
      final notesDiverged = dbNotes != c.baselineNotes;
      final labelDiverged = dbLabel != c.baselineSemanticLabelId;
      final altPhoneDiverged = dbAltPhone != c.baselineAltPhone;
      final altNameDiverged = dbAltName != c.baselineAltName;
      final hoursDiverged =
          dbAssignment?.customStartAt != c.baselineCustomStartAt ||
              dbAssignment?.customEndAt != c.baselineCustomEndAt;
      if (!memberDiverged &&
          !notesDiverged &&
          !labelDiverged &&
          !altPhoneDiverged &&
          !altNameDiverged &&
          !hoursDiverged) {
        return;
      }

      if (c.isClear) {
        // C: you cleared baseline B, DB now holds a different member.
        if (dbMemberId != null && dbMemberId != baselineMember) {
          conflicts.add(AssignmentConflict(
            slotKey: key,
            type: AssignmentConflictType.clearCollision,
            title: conflictTitle,
            description: 'ניקית שיבוץ שקיים, אך בינתיים שובץ שם אדם אחר ב-DB.',
          ));
        }
        return; // clear + already-empty is satisfied, not a conflict
      }

      if (dbMemberId == null && baselineMember != null) {
        // B: your swap/notes target was deleted.
        conflicts.add(AssignmentConflict(
          slotKey: key,
          type: AssignmentConflictType.targetRemoved,
          title: conflictTitle,
          description: 'השיבוץ ששינית נמחק בינתיים ב-DB.',
        ));
        return;
      }

      if (memberDiverged) {
        // A: slot taken by a different member than your baseline.
        conflicts.add(AssignmentConflict(
          slotKey: key,
          type: AssignmentConflictType.slotTaken,
          title: conflictTitle,
          description: 'המשרה נתפסה: בינתיים שובץ שם אדם אחר ב-DB.',
        ));
        return;
      }

      // F: notes, label, alt-phone or hours changed underneath a non-member
      // edit (member unchanged from baseline, so A/B/C above did not fire).
      // The wording names the hours only when they moved, so the long-standing
      // notes/label message is unchanged for every other case.
      final String fDescription;
      if (!hoursDiverged) {
        fDescription = 'ההערות/הלייבל של השיבוץ שונו בינתיים ב-DB.';
      } else if (notesDiverged ||
          labelDiverged ||
          altPhoneDiverged ||
          altNameDiverged) {
        fDescription = 'ההערות/הלייבל/השעות של השיבוץ שונו בינתיים ב-DB.';
      } else {
        fDescription = 'השעות של השיבוץ שונו בינתיים ב-DB.';
      }
      conflicts.add(AssignmentConflict(
        slotKey: key,
        type: AssignmentConflictType.notesChanged,
        title: conflictTitle,
        description: fDescription,
      ));
    });

    // G: per-role quota divergence — a DIFFERENT axis from the per-slot A-F
    // checks above (those compare a slot's assignee/notes; this compares a
    // role's QUOTA). For every (event, role) that has a captured
    // `_baselineQuota` entry (i.e. StageSlotDeletion/StageManualAdd touched
    // it this session), fire one conflict when the live DB quota moved off
    // that baseline AND still differs from the admin's derived intent — if
    // `derivedQuota == live`, the admin's staged edits already reconcile with
    // the new DB quota on their own, so there is nothing to ask about.
    //
    // The real (eventId, roleType) pair for each candidate erk is read via
    // [_quotaTouchedRoles] — shared with `_onSaveStagedChanges` (same
    // underlying data, same hazard splitting the composite erk string would
    // hit), so classify-time and save-time agree on exactly which erks are
    // "in play" for type-G.
    final quotaConflictRoles = _quotaTouchedRoles();
    quotaConflictRoles.forEach((erk, role) {
      final baseline = _baselineQuota[erk]!;
      final live = _liveQuota(role.eventId, role.roleType);
      final desired = derivedQuota(role.eventId, role.roleType);
      if (live != baseline && desired != live) {
        final ev = _windowEventsMap[role.eventId] ??
            _extraPastEventsMap[role.eventId];
        final roleName = _resolveRoleForKey(role.roleType).hebrewName;
        conflicts.add(AssignmentConflict(
          // MUST be the eventRoleKey (erk), NOT a per-slot key: Task 10's
          // Save reads `resolutions[erk]` at exactly this key to decide
          // whether to skip (takeDb) or emit (overrideDb) this role's
          // eventQuotaSet.
          slotKey: erk,
          type: AssignmentConflictType.quotaChanged,
          title: ev != null ? '${ev.name} · $roleName' : roleName,
          description:
              'המכסה של "$roleName" השתנתה: התחלת מ-$baseline, וכעת ב-DB יש $live.',
        ));
      }
    });

    return conflicts;
  }

  /// Reindex a role's post-save rows after a staged deletion (Save-time only),
  /// VISUAL-ORDER-PRESERVING (Model B): every surviving row shifts up by the
  /// number of deleted rows BELOW it (`deletedIndices`), keeping its relative
  /// position — a filled row never jumps ahead of an empty note-row, and empty
  /// slots stay interleaved where they were. With no empty slots this is exactly
  /// the old contiguous pack; with them it differs (that's the point).
  ///
  /// The rows that will exist for the role = DB survivors (not in [deletes]) +
  /// this role's [creates] (manual-adds appended above the survivors). The
  /// gap-note reindex ([computeNoteReindexAfterDeletion]) uses the IDENTICAL
  /// shift, so notes and assignments move together and can never collide. DB
  /// survivors write back to [updates] (merging into any staged edit already
  /// queued); creates are mutated in place. Reads the raw DB snapshot
  /// (getCurrentAssignments + paged extra-past), the same source the rest of
  /// Save converges against.
  void _reindexRoleAfterDeletion(String eventId, String roleType,
      List<String> deletes, List<Assignment> updates, List<Assignment> creates,
      Set<int> deletedIndices) {
    final deletedIds = deletes.toSet(); // O(1) survivor filtering
    // Union tagged by source: a DB survivor (write back to `updates`) or an
    // index into `creates` (mutate in place).
    final items = <({int slotIndex, Assignment? survivor, int? createIdx})>[];
    for (final a in [
      ..._repository.getCurrentAssignments(),
      ..._extraPastAssignments,
    ]) {
      if (a.eventId == eventId &&
          a.roleType == roleType &&
          !deletedIds.contains(a.id)) {
        items.add((slotIndex: a.slotIndex, survivor: a, createIdx: null));
      }
    }
    for (var i = 0; i < creates.length; i++) {
      if (creates[i].eventId == eventId && creates[i].roleType == roleType) {
        items.add(
            (slotIndex: creates[i].slotIndex, survivor: null, createIdx: i));
      }
    }
    for (final it in items) {
      final newIndex = it.slotIndex -
          deletedIndices.where((d) => d < it.slotIndex).length;
      if (it.slotIndex == newIndex) continue; // already at its shifted index
      if (it.survivor != null) {
        final a = it.survivor!;
        final existing = updates.indexWhere((u) => u.id == a.id);
        if (existing >= 0) {
          updates[existing] = updates[existing].copyWith(slotIndex: newIndex);
        } else {
          updates.add(a.copyWith(slotIndex: newIndex, updatedAt: DateTime.now()));
        }
      } else {
        final ci = it.createIdx!;
        creates[ci] = creates[ci].copyWith(slotIndex: newIndex);
      }
    }
  }

  /// Atomically persist every staged change (see [SaveStagedChanges]).
  ///
  /// Converges each applied staged slot to its desired state against the
  /// CURRENT DB — read from `_repository.getCurrentAssignments()`, the raw
  /// pre-merge cache, exactly as [classifyStagedConflicts] does. This is
  /// deliberate and MUST NOT be read from `state.slots`/`AssignmentSlotsLoaded`:
  /// those slots already have staging overlaid on top
  /// (`_mergeSlotsWithOptimisticUpdates`), so `slot.currentAssignment` is the
  /// MERGED/desired value, not the raw DB doc. Sourcing the DB occupant from
  /// there would mis-route a staged fill into `updates` (updating a document
  /// id that was never written -> batch fails) and would silently drop a
  /// staged clear (the merged slot already reads as empty).
  ///
  /// Fail-loud guarantee: a missing DB row is only ever a legitimate no-op
  /// when the staged change's `baselineMemberId == null` (the slot started
  /// empty — nothing to lose). When `baselineMemberId != null` — the change
  /// is anchored to a member that WAS on the slot — a missing DB row means
  /// the row was deleted from under the edit (e.g. a concurrent co-admin
  /// delete); that case is counted as a skip and surfaced in the completion
  /// message instead of silently vanishing behind `'נשמרו 0 שינויים'`.
  /// Approves the pending constraints in [approvals] (member id → constraint
  /// ids), as the constraints review does: the stored constraint with its
  /// status set to approved, then its calendar sync. A constraint no longer
  /// pending (approved or rejected meanwhile) is left as it is. True when any
  /// approval failed.
  Future<bool> _approveStagedConstraints(
      Map<String, Set<String>> approvals) async {
    var failed = false;
    for (final entry in approvals.entries) {
      try {
        final member = await _teamRepository.getTeamMemberById(entry.key);
        if (member == null) continue;
        for (final constraint in member.constraints) {
          if (!entry.value.contains(constraint.id) || !constraint.isPending()) {
            continue;
          }
          final approved = constraint.copyWith(
            status: ConstraintStatus.approved,
            wasAutoRejectedFromCalendar: false,
          );
          await _teamRepository.database
              .editConstraintById(member.id, constraint.id, approved);
          Logger.action('save:approveConstraint',
              {'memberId': member.id, 'constraintId': constraint.id});
          if (approved.isUnavailability) {
            _calendarSyncBloc?.add(SyncConstraintToCalendar(
              constraintId: constraint.id,
              teamMember: member,
              constraint: approved,
            ));
          }
        }
      } catch (e) {
        failed = true;
        Logger.action('save:approveConstraintFail',
            {'memberId': entry.key, 'error': e.toString()});
      }
    }
    return failed;
  }

  Future<void> _onSaveStagedChanges(
      SaveStagedChanges event, Emitter<AssignmentState> emit) async {
    // Phase 2 (staged gap annotations) can be the ONLY thing staged — this
    // guard must not short-circuit before ever reaching it. `hasStagedChanges`
    // is the union of both maps (see its doc comment), so an annotation-only
    // Save now proceeds through the (empty) assignment partition below and
    // into phase 2.
    if (!hasStagedChanges) {
      _completeActionSuccess(event.completion, 'אין שינויים לשמירה');
      return;
    }
    if (_saveInFlight) {
      _completeActionFailure(event.completion, 'שמירה כבר מתבצעת');
      return;
    }
    _saveInFlight = true;

    final resolutions = event.resolutions ?? const {};
    // Union of the live 90-day window cache AND the extra-past cache (rows
    // loaded via "load more history"). The window cache alone misses any
    // paginated-in past row, which would otherwise misclassify a staged edit
    // on that row as targetRemoved (B) and, on override, route it to
    // `creates` with the row's REAL existing id -> backend batch.create on an
    // existing doc -> ALREADY_EXISTS. _extraPastAssignments is strictly older
    // than the window, so no id collisions with getCurrentAssignments.
    final dbByKey = <String, Assignment>{
      for (final a in [
        ..._repository.getCurrentAssignments(),
        ..._extraPastAssignments,
      ])
        StagedAssignmentChange.slotKeyFor(a.eventId, a.roleType, a.slotIndex):
            a,
    };

    Logger.action('save:start', {
      'changes': _stagedChanges.length,
      'annotations': _stagedSlotAnnotations.length,
      'dbTruth': dbByKey.length,
      'resolutions': resolutions.map((k, v) => MapEntry(k, v.name)),
    });

    final creates = <Assignment>[];
    final updates = <Assignment>[];
    final deletes = <String>[];
    final appliedKeys = <String>[];
    // Note parallel of _reindexRoleAfterDeletion: writes that repack a role's
    // gap notes after a TARGETED row-deletion (deleted row's note dropped,
    // lower rows' notes shift up). Collected during the deletion pass below and
    // applied in the annotation phase (after the assignment batch commits),
    // while _stagedChanges/_baselineQuota are still populated here.
    final noteReindexWrites = <({String eventId, SlotAnnotationWrite write})>[];
    // Staged-annotation slotKeys the repack above absorbed into its own writes
    // (it reindexes the DB+staging layout, so their final value already lands at
    // the SHIFTED key). Phase 2 skips them — writing them at their pre-shift key
    // is exactly the bug the overlay fixes.
    final annotationKeysOwnedByReindex = <String>{};
    // Distinct eventIds this batch writes to (creates/updates/deletes). Used
    // after a successful write to refresh the extra-past cache for any touched
    // event that lives OUTSIDE the live window (paginated in via "load more
    // history") — the live-window stream can't cover those, so without this
    // the grid would revert the edit on the next rebuild (carry b).
    final touchedEventIds = <String>{};
    // Counts staged changes anchored to a real DB member (baselineMemberId
    // != null) whose expected DB row is gone at save time — see the
    // baseline-vs-db branch below. Surfaced in the success message so a real
    // staged edit never disappears behind a silent 'נשמרו 0 שינויים'.
    var skippedNotFound = 0;
    // Pending constraints to approve once the batch commits, by member id
    // ("שבץ ואשר מגבלה"). Only for slots this Save actually writes.
    final constraintApprovals = <String, Set<String>>{};

    for (final entry in _stagedChanges.entries) {
      final key = entry.key;
      final c = entry.value;

      // takeDb => the admin chose to keep the DB state; drop this staged
      // change entirely (no write), but still remove it from staging.
      if (resolutions[key] == ConflictResolution.takeDb) {
        appliedKeys.add(key);
        Logger.action('save:slot', {
          'slot': key,
          'isClear': c.isClear,
          'dbFound': dbByKey[key] != null,
          'decision': 'takeDb-skip',
        });
        continue;
      }

      final dbAssignment = dbByKey[key];
      // The admin explicitly chose "my change wins" (דרוס DB / צור מחוץ למכסה)
      // for this conflict — a deliberate instruction to re-create/keep the
      // change, so it must NOT be intercepted by the skip-not-found safety net.
      final isOverride = resolutions[key] == ConflictResolution.overrideDb;

      // Task 10: a staged swipe-deletion (StageSlotDeletion). Delete its DB row
      // (if still present) and let the post-loop quota/reindex pass renumber the
      // role's survivors + emit the exact quota. A gone DB row is a benign no-op
      // here (the delete already happened, e.g. a concurrent co-admin delete),
      // NOT a skip-not-found loss — so this MUST precede the skip-not-found net
      // (a deletion always has baselineMemberId != null). Placed after the
      // per-slot takeDb check above, so a per-slot takeDb still discards it.
      if (c.markedForDeletion) {
        if (dbAssignment != null) {
          deletes.add(dbAssignment.id);
          touchedEventIds.add(dbAssignment.eventId);
        }
        appliedKeys.add(key);
        Logger.action('save:slot', {
          'slot': key,
          'isClear': c.isClear,
          'dbFound': dbAssignment != null,
          'decision': 'staged-delete',
        });
        continue; // quota + survivor reindex handled in the post-pass below
      }

      String decision;
      if (dbAssignment == null && c.baselineMemberId != null && !isOverride) {
        // LOSSY case (UNRESOLVED): this change is anchored to a member that WAS
        // on the slot (baselineMemberId != null — a clear, a swap, or a
        // notes/label/alt-phone edit), the expected DB row is gone (a concurrent
        // delete by another admin), AND the admin did NOT explicitly override
        // it. Silently creating a fresh row would fabricate an assignment the
        // admin never asked to (re)create. Queue no write, drop the now-
        // meaningless staged entry, and count it so the caller reports the skip
        // instead of a false 'נשמרו 0 שינויים' success. (An explicit override
        // falls through to the create branch below and RE-creates the row —
        // exactly what the admin asked for.)
        skippedNotFound++;
        decision = 'skip-not-found';
      } else if (c.isClear) {
        if (dbAssignment != null) {
          deletes.add(dbAssignment.id);
          touchedEventIds.add(dbAssignment.eventId);
          decision = 'clear-delete';
        } else {
          // baselineMemberId == null here (the branch above already caught
          // the != null case) -> the slot started empty, so a staged clear
          // over an already-empty DB slot is a legitimate no-op, not a loss.
          decision = 'clear-noop';
        }
      } else if (dbAssignment == null) {
        // No DB row: a fresh fill (baseline empty), OR an explicit override of a
        // since-deleted / vanished-slot conflict — RE-create the assignment
        // (in-quota, or off-quota if the slot's quota is gone) from the staged
        // desired member/notes, keeping its original id.
        creates.add(_assignmentFromStaged(c, id: c.desiredAssignmentId));
        touchedEventIds.add(c.eventId);
        decision = 'create';
      } else {
        // Converge the EXISTING DB doc to the desired state, preserving its
        // id and createdAt (the backend `batch.update` writes the full doc,
        // so a fresh createdAt here would silently overwrite the original).
        final update = _assignmentFromStaged(
          c,
          id: dbAssignment.id,
          createdAt: dbAssignment.createdAt,
        );
        // Hours this change never touched are not part of it: send the hours
        // the database holds now, so an override ("דרוס DB") of a notes edit
        // never reverts hours another admin changed meanwhile. Only while the
        // occupant is the one stored: another member's hours never pass on.
        final keepsDbHours = c.desiredCustomStartAt ==
                c.baselineCustomStartAt &&
            c.desiredCustomEndAt == c.baselineCustomEndAt &&
            c.desiredMemberId == c.baselineMemberId &&
            c.desiredMemberId == dbAssignment.teamMemberId;
        updates.add(keepsDbHours
            ? update.copyWith(
                customStartAt: () => dbAssignment.customStartAt,
                customEndAt: () => dbAssignment.customEndAt,
              )
            : update);
        touchedEventIds.add(c.eventId);
        decision = 'update';
      }
      if ((decision == 'create' || decision == 'update') &&
          c.approveConstraintIds.isNotEmpty) {
        constraintApprovals
            .putIfAbsent(c.desiredMemberId!, () => <String>{})
            .addAll(c.approveConstraintIds);
      }
      appliedKeys.add(key);
      Logger.action('save:slot', {
        'slot': key,
        'isClear': c.isClear,
        'dbFound': dbByKey[key] != null,
        'decision': decision,
      });
    }

    // Task 10: roles touched by a staged quota change — a manual-add or an
    // in-quota deletion, the two actions that SEED _baselineQuota. For each,
    // emit an EXACT derived quota target with the captured baseline as the
    // backend concurrency guard's `expected`, and renumber that role's DB
    // survivors contiguous from 0. The (eventId, roleType) pair comes from
    // [_quotaTouchedRoles] — shared with `classifyStagedConflicts` so the two
    // never desync on which erks are "in play". The set record is
    // structurally the repository's EventQuotaSet (no import needed).
    final quotaSets =
        <({String eventId, String roleType, int target, int expected})>[];
    final rolesWithSet = <String>{}; // erk keys that produced a set (carry c)
    final quotaChangedRoles = _quotaTouchedRoles();
    // Map each create back to the staged change that produced it, via its
    // stable desiredAssignmentId (every create is written with `id:
    // c.desiredAssignmentId`, and _reindexRoleAfterDeletion only ever mutates
    // slotIndex, never id) — so maxCreateBound below can tell a quota-raising
    // create (manual-add / override-restore) apart from a normal-fill create
    // (baseline empty, NOT a manual add) that must NOT force the role's quota
    // up. Built once, BEFORE any staged entry is removed later in this method.
    final stagedByDesiredId = <String, StagedAssignmentChange>{
      for (final c in _stagedChanges.values) c.desiredAssignmentId: c,
    };
    quotaChangedRoles.forEach((erk, role) {
      // MINOR #3: a role with an APPLIED staged deletion ALWAYS repacks its
      // survivors + creates, regardless of the quota-set / type-G decision below
      // ("your deletions still apply and survivors still reindex"). A per-SLOT
      // takeDb (resolutions[slotKey]) cancels that specific deletion so it's
      // excluded; a role-level (erk) takeDb does NOT stop the reindex.
      final hadDeletion = _stagedChanges.entries.any((e) =>
          e.value.eventId == role.eventId &&
          e.value.roleType == role.roleType &&
          e.value.markedForDeletion &&
          resolutions[e.key] != ConflictResolution.takeDb);
      if (hadDeletion) {
        // Fix #3: the reindex mutates `updates`/`creates` directly and can be
        // the ONLY write for this event (every markedForDeletion row was
        // already gone, so no delete was queued, yet a survivor still
        // reindexed). Mark the event touched so carry (b) reconciles its stale
        // extra-past cache (no-op for in-window events).
        touchedEventIds.add(role.eventId);
        final baselineForNotes = _baselineQuota[erk]!;
        // The exact deleted IN-quota row indices for this role — the single
        // shift driver for BOTH the assignment reindex and the gap-note reindex,
        // so rows and their notes move together (visual-order-preserving).
        final deletedIndices = <int>{
          for (final e in _stagedChanges.entries)
            if (e.value.eventId == role.eventId &&
                e.value.roleType == role.roleType &&
                e.value.markedForDeletion &&
                resolutions[e.key] != ConflictResolution.takeDb &&
                e.value.slotIndex < baselineForNotes)
              e.value.slotIndex,
        };
        // Runs BEFORE maxCreateBound below so a pure delete+add lands on
        // derivedTarget, not baseline+adds.
        _reindexRoleAfterDeletion(role.eventId, role.roleType, deletes, updates,
            creates, deletedIndices);
        // Gap-note parallel: shift the surviving notes by the same "deleted rows
        // below" mapping, so the DELETED row's note is dropped and lower rows'
        // notes shift up in lockstep with the assignments.
        final evForNotes = _windowEventsMap[role.eventId] ??
            _extraPastEventsMap[role.eventId];
        if (evForNotes != null) {
          // Notes staged in THIS batch are part of the layout the admin sees, so
          // they must shift with their row instead of being written at their
          // pre-shift index (the bug: stage a note on row 2, delete row 1 → the
          // note stayed on row 2 while the repack, blind to it, cleared row 1).
          // Only the reindex's own range [0, baselineForNotes) is overlaid; an
          // entry above it is an out-of-quota orphan delete the repack never
          // touches, so phase 2 still owns it. A legacy staleKey-carrying entry
          // (a drift re-key — no live producer emits one any more) is likewise
          // left to phase 2, which is the only writer that can pass staleKey
          // through.
          final overlay = <int, SlotAnnotation?>{};
          for (final e in _stagedSlotAnnotations.entries) {
            final s = e.value;
            if (s.eventId != role.eventId || s.roleType != role.roleType) {
              continue;
            }
            if (s.slotIndex >= baselineForNotes || s.staleKey != null) continue;
            overlay[s.slotIndex] = s.desired;
            // The repack's writes already converge these slots against the DB;
            // writing the staged entry too would put it back unshifted.
            annotationKeysOwnedByReindex.add(e.key);
          }
          for (final w in computeNoteReindexAfterDeletion(
              evForNotes.slotAnnotations,
              role.roleType,
              baselineForNotes,
              deletedIndices,
              stagedByIndex: overlay)) {
            // A staged entry the overlay could NOT absorb (staleKey re-key)
            // still wins its own slot — phase 2 writes it.
            final parsed = parseSlotAnnotationKey(w.key);
            if (parsed != null) {
              final slotKey = StagedAssignmentChange.slotKeyFor(
                  role.eventId, parsed.roleKey, parsed.slotIndex);
              if (_stagedSlotAnnotations.containsKey(slotKey) &&
                  !annotationKeysOwnedByReindex.contains(slotKey)) {
                continue;
              }
            }
            noteReindexWrites.add((eventId: role.eventId, write: w));
          }
        }
      }

      // A role-level (type-G) takeDb keeps the DB quota: skip the SET. The
      // deletions + survivor reindex above already applied.
      if (resolutions[erk] == ConflictResolution.takeDb) return;
      final baseline = _baselineQuota[erk]!;

      // Resolution-aware add / in-quota-deletion counts (Fix #2): a per-slot
      // takeDb cancels that staged entry, so a cancelled deletion must NOT
      // lower the target and a cancelled add must NOT raise it. Mirrors
      // _stagedAddCount / _inQuotaDeletionCount (EXPLICIT isManualAdd flag,
      // not a slotIndex-vs-baseline heuristic — see StagedAssignmentChange's
      // doc comment) but skips takeDb'd entries — hence NOT the
      // resolution-blind public derivedQuota.
      var adds = 0;
      var inQuotaDeletions = 0;
      for (final e in _stagedChanges.entries) {
        final c = e.value;
        if (c.eventId != role.eventId || c.roleType != role.roleType) continue;
        if (resolutions[e.key] == ConflictResolution.takeDb) continue;
        if (c.markedForDeletion) {
          if (c.slotIndex < baseline) inQuotaDeletions++;
        } else if (c.isManualAdd) {
          adds++;
        }
      }
      final derivedTarget =
          (baseline + adds - inQuotaDeletions).clamp(0, 999).toInt();

      // The target must ALSO fit every create the admin wants IN-quota for this
      // role — an override-restore create (baselineMemberId != null) that the
      // derived counts are blind to (Fix #1), and any manual-add create (which
      // the reindex above already repacked into a freed slot, so this reads its
      // NEW low index — IMPORTANT #2). A NORMAL fill create (isManualAdd ==
      // false && baselineMemberId == null — an ordinary StageMemberChange fill
      // of an empty slot, not a quota-raising intent) is deliberately EXCLUDED:
      // counting it would force the quota up even when the admin's real intent
      // (e.g. overrideDb on a type-G conflict) is a LOWER quota — see the
      // manual-add-flag bugfix tests. Taking the max keeps the SET the single
      // source of truth for the role's quota, so dropping the bump below (carry
      // c) stays safe (target >= max(slotIndex+1) over the role's qualifying
      // creates).
      var maxCreateBound = 0;
      for (final a in creates) {
        if (a.eventId == role.eventId && a.roleType == role.roleType) {
          final staged = stagedByDesiredId[a.id];
          final isManualAdd = staged?.isManualAdd ?? false;
          final isOverrideRestore = staged?.baselineMemberId != null;
          if (!isManualAdd && !isOverrideRestore) continue;
          final bound = a.slotIndex + 1;
          if (bound > maxCreateBound) maxCreateBound = bound;
        }
      }
      final target =
          derivedTarget > maxCreateBound ? derivedTarget : maxCreateBound;

      // CRITICAL #1: on an override (the dialog DEFAULT for a type-G conflict),
      // `expected` MUST be the LIVE DB quota — the backend's
      // planEventQuotaSetWrites rejects (409) a set whose expected != live &&
      // target != live, so a baseline `expected` makes override fail every time.
      // With no override, baseline is the correct optimistic-concurrency guard.
      final expected = resolutions[erk] == ConflictResolution.overrideDb
          ? _liveQuota(role.eventId, role.roleType)
          : baseline;

      quotaSets.add((
        eventId: role.eventId,
        roleType: role.roleType,
        target: target,
        expected: expected,
      ));
      rolesWithSet.add(erk);
    });

    // Restore-to-quota: any create that would land OFF-quota — its slotIndex is
    // at/above the event's CURRENT quota for that role, i.e. an override that
    // re-creates a row whose slot had vanished — asks the backend to raise that
    // role's quota just enough to fit it, ATOMICALLY with the write (one batch),
    // so the row comes back IN-quota instead of off-quota. Keyed per
    // (event, role) to the highest slotIndex+1 needed. The record type is
    // structurally the repository's EventQuotaBump (no import needed).
    final quotaBumpByKey =
        <String, ({String eventId, String roleType, int count})>{};
    for (final a in creates) {
      final ev = _windowEventsMap[a.eventId] ?? _extraPastEventsMap[a.eventId];
      if (ev == null) continue;
      final currentQuota = ev.roleRequirements[a.roleType] ?? 0;
      if (a.slotIndex >= currentQuota) {
        final key = '${a.eventId}_${a.roleType}';
        final needed = a.slotIndex + 1;
        final existing = quotaBumpByKey[key];
        if (existing == null || needed > existing.count) {
          quotaBumpByKey[key] =
              (eventId: a.eventId, roleType: a.roleType, count: needed);
        }
      }
    }
    // carry (c): a role with an exact eventQuotaSet must NOT also get a
    // max-merge bump — the SET already sets that role's quota and wins the
    // batch, and a redundant bump makes the backend read+write the same event
    // twice. quotaBumpByKey is keyed identically to rolesWithSet (erk).
    quotaBumpByKey.removeWhere((k, _) => rolesWithSet.contains(k));
    final eventQuotaBumps = quotaBumpByKey.values.toList();

    _emitOrLog(emit, const AssignmentOperating('saving'));
    try {
      Logger.action('save:batch', {
        'creates': creates
            .map((a) => '${a.roleType}#${a.slotIndex}=${a.teamMemberId}')
            .toList(),
        'updates': updates.map((a) => '${a.id}=>${a.teamMemberId}').toList(),
        'deletes': deletes,
        'quotaBumps': eventQuotaBumps
            .map((b) => '${b.roleType}@${b.eventId}->${b.count}')
            .toList(),
        'quotaSets': quotaSets
            .map((s) => '${s.roleType}@${s.eventId}->${s.target}(exp ${s.expected})')
            .toList(),
      });
      await _repository.saveAssignmentsBatch(
        creates: creates,
        updates: updates,
        deletes: deletes,
        eventQuotaBumps: eventQuotaBumps,
        eventQuotaSets: quotaSets,
      );
      Logger.action('save:done', {
        'written': creates.length + updates.length + deletes.length,
        'skippedNotFound': skippedNotFound,
      });
      // carry (b): out-of-window (paginated-in) past events aren't covered by
      // the live-window stream, so their _extraPastEventsMap/_extraPastAssignments
      // entries would stay stale after this write and the next rebuild would
      // revert the edit. Refresh every touched event (no-op for in-window ones).
      for (final id in touchedEventIds) {
        await _refreshExtraPastEvent(id);
      }
      // MINOR #5: capture the (eventId, roleType) of every applied entry BEFORE
      // removing them, so the per-role baseline clear below can see their fields.
      final appliedRoleErks = <String>{
        for (final k in appliedKeys)
          if (_stagedChanges[k] != null)
            _eventRoleKey(
                _stagedChanges[k]!.eventId, _stagedChanges[k]!.roleType),
      };
      for (final k in appliedKeys) {
        _stagedChanges.remove(k);
      }
      // carry (a) + MINOR #5: drop the captured derived-quota baseline for each
      // FULLY-applied role (all its staged entries applied, none remaining) —
      // NOT only when _stagedChanges emptied entirely. Defense-in-depth: today
      // BOTH Save entry points block the grid during the await (the on-screen
      // Save's AbsorbPointer overlay, and the tab-switch leave-guard's blocking
      // SavingChangesDialog), so nothing can be staged mid-Save and every role
      // is fully applied here. This per-role clear still guards the invariant
      // should a future non-blocking Save path ever leave a survivor in
      // _stagedChanges: a stranded stale baseline would be reused via
      // putIfAbsent on the next stage, mis-deriving quota / raising a phantom
      // type-G conflict.
      for (final erk in appliedRoleErks) {
        final stillStaged = _stagedChanges.values
            .any((c) => _eventRoleKey(c.eventId, c.roleType) == erk);
        if (!stillStaged) _baselineQuota.remove(erk);
      }
      // Re-persist whatever remains in _stagedChanges rather than blanket-
      // clearing the cache. Today both Save entry points block the grid during
      // the await (see the defense-in-depth note above), so nothing is staged
      // mid-Save and _stagedChanges is empty here — _persistStaged() writes `[]`
      // (equivalent to a clear). The re-persist (vs a blanket
      // clearPendingAssignmentChanges()) is kept as defense-in-depth: if a
      // future non-blocking Save path let a new edit be staged after
      // appliedKeys was captured, that survivor stays in _stagedChanges (not in
      // appliedKeys) and must NOT be wiped from crash-recovery.
      await _persistStaged();

      // Phase 2: staged gap-annotation edits. Separate event-doc mutations
      // (NOT part of the atomic assignment batch); run only after the batch
      // committed. A failure here leaves these entries staged for the next
      // Save while the assignment write stands.
      final annotationsWritten =
          _stagedSlotAnnotations.length; // capture before clear
      for (final e in _stagedSlotAnnotations.entries.toList()) {
        // Absorbed by the row-deletion repack below, which writes this note's
        // final value at its SHIFTED key — writing it here too would restore it
        // at the pre-shift index the admin just deleted out from under it.
        if (annotationKeysOwnedByReindex.contains(e.key)) continue;
        final s = e.value;
        final key = slotAnnotationKey(s.roleType, s.slotIndex);
        var desired = s.desired;
        // The note's row may have been removed AFTER it was staged (a quota
        // reduction from the event form, which commits immediately). Writing
        // the note back onto a slot that no longer exists would manufacture the
        // very orphan its out-of-quota row is warning about — a note belongs to
        // its slot and dies with it. Clear whatever is stored there instead, or
        // write nothing at all when there is nothing stored to clear. The bound
        // is the grid's own renderCount, so "has a row" means exactly what the
        // admin sees.
        if (desired != null &&
            s.slotIndex >=
                _liveQuota(s.eventId, s.roleType) +
                    _stagedAddCount(s.eventId, s.roleType)) {
          final ev =
              _windowEventsMap[s.eventId] ?? _extraPastEventsMap[s.eventId];
          final stored = ev?.slotAnnotations[key];
          if (stored == null || stored.isEmpty) continue;
          desired = null;
        }
        await _eventRepository.updateSlotAnnotation(s.eventId, key, desired,
            staleKey: s.staleKey);
      }
      _stagedSlotAnnotations.clear();
      await _persistStaged();

      // Repack gap notes after any targeted row-deletions (computed in the
      // deletion pass above): a deleted row's note is dropped and lower rows'
      // notes shift up, so "swipe-delete the row you meant" keeps the right
      // note — never the highest-index one.
      for (final r in noteReindexWrites) {
        await _eventRepository.updateSlotAnnotation(
            r.eventId, r.write.key, r.write.value,
            staleKey: r.write.staleKey);
      }

      // Phase 3: constraint approvals chosen with an assignment. Like phase 2,
      // after the batch committed; a failure here never undoes the save, it
      // is reported in the message instead.
      final approvalsFailed = await _approveStagedConstraints(constraintApprovals);

      final written =
          creates.length + updates.length + deletes.length + annotationsWritten;
      // Never a bare 'נשמרו 0 שינויים' while a baseline-anchored change was
      // dropped for lack of a DB row: report the skip alongside the write
      // count instead of pretending nothing happened.
      var successMessage = skippedNotFound == 0
          ? 'נשמרו $written שינויים'
          : 'נשמרו $written שינויים · $skippedNotFound דולגו (השיבוץ כבר לא קיים)';
      if (approvalsFailed) {
        successMessage += ' · אישור מגבלה נכשל';
      }
      _completeActionSuccess(event.completion, successMessage);
      add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
    } catch (e) {
      Logger.action('save:fail', {'error': e.toString()});
      _completeActionFailure(event.completion, 'שמירה נכשלה: $e');
      add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
    } finally {
      _saveInFlight = false;
    }
  }

  /// Build the Assignment doc to write for a staged change. [id] is the
  /// target document id (the existing DB doc's id for an update, or the
  /// staged change's stable [StagedAssignmentChange.desiredAssignmentId] for
  /// a create). [createdAt] should be the existing DB doc's createdAt for an
  /// update (preserved, not reset); omitted (defaults to now) for a create.
  Assignment _assignmentFromStaged(
    StagedAssignmentChange c, {
    required String id,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    final now = DateTime.now();
    return Assignment(
      id: id,
      eventId: c.eventId,
      teamMemberId: c.desiredMemberId!,
      roleType: c.roleType,
      slotIndex: c.slotIndex,
      status: AssignmentStatus.confirmed,
      notes: c.desiredNotes,
      semanticLabelId: c.desiredSemanticLabelId,
      alternativePhoneNumber: c.desiredAltPhone,
      alternativeContactName: c.desiredAltName,
      customStartAt: c.desiredCustomStartAt,
      customEndAt: c.desiredCustomEndAt,
      createdAt: createdAt ?? now,
      // updatedAt defaults to now for the Save path (a real write), but callers
      // that render a synthesized row MUST pass a STABLE timestamp: an
      // Equatable Assignment stamped with DateTime.now() on every rebuild would
      // make the slot differ each time and defeat the no-op emit suppression.
      updatedAt: updatedAt ?? now,
    );
  }

  /// Optimistic create assignment handler
  Future<void> _onOptimisticCreateAssignment(
    OptimisticCreateAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    if (state is! AssignmentSlotsLoaded) {
      _completeActionFailure(
        event.completion,
        'לא ניתן לעדכן שיבוץ בזמן שהמסך עדיין נטען',
      );
      return;
    }

    final currentState = state as AssignmentSlotsLoaded;

    // Create pending operation
    final operation = PendingOperation(
      id: event.operationId,
      type: PendingOperationType.createAssignment,
      slotKey: event.slotKey,
      optimisticAssignment: event.assignment,
      timestamp: DateTime.now(),
    );

    // Add to BLoC-level pending operations map
    _pendingOperations = Map<String, PendingOperation>.from(_pendingOperations);
    _pendingOperations[event.slotKey] = operation;

    // Apply optimistic update
    final updatedSlots = _applyOptimisticUpdate(
      currentState.slots,
      event.slotKey,
      event.assignment,
      isDelete: false,
    );

    _emitOrLog(
        emit,
        AssignmentSlotsLoaded(
          updatedSlots,
          selectedEventIds: currentState.selectedEventIds,
          membersLoaded: currentState.membersLoaded,
          pendingOperations: _pendingOperations,
        ));

    // Execute database operation
    try {
      if (event.bypassConflicts) {
        await _repository.createAssignmentWithBypass(event.assignment);
      } else {
        await _repository.createAssignment(event.assignment);
      }

      _syncAttendeesForAffectedEvents(nextAssignment: event.assignment);
      await _refreshExtraPastEvent(event.assignment.eventId);

      // CRITICAL FIX: Remove pending operation after successful write
      _pendingOperations.remove(event.slotKey);
      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            updatedSlots,
            selectedEventIds: currentState.selectedEventIds,
            membersLoaded: currentState.membersLoaded,
            pendingOperations: _pendingOperations,
          ));
      _completeActionSuccess(event.completion, 'השיבוץ נוסף בהצלחה');
      add(RebuildAssignmentSlots(
          preservedFilter: currentState.selectedEventIds));
    } catch (e) {
      // On error: remove operation, revert to database state
      _pendingOperations.remove(event.slotKey);
      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            currentState.slots,
            selectedEventIds: currentState.selectedEventIds,
            membersLoaded: currentState.membersLoaded,
            pendingOperations: _pendingOperations,
          ));
      final message = e is AssignmentConflictException
          ? e.conflicts.join(', ')
          : 'שגיאה בהוספת שיבוץ: $e';
      _completeActionFailure(event.completion, message);
    }
  }

  /// Optimistic update assignment handler
  Future<void> _onOptimisticUpdateAssignment(
    OptimisticUpdateAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    if (state is! AssignmentSlotsLoaded) {
      _completeActionFailure(
        event.completion,
        'לא ניתן לעדכן שיבוץ בזמן שהמסך עדיין נטען',
      );
      return;
    }

    final currentState = state as AssignmentSlotsLoaded;

    // Create pending operation
    final operation = PendingOperation(
      id: event.operationId,
      type: PendingOperationType.updateAssignment,
      slotKey: event.slotKey,
      optimisticAssignment: event.assignment,
      timestamp: DateTime.now(),
    );

    // Add to BLoC-level pending operations map
    _pendingOperations = Map<String, PendingOperation>.from(_pendingOperations);
    _pendingOperations[event.slotKey] = operation;

    // Apply optimistic update
    final updatedSlots = _applyOptimisticUpdate(
      currentState.slots,
      event.slotKey,
      event.assignment,
      isDelete: false,
    );

    _emitOrLog(
        emit,
        AssignmentSlotsLoaded(
          updatedSlots,
          selectedEventIds: currentState.selectedEventIds,
          membersLoaded: currentState.membersLoaded,
          pendingOperations: _pendingOperations,
        ));

    // Execute database operation
    try {
      final previousAssignment =
          await _repository.getAssignmentById(event.assignment.id);

      await _repository.updateAssignment(event.assignment);
      _syncAttendeesForAffectedEvents(
        previousAssignment: previousAssignment,
        nextAssignment: event.assignment,
      );
      await _refreshExtraPastEvent(event.assignment.eventId);
      if (previousAssignment != null &&
          previousAssignment.eventId != event.assignment.eventId) {
        await _refreshExtraPastEvent(previousAssignment.eventId);
      }
      // CRITICAL FIX: Remove pending operation after successful write
      _pendingOperations.remove(event.slotKey);
      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            updatedSlots,
            selectedEventIds: currentState.selectedEventIds,
            membersLoaded: currentState.membersLoaded,
            pendingOperations: _pendingOperations,
          ));
      _completeActionSuccess(event.completion, 'השיבוץ עודכן בהצלחה');
      add(RebuildAssignmentSlots(
          preservedFilter: currentState.selectedEventIds));
    } catch (e) {
      // On error: remove operation, revert to database state
      _pendingOperations.remove(event.slotKey);
      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            currentState.slots,
            selectedEventIds: currentState.selectedEventIds,
            membersLoaded: currentState.membersLoaded,
            pendingOperations: _pendingOperations,
          ));
      final message = e is AssignmentConflictException
          ? e.conflicts.join(', ')
          : 'שגיאה בעדכון שיבוץ: $e';
      _completeActionFailure(event.completion, message);
    }
  }

  /// Optimistic delete assignment handler
  Future<void> _onOptimisticDeleteAssignment(
    OptimisticDeleteAssignment event,
    Emitter<AssignmentState> emit,
  ) async {
    if (state is! AssignmentSlotsLoaded) {
      _completeActionFailure(
        event.completion,
        'לא ניתן למחוק שיבוץ בזמן שהמסך עדיין נטען',
      );
      return;
    }

    final currentState = state as AssignmentSlotsLoaded;

    // Create pending operation
    final operation = PendingOperation(
      id: event.operationId,
      type: PendingOperationType.deleteAssignment,
      slotKey: event.slotKey,
      optimisticAssignment: null,
      timestamp: DateTime.now(),
    );

    // Add to BLoC-level pending operations map
    _pendingOperations = Map<String, PendingOperation>.from(_pendingOperations);
    _pendingOperations[event.slotKey] = operation;

    // Apply optimistic update (clear slot)
    final updatedSlots = _applyOptimisticUpdate(
      currentState.slots,
      event.slotKey,
      null,
      isDelete: true,
    );

    _emitOrLog(
        emit,
        AssignmentSlotsLoaded(
          updatedSlots,
          selectedEventIds: currentState.selectedEventIds,
          membersLoaded: currentState.membersLoaded,
          pendingOperations: _pendingOperations,
        ));

    // Execute database operation
    try {
      // Get assignment info BEFORE deleting for calendar sync
      final assignmentToDelete =
          await _repository.getAssignmentById(event.assignmentId);

      await _repository.deleteAssignment(event.assignmentId);

      // CRITICAL: Clear the cache to prevent stale data (same as swipe-to-delete)
      _repository.clearCache();

      _syncAttendeesForAffectedEvents(previousAssignment: assignmentToDelete);
      if (assignmentToDelete != null) {
        await _refreshExtraPastEvent(assignmentToDelete.eventId);
      }

      // CRITICAL FIX: Remove pending operation after successful delete
      _pendingOperations.remove(event.slotKey);
      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            updatedSlots,
            selectedEventIds: currentState.selectedEventIds,
            membersLoaded: currentState.membersLoaded,
            pendingOperations: _pendingOperations,
          ));
      _completeActionSuccess(event.completion, 'השיבוץ נמחק בהצלחה');
      add(RebuildAssignmentSlots(
          preservedFilter: currentState.selectedEventIds));
    } catch (e) {
      // On error: remove operation, revert to database state
      _pendingOperations.remove(event.slotKey);
      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            currentState.slots,
            selectedEventIds: currentState.selectedEventIds,
            membersLoaded: currentState.membersLoaded,
            pendingOperations: _pendingOperations,
          ));
      _completeActionFailure(event.completion, 'שגיאה במחיקת שיבוץ: $e');
    }
  }

  /// Retired hook. Assignments no longer change Google Calendar guests; app
  /// event Calendar synchronization is owned entirely by the backend.
  void _syncAttendeesForAffectedEvents({
    Assignment? previousAssignment,
    Assignment? nextAssignment,
  }) {
    // Intentionally a no-op; see the doc comment above. The field read keeps
    // the dependency wired without re-introducing client-side Calendar writes.
    if (_calendarSyncBloc == null) {
      return;
    }
  }

  /// If [eventId] is an event older than the window (its rows come from the
  /// extra-past cache, not the live stream), re-fetch its assignments so an
  /// edit/delete is reflected instead of being reverted by the next rebuild.
  Future<void> _refreshExtraPastEvent(String eventId) async {
    if (!_extraPastEventsMap.containsKey(eventId)) return;
    try {
      final freshEvent = await _eventRepository.getEventById(eventId);
      if (freshEvent == null) {
        _extraPastEventsMap.remove(eventId);
      } else {
        _extraPastEventsMap[eventId] = freshEvent;
      }
      final fresh = await _repository.getAssignmentsByEventIds([eventId]);
      _extraPastAssignments.removeWhere((a) => a.eventId == eventId);
      _extraPastAssignments.addAll(fresh);
    } catch (_) {
      // Best-effort; the next full reload will reconcile.
    }
  }

  /// Screen performed a direct-repository mutation (swipe-delete / quota
  /// reduce) on [event.eventId]. If that event lives in the extra-past cache
  /// (older than the window, loaded via "load more"), the live window stream
  /// can't cover it, so refresh its cache entry and rebuild. No-op for
  /// in-window events — the live stream already handles those.
  Future<void> _onExternalExtraPastMutation(
    ExternalExtraPastMutation event,
    Emitter<AssignmentState> emit,
  ) async {
    if (!_extraPastEventsMap.containsKey(event.eventId)) return;
    await _refreshExtraPastEvent(event.eventId);
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Build complete slots state from assignments
  /// Takes already-scoped events/activeMembers/roles from the CALLER instead
  /// of fetching them internally. _onRebuildAssignmentSlots (the only caller)
  /// feeds this from the SAME windowed in-memory caches the live-stream path
  /// (_onRebuildAssignmentSlotsFromData) uses —
  /// _repository.getCurrentAssignments() + _extraPastAssignments,
  /// _windowEventsMap + _extraPastEventsMap (then showPastEvents-filtered by
  /// the caller), _windowMembersMap filtered to active, _cachedRoles —
  /// instead of the unbounded getAllAssignments()/getAllEvents()/
  /// getActiveTeamMembers()/getAllRoles() this method used to fetch itself.
  /// This keeps the stage/filter/rehydrate/save rebuild path scoped to the
  /// exact same 90-day-back/180-day-forward (+ paged extras) data window as
  /// the live-stream path — see docs/superpowers/plans/
  /// 2026-07-16-assignments-slot-build-unification.md ("Bug #3 root cause").
  Future<AssignmentSlotsLoaded> _buildSlotsFromAssignments(
    List<Assignment> assignments,
    List<Event> events,
    List<TeamMember> activeMembers,
    List<Role> roles, {
    Set<String>? selectedEventIds,
  }) async {
    // Deactivated events have no presence in the assignments grid. Unlike
    // showPastEvents (a caller-owned display toggle), this is unconditional,
    // so it stays here rather than moving to the caller.
    events = events.where((event) => !event.isDeactivated).toList();

    // Sort a COPY so the shared _cachedRoles list is never mutated in place.
    final sortedRoles = [...roles]
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

    // Create a mapping from role key to Role for easy lookup
    final roleKeyToRole = <String, Role>{};
    for (final role in sortedRoles) {
      roleKeyToRole[role.key] = role;
    }

    // 5. Build slots
    final slots = <AssignmentSlot>[];

    // Staged-aware view of the DB assignments, used for the cross-event
    // same-day exclusion AND the same-event assignedMemberIds below, so an
    // unsaved stage-clear/deletion/fill/swap is reflected in other slots'
    // availability immediately (see _stagedEffectiveAssignments doc comment).
    // Every OTHER use of `assignments` in this method (currentAssignment,
    // off-quota rows, annotations) intentionally stays on the raw DB list —
    // the optimistic overlay in _mergeSlotsWithOptimisticUpdates already
    // handles those.
    final effectiveAssignments = _stagedEffectiveAssignments(assignments);

    for (final event in events) {
      final placedAssignmentIds = <String>{};
      // Iterate through roles in sortOrder (not enum order)
      for (final role in sortedRoles) {
        final requiredCount = event.roleRequirements[role.key] ?? 0;
        final stagedAdds = _stagedAddCount(event.id, role.key);
        final renderCount = requiredCount + stagedAdds;

        // Get assignments for this event+role
        final roleAssignments = assignments
            .where((a) => a.eventId == event.id && a.roleType == role.key)
            .toList();

        // Task 7 (SG7): surface any staged orphan-delete annotation for this
        // role BEFORE the zero-quota gate below — a role whose quota was
        // reduced all the way to 0 (not just lowered), removing the role
        // from the event entirely, still needs its pending-removal row to
        // render (and be Discard-able); _stageSlotAnnotationCleanup already
        // stages the orphan-delete for it regardless. The gate below only
        // skips building this role's NORMAL slots, which correctly don't
        // exist for a zeroed role.
        slots.addAll(_buildOrphanedAnnotationSlots(
            event, role, renderCount, roleAssignments));

        if (requiredCount == 0 && stagedAdds == 0) {
          continue; // Skip NORMAL slot-building: 0 requirement, no staged adds
        }

        // Reconcile this role's stored gap annotations onto its ACTUAL empty
        // slots (raw DB, not staged-effective — mirrors every other
        // DB-truth-only use of `assignments`/`roleAssignments` in this loop,
        // e.g. currentAssignment/off-quota rows).
        final gapAnnotations = reconcileGapAnnotations(
          event.slotAnnotations,
          role.key,
          requiredCount,
          roleAssignments.map((a) => a.slotIndex),
        );
        // Create slots (one per required count, grown by staged manual-adds)
        for (int i = 0; i < renderCount; i++) {
          // Find if this slot is filled (match by slotIndex, not array position)
          final assignment = roleAssignments
              .cast<Assignment?>()
              .firstWhere((a) => a?.slotIndex == i, orElse: () => null);

          // CRITICAL: Verify the assignment still exists in the fresh assignment list
          // This prevents showing deleted assignments from stale cache
          if (assignment != null) {
            final stillExists = assignments.any((a) => a.id == assignment.id);
            if (!stillExists) {
              // Assignment was deleted, treat this slot as empty
              continue;
            }
          }

          // Get all assignments for this event to check who's already assigned.
          // Staged-aware (effectiveAssignments, NOT the raw `assignments` param):
          // a staged clear or staged deletion (markedForDeletion) frees the
          // member for reassignment to OTHER slots in this SAME event
          // immediately, since the assignment will be gone at Save — while a
          // staged fill/swap still counts its desired member as assigned (no
          // same-event double-booking). See _stagedEffectiveAssignments.
          final eventAssignments = effectiveAssignments
              .where((a) => a.eventId == event.id)
              .toList();
          final assignedMemberIds =
              eventAssignments.map((a) => a.teamMemberId).toSet();

          // Detect same-day assignments (members assigned to OTHER events on same day(s))
          // Iterates effectiveAssignments (DB + staged overlay), NOT the raw
          // `assignments` param — see _stagedEffectiveAssignments.
          final sameDayAssignedMembersMap = <String, TeamMember>{};
          final sameDayEventInfoMap = <String, List<String>>{};

          for (final otherAssignment in effectiveAssignments) {
            // Skip assignments to THIS event
            if (otherAssignment.eventId == event.id) continue;

            // Find the other event
            final otherEvent = events.firstWhere(
              (e) => e.id == otherAssignment.eventId,
              orElse: () => event, // Fallback (shouldn't happen)
            );

            // Skip if event not found or is the same event
            if (otherEvent.id == event.id) continue;

            // Does the other booking hold the member on a day this event
            // spans? Judged by the booking's own days (its custom hours, else
            // its whole event); this event, the candidate side, by all of its.
            if (assignmentOverlapsEventDays(
                otherAssignment, otherEvent, event)) {
              final memberId = otherAssignment.teamMemberId;
              // Null-safe: skip if the owner isn't in the active-member set
              // (deactivated, or members not yet streamed in) rather than
              // mis-attributing the same-day conflict to an arbitrary member,
              // or throwing `.first` on an empty list. Mirrors the live-stream
              // path's null-skip (divergence #4).
              final memberMatches =
                  activeMembers.where((m) => m.id == memberId);
              if (memberMatches.isEmpty) continue;
              final member = memberMatches.first;

              // Only add if member has the capability for current role and doesn't allow multiple assignments
              if (member.canPerformRole(role.key) &&
                  !member.allowMultipleAssignments) {
                // The names go to every such member, available or not, so the
                // constrained list can show a blocked member's same-day
                // booking next to their constraint. Only an available member
                // becomes a same-day candidate, and that map alone decides
                // the partitioning below.
                sameDayEventInfoMap.putIfAbsent(memberId, () => []);
                sameDayEventInfoMap[memberId]!.add(otherEvent.name);
                if (member.isOfferableForEvent(event)) {
                  sameDayAssignedMembersMap[memberId] = member;
                }
              }
            }
          }

          // Separate members into available (not assigned to this event)
          // and already assigned (assigned to this event)
          // Use Maps to prevent duplicates
          final availableMembersMap = <String, TeamMember>{};
          final alreadyAssignedMembersMap = <String, TeamMember>{};

          for (final member in activeMembers) {
            // Check capability
            if (!member.canPerformRole(role.key)) continue;

            // Available for the whole event, or blocked only by pending
            // constraints (offered with a "!")
            // Skip availability check for members with allowMultipleAssignments
            final isAvailable = member.isOfferableForEvent(event);
            if (!member.allowMultipleAssignments && !isAvailable) {
              continue;
            }

            // Separate based on whether already assigned to this event
            // Members with allowMultipleAssignments always go to available list
            if (member.allowMultipleAssignments) {
              availableMembersMap[member.id] = member;
            } else if (assignedMemberIds.contains(member.id)) {
              alreadyAssignedMembersMap[member.id] = member;
            } else if (sameDayAssignedMembersMap.containsKey(member.id)) {
              // Member is assigned to another event on the same day - don't add to available
              continue;
            } else {
              availableMembersMap[member.id] = member;
            }
          }

          final availableMembers = availableMembersMap.values.toList();
          final alreadyAssignedMembers =
              alreadyAssignedMembersMap.values.toList();
          final sameDayAssignedMembers =
              sameDayAssignedMembersMap.values.toList();

          slots.add(AssignmentSlot(
            event: event,
            role: role,
            slotIndex: i,
            currentAssignment: assignment,
            availableMembers: availableMembers,
            alreadyAssignedMembers: alreadyAssignedMembers,
            sameDayAssignedMembers: sameDayAssignedMembers,
            sameDayEventInfo: sameDayEventInfoMap,
            gapAnnotation: assignment == null
                ? _effectiveGapAnnotation(
                    event.id, role.key, i, gapAnnotations[i])
                : null,
          ));
          if (assignment != null) placedAssignmentIds.add(assignment.id);
        }
      }

      final eventAssignmentsAll =
          assignments.where((a) => a.eventId == event.id).toList();
      slots.addAll(
        _buildOffQuotaSlots(event, eventAssignmentsAll, placedAssignmentIds),
      );
    }

    // 6. Annotate the built slots. Same-day runs LAST so that no later pass can
    //    drop it (see annotateDoubleAssignments' copyWith note). Both passes see
    //    the full loaded window — the event filter is applied downstream, in the
    //    widget, so narrowing the grid never erases an event's own marks.
    var annotatedSlots = annotateDoubleAssignments(slots);
    annotatedSlots = annotateSameDayOtherEvents(
      annotatedSlots,
      allEvents: events,
      allAssignments: assignments,
    );

    // 7. Sort slots deterministically so same-role rows do not flip order.
    annotatedSlots.sort(_compareAssignmentSlots);

    final goneKeys = _computeStagedGoneKeys(annotatedSlots);
    return AssignmentSlotsLoaded(
      _materializeGoneStagedRows(annotatedSlots, goneKeys),
      selectedEventIds: selectedEventIds ?? {},
      stagedSlotKeys: {..._stagedChanges.keys, ..._stagedSlotAnnotations.keys},
      stagedGoneSlotKeys: goneKeys,
      stagedDeletionSlotKeys: _computeStagedDeletionKeys(),
      membersLoaded: _slotsMembersReady,
    );
  }

  /// Apply event filter to current slots
  Future<void> _onApplyEventFilter(
    ApplyEventFilter event,
    Emitter<AssignmentState> emit,
  ) async {
    // Remember the filter
    _currentEventFilter = event.eventIds;

    // Trigger immediate rebuild with new filter
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Clear event filter
  Future<void> _onClearEventFilter(
    ClearEventFilter event,
    Emitter<AssignmentState> emit,
  ) async {
    // Clear in-memory filter
    _currentEventFilter = <String>{};

    // Trigger immediate rebuild with cleared filter
    add(RebuildAssignmentSlots(preservedFilter: _currentEventFilter));
  }

  /// Internal handler to rebuild slots (triggered by streams or filter changes)
  Future<void> _onRebuildAssignmentSlots(
    RebuildAssignmentSlots event,
    Emitter<AssignmentState> emit,
  ) async {
    try {
      // First-paint gate: identical to the live-stream path
      // (_onRebuildAssignmentSlotsFromData). Until the roles, events, AND
      // assignments streams have each delivered at least once, the windowed
      // in-memory caches below are not populated yet — suppress the rebuild
      // rather than build against an empty/partial window.
      if (!_slotsRolesReady || !_slotsEventsReady || !_slotsAssignmentsReady) {
        return;
      }

      // Determine which filter to use:
      // 1. If the event provides a filter (explicit change), use it
      // 2. Otherwise, use the last known filter stored in _currentEventFilter
      final filterToUse = event.preservedFilter ?? _currentEventFilter;

      // Keep the internal field in sync
      _currentEventFilter = filterToUse;

      // Build from the SAME windowed in-memory caches the live-stream path
      // (_onRebuildAssignmentSlotsFromData) uses — NOT an unbounded one-shot
      // fetch. This is what keeps the stage/filter/rehydrate/save rebuild
      // path scoped to the exact same 90-day-back/180-day-forward (+ paged
      // extras) data window as the stream path, so a staged clear can never
      // target an assignment the windowed Save path can't see (the
      // "נשמרו 0 שינויים" / member-reappears bug).
      // Id-keyed dedup (matches windowedEvents below and the stream path's
      // mergedAssignmentsById) so a pagination-boundary duplicate can't render
      // as two identical off-quota ghost rows.
      final windowedAssignments = <String, Assignment>{
        for (final a in _repository.getCurrentAssignments()) a.id: a,
        for (final a in _extraPastAssignments) a.id: a,
      }.values.toList();
      var windowedEvents = <String, Event>{
        ..._windowEventsMap,
        ..._extraPastEventsMap,
      }.values.toList();
      // Filter events based on showPastEvents flag — mirrors the
      // filteredEvents step in _onRebuildAssignmentSlotsFromData. (Deactivated
      // events are filtered inside _buildSlotsFromAssignments itself.)
      if (!FilterPersistence.showPastEvents) {
        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day);
        windowedEvents = windowedEvents
            .where((e) => e.endDate
                .isAfter(todayStart.subtract(const Duration(days: 1))))
            .toList();
      }
      // Active-only — matches the previous getActiveTeamMembers() source, and
      // fixes divergence #3 vs. the live-stream path's unfiltered member map
      // (_windowMembersMap itself stays unfiltered for Path B in this task).
      final windowedActiveMembers =
          _windowMembersMap.values.where((m) => m.isActive).toList();

      // Build slots from the windowed data (base state)
      final databaseSlots = await _buildSlotsFromAssignments(
        windowedAssignments,
        windowedEvents,
        windowedActiveMembers,
        _cachedRoles,
        selectedEventIds: filterToUse,
      );

      // Merge optimistic updates on top of database state using BLoC-level pending operations
      _syncPendingOperationsWithStaged();
      final mergedSlots = _mergeSlotsWithOptimisticUpdates(
        databaseSlots.slots,
        _pendingOperations,
      );

      final capped = _applyPastRevealCap(mergedSlots);
      final goneKeys = _computeStagedGoneKeys(capped.slots);

      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            _materializeGoneStagedRows(capped.slots, goneKeys),
            selectedEventIds: filterToUse,
            pendingOperations: _pendingOperations,
            hasMorePast: capped.hasMore,
            isLoadingMorePast: _loadingMorePast,
            stagedSlotKeys: {..._stagedChanges.keys, ..._stagedSlotAnnotations.keys},
            stagedGoneSlotKeys: goneKeys,
            stagedDeletionSlotKeys: _computeStagedDeletionKeys(),
            membersLoaded: _slotsMembersReady,
          ));
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// After a quota change, STAGE the annotation cleanup (re-key moved notes,
  /// delete true orphans) so it shows as a pending change and is applied on
  /// Save — never an immediate write. Idempotent: skips a slot the user has
  /// already staged, and re-running recomputes the same entries.
  ///
  /// Uses the RAW persisted [assignments] + persisted roleRequirements (the
  /// same inputs reconcileGapAnnotations uses for display), NOT staged/optimistic
  /// state — the cleanup must track the SAVED quota/assignments.
  Future<void> _stageSlotAnnotationCleanup(
      List<Event> events, List<Assignment> assignments) async {
    var changed = false;
    for (final event in events) {
      if (event.slotAnnotations.isEmpty) continue;
      final roleKeys = <String>{};
      for (final k in event.slotAnnotations.keys) {
        final p = parseSlotAnnotationKey(k);
        if (p != null) roleKeys.add(p.roleKey);
      }
      for (final roleKey in roleKeys) {
        final quota = event.roleRequirements[roleKey] ?? 0;
        final filled = assignments
            .where((a) => a.eventId == event.id && a.roleType == roleKey)
            .map((a) => a.slotIndex);
        final ops = computeSlotAnnotationNormalization(
            event.slotAnnotations, roleKey, quota, filled);
        // The slotKeys the normalization still wants for this (event, role).
        // NOTHING is proposed from them any more — a quota reduction decides
        // which rows die in the event form itself (see
        // EventFormModal._resolveQuotaReductions) and applies it, notes
        // included, so it can never leave an orphan for this pass to clean up.
        // A genuine orphan (pre-existing data, a co-admin's edit) shows as a
        // plain out-of-quota note row the admin can swipe away; that row is
        // the safety net, not this.
        //
        // What the set is still for is the RETRACTION below: an auto entry
        // this computation no longer wants — left by an older build or
        // rehydrated from cache — must be dropped rather than stranded as a
        // phantom pending row.
        final wantedKeys = <String>{};
        for (final op in ops) {
          final parsed = parseSlotAnnotationKey(op.key);
          if (parsed == null) continue;
          wantedKeys.add(StagedAssignmentChange.slotKeyFor(
              event.id, parsed.roleKey, parsed.slotIndex));
        }
        // Retract stale auto-staged entries: a previous pass over this
        // (event, role) may have staged a re-key/orphan-delete that the
        // FRESH computation above no longer wants (e.g. a quota reduction
        // followed by a raise, before Save). Scoped to THIS (event, role) and
        // to `auto` entries ONLY — a user's own edit (auto: false) is never
        // auto-retracted, even if it happens to sit on a slotKey the cleanup
        // no longer flags.
        final staleAutoKeys = [
          for (final e in _stagedSlotAnnotations.entries)
            if (e.value.auto &&
                e.value.eventId == event.id &&
                e.value.roleType == roleKey &&
                !wantedKeys.contains(e.key))
              e.key,
        ];
        if (staleAutoKeys.isNotEmpty) {
          for (final k in staleAutoKeys) {
            _stagedSlotAnnotations.remove(k);
          }
          changed = true;
        }
      }
    }
    if (changed) await _persistStaged();
  }

  /// Rebuild slots using pre-loaded data (for real-time updates)
  Future<void> _onRebuildAssignmentSlotsFromData(
    RebuildAssignmentSlotsFromData rebuildEvent,
    Emitter<AssignmentState> emit,
  ) async {
    Logger.action('stream:rebuild', {
      'assignments': rebuildEvent.assignments.length,
      'changes': _stagedChanges.length,
      'annotations': _stagedSlotAnnotations.length,
    });
    try {
      // First-paint gate: until the roles, events, and assignments streams have
      // each streamed once (see _onLoadAssignmentSlots), suppress the emit and
      // keep the spinner up rather than flash an empty/partial grid. All three
      // flip true within ~150ms of load; once ready they stay ready, so live
      // updates after first paint are never suppressed.
      if (!_slotsRolesReady || !_slotsEventsReady || !_slotsAssignmentsReady) {
        return;
      }

      // Update the repository's cached assignments
      _repository.cacheCurrentAssignments(rebuildEvent.assignments);

      // Merge the live window data with the extra-past cache (populated by
      // the load-more handler) so history rows beyond the 90-day window can
      // be revealed without disturbing the window's own live stream data.
      final mergedEvents = <String, Event>{
        ...rebuildEvent.events,
        ..._extraPastEventsMap,
      };
      final mergedAssignmentsById = <String, Assignment>{
        for (final a in rebuildEvent.assignments) a.id: a,
        for (final a in _extraPastAssignments) a.id: a,
      };
      final mergedAssignments = mergedAssignmentsById.values.toList();
      // Staged-effective view (DB + in-memory staged changes) used ONLY for the
      // cross-event same-day availability loop below, so a live Firestore emit
      // arriving mid-stage cannot transiently re-hide a member the admin just
      // freed up by a staged clear on another same-day event. Every other use of
      // mergedAssignments stays raw-DB; the overlay merge applies staging to the
      // within-event state. Mirrors _buildSlotsFromAssignments. See
      // _stagedEffectiveAssignments.
      final effectiveMergedAssignments =
          _stagedEffectiveAssignments(mergedAssignments);

      // Convert maps to lists for the build method
      final eventsList = mergedEvents.values.toList();
      final teamMembersMap = rebuildEvent.teamMembers;
      final teamMembers = rebuildEvent.teamMembers.values.toList();

      // Read roles from the cache (seeded at load, refreshed by the watchRoles
      // listener) instead of re-fetching on every rebuild. Sort a COPY so the
      // cached list is never mutated in place.
      final sortedRoles = [..._cachedRoles]
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

      // Create a mapping from role key to Role for easy lookup
      final roleKeyToRole = <String, Role>{};
      for (final role in sortedRoles) {
        roleKeyToRole[role.key] = role;
      }

      // Deactivated events have no presence in the assignments grid
      var filteredEvents = eventsList.where((e) => !e.isDeactivated).toList();

      // Filter events based on showPastEvents flag
      if (!FilterPersistence.showPastEvents) {
        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day);
        filteredEvents = filteredEvents
            .where((e) =>
                e.endDate.isAfter(todayStart.subtract(const Duration(days: 1))))
            .toList();
      }

      // Eagerly STAGE the slotAnnotations cleanup against the fresh DB data —
      // same raw events/assignments this handler feeds into reconcileGapAnnotations
      // below (NOT the staged/optimistic effectiveMergedAssignments view). This is
      // the live-stream backstop: it catches a co-admin's quota change (or any
      // other drift) once the event stream re-emits. The deterministic path for
      // the admin's OWN quota edit is _onRebaselineQuotasForEvent, which stages
      // the same cleanup immediately without waiting for this stream to re-fire.
      await _stageSlotAnnotationCleanup(filteredEvents, mergedAssignments);

      // Build slots using the existing method
      final slots = <AssignmentSlot>[];
      for (final eventData in filteredEvents) {
        final placedAssignmentIds = <String>{};
        // Iterate through roles in sortOrder (not enum order)
        for (final role in sortedRoles) {
          final requiredCount = eventData.roleRequirements[role.key] ?? 0;
          final stagedAdds = _stagedAddCount(eventData.id, role.key);
          final renderCount = requiredCount + stagedAdds;

          // Get assignments for this event+role from the assignments list
          final roleAssignments = mergedAssignments
              .where((a) => a.eventId == eventData.id && a.roleType == role.key)
              .map((a) => a.withRelations(
                    event: eventData,
                    teamMember: teamMembersMap[a.teamMemberId] ?? a.teamMember,
                  ))
              .toList();

          // Task 7 (SG7): surface any staged orphan-delete annotation for
          // this role BEFORE the zero-quota gate below — a role whose quota
          // was reduced all the way to 0 (not just lowered), removing the
          // role from the event entirely, still needs its pending-removal
          // row to render (and be Discard-able); _stageSlotAnnotationCleanup
          // already stages the orphan-delete for it regardless. The gate
          // below only skips building this role's NORMAL slots, which
          // correctly don't exist for a zeroed role.
          slots.addAll(_buildOrphanedAnnotationSlots(
              eventData, role, renderCount, roleAssignments));

          if (requiredCount == 0 && stagedAdds == 0) {
            continue; // Skip NORMAL slot-building: 0 requirement, no staged adds
          }

          // Reconcile this role's stored gap annotations onto its ACTUAL empty
          // slots. Mirrors _buildSlotsFromAssignments: raw roleAssignments
          // (DB truth), not the staged-effective view.
          final gapAnnotations = reconcileGapAnnotations(
            eventData.slotAnnotations,
            role.key,
            requiredCount,
            roleAssignments.map((a) => a.slotIndex),
          );
          // Create slots (one per required count, grown by staged manual-adds)
          for (int i = 0; i < renderCount; i++) {
            // Find if this slot is filled (match by slotIndex, not array position)
            final assignment = roleAssignments
                .cast<Assignment?>()
                .firstWhere((a) => a?.slotIndex == i, orElse: () => null);

            // Get all assignments for this event to check who's already assigned.
            // Staged-aware (effectiveMergedAssignments, NOT the raw
            // mergedAssignments): mirrors _buildSlotsFromAssignments — a staged
            // clear/deletion frees the member for reassignment within this
            // event, a staged fill/swap still counts as assigned. See
            // _stagedEffectiveAssignments.
            final eventAssignments = effectiveMergedAssignments
                .where((a) => a.eventId == eventData.id)
                .toList();
            final assignedMemberIds =
                eventAssignments.map((a) => a.teamMemberId).toSet();

            // Detect same-day assignments (members assigned to OTHER events on same day(s))
            final sameDayAssignedMembersMap = <String, TeamMember>{};
            final sameDayEventInfoMap = <String, List<String>>{};

            for (final otherAssignment in effectiveMergedAssignments) {
              // Skip assignments to THIS event
              if (otherAssignment.eventId == eventData.id) continue;

              // Find the other event
              final otherEvent = mergedEvents[otherAssignment.eventId];

              // Skip if event not found
              if (otherEvent == null) continue;

              // Deactivated events do not generate conflicts —
              // their assignments are preserved but treated as inactive.
              if (otherEvent.isDeactivated) continue;

              // Does the other booking hold the member on a day this event
              // spans? Its own days (custom hours, else its whole event) vs.
              // all of this event's days.
              if (assignmentOverlapsEventDays(
                  otherAssignment, otherEvent, eventData)) {
                final memberId = otherAssignment.teamMemberId;
                final member = teamMembersMap[memberId];

                // Skip if member not found
                if (member == null) continue;

                // Only add if member has the capability for current role and doesn't allow multiple assignments
                if (member.canPerformRole(role.key) &&
                    !member.allowMultipleAssignments) {
                  // Names for every such member, available or not (the
                  // constrained list shows them next to a constraint); only
                  // an available member becomes a same-day candidate, and
                  // that map alone decides the partitioning below.
                  sameDayEventInfoMap.putIfAbsent(memberId, () => []);
                  sameDayEventInfoMap[memberId]!.add(otherEvent.name);
                  if (member.isOfferableForEvent(eventData)) {
                    sameDayAssignedMembersMap[memberId] = member;
                  }
                }
              }
            }

            // Separate members into available (not assigned to this event)
            // and already assigned (assigned to this event)
            // Use Maps to prevent duplicates
            final availableMembersMap = <String, TeamMember>{};
            final alreadyAssignedMembersMap = <String, TeamMember>{};

            for (final member in teamMembers) {
              // Check capability
              if (!member.canPerformRole(role.key)) {
                continue;
              }

              // Available for the whole event, or blocked only by pending
              // constraints (offered with a "!")
              // Skip availability check for members with allowMultipleAssignments
              final isAvailable = member.isOfferableForEvent(eventData);
              if (!member.allowMultipleAssignments && !isAvailable) {
                continue;
              }

              // Separate based on whether already assigned to this event
              // Members with allowMultipleAssignments always go to available list
              if (member.allowMultipleAssignments) {
                availableMembersMap[member.id] = member;
              } else if (assignedMemberIds.contains(member.id)) {
                alreadyAssignedMembersMap[member.id] = member;
              } else if (sameDayAssignedMembersMap.containsKey(member.id)) {
                // Member is assigned to another event on the same day - don't add to available
                continue;
              } else {
                availableMembersMap[member.id] = member;
              }
            }

            final availableMembers = availableMembersMap.values.toList();
            final alreadyAssignedMembers =
                alreadyAssignedMembersMap.values.toList();
            final sameDayAssignedMembers =
                sameDayAssignedMembersMap.values.toList();

            slots.add(AssignmentSlot(
              event: eventData,
              role: role,
              slotIndex: i,
              currentAssignment: assignment,
              availableMembers: availableMembers,
              alreadyAssignedMembers: alreadyAssignedMembers,
              sameDayAssignedMembers: sameDayAssignedMembers,
              sameDayEventInfo: sameDayEventInfoMap,
              gapAnnotation: assignment == null
                  ? _effectiveGapAnnotation(
                      eventData.id, role.key, i, gapAnnotations[i])
                  : null,
            ));
            if (assignment != null) placedAssignmentIds.add(assignment.id);
          }
        }

        final eventAssignmentsAll = mergedAssignments
            .where((a) => a.eventId == eventData.id)
            .map((a) => a.withRelations(
                  event: eventData,
                  teamMember: teamMembersMap[a.teamMemberId] ?? a.teamMember,
                ))
            .toList();
        slots.addAll(
          _buildOffQuotaSlots(
              eventData, eventAssignmentsAll, placedAssignmentIds),
        );
      }

      // Annotate the built slots — same passes, same order as
      // _buildSlotsFromAssignments. Runs BEFORE the event filter below, so
      // filtering the grid to one event keeps that event's own marks.
      var annotatedSlots = annotateDoubleAssignments(slots);
      annotatedSlots = annotateSameDayOtherEvents(
        annotatedSlots,
        allEvents: filteredEvents,
        allAssignments: mergedAssignments,
      );

      // Sort slots deterministically so same-role rows do not flip order.
      annotatedSlots.sort(_compareAssignmentSlots);

      // Apply filter if needed
      final filteredSlots = rebuildEvent.selectedEventIds.isNotEmpty
          ? annotatedSlots
              .where((slot) =>
                  rebuildEvent.selectedEventIds.contains(slot.event.id))
              .toList()
          : annotatedSlots;

      // Remember the filter
      _currentEventFilter = rebuildEvent.selectedEventIds;

      // Merge optimistic updates on top of database state using BLoC-level pending operations
      _syncPendingOperationsWithStaged();
      final mergedSlots = _mergeSlotsWithOptimisticUpdates(
        filteredSlots,
        _pendingOperations,
      );

      final capped = _applyPastRevealCap(mergedSlots);
      final goneKeys = _computeStagedGoneKeys(capped.slots);

      _emitOrLog(
          emit,
          AssignmentSlotsLoaded(
            _materializeGoneStagedRows(capped.slots, goneKeys),
            selectedEventIds: rebuildEvent.selectedEventIds,
            pendingOperations: _pendingOperations,
            hasMorePast: capped.hasMore,
            isLoadingMorePast: _loadingMorePast,
            stagedSlotKeys: {..._stagedChanges.keys, ..._stagedSlotAnnotations.keys},
            stagedGoneSlotKeys: goneKeys,
            stagedDeletionSlotKeys: _computeStagedDeletionKeys(),
            membersLoaded: _slotsMembersReady,
          ));
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בבניית שיבוצים: $e'));
    }
  }

  /// Create new assignment bypassing conflict checks (for manual assignments)
  Future<void> _onCreateAssignmentWithBypass(
    CreateAssignmentWithBypass event,
    Emitter<AssignmentState> emit,
  ) async {
    // Store previous state BEFORE any emit
    final previousState = state;

    _emitOrLog(emit, const AssignmentOperating('creating'));

    try {
      // Skip conflict checks for bypass assignments
      await _repository.createAssignmentWithBypass(event.assignment);

      _syncAttendeesForAffectedEvents(nextAssignment: event.assignment);
      await _refreshExtraPastEvent(event.assignment.eventId);

      _emitOrLog(emit, const AssignmentOperationSuccess('השיבוץ נוסף בהצלחה'));
      _completeActionSuccess(event.completion, 'השיבוץ נוסף בהצלחה');

      // Same post-success reload as the checked create. The operating and
      // success emits above replace the loaded state, and screens such as the
      // summary only show a list for AssignmentsLoaded / AssignmentSlotsLoaded,
      // so without this they would keep an out-of-date list.
      _reloadAfterCreate(previousState);
    } catch (e) {
      if (e is AssignmentConflictException) {
        _emitOrLog(
            emit, AssignmentConflictWarning(e.conflicts, event.assignment));
        _completeActionFailure(event.completion, e.conflicts.join(', '));
        // Note: Real-time stream will automatically update UI, no manual reload needed
      } else {
        final message = 'שגיאה ביצירת שיבוץ: $e';
        _emitOrLog(emit, AssignmentError(message));
        _completeActionFailure(event.completion, message);
      }
    }
  }

  /// Load user assignments with real-time updates for both assignments AND events
  /// This ensures UI updates when event details change or events are deleted
  Future<void> _onLoadUserAssignments(
    LoadUserAssignments event,
    Emitter<AssignmentState> emit,
  ) async {
    _emitOrLog(emit, const AssignmentLoading());

    try {
      // Cancel any competing subscriptions from other modes. The list-mode
      // cancel is critical here: a lingering all/by-event/by-person forEach left
      // over from a prior load would otherwise keep emitting the full (or a
      // differently-filtered) assignment list into THIS user's state.
      await _cancelSlotsSubscriptions();
      await _cancelUserAssignmentsSubscriptions();
      await _cancelListSubscriptions();

      // Subscribe to assignments stream for this user.
      //
      // watchAssignmentsByPerson already POPULATES relations (event/teamMember)
      // exactly like getAssignmentsByPerson, so we pass its payload straight
      // through to the rebuild instead of re-fetching the same data — this is
      // the redundant round-trip the live log surfaced. On error we fall back
      // to a re-fetch (null payload).
      _userAssignmentSubscription =
          _repository.watchAssignmentsByPerson(event.teamMemberId).listen(
        (assignments) {
          add(RebuildUserAssignments(
            event.teamMemberId,
            assignments: assignments,
          ));
        },
        onError: (e) {
          add(RebuildUserAssignments(event.teamMemberId));
        },
      );

      // Subscribe to events stream to detect changes/deletions.
      //
      // watchAssignmentsByPerson only re-emits on assignment-document changes,
      // NOT on event changes, so an event being deactivated/deleted does not
      // trigger the assignment stream. This listener forces a re-fetch (null
      // payload) so getAssignmentsByPerson re-populates FRESH event relations —
      // a now-deactivated event is then filtered out of the user's list.
      _userEventSubscription = _eventRepository.watchEvents().listen(
        (_) {
          add(RebuildUserAssignments(event.teamMemberId));
        },
        onError: (e) {
          add(RebuildUserAssignments(event.teamMemberId));
        },
      );

      // No explicit initial add: both Firestore snapshot streams emit on
      // subscribe (the assignment stream with a populated payload, the event
      // stream forcing the single initial fetch that populates fresh events),
      // so the load is covered without a third redundant rebuild.
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Internal handler to rebuild user assignments (triggered by streams).
  ///
  /// If [event.assignments] is provided (the populated watchAssignmentsByPerson
  /// payload) we use it directly — no re-fetch. Otherwise (watchEvents path /
  /// error fallback) we re-fetch so fresh event relations are re-populated,
  /// which is what makes a deactivated/deleted event drop from the list.
  Future<void> _onRebuildUserAssignments(
    RebuildUserAssignments event,
    Emitter<AssignmentState> emit,
  ) async {
    try {
      // Use the streamed (already-populated) payload when available; only
      // re-fetch when none was supplied (event-change/error paths).
      final allAssignments = event.assignments ??
          await _repository.getAssignmentsByPerson(event.teamMemberId);

      // Hide assignments whose event is deactivated — preserved in DB but
      // not shown to the user until the event is reactivated.
      final assignments = allAssignments
          .where((a) => a.event == null || !a.event!.isDeactivated)
          .toList();

      if (assignments.isEmpty) {
        _emitOrLog(emit, const AssignmentsEmpty('אין שיבוצים לחבר צוות זה'));
      } else {
        _emitOrLog(
            emit,
            AssignmentsLoaded.withCounts(
              assignments,
              filterType: 'person',
              filterId: event.teamMemberId,
            ));
      }
    } catch (e) {
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת שיבוצים: $e'));
    }
  }

  /// Update assignment notes and related admin metadata
  Future<void> _onUpdateAssignmentNotes(
    UpdateAssignmentNotes event,
    Emitter<AssignmentState> emit,
  ) async {
    final previousState = state;

    try {
      await _repository.updateAssignmentNotes(
        event.id,
        event.notes,
        alternativePhoneNumber: event.alternativePhoneNumber,
        alternativeContactName: event.alternativeContactName,
        semanticLabelId: event.semanticLabelId,
      );
      if (_extraPastEventsMap.isNotEmpty) {
        try {
          final fresh = await _repository
              .getAssignmentsByEventIds(_extraPastEventsMap.keys.toList());
          _extraPastAssignments
            ..clear()
            ..addAll(fresh);
        } catch (_) {
          // best-effort; next reload reconciles
        }
      }
      _emitOrLog(
          emit, const AssignmentOperationSuccess('פרטי השיבוץ עודכנו בהצלחה'));
      _completeActionSuccess(event.completion, 'פרטי השיבוץ עודכנו בהצלחה');

      // Keep Firestore streams as the single source of truth for note/label/phone
      // updates. A manual rebuild here can race with the stream and re-emit stale
      // slot data, which is exactly the behavior this screen was showing.
      if (previousState is! AssignmentSlotsLoaded &&
          previousState is! AssignmentsLoaded) {
        add(const RefreshAssignments());
      }
    } catch (e) {
      final message = 'שגיאה בעדכון פרטי השיבוץ: $e';
      _emitOrLog(emit, AssignmentError(message));
      _completeActionFailure(event.completion, message);
    }
  }

  /// Count how many display rows the given events would produce (quota slots +
  /// off-quota rows), for non-deactivated events. Lightweight mirror of the
  /// slot-build loops, used to decide how many older events to fetch per tap.
  int _countDisplayRows(Iterable<Event> events, List<Assignment> assignments) {
    var count = 0;
    for (final event in events) {
      if (event.isDeactivated) continue;
      final placed = <String>{};
      for (final role in _cachedRoles) {
        final required = event.roleRequirements[role.key] ?? 0;
        if (required == 0) continue;
        count += required;
        final roleAssignments = assignments
            .where((a) => a.eventId == event.id && a.roleType == role.key)
            .toList();
        for (int i = 0; i < required; i++) {
          Assignment? match;
          for (final a in roleAssignments) {
            if (a.slotIndex == i) {
              match = a;
              break;
            }
          }
          if (match != null) placed.add(match.id);
        }
      }
      count += assignments
          .where((a) => a.eventId == event.id && !placed.contains(a.id))
          .length;
    }
    return count;
  }

  /// Keep all window rows plus the first [_extraPastRowsRevealed] extra-past
  /// rows (rows for events older than the window). Only applies when past is
  /// shown; otherwise past rows are already removed by the showPastEvents
  /// filter. Returns the capped list and whether more history is available.
  ({List<AssignmentSlot> slots, bool hasMore}) _applyPastRevealCap(
      List<AssignmentSlot> sorted) {
    final windowStart = _slotsWindowStart;
    if (!FilterPersistence.showPastEvents || windowStart == null) {
      return (slots: sorted, hasMore: false);
    }
    final kept = <AssignmentSlot>[];
    var extraShown = 0;
    var extraTotal = 0;
    for (final slot in sorted) {
      final isExtraPast = slot.event.startDate.isBefore(windowStart);
      if (!isExtraPast) {
        kept.add(slot);
      } else {
        extraTotal++;
        if (extraShown < _extraPastRowsRevealed) {
          kept.add(slot);
          extraShown++;
        }
      }
    }
    final hasMore = extraShown < extraTotal || !_pastPagingExhausted;
    return (slots: kept, hasMore: hasMore);
  }

  /// Reveal the next 25 rows of history older than the 90-day window. Fetches
  /// older events (and their assignments) on demand until enough rows exist,
  /// then rebuilds with the extra-past cache merged in.
  Future<void> _onLoadMorePastAssignmentSlots(
    LoadMorePastAssignmentSlots event,
    Emitter<AssignmentState> emit,
  ) async {
    if (state is! AssignmentSlotsLoaded) return;
    final current = state as AssignmentSlotsLoaded;
    // Use the private flag as the authoritative re-entrancy guard: the state's
    // isLoadingMorePast can be stomped false by an unrelated concurrent rebuild.
    if (_loadingMorePast || !current.hasMorePast) return;

    _loadingMorePast = true;
    _emitOrLog(emit, current.copyWith(isLoadingMorePast: true));

    final target = _extraPastRowsRevealed + _pastLoadMoreRowChunk;

    try {
      while (!_pastPagingExhausted &&
          _countDisplayRows(_extraPastEventsMap.values, _extraPastAssignments) <
              target) {
        final cursor = _oldestLoadedEventStart;
        if (cursor == null) {
          _pastPagingExhausted = true;
          break;
        }
        final batch = await _eventRepository.getEventsBeforeDate(
          cursor,
          limit: _pastEventFetchBatch,
        );
        if (batch.isEmpty) {
          _pastPagingExhausted = true;
          break;
        }
        for (final e in batch) {
          _extraPastEventsMap[e.id] = e;
        }
        _oldestLoadedEventStart = batch
            .map((e) => e.startDate)
            .reduce((a, b) => a.isBefore(b) ? a : b);
        final freshIds = batch.map((e) => e.id).toList();
        final newAssignments =
            await _repository.getAssignmentsByEventIds(freshIds);
        _extraPastAssignments.addAll(newAssignments);
        if (batch.length < _pastEventFetchBatch) {
          _pastPagingExhausted = true;
        }
      }

      _extraPastRowsRevealed = target;

      // Clear the in-flight flag BEFORE the rebuild so its emit carries
      // isLoadingMorePast: _loadingMorePast == false.
      _loadingMorePast = false;

      // Rebuild from the live window data with the extra-past cache merged in.
      add(RebuildAssignmentSlotsFromData(
        _repository.getCurrentAssignments(),
        _windowEventsMap,
        _windowMembersMap,
        _currentEventFilter,
      ));
    } catch (e) {
      _loadingMorePast = false;
      _emitOrLog(emit, current.copyWith(isLoadingMorePast: false));
      _emitOrLog(emit, AssignmentError('שגיאה בטעינת היסטוריה: $e'));
    }
  }
}
