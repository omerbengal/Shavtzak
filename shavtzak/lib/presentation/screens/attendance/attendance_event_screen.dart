import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:rxdart/rxdart.dart';

import '../../../core/constants/role_types.dart';
import '../../../core/debug/logger.dart';
import '../../../core/services/environment_service.dart';
import '../../../core/utils/attendance_rules.dart';
import '../../../core/utils/custom_hours.dart';
import '../../../data/repositories/assignment_repository.dart';
import '../../../data/repositories/event_repository.dart';
import '../../../domain/entities/assignment.dart';
import '../../../domain/entities/event.dart';
import '../../../domain/entities/event_attendance.dart';
import '../../bloc/role/role_bloc.dart';
import '../../bloc/role/role_event.dart';
import '../../bloc/role/role_state.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/call_confirm_dialog.dart';
import '../../widgets/one_time_contact_card.dart';
import '../team_task/widgets/team_task_style.dart' show PermanentMemberMark;
import 'attendance_events_screen.dart';

/// One event's attendance (02/12/2026): every assigned member once, with a
/// checkbox. Marking is at once; unmarking asks first. Live for everyone
/// marking at the same time. An event that is not on today (a past one from
/// "אירועי עבר", msg 8616, or a link to a future one) is read only: who
/// arrived, no ticks (the backend refuses them anyway).
class AttendanceEventScreen extends StatefulWidget {
  const AttendanceEventScreen({super.key, required this.eventId, this.now});

  final String eventId;

  /// Tests only: the moment the event is judged at.
  final DateTime Function()? now;

  @override
  State<AttendanceEventScreen> createState() => _AttendanceEventScreenState();
}

class _Data {
  final List<Assignment> assignments;
  final List<EventAttendance> attendance;
  const _Data(this.assignments, this.attendance);
}

class _AttendanceEventScreenState extends State<AttendanceEventScreen> {
  late final Stream<List<Event>> _events;

  @override
  void initState() {
    super.initState();
    _events = context.read<EventRepository>().watchEvents();
  }

  @override
  Widget build(BuildContext context) {
    final prefix = EnvironmentService.instance.routePrefix;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: StreamBuilder<List<Event>>(
        stream: _events,
        builder: (context, eventsSnapshot) {
          final event = eventsSnapshot.data
              ?.where((e) => e.id == widget.eventId)
              .firstOrNull;
          final now = (widget.now ?? DateTime.now)();
          return Scaffold(
            appBar: AppBar(
              title: Text(event?.name ?? 'נוכחות'),
              centerTitle: true,
              leading: IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: 'לרשימת האירועים',
                onPressed: () => context.go('$prefix/attendance'),
              ),
              actions: const [AttendanceHomeButton()],
            ),
            body: !eventsSnapshot.hasData
                ? const Center(child: CircularProgressIndicator())
                : event == null
                    ? const Center(child: Text('האירוע לא נמצא'))
                    : AttendanceMarkingPanel(
                        key: ValueKey(event.id),
                        event: event,
                        readOnly: !isEventOnDay(event, now),
                        // The route is for admins and "גישה למסך נוכחות"
                        // only, so everyone here may copy the report.
                        showReport1Button: true,
                        now: widget.now,
                        readOnlyNote: isPastAttendanceEvent(event, now)
                            ? 'האירוע הסתיים, לצפייה בלבד'
                            : 'האירוע עוד לא התחיל, לצפייה בלבד',
                      ),
          );
        },
      ),
    );
  }
}

/// One event's marking list: the meter, a name search, "רק מי שעוד לא
/// הגיע" and a row per assigned member. The body of the attendance event
/// screen, and of the "פקח" dialog on a permanent member's own card (Omer
/// msg 8641), so both look exactly the same.
class AttendanceMarkingPanel extends StatefulWidget {
  const AttendanceMarkingPanel({
    super.key,
    required this.event,
    this.readOnly = false,
    this.readOnlyNote = '',
    this.showReport1Button = false,
    this.now,
  });

  final Event event;

  /// The "העתקה לדוח 1" button on top: the attendance event screen only
  /// (admins and "גישה למסך נוכחות"), never the "פקח" dialog.
  final bool showReport1Button;

  /// Tests only: the report's moment.
  final DateTime Function()? now;

  /// Who arrived, no ticks; [readOnlyNote] in a grey bar on top.
  final bool readOnly;
  final String readOnlyNote;

  @override
  State<AttendanceMarkingPanel> createState() => _AttendanceMarkingPanelState();
}

class _AttendanceMarkingPanelState extends State<AttendanceMarkingPanel> {
  final _searchController = TextEditingController();
  String _query = '';
  bool _onlyMissing = false;

  /// Ticks sent and not yet back from the stream: member id → the state
  /// shown meanwhile.
  final Map<String, bool> _pending = {};

