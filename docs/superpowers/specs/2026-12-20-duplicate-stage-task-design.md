# דו יומי: duplicate a stage, duplicate a task - short design

Date: 20/12/2026. Asked by Omer (topic 2876, msg 15115; decisions 15121, 15126; approved 15129, 15131).
Only the דו יומי editing screen (`/du-yomi/<id>/edit`), not the team tasks.

## Why
A stage like "סדנאות לבחירה" often runs twice with the same tasks. Today the second one is built by hand.

## Duplicate a stage
- "שכפול" beside "מחיקת השלב" in the stage's heading, for task managers only (the whole screen is theirs).
- A window titled `שכפול השלב "<name>"`: the day and the hours, starting from the source's. Only the event's days.
- In red bold: "שעות ההתייצבות של המשימות יזוזו באותו הפרש". Difference = new start minus old start. The end never
  counts, nor does the day. No start on either side = no shift, and the line says so instead.
- A shifted time outside 00:00-23:59 is left empty and the task is listed in the reminder.
- After the save the screen jumps to the new stage (a filter that would hide it is cleared).
- Reminder: a centred dialog, open until "הבנתי": "השלב שוכפל ✅", every task whose description holds a clock time
  with the text around it (never edited), and every task whose time was left empty. Nothing to list = no dialog.

## Duplicate a task
- "שכפול" in the task's ⋯ menu opens the stage list of "העברה לשלב אחר" with the task's own stage already chosen and
  a confirm button. The assembly time stays.

## Both
- Copied: title as it is, description, subtasks, contacts, assignees, hidden flag. New ids everywhere.
- Not copied: ticks of tasks and subtasks, the assignees' update.
- No notifications.
- The stage copy takes ALL its tasks (hidden, and those a filter leaves out).
- An assignee whose member document no longer exists is left out, as every insert refuses one. A task left with nobody
  stops the copy with a message naming it; nobody is picked instead.

## Saving: approaches
- **One atomic backend operation `stage.duplicate` (chosen):** the stage and its tasks in one transaction, all or
  nothing. Payload `{sourceStageId, stage, tasks}`, the shapes of `stage.insert` / `task.insert`, through the same
  builders (`stage_import.ts`). Manager only, the event's days, existing assignees, one audit entry (`stage`, with
  `taskCount` and `sourceStageId`). A retry of a request that went through is answered ok.
- Saving every item from the app (`stage.insert`, then `task.insert` each): no backend change, but a lost connection
  leaves half a stage. Rejected.
- `stage.import` refuses an event that already has stages, so it cannot serve here.

Order: tasks due at the same moment sort by `order`, which an insert leaves empty. `stage.duplicate` numbers the copies
by their place in the payload, which the app sends in screen order, so a dragged order survives. A single copied task
has no order and goes after the placed ones.

Deploy: additive, so `api` goes out before the web build is safe.
