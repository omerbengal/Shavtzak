import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/debug/logger.dart';
import '../../../../core/services/environment_service.dart';
import '../../../../core/utils/mgr_task_export.dart';
import '../../../../core/utils/team_task_rules.dart';
import '../../../../domain/entities/team_task.dart';
import '../../team_task/widgets/team_task_style.dart';

/// The tasks table of the tab: every task passing the filters, a tap opens
/// a read-only detail sheet.
class MgrTasksTable extends StatelessWidget {
  const MgrTasksTable({
    super.key,
    required this.rows,
    required this.now,
    required this.canOpenInTasks,
    this.fillWidth = false,
  });

  final List<TeamTask> rows;
  final DateTime now;

  /// The viewer has "ניהול משימות": the sheet offers "פתיחה במשימות".
  final bool canOpenInTasks;

  /// Wide window: the table fills its column; phone: it scrolls sideways.
  final bool fillWidth;

  static const List<String> headers = [
    'כותרת',
    'שיוך',
    'אחראי',
    'דחיפות',
    'סטטוס',
    'דדליין',
    'ימי איחור',
    'ימים בלי עדכון',
  ];

  static const Map<int, TableColumnWidth> _widths = {
    0: FlexColumnWidth(2.2),
    1: FlexColumnWidth(1.6),
    2: FlexColumnWidth(1.3),
    3: FlexColumnWidth(0.9),
    4: FlexColumnWidth(1.1),
    5: FlexColumnWidth(0.9),
    6: FlexColumnWidth(0.7),
    7: FlexColumnWidth(0.8),
  };

  static const _line = BorderSide(color: Color(0xFFEEEEEE));

  Widget _text(String text, {bool bold = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            fontWeight: bold ? FontWeight.bold : FontWeight.normal,
            color: color ?? const Color(0xFF212121),
          ),
        ),
      );

  TableRow _row(BuildContext context, TeamTask task) {
    final late = teamTaskDaysLate(task, now);
    final quiet = teamTaskDaysSinceActivity(task, now);
    final deadline = task.deadlineDate;
    final urgency = task.urgency;
    Widget tap(Widget child) => TableRowInkWell(
          onTap: () {
            Logger.action('tap:mgrTaskRow', {'task': task.id});
            showMgrTaskDetail(context, task, now: now, canOpenInTasks: canOpenInTasks);
          },
          child: child,
        );
    return TableRow(
      key: ValueKey('mgr-row-${task.id}'),
      children: [
        tap(_text(task.title, bold: true)),
        tap(_text(teamTaskLinkLabel(task))),
        tap(_text(teamTaskOwnerNames(task).join(', '))),
        tap(_text(
          urgency.hebrewLabel,
          bold: urgency == TeamTaskUrgency.high,
          color: urgency == TeamTaskUrgency.normal ? null : TeamTaskStyle.urgencyColor(urgency),
        )),
        tap(_text(task.status == TeamTaskStatus.done && task.completedAt != null
            ? '${task.status.hebrewLabel} ${mgrDate(task.completedAt!)}'
            : task.status.hebrewLabel)),
        tap(_text(deadline == null
            ? ''
            : '${deadline.day.toString().padLeft(2, '0')}.${deadline.month.toString().padLeft(2, '0')}')),
        tap(_text(late == 0 ? '' : '$late', bold: true, color: const Color(0xFFC62828))),
        tap(_text(!task.status.isActive ? '' : (quiet == 0 ? 'היום' : '$quiet'))),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final table = Table(
      key: const Key('mgr-tasks-table'),
      columnWidths: _widths,
      border: const TableBorder(horizontalInside: _line),
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      children: [
        TableRow(
          decoration: const BoxDecoration(color: Color(0xFFF5F7FA)),
          children: [for (final h in headers) _text(h, bold: true)],
        ),
        for (final task in rows) _row(context, task),
      ],
    );
    final body = rows.isEmpty
        ? const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('אין משימות', style: TextStyle(color: Colors.grey))),
          )
        : table;
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        boxShadow: const [BoxShadow(color: Color(0x2E000000), blurRadius: 3, offset: Offset(0, 1))],
      ),
      clipBehavior: Clip.antiAlias,
      child: fillWidth || rows.isEmpty
          ? body
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(width: 860, child: body),
            ),
    );
  }
}

/// A task's details, read only (the managers screen never writes): its
/// fields and its whole log; with "ניהול משימות" also "פתיחה במשימות".
Future<void> showMgrTaskDetail(
  BuildContext context,
  TeamTask task, {
  required DateTime now,
  required bool canOpenInTasks,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(sheetContext).size.height * 0.85),
        child: MgrTaskDetail(
          task: task,
          now: now,
          onOpenInTasks: canOpenInTasks
              ? () {
                  Logger.action('tap:mgrOpenInTasks', {'task': task.id});
                  Navigator.of(sheetContext).pop();
                  final prefix = EnvironmentService.instance.routePrefix;
                  context.go('$prefix/team-tasks?task=${task.id}');
                }
              : null,
        ),
      ),
    ),
  );
}

class MgrTaskDetail extends StatelessWidget {
  const MgrTaskDetail({super.key, required this.task, required this.now, this.onOpenInTasks});

  final TeamTask task;
  final DateTime now;
  final VoidCallback? onOpenInTasks;

  Widget _kv(String key, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Text.rich(TextSpan(children: [
          TextSpan(text: '$key: ', style: const TextStyle(color: Color(0xFF616161))),
          TextSpan(text: value),
        ])),
      );

  @override
  Widget build(BuildContext context) {
    final deadline = mgrExportRow(task, now)[4];
    return SingleChildScrollView(
      key: const Key('mgr-task-detail'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(task.title,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'סגירה',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          _kv('שיוך', teamTaskLinkLabel(task)),
          _kv('אחראים', teamTaskOwnerNames(task).join(', ')),
          _kv('דחיפות', task.urgency.hebrewLabel),
          _kv('סטטוס', task.status.hebrewLabel),
          _kv('דדליין', deadline.isEmpty ? 'אין' : deadline),
          _kv('נוצרה', mgrDate(task.createdAt)),
          if (task.description.trim().isNotEmpty) _kv('פירוט', task.description.trim()),
          const SizedBox(height: 12),
          const Text('יומן עדכונים', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          if (task.updates.isEmpty)
            const Text('אין עדיין עדכונים', style: TextStyle(color: Color(0xFF9E9E9E)))
          else
            for (final entry in task.updates)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [mgrDate(entry.at), if (entry.byName != null) entry.byName!].join(' · '),
                      style: const TextStyle(fontSize: 12, color: Color(0xFF757575)),
                    ),
                    Text(entry.text),
                  ],
                ),
              ),
          if (onOpenInTasks != null) ...[
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('mgr-open-in-tasks'),
                onPressed: onOpenInTasks,
                icon: const Icon(Icons.open_in_new),
                label: const Text('פתיחה במשימות'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
