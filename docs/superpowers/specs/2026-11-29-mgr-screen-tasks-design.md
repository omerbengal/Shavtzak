# Managers screen: the "משימות" tab (design)

Date: 29/11/2026. Status: approved by Omer and his boss (Yuval) on the clickable prototype
https://claude.ai/artifact/2Kcb5wJc2Yv3kBGM2R8AcE (Telegram, topic Shavtzak, msgs 7249-7334).

## Why

Yuval (Omer's boss, a manager in the headquarters team) wants to see at a glance how the team tasks are going
and to export the tasks behind any number: "בוא נראה מה מצב המשימות - איך אפשר לראות בתמונה ו/או לייצא טבלה".
Her one measure of progress for an open task: **someone wrote in its updates log** ("יומן עדכונים"). A status
change does not count (it writes no log entry today, and it should not start to).

## Goals

- A "משימות" tab in מסך מנהלים (`/summary`) with five category cards, a tasks table, filters and exports.
- Tapping a column of any chart cross-filters every other chart and the table (PowerBI-like).
- Export per card: Excel and an image of the same detail table.
- The "עדכון סטטוס" chip in "כל המשימות" counts by the last log entry, like the card.

## Non-goals

- No change to how tasks are written, to the log, or to statuses.
- No per-person ("לפי אחראי") chart: an owner filter only.
- No new notifications.

## Anti-goals

- A chart that counts a task twice inside one picture (overlapping groups drawn as a donut).
- Opening the "כל המשימות" tab to members who only have "מסך מנהלים".
- Numbers that disagree with the chips of "כל המשימות" for the same day range.

## Definitions (all decided by Omer)

- **Open task** = status פתוחה or בטיפול (`TeamTaskStatus.isActive`). **Closed** = status בוצעה only
  (`completedAt`); cancelled and duplicate are in no card (Q5).
- **Day ranges** are Israel calendar days, as the existing chips (`TeamTaskTimeRange`, Q6): "היום" = today's
  date, "בשבוע" = today and the 6 days before it, "בחודש" = today and the 29 before, "ב-3 חודשים" = today and
  the 89 before.
- **Last activity** of a task = the `at` of its newest log entry (`updates[0]`); a task with an empty log
  counts from `createdAt` (Q3). **Quiet days** = Israel days from last activity to today (0 = updated today).
  Edited entries keep their original `at`; a tagged member's "done" line is a log entry and counts.
- **Days late** = Israel days from `deadline` to today, for an open task with a deadline before today
  (the same rule as `isTeamTaskLate`).

## The screen

`/summary` gets a segmented switch at the top, "אירועים | משימות" (the du-yomi `SegmentedButton` style:
primaryDark + white, the first tab on the right, Q1 msg 7259). "אירועים" = today's screen minus every piece of
the dead checklist (the orange header card, the third pie `ChecklistComplianceChart`, the checklist lines in
the event and category cards, `ChecklistBloc` loading). "משימות" = the new tab, below.

### Top bar (sticky under the app bar)

Two dropdowns, "כל האחראים" (any owner of the task) and "כל השיוכים" (the task's link: an event, a category, a
topic or a pending event, as named in "כל המשימות"); the count ("N משימות" / "N משימות בסינון"); one chip with
✕ per selected column ("<card or chart>: <column>"). The dropdowns and the chips filter every card and the
table.

### The five cards, in Yuval's order (msg 7309)

Every chart is vertical columns with the count written above each column; a separate-groups chart may use
the category colours shown in the prototype. Under each card title, a one-line explanation.

1. **משימות פתוחות**: under the title the total of open tasks ("25 משימות פתוחות בסך הכל"; "בסינון" when a
   filter is on). Chart **"כמות המשימות החדשות שנוצרו"**: open tasks created היום / ב-3 ימים / בשבוע /
   בחודש, cumulative (Q7), only still-open ones (msg 7331).
2. **עדכון סטטוס** (open tasks, by last activity): "עודכנו היום", "עודכנו בשבוע", "עודכנו בחודש" (cumulative,
   as the chip), then "בלי עדכון מעל שבוע" (quiet ≥ 7) and "בלי עדכון מעל חודש" (quiet ≥ 30) (msg 7309).
3. **דחיפות** (open tasks), two halves: right "כמה פתוחות מכל דחיפות" (גבוהה / רגילה / נמוכה); left
   "גבוהה, בלי עדכון ביומן": high urgency by quiet days, separate groups יום (1) · 2-6 · 7-29 · 30 ומעלה
   (Q4, msg 7272). A high task updated today is in no left column (it progresses).
4. **עבר הדדליין** (open tasks), separate groups by days late: עד יום (1) · 2-7 · 8-14 · 15-29 · 30 ומעלה
   (Q2, msg 7264).
5. **משימות שנסגרו** (בוצעה), by `completedAt`: היום / בשבוע / בחודש / ב-3 חודשים, cumulative (Q7).

Phone: the cards one under the other, then the table (one line on the screen says why it scrolls). Window
≥ 980 px: the cards in a ~460 px column on the right, the table beside them (sticky, scrolls on its own).

### Cross-filter

- One selected column per chart (the two halves of "דחיפות" are two charts). Tapping a column selects it;
  tapping it again, or its chip's ✕, clears it. Selections in different charts combine with AND.
- Each chart counts the tasks that pass every OTHER selection plus the dropdowns; its own selected column is
  outlined, the rest dimmed.
- A selection on "משימות שנסגרו" leaves the open-task cards empty: they dim with one line saying why. A
  selection on an open-task card does the same to "משימות שנסגרו".

### The tasks table

Title "כל המשימות (N)" or "המשימות שבסינון (N)"; rows = every task passing the filters (no filter = every
open and closed task), open first, then urgency, then quiet days (longest first). Columns: כותרת, שיוך, אחראי,
דחיפות, סטטוס, דדליין, ימי איחור, ימים בלי עדכון. A tap opens a read-only detail sheet (the task's fields and
its whole log; no status menu, no log input); a viewer with "ניהול משימות" also gets "פתיחה במשימות", which
opens the task in the tasks screen (`/team-tasks?task=<id>`) to edit it there. The table has its own "Excel" and "תמונה" buttons
(Omer, msg 7343): the rows as the table shows them now (current filters), the same columns as the cards'
export, the image one long picture like the cards'; titled "כל המשימות".

### Export (Q9, msg 7309, msg 7334)

- Each card has "Excel" and "תמונה". The rows = that card's tasks under the current filters: when a column of
  that card is selected, only that column; otherwise every task in any of its columns ("עבר הדדליין" = the
  late tasks, "משימות שנסגרו" = done in the last 3 months, the other three = every open task).
- **Columns, exactly Yuval's list and order**: שיוך, כותרת, אחראי, דחיפות, דדליין, פירוט (the description),
  עדכון אחרון (date + text), נוצרה, ימים בלי עדכון, ימי איחור. Excel's first row states the active filters
  and the date; the file name `<card name> <dd.MM.yyyy>.xlsx`, saved with `saveXlsxFile`.
- **"תמונה" = an image of that same detail table** (not of the chart): header with the card name, the date,
  the filters and the count, then the table. ONE image with every row, as tall as needed, never split into
  pages (Omer, msg 7340: "רק אחת. שתהיה ארוכה אם צריך"). Captured and shared through the existing `SharePreviewDialog`
  (share / copy, as the calendar picture).

## "כל המשימות": the "עדכון סטטוס" chip

The chip keeps its name and ranges (היום / בשבוע האחרון / בחודש האחרון) and now matches by **last activity**
(the newest log entry, else `createdAt`), not `statusChangedAt` (Omer, msg 7249). One pure function serves
both places (`teamTaskLastActivity` in `team_task_rules.dart`); `teamTaskStatusChangedAt` stays only if
something else uses it.

## Who sees what (Q8, msg 7294, voice msg 7296)

- The "משימות" tab is shown to everyone who opens מסך מנהלים (`canAccessSummaryScreen` or admin).
- Reading: today a non-manager reads only tasks they own or are tagged in. The rules change so a member with
  `canAccessSummaryScreen == true` also reads every team task, **read only**: in `firestore.rules`,
  `isTeamTaskManager(...) || member.canAccessSummaryScreen == true` for `teamTasks` and `test_teamTasks`
  reads. Writes stay backend-only (`allow write: if false`), with today's checks.
- The tab streams every task through a new repository call (all tasks) for such a viewer; the "משימות" screen
  keeps `watchTasksFor` as today.
- The team tasks screen's tabs do NOT change: "כל המשימות" stays for admins and "ניהול משימות" only, also for
  a member with "מסך מנהלים".
- **Security note:** after the rule change, any member with "מסך מנהלים" can read every team task through the
  Firestore SDK or the console, not only through this tab. Hiding "כל המשימות" is UI gating by permission, not
  a data boundary. Omer chose this (Q8).

## Approaches considered

- **Placement:** a separate "משימות" tab (chosen, Q1) vs. one long scroll under the events charts (the filter
  would apply to half a screen, and the events would be pushed down).
- **Reading access:** a read-only rule for "מסך מנהלים" (chosen) vs. showing the tab only to "ניהול משימות"
  (would have forced giving edit rights to see a summary).
- **Charts:** vertical columns with numbers (chosen after the prototype) vs. donuts + horizontal bars (Omer
  read the bars as line charts and could not follow the static mockup).

## Constraints

- Data: production `teamTasks` are live data of real people; nothing here writes. Use `/test` only for
  experiments.
- Real-time: the tab follows the CLAUDE.md stream pattern (full objects in Equatable props).
- The rules deploy needs Omer's button (`firebase deploy --only firestore:rules`), after the merge, and before
  members without "ניהול משימות" use the tab (until then their tab shows only their own tasks; the tab must
  not crash on a permission error: it shows a one-line notice).
- CI builds `flutter build web --release --base-href /Shavtzak/`; it must stay green.

## Left to the builder

- Widget names and file split under `presentation/screens/summary/tasks/`; the pure counting and filtering
  rules in `core/utils/mgr_task_stats.dart` (tested), the Excel builder next to `buildTaskExport`.
- The exact colours per column (prototype as reference, app palette only).
- The empty state ("אין משימות") and the loading state (the app's spinner).
- Version bump, "מה חדש" line and a feature story: decided with Omer before the merge button
  (memory: post-merge version buttons).
