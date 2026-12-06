import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:rxdart/rxdart.dart';

import '../../../core/debug/logger.dart';
import '../../../core/services/environment_service.dart';
import '../../../core/utils/attendance_rules.dart';
import '../../../data/repositories/assignment_repository.dart';
import '../../../data/repositories/event_repository.dart';
import '../../../domain/entities/category.dart';
import '../../../domain/entities/event.dart';
import '../../bloc/category/category_bloc.dart';
import '../../bloc/category/category_event.dart';
import '../../bloc/category/category_state.dart';
import '../../bloc/user_selection/user_selection_bloc.dart';
import '../../bloc/user_selection/user_selection_state.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/map_location_picker.dart' show MapLocationResult;
import '../event/widgets/event_items_icons_row.dart';
import '../task/task_style.dart';
import '../team_task/widgets/team_task_style.dart' show TeamTaskStyle;

/// "נוכחות באירועים" (02/12/2026): today's events under their categories,
/// each card with its hours, location, what the event has and its
/// "X מתוך Y הגיעו"; a search over the name, the category and the location
/// (Omer, msg 8414). A tap opens the event's marking screen. At the bottom a
/// folded "אירועי עבר" section (msg 8616): events whose last day has passed
/// or that ended today (their estimated team end, msg 10146), newest first, [pastPageSize] at a time, opening the same screen read only.
class AttendanceEventsScreen extends StatefulWidget {
  const AttendanceEventsScreen({super.key, this.now});

  /// Tests only: the moment the list is judged at.
  final DateTime Function()? now;

  @override
  State<AttendanceEventsScreen> createState() => _AttendanceEventsScreenState();
}

/// How many past events the section shows before "הצג עוד".
const int pastPageSize = 20;

class _AttendanceEventsScreenState extends State<AttendanceEventsScreen> {
  final _searchController = TextEditingController();
  String _query = '';
  bool _pastExpanded = false;
  int _pastShown = pastPageSize;
  late final Stream<List<Event>> _events;

  /// Rebuilds when the next of today's events ends, so it moves to
  /// "אירועי עבר" while the list is open (msg 10146).
  Timer? _endTimer;
  DateTime? _endTimerAt;

