import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/mgr_task_export.dart';
import 'package:shavtzak/core/utils/mgr_task_stats.dart';
import 'package:shavtzak/domain/entities/team_task.dart';

import '../../support/team_task_fixtures.dart';

void main() {
  final now = DateTime.utc(2026, 11, 15, 10);

  test("the columns are Yuval's list, in her order", () {
    expect(mgrExportColumns, [
      'מס"ד', 'שיוך', 'כותרת', 'אחראי', 'דחיפות', 'דדליין', 'פירוט', //
      'עדכון אחרון', 'נוצרה', 'ימים בלי עדכון', 'ימי איחור',
    ]);
  });

  test('a bare task leaves the empty cells empty', () {
    final row = mgrExportRow(buildTeamTask(createdAt: DateTime.utc(2026, 11, 10, 10)), now);
    expect(row.length, mgrExportColumns.length);
    expect(row[0], '');
    expect(row[1], 'ללא שיוך');
    expect(row[2], 'להזמין אולם');
    expect(row[4], 'רגילה');
    expect(row[5], '');
    expect(row[6], '');
    expect(row[7], '');
    expect(row[8], '10.11.2026');
    expect(row[9], '5');
    expect(row[10], '');
  });

  test('a late task with a log', () {
    final task = buildTeamTask(
      deadline: '2026-11-12',
      urgency: TeamTaskUrgency.high,
      createdAt: DateTime.utc(2026, 11, 1, 10),
      updates: [TaskUpdateEntry(id: 'u', text: ' דיברתי עם האולם ', at: DateTime.utc(2026, 11, 14, 22, 30), byId: 'm1')],
    );
    final row = mgrExportRow(task, now);
    expect(row[4], 'גבוהה');
    expect(row[5], '12.11.2026');
    // 22:30Z on the 14th is already the 15th in Israel (winter, UTC+2).
    expect(row[7], '15.11.2026 דיברתי עם האולם');
    expect(row[9], '0');
    expect(row[10], '3');
  });

  test('the first column is the number (מס"ד, 01/12/2026)', () {
    expect(mgrExportRow(buildTeamTask(serial: 47), now)[0], '47');
  });

  test('a done task has no quiet days', () {
    final row = mgrExportRow(
        buildTeamTask(status: TeamTaskStatus.done, completedAt: now, createdAt: now), now);
    expect(row[9], '');
  });

  test('the filter label', () {
    String label(MgrTaskFilter f) =>
        mgrFilterLabel(f, ownerName: (id) => 'דנה', linkName: (key) => 'חנוכה');
    expect(label(MgrTaskFilter.none), 'בלי סינון');
    final f = MgrTaskFilter.none
        .toggle(MgrChart.late, 2)
        .copyWith(ownerIds: {'m1'}, linkKeys: {'category:c1'});
    expect(label(f), 'עבר הדדליין: 8-14 ימים + אחראי: דנה + שיוך: חנוכה');
    final two = MgrTaskFilter.none.copyWith(ownerIds: {'m1', 'm2'}, linkKeys: {'a', 'b'});
    expect(label(two), 'אחראי: דנה, דנה + שיוך: חנוכה, חנוכה');
  });

  test('the xlsx: a title row, the headers, then the rows', () {
    final bytes = buildMgrTaskExcel(
      title: 'עבר הדדליין',
      filterLabel: 'בלי סינון',
      now: now,
      rows: [buildTeamTask(id: 'a', title: 'א', serial: 47), buildTeamTask(id: 'b', title: 'ב')],
    );
    final sheet = Excel.decodeBytes(bytes).tables['משימות']!;
    expect(sheet.rows[0][0]!.value.toString(), contains('בלי סינון'));
    expect(sheet.rows[0][0]!.value.toString(), contains('15.11.2026'));
    expect([for (final c in sheet.rows[1]) c?.value.toString()], mgrExportColumns);
    expect(sheet.rows[2][2]!.value.toString(), 'א');
    expect(sheet.rows[3][2]!.value.toString(), 'ב');
    // The number is a number cell (sorts in Excel); none = empty.
    expect(sheet.rows[2][0]!.value, isA<IntCellValue>());
    expect(sheet.rows[2][0]!.value.toString(), '47');
    expect(sheet.rows[3][0]?.value?.toString() ?? '', '');
    expect(mgrExportFileName('עבר הדדליין', now), 'עבר הדדליין 15.11.2026.xlsx');
  });
}
