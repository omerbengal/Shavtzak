# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Workflow Conventions (Claude Code — READ FIRST)

**Worktree-per-task.** These rules govern how Claude Code operates in this repo and override any default "work in place" behavior.

1. **Start clean on a worktree.** At the start of every new feature or investigation, create a fresh, isolated git worktree *before* making any changes — use the `EnterWorktree` tool (or `git worktree add` as a fallback). The base should be clean (branch from `origin/main`), and there must be **one worktree per feature/investigation** — never reuse a previous task's worktree.
2. **Announce the worktree.** As soon as it's created, tell the user that a worktree was created and state its **name and full path** (e.g. `.claude/worktrees/<name>`).
3. **Re-state the worktree whenever the user needs to act on it.** Any time the user needs to test something, run the app, or look at files, proactively re-mention which worktree we're on — **name and full path** — because the user works from other terminals and needs to `cd` into it. Don't assume they remember; repeat it each time.

## Project Overview

**Shavtzak** (שבצק) is a team management and event scheduling web application built with Flutter Web and Firebase. The app manages team members, events, and role-based assignments for events, primarily in Hebrew (RTL). It replaces a V1 system that used Google Sheets with Apps Script.

**Key Problem Solved**: V1 used positional spreadsheet data which caused sync issues when rows/columns changed. V2 uses explicit foreign key relationships (Assignment → Event, Assignment → TeamMember) to maintain data integrity.

**Platform**: This is a Flutter Web application. While Flutter supports multiple platforms, this project is primarily designed for web deployment.

## Development Commands

### Flutter Web Commands

**Run every Flutter command from the `shavtzak/` subdirectory, not the repo root** — `cd shavtzak` first. Otherwise the standard commands apply (`flutter pub get`, `flutter analyze`, `flutter test`, `flutter build web`).

### Firebase Configuration
- Firebase is initialized in `lib/main.dart`
- Firebase configuration is in `lib/firebase_options.dart` (auto-generated via FlutterFire CLI)
- To regenerate: `flutterfire configure`

## Architecture

### Clean Architecture Layers

The codebase follows Clean Architecture with clear separation:

1. **Domain Layer** (`lib/domain/`)
   - `entities/`: Pure business objects (TeamMember, Event, Assignment)
   - No dependencies on other layers or external frameworks
   - Rich domain logic (e.g., `TeamMember.isAvailableOn()`, `Assignment.hasConflicts`)

2. **Data Layer** (`lib/data/`)
   - `data_sources/`: Abstract database interface + Firestore implementation
   - `models/`: Data models that convert between entities and Firestore documents
   - `repositories/`: Repository implementations that use data sources
   - Key: `DatabaseInterface` makes the app backend-agnostic

3. **Presentation Layer** (`lib/presentation/`)
   - `screens/`: UI screens organized by feature (admin/, user/, team/, event/, assignment/, whoami/)
   - `bloc/`: BLoC state management for each feature
   - `widgets/`: Reusable UI components
   - All text is in Hebrew, all layouts use RTL (`TextDirection.rtl`)

4. **Core** (`lib/core/`)
   - `constants/`: Enums and constants (RoleType, EventStatus, AssignmentStatus, ConstraintStatus)
   - `router/`: GoRouter configuration with nested routes
   - `services/`: Cross-cutting services (EnvironmentService, UserCacheService)
   - `theme/`: App theme configuration
   - `utils/`: Helper utilities (validators, date_utils, event_assignment_status)

### State Management (BLoC Pattern)

Uses `flutter_bloc` with the BLoC (Business Logic Component) pattern:

- **TeamBloc**: Manages team members with real-time Firestore streams via `emit.forEach`, handles constraint requests
- **EventBloc**: Manages events with real-time updates, handles role quotas
- **AssignmentBloc**: Most complex - manages assignments with related Event and TeamMember data
- **UserSelectionBloc**: Manages user authentication, selection, and session persistence
- **TaskBloc**: Manages the דו יומי task screens. One live subscription to every task plus the stages, events and members they are joined with; subscribes only when a tasks screen opens. Mutations (tasks and stages) report through the event's completer, not the state. Ticking a subtask or a task is optimistic: the bloc lays the unconfirmed tick over the stream's board (`_pending`), sends it in the background and takes it back if the backend refuses. A stage or task edit the backend accepted is laid over the board the same way until the stream carries it; a save the stream has not brought back within 5 s calls `onStaleStream`, which reopens Firestore's connection (`FirestoreReconnectService`: `disableNetwork` + `enableNetwork`, only on proof). The other proof, app-wide: when the app comes back into view (hidden ≥ 2 s) or back online, it reads `utilities/information` from the server through the listeners' connection; no answer in 5 s = stuck = reconnect, an answer or an error = leave it. A long press on a דו יומי event's title shows the 🐞 debug-log button (`DebugLogLongPress`), as a long press on the active bottom tab does. Structure: the screens live in two places (`TasksPlace`): the members' "דו יומי" tab (`/user/du-yomi`) and the admins' own screen (`/du-yomi`, from the "דו יומי" card on the admin home). Each lists the events of the "דו יומי" and "דו יומי נשות מגדים" categories (`duYomiCategoryIds` in `task_utils.dart`, matched by id; a new category = add its id there), except preparation days, whose name starts with "היערכות" (`isDuYomiPrepEvent`; `isTaskEvent` is the one gate, also for the event screens, where a link to one says "האירוע לא נמצא", and for "העתקה ממחזור קודם"), with one event's screen as a child route on top of the list. The first time a place opens in an app session it goes straight into the nearest event that has not ended; the event's title (name + days) opens the list. After that each place reopens what it last showed — the last event, or the list once chosen (`TasksResume`, per place) — so leaving the tab and coming back keeps it. The event screen has two tabs and one sheet that slides up to full height: "המשימות שלי" (a card per stage holding the member's tasks, threaded through every stage, opening on the current one) and "כל השלבים" (every day in one scroll: a calendar whose hours stretch so every name wraps in full, overlapping stages side by side, long empty stretches squashed; a one-row filter bar and, for managers, the "assignee taken off the event" check); on a window ≥ 1000 px the same one-scroll calendar spans the full width and the sheet is centred, at most 960 px wide, with a stage's tasks as a table. The rules are pure functions in `task_schedule.dart` and `task_progress.dart`; every size and colour is in `task_style.dart`; an open list holds its rows (`RowHold`) so a ticked row never jumps. Each event has **stages** (title, one day of the event, optional time or range, hotel details, contacts) and every task sits under a stage. A task's due moment is its stage's day at its optional assembly time (`TaskItem.assemblyTime`), or 23:59 that day without one (`TaskItem.dueAt` is derived, not stored). Assignees are only the members assigned to the event (`TaskRepository.watchEventAssignees`, live) — enforced in the form, not by the backend; the stage date being one of the event's days **is** enforced by the backend. An event with no stages can be filled from an Excel file ("ייבוא מאקסל" / "הורדת תבנית" in the event screen's empty state): parsed in the browser by `lib/core/utils/task_import/`, every problem listed before anything is saved, then one backend call `stage.import` writes all stages and tasks in a single transaction (refused once the event has stages). Next to it, "העתקה ממחזור קודם" fills the empty event from an earlier דו יומי event instead of an Excel round trip: `copyCycle` (`core/utils/task_cycle_copy.dart`) copies every stage onto the same day of the new event (extra days onto its last day) and every task with new ids and nothing done; a task keeps its assignees who are also assigned to the new event, and one left with nobody goes to the person copying (listed before saving, to fix in "עריכה"); saved through the same `stage.import`. The reverse, for managers on "כל השלבים": "הורדה לאקסל" writes the event's stages and tasks into the same file (`buildTaskExport` in `task_import_template.dart`, browser-only); a repeated stage name gets " (2)" so the file imports back as is. Next to it (both under one "אקסל" menu), "עדכון מאקסל" takes an edited file for an event that already has stages: `diffTaskImport` (`task_import_diff.dart`) matches stages by that export name, tasks by title (first in their stage, else anywhere = a move), subtasks by title, shows what is added/removed/changed with a warning wherever ticks would be lost, and on confirm one backend call `stage.sync` (`functions/src/stage_sync.ts`) writes the whole `StageSyncPlan` in one transaction. Matched tasks and subtasks keep their ids, so completion, ticks and the assignees' note survive; a renamed task is removed + added. Managers also get an editing screen per event ("עריכה" next to "אקסל", route `<event>/edit`, `lib/presentation/screens/task/edit/`): soft stage cards with every stage and task detail, each value clicked (wide: in place; phone: a bottom sheet) and saved at once via `UpdateTask`/`UpdateStage`; a screen-local `EditOverlay` (`core/utils/task_edit_overlay.dart`) shows and builds on a value until the stream brings it back. No progress UI there. **Hidden** (20/12/2026, msgs 15143 / 15145; spec `docs/superpowers/specs/2026-12-20-hide-stage-design.md`): a task (`task.setHidden`) or a whole stage with its tasks (`stage.setHidden`, the eye in the stage's heading, or "שלב מוסתר" on a new stage) shows ONLY in this screen, for everyone, managers included: every other screen is built from `eventTaskBoard(includeHidden: false)`, and only what acts on the whole event (Excel export / update, the deletes) takes the full board. `stage.update` and `stage.sync` never change `isHidden`. Its assignments quick view (`EdgeSlideOver` in `presentation/widgets/edge_slide_over.dart` + `event_assignments_quick_view.dart`): the event's "תמונת שיבוצים" picture drawn live (not a PNG), read-only, full screen, all of it at once (`EventAssignmentsFitPicture`, shared with "מי איתי"); phone: swipe in from the right edge (15% of the width = opens), a rightward swipe of 15% anywhere on it closes; wide: a "<" box on the right edge opens it, ✕ closes. A task moves to another stage of its event by drag (wide: its ⋮⋮ handle; phone: a long press on its card's top line, time + name; holding it near the list's top or bottom scrolls, `edgeScrollSpeed`) or its ⋯ menu — `task.update` accepts a new `stageId` and checks it belongs to the event. The same drag dropped on a task of the same stage due at the same moment puts it before/after that task (`TaskReorderTarget`): the client numbers the whole stage (`reorderedStageTasks`) and one backend call `task.reorder` writes `TaskItem.order`, which `sortTasks` uses after the due moment (unnumbered after numbered, then title) on every screen; every other task write keeps `order`. A task's time, description, assignees or subtasks dragged onto the same value of another task of the event, in its stage or another, is copied there (`task_drag.dart`, rules `copyTaskField` in `edit_rules.dart`): at once into an empty value, after a "להחליף?" confirm otherwise; copied subtasks get new ids, unticked. "שכפול" (20/12/2026, spec `docs/superpowers/specs/2026-12-20-duplicate-stage-task-design.md`; rules `core/utils/stage_duplicate.dart`): a stage's heading copies it with ALL its tasks (hidden and filtered-out ones too) through one transaction, backend `stage.duplicate` (`{sourceStageId, stage, tasks}`, tasks numbered by their place, a retry answered ok), after a window for the day and hours (`showStageDuplicateDialog`); assembly times move by new start minus old start only (no start on a side = no move, out of the day = left empty), then a dialog lists the tasks whose description has a clock time, never edited, or whose time was emptied. A task's ⋯ menu copies it through `task.insert` to a stage picked in the move list (`pickDuplicateStage`, its own stage marked in advance), time unchanged. Nothing ticked and no update is copied; the screen goes to the copy, clearing a filter that hides it. Mouse: move 8 px with the button held; finger: long press (on a phone the time sits in the top line, so there it is a drop target only). Hebrew fields there are wrapped in `RtlArrowKeys` (`presentation/widgets/rtl_arrow_keys.dart`): on the web Flutter hands arrow keys to the browser, which moved the caret backwards in RTL text (← went right). On the members' tab the shell's "שלום" bar is hidden and the tasks screens' own bar carries settings, home and logout (`member_bar_buttons.dart`)