  void _scheduleEndRefresh(DateTime? next, DateTime now) {
    if (next == _endTimerAt) return;
    _endTimer?.cancel();
    _endTimerAt = next;
    if (next == null) return;
    _endTimer = Timer(
        next.difference(asWallFields(now)) + const Duration(seconds: 1), () {
      _endTimerAt = null;
      if (mounted) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    _events = context.read<EventRepository>().watchEvents();
    final categories = context.read<CategoryBloc>();
    if (categories.state is! CategoriesLoaded &&
        categories.state is! CategoryLoading) {
      categories.add(const LoadCategories());
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _endTimer?.cancel();
    super.dispose();
  }

  Widget _searchField() => AppTextField(
        controller: _searchController,
        decoration: InputDecoration(
          hintText: 'חיפוש אירוע, קטגוריה או מיקום',
          prefixIcon: const Icon(Icons.search),
          isDense: true,
          border: const OutlineInputBorder(),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear),
                  tooltip: 'נקה חיפוש',
                  onPressed: () {
                    Logger.action('tap:clearAttendanceEventsSearch');
                    setState(() {
                      _searchController.clear();
                      _query = '';
                    });
                  },
                ),
        ),
        onChanged: (value) => setState(() => _query = value),
      );

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('נוכחות באירועים'),
          centerTitle: true,
          automaticallyImplyLeading: false,
          actions: const [AttendanceHomeButton()],
        ),
        body: BlocBuilder<CategoryBloc, CategoryState>(
          builder: (context, categoryState) {
            final loaded = categoryState is CategoriesLoaded ? categoryState : null;
            final active = loaded?.activeCategories ?? const <Category>[];
            final all = [...active, ...?loaded?.archivedCategories];
            String? categoryName(String? id) =>
                all.where((c) => c.id == id).firstOrNull?.name;
            return StreamBuilder<List<Event>>(
              stream: _events,
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final now = (widget.now ?? DateTime.now)();
                final today = attendanceEvents(snapshot.data!, now);
                final past = pastAttendanceEvents(snapshot.data!, now);
                _scheduleEndRefresh(nextEventEnd(today, now), now);
                if (today.isEmpty && past.isEmpty) return const _EmptyEvents();
                bool matches(Event event) => attendanceEventMatches(
                      event,
                      query: _query,
                      categoryName: categoryName(event.categoryId),
                      location: displayLocation(event.location),
                    );
                final groups =
                    groupAttendanceEvents(today.where(matches).toList(), active);
                final pastShown = past.where(matches).toList();
                final searching = _query.trim().isNotEmpty;
                // A search opens the section, so its matches are seen.
                final pastOpen = _pastExpanded || searching;
                final pastVisible = pastShown.take(_pastShown).toList();
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: _searchField(),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                        children: [
                          if (groups.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Center(
                                child: Text(
                                  today.isEmpty
                                      ? 'אין היום אירועים'
                                      : 'לא נמצאו אירועים היום',
                                  style: TextStyle(color: Colors.grey.shade700),
                                ),
                              ),
                            ),
                          for (final group in groups)
                            _CategorySection(
                              key: ValueKey(
                                  'attendance-category-${group.category?.id ?? 'none'}'),
                              group: group,
                            ),
                          if (past.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            _PastHeader(
                              count: pastShown.length,
                              expanded: pastOpen,
                              onToggle: searching
                                  ? null
                                  : () {
                                      Logger.action('toggle:attendancePast',
                                          {'on': !_pastExpanded});
                                      setState(() => _pastExpanded = !_pastExpanded);
                                    },
                            ),
                            if (pastOpen) ...[
                              const SizedBox(height: 8),
                              if (pastShown.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Center(
                                    child: Text('לא נמצאו אירועי עבר',
                                        style: TextStyle(
                                            color: Colors.grey.shade700)),
                                  ),
                                ),
                              for (final event in pastVisible)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: _EventCard(
                                    key: ValueKey('past-${event.id}'),
                                    event: event,
                                    categoryName: categoryName(event.categoryId),
                                  ),
                                ),
                              if (pastShown.length > pastVisible.length)
                                Center(
                                  child: TextButton.icon(
                                    onPressed: () {
                                      Logger.action('tap:attendancePastMore');
                                      setState(() => _pastShown += pastPageSize);
                                    },
                                    icon: const Icon(Icons.expand_more),
                                    label: Text(
                                        'הצג עוד (${pastShown.length - pastVisible.length})'),
                                  ),
                                ),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// The folded "אירועי עבר" header, as "אירועים שעברו" on the member's
/// assignments screen. [onToggle] null = held open (a search is on).
class _PastHeader extends StatelessWidget {
  const _PastHeader({
    required this.count,
    required this.expanded,
    required this.onToggle,
  });

  final int count;
  final bool expanded;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final color = Colors.grey.shade600;
    return Material(
      color: Colors.grey.shade100,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: const Key('attendance-past-header'),
        borderRadius: BorderRadius.circular(8),
        onTap: onToggle,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Text(
                'אירועי עבר',
                style: TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w600, color: color),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withAlpha((255 * 0.15).round()),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: color),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'לצפייה בלבד',
                style: TextStyle(fontSize: 12, color: color),
              ),
              const Spacer(),
              AnimatedRotation(
                turns: expanded ? 0.5 : 0.0,
                duration: const Duration(milliseconds: 200),
                child: Icon(Icons.keyboard_arrow_down, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One category: a header tinted with its colour (as on the team tasks
/// screen) and its events' cards under it.
class _CategorySection extends StatelessWidget {
  const _CategorySection({super.key, required this.group});

  final AttendanceEventGroup group;

  @override
  Widget build(BuildContext context) {
    final count = group.events.length;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: TaskStyle.stageCard,
        border: Border.all(
          color: TaskStyle.stageCardBorder,
          width: TaskStyle.stageCardBorderWidth,
        ),
        borderRadius: BorderRadius.circular(TaskStyle.stageCardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: TeamTaskStyle.categoryHeader(group.category?.colorValue),
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    group.title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  count == 1 ? 'אירוע אחד' : '$count אירועים',
                  style: const TextStyle(
                    fontSize: TaskStyle.rowMetaSize,
                    color: TaskStyle.neutralText,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Column(
              children: [
                for (final event in group.events)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _EventCard(key: ValueKey(event.id), event: event),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyEvents extends StatelessWidget {
  const _EmptyEvents();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.event_available, size: 56, color: Colors.grey.shade400),
            const SizedBox(height: 12),
            const Text('אין היום אירועים', style: TextStyle(fontSize: 18)),
            const SizedBox(height: 4),
            Text(
              'אירוע מופיע כאן בימים שלו, מתחילת היום',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }
}

/// An event's card, with what the admin event card shows (name, what the
/// event has, date, location, hours, participants, comments) and the meter.
class _EventCard extends StatelessWidget {
  const _EventCard({super.key, required this.event, this.categoryName});

  final Event event;

  /// Shown on a past event's card, which is not under a category header.
  final String? categoryName;

  Widget _field(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: const TextStyle(
                  fontSize: 10, color: Colors.grey, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 2),
            Text(value,
                style: const TextStyle(fontSize: 13, color: Colors.black87)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final repository = context.read<AssignmentRepository>();
    final location = displayLocation(event.location);
    final times = eventTimeFields(event);
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          Logger.action('open:attendanceEvent', {'eventId': event.id});
          context.go(
              '${EnvironmentService.instance.routePrefix}/attendance/${event.id}');
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      event.name,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    // What the event has ("מה יש באירוע").
                    EventItemsIconsRow(choices: event.items),
                    const SizedBox(height: 4),
                    if (categoryName != null) _field('קטגוריה', categoryName!),
                    _field('תאריך', attendanceEventDays(event)),
                    if (location.isNotEmpty) _field('מיקום', location),
                    if (times.isNotEmpty) _field('שעות', times),
                    if (event.participantsSummary != null)
                      _field('כמות משתתפים', event.participantsSummary!),
                    if (event.comments.isNotEmpty)
                      _field('הערות', event.comments),
                    const SizedBox(height: 8),
                    StreamBuilder<AttendanceCount>(
                      stream: Rx.combineLatest2(
                        repository.watchAssignmentsByEvent(event.id),
                        repository.watchEventAttendance(event.id),
                        (assignments, attendance) =>
                            countRows(attendanceRows(assignments, attendance)),
                      ),
                      builder: (context, snapshot) => AttendanceMeter(
                        count: snapshot.data,
                        label: 'הגיעו',
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_left),
            ],
          ),
        ),
      ),
    );
  }
}

/// "X מתוך Y <label>" with a bar under it; a spinner until [count] comes.
class AttendanceMeter extends StatelessWidget {
  const AttendanceMeter({
    super.key,
    required this.count,
    required this.label,
    this.dense = false,
  });

  final AttendanceCount? count;
  final String label;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final value = count;
    if (value == null) {
      return const SizedBox(
        height: 16,
        width: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final complete = value.total > 0 && value.arrived == value.total;
    final color = complete ? Colors.green : Colors.blue;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value.total == 0
              ? 'אין משובצים'
              : '${value.arrived} מתוך ${value.total} $label',
          style: TextStyle(
            fontSize: dense ? 12 : 14,
            fontWeight: FontWeight.w600,
            color: color.shade800,
          ),
        ),
        if (value.total > 0) ...[
          const SizedBox(height: 4),
          SizedBox(
            width: dense ? 140 : double.infinity,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: value.fraction,
                minHeight: dense ? 5 : 7,
                backgroundColor: Colors.grey.shade300,
                valueColor: AlwaysStoppedAnimation(color.shade600),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The event's days: '2.12' or '1.12–3.12'.
String attendanceEventDays(Event event) {
  String day(DateTime d) => '${d.day}.${d.month}';
  final first =
      DateTime(event.startDate.year, event.startDate.month, event.startDate.day);
  final last =
      DateTime(event.endDate.year, event.endDate.month, event.endDate.day);
  return last.isAfter(first) ? '${day(first)}–${day(last)}' : day(first);
}

/// The event's times as the admin event card writes them.
String eventTimeFields(Event event) => [
      if (event.assemblyTime.isNotEmpty) 'התייצבות: ${event.assemblyTime}',
      if (event.startTime.isNotEmpty) 'התכנסות: ${event.startTime}',
      if (event.actualShowStartTime.isNotEmpty)
        'תחילת מופע: ${event.actualShowStartTime}',
      if (event.endTime.isNotEmpty) 'סיום מופע משוער: ${event.endTime}',
      if (event.teamEndTime.isNotEmpty)
        'סיום צוות משוער: ${event.teamEndTime}',
    ].join(' | ');

/// A location as the cards show it: a map pick without its coordinates.
String displayLocation(String location) {
  if (location.contains('||')) {
    final stripped = MapLocationResult.stripCoordinates(location);
    if (stripped.isNotEmpty) return stripped;
  }
  return location;
}

/// Home: the admin home for an admin, the choice home otherwise.
class AttendanceHomeButton extends StatelessWidget {
  const AttendanceHomeButton({super.key});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.home),
      tooltip: 'בית',
      iconSize: 24,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      constraints: const BoxConstraints(minWidth: 56, minHeight: 44),
      onPressed: () {
        final state = context.read<UserSelectionBloc>().state;
        final isAdmin = state is UserAuthenticated && state.isAdmin;
        Logger.action('tap:home', {'from': 'attendance', 'isAdmin': isAdmin});
        final prefix = EnvironmentService.instance.routePrefix;
        context.go(isAdmin ? '$prefix/admin' : '$prefix/choice');
      },
    );
  }
}
