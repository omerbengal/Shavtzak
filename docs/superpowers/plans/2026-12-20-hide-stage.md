# Plan: hide a stage

1. Functions: `StageDoc.isHidden`, `applySetStageHidden`, `stage.setHidden`; tests for insert / import / duplicate / edit / sync.
2. Client data: `Stage.isHidden`, model, database, repository, bloc event + overlay; Excel diff, cycle copy, duplicate keep it.
3. `eventTaskBoard(includeHidden: false)` drops hidden stages with their tasks.
4. Event screen: visible board for everything shown, full board for export / sync / deletes / the empty state. Drop the
   hidden marks from the screens that can no longer show one.
5. Editing screen: eye, grey card, chip, summary, picker mark, form box, messages.
6. Analyze, tests, CI build, `apiPreview`, preview, e2e in /test.
