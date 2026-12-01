import 'package:flutter/material.dart';

import '../../../../core/debug/logger.dart';
import '../../../../core/utils/mgr_task_export.dart';
import '../../../../core/utils/team_task_rules.dart';
import '../../../../domain/entities/team_task.dart';
import '../../team_task/widgets/team_task_sheet.dart';
import '../../team_task/widgets/team_task_style.dart';

/// The tasks table of the tab: every task passing the filters. A tap opens
/// the task's own card, as in "משימות" (Omer, msg 7355): editable for a
/// member with "ניהול משימות", read only for the rest (the tab's
/// [TeamTaskBloc] decides).
class MgrTasksTable extends StatelessWidget {
  const MgrTasksTable({
    super.key,
    required this.rows,
    required this.now,
    this.fillWidth = false,
  });

  final List<TeamTask> rows;
  final DateTime now;

  /// Wide window: the table fills its column; phone: it scrolls sideways.
  final bool fillWidth;

  static const List<String> headers = [
    'מס"ד',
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
    0: FlexColumnWidth(0.6),
    1: FlexColumnWidth(2.2),
    2: FlexColumnWidth(1.6),
    3: FlexColumnWidth(1.3),
    4: FlexColumnWidth(0.9),
    5: FlexColumnWidth(1.1),
    6: FlexColumnWidth(0.9),
    7: FlexColumnWidth(0.7),
    8: FlexColumnWidth(0.8),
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
            showTeamTaskSheet(context, task.id);
          },
          child: child,
        );
    return TableRow(
      key: ValueKey('mgr-row-${task.id}'),
      children: [
        tap(_text(task.serial?.toString() ?? '', color: const Color(0xFF757575))),
        tap(_text(task.title, bold: true)),
        tap(_text(teamTaskLinkLabel(task))),
        tap(Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: MgrOwnersText(task: task, style: const TextStyle(fontSize: 13)),
        )),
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
              child: SizedBox(width: 910, child: body),
            ),
    );
  }
}

/// A task's owners, comma separated, each permanent one with the app's blue
/// shield (Omer, msg 7365: every member list has it).
class MgrOwnersText extends StatelessWidget {
  const MgrOwnersText({super.key, required this.task, this.style});

  final TeamTask task;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final owners = teamTaskOwnerChips(task);
    return Text.rich(
      TextSpan(children: [
        for (final (i, owner) in owners.indexed) ...[
          if (i > 0) const TextSpan(text: ', '),
          TextSpan(text: owner.name),
          if (owner.permanent)
            const WidgetSpan(alignment: PlaceholderAlignment.middle, child: PermanentMemberMark()),
        ],
      ]),
      style: style,
    );
  }
}