- **Managers screen "משימות" tab** (`/summary`, 29/11/2026; spec `docs/superpowers/specs/2026-11-29-mgr-screen-tasks-design.md`): a switch "אירועים | משימות" at the top of מסך מנהלים ("אירועים" = the old screen without the dead checklist pieces). "משימות" (`presentation/screens/summary/tasks/`, `MgrTasksCubit` streams every task through `TeamTaskRepository.watchSummaryBoard`, read only) has five cards of column charts in Yuval's order (משימות פתוחות + "כמות המשימות החדשות שנוצרו", עדכון סטטוס, דחיפות in two halves, עבר הדדליין, משימות שנסגרו), owner and link filters (several of each, both with an AppTextField search; links in a fold per category, "אירוע - X" / "נושא - X", the whole category or some events; a member with no task greyed, "אין משימות"), a tasks table (a row opens the task's own card, `showTeamTaskSheet`, through the tab's own `TeamTaskBloc(readAllForSummary: true)`: editable with "ניהול משימות", read only otherwise) and Excel + one-picture "תמונה" exports per card and for the table (columns `mgrExportColumns`, in her order). A tapped column cross-filters every other chart and the table (AND across charts; a chart's own selection only outlines it). Progress = a log entry: last activity = `updates[0].at`, else `createdAt` (`teamTaskLastActivity`), and the "עדכון סטטוס" chip of "כל המשימות" uses it too. Every rule is a pure function in `core/utils/mgr_task_stats.dart` (Israel calendar days, injected `now`); the export in `mgr_task_export.dart`.

