# Managers Screen "משימות" Tab Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "משימות" tab in מסך מנהלים with five cross-filtering column charts, a tasks table, owner/link filters and per-card Excel + table-image export; the "עדכון סטטוס" chip in "כל המשימות" moves to the last log entry.

**Architecture:** All counting and filtering are pure functions over `List<TeamTask>` + an injected `now` (`core/utils/mgr_task_stats.dart`), so the charts, the table and the exports share one rule set and are unit-tested. A small cubit streams every team task (joined like the tasks board) for anyone who opens מסך מנהלים; the Firestore read rule is widened for `canAccessSummaryScreen`. The UI is a new folder `presentation/screens/summary/tasks/`; the events tab is today's screen minus the checklist.

**Tech Stack:** Flutter Web 3.50, flutter_bloc, Equatable, `excel` ^4.0.0, existing `SharePreviewDialog` and `saveXlsxFile`, Firestore rules.

**Spec:** `docs/superpowers/specs/2026-11-29-mgr-screen-tasks-design.md` (read it first). Prototype (the look): https://claude.ai/artifact/2Kcb5wJc2Yv3kBGM2R8AcE

## Global Constraints

- Hebrew UI, RTL, the app's colours (`AppTheme`, `TaskStyle`, `TeamTaskStyle`); no Material defaults on the blue app bar; the tab switch copies the du-yomi `SegmentedButton` (primaryDark + white, first tab on the right).
- Card titles verbatim: "משימות פתוחות", "כמות המשימות החדשות שנוצרו", "עדכון סטטוס", "דחיפות", "כמה פתוחות מכל דחיפות", "גבוהה, בלי עדכון ביומן", "עבר הדדליין", "משימות שנסגרו". Card order: פתוחות, עדכון סטטוס, דחיפות, עבר הדדליין, משימות שנסגרו.
- Day ranges = Israel calendar days via `IsraelCalendar.calendarDay` (as `TeamTaskTimeRange`).
- Open = `status.isActive`; closed = `TeamTaskStatus.done` only, by `completedAt`.
- Export columns, exactly this order: שיוך, כותרת, אחראי, דחיפות, דדליין, פירוט, עדכון אחרון, נוצרה, ימים בלי עדכון, ימי איחור. Image = ONE picture with every row, as tall as needed, never paged (Omer, msg 7340).
- Nothing in this feature writes to Firestore. Real-time stream pattern with full objects in Equatable props (repo CLAUDE.md).
- Flutter commands from `shavtzak/`; before each heavy check `python D:/Kai/scripts/mem_guard.py --wait 300`.

## Review Focus

- A task with an empty log created today: quiet 0 = "עודכנו היום", in no "בלי עדכון" column and in no "גבוהה, בלי עדכון" column.
- A task with no deadline, or a deadline today: in no "עבר הדדליין" column (late = deadline before today only).
- A viewer with "מסך מנהלים" before the rules deploy: the stream errors with permission-denied; the tab shows a one-line notice, never a red screen or a spinner forever.
- A selection on "משימות שנסגרו" + an open-task selection at once: every count 0, the table empty, both groups of cards dimmed with their line; clearing one chip restores the other's numbers.
- A cancelled / duplicate task: in no card, but in the table only when no chart selection excludes it (no filter = every task; it shows its status).

---

### Task 1: Last activity and the "עדכון סטטוס" chip

**Files:**
- Modify: `shavtzak/lib/core/utils/team_task_rules.dart` (near `teamTaskStatusChangedAt`, ~line 523, and the filter at ~line 688)
- Modify: `shavtzak/lib/presentation/screens/team_task/widgets/team_task_filter_bar.dart` (tooltip of the chip only)
- Test: `shavtzak/test/core/utils/team_task_rules_test.dart`

**Interfaces:**
- Produces: `DateTime teamTaskLastActivity(TeamTask task)` (newest `updates[0].at`, else `createdAt`); `int teamTaskQuietDays(TeamTask task, DateTime now)` (Israel days from last activity to today, ≥ 0); `int teamTaskDaysLate(TeamTask task, DateTime now)` (0 unless open with a deadline before today).

