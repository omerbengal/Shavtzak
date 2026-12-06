import 'package:equatable/equatable.dart';
import 'package:uuid/uuid.dart';
import '../../../core/constants/role_types.dart';
import '../../../core/utils/crud_action_result.dart';
import '../../../domain/entities/assignment.dart';
import '../../../domain/entities/event.dart';
import '../../../domain/entities/team_member.dart';
import '../../screens/assignment/models/assignment_slot.dart';
import 'models/assignment_conflict.dart';

/// Base event class for AssignmentBloc
abstract class AssignmentEvent extends Equatable {
  const AssignmentEvent();

  @override
  List<Object?> get props => [];
}

/// Load all assignments
class LoadAssignments extends AssignmentEvent {
  const LoadAssignments();
}

/// Load assignments for a specific event
class LoadAssignmentsByEvent extends AssignmentEvent {
  final String eventId;

  const LoadAssignmentsByEvent(this.eventId);

  @override
  List<Object?> get props => [eventId];
}

/// Load assignments for a specific team member
class LoadAssignmentsByPerson extends AssignmentEvent {
  final String teamMemberId;

  const LoadAssignmentsByPerson(this.teamMemberId);

  @override
  List<Object?> get props => [teamMemberId];
}

/// Load assignments by date range
class LoadAssignmentsByDateRange extends AssignmentEvent {
  final DateTime start;
  final DateTime end;

  const LoadAssignmentsByDateRange(this.start, this.end);

  @override
  List<Object?> get props => [start, end];
}

/// Load assignment by ID
class LoadAssignmentById extends AssignmentEvent {
  final String id;

  const LoadAssignmentById(this.id);

  @override
  List<Object?> get props => [id];
}

/// Create new assignment
class CreateAssignment extends AssignmentEvent {
  final Assignment assignment;
  final CrudActionCompleter? completion;

  const CreateAssignment(this.assignment, {this.completion});

  @override
  List<Object?> get props => [assignment];
}

/// Create new assignment bypassing conflict checks (for manual assignments)
class CreateAssignmentWithBypass extends AssignmentEvent {
  final Assignment assignment;
  final CrudActionCompleter? completion;

  const CreateAssignmentWithBypass(this.assignment, {this.completion});

  @override
  List<Object?> get props => [assignment];
}

/// Update assignment
class UpdateAssignment extends AssignmentEvent {
  final Assignment assignment;
  final CrudActionCompleter? completion;
  final bool bypassAvailability;

  const UpdateAssignment(
    this.assignment, {
    this.completion,
    this.bypassAvailability = false,
  });

  @override
  List<Object?> get props => [assignment, bypassAvailability];
}

/// Delete assignment
class DeleteAssignment extends AssignmentEvent {
  final String id;
  final CrudActionCompleter? completion;

  const DeleteAssignment(this.id, {this.completion});

  @override
  List<Object?> get props => [id];
}

/// Update assignment status
class UpdateAssignmentStatus extends AssignmentEvent {
  final String id;
  final AssignmentStatus status;

  const UpdateAssignmentStatus(this.id, this.status);

  @override
  List<Object?> get props => [id, status];
}

/// Confirm assignment
class ConfirmAssignment extends AssignmentEvent {
  final String id;

  const ConfirmAssignment(this.id);

  @override
  List<Object?> get props => [id];
}

/// Decline assignment
class DeclineAssignment extends AssignmentEvent {
  final String id;

  const DeclineAssignment(this.id);

  @override
  List<Object?> get props => [id];
}

/// Load assignments with conflicts
class LoadAssignmentsWithConflicts extends AssignmentEvent {
  const LoadAssignmentsWithConflicts();
}

/// Load assignment statistics for an event
class LoadEventAssignmentStats extends AssignmentEvent {
  final String eventId;

  const LoadEventAssignmentStats(this.eventId);

  @override
  List<Object?> get props => [eventId];
}

/// Refresh assignments
class RefreshAssignments extends AssignmentEvent {
  const RefreshAssignments();
}

/// Load all assignment slots (role requirements) for grid view
class LoadAssignmentSlots extends AssignmentEvent {
  const LoadAssignmentSlots();
}

/// Apply event filter to assignment slots
class ApplyEventFilter extends AssignmentEvent {
  final Set<String> eventIds;

  const ApplyEventFilter(this.eventIds);

  @override
  List<Object?> get props => [eventIds];
}

/// Clear event filter
class ClearEventFilter extends AssignmentEvent {
  const ClearEventFilter();
}

