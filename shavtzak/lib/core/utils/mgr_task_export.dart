import 'package:excel/excel.dart';

import '../../domain/entities/team_task.dart';
import 'israel_calendar.dart';
import 'mgr_task_stats.dart';
import 'team_task_rules.dart';

/// The export of the "משימות" tab in מסך מנהלים (29/11/2026): the Excel file
/// and the rows of the table image, both with Yuval's columns in her order
/// (msg 7309).

const List<String> mgrExportColumns = [
  // The task's number (מס"ד, 01/12/2026), first.
  'מס"ד',
  'שיוך',
  'כותרת',
  'אחראי',
  'דחיפות',
  'דדליין',
  'פירוט',
  'עדכון אחרון',
  'נוצרה',
  'ימים בלי עדכון',
  'ימי איחור',
];

String _two(int n) => n.toString().padLeft(2, '0');

/// [at]'s Israel date as dd.MM.yyyy.
String mgrDate(DateTime at) {
  final p = IsraelCalendar.calendarParts(at);
  return '${_two(p.day)}.${_two(p.month)}.${p.year}';
}

/// The cells of [task] under [mgrExportColumns].
List<String> mgrExportRow(TeamTask task, DateTime now) {
  final deadline = task.deadlineDate;
  final last = task.updates.isEmpty ? null : task.updates.first;
  final late = teamTaskDaysLate(task, now);
  return [
    task.serial?.toString() ?? '',
    teamTaskLinkLabel(task),
    task.title,
    teamTaskOwnerNames(task).join(', '),
    task.urgency.hebrewLabel,
    deadline == null ? '' : '${_two(deadline.day)}.${_two(deadline.month)}.${deadline.year}',
    task.description.trim(),
    last == null ? '' : '${mgrDate(last.at)} ${last.text.trim()}',
    mgrDate(task.createdAt),
    task.status.isActive ? '${teamTaskDaysSinceActivity(task, now)}' : '',
    late == 0 ? '' : '$late',
  ];
}

/// The active filters in words: "בלי סינון", or the selected columns, the
/// owner and the link joined with " + ".
String mgrFilterLabel(
  MgrTaskFilter filter, {
  required String Function(String id) ownerName,
  required String Function(String key) linkName,
}) {
  if (filter.isEmpty) return 'בלי סינון';
  return [
    for (final chart in MgrChart.values)
      if (filter.selected[chart] case final column?) '${chart.title}: ${chart.columns[column]}',
    if (filter.ownerIds.isNotEmpty) 'אחראי: ${filter.ownerIds.map(ownerName).join(', ')}',
    if (filter.linkKeys.isNotEmpty) 'שיוך: ${filter.linkKeys.map(linkName).join(', ')}',
  ].join(' + ');
}

/// The file name of an export of [title] on [now]'s date.
String mgrExportFileName(String title, DateTime now) => '$title ${mgrDate(now)}.xlsx';

final CellStyle _titleStyle = CellStyle(bold: true, fontSize: 14, fontFamily: 'Rubik');

final CellStyle _headerStyle = CellStyle(
  bold: true,
  fontSize: 12,
  fontFamily: 'Rubik',
  horizontalAlign: HorizontalAlign.Center,
  verticalAlign: VerticalAlign.Center,
  textWrapping: TextWrapping.WrapText,
);

final CellStyle _cellStyle = CellStyle(
  fontSize: 11,
  fontFamily: 'Rubik',
  horizontalAlign: HorizontalAlign.Right,
  verticalAlign: VerticalAlign.Center,
  textWrapping: TextWrapping.WrapText,
);

const List<double> _widths = [8, 24, 34, 22, 10, 12, 40, 44, 12, 12, 10];

/// The xlsx of [rows]: row 1 "title · date · filters", row 2 the
/// headers, then one row per task; a right-to-left sheet.
List<int> buildMgrTaskExcel({
  required String title,
  required String filterLabel,
  required DateTime now,
  required List<TeamTask> rows,
}) {
  final excel = Excel.createExcel();
  const sheetName = 'משימות';
  excel.rename(excel.getDefaultSheet()!, sheetName);
  final sheet = excel[sheetName];
  sheet.isRTL = true;
  Data cell(int column, int row) =>
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: column, rowIndex: row));

  cell(0, 0)
    ..value = TextCellValue('$title · ${mgrDate(now)} · $filterLabel')
    ..cellStyle = _titleStyle;
  for (var column = 0; column < mgrExportColumns.length; column++) {
    sheet.setColumnWidth(column, _widths[column]);
    cell(column, 1)
      ..value = TextCellValue(mgrExportColumns[column])
      ..cellStyle = _headerStyle;
  }
  for (var row = 0; row < rows.length; row++) {
    final values = mgrExportRow(rows[row], now);
    for (var column = 0; column < values.length; column++) {
      final text = values[column];
      final number = column == 0 || column >= 9 ? int.tryParse(text) : null;
      cell(column, row + 2)
        ..value = number != null ? IntCellValue(number) : TextCellValue(text)
        ..cellStyle = _cellStyle;
    }
  }
  excel.setDefaultSheet(sheetName);
  return excel.encode()!;
}
