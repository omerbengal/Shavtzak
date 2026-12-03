# שמ"פ changes feed ("שינויים לשמ\"פ") - design

Approved by Omer 02/12/2026 (Telegram, topic Shavtzak, msgs 8457-8473; buttons shmpq2:shared,
shmpq3:textonly, shmpq4:server; the defaults in msg 8473 were not corrected, so they stand).

## Intent

Some team members enter reserve days (ימי מילואים / שמ"פ) for the NON-permanent members with the משא"ן officers
of those members' home units: a non-permanent member is not posted to our unit, so every change that touches
them after a point the admin picks must reach their home unit. Omer (msg 8457): "על כל אירוע, מהרגע שהוא
מסומן כ'להתריע על שינויים בשיבוצים' - כל שינוי שמשפיע על חבר צוות ... צריך להופיע".

The current screen (the "ייצוא שמפים" dialog, `shamap_export_dialog.dart`: pick an event, tick members, type a
location, copy tab-separated sheet rows) is deleted and replaced by a feed of changes.

## Goals

- A new event switch "להתריע על שינויים בשיבוצים" in the event form, admin only (the form is admin only).
  From the moment it is on, the backend records a change row for every NON-permanent member affected by:
  - **שובץ**: the member gets an assignment in the event and had none (also a member new to the event);
  - **הוסר**: the member's last assignment in the event is removed (also by deleting the event: "האירוע
    נמחק");
  - **ימים**: the member's days in the event change: the event's dates, or the member's custom hours
    ("שעות מותאמות אישית") moving the days they come (hours within the same days are not a change);
  - **מיקום**: the event's location changes (one row per assigned non-permanent member).
- Only changes from the moment the switch is turned on (Q1 = B). Members already assigned then get no row.
- The screen "שינויים לשמ\"פ" (replaces the dialog; same home card, same access switch
  `canAccessShamapExport`, its label/subtitle updated): rows grouped by event under a header in the event's
  category colour (as the attendance screen), newest first inside an event; each row: member name, what
  changed (from X to Y where there is a before), the member's current days and location, when and by whom.
- A checkbox on each row. Ticking hides the row for EVERYONE (Q2 = shared) and stores who and when; a rounded
  floating snackbar at the bottom offers "ביטול" for 5 seconds (undo = untick).
- A switch "הצג מטופלים" at the top shows the handled rows greyed with "טופל ע\"י X, <time>"; unticking one
  brings it back.
- Rows describe the change only; no copy-to-sheet (Q3 = B).

## Non-goals

- Permanent members (the blue shield) never get rows.
- No rows for role, notes, label, status or phone changes, event name/time-of-day changes, or putting an event
  on hold.
- No rows merged or cancelled: assigned-then-removed before anyone handled it = two rows.
- No notifications (push / WhatsApp).

## Defaults (msg 8473)

- Turning the switch off stops recording; open rows stay. Turning it on again records from that moment.
- Who sees the screen: whoever has the "ייצוא שמ\"פ" access switch today (the switch's label changes to the
  new screen's name).

## Approaches (Omer picked 1)

1. **The backend writes the rows in the same request that saves the change** - chosen. Reliable (a save and
   its rows come from one server request), the tick lives on the row, the screen only reads.
2. Derive the changes on the client from the audit `logs` collection - rejected: the log is large, hard to
   query per event and date, lacks member permanence, and ticks need their own collection anyway.

### How approach 1 is built (builder's call, stated here)

There are ten write paths that change assignments or events (`event.insert/update/delete`,
`assignment.insert/update/delete/deleteByEvent/deleteByPerson/deleteBatch/insertBatch/saveBatch`). Instead of
hand-writing a diff in each, every one of them ends by calling one function,
`recordShamapChanges(eventIds, actor)`, which for each event, in a transaction:

1. reads the event, its tracking doc `shamapTracking/<eventId>`, its assignments and their members;
2. switch off: marks the tracking doc inactive (if active) and stops;
3. switch on, no active tracking doc: stores the current state as the baseline, writes no rows;
4. switch on, active: diffs the stored baseline against the current state (a pure function,
   `diffShamapState`), writes one row per change for non-permanent members, stores the new baseline.

The baseline per event: `location` (the place name, coordinates stripped) and, per assigned member, the days
they come: `{from, to}` as `yyyy-MM-dd` (their custom hours' days when set and readable, else the event's
days). A diff against a stored baseline means a missed call is caught by the next one, and a batch that
removes and re-adds the same member in one save produces no false rows. Event deletion records "האירוע נמחק"
rows before the cascade.

The call runs after the write commits (as the calendar job enqueue does). A failure is logged and never fails
the user's save; the next write to the event reconciles.

## Data

- `events.trackShamapChanges` (bool). `event.update` without the key (older builds) keeps the stored value.
- `shamapTracking/<eventId>` (`test_shamapTracking` in test; backend only, no client rule): `active`, `since`, `sinceById`, `location`,
  `members: {<memberId>: {from, to}}`, `updatedAt`.
- `shamapChanges` (`test_shamapChanges`), auto id: `eventId`, `eventName`, `categoryId` (copied, so a deleted
  event's rows still group under its category), `memberId`, `memberName`, `kind`
  (`assigned|unassigned|days|location|eventDeleted`), `days {from,to}|null` (after), `prevDays`, `location`
  (after), `prevLocation`, `at`, `byId`, `byName`, `handled` (bool), `handledAt`, `handledById`,
  `handledByName`. Read: any authorized member (as `eventAttendance`); write: backend only.
- `shamapChange.setHandled {changeId, handled}`: an admin or `canAccessShamapExport`; the same state again = no
  write.

Builder check (02/12): nothing important left. Calls taken: a member assigned while the location also changed
in the same save gets only the "שובץ" row (it carries the current location).

## Left to the builder

Exact row wording, empty-state texts, the order of event groups (latest change first), date format
(dd/MM/yyyy as the old sheet line).

## Round 2 (Omer, msgs 8487 / 8491, 02/12/2026)

1. The event's details (days, place, hours) sit inside the grey header, under its name.
2. "שיבוץ מרובה" members (`allowMultipleAssignments`) are never recorded.
3. One row per member per event, the NET change only: the row keeps where the member stood when it opened (the
   state at the last tick, or before the first change) and shows where they stand now. A further change moves
   "now"; a row that nets to nothing (hours added then removed, assigned then removed while open) is deleted,
   so it never shows, also not under "הצג מטופלים". A handled row is never touched: the next change opens a new
   row from the state at that moment. "The handlers need the bottom line to pass it on" (msg 8491).
