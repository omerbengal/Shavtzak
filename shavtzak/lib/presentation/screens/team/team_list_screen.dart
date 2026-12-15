import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/constants/role_types.dart';
import '../../../core/constants/constraint_status.dart';
import '../../../core/constants/calendar_constants.dart';
import '../../../domain/entities/team_member.dart';
import '../../../domain/entities/event.dart';
import '../../../domain/entities/assignment.dart';
import '../../../domain/entities/vehicle_info.dart';
import '../../../domain/entities/role.dart';
import '../../../core/utils/rtl_text_field_utils.dart';
import '../../../core/utils/validators.dart';
import '../../../core/utils/phone_input_formatter.dart';
import '../../../core/utils/filter_persistence.dart';
import '../../../core/utils/time_range_utils.dart';
import '../../../core/utils/search_utils.dart';
import '../../../core/utils/constraint_assignment_conflicts.dart';
import '../../../core/utils/constraint_event_overlap.dart';
import '../../../core/utils/crud_action_result.dart';
import '../../../core/utils/event_filter_utils.dart';
import '../../../core/services/environment_service.dart';
import '../../../core/services/utilities_service.dart';
import 'package:uuid/uuid.dart';
import '../../bloc/team/team_bloc.dart';
import '../../bloc/team/team_event.dart' as team;
import '../../bloc/team/team_state.dart';
import '../../bloc/event/event_bloc.dart';
import '../../bloc/event/event_event.dart';
import '../../bloc/event/event_state.dart';
import '../../bloc/assignment/assignment_bloc.dart';
import '../../bloc/assignment/assignment_event.dart';
import '../../bloc/user_selection/user_selection_bloc.dart';
import '../../bloc/user_selection/user_selection_event.dart';
import '../../bloc/user_selection/user_selection_state.dart';
import '../../bloc/role/role_bloc.dart';
import '../../bloc/role/role_state.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/date_picker_dialog.dart';
import '../../widgets/event_search_filter_bar.dart';
import '../../widgets/interactive_filter_bar.dart';
import '../../widgets/swipeable_page_view.dart';
import '../../widgets/admin_passcode_dialog.dart';
import '../../widgets/calendar_feed_dialog.dart';
import '../../widgets/vehicle_info_copy_dialog.dart';
import '../../widgets/loading_overlay.dart';
import '../../../data/repositories/user_selection_repository.dart';
import '../../../data/repositories/assignment_repository.dart';
import '../../bloc/calendar_sync/calendar_sync_bloc.dart';
import '../../bloc/calendar_sync/calendar_sync_event.dart';
import '../../widgets/archived_members_dialog.dart';
import '../../utils/constraint_warning_actions.dart';
import '../../../core/debug/logger.dart';
import '../../../core/debug/search_action_logger.dart';
import 'dart:async';

// Filter enum for team members (0=all non-archived, 1=permanent, 2=non-permanent)
enum TeamFilter { all, permanent, nonPermanent }

class TeamListScreen extends StatefulWidget {
  const TeamListScreen({super.key});

  @override
  State<TeamListScreen> createState() => _TeamListScreenState();
}

class _TeamListScreenState extends State<TeamListScreen> {
  final TextEditingController _searchController = TextEditingController();
  final SearchActionLogger _searchLog = SearchActionLogger('teamMembers');
  late final FocusNode _searchFocusNode;
  String _searchQuery = '';
  TeamLoaded? _lastLoadedState;
  bool _hasTriggeredInitialSync = false;

