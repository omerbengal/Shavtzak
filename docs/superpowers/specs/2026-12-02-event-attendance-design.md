# Event attendance screen ("נוכחות באירועים") - design

Approved by Omer 02/12/2026 (Telegram, topic Shavtzak, msgs 8365-8391, button att_design:ok).

## Intent

During an event, whoever holds the screen ticks which of the assigned members arrived. It is for live
control at the event itself (Omer: "בעיקר לשליטה ובקרה באירוע עצמו"); nothing is done with the data
afterwards, but it is never deleted. A quick-marking screen, used on a phone.

## Goals

- A home card "נוכחות באירועים" for admins and for members with a new switch "גישה למסך נוכחות" in the
  team-member dialog (next to the other access switches).
- The list shows only events running today: today (Israel calendar) is one of the event's days, from the
  start of that day (not from report time). Deactivated events are not shown. No past or future events.
- Each event row: name, date and hours, "X מתוך Y הגיעו".
- The event screen: "X מתוך Y הגיעו" on top, a name search (with the clear X), a switch "רק מי שעוד לא
  הגיע"; one row per assigned member (a member assigned twice = one row): name (+ the permanent-member
  shield), role(s), the member's custom hours when set, a checkbox. A marked row reads
  "הגיע ב-HH:mm · <marker>". Marking needs no confirm; unmarking asks.
- One mark per member for the whole event, also for a multi-day event.
- Several people mark at once; every screen updates live (Firestore listener).
- מסך מנהלים: in an opened category, every event whose first day has come shows "X מתוך Y נוכחים" next to
  its staffing status.

## Non-goals

- No per-day marking. No "add someone who was not assigned" (an arrival who is not assigned is assigned
  first through the normal flow). No reports or exports. No third state ("did not come" = unmarked).

## Data

Collection `eventAttendance` (`test_eventAttendance`), doc id `<eventId>_<memberId>`:
`eventId`, `memberId`, `arrived` (bool), `markedAt` (Timestamp), `markedById`, `markedByName`,
`log: [{arrived, at, byId, byName}]` (oldest first, capped at 200), `createdAt`, `updatedAt`.
Never deleted, also when the member is removed from the event (then not counted).

Writes only through the backend: `attendance.set {eventId, memberId, arrived}`. The backend checks the
actor is an admin or has `canAccessAttendance`, the event exists, is not deactivated and today (Israel) is
one of its days, and the member has an assignment in the event. Setting the state it already has is a
no-op (no log entry). Read rule: any authorized member of the environment (as `assignments`).

`teamMembers.canAccessAttendance` (bool). The backend keeps the stored value when an older build saves a
member without the key (as `canManageTasks`). A self-edit never changes it.

Counting: Y = distinct members with an assignment in the event; X = those of them whose attendance doc has
`arrived == true`.

## Approaches

1. Fields on the assignment documents - rejected: a member assigned twice has two documents, and every
   assignment edit would have to carry attendance.
2. A separate collection, one document per member per event, current state + log - chosen: attendance
   never touches assignments, history kept, counting is one listener.
3. One document per event holding a map of members - rejected: concurrent markers contend on one
   document and the log grows inside it.

## Left to the builder

Row order (by name), the meter's look on the managers screen, the empty-state texts.
