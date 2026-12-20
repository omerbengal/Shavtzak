# דו יומי: hide a stage; hidden things show only in "עריכה" - short design

Date: 20/12/2026. Asked by Omer (topic 2876, msg 15135; decisions 15143, 15145 button "editonly").
Reverses msg 6352 (24/11), where managers saw hidden tasks in "כל השלבים" on grey.

## The rule
Anything hidden, a stage or a single task, shows ONLY in the editing screen, for everyone, admins included.
- Not in "המשימות שלי", "כל השלבים" (calendar, sheet, wide table), search, late / due soon, the removed-assignees
  check, the timeline, "now" / "next stage", or any count.
- A hidden stage takes all its tasks with it. The flag is the stage's own: showing it again brings its tasks back as
  they were, and a task hidden on its own stays hidden.

## Screens
- Editing screen: an eye button beside "שכפול" / "מחיקת השלב" (icon = state, text and tooltip = action, msg 6357); a hidden
  stage on grey with a "מוסתר" chip. The summary line counts what the team sees and names the hidden ones apart. The
  stage picker (move / duplicate a task) marks a hidden stage.
- New-stage form: "שלב מוסתר". The edit form of an existing stage has no such box: the eye does it.
- "כל השלבים": a manager who hides a task, or creates something hidden there, sees it gone, so the message says it is in
  "עריכה". All stages hidden: a manager gets a line saying so and the way to "עריכה"; never the import buttons, which
  the backend refuses once the event has stages.
- What acts on the whole event keeps the whole event: Excel export and update, deleting all the stages, deleting a
  stage (their warnings count the hidden ones and say so). Updating from Excel against a board without the hidden
  stages would add them a second time.

## Data and backend
- `stages.isHidden`, missing = visible. No rules change and no backfill, as for tasks: hidden on screen, not secret.
- `stage.setHidden {stageId, isHidden}`: managers, audit-logged. `stage.insert`, `stage.import`, `stage.duplicate` take the
  flag from the payload. `stage.update` and `stage.sync` NEVER change it, so an old client, or an edit made on a
  stale screen, cannot show a hidden stage.
- The deployed `api` before this change rewrites a stage without unknown fields, so editing a hidden stage through it
  shows the stage again. Deploy `api` before the web build.

## Client state
The bloc lays an accepted hide over the stream as its own small overlay (stage id → flag), apart from the overlay of
edited fields: `stage.update` does not write the flag, so mixing them could leave an overlay that never settles.
