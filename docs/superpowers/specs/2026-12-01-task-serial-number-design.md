# מס"ד (serial number) for team tasks - short design

Date: 01/12/2026. Asked by Yuval via Omer (topic 2876, msgs 7735, 7739, 7742 = option A).
Destination in the repo once a worktree exists: `docs/superpowers/specs/2026-12-01-task-serial-number-design.md`.

## Why
Yuval wants every team task to carry a serial number. No specific use case (Omer, msg 7739): "just another piece
of information for searching and managing tasks". So: short, stable, visible, searchable.

## Goals / non-goals / anti-goals
- Goals: every task (new and existing) has one number; it is shown on the list row, in the details, in the
  managers table / Excel; the existing search finds a task by it.
- Non-goals: numbers for subtasks; per-category numbering; letting anyone edit or renumber.
- Anti-goals: two tasks with the same number; a number that changes after it was seen; an edit by an older app
  version wiping the number.

## Approaches (Omer picked A, msg 7742)
- **A - one running number for all tasks (picked):** short ("#47"), stays the same when a task moves category.
- B - per-category prefix ("לוג-12"): tells the category, but longer and wrong after a category change.
- C - like A but not on the list row: cleaner list, but the number is hidden where people look most.

## Design
**Data**
- New int field `serial` on the task document (`teamTasks` / `test_teamTasks`). Absent = not numbered yet.
- Counter document `counters/teamTasks` (test: `test_counters/teamTasks`), field `last` (the last number given).
  Clients never read or write it (no rule = denied); only Functions (admin SDK) touch it.

**Assignment (functions/src/team_task_ops.ts, op `teamTask.insert`)**
- Inside the existing transaction: read the counter (reads before the one write, as the store already requires),
  `serial = last + 1`, write the task and the counter. Firestore transactions serialize concurrent creates, so no
  duplicates. `TeamTaskStore` gets `nextSerial()` / a counter write; the in-memory test store mirrors it.
- `teamTaskFromStored` must read `serial`, and `applyTeamTaskEdit` / status ops keep it (`...task`), so an edit
  never drops it. `parseEditableFields` ignores any `serial` in a payload (the client cannot set it).
- A deleted task's number is never reused (the counter only grows). Gaps are fine.

**Backfill (one time, production = Omer's OK before running)**
- Script in the repo's `scripts/` (same Firestore helper as `migrate_subtasks_to_tasks.py`): number every task
  without `serial` by `createdAt`, ties by id, starting after the counter; set the counter. Idempotent: a rerun
  numbers only what is missing. Dry run on `test_` first, prints the plan.
- Order: deploy Functions, then run the backfill right away (tasks created in between keep the number they got;
  the backfill continues after the counter). About 80 tasks today.

**App (Flutter)**
- Entity `TeamTask.serial` (int?), model reads it.
- List row (`team_task_row.dart`): small muted "#47" before the title. No serial yet = nothing shown.
- Details (`team_task_sheet.dart`): "#47" next to the title.
- Search (`teamTaskSearchText` and the duplicate picker, which uses it): a query of digits or "#digits" matches the
  task's number exactly; other text search unchanged.
- "כפילות": the line pointing at the original shows its number ("כפילות של #12").
- Managers screen: first column "מס"ד" in the table, the Excel and the table image (`mgrExportColumns`); this adds
  to Yuval's column order (msg 7309).
- Focus digest (scratchpad script, not in the app): "#47" before the title on its next run.

**Edge cases**
- Older app versions: ignore the field; their edits keep it (server side, above).
- test environment: its own counter, numbers independent of production.
- Tasks imported / written outside `teamTask.insert` (scripts): picked up by a rerun of the backfill.

## Left to the builder
Exact style of the "#47" (size/colour from `team_task_style.dart`), tests, version bump + WhatsNew line (decided
before the merge button, per the usual release flow).
