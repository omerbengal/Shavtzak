import 'package:flutter/material.dart';

import '../../../../core/debug/logger.dart';
import '../../../../core/services/task_import_files.dart';
import '../../../../core/utils/mgr_task_export.dart';
import '../../../../domain/entities/team_task.dart';
import '../../../widgets/share_preview_dialog.dart';
import 'mgr_tasks_table.dart';

/// What one export holds: the card's (or the table's) name, the active
/// filters in words and its rows, already in order.
class MgrExport {
  const MgrExport({required this.title, required this.filterLabel, required this.rows});

  final String title;
  final String filterLabel;
  final List<TeamTask> rows;
}

/// The "Excel" and "תמונה" buttons of a card or of the table.
class MgrExportButtons extends StatelessWidget {
  const MgrExportButtons({
    super.key,
    required this.keyName,
    required this.export,
    required this.now,
    this.files = const BrowserTaskImportFiles(),
  });

  final String keyName;
  final MgrExport Function() export;
  final DateTime now;
  final TaskImportFiles files;

  Widget _button(String key, String label, IconData icon, Color color, VoidCallback onTap) {
    return OutlinedButton.icon(
      key: Key(key),
      onPressed: onTap,
      icon: Icon(icon, size: 16, color: color),
      label: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12)),
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: color),
        visualDensity: const VisualDensity(horizontal: -3, vertical: -3),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _button('mgr-excel-$keyName', 'Excel', Icons.download, const Color(0xFF2E7D32), () {
          final data = export();
          Logger.action('tap:mgrExcel', {'card': keyName, 'rows': data.rows.length});
          files.saveXlsx(
            buildMgrTaskExcel(
                title: data.title, filterLabel: data.filterLabel, now: now, rows: data.rows),
            mgrExportFileName(data.title, now),
          );
        }),
        const SizedBox(width: 6),
        _button('mgr-image-$keyName', 'תמונה', Icons.image_outlined, const Color(0xFF1976D2), () {
          final data = export();
          Logger.action('tap:mgrImage', {'card': keyName, 'rows': data.rows.length});
          showMgrTableImage(context, data, now);
        }),
      ],
    );
  }
}

/// Opens the share preview with ONE picture of [data]'s table, every row,
/// as tall as needed (Omer, msg 7340: never split into pages).
Future<void> showMgrTableImage(BuildContext context, MgrExport data, DateTime now) {
  return showDialog<void>(
    context: context,
    builder: (_) => SharePreviewDialog(
      card: MgrTableImage(data: data, now: now),
      appBarTitle: data.title,
      filename: '${data.title} ${mgrDate(now)}.png',
      shareTitle: data.title,
      shareText: '${data.title} · ${mgrDate(now)}',
      closeLogAction: 'tap:close:mgrImage',
      shareLogAction: 'tap:share:mgrImage',
      copyLogAction: 'tap:copy:mgrImage',
      autoStartShare: false,
      outputWidth: 1600,
    ),
  );
}

/// The picture of an export: the name, the date, the filters and the count,
/// then the table with the export's columns, laid out at its full height.
class MgrTableImage extends StatelessWidget {
  const MgrTableImage({super.key, required this.data, required this.now});

  final MgrExport data;
  final DateTime now;

  static const double width = 1100;
  static const _border = BorderSide(color: Color(0xFFC8D0D8));
  static const Map<int, TableColumnWidth> _widths = {
    0: FlexColumnWidth(0.5),
    1: FlexColumnWidth(1.3),
    2: FlexColumnWidth(1.8),
    3: FlexColumnWidth(1.1),
    4: FlexColumnWidth(0.6),
    5: FlexColumnWidth(0.8),
    6: FlexColumnWidth(1.8),
    7: FlexColumnWidth(2),
    8: FlexColumnWidth(0.8),
    9: FlexColumnWidth(0.7),
    10: FlexColumnWidth(0.6),
  };

  Widget _cell(String text, {bool header = false}) => Padding(
        padding: const EdgeInsets.all(5),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            fontWeight: header ? FontWeight.bold : FontWeight.normal,
            color: const Color(0xFF212121),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        width: width,
        color: Colors.white,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${data.title} · ${mgrDate(now)}',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 2),
            Text('${data.filterLabel} · ${data.rows.length} משימות',
                key: const Key('mgr-image-subtitle'),
                style: const TextStyle(fontSize: 13, color: Color(0xFF616161))),
            const SizedBox(height: 10),
            Table(
              key: const Key('mgr-image-table'),
              columnWidths: _widths,
              border: const TableBorder(
                top: _border,
                bottom: _border,
                left: _border,
                right: _border,
                horizontalInside: _border,
                verticalInside: _border,
              ),
              children: [
                TableRow(
                  decoration: const BoxDecoration(color: Color(0xFFE8F5E9)),
                  children: [for (final h in mgrExportColumns) _cell(h, header: true)],
                ),
                for (final task in data.rows)
                  TableRow(children: [
                    for (final (i, v) in mgrExportRow(task, now).indexed)
                      // אחראי: the names with the permanent members' shield.
                      i == 3
                          ? Padding(
                              padding: const EdgeInsets.all(5),
                              child: MgrOwnersText(
                                  task: task,
                                  style: const TextStyle(fontSize: 13, color: Color(0xFF212121))),
                            )
                          : _cell(v),
                  ]),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
