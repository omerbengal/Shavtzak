import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:rxdart/rxdart.dart';
import '../../domain/entities/assignment.dart';
import '../../domain/entities/role.dart';
import '../bloc/assignment/assignment_bloc.dart';
import '../bloc/assignment/assignment_event.dart';
import '../bloc/assignment/assignment_state.dart';
import '../bloc/role/role_bloc.dart';
import '../bloc/role/role_state.dart';
import '../../../core/services/service_locator.dart';
import '../../core/debug/logger.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/entities/assignment_label.dart';
import '../../domain/entities/event.dart';
import '../../domain/entities/event_item.dart';
import '../screens/event/widgets/event_assignments_fit_picture.dart';
import '../screens/event/widgets/event_assignments_share_data_builder.dart';
import '../screens/event/widgets/event_assignments_share_models.dart';
import '../screens/event/widgets/event_assignments_share_preview_dialog.dart';
import '../../core/utils/one_time_contact.dart';
import '../../core/utils/attendance_rules.dart';
import '../../domain/entities/event_attendance.dart';
import '../screens/attendance/attendance_events_screen.dart' show AttendanceMeter;
import 'call_confirm_dialog.dart';

/// "מי איתי באירוע?": the event's assignments drawn as its export picture
/// ("תמונת שיבוצים"), live, all of it on one screen, with a phone button per
/// member and the viewer's own row as "אני". No sharing from here.
class EventTeamMembersDialog extends StatefulWidget {
  final Event event;
  final String currentUserId;

  /// The labels, to order members as the export does. Null = none.
  final Stream<List<AssignmentLabel>>? labels;

  /// The "מה יש באירוע" catalogue, for the picture's items line.
  final List<EventItem> eventItems;

  /// The header. "מי איתי באירוע?" on the member's own assignments; the team
  /// tasks 👥 names the event instead (Omer, msg 4581: it showed the old list).
  final String title;

  /// A share button in the header: the same picture as a PNG
  /// ([EventAssignmentsSharePreviewDialog]), as the old list had.
  final bool canShare;

  /// What an event with nobody else shows.
  final String emptyText;

  /// A past event's attendance (admin events screen, "עברו", Omer
  /// 07/12/2026): "X מתוך Y נוכחים" above the picture and a green tick on
  /// each row marked present. Null = no attendance shown.
  final Stream<List<EventAttendance>>? attendance;

  static const double _inset = 6;
  static const double _maxWidth = 620;

  /// Optional injected BLoC. When null (production), the dialog creates and owns
  /// its own AssignmentBloc. Tests inject one so they can drive the stream.
  final AssignmentBloc? assignmentBloc;

  const EventTeamMembersDialog({
    super.key,
    required this.event,
    required this.currentUserId,
    this.labels,
    this.eventItems = const [],
    this.assignmentBloc,
    this.title = 'מי איתי באירוע?',
    this.canShare = false,
    this.emptyText = 'אין חברי צוות נוספים באירוע',
    this.attendance,
  });

  String get eventId => event.id;

  @override
  State<EventTeamMembersDialog> createState() => _EventTeamMembersDialogState();
}

class _EventTeamMembersDialogState extends State<EventTeamMembersDialog> {
  late final AssignmentBloc _assignmentBloc;
  late final bool _ownsBloc;
  late final Stream<List<AssignmentLabel>> _labels =
      widget.labels ?? Stream.value(const []);

  /// One subscription for the dialog's life (the builders rebuild).
  late final Stream<List<EventAttendance>>? _attendance =
      widget.attendance?.shareReplay(maxSize: 1);

  /// The picture last drawn, for the share button.
  EventAssignmentsShareData? _shown;

  /// "תפקיד | לייבל" above the picture (managers screen, an event with
  /// labeled assignments). The share exports what is shown.
  EventAssignmentsGroupingMode _grouping = EventAssignmentsGroupingMode.role;

