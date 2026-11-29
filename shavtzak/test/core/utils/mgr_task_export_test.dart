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
      'שיוך', 'כותרת', 'אחראי', 'דחיפות', 'דדליין', 'פירוט', //
      'עדכון אחרון', 'נוצרה', 'ימים בלי עדכון', 'ימי איחור',
    ]);
  });

  test('a bare task leaves the empty cells empty', () {
    final row = mgrExportRow(buildTeamTask(createdAt: DateTime.utc(2026, 11, 10, 10)), now);
    expect(row.length, mgrExportColumns.length);
    expect(row[0], 'ללא שיוך');
    expect(row[1], 'להזמין אולם');
    expect(row[3], 'רגילה');
    expect(row[4], '');
    expect(row[5], '');
    expect(row[6], '');
    expect(row[7], '10.11.2026');
    expect(row[8], '5');
    expect(row[9], '');
  });

  test('a late task with a log', () {
    final task = buildTeamTask(
      deadline: '2026-11-12',
      urgency: TeamTaskUrgency.high,
      createdAt: DateTime.utc(2026, 11, 1, 10),
      updates: [TaskUpdateEntry(id: 'u', text: ' דיברתי עם האולם ', at: DateTime.utc(2026, 11, 14, 22, 30), byId: 'm1')],
    );
    final row = mgrExportRow(task, now);
    expect(row[3], 'גבוהה');
    expect(row[4], '12.11.2026');
    // 22:30Z on the 14th is already the 15th in Israel (winter, UTC+2).
    expect(row[6], '15.11.2026 דיברתי עם האולם');
    expect(row[8], '0');
    expect(row[9], '3');
  });

  test('a done task has no quiet days', () {
    final row = mgrExportRow(
        buildTeamTask(status: TeamTaskStatus.done, completedAt: now, createdAt: now), now);
    expect(row[8], '');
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
      rows: [buildTeamTask(id: 'a', title: 'א'), buildTeamTask(id: 'b', title: 'ב')],
    );
    final sheet = Excel.decodeBytes(bytes).tables['משימות']!;
    expect(sheet.rows[0][0]!.value.toString(), contains('בלי סינון'));
    expect(sheet.rows[0][0]!.value.toString(), contains('15.11.2026'));
    expect([for (final c in sheet.rows[1]) c?.value.toString()], mgrExportColumns);
    expect(sheet.rows[2][1]!.value.toString(), 'א');
    expect(sheet.rows[3][1]!.value.toString(), 'ב');
    expect(mgrExportFileName('עבר הדדליין', now), 'עבר הדדליין 15.11.2026.xlsx');
  });
}