  @override
  void initState() {
    super.initState();
    _searchFocusNode = createRtlCursorFixedFocusNode(_searchController);
    // Always load ALL team members - filtering happens in UI
    context.read<TeamBloc>().add(const team.LoadTeamMembers());
    // Ensure events are loaded (needed to count future available events for non-permanent members)
    context.read<EventBloc>().add(const LoadEvents());
    // Trigger calendar validation sync to check for deleted events on initial load
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<CalendarSyncBloc>().add(const ValidateSyncedEvents());
      _hasTriggeredInitialSync = true;
    });
    // Register callback for when this page becomes visible
    onTeamPageVisible = () {
      if (mounted && _hasTriggeredInitialSync) {
        context.read<CalendarSyncBloc>().add(const ValidateSyncedEvents());
      }
    };
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchLog.dispose();
    _searchFocusNode.dispose();
    // Unregister callback
    onTeamPageVisible = null;
    super.dispose();
  }

  void _onSearchChanged(String query) {
    _searchLog.onQueryChanged(query);
    setState(() {
      _searchQuery = query;
    });
  }

  DateTime _dateOnly(DateTime date) =>
      DateTime(date.year, date.month, date.day);

  bool _isConstraintPast(DateConstraint constraint) {
    final todayDate = _dateOnly(DateTime.now());

    if (constraint.repeatType != null && constraint.repeatEndDate != null) {
      return _dateOnly(constraint.repeatEndDate!).isBefore(todayDate);
    }

    if (constraint.endDate != null) {
      return _dateOnly(constraint.endDate!).isBefore(todayDate);
    }

    return _dateOnly(constraint.startDate).isBefore(todayDate);
  }

  bool _isConstraintFutureOrToday(DateConstraint constraint) {
    return !_isConstraintPast(constraint);
  }

  bool _isConstraintRelevantForMember(
    TeamMember member,
    DateConstraint constraint,
  ) {
    if (member.isPermanent && constraint.isAvailability) return false;
    if (!member.isPermanent && constraint.isUnavailability) return false;
    return true;
  }

  bool _hasFuturePendingConstraints(TeamMember member) {
    return member.constraints.any((constraint) {
      return constraint.isPending() &&
          _isConstraintRelevantForMember(member, constraint) &&
          _isConstraintFutureOrToday(constraint);
    });
  }

  /// Handle phone number click with device-specific behavior
  Future<void> onPhoneClicked(String phoneNumber) async {
    // Remove any formatting characters (dashes, spaces)
    final cleanPhone = phoneNumber.replaceAll(RegExp(r'[-\s]'), '');
    final phoneUri = Uri(scheme: 'tel', path: cleanPhone);

    // Try to launch the phone URI
    if (await canLaunchUrl(phoneUri)) {
      await launchUrl(phoneUri);
    } else {
      // Cannot launch tel:// URI - likely on desktop
      showDialog(
        context: context,
        builder: (context) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('שיחת טלפון'),
            content: Text('לא ניתן להתקשר מהמחשב\nמספר הטלפון: $phoneNumber'),
            actions: [
              TextButton(
                onPressed: () {
                  Logger.action('tap:close:phoneDialog');
                  Navigator.of(context).pop();
                },
                child: const Text('סגור'),
              ),
            ],
          ),
        ),
      );
    }
  }

  /// Handle filter change
  void _onFilterChanged(int newIndex) {
    setState(() {
      FilterPersistence.teamFilterIndex = newIndex;
    });
  }

  /// Build a compact icon button for the leading AppBar section
  Widget _buildCompactIcon(
      {required IconData icon, required VoidCallback onPressed}) {
    return InkWell(
      onTap: onPressed,
      customBorder: const CircleBorder(),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(icon, size: 22),
      ),
    );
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
              // Leading: Vehicle info copy button
              _buildCompactIcon(
                icon: Icons.directions_car,
                onPressed: () {
                  Logger.action('open:vehicleInfoCopyDialog');
                  showDialog(
                    context: context,
                    builder: (context) => const Directionality(
                      textDirection: TextDirection.rtl,
                      child: VehicleInfoCopyDialog(),
                    ),
                  );
                },
              ),
              // Centered title
              const Expanded(
                child: Center(
                    child:
                        Text(AppStrings.team, style: TextStyle(fontSize: 20))),
              ),
              // Trailing: Archive button
              IconButton(
                icon: const Icon(Icons.inventory_2),
                tooltip: 'ארכיון',
                onPressed: () {
                  Logger.action('open:archivedMembersDialog');
                  ArchivedMembersDialog.show(context);
                },
                iconSize: 22,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              ),
              // Trailing: Home button
              IconButton(
                icon: const Icon(Icons.home),
                tooltip: 'בית',
                onPressed: () {
                  Logger.action('tap:home');
                  final envPrefix = EnvironmentService.instance.routePrefix;
                  context.go('$envPrefix/admin');
                },
                iconSize: 22,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              ),
              // Trailing: Logout button
              IconButton(
                icon: const Icon(Icons.logout),
                tooltip: 'התנתק',
                onPressed: () {
                  Logger.action('tap:logout');
                  _logout(context);
                },
                iconSize: 22,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              ),
            ],
          ),
        ),
        body: BlocConsumer<TeamBloc, TeamState>(
          listener: (context, state) {
            if (state is TeamError) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  SnackBar(
                    content: Directionality(
                      textDirection: TextDirection.rtl,
                      child: Text(state.message),
                    ),
                    backgroundColor: Colors.red,
                    duration: const Duration(seconds: 2),
                  ),
                );
            } else if (state is TeamMemberOperationSuccess) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(
                  SnackBar(
                    content: Directionality(
                      textDirection: TextDirection.rtl,
                      child: Text(state.message),
                    ),
                    backgroundColor: Colors.green,
                    duration: const Duration(seconds: 2),
                  ),
                );
            }
          },
          builder: (context, state) {
            // Always show last known state if available, unless explicitly loading
            if (state is TeamLoading && _lastLoadedState == null) {
              return const Center(
                child: CircularProgressIndicator(),
              );
            }

            if (state is TeamEmpty) {
              return _buildEmptyState(state);
            }

            if (state is TeamLoaded) {
              _lastLoadedState = state;
              return _buildTeamList(state);
            }

            // For any other state (Success, Error), keep showing last state if available
            if (_lastLoadedState != null) {
              return _buildTeamList(_lastLoadedState!);
            }

            if (state is TeamError) {
              return _buildErrorState(state.message);
            }

            return _buildEmptyState(const TeamEmpty('טוען...'));
          },
        ),
        floatingActionButton: FloatingActionButton(
          heroTag: 'team-list-fab',
          onPressed: () {
            Logger.action('tap:addTeamMember');
            _showTeamMemberFormModal(null);
          },
          child: const Icon(Icons.add),
        ),
      ),
    );
  }

  Widget _buildTeamList(TeamLoaded state) {
    // Filter members based on selected filter
    final filteredMembers =
        _filterMembers(state.members, FilterPersistence.teamFilterIndex);

    // Split into members with pending constraints and without
    final membersWithPending = filteredMembers
        .where(_hasFuturePendingConstraints)
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final membersWithoutPending = filteredMembers
        .where((m) => !_hasFuturePendingConstraints(m))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));

    return RefreshIndicator(
      onRefresh: () async {
        Logger.action('tap:refreshTeam');
        context.read<TeamBloc>().add(const team.RefreshTeamMembers());
        await Future.delayed(const Duration(milliseconds: 500));
      },
      child: Column(
        children: [
          // Interactive filter bar
          InteractiveFilterBar(
            options: [
              FilterOption(label: 'סה״כ', count: state.totalCount.toString()),
              FilterOption(
                  label: 'קבועים', count: state.permanentCount.toString()),
              FilterOption(
                  label: 'לא קבועים',
                  count: state.nonPermanentCount.toString()),
            ],
            selectedIndex: FilterPersistence.teamFilterIndex,
            onFilterChanged: _onFilterChanged,
          ),
          // Search bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: AppTextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                decoration: InputDecoration(
                  hintText: 'חיפוש חבר צוות...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            Logger.action('tap:clearSearch');
                            setState(() {
                              _searchController.clear();
                              _searchQuery = '';
                            });
                          },
                        )
                      : null,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
                onChanged: _onSearchChanged,
              ),
            ),
          ),
          // Team list
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 80),
              itemCount: membersWithPending.length +
                  (membersWithPending.isNotEmpty &&
                          membersWithoutPending.isNotEmpty
                      ? 1
                      : 0) +
                  membersWithoutPending.length,
              itemBuilder: (context, index) {
                // Pending constraints section
                if (index < membersWithPending.length) {
                  return _buildTeamMemberCard(membersWithPending[index]);
                }
                // Divider between sections
                if (membersWithPending.isNotEmpty &&
                    membersWithoutPending.isNotEmpty &&
                    index == membersWithPending.length) {
                  return Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Divider(thickness: 2, color: Colors.grey[700]),
                  );
                }
                // Remaining members section
                final remainingIndex = index -
                    membersWithPending.length -
                    (membersWithPending.isNotEmpty &&
                            membersWithoutPending.isNotEmpty
                        ? 1
                        : 0);
                return _buildTeamMemberCard(
                    membersWithoutPending[remainingIndex]);
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Filter members based on selected filter index (always excludes archived)
  List<TeamMember> _filterMembers(List<TeamMember> members, int filterIndex) {
    // First, exclude archived members
    final nonArchivedMembers = members.where((m) => !m.isArchived).toList();

    List<TeamMember> result;
    switch (filterIndex) {
      case 0: // All non-archived
        result = nonArchivedMembers;
        break;
      case 1: // Permanent (non-archived)
        result = nonArchivedMembers.where((m) => m.isPermanent).toList();
        break;
      case 2: // Non-permanent (non-archived)
        result = nonArchivedMembers.where((m) => !m.isPermanent).toList();
        break;
      default:
        result = nonArchivedMembers;
    }

    // Apply search filter
    if (_searchQuery.isNotEmpty) {
      final normalizedQuery = normalizeForSearch(_searchQuery);
      result = result.where((member) {
        final normalizedName = normalizeForSearch(member.name);
        return normalizedName.contains(normalizedQuery);
      }).toList();
    }

    return result;
  }

  Widget _buildTeamMemberCard(TeamMember member) {
    // Count active roles
    final activeRoles =
        member.roleCapabilities.values.where((v) => v == true).length;

    return Card(
      child: InkWell(
        onTap: () {
          Logger.action('tap:memberCard', {'memberId': member.id});
          _showTeamMemberFormModal(member);
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header row with avatar, name, and archive button
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor:
                        member.isActive ? Colors.green : Colors.grey,
                    child: Text(
                      member.name.isNotEmpty ? member.name[0] : '?',
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            member.name,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 16,
                              color:
                                  member.isActive ? Colors.black : Colors.grey,
                            ),
                          ),
                        ),
                        if (member.isPermanent) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.verified_user,
                            size: 16,
                            color: Colors.blue.shade700,
                          ),
                        ],
                      ],
                    ),
                  ),
                  // Archive button
                  IconButton(
                    icon: Icon(
                      Icons.archive_outlined,
                      size: 20,
                      color: Colors.grey[600],
                    ),
                    tooltip: 'העבר לארכיון',
                    onPressed: () {
                      Logger.action('tap:archiveMember', {'memberId': member.id});
                      _showArchiveConfirmation(member);
                    },
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 36, minHeight: 36),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Info row
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Phone number if available
                  if (member.phoneNumber != null &&
                      member.phoneNumber!.isNotEmpty)
                    InkWell(
                      onTap: () {
                        Logger.action('tap:callPhone', {'memberId': member.id});
                        onPhoneClicked(member.phoneNumber!);
                      },
                      borderRadius: BorderRadius.circular(4),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.phone,
                                size: 14, color: Colors.blue),
                            const SizedBox(width: 4),
                            Text(
                              Validators.formatPhoneNumber(member.phoneNumber),
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.blue,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  // Email if available
                  if (member.email != null && member.email!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.email, size: 14, color: Colors.blue),
                          const SizedBox(width: 4),
                          Text(
                            member.email!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.blue,
                            ),
                          ),
                        ],
                      ),
                    ),
                  // Birthday if available
                  if (member.birthday != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.cake, size: 14, color: Colors.pink),
                          const SizedBox(width: 4),
                          Text(
                            '${member.birthday!.day.toString().padLeft(2, '0')}/${member.birthday!.month.toString().padLeft(2, '0')}/${member.birthday!.year}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.pink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  // Vehicle info if available
                  if (member.vehicleInfo != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.directions_car,
                              size: 14, color: Colors.brown),
                          const SizedBox(width: 4),
                          Text(
                            member.vehicleInfo!.displayString,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.brown,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 2),
                  Text(
                    '$activeRoles תפקידים',
                    style: const TextStyle(fontSize: 12),
                  ),
                  // Check if member has any relevant constraints (unavailability for permanent, availability for non-permanent)
                  // Uses BlocBuilder<EventBloc> so the count updates in real time when event dates change
                  BlocBuilder<EventBloc, EventState>(
                    builder: (context, eventState) {
                      // Non-permanent members: event-based availability (future events only)
                      if (!member.isPermanent) {
                        final now = DateTime.now();
                        final today = DateTime(now.year, now.month, now.day);

                        int availableCount;
                        if (eventState is EventsLoaded) {
                          availableCount = member.availableEventIds
                              .where(
                                (id) => eventState.events.any(
                                  (e) =>
                                      e.id == id &&
                                      !DateTime(e.endDate.year, e.endDate.month,
                                              e.endDate.day)
                                          .isBefore(today),
                                ),
                              )
                              .length;
                        } else {
                          availableCount = member.availableEventIds.length;
                        }

                        if (availableCount == 0) {
                          return const SizedBox.shrink();
                        }
                        return Text(
                          'זמין/ה ל-$availableCount אירועים',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                          ),
                        );
                      }

                      // Permanent members: constraint-based logic (exclude rejected)
                      final activeConstraints = member.constraints
                          .where((c) => !_isConstraintPast(c))
                          .where((c) => c.isUnavailability)
                          .where((c) => !c.isRejected())
                          .toList();
                      final approvedCount =
                          activeConstraints.where((c) => c.isApproved()).length;
                      final pendingCount =
                          activeConstraints.where((c) => c.isPending()).length;

                      if (activeConstraints.isEmpty) {
                        return const SizedBox.shrink();
                      }

                      final totalCount = activeConstraints.length;

                      if (approvedCount > 0) {
                        return Row(
                          children: [
                            Text(
                              '$totalCount מגבלות',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.orange,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            if (pendingCount > 0) ...[
                              const SizedBox(width: 4),
                              Text(
                                '($pendingCount ממתינות לבחינה)',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.red,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ],
                        );
                      } else if (pendingCount > 0) {
                        return Text(
                          '$pendingCount מגבלות ממתינות לבחינה',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                          ),
                        );
                      } else {
                        return const SizedBox.shrink();
                      }
                    },
                  ),
                  if (member.comments.isNotEmpty)
                    Text(
                      member.comments,
                      style: const TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                          fontStyle: FontStyle.italic),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showTeamMemberFormModal(TeamMember? member) async {
    Logger.action('open:memberModal', {
      'memberId': member?.id,
      'isPermanent': member?.isPermanent,
    });
    Logger.loadingStart('memberAvailability', {'memberId': member?.id});
    try {
      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        backgroundColor: Colors.transparent,
        builder: (modalContext) => _TeamMemberFormModal(
          member: member,
          filterIndex: FilterPersistence.teamFilterIndex,
          onSuccess: () {
            Navigator.of(modalContext).pop();
          },
        ),
      );
    } finally {
      Logger.loadingEnd('memberAvailability');
    }
  }

  void _showArchiveConfirmation(TeamMember member) {
    showDialog(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('העברה לארכיון'),
          content: Text(
            'האם להעביר את ${member.name} לארכיון?\n\nחבר/ת צוות בארכיון לא יופיע/תופיע ברשימה הראשית ולא ניתן לשבצו/ה.',
          ),
          actions: [
            TextButton(
              child: const Text('ביטול'),
              onPressed: () {
                Logger.action('tap:cancel:archiveMember', {'memberId': member.id});
                Navigator.pop(dialogContext);
              },
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange,
                foregroundColor: Colors.white,
              ),
              child: const Text('העבר לארכיון'),
              onPressed: () {
                Logger.action('tap:confirmArchiveMember', {'memberId': member.id});
                Navigator.pop(dialogContext);
                final updatedMember = member.copyWith(
                  isArchived: true,
                  updatedAt: DateTime.now(),
                );
                context
                    .read<TeamBloc>()
                    .add(team.UpdateTeamMember(updatedMember));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Directionality(
                      textDirection: TextDirection.rtl,
                      child: Text('${member.name} הועבר/ה לארכיון'),
                    ),
                    backgroundColor: Colors.orange,
                    action: SnackBarAction(
                      label: 'ביטול',
                      textColor: Colors.white,
                      onPressed: () {
                        Logger.action('tap:undoArchiveMember', {'memberId': member.id});
                        // Restore the member
                        final restoredMember = member.copyWith(
                          isArchived: false,
                          updatedAt: DateTime.now(),
                        );
                        context
                            .read<TeamBloc>()
                            .add(team.UpdateTeamMember(restoredMember));
                      },
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showDeleteConfirmation(TeamMember member) {
    bool isDeleting = false;
    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('מחיקת חבר צוות'),
            content: Text(
              'האם אתה בטוח שברצונך למחוק את ${member.name}?\nפעולה זו תמחק גם את כל השיבוצים שלו.',
            ),
            actions: [
              TextButton(
                child: const Text('ביטול'),
                onPressed: isDeleting
                    ? null
                    : () {
                        Logger.action('tap:cancel:deleteTeamMember',
                            {'memberId': member.id});
                        Navigator.pop(dialogContext);
                      },
              ),
              TextButton(
                child: isDeleting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text(
                        'מחק',
                        style: TextStyle(color: Colors.red),
                      ),
                onPressed: isDeleting
                    ? null
                    : () async {
                        Logger.action('tap:deleteTeamMember',
                            {'memberId': member.id});
                        setDialogState(() {
                          isDeleting = true;
                        });
                        final completion = Completer<CrudActionResult>();
                        context.read<TeamBloc>().add(
                              team.DeleteTeamMember(
                                member.id,
                                completion: completion,
                              ),
                            );
                        final result = await completion.future;
                        if (!dialogContext.mounted) {
                          return;
                        }
                        if (result.isFailure) {
                          setDialogState(() {
                            isDeleting = false;
                          });
                          return;
                        }
                        Navigator.pop(dialogContext);
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(TeamEmpty state) {
    return Column(
      children: [
        // Show interactive filter bar if this is a filtered empty state
        if (state.isFiltered)
          InteractiveFilterBar(
            options: const [
              FilterOption(label: 'סה״כ', count: '0'),
              FilterOption(label: 'פעילים', count: '0'),
              FilterOption(label: 'לא פעילים', count: '0'),
            ],
            selectedIndex: FilterPersistence.teamFilterIndex,
            onFilterChanged: _onFilterChanged,
          ),
        Expanded(
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.people_outline,
                  size: 80,
                  color: Colors.grey.shade400,
                ),
                const SizedBox(height: 16),
                Text(
                  state.message,
                  style: TextStyle(
                    fontSize: 18,
                    color: Colors.grey.shade600,
                  ),
                ),
                const SizedBox(height: 24),
                // Only show "add first" button if database is truly empty (not filtered)
                if (!state.isFiltered)
                  ElevatedButton.icon(
                    onPressed: () {
                      Logger.action('tap:addFirstTeamMember');
                      _showTeamMemberFormModal(null);
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('הוסף חבר צוות ראשון'),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildErrorState(String message) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.error_outline,
            size: 80,
            color: Colors.red,
          ),
          const SizedBox(height: 16),
          Text(
            message,
            style: const TextStyle(
              fontSize: 18,
              color: Colors.red,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          ElevatedButton.icon(
            onPressed: () {
              Logger.action('tap:retryLoadTeam');
              context.read<TeamBloc>().add(const team.LoadTeamMembers());
            },
            icon: const Icon(Icons.refresh),
            label: const Text('נסה שוב'),
          ),
        ],
      ),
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

}

// Team Member Form Modal Widget
class _TeamMemberFormModal extends StatefulWidget {
  final TeamMember? member; // null for create, non-null for edit
  final int filterIndex;
  final VoidCallback onSuccess;

  const _TeamMemberFormModal({
    this.member,
    required this.filterIndex,
    required this.onSuccess,
  });

  @override
  State<_TeamMemberFormModal> createState() => _TeamMemberFormModalState();
}

class _TeamMemberFormModalState extends State<_TeamMemberFormModal> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _commentsController = TextEditingController();
  final _birthdayController = TextEditingController();
  final _vehicleInfoController = TextEditingController();

  // Birthday fields
  int? _birthdayDay;
  int? _birthdayMonth;
  int? _birthdayYear;

  // Vehicle info fields
  VehicleInfo? _vehicleInfo;

  // Hebrew month names
  static const List<String> _hebrewMonths = [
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

  int get _maxBirthdayYear => DateTime.now().year - 20;
  int get _minBirthdayYear => DateTime.now().year - 100;

  bool _isActive = true;
  bool _isPermanent = false;
  bool _allowMultipleAssignments = false;
  bool _canAccessSummaryScreen = false;
  bool _canAccessShamapExport = false;
  bool _canAccessConstraintsExamining = false;
  bool _canAccessAttendance = false;
  bool _canManageTasks = false;
  bool _canManageTeamTasks = false;
  Map<String, bool> _roleCapabilities = {};

  late TeamBloc _teamBloc;
  List<DateConstraint> _constraints = [];
  List<String> _availableEventIds =
      []; // Event-based availability for non-permanent members
  bool _isDirty = false;
  String? _roleError; // Track role validation error
  bool _isSaving = false;
  bool _isDeleting = false;
  late final FocusNode _nameFocusNode;
  late final FocusNode _commentsFocusNode;

  bool get _isEditMode => widget.member != null;

  @override
  void initState() {
    super.initState();
    _nameFocusNode = createRtlCursorFixedFocusNode(_nameController);
    _commentsFocusNode = createRtlCursorFixedFocusNode(_commentsController);

    // Initialize role capabilities with all roles set to false
    // Will be populated from RoleBloc when state is loaded

    // Load existing member data if editing
    if (_isEditMode) {
      _nameController.text = widget.member!.name;
      _phoneController.text = widget.member!.phoneNumber ?? '';
      _emailController.text = widget.member!.email ?? '';
      _commentsController.text = widget.member!.comments;
      _isActive = widget.member!.isActive;
      _isPermanent = widget.member!.isPermanent;
      _allowMultipleAssignments = widget.member!.allowMultipleAssignments;
      _canAccessSummaryScreen = widget.member!.canAccessSummaryScreen;
      _canAccessShamapExport = widget.member!.canAccessShamapExport;
      _canAccessConstraintsExamining =
          widget.member!.canAccessConstraintsExamining;
      _canAccessAttendance = widget.member!.canAccessAttendance;
      _canManageTasks = widget.member!.canManageTasks;
      _canManageTeamTasks = widget.member!.canManageTeamTasks;
      _roleCapabilities = Map.from(widget.member!.roleCapabilities);
      _constraints = List.from(widget.member!.constraints);
      _availableEventIds = List.from(widget.member!.availableEventIds);
      if (widget.member!.birthday != null) {
        _birthdayDay = widget.member!.birthday!.day;
        _birthdayMonth = widget.member!.birthday!.month;
        _birthdayYear = widget.member!.birthday!.year;
        _updateBirthdayController();
      }
      _vehicleInfo = widget.member!.vehicleInfo;
      _updateVehicleInfoController();
    }

    // Track dirty state
    _nameController.addListener(() => _isDirty = true);
    _phoneController.addListener(() => _isDirty = true);
    _commentsController.addListener(() => _isDirty = true);

    // Ensure events are loaded for the availability section. Real-time via the
    // shared, now self-healing EventBloc (idempotent when already watching).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<EventBloc>().add(const LoadEvents());
      }
    });
  }

  void _updateBirthdayController() {
    if (_birthdayDay != null &&
        _birthdayMonth != null &&
        _birthdayYear != null) {
      _birthdayController.text =
          '${_birthdayDay.toString().padLeft(2, '0')}/${_birthdayMonth.toString().padLeft(2, '0')}/$_birthdayYear';
    } else {
      _birthdayController.clear();
    }
  }

  void _updateVehicleInfoController() {
    if (_vehicleInfo != null && _vehicleInfo!.isComplete) {
      _vehicleInfoController.text = _vehicleInfo!.displayString;
    } else {
      _vehicleInfoController.clear();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _teamBloc = context.read<TeamBloc>();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _commentsController.dispose();
    _birthdayController.dispose();
    _vehicleInfoController.dispose();
    _nameFocusNode.dispose();
    _commentsFocusNode.dispose();
    super.dispose();
  }

  Future<CrudActionResult> _waitForTeamAction(
    void Function(CrudActionCompleter completion) dispatch,
  ) {
    final completion = Completer<CrudActionResult>();
    dispatch(completion);
    return completion.future;
  }

  Future<CrudActionResult> _waitForAssignmentDelete(String assignmentId) {
    final completion = Completer<CrudActionResult>();
    context.read<AssignmentBloc>().add(
          DeleteAssignment(assignmentId, completion: completion),
        );
    return completion.future;
  }

  Future<void> _saveMember() async {
    if (_isSaving) return; // Prevent double-submit

    if (!_formKey.currentState!.validate()) {
      return;
    }

    // Validate at least one role is selected
    if (!_roleCapabilities.values.any((selected) => selected)) {
      setState(() {
        _roleError = 'יש לבחור לפחות תפקיד אחד';
      });
      return;
    }

    setState(() => _isSaving = true);

    // Use the constraints list directly
    final finalConstraints = _constraints;

    final now = DateTime.now();
    final birthday = (_birthdayDay != null &&
            _birthdayMonth != null &&
            _birthdayYear != null)
        ? DateTime(_birthdayYear!, _birthdayMonth!, _birthdayDay!)
        : null;
    final member = TeamMember(
      id: _isEditMode ? widget.member!.id : const Uuid().v4(),
      uniqueKey: _isEditMode ? widget.member!.uniqueKey : const Uuid().v4(),
      name: _nameController.text.trim(),
      phoneNumber: _phoneController.text.trim().isEmpty
          ? null
          : _phoneController.text.trim(),
      email: _emailController.text.trim().isEmpty
          ? null
          : _emailController.text.trim(),
      birthday: birthday,
      vehicleInfo: _vehicleInfo,
      isActive: _isActive,
      isPermanent: _isPermanent,
      allowMultipleAssignments: _allowMultipleAssignments,
      canAccessSummaryScreen: _canAccessSummaryScreen,
      canAccessShamapExport: _canAccessShamapExport,
      canAccessConstraintsExamining: _canAccessConstraintsExamining,
      canAccessAttendance: _canAccessAttendance,
      canManageTasks: _canManageTasks,
      canManageTeamTasks: _canManageTeamTasks,
      constraints: finalConstraints,
      roleCapabilities: _roleCapabilities,
      comments: _commentsController.text.trim(),
      createdAt: _isEditMode ? widget.member!.createdAt : now,
      updatedAt: now,
      isAdmin: _isEditMode ? widget.member!.isAdmin : false,
      availableEventIds: _availableEventIds,
    );

    // Check for conflicting assignments if editing and constraints changed
    if (_isEditMode && _constraintsChanged()) {
      final conflictingAssignments = await _getConflictingAssignments(member);

      if (conflictingAssignments.isNotEmpty) {
        // Show warning dialog
        final action = await _showConflictWarningDialog(conflictingAssignments);

        if (action == null) {
          // User cancelled, don't save
          if (mounted) setState(() => _isSaving = false);
          return;
        }

        if (action == true) {
          // User chose "שמור ומחק שיבוצים" (Save + Delete assignments)
          for (final assignment in conflictingAssignments) {
            final deleteResult = await _waitForAssignmentDelete(assignment.id);
            if (deleteResult.isFailure) {
              if (mounted) {
                setState(() => _isSaving = false);
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      content: Directionality(
                        textDirection: TextDirection.rtl,
                        child: Text(
                          deleteResult.message ?? 'שגיאה במחיקת שיבוץ מתנגש',
                        ),
                      ),
                      backgroundColor: Colors.red,
                    ),
                  );
              }
              return;
            }
          }
        }
        // If action == false, user chose "שמור והשאר שיבוצים" (Save + Keep assignments)
        // So we proceed with saving without deleting assignments
      }
    }

    final bloc = context.read<TeamBloc>();
    final operationFutures = <Future<CrudActionResult>>[];

    if (_isEditMode) {
      final originalMember = widget.member!;
      final constraintsChanged = _constraintsChanged();
      final memberWithoutConstraintChanges = constraintsChanged
          ? member.copyWith(constraints: originalMember.constraints)
          : member;

      if (memberWithoutConstraintChanges != originalMember) {
        operationFutures.add(
          _waitForTeamAction(
            (completion) => bloc.add(
              team.UpdateTeamMember(
                memberWithoutConstraintChanges,
                completion: completion,
              ),
            ),
          ),
        );
      }

      if (constraintsChanged) {
        operationFutures.addAll(_dispatchConstraintMutationEvents(
          bloc,
          originalMember.constraints,
          finalConstraints,
        ));
      }
    } else {
      operationFutures.add(
        _waitForTeamAction(
          (completion) =>
              bloc.add(team.CreateTeamMember(member, completion: completion)),
        ),
      );
    }

    if (operationFutures.isEmpty) {
      if (mounted) {
        setState(() => _isSaving = false);
      }
      widget.onSuccess();
      return;
    }

    final results = await Future.wait(operationFutures);
    CrudActionResult? failedResult;
    for (final result in results) {
      if (result.isFailure) {
        failedResult = result;
        break;
      }
    }

    if (!mounted) return;

    if (failedResult != null) {
      setState(() => _isSaving = false);
      return;
    }

    widget.onSuccess();
  }

  /// Check if constraints have changed since loading
  bool _constraintsChanged() {
    if (!_isEditMode) return false;

    final originalConstraints = widget.member!.constraints;

    // Check if length changed
    if (originalConstraints.length != _constraints.length) {
      return true;
    }

    // Check if any constraint is different
    for (int i = 0; i < originalConstraints.length; i++) {
      if (originalConstraints[i] != _constraints[i]) {
        return true;
      }
    }

    return false;
  }

  List<Future<CrudActionResult>> _dispatchConstraintMutationEvents(
    TeamBloc bloc,
    List<DateConstraint> originalConstraints,
    List<DateConstraint> updatedConstraints,
  ) {
    final operationFutures = <Future<CrudActionResult>>[];
    final originalById = {
      for (final constraint in originalConstraints) constraint.id: constraint,
    };
    final updatedById = {
      for (final constraint in updatedConstraints) constraint.id: constraint,
    };

    for (final originalConstraint in originalConstraints) {
      if (!updatedById.containsKey(originalConstraint.id)) {
        operationFutures.add(
          _waitForTeamAction(
            (completion) => bloc.add(
              team.RemoveConstraintRequest(
                teamMemberId: widget.member!.id,
                constraintId: originalConstraint.id,
                completion: completion,
              ),
            ),
          ),
        );
      }
    }

    for (final updatedConstraint in updatedConstraints) {
      final originalConstraint = originalById[updatedConstraint.id];
      if (originalConstraint == null) {
        operationFutures.add(
          _waitForTeamAction(
            (completion) => bloc.add(
              team.AddConstraintRequest(
                teamMemberId: widget.member!.id,
                startDate: updatedConstraint.startDate,
                endDate: updatedConstraint.endDate,
                note: updatedConstraint.note,
                status: updatedConstraint.status,
                constraintType: updatedConstraint.constraintType,
                startTime: updatedConstraint.startTime,
                endTime: updatedConstraint.endTime,
                wasAutoRejectedFromCalendar:
                    updatedConstraint.wasAutoRejectedFromCalendar,
                repeatType: updatedConstraint.repeatType,
                repeatDay: updatedConstraint.repeatDay,
                repeatEndDate: updatedConstraint.repeatEndDate,
                completion: completion,
              ),
            ),
          ),
        );
        continue;
      }

      if (originalConstraint != updatedConstraint) {
        operationFutures.add(
          _waitForTeamAction(
            (completion) => bloc.add(
              team.EditConstraintRequest(
                teamMemberId: widget.member!.id,
                constraintId: updatedConstraint.id,
                startDate: updatedConstraint.startDate,
                endDate: updatedConstraint.endDate,
                note: updatedConstraint.note,
                status: updatedConstraint.status,
                constraintType: updatedConstraint.constraintType,
                startTime: updatedConstraint.startTime,
                endTime: updatedConstraint.endTime,
                wasAutoRejectedFromCalendar:
                    updatedConstraint.wasAutoRejectedFromCalendar,
                repeatType: updatedConstraint.repeatType,
                repeatDay: updatedConstraint.repeatDay,
                repeatEndDate: updatedConstraint.repeatEndDate,
                completion: completion,
              ),
            ),
          ),
        );
      }
    }

    return operationFutures;
  }

  /// Get assignments that conflict with the constraints changed in this edit.
  ///
  /// Scoping and overlap rules live in [findNewlyConflictingAssignments] — the
  /// member's untouched constraints must never surface here, since the modal
  /// hides past and rejected ones and the dialog offers to delete whatever this
  /// returns.
  Future<List<Assignment>> _getConflictingAssignments(TeamMember member) async {
    try {
      final assignmentRepository =
          RepositoryProvider.of<AssignmentRepository>(context);
      final allAssignments =
          await assignmentRepository.getAssignmentsByPerson(member.id);

      return findNewlyConflictingAssignments(
        originalConstraints: widget.member!.constraints,
        updatedConstraints: member.constraints,
        assignments: allAssignments,
        now: DateTime.now(),
      );
    } catch (e) {
      return [];
    }
  }

  /// Show warning dialog about conflicting assignments
  Future<bool?> _showConflictWarningDialog(
      List<Assignment> conflictingAssignments) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => BlocBuilder<RoleBloc, RoleState>(
        builder: (context, roleState) {
          return Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              title: const Text('אזהרה - שיבוצים קיימים'),
              content: SizedBox(
                width: 500,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'נמצאו שיבוצים קיימים שמתנגשים עם המגבלות החדשות:',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 16),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: conflictingAssignments.map((assignment) {
                            final eventName =
                                assignment.event?.name ?? 'אירוע לא ידוע';
                            final startDate = assignment.event?.startDate;
                            final endDate = assignment.event?.endDate;
                            String dateStr = '';
                            if (startDate != null) {
                              dateStr =
                                  '${startDate.day}/${startDate.month}/${startDate.year}';
                              // Add end date if it exists and is different from start date
                              if (endDate != null &&
                                  (endDate.day != startDate.day ||
                                      endDate.month != startDate.month ||
                                      endDate.year != startDate.year)) {
                                dateStr +=
                                    ' - ${endDate.day}/${endDate.month}/${endDate.year}';
                              }
                            }
                            final roleName = roleState is RolesLoaded
                                ? roleState
                                    .getRoleHebrewName(assignment.roleType)
                                : assignment.roleType;

                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  const Icon(Icons.warning,
                                      color: Colors.orange, size: 20),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '$eventName ($dateStr) - $roleName',
                                      style: const TextStyle(fontSize: 14),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'בחר את הפעולה הרצויה:',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    Logger.action('tap:cancel:conflictWarning');
                    Navigator.of(dialogContext).pop(null);
                  },
                  child: const Text('ביטול'),
                ),
                ElevatedButton(
                  onPressed: () {
                    Logger.action('tap:saveAndDeleteAssignments');
                    Navigator.of(dialogContext).pop(true);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('שמור ומחק שיבוצים'),
                ),
                ElevatedButton(
                  onPressed: () {
                    Logger.action('tap:saveAndKeepAssignments');
                    Navigator.of(dialogContext).pop(false);
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('שמור והשאר שיבוצים'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _handleClose() {
    if (_isDirty) {
      showDialog(
        context: context,
        builder: (dialogContext) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('שינויים לא נשמרו'),
            content:
                const Text('האם אתה בטוח שברצונך לצאת? השינויים לא יישמרו.'),
            actions: [
              TextButton(
                child: const Text('ביטול'),
                onPressed: () {
                  Logger.action('tap:cancel:discardChanges');
                  Navigator.of(dialogContext).pop();
                },
              ),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('צא'),
                onPressed: () {
                  Logger.action('tap:confirmDiscardChanges');
                  Navigator.of(dialogContext).pop(); // Close dialog
                  widget.onSuccess(); // Close modal
                },
              ),
            ],
          ),
        ),
      );
    } else {
      widget.onSuccess();
    }
  }

  void _showAdminPasscodeDialog() async {
    if (!_isEditMode || widget.member == null) return;

    final result = await showDialog<Map<String, dynamic>?>(
      context: context,
      builder: (context) => AdminPasscodeDialog(
        teamMemberName: widget.member!.name,
        currentLength: widget.member!.passcodeLength,
        onRevealPasscode: () => context
            .read<UserSelectionRepository>()
            .getTeamMemberPasscode(widget.member!.uniqueKey),
      ),
    );

    if (result != null && result['action'] == 'set' && context.mounted) {
      // Set or change passcode
      try {
        final userSelectionRepo = context.read<UserSelectionRepository>();
        await userSelectionRepo.setTeamMemberPasscode(
          widget.member!.uniqueKey,
          result['passcode'] as String,
          result['length'] as int,
        );

        // Refresh team member data
        _teamBloc.add(const team.LoadTeamMembers());

        // Close modal to refresh the UI and show updated passcode status
        widget.onSuccess();

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('קוד הגישה עודכן בהצלחה'),
            backgroundColor: Colors.green,
          ),
        );
      } catch (e) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('שגיאה בעדכון קוד גישה: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } else if (result != null &&
        result['action'] == 'remove' &&
        context.mounted) {
      // Remove passcode
      try {
        final userSelectionRepo = context.read<UserSelectionRepository>();
        await userSelectionRepo
            .clearTeamMemberPasscode(widget.member!.uniqueKey);

        // Refresh team member data
        _teamBloc.add(const team.LoadTeamMembers());

        // Close modal to refresh the UI and show updated passcode status
        widget.onSuccess();

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('קוד הגישה הוסר בהצלחה'),
            backgroundColor: Colors.green,
          ),
        );
      } catch (e) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('שגיאה בהסרת קוד גישה: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxWidth = constraints.maxWidth;
              final horizontalPadding =
                  maxWidth > 1000 ? (maxWidth - 1000) / 2 : 0.0;

              return Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                child: Stack(
                  children: [
                    Container(
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        borderRadius:
                            BorderRadius.vertical(top: Radius.circular(20)),
                      ),
                      child: Column(
                        children: [
                          // Modal Header
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: Colors.grey.shade300),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _isEditMode
                                        ? 'עריכת חבר צוות'
                                        : 'הוספת חבר צוות',
                                    style: const TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                if (_isEditMode)
                                  BlocBuilder<UserSelectionBloc,
                                      UserSelectionState>(
                                    builder: (context, userState) {
                                      final bool isOwnProfile =
                                          userState is UserAuthenticated &&
                                              widget.member!.id ==
                                                  userState.user.id;

                                      return IconButton(
                                        icon: Icon(
                                          Icons.delete,
                                          color: isOwnProfile
                                              ? Colors.grey.shade400
                                              : Colors.red,
                                        ),
                                        onPressed: isOwnProfile
                                            ? null
                                            : () {
                                                Logger.action(
                                                    'open:deleteMemberDialog', {
                                                  'memberId': widget.member!.id,
                                                });
                                                showDialog(
                                                  context: context,
                                                  builder: (dialogContext) =>
                                                      Directionality(
                                                    textDirection:
                                                        TextDirection.rtl,
                                                    child: AlertDialog(
                                                      title: const Text(
                                                          'מחיקת חבר צוות'),
                                                      content: Text(
                                                        'האם אתה בטוח שברצונך למחוק את ${widget.member!.name}?\nפעולה זו תמחק גם את כל השיבוצים שלו.',
                                                      ),
                                                      actions: [
                                                        TextButton(
                                                          child: const Text(
                                                              'ביטול'),
                                                          onPressed: () {
                                                            Logger.action(
                                                                'tap:cancel:deleteMember',
                                                                {
                                                                  'memberId':
                                                                      widget
                                                                          .member!
                                                                          .id,
                                                                });
                                                            Navigator.of(
                                                                    dialogContext)
                                                                .pop();
                                                          },
                                                        ),
                                                        TextButton(
                                                          child: const Text(
                                                              'מחק',
                                                              style: TextStyle(
                                                                  color: Colors
                                                                      .red)),
                                                          onPressed: () async {
                                                            Logger.action(
                                                                'tap:deleteMember',
                                                                {
                                                                  'memberId':
                                                                      widget
                                                                          .member!
                                                                          .id,
                                                                });
                                                            Navigator.of(
                                                                    dialogContext)
                                                                .pop(); // Close dialog first
                                                            setState(() =>
                                                                _isDeleting =
                                                                    true);
                                                            final result =
                                                                await _waitForTeamAction(
                                                              (completion) =>
                                                                  context
                                                                      .read<
                                                                          TeamBloc>()
                                                                      .add(
                                                                        team.DeleteTeamMember(
                                                                          widget
                                                                              .member!
                                                                              .id,
                                                                          completion:
                                                                              completion,
                                                                        ),
                                                                      ),
                                                            );
                                                            if (!mounted) {
                                                              return;
                                                            }
                                                            if (result
                                                                .isFailure) {
                                                              setState(() =>
                                                                  _isDeleting =
                                                                      false);
                                                              return;
                                                            }
                                                            widget.onSuccess();
                                                          },
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                );
                                              },
                                        tooltip: isOwnProfile
                                            ? 'לא ניתן למחוק את עצמך'
                                            : 'מחק',
                                      );
                                    },
                                  ),
                                IconButton(
                                  icon: const Icon(Icons.close),
                                  onPressed: (_isSaving || _isDeleting)
                                      ? null
                                      : () {
                                          Logger.action('tap:close:memberModal');
                                          _handleClose();
                                        },
                                ),
                              ],
                            ),
                          ),

                          // Modal Body (Scrollable)
                          Expanded(
                            child: BlocConsumer<TeamBloc, TeamState>(
                              listener: (context, state) {
                                // Update constraints when database changes
                                if (_isEditMode && state is TeamLoaded) {
                                  final updatedMember = state.members
                                      .cast<TeamMember?>()
                                      .firstWhere(
                                        (member) =>
                                            member?.id == widget.member!.id,
                                        orElse: () => null,
                                      );
                                  if (updatedMember != null) {
                                    // Update constraints with the latest database state
                                    _constraints =
                                        List.from(updatedMember.constraints);
                                    setState(() {});
                                  }
                                }
                              },
                              builder: (context, state) {
                                return Form(
                                  key: _formKey,
                                  autovalidateMode:
                                      AutovalidateMode.onUserInteraction,
                                  child: ListView(
                                    controller: scrollController,
                                    padding: const EdgeInsets.only(
                                      left: 16,
                                      right: 16,
                                      bottom: 16,
                                    ),
                                    children: [
                                      const SizedBox(height: 16),

                                      // Name field
                                      AppTextField(
                                        controller: _nameController,
                                        focusNode: _nameFocusNode,
                                        decoration: const InputDecoration(
                                          labelText: 'שם חבר הצוות',
                                          hintText: 'הזן שם מלא',
                                          prefixIcon: Icon(Icons.person),
                                          border: OutlineInputBorder(),
                                        ),
                                        validator: Validators.validateName,
                                        onChanged: (_) =>
                                            setState(() => _isDirty = true),
                                      ),

                                      const SizedBox(height: 16),

                                      // Phone number field
                                      TextFormField(
                                        controller: _phoneController,
                                        decoration: const InputDecoration(
                                          labelText: 'מספר טלפון',
                                          hintText: '05X-XXXXXXX',
                                          prefixIcon: Icon(Icons.phone),
                                          border: OutlineInputBorder(),
                                          isDense: true,
                                          contentPadding: EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 12),
                                        ),
                                        validator:
                                            Validators.validatePhoneNumber,
                                        keyboardType: TextInputType.phone,
                                        textDirection: TextDirection.ltr,
                                        smartQuotesType:
                                            SmartQuotesType.disabled,
                                        smartDashesType:
                                            SmartDashesType.disabled,
                                        textAlign: TextAlign
                                            .end, // Right-aligned while keeping LTR
                                        inputFormatters: [
                                          PhoneNumberTextInputFormatter(),
                                        ],
                                        onChanged: (_) =>
                                            setState(() => _isDirty = true),
                                      ),

                                      const SizedBox(height: 16),

                                      // Email field
                                      AppTextField(
                                        controller: _emailController,
                                        decoration: const InputDecoration(
                                          labelText: 'כתובת אימייל',
                                          hintText: 'example@mail.com',
                                          prefixIcon: Icon(Icons.email),
                                          border: OutlineInputBorder(),
                                          isDense: true,
                                          contentPadding: EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 12),
                                        ),
                                        validator: Validators.validateEmail,
                                        keyboardType:
                                            TextInputType.emailAddress,
                                        textDirection: TextDirection
                                            .ltr, // LTR for email input
                                        textAlign: TextAlign
                                            .start, // Left-aligned for email
                                        onChanged: (_) =>
                                            setState(() => _isDirty = true),
                                      ),

                                      const SizedBox(height: 16),

                                      // Birthday field - read-only text field with floating label
                                      TextFormField(
                                        readOnly: true,
                                        onTap: () {
                                          Logger.action('open:birthdayPicker');
                                          _showBirthdayPickerDialog();
                                        },
                                        decoration: InputDecoration(
                                          labelText: 'תאריך לידה',
                                          prefixIcon: Padding(
                                            padding:
                                                const EdgeInsets.only(left: 4),
                                            child: Icon(
                                              Icons.cake,
                                              color: (_birthdayDay != null &&
                                                      _birthdayMonth != null &&
                                                      _birthdayYear != null)
                                                  ? Colors.black87
                                                  : Colors.grey,
                                            ),
                                          ),
                                          border: const OutlineInputBorder(
                                            borderSide: BorderSide(
                                                color: Colors.grey, width: 0.5),
                                          ),
                                          enabledBorder:
                                              const OutlineInputBorder(
                                            borderSide: BorderSide(
                                                color: Colors.grey, width: 0.5),
                                          ),
                                        ),
                                        controller: _birthdayController,
                                        style: TextStyle(
                                          color: (_birthdayDay != null &&
                                                  _birthdayMonth != null &&
                                                  _birthdayYear != null)
                                              ? Colors.black87
                                              : Colors.grey,
                                        ),
                                        textAlign: TextAlign.right,
                                      ),

                                      const SizedBox(height: 16),

                                      // Vehicle info field - read-only text field with floating label
                                      TextFormField(
                                        readOnly: true,
                                        onTap: () {
                                          Logger.action('open:vehicleInfoDialog');
                                          _showVehicleInfoDialog();
                                        },
                                        decoration: InputDecoration(
                                          labelText: 'פרטי רכב',
                                          prefixIcon: Padding(
                                            padding:
                                                const EdgeInsets.only(left: 4),
                                            child: Icon(
                                              _vehicleInfo != null &&
                                                      _vehicleInfo!.isComplete
                                                  ? Icons.directions_car
                                                  : Icons
                                                      .directions_car_outlined,
                                              color: _vehicleInfo != null &&
                                                      _vehicleInfo!.isComplete
                                                  ? Colors.black87
                                                  : Colors.grey,
                                            ),
                                          ),
                                          border: const OutlineInputBorder(
                                            borderSide: BorderSide(
                                                color: Colors.grey, width: 0.5),
                                          ),
                                          enabledBorder:
                                              const OutlineInputBorder(
                                            borderSide: BorderSide(
                                                color: Colors.grey, width: 0.5),
                                          ),
                                          suffixIcon: _vehicleInfo != null &&
                                                  _vehicleInfo!.isComplete
                                              ? IconButton(
                                                  icon: const Icon(Icons.clear,
                                                      size: 20),
                                                  onPressed: () {
                                                    Logger.action(
                                                        'tap:clearVehicleInfo');
                                                    setState(() {
                                                      _vehicleInfo = null;
                                                      _updateVehicleInfoController();
                                                      _isDirty = true;
                                                    });
                                                  },
                                                )
                                              : null,
                                        ),
                                        controller: _vehicleInfoController,
                                        style: TextStyle(
                                          color: _vehicleInfo != null &&
                                                  _vehicleInfo!.isComplete
                                              ? Colors.black87
                                              : Colors.grey,
                                        ),
                                        textAlign: TextAlign.right,
                                      ),

                                      const SizedBox(height: 16),

                                      // Active status switch
                                      SwitchListTile(
                                        title: const Text('חבר צוות פעיל'),
                                        subtitle: Text(
                                          _isActive
                                              ? 'ניתן לשבץ לאירועים'
                                              : 'לא ניתן לשבץ לאירועים',
                                        ),
                                        value: _isActive,
                                        onChanged: (value) {
                                          Logger.action('toggle:isActive',
                                              {'on': value});
                                          setState(() {
                                            _isActive = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // Permanent status switch
                                      SwitchListTile(
                                        title: const Text('חבר צוות קבוע'),
                                        value: _isPermanent,
                                        onChanged: (value) {
                                          Logger.action('toggle:isPermanent',
                                              {'on': value});
                                          setState(() {
                                            _isPermanent = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // Multiple assignment switch
                                      SwitchListTile(
                                        title: const Text('שיבוץ מרובה'),
                                        subtitle: const Text(
                                          'מאפשר שיבוץ לאותו אירוע מספר פעמים',
                                        ),
                                        value: _allowMultipleAssignments,
                                        onChanged: (value) {
                                          Logger.action(
                                              'toggle:allowMultipleAssignments',
                                              {'on': value});
                                          setState(() {
                                            _allowMultipleAssignments = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // Summary screen access switch
                                      SwitchListTile(
                                        title: const Text('גישה למסך מנהלים'),
                                        subtitle: const Text(
                                          'מאפשר לחבר צוות שאינו מנהל לצפות במסך מנהלים',
                                        ),
                                        value: _canAccessSummaryScreen,
                                        onChanged: (value) {
                                          Logger.action(
                                              'toggle:canAccessSummaryScreen',
                                              {'on': value});
                                          setState(() {
                                            _canAccessSummaryScreen = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // Shamap export access switch
                                      SwitchListTile(
                                        title: const Text(
                                            'גישה למסך "שינויים לשמ"פ"'),
                                        subtitle: const Text(
                                          'מאפשר לחבר צוות לראות ולסמן שינויים בשיבוצים של חברי צוות לא קבועים',
                                        ),
                                        value: _canAccessShamapExport,
                                        onChanged: (value) {
                                          Logger.action(
                                              'toggle:canAccessShamapExport',
                                              {'on': value});
                                          setState(() {
                                            _canAccessShamapExport = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // Constraints examining access switch
                                      SwitchListTile(
                                        title: const Text('גישה לבחינת מגבלות'),
                                        subtitle: const Text(
                                          'מאפשר לחבר צוות לבחון ולעדכן סטטוסי מגבלות',
                                        ),
                                        value: _canAccessConstraintsExamining,
                                        onChanged: (value) {
                                          Logger.action(
                                              'toggle:canAccessConstraintsExamining',
                                              {'on': value});
                                          setState(() {
                                            _canAccessConstraintsExamining =
                                                value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // Event attendance access switch
                                      SwitchListTile(
                                        title: const Text('גישה למסך נוכחות'),
                                        subtitle: const Text(
                                          'מאפשר לחבר צוות לסמן מי הגיע לאירועים של היום',
                                        ),
                                        value: _canAccessAttendance,
                                        onChanged: (value) {
                                          Logger.action(
                                              'toggle:canAccessAttendance',
                                              {'on': value});
                                          setState(() {
                                            _canAccessAttendance = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // דו יומי task management switch
                                      SwitchListTile(
                                        title:
                                            const Text('ניהול משימות דו יומי'),
                                        subtitle: const Text(
                                          'מאפשר לחבר צוות ליצור, לערוך ולמחוק שלבים ומשימות של דו יומי',
                                        ),
                                        value: _canManageTasks,
                                        onChanged: (value) {
                                          Logger.action(
                                              'toggle:canManageTasks',
                                              {'on': value});
                                          setState(() {
                                            _canManageTasks = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      // Team tasks ("משימות") management switch
                                      SwitchListTile(
                                        title:
                                            const Text('ניהול משימות צוות'),
                                        subtitle: const Text(
                                          'מאפשר לחבר צוות לראות, ליצור, לערוך ולמחוק את כל משימות הצוות',
                                        ),
                                        value: _canManageTeamTasks,
                                        onChanged: (value) {
                                          Logger.action(
                                              'toggle:canManageTeamTasks',
                                              {'on': value});
                                          setState(() {
                                            _canManageTeamTasks = value;
                                            _isDirty = true;
                                          });
                                        },
                                      ),

                                      const Divider(height: 32),

                                      // Role capabilities section - wrapped with BlocBuilder
                                      BlocBuilder<RoleBloc, RoleState>(
                                        builder: (context, roleState) {
                                          return Column(
                                            children: [
                                              // Role capabilities header with buttons
                                              Row(
                                                children: [
                                                  const Text(
                                                    'תפקידים',
                                                    style: TextStyle(
                                                      fontSize: 18,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                    ),
                                                  ),
                                                  const Spacer(),
                                                  TextButton(
                                                    onPressed: () {
                                                      Logger.action(
                                                          'tap:selectAllRoles');
                                                      setState(() {
                                                        // Select all roles from RoleBloc
                                                        if (roleState
                                                            is RolesLoaded) {
                                                          for (final role
                                                              in roleState
                                                                  .allNonArchivedRoles) {
                                                            _roleCapabilities[
                                                                    role.key] =
                                                                true;
                                                          }
                                                        }
                                                        _roleError =
                                                            null; // Clear error
                                                        _isDirty = true;
                                                      });
                                                    },
                                                    child:
                                                        const Text('בחר הכל'),
                                                  ),
                                                  TextButton(
                                                    onPressed: () {
                                                      Logger.action(
                                                          'tap:clearAllRoles');
                                                      setState(() {
                                                        // Deselect all roles from RoleBloc
                                                        if (roleState
                                                            is RolesLoaded) {
                                                          for (final role
                                                              in roleState
                                                                  .allNonArchivedRoles) {
                                                            _roleCapabilities[
                                                                    role.key] =
                                                                false;
                                                          }
                                                        }
                                                        _isDirty = true;
                                                      });
                                                    },
                                                    child:
                                                        const Text('נקה הכל'),
                                                  ),
                                                ],
                                              ),

                                              const SizedBox(height: 8),

                                              // Role validation error
                                              if (_roleError != null)
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          right: 16, bottom: 8),
                                                  child: Text(
                                                    _roleError!,
                                                    style: TextStyle(
                                                      color:
                                                          Colors.red.shade700,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),

                                              // Role checkboxes
                                              Builder(
                                                builder: (context) {
                                                  // Get all non-archived roles
                                                  List<Role> roles;
                                                  if (roleState
                                                      is RolesLoaded) {
                                                    roles = roleState
                                                        .allNonArchivedRoles;
                                                  } else {
                                                    // Fallback to RoleType.values during initial load
                                                    roles = RoleType.values
                                                        .map((rt) => Role(
                                                              id: rt.key,
                                                              key: rt.key,
                                                              hebrewName:
                                                                  rt.hebrewName,
                                                              isVisible: true,
                                                              isArchived: false,
                                                              sortOrder:
                                                                  RoleType
                                                                      .values
                                                                      .indexOf(
                                                                          rt),
                                                              createdAt:
                                                                  DateTime
                                                                      .now(),
                                                              updatedAt:
                                                                  DateTime
                                                                      .now(),
                                                            ))
                                                        .toList();
                                                  }

                                                  return Container(
                                                    decoration:
                                                        _roleError != null
                                                            ? BoxDecoration(
                                                                border: Border.all(
                                                                    color: Colors
                                                                        .red
                                                                        .shade700),
                                                                borderRadius:
                                                                    BorderRadius
                                                                        .circular(
                                                                            4),
                                                                color: Colors
                                                                    .red
                                                                    .shade50,
                                                              )
                                                            : null,
                                                    child: Column(
                                                      children:
                                                          roles.map((roleObj) {
                                                        return CheckboxListTile(
                                                          title: Text(roleObj
                                                              .hebrewName),
                                                          value:
                                                              _roleCapabilities[
                                                                      roleObj
                                                                          .key] ??
                                                                  false,
                                                          onChanged: (value) {
                                                            Logger.action(
                                                                'toggle:roleCapability',
                                                                {
                                                                  'roleKey':
                                                                      roleObj.key,
                                                                  'on': value ??
                                                                      false,
                                                                });
                                                            setState(() {
                                                              _roleCapabilities[
                                                                      roleObj
                                                                          .key] =
                                                                  value ??
                                                                      false;
                                                              _roleError =
                                                                  null; // Clear error when user interacts
                                                              _isDirty = true;
                                                            });
                                                          },
                                                          controlAffinity:
                                                              ListTileControlAffinity
                                                                  .leading,
                                                        );
                                                      }).toList(),
                                                    ),
                                                  );
                                                },
                                              ),
                                            ],
                                          );
                                        },
                                      ),

                                      const Divider(height: 32),

                                      // Date constraints/availability section
                                      Row(
                                        children: [
                                          Text(
                                            _isPermanent
                                                ? 'מגבלות זמן'
                                                : 'זמינות לאירועים',
                                            style: TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.bold,
                                              color: _isPermanent
                                                  ? null
                                                  : Colors.green[700],
                                            ),
                                          ),
                                          const Spacer(),
                                          if (_isPermanent) ...[
                                            // Add constraint button for permanent members
                                            IconButton(
                                              onPressed: () {
                                                Logger.action(
                                                    'tap:addConstraint');
                                                _addConstraintOrAvailability();
                                              },
                                              icon: const Icon(
                                                Icons.add_circle_outline,
                                                color: Colors.orange,
                                              ),
                                              tooltip: 'הוסף מגבלה',
                                            ),
                                            // Show rejected constraints button
                                            if (_constraints.any((c) =>
                                                c.isUnavailability &&
                                                c.status ==
                                                    ConstraintStatus.rejected))
                                              TextButton.icon(
                                                onPressed: () {
                                                  Logger.action(
                                                      'open:rejectedConstraints');
                                                  _showRejectedConstraints(_constraints
                                                      .where((c) =>
                                                          c.isUnavailability &&
                                                          c.status ==
                                                              ConstraintStatus
                                                                  .rejected)
                                                      .toList());
                                                },
                                                icon: const Icon(
                                                  Icons.visibility,
                                                  size: 20,
                                                ),
                                                label: Text(
                                                  'הצג מגבלות שנדחו (${_constraints.where((c) => c.isUnavailability && c.status == ConstraintStatus.rejected).length})',
                                                  style: const TextStyle(
                                                      fontSize: 14),
                                                ),
                                                style: TextButton.styleFrom(
                                                  foregroundColor:
                                                      Colors.grey[600],
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 12,
                                                      vertical: 8),
                                                ),
                                              ),
                                          ] else ...[
                                            // Edit availability button for non-permanent members (blue pencil)
                                            IconButton(
                                              onPressed: () {
                                                Logger.action(
                                                    'open:editAvailability');
                                                _editAvailabilityEvents();
                                              },
                                              icon: const Icon(
                                                Icons.edit,
                                                color: Colors.blue,
                                              ),
                                              tooltip: 'ערוך זמינות',
                                            ),
                                          ],
                                        ],
                                      ),

                                      const SizedBox(height: 8),

                                      // Helper text
                                      Text(
                                        _isPermanent
                                            ? 'כאן תוכל לאשר או לדחות בקשות מגבלות מחברי צוות קבועים. מגבלות מאושרות ימנעו שיבוץ לאירועים.'
                                            : 'אירועים שחבר הצוות הזה סימן את עצמו/ה זמין/ה להתנדב. לחץ על העיגול כדי לערוך.',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(
                                              color: Colors.grey[600],
                                            ),
                                      ),

                                      const SizedBox(height: 8),

                                      // Constraints list (permanent) / Availability events list (non-permanent)
                                      if (_isPermanent)
                                        ..._buildVisibleConstraintsList()
                                      else
                                        BlocBuilder<EventBloc, EventState>(
                                          builder: (context, eventState) {
                                            // Real-time events from the shared,
                                            // now self-healing EventBloc.
                                            final List<Event> loadedEvents;
                                            if (eventState is EventsLoaded) {
                                              loadedEvents = eventState.events;
                                            } else if (eventState
                                                is EventsEmpty) {
                                              loadedEvents = const [];
                                            } else if (eventState
                                                is EventError) {
                                              return Padding(
                                                padding:
                                                    const EdgeInsets.all(16),
                                                child: Column(
                                                  children: [
                                                    Text(
                                                      'שגיאה בטעינת אירועים',
                                                      style: TextStyle(
                                                          color:
                                                              Colors.red[700]),
                                                      textAlign:
                                                          TextAlign.center,
                                                    ),
                                                    const SizedBox(height: 8),
                                                    OutlinedButton.icon(
                                                      onPressed: () => context
                                                          .read<EventBloc>()
                                                          .add(
                                                              const LoadEvents()),
                                                      icon: const Icon(
                                                          Icons.refresh,
                                                          size: 20),
                                                      label:
                                                          const Text('נסה שוב'),
                                                    ),
                                                  ],
                                                ),
                                              );
                                            } else {
                                              return const Padding(
                                                padding: EdgeInsets.all(16),
                                                child: Center(
                                                    child:
                                                        CircularProgressIndicator()),
                                              );
                                            }

                                            final now = DateTime.now();
                                            final today = DateTime(
                                                now.year, now.month, now.day);

                                            // Get future events that this member is available for
                                            final availableEvents = loadedEvents
                                                .where((event) {
                                              final eventEndDate = DateTime(
                                                  event.endDate.year,
                                                  event.endDate.month,
                                                  event.endDate.day);
                                              return !eventEndDate
                                                      .isBefore(today) &&
                                                  _availableEventIds
                                                      .contains(event.id);
                                            }).toList()
                                              ..sort((a, b) => a.startDate
                                                  .compareTo(b.startDate));

                                            if (availableEvents.isEmpty) {
                                              return Padding(
                                                padding:
                                                    const EdgeInsets.all(16),
                                                child: Text(
                                                  'אין אירועים נבחרים',
                                                  style: TextStyle(
                                                    color: Colors.grey,
                                                    fontSize: 16,
                                                  ),
                                                  textAlign: TextAlign.center,
                                                ),
                                              );
                                            }

                                            return Column(
                                              children:
                                                  availableEvents.map((event) {
                                                final formattedLocation = event
                                                        .location.isNotEmpty
                                                    ? _formatLocationForDisplay(
                                                        event.location)
                                                    : '';

                                                return Card(
                                                  color: Colors.green[50],
                                                  margin: const EdgeInsets.only(
                                                      bottom: 8),
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.all(
                                                            12),
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Row(
                                                          children: [
                                                            Icon(
                                                              Icons
                                                                  .event_available,
                                                              color: Colors
                                                                  .green[600],
                                                              size: 20,
                                                            ),
                                                            const SizedBox(
                                                                width: 8),
                                                            Expanded(
                                                              child: Text(
                                                                event.name,
                                                                style:
                                                                    TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  fontSize: 16,
                                                                  color: Colors
                                                                          .green[
                                                                      700],
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        const SizedBox(
                                                            height: 4),
                                                        Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .only(
                                                                  left: 28),
                                                          child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                              Text(
                                                                _formatEventDates(
                                                                    event),
                                                                style:
                                                                    const TextStyle(
                                                                  fontSize: 14,
                                                                  color: Colors
                                                                      .black,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                ),
                                                              ),
                                                              Text(
                                                                _formatEventTimes(
                                                                    event),
                                                                style:
                                                                    const TextStyle(
                                                                  fontSize: 13,
                                                                  color: Colors
                                                                      .black,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                ),
                                                              ),
                                                              if (formattedLocation
                                                                  .isNotEmpty)
                                                                Text(
                                                                  'מיקום: $formattedLocation',
                                                                  style:
                                                                      const TextStyle(
                                                                    fontSize:
                                                                        13,
                                                                    color: Colors
                                                                        .black,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .bold,
                                                                  ),
                                                                ),
                                                            ],
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                );
                                              }).toList(),
                                            );
                                          },
                                        ),

                                      const Divider(height: 32),

                                      // Passcode management section (admin only, edit mode only)
                                      if (_isEditMode) ...[
                                        Row(
                                          children: [
                                            const Text(
                                              'ניהול קוד גישה',
                                              style: TextStyle(
                                                fontSize: 18,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            const Spacer(),
                                            TextButton.icon(
                                              onPressed: () {
                                                Logger.action(
                                                    'open:adminPasscodeDialog', {
                                                  'memberId': widget.member?.id,
                                                });
                                                _showAdminPasscodeDialog();
                                              },
                                              icon: const Icon(
                                                  Icons.admin_panel_settings,
                                                  size: 20),
                                              label: const Text('נהל קוד'),
                                              style: TextButton.styleFrom(
                                                foregroundColor:
                                                    Theme.of(context)
                                                        .primaryColor,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 12,
                                                        vertical: 8),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: Colors.grey[50],
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                                color: Colors.grey[300]!),
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                widget.member?.hasPasscode ==
                                                        true
                                                    ? Icons.lock
                                                    : Icons.lock_open,
                                                color:
                                                    widget.member
                                                                ?.hasPasscode ==
                                                            true
                                                        ? Theme.of(context)
                                                            .primaryColor
                                                        : Colors.grey[400],
                                              ),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: Text(
                                                  widget.member?.hasPasscode ==
                                                          true
                                                      ? 'קוד גישה מוגדר (${widget.member?.passcodeLength} ספרות)'
                                                      : 'לא הוגדר קוד גישה',
                                                  style: TextStyle(
                                                    color: widget.member
                                                                ?.hasPasscode ==
                                                            true
                                                        ? null
                                                        : Colors.grey[600],
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 16),

                                        // Personal calendar feed section
                                        Row(
                                          children: [
                                            const Text(
                                              'יומן אישי',
                                              style: TextStyle(
                                                fontSize: 18,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            const Spacer(),
                                            TextButton.icon(
                                              onPressed: () {
                                                Logger.action(
                                                    'open:calendarFeedDialog', {
                                                  'memberId': widget.member?.id,
                                                });
                                                showCalendarFeedDialog(
                                                  context,
                                                  member: widget.member!,
                                                  isAdminView: true,
                                                );
                                              },
                                              icon: const Icon(
                                                  Icons.calendar_month,
                                                  size: 20),
                                              label: const Text('קישור ליומן'),
                                              style: TextButton.styleFrom(
                                                foregroundColor:
                                                    Theme.of(context)
                                                        .primaryColor,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 12,
                                                        vertical: 8),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 16),
                                      ],

                                      const Divider(height: 32),

                                      // Comments field
                                      AppTextField(
                                        controller: _commentsController,
                                        focusNode: _commentsFocusNode,
                                        decoration: const InputDecoration(
                                          labelText: 'הערות',
                                          hintText: 'הערות על חבר הצוות',
                                          prefixIcon: Icon(Icons.comment),
                                          border: OutlineInputBorder(),
                                        ),
                                        minLines: 1,
                                        maxLines: 3,
                                        onChanged: (_) =>
                                            setState(() => _isDirty = true),
                                      ),

                                      // Dynamic bottom spacing for keyboard
                                      SizedBox(
                                          height: MediaQuery.of(context)
                                                  .viewInsets
                                                  .bottom +
                                              80),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),

                          // Modal Footer (Fixed at bottom)
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Colors.grey.shade300),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton(
                                    onPressed: (_isSaving || _isDeleting)
                                        ? null
                                        : () {
                                            Logger.action(
                                                'tap:cancel:memberForm');
                                            _handleClose();
                                          },
                                    child: const Text('ביטול'),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: ElevatedButton(
                                    onPressed: _isSaving
                                        ? null
                                        : () {
                                            Logger.action('tap:saveMember', {
                                              'memberId': widget.member?.id,
                                              'mode': _isEditMode
                                                  ? 'edit'
                                                  : 'create',
                                            });
                                            _saveMember();
                                          },
                                    child: const Text('שמור'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Loading overlay
                    LoadingOverlay(
                      isLoading: _isSaving || _isDeleting,
                      message: _isDeleting
                          ? 'מוחק איש צוות...'
                          : (_isEditMode
                              ? 'שומר איש צוות...'
                              : 'יוצר איש צוות...'),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildConstraintCard(DateConstraint constraint) {
    // Handle availability constraints differently
    if (constraint.isAvailability) {
      return _buildAvailabilityCard(constraint);
    }

    // For unavailability constraints (permanent members), use existing logic
    final effectiveStatus = constraint.status;
    final noteTitle = _extractConstraintDisplayNote(constraint);

    return Card(
      child: Column(
        children: [
          ListTile(
            leading: Icon(
              effectiveStatus == ConstraintStatus.pending
                  ? Icons.hourglass_empty
                  : effectiveStatus == ConstraintStatus.approved
                      ? Icons.check_circle
                      : Icons.cancel,
              color: effectiveStatus == ConstraintStatus.pending
                  ? Colors.amber
                  : effectiveStatus == ConstraintStatus.approved
                      ? Colors.green
                      : Colors.red,
            ),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    noteTitle.isEmpty ? 'ללא הערה' : noteTitle,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                _buildStatusBadge(effectiveStatus),
              ],
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (constraint.repeatType != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'מגבלה קבועה',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.blue[700],
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (constraint.repeatType != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      _buildRecurringTypeText(constraint),
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey[700],
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _buildAdminConstraintDateLine(constraint),
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey[700],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (constraint.startTime != null && constraint.endTime != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        Icon(Icons.access_time,
                            size: 14, color: Colors.grey[600]),
                        const SizedBox(width: 4),
                        Text(
                          'שעות: ${constraint.startTime} עד ${constraint.endTime}',
                          style:
                              TextStyle(fontSize: 12, color: Colors.grey[600]),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit, size: 18, color: Colors.blue),
                  onPressed: () {
                    Logger.action('tap:editConstraint',
                        {'constraintId': constraint.id});
                    _editConstraintOrAvailability(constraint);
                  },
                  tooltip: 'ערוך',
                ),
                IconButton(
                  icon: const Icon(Icons.delete, size: 18, color: Colors.red),
                  onPressed: () {
                    Logger.action('tap:deleteConstraint',
                        {'constraintId': constraint.id});
                    _deleteConstraintOrAvailability(constraint);
                  },
                  tooltip: 'מחק',
                ),
              ],
            ),
            onTap: null,
          ),
          // Status change controls for all constraints
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: effectiveStatus == ConstraintStatus.pending
                  ? Colors.amber[50]
                  : effectiveStatus == ConstraintStatus.approved
                      ? Colors.green[50]
                      : Colors.grey[50],
              border: Border(
                top: BorderSide(
                  color: effectiveStatus == ConstraintStatus.pending
                      ? Colors.amber[200]!
                      : effectiveStatus == ConstraintStatus.approved
                          ? Colors.green[200]!
                          : Colors.grey[200]!,
                ),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                // Right button (first in RTL)
                if (effectiveStatus == ConstraintStatus.pending)
                  // Pending: Right = Accept
                  TextButton.icon(
                    onPressed: () {
                      Logger.action('tap:approveConstraint',
                          {'constraintId': constraint.id});
                      _approveConstraint(constraint.id);
                    },
                    icon: const Icon(Icons.check_circle,
                        color: Colors.green, size: 20),
                    label: const Text('אשר',
                        style: TextStyle(color: Colors.green)),
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.green[50],
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                    ),
                  )
                else if (effectiveStatus == ConstraintStatus.approved)
                  // Approved: Right = Pending
                  TextButton.icon(
                    onPressed: () {
                      Logger.action('tap:setPendingConstraint',
                          {'constraintId': constraint.id});
                      _setPendingConstraint(constraint.id);
                    },
                    icon: const Icon(Icons.hourglass_empty,
                        color: Colors.amber, size: 20),
                    label: const Text('החזר לממתין',
                        style: TextStyle(color: Colors.amber)),
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.amber[50],
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                    ),
                  )
                else // Rejected: Right = Pending
                  TextButton.icon(
                    onPressed: () {
                      Logger.action('tap:setPendingConstraint',
                          {'constraintId': constraint.id});
                      _setPendingConstraint(constraint.id);
                    },
                    icon: const Icon(Icons.hourglass_empty,
                        color: Colors.amber, size: 20),
                    label: const Text('החזר לממתין',
                        style: TextStyle(color: Colors.amber)),
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.amber[50],
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                    ),
                  ),

                const SizedBox(width: 8), // Consistent spacing

                // Left button (last in RTL)
                if (effectiveStatus == ConstraintStatus.pending)
                  // Pending: Left = Reject
                  TextButton.icon(
                    onPressed: () {
                      Logger.action('tap:rejectConstraint',
                          {'constraintId': constraint.id});
                      _rejectConstraint(constraint.id);
                    },
                    icon: const Icon(Icons.cancel, color: Colors.red, size: 20),
                    label:
                        const Text('דחה', style: TextStyle(color: Colors.red)),
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.red[50],
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                    ),
                  )
                else if (effectiveStatus == ConstraintStatus.approved)
                  // Approved: Left = Reject
                  TextButton.icon(
                    onPressed: () {
                      Logger.action('tap:rejectConstraint',
                          {'constraintId': constraint.id});
                      _rejectConstraint(constraint.id);
                    },
                    icon: const Icon(Icons.cancel, color: Colors.red, size: 20),
                    label:
                        const Text('דחה', style: TextStyle(color: Colors.red)),
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.red[50],
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                    ),
                  )
                else // Rejected: Left = Accept
                  TextButton.icon(
                    onPressed: () {
                      Logger.action('tap:approveConstraint',
                          {'constraintId': constraint.id});
                      _approveConstraint(constraint.id);
                    },
                    icon: const Icon(Icons.check_circle,
                        color: Colors.green, size: 20),
                    label: const Text('אשר',
                        style: TextStyle(color: Colors.green)),
                    style: TextButton.styleFrom(
                      backgroundColor: Colors.green[50],
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _extractConstraintDisplayNote(DateConstraint constraint) {
    final raw = (constraint.note ?? '').trim();
    if (raw.isEmpty) return raw;
    const marker = '\nהערה:';
    final markerIndex = raw.indexOf(marker);
    if (markerIndex != -1) {
      return raw.substring(markerIndex + marker.length).trim();
    }
    return raw;
  }

  String _buildRecurringTypeText(DateConstraint constraint) {
    switch (constraint.repeatType) {
      case RepeatType.daily:
        return 'סוג: יומי';
      case RepeatType.weekly:
        return 'סוג: שבועי, כל יום ${_weekdayName(constraint.repeatDay)}';
      case RepeatType.monthly:
        return 'סוג: חודשי, כל ${constraint.repeatDay ?? '?'} לחודש';
      case null:
        return 'סוג: -';
    }
  }

  String _weekdayName(int? weekday) {
    switch (weekday) {
      case 1:
        return 'שני';
      case 2:
        return 'שלישי';
      case 3:
        return 'רביעי';
      case 4:
        return 'חמישי';
      case 5:
        return 'שישי';
      case 6:
        return 'שבת';
      case 7:
        return 'ראשון';
      default:
        return '?';
    }
  }

  String _buildAdminConstraintDateLine(DateConstraint constraint) {
    if (constraint.repeatType != null) {
      if (constraint.repeatEndDate == null) {
        return 'עד תאריך: ?';
      }
      return 'תאריכים: ${_formatDate(constraint.startDate)} עד ${_formatDate(constraint.repeatEndDate!)}';
    }

    if (constraint.endDate == null ||
        _isSameDay(constraint.startDate, constraint.endDate!)) {
      return 'תאריך: ${_formatDate(constraint.startDate)}';
    }
    return 'תאריכים: ${_formatDate(constraint.startDate)} עד ${_formatDate(constraint.endDate!)}';
  }

  Widget _buildStatusBadge(ConstraintStatus status) {
    Color backgroundColor;
    Color textColor;
    String text;

    switch (status) {
      case ConstraintStatus.pending:
        backgroundColor = Colors.orange;
        textColor = Colors.white;
        text = 'ממתין';
        break;
      case ConstraintStatus.approved:
        backgroundColor = Colors.green;
        textColor = Colors.white;
        text = 'אושר';
        break;
      case ConstraintStatus.rejected:
        backgroundColor = Colors.red;
        textColor = Colors.white;
        text = 'נדחה';
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: textColor,
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildAvailabilityCard(DateConstraint availability) {
    return Card(
      color: Colors.green[50],
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.event_available,
                  color: Colors.green[600],
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    availability.endDate != null &&
                            !_isSameDay(
                                availability.startDate, availability.endDate!)
                        ? '${_formatDate(availability.startDate)} - ${_formatDate(availability.endDate!)}'
                        : _formatDate(availability.startDate),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                // Edit and delete buttons for availability
                IconButton(
                  icon: const Icon(Icons.edit, size: 18, color: Colors.blue),
                  onPressed: () {
                    Logger.action('tap:editAvailability',
                        {'constraintId': availability.id});
                    _editConstraintOrAvailability(availability);
                  },
                  tooltip: 'ערוך',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.delete, size: 18, color: Colors.red),
                  onPressed: () {
                    Logger.action('tap:deleteAvailability',
                        {'constraintId': availability.id});
                    _deleteConstraintOrAvailability(availability);
                  },
                  tooltip: 'מחק',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
            if (availability.startTime != null ||
                availability.endTime != null) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(Icons.access_time, size: 14, color: Colors.green[600]),
                  const SizedBox(width: 4),
                  Text(
                    'שעות: ${availability.startTime ?? '---'} - ${availability.endTime ?? '---'}',
                    style: TextStyle(fontSize: 12, color: Colors.green[600]),
                  ),
                ],
              ),
            ],
            if (availability.note != null && availability.note!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.green[100],
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.note,
                      size: 16,
                      color: Colors.green[700],
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        availability.note!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Colors.green[700],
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

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  bool _isSameDay(DateTime date1, DateTime date2) {
    return date1.year == date2.year &&
        date1.month == date2.month &&
        date1.day == date2.day;
  }

  Future<void> _approveConstraint(String constraintId) async {
    if (widget.member == null) return;

    // Find and update the constraint directly in the constraints list
    final constraintIndex =
        _constraints.indexWhere((c) => c.id == constraintId);
    if (constraintIndex != -1) {
      final targetConstraint = _constraints[constraintIndex];
      final events = await loadEventsForConstraintWarnings(context);
      if (!mounted) return;
      final assignedEventIds =
          await loadAssignedEventIdsForMember(context, widget.member!.id);
      if (!mounted) return;

      final shouldProceed = await confirmConstraintOverlapWarning(
        context: context,
        constraint:
            targetConstraint.copyWith(status: ConstraintStatus.approved),
        events: events,
        title: 'אזהרה לפני אישור מגבלה',
        message: 'שים לב: במועדים הללו קיימים אירועים:',
        confirmText: 'אשר בכל זאת',
        showMissingTimeNote: true,
        assignedEventIds: assignedEventIds,
      );

      if (!shouldProceed || !mounted) {
        return;
      }

      _constraints[constraintIndex] = _constraints[constraintIndex].copyWith(
        status: ConstraintStatus.approved,
        wasAutoRejectedFromCalendar:
            false, // Reset auto-rejection flag when approved
      );
      _isDirty = true;
      setState(() {});
    }
  }

  void _rejectConstraint(String constraintId) {
    if (widget.member == null) return;

    // Find and update the constraint directly in the constraints list
    final constraintIndex =
        _constraints.indexWhere((c) => c.id == constraintId);
    if (constraintIndex != -1) {
      _constraints[constraintIndex] = _constraints[constraintIndex].copyWith(
        status: ConstraintStatus.rejected,
        // Note: Don't reset wasAutoRejectedFromCalendar here - manual rejection is different
      );
      _isDirty = true;
      setState(() {});
    }
  }

  void _setPendingConstraint(String constraintId) {
    if (widget.member == null) return;

    // Find and update the constraint directly in the constraints list
    final constraintIndex =
        _constraints.indexWhere((c) => c.id == constraintId);
    if (constraintIndex != -1) {
      _constraints[constraintIndex] = _constraints[constraintIndex].copyWith(
        status: ConstraintStatus.pending,
        wasAutoRejectedFromCalendar:
            false, // Reset auto-rejection flag when set to pending
      );
      _isDirty = true;
      setState(() {});
    }
  }

  bool _isConstraintPast(DateConstraint constraint) {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);

    if (constraint.repeatType != null && constraint.repeatEndDate != null) {
      final repeatEndDate = DateTime(
        constraint.repeatEndDate!.year,
        constraint.repeatEndDate!.month,
        constraint.repeatEndDate!.day,
      );
      return repeatEndDate.isBefore(todayDate);
    }

    if (constraint.endDate != null) {
      final endDate = DateTime(
        constraint.endDate!.year,
        constraint.endDate!.month,
        constraint.endDate!.day,
      );
      return endDate.isBefore(todayDate);
    }

    final startDate = DateTime(
      constraint.startDate.year,
      constraint.startDate.month,
      constraint.startDate.day,
    );
    return startDate.isBefore(todayDate);
  }

  List<Widget> _buildVisibleConstraintsList() {
    final visibleConstraints = _constraints.where((constraint) {
      // Filter by constraint type based on permanent status
      if (_isPermanent && constraint.isAvailability) {
        return false; // Permanent members only see unavailability
      }
      if (!_isPermanent && constraint.isUnavailability) {
        return false; // Non-permanent members only see availability
      }

      // Hide rejected constraints from admin view (they'll have a separate button)
      if (constraint.status == ConstraintStatus.rejected) return false;

      // Filter out past constraints (endDate < today) from admin view
      // These constraints don't need admin inspection
      if (_isConstraintPast(constraint)) return false;

      return true;
    }).toList()
      ..sort((a, b) => a.startDate.compareTo(b.startDate));

    final widgets = <Widget>[];

    // Show "no constraints" message if there are no visible (approved/pending) constraints
    // Even if there are rejected constraints, we show this message
    if (visibleConstraints.isEmpty) {
      widgets.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            _isPermanent ? 'אין מגבלות זמן' : 'אין זמינות',
            style: TextStyle(
              color: Colors.grey,
              fontSize: 16,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    } else {
      // Add visible constraints
      widgets.addAll(visibleConstraints.map((constraint) {
        return _buildConstraintCard(constraint);
      }).toList());
    }

    return widgets;
  }

  /// Open the availability events editor modal
  void _editAvailabilityEvents() async {
    // Real-time events from the shared, self-healing EventBloc. Accept
    // EventsLoaded / EventsEmpty; bail quietly while still loading.
    final eventState = context.read<EventBloc>().state;
    final loadedEvents = eventState is EventsLoaded
        ? eventState.events
        : eventState is EventsEmpty
            ? const <Event>[]
            : null;
    if (loadedEvents == null) return;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final futureEvents = loadedEvents.where((event) {
      if (event.isDeactivated) return false; // on-hold events are hidden
      final eventEndDate =
          DateTime(event.endDate.year, event.endDate.month, event.endDate.day);
      return !eventEndDate.isBefore(today);
    }).toList()
      ..sort((a, b) => a.startDate.compareTo(b.startDate));

    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) => _AdminAvailabilityDialog(
        events: futureEvents,
        initialSelectedEventIds: _availableEventIds,
      ),
    );

    if (result != null) {
      setState(() {
        _availableEventIds = result;
        _isDirty = true;
      });
    }
  }

  /// Format event date range in Hebrew
  String _formatEventDates(Event event) {
    final isSameDay = event.startDate.year == event.endDate.year &&
        event.startDate.month == event.endDate.month &&
        event.startDate.day == event.endDate.day;

    if (isSameDay) {
      return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} ${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)}';
    } else {
      return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} ${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)} - יום ${_getFullHebrewDayName(event.endDate.weekday)} ${event.endDate.day} ב${_getHebrewMonthName(event.endDate.month)}';
    }
  }

  String _formatEventTimes(Event event) {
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

  String _getFullHebrewDayName(int weekday) {
    const days = ['', 'שני', 'שלישי', 'רביעי', 'חמישי', 'שישי', 'שבת', 'ראשון'];
    return days[weekday];
  }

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

  /// Format location for display - remove coordinates
  String _formatLocationForDisplay(String location) {
    if (location.contains('||')) {
      final parts = location.split('||');
      final strippedLocation = parts[0].trim();
      return strippedLocation.isNotEmpty ? strippedLocation : location;
    }
    return location;
  }

  void _showRejectedConstraints(List<DateConstraint> rejectedConstraints) {
    showDialog(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: _RejectedConstraintsDialog(
          teamMemberId: widget.member!.id,
          getEffectiveConstraints: () => _constraints,
          onApproveConstraint: (constraintId) =>
              _approveConstraint(constraintId),
          onRejectConstraint: (constraintId) => _rejectConstraint(constraintId),
          onSetPendingConstraint: (constraintId) =>
              _setPendingConstraint(constraintId),
          onDeleteConstraint: (constraintId) {
            setState(() {
              _constraints.removeWhere((c) => c.id == constraintId);
              _isDirty = true;
            });
          },
          onEditConstraint: (constraintId, updatedConstraint) {
            final index = _constraints.indexWhere((c) => c.id == constraintId);
            if (index != -1) {
              setState(() {
                _constraints[index] = updatedConstraint;
                _isDirty = true;
              });
            }
          },
        ),
      ),
    );
  }

  void _showBirthdayPickerDialog() async {
    final result = await showDialog<Map<String, int?>>(
      context: context,
      builder: (dialogContext) => _BirthdayPickerDialog(
        initialDay: _birthdayDay,
        initialMonth: _birthdayMonth,
        initialYear: _birthdayYear,
        maxYear: _maxBirthdayYear,
        minYear: _minBirthdayYear,
        hebrewMonths: _hebrewMonths,
      ),
    );

    if (result != null) {
      setState(() {
        _birthdayDay = result['day'];
        _birthdayMonth = result['month'];
        _birthdayYear = result['year'];
        _isDirty = true;
        _updateBirthdayController();
      });
    }
  }

  void _showVehicleInfoDialog() async {
    final result = await showDialog<VehicleInfo?>(
      context: context,
      builder: (dialogContext) => _VehicleInfoDialog(
        initialVehicleInfo: _vehicleInfo,
      ),
    );

    if (result != null || (result == null && _vehicleInfo != null)) {
      setState(() {
        _vehicleInfo = result;
        _isDirty = true;
        _updateVehicleInfoController();
      });
    }
  }

  /// Add a new constraint or availability for admin
  void _addConstraintOrAvailability() async {
    DateConstraint? result;
    if (!_isPermanent) {
      result = await showDialog<DateConstraint>(
        context: context,
        builder: (context) => _AdminConstraintDialog(
          isPermanent: _isPermanent,
        ),
      );
    } else {
      final selectedType = await showDialog<_AdminConstraintCreateType>(
        context: context,
        builder: (context) => const _AdminConstraintTypeChoiceDialog(),
      );

      if (!mounted || selectedType == null) return;

      if (selectedType == _AdminConstraintCreateType.oneTime) {
        result = await showDialog<DateConstraint>(
          context: context,
          builder: (context) => _AdminConstraintDialog(
            isPermanent: _isPermanent,
          ),
        );
      } else {
        result = await showDialog<DateConstraint>(
          context: context,
          builder: (context) => const _AdminRepeatingConstraintDialog(),
        );
      }
    }

    if (result != null) {
      final newConstraint = result;
      setState(() {
        _constraints.add(newConstraint);
        _isDirty = true;
      });
    }
  }

  /// Edit an existing constraint or availability for admin
  void _editConstraintOrAvailability(DateConstraint constraint) async {
    if (constraint.repeatType != null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Directionality(
              textDirection: TextDirection.rtl,
              child: Text(
                  'עריכת מגבלה קבועה עדיין לא זמינה. אפשר למחוק וליצור מחדש.'),
            ),
          ),
        );
      return;
    }

    final result = await showDialog<DateConstraint>(
      context: context,
      builder: (context) => _AdminConstraintDialog(
        constraint: constraint,
        isPermanent: _isPermanent,
      ),
    );

    if (result != null) {
      final index = _constraints.indexWhere((c) => c.id == constraint.id);
      if (index != -1) {
        setState(() {
          _constraints[index] = result;
          _isDirty = true;
        });
      }
    }
  }

  /// Delete a constraint or availability for admin
  void _deleteConstraintOrAvailability(DateConstraint constraint) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(_isPermanent ? 'מחיקת מגבלה' : 'מחיקת זמינות'),
          content: Text(_isPermanent
              ? 'האם את/ה בטוח/ה שברצונך למחוק את המגבלה הזו?'
              : 'האם את/ה בטוח/ה שברצונך למחוק זמינות זו?'),
          actions: [
            TextButton(
              onPressed: () {
                Logger.action('tap:cancel:deleteConstraint',
                    {'constraintId': constraint.id});
                Navigator.of(context).pop(false);
              },
              child: const Text('ביטול'),
            ),
            TextButton(
              onPressed: () {
                Logger.action('tap:confirmDeleteConstraint',
                    {'constraintId': constraint.id});
                Navigator.of(context).pop(true);
              },
              style: TextButton.styleFrom(foregroundColor: Colors.red),
              child: const Text('מחק'),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      setState(() {
        _constraints.removeWhere((c) => c.id == constraint.id);
        _isDirty = true;
      });
    }
  }
}

// Constraint Dialog Widget
class _ConstraintDialog extends StatefulWidget {
  final DateConstraint? constraint;

  const _ConstraintDialog({this.constraint});

  @override
  State<_ConstraintDialog> createState() => _ConstraintDialogState();
}

class _ConstraintDialogState extends State<_ConstraintDialog> {
  DateTime? _startDate;
  DateTime? _endDate;
  final TextEditingController _noteController = TextEditingController();
  late final FocusNode _noteFocusNode;

  @override
  void initState() {
    super.initState();
    _noteFocusNode = createRtlCursorFixedFocusNode(_noteController);
    if (widget.constraint != null) {
      _startDate = widget.constraint!.startDate;
      _endDate = widget.constraint!.endDate;
      _noteController.text = widget.constraint!.note ?? '';
    }
  }

  @override
  void dispose() {
    _noteController.dispose();
    _noteFocusNode.dispose();
    super.dispose();
  }

  Future<void> _pickDates() async {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final result = await showDialog<Map<String, DateTime?>>(
      context: context,
      builder: (context) => DualCalendarDatePicker(
        isSingleDate: false,
        initialStartDate: _startDate,
        initialEndDate: _endDate,
        minDate: todayDate, // Prevent selecting dates before today
        title: 'בחר תאריכי מגבלה',
      ),
    );

    if (result != null) {
      final selectedStartDate = result['startDate'];
      final selectedEndDate = result['endDate'];

      // Check if only start date was selected
      if (selectedStartDate != null && selectedEndDate == null) {
        // Show confirmation dialog for single-day constraint
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              title: const Text('אישור מגבלה ליום בודד'),
              content: Text(
                'האם זו מגבלה ליום בודד (${_formatDate(selectedStartDate!)})?',
              ),
              actions: [
                TextButton(
                  child: const Text('ביטול'),
                  onPressed: () {
                    Logger.action('tap:cancel:singleDayConstraint');
                    Navigator.of(dialogContext).pop(false);
                  },
                ),
                ElevatedButton(
                  child: const Text('כן, מגבלה ליום בודד'),
                  onPressed: () {
                    Logger.action('tap:confirmSingleDayConstraint');
                    Navigator.of(dialogContext).pop(true);
                  },
                ),
              ],
            ),
          ),
        );

        if (confirmed == true) {
          setState(() {
            _startDate = selectedStartDate;
            _endDate = null; // Single day constraint
          });
        }
      } else if (selectedStartDate != null && selectedEndDate != null) {
        // Check if start and end dates are the same
        final isSameDate = selectedStartDate.year == selectedEndDate.year &&
            selectedStartDate.month == selectedEndDate.month &&
            selectedStartDate.day == selectedEndDate.day;

        setState(() {
          _startDate = selectedStartDate;
          // Automatically convert to single day if same date selected
          _endDate = isSameDate ? null : selectedEndDate;
        });
      }
    }
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text(widget.constraint == null ? 'הוספת מגבלה' : 'עריכת מגבלה'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Date selection button
              OutlinedButton.icon(
                onPressed: () {
                  Logger.action('open:constraintDatePicker');
                  _pickDates();
                },
                icon: const Icon(Icons.calendar_month),
                label: Text(
                  _startDate == null
                      ? 'בחר תאריכים'
                      : _endDate != null
                          ? '${_formatDate(_startDate!)} - ${_formatDate(_endDate!)}'
                          : _formatDate(_startDate!),
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.all(16),
                  alignment: Alignment.centerRight,
                ),
              ),

              if (_startDate != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextButton.icon(
                    onPressed: () {
                      Logger.action('tap:clearConstraintDates');
                      setState(() {
                        _startDate = null;
                        _endDate = null;
                      });
                    },
                    icon: const Icon(Icons.clear, size: 16),
                    label: const Text('נקה'),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.red,
                    ),
                  ),
                ),

              // Note text field
              const SizedBox(height: 16),
              AppTextField(
                controller: _noteController,
                focusNode: _noteFocusNode,
                decoration: const InputDecoration(
                  labelText: 'הערה',
                  hintText: 'הוסף הערה למגבלה',
                  prefixIcon: Icon(Icons.note),
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
                maxLines: 3,
                minLines: 1,
                textDirection: TextDirection.rtl,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Logger.action('tap:cancel:constraintDialog');
              Navigator.pop(context);
            },
            child: const Text(AppStrings.cancel),
          ),
          ElevatedButton(
            onPressed: _startDate == null
                ? null
                : () {
                    Logger.action('tap:saveConstraintDialog');
                    final noteText = _noteController.text.trim();
                    Navigator.pop(
                      context,
                      DateConstraint(
                        id: widget.constraint?.id ??
                            const Uuid()
                                .v4(), // Use existing ID or generate new one
                        startDate: _startDate!,
                        endDate: _endDate,
                        note: noteText.isEmpty ? null : noteText,
                        status: widget.constraint?.status ??
                            ConstraintStatus
                                .approved, // Use existing status or default to approved
                        constraintType: widget.constraint?.constraintType ??
                            ConstraintType
                                .unavailability, // Use existing type or default to unavailability
                        repeatType: widget.constraint?.repeatType,
                        repeatDay: widget.constraint?.repeatDay,
                        repeatEndDate: widget.constraint?.repeatEndDate,
                      ),
                    );
                  },
            child: Text(widget.constraint == null ? 'הוספה' : 'שמור'),
          ),
        ],
      ),
    );
  }
}

enum _AdminConstraintCreateType { oneTime, recurring }

class _AdminConstraintTypeChoiceDialog extends StatelessWidget {
  const _AdminConstraintTypeChoiceDialog();

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('על איזו מגבלה מדובר?'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildOption(
                context: context,
                title: 'מגבלה חד פעמית',
                icon: Icons.event_busy,
                onTap: () {
                  Logger.action('select:constraintType',
                      {'constraintType': 'oneTime'});
                  Navigator.of(context).pop(_AdminConstraintCreateType.oneTime);
                },
              ),
              const SizedBox(height: 10),
              _buildOption(
                context: context,
                title: 'מגבלה קבועה',
                icon: Icons.repeat,
                onTap: () {
                  Logger.action('select:constraintType',
                      {'constraintType': 'recurring'});
                  Navigator.of(context)
                      .pop(_AdminConstraintCreateType.recurring);
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Logger.action('tap:cancel:constraintTypeChoice');
              Navigator.of(context).pop();
            },
            child: const Text('ביטול'),
          ),
        ],
      ),
    );
  }

  Widget _buildOption({
    required BuildContext context,
    required String title,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.shade300),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(icon, color: Theme.of(context).primaryColor),
            const SizedBox(width: 10),
            Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

class _AdminRepeatingConstraintDialog extends StatefulWidget {
  const _AdminRepeatingConstraintDialog();

  @override
  State<_AdminRepeatingConstraintDialog> createState() =>
      _AdminRepeatingConstraintDialogState();
}

class _AdminRepeatingConstraintDialogState
    extends State<_AdminRepeatingConstraintDialog> {
  RepeatType _repeatType = RepeatType.daily;
  int? _weeklyDay;
  int? _monthlyDay;
  DateTime? _repeatStartDate;
  DateTime? _repeatEndDate;
  final TextEditingController _startTimeController = TextEditingController();
  final TextEditingController _endTimeController = TextEditingController();
  final TextEditingController _noteController = TextEditingController();
  List<Event> _events = [];

  static const List<Map<String, dynamic>> _weeklyOptions = [
    {'label': 'ראשון', 'weekday': 7},
    {'label': 'שני', 'weekday': 1},
    {'label': 'שלישי', 'weekday': 2},
    {'label': 'רביעי', 'weekday': 3},
    {'label': 'חמישי', 'weekday': 4},
    {'label': 'שישי', 'weekday': 5},
    {'label': 'שבת', 'weekday': 6},
  ];

  @override
  void initState() {
    super.initState();
    _initializeEvents();
  }

  @override
  void dispose() {
    _startTimeController.dispose();
    _endTimeController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _initializeEvents() async {
    final events = await loadEventsForConstraintWarnings(context);
    if (!mounted) return;
    setState(() {
      _events = events;
    });
  }

  int? get _selectedRepeatDay {
    switch (_repeatType) {
      case RepeatType.daily:
        return null;
      case RepeatType.weekly:
        return _weeklyDay;
      case RepeatType.monthly:
        return _monthlyDay;
    }
  }

  bool get _canSubmit {
    if (_repeatEndDate == null) return false;
    if (_repeatStartDate != null &&
        _repeatEndDate!.isBefore(_repeatStartDate!)) {
      return false;
    }
    if (_repeatType == RepeatType.weekly && _weeklyDay == null) return false;
    if (_repeatType == RepeatType.monthly && _monthlyDay == null) return false;
    if (_noteController.text.trim().isEmpty) return false;

    final hasStart = _startTimeController.text.isNotEmpty;
    final hasEnd = _endTimeController.text.isNotEmpty;
    if (hasStart != hasEnd) return false;
    if (hasStart &&
        !TimeRangeUtils.isValidTimeRange(
            _startTimeController.text, _endTimeController.text)) {
      return false;
    }
    return true;
  }

  Future<void> _showTimePickerFor(TextEditingController controller) async {
    final now = DateTime.now();
    DateTime initialTime = now;
    if (controller.text.isNotEmpty) {
      final parts = controller.text.split(':');
      if (parts.length == 2) {
        final hour = int.tryParse(parts[0]);
        final minute = int.tryParse(parts[1]);
        if (hour != null && minute != null) {
          initialTime = DateTime(now.year, now.month, now.day, hour, minute);
        }
      }
    }

    DateTime selectedTime = initialTime;
    final result = await showDialog<DateTime>(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: SizedBox(
          width: 280,
          height: 220,
          child: Column(
            children: [
              Expanded(
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.time,
                  initialDateTime: initialTime,
                  use24hFormat: true,
                  onDateTimeChanged: (DateTime newTime) =>
                      selectedTime = newTime,
                ),
              ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  textDirection: TextDirection.rtl,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: () {
                        Logger.action('tap:cancel:timePicker');
                        Navigator.of(context).pop();
                      },
                      child: const Text('ביטול'),
                    ),
                    TextButton(
                      onPressed: () {
                        Logger.action('tap:confirm:timePicker');
                        Navigator.of(context).pop(selectedTime);
                      },
                      child: const Text('אישור'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (result != null) {
      setState(() {
        controller.text =
            '${result.hour.toString().padLeft(2, '0')}:${result.minute.toString().padLeft(2, '0')}';
      });
    }
  }

  Future<void> _selectRepeatStartDate() async {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final result = await showDialog<Map<String, DateTime?>>(
      context: context,
      builder: (context) => DualCalendarDatePicker(
        isSingleDate: true,
        initialStartDate: _repeatStartDate,
        title: 'בחר תאריך התחלה',
        minDate: todayDate,
      ),
    );
    if (result != null && result['startDate'] != null) {
      setState(() => _repeatStartDate = result['startDate']);
    }
  }

  Future<void> _selectRepeatEndDate() async {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final result = await showDialog<Map<String, DateTime?>>(
      context: context,
      builder: (context) => DualCalendarDatePicker(
        isSingleDate: true,
        initialStartDate: _repeatEndDate,
        title: 'בחר תאריך סיום',
        minDate: todayDate,
      ),
    );
    if (result != null && result['startDate'] != null) {
      setState(() => _repeatEndDate = result['startDate']);
    }
  }

  DateConstraint _buildDraftConstraint() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final startDate = _repeatStartDate ?? today;
    return DateConstraint(
      id: const Uuid().v4(),
      startDate: startDate,
      endDate: startDate,
      note: _noteController.text.trim(),
      status: ConstraintStatus.approved,
      constraintType: ConstraintType.unavailability,
      repeatType: _repeatType,
      repeatDay: _selectedRepeatDay,
      repeatEndDate: _repeatEndDate,
      startTime: _startTimeController.text.isNotEmpty
          ? _startTimeController.text
          : null,
      endTime:
          _endTimeController.text.isNotEmpty ? _endTimeController.text : null,
    );
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('הוספת מגבלה קבועה'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ToggleButtons(
                  isSelected: [
                    _repeatType == RepeatType.daily,
                    _repeatType == RepeatType.weekly,
                    _repeatType == RepeatType.monthly,
                  ],
                  onPressed: (index) {
                    Logger.action('select:repeatType',
                        {'repeatType': RepeatType.values[index].name});
                    setState(() => _repeatType = RepeatType.values[index]);
                  },
                  constraints:
                      const BoxConstraints(minHeight: 38, minWidth: 90),
                  children: const [
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: Text('יומי'),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: Text('שבועי'),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: Text('חודשי'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_repeatType == RepeatType.weekly) ...[
                  const Text('בחר יום בשבוע:'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _weeklyOptions.map((option) {
                      final weekday = option['weekday'] as int;
                      final selected = _weeklyDay == weekday;
                      return ChoiceChip(
                        label: Text(option['label'] as String),
                        selected: selected,
                        onSelected: (_) {
                          Logger.action('select:weeklyDay', {
                            'weekday': selected ? null : weekday,
                          });
                          setState(
                              () => _weeklyDay = selected ? null : weekday);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                ],
                if (_repeatType == RepeatType.monthly) ...[
                  const Text('בחר יום בחודש:'),
                  const SizedBox(height: 8),
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: 31,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 7,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                      mainAxisExtent: 34,
                    ),
                    itemBuilder: (context, index) {
                      final day = index + 1;
                      final selected = _monthlyDay == day;
                      return InkWell(
                        onTap: () {
                          Logger.action('select:monthlyDay', {
                            'day': selected ? null : day,
                          });
                          setState(() {
                            _monthlyDay = selected ? null : day;
                          });
                        },
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: selected
                                ? Theme.of(context).primaryColor
                                : Colors.transparent,
                            border: Border.all(color: Colors.grey.shade300),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$day',
                            style: TextStyle(
                              color: selected ? Colors.white : Colors.black,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                ],
                const Text('טווח שעות (אופציונלי):'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _startTimeController,
                        readOnly: true,
                        onTap: () {
                          Logger.action('open:timePicker', {'field': 'start'});
                          _showTimePickerFor(_startTimeController);
                        },
                        decoration: const InputDecoration(
                          labelText: 'שעת התחלה',
                          hintText: 'למשל 09:00',
                          prefixIcon: Icon(Icons.access_time),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextFormField(
                        controller: _endTimeController,
                        readOnly: true,
                        onTap: () {
                          Logger.action('open:timePicker', {'field': 'end'});
                          _showTimePickerFor(_endTimeController);
                        },
                        decoration: const InputDecoration(
                          labelText: 'שעת סיום',
                          hintText: 'למשל 17:00',
                          prefixIcon: Icon(Icons.access_time),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text('סיבה (חובה):'),
                const SizedBox(height: 8),
                AppTextField(
                  controller: _noteController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    hintText: 'יש להזין סיבה למגבלה...',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 16),
                const Text('תאריך התחלה (לא חובה):'),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () {
                    Logger.action('open:repeatStartDatePicker');
                    _selectRepeatStartDate();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.play_arrow),
                        const SizedBox(width: 8),
                        Text(
                          _repeatStartDate == null
                              ? 'התחל מיידית (ברירת מחדל)'
                              : _formatDate(_repeatStartDate!),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text('תאריך סיום (חובה):'),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () {
                    Logger.action('open:repeatEndDatePicker');
                    _selectRepeatEndDate();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.event_available),
                        const SizedBox(width: 8),
                        Text(
                          _repeatEndDate == null
                              ? 'בחר תאריך סיום'
                              : _formatDate(_repeatEndDate!),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Logger.action('tap:cancel:repeatingConstraint');
              Navigator.of(context).pop();
            },
            child: const Text('ביטול'),
          ),
          ElevatedButton(
            onPressed: !_canSubmit
                ? null
                : () async {
                    Logger.action('tap:addRepeatingConstraint');
                    final draft = _buildDraftConstraint();
                    final shouldProceed = await confirmConstraintOverlapWarning(
                      context: context,
                      constraint: draft,
                      events: _events,
                      title: 'אזהרה - קיימים אירועים בתאריכים אלה',
                      message: 'שים/י לב: בתבנית שבחרת קיימים אירועים:',
                      confirmText: 'המשך',
                    );
                    if (!shouldProceed || !mounted) return;
                    Navigator.of(context).pop(draft);
                  },
            child: const Text('הוסף'),
          ),
        ],
      ),
    );
  }
}

// Admin Constraint/Availability Dialog Widget
class _AdminConstraintDialog extends StatefulWidget {
  final DateConstraint? constraint;
  final bool
      isPermanent; // true = constraint (permanent member), false = availability (non-permanent)

  const _AdminConstraintDialog({
    this.constraint,
    required this.isPermanent,
  });

  @override
  State<_AdminConstraintDialog> createState() => _AdminConstraintDialogState();
}

class _AdminConstraintDialogState extends State<_AdminConstraintDialog> {
  DateTime? _startDate;
  DateTime? _endDate;
  List<Event> _events = [];
  final TextEditingController _noteController = TextEditingController();
  final TextEditingController _startTimeController = TextEditingController();
  final TextEditingController _endTimeController = TextEditingController();
  late final FocusNode _noteFocusNode;
  bool _canSubmit = false;

  @override
  void initState() {
    super.initState();
    _noteFocusNode = createRtlCursorFixedFocusNode(_noteController);
    if (widget.constraint != null) {
      _startDate = widget.constraint!.startDate;
      _endDate = widget.constraint!.endDate;
      _noteController.text = widget.constraint!.note ?? '';
      _startTimeController.text = widget.constraint!.startTime ?? '';
      _endTimeController.text = widget.constraint!.endTime ?? '';
    }
    _noteController.addListener(_updateCanSubmit);
    _startTimeController.addListener(_updateCanSubmit);
    _endTimeController.addListener(_updateCanSubmit);
    _initializeEvents();
  }

  @override
  void dispose() {
    _noteController.removeListener(_updateCanSubmit);
    _noteController.dispose();
    _noteFocusNode.dispose();
    _startTimeController.removeListener(_updateCanSubmit);
    _startTimeController.dispose();
    _endTimeController.removeListener(_updateCanSubmit);
    _endTimeController.dispose();
    super.dispose();
  }

  void _updateCanSubmit() {
    setState(() {
      // For permanent members (constraints), note is required
      // For non-permanent members (availability), note is optional
      bool dateValid;
      if (widget.isPermanent) {
        dateValid =
            _startDate != null && _noteController.text.trim().isNotEmpty;
      } else {
        dateValid = _startDate != null;
      }

      // Validate time range:
      // - If one time is set, the other must be set too
      // - If both are set on a single day, start must be before end
      //   (over several days the end time falls on the last day)
      bool timeValid = true;
      final hasStart = _startTimeController.text.isNotEmpty;
      final hasEnd = _endTimeController.text.isNotEmpty;
      if (hasStart != hasEnd) {
        timeValid = false; // One set but not the other
      } else if (hasStart && hasEnd) {
        timeValid = TimeRangeUtils.isValidConstraintTimeRange(
          _startTimeController.text,
          _endTimeController.text,
          spansMultipleDays:
              TimeRangeUtils.spansMultipleDays(_startDate, _endDate),
        );
      }

      _canSubmit = dateValid && timeValid;
    });
  }

  Future<void> _initializeEvents() async {
    final events = await loadEventsForConstraintWarnings(context);
    if (!mounted) return;
    setState(() {
      _events = events;
    });
  }

  bool _isEditingDateOrTime() {
    if (widget.constraint == null) return true;

    final existing = widget.constraint!;
    final startDateChanged = !_isSameDay(_startDate!, existing.startDate);
    final endDateChanged = (_endDate == null) != (existing.endDate == null) ||
        (_endDate != null &&
            existing.endDate != null &&
            !_isSameDay(_endDate!, existing.endDate!));
    final startTimeChanged =
        _startTimeController.text != (existing.startTime ?? '');
    final endTimeChanged = _endTimeController.text != (existing.endTime ?? '');

    return startDateChanged ||
        endDateChanged ||
        startTimeChanged ||
        endTimeChanged;
  }

  DateConstraint _buildDraftConstraint() {
    return DateConstraint(
      id: widget.constraint?.id ?? const Uuid().v4(),
      startDate: _startDate!,
      endDate: _endDate != null && !_isSameDay(_startDate!, _endDate!)
          ? _endDate
          : null,
      note: _noteController.text.trim().isEmpty
          ? null
          : _noteController.text.trim(),
      // Preserve status when editing; only new admin-created constraints are auto-approved.
      status: widget.constraint?.status ?? ConstraintStatus.approved,
      constraintType: widget.isPermanent
          ? ConstraintType.unavailability
          : ConstraintType.availability,
      wasAutoRejectedFromCalendar:
          widget.constraint?.wasAutoRejectedFromCalendar ?? false,
      startTime: _startTimeController.text.isNotEmpty
          ? _startTimeController.text
          : null,
      endTime:
          _endTimeController.text.isNotEmpty ? _endTimeController.text : null,
      repeatType: widget.constraint?.repeatType,
      repeatDay: widget.constraint?.repeatDay,
      repeatEndDate: widget.constraint?.repeatEndDate,
    );
  }

  /// Show time picker (Cupertino style)
  Future<void> _showTimePickerFor(TextEditingController controller) async {
    final now = DateTime.now();
    DateTime initialTime = now;
    if (controller.text.isNotEmpty) {
      final parts = controller.text.split(':');
      if (parts.length == 2) {
        final hour = int.tryParse(parts[0]);
        final minute = int.tryParse(parts[1]);
        if (hour != null && minute != null) {
          initialTime = DateTime(now.year, now.month, now.day, hour, minute);
        }
      }
    }

    DateTime selectedTime = initialTime;

    final result = await showDialog<DateTime>(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: SizedBox(
          width: 280,
          height: 220,
          child: Column(
            children: [
              Expanded(
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.time,
                  initialDateTime: initialTime,
                  use24hFormat: true,
                  onDateTimeChanged: (DateTime newTime) {
                    selectedTime = newTime;
                  },
                ),
              ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  textDirection: TextDirection.rtl,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      child: const Text('ביטול'),
                      onPressed: () {
                        Logger.action('tap:cancel:timePicker');
                        Navigator.of(context).pop();
                      },
                    ),
                    TextButton(
                      child: const Text('אישור'),
                      onPressed: () {
                        Logger.action('tap:confirm:timePicker');
                        Navigator.of(context).pop(selectedTime);
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (result != null) {
      setState(() {
        controller.text =
            '${result.hour.toString().padLeft(2, '0')}:${result.minute.toString().padLeft(2, '0')}';
      });
    }
  }

  Future<void> _pickDates() async {
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    final highlightedDates =
        widget.isPermanent ? getAllEventDates(_events) : <DateTime>{};

    final result = await showDialog<Map<String, DateTime?>>(
      context: context,
      builder: (context) => DualCalendarDatePicker(
        isSingleDate: false,
        initialStartDate: _startDate,
        initialEndDate: _endDate,
        title: widget.isPermanent ? 'בחר תאריכי מגבלה' : 'בחר תאריכי זמינות',
        minDate: todayDate, // Prevent selecting dates before today
        highlightedDates: highlightedDates,
      ),
    );

    if (result != null) {
      final selectedStartDate = result['startDate'];
      final selectedEndDate = result['endDate'];

      setState(() {
        _startDate = selectedStartDate;
        // If only start date selected, set end date to start date (single day)
        _endDate = selectedEndDate ?? selectedStartDate;
      });
      _updateCanSubmit();
    }
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text(
          widget.constraint == null
              ? (widget.isPermanent ? 'הוספת מגבלה' : 'הוספת זמינות')
              : (widget.isPermanent ? 'עריכת מגבלה' : 'עריכת זמינות'),
          textAlign: TextAlign.right,
        ),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('תאריכים:'),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () {
                    Logger.action('open:adminConstraintDatePicker',
                        {'isPermanent': widget.isPermanent});
                    _pickDates();
                  },
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.calendar_today),
                        const SizedBox(width: 8),
                        Text(
                          _startDate != null
                              ? (_endDate != null &&
                                      !_isSameDay(_startDate!, _endDate!)
                                  ? '${_formatDate(_startDate!)} - ${_formatDate(_endDate!)}'
                                  : _formatDate(_startDate!))
                              : 'בחר תאריכים',
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text('טווח שעות (אופציונלי):'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _startTimeController,
                        readOnly: true,
                        onTap: () {
                          Logger.action('open:timePicker', {'field': 'start'});
                          _showTimePickerFor(_startTimeController);
                        },
                        decoration: InputDecoration(
                          labelText: 'שעת התחלה',
                          helperText: TimeRangeUtils.spansMultipleDays(_startDate, _endDate)
                              ? 'ביום הראשון'
                              : null,
                          hintText: 'לדוגמה: 09:00',
                          prefixIcon: const Icon(Icons.access_time),
                          border: const OutlineInputBorder(),
                          suffixIcon: _startTimeController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear,
                                      color: Colors.grey),
                                  onPressed: () {
                                    Logger.action('tap:clearTime',
                                        {'field': 'start'});
                                    setState(() {
                                      _startTimeController.clear();
                                    });
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextFormField(
                        controller: _endTimeController,
                        readOnly: true,
                        onTap: () {
                          Logger.action('open:timePicker', {'field': 'end'});
                          _showTimePickerFor(_endTimeController);
                        },
                        decoration: InputDecoration(
                          labelText: 'שעת סיום',
                          helperText: TimeRangeUtils.spansMultipleDays(_startDate, _endDate)
                              ? 'ביום האחרון'
                              : null,
                          hintText: 'לדוגמה: 17:00',
                          prefixIcon: const Icon(Icons.access_time),
                          border: const OutlineInputBorder(),
                          suffixIcon: _endTimeController.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear,
                                      color: Colors.grey),
                                  onPressed: () {
                                    Logger.action('tap:clearTime',
                                        {'field': 'end'});
                                    setState(() {
                                      _endTimeController.clear();
                                    });
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
                // Validation warnings
                if (_startTimeController.text.isNotEmpty !=
                    _endTimeController.text.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'יש להזין גם שעת התחלה וגם שעת סיום',
                      style: TextStyle(color: Colors.red[700], fontSize: 12),
                    ),
                  ),
                if (_startTimeController.text.isNotEmpty &&
                    _endTimeController.text.isNotEmpty &&
                    !TimeRangeUtils.isValidConstraintTimeRange(
                      _startTimeController.text,
                      _endTimeController.text,
                      spansMultipleDays:
                          TimeRangeUtils.spansMultipleDays(_startDate, _endDate),
                    ))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'שעת סיום חייבת להיות אחרי שעת התחלה',
                      style: TextStyle(color: Colors.red[700], fontSize: 12),
                    ),
                  ),
                const SizedBox(height: 16),
                Text(
                  widget.isPermanent ? 'סיבה (חובה):' : 'הערה (אופציונלי):',
                ),
                const SizedBox(height: 8),
                AppTextField(
                  controller: _noteController,
                  focusNode: _noteFocusNode,
                  textAlign: TextAlign.right,
                  decoration: InputDecoration(
                    hintText: widget.isPermanent
                        ? 'יש להזין סיבה למגבלה...'
                        : 'פרטים נוספים על הזמינות...',
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 16),
                    hintStyle: TextStyle(
                      color: Colors.grey[600],
                      height: 1.5,
                    ),
                    hintTextDirection: TextDirection.rtl,
                  ),
                  maxLines: 3,
                  minLines: 3,
                  style: const TextStyle(height: 1.5),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Logger.action('tap:cancel:adminConstraintDialog',
                  {'isPermanent': widget.isPermanent});
              Navigator.of(context).pop();
            },
            child: const Text('ביטול'),
          ),
          ElevatedButton(
            onPressed: _canSubmit
                ? () async {
                    Logger.action('tap:saveAdminConstraintDialog', {
                      'isPermanent': widget.isPermanent,
                      'mode': widget.constraint == null ? 'create' : 'edit',
                    });
                    final draftConstraint = _buildDraftConstraint();

                    if (widget.isPermanent && _isEditingDateOrTime()) {
                      final shouldProceed =
                          await confirmConstraintOverlapWarning(
                        context: context,
                        constraint: draftConstraint,
                        events: _events,
                        title: 'אזהרה - קיימים אירועים בתאריכים אלה',
                        message: 'שים לב: בטווח התאריכים שבחרת קיימים אירועים:',
                        confirmText: 'המשך',
                      );
                      if (!shouldProceed || !context.mounted) {
                        return;
                      }
                    }

                    Navigator.of(context).pop(draftConstraint);
                  }
                : null,
            child: Text(widget.constraint == null ? 'הוספה' : 'שמור שינויים'),
          ),
        ],
      ),
    );
  }

  bool _isSameDay(DateTime date1, DateTime date2) {
    return date1.year == date2.year &&
        date1.month == date2.month &&
        date1.day == date2.day;
  }
}

// Admin dialog for editing event-based availability of a non-permanent member
class _AdminAvailabilityDialog extends StatefulWidget {
  final List<Event> events;
  final List<String> initialSelectedEventIds;

  const _AdminAvailabilityDialog({
    super.key,
    required this.events,
    required this.initialSelectedEventIds,
  });

  @override
  State<_AdminAvailabilityDialog> createState() =>
      _AdminAvailabilityDialogState();
}

class _AdminAvailabilityDialogState extends State<_AdminAvailabilityDialog> {
  late Set<String> _selectedEventIds;

  // Ephemeral search + category filter over the events list.
  String _searchQuery = '';
  Set<String> _selectedCategoryIds = <String>{};

  @override
  void initState() {
    super.initState();
    _selectedEventIds = Set.from(widget.initialSelectedEventIds);
  }

  void _toggleEvent(String eventId) {
    setState(() {
      if (_selectedEventIds.contains(eventId)) {
        _selectedEventIds.remove(eventId);
      } else {
        _selectedEventIds.add(eventId);
      }
    });
  }

  /// Feature 1b: pick a date range and union every event in that range into the
  /// dialog's selection. The change is persisted via the member modal's existing
  /// staged save path (this dialog only returns the selected IDs).
  Future<void> _pickDateRange() async {
    if (widget.events.isEmpty) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final result = await showDialog<Map<String, DateTime?>>(
      context: context,
      builder: (_) => DualCalendarDatePicker(
        isSingleDate: false,
        title: 'בחירת זמינות לפי טווח תאריכים',
        minDate: today,
        highlightedDates: eventCoverageDays(widget.events),
      ),
    );
    if (result == null || result['startDate'] == null) return;

    final start = result['startDate']!;
    final end = result['endDate'] ?? start;
    final idsInRange = eventIdsInDateRange(widget.events, start, end);
    Logger.action(
        'tap:availabilityDateRangeUnion', {'count': idsInRange.length});
    if (!mounted) return;
    if (idsInRange.isNotEmpty) {
      setState(() => _selectedEventIds.addAll(idsInRange));
    }
  }

  /// Group events by month
  Map<String, List<Event>> _groupEventsByMonth(List<Event> events) {
    final grouped = <String, List<Event>>{};
    for (final event in events) {
      final monthKey = _getHebrewMonthYear(event.startDate);
      grouped.putIfAbsent(monthKey, () => []).add(event);
    }
    return grouped;
  }

  String _getHebrewMonthYear(DateTime date) {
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
    return '${months[date.month]} ${date.year}';
  }

  String _formatEventDates(Event event) {
    final isSameDay = event.startDate.year == event.endDate.year &&
        event.startDate.month == event.endDate.month &&
        event.startDate.day == event.endDate.day;

    if (isSameDay) {
      return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} ${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)}';
    } else {
      return 'יום ${_getFullHebrewDayName(event.startDate.weekday)} ${event.startDate.day} ב${_getHebrewMonthName(event.startDate.month)} - יום ${_getFullHebrewDayName(event.endDate.weekday)} ${event.endDate.day} ב${_getHebrewMonthName(event.endDate.month)}';
    }
  }

  String _formatEventTimes(Event event) {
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

  String _getFullHebrewDayName(int weekday) {
    const days = ['', 'שני', 'שלישי', 'רביעי', 'חמישי', 'שישי', 'שבת', 'ראשון'];
    return days[weekday];
  }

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

  String _formatLocationForDisplay(String location) {
    if (location.contains('||')) {
      final parts = location.split('||');
      final strippedLocation = parts[0].trim();
      return strippedLocation.isNotEmpty ? strippedLocation : location;
    }
    return location;
  }

  @override
  Widget build(BuildContext context) {
    final filteredEvents = filterEventsBySearchAndCategory(
      widget.events,
      query: _searchQuery,
      categoryIds: _selectedCategoryIds,
    );
    final filteredIds = filteredEvents.map((e) => e.id).toSet();
    final selectedFilteredCount =
        filteredIds.where((id) => _selectedEventIds.contains(id)).length;
    final allFilteredSelected =
        filteredIds.isNotEmpty && selectedFilteredCount == filteredIds.length;
    final groupedEvents = _groupEventsByMonth(filteredEvents);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: SizedBox(
          width: 500,
          height: MediaQuery.of(context).size.height * 0.75,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ערוך זמינות לאירועים',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            color: Colors.green[700],
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'סמן/ה את האירועים שחבר הצוות זמין/ה להתנדב אליהם',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Colors.grey[600],
                          ),
                    ),
                    // Feature 1b: bulk-mark availability across a date range.
                    if (widget.events.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Logger.action('open:availabilityDateRangePicker',
                                {'context': 'adminModal'});
                            _pickDateRange();
                          },
                          icon: const Icon(Icons.date_range, size: 20),
                          label: const Text('בחירה לפי טווח תאריכים'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.green[700],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // Search + category filter over the events.
              if (widget.events.isNotEmpty)
                EventSearchFilterBar(
                  logField: 'adminAvailabilityEvents',
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  searchQuery: _searchQuery,
                  onSearchChanged: (value) =>
                      setState(() => _searchQuery = value),
                  selectedCategoryIds: _selectedCategoryIds,
                  onCategoryFilterChanged: (ids) =>
                      setState(() => _selectedCategoryIds = ids),
                ),

              // "Select all filtered" ⇄ "clear filtered" toggle + count.
              if (filteredEvents.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      TextButton.icon(
                        onPressed: () {
                          Logger.action('tap:selectAllAdminAvailability', {
                            'allSelected': allFilteredSelected,
                            'count': filteredIds.length,
                          });
                          setState(() {
                            if (allFilteredSelected) {
                              _selectedEventIds.removeAll(filteredIds);
                            } else {
                              _selectedEventIds.addAll(filteredIds);
                            }
                          });
                        },
                        icon: Icon(
                          allFilteredSelected
                              ? Icons.remove_done
                              : Icons.done_all,
                          size: 20,
                        ),
                        label: Text(
                            allFilteredSelected ? 'בטל בחירה' : 'בחר הכל'),
                      ),
                      Text(
                        'נבחרו $selectedFilteredCount מתוך ${filteredIds.length}',
                        style:
                            TextStyle(color: Colors.grey[600], fontSize: 13),
                      ),
                    ],
                  ),
                ),

              const Divider(height: 1),

              // Events list
              Expanded(
                child: (widget.events.isEmpty || filteredEvents.isEmpty)
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            widget.events.isEmpty
                                ? 'אין אירועים עתידיים'
                                : 'אין אירועים התואמים לסינון',
                            style: TextStyle(
                                color: Colors.grey[600], fontSize: 16),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: groupedEvents.length,
                        itemBuilder: (context, index) {
                          final monthYear = groupedEvents.keys.elementAt(index);
                          final events = groupedEvents[monthYear]!;

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Month header
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 8),
                                child: Text(
                                  monthYear,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(
                                        color: Colors.grey[700],
                                        fontWeight: FontWeight.bold,
                                      ),
                                ),
                              ),
                              // Event checkboxes
                              ...events.map((event) {
                                final isSelected =
                                    _selectedEventIds.contains(event.id);
                                final formattedLocation = event
                                        .location.isNotEmpty
                                    ? _formatLocationForDisplay(event.location)
                                    : '';

                                return Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  color: isSelected
                                      ? Colors.green[50]
                                      : Colors.white,
                                  child: CheckboxListTile(
                                    value: isSelected,
                                    onChanged: (_) {
                                      Logger.action('toggle:availabilityEvent', {
                                        'eventId': event.id,
                                        'on': !isSelected,
                                      });
                                      _toggleEvent(event.id);
                                    },
                                    controlAffinity:
                                        ListTileControlAffinity.leading,
                                    title: Text(
                                      event.name,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 16,
                                        color: isSelected
                                            ? Colors.green[700]
                                            : Colors.black87,
                                      ),
                                    ),
                                    subtitle: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _formatEventDates(event),
                                          style: TextStyle(
                                            fontWeight: isSelected
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                            color: Colors.black,
                                          ),
                                        ),
                                        Text(
                                          _formatEventTimes(event),
                                          style: TextStyle(
                                            fontWeight: isSelected
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                            color: Colors.black,
                                          ),
                                        ),
                                        if (formattedLocation.isNotEmpty)
                                          Text(
                                            'מיקום: $formattedLocation',
                                            style: TextStyle(
                                              fontWeight: isSelected
                                                  ? FontWeight.bold
                                                  : FontWeight.normal,
                                              color: Colors.black,
                                            ),
                                          ),
                                      ],
                                    ),
                                    activeColor: Colors.green,
                                    checkColor: Colors.white,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 8),
                                  ),
                                );
                              }).toList(),
                              const SizedBox(height: 8),
                            ],
                          );
                        },
                      ),
              ),

              const Divider(height: 1),

              // Footer buttons
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () {
                        Logger.action('tap:cancel:availabilityDialog');
                        Navigator.of(context).pop();
                      },
                      child: const Text('ביטול'),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: () {
                        Logger.action('tap:saveAvailabilityDialog',
                            {'count': _selectedEventIds.length});
                        Navigator.of(context).pop(_selectedEventIds.toList());
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green[600],
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('שמור'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ), // SizedBox
      ),
    );
  }
}

// Separate widget for rejected constraints dialog to avoid infinite loop
class _RejectedConstraintsDialog extends StatefulWidget {
  final String teamMemberId;
  final List<DateConstraint> Function() getEffectiveConstraints;
  final Function(String) onApproveConstraint;
  final Function(String) onRejectConstraint;
  final Function(String) onSetPendingConstraint;
  final Function(String) onDeleteConstraint;
  final Function(String, DateConstraint) onEditConstraint;

  const _RejectedConstraintsDialog({
    required this.teamMemberId,
    required this.getEffectiveConstraints,
    required this.onApproveConstraint,
    required this.onRejectConstraint,
    required this.onSetPendingConstraint,
    required this.onDeleteConstraint,
    required this.onEditConstraint,
  });

  @override
  State<_RejectedConstraintsDialog> createState() =>
      _RejectedConstraintsDialogState();
}

class _RejectedConstraintsDialogState
    extends State<_RejectedConstraintsDialog> {
  bool _isLoading = false;

  @override
  Widget build(BuildContext context) {
    return BlocListener<TeamBloc, TeamState>(
      listener: (context, state) {
        // Trigger rebuild when BLoC state changes to refresh dialog content
        setState(() {});
      },
      child: AlertDialog(
        title: Text(
          'מגבלות שנדחו (${_getRejectedConstraints().length})',
          textAlign: TextAlign.right,
        ),
        content: SizedBox(
          width: 600,
          height: 400,
          child: Column(
            children: [
              Text(
                'כאן תוכל לשנות את הסטטוס של מגבלות שנדחו בעבר:',
                style: TextStyle(
                  color: Colors.grey[600],
                  fontSize: 14,
                ),
                textAlign: TextAlign.right,
              ),
              const SizedBox(height: 16),
              if (_getRejectedConstraints().isEmpty)
                const Expanded(
                  child: Center(
                    child: Text('אין מגבלות שנדחו'),
                  ),
                )
              else
                Expanded(
                  child: ListView.builder(
                    itemCount: _getRejectedConstraints().length,
                    itemBuilder: (context, index) {
                      final constraint = _getRejectedConstraints()[index];

                      // The constraint already has the effective status from LocalConstraintManager
                      final effectiveStatus = constraint.status;

                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    effectiveStatus == ConstraintStatus.pending
                                        ? Icons.hourglass_empty
                                        : effectiveStatus ==
                                                ConstraintStatus.approved
                                            ? Icons.check_circle
                                            : Icons.cancel,
                                    color: effectiveStatus ==
                                            ConstraintStatus.pending
                                        ? Colors.amber
                                        : effectiveStatus ==
                                                ConstraintStatus.approved
                                            ? Colors.green
                                            : Colors.red,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      constraint.toString(),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w500),
                                    ),
                                  ),
                                  _buildStatusBadge(effectiveStatus),
                                ],
                              ),
                              // Note
                              if (constraint.note != null &&
                                  constraint.note!.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  constraint.note!,
                                  style: const TextStyle(
                                    fontStyle: FontStyle.italic,
                                    color: Colors.grey,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                              // Auto-rejection message in red if applicable
                              if (constraint.wasAutoRejectedFromCalendar) ...[
                                const SizedBox(height: 4),
                                Text(
                                  CalendarAutoRejection.message,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Colors.red,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  // Right button (first in RTL)
                                  if (effectiveStatus ==
                                      ConstraintStatus.pending)
                                    // Pending: Right = Accept
                                    TextButton.icon(
                                      onPressed: () {
                                        Logger.action('tap:approveConstraint',
                                            {'constraintId': constraint.id});
                                        _approveConstraint(constraint);
                                      },
                                      icon: const Icon(Icons.check_circle,
                                          color: Colors.green, size: 18),
                                      label: const Text('אשר',
                                          style:
                                              TextStyle(color: Colors.green)),
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.green[50],
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        minimumSize: Size.zero,
                                      ),
                                    )
                                  else if (effectiveStatus ==
                                      ConstraintStatus.approved)
                                    // Approved: Right = Pending
                                    TextButton.icon(
                                      onPressed: () {
                                        Logger.action('tap:setPendingConstraint',
                                            {'constraintId': constraint.id});
                                        _setPendingConstraint(constraint.id);
                                      },
                                      icon: const Icon(Icons.hourglass_empty,
                                          color: Colors.amber, size: 18),
                                      label: const Text('החזר לממתין',
                                          style:
                                              TextStyle(color: Colors.amber)),
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.amber[50],
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        minimumSize: Size.zero,
                                      ),
                                    )
                                  else // Rejected: Right = Pending
                                    TextButton.icon(
                                      onPressed: () {
                                        Logger.action('tap:setPendingConstraint',
                                            {'constraintId': constraint.id});
                                        _setPendingConstraint(constraint.id);
                                      },
                                      icon: const Icon(Icons.hourglass_empty,
                                          color: Colors.amber, size: 18),
                                      label: const Text('החזר לממתין',
                                          style:
                                              TextStyle(color: Colors.amber)),
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.amber[50],
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        minimumSize: Size.zero,
                                      ),
                                    ),

                                  const SizedBox(
                                      width: 8), // Consistent spacing

                                  // Left button (last in RTL)
                                  if (effectiveStatus ==
                                      ConstraintStatus.pending)
                                    // Pending: Left = Reject
                                    TextButton.icon(
                                      onPressed: () {
                                        Logger.action('tap:rejectConstraint',
                                            {'constraintId': constraint.id});
                                        _rejectConstraint(constraint.id);
                                      },
                                      icon: const Icon(Icons.cancel,
                                          color: Colors.red, size: 18),
                                      label: const Text('דחה',
                                          style: TextStyle(color: Colors.red)),
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.red[50],
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        minimumSize: Size.zero,
                                      ),
                                    )
                                  else if (effectiveStatus ==
                                      ConstraintStatus.approved)
                                    // Approved: Left = Reject
                                    TextButton.icon(
                                      onPressed: () {
                                        Logger.action('tap:rejectConstraint',
                                            {'constraintId': constraint.id});
                                        _rejectConstraint(constraint.id);
                                      },
                                      icon: const Icon(Icons.cancel,
                                          color: Colors.red, size: 18),
                                      label: const Text('דחה',
                                          style: TextStyle(color: Colors.red)),
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.red[50],
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        minimumSize: Size.zero,
                                      ),
                                    )
                                  else // Rejected: Left = Accept
                                    TextButton.icon(
                                      onPressed: () {
                                        Logger.action('tap:approveConstraint',
                                            {'constraintId': constraint.id});
                                        _approveConstraint(constraint);
                                      },
                                      icon: const Icon(Icons.check_circle,
                                          color: Colors.green, size: 18),
                                      label: const Text('אשר',
                                          style:
                                              TextStyle(color: Colors.green)),
                                      style: TextButton.styleFrom(
                                        backgroundColor: Colors.green[50],
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        minimumSize: Size.zero,
                                      ),
                                    ),

                                  const Spacer(),

                                  // Edit button
                                  IconButton(
                                    onPressed: () {
                                      Logger.action('tap:editConstraint',
                                          {'constraintId': constraint.id});
                                      _editConstraint(constraint);
                                    },
                                    icon: const Icon(Icons.edit, size: 18),
                                    color: Colors.blue,
                                    tooltip: 'ערוך',
                                    constraints: const BoxConstraints(),
                                    padding: const EdgeInsets.all(4),
                                  ),

                                  const SizedBox(width: 4),

                                  // Delete button
                                  IconButton(
                                    onPressed: () {
                                      Logger.action('tap:deleteConstraint',
                                          {'constraintId': constraint.id});
                                      _deleteConstraint(constraint);
                                    },
                                    icon: const Icon(Icons.delete, size: 18),
                                    color: Colors.red,
                                    tooltip: 'מחק',
                                    constraints: const BoxConstraints(),
                                    padding: const EdgeInsets.all(4),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Logger.action('tap:close:rejectedConstraints');
              Navigator.of(context).pop();
            },
            child: const Text('סגור'),
          ),
        ],
      ),
    );
  }

  List<DateConstraint> _getRejectedConstraints() {
    // Use the parent's LocalConstraintManager to get effective constraints
    final effectiveConstraints = widget.getEffectiveConstraints();

    // Filter for rejected constraints
    return effectiveConstraints.where((constraint) {
      return constraint.status == ConstraintStatus.rejected;
    }).toList()
      ..sort((a, b) => a.startDate.compareTo(b.startDate));
  }

  Future<void> _approveConstraint(DateConstraint constraint) async {
    final events = await loadEventsForConstraintWarnings(context);
    if (!mounted) return;
    final assignedEventIds =
        await loadAssignedEventIdsForMember(context, widget.teamMemberId);
    if (!mounted) return;

    final shouldProceed = await confirmConstraintOverlapWarning(
      context: context,
      constraint: constraint.copyWith(status: ConstraintStatus.approved),
      events: events,
      title: 'אזהרה לפני אישור מגבלה',
      message: 'שים לב: במועדים הללו קיימים אירועים:',
      confirmText: 'אשר בכל זאת',
      showMissingTimeNote: true,
      assignedEventIds: assignedEventIds,
    );

    if (!shouldProceed || !mounted) {
      return;
    }

    // Call parent callback to update LocalConstraintManager
    widget.onApproveConstraint(constraint.id);
    setState(() {}); // Refresh dialog
  }

  void _rejectConstraint(String constraintId) {
    // Call parent callback to update LocalConstraintManager
    widget.onRejectConstraint(constraintId);
    setState(() {}); // Refresh dialog
  }

  void _setPendingConstraint(String constraintId) {
    // Call parent callback to update LocalConstraintManager
    widget.onSetPendingConstraint(constraintId);
    setState(() {}); // Refresh dialog
  }

  void _deleteConstraint(DateConstraint constraint) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('מחיקת מגבלה'),
          content: const Text('האם את/ה בטוח/ה שברצונך למחוק את המגבלה הזו?'),
          actions: [
            TextButton(
              onPressed: () {
                Logger.action('tap:cancel:deleteConstraint',
                    {'constraintId': constraint.id});
                Navigator.of(context).pop(false);
              },
              child: const Text('ביטול'),
            ),
            TextButton(
              onPressed: () {
                Logger.action('tap:confirmDeleteConstraint',
                    {'constraintId': constraint.id});
                Navigator.of(context).pop(true);
              },
              style: TextButton.styleFrom(foregroundColor: Colors.red),
              child: const Text('מחק'),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      widget.onDeleteConstraint(constraint.id);
      setState(() {}); // Refresh dialog
    }
  }

  void _editConstraint(DateConstraint constraint) async {
    final result = await showDialog<DateConstraint>(
      context: context,
      builder: (context) => _AdminConstraintDialog(
        constraint: constraint,
        isPermanent:
            true, // Rejected constraints dialog is for permanent members only
      ),
    );

    if (result != null) {
      // Preserve the original rejected status - do NOT auto-move to pending/approved
      final updatedConstraint = result.copyWith(
        status: constraint.status,
      );
      widget.onEditConstraint(constraint.id, updatedConstraint);
      setState(() {}); // Refresh dialog
    }
  }

  Widget _buildStatusBadge(ConstraintStatus status) {
    Color backgroundColor;
    Color textColor;
    String text;

    switch (status) {
      case ConstraintStatus.pending:
        backgroundColor = Colors.orange;
        textColor = Colors.white;
        text = 'ממתין';
        break;
      case ConstraintStatus.approved:
        backgroundColor = Colors.green;
        textColor = Colors.white;
        text = 'אושר';
        break;
      case ConstraintStatus.rejected:
        backgroundColor = Colors.red;
        textColor = Colors.white;
        text = 'נדחה';
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: textColor,
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }
}

// Birthday Picker Dialog Widget
class _BirthdayPickerDialog extends StatefulWidget {
  final int? initialDay;
  final int? initialMonth;
  final int? initialYear;
  final int maxYear;
  final int minYear;
  final List<String> hebrewMonths;

  const _BirthdayPickerDialog({
    required this.initialDay,
    required this.initialMonth,
    required this.initialYear,
    required this.maxYear,
    required this.minYear,
    required this.hebrewMonths,
  });

  @override
  State<_BirthdayPickerDialog> createState() => _BirthdayPickerDialogState();
}

class _BirthdayPickerDialogState extends State<_BirthdayPickerDialog> {
  int? _selectedDay;
  int? _selectedMonth;
  int? _selectedYear;
  bool _isDirty = false;
  bool _showValidationErrors = false;

  @override
  void initState() {
    super.initState();
    _selectedDay = widget.initialDay;
    _selectedMonth = widget.initialMonth;
    _selectedYear = widget.initialYear;
  }

  int _getDaysInMonth(int? month, int? year) {
    if (month == null) return 31;
    final y = year ?? 2000; // Use leap year if year not selected
    return DateTime(y, month + 1, 0).day;
  }

  /// Returns true if there's a partial selection (some fields filled, some not)
  bool get _hasPartialSelection {
    final filledCount = [_selectedDay, _selectedMonth, _selectedYear]
        .where((v) => v != null)
        .length;
    return filledCount > 0 && filledCount < 3;
  }

  /// Returns true if this specific field should show an error
  bool _fieldHasError(int? fieldValue) {
    return _showValidationErrors && _hasPartialSelection && fieldValue == null;
  }

  /// Builds InputDecoration with proper error styling
  InputDecoration _buildFieldDecoration(String label, int? fieldValue) {
    final hasError = _fieldHasError(fieldValue);
    return InputDecoration(
      labelText: label,
      labelStyle: hasError ? const TextStyle(color: Colors.red) : null,
      enabledBorder: OutlineInputBorder(
        borderSide: BorderSide(
          color: hasError ? Colors.red : Colors.grey,
          width: hasError ? 2 : 1,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(
          color: hasError ? Colors.red : Colors.blue,
          width: 2,
        ),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    );
  }

  @override
  Widget build(BuildContext context) {
    final daysInMonth = _getDaysInMonth(_selectedMonth, _selectedYear);

    // Adjust day if it exceeds days in selected month
    if (_selectedDay != null && _selectedDay! > daysInMonth) {
      _selectedDay = daysInMonth;
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.cake, color: Colors.pink),
            const SizedBox(width: 8),
            const Text('בחירת תאריך לידה'),
          ],
        ),
        content: SizedBox(
          width: 350,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Day dropdown
              DropdownButtonFormField<int>(
                value: _selectedDay,
                decoration: _buildFieldDecoration('יום', _selectedDay),
                items: List.generate(daysInMonth, (index) {
                  final day = index + 1;
                  return DropdownMenuItem(
                    value: day,
                    child: Text(day.toString()),
                  );
                }),
                onChanged: (value) {
                  Logger.action('select:birthdayDay');
                  setState(() {
                    _selectedDay = value;
                    _isDirty = true;
                  });
                },
              ),
              const SizedBox(height: 12),
              // Month dropdown
              DropdownButtonFormField<int>(
                value: _selectedMonth,
                decoration: _buildFieldDecoration('חודש', _selectedMonth),
                items: List.generate(12, (index) {
                  final month = index + 1;
                  return DropdownMenuItem(
                    value: month,
                    child: Text(widget.hebrewMonths[index]),
                  );
                }),
                onChanged: (value) {
                  Logger.action('select:birthdayMonth');
                  setState(() {
                    _selectedMonth = value;
                    _isDirty = true;
                  });
                },
              ),
              const SizedBox(height: 12),
              // Year dropdown
              DropdownButtonFormField<int>(
                value: _selectedYear,
                decoration: _buildFieldDecoration('שנה', _selectedYear),
                items:
                    List.generate(widget.maxYear - widget.minYear + 1, (index) {
                  final year = widget.maxYear - index;
                  return DropdownMenuItem(
                    value: year,
                    child: Text(year.toString()),
                  );
                }),
                onChanged: (value) {
                  Logger.action('select:birthdayYear');
                  setState(() {
                    _selectedYear = value;
                    _isDirty = true;
                  });
                },
              ),
              if (_showValidationErrors && _hasPartialSelection) ...[
                const SizedBox(height: 8),
                const Text(
                  'יש למלא את כל השדות',
                  style: TextStyle(color: Colors.red, fontSize: 13),
                ),
              ],
              if (_selectedDay != null ||
                  _selectedMonth != null ||
                  _selectedYear != null) ...[
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: () {
                    Logger.action('tap:clearBirthday');
                    setState(() {
                      _selectedDay = null;
                      _selectedMonth = null;
                      _selectedYear = null;
                      _isDirty = true;
                      _showValidationErrors = false;
                    });
                  },
                  icon: const Icon(Icons.clear, size: 18, color: Colors.red),
                  label: const Text('נקה תאריך',
                      style: TextStyle(color: Colors.red)),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Logger.action('tap:cancel:birthdayPicker');
              Navigator.of(context).pop();
            },
            child: const Text('ביטול'),
          ),
          ElevatedButton(
            onPressed: _isDirty
                ? () {
                    Logger.action('tap:saveBirthday');
                    // Validate: either all fields filled or all empty
                    if (_hasPartialSelection) {
                      setState(() {
                        _showValidationErrors = true;
                      });
                      return;
                    }
                    Navigator.of(context).pop({
                      'day': _selectedDay,
                      'month': _selectedMonth,
                      'year': _selectedYear,
                    });
                  }
                : null,
            child: const Text('שמור'),
          ),
        ],
      ),
    );
  }
}

/// Dialog for editing vehicle information in team member form
class _VehicleInfoDialog extends StatefulWidget {
  final VehicleInfo? initialVehicleInfo;

  const _VehicleInfoDialog({
    required this.initialVehicleInfo,
  });

  @override
  State<_VehicleInfoDialog> createState() => _VehicleInfoDialogState();
}

class _VehicleInfoDialogState extends State<_VehicleInfoDialog> {
  final TextEditingController _vehicleNumberController =
      TextEditingController();
  final TextEditingController _colorController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  late final FocusNode _modelFocusNode;
  late final FocusNode _colorFocusNode;
  String? _selectedManufacturer;
  bool _isDirty = false;

  // Error states
  bool _showValidationErrors = false;
  String? _vehicleNumberError;

  @override
  void initState() {
    super.initState();
    _modelFocusNode = createRtlCursorFixedFocusNode(_modelController);
    _colorFocusNode = createRtlCursorFixedFocusNode(_colorController);
    // Initialize real-time updates
    UtilitiesService.instance.initialize();
    _initializeFields();
  }

  void _initializeFields() {
    if (widget.initialVehicleInfo != null &&
        widget.initialVehicleInfo!.isComplete) {
      _vehicleNumberController.text = widget.initialVehicleInfo!.vehicleNumber;
      _selectedManufacturer = widget.initialVehicleInfo!.manufacturer;
      _modelController.text = widget.initialVehicleInfo!.model;
      _colorController.text = widget.initialVehicleInfo!.color;
    }
  }

  @override
  void dispose() {
    _vehicleNumberController.dispose();
    _colorController.dispose();
    _modelController.dispose();
    _modelFocusNode.dispose();
    _colorFocusNode.dispose();
    super.dispose();
  }

  bool get _hasPartialSelection {
    final filledCount = [
      _vehicleNumberController.text.isNotEmpty,
      _selectedManufacturer != null && _selectedManufacturer!.isNotEmpty,
      _modelController.text.isNotEmpty,
      _colorController.text.isNotEmpty,
    ].where((v) => v).length;
    return filledCount > 0 && filledCount < 4;
  }

  bool get _isVehicleNumberValid {
    final number = _vehicleNumberController.text.trim();
    return VehicleInfo.isValidVehicleNumber(number);
  }

  VehicleInfo? _getVehicleInfo() {
    final number = _vehicleNumberController.text.trim();
    final manufacturer = _selectedManufacturer;
    final model = _modelController.text.trim();
    final color = _colorController.text.trim();

    // If all empty, return null (clear vehicle info)
    if (number.isEmpty &&
        (manufacturer == null || manufacturer.isEmpty) &&
        model.isEmpty &&
        color.isEmpty) {
      return null;
    }

    // All fields must be filled
    if (number.isEmpty ||
        manufacturer == null ||
        manufacturer.isEmpty ||
        model.isEmpty ||
        color.isEmpty) {
      return null;
    }

    // Validate vehicle number
    if (!_isVehicleNumberValid) {
      return null;
    }

    return VehicleInfo(
      vehicleNumber: number,
      manufacturer: manufacturer,
      model: model,
      color: color,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.directions_car, color: Colors.blue),
            SizedBox(width: 8),
            Text('פרטי רכב'),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 350),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'מלא את פרטי הרכב',
                style: TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 20),
              // Vehicle number field
              TextField(
                controller: _vehicleNumberController,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(8),
                ],
                decoration: InputDecoration(
                  labelText: 'מספר רכב',
                  hintText: '7-8 ספרות',
                  prefixIcon: const Icon(Icons.numbers),
                  errorText:
                      _showValidationErrors && _vehicleNumberError != null
                          ? _vehicleNumberError
                          : null,
                  border: const OutlineInputBorder(),
                ),
                onChanged: (value) {
                  setState(() {
                    _isDirty = true;
                    if (_showValidationErrors) {
                      _validateVehicleNumber(value);
                    }
                  });
                },
              ),
              const SizedBox(height: 12),
              // Manufacturer dropdown - StreamBuilder for real-time updates
              StreamBuilder<List<String>>(
                stream: UtilitiesService.instance.watchCarManufacturers(),
                builder: (context, snapshot) {
                  final manufacturers = snapshot.data ?? [];

                  return DropdownButtonFormField<String>(
                    value: _selectedManufacturer,
                    decoration: const InputDecoration(
                      labelText: 'יצרן',
                      prefixIcon: Icon(Icons.factory),
                      border: OutlineInputBorder(),
                    ),
                    items: manufacturers.map((manufacturer) {
                      return DropdownMenuItem(
                        value: manufacturer,
                        child: Directionality(
                          textDirection: TextDirection.rtl,
                          child: Center(
                            child: Text(manufacturer),
                          ),
                        ),
                      );
                    }).toList(),
                    onChanged: (value) {
                      Logger.action('select:vehicleManufacturer',
                          {'manufacturer': value});
                      setState(() {
                        _selectedManufacturer = value;
                        _modelController.clear();
                        _isDirty = true;
                      });
                    },
                  );
                },
              ),
              const SizedBox(height: 12),
              // Model field - free text input
              AppTextField(
                controller: _modelController,
                focusNode: _modelFocusNode,
                decoration: const InputDecoration(
                  labelText: 'דגם',
                  hintText: 'למשל: יונדאי אקונט X, סונטה סדאן',
                  prefixIcon: Icon(Icons.directions_car),
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) {
                  setState(() {
                    _isDirty = true;
                  });
                },
              ),
              const SizedBox(height: 12),
              // Color field
              AppTextField(
                controller: _colorController,
                focusNode: _colorFocusNode,
                decoration: const InputDecoration(
                  labelText: 'צבע',
                  hintText: 'למשל: לבן, שחור, כסף',
                  prefixIcon: Icon(Icons.palette),
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) {
                  setState(() {
                    _isDirty = true;
                  });
                },
              ),
              if (_showValidationErrors && _hasPartialSelection) ...[
                const SizedBox(height: 8),
                const Text(
                  'יש למלא את כל השדות או להשאיר ריק',
                  style: TextStyle(color: Colors.red, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
        actions: [
          // Center all buttons horizontally
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                onPressed: () {
                  Logger.action('tap:cancel:vehicleInfoDialog');
                  Navigator.of(context).pop();
                },
                child: const Text('ביטול'),
              ),
              // Clear details button
              if (_vehicleNumberController.text.isNotEmpty ||
                  _selectedManufacturer != null ||
                  _modelController.text.isNotEmpty ||
                  _colorController.text.isNotEmpty)
                TextButton.icon(
                  onPressed: () {
                    Logger.action('tap:clearVehicleDetails');
                    setState(() {
                      _vehicleNumberController.clear();
                      _selectedManufacturer = null;
                      _modelController.clear();
                      _colorController.clear();
                      _vehicleNumberError = null;
                      _isDirty = true;
                      _showValidationErrors = false;
                    });
                  },
                  icon: const Icon(Icons.clear, size: 18, color: Colors.red),
                  label: const Text('נקה פרטים',
                      style: TextStyle(color: Colors.red)),
                ),
              ElevatedButton(
                onPressed: _isDirty
                    ? () {
                        Logger.action('tap:saveVehicleInfo');
                        _saveVehicleInfo();
                      }
                    : null,
                child: const Text('שמור'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _validateVehicleNumber(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _vehicleNumberError = null;
    } else if (!VehicleInfo.isValidVehicleNumber(trimmed)) {
      _vehicleNumberError = 'מספר רכב חייב להכיל 7-8 ספרות';
    } else {
      _vehicleNumberError = null;
    }
  }

  void _saveVehicleInfo() {
    // Check if selection is valid before saving
    final vehicleInfo = _getVehicleInfo();

    // Validate partial selection
    if (_hasPartialSelection) {
      setState(() {
        _showValidationErrors = true;
        _validateVehicleNumber(_vehicleNumberController.text);
      });
      return;
    }

    // Validate vehicle number format if provided
    if (_vehicleNumberController.text.isNotEmpty && !_isVehicleNumberValid) {
      setState(() {
        _showValidationErrors = true;
        _validateVehicleNumber(_vehicleNumberController.text);
      });
      return;
    }

    Navigator.of(context).pop(vehicleInfo);
  }
}
