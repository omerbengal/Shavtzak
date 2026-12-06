import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:collection/collection.dart';
import 'package:go_router/go_router.dart';
import 'dart:async';
import '../../../domain/entities/assignment.dart';
import '../../../domain/entities/assignment_label.dart';
import '../../../domain/entities/team_member.dart';
import '../../../domain/entities/event.dart';
import '../../../data/repositories/assignment_label_repository.dart';
import '../../../data/repositories/event_repository.dart';
import '../../../data/repositories/team_repository.dart';
import '../../../core/constants/assignment_label_palette.dart';
import '../../../core/utils/one_time_contact.dart';
import '../../../core/utils/filter_persistence.dart';
import '../../../core/utils/crud_action_result.dart';
import '../../../core/utils/custom_hours.dart';
import '../../../core/utils/event_stretch.dart';
import '../../../core/services/environment_service.dart';
import '../../bloc/assignment/assignment_bloc.dart';
import '../../bloc/assignment/assignment_event.dart';
import '../../bloc/assignment/assignment_state.dart';
import '../../bloc/event/event_bloc.dart';
import '../../bloc/event/event_state.dart';
import '../../bloc/user_selection/user_selection_bloc.dart';
import '../../bloc/user_selection/user_selection_event.dart';
import '../../bloc/user_selection/user_selection_state.dart';
import 'models/assignment_slot.dart';
import '../../widgets/interactive_filter_bar.dart';
import '../../widgets/same_day_assignment_mark.dart';
import '../../../core/debug/logger.dart';
import 'assignment_filter_modal.dart';
import 'widgets/assignment_label_management_dialog.dart';
import 'widgets/assignment_save_bar.dart';
import 'widgets/member_picker_field.dart';
import 'widgets/pending_constraint_assign_dialog.dart';
import 'widgets/replacement_hours_dialog.dart';
import 'widgets/staged_save_conflict_flow.dart';
import 'widgets/unsaved_changes_dialog.dart';
import '../event/widgets/event_form_modal.dart';
import 'manual_assignment_flow_dialog.dart';
import '../../widgets/map_location_picker.dart';
import '../../widgets/assignment_label_chip.dart';
import '../../widgets/custom_hours_conflict_dialog.dart';
import '../../widgets/custom_hours_fields.dart';
import '../../widgets/name_search_field.dart';
import '../../../core/utils/constraint_labels.dart';
import '../../widgets/constrained_member_reasons.dart';
import '../../../core/utils/validators.dart';
import '../../../core/utils/phone_input_formatter.dart';
import '../../../core/utils/rtl_text_field_utils.dart';
import '../../../core/utils/search_utils.dart';
import '../../../core/debug/search_action_logger.dart';
import '../../widgets/app_text_field.dart';

class AssignmentListScreen extends StatefulWidget {
  const AssignmentListScreen({super.key});

  @override
  State<AssignmentListScreen> createState() => _AssignmentListScreenState();
}

class _AssignmentLabelSelectionResult {
  final String? selectedLabelId;
  final AssignmentLabel? createdLabel;

  const _AssignmentLabelSelectionResult({
    required this.selectedLabelId,
    this.createdLabel,
  });
}

class _AssignmentLabelCreationResult {
  final AssignmentLabel createdLabel;
  final bool shouldSelectLabel;

  const _AssignmentLabelCreationResult({
    required this.createdLabel,
    required this.shouldSelectLabel,
  });
}

class _AssignmentListScreenState extends State<AssignmentListScreen> {
  AssignmentSlotsLoaded? _lastSlotsState;
  // Track when dropdowns need to be reset (forces new widget instance)
  final Map<String, int> _dropdownResetCounters = {};
  // Track if initial data load is complete (to show loading until both assignments and team members are loaded)
  bool _isInitialLoadComplete = false;
  // Search functionality
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  final SearchActionLogger _searchLog = SearchActionLogger('assignments');
  bool _isMutationInFlight = false;
  String _mutationMessage = '';

  @override
  void initState() {
    super.initState();
    context.read<AssignmentBloc>().add(const LoadAssignmentSlots());
    context.read<AssignmentBloc>().add(const RehydrateStagedChanges());
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchLog.dispose();
    super.dispose();
  }

  /// Handle filter change
  void _onFilterChanged(int newIndex) {
    Logger.action('filter:assignmentStatus', {'index': newIndex});
    setState(() {
      FilterPersistence.assignmentFilterIndex = newIndex;
    });
  }