- [ ] **Step 1: Failing tests** `group('last activity')`: empty log → `createdAt`; log with 2 entries → the first's `at`; `teamTaskQuietDays` = 0 for an entry at 23:30 today Israel time, 7 for an entry 7 days ago; `teamTaskDaysLate` = 0 for a done task, 0 for deadline today, 1 for yesterday, 0 for no deadline. `group('status-update chip')`: filter `statusChanged: TeamTaskTimeRange.today` keeps a task whose only change today is a log entry and whose `statusChangedAt` is last week; drops a task whose status changed today but whose last log entry is 3 days ago; keeps a task created today with an empty log.
- [ ] **Step 2: Run** `flutter test test/core/utils/team_task_rules_test.dart` → the new tests FAIL.
- [ ] **Step 3: Implement** the three functions; the filter line uses `filter.statusChanged!.contains(teamTaskLastActivity(task), today)`. Remove `teamTaskStatusChangedAt` if nothing else uses it (grep). Chip tooltip: "סינון לפי העדכון האחרון ביומן".
- [ ] **Step 4: Run** the file → PASS.
- [ ] **Step 5: Commit** `feat(team-tasks): "עדכון סטטוס" chip counts by the last log entry`

### Task 2: Stats rules (charts, cross-filter, table order)

**Files:**
- Create: `shavtzak/lib/core/utils/mgr_task_stats.dart`
- Test: `shavtzak/test/core/utils/mgr_task_stats_test.dart`

