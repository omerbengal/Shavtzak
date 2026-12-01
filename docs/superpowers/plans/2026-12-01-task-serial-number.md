# Task serial number (מס"ד) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every team task carries a stable running number `serial` ("#47"), given by the backend on create, shown and searchable in the app; plus (same branch, Omer msg 7770) non-permanent members folded at the bottom of the owners pickers.

**Architecture:** `teamTask.insert` reads/advances a counter doc (`counters/teamTasks.last`, test: `test_counters`) in its existing transaction. Every other op keeps `serial` because `teamTaskFromStored` reads it and the edits spread `...task`. The client only reads it. A one-time Python backfill numbers old tasks by `createdAt`.

**Tech Stack:** TypeScript Cloud Functions (jest), Flutter Web (flutter_test), Python 3 (Firestore REST).

**Spec:** `docs/superpowers/specs/2026-12-01-task-serial-number-design.md`

## Global Constraints

- Field name `serial` (int); counter doc `counters/teamTasks`, field `last`; test env `test_counters/teamTasks`.
- Shown as `#<n>`; no serial = nothing shown.
- Managers export: first column `מס"ד`.
- Duplicate line: `כפילות של: #12 <title>`.
- The client never sends `serial`; the backend ignores one in a payload.
- Non-permanent fold title copies the managers screen: `חברי צוות לא קבועים (N)`, closed, opens on a search or when one of them is picked.

## Review Focus

- An edit / status change / log entry on a numbered task keeps its number (old app versions included).
- A legacy task with no `serial` reads as null and is written back without inventing one.
- Two inserts never get the same number (transaction read of the counter before the writes).
- Search "#47" / "47" finds task 47; ordinary text search unchanged.
- Backfill rerun numbers only what is missing and never renumbers.

---

### Task 1: Backend - counter in `teamTask.insert`, keep `serial` everywhere
**Files:** `functions/src/team_tasks.ts` (TeamTaskDoc `serial: number | null`, `teamTaskFromStored`, `buildNewTeamTask` → null), `functions/src/team_task_ops.ts` (store `takeTeamTaskSerial(): Promise<number>`, called in insert after all reads, before `writeTask`), `functions/src/index.ts` (`Collections.counters`, store impl: `transaction.get(counter)`, `transaction.set(counter, {last: n}, {merge: true})`), tests in `team_tasks.test.ts` / `team_tasks_api.test.ts` in-memory store.
- [ ] Tests: insert gives `serial = last + 1` and advances the counter; first insert with no counter = 1; update/setStatus/addUpdate keep serial; a payload `serial` is ignored; stored non-integer serial reads as null.
- [ ] Implement, `npm run build && npm test`, commit.

### Task 2: App entity + model + search + labels
**Files:** `shavtzak/lib/domain/entities/team_task.dart` (`final int? serial`, props, copyWith keeps it, getter `String? serialLabel` = `#n`), `data/models/team_task_model.dart` (`fromMap` reads int), `core/utils/team_task_rules.dart` (`bool teamTaskMatchesSearch(TeamTask, String normalizedQuery, String Function() text)`: serial match on `^#?\d+$` OR text contains), use it in the filter and `duplicate_picker_dialog.dart`, `team_task_state.dart duplicateOriginalLabel` prefixes `#n `.
- [ ] Tests: model reads/ignores serial; search "#47" and "47" find serial 47, "#4" does not find 47; text search unchanged; duplicate label.
- [ ] Implement, run the touched tests, commit.

### Task 3: App UI spots
**Files:** `team_task_row.dart` (muted `#47 ` span before the title, key `team-task-serial-<id>`), `team_task_sheet.dart` (`#47` beside the title), `duplicate_picker_dialog.dart` row, `team_task_spotlight.dart` card title, `core/utils/mgr_task_export.dart` (`מס"ד` first column, widths, number cells), `mgr_tasks_table.dart` (+ image) first column.
- [ ] Widget tests: row and sheet show `#47`; no serial = no label; export row starts with `47`, header starts with `מס"ד`.
- [ ] Implement, run tests, commit.

### Task 4: Owners pickers - non-permanent fold (Omer msg 7770)
**Files:** `presentation/screens/task/edit/value_editors.dart` (`AssigneesEditor.foldNonPermanent`), `team_task/widgets/live_owners_picker.dart`, `new_team_task_dialog.dart` (pass true), `team_task_filter_bar.dart` owner menu (non-permanent rows behind a toggle row `חברי צוות לא קבועים (N)`).
- [ ] Widget tests: non-permanent members hidden in a closed fold; open on search / when one is picked; permanent shield kept.
- [ ] Implement, run tests, commit.

### Task 5: Backfill script
**File:** `scripts/backfill_task_serials.py` (reuses `migrate_subtasks_to_tasks.Firestore`): tasks without an integer `serial`, sorted by `createdAt` then id, numbered from `counter.last + 1`; ONE commit: every task with an `updateTime` precondition + the counter with its own precondition (exists=false or its updateTime). Dry run by default, `--apply`.
- [ ] Dry run + apply on `--env test`, rerun shows 0 to number. Commit.

### Task 6: Docs, checks, preview, review
- [ ] CLAUDE.md `teamTasks` line: `serial`, `counters`. Analyze (count vs main), full `flutter test`, `flutter build web --release --base-href /Shavtzak/`, functions build+test. Push branch, `firebase deploy --only functions:apiPreview`, `PREVIEW_API=1 bash scripts/preview.sh`, review message with link.
