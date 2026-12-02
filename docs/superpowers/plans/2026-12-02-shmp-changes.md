# שמ"פ changes feed Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Replace the "ייצוא שמפים" dialog with a live feed of reserve-day-relevant changes for non-permanent
members of events marked "להתריע על שינויים בשיבוצים".

**Architecture:** The backend keeps a per-event baseline (`shamapTracking`) and, after every event/assignment
write, diffs it against the live state (pure `diffShamapState`) and writes `shamapChanges` rows. The app reads
the rows live and ticks them through `shamapChange.setHandled`.

**Tech Stack:** Cloud Functions TS (jest), Flutter Web, Firestore.

**Spec:** `docs/superpowers/specs/2026-12-02-shmp-changes-design.md`

## Global Constraints

- Hebrew UI, RTL, `‏`-free code strings; screen title "שינויים לשמ\"פ"; switch "להתריע על שינויים בשיבוצים".
- Only non-permanent members (`isPermanent !== true`) get rows.
- Days = `yyyy-MM-dd` on the server, shown dd/MM/yyyy.
- Recording never fails the user's write (try/catch + console.error).
- `event.update` without `trackShamapChanges` keeps the stored value.
- Snackbar: floating, rounded (StadiumBorder-ish radius), 5 s, action "ביטול".

## Review Focus

- A batch (saveBatch) that moves a member between roles of the same event: no row (diff is per member).
- Turning the switch on with existing assignments: baseline only, zero rows.
- A member with unreadable custom hours: counts as the event's days (as the old sheet line).
- Event deleted while tracked: "האירוע נמחק" rows, recorded BEFORE the cascade removes the assignments.
- Undo after the row's stream update already removed it: the untick still restores it.

---

### Task 1: Backend pure rules (`functions/src/shamap_changes.ts`)

**Produces:**
- `type ShamapMemberDays = {from: string; to: string}`
- `type ShamapState = {location: string; members: Record<string, ShamapMemberDays>}`
- `stripLocation(raw: unknown): string` (before `||`, trimmed)
- `memberDays(eventDays: string[], customStart: unknown, customEnd: unknown): ShamapMemberDays`
- `buildShamapState(event, assignments: {teamMemberId, customStartAt?, customEndAt?}[]): ShamapState`
- `diffShamapState(prev: ShamapState, next: ShamapState, isNonPermanent: (id) => boolean): ShamapDiffRow[]`
  where `ShamapDiffRow = {memberId, kind: 'assigned'|'unassigned'|'days'|'location', days, prevDays,
  location, prevLocation}`; `deletedEventRows(prev)` gives kind `eventDeleted`.
- `parseSetHandled(payload)`, `canHandleShamap(isAdmin, member)`.

- [ ] Tests in `shamap_changes.test.ts`: assigned / unassigned / days via custom hours / days via event
  dates / location per still-assigned member / permanent skipped / hours within the same days = nothing /
  newly assigned + location change = one "assigned" row / deleted event rows.
- [ ] Implement; `npm test -- shamap_changes` green.

### Task 2: Backend wiring (`index.ts`)

- [ ] Collections `shamapChanges`, `shamapTracking` (+ `test_`).
- [ ] `eventDocFromJson`: `trackShamapChanges` only when the key is present (absent = stripped).
- [ ] `recordShamapChanges(collections, eventIds, actor)` (transaction per event, steps 1-4 of the spec);
  called at the end of the ten write paths; `event.delete` calls `recordShamapEventDeleted` before the
  cascade.
- [ ] `shamapChange.setHandled` case.
- [ ] `firestore.rules`: read `shamapChanges` / `test_shamapChanges` for authorized users, write false.
- [ ] `npm run build` + `npm test` green.

### Task 3: App data layer

- [ ] `Event.trackShamapChanges` (entity, model, copyWith, props, toJson for the API).
- [ ] Entity `ShamapChange` + `ShamapChangeModel.fromMap`; `DatabaseInterface.watchShamapChanges()`,
  `setShamapChangeHandled(id, handled)` in Firestore + Logging DBs; `ShamapChangeRepository` provided in
  `main.dart`.
- [ ] Pure `core/utils/shamap_change_rules.dart`: `shamapChangeText(ShamapChange)`,
  `groupShamapChanges(changes, events, categories, {showHandled})` + tests.

### Task 4: App UI

- [ ] Event form switch "להתריע על שינויים בשיבוצים" (next to the existing switches).
- [ ] `presentation/screens/shamap/shamap_changes_screen.dart`, routes `/shamap` and `/test/shamap`
  (redirect when no `canAccessShamapExport`), home card opens it, old dialog + its tests deleted,
  team-member switch label/subtitle updated.
- [ ] Widget test: tick hides the row and shows the snackbar with "ביטול"; "ביטול" calls handled=false;
  "הצג מטופלים" shows the greyed row.

### Task 5: Docs + checks

- [ ] CLAUDE.md collection entry; analyze (compare info count to main), full tests, build web.