/// Reveal the next page (25 rows) of history older than the 90-day window.
class LoadMorePastAssignmentSlots extends AssignmentEvent {
  const LoadMorePastAssignmentSlots();
}

/// Internal event to rebuild slots (triggered by real-time streams)
/// Note: Should only be used internally by AssignmentBloc
class RebuildAssignmentSlots extends AssignmentEvent {
  final Set<String>? preservedFilter;

  const RebuildAssignmentSlots({this.preservedFilter});

  @override
  List<Object?> get props => [preservedFilter];
}

/// Screen did a direct-repository mutation on [eventId]; refresh the
/// extra-past cache for it and rebuild (no-op for in-window events — the
/// live window stream already covers those).
class ExternalExtraPastMutation extends AssignmentEvent {
  final String eventId;
  const ExternalExtraPastMutation(this.eventId);
  @override
  List<Object?> get props => [eventId];
}

/// Load assignments for a specific user with real-time updates for both assignments AND events
/// This ensures that when event details change or events are deleted, the UI updates automatically
class LoadUserAssignments extends AssignmentEvent {
  final String teamMemberId;

  const LoadUserAssignments(this.teamMemberId);

  @override
  List<Object?> get props => [teamMemberId];
}

/// Internal event to rebuild user assignments (triggered by real-time streams)
///
/// When [assignments] is provided (the populated payload from the
/// watchAssignmentsByPerson stream), the rebuild uses it directly and does NOT
/// re-fetch — this removes the redundant "re-fetch the data the stream just
/// gave us" round-trip on the assignment-change path.
///
/// When [assignments] is null (the watchEvents path, or an error fallback), the
/// rebuild re-fetches via getAssignmentsByPerson so that fresh event relations
/// are re-populated. This is REQUIRED for correctness: watchAssignmentsByPerson
/// only re-emits on assignment-document changes, not on event changes, so a
/// deactivated/deleted event must trigger a re-fetch to drop the assignment.
class RebuildUserAssignments extends AssignmentEvent {
  final String teamMemberId;

  /// Populated assignments straight from watchAssignmentsByPerson. When set,
  /// the handler uses these instead of re-fetching. Null forces a re-fetch.
  final List<Assignment>? assignments;

  const RebuildUserAssignments(this.teamMemberId, {this.assignments});

  @override
  List<Object?> get props => [teamMemberId, assignments];
}

/// Internal event to rebuild slots from cached data (for real-time updates)
/// This event carries all necessary data to rebuild slots without async calls
class RebuildAssignmentSlotsFromData extends AssignmentEvent {
  final List<Assignment> assignments;
  final Map<String, Event> events;
  final Map<String, TeamMember> teamMembers;
  final Set<String> selectedEventIds;

  const RebuildAssignmentSlotsFromData(
    this.assignments,
    this.events,
    this.teamMembers,
    this.selectedEventIds,
  );

  @override
  List<Object?> get props =>
      [assignments, events, teamMembers, selectedEventIds];
}

/// Update assignment notes and related admin metadata
class UpdateAssignmentNotes extends AssignmentEvent {
  final String id;
  final String notes;
  final String? semanticLabelId;
  final String? alternativePhoneNumber;
  final String? alternativeContactName;
  final CrudActionCompleter? completion;

  const UpdateAssignmentNotes(
    this.id,
    this.notes, {
    this.semanticLabelId,
    this.alternativePhoneNumber,
    this.alternativeContactName,
    this.completion,
  });

  @override
  List<Object?> get props =>
      [id, notes, semanticLabelId, alternativePhoneNumber, alternativeContactName];
}

/// Base class for optimistic assignment operations
abstract class OptimisticAssignmentEvent extends AssignmentEvent {
  final String operationId;
  final String slotKey;
  final Assignment assignment;
  final CrudActionCompleter? completion;

  const OptimisticAssignmentEvent({
    required this.operationId,
    required this.slotKey,
    required this.assignment,
    this.completion,
  });

  @override
  List<Object?> get props => [operationId, slotKey, assignment];
}

/// Optimistically create a new assignment
class OptimisticCreateAssignment extends OptimisticAssignmentEvent {
  final bool bypassConflicts;

  OptimisticCreateAssignment(
    Assignment assignment, {
    this.bypassConflicts = false,
    CrudActionCompleter? completion,
  }) : super(
          operationId: Uuid().v4(),
          slotKey:
              '${assignment.eventId}_${assignment.roleType}_${assignment.slotIndex}',
          assignment: assignment,
          completion: completion,
        );

  @override
  List<Object?> get props =>
      [operationId, slotKey, assignment, bypassConflicts];
}

