import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/debug/logger.dart';
import '../../../core/utils/shamap_change_rules.dart';
import '../../../data/repositories/assignment_repository.dart';
import '../../../data/repositories/event_repository.dart';
import '../../../domain/entities/event.dart';
import '../../../domain/entities/category.dart';
import '../../../domain/entities/shamap_change.dart';
import '../../bloc/category/category_bloc.dart';
import '../../bloc/category/category_event.dart';
import '../../bloc/category/category_state.dart';
import '../attendance/attendance_events_screen.dart'
    show AttendanceHomeButton, attendanceEventDays, displayLocation;
import '../task/task_style.dart';
import '../team_task/widgets/team_task_style.dart' show TeamTaskStyle;

/// "שינויים לשמ"פ" (02/12/2026, Omer msg 8457; spec
/// docs/superpowers/specs/2026-12-02-shmp-changes-design.md): every change
/// that touches a non-permanent member in an event marked "להתריע על שינויים
/// בשיבוצים", grouped by event. Whoever enters the reserve days ticks a row
/// once it is handled: it disappears for everyone, with 5 seconds to undo.
class ShamapChangesScreen extends StatefulWidget {
  const ShamapChangesScreen({super.key});

  /// How long the undo snackbar stays (Omer: "5 שניות של undo").
  static const undoDuration = Duration(seconds: 5);

  @override
  State<ShamapChangesScreen> createState() => _ShamapChangesScreenState();
}

class _ShamapChangesScreenState extends State<ShamapChangesScreen> {
  late final Stream<List<ShamapChange>> _changes;
  late final Stream<List<Event>> _events;
  bool _showHandled = false;

  /// Ticks and unticks made here that the stream has not brought back yet.
  final Map<String, bool> _pending = {};

  @override
  void initState() {
    super.initState();
    _changes = context.read<AssignmentRepository>().watchShamapChanges();
    _events = context.read<EventRepository>().watchEvents();
    final categories = context.read<CategoryBloc>();
    if (categories.state is! CategoriesLoaded &&
        categories.state is! CategoryLoading) {
      categories.add(const LoadCategories());
    }
  }

  Future<void> _send(ShamapChange change, bool handled) async {
    try {
      await context
          .read<AssignmentRepository>()
          .setShamapChangeHandled(change.id, handled);
    } catch (error) {
      Logger.warning('shamapChangeHandledFailed',
          {'changeId': change.id, 'error': '$error'});
      if (!mounted) return;
      setState(() => _pending.remove(change.id));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text('הסימון של ${change.memberName} לא נשמר, נסו שוב')),
      );
    }
  }

  void _setHandled(ShamapChange change, bool handled) {
    Logger.action('toggle:shamapChangeHandled',
        {'changeId': change.id, 'handled': handled});
    setState(() => _pending[change.id] = handled);
    _send(change, handled);
    if (!handled) return;
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        key: const Key('shamap-undo-snackbar'),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        // A narrow pill, also on a wide desktop window (Omer, msg 8497).
        width: math.min(360, MediaQuery.sizeOf(context).width - 32),
        duration: ShamapChangesScreen.undoDuration,
        content: Text('${change.memberName} סומן/ה כמטופל/ת'),
        action: SnackBarAction(
          label: 'ביטול',
          onPressed: () {
            Logger.action('tap:undoShamapChange', {'changeId': change.id});
            if (!mounted) return;
            setState(() => _pending[change.id] = false);
            _send(change, false);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('שינויים לשמ"פ'),
          centerTitle: true,
          automaticallyImplyLeading: false,
          actions: const [AttendanceHomeButton()],
        ),
        body: BlocBuilder<CategoryBloc, CategoryState>(
          builder: (context, categoryState) {
            final loaded =
                categoryState is CategoriesLoaded ? categoryState : null;
            final all = <Category>[
              ...?loaded?.activeCategories,
              ...?loaded?.archivedCategories,
            ];
            int? colorOf(String? id) =>
                all.where((c) => c.id == id).firstOrNull?.colorValue;
            return StreamBuilder<List<Event>>(
              stream: _events,
              builder: (context, eventsSnapshot) {
                final events = {
                  for (final event in eventsSnapshot.data ?? const <Event>[])
                    event.id: event,
                };
                return StreamBuilder<List<ShamapChange>>(
                  stream: _changes,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Center(
                        child: Text('לא הצלחנו לטעון את השינויים',
                            style: TextStyle(color: Colors.grey.shade700)),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final changes = snapshot.data!;
                    // A tick the stream now carries needs no overlay any more.
                    for (final change in changes) {
                      if (_pending[change.id] == change.handled) {
                        _pending.remove(change.id);
                      }
                    }
                    final open = openShamapCount(changes, pending: _pending);
                    final groups = groupShamapChanges(changes,
                        showHandled: _showHandled, pending: _pending);
                    return Column(
                      children: [
                        _TopBar(
                          open: open,
                          showHandled: _showHandled,
                          onShowHandled: (value) {
                            Logger.action(
                                'toggle:shamapShowHandled', {'on': value});
                            setState(() => _showHandled = value);
                          },
                        ),
                        Expanded(
                          child: groups.isEmpty
                              ? const _Empty()
                              : ListView(
                                  padding:
                                      const EdgeInsets.fromLTRB(12, 4, 12, 88),
                                  children: [
                                    for (final group in groups)
                                      _EventSection(
                                        key: ValueKey(
                                            'shamap-event-${group.eventId}'),
                                        group: group,
                                        event: events[group.eventId],
                                        color: colorOf(group.categoryId),
                                        onHandled: _setHandled,
                                      ),
                                  ],
                                ),
                        ),
                      ],
                    );
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.open,
    required this.showHandled,
    required this.onShowHandled,
  });

  final int open;
  final bool showHandled;
  final ValueChanged<bool> onShowHandled;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              open == 0
                  ? 'אין שינויים פתוחים'
                  : open == 1
                      ? 'שינוי אחד פתוח'
                      : '$open שינויים פתוחים',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const Text('הצג מטופלים'),
          Switch(
            key: const Key('shamap-show-handled'),
            value: showHandled,
            onChanged: onShowHandled,
          ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.task_alt, size: 56, color: Colors.grey.shade400),
            const SizedBox(height: 12),
            const Text('אין שינויים לטפל בהם', style: TextStyle(fontSize: 18)),
            const SizedBox(height: 4),
            Text(
              'כאן מופיעים שינויים לחברי צוות לא קבועים, באירועים שסומן בהם "להתריע על שינויים בשיבוצים"',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }
}

/// One event: a header tinted with its category's colour (as on the
/// attendance and team tasks screens) and its rows, newest first.
class _EventSection extends StatelessWidget {
  const _EventSection({
    super.key,
    required this.group,
    required this.event,
    required this.color,
    required this.onHandled,
  });

  final ShamapEventGroup group;

  /// The live event, for its details in the header; null once deleted.
  final Event? event;
  final int? color;
  final void Function(ShamapChange change, bool handled) onHandled;

  @override
  Widget build(BuildContext context) {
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
            color: TeamTaskStyle.categoryHeader(color),
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 8),
            child: _EventHeader(
              name: group.eventName,
              event: event,
              deleted: shamapGroupEventDeleted(group),
            ),
          ),
          for (var i = 0; i < group.changes.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _ChangeRow(
              key: ValueKey('shamap-change-${group.changes[i].id}'),
              change: group.changes[i],
              onHandled: onHandled,
            ),
          ],
        ],
      ),
    );
  }
}

