# Event attendance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan
> task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a live "נוכחות באירועים" screen to tick which assigned members arrived at today's events, plus an
attendance meter in מסך מנהלים.

**Architecture:** new `eventAttendance` collection written only by a new backend op `attendance.set`
(pure rules in `functions/src/attendance.ts`); the app reads it with listeners through `DatabaseInterface`;
pure client rules in `lib/core/utils/attendance_rules.dart`; two screens under `/attendance`.

**Tech Stack:** Flutter Web (bloc, go_router), Firebase Functions (TypeScript, node:test), Firestore rules.

**Spec:** `docs/superpowers/specs/2026-12-02-event-attendance-design.md`

## Global Constraints

- Hebrew UI, RTL. Copy: card "נוכחות באירועים", switch "גישה למסך נוכחות", "X מתוך Y הגיעו",
  "רק מי שעוד לא הגיע", "הגיע ב-HH:mm · <name>", managers meter "X מתוך Y נוכחים".
- Israel calendar days everywhere (`eventLocalDays` on the backend, the event's local date fields in the app).
- Writes only via the backend; Firestore rules `write: if false`.
- Member lists show the permanent-member shield (`PermanentMemberMark`). Search fields have the clear X.

## Review Focus

- A member assigned twice to the event: one row, counted once (rules test).
- A member removed from the event after being marked: not in Y nor X (rules test).
- Marking the same state twice (two markers at once): no-op, no log entry (backend test).
- An event that ended yesterday / starts tomorrow / is deactivated: not listed, and the backend refuses (tests both sides).
- An old app build saving a member without `canAccessAttendance`: the stored value is kept (backend).

---

### Task 1: Backend rules + op

**Files:** Create `functions/src/attendance.ts`, `functions/src/attendance.test.ts`; Modify
`functions/src/index.ts` (Collections, `teamMemberDocFromJson`, new `case 'attendance.set'`), `firestore.rules`.

**Produces:** `attendanceDocId(eventId, memberId): string`, `canMarkAttendance(isAdmin, member): boolean`,
`isEventDayToday(days: string[], today: string): boolean`, `israelToday(nowMillis): string`,
`applyAttendanceMark(existing | null, {eventId, memberId, arrived}, actor {id, name}, nowMillis) : doc | null`
(null = no change; log capped at 200, oldest dropped).

- [ ] Tests: no-op on same state; first mark creates doc with log of one; unmark appends; cap 200; access rule.
- [ ] Implement, wire the op (checks: access 403, event missing 400, deactivated / not today 409, member
  not assigned 400), rules for `eventAttendance` + `test_eventAttendance` read-if-authorized.
- [ ] `npm run build && npm test`, commit.

### Task 2: Member flag in the app

**Files:** `domain/entities/team_member.dart`, `data/models/team_member_model.dart`,
`presentation/widgets/member_bar_buttons.dart` (`hasChoiceScreen`), `core/router/app_router.dart`
(every "choice home" condition + auth signature), `main.dart`, `user_selection_bloc.dart`,
`user_navigation_shell.dart`, `team_list_screen.dart` (switch "גישה למסך נוכחות").

- [ ] Add `canAccessAttendance` everywhere `canAccessConstraintsExamining` is; model round-trip test.
- [ ] analyze, commit.

### Task 3: Data access + client rules

**Files:** Create `domain/entities/event_attendance.dart`, `data/models/event_attendance_model.dart`,
`core/utils/attendance_rules.dart`, `test/core/utils/attendance_rules_test.dart`; Modify
`database_interface.dart`, `firestore_database.dart`, `logging_database.dart`.

**Produces:** `watchEventAttendance(String eventId)`, `watchAllAttendance()`,
`setAttendance({eventId, memberId, arrived})`; `isEventOnToday(Event, DateTime now)`,
`List<AttendanceRow> attendanceRows(assignments, attendance)` (one row per member, roles in order, custom
window, sorted by name), `AttendanceCount countAttendance(assignments, attendance)`,
`filterAttendanceRows(rows, query, onlyMissing)`, `Map<String, AttendanceCount> attendanceByEvent(...)`.

- [ ] Tests first (double assignment, removed member, today boundaries, multi-day, filter), implement, commit.

### Task 4: Screens + home card + route

**Files:** Create `presentation/screens/attendance/attendance_events_screen.dart`,
`attendance_event_screen.dart`; Modify `home_card_order.dart` (`HomeCardIds.attendance`),
`admin_choice_screen.dart`, `app_router.dart` (`/attendance`, `/attendance/:eventId`, test mirrors; guard).

- [ ] Widget test: a marked row shows "הגיע ב-" and the counter; unmark asks.
- [ ] Implement (optimistic tick until the stream confirms, snackbar on refusal), commit.

### Task 5: Managers meter

**Files:** `summary_screen.dart`, `widgets/category_summary_card.dart`, `widgets/event_summary_tile.dart`.

- [ ] `EventSummaryTile.attendance` (nullable `AttendanceCount`) shows "X מתוך Y נוכחים" with a small bar
  for events whose first day has come; widget test; commit.

### Task 6: Checks, preview, docs

- [ ] CLAUDE.md (collections + feature paragraph), analyze vs main, full test, build web, functions build/test.
- [ ] Deploy `functions:apiPreview`, `PREVIEW_API=1 bash scripts/preview.sh`, open the link.