/// Optimistically update an existing assignment
class OptimisticUpdateAssignment extends OptimisticAssignmentEvent {
  OptimisticUpdateAssignment(
    Assignment assignment, {
    CrudActionCompleter? completion,
  }) : super(
          operationId: Uuid().v4(),
          slotKey:
              '${assignment.eventId}_${assignment.roleType}_${assignment.slotIndex}',
          assignment: assignment,
          completion: completion,
        );
}

/// Optimistically delete an assignment
class OptimisticDeleteAssignment extends AssignmentEvent {
  final String assignmentId;
  final String slotKey;
  final String operationId;
  final CrudActionCompleter? completion;

  OptimisticDeleteAssignment({
    required this.assignmentId,
    required this.slotKey,
    String? operationId,
    this.completion,
  }) : operationId = operationId ?? Uuid().v4();

  @override
  List<Object?> get props => [assignmentId, slotKey, operationId];
}

// --- Staged Save events -----------------------------------------------------
//
// Staging is separate from the Optimistic* events above: it persists edits
// in `_stagedChanges` (mirrored to UserCacheService for crash recovery)
// until an explicit Save/discard, rather than immediately writing through to
// the database. See AssignmentBloc's staging helpers.

/// Stage a member fill/swap/clear on [slot] (member == null => clear).
///
/// Custom hours belong to the occupant: a new occupant (or none) starts
/// without hours of their own, never with the previous occupant's. When the
/// admin chose the incoming member's hours (the screen's replacement-hours
/// step), [setsCustomHours] is true and [customStartAt] / [customEndAt] are
/// those hours as `yyyy-MM-ddTHH:mm` wall moments, both null for the event's
/// own hours. They are then staged on every other slot the incoming member
/// holds in the event as well (unless the member is flagged
/// `allowMultipleAssignments`): the backend refuses a Save that leaves one
/// member with different hours in two roles of one event.
class StageMemberChange extends AssignmentEvent {
  final AssignmentSlot slot;
  final TeamMember? member;
  final String? customStartAt;
  final String? customEndAt;
  final bool setsCustomHours;

  /// Pending constraints of [member] to approve on Save
  /// ([StagedAssignmentChange.approveConstraintIds]).
  final List<String> approveConstraintIds;
  const StageMemberChange({
    required this.slot,
    required this.member,
    this.customStartAt,
    this.customEndAt,
    this.setsCustomHours = false,
    this.approveConstraintIds = const [],
  })  : assert(
          (customStartAt == null) == (customEndAt == null),
          'custom hours are both set or both null',
        ),
        assert(
          setsCustomHours || customStartAt == null,
          'hours are only read when setsCustomHours is true',
        ),
        assert(
          !setsCustomHours || member != null,
          'only an incoming member gets hours',
        );
  @override
  List<Object?> get props => [
        slot,
        member,
        customStartAt,
        customEndAt,
        setsCustomHours,
        approveConstraintIds,
      ];
}

/// Stage a notes/label/alt-phone edit on [slot], and optionally the member's
/// own hours (custom hours).
///
/// The hours are `yyyy-MM-ddTHH:mm` wall moments, both set or both null. They
/// are only read when [setsCustomHours] is true: then both null means "no
/// hours of their own" (the dialog's switch is off) and the slot's hours are
/// cleared. An edit that leaves [setsCustomHours] false keeps whatever hours
/// the slot holds, so a caller that only touches the notes can never wipe them
/// by leaving the hours out. [setsCustomHours] defaults to true exactly when an
/// hour is given.
///
/// Setting the hours also stages them on every other slot the same member
/// holds in this event (see `AssignmentBloc.otherSlotsOfSameMember`): the
/// backend refuses a Save that leaves one member with different hours in two
/// roles of one event.
class StageNotesChange extends AssignmentEvent {
  final AssignmentSlot slot;
  final String notes;
  final String? semanticLabelId;
  final String? alternativePhoneNumber;
  final String? alternativeContactName;
  final String? customStartAt;
  final String? customEndAt;
  final bool setsCustomHours;
  const StageNotesChange({
    required this.slot,
    required this.notes,
    this.semanticLabelId,
    this.alternativePhoneNumber,
    this.alternativeContactName,
    this.customStartAt,
    this.customEndAt,
    bool? setsCustomHours,
  })  : assert(
          (customStartAt == null) == (customEndAt == null),
          'custom hours are both set or both null',
        ),
        setsCustomHours =
            setsCustomHours ?? (customStartAt != null || customEndAt != null);
  @override
  List<Object?> get props => [
        slot,
        notes,
        semanticLabelId,
        alternativePhoneNumber,
        alternativeContactName,
        customStartAt,
        customEndAt,
        setsCustomHours,
      ];
}

