# Plan: duplicate a stage / a task (דו יומי)

Spec: `docs/superpowers/specs/2026-12-20-duplicate-stage-task-design.md`. Test first in each step.

1. Backend: `functions/src/stage_duplicate.ts` (`buildStageDuplicate`) + tests; `case 'stage.duplicate'` in `index.ts`.
2. Pure app rules: `core/utils/stage_duplicate.dart` (start difference, shifted time, stage copy, task copy, clock
   times in a description, what the reminder lists) + tests.
3. Data: `StageDuplicateModel`, `DatabaseInterface.duplicateStage`, repository, `DuplicateStage` in `TaskBloc`.
4. UI: `edit/stage_duplicate_dialog.dart` (window + reminder), `pickStage` with a confirm mode, the button, the menu
   item, the jump in `EventEditScreen` + widget tests (phone and wide).
5. Checks: analyze against main, flutter test, functions test, CI web build. Preview with `apiPreview`, end to end in
   `/test`.