- **TeamTaskBloc**: Manages the team tasks screen ("משימות", `lib/presentation/screens/team_task/`): the headquarters team's general tasks, each linked to one or more events, a category, a topic or a pending event (`TaskLink` = the first event, `eventIds` = all of them, see `teamTasks` below), with owners (team members), contacts, an optional date deadline (`yyyy-MM-dd`), an urgency (`TeamTaskUrgency`: נמוכה / רגילה / גבוהה, default רגילה, shown as a chip on a row and in Blitz only when not רגילה, and a "דחיפות" filter chip), five statuses (`TeamTaskStatus`: פתוחה, בטיפול, בוצעה, לא רלוונטי/בוטל, כפילות — a duplicate points to its original) and an update log (newest first). Subtasks were removed from every screen (Omer, 16/11/2026; the stored ones became tasks, `scripts/migrate_subtasks_to_tasks.py`); the backend still reads an old document's `subtasks` and keeps them on an edit that sends no `subtasks` key, which this app never sends. "באיחור" is derived (`isTeamTaskLate`: deadline before today's Israel date while open/in progress). Managers (`isAdmin || canManageTeamTasks`, "ניהול משימות צוות") see and edit everything in this screen; any other member sees only the tasks they own — the Firestore rule enforces it, so a non-manager's stream must be the `ownerIds array-contains <me>` query (`TeamTaskRepository.watchTasksFor`). An owner changes the status and writes in the log. Status changes and a manager's in-place edits are optimistic (laid over the stream until a newer `updatedAt` arrives, taken back on a refusal). An existing task's owners and events have no save button (Omer, 16/11/2026): each tick goes through a `DebouncedSaver` (`core/utils/debounced_saver.dart`), shown at once as a bloc draft (`TeamTaskDraftChanged`), sent 600 ms after the last tick as ONE `UpdateTeamTask` with the whole selection, one call in flight per field, flushed when the picker or the task closes; no events marked = a hint, nothing sent. The new-task form still saves everything with its one button. Both owner pickers and the owner filter list the permanent members first (blue shield) and the others in one closed fold "חברי צוות לא קבועים (N)" at the bottom, as the managers screen's owner filter (`AssigneesEditor.foldNonPermanent`, Omer msg 7770); a search or a picked member opens it. The list (`groupTeamTasks`, 16/11/2026): a card per category, by name, its header tinted with the category's colour from "ניהול קטגוריות" (`TeamTaskStyle.categoryHeader`); on top of it the tasks linked to the category itself under a labelled line "משויכות לקטגוריה", then a line "משויכות לכמה אירועים" and the tasks linked to several events of it (each list that is there gets its line, even when it is the only one) (`severalEventTasks`, with the events' names as chips; such a task is on every category of its events), then a titled, foldable section per event of the category, the ones not over yet first (nearest start first, an ongoing one counts), then the past ones (latest end first, `compareEventsByNearest`); an event with no category keeps a card of its own after the categories, then the pending events and the topics by name, "ללא שיוך" last. Inside every list the active tasks come first, by urgency (גבוהה, רגילה, נמוכה), then deadline and title (`compareTeamTasks`). The search bar (both tabs) matches, ignoring case, Hebrew points and quotes, any part of the link's name (and an event's category), the title, the description, the update log (text and writer), the owners' names and the contacts (`teamTaskSearchText`). The filter's link picker cannot create a new "אירוע שעוד לא נוצר" (`allowNewPending: false`). The rules (grouping, ordering, the filter) are pure functions in `core/utils/team_task_rules.dart`. The link picker marks several events with a box beside each ("שיוך ל-N אירועים"); a tap on a name with nothing marked still picks that one alone. Topics are a managed list ("ניהול נושאים", `utilities/Lists` → `TaskTopics`, backend `taskTopic.*`). Places (`TeamTasksPlace`): the admins' "משימות" card (`/team-tasks`, non-admins redirected to the tab with the query kept, `teamTasksRedirect`) and the member bar's 4th tab "משימות" (`/user/team-tasks`; removed 16/11/2026, back on 17/11/2026), shown only to a manager or to a member who owns a task that is not cancelled/duplicate (`memberShowsTeamTasksTab` / `showTeamTasksTab`); on the tab the screen's bar carries the member bar's settings and logout/home buttons instead of "home". A notification's `?task=<id>` link opens the task in either place (`AppRouter._teamTasksLink` keeps it across sign-in). "בליץ" (Blitz, formerly "זרקור" / Spotlight; the code keeps the spotlight names) in "המשימות שלי": the "⚡ בליץ" button above the list (every task still to be done there) or a long press on a card's header (that card only) opens a full-screen pass, one card at a time, in the order "המשימות שלי" shows them (Omer, 17/11/2026; it was the quietest first), with "אחורה" back to the cards already seen; every sideways move goes left to right ("לא עכשיו" flies right, the card "אחורה" returns to comes in from the right), with "עדכון קצר" (quick chips + a field, `addUpdate`), "סיימתי", "לא עכשיו" and the status menu; closing a task offers "ביטול"; a summary closes it, and the rows it changed flash green on the way back (rules `core/utils/team_task_spotlight.dart`, screen `widgets/team_task_spotlight.dart`); on the web the first entry of a tab paid for the emoji fallback font and the GPU programs mid-animation, so about 1 s after the tasks screen opens it lays out the Blitz emoji offstage (`spotlightWarmupGlyphs`) and, once per app session, draws Blitz itself for 0.7 s under its own opaque background). No import/export; the דו יומי `tasks`/`stages` are untouched. **Notifications** (Web Push, 16/11/2026): "📋 שובצת למשימה" + the task's title goes to every owner a `teamTask.insert|update` ADDED, minus the actor, and only to an active, unarchived member (every one since 17/11/2026, admin or not: `canGetTeamTaskNotifications` in `team_tasks_place.dart`, twin `canReceiveTaskPush` in `functions/src/push.ts`), on each of their subscribed devices; a failed send never fails the write, a 404/410 drops the subscription. Subscriptions: API-only collection `pushSubscriptions` (doc id = sha256 of the endpoint, so a device signing in as someone else moves to them; `site: main|preview` = which function stored it, and `api` / `apiPreview` each send only to their own), routes `/push/subscribe` and `/push/unsubscribe`; VAPID private key = Functions secret `WEB_PUSH_VAPID_PRIVATE_KEY`, the public key is in `push.ts` and `PushNotificationService`. Browser side: `web/push.js` (`window.shavtzakPush`, bridged by `lib/core/web/web_push*.dart`) and the `push` / `notificationclick` handlers at the end of `web/sw.js` (a tap focuses an open window and moves its hash, else opens `#/team-tasks?task=<id>`; `TeamTasksScreen.openTaskId` opens that task, or says "המשימה לא נמצאה"). App side (`PushNotificationService`): a popup on the admin home and on the members' screens (`UserNavigationShell`) when this device was never asked (`PushPromptDialog`; "לא עכשיו" holds until `AppVersionService.cachedVersion` changes; never after the browser's own refusal; an iPhone in Safari gets the add-to-home-screen steps instead; "הפעל התראות" never ends silently: a non-granted answer says so, and one that came back in under 1 s (`shavtzakPush.askedWithoutWindow`: Chrome stopped showing its window for the site, its site settings say "אין הרשאה", 17/11/2026) is `PushStatus.noWindow` with the browser's own path to allow it; that path, also for a blocked device, follows the user agent (`pushBrowserFromUserAgent`: Chrome, Samsung Internet, iPhone, any other = a generic line; `pushAllowSteps`)), a "התראות" card in the settings dialog (switch off / "הפעל התראות" / how to unblock), a quiet re-subscribe on every sign-in when permission is already granted (the in-app refresh unregisters the worker and with it the subscription) unless it was turned off on this device, and sign-out deletes the device's subscription on the server.

Each BLoC follows the pattern:
```dart
Event (user action) → BLoC (business logic) → State (UI updates)
```

Real-time updates use `emit.forEach` with Firestore streams for live data synchronization.

### Database Architecture

**Backend-Agnostic Design**: `DatabaseInterface` abstract class defines all database operations. Currently implemented with Firestore (`FirestoreDatabase`), but can be swapped for Supabase, local SQLite, etc.

**Collections**:
- `teamMembers` - Team member records. `homeCardOrder` = the member's own order of the admin home cards (ids in `HomeCardIds`, `core/utils/home_card_order.dart`), written only by `teamMember.setHomeCardOrder` (the member themself; `teamMember.update` never carries it). The home shows the saved ids it knows first, then the cards missing from it in the default order
- `events` - Event records. `items: [{itemId, showInEventExport, showInCalendarExport}]` = "מה יש באירוע": ids into the managed list `utilities/Lists` → `EventItems` (`{id, name, emoji|null, sortOrder, isArchived}`, managed in "ניהול מה יש באירוע" on the events screen like the categories, backend `eventItem.*`, `EventItemBloc`). The switches pick the event picture / the calendar picture; the member's card shows every item. An archived item stays on its events; a deleted one is skipped. An `event.update` without the `items` key keeps the stored items (old builds)
- `assignments` - Assignment records (junction table with foreign keys). `watchAssignmentsByEvent` holds a cache-only first answer until the server confirms (≤ 1.5 s, `holdCacheUntilServer`): a member's cache holds mostly their own assignments, so that first answer flashed "only you". The one-time contact ("פרטי איש קשר חד-פעמי לשיבוץ", 06/12/2026): `alternativePhoneNumber` + `alternativeContactName`, set in the notes dialog; wherever the app calls for an assignment ("מי איתי" and its picture/PNG, the event's assignments dialog, attendance) the one-time phone comes first (`assignmentCallTarget`, `core/utils/one_time_contact.dart`) and only its name is written next to the call icon (`oneTimeContactName`), the assignments screen shows "name · phone"; the backend writes the name only when the key is present (an old build keeps it)
- `tasks` - Task records for the דו יומי task screens (subtasks embedded as an array; `stageId` + optional `assemblyTime`)
- `stages` - Stages of a דו יומי event (`eventId`, `date` as a plain `yyyy-MM-dd`, contacts embedded); deleting a stage deletes its tasks
- `pushSubscriptions` - Web Push subscriptions (API-only, see TeamTaskBloc's notifications)
- `eventAttendance` - Event attendance ("נוכחות באירועים", 02/12/2026; spec `docs/superpowers/specs/2026-12-02-event-attendance-design.md`): doc id `<eventId>_<memberId>` (a "שיבוץ מרובה" member with several assignments in the event: a row and a doc per assignment, `<eventId>_<memberId>_<assignmentId>` with `assignmentId`, 06/12/2026, `splitsAttendanceRows`; rows also show the one-time contact name, a call button and the assignment's notes), `arrived`, `markedAt`, `markedById`, `markedByName`, `log: [{arrived, at, byId, byName}]` (oldest first, ≤ 200), never deleted. Written only by `attendance.set` (`functions/src/attendance.ts`: an admin or `canAccessAttendance`, the event not on hold and today, Israel, one of its days, the member assigned in it; the same state again = no write). Read by any authorized member. Screens `/attendance` (today's events, `attendanceEvents`) and `/attendance/<eventId>` (one row per assigned member, `attendanceRows` in `core/utils/attendance_rules.dart`; mark at once, unmark asks, custom hours shown); at the bottom of `/attendance` a folded "אירועי עבר" section (03/12/2026, msg 8616: `pastAttendanceEvents`, last day before today, not on hold, latest end first, `pastPageSize` = 20 then "הצג עוד", the search covers it and opens it), and `/attendance/<eventId>` of an event not on today is read only (a grey "לצפייה בלבד" bar, no ticks); home card `HomeCardIds.attendance` for admins and the member switch "גישה למסך נוכחות" (`TeamMember.canAccessAttendance`, which also gives the `/choice` home). מסך מנהלים: each event whose first day has come shows "X מתוך Y נוכחים" (`attendanceByEvent`). **Self check-in** (03/12/2026, spec `docs/superpowers/specs/2026-12-03-self-attendance-design.md`): on `/user/assignments` each card shows, first under its title, a "סימון הגעה" button from two hours before the event's assembly (06/12/2026, `selfCheckInLead` / `SELF_CHECK_IN_LEAD_MINUTES`) up to its estimated team end (`eventStretch`, also for a member with custom hours; multi-day = one window), a confirm (no undo), then "הגעת ב-HH:mm" (also for a manager's mark) (`SelfCheckInBar`, rules `selfCheckInState`); backend `attendance.selfMark` (`{eventId}`: the caller only, assigned, not on hold, inside that window on the Israel clock, arrived only); the managers' screen adds "(סימון עצמי)" when `markedById == memberId`. **"פקח"** (03/12/2026, msg 8641): a permanent member gets a small square 👮🏻 button on the right of the self check-in, in the same window (also after marking himself), opening `showAttendanceCheckerDialog` = `AttendanceMarkingPanel` (the event screen's own body) full screen; `attendance.set` accepts him (`attendanceRole` = 'checker') only in an event he is assigned to, inside the same window on the Israel clock (inside it the event counts as today even the evening before)
- `shamapChanges` - The שמ"פ changes feed ("שינויים לשמ\"פ", 02/12/2026; spec `docs/superpowers/specs/2026-12-02-shmp-changes-design.md`), replacing the old "ייצוא שמפים" dialog. An event's switch "להתריע על שינויים בשיבוצים" (`events.trackShamapChanges`; an `event.update` without the key keeps it), or its category's switch "מעקב שינויים לשמ\"פ" (03/12/2026, msgs 8697 / 8702: `trackShamapChanges` on the category in `utilities/Lists` → `Categories`, set in the category's edit dialog, the list shows a small green "מעקב שינויים דולק"; a `category.update` without the key keeps it; the category wins: the event form shows the event's switch on, greyed, "מופעל מהקטגוריה" (`ShamapTrackSwitch`), while the event keeps its own value underneath; `isShamapTracked` in `functions/src/shamap_category.ts`, twin `categoryTracksShamap` in `shamap_change_rules.dart`; turning it on starts a baseline at once for every event of the category whose last day is today or later, turning it off (or deleting the category for good) re-runs every event of it so each falls back to its own switch; an event moved into / out of such a category follows it from that write), makes the backend keep a baseline in `shamapTracking/<eventId>` (backend only: `active`, `location` = the place name, `members: {<id>: {from, to}}` = the days each assigned member comes, `yyyy-MM-dd`, custom hours' days when set) and, after EVERY event/assignment write (`recordShamapChanges` at the end of the ten write paths in `index.ts`; `event.delete` records "האירוע נמחק" before its cascade: every tracked member assigned at the deletion gets it, even one assigned only since their open row, with the days they had (msg 8667); an event pending its deletion cascade is never tracked again; the screen shows a red "האירוע נמחק" tag in the event header and the line in red), diff it against the live state (`diffShamapState`, `functions/src/shamap_changes.ts`) for every NON-permanent member who is not "שיבוץ מרובה" (`allowMultipleAssignments`). ONE open row per member per event, the NET change only (Omer, msgs 8487 / 8491, `planShamapRows`): a row keeps where the member stood when it opened (`prevAssigned`, `prevDays`, `prevLocation`) and where they stand now (`assigned`, `days`, `location`, `eventDeleted`); a further change moves "now", a row that nets to nothing (hours added and removed, assigned and removed again) is deleted, a handled row is never touched (the next change opens a new one). Also `eventName`, `categoryId`, `memberName`, `at`/`byId`/`byName` (the last change), `openedAt`, `handled`, `handledAt`, `handledById`/`handledByName`. The baseline is rewritten whole, never merged. Turning the switch on stores a baseline only (no rows: only changes from then on); off stops recording, rows stay. A failed recording never fails the write; the next write to the event catches up. `shamapChange.setHandled {changeId, handled}` (an admin or `canAccessShamapExport`) ticks a row for everyone. Read by any authorized member. Screen `/shamap` (`ShamapChangesScreen`, rules `core/utils/shamap_change_rules.dart`): rows by event under the category colour with the event's days, place and hours inside the header, newest first, a tick hides the row with a 5 s floating "ביטול" snackbar, "הצג מטופלים" shows the ticked ones; home card `HomeCardIds.shamapExport` (id kept) for members with the switch "גישה למסך שינויים לשמ\"פ" (`canAccessShamapExport`)
- `teamTasks` - Team tasks ("משימות"): `serial` (the task's running number "מס\"ד", 01/12/2026: given by `teamTask.insert` inside its transaction from `counters/teamTasks.last` (test: `test_counters`; no client rule), never sent by the app, kept by every other write, never reused; shown as a muted "#47" before the title on the row, the card, Blitz and the duplicate picker, a duplicate's line reads "כפילות של: #12 <title>", the first column "מס\"ד" of the managers table / Excel / image, and the search finds "#47" (that task alone) or "47" (`teamTaskMatchesSearch`); null = not numbered yet: older tasks are numbered once by `scripts/backfill_task_serials.py`, by `createdAt`), `title`, `description`, `link: {type: event|category|topic|pendingEvent, id} | null` (with several events: the first one, so an older app version still sees it), `eventIds` (every event of the task, the link's first; empty unless the link is an event; a document without it reads as the link's event alone; an `update` without the key keeps the stored ones while the first event stays), `urgency` (`low|normal|high`, missing = `normal`; an `update` without it keeps the stored one), `assigneeIds`, `subtasks` (legacy: none since 16/11/2026, never sent by the app; an `update` without the key keeps the stored ones), `contacts`, `deadline` (`yyyy-MM-dd` | null), `status`, `duplicateOfId`, `updates: [{id, text, at, byId, byName}]` (newest first), `ownerIds` (derived), `completedAt`, `createdAt`, `createdById`, `updatedAt`. Writes only through the backend (`teamTask.insert|update|delete|setStatus|setSubtaskDone|addUpdate|editUpdate|deleteUpdate`, `functions/src/team_task_ops.ts`; every event in `eventIds` must exist, on an update only the added ones are checked; an update is edited/deleted by its writer or a manager, `editedAt` marks it "(נערך)"); read rule (`canReadAllTeamTasks`): a manager or a member with "מסך מנהלים" (`canAccessSummaryScreen`, READ ONLY, 29/11/2026: the managers screen's "משימות" tab counts every task; the tasks screen still hides "כל המשימות" from them, which is UI gating, not a data boundary), else `request.auth.uid in resource.data.ownerIds` or `mentionIds`. `pendingEvent` = "אירוע שעוד לא נוצר", a placeholder in `utilities/Lists` → `PendingEvents` (`pendingEvent.insert|update|permanentlyDelete|link`, `functions/src/pending_events.ts`); `pendingEvent.link` moves all its tasks to the real event (`eventIds` = that event) and removes it

**Environment-Aware Collections**: In test mode, all collections are prefixed with `test_` (e.g., `test_teamMembers`, `test_events`, `test_assignments`) to completely isolate test data from production.

**Key Pattern - Relation Population**:
Assignments store only `eventId` and `teamMemberId` (foreign keys), but the repository populates full `Event` and `TeamMember` objects via `_populateAssignmentRelations()` for UI display. This prevents denormalization issues.

**Real-time Updates**:
Firestore implementation provides both async methods (getX) and stream methods (watchX) for real-time updates.

### Environment Switching System

The app supports **test** and **production** environments with complete data isolation:

**EnvironmentService** (`lib/core/services/environment_service.dart`):
- Singleton service extending ChangeNotifier
- Detects environment from URL path (`/test/*` routes = test mode)
- Properties:
  - `isTestMode`: Boolean flag
  - `collectionPrefix`: 'test_' or '' (empty string)
  - `cachePrefix`: 'test_' or ''
  - `routePrefix`: '/test' or ''

**Environment-Aware Architecture**:
The app provides two approaches for implementing test-only features:

1. **Simple UI Changes** (Current Approach):
   - Use `EnvironmentService.instance.isTestMode` directly
   - Wrap with `ListenableBuilder` for reactive UI updates
   - Perfect for: visibility changes, different icons, simple conditional logic
   - Example: FAB button showing smiley emoji in test mode

2. **Complex State Management** (Factory Pattern):
   - Use `EnvironmentAwareFactory` and `ServiceLocator` for advanced scenarios
   - Use when you need: different BLoC implementations, alternative repository behaviors, test-specific business logic
   - Infrastructure ready for future complex test-only features
   - Migration approach: start simple, upgrade to factory when complexity demands it

**How it works**:
1. On app initialization, EnvironmentService detects current mode from URL
2. FirestoreDatabase uses `collectionPrefix` for all collection names
3. UserCacheService uses `cachePrefix` for localStorage keys
4. Router uses `routePrefix` for all route paths
5. Users can toggle between environments via EnvironmentSwitcherButton
6. TestEnvironmentIndicator shows visual warning when in test mode

**Route Structure**:
```
Production:              Test:
/whoami                 /test/whoami
/admin                  /test/admin
/admin/team-members     /test/admin/team-members
/admin/events           /test/admin/events
/admin/assignments      /test/admin/assignments
/user/assignments       /test/user/assignments
/user/constraints       /test/user/constraints
/user/du-yomi[/<id>[/edit]]  /test/user/du-yomi[/<id>[/edit]]  (members' דו יומי tab; /edit = managers' editing screen)
/user/team-tasks        /test/user/team-tasks      (members' "משימות" tab, only for owners and managers)
/team-tasks             /test/team-tasks           (admins' "משימות" screen; non-admins redirected to the tab)
/du-yomi[/<id>[/edit]]  /test/du-yomi[/<id>[/edit]]  (admins' own דו יומי screen)
/tasks                  /test/tasks                (link-only checklist)
/attendance[/<eventId>] /test/attendance[/<eventId>] (event attendance: admins + "גישה למסך נוכחות")
/shamap                 /test/shamap               (the שמ"פ changes feed: "גישה למסך שינויים לשמ\"פ")
```

### User Authentication System

The app uses a **user-based authentication** system via the "מי את/ה?" (Who are you?) screen:

**Key Components**:
- **TeamMember.uniqueKey**: UUID for each team member (stored in DB, not shown in UI)
- **TeamMember.isAdmin**: Boolean flag for admin permissions
- **TeamMember.isPermanent**: Boolean flag distinguishing permanent vs non-permanent members
- **TeamMember.canManageTasks**: "ניהול משימות דו יומי", a non-admin creates, edits and deletes the דו יומי stages and tasks (admins always can; app `canManageTasks` in `task_utils.dart`, backend `requireTaskManager`). Toggled in the team-member modal
- **TeamMember.canManageTeamTasks**: "ניהול משימות צוות" (14/12/2026, split from `canManageTasks`, which held both): a non-admin sees and edits every team task, topic and pending event (app `canManageTeamTasks` in `team_task_rules.dart`, backend `requireTeamTaskManager`, rule `canReadAllTeamTasks`). A member document without the field takes the value of `canManageTasks` everywhere (model, `memberManagesTeamTasks`, the rule), so no data migration; `teamMemberDocFromJson` keeps the stored value when an old build omits it. Toggled in the team-member modal, under the דו יומי switch
- **UserSelectionRepository**: Manages user selection, validation, and caching
- **UserCacheService**: Browser localStorage with environment-aware keys
- **UserSelectionBloc**: State management for authentication flow

**Authentication Flow**:
1. App loads → EnvironmentService.initialize() detects test/prod mode
2. UserSelectionBloc checks for cached user in localStorage
3. If cached user found → validate against Firestore → emit UserAuthenticated
4. If no cached user → emit UserSelectionRequired → redirect to /whoami
5. User selects themselves from list → save uniqueKey to cache → redirect based on isAdmin

**Session Persistence**:
- Cached in browser localStorage (works across desktop, mobile browser, PWA)
- Separate cache keys for test vs production (`test_selected_user_key` vs `selected_user_key`)
- Survives page refreshes and browser restarts
- Can sign out to clear cache and return to /whoami

**Access Control**:
- **Admin users** (`isAdmin: true`): Can access both `/admin/*` and `/user/*` routes
- **Non-admin users** (`isAdmin: false`): Restricted to `/user/*` routes only
- **Unauthenticated**: All routes redirect to `/whoami` (or `/test/whoami` in test mode)

### Routing Architecture

Uses **go_router** with **StatefulShellRoute** for nested navigation:

```
Root (GoRouter)
│
├── /whoami (WhoamiScreen) - User selection with search
│
├── /admin (AdminChoiceScreen) - Landing page for admins
│   │   (cards one under the other on a phone; from 900 px wide two rows, `homeCardColumns`.
│   │    A long press + drag, finger or mouse, reorders them live: `ReorderableHomeCards`,
│   │    saved per member on the server, `TeamMember.homeCardOrder`)
│   ├── Choice 1: Personal area (/user/assignments)
│   ├── Choice 3: דו יומי (/du-yomi, own screen, non-admins redirected to the tab)
│   └── Choice 2: Management interface (SwipeablePageView)
│       ├── /admin/team-members - TeamListScreen
│       ├── /admin/events - EventListScreen
│       └── /admin/assignments - AssignmentListScreen
│
├── /user (UserNavigationShell with bottom navigation)
│   ├── /user/assignments - UserAssignmentsScreen (default)
│   ├── /user/constraints - ConstraintsScreen OR AvailabilityScreen
│   │   (depends on isPermanent field)
│   └── /user/du-yomi (TasksScreen) - דו יומי tab: event list
│       └── /user/du-yomi/<eventId> (EventTasksScreen) - one event's stages and tasks
│
├── /tasks (ChecklistLinkScreen) - the checklist: admin version for admins,
│   the member's own items otherwise. Link-only: no tab, menu or card
│   navigates here; a signed-out visitor is returned to the link after
│   signing in (AppRouter.postAuthDestination). The same holds for a link to
│   one דו יומי event (`#/du-yomi/<eventId>`, the link sent to the team: a
│   member lands on it in the "דו יומי" tab, `/user/du-yomi/<eventId>`).
│
└── /test/* - Mirror routes for test environment
    └── (same structure as above with /test prefix)
```

**Navigation Patterns**:
- **Admin Management**: SwipeablePageView (horizontal swipe between screens)
- **User Interface**: UserNavigationShell (bottom navigation bar with 3 tabs: האירועים שלי, מגבלות/זמינות, דו יומי, plus a 4th "משימות" for a member who owns a team task or manages tasks)
- **Modal Dialogs**: Event creation/editing, assignment creation, quota reduction

**Route Protection**:
- All routes require authentication (redirect to /whoami if not authenticated)
- Admin routes redirect non-admin users to /user/assignments
- Router listens to UserSelectionBloc state changes for dynamic redirects

### Role-Based System

**RoleType**: 18 roles, each with an English enum value, a Hebrew display name (`hebrewName` extension) and a database key — see `lib/core/constants/role_types.dart`.

**Team Member Capabilities**: Each TeamMember has `Map<RoleType, bool> roleCapabilities` indicating which roles they can perform.

### Constraints and Availability System

The app handles team member availability differently based on member type:

**For Permanent Members** (`isPermanent: true`):
- **Default**: Available for all events
- **Constraints**: Can request to mark dates as unavailable (ConstraintType.unavailability)
- **Approval Required**: Constraint requests start with ConstraintStatus.pending
- **Admin Review**: Admin must approve or reject via team members screen
- **UI**: ConstraintsScreen (`/user/constraints`)

**For Non-Permanent Members** (`isPermanent: false`):
- **Default**: Unavailable for all events
- **Availability**: Can mark dates when they ARE available (ConstraintType.availability)
- **Immediate Effect**: Availability has ConstraintStatus.approved automatically
- **No Admin Review**: Takes effect immediately upon creation
- **UI**: AvailabilityScreen (`/user/constraints`)

**DateConstraint Entity**:
```dart
DateConstraint {
  DateTime startDate;           // Required
  DateTime? endDate;            // Optional (null = single day)
  String? note;                 // Optional text note
  ConstraintStatus status;      // pending, approved, rejected
  ConstraintType type;          // unavailability, availability
}
```

**Constraint Logic**:
- Used by `TeamMember.isAvailableOn(DateTime date)` method
- Used by `Assignment.hasConflicts` for conflict detection
- Displayed in assignment creation flow with warning popups
- Admin can see pending requests in team member modal (indicated by yellow exclamation mark)

### Assignment Status System

Events are color-coded based on assignment completion status:

**EventAssignmentStatusHelper** calculates:
- **None** (Light Red): Event has quotas but zero assignments
- **Partial** (Light Orange): Event has some assignments but not all quotas filled
- **Complete** (Light Green): All role quotas are fully assigned
- **No Quotas** (No Color): Event has no role quotas defined

Used in:
- Event list screen row backgrounds
- Event cards and details

### V1 Import Support

The V1 system used Excel/Google Sheets. The codebase includes:
- `excel` package for importing V1 data
- `RoleTypeExtension.fromHebrewName()` to map V1 Hebrew role names
- `V1 excel & google apps script/` directory contains the old system for reference

### The assignments picture ("תמונת שיבוצים")

One picture, three places, all built by `EventAssignmentsShareDataBuilder` + `EventAssignmentsShareCard`: the "מי איתי באירוע?" popup on `/user/assignments` (live, with a call row per member: the whole name row is the target, then a "להתקשר ל…?" confirm; the viewer's own row reads "אני" in green), the דו יומי עריכה panel (read-only), and the admin export PNG. Details under the name are 3 one-line rows (date | התייצבות | מיקום / the other times / משתתפים), shrunk to fit. On screen (`EventAssignmentsFitPicture`) it fits the room with no scrolling: columns = room ÷ 112 px (≥ 1, ≤ roles), names ≈ 16 px, and a tall event is laid out wider (`FillBoxWidth`) so it still fills the width. The export (`EventAssignmentsExportPicture`) is that same layout for a 390-pt phone, captured 1080 px wide (`SharePreviewDialog.outputWidth`). Every role header carries its head count, "נהג (3)" (`EventAssignmentsShareDataBuilder.roleTitle`: the people listed under it), in every place, on screen and in the PNG alike. The managers' 👥 window (`EventTeamMembersDialog` with `canShare`) has a "תפקיד | לייבל" selector under its title (the summary screen's two-way selector look) when the event has a labeled assignment; role by default, and the share exports what is shown. Grouped by label, each label's card has a 2 px frame and a centred 26 pt title in the label's own colour (`AssignmentLabel.color` → `EventAssignmentsShareSection.colorHex`), "ללא לייבל" dark grey.

The assignment cell's member picker on `/admin/assignments` (`MemberPickerField`): while a name is typed, it also lists the matching "שובצו כבר" and "בעלי מגבלות / לא זמינים" members under their own headers (`loadSearchGroups`, loaded each time it opens); picking one opens that group's own window for that member alone (`onlyMemberId`), whose "שבץ בכל זאת" is the confirm. The "סינון שיבוצים" window has one name search over its three lists (categories, labels, events); a hidden ticked item still filters.

## Common Development Patterns

### Creating a New Screen
1. Create screen file in `lib/presentation/screens/<feature>/`
2. Use `Directionality(textDirection: TextDirection.rtl)` wrapper for RTL
3. Access BLoC via `context.read<FeatureBloc>()` or `context.watch<FeatureBloc>()`
4. Use Hebrew text throughout
5. Add route to `lib/core/router/app_router.dart`
6. Consider environment awareness (test vs prod routes)

### Adding a New Entity
1. Create entity in `lib/domain/entities/`
2. Extend `Equatable` for value equality
3. Add `copyWith()` method for immutability
4. Create model in `lib/data/models/` with `toFirestore()` and `fromFirestore()`
5. Add methods to `DatabaseInterface` and implement in `FirestoreDatabase`
6. Remember to use `environmentService.collectionPrefix` in Firestore collection names
7. Create repository in `lib/data/repositories/`
8. Create BLoC events, states, and bloc in `lib/presentation/bloc/<feature>/`

### Working with Assignments
- Always use `AssignmentRepository` methods that auto-populate relations
- Check for conflicts: `assignment.hasConflicts`, `assignment.conflictWarnings`
- Never manually join data - use the repository's population methods
- Consider team member availability based on isPermanent and constraints
- **Custom hours** (partial attendance): an assignment may carry `customStartAt`/`customEndAt`, both `yyyy-MM-ddTHH:mm` on the Israel wall clock (`formatWallMoment`), both set or both null, end after start. Shown through `formatCustomHours` / `formatCustomHoursByWeekday` only, which wrap the range in a right-to-left isolate (`rtlHours`) so the start is on the RIGHT in every Hebrew line, days and times alike (Omer, 20/12/2026, msg 15041; it was on the left since 06/12/2026), and keep each end of a range across days whole when the line wraps. Its window is those hours when they parse, else the event's stretch (`assignmentWindow` / `Assignment.windowIn` in `core/utils/event_stretch.dart`, twin in `functions/src/event_stretch.ts`); every conflict check, the ICS feed and the "משובץ גם ב…" days judge that window. On the wire the client always sends both keys: on an update an **absent** key keeps the stored hours (old builds) and an explicit `null` clears them; `insert`/`insertBatch` with no hours inherit the member's hours in that event, `saveBatch` never inherits. One set of hours per member per event (`allowMultipleAssignments` members exempt) — the backend refuses a split with 400, so every client path that stages hours stages them on all of the member's roles (`functions/src/assignment_hours.ts`). An `event.update` that moves the event's days or times must carry `customHoursResolutions` for every assignment with hours, else 409. The dialog that asks for them (`CustomHoursResolveDialog`) preselects a default (01/12/2026, msgs 7780 / 7790, `followEventTimes` in `core/utils/custom_hours_follow.dart`), triggered ONLY by a change of "שעת התייצבות" (`assemblyTime`) or "שעת סיום משוערת של הצוות" (`teamEndTime`), both old and new readable, with the days unchanged: hours starting at the old assembly on the first day take the new assembly, hours ending at the old team end on the last day take the new team end, the other end stays; nothing matched = no default, a result that does not end after it starts = no default and the card says why. And the dialog asks only about touched members (msg 7795, `splitHoursQuestion`): with the days unchanged, a member is asked when that default applies to them (or would be invalid) or their hours no longer overlap the new event; everyone else is sent back unchanged with no question, and nobody touched = no dialog at all. Moved days still ask everyone.

### Working with Environments
- Always use `EnvironmentService.instance` to get current environment
- Use `environmentService.collectionPrefix` for Firestore collections
- Use `environmentService.cachePrefix` for localStorage keys
- Use `environmentService.routePrefix` for route navigation
- Test environment switching during development
- Be aware that test and production data are completely isolated

### Environment-Aware Development Patterns

**When to use each approach:**

1. **Direct EnvironmentService access** (Simple changes):
   ```dart
   ListenableBuilder(
     listenable: EnvironmentService.instance,
     builder: (context, _) => YourWidget(
       child: EnvironmentService.instance.isTestMode
         ? TestSpecificWidget()
         : ProductionWidget(),
     ),
   )
   ```
   Use for: UI variations, conditional visibility, different icons/text

2. **Factory Pattern** (Complex state management):
   ```dart
   // Instead of: context.read<EventBloc>()
   final bloc = serviceLocator.createEventBloc();
   ```
   Use for: Different business logic, alternative repositories, test-only BLoC features

**Migration Guidelines:**
- Start with direct `EnvironmentService.instance` access for new features
- Upgrade to factory pattern when complexity increases (multiple environment-specific implementations)
- Keep both approaches available - they serve different complexity levels

### CRITICAL: Implementing Real-Time Updates

**This is mandatory for ALL new features.** The app uses Firestore streams for real-time updates. If you don't follow this pattern correctly, the UI will NOT update when data changes in the database.

#### How Real-Time Updates Work

1. **Firestore** emits changes via `snapshots()` streams
2. **Repository** exposes `watchX()` methods that return these streams
3. **BLoC** subscribes to streams and rebuilds state when data changes
4. **Equatable** compares old vs new state to determine if UI should update
5. **UI** rebuilds when state changes

#### The Golden Rule: Equatable Props

**NEVER use just IDs in Equatable props. ALWAYS use the full Equatable object.**

```dart
// ❌ WRONG - UI will NOT update when event properties change
@override
List<Object?> get props => [
  event.id,           // Only compares ID, not content!
  assignment?.id,     // Only compares ID!
];

// ✅ CORRECT - UI WILL update when any property changes
@override
List<Object?> get props => [
  event,              // Full Event object (extends Equatable)
  assignment,         // Full Assignment object (extends Equatable)
];
```

**Why this matters:**
- When an event's location changes, `event.id` stays the same
- Equatable sees "same ID" and considers the state unchanged
- BLoC doesn't emit because it thinks nothing changed
- UI never updates, even though the database changed

#### Checklist for New Features

When creating any new state class or model that will be used in BLoC states:

1. **Extend Equatable** on all entities and state classes
2. **Include ALL relevant fields** in the `props` getter
3. **Use full objects, not IDs** for related entities
4. **Test real-time updates** by manually changing data in Firebase Console

#### Example: Correct State Implementation

```dart
// Entity with proper Equatable
class Event extends Equatable {
  final String id;
  final String name;
  final String location;
  // ... other fields

  @override
  List<Object?> get props => [id, name, location, /* ALL fields */];
}