  @override
  void initState() {
    super.initState();
    // A dedicated BLoC is required: the ambient AssignmentBloc on the
    // /user/assignments screen is in "by person" mode, so reusing it would
    // clobber that screen's state. Tests inject one; production creates+owns it.
    final injected = widget.assignmentBloc;
    if (injected != null) {
      _assignmentBloc = injected;
      _ownsBloc = false;
    } else {
      _assignmentBloc = serviceLocator.createAssignmentBloc();
      _ownsBloc = true;
    }

    // Stream-first: paint from the real-time watchAssignmentsByEvent stream,
    // which serves cached data immediately and self-heals from the server.
    //
    // We deliberately do NOT prefetch via a one-shot getAssignmentsByEvent()
    // here. A one-shot .get() uses Firestore's default source (server-first)
    // and can park for ~30s on a transport hiccup, while listeners on the SAME
    // connection keep emitting in ~100ms — which previously froze this dialog
    // on a spinner. Every other assignment view paints from a stream; so does
    // this one now. Dispatch exactly once (the handler is a long-running
    // emit.forEach; re-dispatching spawns competing subscriptions).
    _assignmentBloc.add(LoadAssignmentsByEvent(widget.eventId));
  }

  @override
  void dispose() {
    // Only close the BLoC if we created it — never close an injected one.
    if (_ownsBloc) {
      _assignmentBloc.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: BlocProvider<AssignmentBloc>.value(
        value: _assignmentBloc,
        child: Dialog(
          // As much of the screen as there is: the whole picture fits in it.
          insetPadding: const EdgeInsets.all(EventTeamMembersDialog._inset),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Container(
            width: EventTeamMembersDialog._maxWidth,
            height: MediaQuery.sizeOf(context).height,
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        widget.title,
                        key: const Key('event-team-members-title'),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (widget.canShare)
                      IconButton(
                        key: const Key('event-team-members-share'),
                        tooltip: 'שיתוף תמונת שיבוצים',
                        icon: const Icon(Icons.ios_share),
                        onPressed: _share,
                      ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        Logger.action('tap:close:eventTeamMembersDialog');
                        Navigator.of(context).pop();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                // Content
                Expanded(
                  child: BlocBuilder<AssignmentBloc, AssignmentState>(
                    builder: (context, state) {
                      // Paint from the real-time stream.
                      if (state is AssignmentsLoaded) {
                        final assignments = state.assignments
                            .where((a) => a.eventId == widget.eventId)
                            .toList();
                        return assignments.isEmpty
                            ? _buildEmptyState()
                            : _buildPicture(context, assignments);
                      }

                      // Definitive "no assignments" from the stream.
                      if (state is AssignmentsEmpty) {
                        return _buildEmptyState();
                      }

                      if (state is AssignmentError) {
                        return Center(
                          child: Text(
                            'שגיאה בטעינת נתונים',
                            style: TextStyle(
                                fontSize: 16, color: Colors.red.shade600),
                          ),
                        );
                      }

                      // Initial/loading: brief spinner until the stream's
                      // first emission (typically ~100ms).
                      return const Center(child: CircularProgressIndicator());
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Text(
        widget.emptyText,
        style: TextStyle(fontSize: 16, color: Colors.grey.shade600),
      ),
    );
  }

  /// The event's export picture, laid out narrow (readable once shrunk) and
  /// shrunk so all of it fits the popup: no scrolling.
  Widget _buildPicture(BuildContext context, List<Assignment> assignments) {
    return BlocBuilder<RoleBloc, RoleState>(
      builder: (context, roleState) {
        if (roleState is! RolesLoaded) {
          return const Center(child: CircularProgressIndicator());
        }
        final roles = List<Role>.from(roleState.activeRoles)
          ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
        return StreamBuilder<List<AssignmentLabel>>(
          stream: _labels,
          builder: (context, labelSnap) {
            // The stream's copy of the event is the freshest one.
            final event = assignments
                    .map((a) => a.event)
                    .whereType<Event>()
                    .firstOrNull ??
                widget.event;
            final labels = labelSnap.data ?? const <AssignmentLabel>[];
            final labelIds = {for (final l in labels) l.id};
            final showGrouping = widget.canShare &&
                assignments.any((a) => labelIds.contains(a.semanticLabelId));
            final data = EventAssignmentsShareDataBuilder.build(
              event: event,
              assignments: assignments,
              activeRoles: roles,
              labels: labels,
              groupingMode: showGrouping
                  ? _grouping
                  : EventAssignmentsGroupingMode.role,
              eventItems: widget.eventItems,
            );
            if (data.sections.isEmpty) return _buildEmptyState();
            _shown = data;
            final attendance = _attendance;
            if (attendance == null) {
              final picture = EventAssignmentsFitPicture(
                pictureKey: const Key('who-is-with-me-picture'),
                data: data,
                currentMemberId: widget.currentUserId,
                onCall: _confirmCall,
              );
              if (!showGrouping) return picture;
              return Column(
                children: [
                  _groupingPicker(),
                  Expanded(child: picture),
                ],
              );
            }
            return StreamBuilder<List<EventAttendance>>(
              stream: attendance,
              builder: (context, snap) {
                final marks = snap.data;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showGrouping) _groupingPicker(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                      child: _attendanceLine(assignments, marks),
                    ),
                    Expanded(
                      child: EventAssignmentsFitPicture(
                        pictureKey: const Key('who-is-with-me-picture'),
                        data: data,
                        currentMemberId: widget.currentUserId,
                        onCall: _confirmCall,
                        arrived: arrivedRowKeys(marks ?? const []),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  /// Group the picture by role or by label; the summary screen's two-way
  /// selector, same look.
  Widget _groupingPicker() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<EventAssignmentsGroupingMode>(
              key: const Key('event-team-members-grouping'),
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                selectedBackgroundColor: AppTheme.primaryDark,
                selectedForegroundColor: Colors.white,
                visualDensity: const VisualDensity(vertical: -4),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, 34),
              ),
              segments: const [
                ButtonSegment(
                  value: EventAssignmentsGroupingMode.role,
                  label: Text('תפקיד'),
                ),
                ButtonSegment(
                  value: EventAssignmentsGroupingMode.label,
                  label: Text('לייבל'),
                ),
              ],
              selected: {_grouping},
              onSelectionChanged: (selection) {
                Logger.action('toggle:teamMembersGrouping',
                    {'mode': selection.first.name});
                setState(() => _grouping = selection.first);
              },
            ),
          ),
        ),
      ),
    );
  }

  /// "X מתוך Y נוכחים", counted as the attendance screen counts; an event
  /// nobody marked says so instead of "0 מתוך Y".
  Widget _attendanceLine(
      List<Assignment> assignments, List<EventAttendance>? marks) {
    if (marks == null) return const AttendanceMeter(count: null, label: '');
    if (marks.isEmpty) {
      return Text(
        'לא סומנה נוכחות באירוע',
        key: const Key('event-team-members-no-attendance'),
        style: TextStyle(fontSize: 14, color: Colors.grey.shade600),
      );
    }
    return AttendanceMeter(
      key: const Key('event-team-members-attendance'),
      count: countRows(attendanceRows(assignments, marks)),
      label: 'נוכחים',
    );
  }

  /// The picture as a PNG to share; nothing before it is drawn.
  Future<void> _share() async {
    final data = _shown;
    if (data == null) return;
    Logger.action('open:assignmentsSharePreview', {'eventId': widget.eventId});
    await showDialog<void>(
      context: context,
      builder: (_) => EventAssignmentsSharePreviewDialog(data: data),
    );
  }

  /// A row of the shrunk picture is a small target, so a tap first names who
  /// is about to be called (the one-time contact's name when the row calls
  /// the assignment's one-time phone); the call itself is one big button.
  Future<void> _confirmCall(EventAssignmentsShareRow row) async {
    final phone = row.phoneNumber;
    if (phone == null) return;
    Logger.action('tap:callRow', {'memberId': row.memberId});
    await confirmAndCall(
      context,
      [CallTarget(name: row.callName ?? row.memberName, phone: phone)],
      logId: row.memberId,
    );
  }
}
