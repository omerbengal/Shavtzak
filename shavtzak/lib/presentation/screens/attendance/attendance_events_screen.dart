import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:rxdart/rxdart.dart';

import '../../../core/debug/logger.dart';
import '../../../core/services/environment_service.dart';
import '../../../core/utils/attendance_rules.dart';
import '../../../data/repositories/assignment_repository.dart';
import '../../../data/repositories/event_repository.dart';
import '../../../domain/entities/event.dart';
import '../../bloc/user_selection/user_selection_bloc.dart';
import '../../bloc/user_selection/user_selection_state.dart';

/// "נוכחות באירועים" (02/12/2026): today's events, each with its
/// "X מתוך Y הגיעו"; a tap opens the event's marking screen.
class AttendanceEventsScreen extends StatelessWidget {
  const AttendanceEventsScreen({super.key, this.now});

  /// Tests only: the moment the list is judged at.
  final DateTime Function()? now;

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
        body: StreamBuilder<List<Event>>(
          stream: context.read<EventRepository>().watchEvents(),
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final events =
                attendanceEvents(snapshot.data!, (now ?? DateTime.now)());
            if (events.isEmpty) {
              return const _EmptyEvents();
            }
            return ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: events.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, index) =>
                  _EventCard(key: ValueKey(events[index].id), event: events[index]),
            );
          },
        ),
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

class _EventCard extends StatelessWidget {
  const _EventCard({super.key, required this.event});

  final Event event;

  @override
  Widget build(BuildContext context) {
    final repository = context.read<AssignmentRepository>();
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
          padding: const EdgeInsets.all(14),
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
                    const SizedBox(height: 2),
                    Text(
                      attendanceEventWhen(event),
                      style:
                          TextStyle(fontSize: 13, color: Colors.grey.shade700),
                    ),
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

/// The event's days and its report time, '2.12 · התייצבות 16:00' or
/// '1.12–3.12 · התייצבות 16:00'.
String attendanceEventWhen(Event event) {
  String day(DateTime d) => '${d.day}.${d.month}';
  final first = DateTime(event.startDate.year, event.startDate.month, event.startDate.day);
  final last = DateTime(event.endDate.year, event.endDate.month, event.endDate.day);
  final days = last.isAfter(first) ? '${day(first)}–${day(last)}' : day(first);
  final time = event.assemblyTime.isNotEmpty
      ? event.assemblyTime
      : event.startTime;
  return time.isEmpty ? days : '$days · התייצבות $time';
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