// State class with proper props
class MyFeatureLoaded extends MyFeatureState {
  final List<Event> events;
  final TeamMember? selectedMember;

  @override
  List<Object?> get props => [
    events,          // Full list of Equatable objects
    selectedMember,  // Full Equatable object, not selectedMember?.id
  ];
}

// Custom model with proper props
class MySlot extends Equatable {
  final Event event;
  final Assignment? assignment;

  @override
  List<Object?> get props => [
    event,       // ✅ Full object
    assignment,  // ✅ Full object (nullable is fine)
  ];
}
```

#### BLoC Stream Subscription Pattern

```dart
// In your BLoC, subscribe to Firestore streams:
_subscription = _repository.watchItems().listen(
  (items) {
    // Emit new state - Equatable will compare with previous
    add(RebuildFromData(items));
  },
);

// The stream will automatically emit when Firestore data changes
// No manual refresh needed if Equatable is set up correctly
```

### Firebase Best Practices
- Use batch operations for multiple writes (`insertTeamMembersBatch`)
- Validate foreign keys before creating assignments (see `_validateAssignmentForeignKeys`)
- Use Timestamps for date storage in Firestore
- Real-time streams auto-cleanup when BLoC is disposed
- Always prefix collection names with `environmentService.collectionPrefix`

### User Authentication Best Practices
- Always check `UserSelectionBloc` state before accessing user-specific data
- Use `context.read<UserSelectionBloc>().state` to get current user
- Validate admin access for admin-only operations
- Handle UserSelectionRequired state by redirecting to /whoami
- Remember cache is environment-aware (test cache ≠ prod cache)

## Important Notes

- **Platform**: This is a Flutter Web application
- **Language**: All UI text is in Hebrew. Keep code comments in English.
- **RTL**: Always wrap screens with RTL directionality
- **Immutability**: Entities use `copyWith()` methods, never mutate directly
- **Null Safety**: Full Dart null-safety enabled
- **Testing**: Real test suite — run it with `cd shavtzak && flutter test` (2090 passing as of 2026-11-11; Functions: 479). Uses `bloc_test`, `mockito`, `fake_cloud_firestore`. Add tests alongside new features.
- **Environment Isolation**: Test and production are completely separate (data, cache, routes)
- **User-Based Auth**: No traditional Firebase Authentication - uses cached team member uniqueKey

## Features To Be Implemented

### Event Duplication ☐
- Create BLoC event to duplicate event with new date/time
- Copy all assignments
- Detect date constraint conflicts
- Show duplicated event modal with conflict highlighting (bright red)

### Constraint Request UI Enhancement ☐
- Yellow exclamation mark on team member cards with pending requests
- Admin can see, approve, or reject constraint requests in team member modal
- Notification system for pending requests

## Development Workflow

### Starting Development
1. Navigate to Flutter app: `cd shavtzak`
2. Install dependencies: `flutter pub get`

### Testing Changes
When making changes to the code:
1. Run `flutter analyze` to check for compilation errors and warnings
2. **Do not run the app** - I will run the app myself to test the changes
3. If `flutter analyze` passes, the code is ready for testing
4. I will test the changes myself

**How I actually test — do not plan around `/test`.** I run the app locally against
**production** data (`flutter run` from the feature worktree), and once it looks good
I ship straight to production. I rarely use the `/test` environment, even for local
testing. So don't propose "verify it in `/test` first" as the safety net, and don't
treat `/test` coverage as a substitute for real verification.

**Consequence for backend changes:** a local `flutter run` still calls the *deployed*
`api` Cloud Function — `backend_api_service.dart` hardcodes
`us-central1-<project>.cloudfunctions.net` with no localhost override, there is one
shared `api` deployment for both prod and `/test`, and `firebase.json` has no
`emulators` block. So when a change touches `functions/`, **deploy Functions before
asking me to test the client locally**, and design the backend change to be
backward-compatible so deploying it ahead of the UI is safe. Verify backend logic
locally with `cd functions && npm test` — the serializers are pure functions with
injected data and an injected `now`, so unit tests substitute for a staging
environment on this kind of work.

### Deploying
- **Web**: Auto-deploys on merge to `main`. `.github/workflows/web.yml` triggers on every push to `main` (and runs as a check on pull requests, but its `Deploy` step is gated to `github.ref == 'refs/heads/main'`, so a PR build never publishes). It runs `flutter build web --release --base-href /Shavtzak/` from `shavtzak/`, verifies the emitted service worker self-destructs, then pushes `shavtzak/build/web/` to GitHub Pages via `peaceiris/actions-gh-pages@v4`. **Do not tell the user to run `flutter build web` and deploy it manually** — merging to `main` is the deploy.
- **App cache (service worker)**: `shavtzak/web/sw.js` keeps the whole app on users' devices, so a returning load makes no request to GitHub Pages or the Flutter/Firebase CDNs. CI pins it to each build (`node tool/generate_service_worker.mjs build/web`, after `flutter build web`); unpinned (e.g. under `flutter run`) it does nothing. Consequence: **the first open after a deploy still shows the previous build** (instantly) while the new one installs in the background; the next open has it. The version-gate "רענון האפליקציה" button is a clean reinstall (`shavtzak/web/app_refresh.js`): it reads the newest `sw.js` manifest (which also lists each file's size), wipes the worker and its app caches, downloads every file fresh behind a full-screen progress screen (Lottie: `assets/animations/salute_loading.json` while downloading, `download_failed.json` with a retry button on failure — both generated by `tool/*_gen.py`, played by `web/lottie/lottie_light.min.js` 5.12.2), checks each against its sha256, re-registers `sw.js` and reloads; a failed download never reloads. User rules for the animation: the salute always plays at least one whole loop (a quick download waits for it before reloading), and on failure the salute finishes its loop and the crying starts from the very picture it ends on (`download_failed.json` = turn + first cry, then `playSegments` loops the cry). `?refreshdemo` / `?refreshdemo=failed` in the address shows the screen. Kill switch: replace `sw.js` with a worker that unregisters itself and deploy.
- **Feature stories** (20/11/2026; a standing list since 26/11/2026): new features, Instagram-style. `utilities/information` → `WhatsNewStories: [{type: video|image, file: 'stories/<id>.mp4', audience: all|managers|permanent|summary}]` (empty = none), NOT per version: a new story is appended, a removed one never shows. Each story shows once per browser (prefs `stories_seen_files`, the files opened here, marked as the screen opens; the old `stories_seen_version` = `V5.6.7` counts `stories/event-items.mp4` as seen, `seenStoryFiles`). On any load after sign-in, while the browser runs the server's version (`storiesMayShow`), `FeatureStoriesGate` (in `MaterialApp.router`'s builder) opens `FeatureStoriesViewer` with the unseen ones (`unseenStories`) for the member's audience (`storiesFor`: a non-permanent member sees only `all`, `summary` = admins + members with "מסך מנהלים" (29/11/2026; an older build reads it as `all`), admins see all), and the notifications popup waits for it (`FeatureStoriesGate.whenIdle`). Bars at the top, tap left = next, an image 5 s, a muted video its own length, a failed one skipped, end screen "צפייה מחדש" / "סגירה". `?stories=stories/a.mp4,stories/b.png` (before the `#`) opens them, seen or not, without marking (previews). Files: `shavtzak/web/stories/` = exactly the listed stories, out of the precache. Made with the `feature-story` skill (`.claude/skills/feature-story/SKILL.md`): real screens captured by `shavtzak/tool/story_capture/` → the Remotion project `feature_stories/` → `npm run render -- <id>`.
- **iPhone keyboard fix**: `shavtzak/web/ios_keyboard_fix.js` (loaded first in `web/index.html`) makes the keyboard open on the FIRST tap of any text field on iOS — Flutter focuses its hidden input from code, which iOS ignores, so without it every field needed two taps (bare Flutter apps too, Flutter 3.41 and 3.47). It re-gives the focus inside the tap's `touchend` and `click` (the `click` one is what iOS honours). Add `?kbdlog` to the address for an on-screen event log when debugging it on a phone.
- **Hebrew carets and selections**: the browser's hidden text input that Flutter keeps over a focused field is never laid out like the text on screen (other font, left-to-right, other line height), and whatever the browser does through it follows that layout. Four things keep carets and highlights on the letters; do not undo them. (1) `assets/fonts/Rubik-*.ttf` carry an added zero-width glyph for the line break (`tool/patch_font_line_break.py`, guarded by `test/core/fonts/rubik_line_break_test.dart`); without it every Hebrew line that ends with Enter is measured 0.7 of the font size away from where it is painted. (2) The editing screen's text editor uses `RtlTextEditingController` (a click past a line's end stays on that line), `RtlArrowKeys(multiline: true)` (↑/↓ by the lines shown) and `selectionWidthStyle: tight` (on iPhone and Safari the default highlights a word up to the field's left edge). Other Hebrew fields of several lines have only (1). (3) The iPhone-only block in `web/index.html` sends touches to Flutter instead of that input and gives the input the app's font, the text's direction and the caret's 3 px, so the iPhone's own grey selection highlight and Cut/Copy menu land on the selected word. (4) CI builds with Flutter 3.47+, the first to give that input its line height.
- **Startup never waits on the backend for a returning member**: `main.dart` opens on the member snapshot this device saved (`UserSelectionRepository.restoreFromSnapshot`) and confirms the session in the background (`RevalidateRestoredSession`: a 401/403 or a missing member signs out, no answer keeps the session). The calendar config is fetched in the background too.
- **Branch previews with backend changes**: `index.ts` also exports `apiPreview`, the same Express app under another name. `PREVIEW_API=1 bash scripts/preview.sh` builds with `--dart-define=SHAVTZAK_API_FUNCTION=apiPreview` (`BackendApiService.functionName`, default `api`), so a branch's preview talks to its own backend while `api` keeps main's code. Deploy it with `firebase deploy --only functions:apiPreview`; delete it after the merge and the `api` deploy.
- **Functions**: Do NOT auto-deploy — there is no CI step for `functions/`. After merging a change under `functions/`, deploy it manually: **`firebase deploy --only functions`**. The codebase builds **three** functions from one source bundle — `api` (https), `calendarJobSweep` (scheduled) and `calendarSyncTask` (taskQueue) — so `--only functions:api` ships just one of them and silently leaves the other two running the previous code. Only narrow it to `--only functions:api` when you have a specific reason to hold the others back. **Verify with `firebase functions:list`**, not with the deploy output: the CLI prints "Skipping the deploy of unchanged functions", which reads like success even when a function was never considered.
- Production and `/test` are both served by the one deployed web build and the one deployed `api` Cloud Function (routing/collection prefixes are decided client-side by `EnvironmentService`), so a single deploy of each updates both environments.

### Debugging
- Use Flutter DevTools for debugging
- Check browser console for errors
- Firestore data visible in Firebase Console
- localStorage visible in browser DevTools (Application tab)
- BLoC state changes logged in debug mode

## Troubleshooting

### Common Issues

**Issue**: Changes not appearing in UI
- **Solution**: Hot reload (r) or hot restart (R) in Flutter CLI, or switch environments to force rebuild

**Issue**: User logged out unexpectedly
- **Solution**: Check localStorage in browser DevTools, may need to clear cache and re-select user

**Issue**: Data not syncing between screens
- **Solution**: BLoCs use real-time streams - check Firestore rules and network connectivity

**Issue**: Test data appearing in production
- **Solution**: Verify EnvironmentService.isTestMode, check collection names in Firestore Console

**Issue**: Route not found
- **Solution**: Check if using correct route prefix (/test/* in test mode), verify route definition in app_router.dart

**Issue**: Constraint not working as expected
- **Solution**: Verify team member isPermanent field, check constraint type (unavailability vs availability)

**Issue**: Screen appears to "rebuild" with a brief white flash after pressing save in a dialog
- **Likely Cause**: A save dialog renders a full-screen `LoadingOverlay` (`Colors.white.withOpacity(...)`) right before closing, which looks like a full app rebuild.
- **Solution**: Do not show a white full-screen overlay on save for short local operations. Prefer closing the dialog immediately after dispatching the action, and rely on real-time stream updates + snackbar feedback.
- **Additional Check**: If a real rebuild is suspected, verify that `UserSelectionBloc` is not emitting `UserAuthenticated` for non-auth-relevant changes (e.g., constraints-only updates), and ensure `/user/*` widgets use scoped `buildWhen` / `BlocSelector` to avoid unrelated rebuilds.