**Interfaces:**
- Consumes: Task 1's three functions; `teamTaskSearchText`-style link name helper if one exists, else `TeamTask.link`/joined objects.
- Produces:
  - `enum MgrChart { created, statusUpdate, byUrgency, highQuiet, late, closed }` with `String get title` (verbatim titles), `bool get onClosed` (true only for `closed`), `List<String> get columns`.
  - Columns: created `['היום','ב-3 ימים','בשבוע','בחודש']` (age ≤ 0/2/6/29, open only); statusUpdate `['עודכנו היום','עודכנו בשבוע','עודכנו בחודש','בלי עדכון מעל שבוע','בלי עדכון מעל חודש']` (quiet = 0, ≤ 6, ≤ 29, ≥ 7, ≥ 30); byUrgency `['גבוהה','רגילה','נמוכה']`; highQuiet `['יום','2-6 ימים','7-29 ימים','30 ומעלה']` (high only, quiet 1, 2-6, 7-29, ≥ 30); late `['עד יום','2-7 ימים','8-14 ימים','15-29 ימים','30 ומעלה']`; closed `['היום','בשבוע','בחודש','ב-3 חודשים']` (done, completed day ≤ 0/6/29/89).
  - `bool mgrInColumn(MgrChart chart, int column, TeamTask task, DateTime now)` (includes the chart's base: open or done).
  - `class MgrTaskFilter extends Equatable { Map<MgrChart,int> selected; String? ownerId; String? linkKey; }` with `copyWith`, `toggle(MgrChart, int)`, `clear(MgrChart)`; `String mgrLinkKey(TeamTask)` = `'${link.type.key}:${link.id}'` or `'none'`.
  - `List<int> mgrCounts(MgrChart chart, List<TeamTask> tasks, MgrTaskFilter filter, DateTime now)` (passes every selection except the chart's own, plus owner/link).
  - `List<TeamTask> mgrFilteredTasks(List<TeamTask> tasks, MgrTaskFilter filter, DateTime now)` sorted open first, then urgency high→low, then quiet days descending.
  - `enum MgrCard { open, statusUpdate, urgency, late, closed }` with `List<MgrChart> get charts` and `String get title`; `List<TeamTask> mgrCardRows(MgrCard card, List<TeamTask> tasks, MgrTaskFilter filter, DateTime now)` = the selected column(s) of that card's chart(s) if any, else the union of the card's columns, under the other filters; same order as above.
  - `int mgrOpenTotal(List<TeamTask> tasks, MgrTaskFilter filter, DateTime now)` (open tasks passing every selection except `created`).

- [ ] **Step 1: Failing tests** with a fixed `now` (Israel noon) and a fixture of ~12 tasks covering each column edge: late 1/7/8/14/15/29/30 days; quiet 0/1/6/7/29/30; a done task completed today and 89/90 days ago; a cancelled task. Assert exact count lists per chart with no filter, e.g. `mgrCounts(MgrChart.late, …) == [1, 2, 2, 2, 1]` for the fixture you build; cross-filter: selecting `highQuiet` column 2 changes `late` counts and leaves `highQuiet` counts unchanged; `closed` selection → every open chart all zeros; owner filter matches a task with two owners; `mgrCardRows` with no selection = the union of the card's columns: `late` = only the late open tasks, `closed` = done tasks completed in the last 90 days, `open` / `statusUpdate` / `urgency` = every open task (assert each); `mgrOpenTotal` ignores the `created` selection.
- [ ] **Step 2: Run** `flutter test test/core/utils/mgr_task_stats_test.dart` → FAIL.
- [ ] **Step 3: Implement** the file (pure Dart, no Flutter imports).
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(summary): task stats rules for the managers screen`

### Task 3: Export (Excel and the export rows)

**Files:**
- Create: `shavtzak/lib/core/utils/mgr_task_export.dart`
- Test: `shavtzak/test/core/utils/mgr_task_export_test.dart`

**Interfaces:**
- Consumes: Task 1, Task 2 (`MgrCard`, `MgrTaskFilter`).
- Produces: `const mgrExportColumns` (the 10 headers, spec order); `List<String> mgrExportRow(TeamTask task, DateTime now)` (שיוך = the link's display name as "כל המשימות" shows it, אחראי = owners' names joined ", ", דחיפות hebrewLabel, dates `dd.MM.yyyy`, עדכון אחרון = `"dd.MM.yyyy <text>"` or '', ימים בלי עדכון only for open, ימי איחור '' when 0); `String mgrFilterLabel(MgrTaskFilter, {required String Function(String) ownerName, required String Function(String) linkName})` ("בלי סינון" when empty, else parts joined " + "); `List<int> buildMgrTaskExcel({required String title, required String filterLabel, required DateTime now, required List<TeamTask> rows})` (row 1: `"<title> · <dd.MM.yyyy> · <filterLabel>"`, row 2 headers, then rows; sheet RTL).

- [ ] **Step 1: Failing tests**: header list equals the spec list; a row for a task with no log, no deadline, no description gives '' in those cells; the xlsx decodes (via `Excel.decodeBytes`) with row 1 containing the filter label and row 2 the headers.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement** (follow `buildTaskExport` for the `excel` API). **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(summary): Excel export for the managers screen tasks`

### Task 4: Read access and the stream

**Files:**
- Modify: `firestore.rules` (teamTasks + test_teamTasks read)
- Modify: `shavtzak/lib/data/repositories/team_task_repository.dart`
- Create: `shavtzak/lib/presentation/screens/summary/tasks/mgr_tasks_cubit.dart`
- Test: `shavtzak/test/presentation/summary/mgr_tasks_cubit_test.dart`

**Interfaces:**
- Produces: `bool canSeeAllTeamTasksInSummary(TeamMember m) => canManageTeamTasks(m) || m.canAccessSummaryScreen` (in `team_task_rules.dart`); `Stream<TeamTaskBoard> TeamTaskRepository.watchSummaryBoard(TeamMember viewer)` = `watchBoardFor` but with `watchAllTeamTasks()` when that is true; `MgrTasksCubit(TeamTaskRepository, TeamMember viewer, {DateTime Function() clock})` with state `MgrTasksState { TeamTaskBoard? board; MgrTaskFilter filter; bool denied; }` and methods `toggle(MgrChart, int)`, `clear(MgrChart)`, `setOwner(String?)`, `setLink(String?)`.

- [ ] **Step 1: Rules**: inside `isTeamTaskManager` keep as is; add `function canReadAllTeamTasks(membersPath) { let m = get(...).data; return m.isAdmin == true || m.canManageTasks == true || m.canAccessSummaryScreen == true; }` and use it in both `allow read` lines in place of `isTeamTaskManager(...)`. Comment: read-only for "מסך מנהלים" (Omer 29/11/2026).
- [ ] **Step 2: Failing cubit tests** (bloc_test, fake repository stream): emits board; a `FirebaseException(code: 'permission-denied')` on the stream → `denied: true`; `toggle` twice clears; `setOwner(null)` clears.
- [ ] **Step 3: Run** → FAIL. **Step 4: Implement** repository method + cubit (`emit.forEach`-style subscription, closed on `close()`). **Step 5: Run** → PASS.
- [ ] **Step 6: Commit** `feat(summary): stream every team task for the managers screen; rules read for מסך מנהלים`

### Task 5: The tab UI

**Files:**
- Modify: `shavtzak/lib/presentation/screens/summary/summary_screen.dart` (segmented switch; remove `ChecklistBloc`, `ChecklistComplianceChart`, checklist header card and checklist lines)
- Modify: `shavtzak/lib/presentation/screens/summary/widgets/summary_header_cards.dart`, `event_summary_tile.dart`, `category_summary_card.dart` (drop the checklist parts); delete `checklist_compliance_chart.dart` if unused
- Create under `shavtzak/lib/presentation/screens/summary/tasks/`: `mgr_tasks_tab.dart`, `mgr_column_chart.dart`, `mgr_card.dart`, `mgr_filter_bar.dart`, `mgr_tasks_table.dart`, `mgr_task_detail_sheet.dart`, `mgr_export_actions.dart`
- Test: `shavtzak/test/presentation/summary/mgr_tasks_tab_test.dart`

**Interfaces:**
- Consumes: Tasks 2-4.
- Produces: `MgrTasksTab` (no args; reads the viewer from `UserSelectionBloc`, creates `MgrTasksCubit`).

Behaviour (spec "The screen"): columns with the count above each bar, selected outlined, others dimmed; a card dimmed with "יש סינון על משימות שנסגרו/פתוחות, ולכן הכרטיס הזה ריק" when the other base is selected; "משימות פתוחות" shows `mgrOpenTotal` + "משימות פתוחות בסך הכל" / "בסינון"; under "דחיפות" the line "בצד שמאל לא מופיעות גבוהות שעודכנו היום, כי הן מתקדמות". Layout: width ≥ 980 = `Row(cards column 460, Expanded(table))`, else cards then table; one grey line under the filter bar explaining the scroll. Table row tap → `MgrTaskDetailSheet` (read-only: title, שיוך, אחראים, דחיפות, סטטוס, דדליין, נוצרה, פירוט, the whole log) with, for `canManageTeamTasks(viewer)`, a button "פתיחה במשימות" going to `/team-tasks?task=<id>` (env prefix). Card "Excel" → `saveXlsxFile(buildMgrTaskExcel(...), '<card title> <dd.MM.yyyy>.xlsx')`; card "תמונה" → `SharePreviewDialog` with ONE table widget holding every row (header: card title, date, filter label, count), laid out at its full height (not inside a scroll view) so the capture holds every row, `outputWidth: 1600`; widget test: 60 rows give one PNG taller than 25 rows. The table has its own "Excel" and "תמונה" (rows = `mgrFilteredTasks`, title "כל המשימות", same builders as the cards; widget test: with a filter on, the table's image dialog lists exactly the filtered count). `denied` → one line "אין לך עדיין הרשאה לראות את כל המשימות" instead of the cards.

- [ ] **Step 1: Failing widget tests** with a fake cubit state (fixture from Task 2): the five card titles appear in spec order; tapping the column "7-29 ימים" of "גבוהה, בלי עדכון ביומן" shows a chip with ✕ and the table title "המשימות שבסינון (N)" with the fixture's N; tapping ✕ restores "כל המשימות (M)"; at 1200×900 the table is beside the cards (its top-left x > the cards' right edge); denied state shows the notice.
- [ ] **Step 2: Run** `flutter test test/presentation/summary/` → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(summary): "משימות" tab with cross-filter charts, table and exports`

### Task 6: Checks, docs, preview

- [ ] **Step 1:** Update the repo `CLAUDE.md`: TeamTaskBloc paragraph (chip by last log entry), `teamTasks` read rule (+ "מסך מנהלים" read-only), a short "Managers screen tasks tab" paragraph pointing at `mgr_task_stats.dart`.
- [ ] **Step 2:** `flutter analyze` → no error/warning; info count not above main's.
- [ ] **Step 3:** `flutter test` → all pass (quote the count).
- [ ] **Step 4:** `flutter build web --release --base-href /Shavtzak/` → succeeds.
- [ ] **Step 5:** `bash scripts/preview.sh` from the worktree root → open the URL, check `/summary` loads both tabs; send Omer the link with what to check.
- [ ] **Step 6: Commit + push** `git push -u origin mgr-screen-tasks`. Rules deploy (`firebase deploy --only firestore:rules`) only after the merge, with Omer's button; version, "מה חדש" and story decided before the merge button.
