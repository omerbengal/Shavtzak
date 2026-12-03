# Self check-in ("סימון הגעה" in השיבוצים שלי) - design

Date: 03/12/2026. Request: Omer, Telegram msg 8581. Defaults: msg 8584 (not corrected).
Open question answered by button `selfatt_hours:event`.

## What

A team member marks themself present at an event, from their own card on `/user/assignments`.
Extends the event attendance feature (`2026-12-02-event-attendance-design.md`, `eventAttendance`).

## Rules

- The button shows only from the event's **assembly** (התייצבות) up to its **estimated team end**
  (סיום צוות משוער): the event's `eventStretch` (falls back to start / end time, then the whole day;
  a one-day event ending after midnight rolls to the next day).
- A multi-day event: one continuous window, assembly on the first day to the team end on the last
  day. One mark for the whole event, as on the attendance screen.
- A member with custom hours gets the **event's** window, not their own (Omer's choice).
- A confirm first: "לסמן שהגעת ל<event>? אחרי הסימון אי אפשר לבטל."
- After the mark the button becomes a green line "הגעת ב-HH:mm" (multi-day: "d.M HH:mm").
  A manager's mark shows the same line. A member cannot unmark.
- The managers' attendance screen shows a self mark as "הגיע ב-HH:mm · <name> (סימון עצמי)"
  (`markedById == memberId`). Managers can still unmark, as before; then the member's button
  returns while the window is open.
- No access switch: every assigned member, for themself only. No location check.
- An event on hold shows no button.

## Backend

New operation `attendance.selfMark` (`{eventId}`), `functions/src/index.ts`, rules in
`functions/src/attendance.ts`:
- the caller is the member (no `memberId` in the payload);
- the event exists and is not on hold;
- the caller is assigned to it (403 otherwise);
- now, on the Israel wall clock (`israelWallMinutes`), is inside the event's stretch
  (`isSelfCheckInOpen`, half-open; 409 otherwise);
- writes through `applyAttendanceMark` with `arrived: true` in a transaction (an existing mark =
  no write). Never unmarks.

## App

- `watchMemberAttendance(memberId)` (Firestore `eventAttendance where memberId ==`), and
  `markSelfArrived(eventId)` on the database / repository.
- Pure rules `selfCheckInState`, `nextSelfCheckInChange`, `isSelfMark` in
  `core/utils/attendance_rules.dart`.
- `SelfCheckInBar` (`presentation/screens/user/self_check_in_bar.dart`): first thing under the
  card's title; a timer rebuilds it when the window opens or closes.

## Same release: "אירועי עבר" on the attendance screen (Omer msg 8616)

- At the bottom of `/attendance`, a folded section "אירועי עבר (N) לצפייה בלבד" (styled like
  "אירועים שעברו" on the member's assignments screen): events whose last day is before today, not on
  hold, latest end first, 20 at a time with "הצג עוד". Each card shows its category (it is not under
  a category header) and the "X מתוך Y הגיעו" meter.
- The search covers the past events too and holds the section open while it is on.
- `/attendance/<eventId>` for an event not on today is read only: a grey bar "האירוע הסתיים, לצפייה
  בלבד" (or "עוד לא התחיל"), the rows and "הגיע ב-..." lines, no ticks. Server unchanged (it already
  refuses marks outside the event's days).

## Same release: the "פקח" for permanent members (Omer msg 8641, icon msg 8645)

- A permanent member (`isPermanent`, the blue shield) assigned to the event gets a small square 👮🏻
  button to the RIGHT of "סימון הגעה" (first in the RTL row), in the same window, also after he
  marked himself (next to the green line). No access to the attendance screen itself.
- It opens a full-screen dialog that is the attendance event screen's own body
  (`AttendanceMarkingPanel`): meter, name search, "רק מי שעוד לא הגיע", rows with the shield, roles and
  custom hours; mark at once, unmark with a confirm; each mark shows "הגיע ב-HH:mm · <marker>".
- Server: `attendance.set` also accepts a permanent member (`attendanceRole` = 'checker'), only in an
  event he is assigned to and only inside its stretch on the Israel clock. Managers unchanged.