class _ChangeRow extends StatelessWidget {
  const _ChangeRow({super.key, required this.change, required this.onHandled});

  final ShamapChange change;
  final void Function(ShamapChange change, bool handled) onHandled;

  @override
  Widget build(BuildContext context) {
    final handled = change.handled;
    final muted = Colors.grey.shade600;
    final lines = shamapChangeLines(change);
    return Opacity(
      opacity: handled ? 0.6 : 1,
      child: InkWell(
        onTap: () => onHandled(change, !handled),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 12, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: handled,
                onChanged: (value) => onHandled(change, value ?? false),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 10),
                    Text(
                      change.memberName,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        decoration: handled ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    for (final line in lines) _LineView(line: line),
                    if (handled) ...[
                      const SizedBox(height: 2),
                      Text(shamapHandledLine(change),
                          style: TextStyle(fontSize: 12, color: muted)),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The event's name and, under it inside the tinted header, its details
/// (Omer, msg 8487): days, place, hours. A deleted event shows its name only.
class _EventHeader extends StatelessWidget {
  const _EventHeader(
      {required this.name, required this.event, required this.deleted});

  final String name;
  final Event? event;

  /// The rows say the event was deleted (Omer, msg 8667): a red tag.
  final bool deleted;

  @override
  Widget build(BuildContext context) {
    final current = event;
    const detail = TextStyle(fontSize: 12, color: TaskStyle.neutralText);
    final location = current == null ? '' : displayLocation(current.location);
    final times = current == null ? '' : shamapEventTimes(current);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          (current?.name ?? name).isEmpty ? 'אירוע' : (current?.name ?? name),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        if (deleted) ...[
          const SizedBox(height: 4),
          Container(
            key: const ValueKey('shamap-event-deleted'),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.red.shade50,
              border: Border.all(color: Colors.red.shade300),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.delete_outline, size: 14, color: Colors.red.shade700),
                const SizedBox(width: 4),
                Text(
                  'האירוע נמחק',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.red.shade700,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (current != null) ...[
          const SizedBox(height: 2),
          Text(
            [
              'תאריך: ${shamapLtr(attendanceEventDays(current))}',
              if (location.isNotEmpty) 'מיקום: $location',
            ].join(' · '),
            style: detail,
          ),
          if (times.isNotEmpty) Text(times, style: detail),
        ],
      ],
    );
  }
}

/// One change of a row (Omer, msg 8502): "label: before ← after", each value
/// kept whole (never broken inside a date range), the old value red and the
/// new one green and bold, and under it, grey, who made it and when.
class _LineView extends StatelessWidget {
  const _LineView({required this.line});

  final ShamapChangeLine line;

  @override
  Widget build(BuildContext context) {
    final muted = Colors.grey.shade600;
    final mark = shamapMarkLine(line.mark);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('${line.label}:',
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600)),
              Text(
                line.before,
                // The app's usual red / green (Omer, msg 8509).
                style: TextStyle(fontSize: 14, color: Colors.red.shade700),
              ),
              // Points from the old value to the new one: left in RTL.
              Icon(Icons.arrow_forward, size: 16, color: muted),
              Text(
                line.after,
                style: TextStyle(
                  fontSize: 14,
                  color: line.alarm ? Colors.red.shade700 : Colors.green.shade700,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          if (mark.isNotEmpty)
            Text(mark, style: TextStyle(fontSize: 12, color: muted)),
        ],
      ),
    );
  }
}