  void _showAssignmentSnackBar(
    String message, {
    required Color backgroundColor,
  }) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Directionality(
            textDirection: TextDirection.rtl,
            child: Text(message),
          ),
          backgroundColor: backgroundColor,
        ),
      );
  }

  void _startMutation(String message) {
    setState(() {
      _isMutationInFlight = true;
      _mutationMessage = message;
    });
  }

  void _finishMutation() {
    if (!mounted) return;
    setState(() {
      _isMutationInFlight = false;
      _mutationMessage = '';
    });
  }

  void _unfocusDialogInputs(BuildContext context) {
    FocusManager.instance.primaryFocus?.unfocus();
    FocusScope.of(context).unfocus();
  }

  Future<void> _settleDialogFocus(BuildContext context) async {
    _unfocusDialogInputs(context);
    await Future<void>.delayed(Duration.zero);
  }

  Future<CrudActionResult> _dispatchMutation(
    void Function(CrudActionCompleter completion) dispatch,
  ) async {
    final completion = Completer<CrudActionResult>();
    dispatch(completion);
    return await completion.future;
  }

  Widget _buildMutationDialogOverlay() {
    if (!_isMutationInFlight) {
      return const SizedBox.shrink();
    }

    return Positioned.fill(
      child: AbsorbPointer(
        child: Container(
          color: Colors.transparent,
          alignment: Alignment.center,
          child: Container(
            constraints: const BoxConstraints(minWidth: 220, maxWidth: 280),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x22000000),
                  blurRadius: 18,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 3),
                ),
                const SizedBox(height: 16),
                Text(
                  _mutationMessage,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Save every staged assignment change. Classifies staged-vs-DB conflicts
  /// FIRST (baseline captured at staging time vs. the current DB); if any
  /// exist, shows the conflict-resolution dialog and waits for the admin's
  /// resolutions before dispatching the save. Cancelling the dialog leaves
  /// staging fully intact — nothing is saved. Conflict resolution itself is
  /// delegated to [resolveStagedConflictsForSave], the SAME helper the
  /// tab-switch leave-guard uses (see
  /// `swipeable_page_view.dart:_onBottomNavTapped`'s `LeaveDecision.save`
  /// branch), so both Save paths behave identically. See
  /// docs/superpowers/specs/2026-07-15-assignments-staged-save-design.md
  /// ("Conflict handling" / "Save flow").
  Future<void> _onSavePressed() async {
    if (_isMutationInFlight) return;
    final bloc = context.read<AssignmentBloc>();
    if (!bloc.hasStagedChanges) return;
    Logger.action('tap:saveStagedChanges');

    // Slots come from the bloc's cached `lastLoadedSlots` (identical source
    // to the tab-switch leave-guard, for parity): the live `state.slots`
    // when loaded, else the bloc's last-known grid — never an empty list
    // just because the bloc is transiently non-loaded.
    final resolutions = await resolveStagedConflictsForSave(
        context, bloc, bloc.lastLoadedSlots);
    if (!mounted) return;
    if (resolutions == null) {
      return; // cancelled — nothing saved, staging intact
    }

    _startMutation('שומר שינויים...');
    final saveResult = await _dispatchMutation(
      (completion) => bloc.add(
        SaveStagedChanges(resolutions: resolutions, completion: completion),
      ),
    );
    _finishMutation();
    if (!mounted) return;
    _showAssignmentSnackBar(
      saveResult.isSuccess
          ? (saveResult.message ?? 'נשמר')
          : (saveResult.message ?? 'שמירה נכשלה'),
      backgroundColor: saveResult.isSuccess ? Colors.green : Colors.red,
    );
  }

  /// Leave-guard for in-screen exits (home button, logout) — a courtesy
  /// reminder, not data-protection (staged changes already survive in the
  /// cache). See docs/superpowers/specs/
  /// 2026-07-15-assignments-staged-save-design.md ("Leave-guard").
  ///
  /// Returns whether the caller should proceed with its navigation:
  /// - clean (no staged changes) → `true` immediately, no dialog.
  /// - `leave` → `true` (staged changes stay in cache; still dirty on
  ///   return).
  /// - `save` → runs the full save flow (including the per-conflict
  ///   resolution dialog if needed) and proceeds only if it actually
  ///   cleared staging.
  /// - `cancel` / dismissed → `false` (stay).
  Future<bool> _confirmLeaveIfDirty() async {
    final bloc = context.read<AssignmentBloc>();
    if (!bloc.hasStagedChanges) return true;
    final count = bloc.stagedCount;
    final decision = await showUnsavedChangesDialog(context, count: count);
    if (!mounted) return false;
    if (decision == LeaveDecision.leave) return true;
    if (decision == LeaveDecision.save) {
      await _onSavePressed(); // full flow incl. conflict dialog
      if (!mounted) return false;
      return !bloc.hasStagedChanges; // proceed only if save actually cleared staging
    }
    return false; // cancel / dismissed
  }

  /// Confirm, then discard every staged (unsaved) change. See
  /// docs/superpowers/specs/2026-07-15-assignments-staged-save-design.md
  /// ("Discard" — "All-at-once").
  Future<void> _onDiscardAll() async {
    if (_isMutationInFlight) return;
    final bloc = context.read<AssignmentBloc>();
    final blocState = bloc.state;
    final count = blocState is AssignmentSlotsLoaded
        ? blocState.stagedSlotKeys.length
        : 0;
    Logger.action('open:discardAllStagedDialog', {'count': count});
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('ביטול שינויים'),
          content: Text('לבטל את כל $count השינויים שלא נשמרו?'),
          actions: [
            TextButton(
              onPressed: () {
                Logger.action('tap:cancel:discardAllStaged');
                Navigator.of(dialogContext).pop(false);
              },
              child: const Text('חזרה'),
            ),
            TextButton(
              onPressed: () {
                Logger.action('tap:confirm:discardAllStaged');
                Navigator.of(dialogContext).pop(true);
              },
              child:
                  const Text('בטל הכל', style: TextStyle(color: Colors.red)),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      bloc.add(const DiscardAllStagedChanges());
    }
  }

  /// Format location for display based on how it was entered
  /// - Manual location: show as-is
  /// - Map picker from search: show name/address only
  /// - Map picker by pinpoint: show coordinates
  String _formatLocationForDisplay(String location) {
    if (location.isEmpty) return '-';

    // Check if location was picked using map picker (contains || separator)
    if (location.contains('||')) {
      // This is a map-picked location from search
      final strippedLocation = MapLocationResult.stripCoordinates(location);

      if (strippedLocation.isNotEmpty) {
        // Location was picked from search result - show the name/address
        return strippedLocation;
      }
    }

    // Check if this is coordinates-only (pinpointed on map)
    final (lat, lng) = MapLocationResult.parseCoordinates(location);
    if (lat != null && lng != null) {
      // Check if the entire location string is just coordinates
      // This happens when admin pinpoints directly on map
      final coordPattern = RegExp(r'^\s*\d+\.\d+\s*,\s*\d+\.\d+\s*$');
      if (coordPattern.hasMatch(location)) {
        // This is a pinpointed location - format coordinates nicely
        return '${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}';
      }
    }

    // This is a manually entered location - show as-is
    return location;
  }

  /// Filter assignments based on selected filter index
  List<AssignmentSlot> _filterAssignments(
      List<AssignmentSlot> slots, int filterIndex) {
    switch (filterIndex) {
      case 0: // All
        return slots;
      case 1: // Filled (משובצים)
        return slots.where((s) => s.isFilled).toList();
      case 2: // Unfilled (לא משובצים)
        return slots.where((s) => !s.isFilled).toList();
      default:
        return slots;
    }
  }

  /// Filter slots by search query (event name, location, role name, member
  /// name, label)
  List<AssignmentSlot> _searchSlots(List<AssignmentSlot> slots) {
    if (_searchQuery.isEmpty) {
      return slots;
    }

    final normalizedQuery = normalizeForSearch(_searchQuery);
    return slots.where((slot) {
      // Search in event name
      if (normalizeForSearch(slot.event.name).contains(normalizedQuery)) {
        return true;
      }
      // Search in event location, as displayed — a map-picked location is
      // stored as "Name||lat,lng", so the coordinates must not be matched
      if (slot.event.location.isNotEmpty &&
          normalizeForSearch(_formatLocationForDisplay(slot.event.location))
              .contains(normalizedQuery)) {
        return true;
      }
      // Search in role Hebrew name
      if (normalizeForSearch(slot.role.hebrewName).contains(normalizedQuery)) {
        return true;
      }
      // Search in assigned member name (if filled)
      if (slot.isFilled && slot.currentAssignment?.teamMember?.name != null) {
        if (normalizeForSearch(slot.currentAssignment!.teamMember!.name)
            .contains(normalizedQuery)) {
          return true;
        }
      }
      // Search in semantic label name (if filled)
      final semanticLabelName =
          slot.currentAssignment?.semanticLabel?.hebrewName;
      if (semanticLabelName != null &&
          normalizeForSearch(semanticLabelName).contains(normalizedQuery)) {
        return true;
      }
      return false;
    }).toList();
  }

  List<AssignmentSlot> _sortSlotsForDisplay(List<AssignmentSlot> slots) {
    final sorted = List<AssignmentSlot>.from(slots);
    final originalIndexes = <String, int>{
      for (int index = 0; index < slots.length; index++)
        _getSlotKey(slots[index]): index,
    };

    sorted.sort((a, b) {
      final originalCompare = (originalIndexes[_getSlotKey(a)] ?? 0)
          .compareTo(originalIndexes[_getSlotKey(b)] ?? 0);

      final sameEvent = a.event.id == b.event.id;
      if (!sameEvent) {
        return originalCompare;
      }

      // Off-quota rows always sort below their in-quota siblings, mirroring the
      // BLoC's _compareAssignmentSlots (a duplicate-slotIndex off-quota row
      // shares its sibling's slot-key and could otherwise render above it).
      if (a.isOffQuota != b.isOffQuota) {
        return a.isOffQuota ? 1 : -1;
      }

      final aLabel = a.currentAssignment?.semanticLabel;
      final bLabel = b.currentAssignment?.semanticLabel;

      int compareLabels() {
        if (aLabel == null && bLabel == null) {
          return 0;
        }
        if (aLabel == null) return 1;
        if (bLabel == null) return -1;

        final bySortOrder = aLabel.sortOrder.compareTo(bLabel.sortOrder);
        if (bySortOrder != 0) return bySortOrder;

        return aLabel.hebrewName.compareTo(bLabel.hebrewName);
      }

      final byRoleOrder = a.role.sortOrder.compareTo(b.role.sortOrder);
      final byRoleKey = a.role.key.compareTo(b.role.key);

      if (FilterPersistence.assignmentSortBySemanticLabel) {
        final byLabel = compareLabels();
        if (byLabel != 0) return byLabel;

        if (byRoleOrder != 0) return byRoleOrder;
        if (byRoleKey != 0) return byRoleKey;
        return originalCompare;
      }

      if (byRoleOrder != 0) return byRoleOrder;
      if (byRoleKey != 0) return byRoleKey;

      final byLabel = compareLabels();
      if (byLabel != 0) return byLabel;

      return originalCompare;
    });

    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          titleSpacing: 0,
          title: Row(
            children: [
              // Leading: past-events toggle chip
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                child: GestureDetector(
                  onTap: () {
                    Logger.action('toggle:showPastEvents', {
                      'on': !FilterPersistence.showPastEvents,
                    });
                    setState(() {
                      FilterPersistence.showPastEvents =
                          !FilterPersistence.showPastEvents;
                    });
                    // Reload assignments with new filter setting
                    context
                        .read<AssignmentBloc>()
                        .add(const LoadAssignmentSlots());
                  },
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      color: FilterPersistence.showPastEvents
                          ? Colors.green.shade50
                          : Colors.grey.shade100,
                      border: Border.all(
                        color: FilterPersistence.showPastEvents
                            ? Colors.green
                            : Colors.grey.shade400,
                        width: 2,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        FilterPersistence.showPastEvents
                            ? 'אירועי עבר'
                            : 'ללא עבר',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: FilterPersistence.showPastEvents
                              ? Colors.green.shade700
                              : Colors.grey.shade700,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
              ),
              // Centered title
              const Expanded(
                child: Center(
                    child: Text('שיבוצים', style: TextStyle(fontSize: 20))),
              ),
              // Trailing icons
              IconButton(
                icon: const Icon(Icons.label_outline),
                tooltip: 'ניהול לייבלים',
                onPressed: () {
                  Logger.action('open:assignmentLabelManagementDialog');
                  showDialog(
                    context: context,
                    builder: (context) =>
                        const AssignmentLabelManagementDialog(),
                  );
                },
                iconSize: 22,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              ),
              IconButton(
                icon: const Icon(Icons.home),
                tooltip: 'בית',
                onPressed: () async {
                  Logger.action('tap:home');
                  if (await _confirmLeaveIfDirty()) {
                    if (!context.mounted) return;
                    final envPrefix = EnvironmentService.instance.routePrefix;
                    context.go('$envPrefix/admin');
                  }
                },
                iconSize: 22,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              ),
              IconButton(
                icon: const Icon(Icons.logout),
                tooltip: 'התנתק',
                onPressed: () async {
                  Logger.action('tap:logout');
                  if (await _confirmLeaveIfDirty()) {
                    if (!context.mounted) return;
                    _logout(context);
                  }
                },
                iconSize: 22,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              ),
            ],
          ),
        ),
        floatingActionButton: BlocBuilder<AssignmentBloc, AssignmentState>(
          builder: (context, state) {
            final stagedCount = state is AssignmentSlotsLoaded
                ? state.stagedSlotKeys.length
                : (_lastSlotsState?.stagedSlotKeys.length ?? 0);
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AssignmentSaveBar(
                  stagedCount: stagedCount,
                  onSave: _onSavePressed,
                  onDiscardAll: _onDiscardAll,
                ),
                const SizedBox(width: 12),
                FloatingActionButton(
                  heroTag: 'assignment-list-fab',
                  backgroundColor: Colors.blue,
                  tooltip: 'שיבוץ ידני',
                  onPressed: _isMutationInFlight
                      ? null
                      : () => _showManualAssignmentFlow(),
                  child: const Icon(Icons.add, color: Colors.white),
                ),
              ],
            );
          },
        ),
        body: BlocListener<EventBloc, EventState>(
          listener: (context, state) {
            if (state is EventError) {
              _showAssignmentSnackBar(
                state.message,
                backgroundColor: Colors.red,
              );
            }
          },
          child: Stack(
            children: [
              BlocConsumer<AssignmentBloc, AssignmentState>(
                listener: (context, state) {
                  if (state is AssignmentError) {
                    _showAssignmentSnackBar(
                      state.message,
                      backgroundColor: Colors.red,
                    );
                  } else if (state is AssignmentOperationSuccess) {
                    _showAssignmentSnackBar(
                      state.message,
                      backgroundColor: Colors.green,
                    );
                  } else if (state is AssignmentConflictWarning) {
                    _showAssignmentSnackBar(
                      'שיבוץ לא בוצע: ${state.conflicts.join(", ")}',
                      backgroundColor: Colors.orange,
                    );
                  }
                },
                builder: (context, state) {
                  // Always show last known state if available, unless explicitly loading
                  if (state is AssignmentLoading && _lastSlotsState == null) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  if (state is AssignmentSlotsLoaded) {
                    // Hold the spinner until the team members have actually
                    // arrived. The bloc says so outright (`membersLoaded`); it
                    // used to be guessed from "some slot has an available
                    // member", which is also false when every member IS loaded
                    // and unavailable, and then nothing re-ran the builder.
                    if (!_isInitialLoadComplete && !state.membersLoaded) {
                      return const Center(child: CircularProgressIndicator());
                    }

                    // Mark initial load as complete
                    if (!_isInitialLoadComplete) {
                      _isInitialLoadComplete = true;
                    }

                    // Update _lastSlotsState with current state
                    _lastSlotsState = state;
                    return _buildSlotGrid(state);
                  }

                  // For any other state (Operating, Success, Error), keep showing last state if available
                  if (_lastSlotsState != null) {
                    return _buildSlotGrid(_lastSlotsState!);
                  }

                  // Only show error UI if we have no cached state
                  if (state is AssignmentError) {
                    return _buildErrorState(state.message);
                  }

                  return _buildEmptyState(0, 0, 0);
                },
              ),
              _buildMutationDialogOverlay(),
            ],
          ),
        ),
      ),
    );
  }

  // Store all slots for double-assignment checking
  List<AssignmentSlot> _allSlots = [];

  // Get unique key for a slot's dropdown
  String _getSlotKey(AssignmentSlot slot) {
    return '${slot.event.id}_${slot.role.key}_${slot.slotIndex}';
  }

  // Reset a dropdown by incrementing its counter (forces new widget with fresh state)
  void _resetDropdown(AssignmentSlot slot) {
    final key = _getSlotKey(slot);
    setState(() {
      _dropdownResetCounters[key] = (_dropdownResetCounters[key] ?? 0) + 1;
    });
  }

  Widget _buildSlotGrid(AssignmentSlotsLoaded state) {
    return StreamBuilder<List<AssignmentLabel>>(
      stream: context.read<AssignmentLabelRepository>().watchAssignmentLabels(),
      builder: (context, labelSnapshot) {
        final liveLabels = labelSnapshot.data ?? const <AssignmentLabel>[];
        final liveSlots = _applyAssignmentLabelsToSlots(
          state.slots,
          liveLabels,
        );

        // Store all slots for checking
        _allSlots = liveSlots;

        // Apply event filter first
        var filteredSlots = liveSlots;
        if (state.selectedEventIds.isNotEmpty) {
          filteredSlots = filteredSlots
              .where((s) => state.selectedEventIds.contains(s.event.id))
              .toList();
        }

        // Calculate statistics based on all slots (before assignment filter)
        final totalSlots = filteredSlots.length;
        final filledSlots = filteredSlots.where((s) => s.isFilled).length;
        final unfilledSlots = filteredSlots.where((s) => !s.isFilled).length;

        // Apply assignment filter
        final filteredByStatus = _filterAssignments(
            filteredSlots, FilterPersistence.assignmentFilterIndex);

        // Apply semantic label filter
        var filteredByLabel = filteredByStatus;
        if (FilterPersistence.selectedAssignmentLabelIds.isNotEmpty) {
          filteredByLabel = filteredByStatus.where((slot) {
            final semanticLabelId = slot.currentAssignment?.semanticLabelId;
            return semanticLabelId != null &&
                FilterPersistence.selectedAssignmentLabelIds.contains(
                  semanticLabelId,
                );
          }).toList();
        }

        // Apply search filter
        final slots = _sortSlotsForDisplay(_searchSlots(filteredByLabel));
        final hasVisibleSlots = slots.isNotEmpty;
        final activeFilterCount = state.selectedEventIds.length +
            FilterPersistence.selectedAssignmentCategoryIds.length +
            FilterPersistence.selectedAssignmentLabelIds.length;

        return RefreshIndicator(
          onRefresh: () async {
            Logger.action('tap:refreshSlots');
            context.read<AssignmentBloc>().add(const LoadAssignmentSlots());
            await Future.delayed(const Duration(milliseconds: 500));
          },
          child: Column(
            children: [
              // Interactive filter bar
              InteractiveFilterBar(
                options: [
                  FilterOption(label: 'סה״כ', count: totalSlots.toString()),
                  FilterOption(label: 'משובצים', count: filledSlots.toString()),
                  FilterOption(
                      label: 'לא משובצים', count: unfilledSlots.toString()),
                ],
                selectedIndex: FilterPersistence.assignmentFilterIndex,
                onFilterChanged: _onFilterChanged,
              ),

              // Search bar with filter button inside
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Directionality(
                  textDirection: TextDirection.rtl,
                  child: AppTextField(
                    controller: _searchController,
                    decoration: InputDecoration(
                      hintText: 'חיפוש באירוע, מיקום, תפקיד, שם או לייבל...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Clear button (only when there's text)
                          if (_searchQuery.isNotEmpty)
                            IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                Logger.action('tap:clearSearch');
                                setState(() {
                                  _searchController.clear();
                                  _searchQuery = '';
                                });
                              },
                            ),
                          // Filter button (always visible)
                          IconButton(
                            icon: Badge(
                              isLabelVisible: activeFilterCount > 0,
                              label: Text(activeFilterCount.toString()),
                              child: Icon(
                                Icons.filter_list,
                                color: activeFilterCount > 0
                                    ? Colors.blue.shade700
                                    : null,
                              ),
                            ),
                            onPressed: () {
                              Logger.action('open:filterModal');
                              _showFilterModal(context, state);
                            },
                            tooltip: activeFilterCount == 0
                                ? 'סינון לפי אירוע ולייבל'
                                : 'קיימים $activeFilterCount מסננים פעילים',
                          ),
                        ],
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                    ),
                    onChanged: (value) {
                      _searchLog.onQueryChanged(value);
                      setState(() {
                        _searchQuery = value;
                      });
                    },
                  ),
                ),
              ),

              if (hasVisibleSlots)
                // Header row
                Container(
                  height: 48,
                  color: Colors.grey.shade200,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        // Event column (matches data row flex: 3)
                        Expanded(
                            flex: 3,
                            child: Text('אירוע',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontWeight: FontWeight.bold))),
                        // Role column (matches data row flex: 2)
                        Expanded(
                            flex: 2,
                            child: Text('תפקיד',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontWeight: FontWeight.bold))),
                        // Assignment column (matches data row flex: 3)
                        Expanded(
                            flex: 3,
                            child: Text('שיבוץ',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontWeight: FontWeight.bold))),
                      ],
                    ),
                  ),
                ),

              // Grid rows
              Expanded(
                child: hasVisibleSlots
                    ? Builder(
                        builder: (context) {
                          final showLoadMore =
                              FilterPersistence.showPastEvents && state.hasMorePast;
                          return ListView.builder(
                            padding: const EdgeInsets.only(bottom: 80),
                            itemCount: slots.length + (showLoadMore ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (showLoadMore && index == slots.length) {
                                return _buildLoadMorePastButton(state);
                              }
                              final row = _buildSlotRow(
                                  slots[index],
                                  state.stagedSlotKeys,
                                  state.stagedGoneSlotKeys,
                                  liveLabels);
                              // Task 7 (SG7): a synthesized orphaned-annotation
                              // row (AssignmentBloc._buildOrphanedAnnotationSlots)
                              // already carries its OWN "יימחק בשמירה" stripe,
                              // built inline in
                              // _buildOrphanedAnnotationRemovalRow — its
                              // slotKey can never be in stagedDeletionSlotKeys
                              // or stagedGoneSlotKeys below (both are pure
                              // functions of _stagedChanges, unrelated to
                              // _stagedSlotAnnotations — see
                              // AssignmentBloc._computeStagedDeletionKeys /
                              // _computeStagedGoneKeys) UNLESS this exact
                              // (event, role, slotIndex) also independently
                              // carries a staged ASSIGNMENT change that
                              // happens to satisfy stagedGoneSlotKeys — an
                              // edge case narrow enough that guarding it here
                              // (skip both generic checks for this row type)
                              // is simpler and safer than teaching the bloc's
                              // two _stagedChanges-only helpers about the
                              // unrelated annotation-staging map. Real
                              // off-quota ASSIGNMENT rows and normal rows are
                              // unaffected (isOrphanedAnnotationRow is false
                              // for both), so this changes nothing about the
                              // two checks below for them.
                              final slot = slots[index];
                              final isOrphanedAnnotationRow = slot.isOffQuota &&
                                  slot.currentAssignment == null &&
                                  slot.gapAnnotation != null;
                              if (isOrphanedAnnotationRow) {
                                return row;
                              }
                              // A row queued for delete (swipe-delete, not yet
                              // saved) takes precedence over "gone" — it's an
                              // explicit local action — and gets the
                              // "יימחק בשמירה" overlay. Otherwise, a dirty row
                              // whose DB assignment was deleted upstream is
                              // kept visible but marked with the red
                              // diagonal-stripe overlay (see stagedGoneSlotKeys
                              // / _withDeletedRemotelyOverlay).
                              final slotKey = _getSlotKey(slot);
                              if (state.stagedDeletionSlotKeys
                                  .contains(slotKey)) {
                                return _withStripeOverlay(row,
                                    badgeText: 'יימחק בשמירה');
                              }
                              return state.stagedGoneSlotKeys.contains(slotKey)
                                  ? _withDeletedRemotelyOverlay(row)
                                  : row;
                            },
                          );
                        },
                      )
                    : Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.assignment_outlined,
                                size: 80, color: Colors.grey.shade400),
                            const SizedBox(height: 16),
                            Text(
                              _searchQuery.isNotEmpty
                                  ? 'לא נמצאו תוצאות לחיפוש'
                                  : FilterPersistence.assignmentFilterIndex == 1
                                      ? 'אין תפקידים משובצים'
                                      : FilterPersistence
                                                  .assignmentFilterIndex ==
                                              2
                                          ? 'אין תפקידים פנויים'
                                          : 'אין תפקידים להצגה',
                              style: TextStyle(
                                  fontSize: 18, color: Colors.grey.shade600),
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLoadMorePastButton(AssignmentSlotsLoaded state) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Align(
        alignment: Alignment.center,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            backgroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          ),
          onPressed: state.isLoadingMorePast
              ? null
              : () {
                  Logger.action('tap:loadMorePast');
                  context
                      .read<AssignmentBloc>()
                      .add(const LoadMorePastAssignmentSlots());
                },
          icon: state.isLoadingMorePast
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.expand_more),
          label: const Text('טען עוד'),
        ),
      ),
    );
  }

  List<AssignmentSlot> _applyAssignmentLabelsToSlots(
    List<AssignmentSlot> slots,
    List<AssignmentLabel> labels,
  ) {
    if (slots.isEmpty) {
      return slots;
    }

    final labelsById = {
      for (final label in labels) label.id: label,
    };

    return slots.map((slot) {
      final assignment = slot.currentAssignment;
      if (assignment == null) {
        return slot;
      }

      final updatedAssignment = assignment.copyWith(
        semanticLabel: () => assignment.semanticLabelId == null
            ? null
            : labelsById[assignment.semanticLabelId!],
      );

      return slot.copyWith(currentAssignment: updatedAssignment);
    }).toList();
  }

  /// Wraps a rendered slot [row] with a translucent bright-red diagonal-stripe
  /// wash plus a small top-center [badgeText] badge. Non-interactive
  /// (IgnorePointer), so the row underneath stays swipe- and tap-able for
  /// discard / Save-resolution / re-staging. Shared by
  /// [_withDeletedRemotelyOverlay] (stagedGoneSlotKeys) and the
  /// stagedDeletionSlotKeys overlay applied in the row builder — same visual
  /// treatment, different badge text.
  Widget _withStripeOverlay(Widget row, {required String badgeText}) {
    return Stack(
      children: [
        row,
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: const _DiagonalStripesPainter(),
              child: Align(
                alignment: Alignment.topCenter,
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 24),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.red.shade700,
                    borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(6)),
                  ),
                  child: Text(
                    badgeText,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Wraps a rendered slot [row] with the "deleted upstream, kept because
  /// dirty" marker. Applied to rows in
  /// [AssignmentSlotsLoaded.stagedGoneSlotKeys] — a dirty row whose backing DB
  /// assignment was deleted remotely.
  Widget _withDeletedRemotelyOverlay(Widget row) {
    return _withStripeOverlay(
      row,
      badgeText: 'שורה זו נמחקה מהשרת, אבל קיים שינוי שמור מקומית',
    );
  }

  /// The optional "extra info" block shown beneath an assignment row — the
  /// semantic-label chip, the notes card, and the alternative-phone card.
  /// Shared by in-quota rows ([_buildSlotRow]) and off-quota rows
  /// ([_buildOffQuotaRow]) so a note / label / phone still shows when a row
  /// falls OUTSIDE its quota (e.g. after the role's quota was reduced). Returns
  /// null when the assignment has nothing extra to show.
  ///
  /// The member's custom hours, when they have usable ones, are the first line:
  /// plain text, no icon and no card.
  Widget? _buildAssignmentExtraInfo(Assignment? assignment) {
    if (assignment == null) return null;
    final customHours = assignment.customWindow;
    final hasNotes = assignment.notes.isNotEmpty;
    final hasSemanticLabel = assignment.semanticLabel != null;
    final altContact = oneTimeContactText(assignment);
    final hasAltPhone = altContact != null;
    if (customHours == null &&
        !hasNotes &&
        !hasSemanticLabel &&
        !hasAltPhone) {
      return null;
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Column(
          children: [
            if (customHours != null) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  'שעות מותאמות: ${formatCustomHours(customHours)}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.indigo.shade800,
                  ),
                ),
              ),
              if (hasSemanticLabel || hasNotes || hasAltPhone)
                const SizedBox(height: 4),
            ],
            if (hasSemanticLabel) ...[
              Align(
                alignment: Alignment.center,
                child: AssignmentLabelChip(
                  label: assignment.semanticLabel!,
                  fontSize: 10,
                  maxLines: 3,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                ),
              ),
              if (hasNotes || hasAltPhone) const SizedBox(height: 4),
            ],
            // Notes card
            if (hasNotes)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.purple.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.purple.shade200),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.note_alt_outlined,
                      size: 14,
                      color: Colors.purple.shade700,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'הערות לשיבוץ: ',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.purple.shade800,
                              ),
                            ),
                            TextSpan(
                              text: assignment.notes,
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.purple.shade900,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            // Alternative phone card
            if (hasAltPhone) ...[
              if (hasNotes) const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.teal.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.teal.shade200),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.phone_android,
                      size: 14,
                      color: Colors.teal.shade700,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'איש קשר חד-פעמי לשיבוץ: ',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.teal.shade800,
                              ),
                            ),
                            TextSpan(
                              text: altContact,
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.teal.shade900,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Purple note card + label chip for an EMPTY slot's gap annotation. Mirrors
  /// the filled-row extra-info styling. Returns null when the gap has none.
  Widget? _buildGapAnnotationInfo(
      AssignmentSlot slot, List<AssignmentLabel> labels) {
    final ann = slot.gapAnnotation?.annotation;
    if (ann == null || ann.isEmpty) return null;
    final label = ann.labelId == null
        ? null
        : labels.firstWhereOrNull((l) => l.id == ann.labelId);
    final hasNote = ann.note.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Column(
          children: [
            if (label != null) ...[
              Align(
                alignment: Alignment.center,
                child: AssignmentLabelChip(
                  label: label,
                  fontSize: 10,
                  maxLines: 3,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                ),
              ),
              if (hasNote) const SizedBox(height: 4),
            ],
            if (hasNote)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.purple.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.purple.shade200),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.note_alt_outlined,
                        size: 14, color: Colors.purple.shade700),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text.rich(TextSpan(children: [
                        TextSpan(
                          text: 'הערת שיבוץ: ',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.purple.shade800),
                        ),
                        TextSpan(
                          text: ann.note,
                          style: TextStyle(
                              fontSize: 11, color: Colors.purple.shade900),
                        ),
                      ])),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSlotRow(AssignmentSlot slot, Set<String> stagedSlotKeys,
      Set<String> stagedGoneSlotKeys, List<AssignmentLabel> liveLabels) {
    if (slot.isOffQuota) {
      // Task 7 (SG7): a synthesized note-only row
      // (AssignmentBloc._buildOrphanedAnnotationSlots) for a staged
      // annotation DELETE that fell out of quota — there is no assignment
      // here, so it must be intercepted BEFORE _buildOffQuotaRow, which
      // force-unwraps `currentAssignment!` and would crash on it. A REAL
      // off-quota row (an assignment with no matching quota slot) always has
      // a non-null currentAssignment, so it is untouched and still falls
      // through to _buildOffQuotaRow exactly as before.
      if (slot.currentAssignment == null && slot.gapAnnotation != null) {
        return _buildOrphanedAnnotationRemovalRow(
            slot, liveLabels, stagedSlotKeys.contains(_getSlotKey(slot)));
      }
      return _buildOffQuotaRow(slot, stagedSlotKeys, stagedGoneSlotKeys);
    }

    // Dirty marker: a slot with an unsaved staged change gets a bright,
    // thick yellow border (not a conflict marker — conflicts are only
    // surfaced at Save time). See "Dirty marker (the yellow border)" in
    // docs/superpowers/specs/2026-07-15-assignments-staged-save-design.md.
    final isDirty = stagedSlotKeys.contains(_getSlotKey(slot));

    final extraInfo = slot.isFilled
        ? _buildAssignmentExtraInfo(slot.currentAssignment)
        : _buildGapAnnotationInfo(slot, liveLabels);

    final rowContent = Container(
      decoration: BoxDecoration(
        border: isDirty
            ? Border.all(color: Colors.amber, width: 3)
            : Border(
                bottom: BorderSide(color: Colors.grey.shade400, width: 1.5)),
        color: slot.isFilled ? null : Colors.orange.shade50,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Main row content
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  // Event column
                  Expanded(
                    flex: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        GestureDetector(
                          onTap: () {
                            Logger.action('open:eventFormModal', {
                              'eventId': slot.event.id,
                            });
                            _showEventFormModal(slot.event);
                          },
                          child: Text(
                            slot.event.name,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: Colors.blue,
                              decoration: TextDecoration.none,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        // Line 1: Dates formatted in Hebrew
                        Text(
                          _formatEventDatesHebrew(slot.event),
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade600),
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        // Line 2: Times formatted with labels - responsive layout
                        Builder(
                          builder: (context) {
                            // Check if screen is narrow (phone) using actual screen width
                            final screenWidth =
                                MediaQuery.of(context).size.width;
                            final isNarrow = screenWidth < 880;

                            if (isNarrow) {
                              // Narrow screen: each time field on a separate row
                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (slot.event.assemblyTime.isNotEmpty)
                                    Text(
                                      'התייצבות: ${slot.event.assemblyTime}',
                                      style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey.shade600),
                                      textAlign: TextAlign.center,
                                    ),
                                  if (slot.event.startTime.isNotEmpty)
                                    Text(
                                      'התכנסות: ${slot.event.startTime}',
                                      style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey.shade600),
                                      textAlign: TextAlign.center,
                                    ),
                                  if (slot.event.actualShowStartTime.isNotEmpty)
                                    Text(
                                      'תחילת מופע: ${slot.event.actualShowStartTime}',
                                      style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey.shade600),
                                      textAlign: TextAlign.center,
                                    ),
                                  if (slot.event.endTime.isNotEmpty)
                                    Text(
                                      'סיום מופע משוער: ${slot.event.endTime}',
                                      style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey.shade600),
                                      textAlign: TextAlign.center,
                                    ),
                                  if (slot.event.teamEndTime.isNotEmpty)
                                    Text(
                                      'סיום צוות משוער: ${slot.event.teamEndTime}',
                                      style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey.shade600),
                                      textAlign: TextAlign.center,
                                    ),
                                ],
                              );
                            } else {
                              // Wide screen: single line with all times
                              return Text(
                                _formatTimeFields(slot.event),
                                style: TextStyle(
                                    fontSize: 10, color: Colors.grey.shade600),
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              );
                            }
                          },
                        ),
                        // Line 3: Location (only if not empty)
                        if (slot.event.location.isNotEmpty)
                          Text(
                            _formatLocationForDisplay(slot.event.location),
                            style: TextStyle(
                                fontSize: 10, color: Colors.grey.shade500),
                            textAlign: TextAlign.center,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),

                  // Role column
                  Expanded(
                    flex: 2,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // Role name text (always centered)
                        GestureDetector(
                          onTap: () {
                            Logger.action('open:eventFormModal', {
                              'eventId': slot.event.id,
                              'role': slot.role.key,
                            });
                            _showEventFormModal(slot.event,
                                selectedRoleKey: slot.role.key);
                          },
                          child: Text(
                            slot.role.hebrewName,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.blue,
                              decoration: TextDecoration.none,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        // Warning icon overlaid on the left edge (doesn't push text)
                        if (slot.hasDoubleAssignment)
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            child: Tooltip(
                              message:
                                  'משובץ גם ל: ${slot.otherRoles.join(", ")}',
                              child: InkWell(
                                onTap: () {
                                  Logger.action('open:doubleAssignmentDialog', {
                                    'eventId': slot.event.id,
                                    'role': slot.role.key,
                                  });
                                  showDialog(
                                    context: context,
                                    builder: (dialogContext) => Directionality(
                                      textDirection: TextDirection.rtl,
                                      child: AlertDialog(
                                        title: Row(
                                          children: const [
                                            Icon(Icons.warning,
                                                color: Colors.orange),
                                            SizedBox(width: 8),
                                            Text('שיבוץ כפול'),
                                          ],
                                        ),
                                        content: Text(
                                          'משובץ גם לתפקידים: ${slot.otherRoles.join(", ")}',
                                          style: const TextStyle(fontSize: 16),
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () {
                                              Logger.action(
                                                  'tap:close:doubleAssignmentDialog');
                                              Navigator.of(dialogContext).pop();
                                            },
                                            child: const Text('סגור'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                                child: const Icon(
                                  Icons.warning,
                                  color: Colors.orange,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                  // Assignment cell with dropdown and buttons
                  Expanded(
                    flex: 3,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(start: 8.0),
                      child: _buildAssignmentCell(slot, isDirty: isDirty),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Notes / label / alt-phone section (shared with off-quota rows).
          if (extraInfo != null) extraInfo,
        ],
      ),
    );

    // Return the assignment row with swipe gestures:
    // - Swipe left (endToStart): Delete slot
    // - Swipe right (startToEnd): Edit notes (filled) / gap annotation (empty)
    return Dismissible(
      key: Key('slot_${slot.event.id}_${slot.role.key}_${slot.slotIndex}'),
      // Both directions, for filled AND empty slots: right-swipe edits
      // (notes for a filled slot, the gap annotation for an empty one);
      // left-swipe stages a delete either way.
      direction: DismissDirection.horizontal,
      // Right-to-left swipe (delete) - red background
      secondaryBackground: Container(
        alignment: Alignment.centerLeft, // RTL: left side is the visible side
        padding: const EdgeInsets.only(left: 20),
        color: Colors.red,
        child: const Icon(Icons.delete, color: Colors.white, size: 32),
      ),
      // Left-to-right swipe (notes) - blue background
      background: Container(
        alignment: Alignment.centerRight, // RTL: right side is the visible side
        padding: const EdgeInsets.only(right: 20),
        color: Colors.blue,
        child: const Icon(Icons.edit_note, color: Colors.white, size: 32),
      ),
      dismissThresholds: const {
        DismissDirection.endToStart: 0.5,
        DismissDirection.startToEnd: 0.5,
      },
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          // Notes / gap-annotation swipe - show the appropriate dialog
          if (slot.isFilled && slot.currentAssignment != null) {
            Logger.action('swipeEdit:notesDialog', {
              'assignmentId': slot.currentAssignment?.id,
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _showNotesDialog(slot);
              }
            });
          } else if (!slot.isFilled) {
            Logger.action('swipeEdit:gapAnnotationDialog', {
              'eventId': slot.event.id,
              'role': slot.role.key,
              'slotIndex': slot.slotIndex,
            });
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _showGapAnnotationDialog(slot);
              }
            });
          }
          return false; // Never actually dismiss
        }
        // Delete swipe: stage the deletion instead of writing immediately.
        // Staging is reversible (red "יימחק בשמירה" stripe + inline ↩ until
        // Save), so there is no confirmation dialog anymore. Always return
        // false so the Dismissible snaps back rather than actually
        // dismissing: the row stays in the widget tree (now rendered with
        // the stripe overlay) because the bloc's rebuilt state still
        // contains it. If confirmDismiss returned true here (or the row were
        // removed via onDismissed), the very next rebuild — with the row
        // still present in AssignmentSlotsLoaded.slots — would throw
        // Flutter's "A dismissed Dismissible widget is still part of the
        // tree".
        Logger.action('swipe:stageDelete', {'slot': _getSlotKey(slot)});
        await _handleSlotDismiss(slot);
        return false;
      },
      child: rowContent,
    );
  }

  /// A row for an assignment that has no matching quota slot. Display + delete
  /// only: no dropdown, no notes-edit swipe. Swipe-left STAGES deletion of
  /// the assignment document (no quota change — it is already outside the
  /// quota); the actual delete happens on Save, same as an in-quota row.
  Widget _buildOffQuotaRow(AssignmentSlot slot, Set<String> stagedSlotKeys,
      Set<String> stagedGoneSlotKeys) {
    final assignment = slot.currentAssignment!;
    final memberName = assignment.teamMember?.name ?? 'לא ידוע';
    // Off-quota rows are display + delete only (no dropdown, no notes-edit
    // swipe): a real off-quota row's swipe STAGES its deletion (see
    // confirmDismiss below), same as an in-quota row. The exception is a
    // re-materialized "deleted upstream" staged row (isGone): a staged edit
    // whose slot vanished, injected here by _materializeGoneStagedRows so it
    // stays visible under the red-stripe overlay; its swipe discards the
    // local edit instead of staging a delete (there is nothing left in the
    // DB to delete).
    final isDirty = stagedSlotKeys.contains(_getSlotKey(slot));
    final isGone = stagedGoneSlotKeys.contains(_getSlotKey(slot));
    // A note / label / phone must still show when the row is out of quota.
    final extraInfo = _buildAssignmentExtraInfo(assignment);

    return Dismissible(
      key: Key(
          isGone ? 'gone_${_getSlotKey(slot)}' : 'offquota_${assignment.id}'),
      direction: DismissDirection.endToStart,
      secondaryBackground: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 20),
        color: Colors.red,
        child: const Icon(Icons.delete, color: Colors.white, size: 32),
      ),
      background: const SizedBox.shrink(),
      dismissThresholds: const {DismissDirection.endToStart: 0.5},
      confirmDismiss: (direction) async {
        if (isGone) {
          // Re-materialized "deleted upstream" staged row: its DB assignment is
          // gone, so swiping discards the LOCAL staged edit (nothing to delete
          // in the DB; Save would otherwise re-create it).
          final assignmentBloc = context.read<AssignmentBloc>();
          final discard = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => Directionality(
              textDirection: TextDirection.rtl,
              child: AlertDialog(
                title: const Text('ביטול שינוי מקומי'),
                content: const Text(
                  'השיבוץ הזה נמחק בשרת. לבטל את השינוי המקומי? '
                  '(לחלופין, שמירה תיצור אותו מחדש.)',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                    child: const Text('חזרה'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(true),
                    child: const Text('בטל שינוי',
                        style: TextStyle(color: Colors.red)),
                  ),
                ],
              ),
            ),
          );
          if (discard == true) {
            Logger.action(
                'tap:discardGoneStagedRow', {'slot': _getSlotKey(slot)});
            assignmentBloc.add(DiscardStagedSlot(_getSlotKey(slot)));
          }
          return false;
        }
        // Off-quota row backed by a real DB assignment: stage its deletion
        // (reversible — red "יימחק בשמירה" stripe + inline ↩ until Save)
        // instead of writing immediately. No quota change on Save either —
        // the derived-quota helper ignores slotIndex >= baseline. Always
        // return false so the Dismissible snaps back instead of actually
        // dismissing; see the in-quota row's confirmDismiss for why an
        // actual dismissal would throw once the row re-renders from staged
        // state.
        Logger.action('swipe:stageDelete', {'slot': _getSlotKey(slot)});
        context.read<AssignmentBloc>().add(StageSlotDeletion(slot));
        return false;
      },
      child: Container(
        decoration: BoxDecoration(
          color: Colors.amber.shade50,
          border: isDirty
              ? Border.all(color: Colors.amber, width: 3)
              : Border(
                  bottom:
                      BorderSide(color: Colors.grey.shade400, width: 1.5)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(slot.event.name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 13)),
                      Text(_formatEventDatesHebrew(slot.event),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade600)),
                    ],
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(slot.role.hebrewName,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.bold)),
                ),
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Mark first, so in RTL it sits to the RIGHT of the
                          // name — matching the quota row's placement.
                          if (slot.sameDayOtherEvents.isNotEmpty) ...[
                            SameDayAssignmentMark(
                              otherEvents: slot.sameDayOtherEvents,
                              memberName: memberName,
                              size: 18,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Flexible(
                            child: Text(memberName,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 13)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade200,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Text('מחוץ למכסה',
                            style: TextStyle(
                                fontSize: 10, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (extraInfo != null) extraInfo,
          ],
        ),
      ),
    );
  }

  /// Task 7 (SG7): a note-only row for a gap note that fell out of quota (see
  /// `AssignmentBloc._buildOrphanedAnnotationSlots`) — there is no assignment
  /// (`slot.currentAssignment == null`), only the note itself, carried in
  /// `slot.gapAnnotation`. Display + swipe only, like `_buildOffQuotaRow`: no
  /// dropdown, no notes-edit dialog.
  ///
  /// The row is built from the DB, so it exists whether or not a removal is
  /// staged, and [isPendingRemoval] decides which of the two states it is in:
  /// - staged   → red "יימחק בשמירה" stripe; swipe = ↩ keep it (discard).
  /// - unstaged → a plain out-of-quota note row; swipe = stage its removal.
  ///
  /// The stripe is applied HERE rather than via the generic
  /// `stagedDeletionSlotKeys` check in the `ListView.builder` above: that set
  /// is a pure function of `_stagedChanges` (see
  /// `AssignmentBloc._computeStagedDeletionKeys`), unrelated to
  /// `_stagedSlotAnnotations`, so a staged annotation delete never appears in
  /// it and the generic wrap would never fire for this row.
  Widget _buildOrphanedAnnotationRemovalRow(AssignmentSlot slot,
      List<AssignmentLabel> liveLabels, bool isPendingRemoval) {
    final noteInfo = _buildGapAnnotationInfo(slot, liveLabels);

    final row = Dismissible(
      key: Key('orphanNote_${_getSlotKey(slot)}'),
      direction: DismissDirection.endToStart,
      secondaryBackground: Container(
        alignment: Alignment.centerLeft, // RTL: left side is the visible side
        padding: const EdgeInsets.only(left: 20),
        color: isPendingRemoval ? Colors.blue : Colors.red,
        child: Icon(isPendingRemoval ? Icons.undo : Icons.delete,
            color: Colors.white, size: 32),
      ),
      background: const SizedBox.shrink(),
      dismissThresholds: const {DismissDirection.endToStart: 0.5},
      confirmDismiss: (direction) async {
        if (isPendingRemoval) {
          // This row IS the pending removal already — swiping it KEEPS the
          // note (discards the staged delete) rather than deleting anything
          // further. The row does NOT disappear: it is built from the DB note,
          // which is still there, so it stays as a plain out-of-quota row.
          Logger.action(
              'swipe:discardOrphanedAnnotation', {'slot': _getSlotKey(slot)});
          context
              .read<AssignmentBloc>()
              .add(DiscardStagedSlot(_getSlotKey(slot)));
        } else {
          // A leftover note nobody has proposed removing (an earlier session's
          // orphan, or one whose removal was discarded). Swiping stages the
          // removal — the only way to get rid of it now that a quota reduction
          // no longer deletes notes behind the admin's back. Staged as an
          // empty note, i.e. a user-owned delete (see _onStageSlotAnnotation),
          // so the quota auto-cleanup never retracts it.
          Logger.action(
              'swipe:stageOrphanedAnnotationRemoval', {'slot': _getSlotKey(slot)});
          context.read<AssignmentBloc>().add(
              StageSlotAnnotation(slot: slot, note: '', labelId: null));
        }
        // Always false so the Dismissible snaps back instead of actually
        // dismissing: the row stays in the tree and simply re-renders in its
        // other state — see the identical reasoning on every other staged-row
        // swipe in this file (e.g. _buildOffQuotaRow's confirmDismiss) for why
        // returning true / letting the dismissal proceed would throw Flutter's
        // "A dismissed Dismissible widget is still part of the tree" on the
        // next rebuild.
        return false;
      },
      child: Container(
        decoration: BoxDecoration(
          color: Colors.amber.shade50,
          border: Border(
              bottom: BorderSide(color: Colors.grey.shade400, width: 1.5)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(slot.event.name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 13)),
                      Text(_formatEventDatesHebrew(slot.event),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade600)),
                    ],
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(slot.role.hebrewName,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.bold)),
                ),
                Expanded(
                  flex: 3,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade200,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text('מחוץ למכסה',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 10, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
            if (noteInfo != null) noteInfo,
          ],
        ),
      ),
    );

    return isPendingRemoval
        ? _withStripeOverlay(row, badgeText: 'יימחק בשמירה')
        : row;
  }

  /// Handle dismissing a slot: stage it for deletion (swipe-to-delete on an
  /// in-quota row, filled or empty).
  Future<void> _handleSlotDismiss(AssignmentSlot slot) async {
    // Staged: mark the row for deletion (keeps it visible, struck through);
    // the assignment delete + quota lower + reindex happen atomically on Save.
    context.read<AssignmentBloc>().add(StageSlotDeletion(slot));
  }

  /// Show notes dialog for editing assignment notes
  Future<void> _showNotesDialog(AssignmentSlot slot) async {
    final assignment = slot.currentAssignment;
    if (assignment == null) return;

    final notesController = TextEditingController(text: assignment.notes);
    final notesFocusNode = createRtlCursorFixedFocusNode(notesController);
    final phoneController =
        TextEditingController(text: assignment.alternativePhoneNumber ?? '');
    final altNameController =
        TextEditingController(text: assignment.alternativeContactName ?? '');
    final labelRepository = context.read<AssignmentLabelRepository>();
    final formKey = GlobalKey<FormState>();
    String? selectedSemanticLabelId = assignment.semanticLabelId;
    final inlineCreatedLabels = <AssignmentLabel>[];

    // The member's own hours. The slot's assignment is the effective one (a
    // staged edit is already laid over the stored row), so the switch starts
    // on when it has usable hours; unreadable stored hours count as none.
    // [hoursSeed] is what the fields open with: the hours it has, else the
    // event's whole stretch, then the last valid edit if the switch is turned
    // off and on again.
    final assignedMember = assignment.teamMember;
    final firstName = memberFirstName(assignedMember?.name ?? '');
    final memberLabel = firstName.isEmpty ? unnamedMemberName : firstName;
    final sharesHoursAcrossRoles = context
        .read<AssignmentBloc>()
        .otherSlotsOfSameMember(slot)
        .isNotEmpty;
    // The hours the dialog opened with (null: none). The conflict question is
    // about NEW hours, so it is only asked when what is saved differs.
    final initialHours = assignment.customWindow;
    var customHoursOn = initialHours != null;
    var hoursSeed = initialHours ?? eventStretch(slot.event);
    WallInterval? hoursValue = hoursSeed;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final screenWidth = MediaQuery.of(dialogContext).size.width;
        final isWide = screenWidth > 600;
        final dialogWidth = isWide ? screenWidth * 0.45 : screenWidth * 0.9;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: AlertDialog(
                actionsAlignment: MainAxisAlignment.center,
                title: Row(
                  children: [
                    const Icon(Icons.edit_note, color: Colors.blue),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'הערות לשיבוץ',
                        style: const TextStyle(fontSize: 18),
                      ),
                    ),
                  ],
                ),
                content: SizedBox(
                  width: dialogWidth,
                  child: SingleChildScrollView(
                    child: Form(
                      key: formKey,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${slot.currentAssignment?.teamMember?.name ?? ""} - ${slot.role.hebrewName}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          Text(
                            slot.event.name,
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          const SizedBox(height: 16),
                          StreamBuilder<List<AssignmentLabel>>(
                            stream: labelRepository.watchAssignmentLabels(),
                            builder: (context, snapshot) {
                              final allLabels =
                                  snapshot.data ?? const <AssignmentLabel>[];
                              final availableLabels =
                                  _buildNotesDialogAvailableLabels(
                                allLabels,
                                inlineCreatedLabels,
                                selectedLabelId: selectedSemanticLabelId,
                              );
                              final selectedLabel =
                                  availableLabels.firstWhereOrNull(
                                (label) => label.id == selectedSemanticLabelId,
                              );

                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  InkWell(
                                    onTap: () async {
                                      Logger.action(
                                          'open:assignmentLabelPicker', {
                                        'assignmentId': assignment.id,
                                      });
                                      await _settleDialogFocus(
                                        dialogContext,
                                      );
                                      if (!dialogContext.mounted) {
                                        return;
                                      }

                                      final result =
                                          await _showAssignmentLabelPickerDialog(
                                        dialogContext,
                                        allLabels: allLabels,
                                        availableLabels: availableLabels,
                                        selectedLabelId:
                                            selectedSemanticLabelId,
                                      );
                                      if (result == null ||
                                          !dialogContext.mounted) {
                                        return;
                                      }

                                      setDialogState(() {
                                        if (result.createdLabel != null) {
                                          inlineCreatedLabels.removeWhere(
                                            (label) =>
                                                label.id ==
                                                result.createdLabel!.id,
                                          );
                                          inlineCreatedLabels.add(
                                            result.createdLabel!,
                                          );
                                        }
                                        selectedSemanticLabelId =
                                            result.selectedLabelId;
                                      });
                                    },
                                    borderRadius: BorderRadius.circular(8),
                                    child: InputDecorator(
                                      decoration: InputDecoration(
                                        labelText: 'לייבל',
                                        border: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        filled: true,
                                        fillColor: Colors.grey.shade50,
                                        prefixIcon: const Icon(
                                          Icons.label_outline,
                                        ),
                                        suffixIcon: const Icon(
                                          Icons.arrow_drop_down,
                                        ),
                                      ),
                                      child: selectedLabel == null
                                          ? Text(
                                              'ללא לייבל',
                                              style: TextStyle(
                                                color: Colors.grey.shade700,
                                              ),
                                            )
                                          : Align(
                                              alignment: Alignment.centerRight,
                                              child: AssignmentLabelChip(
                                                label: selectedLabel,
                                                fontSize: 10,
                                                maxLines: 2,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 4,
                                                ),
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 8),
                          AppTextField(
                            controller: notesController,
                            focusNode: notesFocusNode,
                            minLines: 4,
                            maxLines: 10,
                            decoration: InputDecoration(
                              hintText: 'הכנס הערות...',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              filled: true,
                              fillColor: Colors.grey.shade50,
                            ),
                            autofocus: false,
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'פרטי איש קשר חד-פעמי לשיבוץ',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          AppTextField(
                            key: const ValueKey('altContactNameField'),
                            controller: altNameController,
                            maxLines: 1,
                            decoration: InputDecoration(
                              labelText: 'שם',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              filled: true,
                              fillColor: Colors.grey.shade50,
                              prefixIcon: const Icon(Icons.person_outline),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextFormField(
                            controller: phoneController,
                            keyboardType: TextInputType.phone,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.center,
                            inputFormatters: [PhoneNumberTextInputFormatter()],
                            validator: Validators.validatePhoneNumber,
                            decoration: InputDecoration(
                              labelText: 'טלפון',
                              hintText: '05X-XXXXXXX',
                              hintTextDirection: TextDirection.ltr,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              filled: true,
                              fillColor: Colors.grey.shade50,
                              prefixIcon: const Icon(Icons.phone),
                            ),
                          ),
                          const SizedBox(height: 16),
                          SwitchListTile(
                            dense: true,
                            // tileColor and shape, not a coloured Container
                            // around the tile: ListTile paints its background
                            // on the nearest Material and asserts otherwise.
                            tileColor: Colors.blue.shade50,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                              side: BorderSide(color: Colors.blue.shade100),
                            ),
                            title: Text(
                              'שעות מותאמות ל$memberLabel',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            value: customHoursOn,
                            onChanged: (value) {
                              Logger.action('toggle:customHours', {
                                'assignmentId': assignment.id,
                                'on': value,
                              });
                              setDialogState(() {
                                customHoursOn = value;
                                if (value) hoursValue = hoursSeed;
                              });
                            },
                          ),
                          if (sharesHoursAcrossRoles)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                'השעות יחולו על כל התפקידים של $memberLabel '
                                'באירוע',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                            ),
                          if (customHoursOn) ...[
                            const SizedBox(height: 12),
                            CustomHoursFields(
                              key: const ValueKey('customHoursFields'),
                              event: slot.event,
                              initial: hoursSeed,
                              onChanged: (window) {
                                hoursValue = window;
                                if (window != null) hoursSeed = window;
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () async {
                      Logger.action('tap:cancel:notesDialog');
                      await _settleDialogFocus(dialogContext);
                      if (!dialogContext.mounted) {
                        return;
                      }
                      Navigator.of(dialogContext).pop();
                    },
                    child: const Text('ביטול'),
                  ),
                  ElevatedButton(
                    onPressed: () async {
                      Logger.action('tap:saveNotes', {
                        'assignmentId': assignment.id,
                        'customHours': customHoursOn,
                      });
                      final assignmentBloc = context.read<AssignmentBloc>();
                      if (!formKey.currentState!.validate()) {
                        return;
                      }

                      // Hours switched on but not a usable interval: stay open,
                      // the fields already say what is wrong.
                      final window = customHoursOn ? hoursValue : null;
                      if (customHoursOn && window == null) {
                        return;
                      }
                      // Ask only about hours that are new or changed: a notes,
                      // label or phone edit on hours the admin already
                      // accepted saves without a prompt.
                      if (window != null &&
                          window != initialHours &&
                          assignedMember != null) {
                        final warnings =
                            customHoursWarningLines(assignedMember, window);
                        if (warnings.isNotEmpty) {
                          final saveAnyway =
                              await CustomHoursConflictDialog.show(
                            dialogContext,
                            lines: warnings,
                          );
                          if (!saveAnyway || !dialogContext.mounted) {
                            return;
                          }
                        }
                      }

                      final phone = phoneController.text.trim();
                      final altName = altNameController.text.trim();
                      assignmentBloc.add(
                        StageNotesChange(
                          slot: slot,
                          notes: notesController.text.trim(),
                          semanticLabelId: selectedSemanticLabelId,
                          alternativePhoneNumber:
                              phone.isEmpty ? null : phone,
                          alternativeContactName:
                              altName.isEmpty ? null : altName,
                          customStartAt: window == null
                              ? null
                              : formatWallMoment(window.start),
                          customEndAt: window == null
                              ? null
                              : formatWallMoment(window.end),
                          setsCustomHours: true,
                        ),
                      );

                      await _settleDialogFocus(dialogContext);
                      if (!dialogContext.mounted) {
                        return;
                      }
                      Navigator.of(dialogContext).pop();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('שמור'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    // Intentionally do not dispose these immediately after showDialog returns.
    // On Flutter Web, the editable subtree can still be unwinding for a frame
    // after pop, and eager disposal here causes use-after-dispose assertions.
  }

  /// Simplified note+label editor for an EMPTY slot (no phone — that is
  /// member-level). Stages the edit via AssignmentBloc.StageSlotAnnotation;
  /// written to Event.slotAnnotations on Save (the bloc handler computes the
  /// self-heal staleKey from slot.gapAnnotation).
  Future<void> _showGapAnnotationDialog(AssignmentSlot slot) async {
    final ann = slot.gapAnnotation?.annotation;
    final noteController = TextEditingController(text: ann?.note ?? '');
    String? selectedLabelId = ann?.labelId;

    final labels = await context
        .read<AssignmentLabelRepository>()
        .watchAssignmentLabels()
        .first;
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (context, setStateDialog) => AlertDialog(
            title: Text('הערת שיבוץ — ${slot.role.hebrewName}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppTextField(
                  controller: noteController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'הערה',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  // `value`, NOT `initialValue`: the rename only exists from
                  // Flutter 3.33 and CI builds the web release on the pinned
                  // 3.27.1 (see .github/workflows/web.yml), where it is a hard
                  // compile error. Deprecated on newer local SDKs — an info,
                  // and the form the rest of this repo uses.
                  value: selectedLabelId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'לייבל',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                        value: null, child: Text('ללא לייבל')),
                    ...labels.map((l) => DropdownMenuItem<String?>(
                        value: l.id, child: Text(l.hebrewName))),
                  ],
                  onChanged: (v) => setStateDialog(() => selectedLabelId = v),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('ביטול'),
              ),
              TextButton(
                onPressed: () {
                  context.read<AssignmentBloc>().add(StageSlotAnnotation(
                        slot: slot,
                        note: noteController.text.trim(),
                        labelId: selectedLabelId,
                      ));
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('שמירה'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<_AssignmentLabelSelectionResult?> _showAssignmentLabelPickerDialog(
    BuildContext context, {
    required List<AssignmentLabel> allLabels,
    required List<AssignmentLabel> availableLabels,
    required String? selectedLabelId,
  }) async {
    final searchController = TextEditingController();
    final pickerInlineCreatedLabels = <AssignmentLabel>[];
    String searchQuery = '';

    final result = await showDialog<_AssignmentLabelSelectionResult>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final mergedLabels = _mergeAssignmentLabels(
              availableLabels,
              pickerInlineCreatedLabels,
            );
            final allKnownLabels = _mergeAssignmentLabels(
              allLabels,
              pickerInlineCreatedLabels,
            );
            final normalizedQuery = normalizeForSearch(searchQuery);
            final filteredLabels = normalizedQuery.isEmpty
                ? mergedLabels
                : mergedLabels.where((label) {
                    return normalizeForSearch(label.hebrewName)
                        .contains(normalizedQuery);
                  }).toList();
            final isCreateFromSearchContext =
                filteredLabels.isEmpty && normalizedQuery.isNotEmpty;
            const compactTileDensity = VisualDensity(vertical: -3);

            return Directionality(
              textDirection: TextDirection.rtl,
              child: AlertDialog(
                title: const Text('בחירת לייבל'),
                content: SizedBox(
                  width: 420,
                  height: 360,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppTextField(
                        controller: searchController,
                        autofocus: false,
                        decoration: InputDecoration(
                          hintText: 'חיפוש לייבל...',
                          prefixIcon: const Icon(Icons.search),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          filled: true,
                          fillColor: Colors.grey.shade50,
                        ),
                        onChanged: (value) {
                          setDialogState(() {
                            searchQuery = value;
                          });
                        },
                      ),
                      const SizedBox(height: 12),
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                visualDensity: compactTileDensity,
                                leading: const Icon(
                                  Icons.add_circle_outline,
                                  color: Colors.blue,
                                ),
                                title: const Text('צור לייבל חדש'),
                                subtitle: isCreateFromSearchContext
                                    ? Text(searchQuery.trim())
                                    : null,
                                onTap: () async {
                                  Logger.action(
                                      'open:createAssignmentLabelDialog');
                                  await _settleDialogFocus(dialogContext);
                                  if (!dialogContext.mounted) {
                                    return;
                                  }

                                  final creationResult =
                                      await _showCreateAssignmentLabelDialog(
                                    dialogContext,
                                    existingLabels: allKnownLabels,
                                    initialName: searchQuery.trim(),
                                  );
                                  if (creationResult == null ||
                                      !dialogContext.mounted) {
                                    return;
                                  }

                                  final createdLabel =
                                      creationResult.createdLabel;

                                  if (isCreateFromSearchContext ||
                                      creationResult.shouldSelectLabel) {
                                    Navigator.of(dialogContext).pop(
                                      _AssignmentLabelSelectionResult(
                                        selectedLabelId: createdLabel.id,
                                        createdLabel: createdLabel,
                                      ),
                                    );
                                    return;
                                  }

                                  setDialogState(() {
                                    pickerInlineCreatedLabels.removeWhere(
                                      (label) => label.id == createdLabel.id,
                                    );
                                    pickerInlineCreatedLabels.add(createdLabel);
                                  });
                                },
                              ),
                              if (normalizedQuery.isEmpty)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  dense: true,
                                  visualDensity: compactTileDensity,
                                  leading: const Icon(Icons.clear),
                                  title: const Text('ללא לייבל'),
                                  selected: selectedLabelId == null,
                                  onTap: () {
                                    Logger.action('select:label', {
                                      'labelId': null,
                                    });
                                    Navigator.of(dialogContext).pop(
                                      const _AssignmentLabelSelectionResult(
                                        selectedLabelId: null,
                                      ),
                                    );
                                  },
                                ),
                              if (filteredLabels.isNotEmpty)
                                ...filteredLabels.map((label) {
                                  return ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    dense: true,
                                    visualDensity: compactTileDensity,
                                    leading: Icon(
                                      Icons.label,
                                      color: _colorFromHex(label.color),
                                    ),
                                    title: Text(
                                      _labelDisplayName(label),
                                    ),
                                    selected: selectedLabelId == label.id,
                                    onTap: () {
                                      Logger.action('select:label', {
                                        'labelId': label.id,
                                      });
                                      Navigator.of(dialogContext).pop(
                                        _AssignmentLabelSelectionResult(
                                          selectedLabelId: label.id,
                                        ),
                                      );
                                    },
                                  );
                                }),
                              if (filteredLabels.isEmpty &&
                                  normalizedQuery.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 16,
                                  ),
                                  child: Center(
                                    child: Text(
                                      'הקלד כדי לחפש לייבל או ליצור חדש',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: Colors.grey.shade600,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () async {
                      Logger.action('tap:cancel:assignmentLabelPicker');
                      await _settleDialogFocus(dialogContext);
                      if (!dialogContext.mounted) {
                        return;
                      }
                      Navigator.of(dialogContext).pop();
                    },
                    child: const Text('ביטול'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    return result;
  }

  Future<_AssignmentLabelCreationResult?> _showCreateAssignmentLabelDialog(
    BuildContext context, {
    required List<AssignmentLabel> existingLabels,
    String initialName = '',
  }) async {
    final nameController = TextEditingController(text: initialName);
    String selectedColor = AssignmentLabelPalette.defaultColor;
    bool isSaving = false;
    String? errorText;

    final result = await showDialog<_AssignmentLabelCreationResult>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final trimmedName = nameController.text.trim();
            final duplicateNameError = _duplicateLabelError(
              trimmedName,
              existingLabels,
            );

            Future<void> saveLabel({
              required bool shouldSelectLabel,
            }) async {
              final assignmentLabelRepository =
                  context.read<AssignmentLabelRepository>();
              if (trimmedName.isEmpty) {
                setDialogState(() {
                  errorText = 'יש להזין שם ללייבל';
                });
                return;
              }
              if (duplicateNameError != null) {
                setDialogState(() {
                  errorText = null;
                });
                return;
              }

              setDialogState(() {
                isSaving = true;
                errorText = null;
              });

              await _settleDialogFocus(dialogContext);
              try {
                final createdLabel =
                    await assignmentLabelRepository.createAssignmentLabel(
                  hebrewName: trimmedName,
                  color: selectedColor,
                );

                if (!dialogContext.mounted) {
                  return;
                }

                await _settleDialogFocus(dialogContext);
                if (!dialogContext.mounted) {
                  return;
                }
                Navigator.of(dialogContext).pop(
                  _AssignmentLabelCreationResult(
                    createdLabel: createdLabel,
                    shouldSelectLabel: shouldSelectLabel,
                  ),
                );
              } catch (e) {
                if (!dialogContext.mounted) {
                  return;
                }

                setDialogState(() {
                  isSaving = false;
                  errorText = _extractErrorMessage(e);
                });
              }
            }

            return Directionality(
              textDirection: TextDirection.rtl,
              child: AlertDialog(
                actionsAlignment: MainAxisAlignment.center,
                actionsOverflowAlignment: OverflowBarAlignment.center,
                actionsOverflowButtonSpacing: 12,
                title: const Text('יצירת לייבל חדש'),
                content: SizedBox(
                  width: 420,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppTextField(
                          controller: nameController,
                          enabled: !isSaving,
                          autofocus: false,
                          onChanged: (_) {
                            setDialogState(() {
                              errorText = null;
                            });
                          },
                          decoration: InputDecoration(
                            labelText: 'שם לייבל',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            errorText: duplicateNameError ?? errorText,
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'צבע',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children:
                              AssignmentLabelPalette.colors.map((colorHex) {
                            final isSelected = colorHex == selectedColor;
                            return InkWell(
                              onTap: isSaving
                                  ? null
                                  : () {
                                      Logger.action('select:labelColor', {
                                        'color': colorHex,
                                      });
                                      setDialogState(() {
                                        selectedColor = colorHex;
                                      });
                                    },
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: _colorFromHex(colorHex),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: isSelected
                                        ? Colors.black87
                                        : Colors.transparent,
                                    width: 3,
                                  ),
                                ),
                                child: isSelected
                                    ? const Icon(
                                        Icons.check,
                                        color: Colors.white,
                                        size: 18,
                                      )
                                    : null,
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: isSaving
                        ? null
                        : () async {
                            Logger.action('tap:cancel:createLabelDialog');
                            await _settleDialogFocus(dialogContext);
                            if (!dialogContext.mounted) {
                              return;
                            }
                            Navigator.of(dialogContext).pop();
                          },
                    child: const Text('ביטול'),
                  ),
                  ElevatedButton(
                    onPressed: isSaving
                        ? null
                        : () {
                            Logger.action('tap:createLabel', {
                              'shouldSelectLabel': false,
                            });
                            saveLabel(shouldSelectLabel: false);
                          },
                    child: isSaving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('יצירה'),
                  ),
                  ElevatedButton(
                    onPressed: isSaving
                        ? null
                        : () {
                            Logger.action('tap:createLabel', {
                              'shouldSelectLabel': true,
                            });
                            saveLabel(shouldSelectLabel: true);
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('יצירה ובחירת לייבל'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    // Intentionally do not dispose immediately after showDialog returns for the
    // same Flutter Web teardown reason as the notes dialog above.
    return result;
  }

  List<AssignmentLabel> _mergeAssignmentLabels(
    List<AssignmentLabel> streamLabels,
    List<AssignmentLabel> inlineCreatedLabels,
  ) {
    final labelsById = <String, AssignmentLabel>{
      for (final label in streamLabels) label.id: label,
      for (final label in inlineCreatedLabels) label.id: label,
    };

    final labels = labelsById.values.toList()
      ..sort((a, b) {
        final bySortOrder = a.sortOrder.compareTo(b.sortOrder);
        if (bySortOrder != 0) {
          return bySortOrder;
        }
        return a.hebrewName.compareTo(b.hebrewName);
      });
    return labels;
  }

  List<AssignmentLabel> _buildNotesDialogAvailableLabels(
    List<AssignmentLabel> allLabels,
    List<AssignmentLabel> inlineCreatedLabels, {
    required String? selectedLabelId,
  }) {
    final visibleLabels = allLabels.where((label) {
      return label.isActive || label.id == selectedLabelId;
    }).toList();

    return _mergeAssignmentLabels(visibleLabels, inlineCreatedLabels);
  }

  String? _duplicateLabelError(
    String trimmedName,
    List<AssignmentLabel> existingLabels, {
    String? excludeId,
  }) {
    if (trimmedName.isEmpty) {
      return null;
    }

    final duplicateLabel = existingLabels.firstWhereOrNull(
      (label) =>
          label.id != excludeId &&
          label.hebrewName.trim().toLowerCase() == trimmedName.toLowerCase(),
    );

    if (duplicateLabel == null) {
      return null;
    }

    return duplicateLabel.isActive
        ? 'כבר קיים לייבל בשם הזה'
        : 'כבר קיים לייבל בשם הזה (בארכיון)';
  }

  String _labelDisplayName(AssignmentLabel label) {
    return label.isActive ? label.hebrewName : '${label.hebrewName} (בארכיון)';
  }

  String _extractErrorMessage(Object error) {
    final message = error.toString();
    const exceptionPrefix = 'Exception: ';
    if (message.startsWith(exceptionPrefix)) {
      return message.substring(exceptionPrefix.length);
    }
    return message;
  }

  Color _colorFromHex(String hex) {
    final normalized = hex.replaceAll('#', '').trim();
    final buffer = StringBuffer();
    if (normalized.length == 6) {
      buffer.write('FF');
    }
    buffer.write(normalized);
    return Color(int.parse(buffer.toString(), radix: 16));
  }

  /// The member assigned to [slot]:
  /// - first from the assignment object itself (handles deactivated members);
  /// - then from the available/alreadyAssigned lists (handles active members).
  TeamMember? _currentMemberOf(AssignmentSlot slot) =>
      slot.currentAssignment?.teamMember ??
      slot.availableMembers.firstWhereOrNull(
        (m) => m.id == slot.currentAssignment?.teamMemberId,
      ) ??
      slot.alreadyAssignedMembers.firstWhereOrNull(
        (m) => m.id == slot.currentAssignment?.teamMemberId,
      );

  Widget _buildAssignmentCell(AssignmentSlot slot, {required bool isDirty}) {
    final currentMember = _currentMemberOf(slot);

    // Pickable members. A current member taken from the already-assigned
    // list goes on top, so the menu can still show them as selected.
    final members = [
      if (currentMember != null &&
          !slot.availableMembers.any((m) => m.id == currentMember.id))
        currentMember,
      ...slot.availableMembers,
    ];

    // Members offered although a pending constraint blocks the event.
    final pendingNotes = <String, String>{
      for (final member in members)
        if (member.onlyPendingBlockersOf(slot.event) case final blockers
            when blockers.isNotEmpty)
          member.id: blockers.map(constraintStatusLabel).join('\n'),
    };

    // Whether anyone can be picked straight from the list. This only colours
    // the field (grey = no one available); it must NOT disable it. The menu's
    // two fixed actions, "שובצו כבר" and "בעלי מגבלות / לא זמינים", are always
    // valid and are the way to assign a blocked member anyway ("שבץ בכל זאת")
    // — exactly when every capable member is blocked. Their dialogs say so
    // when there is nobody to list.
    final bool hasOptions = slot.availableMembers.isNotEmpty ||
        currentMember != null ||
        slot.alreadyAssignedMembers.isNotEmpty;

    final showSameDayMark = slot.isFilled && slot.sameDayOtherEvents.isNotEmpty;
    final showClear = slot.isFilled && currentMember != null;

    Widget picker({required bool dense}) => MemberPickerField(
          key: ValueKey(
              '${_getSlotKey(slot)}_${_dropdownResetCounters[_getSlotKey(slot)] ?? 0}'),
          selected: currentMember,
          members: members,
          pendingNotes: pendingNotes,
          dense: dense,
          enabled: true,
          backgroundColor: hasOptions
              ? (slot.isFilled ? Colors.green.shade50 : Colors.white)
              : Colors.grey.shade200,
          actions: [
            MemberPickerAction(
              value: '__show_already_assigned__',
              label: 'שובצו כבר',
              icon: Icons.people,
              color: Colors.orange.shade700,
            ),
            MemberPickerAction(
              value: '__show_constrained__',
              label: 'בעלי מגבלות / לא זמינים',
              icon: Icons.block,
              color: Colors.red.shade700,
            ),
          ],
          loadSearchGroups: () => _pickerSearchGroups(slot),
          onSelected: (selectedValue) {
            Logger.action('select:assignmentMember', {
              'eventId': slot.event.id,
              'role': slot.role.key,
              'value': selectedValue,
            });
            // A member found by the search outside the pickable list: their
            // group's own window, for that member alone, is the confirm.
            final searchPick = parseSearchGroupValue(
                selectedValue, const [_searchAlreadyAssigned, _searchConstrained]);
            if (searchPick != null) {
              if (searchPick.group == _searchAlreadyAssigned) {
                _showAlreadyAssignedDialog(slot,
                    onlyMemberId: searchPick.memberId);
              } else {
                _showConstrainedMembersDialog(slot,
                    onlyMemberId: searchPick.memberId);
              }
              return;
            }
            if (selectedValue == '__show_already_assigned__') {
              // Show dialog for already-assigned members
              _showAlreadyAssignedDialog(slot);
            } else if (selectedValue == '__show_constrained__') {
              // Show dialog for constrained/unavailable members
              _showConstrainedMembersDialog(slot);
            } else {
              // Find the selected member by ID
              final member = slot.availableMembers.firstWhereOrNull(
                    (m) => m.id == selectedValue,
                  ) ??
                  slot.alreadyAssignedMembers.firstWhereOrNull(
                    (m) => m.id == selectedValue,
                  );

              if (member != null) {
                _handlePickedMember(slot, member);
              }
            }
          },
        );

    // Same-day double-booking mark. First, so in RTL it renders to the RIGHT
    // of the picker — the same side as the role column's ⚠ double-role mark,
    // so the two read as a pair instead of bracketing the picker.
    final leadingMarks = <Widget>[
      if (showSameDayMark)
        SameDayAssignmentMark(
          otherEvents: slot.sameDayOtherEvents,
          memberName: currentMember?.name ??
              slot.currentAssignment?.teamMemberName ??
              '',
        ),
    ];

    final trailingButtons = <Widget>[
      // "ניקוי" button - only show if slot is filled AND currentMember is valid
      if (showClear)
        IconButton(
          onPressed: () {
            Logger.action('tap:clearAssignment', {
              'assignmentId': slot.currentAssignment?.id,
            });
            _handleClearAssignment(slot);
          },
          icon: const Icon(Icons.clear, size: 20),
          color: Colors.red,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          tooltip: 'ניקוי',
          splashRadius: 16,
        ),

      // Inline "↩" undo for a staged (unsaved) change on this slot —
      // reverts just this slot to its DB baseline. Same operation as the
      // per-row "קח מה-DB" resolution at Save. See "Discard" (per-slot) in
      // docs/superpowers/specs/2026-07-15-assignments-staged-save-design.md.
      if (isDirty)
        IconButton(
          onPressed: () {
            final slotKey = _getSlotKey(slot);
            Logger.action('tap:discardStagedSlot', {
              'eventId': slot.event.id,
              'role': slot.role.key,
              'slotIndex': slot.slotIndex,
            });
            context.read<AssignmentBloc>().add(DiscardStagedSlot(slotKey));
          },
          icon: const Icon(Icons.undo, size: 20),
          color: Colors.amber.shade800,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          tooltip: 'בטל שינוי',
          splashRadius: 16,
        ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        // Each mark/button is 32 px or less, plus a 4 px gap.
        final iconsWidth =
            (leadingMarks.length + trailingButtons.length) * 36.0;
        // Below this the picker would squeeze the member's name out of
        // sight, so the marks and buttons move to a line of their own.
        const minPickerWidth = 90.0;
        final pickerWidth = constraints.maxWidth - iconsWidth;
        if (pickerWidth >= minPickerWidth) {
          return Row(
            children: [
              for (final mark in leadingMarks) ...[
                mark,
                const SizedBox(width: 4),
              ],
              Expanded(child: picker(dense: pickerWidth < 130)),
              if (trailingButtons.isNotEmpty) const SizedBox(width: 4),
              ...trailingButtons,
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            picker(dense: true),
            if (leadingMarks.isNotEmpty || trailingButtons.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final mark in leadingMarks) ...[
                      mark,
                      const SizedBox(width: 4),
                    ],
                    ...trailingButtons,
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _handleClearAssignment(AssignmentSlot slot) async {
    if (slot.currentAssignment != null) {
      context.read<AssignmentBloc>().add(
            StageMemberChange(slot: slot, member: null),
          );
    }
  }

  /// The "שובצו כבר" members of [slot]: assigned to its event, minus those
  /// already holding this exact role there.
  List<TeamMember> _alreadyAssignedCandidates(AssignmentSlot slot) =>
      slot.alreadyAssignedMembers.where((member) {
        final hasThisRole = _allSlots.any((s) =>
            s.event.id == slot.event.id &&
            s.role.key == slot.role.key && // Same role type
            s.isFilled &&
            s.currentAssignment!.teamMemberId == member.id);
        return !hasThisRole;
      }).toList();

  /// "תפקידים: ..." — [member]'s OTHER roles in [slot]'s event.
  String _otherRolesLine(AssignmentSlot slot, TeamMember member) {
    final memberRoles = _allSlots
        .where((s) =>
            s.event.id == slot.event.id &&
            s.isFilled &&
            s.currentAssignment!.teamMemberId == member.id &&
            s.role.key != slot.role.key) // Exclude current role
        .map((s) => s.role.hebrewName)
        .toList();
    return 'תפקידים: ${memberRoles.join(", ")}';
  }

  /// The two groups the cell's picker adds while a name is searched (Yuval
  /// via Omer, msg 8259): "שובצו כבר" and "בעלי מגבלות / לא זמינים", each
  /// row with the line its own window shows under the name.
  Future<List<MemberPickerSearchGroup>> _pickerSearchGroups(
      AssignmentSlot slot) async {
    final assigned = _alreadyAssignedCandidates(slot);
    final constrained = await _constrainedCandidates(slot);
    return [
      MemberPickerSearchGroup(
        value: _searchAlreadyAssigned,
        label: 'שובצו כבר',
        icon: Icons.people,
        color: Colors.orange.shade700,
        entries: [
          for (final member in assigned)
            MemberPickerSearchEntry(
              member: member,
              subtitle: Text(
                _otherRolesLine(slot, member),
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            ),
        ],
      ),
      MemberPickerSearchGroup(
        value: _searchConstrained,
        label: 'בעלי מגבלות / לא זמינים',
        icon: Icons.block,
        color: Colors.red.shade700,
        entries: [
          for (final member in constrained)
            MemberPickerSearchEntry(
              member: member,
              subtitle: ConstrainedMemberReasons(
                member: member,
                event: slot.event,
                sameDayEvents: slot.sameDayEventInfo[member.id] ?? const [],
              ),
            ),
        ],
      ),
    ];
  }

  static const _searchAlreadyAssigned = '__search_already_assigned__';
  static const _searchConstrained = '__search_constrained__';

  /// [onlyMemberId]: the window as the confirm for one member picked from
  /// the picker's search — that member alone, no search field.
  Future<void> _showAlreadyAssignedDialog(AssignmentSlot slot,
      {String? onlyMemberId}) async {
    // FILTER: Exclude members who already have this exact role
    final filteredSameEventMembers = _alreadyAssignedCandidates(slot)
        .where((m) => onlyMemberId == null || m.id == onlyMemberId)
        .toList();

    var searchQuery = '';

    final selectedMember = await showDialog<TeamMember>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(builder: (context, setDialogState) {
          final shownMembers = filteredSameEventMembers
              .where((m) => nameMatchesSearch(m.name, searchQuery))
              .toList();
          return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.warning, color: Colors.orange),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'אנשים שכבר שובצו לאירוע "${slot.event.name}"',
                  maxLines: 3,
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (filteredSameEventMembers.isEmpty)
                  // Show message when no members are available
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      children: [
                        Icon(Icons.info_outline,
                            size: 48, color: Colors.grey.shade600),
                        const SizedBox(height: 16),
                        Text(
                          slot.alreadyAssignedMembers.isEmpty
                              ? 'אין אנשים שכבר שובצו לאירוע זה'
                              : 'כל חברי הצוות שיכולים להשתבץ לתפקיד ${slot.role.hebrewName}, ומשובצים לאירוע זה, כבר משובצים בתפקיד זה...',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  )
                else ...[
                  // Show list of members
                  Text(
                    'האנשים הבאים כבר משובצים לאירוע זה:',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  if (onlyMemberId == null) ...[
                    NameSearchField(
                      onChanged: (value) =>
                          setDialogState(() => searchQuery = value),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (shownMembers.isEmpty)
                    const NameSearchNoResults()
                  else
                  // Make the list scrollable with constrained height
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height *
                          0.5, // Max 50% of screen height
                    ),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: shownMembers.length,
                      itemBuilder: (context, index) {
                        final member = shownMembers[index];
                        // What OTHER roles this person has in this event
                        final subtitle = _otherRolesLine(slot, member);

                        return ListTile(
                          title: Align(
                            alignment: Alignment.centerRight,
                            child: _buildMemberNameWithPermanentShield(member),
                          ),
                          subtitle: subtitle.isNotEmpty ? Text(subtitle) : null,
                          trailing: ElevatedButton(
                            onPressed: () {
                              Logger.action('tap:assignAnyway', {
                                'eventId': slot.event.id,
                                'role': slot.role.key,
                                'memberId': member.id,
                              });
                              Navigator.of(context).pop(member);
                            },
                            child: const Text('שבץ בכל זאת'),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Logger.action('tap:close:alreadyAssignedDialog');
                Navigator.of(context).pop();
              },
              child: const Text('סגור'),
            ),
          ],
        );
        }),
      ),
    );

    if (selectedMember != null) {
      _handleAssignmentChange(slot, selectedMember);
    } else {
      // User closed dialog without selecting - force dropdown reset
      _resetDropdown(slot);
    }
  }

  /// The "בעלי מגבלות / לא זמינים" members of [slot], by name: active
  /// members who can fill its role but are blocked for the event (or booked
  /// on an overlapping one), minus those already in its other two lists.
  Future<List<TeamMember>> _constrainedCandidates(AssignmentSlot slot) async {
    // Get all active team members
    final teamRepo = context.read<TeamRepository>();
    final allMembers = await teamRepo.getActiveTeamMembers();

    // IDs of members already in available and alreadyAssigned lists
    final availableIds = slot.availableMembers.map((m) => m.id).toSet();
    final alreadyAssignedIds =
        slot.alreadyAssignedMembers.map((m) => m.id).toSet();

    // Members assigned to another overlapping event should also appear here.
    final sameDayAssignedMembers = slot.sameDayAssignedMembers.where((member) {
      if (availableIds.contains(member.id) ||
          alreadyAssignedIds.contains(member.id)) {
        return false;
      }
      return true;
    }).toList();

    // Find constrained/unavailable members:
    // - Must have the required role capability
    // - Must NOT be in available or alreadyAssigned lists (those are already shown)
    // - Must be active and not archived
    final constrainedMembersMap = <String, TeamMember>{
      for (final member in sameDayAssignedMembers) member.id: member,
    };

    for (final member in allMembers) {
      // Must have role capability
      if (!member.canPerformRole(slot.role.key)) {
        continue;
      }

      // Must not already be in available or alreadyAssigned lists
      if (availableIds.contains(member.id) ||
          alreadyAssignedIds.contains(member.id)) {
        continue;
      }

      // Must be unavailable for the event (including time-based constraints)
      final isAvailable = member.isAvailableForEventWithTime(slot.event);
      if (!isAvailable) {
        constrainedMembersMap[member.id] = member;
      }
    }

    final constrainedMembers = constrainedMembersMap.values.toList();

    // Sort alphabetically
    constrainedMembers.sort((a, b) => a.name.compareTo(b.name));
    return constrainedMembers;
  }

  /// Show dialog with constrained/unavailable team members for the event
  /// Allows admin to force-assign them despite constraints
  ///
  /// [onlyMemberId]: the window as the confirm for one member picked from
  /// the picker's search — that member alone, no search field.
  Future<void> _showConstrainedMembersDialog(AssignmentSlot slot,
      {String? onlyMemberId}) async {
    // The list judges the event's hours. When the slot's occupant has hours of
    // their own, a member whose constraint blocks the event but not those
    // hours gets a green note.
    final previousHours =
        context.read<AssignmentBloc>().effectiveCustomWindow(slot);
    final previousFirstName =
        memberFirstName(_currentMemberOf(slot)?.name ?? '');
    final previousName =
        previousFirstName.isEmpty ? unnamedMemberName : previousFirstName;

    final constrainedMembers = (await _constrainedCandidates(slot))
        .where((m) => onlyMemberId == null || m.id == onlyMemberId)
        .toList();

    if (!mounted) return;

    var searchQuery = '';

    final selectedMember = await showDialog<TeamMember>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(builder: (context, setDialogState) {
          final shownMembers = constrainedMembers
              .where((m) => nameMatchesSearch(m.name, searchQuery))
              .toList();
          return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.block, color: Colors.red),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'בעלי מגבלות / לא זמינים - "${slot.event.name}"',
                  maxLines: 3,
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (constrainedMembers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      children: [
                        Icon(Icons.info_outline,
                            size: 48, color: Colors.grey.shade600),
                        const SizedBox(height: 16),
                        Text(
                          'אין אנשים עם מגבלות או חוסר זמינות לתפקיד ${slot.role.hebrewName} באירוע זה',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  )
                else ...[
                  Text(
                    'האנשים הבאים לא זמינים או משובצים לאירועים אחרים באותם תאריכים:',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  if (onlyMemberId == null) ...[
                    NameSearchField(
                      onChanged: (value) =>
                          setDialogState(() => searchQuery = value),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (shownMembers.isEmpty)
                    const NameSearchNoResults()
                  else
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.5,
                    ),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: shownMembers.length,
                      itemBuilder: (context, index) {
                        final member = shownMembers[index];
                        final sameDayEvents =
                            slot.sameDayEventInfo[member.id] ?? [];
                        final isSameDayAssigned = sameDayEvents.isNotEmpty;
                        // One line per reason: approved and pending
                        // constraints each get their own.
                        final reasons = ConstrainedMemberReasons(
                          member: member,
                          event: slot.event,
                          sameDayEvents: sameDayEvents,
                        );
                        // The note explains a constraint: blocked during the
                        // event, free during the previous occupant's hours. A
                        // member listed only for a booking elsewhere gets none.
                        final fitsPreviousHours = previousHours != null &&
                            !member.isAvailableForEventWithTime(slot.event) &&
                            member.isAvailableForEventWithTime(slot.event,
                                window: previousHours);

                        return ListTile(
                          leading: Icon(
                            constrainedMemberIcon(member, slot.event,
                                sameDayAssigned: isSameDayAssigned),
                            color: constrainedMemberIconColor(
                                member, slot.event,
                                sameDayAssigned: isSameDayAssigned),
                          ),
                          title: Align(
                            alignment: Alignment.centerRight,
                            child: _buildMemberNameWithPermanentShield(member),
                          ),
                          subtitle: fitsPreviousHours
                              ? Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    reasons,
                                    Text(
                                      'פנוי בשעות של $previousName',
                                      style: TextStyle(
                                        color: Colors.green.shade700,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                )
                              : reasons,
                          trailing: ElevatedButton(
                            onPressed: () {
                              Logger.action('tap:assignConstrainedAnyway', {
                                'eventId': slot.event.id,
                                'role': slot.role.key,
                                'memberId': member.id,
                              });
                              Navigator.of(context).pop(member);
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.orange,
                              foregroundColor: Colors.white,
                            ),
                            child: const Text('שבץ בכל זאת'),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Logger.action('tap:close:constrainedMembersDialog');
                Navigator.of(context).pop();
              },
              child: const Text('סגור'),
            ),
          ],
        );
        }),
      ),
    );

    if (selectedMember != null) {
      _handleAssignmentChangeWithBypass(slot, selectedMember);
    } else {
      // User closed dialog without selecting - force dropdown reset
      _resetDropdown(slot);
    }
  }

  Widget _buildMemberNameWithPermanentShield(TeamMember member) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(member.name),
          if (member.isPermanent) ...[
            const SizedBox(width: 4),
            Icon(Icons.verified_user, size: 16, color: Colors.blue.shade700),
          ],
        ],
      ),
    );
  }

  /// Handle assignment change bypassing conflict checks (for constrained members)
  Future<void> _handleAssignmentChangeWithBypass(
      AssignmentSlot slot, TeamMember selectedMember) async {
    if (_isMutationInFlight) {
      return;
    }

    // Check if already assigned (no-op)
    if (slot.currentAssignment?.teamMemberId == selectedMember.id) {
      return;
    }

    // Stage the change (no write yet). Conflict handling (bypass or not) now
    // happens at Save time, so the bypass distinction is moot here — both
    // handlers stage the same way.
    await _stageIncomingMember(slot, selectedMember);
  }

  /// A member picked from the list. One with a pending constraint on the
  /// event (the "!") is assigned only after the admin confirms. Choosing to
  /// approve the constraint stages the approval with the assignment: Save
  /// writes both, discarding drops both.
  Future<void> _handlePickedMember(
      AssignmentSlot slot, TeamMember member) async {
    final pending = member.onlyPendingBlockersOf(slot.event);
    if (pending.isEmpty ||
        slot.currentAssignment?.teamMemberId == member.id) {
      await _handleAssignmentChange(slot, member);
      return;
    }

    final choice = await showPendingConstraintAssignDialog(
      context: context,
      member: member,
      constraints: pending,
    );
    if (!mounted) return;
    if (choice == null) {
      _resetDropdown(slot);
      return;
    }

    if (_isMutationInFlight) return;
    await _stageIncomingMember(
      slot,
      member,
      approveConstraintIds:
          choice == PendingConstraintAssignChoice.assignAndApprove
              ? [for (final c in pending) c.id]
              : const [],
    );
  }

  Future<void> _handleAssignmentChange(
      AssignmentSlot slot, TeamMember selectedMember) async {
    if (_isMutationInFlight) {
      return;
    }

    // Check if already assigned (no-op)
    if (slot.currentAssignment?.teamMemberId == selectedMember.id) {
      return;
    }

    // Stage the change (no write yet); the actual write happens later when
    // the admin saves all staged changes.
    await _stageIncomingMember(slot, selectedMember);
  }

  /// Stage [incoming] into [slot], first asking which hours they get when
  /// custom hours are involved: the slot's occupant had hours of their own, or
  /// [incoming] already has hours on another role of the event. Otherwise
  /// staged at once, without hours. "ביטול" stages nothing, so the previous
  /// occupant stays.
  Future<void> _stageIncomingMember(
    AssignmentSlot slot,
    TeamMember incoming, {
    List<String> approveConstraintIds = const [],
  }) async {
    final bloc = context.read<AssignmentBloc>();
    final previousHours = bloc.effectiveCustomWindow(slot);
    final existingHours = bloc.hoursHeldElsewhere(incoming, slot);
    if (previousHours == null && existingHours == null) {
      bloc.add(StageMemberChange(
        slot: slot,
        member: incoming,
        approveConstraintIds: approveConstraintIds,
      ));
      return;
    }

    final choice = await ReplacementHoursDialog.show(
      context,
      event: slot.event,
      incoming: incoming,
      previous: _currentMemberOf(slot),
      previousHours: previousHours,
      incomingExistingHours: existingHours,
      incomingHasOtherRoles: bloc.otherSlotsHeldBy(incoming, slot).isNotEmpty,
    );
    if (!mounted) return;
    if (choice == null) {
      _resetDropdown(slot);
      return;
    }
    final hours = choice.hours;
    bloc.add(StageMemberChange(
      slot: slot,
      member: incoming,
      setsCustomHours: true,
      customStartAt: hours == null ? null : formatWallMoment(hours.start),
      customEndAt: hours == null ? null : formatWallMoment(hours.end),
      approveConstraintIds: approveConstraintIds,
    ));
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}';
  }

  bool _isSameDay(DateTime date1, DateTime date2) {
    return date1.year == date2.year &&
        date1.month == date2.month &&
        date1.day == date2.day;
  }

  Widget _buildErrorState(String message) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline, size: 80, color: Colors.red),
          const SizedBox(height: 16),
          Text(message,
              style: const TextStyle(fontSize: 18, color: Colors.red)),
          const SizedBox(height: 24),
          ElevatedButton.icon(
            onPressed: () {
              Logger.action('tap:retryLoadSlots');
              context.read<AssignmentBloc>().add(const LoadAssignmentSlots());
            },
            icon: const Icon(Icons.refresh),
            label: const Text('נסה שוב'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(int totalSlots, int filledSlots, int unfilledSlots) {
    return Column(
      children: [
        // Interactive filter bar
        InteractiveFilterBar(
          options: [
            FilterOption(label: 'סה״כ', count: totalSlots.toString()),
            FilterOption(label: 'משובצים', count: filledSlots.toString()),
            FilterOption(label: 'לא משובצים', count: unfilledSlots.toString()),
          ],
          selectedIndex: FilterPersistence.assignmentFilterIndex,
          onFilterChanged: _onFilterChanged,
        ),
        Expanded(
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.assignment_outlined,
                    size: 80, color: Colors.grey.shade400),
                const SizedBox(height: 16),
                Text(
                  FilterPersistence.assignmentFilterIndex == 1
                      ? 'אין תפקידים משובצים'
                      : FilterPersistence.assignmentFilterIndex == 2
                          ? 'אין תפקידים פנויים'
                          : 'אין תפקידים להצגה',
                  style: TextStyle(fontSize: 18, color: Colors.grey.shade600),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showFilterModal(
      BuildContext context, AssignmentSlotsLoaded state) async {
    void applyFilter(Set<String> selectedEventIds) {
      Logger.action('filter:events', {'count': selectedEventIds.length});
      if (!mounted) return;
      setState(() {});
      if (selectedEventIds.isEmpty) {
        context.read<AssignmentBloc>().add(const ClearEventFilter());
      } else {
        context.read<AssignmentBloc>().add(ApplyEventFilter(selectedEventIds));
      }
    }

    List<Event> availableEvents;

    // Get all events from repository (not just from slots) when showPastEvents is true
    // This ensures past events appear in the filter when the switch is on
    if (FilterPersistence.showPastEvents) {
      final eventRepo = context.read<EventRepository>();
      final allEvents = await eventRepo.getAllEvents();
      availableEvents = allEvents
        ..sort((a, b) => a.startDate.compareTo(b.startDate));
    } else {
      // Original behavior when showPastEvents is false
      // Get unique events from slots that have at least one role with capacity > 0
      final eventsMap = <String, Event>{};
      for (final slot in state.slots) {
        if (!eventsMap.containsKey(slot.event.id)) {
          eventsMap[slot.event.id] = slot.event;
        }
      }
      availableEvents = eventsMap.values.toList()
        ..sort((a, b) => a.startDate.compareTo(b.startDate));
    }

    if (!context.mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AssignmentFilterModal(
        availableEvents: availableEvents,
        selectedEventIds: state.selectedEventIds,
        onFilterChanged: applyFilter,
      ),
    );
  }

  /// Show event form modal for editing an event
  void _showEventFormModal(Event event, {String? selectedRoleKey}) {
    // Capture the app-scoped AssignmentBloc up front so the onEventSaved
    // callback (invoked later, from inside the modal) never reaches across an
    // async gap for `context`.
    final assignmentBloc = context.read<AssignmentBloc>();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (modalContext) => EventFormModal(
        event: event,
        selectedRoleKey: selectedRoleKey,
        filterIndex: 1, // Default to future for assignments screen
        // The event form changes a role's quota IMMEDIATELY (outside staging).
        // When the admin raises a role's quota here AFTER swipe-deleting/adding
        // on that same role, re-sync the staged-Save baseline so their OWN edit
        // applies as a delta on the new quota instead of firing a spurious
        // type-G "quota changed" conflict at Save. Race-free: the modal hands us
        // the just-saved quotas EXPLICITLY, not a live-cache read. Re-baselining
        // to the same value (quota unchanged) is a harmless no-op.
        onEventSaved: (eventId, roleRequirements) {
          assignmentBloc
              .add(RebaselineQuotasForEvent(eventId, roleRequirements));
        },
        onSuccess: () {
          Navigator.of(modalContext).pop();
          // Real-time streams will automatically reload assignment slots to reflect changes
        },
      ),
    );
  }

  /// Show manual assignment flow (3-step process)
  Future<void> _showManualAssignmentFlow() async {
    Logger.action('open:manualAssignmentFlow');
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: ManualAssignmentFlowDialog(),
      ),
    );

    if (result != null) {
      // Extract data from the flow
      final Event event = result['event'];
      final TeamMember teamMember = result['teamMember'];
      final String roleType = result['roleType'];

      // Create assignment and increase quota
      await _createAssignmentAndQuota(event, teamMember, roleType);
    }
  }

  /// Stage a manual assignment (from the 3-step manual-assignment-flow
  /// dialog): appends a dirty slot for this member. The quota +1 and the
  /// assignment create happen atomically on Save.
  Future<void> _createAssignmentAndQuota(
      Event event, TeamMember teamMember, String roleType) async {
    context.read<AssignmentBloc>().add(
          StageManualAdd(event: event, member: teamMember, roleType: roleType),
        );
  }

  Future<void> _logout(BuildContext context) async {
    // Sign out first
    context.read<UserSelectionBloc>().add(const SignOut());

    // Listen for the state change and then navigate once
    bool handled = false;
    StreamSubscription? subscription;
    subscription = context.read<UserSelectionBloc>().stream.listen((state) {
      if (!handled && state is UserSignedOut && context.mounted) {
        handled = true;
        subscription?.cancel();
        final envPrefix = EnvironmentService.instance.routePrefix;
        context.go('$envPrefix/whoami');
      }
    });
  }

  /// Format event dates in Hebrew (like user/assignments screen)
  String _formatEventDatesHebrew(Event event) {
    final isSameDay = event.startDate.year == event.endDate.year &&
        event.startDate.month == event.endDate.month &&
        event.startDate.day == event.endDate.day;

    if (isSameDay) {
      return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} ${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)}';
    } else {
      return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} ${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)} - יום ${_getFullHebrewDayName(event.endDate.weekday)} ${event.endDate.day} ב${_getHebrewMonthName(event.endDate.month)}';
    }
  }

  /// Format time fields with labels: "התייצבות - <HH:mm> | התכנסות - <HH:mm> | תחילת מופע - <HH:mm> | סיום - <HH:mm>"
  String _formatTimeFields(Event event) {
    final parts = <String>[];

    if (event.assemblyTime.isNotEmpty) {
      parts.add('התייצבות - ${event.assemblyTime}');
    }
    if (event.startTime.isNotEmpty) {
      parts.add('התכנסות - ${event.startTime}');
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

  /// Get full Hebrew day name (e.g., "ראשון", "שני")
  String _getFullHebrewDayName(int weekday) {
    const days = ['', 'שני', 'שלישי', 'רביעי', 'חמישי', 'שישי', 'שבת', 'ראשון'];
    return days[weekday];
  }

  /// Get Hebrew month name (e.g., "פברואר")
  String _getHebrewMonthName(int month) {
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
      'דצמבר'
    ];
    return months[month];
  }

}

/// Bright-red diagonal hazard stripes over a light red wash, painted across a
/// slot row to mark it "deleted upstream but kept locally because dirty" (see
/// [_AssignmentListScreenState._withDeletedRemotelyOverlay]). Semi-transparent
/// so the row content stays readable underneath.
class _DiagonalStripesPainter extends CustomPainter {
  const _DiagonalStripesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    // Light red wash so the row content still reads through.
    final wash = Paint()..color = Colors.red.withValues(alpha: 0.10);
    canvas.drawRect(Offset.zero & size, wash);

    // Bright-red 45° hazard stripes.
    final stripe = Paint()
      ..color = Colors.red.withValues(alpha: 0.30)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7;
    const spacing = 20.0;
    // Start x back by size.height so the slanted lines still cover the left
    // edge over the full row height (each line drops by size.height in x).
    for (double x = -size.height; x < size.width + size.height; x += spacing) {
      canvas.drawLine(
          Offset(x, 0), Offset(x + size.height, size.height), stripe);
    }
  }

  @override
  bool shouldRepaint(covariant _DiagonalStripesPainter oldDelegate) => false;
}