  late final Stream<_Data> _data;

  String get _eventId => widget.event.id;

  @override
  void initState() {
    super.initState();
    final repository = context.read<AssignmentRepository>();
    _data = Rx.combineLatest2(
      repository.watchAssignmentsByEvent(_eventId),
      repository.watchEventAttendance(_eventId),
      (List<Assignment> a, List<EventAttendance> b) => _Data(a, b),
    ).shareReplay(maxSize: 1);
    final roles = context.read<RoleBloc>();
    if (roles.state is RoleInitial) roles.add(const LoadRoles());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _roleName(String key) {
    final state = context.read<RoleBloc>().state;
    if (state is RolesLoaded) {
      final role = state.getRoleByKey(key);
      if (role != null) return role.hebrewName;
    }
    try {
      return RoleTypeExtension.fromString(key).hebrewName;
    } catch (_) {
      return key;
    }
  }

  Future<void> _toggle(AttendanceRow row, bool shownArrived) async {
    final next = !shownArrived;
    if (!next) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('ביטול סימון הגעה'),
            content: Text('לבטל את סימון ההגעה של ${row.name}?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('לא'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('בטל סימון'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    Logger.action('toggle:attendance',
        {'eventId': _eventId, 'memberId': row.memberId,
         if (row.assignmentId != null) 'assignmentId': row.assignmentId,
         'arrived': next});
    setState(() => _pending[row.key] = next);
    try {
      await context.read<AssignmentRepository>().setAttendance(
            eventId: _eventId,
            memberId: row.memberId,
            arrived: next,
            assignmentId: row.assignmentId,
          );
    } catch (error) {
      if (!mounted) return;
      setState(() => _pending.remove(row.key));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('הסימון של ${row.name} לא נשמר, נסו שוב')),
      );
    }
  }

  Future<void> _copyReport1(
      Event event, List<AttendanceRow> rows, bool Function(AttendanceRow) shown) async {
    String line(AttendanceRow row) => report1RowLine(row, _roleName);
    final text = report1Text(
      eventName: event.name,
      location: displayLocation(event.location),
      now: (widget.now ?? DateTime.now)(),
      present: [for (final row in rows) if (shown(row)) line(row)],
      absent: [for (final row in rows) if (!shown(row)) line(row)],
    );
    Logger.action('tap:copyReport1', {'eventId': _eventId, 'rows': rows.length});
    final messenger = ScaffoldMessenger.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: text));
      messenger.showSnackBar(
          const SnackBar(content: Text('דוח 1 הועתק, אפשר להדביק בוואטסאפ')));
    } catch (_) {
      messenger.showSnackBar(
          const SnackBar(content: Text('ההעתקה נכשלה, נסו שוב')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<_Data>(
      stream: _data,
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return BlocBuilder<RoleBloc, RoleState>(
          builder: (context, _) => _buildBody(widget.event, snapshot.data!),
        );
      },
    );
  }

  Widget _buildBody(Event event, _Data data) {
    final readOnly = widget.readOnly;
    final rows = attendanceRows(data.assignments, data.attendance);
    // A tick the stream has brought back is no longer pending.
    _pending.removeWhere((id, value) =>
        rows.any((row) => row.key == id && row.arrived == value));
    bool shown(AttendanceRow row) => _pending[row.key] ?? row.arrived;
    final count = AttendanceCount(
      arrived: rows.where(shown).length,
      total: rows.length,
    );
    final visible = rows
        .where((row) => !_onlyMissing || !shown(row))
        .where((row) => filterAttendanceRows([row], query: _query).isNotEmpty)
        .toList();

    return Column(
      children: [
        if (readOnly)
          Container(
            key: const Key('attendance-read-only'),
            width: double.infinity,
            color: Colors.grey.shade200,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.visibility_outlined,
                    size: 18, color: Colors.grey.shade700),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.readOnlyNote,
                    style: TextStyle(color: Colors.grey.shade800),
                  ),
                ),
              ],
            ),
          ),
        if (widget.showReport1Button)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('attendance-copy-report1'),
                onPressed: () => _copyReport1(event, rows, shown),
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('העתקה לדוח 1'),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: AttendanceMeter(
            key: const Key('attendance-counter'),
            count: count,
            label: 'הגיעו',
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: AppTextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'חיפוש לפי שם',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      tooltip: 'נקה חיפוש',
                      onPressed: () {
                        Logger.action('tap:clearAttendanceSearch');
                        setState(() {
                          _searchController.clear();
                          _query = '';
                        });
                      },
                    ),
            ),
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        SwitchListTile(
          dense: true,
          title: Text(
              'רק מי שעוד לא הגיע (${count.total - count.arrived})'),
          value: _onlyMissing,
          onChanged: (value) {
            Logger.action('toggle:attendanceOnlyMissing', {'on': value});
            setState(() => _onlyMissing = value);
          },
        ),
        const Divider(height: 1),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('אין משובצים באירוע'))
              : visible.isEmpty
                  ? Center(
                      child: Text(
                        _onlyMissing && _query.isEmpty
                            ? 'כולם הגיעו 🎉'
                            : 'לא נמצאו אנשים בשם הזה',
                        style: TextStyle(color: Colors.grey.shade700),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final row = visible[index];
                        return _AttendanceTile(
                          key: ValueKey('attendance-row-${row.key}'),
                          row: row,
                          event: event,
                          arrived: shown(row),
                          pending: _pending.containsKey(row.key),
                          roles: row.roleKeys.map(_roleName).join(', '),
                          onTap: readOnly
                              ? null
                              : () => _toggle(row, shown(row)),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}

class _AttendanceTile extends StatelessWidget {
  const _AttendanceTile({
    super.key,
    required this.row,
    required this.event,
    required this.arrived,
    required this.pending,
    required this.roles,
    required this.onTap,
  });

  final AttendanceRow row;
  final Event event;
  final bool arrived;
  final bool pending;
  final String roles;

  /// Null = read only.
  final VoidCallback? onTap;

  String _two(int v) => v.toString().padLeft(2, '0');

  bool get _multiDay =>
      DateTime(event.endDate.year, event.endDate.month, event.endDate.day)
          .isAfter(DateTime(
              event.startDate.year, event.startDate.month, event.startDate.day));

  @override
  Widget build(BuildContext context) {
    final mark = row.attendance;
    final window = row.customWindow;
    final markedAt = mark?.markedAt;
    return Material(
      color: arrived ? Colors.green.shade50 : null,
      child: InkWell(
        onTap: pending ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              Checkbox(
                value: arrived,
                onChanged: pending || onTap == null ? null : (_) => onTap!(),
                activeColor: Colors.green.shade700,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            row.name,
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (row.member?.isPermanent == true)
                          const PermanentMemberMark(size: 16),
                      ],
                    ),
                    if (roles.isNotEmpty)
                      Text(roles,
                          style: TextStyle(
                              fontSize: 13, color: Colors.grey.shade700)),
                    if (row.contactName != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 2),
                        child: OneTimeContactCard(
                            text: row.contactName!, fontSize: 12),
                      ),
                    if (row.notes != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2, bottom: 2),
                        child: Container(
                          key: ValueKey('attendance-notes-${row.key}'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.purple.shade50,
                            border: Border.all(color: Colors.purple.shade200),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            row.notes!,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.purple.shade900,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    if (window != null)
                      Text(
                        'שעות מותאמות: ${formatCustomHoursByWeekday(window, event)}',
                        style: TextStyle(
                            fontSize: 13,
                            color: Colors.orange.shade800,
                            fontWeight: FontWeight.w500),
                      ),
                    if (arrived && !pending && mark != null && mark.arrived && markedAt != null)
                      Text(
                        'הגיע ב-${_multiDay ? '${markedAt.day}.${markedAt.month} ' : ''}'
                        '${_two(markedAt.hour)}:${_two(markedAt.minute)}'
                        '${mark.markedByName.isEmpty ? '' : ' · ${mark.markedByName}'}'
                        '${isSelfMark(mark) ? ' (סימון עצמי)' : ''}',
                        style: TextStyle(
                            fontSize: 13, color: Colors.green.shade800),
                      ),
                  ],
                ),
              ),
              if (pending)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              // Call (06/12/2026): the assignment's one-time contact when it
              // has a phone, else the member's own. Also in read only.
              if (row.callTargets.isNotEmpty)
                IconButton(
                  key: ValueKey('attendance-call-${row.key}'),
                  tooltip: 'התקשרות',
                  icon: Icon(Icons.phone, size: 22, color: Colors.blue.shade700),
                  onPressed: () {
                    Logger.action('tap:attendanceCall', {
                      'memberId': row.memberId,
                      'targets': row.callTargets.length,
                    });
                    confirmAndCall(context, row.callTargets,
                        logId: row.memberId);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The "פקח" dialog (Omer msg 8641): a permanent member ticks who of [event]
/// arrived, in a full-screen dialog that looks exactly like the attendance
/// event screen, without access to that screen.
Future<void> showAttendanceCheckerDialog(BuildContext context, Event event) {
  final roles = context.read<RoleBloc>();
  if (roles.state is RoleInitial) roles.add(const LoadRoles());
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog.fullscreen(
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: ScaffoldMessenger(
          child: Scaffold(
            appBar: AppBar(
              title: Text(event.name),
              centerTitle: true,
              automaticallyImplyLeading: false,
              leading: IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'סגירה',
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
            ),
            body: AttendanceMarkingPanel(event: event),
          ),
        ),
      ),
    ),
  );
}