/// Stage a gap-annotation (note/label) edit on an EMPTY slot — the annotation
/// parallel of StageNotesChange. Written on Save, not immediately.
class StageSlotAnnotation extends AssignmentEvent {
  final AssignmentSlot slot;
  final String note;
  final String? labelId;
  const StageSlotAnnotation({required this.slot, required this.note, required this.labelId});
  @override
  List<Object?> get props => [slot, note, labelId];
}

/// Discard a single staged slot, reverting it to its DB baseline.
class DiscardStagedSlot extends AssignmentEvent {
  final String slotKey;
  const DiscardStagedSlot(this.slotKey);
  @override
  List<Object?> get props => [slotKey];
}

/// Stage a swipe-deletion of [slot]: the row stays visible (struck through)
/// until Save; on Save the assignment (if any) is deleted and — for an IN-quota
/// slot — the role's quota lowers by 1.
class StageSlotDeletion extends AssignmentEvent {
  final AssignmentSlot slot;
  const StageSlotDeletion(this.slot);
  @override
  List<Object?> get props => [slot];
}

/// Stage a manual-add: append a new dirty slot for [member] in [roleType] at
/// [event], raising the role's derived quota by 1 (applied on Save).
class StageManualAdd extends AssignmentEvent {
  final Event event;
  final TeamMember member;
  final String roleType;
  const StageManualAdd({required this.event, required this.member, required this.roleType});
  @override
  List<Object?> get props => [event, member, roleType];
}

/// Re-sync the captured `_baselineQuota` for [eventId] to the admin's OWN
/// event-form quota edit, so a staged deletion/add already touching that role
/// applies as a DELTA on the NEW quota instead of raising a spurious type-G
/// "quota changed" conflict at Save.
///
/// [newRoleRequirements] carries the modal's just-saved role→quota map
/// EXPLICITLY (not read from the live event cache): the event-stream update
/// that refreshes the in-memory quota is async and may not have landed when
/// this fires, so passing the values inline is race-free. Only roles that
/// ALREADY have a captured baseline entry are re-synced — a role with no staged
/// quota action seeds its baseline lazily (from the then-current quota) on
/// first staging, so it must be left alone here.
class RebaselineQuotasForEvent extends AssignmentEvent {
  final String eventId;
  final Map<String, int> newRoleRequirements;
  const RebaselineQuotasForEvent(this.eventId, this.newRoleRequirements);
  @override
  List<Object?> get props => [eventId, newRoleRequirements];
}

/// The event form COMMITTED a targeted row removal for (eventId, roleType):
/// the rows at [deletedIndices] are gone from the DB and every survivor has
/// shifted up by the number of deleted rows below it (Model B).
///
/// Staging has to follow: an entry on a deleted row is dropped (its row no
/// longer exists — nothing to save it onto) and the rest are re-keyed to their
/// new slot indices, so a pending edit keeps pointing at the row the admin
/// made it on. Dispatched by EventFormModal._resolveQuotaReductions, which
/// already performed the DB half.
class ApplyCommittedRowRemoval extends AssignmentEvent {
  final String eventId;
  final String roleType;
  final Set<int> deletedIndices;
  const ApplyCommittedRowRemoval({
    required this.eventId,
    required this.roleType,
    required this.deletedIndices,
  });
  @override
  List<Object?> get props => [eventId, roleType, deletedIndices];
}

/// Discard every staged change, reverting the whole grid to its DB baseline.
class DiscardAllStagedChanges extends AssignmentEvent {
  const DiscardAllStagedChanges();
}

/// Reload staged changes from UserCacheService (crash recovery / app resume).
class RehydrateStagedChanges extends AssignmentEvent {
  const RehydrateStagedChanges();
}

/// Atomically persist every staged change to the database, converging each
/// applied slot to its desired state against the CURRENT (raw) DB, then
/// clear staging + cache on success only (retry-safe on failure).
///
/// [resolutions] maps slotKey -> the admin's choice for a conflicted slot
/// (see AssignmentConflict / classifyStagedConflicts): `takeDb` drops that
/// staged change entirely (no write); any other value (including a slot
/// absent from the map, i.e. no conflict) proceeds with the normal
/// converge-to-desired write.
class SaveStagedChanges extends AssignmentEvent {
  final Map<String, ConflictResolution>? resolutions; // slotKey -> decision
  final CrudActionCompleter? completion;
  const SaveStagedChanges({this.resolutions, this.completion});
  @override
  List<Object?> get props => [resolutions];
}
