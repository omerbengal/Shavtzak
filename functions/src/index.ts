import cors from 'cors';
import express, {Request, Response} from 'express';
import {randomBytes, randomUUID, scryptSync, timingSafeEqual, createHash} from 'node:crypto';
import {initializeApp} from 'firebase-admin/app';
import {getAuth} from 'firebase-admin/auth';
import {getFunctions} from 'firebase-admin/functions';
import {
  FieldValue,
  Firestore,
  QueryDocumentSnapshot,
  Timestamp,
  Transaction,
  WriteBatch,
  getFirestore,
} from 'firebase-admin/firestore';
import {onRequest} from 'firebase-functions/v2/https';
import {onSchedule} from 'firebase-functions/v2/scheduler';
import {onTaskDispatched} from 'firebase-functions/v2/tasks';
import {defineSecret} from 'firebase-functions/params';
import webpush from 'web-push';
import {
  canExecuteDriveAction,
  DriveExportValidationError,
  executeDriveAction,
  exportProductionDataToSheets,
} from './drive_export';
import {
  buildDeterministicAppEventCalendarId,
  createCalendarAuthUrl,
  disconnectCalendarAuth,
  exchangeCalendarAuthCode,
  executeCalendarAction,
  getCalendarConfigForClient,
  getCalendarStatusForClient,
  GoogleApiError,
} from './calendar_integration';
import {
  listInScopeAppEventIds,
  syncAppEventCalendars,
  syncConstraintCalendars,
} from './calendar_sync_backend';
import {
  decideEventCalendarJobClaim,
  decideEventCalendarJobCompletion,
  type GuestCleanupPart,
} from './calendar_job_state';
import {classifyCalendarFailure} from './calendar_error_policy';
import type {
  ConstraintSyncReport,
} from './calendar_sync_backend';
import {normalizeParticipantGroups} from './participant_groups';
import {applyEventItemCatalogueMutation, normalizeEventItemChoices} from './event_items';
import {applyTaskTopicMutation, isLinkedToTopic} from './task_topics';
import {
  applyPendingEventMutation,
  isLinkedToPendingEvent,
  planPendingEventLink,
} from './pending_events';
import {TeamTaskStore, runTeamTaskOperation} from './team_task_ops';
import {
  PUSH_SUBJECT,
  PushSite,
  PushStore,
  StoredSubscription,
  VAPID_PUBLIC_KEY,
  parseSubscription,
  sendTaskAssignedPush,
  sendTaskMentionedPush,
  subscriptionDocId,
} from './push';
import {TeamTaskDoc, teamTaskAuditDetails} from './team_tasks';
import {
  TaskActor,
  TaskDoc,
  TaskError,
  applyAssigneeUpdate,
  applySetComplete,
  applySetHidden,
  applySubtaskToggle,
  applyTaskEdit,
  buildNewTask,
  parseReorderIds,
  planTaskReorder,
  memberManagesTeamTasks,
  requireTaskManager,
  requireTaskParticipant,
  taskAuditDetails,
  taskFromStored,
} from './tasks';
import {parseHomeCardOrder} from './home_card_order';
import {
  ShamapOpenRow,
  ShamapSide,
  buildShamapState,
  changedAspects,
  nowSideFromDoc,
  canHandleShamap,
  openRowFromDoc,
  parseSetHandled,
  planShamapRows,
  stateFromTracking,
} from './shamap_changes';
import {
  categoryEventsToResync,
  isShamapTracked,
  keepCategoryShamapFlag,
  shamapCategoryFlagChange,
} from './shamap_category';
import {
  applyAttendanceMark,
  attendanceDocId,
  attendanceRole,
  isEventDayToday,
  israelToday,
  israelWallMinutes,
  isSelfCheckInOpen,
  parseSelfMark,
  parseAttendanceMark,
} from './attendance';
import {
  StageDoc,
  applySetStageHidden,
  applyStageEdit,
  buildNewStage,
  eventLocalDays,
  stageAuditDetails,
  stageEventId,
  stageFromStored,
} from './stages';
import {buildStageDuplicate} from './stage_duplicate';
import {buildStageImport, importEventId} from './stage_import';
import {buildStageSync, syncEventId} from './stage_sync';
import {buildSlotAnnotationMerge} from './slot_annotations';
import {buildMemberFeedParts, renderIcsFeed} from './calendar_feed';
import {
  MINUTES_PER_DAY,
  constraintOverlapsStretch,
  customHoursInterval,
  eventStretch,
  wallTimeMinutes,
  type StretchConstraintInput,
  type WallInterval,
} from './event_stretch';
import {
  eventTimesChanged,
  findSharedHoursViolations,
  hoursAfterWrites,
  hoursRowFromDoc,
  inheritedHours,
  planEventHoursResolution,
  rowHasHours,
  settleOccupantChangeHours,
  validateCustomHoursPair,
  type HoursResolution,
  type HoursRow,
} from './assignment_hours';

initializeApp();

const db = getFirestore();
// The private half of the VAPID key pair (push.ts has the public half).
const vapidPrivateKey = defineSecret('WEB_PUSH_VAPID_PRIVATE_KEY');
const auth = getAuth();
const app = express();

app.use(cors({origin: true}));
app.use((request: Request, _response: Response, next) => {
  const routeOverride = request.query['route'];
  if (request.path === '/' && typeof routeOverride === 'string' && routeOverride.trim().length > 0) {
    request.url = routeOverride.startsWith('/') ? routeOverride : `/${routeOverride}`;
  }
  next();
});
app.use(express.json({limit: '2mb'}));

type EnvironmentMode = 'production' | 'test';

type ActorContext = {
  memberId: string;
  uniqueKey: string;
  isAdmin: boolean;
  sessionId: string;
  expiresAt: Timestamp;
  member: Record<string, unknown>;
};

type Collections = {
  teamMembers: string;
  events: string;
  assignments: string;
  assignmentLabels: string;
  checklistItems: string;
  presets: string;
  tasks: string;
  stages: string;
  teamTasks: string;
  /** Event attendance ("נוכחות באירועים"); written only by `attendance.set`. */
  eventAttendance: string;
  /** The שמ"פ changes feed rows; written only by the backend. */
  shamapChanges: string;
  /** Per-event baseline of the שמ"פ feed; backend only, no client rule. */
  shamapTracking: string;
  /** Running numbers kept by the backend (`teamTasks.last`); no client rule. */
  counters: string;
  pushSubscriptions: string;
  calendarSync: string;
  eventCalendarSync: string;
  eventCalendarJobs: string;
  calendarMaintenanceJobs: string;
  logs: string;
  privateCredentials: string;
  privateSessions: string;
  privateGoogleCalendarAuth: string;
};

const DEFAULT_TEAM_MEMBER_PASSCODE = '071023';
const DEFAULT_TEAM_MEMBER_PASSCODE_LENGTH = DEFAULT_TEAM_MEMBER_PASSCODE.length;

const CALENDAR_TEST_MODE_PREFIX = 'שבצק טסטינג: ';
const CALENDAR_APP_EVENT_COLOR_ID = '7';
const CALENDAR_TEST_MODE_COLOR_ID = '5';
const CALENDAR_UNAVAILABILITY_COLOR_ID = '8';

// One delivery for the durable, backend-owned Calendar job queues.
type CalendarSyncTaskPayload = {
  kind?: 'eventSync' | 'guestCleanup' | 'authResume';
  eventId?: string;
  jobId?: string;
  environment: EnvironmentMode;
  actor: {memberId: string; isAdmin: boolean};
  // Kept optional so already-enqueued legacy tasks remain decodable after the
  // no-guests deployment. App-event reconciliation ignores this value.
  delta?: unknown;
  // Decoded for compatibility with tasks created by an older deployment.
  quotaRetryCount?: number;
  scheduleToken?: string;
  authGeneration?: string;
};

const CALENDAR_SYNC_TASK_QUEUE = 'calendarSyncTask';
const EVENT_SYNC_DEBOUNCE_SECONDS = 5;
const CALENDAR_JOB_LEASE_SECONDS = 5 * 60;
const CALENDAR_TASK_RESERVATION_GRACE_SECONDS = 15 * 60;
const CALENDAR_JOB_SWEEP_LIMIT = 100;
const OMER_CLEANUP_EMAIL = 'omerbengal7@gmail.com';
const GLOBAL_CALENDAR_RUNTIME_COLLECTION = 'private_google_calendar_runtime';
const CALENDAR_QUOTA_CIRCUIT_DOC_ID = '_google_calendar_quota_circuit';
const GUEST_CLEANUP_LOCK_DOC_ID = '_app_event_guest_cleanup_lock';
const EVENT_DELETION_PENDING_FIELD = '_calendarDeletionPending';
const CALENDAR_AUTH_DOC_ID = 'googleCalendar';
const AUTH_RESUME_WINDOW_SECONDS = 20 * 60;

// When Google returns a quota / usage-limit 403, defer the event's retry by
// this long (instead of Cloud Tasks' 5–60s fast-retry) so it lands after the
// per-account usage window has reset.
const QUOTA_BACKOFF_SECONDS = 30 * 60; // 30 minutes
// Calendar sync runs on a Cloud Tasks queue rather than fire-and-forget: on
// Cloud Run, un-awaited background work has its CPU throttled the instant the
// HTTP response is sent, which stretched a ~3s sync into minutes. As a task it
// runs at full CPU. Firebase provisions + secures the queue on deploy (only
// Cloud Tasks + admins may enqueue).
//
// The calendar organizer is a consumer Gmail account, which has a low,
// undocumented "Calendar usage limit" on writes. A burst of event patches can
// trip `403 Calendar usage limits exceeded`. Two guards keep sync reliable
// paying for Workspace, trading speed for reliability:
//   1. Throttle hard — one dispatch at a time, one every 2s — so a burst never
//      exceeds the per-account write cap in the first place. Slow is fine here.
//   2. One account-wide circuit breaker shared by production, test, event, and
//      constraint writers: after a quota failure, defer every Calendar write
//      until the usage window has had time to reset.
//      The fast-retry-into-exhausted-quota loop is what produced the 2026-07
//      storm (~15 events each retried 20–45×).
// `retryConfig.maxAttempts` still caps genuinely transient (non-quota) failures.
export const calendarSyncTask = onTaskDispatched<CalendarSyncTaskPayload>(
  {
    region: 'us-central1',
    timeoutSeconds: 540,
    memory: '512MiB',
    retryConfig: {maxAttempts: 5, minBackoffSeconds: 5, maxBackoffSeconds: 60},
    rateLimits: {maxConcurrentDispatches: 1, maxDispatchesPerSecond: 0.5},
  },
  async (request) => {
    if (request.data.kind === 'authResume') {
      await resumeRecentlyAuthorizedCalendarJobs(
        request.data.environment,
        request.data.authGeneration,
      );
      return;
    }
    if (request.data.kind === 'guestCleanup') {
      await drainGuestCleanupJob(request.data);
      return;
    }
    await drainEventCalendarJob(request.data);
  },
);

function getEnvironmentMode(value: unknown): EnvironmentMode {
  return value === 'test' ? 'test' : 'production';
}

function getCollections(environment: EnvironmentMode): Collections {
  const prefix = environment === 'test' ? 'test_' : '';
  return {
    teamMembers: `${prefix}teamMembers`,
    events: `${prefix}events`,
    assignments: `${prefix}assignments`,
    assignmentLabels: `${prefix}assignmentLabels`,
    checklistItems: `${prefix}checklist_items`,
    presets: `${prefix}checklist_presets`,
    tasks: `${prefix}tasks`,
    stages: `${prefix}stages`,
    teamTasks: `${prefix}teamTasks`,
    eventAttendance: `${prefix}eventAttendance`,
    shamapChanges: `${prefix}shamapChanges`,
    shamapTracking: `${prefix}shamapTracking`,
    counters: `${prefix}counters`,
    pushSubscriptions: `${prefix}pushSubscriptions`,
    calendarSync: `${prefix}calendar_sync`,
    eventCalendarSync: `${prefix}event_calendar_sync`,
    eventCalendarJobs: `${prefix}event_calendar_jobs`,
    calendarMaintenanceJobs: `${prefix}calendar_maintenance_jobs`,
    logs: `${prefix}logs`,
    privateCredentials: `${prefix}private_member_credentials`,
    privateSessions: `${prefix}private_sessions`,
    privateGoogleCalendarAuth: `${prefix}private_google_calendar_auth`,
  };
}

type CalendarJobActor = {memberId: string; isAdmin: boolean};

function timestampMillis(value: unknown): number | null {
  return value instanceof Timestamp ? value.toMillis() : null;
}

function calendarQuotaCircuitRef() {
  return db
    .collection(GLOBAL_CALENDAR_RUNTIME_COLLECTION)
    .doc(CALENDAR_QUOTA_CIRCUIT_DOC_ID);
}

function guestCleanupLockRef(collections: Collections) {
  return db
    .collection(collections.calendarMaintenanceJobs)
    .doc(GUEST_CLEANUP_LOCK_DOC_ID);
}

async function openCalendarQuotaCircuit(
  error: unknown,
): Promise<number> {
  const blockedUntilMs = Date.now() + QUOTA_BACKOFF_SECONDS * 1000;
  await calendarQuotaCircuitRef().set({
    type: 'googleCalendarQuotaCircuit',
    blockedUntil: Timestamp.fromMillis(blockedUntilMs),
    lastError: String(error),
    updatedAt: FieldValue.serverTimestamp(),
  }, {merge: true});
  return blockedUntilMs;
}

async function activeCalendarQuotaBlockedUntil(): Promise<number | null> {
  const snapshot = await calendarQuotaCircuitRef().get();
  const blockedUntilMs = timestampMillis(snapshot.data()?.['blockedUntil']);
  return blockedUntilMs != null && blockedUntilMs > Date.now()
    ? blockedUntilMs
    : null;
}

async function executeCalendarActionWithQuotaCircuit(
  actor: CalendarJobActor,
  environment: EnvironmentMode,
  action: string,
  payload: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const blockedUntilMs = await activeCalendarQuotaBlockedUntil();
  if (blockedUntilMs != null) {
    throw new GoogleApiError(
      429,
      `Google Calendar usage limit circuit is open until ${new Date(blockedUntilMs).toISOString()}`,
    );
  }

  try {
    return await executeCalendarAction(
      db,
      actor,
      environment,
      action,
      payload,
    );
  } catch (error: unknown) {
    if (classifyCalendarFailure(error).kind === 'quota') {
      await openCalendarQuotaCircuit(error);
    }
    throw error;
  }
}

function markEventCalendarJob(
  writer: WriteBatch | Transaction,
  collections: Collections,
  eventId: string,
  actor: CalendarJobActor,
): void {
  const jobRef = db.collection(collections.eventCalendarJobs).doc(eventId);
  const job = {
    eventId,
    revision: FieldValue.increment(1),
    dirty: true,
    status: 'pending',
    dueAt: Timestamp.fromMillis(Date.now() + EVENT_SYNC_DEBOUNCE_SECONDS * 1000),
    requestedByMemberId: actor.memberId,
    requestedByIsAdmin: actor.isAdmin,
    updatedAt: FieldValue.serverTimestamp(),
    lastError: FieldValue.delete(),
  };
  // Both take the same arguments, but TypeScript cannot call through a union
  // of their overloaded set methods, so narrow first.
  if (writer instanceof Transaction) {
    writer.set(jobRef, job, {merge: true});
  } else {
    writer.set(jobRef, job, {merge: true});
  }
}

async function enqueueCalendarTask(
  payload: CalendarSyncTaskPayload,
  scheduleDelaySeconds = 0,
  taskId?: string,
): Promise<void> {
  const queue = getFunctions().taskQueue<CalendarSyncTaskPayload>(CALENDAR_SYNC_TASK_QUEUE);
  await queue.enqueue(
    payload,
    {
      ...(scheduleDelaySeconds > 0 ? {scheduleDelaySeconds} : {}),
      ...(taskId != null ? {id: taskId} : {}),
    },
  );
}

async function reserveCalendarTask(
  jobRef: FirebaseFirestore.DocumentReference,
  terminalStatuses: Set<string>,
  scheduledForMs: number,
): Promise<string | null> {
  let token: string | null = null;
  await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(jobRef);
    if (!snapshot.exists) return;
    const data = snapshot.data() ?? {};
    if (terminalStatuses.has(String(data['status'] ?? ''))) return;
    const existingToken = typeof data['taskScheduledToken'] === 'string'
      ? data['taskScheduledToken']
      : null;
    const existingScheduledForMs = timestampMillis(data['taskScheduledFor']);
    const existingScheduledUntilMs = timestampMillis(data['taskScheduledUntil']);
    if (
      existingToken != null &&
      existingScheduledForMs != null &&
      existingScheduledUntilMs != null &&
      existingScheduledUntilMs > Date.now() &&
      existingScheduledForMs <= scheduledForMs
    ) {
      return;
    }
    token = randomUUID();
    transaction.update(jobRef, {
      taskScheduledToken: token,
      taskScheduledFor: Timestamp.fromMillis(scheduledForMs),
      taskScheduledUntil: Timestamp.fromMillis(
        scheduledForMs + CALENDAR_TASK_RESERVATION_GRACE_SECONDS * 1000,
      ),
      updatedAt: FieldValue.serverTimestamp(),
    });
  });
  return token;
}

async function clearCalendarTaskReservation(
  jobRef: FirebaseFirestore.DocumentReference,
  token: string | undefined,
): Promise<void> {
  if (token == null || token.length === 0) return;
  await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(jobRef);
    if (snapshot.data()?.['taskScheduledToken'] !== token) return;
    transaction.update(jobRef, {
      taskScheduledToken: FieldValue.delete(),
      taskScheduledFor: FieldValue.delete(),
      taskScheduledUntil: FieldValue.delete(),
      updatedAt: FieldValue.serverTimestamp(),
    });
  });
}

async function consumeCalendarTaskReservation(
  jobRef: FirebaseFirestore.DocumentReference,
  token: string | undefined,
): Promise<boolean> {
  let consumed = false;
  await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(jobRef);
    if (!snapshot.exists) return;
    const currentToken = snapshot.data()?.['taskScheduledToken'];

    // A task whose reservation was superseded must not drain the job. Tasks
    // from an older deployment have no token and remain valid only while no
    // newer reservation owns the job.
    if (token == null || token.length === 0) {
      if (typeof currentToken === 'string' && currentToken.length > 0) return;
      consumed = true;
      return;
    }
    if (currentToken !== token) return;

    transaction.update(jobRef, {
      taskScheduledToken: FieldValue.delete(),
      taskScheduledFor: FieldValue.delete(),
      taskScheduledUntil: FieldValue.delete(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    consumed = true;
  });
  return consumed;
}

async function enqueueEventCalendarJob(
  environment: EnvironmentMode,
  eventId: string,
  actor: CalendarJobActor,
  scheduleDelaySeconds = EVENT_SYNC_DEBOUNCE_SECONDS,
): Promise<void> {
  const collections = getCollections(environment);
  const jobRef = db.collection(collections.eventCalendarJobs).doc(eventId);
  const scheduledForMs = Date.now() + scheduleDelaySeconds * 1000;
  const scheduleToken = await reserveCalendarTask(
    jobRef,
    new Set(['completed', 'failed', 'auth-blocked']),
    scheduledForMs,
  );
  if (scheduleToken == null) return;
  try {
    await enqueueCalendarTask(
      {kind: 'eventSync', environment, eventId, actor, scheduleToken},
      scheduleDelaySeconds,
      createHash('sha256')
        .update(`event:${environment}:${eventId}:${scheduleToken}`)
        .digest('hex'),
    );
  } catch (error: unknown) {
    await clearCalendarTaskReservation(jobRef, scheduleToken);
    // The Firestore job is the durable source of truth. The scheduled sweeper
    // will enqueue it again if this best-effort nudge fails.
    console.error(
      `[calendar-sync-error] failed to enqueue event job eventId=${eventId}:`,
      error,
    );
  }
}

async function markAndEnqueueEventCalendarJobs(
  environment: EnvironmentMode,
  eventIds: Iterable<string>,
  actor: CalendarJobActor,
): Promise<number> {
  const collections = getCollections(environment);
  const ids = Array.from(new Set(Array.from(eventIds).filter((id) => id.length > 0)));
  if (ids.length === 0) return 0;

  // Manual repair requests have no accompanying domain mutation, so create
  // their durable revisions in a bounded batch here.
  for (let start = 0; start < ids.length; start += 400) {
    const batch = db.batch();
    for (const eventId of ids.slice(start, start + 400)) {
      markEventCalendarJob(batch, collections, eventId, actor);
    }
    await batch.commit();
  }
  await Promise.all(ids.map((eventId) =>
    enqueueEventCalendarJob(environment, eventId, actor),
  ));
  return ids.length;
}

async function deleteEventRelatedDocuments(
  collections: Collections,
  eventId: string,
): Promise<void> {
  while (true) {
    const [assignments, checklistItems, tasks, stages] = await Promise.all([
      db.collection(collections.assignments)
        .where('eventId', '==', eventId)
        .limit(200)
        .get(),
      db.collection(collections.checklistItems)
        .where('eventId', '==', eventId)
        .limit(200)
        .get(),
      db.collection(collections.tasks)
        .where('eventId', '==', eventId)
        .limit(100)
        .get(),
      db.collection(collections.stages)
        .where('eventId', '==', eventId)
        .limit(100)
        .get(),
    ]);
    const documents = [
      ...assignments.docs,
      ...checklistItems.docs,
      ...tasks.docs,
      ...stages.docs,
    ];
    if (documents.length === 0) return;

    const batch = db.batch();
    for (const document of documents) batch.delete(document.ref);
    await batch.commit();
  }
}

async function finalizePendingEventDeletion(
  collections: Collections,
  eventId: string,
): Promise<boolean> {
  const eventRef = db.collection(collections.events).doc(eventId);
  const eventSnapshot = await eventRef.get();
  if (!eventSnapshot.exists) {
    // Current deletions remove relations before the fenced event document. Do
    // not touch relations after the document is gone: the same explicit ID may
    // already have been recreated by a later import.
    return true;
  }
  if (
    eventSnapshot.data()?.[EVENT_DELETION_PENDING_FIELD] !== true
  ) {
    return false;
  }

  await deleteEventRelatedDocuments(collections, eventId);

  let finalized = !eventSnapshot.exists;
  await db.runTransaction(async (transaction) => {
    const latest = await transaction.get(eventRef);
    if (!latest.exists) {
      finalized = true;
      return;
    }
    if (latest.data()?.[EVENT_DELETION_PENDING_FIELD] !== true) return;
    transaction.delete(eventRef);
    finalized = true;
  });
  return finalized;
}

async function requireWritableEventInTransaction(
  transaction: FirebaseFirestore.Transaction,
  collections: Collections,
  eventId: string,
): Promise<void> {
  const event = await transaction.get(
    db.collection(collections.events).doc(eventId),
  );
  if (!event.exists) throw new HttpError(400, 'אירוע לא נמצא');
  if (event.data()?.[EVENT_DELETION_PENDING_FIELD] === true) {
    throw new HttpError(409, 'האירוע נמצא בתהליך מחיקה');
  }
}

/**
 * The Israel-local days of an event that can take changes, read inside a
 * transaction. A stage's date must be one of them.
 */
async function readWritableEventDaysInTransaction(
  transaction: FirebaseFirestore.Transaction,
  collections: Collections,
  eventId: string,
): Promise<string[]> {
  const event = await transaction.get(
    db.collection(collections.events).doc(eventId),
  );
  if (!event.exists) throw new HttpError(400, 'אירוע לא נמצא');
  const data = event.data() ?? {};
  if (data[EVENT_DELETION_PENDING_FIELD] === true) {
    throw new HttpError(409, 'האירוע נמצא בתהליך מחיקה');
  }
  const startMillis = timestampMillis(data['startDate']);
  if (startMillis == null) throw new HttpError(400, 'לאירוע אין תאריך');
  return eventLocalDays(startMillis, timestampMillis(data['endDate']));
}

/** A task's stage must exist and belong to the task's event. */
async function requireStageOfEventInTransaction(
  transaction: FirebaseFirestore.Transaction,
  collections: Collections,
  stageId: string,
  eventId: string,
): Promise<void> {
  const stage = await transaction.get(
    db.collection(collections.stages).doc(stageId),
  );
  if (!stage.exists) throw new HttpError(400, 'השלב לא נמצא');
  if (stage.data()?.['eventId'] !== eventId) {
    throw new HttpError(400, 'השלב אינו שייך לאירוע');
  }
}

function requireStagePayload(value: unknown): Record<string, unknown> {
  if (value == null || typeof value !== 'object' || Array.isArray(value)) {
    throw new HttpError(400, 'Missing or invalid stage');
  }
  return value as Record<string, unknown>;
}

function taskActorFrom(actor: ActorContext): TaskActor {
  return {
    memberId: actor.memberId,
    name: typeof actor.member['name'] === 'string' ? actor.member['name'] : null,
    isAdmin: actor.isAdmin,
    canManageTasks: actor.member['canManageTasks'] === true,
    canManageTeamTasks: memberManagesTeamTasks(actor.member),
  };
}

function requireTaskPayload(value: unknown): Record<string, unknown> {
  if (value == null || typeof value !== 'object' || Array.isArray(value)) {
    throw new HttpError(400, 'Missing or invalid task');
  }
  return value as Record<string, unknown>;
}

function requireBooleanField(value: unknown, fieldName: string): boolean {
  if (typeof value !== 'boolean') {
    throw new HttpError(400, `Missing or invalid ${fieldName}`);
  }
  return value;
}

async function requireTaskAssigneesInTransaction(
  transaction: FirebaseFirestore.Transaction,
  collections: Collections,
  assigneeIds: string[],
): Promise<void> {
  if (assigneeIds.length === 0) return;
  const snapshots = await transaction.getAll(
    ...assigneeIds.map((id) => db.collection(collections.teamMembers).doc(id)),
  );
  if (snapshots.some((snapshot) => !snapshot.exists)) {
    throw new HttpError(400, 'חבר צוות לא נמצא');
  }
}

/**
 * Read a task, transform it and write the result back in one transaction.
 *
 * `transform` receives the latest stored task and returns the full next
 * document; it runs again if the transaction retries, so it must stay pure.
 * `beforeWrite` is for any extra transactional reads, which Firestore requires
 * to precede the write.
 */
async function mutateTaskInTransaction(
  collections: Collections,
  taskId: string,
  transform: (existing: TaskDoc) => TaskDoc,
  beforeWrite?: (
    transaction: FirebaseFirestore.Transaction,
    existing: TaskDoc,
    next: TaskDoc,
  ) => Promise<void>,
): Promise<{before: TaskDoc; after: TaskDoc}> {
  const docRef = db.collection(collections.tasks).doc(taskId);
  return db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(docRef);
    if (!snapshot.exists) throw new HttpError(404, 'המשימה לא נמצאה');
    const before = taskFromStored(taskId, snapshot.data() ?? {});
    const after = transform(before);
    if (beforeWrite != null) await beforeWrite(transaction, before, after);
    transaction.set(docRef, after);
    return {before, after};
  });
}

async function drainEventCalendarJob(payload: CalendarSyncTaskPayload): Promise<void> {
  const eventId = payload.eventId;
  if (eventId == null || eventId.length === 0) return;
  const collections = getCollections(payload.environment);
  const jobRef = db.collection(collections.eventCalendarJobs).doc(eventId);
  if (!await consumeCalendarTaskReservation(jobRef, payload.scheduleToken)) return;
  const nowMs = Date.now();

  const claim = await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(jobRef);
    if (!snapshot.exists) return {kind: 'none'} as const;
    const data = snapshot.data() ?? {};
    if (data['status'] === 'auth-blocked') return {kind: 'none'} as const;
    const revision = typeof data['revision'] === 'number' ? data['revision'] : 0;
    const circuitSnapshot = await transaction.get(calendarQuotaCircuitRef());
    const circuitBlockedUntilMs = timestampMillis(
      circuitSnapshot.data()?.['blockedUntil'],
    );
    const storedDueAtMs = timestampMillis(data['dueAt']);
    const effectiveDueAtMs = circuitBlockedUntilMs != null &&
        circuitBlockedUntilMs > nowMs
      ? Math.max(storedDueAtMs ?? 0, circuitBlockedUntilMs)
      : storedDueAtMs;
    const leaseUntilMs = timestampMillis(data['leaseUntil']);
    const decision = decideEventCalendarJobClaim({
      dirty: data['dirty'] === true,
      dueAtMs: effectiveDueAtMs,
      leaseUntilMs,
      revision,
      nowMs,
    });
    if (decision.kind === 'none') return decision;
    if (decision.kind === 'delay') {
      if (
        circuitBlockedUntilMs != null &&
        circuitBlockedUntilMs > nowMs &&
        (leaseUntilMs == null || leaseUntilMs <= nowMs)
      ) {
        transaction.update(jobRef, {
          status: 'backoff',
          dueAt: Timestamp.fromMillis(effectiveDueAtMs!),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      return decision;
    }

    const actor: CalendarJobActor = {
      memberId:
        typeof data['requestedByMemberId'] === 'string'
          ? data['requestedByMemberId']
          : payload.actor.memberId,
      isAdmin:
        typeof data['requestedByIsAdmin'] === 'boolean'
          ? data['requestedByIsAdmin']
          : payload.actor.isAdmin,
    };
    const consecutiveFailureCount =
      typeof data['consecutiveFailureCount'] === 'number'
        ? data['consecutiveFailureCount']
        : 0;
    const leaseUntil = Timestamp.fromMillis(
      nowMs + CALENDAR_JOB_LEASE_SECONDS * 1000,
    );
    transaction.update(jobRef, {
      status: 'processing',
      claimedRevision: revision,
      leaseUntil,
      dueAt: leaseUntil,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return {kind: 'claimed', revision, actor, consecutiveFailureCount} as const;
  });

  if (claim.kind === 'none') return;
  if (claim.kind === 'delay') {
    await enqueueEventCalendarJob(payload.environment, eventId, payload.actor, claim.seconds);
    return;
  }

  try {
    const eventSnapshot = await db.collection(collections.events).doc(eventId).get();
    if (
      !eventSnapshot.exists ||
      eventSnapshot.data()?.[EVENT_DELETION_PENDING_FIELD] === true
    ) {
      // The deletion fence and durable Calendar tombstone are atomic. Finish
      // the potentially large relation cascade before reconciling Google.
      await finalizePendingEventDeletion(collections, eventId);
    }
    const report = await syncAppEventCalendars(
      {
        firestore: db,
        actor: claim.actor,
        environment: payload.environment,
        collections,
      },
      {eventId},
    );
    if (report.quotaExhausted) {
      const blockedUntilMs = await openCalendarQuotaCircuit(
        'Google Calendar quota exhausted',
      );
      await jobRef.set({
        dirty: true,
        status: 'backoff',
        dueAt: Timestamp.fromMillis(blockedUntilMs),
        leaseUntil: FieldValue.delete(),
        lastError: 'Google Calendar quota exhausted',
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      await enqueueEventCalendarJob(
        payload.environment,
        eventId,
        claim.actor,
        Math.max(1, Math.ceil((blockedUntilMs - Date.now()) / 1000)),
      );
      return;
    }
    if (report.failedEventIds.length > 0) {
      throw new Error(`Calendar reconciliation failed for eventId=${eventId}`);
    }

    let needsAnotherPass = false;
    await db.runTransaction(async (transaction) => {
      const latest = await transaction.get(jobRef);
      if (!latest.exists) return;
      const latestRevision = latest.data()?.['revision'];
      const completion = decideEventCalendarJobCompletion(
        claim.revision,
        typeof latestRevision === 'number' ? latestRevision : 0,
      );
      needsAnotherPass = completion.needsAnotherPass;
      transaction.update(jobRef, {
        dirty: completion.dirty,
        status: completion.status,
        dueAt: needsAnotherPass
          ? Timestamp.fromMillis(Date.now() + EVENT_SYNC_DEBOUNCE_SECONDS * 1000)
          : FieldValue.delete(),
        leaseUntil: FieldValue.delete(),
        lastError: FieldValue.delete(),
        lastSuccessAt: FieldValue.serverTimestamp(),
        consecutiveFailureCount: 0,
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    if (needsAnotherPass) {
      await enqueueEventCalendarJob(payload.environment, eventId, claim.actor);
    }
  } catch (error: unknown) {
    const failure = classifyCalendarFailure(error);
    const failureCount = claim.consecutiveFailureCount + 1;

    if (failure.kind === 'quota') {
      const blockedUntilMs = await openCalendarQuotaCircuit(error);
      await jobRef.set({
        dirty: true,
        status: 'backoff',
        dueAt: Timestamp.fromMillis(blockedUntilMs),
        leaseUntil: FieldValue.delete(),
        lastError: String(error),
        consecutiveFailureCount: failureCount,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      await enqueueEventCalendarJob(
        payload.environment,
        eventId,
        claim.actor,
        Math.max(1, Math.ceil((blockedUntilMs - Date.now()) / 1000)),
      );
      return;
    }

    if (failure.kind === 'retryable-transient') {
      const baseDelay = failure.retryAfterSeconds ?? 60;
      const delaySeconds = Math.min(
        QUOTA_BACKOFF_SECONDS,
        baseDelay * (2 ** Math.min(failureCount - 1, 5)),
      );
      await jobRef.set({
        dirty: true,
        status: 'retrying',
        dueAt: Timestamp.fromMillis(Date.now() + delaySeconds * 1000),
        leaseUntil: FieldValue.delete(),
        lastError: String(error),
        consecutiveFailureCount: failureCount,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      await enqueueEventCalendarJob(
        payload.environment,
        eventId,
        claim.actor,
        delaySeconds,
      );
      return;
    }

    if (failure.kind === 'auth-blocked') {
      await jobRef.set({
        dirty: true,
        status: 'auth-blocked',
        dueAt: FieldValue.delete(),
        leaseUntil: FieldValue.delete(),
        lastError: String(error),
        consecutiveFailureCount: failureCount,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      return;
    }

    let revisionChanged = false;
    await db.runTransaction(async (transaction) => {
      const latest = await transaction.get(jobRef);
      if (!latest.exists) return;
      revisionChanged = latest.data()?.['revision'] !== claim.revision;
      transaction.update(jobRef, {
        dirty: revisionChanged,
        status: revisionChanged ? 'pending' : 'failed',
        dueAt: revisionChanged
          ? Timestamp.fromMillis(Date.now() + EVENT_SYNC_DEBOUNCE_SECONDS * 1000)
          : FieldValue.delete(),
        leaseUntil: FieldValue.delete(),
        lastError: String(error),
        consecutiveFailureCount: failureCount,
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    if (revisionChanged) {
      await enqueueEventCalendarJob(payload.environment, eventId, claim.actor);
    }
  }
}

async function enqueueGuestCleanupJob(
  environment: EnvironmentMode,
  jobId: string,
  actor: CalendarJobActor,
  scheduleDelaySeconds = 0,
): Promise<void> {
  const collections = getCollections(environment);
  const jobRef = db.collection(collections.calendarMaintenanceJobs).doc(jobId);
  const scheduledForMs = Date.now() + scheduleDelaySeconds * 1000;
  const scheduleToken = await reserveCalendarTask(
    jobRef,
    new Set(['completed', 'failed', 'auth-blocked']),
    scheduledForMs,
  );
  if (scheduleToken == null) return;
  try {
    await enqueueCalendarTask(
      {kind: 'guestCleanup', environment, jobId, actor, scheduleToken},
      scheduleDelaySeconds,
      createHash('sha256')
        .update(`cleanup:${environment}:${jobId}:${scheduleToken}`)
        .digest('hex'),
    );
  } catch (error: unknown) {
    await clearCalendarTaskReservation(jobRef, scheduleToken);
    console.error(
      `[calendar-cleanup-error] failed to enqueue cleanup job jobId=${jobId}:`,
      error,
    );
  }
}

function isEventInGuestCleanupScope(eventData: Record<string, unknown> | null): boolean {
  if (
    eventData == null ||
    eventData['isDeactivated'] === true ||
    eventData[EVENT_DELETION_PENDING_FIELD] === true
  ) {
    return false;
  }
  const endDate = asCalendarDay(eventData['endDate'], 'event.endDate');
  const todayParts = getCalendarDatePartsInTimeZone(new Date(), ISRAEL_TIME_ZONE);
  const today = buildTimeZoneMidnight(
    todayParts.year,
    todayParts.month,
    todayParts.day,
    ISRAEL_TIME_ZONE,
  );
  return endDate.getTime() >= today.getTime();
}

async function releaseGuestCleanupLock(
  collections: Collections,
  jobId: string,
): Promise<void> {
  const lockRef = guestCleanupLockRef(collections);
  await db.runTransaction(async (transaction) => {
    const lock = await transaction.get(lockRef);
    if (lock.data()?.['activeJobId'] === jobId) {
      transaction.delete(lockRef);
    }
  });
}

function guestCleanupPartDocumentId(calendarEventId: string): string {
  return createHash('sha256').update(calendarEventId).digest('hex');
}

async function deleteGuestCleanupPartDocuments(
  jobRef: FirebaseFirestore.DocumentReference,
  generation?: string,
): Promise<void> {
  while (true) {
    let query = jobRef.collection('parts').limit(400);
    if (generation != null) {
      query = query.where('generation', '==', generation).limit(400);
    }
    const snapshot = await query.get();
    if (snapshot.empty) return;
    const batch = db.batch();
    for (const document of snapshot.docs) batch.delete(document.ref);
    await batch.commit();
  }
}

async function discoverGuestCleanupParts(
  collections: Collections,
  environment: EnvironmentMode,
  actor: CalendarJobActor,
  mode: 'omer' | 'all',
): Promise<GuestCleanupPart[]> {
  const dependencies = {
    firestore: db,
    actor,
    environment,
    collections,
  };
  const inScopeEventIds = new Set(await listInScopeAppEventIds(dependencies));
  const listed = await executeCalendarAction(
    db,
    actor,
    environment,
    'listManagedCalendarEvents',
    {kind: 'app'},
  );
  const managedEvents = Array.isArray(listed['events']) ? listed['events'] : [];
  const partsById = new Map<string, GuestCleanupPart>();
  for (const value of managedEvents) {
    if (value == null || typeof value !== 'object' || Array.isArray(value)) continue;
    const event = value as Record<string, unknown>;
    const calendarEventId = typeof event['id'] === 'string' ? event['id'] : '';
    const eventId = typeof event['eventId'] === 'string' ? event['eventId'] : '';
    if (
      calendarEventId.length === 0 ||
      eventId.length === 0 ||
      !inScopeEventIds.has(eventId) ||
      event['status'] === 'cancelled' ||
      event['isTestMode'] !== String(environment === 'test') ||
      (event['eventType'] !== 'assembly' &&
        event['eventType'] !== 'main' &&
        event['eventType'] !== 'allDay')
    ) {
      continue;
    }
    const attendeeEmails = Array.isArray(event['attendeeEmails'])
      ? event['attendeeEmails']
          .map((email) => String(email).trim().toLowerCase())
          .filter((email) => email.length > 0)
      : [];
    const matches = mode === 'all'
      ? attendeeEmails.length > 0
      : attendeeEmails.includes(OMER_CLEANUP_EMAIL);
    if (matches) partsById.set(calendarEventId, {calendarEventId, eventId});
  }
  return Array.from(partsById.values());
}

async function saveDiscoveredGuestCleanupParts(
  jobRef: FirebaseFirestore.DocumentReference,
  generation: string,
  parts: GuestCleanupPart[],
): Promise<void> {
  for (let start = 0; start < parts.length; start += 400) {
    const batch = db.batch();
    for (const part of parts.slice(start, start + 400)) {
      batch.set(
        jobRef.collection('parts').doc(guestCleanupPartDocumentId(part.calendarEventId)),
        {
          ...part,
          generation,
          createdAt: FieldValue.serverTimestamp(),
        },
      );
    }
    await batch.commit();
  }
}

async function commitGuestCleanupDiscovery(
  jobRef: FirebaseFirestore.DocumentReference,
  leaseToken: string,
  parts: GuestCleanupPart[],
): Promise<{stale: boolean; terminal: boolean}> {
  let result = {stale: false, terminal: parts.length === 0};
  await db.runTransaction(async (transaction) => {
    const latest = await transaction.get(jobRef);
    const data = latest.data() ?? {};
    if (
      !latest.exists ||
      data['leaseToken'] !== leaseToken ||
      data['stage'] !== 'discovery'
    ) {
      result = {stale: true, terminal: false};
      return;
    }

    const terminal = parts.length === 0;
    transaction.update(jobRef, {
      stage: terminal ? 'complete' : 'processing',
      generation: terminal ? FieldValue.delete() : leaseToken,
      status: terminal ? 'completed' : 'queued',
      totalEventCount: new Set(parts.map((part) => part.eventId)).size,
      totalPartCount: parts.length,
      processedPartCount: 0,
      changedPartCount: 0,
      skippedPartCount: 0,
      failedPartCount: 0,
      leaseToken: FieldValue.delete(),
      leaseUntil: FieldValue.delete(),
      retryAt: FieldValue.delete(),
      lastError: FieldValue.delete(),
      consecutiveFailureCount: 0,
      completedAt: terminal
        ? FieldValue.serverTimestamp()
        : FieldValue.delete(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    result = {stale: false, terminal};
  });
  return result;
}

async function commitGuestCleanupPartOutcome(
  jobRef: FirebaseFirestore.DocumentReference,
  partRef: FirebaseFirestore.DocumentReference,
  leaseToken: string,
  outcome: 'changed' | 'skipped' | 'failed',
  error: unknown = null,
): Promise<{stale: boolean; terminal: boolean; hasMore: boolean}> {
  let result = {stale: false, terminal: false, hasMore: false};
  await db.runTransaction(async (transaction) => {
    const [latest, partSnapshot] = await Promise.all([
      transaction.get(jobRef),
      transaction.get(partRef),
    ]);
    const data = latest.data() ?? {};
    if (
      !latest.exists ||
      !partSnapshot.exists ||
      data['leaseToken'] !== leaseToken ||
      data['currentPartId'] !== partRef.id
    ) {
      result = {stale: true, terminal: false, hasMore: false};
      return;
    }

    const processedBefore = Number(data['processedPartCount']) || 0;
    const totalPartCount = Number(data['totalPartCount']) || 0;
    const failedBefore = Number(data['failedPartCount']) || 0;
    const failedAfter = failedBefore + (outcome === 'failed' ? 1 : 0);
    const terminal = processedBefore + 1 >= totalPartCount;
    const updates: Record<string, unknown> = {
      processedPartCount: FieldValue.increment(1),
      changedPartCount: FieldValue.increment(outcome === 'changed' ? 1 : 0),
      skippedPartCount: FieldValue.increment(outcome === 'skipped' ? 1 : 0),
      failedPartCount: FieldValue.increment(outcome === 'failed' ? 1 : 0),
      status: terminal ? (failedAfter > 0 ? 'failed' : 'completed') : 'queued',
      currentPartId: FieldValue.delete(),
      currentCalendarEventId: FieldValue.delete(),
      leaseToken: FieldValue.delete(),
      leaseUntil: FieldValue.delete(),
      retryAt: FieldValue.delete(),
      consecutiveFailureCount: 0,
      updatedAt: FieldValue.serverTimestamp(),
      completedAt: terminal
        ? FieldValue.serverTimestamp()
        : FieldValue.delete(),
    };
    if (outcome === 'failed') {
      updates['lastError'] = String(error);
    } else if (failedBefore === 0) {
      updates['lastError'] = FieldValue.delete();
    }
    transaction.delete(partRef);
    transaction.update(jobRef, updates);
    result = {
      stale: false,
      terminal,
      hasMore: !terminal,
    };
  });
  return result;
}

async function commitGuestCleanupRetryState(
  jobRef: FirebaseFirestore.DocumentReference,
  leaseToken: string,
  updates: Record<string, unknown>,
): Promise<boolean> {
  let applied = false;
  await db.runTransaction(async (transaction) => {
    const latest = await transaction.get(jobRef);
    const data = latest.data() ?? {};
    if (!latest.exists || data['leaseToken'] !== leaseToken) return;
    transaction.update(jobRef, {
      ...updates,
      currentPartId: FieldValue.delete(),
      currentCalendarEventId: FieldValue.delete(),
      leaseToken: FieldValue.delete(),
      leaseUntil: FieldValue.delete(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    applied = true;
  });
  return applied;
}

async function drainGuestCleanupJob(payload: CalendarSyncTaskPayload): Promise<void> {
  const jobId = payload.jobId;
  if (jobId == null || jobId.length === 0) return;
  const collections = getCollections(payload.environment);
  const jobRef = db.collection(collections.calendarMaintenanceJobs).doc(jobId);
  if (!await consumeCalendarTaskReservation(jobRef, payload.scheduleToken)) return;
  const nowMs = Date.now();

  const claim = await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(jobRef);
    if (!snapshot.exists) return {kind: 'none'} as const;
    const job = snapshot.data() ?? {};
    const status = typeof job['status'] === 'string' ? job['status'] : '';
    if (status === 'completed' || status === 'failed' || status === 'auth-blocked') {
      return {kind: 'none'} as const;
    }

    const circuitSnapshot = await transaction.get(calendarQuotaCircuitRef());
    const circuitBlockedUntilMs = timestampMillis(
      circuitSnapshot.data()?.['blockedUntil'],
    );
    const retryAtMs = timestampMillis(job['retryAt']);
    const leaseUntilMs = timestampMillis(job['leaseUntil']);
    const blockedUntilMs = Math.max(
      retryAtMs ?? 0,
      leaseUntilMs ?? 0,
      circuitBlockedUntilMs != null && circuitBlockedUntilMs > nowMs
        ? circuitBlockedUntilMs
        : 0,
    );
    if (blockedUntilMs > nowMs) {
      if (leaseUntilMs == null || leaseUntilMs <= nowMs) {
        transaction.update(jobRef, {
          status: 'backoff',
          retryAt: Timestamp.fromMillis(blockedUntilMs),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      return {
        kind: 'delay',
        seconds: Math.max(1, Math.ceil((blockedUntilMs - nowMs) / 1000)),
      } as const;
    }

    const actor: CalendarJobActor = {
      memberId: typeof job['requestedByMemberId'] === 'string'
        ? job['requestedByMemberId']
        : payload.actor.memberId,
      isAdmin: typeof job['requestedByIsAdmin'] === 'boolean'
        ? job['requestedByIsAdmin']
        : payload.actor.isAdmin,
    };
    const mode = job['mode'] === 'all' ? 'all' as const : 'omer' as const;
    const leaseToken = randomUUID();
    const leaseUntil = Timestamp.fromMillis(
      nowMs + CALENDAR_JOB_LEASE_SECONDS * 1000,
    );
    const generation = typeof job['generation'] === 'string' ? job['generation'] : null;
    const isProcessing = job['stage'] === 'processing' && generation != null;

    if (!isProcessing) {
      transaction.update(jobRef, {
        stage: 'discovery',
        status: 'discovering',
        leaseToken,
        retryAt: FieldValue.delete(),
        leaseUntil,
        updatedAt: FieldValue.serverTimestamp(),
      });
      return {
        kind: 'discovery',
        actor,
        mode,
        leaseToken,
        consecutiveFailureCount:
          typeof job['consecutiveFailureCount'] === 'number'
            ? job['consecutiveFailureCount']
            : 0,
      } as const;
    }

    const parts = await transaction.get(
      jobRef.collection('parts').where('generation', '==', generation).limit(1),
    );
    if (parts.empty) {
      const terminalStatus = Number(job['failedPartCount']) > 0 ? 'failed' : 'completed';
      transaction.update(jobRef, {
        stage: 'complete',
        status: terminalStatus,
        currentPartId: FieldValue.delete(),
        currentCalendarEventId: FieldValue.delete(),
        leaseToken: FieldValue.delete(),
        leaseUntil: FieldValue.delete(),
        completedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return {kind: 'terminal'} as const;
    }

    const partDocument = parts.docs[0];
    const partData = partDocument.data() ?? {};
    const part = {
      calendarEventId: typeof partData['calendarEventId'] === 'string'
        ? partData['calendarEventId']
        : '',
      eventId: typeof partData['eventId'] === 'string' ? partData['eventId'] : '',
    };
    transaction.update(jobRef, {
      status: 'running',
      currentCalendarEventId: part.calendarEventId,
      currentPartId: partDocument.id,
      leaseToken,
      retryAt: FieldValue.delete(),
      leaseUntil,
      updatedAt: FieldValue.serverTimestamp(),
    });
    return {
      kind: 'part',
      part,
      partRef: partDocument.ref,
      actor,
      mode,
      leaseToken,
      consecutiveFailureCount:
        typeof job['consecutiveFailureCount'] === 'number'
          ? job['consecutiveFailureCount']
          : 0,
    } as const;
  });

  if (claim.kind === 'none') return;
  if (claim.kind === 'terminal') {
    await releaseGuestCleanupLock(collections, jobId);
    await deleteGuestCleanupPartDocuments(jobRef);
    return;
  }
  if (claim.kind === 'delay') {
    await enqueueGuestCleanupJob(
      payload.environment,
      jobId,
      payload.actor,
      claim.seconds,
    );
    return;
  }

  try {
    if (claim.kind === 'discovery') {
      const parts = await discoverGuestCleanupParts(
        collections,
        payload.environment,
        claim.actor,
        claim.mode,
      );
      await saveDiscoveredGuestCleanupParts(jobRef, claim.leaseToken, parts);
      const completion = await commitGuestCleanupDiscovery(
        jobRef,
        claim.leaseToken,
        parts,
      );
      if (completion.stale) {
        await deleteGuestCleanupPartDocuments(jobRef, claim.leaseToken);
      } else if (completion.terminal) {
        await releaseGuestCleanupLock(collections, jobId);
        await deleteGuestCleanupPartDocuments(jobRef);
      } else {
        await enqueueGuestCleanupJob(payload.environment, jobId, claim.actor);
      }
      return;
    }

    const part = claim.part;
    const eventSnapshot = await db.collection(collections.events).doc(part.eventId).get();
    const eventData = eventSnapshot.exists ? eventSnapshot.data() ?? {} : null;
    let outcome: 'changed' | 'skipped' = 'skipped';
    if (isEventInGuestCleanupScope(eventData)) {
      const actionResult = await executeCalendarAction(
        db,
        claim.actor,
        payload.environment,
        'cleanupAppEventGuests',
        {
          calendarEventId: part.calendarEventId,
          eventId: part.eventId,
          isTestMode: payload.environment === 'test',
          mode: claim.mode,
        },
      );
      outcome = actionResult['changed'] === true ? 'changed' : 'skipped';
    }

    const completion = await commitGuestCleanupPartOutcome(
      jobRef,
      claim.partRef,
      claim.leaseToken,
      outcome,
    );
    if (completion.terminal) {
      await releaseGuestCleanupLock(collections, jobId);
      await deleteGuestCleanupPartDocuments(jobRef);
    } else if (!completion.stale && completion.hasMore) {
      await enqueueGuestCleanupJob(payload.environment, jobId, claim.actor);
    }
  } catch (error: unknown) {
    const failure = classifyCalendarFailure(error);
    const failureCount = claim.consecutiveFailureCount + 1;
    if (failure.kind === 'quota') {
      const blockedUntilMs = await openCalendarQuotaCircuit(error);
      const applied = await commitGuestCleanupRetryState(jobRef, claim.leaseToken, {
        status: 'backoff',
        retryAt: Timestamp.fromMillis(blockedUntilMs),
        lastError: String(error),
        consecutiveFailureCount: failureCount,
      });
      if (applied) {
        await enqueueGuestCleanupJob(
          payload.environment,
          jobId,
          claim.actor,
          Math.max(1, Math.ceil((blockedUntilMs - Date.now()) / 1000)),
        );
      }
      return;
    }

    if (failure.kind === 'retryable-transient') {
      const baseDelay = failure.retryAfterSeconds ?? 60;
      const delaySeconds = Math.min(
        QUOTA_BACKOFF_SECONDS,
        baseDelay * (2 ** Math.min(failureCount - 1, 5)),
      );
      const applied = await commitGuestCleanupRetryState(jobRef, claim.leaseToken, {
        status: 'backoff',
        retryAt: Timestamp.fromMillis(Date.now() + delaySeconds * 1000),
        lastError: String(error),
        consecutiveFailureCount: failureCount,
      });
      if (applied) {
        await enqueueGuestCleanupJob(
          payload.environment,
          jobId,
          claim.actor,
          delaySeconds,
        );
      }
      return;
    }

    if (failure.kind === 'auth-blocked') {
      await commitGuestCleanupRetryState(jobRef, claim.leaseToken, {
        status: 'auth-blocked',
        retryAt: FieldValue.delete(),
        lastError: String(error),
        consecutiveFailureCount: failureCount,
      });
      return;
    }

    if (claim.kind === 'discovery') {
      const applied = await commitGuestCleanupRetryState(jobRef, claim.leaseToken, {
        stage: 'complete',
        status: 'failed',
        lastError: String(error),
        consecutiveFailureCount: failureCount,
        completedAt: FieldValue.serverTimestamp(),
      });
      if (applied) {
        await releaseGuestCleanupLock(collections, jobId);
        await deleteGuestCleanupPartDocuments(jobRef);
      }
      return;
    }

    const completion = await commitGuestCleanupPartOutcome(
      jobRef,
      claim.partRef,
      claim.leaseToken,
      'failed',
      error,
    );
    if (completion.terminal) {
      await releaseGuestCleanupLock(collections, jobId);
      await deleteGuestCleanupPartDocuments(jobRef);
    } else if (!completion.stale && completion.hasMore) {
      await enqueueGuestCleanupJob(payload.environment, jobId, claim.actor);
    }
  }
}

export const calendarJobSweep = onSchedule(
  {region: 'us-central1', schedule: 'every 5 minutes'},
  async () => {
    for (const environment of ['production', 'test'] as const) {
      const collections = getCollections(environment);
      // OAuth reconnects open a bounded durable recovery window. This catches
      // a worker that was already in flight during the immediate resume, even
      // if either delayed Cloud Task could not be created.
      await resumeRecentlyAuthorizedCalendarJobs(environment);
      if (await activeCalendarQuotaBlockedUntil() != null) {
        continue;
      }

      // `dueAt` is removed from completed/blocked jobs and moved to the lease
      // expiry while a worker is active. Paging by it prevents backoff jobs
      // from monopolizing the first page and eventually visits every due job.
      let cursor: QueryDocumentSnapshot | null = null;
      while (true) {
        let query = db.collection(collections.eventCalendarJobs)
          .where('dueAt', '<=', Timestamp.now())
          .orderBy('dueAt', 'asc')
          .limit(CALENDAR_JOB_SWEEP_LIMIT);
        if (cursor != null) {
          query = query.startAfter(cursor);
        }
        const dueJobs = await query.get();
        for (const doc of dueJobs.docs) {
          const data = doc.data() ?? {};
          if (data['dirty'] !== true || data['status'] === 'auth-blocked') continue;
          await enqueueEventCalendarJob(
            environment,
            doc.id,
            {
              memberId:
                typeof data['requestedByMemberId'] === 'string'
                  ? data['requestedByMemberId']
                  : 'calendar-job-sweeper',
              isAdmin: true,
            },
            0,
          );
        }
        if (dueJobs.size < CALENDAR_JOB_SWEEP_LIMIT) break;
        cursor = dueJobs.docs[dueJobs.docs.length - 1];
      }

      const [queuedCleanupJobs, dueCleanupRetries, expiredCleanupLeases] =
        await Promise.all([
          db.collection(collections.calendarMaintenanceJobs)
            .where('status', '==', 'queued')
            .limit(20)
            .get(),
          db.collection(collections.calendarMaintenanceJobs)
            .where('retryAt', '<=', Timestamp.now())
            .orderBy('retryAt', 'asc')
            .limit(20)
            .get(),
          db.collection(collections.calendarMaintenanceJobs)
            .where('leaseUntil', '<=', Timestamp.now())
            .orderBy('leaseUntil', 'asc')
            .limit(20)
            .get(),
        ]);
      const cleanupDocs = new Map<string, QueryDocumentSnapshot>();
      for (const snapshot of [queuedCleanupJobs, dueCleanupRetries, expiredCleanupLeases]) {
        for (const doc of snapshot.docs) cleanupDocs.set(doc.id, doc);
      }
      for (const doc of cleanupDocs.values()) {
        const data = doc.data() ?? {};
        if (
          data['type'] !== 'appEventGuestCleanup' ||
          data['status'] === 'auth-blocked'
        ) {
          continue;
        }
        await enqueueGuestCleanupJob(
          environment,
          doc.id,
          {
            memberId:
              typeof data['requestedByMemberId'] === 'string'
                ? data['requestedByMemberId']
                : 'calendar-job-sweeper',
            isAdmin: true,
          },
          0,
        );
      }
    }
  },
);

async function resumeAuthBlockedCalendarJobs(
  environment: EnvironmentMode,
  actor: CalendarJobActor,
): Promise<void> {
  const collections = getCollections(environment);
  const [eventJobs, cleanupJobs] = await Promise.all([
    db.collection(collections.eventCalendarJobs)
      .where('status', '==', 'auth-blocked')
      .get(),
    db.collection(collections.calendarMaintenanceJobs)
      .where('status', '==', 'auth-blocked')
      .get(),
  ]);
  const now = Timestamp.now();

  for (let start = 0; start < eventJobs.docs.length; start += 400) {
    const batch = db.batch();
    for (const doc of eventJobs.docs.slice(start, start + 400)) {
      batch.update(doc.ref, {
        dirty: true,
        status: 'pending',
        dueAt: now,
        lastError: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }
  for (let start = 0; start < cleanupJobs.docs.length; start += 400) {
    const batch = db.batch();
    for (const doc of cleanupJobs.docs.slice(start, start + 400)) {
      batch.update(doc.ref, {
        status: 'queued',
        retryAt: FieldValue.delete(),
        lastError: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  for (const doc of eventJobs.docs) {
    await enqueueEventCalendarJob(environment, doc.id, actor, 0);
  }
  for (const doc of cleanupJobs.docs) {
    await enqueueGuestCleanupJob(environment, doc.id, actor, 0);
  }
}

async function recordAuthResumeWindow(
  environment: EnvironmentMode,
  actor: CalendarJobActor,
): Promise<string> {
  const collections = getCollections(environment);
  const generation = randomUUID();
  await db.collection(collections.privateGoogleCalendarAuth).doc(CALENDAR_AUTH_DOC_ID).set({
    authResumeGeneration: generation,
    authResumeUntil: Timestamp.fromMillis(
      Date.now() + AUTH_RESUME_WINDOW_SECONDS * 1000,
    ),
    authResumeRequestedByMemberId: actor.memberId,
    authResumeRequestedByIsAdmin: actor.isAdmin,
  }, {merge: true});
  return generation;
}

async function resumeRecentlyAuthorizedCalendarJobs(
  environment: EnvironmentMode,
  expectedGeneration?: string,
): Promise<void> {
  const collections = getCollections(environment);
  const authDocument = await db
    .collection(collections.privateGoogleCalendarAuth)
    .doc(CALENDAR_AUTH_DOC_ID)
    .get();
  const data = authDocument.data() ?? {};
  if (
    expectedGeneration != null &&
    data['authResumeGeneration'] !== expectedGeneration
  ) {
    return;
  }
  const resumeUntilMs = timestampMillis(data['authResumeUntil']);
  if (resumeUntilMs == null || resumeUntilMs <= Date.now()) return;
  await resumeAuthBlockedCalendarJobs(environment, {
    memberId: typeof data['authResumeRequestedByMemberId'] === 'string'
      ? data['authResumeRequestedByMemberId']
      : 'calendar-auth-recovery',
    isAdmin: data['authResumeRequestedByIsAdmin'] !== false,
  });
}

async function enqueueDelayedAuthResumeTasks(
  environment: EnvironmentMode,
  actor: CalendarJobActor,
  generation: string,
): Promise<void> {
  for (const delaySeconds of [15, CALENDAR_JOB_LEASE_SECONDS + 30]) {
    try {
      await enqueueCalendarTask(
        {kind: 'authResume', environment, actor, authGeneration: generation},
        delaySeconds,
        createHash('sha256')
          .update(`auth-resume:${environment}:${generation}:${delaySeconds}`)
          .digest('hex'),
      );
    } catch (error) {
      console.error('[calendar-sync-error] failed to enqueue OAuth recovery sweep:', error);
    }
  }
}

function requireString(value: unknown, fieldName: string): string {
  if (typeof value != 'string' || value.trim().length === 0) {
    throw new Error(`Missing or invalid ${fieldName}`);
  }
  return value;
}

function optionalString(value: unknown): string | null {
  if (value == null) return null;
  if (typeof value != 'string') {
    throw new Error('Expected string value');
  }
  return value;
}

function asDate(value: unknown, fieldName: string): Date {
  if (value instanceof Timestamp) return value.toDate();
  if (typeof value == 'string') {
    finalDateCheck(value, fieldName);
    return new Date(value);
  }
  throw new Error(`Missing or invalid ${fieldName}`);
}

function finalDateCheck(value: string, fieldName: string): void {
  if (Number.isNaN(Date.parse(value))) {
    throw new Error(`Missing or invalid ${fieldName}`);
  }
}

function toTimestamp(value: unknown, fieldName: string): Timestamp {
  return Timestamp.fromDate(asDate(value, fieldName));
}

/**
 * 256 bits of entropy, base64url encoded. This value is a bearer credential
 * that ends up in a URL pasted into calendar apps and WhatsApp, so it must
 * never be derived from uniqueKey, which authenticates the member.
 */
function generateCalendarFeedToken(): string {
  return randomBytes(32).toString('base64url');
}

const ISRAEL_TIME_ZONE = 'Asia/Jerusalem';

type CalendarDateParts = {
  year: number;
  month: number;
  day: number;
};

function getCalendarDatePartsInTimeZone(
  date: Date,
  timeZone: string,
): CalendarDateParts {
  const formatter = new Intl.DateTimeFormat('en-GB', {
    timeZone,
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  });

  const partMap: Record<string, string> = {};
  for (const part of formatter.formatToParts(date)) {
    if (part.type !== 'literal') {
      partMap[part.type] = part.value;
    }
  }

  return {
    year: Number(partMap['year']),
    month: Number(partMap['month']),
    day: Number(partMap['day']),
  };
}

function getTimeZoneOffsetMinutes(date: Date, timeZone: string): number {
  const formatter = new Intl.DateTimeFormat('en-US', {
    timeZone,
    timeZoneName: 'shortOffset',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  });

  const offsetPart = formatter
    .formatToParts(date)
    .find((part) => part.type === 'timeZoneName')
    ?.value;

  if (offsetPart == null) {
    throw new Error(`Missing timezone offset for ${timeZone}`);
  }

  const match = /^GMT([+-])(\d{1,2})(?::?(\d{2}))?$/.exec(offsetPart);
  if (match == null) {
    throw new Error(`Unsupported timezone offset format: ${offsetPart}`);
  }

  const sign = match[1] === '-' ? -1 : 1;
  const hours = Number(match[2]);
  const minutes = Number(match[3] ?? '0');
  return sign * ((hours * 60) + minutes);
}

function buildTimeZoneMidnight(
  year: number,
  month: number,
  day: number,
  timeZone: string,
): Date {
  let candidate = new Date(Date.UTC(year, month - 1, day, 0, 0, 0));

  for (let iteration = 0; iteration < 3; iteration += 1) {
    const offsetMinutes = getTimeZoneOffsetMinutes(candidate, timeZone);
    candidate = new Date(
      Date.UTC(year, month - 1, day, 0, 0, 0) - (offsetMinutes * 60 * 1000),
    );
  }

  return candidate;
}

function asCalendarDay(value: unknown, fieldName: string): Date {
  if (value instanceof Timestamp) {
    const parts = getCalendarDatePartsInTimeZone(value.toDate(), ISRAEL_TIME_ZONE);
    return buildTimeZoneMidnight(
      parts.year,
      parts.month,
      parts.day,
      ISRAEL_TIME_ZONE,
    );
  }

  if (typeof value == 'string') {
    const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
    if (match != null) {
      const year = Number(match[1]);
      const month = Number(match[2]);
      const day = Number(match[3]);
      return buildTimeZoneMidnight(year, month, day, ISRAEL_TIME_ZONE);
    }
  }

  const parts = getCalendarDatePartsInTimeZone(
    asDate(value, fieldName),
    ISRAEL_TIME_ZONE,
  );
  return buildTimeZoneMidnight(
    parts.year,
    parts.month,
    parts.day,
    ISRAEL_TIME_ZONE,
  );
}

function toDayTimestamp(value: unknown, fieldName: string): Timestamp {
  return Timestamp.fromDate(asCalendarDay(value, fieldName));
}

function normalizeDay(date: Date): Date {
  return new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()));
}

// Returns a Date at UTC midnight of the Israel calendar day of `date`.
// Event day-stamps are stored as Israel midnight (e.g. 21:00Z in summer), so
// using getUTCDate() on them would skid back into the previous calendar day.
function normalizeDayInIsrael(date: Date): Date {
  const parts = getCalendarDatePartsInTimeZone(date, ISRAEL_TIME_ZONE);
  return new Date(Date.UTC(parts.year, parts.month - 1, parts.day));
}

function addDays(date: Date, days: number): Date {
  const result = new Date(date);
  result.setUTCDate(result.getUTCDate() + days);
  return result;
}

function parseTimeToMinutes(value: unknown): number | null {
  if (typeof value != 'string' || value.length === 0) return null;
  const parts = value.split(':');
  if (parts.length !== 2) return null;
  const hours = Number(parts[0]);
  const minutes = Number(parts[1]);
  if (!Number.isInteger(hours) || !Number.isInteger(minutes)) return null;
  if (hours < 0 || hours > 23 || minutes < 0 || minutes > 59) return null;
  return hours * 60 + minutes;
}

function hashPasscode(passcode: string): string {
  const salt = randomBytes(16);
  const hash = scryptSync(passcode, salt, 64);
  return `${salt.toString('hex')}:${hash.toString('hex')}`;
}

function verifyPasscode(passcode: string, encodedHash: string): boolean {
  const parts = encodedHash.split(':');
  if (parts.length !== 2) return false;
  const salt = Buffer.from(parts[0], 'hex');
  const expected = Buffer.from(parts[1], 'hex');
  const actual = scryptSync(passcode, salt, expected.length);
  return timingSafeEqual(expected, actual);
}

function getStoredPrivatePasscodeValue(
  credentialData: Record<string, unknown> | undefined,
): string | null {
  const value = credentialData?.['passcodeValue'];
  return typeof value === 'string' && value.length > 0 ? value : null;
}

async function upsertPrivatePasscodeCredential(
  collections: Collections,
  memberId: string,
  passcode: string,
  length: number,
  extraFields: Record<string, unknown> = {},
): Promise<void> {
  await db.collection(collections.privateCredentials).doc(memberId).set(
    stripUndefined({
      passcodeHash: hashPasscode(passcode),
      passcodeValue: passcode,
      passcodeLength: length,
      updatedAt: FieldValue.serverTimestamp(),
      ...extraFields,
    }),
    {merge: true},
  );
}

function hashSessionToken(token: string): string {
  return createHash('sha256').update(token).digest('hex');
}

function stripUndefined<T extends Record<string, unknown>>(value: T): T {
  return Object.fromEntries(
    Object.entries(value).filter(([, entryValue]) => entryValue !== undefined),
  ) as T;
}

async function readTeamMemberByUniqueKey(
  firestore: Firestore,
  collections: Collections,
  uniqueKey: string,
): Promise<{id: string; data: Record<string, unknown>} | null> {
  const snapshot = await firestore
    .collection(collections.teamMembers)
    .where('uniqueKey', '==', uniqueKey)
    .limit(1)
    .get();
  if (snapshot.empty) {
    const directDoc = await firestore.collection(collections.teamMembers).doc(uniqueKey).get();
    if (!directDoc.exists) {
      return null;
    }
    return {id: directDoc.id, data: directDoc.data() ?? {}};
  }
  const doc = snapshot.docs[0];
  return {id: doc.id, data: doc.data()};
}

async function readTeamMemberById(
  firestore: Firestore,
  collections: Collections,
  memberId: string,
): Promise<Record<string, unknown> | null> {
  const snapshot = await firestore.collection(collections.teamMembers).doc(memberId).get();
  return snapshot.exists ? snapshot.data() ?? null : null;
}

async function readEventById(
  firestore: Firestore,
  collections: Collections,
  eventId: string,
): Promise<Record<string, unknown> | null> {
  const snapshot = await firestore.collection(collections.events).doc(eventId).get();
  return snapshot.exists ? snapshot.data() ?? null : null;
}

function optionalStringArray(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value
    .map((entry) => (typeof entry === 'string' ? entry : null))
    .filter((entry): entry is string => entry != null);
}

function normalizeOptionalText(value: unknown): string | null {
  if (typeof value !== 'string') {
    return null;
  }
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
}

function normalizeEmailValue(value: string): string {
  return value.trim().toLowerCase();
}

function uniqueSortedStrings(values: Iterable<string>): string[] {
  return Array.from(new Set(
    Array.from(values)
      .map((value) => value.trim())
      .filter((value) => value.length > 0),
  )).sort((left, right) => left.localeCompare(right));
}

function toLocalDateTimePrefix(value: string | null): string | null {
  if (value == null || value.length < 16) {
    return value;
  }
  return value.slice(0, 16);
}

function calendarEventColorId(environment: EnvironmentMode): string {
  return environment === 'test'
    ? CALENDAR_TEST_MODE_COLOR_ID
    : CALENDAR_APP_EVENT_COLOR_ID;
}

function constraintColorIdForEnvironment(environment: EnvironmentMode): string {
  return environment === 'test'
    ? CALENDAR_TEST_MODE_COLOR_ID
    : CALENDAR_UNAVAILABILITY_COLOR_ID;
}

function createCalendarEventMainTitle(eventName: string, environment: EnvironmentMode): string {
  return environment === 'test'
    ? `${CALENDAR_TEST_MODE_PREFIX}${eventName}`
    : eventName;
}

function createCalendarEventAssemblyTitle(eventName: string, environment: EnvironmentMode): string {
  const title = `${eventName} - התייצבות והכנות`;
  return environment === 'test'
    ? `${CALENDAR_TEST_MODE_PREFIX}${title}`
    : title;
}

function cleanConstraintNote(note: string | null): string | null {
  if (note == null || note.trim().length === 0) {
    return null;
  }

  const autoRejectionMessage =
    '(מגבלה זו נדחתה באופן אוטומטי בגלל שאחד מהמנהלים מחק את המגבלה מגוגל קלנדר)';
  const cleaned = note
    .replace(`\n\n${autoRejectionMessage}`, '')
    .replace(autoRejectionMessage, '')
    .trim();
  return cleaned.length > 0 ? cleaned : null;
}

function createConstraintDescription(note: string | null): string {
  const cleaned = cleanConstraintNote(note);
  const lines = cleaned != null && cleaned.length > 0
    ? [cleaned, '', '--- נוצר אוטומטית על ידי שבצק ---']
    : ['--- נוצר אוטומטית על ידי שבצק ---'];
  return `${lines.join('\n')}\n`;
}

function createConstraintTitle(
  memberName: string,
  environment: EnvironmentMode,
): string {
  const base = `${memberName} - מגבלה`;
  return environment === 'test'
    ? `${CALENDAR_TEST_MODE_PREFIX}${base}`
    : base;
}

async function updateAppEventAttendees(
  actor: ActorContext,
  environment: EnvironmentMode,
  calendarEventIds: Iterable<string>,
  emails: string[],
): Promise<void> {
  const uniqueIds = uniqueSortedStrings(calendarEventIds);
  for (const calendarEventId of uniqueIds) {
    await executeCalendarActionWithQuotaCircuit(
      {
        memberId: actor.memberId,
        isAdmin: actor.isAdmin,
      },
      environment,
      'updateEventAttendees',
      {
        calendarEventId,
        emails,
      },
    );
  }
}

async function updateConstraintStatusForTeamMember(
  collections: Collections,
  actor: ActorContext,
  teamMemberId: string,
  constraintId: string,
  newStatus: string,
  options: {
    note?: string | null;
    wasAutoRejectedFromCalendar?: boolean;
  } = {},
): Promise<boolean> {
  const memberRef = db.collection(collections.teamMembers).doc(teamMemberId);
  const memberDoc = await memberRef.get();
  if (!memberDoc.exists) {
    return false;
  }

  const memberData = memberDoc.data() ?? {};
  const teamMemberName =
    typeof memberData['name'] === 'string' ? memberData['name'] as string : null;
  const constraints = Array.isArray(memberData['constraints'])
    ? [...(memberData['constraints'] as Array<Record<string, unknown>>)]
    : [];
  const constraintIndex = constraints.findIndex((constraint) => constraint['id'] === constraintId);
  if (constraintIndex < 0) {
    return false;
  }

  const previousConstraint = constraints[constraintIndex];
  const wasAutoRejectedFromCalendar = options.wasAutoRejectedFromCalendar === true;
  const updatedConstraint = {
    ...constraints[constraintIndex],
    status: newStatus,
    ...(options.note != null ? {note: options.note} : {}),
    ...(options.wasAutoRejectedFromCalendar != null
      ? {wasAutoRejectedFromCalendar}
      : {}),
  };
  constraints[constraintIndex] = updatedConstraint;

  await memberRef.update({
    constraints,
    updatedAt: FieldValue.serverTimestamp(),
  });
  await writeAuditLog(
    db,
    collections,
    actor,
    'constraint.updateStatus',
    getConstraintAuditEntityType(updatedConstraint),
    constraintId,
    buildConstraintAuditDetails(
      teamMemberId,
      teamMemberName,
      updatedConstraint,
      {
        newStatus,
        semanticAction: getConstraintStatusSemanticAction(
          newStatus,
          wasAutoRejectedFromCalendar,
        ) ?? undefined,
      },
    ),
    {
      before: previousConstraint,
      after: updatedConstraint,
    },
  );
  return true;
}

async function acquireConstraintSyncAction(
  collections: Collections,
  constraintId: string,
  teamMemberId: string,
): Promise<{
  action: 'create' | 'update';
  calendarEventId: string | null;
}> {
  return await db.runTransaction(async (transaction) => {
    const ref = db.collection(collections.calendarSync).doc(constraintId);
    const snapshot = await transaction.get(ref);
    if (snapshot.exists && snapshot.data()?.['status'] === 'synced') {
      return {
        action: 'update' as const,
        calendarEventId: optionalString(snapshot.data()?.['calendarEventId']),
      };
    }

    transaction.set(ref, {
      calendarEventId: '',
      teamMemberId,
      status: 'pending',
      syncedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
      retryCount: 0,
      errorMessage: null,
      reservedBy: Date.now(),
    });

    return {
      action: 'create' as const,
      calendarEventId: null,
    };
  });
}

async function saveFailedConstraintSyncState(
  collections: Collections,
  constraintId: string,
  teamMemberId: string,
  errorMessage: string,
  retryCount: number,
): Promise<void> {
  await db.collection(collections.calendarSync).doc(constraintId).set({
    calendarEventId: '',
    teamMemberId,
    status: 'failed',
    syncedAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
    retryCount,
    errorMessage,
  });
}

async function saveSyncedConstraintSyncState(
  collections: Collections,
  constraintId: string,
  teamMemberId: string,
  calendarEventId: string,
): Promise<void> {
  await db.collection(collections.calendarSync).doc(constraintId).set({
    calendarEventId,
    teamMemberId,
    status: 'synced',
    syncedAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
    retryCount: 0,
    errorMessage: null,
  });
}

async function createSession(
  firestore: Firestore,
  collections: Collections,
  memberId: string,
  uniqueKey: string,
  isAdmin: boolean,
): Promise<{sessionToken: string; expiresAt: string}> {
  const sessionToken = randomBytes(48).toString('hex');
  const sessionHash = hashSessionToken(sessionToken);
  const now = Timestamp.now();
  const expiresAt = Timestamp.fromDate(new Date(Date.now() + 30 * 24 * 60 * 60 * 1000));

  await firestore.collection(collections.privateSessions).doc(sessionHash).set({
    memberId,
    uniqueKey,
    isAdmin,
    createdAt: now,
    updatedAt: now,
    lastUsedAt: now,
    expiresAt,
  });

  return {
    sessionToken,
    expiresAt: expiresAt.toDate().toISOString(),
  };
}

async function authenticateRequest(request: Request): Promise<{
  actor: ActorContext;
  environment: EnvironmentMode;
  collections: Collections;
}> {
  const header = request.header('authorization');
  if (!header || !header.startsWith('Bearer ')) {
    throw new HttpError(401, 'Missing session token');
  }

  const token = header.substring('Bearer '.length).trim();
  if (token.length === 0) {
    throw new HttpError(401, 'Missing session token');
  }

  let decodedToken;
  try {
    decodedToken = await auth.verifyIdToken(token);
  } catch (error) {
    throw new HttpError(401, 'Invalid session token');
  }

  const environment = getEnvironmentMode(request.body?.environment);
  const collections = getCollections(environment);
  const memberId = requireString(decodedToken.uid, 'token.uid');
  const memberDoc = await db.collection(collections.teamMembers).doc(memberId).get();
  if (!memberDoc.exists) {
    throw new HttpError(401, 'User no longer exists');
  }

  const memberData = memberDoc.data() ?? {};
  if (memberData['isActive'] !== true || memberData['isArchived'] === true) {
    throw new HttpError(403, 'User is no longer active');
  }

  return {
    environment,
    collections,
    actor: {
      memberId,
      uniqueKey: requireString(memberData['uniqueKey'] ?? memberId, 'member.uniqueKey'),
      isAdmin: memberData['isAdmin'] === true,
      sessionId: '',
      expiresAt: Timestamp.now(),
      member: memberData,
    },
  };
}

function getConstraintStatusSemanticAction(
  newStatus: unknown,
  wasAutoRejectedFromCalendar = false,
): string | null {
  if (wasAutoRejectedFromCalendar) {
    return 'autoreject';
  }

  if (typeof newStatus !== 'string' || newStatus.trim().length === 0) {
    return null;
  }

  switch (newStatus.trim().toLowerCase()) {
    case 'approved':
      return 'approve';
    case 'rejected':
      return 'reject';
    case 'pending':
      return 'returntopending';
    default:
      return null;
  }
}

function getChecklistUpdateSemanticAction(
  before: Record<string, unknown>,
  after: Record<string, unknown>,
): string | null {
  const diff = buildAuditDiff(before, after, ['createdAt', 'updatedAt', 'statusLastUpdatedAt']);
  const changedKeys = new Set([
    ...Object.keys(diff.oldValue ?? {}),
    ...Object.keys(diff.newValue ?? {}),
  ]);

  if (changedKeys.size !== 1 || !changedKeys.has('status')) {
    return null;
  }

  if (after['status'] === true) {
    return 'complete';
  }

  if (after['status'] === false) {
    return 'reopen';
  }

  return null;
}

function normalizeAuditActionType(
  operation: string,
  details: Record<string, unknown> = {},
): string {
  const raw = operation.trim().toLowerCase();
  const finalSegment = raw.split('.').at(-1) ?? raw;
  const explicitSemanticAction = optionalString(details['semanticAction']);

  if (explicitSemanticAction != null && explicitSemanticAction.trim().length > 0) {
    return explicitSemanticAction.trim().toLowerCase();
  }

  if (finalSegment === 'updatestatus') {
    const semanticAction = getConstraintStatusSemanticAction(
      details['newStatus'],
      details['wasAutoRejectedFromCalendar'] === true,
    );
    if (semanticAction != null) {
      return semanticAction;
    }
  }

  switch (finalSegment) {
    case 'insert':
      return 'create';
    case 'edit':
      return 'update';
    default:
      return finalSegment;
  }
}

function getAuditEntityName(details: Record<string, unknown>): string | null {
  const name = details['name'];
  if (typeof name === 'string' && name.trim().length > 0) {
    return name.trim();
  }

  const entityName = details['entityName'];
  if (typeof entityName === 'string' && entityName.trim().length > 0) {
    return entityName.trim();
  }

  return null;
}

function optionalDate(value: unknown): Date | null {
  if (value instanceof Timestamp) return value.toDate();
  if (value instanceof Date) return value;
  if (typeof value === 'string' && value.trim().length > 0 && !Number.isNaN(Date.parse(value))) {
    return new Date(value);
  }
  return null;
}

function formatIsraelDateOnly(date: Date): string {
  return new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Asia/Jerusalem',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(date);
}

function getConstraintRepeatTypeLabel(value: unknown): string | null {
  if (typeof value !== 'string' || value.trim().length === 0) {
    return null;
  }

  switch (value.trim().toLowerCase()) {
    case 'daily':
      return 'יומי';
    case 'weekly':
      return 'שבועי';
    case 'monthly':
      return 'חודשי';
    default:
      return value;
  }
}

function getConstraintAuditEntityType(
  constraint: Record<string, unknown> | null | undefined,
): string {
  return constraint?.['constraintType'] === 'availability'
    ? 'availability'
    : 'constraint';
}

function buildConstraintSummary(
  constraint: Record<string, unknown> | null | undefined,
): string | null {
  if (constraint == null) {
    return null;
  }

  const startDate = optionalDate(constraint['startDate']);
  const endDate = optionalDate(constraint['endDate']);
  const startTime =
    typeof constraint['startTime'] === 'string' &&
      constraint['startTime'].trim().length > 0
      ? constraint['startTime'].trim()
      : null;
  const endTime =
    typeof constraint['endTime'] === 'string' &&
      constraint['endTime'].trim().length > 0
      ? constraint['endTime'].trim()
      : null;
  const note =
    typeof constraint['note'] === 'string' && constraint['note'].trim().length > 0
      ? constraint['note'].trim()
      : null;
  const repeatTypeLabel = getConstraintRepeatTypeLabel(constraint['repeatType']);

  const parts: string[] = [];

  if (repeatTypeLabel != null) {
    parts.push(repeatTypeLabel);
  }

  if (startDate != null) {
    const startText = formatIsraelDateOnly(startDate);
    const endText = endDate == null ? null : formatIsraelDateOnly(endDate);
    parts.push(endText == null || endText === startText
      ? startText
      : `${startText} - ${endText}`);
  }

  if (startTime != null || endTime != null) {
    parts.push(startTime != null && endTime != null
      ? `${startTime} - ${endTime}`
      : (startTime ?? endTime)!);
  }

  if (note != null) {
    parts.push(note);
  }

  return parts.length > 0 ? parts.join(' | ') : null;
}

function buildConstraintAuditDetails(
  teamMemberId: string,
  teamMemberName: string | null,
  constraint: Record<string, unknown> | null | undefined,
  extras: Record<string, unknown> = {},
): Record<string, unknown> {
  return stripUndefined({
    teamMemberId,
    teamMemberName: teamMemberName ?? undefined,
    constraintType:
      typeof constraint?.['constraintType'] === 'string'
        ? constraint['constraintType']
        : undefined,
    startDate: constraint?.['startDate'] ?? undefined,
    endDate: constraint?.['endDate'] ?? undefined,
    startTime:
      typeof constraint?.['startTime'] === 'string'
        ? constraint['startTime']
        : undefined,
    endTime:
      typeof constraint?.['endTime'] === 'string'
        ? constraint['endTime']
        : undefined,
    note:
      typeof constraint?.['note'] === 'string' &&
        constraint['note'].trim().length > 0
        ? constraint['note']
        : undefined,
    status:
      typeof constraint?.['status'] === 'string'
        ? constraint['status']
        : undefined,
    repeatType:
      typeof constraint?.['repeatType'] === 'string'
        ? constraint['repeatType']
        : undefined,
    repeatDay:
      typeof constraint?.['repeatDay'] === 'number'
        ? constraint['repeatDay']
        : undefined,
    repeatEndDate: constraint?.['repeatEndDate'] ?? undefined,
    wasAutoRejectedFromCalendar:
      constraint?.['wasAutoRejectedFromCalendar'] === true ? true : undefined,
    constraintSummary: buildConstraintSummary(constraint) ?? undefined,
    ...extras,
  });
}

function buildAssignmentAuditDetails(
  assignment: Record<string, unknown> | null | undefined,
  extras: Record<string, unknown> = {},
): Record<string, unknown> {
  return stripUndefined({
    eventId:
      typeof assignment?.['eventId'] === 'string'
        ? assignment['eventId']
        : undefined,
    eventName:
      typeof extras['eventName'] === 'string' && String(extras['eventName']).trim().length > 0
        ? extras['eventName']
        : undefined,
    teamMemberId:
      typeof assignment?.['teamMemberId'] === 'string'
        ? assignment['teamMemberId']
        : undefined,
    teamMemberName:
      typeof extras['teamMemberName'] === 'string' && String(extras['teamMemberName']).trim().length > 0
        ? extras['teamMemberName']
        : undefined,
    roleType:
      typeof assignment?.['roleType'] === 'string'
        ? assignment['roleType']
        : undefined,
    status:
      typeof assignment?.['status'] === 'string'
        ? assignment['status']
        : undefined,
    ...extras,
  });
}

function buildChecklistItemAuditDetails(
  checklistItem: Record<string, unknown> | null | undefined,
  extras: Record<string, unknown> = {},
): Record<string, unknown> {
  return stripUndefined({
    name:
      typeof checklistItem?.['name'] === 'string'
        ? checklistItem['name']
        : undefined,
    responsibleId:
      typeof checklistItem?.['responsibleId'] === 'string'
        ? checklistItem['responsibleId']
        : undefined,
    responsibleName:
      typeof extras['responsibleName'] === 'string' &&
        String(extras['responsibleName']).trim().length > 0
        ? extras['responsibleName']
        : undefined,
    status:
      typeof checklistItem?.['status'] === 'boolean'
        ? checklistItem['status']
        : undefined,
    createdByAdminId:
      typeof checklistItem?.['createdByAdminId'] === 'string'
        ? checklistItem['createdByAdminId']
        : undefined,
    ...extras,
  });
}

function formatIsraelTimestamp(date: Date): string {
  const formatter = new Intl.DateTimeFormat('sv-SE', {
    timeZone: 'Asia/Jerusalem',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    fractionalSecondDigits: 3,
    hour12: false,
  });

  const partMap: Record<string, string> = {};
  for (const part of formatter.formatToParts(date)) {
    if (part.type !== 'literal') {
      partMap[part.type] = part.value;
    }
  }

  return `${partMap['year']}-${partMap['month']}-${partMap['day']}`
      + `T${partMap['hour']}:${partMap['minute']}:${partMap['second']}`
      + `.${partMap['fractionalSecond'] ?? '000'}`;
}

function normalizeAuditValue(value: unknown): unknown {
  if (value == null) {
    return null;
  }

  if (value instanceof Timestamp) {
    return value.toDate().toISOString();
  }

  if (value instanceof Date) {
    return value.toISOString();
  }

  if (Array.isArray(value)) {
    return value.map((item) => normalizeAuditValue(item));
  }

  if (typeof value === 'object') {
    const normalized: Record<string, unknown> = {};
    for (const [key, entryValue] of Object.entries(
      value as Record<string, unknown>,
    ).sort(([left], [right]) => left.localeCompare(right))) {
      if (entryValue === undefined) {
        continue;
      }
      normalized[key] = normalizeAuditValue(entryValue);
    }
    return normalized;
  }

  if (typeof value === 'bigint') {
    return value.toString();
  }

  return value;
}

function normalizeAuditRecord(
  value: Record<string, unknown> | null | undefined,
): Record<string, unknown> | null {
  if (value == null) {
    return null;
  }

  return normalizeAuditValue(value) as Record<string, unknown>;
}

function auditValuesEqual(left: unknown, right: unknown): boolean {
  return JSON.stringify(normalizeAuditValue(left)) ===
    JSON.stringify(normalizeAuditValue(right));
}

function buildAuditDiff(
  before: Record<string, unknown> | null | undefined,
  after: Record<string, unknown> | null | undefined,
  ignoreKeys: string[] = [],
): {
  changes: Record<string, unknown> | null;
  oldValue: Record<string, unknown> | null;
  newValue: Record<string, unknown> | null;
} {
  const normalizedBefore = normalizeAuditRecord(before);
  const normalizedAfter = normalizeAuditRecord(after);

  if (normalizedBefore == null && normalizedAfter == null) {
    return {
      changes: null,
      oldValue: null,
      newValue: null,
    };
  }

  const ignored = new Set(ignoreKeys);
  const keys = Array.from(
    new Set([
      ...Object.keys(normalizedBefore ?? {}),
      ...Object.keys(normalizedAfter ?? {}),
    ]),
  )
    .filter((key) => !ignored.has(key))
    .sort((left, right) => left.localeCompare(right));

  const changes: Record<string, unknown> = {};
  const oldValue: Record<string, unknown> = {};
  const newValue: Record<string, unknown> = {};

  for (const key of keys) {
    const beforeValue = normalizedBefore?.[key] ?? null;
    const afterValue = normalizedAfter?.[key] ?? null;

    if (auditValuesEqual(beforeValue, afterValue)) {
      continue;
    }

    changes[key] = {
      oldValue: beforeValue,
      newValue: afterValue,
    };
    oldValue[key] = beforeValue;
    newValue[key] = afterValue;
  }

  return {
    changes: Object.keys(changes).length > 0 ? changes : null,
    oldValue: Object.keys(oldValue).length > 0 ? oldValue : null,
    newValue: Object.keys(newValue).length > 0 ? newValue : null,
  };
}

// ---- שמ"פ changes feed ("שינויים לשמ\"פ", 02/12/2026) ----

function shamapActor(actor: ActorContext): {byId: string; byName: string} {
  return {
    byId: actor.memberId,
    byName: typeof actor.member['name'] === 'string' ? (actor.member['name'] as string) : '',
  };
}

function shamapSideFields(side: ShamapSide, prefix: 'prev' | ''): Record<string, unknown> {
  const key = (name: string) => prefix === '' ? name : `prev${name[0].toUpperCase()}${name.slice(1)}`;
  return {
    [key('assigned')]: side.assigned,
    [key('days')]: side.days,
    [key('location')]: side.location,
  };
}

/**
 * Brings the שמ"פ feed of one event up to date, in a transaction: switch off
 * = the baseline goes inactive; switch on with no active baseline = the live
 * state becomes the baseline (no rows: only changes from now on); otherwise
 * every tracked member the change touched gets their ONE open row moved to
 * where they stand now (opened if none, deleted when the net change is
 * nothing; see planShamapRows), and the live state becomes the baseline.
 * Tracked = not permanent and not "שיבוץ מרובה" (Omer, msg 8487).
 * [deleting] = the event is about to be deleted: catch up, rows say
 * "האירוע נמחק", baseline closed.
 */
async function recordShamapChangesForEvent(
  collections: Collections,
  eventId: string,
  actor: ActorContext,
  deleting = false,
): Promise<void> {
  const eventRef = db.collection(collections.events).doc(eventId);
  const trackingRef = db.collection(collections.shamapTracking).doc(eventId);
  // The categories (and their שמ"פ switch) live in utilities/Lists.
  const listsRef = db.collection('utilities').doc('Lists');
  await db.runTransaction(async (transaction) => {
    const [eventSnap, trackingSnap, listsSnap] = await transaction.getAll(eventRef, trackingRef, listsRef);
    const tracking = trackingSnap.exists ? (trackingSnap.data() ?? {}) : null;
    const active = tracking?.['active'] === true;
    const event = eventSnap.exists ? (eventSnap.data() ?? {}) : null;
    const categories = getCategoriesArray(listsSnap.exists ? (listsSnap.data() ?? {}) : {});
    // Tracked = its own switch or its category's (Omer, msg 8697). An event
    // waiting for its deletion cascade is gone for the feed: its rows
    // already say "האירוע נמחק" and the baseline must not reopen.
    const on = event != null && isShamapTracked(event, categories) &&
      event[EVENT_DELETION_PENDING_FIELD] !== true;
    if (event == null || !on) {
      if (active) {
        transaction.set(trackingRef, {active: false, updatedAt: FieldValue.serverTimestamp()}, {merge: true});
      }
      return;
    }
    const assignments = await transaction.get(
      db.collection(collections.assignments).where('eventId', '==', eventId));
    const live = buildShamapState(event, assignments.docs.map((doc) => doc.data()));
    // The whole baseline is rewritten (never merged): a merge would keep a
    // removed member inside the stored members map.
    const baseline = (isActive: boolean, since: unknown, sinceById: unknown) => ({
      active: isActive,
      since: since ?? FieldValue.serverTimestamp(),
      sinceById: sinceById ?? actor.memberId,
      location: live.location,
      members: live.members,
      updatedAt: FieldValue.serverTimestamp(),
    });
    if (!active) {
      if (deleting) return;
      transaction.set(trackingRef, baseline(true, null, null));
      return;
    }
    const prev = stateFromTracking(tracking);
    const memberIds = Array.from(new Set([...Object.keys(prev.members), ...Object.keys(live.members)]));
    const [memberSnaps, openSnap] = await Promise.all([
      memberIds.length === 0
        ? Promise.resolve([])
        : transaction.getAll(...memberIds.map((id) => db.collection(collections.teamMembers).doc(id))),
      transaction.get(db.collection(collections.shamapChanges)
        .where('eventId', '==', eventId)
        .where('handled', '==', false)),
    ]);
    const members = new Map(memberSnaps.map((snap) => [snap.id, snap.exists ? (snap.data() ?? {}) : null]));
    // A member who no longer exists has no permanence to check: their
    // removal still has to reach the home unit.
    const isTracked = (id: string) => members.get(id)?.['isPermanent'] !== true &&
      members.get(id)?.['allowMultipleAssignments'] !== true;
    // The newest open row per member (two can exist only after an undone tick).
    const openRows = new Map<string, ShamapOpenRow>();
    const openAt = new Map<string, number>();
    const openData = new Map<string, Record<string, unknown>>();
    for (const doc of openSnap.docs) {
      const data = doc.data();
      const memberId = typeof data['memberId'] === 'string' ? data['memberId'] : '';
      const at = data['at'] instanceof Timestamp ? data['at'].toMillis() : 0;
      // A row from the first preview (per-step, `kind`, no `prevAssigned`)
      // is never merged into: it stays as it is until ticked.
      if (!('prevAssigned' in data)) continue;
      if (memberId.length === 0 || (openAt.get(memberId) ?? -1) > at) continue;
      openRows.set(memberId, openRowFromDoc(doc.id, data));
      openData.set(doc.id, data);
      openAt.set(memberId, at);
    }
    const plans = planShamapRows({prev, live, deleting, isTracked, openRows});
    const by = shamapActor(actor);
    const eventFields = {
      eventName: typeof event['name'] === 'string' ? event['name'] : '',
      categoryId: typeof event['categoryId'] === 'string' ? event['categoryId'] : null,
    };
    for (const p of plans) {
      const ref = p.op === 'create'
        ? db.collection(collections.shamapChanges).doc()
        : db.collection(collections.shamapChanges).doc(p.id);
      if (p.op === 'delete') {
        transaction.delete(ref);
        continue;
      }
      const member = members.get(p.memberId);
      const common = {
        ...eventFields,
        memberName: typeof member?.['name'] === 'string' ? (member['name'] as string) : '',
        ...shamapSideFields(p.now, ''),
        eventDeleted: p.eventDeleted,
        at: FieldValue.serverTimestamp(),
        ...by,
      };
      // Who made each change and when (Omer, msg 8502): only the aspects
      // this write moved get a new mark; the others keep theirs.
      const moved = p.op === 'update'
        ? changedAspects(nowSideFromDoc(openData.get(p.id) ?? {}), p.now)
        : changedAspects(p.prev, p.now);
      const mark = {at: FieldValue.serverTimestamp(), ...by};
      if (p.op === 'update') {
        const marks: Record<string, unknown> = {};
        for (const aspect of moved) marks[`marks.${aspect}`] = mark;
        transaction.update(ref, {...common, ...marks});
      } else {
        transaction.create(ref, {
          eventId,
          memberId: p.memberId,
          ...shamapSideFields(p.prev, 'prev'),
          ...common,
          openedAt: FieldValue.serverTimestamp(),
          marks: Object.fromEntries(moved.map((aspect) => [aspect, mark])),
          handled: false,
          handledAt: null,
          handledById: null,
          handledByName: null,
        });
      }
    }
    if (plans.length === 0 && !deleting && prev.location === live.location &&
        JSON.stringify(prev.members) === JSON.stringify(live.members)) {
      return;
    }
    transaction.set(trackingRef, baseline(!deleting, tracking?.['since'], tracking?.['sinceById']));
  });
}

/**
 * Runs [recordShamapChangesForEvent] for every event a write touched. Never
 * fails the write: the next write to the event catches up from the baseline.
 */
async function recordShamapChanges(
  collections: Collections,
  eventIds: Iterable<string>,
  actor: ActorContext,
): Promise<void> {
  for (const eventId of new Set(eventIds)) {
    if (typeof eventId !== 'string' || eventId.length === 0) continue;
    try {
      await recordShamapChangesForEvent(collections, eventId, actor);
    } catch (error) {
      console.error(`[shamap-changes-error] eventId=${eventId}:`, error);
    }
  }
}

async function writeAuditLog(
  firestore: Firestore,
  collections: Collections,
  actor: ActorContext,
  operation: string,
  entityType: string,
  entityId: string,
  details: Record<string, unknown> = {},
  diffContext: {
    before?: Record<string, unknown> | null;
    after?: Record<string, unknown> | null;
    ignoreKeys?: string[];
  } = {},
  operationContext: {
    operationId?: string;
    parentOperationId?: string | null;
  } = {},
): Promise<string> {
  const performerName = typeof actor.member['name'] === 'string'
    ? (actor.member['name'] as string)
    : null;
  const diff = buildAuditDiff(
    diffContext.before,
    diffContext.after,
    diffContext.ignoreKeys ?? ['createdAt', 'updatedAt', 'statusLastUpdatedAt'],
  );
  const operationId = typeof operationContext.operationId === 'string' &&
      operationContext.operationId.trim().length > 0
    ? operationContext.operationId.trim()
    : randomUUID();
  const parentOperationId = typeof operationContext.parentOperationId === 'string' &&
      operationContext.parentOperationId.trim().length > 0
    ? operationContext.parentOperationId.trim()
    : null;

  await firestore.collection(collections.logs).add({
    timestampUtc: FieldValue.serverTimestamp(),
    timestampLocalIsrael: formatIsraelTimestamp(new Date()),
    actionType: normalizeAuditActionType(operation, details),
    operation,
    entityType,
    entityId,
    entityName: getAuditEntityName(details),
    performerId: actor.memberId,
    performerUniqueKey: actor.uniqueKey,
    performerName,
    status: 'success',
    source: 'cloud_function',
    changes: diff.changes,
    oldValue: diff.oldValue,
    newValue: diff.newValue,
    details,
    operationId,
    ...(parentOperationId == null ? {} : {parentOperationId}),
  });

  return operationId;
}

async function ensureFirebaseAuthUser(
  memberId: string,
  memberData: Record<string, unknown>,
): Promise<void> {
  const displayName = typeof memberData['name'] === 'string'
    ? (memberData['name'] as string)
    : undefined;
  const disabled = memberData['isActive'] !== true || memberData['isArchived'] === true;

  try {
    await auth.updateUser(memberId, stripUndefined({
      displayName,
      disabled,
    }));
  } catch (error) {
    const errorCode = error instanceof Error && 'code' in error
      ? String((error as {code?: unknown}).code)
      : '';
    if (errorCode !== 'auth/user-not-found') {
      throw error;
    }

    await auth.createUser(stripUndefined({
      uid: memberId,
      displayName,
      disabled,
    }));
  }
}

function requireAdmin(actor: ActorContext): void {
  if (!actor.isAdmin) {
    throw new HttpError(403, 'Admin access is required');
  }
}

function requireSelfOrAdmin(actor: ActorContext, memberId: string): void {
  if (!actor.isAdmin && actor.memberId !== memberId) {
    throw new HttpError(403, 'You do not have access to this resource');
  }
}

function teamMemberDocFromJson(member: Record<string, unknown>, existing?: Record<string, unknown>): Record<string, unknown> {
  const next = stripUndefined({
    id: member['id'],
    name: member['name'],
    isActive: member['isActive'],
    isPermanent: member['isPermanent'] ?? false,
    isArchived: member['isArchived'] ?? false,
    constraints: member['constraints'] ?? [],
    roleCapabilities: member['roleCapabilities'] ?? {},
    comments: member['comments'] ?? '',
    createdAt: toTimestamp(member['createdAt'], 'member.createdAt'),
    updatedAt: toTimestamp(member['updatedAt'], 'member.updatedAt'),
    uniqueKey: member['uniqueKey'] ?? existing?.['uniqueKey'],
    isAdmin: member['isAdmin'] ?? false,
    passcodeLength: member['passcodeLength'] ?? existing?.['passcodeLength'] ?? null,
    allowMultipleAssignments: member['allowMultipleAssignments'] ?? false,
    phoneNumber: member['phoneNumber'] ?? null,
    email: member['email'] ?? null,
    birthday: member['birthday'] == null ? null : toTimestamp(member['birthday'], 'member.birthday'),
    canAccessSummaryScreen: member['canAccessSummaryScreen'] ?? false,
    canAccessShamapExport: member['canAccessShamapExport'] ?? false,
    canAccessConstraintsExamining: member['canAccessConstraintsExamining'] ?? false,
    // Falls back to the stored value: a browser still running a web build from
    // before this flag existed saves the member without it, and must not
    // silently revoke task-manager access.
    canManageTasks: member['canManageTasks'] ?? existing?.['canManageTasks'] ?? false,
    // Split from canManageTasks (14/12/2026). An old build omits it: keep the
    // stored value, else follow canManageTasks (it held both before).
    canManageTeamTasks: member['canManageTeamTasks'] ?? existing?.['canManageTeamTasks']
      ?? member['canManageTasks'] ?? existing?.['canManageTasks'] ?? false,
    // Same fallback: a build from before "גישה למסך נוכחות" saves without it.
    canAccessAttendance: member['canAccessAttendance'] ?? existing?.['canAccessAttendance'] ?? false,
    vehicleInfo: member['vehicleInfo'] ?? null,
    availableEventIds: member['availableEventIds'] ?? [],
  });

  return next;
}

// Projection applied when a NON-admin member updates their OWN record via
// teamMember.update (access is gated by requireSelfOrAdmin). Every field except
// the ones listed here is preserved from the existing document, so a self-edit
// can never escalate privileges (isAdmin, roleCapabilities, canAccess*) or alter
// identity. `availableEventIds` is self-editable because non-permanent members
// manage their own event availability from /user/constraints.
function applySelfEditableFields(
  existing: Record<string, unknown>,
  next: Record<string, unknown>,
): Record<string, unknown> {
  return {
    ...existing,
    phoneNumber: next['phoneNumber'] ?? null,
    email: next['email'] ?? null,
    birthday: next['birthday'] ?? null,
    vehicleInfo: next['vehicleInfo'] ?? null,
    availableEventIds: next['availableEventIds'] ?? [],
    updatedAt: next['updatedAt'],
  };
}

function eventDocFromJson(event: Record<string, unknown>): Record<string, unknown> {
  return stripUndefined({
    id: event['id'],
    name: event['name'],
    startDate: toDayTimestamp(event['startDate'], 'event.startDate'),
    endDate: toDayTimestamp(event['endDate'], 'event.endDate'),
    startTime: event['startTime'] ?? '',
    endTime: event['endTime'] ?? '',
    teamEndTime: event['teamEndTime'] ?? '',
    assemblyTime: event['assemblyTime'] ?? '',
    actualShowStartTime: event['actualShowStartTime'] ?? '',
    participantGroups: normalizeParticipantGroups(
      event['participantGroups'],
      event['participantCount'],
    ),
    // Retired, superseded by participantGroups. Written as null rather than
    // omitted: event.update is a partial merge, so an omitted key would leave
    // the stale value on the doc for old clients to render as a WRONG number.
    participantCount: null,
    location: event['location'] ?? '',
    parkingLocation: event['parkingLocation'] ?? null,
    parkingEditorIds: event['parkingEditorIds'] ?? [],
    requiresArmed: event['requiresArmed'] ?? false,
    comments: event['comments'] ?? '',
    categoryId: event['categoryId'] ?? null,
    roleRequirements: event['roleRequirements'] ?? {},
    createdAt: toTimestamp(event['createdAt'], 'event.createdAt'),
    updatedAt: toTimestamp(event['updatedAt'], 'event.updatedAt'),
    driveFolderId: event['driveFolderId'] ?? null,
    driveFolderLink: event['driveFolderLink'] ?? null,
    relevantForExtendedTeam: event['relevantForExtendedTeam'] ?? false,
    isDeactivated: event['isDeactivated'] ?? false,
    inviteAllPermanentWhenUnassigned:
      event['inviteAllPermanentWhenUnassigned'] ?? false,
    // Absent key (an old build) -> undefined -> stripped, so the partial
    // update keeps the stored items; an explicit [] clears them.
    items: normalizeEventItemChoices(event['items']),
    // "להתריע על שינויים בשיבוצים": an absent key (an older build) is
    // stripped, so the partial update keeps the stored switch.
    trackShamapChanges: typeof event['trackShamapChanges'] === 'boolean'
      ? event['trackShamapChanges']
      : undefined,
  });
}

// Custom hours are written only when the key is present: on an update, an
// absent key keeps the stored hours (an old build's update carries none) and
// an explicit null clears them. Creates state both keys themselves (see
// planCreatedAssignmentHours and planAssignmentSaveBatch), and so does an
// old build's update that changes the member or event
// (settleOccupantChangeHours, applied by assignment.update and saveBatch).
function assignmentDocFromJson(assignment: Record<string, unknown>): Record<string, unknown> {
  return stripUndefined({
    id: assignment['id'],
    eventId: assignment['eventId'],
    teamMemberId: assignment['teamMemberId'],
    roleType: assignment['roleType'],
    slotIndex: assignment['slotIndex'] ?? 0,
    status: assignment['status'] ?? 'pending',
    notes: assignment['notes'] ?? '',
    semanticLabelId: normalizeOptionalText(assignment['semanticLabelId']),
    alternativePhoneNumber: assignment['alternativePhoneNumber'] ?? null,
    // The one-time contact's name (06/12/2026): written only when the key is
    // present, like the hours, so an old build's update keeps a stored name.
    ...('alternativeContactName' in assignment
      ? {alternativeContactName: normalizeOptionalText(assignment['alternativeContactName'])}
      : {}),
    createdAt: toTimestamp(assignment['createdAt'], 'assignment.createdAt'),
    updatedAt: toTimestamp(assignment['updatedAt'], 'assignment.updatedAt'),
    ...('customStartAt' in assignment ? {customStartAt: assignment['customStartAt']} : {}),
    ...('customEndAt' in assignment ? {customEndAt: assignment['customEndAt']} : {}),
  });
}

const CUSTOM_HOURS_INCOMPLETE_MESSAGE = 'שעות מותאמות חייבות לכלול תאריך ושעה של הגעה ושל עזיבה';
const CUSTOM_HOURS_ORDER_MESSAGE = 'שעת העזיבה חייבת להיות אחרי שעת ההגעה';
const SHARED_HOURS_MESSAGE = 'לחבר/ת צוות חייבות להיות אותן שעות מותאמות בכל התפקידים באירוע';
const CUSTOM_HOURS_UNCOVERED_MESSAGE = 'לחלק מהצוות נוספו שעות מותאמות בינתיים — יש לפתוח את האירוע מחדש';

// The shape of the custom hours an assignment payload carries. Nothing to
// check when neither key is present (an old build). Both keys travel
// together, so a lone key, even a lone null, is incomplete: overlaid on the
// stored hours it would leave half a pair behind.
function requireValidCustomHours(assignment: Record<string, unknown>): void {
  const hasStart = 'customStartAt' in assignment;
  const hasEnd = 'customEndAt' in assignment;
  if (!hasStart && !hasEnd) return;
  const verdict =
    hasStart && hasEnd
      ? validateCustomHoursPair(assignment['customStartAt'], assignment['customEndAt'])
      : 'incomplete';
  if (verdict === 'incomplete') throw new HttpError(400, CUSTOM_HOURS_INCOMPLETE_MESSAGE);
  if (verdict === 'order') throw new HttpError(400, CUSTOM_HOURS_ORDER_MESSAGE);
}

/**
 * The hours a direct create (assignment.insert / insertBatch) writes, given
 * the member's other assignments in the event (`rows`, which may include
 * earlier items of the same batch). The doc's hours are already valid
 * (requireValidCustomHours).
 * - Without hours: the member's hours in the event (inheritedHours), or an
 *   explicit null pair. An exempt member (allowMultipleAssignments) never
 *   inherits.
 * - With hours: they must match the member's other assignments there, else
 *   400. An exempt member's hours are their own.
 * Pure, so it can be tested directly -- see assignment_custom_hours_api.test.ts.
 */
export function planCreatedAssignmentHours(args: {
  id: string;
  doc: Record<string, unknown>;
  rows: HoursRow[];
  exempt: boolean;
}): Record<string, unknown> {
  const {id, doc, rows, exempt} = args;
  const eventId = requireString(doc['eventId'], 'assignment.eventId');
  const teamMemberId = requireString(doc['teamMemberId'], 'assignment.teamMemberId');
  if (validateCustomHoursPair(doc['customStartAt'], doc['customEndAt']) === 'none') {
    const inherited = exempt ? null : inheritedHours(rows, eventId, teamMemberId);
    return {
      ...doc,
      customStartAt: inherited?.customStartAt ?? null,
      customEndAt: inherited?.customEndAt ?? null,
    };
  }
  if (!exempt) {
    const after = hoursAfterWrites({live: rows, creates: [{id, doc}]});
    if (findSharedHoursViolations(after, new Set(), new Set([id])).length > 0) {
      throw new HttpError(400, SHARED_HOURS_MESSAGE);
    }
  }
  return doc;
}

// Every assignment of an event as an hours row, read inside the transaction
// that writes to it. By eventId only (no composite index); callers pick the
// member in memory. A malformed doc is skipped.
async function readEventHoursRowsInTransaction(
  transaction: FirebaseFirestore.Transaction,
  collections: Collections,
  eventId: string,
): Promise<HoursRow[]> {
  const snapshot = await transaction.get(
    db.collection(collections.assignments).where('eventId', '==', eventId),
  );
  return snapshot.docs
    .map((doc) => hoursRowFromDoc(doc.id, doc.data()))
    .filter((row): row is HoursRow => row != null);
}

// The members among `memberIds` with allowMultipleAssignments, read inside
// the transaction that relies on them. A missing member is not exempt.
async function readExemptMemberIdsInTransaction(
  transaction: FirebaseFirestore.Transaction,
  collections: Collections,
  memberIds: Iterable<string>,
): Promise<Set<string>> {
  const ids = Array.from(new Set(memberIds));
  if (ids.length === 0) return new Set();
  const snapshots = await transaction.getAll(
    ...ids.map((id) => db.collection(collections.teamMembers).doc(id)),
  );
  return new Set(
    snapshots
      .filter((snapshot) => snapshot.data()?.['allowMultipleAssignments'] === true)
      .map((snapshot) => snapshot.id),
  );
}

// The stored event an event.update writes over: 404 when it is gone, 409
// while its deletion is pending.
function requireUpdatableEvent(
  snapshot: FirebaseFirestore.DocumentSnapshot,
): Record<string, unknown> {
  if (!snapshot.exists) {
    throw new HttpError(404, 'Event not found');
  }
  const data = snapshot.data() ?? {};
  if (data[EVENT_DELETION_PENDING_FIELD] === true) {
    throw new HttpError(409, 'האירוע נמצא בתהליך מחיקה');
  }
  return data;
}

// event.update's optional customHoursResolutions: absent (an old client) is
// none. Each entry names an assignment and states both hours keys, each a
// string or null; a missing or non-string value is refused as incomplete,
// like a lone key on an assignment (requireValidCustomHours).
function readHoursResolutions(raw: unknown): HoursResolution[] {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) {
    throw new HttpError(400, 'customHoursResolutions must be an array');
  }
  const isHoursValue = (value: unknown): value is string | null =>
    value === null || typeof value === 'string';
  return raw.map((entry) => {
    const e = (entry ?? {}) as Record<string, unknown>;
    const assignmentId = requireString(e['assignmentId'], 'customHoursResolution.assignmentId');
    const customStartAt = e['customStartAt'];
    const customEndAt = e['customEndAt'];
    if (!isHoursValue(customStartAt) || !isHoursValue(customEndAt)) {
      throw new HttpError(400, CUSTOM_HOURS_INCOMPLETE_MESSAGE);
    }
    return {assignmentId, customStartAt, customEndAt};
  });
}

// The refusal for an event.update that planEventHoursResolution turned down.
// 'invalid' is judged on the resolutions the plan kept (those for rows still
// in `live`): incomplete when any of them is, else the order message.
function hoursResolutionError(
  reason: 'uncovered' | 'invalid' | 'shared',
  resolutions: HoursResolution[],
  live: HoursRow[],
): HttpError {
  if (reason === 'uncovered') return new HttpError(409, CUSTOM_HOURS_UNCOVERED_MESSAGE);
  if (reason === 'shared') return new HttpError(400, SHARED_HOURS_MESSAGE);
  const liveIds = new Set(live.map((row) => row.id));
  const incomplete = resolutions.some(
    (resolution) =>
      liveIds.has(resolution.assignmentId) &&
      validateCustomHoursPair(resolution.customStartAt, resolution.customEndAt) === 'incomplete',
  );
  return new HttpError(400, incomplete ? CUSTOM_HOURS_INCOMPLETE_MESSAGE : CUSTOM_HOURS_ORDER_MESSAGE);
}

// Pure planning step for assignment.saveBatch: partitions the raw payload
// into id+doc pairs (via assignmentDocFromJson) for creates/updates, and
// passes deletes through untouched. Kept side-effect-free (no Firestore
// reads/writes) so it can be unit-tested directly — see
// assignment_save_batch.test.ts. The 'assignment.saveBatch' case in
// executeMutation() consumes this to build one atomic db.batch().
export function planAssignmentSaveBatch(payload: {
  creates?: Record<string, unknown>[];
  updates?: Record<string, unknown>[];
  deletes?: string[];
}): {
  creates: Array<{id: string; doc: Record<string, unknown>}>;
  updates: Array<{id: string; doc: Record<string, unknown>}>;
  deletes: string[];
} {
  const shape = (a: Record<string, unknown>) => ({
    id: requireString(a['id'], 'assignment.id'),
    doc: assignmentDocFromJson(a),
  });
  // A create states its hours: absent means none (saveBatch never inherits;
  // the staged client states hours explicitly). An update keeps absent keys
  // absent, so the stored hours stay; the saveBatch case settles an update
  // that changes the member or event (settleOccupantChangeHours).
  const shapeCreate = (a: Record<string, unknown>) => {
    const {id, doc} = shape(a);
    return {
      id,
      doc: {
        ...doc,
        customStartAt: 'customStartAt' in doc ? doc['customStartAt'] : null,
        customEndAt: 'customEndAt' in doc ? doc['customEndAt'] : null,
      },
    };
  };
  return {
    creates: (payload.creates ?? []).map(shapeCreate),
    updates: (payload.updates ?? []).map(shape),
    deletes: payload.deletes ?? [],
  };
}

// Pure validator/shaper for assignment.saveBatch's OPTIONAL event-quota bumps.
//
// When an admin overrides a Save-time conflict whose slot had vanished (the
// event's role quota shrank under a staged edit), the client asks to RESTORE
// that role's quota just enough to fit the re-created assignment, so the row
// comes back IN-quota rather than off-quota. Those bumps are applied in the
// SAME db.batch() as the assignment writes (see the 'assignment.saveBatch'
// case) so the quota and the assignment can never diverge.
//
// Optional + backward-compatible: a missing/empty field yields [] (no event
// writes, identical to the pre-feature behaviour). Each entry names an event,
// a role, and the MINIMUM count that role's quota must reach. The case handler
// reads the live event and applies max(current, count), so a concurrent
// increase is never clobbered and no-op bumps are skipped.
//
// Kept side-effect-free (no Firestore) so it can be unit-tested directly --
// see assignment_save_batch.test.ts.
export function planEventQuotaBumps(
  raw: unknown,
): Array<{eventId: string; roleType: string; count: number}> {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) {
    throw new HttpError(400, 'eventQuotaBumps must be an array');
  }
  return raw.map((entry) => {
    const e = (entry ?? {}) as Record<string, unknown>;
    const eventId = requireString(e['eventId'], 'eventQuotaBump.eventId');
    const roleType = requireString(e['roleType'], 'eventQuotaBump.roleType');
    const count = e['count'];
    if (
      typeof count !== 'number' ||
      !Number.isInteger(count) ||
      count < 1 ||
      count > 999
    ) {
      throw new HttpError(
        400,
        'eventQuotaBump.count must be an integer between 1 and 999',
      );
    }
    return {eventId, roleType, count};
  });
}

// Pure validator/shaper for assignment.saveBatch's OPTIONAL exact quota
// targets (the staged quota LOWER/SET path — distinct from eventQuotaBumps,
// which only raises via max-merge). Each entry carries the desired `target`
// count AND the client's `expected` baseline for optimistic concurrency
// (see planEventQuotaSetWrites). target may be 0 (role emptied). Absent field
// => [] (identical to pre-feature behaviour). Side-effect-free for unit tests.
export function planEventQuotaSets(
  raw: unknown,
): Array<{eventId: string; roleType: string; target: number; expected: number}> {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) {
    throw new HttpError(400, 'eventQuotaSets must be an array');
  }
  const intInRange = (v: unknown): v is number =>
    typeof v === 'number' && Number.isInteger(v) && v >= 0 && v <= 999;
  return raw.map((entry) => {
    const e = (entry ?? {}) as Record<string, unknown>;
    const eventId = requireString(e['eventId'], 'eventQuotaSet.eventId');
    const roleType = requireString(e['roleType'], 'eventQuotaSet.roleType');
    if (!intInRange(e['target'])) {
      throw new HttpError(400, 'eventQuotaSet.target must be an integer between 0 and 999');
    }
    if (!intInRange(e['expected'])) {
      throw new HttpError(400, 'eventQuotaSet.expected must be an integer between 0 and 999');
    }
    return {eventId, roleType, target: e['target'], expected: e['expected']};
  });
}

// Pure concurrency + diff step for assignment.saveBatch's exact quota targets.
// For each set: read the live quota (0 if absent). If it differs from BOTH the
// client's `expected` baseline AND the desired `target`, a co-admin moved it
// under the client and it was not resolved -> conflict (the case handler
// rejects the save). Otherwise emit an event write only when the target
// actually changes the live value. Side-effect-free for unit tests.
export function planEventQuotaSetWrites(args: {
  sets: Array<{eventId: string; roleType: string; target: number; expected: number}>;
  liveQuotas: Map<string, number>;
}): {
  writes: Array<{eventId: string; roleType: string; from: number; to: number}>;
  conflicts: Array<{eventId: string; roleType: string; expected: number; live: number}>;
} {
  const writes: Array<{eventId: string; roleType: string; from: number; to: number}> = [];
  const conflicts: Array<{eventId: string; roleType: string; expected: number; live: number}> = [];
  for (const s of args.sets) {
    const live = args.liveQuotas.get(`${s.eventId}_${s.roleType}`) ?? 0;
    if (live !== s.expected && live !== s.target) {
      conflicts.push({eventId: s.eventId, roleType: s.roleType, expected: s.expected, live});
      continue;
    }
    if (s.target !== live) {
      writes.push({eventId: s.eventId, roleType: s.roleType, from: live, to: s.target});
    }
  }
  return {writes, conflicts};
}

// Pure helper for assignment.saveBatch's batch-aware duplicate-role check.
//
// validateAssignmentPayload's own duplicate-role check (see
// skipDuplicateRoleCheck above) only ever sees LIVE Firestore docs, one item
// at a time — it has no notion of the OTHER items in the same batch. That
// means a same-role swap (Medic#0: Dan->Ron, Medic#1: Ron->Dan) looks like a
// duplicate to each item when validated in isolation, even though the net
// result has no duplicate at all. This computes the batch's RESULTING
// per-event occupancy directly and flags any (eventId, roleType,
// teamMemberId) held by more than one assignment afterwards.
//
// Logic: start from `existing` (the live assignments for the affected
// events) MINUS every doc the batch rewrites or removes (deletes, update
// ids, create ids) -- its post-batch state is represented by the matching
// create/update entry instead (or, for deletes, by nothing). Add the
// batch's creates + updates (their NEW state) to what survives. Group the
// result by (eventId, roleType, teamMemberId) and return any group with
// more than one member THAT THE BATCH GREW -- a group already that size
// before the batch is pre-existing state this save is not responsible for
// (and cannot fix), so blocking on it would brick the event.
//
// Kept side-effect-free (no Firestore reads) so it can be unit-tested
// directly -- see assignment_save_batch.test.ts. The 'assignment.saveBatch'
// case in executeMutation() reads the live docs and calls this.
export function findBatchDuplicateRoleAssignments(args: {
  existing: Array<{id: string; eventId: string; roleType: string; teamMemberId: string}>;
  creates: Array<{id: string; eventId: string; roleType: string; teamMemberId: string}>;
  updates: Array<{id: string; eventId: string; roleType: string; teamMemberId: string}>;
  deletes: string[];
  // Members with allowMultipleAssignments === true are exempt from this
  // check -- the identical exemption validateAssignmentPayload's own
  // single-item duplicate-role check already grants them (see
  // skipDuplicateRoleCheck above): they may legitimately hold the same role
  // twice at the same event. Any entry whose teamMemberId is in this set is
  // dropped before grouping, so it can never produce a flagged group.
  // Optional / defaults to no exemptions so existing callers/tests are
  // unaffected; 'assignment.saveBatch' always passes the real computed set.
  exemptMemberIds?: ReadonlySet<string>;
}): Array<{eventId: string; roleType: string; teamMemberId: string}> {
  const {existing, creates, updates, deletes, exemptMemberIds} = args;

  // Drop exempt members' entries entirely -- with none left for a given
  // teamMemberId, no group (and therefore no false duplicate) can ever form
  // for them, no matter how many same-role slots they occupy.
  const notExempt = (item: {teamMemberId: string}) =>
    !exemptMemberIds?.has(item.teamMemberId);

  // The NUL separator can never occur inside a Firestore id, so the composite
  // key is unambiguous. Written as an escape rather than a raw 0x00 byte: a
  // literal NUL makes grep/ripgrep classify index.ts as BINARY and skip it
  // silently, which hid this very function from a source search.
  const countOccupancy = (
    items: Array<{eventId: string; roleType: string; teamMemberId: string}>,
  ) => {
    const groups = new Map<
      string,
      {eventId: string; roleType: string; teamMemberId: string; count: number}
    >();
    for (const item of items) {
      const key = `${item.eventId}\u0000${item.roleType}\u0000${item.teamMemberId}`;
      const group = groups.get(key);
      if (group) {
        group.count += 1;
      } else {
        groups.set(key, {
          eventId: item.eventId,
          roleType: item.roleType,
          teamMemberId: item.teamMemberId,
          count: 1,
        });
      }
    }
    return groups;
  };

  const removedIds = new Set<string>([
    ...deletes,
    ...updates.map((item) => item.id),
    ...creates.map((item) => item.id),
  ]);
  const survivingExisting = existing.filter((item) => !removedIds.has(item.id));

  const after = countOccupancy(
    [...survivingExisting, ...creates, ...updates].filter(notExempt),
  );
  const before = countOccupancy(existing.filter(notExempt));

  // Only blame the BATCH for groups it actually made worse. Judging `after` in
  // absolute terms rejected saves over duplicates that were ALREADY in the
  // event and that the batch never touched -- and because saveBatch derives
  // exemptMemberIds solely from members its own creates/updates touch, a
  // shared pool member (allowMultipleAssignments) legitimately holding one
  // role across several slots is never exempt here. That made every event
  // containing such a member permanently unsaveable, with no way for an admin
  // to clear it from the UI. Comparing against the pre-batch count still
  // rejects genuine regressions (a create taking a group 1 -> 2, or 2 -> 3)
  // while letting untouched (2 -> 2) and improving (delete, 2 -> 1) batches
  // through.
  return Array.from(after.entries())
    .filter(
      ([key, group]) => group.count > 1 && group.count > (before.get(key)?.count ?? 0),
    )
    .map(([, {eventId, roleType, teamMemberId}]) => ({eventId, roleType, teamMemberId}));
}

function assignmentLabelDocFromJson(
  label: Record<string, unknown>,
): Record<string, unknown> {
  return stripUndefined({
    id: label['id'],
    key: label['key'],
    hebrewName: label['hebrewName'],
    color: label['color'] ?? '#1565C0',
    sortOrder: label['sortOrder'] ?? 0,
    isActive: label['isActive'] ?? true,
    createdAt: toTimestamp(label['createdAt'], 'label.createdAt'),
    updatedAt: toTimestamp(label['updatedAt'], 'label.updatedAt'),
  });
}

function checklistNotesToFirestore(rawNotes: unknown): Array<Record<string, unknown>> {
  if (!Array.isArray(rawNotes)) return [];
  return rawNotes.map((note) => {
    const data = note as Record<string, unknown>;
    return stripUndefined({
      id: data['id'],
      content: data['content'],
      createdAt: toTimestamp(data['createdAt'], 'note.createdAt'),
      createdByTeamMemberId: data['createdByTeamMemberId'],
      createdByTeamMemberName: data['createdByTeamMemberName'] ?? null,
      authorRole: data['authorRole'] ?? null,
    });
  });
}

function checklistItemDocFromJson(item: Record<string, unknown>): Record<string, unknown> {
  return stripUndefined({
    eventId: item['eventId'],
    name: item['name'],
    responsibleId: item['responsibleId'],
    notes: checklistNotesToFirestore(item['notes']),
    ccIds: item['ccIds'] ?? [],
    status: item['status'] ?? false,
    createdAt: toTimestamp(item['createdAt'], 'checklistItem.createdAt'),
    updatedAt: toTimestamp(item['updatedAt'], 'checklistItem.updatedAt'),
    statusLastUpdatedAt: toTimestamp(
      item['statusLastUpdatedAt'],
      'checklistItem.statusLastUpdatedAt',
    ),
    createdByAdminId: item['createdByAdminId'] ?? null,
  });
}

function presetDocFromJson(preset: Record<string, unknown>): Record<string, unknown> {
  return stripUndefined({
    name: preset['name'],
    items: Array.isArray(preset['items']) ? preset['items'] : [],
    createdAt: toTimestamp(preset['createdAt'], 'preset.createdAt'),
    updatedAt: toTimestamp(preset['updatedAt'], 'preset.updatedAt'),
  });
}

function parseConstraint(constraint: Record<string, unknown>): Record<string, unknown> {
  return {
    ...constraint,
    startDate: asDate(constraint['startDate'], 'constraint.startDate'),
    endDate: constraint['endDate'] == null ? null : asDate(constraint['endDate'], 'constraint.endDate'),
    repeatEndDate:
      constraint['repeatEndDate'] == null
        ? null
        : asDate(constraint['repeatEndDate'], 'constraint.repeatEndDate'),
  };
}

function constraintMatchesDate(constraint: Record<string, unknown>, date: Date): boolean {
  const startDate = normalizeDayInIsrael(constraint['startDate'] as Date);
  const endDate = constraint['endDate'] == null
    ? startDate
    : normalizeDayInIsrael(constraint['endDate'] as Date);
  const repeatType = typeof constraint['repeatType'] === 'string' ? constraint['repeatType'] : null;
  const repeatDay = typeof constraint['repeatDay'] === 'number' ? constraint['repeatDay'] : null;
  const repeatEndDate = constraint['repeatEndDate'] == null
    ? null
    : normalizeDayInIsrael(constraint['repeatEndDate'] as Date);
  const target = normalizeDayInIsrael(date);

  if (repeatType == null) {
    return target >= startDate && target <= endDate;
  }

  if (repeatEndDate == null || target < startDate || target > repeatEndDate) {
    return false;
  }

  if (repeatType === 'daily') return true;
  if (repeatType === 'weekly') {
    const weekday = target.getUTCDay() === 0 ? 7 : target.getUTCDay();
    return repeatDay === weekday;
  }
  if (repeatType === 'monthly') {
    return repeatDay === target.getUTCDate();
  }
  return false;
}

/**
 * The constraint's hours on `day`; {null, null} means the whole day. A
 * one-time constraint over several days with both times set is one continuous
 * block, from startTime on its first day to endTime on its last (the way the
 * calendar sync renders it): the first day runs startTime→midnight, the days
 * in between are whole, and the last day runs midnight→endTime. Anything else
 * keeps startTime–endTime on every day. Mirrors the client's
 * TimeRangeUtils.rangeWindowOn.
 */
function constraintTimeWindowOn(
  constraint: Record<string, unknown>,
  day: Date,
): {start: string | null; end: string | null} {
  const start = optionalString(constraint['startTime']);
  const end = optionalString(constraint['endTime']);
  if (start == null || end == null || typeof constraint['repeatType'] === 'string') {
    return {start, end};
  }
  const firstDay = normalizeDayInIsrael(constraint['startDate'] as Date).getTime();
  const lastDay = constraint['endDate'] == null
    ? firstDay
    : normalizeDayInIsrael(constraint['endDate'] as Date).getTime();
  if (firstDay === lastDay) {
    return {start, end};
  }
  const target = normalizeDayInIsrael(day).getTime();
  if (target !== firstDay && target !== lastDay) {
    return {start: null, end: null};
  }
  // 23:59 as the day's end matches the client, which treats a missing end as 23:59.
  return {
    start: target === firstDay ? start : '00:00',
    end: target === lastDay ? end : '23:59',
  };
}

// Whether an availability constraint covers the event on `day`. Only the
// legacy date-based availability of non-permanent members still uses this
// per-day comparison (production has four such entries, all whole-day and all
// past). A missing or malformed event time falls back instead of throwing.
// The start falls back like the stretch's: assembly, then show start, then
// 00:00. The end keeps this path's show-end-first order: show end, then team
// end, then 24:00 (the stretch puts team end first).
function constraintBlocksEvent(
  constraint: Record<string, unknown>,
  eventData: Record<string, unknown>,
  day: Date,
): boolean {
  const {start: constraintStart, end: constraintEnd} = constraintTimeWindowOn(constraint, day);
  if (constraintStart == null && constraintEnd == null) {
    return true;
  }
  const constraintStartMinutes = parseTimeToMinutes(constraintStart);
  const constraintEndMinutes = parseTimeToMinutes(constraintEnd);
  // One bound or a malformed time: counted as covering, as before.
  if (constraintStartMinutes == null || constraintEndMinutes == null) {
    return true;
  }
  const eventStartMinutes =
    wallTimeMinutes(timeFieldOrNull(eventData['assemblyTime'])) ??
    wallTimeMinutes(timeFieldOrNull(eventData['startTime'])) ??
    0;
  const eventEndMinutes =
    wallTimeMinutes(timeFieldOrNull(eventData['endTime'])) ??
    wallTimeMinutes(timeFieldOrNull(eventData['teamEndTime'])) ??
    MINUTES_PER_DAY;
  return constraintStartMinutes < eventEndMinutes && eventStartMinutes < constraintEndMinutes;
}

// A stored time field as a string, or null; event_stretch decides whether it
// is a valid HH:mm. Never throws, so a malformed time falls back.
function timeFieldOrNull(value: unknown): string | null {
  return typeof value === 'string' ? value : null;
}

// The event's continuous stretch on the Israel wall clock (see event_stretch.ts).
function eventStretchFromData(eventData: Record<string, unknown>): WallInterval {
  return eventStretch({
    firstDay: normalizeDayInIsrael(asDate(eventData['startDate'], 'event.startDate')),
    lastDay: normalizeDayInIsrael(asDate(eventData['endDate'], 'event.endDate')),
    assemblyTime: timeFieldOrNull(eventData['assemblyTime']),
    startTime: timeFieldOrNull(eventData['startTime']),
    endTime: timeFieldOrNull(eventData['endTime']),
    teamEndTime: timeFieldOrNull(eventData['teamEndTime']),
  });
}

const STRETCH_REPEAT_TYPES: ReadonlySet<string> = new Set(['daily', 'weekly', 'monthly']);

// A parsed constraint (see parseConstraint) as event_stretch input. Null for a
// repeat type this backend doesn't know: it matches no day, as in
// constraintMatchesDate.
function toStretchConstraint(constraint: Record<string, unknown>): StretchConstraintInput | null {
  const repeatType = typeof constraint['repeatType'] === 'string' ? constraint['repeatType'] : null;
  if (repeatType != null && !STRETCH_REPEAT_TYPES.has(repeatType)) {
    return null;
  }
  const firstDay = normalizeDayInIsrael(constraint['startDate'] as Date);
  return {
    firstDay,
    lastDay: constraint['endDate'] == null ? firstDay : normalizeDayInIsrael(constraint['endDate'] as Date),
    startTime: timeFieldOrNull(constraint['startTime']),
    endTime: timeFieldOrNull(constraint['endTime']),
    repeatType: repeatType as StretchConstraintInput['repeatType'],
    repeatDay: typeof constraint['repeatDay'] === 'number' ? constraint['repeatDay'] : null,
    repeatEndDay:
      constraint['repeatEndDate'] == null ? null : normalizeDayInIsrael(constraint['repeatEndDate'] as Date),
  };
}

// Whether the member can be assigned to the event. For a permanent member the
// judged window is the assignment's custom hours when set (see
// customHoursInterval); a null or absent window means the event's stretch. A
// non-permanent member ignores the window: availableEventIds stays available.
function memberAvailableForEvent(
  memberData: Record<string, unknown>,
  eventData: Record<string, unknown>,
  window?: WallInterval | null,
): boolean {
  if (memberData['isArchived'] === true || memberData['isActive'] !== true) {
    return false;
  }

  const isPermanent = memberData['isPermanent'] === true;
  const constraints = Array.isArray(memberData['constraints'])
    ? memberData['constraints'].map((item) => parseConstraint(item as Record<string, unknown>))
    : [];

  if (isPermanent) {
    // The window is the assignment's custom hours when set, else the event as
    // one continuous stretch, nights included; any minute of an approved or
    // still-pending unavailability inside it blocks. Only a rejected request
    // stops blocking. Mirrors TeamMember on the client; both run
    // shared/test-fixtures/event_conflict_cases.json.
    const judged = window ?? eventStretchFromData(eventData);
    for (const constraint of constraints) {
      if (constraint['status'] !== 'approved' && constraint['status'] !== 'pending') continue;
      if (constraint['constraintType'] !== 'unavailability') continue;
      const input = toStretchConstraint(constraint);
      if (input != null && constraintOverlapsStretch(input, judged)) {
        return false;
      }
    }
    return true;
  }

  const eventStart = asDate(eventData['startDate'], 'event.startDate');
  const eventEnd = asDate(eventData['endDate'], 'event.endDate');

  const availableEventIds = Array.isArray(memberData['availableEventIds'])
    ? memberData['availableEventIds'].map((value) => String(value))
    : [];
  if (availableEventIds.includes(requireString(eventData['id'], 'event.id'))) {
    return true;
  }

  for (let day = normalizeDayInIsrael(eventStart); day <= normalizeDayInIsrael(eventEnd); day = addDays(day, 1)) {
    let availableOnDay = false;
    for (const constraint of constraints) {
      if (constraint['status'] !== 'approved') continue;
      if (constraint['constraintType'] !== 'availability') continue;
      if (!constraintMatchesDate(constraint, day)) continue;
      if (constraintBlocksEvent(constraint, eventData, day)) {
        availableOnDay = true;
        break;
      }
    }
    if (!availableOnDay) {
      return false;
    }
  }
  return true;
}

// Whether assignment.update must run the availability check. An update that
// keeps the stored member and event is not a new decision about who may be
// placed where, so it is never re-refused: the conflict rule may have grown
// stricter since the assignment was made, and editing only its notes or label
// must not be blocked by that. Pure so it can be tested directly -- see
// assignment_availability_gate.test.ts.
export function shouldCheckAvailability(args: {
  bypassRequested: boolean;
  stored: {teamMemberId?: unknown; eventId?: unknown} | null;
  next: {teamMemberId: string; eventId: string};
}): boolean {
  if (args.bypassRequested) return false;
  const {stored, next} = args;
  if (
    stored != null &&
    stored.teamMemberId === next.teamMemberId &&
    stored.eventId === next.eventId
  ) {
    return false;
  }
  return true;
}

async function validateAssignmentPayload(
  firestore: Firestore,
  collections: Collections,
  assignment: Record<string, unknown>,
  ignoreAssignmentId?: string,
  options?: {
    bypassAvailability?: boolean;
    // Skip ONLY the duplicate-role query below (FK existence, role-capability,
    // and the availability checks all still run). Used by
    // 'assignment.saveBatch', which re-checks duplicates itself across the
    // WHOLE batch (via findBatchDuplicateRoleAssignments) after all items are
    // known. A live, per-item Firestore query here can't see sibling items in
    // the same batch, so e.g. a same-role swap (A<->B across two slots) looks
    // like a duplicate to each item when checked in isolation. Defaults to
    // false, so assignment.insert / assignment.update are unaffected.
    skipDuplicateRoleCheck?: boolean;
  },
): Promise<{
  // The member's allowMultipleAssignments, read here so callers applying the
  // shared-hours rule need not read the member again.
  allowsMultipleAssignments: boolean;
}> {
  const eventId = requireString(assignment['eventId'], 'assignment.eventId');
  const teamMemberId = requireString(assignment['teamMemberId'], 'assignment.teamMemberId');
  const roleType = requireString(assignment['roleType'], 'assignment.roleType');
  const semanticLabelId = normalizeOptionalText(assignment['semanticLabelId']);
  requireValidCustomHours(assignment);

  const reads = [
    firestore.collection(collections.events).doc(eventId).get(),
    firestore.collection(collections.teamMembers).doc(teamMemberId).get(),
  ];
  if (semanticLabelId != null) {
    reads.push(
      firestore.collection(collections.assignmentLabels).doc(semanticLabelId).get(),
    );
  }

  const [eventDoc, memberDoc, semanticLabelDoc] = await Promise.all(reads);

  if (!eventDoc.exists) {
    throw new HttpError(400, 'אירוע לא נמצא');
  }
  if (!memberDoc.exists) {
    throw new HttpError(400, 'חבר צוות לא נמצא');
  }
  if (semanticLabelId != null && !semanticLabelDoc?.exists) {
    throw new HttpError(400, 'סיווג השיבוץ לא נמצא');
  }

  const eventData = eventDoc.data() ?? {};
  const memberData = memberDoc.data() ?? {};
  if (eventData[EVENT_DELETION_PENDING_FIELD] === true) {
    throw new HttpError(409, 'האירוע נמצא בתהליך מחיקה');
  }

  const roleCapabilities =
    (memberData['roleCapabilities'] as Record<string, unknown> | undefined) ?? {};
  if (roleCapabilities[roleType] !== true) {
    throw new HttpError(400, 'חבר/ת הצוות אינו/ה מוסמך/ת לתפקיד זה');
  }

  if (memberData['isActive'] !== true) {
    throw new HttpError(400, 'לא ניתן לשבץ חבר/ת צוות לא פעיל/ה');
  }

  if (
    memberData['allowMultipleAssignments'] !== true &&
    options?.skipDuplicateRoleCheck !== true
  ) {
    const duplicates = await firestore
      .collection(collections.assignments)
      .where('eventId', '==', eventId)
      .get();
    const hasDuplicate = duplicates.docs.some((doc) => {
      if (doc.id === ignoreAssignmentId) {
        return false;
      }

      const data = doc.data();
      return (
        data['teamMemberId'] === teamMemberId &&
        data['roleType'] === roleType
      );
    });
    if (hasDuplicate) {
      throw new HttpError(400, 'חבר/ת הצוות כבר משובץ/ת לתפקיד זה באירוע');
    }
  }

  // A payload with hours is judged against them; without, against the event.
  if (
    options?.bypassAvailability !== true &&
    memberData['allowMultipleAssignments'] !== true &&
    !memberAvailableForEvent(
      memberData,
      eventData,
      customHoursInterval(assignment['customStartAt'], assignment['customEndAt']),
    )
  ) {
    throw new HttpError(400, 'חבר/ת הצוות לא זמין/ה לאירוע זה');
  }

  return {allowsMultipleAssignments: memberData['allowMultipleAssignments'] === true};
}

async function validateAssignmentMetadataPayload(
  firestore: Firestore,
  collections: Collections,
  payload: Record<string, unknown>,
): Promise<{
  notes: string;
  semanticLabelId: string | null;
  alternativePhoneNumber: string | null;
  /** undefined = the key was absent (an old build): keep the stored name. */
  alternativeContactName: string | null | undefined;
}> {
  const notes = typeof payload['notes'] === 'string' ? payload['notes'] : '';
  const semanticLabelId = normalizeOptionalText(payload['semanticLabelId']);

  if (semanticLabelId != null) {
    const semanticLabelDoc = await firestore
      .collection(collections.assignmentLabels)
      .doc(semanticLabelId)
      .get();
    if (!semanticLabelDoc.exists) {
      throw new HttpError(400, 'סיווג השיבוץ לא נמצא');
    }
  }

  return {
    notes,
    semanticLabelId,
    alternativePhoneNumber: normalizeOptionalText(payload['alternativePhoneNumber']),
    alternativeContactName: 'alternativeContactName' in payload
      ? normalizeOptionalText(payload['alternativeContactName'])
      : undefined,
  };
}

async function getUtilitiesListsDoc(): Promise<Record<string, unknown>> {
  const doc = await db.collection('utilities').doc('Lists').get();
  return doc.exists ? (doc.data() ?? {}) : {};
}

function getRolesArray(listsData: Record<string, unknown>): Array<Record<string, unknown>> {
  return Array.isArray(listsData['Roles'])
    ? (listsData['Roles'] as Array<Record<string, unknown>>)
    : [];
}

function getCategoriesArray(listsData: Record<string, unknown>): Array<Record<string, unknown>> {
  return Array.isArray(listsData['Categories'])
    ? (listsData['Categories'] as Array<Record<string, unknown>>)
    : [];
}

async function executeMutation(
  actor: ActorContext,
  environment: EnvironmentMode,
  collections: Collections,
  operation: string,
  payload: Record<string, unknown>,
  site: PushSite = 'main',
): Promise<Record<string, unknown>> {
  switch (operation) {
    case 'teamMember.insert': {
      requireAdmin(actor);
      const member = payload['member'] as Record<string, unknown>;
      const memberId = requireString(member['id'], 'member.id');
      const nextMember = {
        ...teamMemberDocFromJson(member),
        passcodeLength: DEFAULT_TEAM_MEMBER_PASSCODE_LENGTH,
      };
      await db.collection(collections.teamMembers).doc(memberId).set(nextMember);
      await upsertPrivatePasscodeCredential(
        collections,
        memberId,
        DEFAULT_TEAM_MEMBER_PASSCODE,
        DEFAULT_TEAM_MEMBER_PASSCODE_LENGTH,
      );
      await writeAuditLog(db, collections, actor, operation, 'teamMember', memberId, {
        name: member['name'],
      }, {
        after: nextMember,
      });
      return {ok: true};
    }

    case 'teamMember.update': {
      const member = payload['member'] as Record<string, unknown>;
      const memberId = requireString(member['id'], 'member.id');
      const docRef = db.collection(collections.teamMembers).doc(memberId);
      const existingDoc = await docRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }
      const existing = existingDoc.data() ?? {};
      let next = teamMemberDocFromJson(member, existing);
      if (!actor.isAdmin) {
        requireSelfOrAdmin(actor, memberId);
        next = applySelfEditableFields(existing, next);
      }
      delete next['passcode'];
      // Constraints are owned by constraint.{add,edit,remove}. Stripping the field here
      // prevents teamMember.update (a full-document merge) from racing with — and clobbering —
      // concurrent constraint mutations dispatched from the same admin save (see modal flow).
      delete next['constraints'];
      await docRef.update(next);
      await writeAuditLog(db, collections, actor, operation, 'teamMember', memberId, {
        name: typeof next['name'] === 'string'
          ? next['name']
          : existing['name'],
      }, {
        before: existing,
        after: next,
      });
      return {ok: true};
    }

    case 'teamMember.setHomeCardOrder': {
      // The member's own order of the admin home cards. Only this field is
      // written, so it never races a full teamMember.update, which leaves it
      // alone (teamMemberDocFromJson does not carry it).
      const memberId = requireString(payload['memberId'], 'memberId');
      if (actor.memberId !== memberId) {
        throw new HttpError(403, 'Only the member can order their own cards');
      }
      const order = parseHomeCardOrder(payload['order']);
      const docRef = db.collection(collections.teamMembers).doc(memberId);
      const existingDoc = await docRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }
      await docRef.update({homeCardOrder: order});
      return {ok: true};
    }

    case 'shamapChange.setHandled': {
      // "שינויים לשמ\"פ": tick (or untick) a change as handled, for everyone.
      // The same state again writes nothing.
      if (!canHandleShamap(actor.isAdmin, actor.member)) {
        throw new HttpError(403, 'אין לך גישה למסך השמ"פ');
      }
      const {changeId, handled} = parseSetHandled(payload);
      const ref = db.collection(collections.shamapChanges).doc(changeId);
      const changed = await db.runTransaction(async (transaction) => {
        const snap = await transaction.get(ref);
        if (!snap.exists) throw new HttpError(404, 'השינוי לא נמצא');
        if ((snap.data()?.['handled'] === true) === handled) return false;
        const by = shamapActor(actor);
        transaction.update(ref, handled
          ? {handled: true, handledAt: FieldValue.serverTimestamp(),
            handledById: by.byId, handledByName: by.byName}
          : {handled: false, handledAt: null, handledById: null, handledByName: null});
        return true;
      });
      return {ok: true, changed};
    }

    case 'attendance.set': {
      // "נוכחות באירועים" (02/12/2026): mark or unmark that an assigned
      // member arrived at an event running today. Setting the state the
      // document already has writes nothing (two markers at once).
      // A permanent member ("פקח", msg 8641) may tick too, in an event they
      // are assigned to, inside its stretch (checked below).
      const role = attendanceRole(actor.isAdmin, actor.member);
      if (role == null) {
        throw new HttpError(403, 'אין לך גישה למסך נוכחות');
      }
      const mark = parseAttendanceMark(payload);
      const eventSnap = await db.collection(collections.events).doc(mark.eventId).get();
      if (!eventSnap.exists) throw new HttpError(400, 'אירוע לא נמצא');
      const eventData = eventSnap.data() ?? {};
      const startMillis = timestampMillis(eventData['startDate']);
      // A checker's window opens two hours before the assembly, which can be
      // the evening before an early-morning event: inside it counts as today.
      const checkerWindowOpen = role === 'checker' &&
        isSelfCheckInOpen(eventStretchFromData(eventData), israelWallMinutes(Date.now()));
      if (eventData['isDeactivated'] === true || startMillis == null ||
          (!checkerWindowOpen && !isEventDayToday(
            eventLocalDays(startMillis, timestampMillis(eventData['endDate'])),
            israelToday(Date.now()),
          ))) {
        throw new HttpError(409, 'האירוע לא מתקיים היום');
      }
      if (mark.assignmentId != null) {
        // A "שיבוץ מרובה" row: that very assignment, of that member, here.
        const row = await db.collection(collections.assignments).doc(mark.assignmentId).get();
        const rowData = row.data() ?? {};
        if (!row.exists || rowData['eventId'] !== mark.eventId ||
            rowData['teamMemberId'] !== mark.memberId) {
          throw new HttpError(400, 'השיבוץ לא נמצא באירוע');
        }
      } else {
        const assigned = await db.collection(collections.assignments)
          .where('eventId', '==', mark.eventId)
          .where('teamMemberId', '==', mark.memberId)
          .limit(1)
          .get();
        if (assigned.empty) throw new HttpError(400, 'חבר הצוות לא משובץ באירוע');
      }
      if (role === 'checker') {
        const own = await db.collection(collections.assignments)
          .where('eventId', '==', mark.eventId)
          .where('teamMemberId', '==', actor.memberId)
          .limit(1)
          .get();
        if (own.empty) throw new HttpError(403, 'לא שובצת לאירוע הזה');
        if (!isSelfCheckInOpen(eventStretchFromData(eventData), israelWallMinutes(Date.now()))) {
          throw new HttpError(409, 'אפשר לסמן נוכחות רק משעתיים לפני ההתייצבות ועד סיום הצוות המשוער');
        }
      }
      const attendanceActor = {
        id: actor.memberId,
        name: typeof actor.member['name'] === 'string' ? actor.member['name'] : '',
      };
      const docRef = db.collection(collections.eventAttendance)
        .doc(attendanceDocId(mark.eventId, mark.memberId, mark.assignmentId));
      const changed = await db.runTransaction(async (transaction) => {
        const existing = await transaction.get(docRef);
        const next = applyAttendanceMark(
          existing.exists ? (existing.data() ?? {}) : null,
          mark,
          attendanceActor,
          Date.now(),
        );
        if (next == null) return false;
        transaction.set(docRef, next);
        return true;
      });
      return {ok: true, changed};
    }

    case 'attendance.selfMark': {
      // Self check-in (03/12/2026, Omer msg 8581): a member marks only
      // themself as arrived, only at an event they are assigned to, only from
      // two hours before its assembly (06/12/2026) up to its estimated team end (the event's stretch, also
      // for a member with hours of their own), on the Israel clock. No unmark:
      // that stays with attendance.set (admins / "גישה למסך נוכחות").
      const {eventId} = parseSelfMark(payload);
      const eventSnap = await db.collection(collections.events).doc(eventId).get();
      if (!eventSnap.exists) throw new HttpError(400, 'אירוע לא נמצא');
      const eventData = eventSnap.data() ?? {};
      if (eventData['isDeactivated'] === true) {
        throw new HttpError(409, 'האירוע בהמתנה');
      }
      const assigned = await db.collection(collections.assignments)
        .where('eventId', '==', eventId)
        .where('teamMemberId', '==', actor.memberId)
        .limit(1)
        .get();
      if (assigned.empty) throw new HttpError(403, 'לא שובצת לאירוע הזה');
      if (!isSelfCheckInOpen(eventStretchFromData(eventData), israelWallMinutes(Date.now()))) {
        throw new HttpError(409, 'אפשר לסמן הגעה רק משעתיים לפני ההתייצבות ועד סיום הצוות המשוער');
      }
      const selfActor = {
        id: actor.memberId,
        name: typeof actor.member['name'] === 'string' ? actor.member['name'] : '',
      };
      const selfRef = db.collection(collections.eventAttendance)
        .doc(attendanceDocId(eventId, actor.memberId));
      const changed = await db.runTransaction(async (transaction) => {
        const existing = await transaction.get(selfRef);
        const next = applyAttendanceMark(
          existing.exists ? (existing.data() ?? {}) : null,
          {eventId, memberId: actor.memberId, arrived: true},
          selfActor,
          Date.now(),
        );
        if (next == null) return false;
        transaction.set(selfRef, next);
        return true;
      });
      return {ok: true, changed};
    }

    case 'teamMember.updatePasscode': {
      const memberId = requireString(payload['memberId'], 'memberId');
      const passcode = requireString(payload['passcode'], 'passcode');
      const length = Number(payload['length']);
      const currentPasscode = optionalString(payload['currentPasscode']);
      requireSelfOrAdmin(actor, memberId);

      const teamRef = db.collection(collections.teamMembers).doc(memberId);
      const credentialRef = db.collection(collections.privateCredentials).doc(memberId);
      const teamDoc = await teamRef.get();
      if (!teamDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }
      const teamBefore = teamDoc.data() ?? {};
      const credentialDoc = await credentialRef.get();

      if (!actor.isAdmin) {
        const existingHash = credentialDoc.data()?.['passcodeHash'];
        const legacyPasscode = typeof teamBefore['passcode'] === 'string'
          ? teamBefore['passcode']
          : null;
        const hasExistingPasscode = typeof existingHash === 'string' ||
          (typeof legacyPasscode === 'string' && legacyPasscode.length > 0) ||
          teamBefore['passcodeLength'] != null;

        if (hasExistingPasscode) {
          let isCurrentPasscodeValid = false;

          if (typeof existingHash === 'string') {
            isCurrentPasscodeValid = currentPasscode != null &&
              verifyPasscode(currentPasscode, existingHash);
          } else if (typeof legacyPasscode === 'string' &&
              legacyPasscode.length > 0) {
            isCurrentPasscodeValid = currentPasscode === legacyPasscode;
          } else {
            throw new HttpError(
              409,
              'לא ניתן לאמת את קוד הגישה הנוכחי. יש לפנות למנהל/ת',
            );
          }

          if (!isCurrentPasscodeValid) {
            throw new HttpError(403, 'קוד הגישה הנוכחי שגוי');
          }
        }
      }

      await upsertPrivatePasscodeCredential(collections, memberId, passcode, length);

      await teamRef.update({
        passcodeLength: length,
        passcode: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      const teamAfter: Record<string, unknown> = {
        ...teamBefore,
        passcodeLength: length,
      };
      delete teamAfter['passcode'];
      await writeAuditLog(db, collections, actor, operation, 'teamMember', memberId, {length}, {
        before: teamBefore,
        after: teamAfter,
      });
      return {ok: true};
    }

    case 'teamMember.clearPasscode': {
      const memberId = requireString(payload['memberId'], 'memberId');
      requireSelfOrAdmin(actor, memberId);
      const teamRef = db.collection(collections.teamMembers).doc(memberId);
      const teamDoc = await teamRef.get();
      if (!teamDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }
      const teamBefore = teamDoc.data() ?? {};
      // Field-scoped delete, not a whole-document delete: this document may
      // also hold calendarFeedToken, which clearing a passcode must not
      // destroy. set(..., {merge: true}) also succeeds when the member has
      // no credentials document yet.
      await db.collection(collections.privateCredentials).doc(memberId).set({
        passcodeHash: FieldValue.delete(),
        passcodeValue: FieldValue.delete(),
        passcodeLength: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      await teamRef.update({
        passcodeLength: FieldValue.delete(),
        passcode: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      const teamAfter: Record<string, unknown> = {
        ...teamBefore,
      };
      delete teamAfter['passcodeLength'];
      delete teamAfter['passcode'];
      await writeAuditLog(db, collections, actor, operation, 'teamMember', memberId, {}, {
        before: teamBefore,
        after: teamAfter,
      });
      return {ok: true};
    }

    case 'teamMember.ensureCalendarFeedToken': {
      const memberId = requireString(payload['memberId'], 'memberId');
      requireSelfOrAdmin(actor, memberId);

      // calendarFeedToken lives on privateCredentials, not teamMembers:
      // firestore.rules grants every active member read on the whole
      // teamMembers collection, which would let any teammate harvest
      // another member's feed token. privateCredentials is Admin-SDK-only.
      const teamRef = db.collection(collections.teamMembers).doc(memberId);
      const teamDoc = await teamRef.get();
      if (!teamDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }

      const credentialRef = db.collection(collections.privateCredentials).doc(memberId);
      // Transaction prevents two concurrent first-time calls from each
      // minting a different token and racing on the write; without it, the
      // losing caller could be handed a token that never matches what is
      // persisted, and their feed link would 404.
      const {token, minted} = await db.runTransaction(async (transaction) => {
        const credentialDoc = await transaction.get(credentialRef);
        const existing = credentialDoc.data()?.['calendarFeedToken'];
        if (typeof existing === 'string' && existing.length > 0) {
          return {token: existing, minted: false};
        }

        const newToken = generateCalendarFeedToken();
        transaction.set(credentialRef, {
          calendarFeedToken: newToken,
          updatedAt: FieldValue.serverTimestamp(),
        }, {merge: true});
        return {token: newToken, minted: true};
      });

      if (minted) {
        // Audit the mint so there is a record of who was granted feed
        // access (an admin can mint on another member's behalf). Returning
        // an already-existing token changes nothing and is not logged. The
        // token itself is a secret, so it is deliberately absent from the
        // audit payload.
        await writeAuditLog(
          db, collections, actor, operation, 'teamMember', memberId, {}, {},
        );
      }
      return {ok: true, token};
    }

    case 'teamMember.rotateCalendarFeedToken': {
      const memberId = requireString(payload['memberId'], 'memberId');
      requireSelfOrAdmin(actor, memberId);

      // See ensureCalendarFeedToken above: calendarFeedToken lives on
      // privateCredentials, not teamMembers, because teamMembers is
      // readable by every active member per firestore.rules.
      const teamRef = db.collection(collections.teamMembers).doc(memberId);
      const teamDoc = await teamRef.get();
      if (!teamDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }

      const token = generateCalendarFeedToken();
      // set(..., {merge: true}) rather than update(): a member may have no
      // credentials document yet (e.g. one who never set a passcode).
      await db.collection(collections.privateCredentials).doc(memberId).set({
        calendarFeedToken: token,
        updatedAt: FieldValue.serverTimestamp(),
      }, {merge: true});
      // The token itself is a secret, so it is deliberately absent from the
      // audit payload; only the fact of rotation is recorded.
      await writeAuditLog(
        db, collections, actor, operation, 'teamMember', memberId, {}, {},
      );
      return {ok: true, token};
    }

    case 'teamMember.getPasscode': {
      requireAdmin(actor);
      const memberId = requireString(payload['memberId'], 'memberId');
      const teamRef = db.collection(collections.teamMembers).doc(memberId);
      const credentialRef = db.collection(collections.privateCredentials).doc(memberId);
      const [teamDoc, credentialDoc] = await Promise.all([
        teamRef.get(),
        credentialRef.get(),
      ]);

      if (!teamDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }

      const teamData = teamDoc.data() ?? {};
      const credentialData = credentialDoc.data();
      const storedPasscode = getStoredPrivatePasscodeValue(credentialData);
      const storedLength =
        typeof credentialData?.['passcodeLength'] === 'number'
          ? credentialData['passcodeLength']
          : typeof teamData['passcodeLength'] === 'number'
            ? teamData['passcodeLength']
            : storedPasscode?.length ?? 0;

      if (storedPasscode != null) {
        await writeAuditLog(db, collections, actor, operation, 'teamMember', memberId, {
          revealed: true,
          length: storedLength,
        });
        return {
          ok: true,
          passcode: storedPasscode,
          length: storedLength,
        };
      }

      const legacyPasscode = typeof teamData['passcode'] === 'string' &&
          (teamData['passcode'] as string).length > 0
        ? (teamData['passcode'] as string)
        : null;

      if (legacyPasscode != null) {
        const length = typeof teamData['passcodeLength'] === 'number'
          ? teamData['passcodeLength']
          : legacyPasscode.length;
        await upsertPrivatePasscodeCredential(
          collections,
          memberId,
          legacyPasscode,
          length,
          {
            migratedFromLegacyFieldAt: FieldValue.serverTimestamp(),
          },
        );
        await teamRef.update({
          passcode: FieldValue.delete(),
          updatedAt: FieldValue.serverTimestamp(),
        });
        await writeAuditLog(db, collections, actor, operation, 'teamMember', memberId, {
          revealed: true,
          length,
        });
        return {
          ok: true,
          passcode: legacyPasscode,
          length,
        };
      }

      // Test for an actual stored credential rather than mere document
      // existence. clearPasscode now deletes only the passcode fields — the
      // document survives because it also holds calendarFeedToken — so an
      // exists check would report a member with no passcode at all as one
      // whose passcode merely cannot be displayed.
      const hasStoredCredential = credentialData?.['passcodeHash'] != null ||
        credentialData?.['passcodeLength'] != null;
      if (hasStoredCredential || teamData['passcodeLength'] != null) {
        throw new HttpError(
          409,
          'לא ניתן להציג את קוד הגישה הקיים. יש להגדיר קוד חדש',
        );
      }

      throw new HttpError(404, 'לא הוגדר קוד גישה');
    }

    case 'teamMember.delete': {
      requireAdmin(actor);
      const memberId = requireString(payload['memberId'], 'memberId');
      const docRef = db.collection(collections.teamMembers).doc(memberId);
      const existingDoc = await docRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Team member not found');
      }
      const existing = existingDoc.data() ?? {};
      await docRef.delete();
      await db.collection(collections.privateCredentials).doc(memberId).delete().catch(() => undefined);
      await writeAuditLog(db, collections, actor, operation, 'teamMember', memberId, {
        name: existing['name'],
      }, {
        before: existing,
      });
      return {ok: true};
    }

    case 'teamMember.insertBatch': {
      requireAdmin(actor);
      const members = Array.isArray(payload['members']) ? payload['members'] : [];
      const batch = db.batch();
      for (const rawMember of members) {
        const member = rawMember as Record<string, unknown>;
        const memberId = requireString(member['id'], 'member.id');
        const nextMember = {
          ...teamMemberDocFromJson(member),
          passcodeLength: DEFAULT_TEAM_MEMBER_PASSCODE_LENGTH,
        };
        batch.set(
          db.collection(collections.teamMembers).doc(memberId),
          nextMember,
        );
        batch.set(
          db.collection(collections.privateCredentials).doc(memberId),
          {
            passcodeHash: hashPasscode(DEFAULT_TEAM_MEMBER_PASSCODE),
            passcodeValue: DEFAULT_TEAM_MEMBER_PASSCODE,
            passcodeLength: DEFAULT_TEAM_MEMBER_PASSCODE_LENGTH,
            updatedAt: FieldValue.serverTimestamp(),
          },
          {merge: true},
        );
      }
      await batch.commit();
      await writeAuditLog(db, collections, actor, operation, 'teamMemberBatch', actor.memberId, {
        count: members.length,
      });
      return {ok: true};
    }

    case 'constraint.updateStatus': {
      requireAdmin(actor);
      const constraintIdOrMemberId = requireString(payload['teamMemberIdOrConstraintId'], 'teamMemberIdOrConstraintId');
      const constraintIndexValue = payload['constraintIndex'];
      const newStatus = requireString(payload['newStatus'], 'newStatus');
      const note = optionalString(payload['note']);
      const wasAutoRejectedFromCalendar = payload['wasAutoRejectedFromCalendar'] === true;

      if (constraintIndexValue == null) {
        // Scan to locate the member that owns this constraint, then mutate via a transaction
        // so concurrent edits on the same member don't lose updates.
        const teamMembers = await db.collection(collections.teamMembers).get();
        for (const doc of teamMembers.docs) {
          const hasConstraint = Array.isArray(doc.data()['constraints']) &&
            (doc.data()['constraints'] as Array<Record<string, unknown>>)
              .some((c) => c['id'] === constraintIdOrMemberId);
          if (!hasConstraint) continue;
          const memberRef = doc.ref;
          const txResult = await db.runTransaction(async (transaction) => {
            const memberDoc = await transaction.get(memberRef);
            if (!memberDoc.exists) throw new HttpError(404, 'Team member not found');
            const data = memberDoc.data();
            const teamMemberName =
              typeof data?.['name'] === 'string' ? (data['name'] as string) : null;
            const constraints = Array.isArray(data?.['constraints'])
              ? [...(data['constraints'] as Array<Record<string, unknown>>)]
              : [];
            const index = constraints.findIndex((c) => c['id'] === constraintIdOrMemberId);
            if (index < 0) throw new HttpError(404, 'Constraint not found');
            const previousConstraint = constraints[index];
            const updated: Record<string, unknown> = {
              ...constraints[index],
              status: newStatus,
              ...(note != null ? {note} : {}),
              ...(payload['wasAutoRejectedFromCalendar'] != null
                ? {wasAutoRejectedFromCalendar}
                : {}),
            };
            constraints[index] = updated;
            transaction.update(memberRef, {
              constraints,
              updatedAt: FieldValue.serverTimestamp(),
            });
            return {previousConstraint, updated, teamMemberName};
          });
          await writeAuditLog(
            db,
            collections,
            actor,
            operation,
            getConstraintAuditEntityType(txResult.updated),
            constraintIdOrMemberId,
            buildConstraintAuditDetails(doc.id, txResult.teamMemberName, txResult.updated, {
              newStatus,
              semanticAction: getConstraintStatusSemanticAction(
                newStatus,
                wasAutoRejectedFromCalendar,
              ) ?? undefined,
            }),
            {
              before: txResult.previousConstraint,
              after: txResult.updated,
            },
          );
          return {ok: true};
        }
        throw new HttpError(404, 'Constraint not found');
      }

      const teamMemberId = constraintIdOrMemberId;
      const constraintIndex = Number(constraintIndexValue);
      const memberRef = db.collection(collections.teamMembers).doc(teamMemberId);
      // Transaction prevents lost updates when concurrent status updates land on the same member.
      // Note: we re-resolve the constraint by index inside the transaction; if the array shrank
      // between client-side index capture and the write, this surfaces an explicit error rather
      // than mutating the wrong constraint.
      const txResult = await db.runTransaction(async (transaction) => {
        const memberDoc = await transaction.get(memberRef);
        if (!memberDoc.exists) throw new HttpError(404, 'Team member not found');
        const data = memberDoc.data();
        const teamMemberName =
          typeof data?.['name'] === 'string' ? (data['name'] as string) : null;
        const constraints = Array.isArray(data?.['constraints'])
          ? [...(data['constraints'] as Array<Record<string, unknown>>)]
          : [];
        if (constraintIndex < 0 || constraintIndex >= constraints.length) {
          throw new HttpError(400, 'Invalid constraint index');
        }
        const previousConstraint = constraints[constraintIndex];
        const updated: Record<string, unknown> = {
          ...constraints[constraintIndex],
          status: newStatus,
          ...(note != null ? {note} : {}),
          ...(payload['wasAutoRejectedFromCalendar'] != null
            ? {wasAutoRejectedFromCalendar}
            : {}),
        };
        constraints[constraintIndex] = updated;
        transaction.update(memberRef, {
          constraints,
          updatedAt: FieldValue.serverTimestamp(),
        });
        return {previousConstraint, updated, teamMemberName};
      });
      await writeAuditLog(
        db,
        collections,
        actor,
        operation,
        getConstraintAuditEntityType(txResult.updated),
        String(txResult.updated['id']),
        buildConstraintAuditDetails(
          teamMemberId,
          txResult.teamMemberName,
          txResult.updated,
          {
            newStatus,
            semanticAction: getConstraintStatusSemanticAction(
              newStatus,
              wasAutoRejectedFromCalendar,
            ) ?? undefined,
          },
        ),
        {
          before: txResult.previousConstraint,
          after: txResult.updated,
        },
      );
      return {ok: true};
    }

    case 'constraint.add': {
      const teamMemberId = requireString(payload['teamMemberId'], 'teamMemberId');
      requireSelfOrAdmin(actor, teamMemberId);
      const constraint = payload['constraint'] as Record<string, unknown>;
      const memberRef = db.collection(collections.teamMembers).doc(teamMemberId);
      const memberDoc = await memberRef.get();
      if (!memberDoc.exists) throw new HttpError(404, 'Team member not found');
      const teamMemberName =
        typeof memberDoc.data()?.['name'] === 'string'
          ? (memberDoc.data()?.['name'] as string)
          : null;
      await memberRef.update({
        constraints: FieldValue.arrayUnion(constraint),
        updatedAt: FieldValue.serverTimestamp(),
      });
      await writeAuditLog(
        db,
        collections,
        actor,
        operation,
        getConstraintAuditEntityType(constraint),
        requireString(constraint['id'], 'constraint.id'),
        buildConstraintAuditDetails(teamMemberId, teamMemberName, constraint),
        {
          after: constraint,
        },
      );
      return {ok: true};
    }

    case 'constraint.edit': {
      const teamMemberId = requireString(payload['teamMemberId'], 'teamMemberId');
      const constraintId = requireString(payload['constraintId'], 'constraintId');
      requireSelfOrAdmin(actor, teamMemberId);
      const updatedConstraint = payload['constraint'] as Record<string, unknown>;
      const memberRef = db.collection(collections.teamMembers).doc(teamMemberId);
      // Transaction prevents lost updates when multiple constraint edits arrive concurrently
      // (e.g. admin approving several pending requests in one save).
      const txResult = await db.runTransaction(async (transaction) => {
        const memberDoc = await transaction.get(memberRef);
        if (!memberDoc.exists) throw new HttpError(404, 'Team member not found');
        const data = memberDoc.data();
        const teamMemberName =
          typeof data?.['name'] === 'string' ? (data['name'] as string) : null;
        const constraints = Array.isArray(data?.['constraints'])
          ? [...(data['constraints'] as Array<Record<string, unknown>>)]
          : [];
        const index = constraints.findIndex((constraint) => constraint['id'] === constraintId);
        if (index < 0) throw new HttpError(404, 'Constraint not found');
        const previousConstraint = constraints[index];
        constraints[index] = updatedConstraint;
        transaction.update(memberRef, {
          constraints,
          updatedAt: FieldValue.serverTimestamp(),
        });
        return {previousConstraint, teamMemberName};
      });
      await writeAuditLog(
        db,
        collections,
        actor,
        operation,
        getConstraintAuditEntityType(updatedConstraint),
        constraintId,
        buildConstraintAuditDetails(
          teamMemberId,
          txResult.teamMemberName,
          updatedConstraint,
        ),
        {
          before: txResult.previousConstraint,
          after: updatedConstraint,
        },
      );
      return {ok: true};
    }

    case 'constraint.remove': {
      const teamMemberId = requireString(payload['teamMemberId'], 'teamMemberId');
      const constraintId = requireString(payload['constraintId'], 'constraintId');
      requireSelfOrAdmin(actor, teamMemberId);
      const memberRef = db.collection(collections.teamMembers).doc(teamMemberId);
      // Transaction prevents lost updates when concurrent constraint mutations target the same member.
      const txResult = await db.runTransaction(async (transaction) => {
        const memberDoc = await transaction.get(memberRef);
        if (!memberDoc.exists) throw new HttpError(404, 'Team member not found');
        const data = memberDoc.data();
        const teamMemberName =
          typeof data?.['name'] === 'string' ? (data['name'] as string) : null;
        const constraints = Array.isArray(data?.['constraints'])
          ? [...(data['constraints'] as Array<Record<string, unknown>>)]
          : [];
        const removedConstraint =
          constraints.find((constraint) => constraint['id'] === constraintId) ?? null;
        const nextConstraints = constraints.filter((constraint) => constraint['id'] !== constraintId);
        transaction.update(memberRef, {
          constraints: nextConstraints,
          updatedAt: FieldValue.serverTimestamp(),
        });
        return {removedConstraint, teamMemberName};
      });
      await writeAuditLog(
        db,
        collections,
        actor,
        operation,
        getConstraintAuditEntityType(txResult.removedConstraint),
        constraintId,
        buildConstraintAuditDetails(
          teamMemberId,
          txResult.teamMemberName,
          txResult.removedConstraint,
        ),
        {
          before: txResult.removedConstraint,
        },
      );
      return {ok: true};
    }

    case 'event.insert': {
      requireAdmin(actor);
      const event = payload['event'] as Record<string, unknown>;
      const eventId = requireString(event['id'], 'event.id');
      const name = requireString(event['name'], 'event.name');
      const startDate = asCalendarDay(event['startDate'], 'event.startDate');
      const startOfTargetDay = Timestamp.fromDate(startDate);
      const endOfTargetDay = Timestamp.fromDate(addDays(startDate, 1));
      const duplicates = await db
        .collection(collections.events)
        .where('startDate', '>=', startOfTargetDay)
        .where('startDate', '<', endOfTargetDay)
        .get();
      const hasDuplicate = duplicates.docs.some((doc) => {
        const data = doc.data();
        return data['name'] === name;
      });
      if (hasDuplicate) {
        throw new HttpError(400, 'כבר קיים אירוע בשם זה בתאריך זה');
      }
      const nextEvent = eventDocFromJson(event);
      const eventBatch = db.batch();
      eventBatch.create(db.collection(collections.events).doc(eventId), nextEvent);
      markEventCalendarJob(eventBatch, collections, eventId, actor);
      await eventBatch.commit();
      await enqueueEventCalendarJob(environment, eventId, actor);
      await writeAuditLog(db, collections, actor, operation, 'event', eventId, {name}, {
        after: nextEvent,
      });
      await recordShamapChanges(collections, [eventId], actor);
      return {ok: true};
    }

    case 'event.update': {
      const event = payload['event'] as Record<string, unknown>;
      const eventId = requireString(event['id'], 'event.id');
      const eventRef = db.collection(collections.events).doc(eventId);
      const existing = requireUpdatableEvent(await eventRef.get());
      const existingParkingEditorIds = Array.isArray(existing['parkingEditorIds'])
        ? existing['parkingEditorIds'].map((value) => String(value))
        : [];

      if (!actor.isAdmin) {
        if (!existingParkingEditorIds.includes(actor.memberId)) {
          throw new HttpError(403, 'אין הרשאה לעדכן את מיקום החנייה של האירוע');
        }

        const nextParkingLocation = typeof event['parkingLocation'] === 'string'
          ? event['parkingLocation']
          : null;
        const nextUpdatedAt = toTimestamp(event['updatedAt'], 'event.updatedAt');

        await eventRef.update({
          parkingLocation: nextParkingLocation,
          updatedAt: nextUpdatedAt,
        });
        await writeAuditLog(db, collections, actor, operation, 'event', eventId, {
          name: typeof existing['name'] === 'string' ? existing['name'] : undefined,
          parkingLocationUpdated: true,
        }, {
          before: {
            parkingLocation: existing['parkingLocation'] ?? null,
            updatedAt: existing['updatedAt'] ?? null,
          },
          after: {
            parkingLocation: nextParkingLocation,
            updatedAt: nextUpdatedAt,
          },
        });
        return {ok: true};
      }

      const name = requireString(event['name'], 'event.name');
      const startDate = asCalendarDay(event['startDate'], 'event.startDate');
      const startOfTargetDay = Timestamp.fromDate(startDate);
      const endOfTargetDay = Timestamp.fromDate(addDays(startDate, 1));
      const duplicates = await db
        .collection(collections.events)
        .where('startDate', '>=', startOfTargetDay)
        .where('startDate', '<', endOfTargetDay)
        .get();
      const hasDuplicate = duplicates.docs.some((doc) => {
        if (doc.id === eventId) {
          return false;
        }

        const data = doc.data();
        return data['name'] === name;
      });
      if (hasDuplicate) {
        throw new HttpError(400, 'כבר קיים אירוע בשם זה בתאריך זה');
      }
      const nextEvent = eventDocFromJson(event);
      const resolutions = readHoursResolutions(payload['customHoursResolutions']);
      // When the save moves the event in time, every assignment with custom
      // hours must be resolved in the same request (the client asks the admin
      // first); the event and those hours commit together. An assignment that
      // gained hours after the client opened the event is uncovered: 409.
      let stored: Record<string, unknown> = {};
      let resolvedHours: HoursResolution[] = [];
      await db.runTransaction(async (transaction) => {
        stored = requireUpdatableEvent(await transaction.get(eventRef));
        const timesChanged = eventTimesChanged(stored, nextEvent);
        const live = timesChanged
          ? await readEventHoursRowsInTransaction(transaction, collections, eventId)
          : [];
        // Only a member with stored hours or a resolution here can end up with
        // split hours, so only theirs are read.
        const resolvedIds = new Set(resolutions.map((resolution) => resolution.assignmentId));
        const exemptMemberIds = await readExemptMemberIdsInTransaction(
          transaction,
          collections,
          live
            .filter((row) => rowHasHours(row) || resolvedIds.has(row.id))
            .map((row) => row.teamMemberId),
        );
        const plan = planEventHoursResolution({timesChanged, live, resolutions, exemptMemberIds});
        if (!plan.ok) throw hoursResolutionError(plan.reason, resolutions, live);
        resolvedHours = plan.updates;

        transaction.update(eventRef, nextEvent);
        for (const resolution of plan.updates) {
          transaction.update(db.collection(collections.assignments).doc(resolution.assignmentId), {
            customStartAt: resolution.customStartAt,
            customEndAt: resolution.customEndAt,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
        markEventCalendarJob(transaction, collections, eventId, actor);
      });
      await enqueueEventCalendarJob(environment, eventId, actor);
      await writeAuditLog(db, collections, actor, operation, 'event', eventId, {name}, {
        before: stored,
        after: resolvedHours.length === 0
          ? nextEvent
          : {...nextEvent, customHoursResolutionCount: resolvedHours.length},
      });
      await recordShamapChanges(collections, [eventId], actor);
      return {ok: true};
    }

    case 'event.updateSlotAnnotation': {
      if (!actor.isAdmin) {
        throw new HttpError(403, 'אין הרשאה');
      }
      const eventId = requireString(payload['eventId'], 'eventId');
      const key = requireString(payload['key'], 'key');
      const staleKey = optionalString(payload['staleKey']);
      const note = typeof payload['note'] === 'string'
        ? (payload['note'] as string)
        : '';
      const labelIdRaw = payload['labelId'];
      const labelId = typeof labelIdRaw === 'string' && labelIdRaw.length > 0
        ? labelIdRaw
        : null;
      const eventRef = db.collection(collections.events).doc(eventId);
      const existing = await eventRef.get();
      if (!existing.exists) {
        throw new HttpError(404, 'Event not found');
      }
      const clear = note.trim().length === 0 && labelId === null;
      const merge = buildSlotAnnotationMerge(
        key, clear ? null : {note, labelId}, staleKey);
      // Targeted merge-set: no calendar job, no duplicate check — unlike
      // event.update — so a note edit never triggers calendar/Drive work.
      await eventRef.set(merge, {merge: true});
      await writeAuditLog(db, collections, actor, operation, 'event', eventId, {
        key,
        cleared: clear,
      });
      return {ok: true};
    }

    case 'event.delete': {
      requireAdmin(actor);
      const eventId = requireString(payload['eventId'], 'eventId');
      const eventRef = db.collection(collections.events).doc(eventId);
      const [eventDoc, assignmentSnapshot, checklistSnapshot, taskSnapshot] =
        await Promise.all([
          eventRef.get(),
          db.collection(collections.assignments).where('eventId', '==', eventId).get(),
          db.collection(collections.checklistItems).where('eventId', '==', eventId).get(),
          db.collection(collections.tasks).where('eventId', '==', eventId).get(),
        ]);
      if (!eventDoc.exists) {
        throw new HttpError(404, 'Event not found');
      }
      const existingEvent = eventDoc.data() ?? {};
      const existingAssignments = assignmentSnapshot.docs.map((doc) => ({
        id: doc.id,
        data: doc.data() ?? {},
      }));
      const existingChecklistItems = checklistSnapshot.docs.map((doc) => ({
        id: doc.id,
        data: doc.data() ?? {},
      }));

      const teamMemberNameCache = new Map<string, string | null>();
      const readTeamMemberName = async (memberId: string | null): Promise<string | null> => {
        if (memberId == null) {
          return null;
        }

        if (teamMemberNameCache.has(memberId)) {
          return teamMemberNameCache.get(memberId) ?? null;
        }

        const teamMemberData = await readTeamMemberById(db, collections, memberId);
        const teamMemberName = typeof teamMemberData?.['name'] === 'string'
          ? teamMemberData['name'] as string
          : null;
        teamMemberNameCache.set(memberId, teamMemberName);
        return teamMemberName;
      };

      const deletedAssignments = await Promise.all(existingAssignments.map(async (assignment) => {
        const teamMemberId = typeof assignment.data['teamMemberId'] === 'string'
          ? assignment.data['teamMemberId'] as string
          : null;
        const teamMemberName = await readTeamMemberName(teamMemberId);
        return buildAssignmentAuditDetails(assignment.data, {
          id: assignment.id,
          teamMemberName: teamMemberName ?? undefined,
        });
      }));

      const deletedChecklistItems = await Promise.all(existingChecklistItems.map(async (item) => {
        const responsibleId = typeof item.data['responsibleId'] === 'string'
          ? item.data['responsibleId'] as string
          : null;
        const responsibleName = await readTeamMemberName(responsibleId);
        return buildChecklistItemAuditDetails(item.data, {
          id: item.id,
          responsibleName: responsibleName ?? undefined,
        });
      }));
      const deletedTasks = taskSnapshot.docs.map((doc) => ({
        id: doc.id,
        title: doc.data()?.['title'] ?? null,
      }));
      // The שמ"פ feed records the removal while the assignments still exist.
      try {
        await recordShamapChangesForEvent(collections, eventId, actor, true);
      } catch (error) {
        console.error(`[shamap-changes-error] delete eventId=${eventId}:`, error);
      }
      const batch = db.batch();
      // Fence new assignment/checklist writes before the large relation
      // cascade. The Calendar job and deletion marker commit atomically, so a
      // crash at any later point is recoverable by the worker.
      batch.update(eventRef, {
        [EVENT_DELETION_PENDING_FIELD]: true,
        deletionRequestedAt: FieldValue.serverTimestamp(),
      });
      markEventCalendarJob(batch, collections, eventId, actor);
      await batch.commit();
      await enqueueEventCalendarJob(environment, eventId, actor);
      try {
        await finalizePendingEventDeletion(collections, eventId);
      } catch (cleanupError) {
        // The durable event job repeats this cascade before it touches Google.
        // Returning success is correct because the deletion marker and its
        // recovery intent have already committed atomically.
        console.error(
          `[event-delete-error] deferred relation cleanup eventId=${eventId}:`,
          cleanupError,
        );
      }
      await writeAuditLog(db, collections, actor, operation, 'event', eventId, stripUndefined({
        name: existingEvent['name'],
        deletedAssignments:
          deletedAssignments.length > 0 ? deletedAssignments : undefined,
        deletedChecklistItems:
          deletedChecklistItems.length > 0 ? deletedChecklistItems : undefined,
        deletedTasks: deletedTasks.length > 0 ? deletedTasks : undefined,
      }), {
        before: existingEvent,
      });
      return {ok: true};
    }

    case 'event.insertBatch': {
      requireAdmin(actor);
      const events = Array.isArray(payload['events']) ? payload['events'] : [];
      // Validate and serialize the complete import before committing its first
      // chunk, so a malformed later row cannot leave a partial import behind.
      const preparedEvents = events.map((rawEvent) => {
        const event = rawEvent as Record<string, unknown>;
        return {
          eventId: requireString(event['id'], 'event.id'),
          data: eventDocFromJson(event),
        };
      });
      const eventIds = preparedEvents.map((event) => event.eventId);
      // Two writes per event (domain + durable calendar job), kept comfortably
      // below Firestore's 500-operation batch limit.
      for (let start = 0; start < preparedEvents.length; start += 200) {
        const batch = db.batch();
        for (const event of preparedEvents.slice(start, start + 200)) {
          batch.create(
            db.collection(collections.events).doc(event.eventId),
            event.data,
          );
          markEventCalendarJob(batch, collections, event.eventId, actor);
        }
        await batch.commit();
      }
      await Promise.all(eventIds.map((eventId) =>
        enqueueEventCalendarJob(environment, eventId, actor),
      ));
      await writeAuditLog(db, collections, actor, operation, 'eventBatch', actor.memberId, {
        count: events.length,
      });
      await recordShamapChanges(collections, eventIds, actor);
      return {ok: true};
    }

    case 'assignment.insert': {
      requireAdmin(actor);
      const assignment = payload['assignment'] as Record<string, unknown>;
      const assignmentId = requireString(assignment['id'], 'assignment.id');
      const {allowsMultipleAssignments} = await validateAssignmentPayload(
        db,
        collections,
        assignment,
        undefined,
        {bypassAvailability: payload['bypassAvailability'] === true},
      );
      const sentAssignment = assignmentDocFromJson(assignment);
      const eventId = requireString(sentAssignment['eventId'], 'assignment.eventId');
      // Set inside the transaction: without hours it inherits the member's
      // hours in the event, read in the same transaction (see
      // planCreatedAssignmentHours).
      let nextAssignment = sentAssignment;
      await db.runTransaction(async (transaction) => {
        await requireWritableEventInTransaction(transaction, collections, eventId);
        const rows = await readEventHoursRowsInTransaction(transaction, collections, eventId);
        nextAssignment = planCreatedAssignmentHours({
          id: assignmentId,
          doc: sentAssignment,
          rows,
          exempt: allowsMultipleAssignments,
        });
        transaction.create(
          db.collection(collections.assignments).doc(assignmentId),
          nextAssignment,
        );
      });
      await writeAuditLog(db, collections, actor, operation, 'assignment', assignmentId, {}, {
        after: nextAssignment,
      });
      await recordShamapChanges(collections, [eventId], actor);
      return {ok: true};
    }

    case 'assignment.update': {
      requireAdmin(actor);
      const assignment = payload['assignment'] as Record<string, unknown>;
      const assignmentId = requireString(assignment['id'], 'assignment.id');
      const assignmentRef = db.collection(collections.assignments).doc(assignmentId);
      // Read the stored assignment first: an update that keeps its member and
      // event is never re-refused on availability. A missing doc is still
      // refused (404) inside the transaction below.
      const storedSnap = await assignmentRef.get();
      const checkAvailability = shouldCheckAvailability({
        bypassRequested: payload['bypassAvailability'] === true,
        stored: storedSnap.exists ? (storedSnap.data() ?? null) : null,
        next: {
          teamMemberId: requireString(assignment['teamMemberId'], 'assignment.teamMemberId'),
          eventId: requireString(assignment['eventId'], 'assignment.eventId'),
        },
      });
      const {allowsMultipleAssignments} = await validateAssignmentPayload(
        db,
        collections,
        assignment,
        assignmentId,
        {bypassAvailability: !checkAvailability},
      );
      const sentAssignment = assignmentDocFromJson(assignment);
      let nextAssignment = sentAssignment;
      let existing: Record<string, unknown> = {};
      await db.runTransaction(async (transaction) => {
        const current = await transaction.get(assignmentRef);
        if (!current.exists) throw new HttpError(404, 'Assignment not found');
        existing = current.data() ?? {};
        const sourceEventId = requireString(existing['eventId'], 'assignment.eventId');
        const destinationEventId = requireString(
          sentAssignment['eventId'],
          'assignment.eventId',
        );
        for (const eventId of new Set([sourceEventId, destinationEventId])) {
          await requireWritableEventInTransaction(transaction, collections, eventId);
        }
        // An exempt member needs no rows: it never inherits, and its hours
        // are its own.
        const destinationRows = allowsMultipleAssignments
          ? []
          : await readEventHoursRowsInTransaction(transaction, collections, destinationEventId);
        const storedRow = hoursRowFromDoc(assignmentId, existing);
        // An old build's member or event change (no hours keys) never keeps
        // the previous occupant's hours (see settleOccupantChangeHours).
        nextAssignment = settleOccupantChangeHours({
          id: assignmentId,
          doc: sentAssignment,
          stored: storedRow,
          liveBefore: destinationRows,
          exempt: allowsMultipleAssignments,
        });
        // Shared hours: the row after this update (its stored hours, overlaid
        // by the keys the settled doc carries) must match the member's other
        // assignments in its event.
        if (!allowsMultipleAssignments) {
          const after = hoursAfterWrites({
            live: [
              ...destinationRows.filter((row) => row.id !== assignmentId),
              ...(storedRow == null ? [] : [storedRow]),
            ],
            updates: [{id: assignmentId, doc: nextAssignment}],
          });
          if (findSharedHoursViolations(after, new Set(), new Set([assignmentId])).length > 0) {
            throw new HttpError(400, SHARED_HOURS_MESSAGE);
          }
        }
        transaction.update(assignmentRef, nextAssignment);
      });
      await writeAuditLog(db, collections, actor, operation, 'assignment', assignmentId, {}, {
        before: existing,
        after: nextAssignment,
      });
      await recordShamapChanges(
        collections,
        [existing['eventId'], nextAssignment['eventId']].filter(
          (id): id is string => typeof id === 'string'),
        actor,
      );
      return {ok: true};
    }

    case 'assignment.updateMetadata': {
      requireAdmin(actor);
      const assignmentId = requireString(payload['assignmentId'], 'assignmentId');
      const assignmentRef = db.collection(collections.assignments).doc(assignmentId);
      const existingDoc = await assignmentRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Assignment not found');
      }

      const existing = existingDoc.data() ?? {};
      const metadata = await validateAssignmentMetadataPayload(db, collections, payload);
      const updatedAt = Timestamp.now();

      await assignmentRef.update(stripUndefined({
        notes: metadata.notes,
        semanticLabelId: metadata.semanticLabelId,
        alternativePhoneNumber: metadata.alternativePhoneNumber ?? FieldValue.delete(),
        ...(metadata.alternativeContactName === undefined
          ? {}
          : {alternativeContactName: metadata.alternativeContactName ?? FieldValue.delete()}),
        updatedAt,
      }));

      await writeAuditLog(db, collections, actor, operation, 'assignment', assignmentId, {}, {
        before: existing,
        after: stripUndefined({
          ...existing,
          notes: metadata.notes,
          semanticLabelId: metadata.semanticLabelId,
          alternativePhoneNumber: metadata.alternativePhoneNumber,
          ...(metadata.alternativeContactName === undefined
            ? {}
            : {alternativeContactName: metadata.alternativeContactName}),
          updatedAt,
        }),
      });
      return {ok: true};
    }

    case 'assignment.delete': {
      requireAdmin(actor);
      const assignmentId = requireString(payload['assignmentId'], 'assignmentId');
      const assignmentRef = db.collection(collections.assignments).doc(assignmentId);
      const existingDoc = await assignmentRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Assignment not found');
      }
      const existing = existingDoc.data() ?? {};
      await assignmentRef.delete();
      await writeAuditLog(db, collections, actor, operation, 'assignment', assignmentId, {}, {
        before: existing,
      });
      if (typeof existing['eventId'] === 'string') {
        await recordShamapChanges(collections, [existing['eventId']], actor);
      }
      return {ok: true};
    }

    case 'assignment.deleteByEvent': {
      requireAdmin(actor);
      const eventId = requireString(payload['eventId'], 'eventId');
      const eventData = await readEventById(db, collections, eventId);
      const eventName = typeof eventData?.['name'] === 'string'
        ? eventData['name'] as string
        : null;
      const snapshot = await db.collection(collections.assignments).where('eventId', '==', eventId).get();
      const existingAssignments = snapshot.docs.map((doc) => ({
        id: doc.id,
        data: doc.data() ?? {},
      }));
      const batch = db.batch();
      for (const doc of snapshot.docs) {
        batch.delete(doc.ref);
      }
      await batch.commit();
      const batchOperationId = randomUUID();
      await writeAuditLog(db, collections, actor, operation, 'assignmentBatch', eventId, {
        name: eventName ?? undefined,
        deletedCount: snapshot.docs.length,
      }, {}, {
        operationId: batchOperationId,
      });

      const teamMemberNameCache = new Map<string, string | null>();
      for (const assignment of existingAssignments) {
        const teamMemberId = typeof assignment.data['teamMemberId'] === 'string'
          ? assignment.data['teamMemberId'] as string
          : null;
        let teamMemberName: string | null = null;
        if (teamMemberId != null) {
          teamMemberName = teamMemberNameCache.get(teamMemberId) ?? null;
          if (!teamMemberNameCache.has(teamMemberId)) {
            const teamMemberData = await readTeamMemberById(db, collections, teamMemberId);
            teamMemberName = typeof teamMemberData?.['name'] === 'string'
              ? teamMemberData['name'] as string
              : null;
            teamMemberNameCache.set(teamMemberId, teamMemberName);
          }
        }

        await writeAuditLog(
          db,
          collections,
          actor,
          'assignment.delete',
          'assignment',
          assignment.id,
          buildAssignmentAuditDetails(assignment.data, {
            eventName: eventName ?? undefined,
            teamMemberName: teamMemberName ?? undefined,
          }),
          {
            before: assignment.data,
          },
          {
            parentOperationId: batchOperationId,
          },
        );
      }
      await recordShamapChanges(collections, [eventId], actor);
      return {ok: true};
    }

    case 'assignment.deleteByPerson': {
      requireAdmin(actor);
      const teamMemberId = requireString(payload['teamMemberId'], 'teamMemberId');
      const teamMemberData = await readTeamMemberById(db, collections, teamMemberId);
      const teamMemberName = typeof teamMemberData?.['name'] === 'string'
        ? teamMemberData['name'] as string
        : null;
      const snapshot = await db
        .collection(collections.assignments)
        .where('teamMemberId', '==', teamMemberId)
        .get();
      const existingAssignments = snapshot.docs.map((doc) => ({
        id: doc.id,
        data: doc.data() ?? {},
      }));
      const batch = db.batch();
      for (const doc of snapshot.docs) {
        batch.delete(doc.ref);
      }
      await batch.commit();
      const batchOperationId = randomUUID();
      await writeAuditLog(db, collections, actor, operation, 'assignmentBatch', teamMemberId, {
        name: teamMemberName ?? undefined,
        deletedCount: snapshot.docs.length,
      }, {}, {
        operationId: batchOperationId,
      });

      const eventNameCache = new Map<string, string | null>();
      for (const assignment of existingAssignments) {
        const assignmentEventId = typeof assignment.data['eventId'] === 'string'
          ? assignment.data['eventId'] as string
          : null;
        let eventName: string | null = null;
        if (assignmentEventId != null) {
          eventName = eventNameCache.get(assignmentEventId) ?? null;
          if (!eventNameCache.has(assignmentEventId)) {
            const eventDoc = await readEventById(db, collections, assignmentEventId);
            eventName = typeof eventDoc?.['name'] === 'string'
              ? eventDoc['name'] as string
              : null;
            eventNameCache.set(assignmentEventId, eventName);
          }
        }

        await writeAuditLog(
          db,
          collections,
          actor,
          'assignment.delete',
          'assignment',
          assignment.id,
          buildAssignmentAuditDetails(assignment.data, {
            eventName: eventName ?? undefined,
            teamMemberName: teamMemberName ?? undefined,
          }),
          {
            before: assignment.data,
          },
          {
            parentOperationId: batchOperationId,
          },
        );
      }
      await recordShamapChanges(
        collections,
        existingAssignments
          .map((assignment) => assignment.data['eventId'])
          .filter((id): id is string => typeof id === 'string'),
        actor,
      );
      return {ok: true};
    }

    case 'assignment.deleteBatch': {
      requireAdmin(actor);
      const assignmentIds = Array.isArray(payload['assignmentIds']) ? payload['assignmentIds'] : [];
      const assignmentRefs = assignmentIds.map((rawId) =>
        db.collection(collections.assignments).doc(String(rawId)),
      );
      const assignmentDocs = assignmentRefs.length > 0 ? await db.getAll(...assignmentRefs) : [];
      const existingAssignments = assignmentDocs
        .filter((doc) => doc.exists)
        .map((doc) => ({
          id: doc.id,
          data: doc.data() ?? {},
        }));
      const batch = db.batch();
      for (const rawId of assignmentIds) {
        batch.delete(db.collection(collections.assignments).doc(String(rawId)));
      }
      await batch.commit();
      const batchOperationId = randomUUID();
      await writeAuditLog(db, collections, actor, operation, 'assignmentBatch', actor.memberId, {
        deletedCount: existingAssignments.length,
      }, {}, {
        operationId: batchOperationId,
      });

      const teamMemberNameCache = new Map<string, string | null>();
      const eventNameCache = new Map<string, string | null>();
      for (const assignment of existingAssignments) {
        const assignmentEventId = typeof assignment.data['eventId'] === 'string'
          ? assignment.data['eventId'] as string
          : null;
        const assignmentTeamMemberId = typeof assignment.data['teamMemberId'] === 'string'
          ? assignment.data['teamMemberId'] as string
          : null;

        let eventName: string | null = null;
        if (assignmentEventId != null) {
          eventName = eventNameCache.get(assignmentEventId) ?? null;
          if (!eventNameCache.has(assignmentEventId)) {
            const eventDoc = await readEventById(db, collections, assignmentEventId);
            eventName = typeof eventDoc?.['name'] === 'string'
              ? eventDoc['name'] as string
              : null;
            eventNameCache.set(assignmentEventId, eventName);
          }
        }

        let teamMemberName: string | null = null;
        if (assignmentTeamMemberId != null) {
          teamMemberName = teamMemberNameCache.get(assignmentTeamMemberId) ?? null;
          if (!teamMemberNameCache.has(assignmentTeamMemberId)) {
            const teamMemberDoc = await readTeamMemberById(db, collections, assignmentTeamMemberId);
            teamMemberName = typeof teamMemberDoc?.['name'] === 'string'
              ? teamMemberDoc['name'] as string
              : null;
            teamMemberNameCache.set(assignmentTeamMemberId, teamMemberName);
          }
        }

        await writeAuditLog(
          db,
          collections,
          actor,
          'assignment.delete',
          'assignment',
          assignment.id,
          buildAssignmentAuditDetails(assignment.data, {
            eventName: eventName ?? undefined,
            teamMemberName: teamMemberName ?? undefined,
          }),
          {
            before: assignment.data,
          },
          {
            parentOperationId: batchOperationId,
          },
        );
      }
      await recordShamapChanges(
        collections,
        existingAssignments
          .map((assignment) => assignment.data['eventId'])
          .filter((id): id is string => typeof id === 'string'),
        actor,
      );
      return {ok: true};
    }

    case 'assignment.insertBatch': {
      requireAdmin(actor);
      const assignments = Array.isArray(payload['assignments']) ? payload['assignments'] : [];
      const preparedAssignments: Array<{
        assignmentId: string;
        eventId: string;
        data: Record<string, unknown>;
        exempt: boolean;
      }> = [];
      for (const rawAssignment of assignments) {
        const assignment = rawAssignment as Record<string, unknown>;
        const assignmentId = requireString(assignment['id'], 'assignment.id');
        const {allowsMultipleAssignments} = await validateAssignmentPayload(
          db,
          collections,
          assignment,
          undefined,
          {bypassAvailability: payload['bypassAvailability'] === true},
        );
        const data = assignmentDocFromJson(assignment);
        preparedAssignments.push({
          assignmentId,
          eventId: requireString(data['eventId'], 'assignment.eventId'),
          data,
          exempt: allowsMultipleAssignments,
        });
      }
      await db.runTransaction(async (transaction) => {
        const eventIds = new Set(preparedAssignments.map((assignment) => assignment.eventId));
        for (const eventId of eventIds) {
          await requireWritableEventInTransaction(transaction, collections, eventId);
        }
        // Every read precedes the first write. Each item then sees the live
        // assignments of its event plus the batch's earlier items, so it
        // inherits from, and must match, those too (planCreatedAssignmentHours).
        const rowsByEvent = new Map<string, HoursRow[]>();
        for (const eventId of eventIds) {
          rowsByEvent.set(
            eventId,
            await readEventHoursRowsInTransaction(transaction, collections, eventId),
          );
        }
        const settled = preparedAssignments.map((assignment) => {
          const rows = rowsByEvent.get(assignment.eventId) ?? [];
          const data = planCreatedAssignmentHours({
            id: assignment.assignmentId,
            doc: assignment.data,
            rows,
            exempt: assignment.exempt,
          });
          const row = hoursRowFromDoc(assignment.assignmentId, data);
          if (row != null) rows.push(row);
          return {assignmentId: assignment.assignmentId, data};
        });
        for (const assignment of settled) {
          transaction.create(
            db.collection(collections.assignments).doc(assignment.assignmentId),
            assignment.data,
          );
        }
      });
      await writeAuditLog(db, collections, actor, operation, 'assignmentBatch', actor.memberId, {
        count: assignments.length,
      });
      await recordShamapChanges(
        collections, preparedAssignments.map((assignment) => assignment.eventId), actor);
      return {ok: true};
    }

    case 'assignment.saveBatch': {
      requireAdmin(actor);
      const creates = (payload['creates'] as Record<string, unknown>[]) ?? [];
      const updates = (payload['updates'] as Record<string, unknown>[]) ?? [];
      const deletes = (payload['deletes'] as string[]) ?? [];

      // Validate every create/update up-front (reads happen before the batch).
      // skipDuplicateRoleCheck: true -- a live, per-item duplicate query can't
      // see sibling items in this same batch (e.g. a same-role swap looks
      // like a duplicate to each item checked in isolation). The batch-aware
      // equivalent (findBatchDuplicateRoleAssignments) runs below, once all
      // items are known.
      for (const a of creates) {
        requireString(a['id'], 'assignment.id');
        await validateAssignmentPayload(db, collections, a, undefined, {
          bypassAvailability: true,
          skipDuplicateRoleCheck: true,
        });
      }
      for (const a of updates) {
        const id = requireString(a['id'], 'assignment.id');
        await validateAssignmentPayload(db, collections, a, id, {
          bypassAvailability: true,
          skipDuplicateRoleCheck: true,
        });
      }

      const plan = planAssignmentSaveBatch({creates, updates, deletes});

      // Capture "before" state of updated/deleted docs for audit (also used
      // below to find which events updated/deleted docs currently belong to).
      const before = new Map<string, Record<string, unknown>>();
      for (const {id} of plan.updates) {
        const snap = await db.collection(collections.assignments).doc(id).get();
        if (snap.exists) before.set(id, snap.data() ?? {});
      }
      for (const id of plan.deletes) {
        const snap = await db.collection(collections.assignments).doc(id).get();
        if (snap.exists) before.set(id, snap.data() ?? {});
      }

      // Batch-aware duplicate-role check (see skipDuplicateRoleCheck above):
      // gather every event touched by this batch (creates/updates' target
      // event, plus whatever event the updated/deleted docs currently live
      // in), pull the LIVE assignments for exactly those events, and ask
      // findBatchDuplicateRoleAssignments whether the RESULTING per-event
      // occupancy -- after this batch applies -- has any (eventId, roleType,
      // teamMemberId) held more than once.
      const affectedEventIds = new Set<string>();
      for (const {doc} of plan.creates) {
        affectedEventIds.add(requireString(doc['eventId'], 'assignment.eventId'));
      }
      for (const {doc} of plan.updates) {
        affectedEventIds.add(requireString(doc['eventId'], 'assignment.eventId'));
      }
      for (const data of before.values()) {
        // Defensive typeof check (not optionalString/requireString, which
        // throw): this is an incidental read of the pre-existing doc, not
        // the payload being validated, so a malformed legacy doc should
        // never abort the save.
        const eventId = data['eventId'];
        if (typeof eventId === 'string') affectedEventIds.add(eventId);
      }

      const existingForAffectedEvents: Array<{
        id: string;
        eventId: string;
        roleType: string;
        teamMemberId: string;
        // For the shared-hours check below; null when absent (or not a string).
        customStartAt: string | null;
        customEndAt: string | null;
      }> = [];
      const affectedEventIdList = Array.from(affectedEventIds);
      const FIRESTORE_IN_QUERY_LIMIT = 30;
      for (let i = 0; i < affectedEventIdList.length; i += FIRESTORE_IN_QUERY_LIMIT) {
        const chunk = affectedEventIdList.slice(i, i + FIRESTORE_IN_QUERY_LIMIT);
        if (chunk.length === 0) continue;
        const snapshot = await db
          .collection(collections.assignments)
          .where('eventId', 'in', chunk)
          .get();
        for (const doc of snapshot.docs) {
          const data = doc.data();
          const docEventId = data['eventId'];
          const docRoleType = data['roleType'];
          const docTeamMemberId = data['teamMemberId'];
          // Defensive: skip rather than throw on a malformed/legacy doc --
          // this is an incidental read of OTHER live assignments, not the
          // payload being validated, so it should never abort the save.
          if (
            typeof docEventId !== 'string' ||
            typeof docRoleType !== 'string' ||
            typeof docTeamMemberId !== 'string'
          ) {
            continue;
          }
          existingForAffectedEvents.push({
            id: doc.id,
            eventId: docEventId,
            roleType: docRoleType,
            teamMemberId: docTeamMemberId,
            customStartAt:
              typeof data['customStartAt'] === 'string' ? data['customStartAt'] : null,
            customEndAt: typeof data['customEndAt'] === 'string' ? data['customEndAt'] : null,
          });
        }
      }

      // Members with allowMultipleAssignments === true are exempt from the
      // duplicate-role check (see the identical exemption in
      // validateAssignmentPayload above) -- they may legitimately hold the
      // same role twice at the same event. That per-item exemption doesn't
      // reach the batch-aware check below on its own, so it's re-derived
      // here from the authoritative team-member docs (not trusted from the
      // payload) and threaded through explicitly.
      const distinctTeamMemberIds = new Set<string>([
        ...plan.creates.map(({doc}) =>
          requireString(doc['teamMemberId'], 'assignment.teamMemberId'),
        ),
        ...plan.updates.map(({doc}) =>
          requireString(doc['teamMemberId'], 'assignment.teamMemberId'),
        ),
      ]);
      const exemptMemberIds = new Set<string>();
      for (const memberId of distinctTeamMemberIds) {
        const memberData = await readTeamMemberById(db, collections, memberId);
        if (memberData?.['allowMultipleAssignments'] === true) {
          exemptMemberIds.add(memberId);
        }
      }

      const batchDuplicates = findBatchDuplicateRoleAssignments({
        existing: existingForAffectedEvents,
        creates: plan.creates.map(({id, doc}) => ({
          id,
          eventId: requireString(doc['eventId'], 'assignment.eventId'),
          roleType: requireString(doc['roleType'], 'assignment.roleType'),
          teamMemberId: requireString(doc['teamMemberId'], 'assignment.teamMemberId'),
        })),
        updates: plan.updates.map(({id, doc}) => ({
          id,
          eventId: requireString(doc['eventId'], 'assignment.eventId'),
          roleType: requireString(doc['roleType'], 'assignment.roleType'),
          teamMemberId: requireString(doc['teamMemberId'], 'assignment.teamMemberId'),
        })),
        deletes: plan.deletes,
        exemptMemberIds,
      });
      if (batchDuplicates.length > 0) {
        throw new HttpError(400, 'חבר/ת הצוות כבר משובץ/ת לתפקיד זה באירוע');
      }

      // An old build's update (no hours keys) that changes a row's member or
      // event never keeps the previous occupant's hours: it takes the incoming
      // member's hours from their other rows as stored before this batch, so
      // a swap leaves each member their own (see settleOccupantChangeHours).
      // Every later step (the check, the writes, the audit) uses these docs.
      const updatesToWrite = plan.updates.map(({id, doc}) => {
        const storedData = before.get(id);
        return {
          id,
          doc: settleOccupantChangeHours({
            id,
            doc,
            stored: storedData == null ? null : hoursRowFromDoc(id, storedData),
            liveBefore: existingForAffectedEvents,
            exempt: exemptMemberIds.has(
              requireString(doc['teamMemberId'], 'assignment.teamMemberId'),
            ),
          }),
        };
      });

      // Shared hours: after this batch, every assignment of one member in one
      // event carries the same hours. Updates overlay the keys they carry on
      // the stored hours; creates carry theirs explicitly (never inherited).
      // Only groups this batch creates or updates a row in are judged, and the
      // exempt members above (allowMultipleAssignments) are skipped. The
      // groups a batch touches belong to members its creates/updates name, so
      // exemptMemberIds covers them all.
      const hoursViolations = findSharedHoursViolations(
        hoursAfterWrites({
          live: existingForAffectedEvents,
          creates: plan.creates,
          updates: updatesToWrite,
          deletes: plan.deletes,
        }),
        exemptMemberIds,
        new Set([...plan.creates.map(({id}) => id), ...plan.updates.map(({id}) => id)]),
      );
      if (hoursViolations.length > 0) {
        throw new HttpError(400, SHARED_HOURS_MESSAGE);
      }

      // Optional atomic quota restores (see planEventQuotaBumps): read each
      // target event up-front (reads must precede the batch) and compute the
      // effective new count as max(current, requested) so a concurrent quota
      // increase is never clobbered; no-op bumps are dropped.
      const quotaBumps = planEventQuotaBumps(payload['eventQuotaBumps']);
      const quotaBumpWrites: Array<{
        eventId: string;
        roleType: string;
        from: number;
        to: number;
      }> = [];
      for (const bump of quotaBumps) {
        const snap = await db
          .collection(collections.events)
          .doc(bump.eventId)
          .get();
        if (!snap.exists) {
          throw new HttpError(404, 'האירוע של השיבוץ כבר לא קיים');
        }
        const rr = (snap.data()?.['roleRequirements'] ?? {}) as Record<
          string,
          unknown
        >;
        const current =
          typeof rr[bump.roleType] === 'number' ? (rr[bump.roleType] as number) : 0;
        const to = Math.max(current, bump.count);
        if (to !== current) {
          quotaBumpWrites.push({
            eventId: bump.eventId,
            roleType: bump.roleType,
            from: current,
            to,
          });
        }
      }

      // Optional EXACT quota targets (staged set/lower; see planEventQuotaSets):
      // read each target event's live quota, guard concurrency, and diff to
      // writes. A conflict here means a co-admin moved the quota under the
      // client's baseline AND the client did not resolve it -> reject the whole
      // save (nothing is written) so the client re-syncs. Reads precede the batch.
      const quotaSets = planEventQuotaSets(payload['eventQuotaSets']);
      const liveQuotas = new Map<string, number>();
      for (const s of quotaSets) {
        const snap = await db.collection(collections.events).doc(s.eventId).get();
        if (!snap.exists) {
          throw new HttpError(404, 'האירוע של השיבוץ כבר לא קיים');
        }
        const rr = (snap.data()?.['roleRequirements'] ?? {}) as Record<string, unknown>;
        const cur = typeof rr[s.roleType] === 'number' ? (rr[s.roleType] as number) : 0;
        liveQuotas.set(`${s.eventId}_${s.roleType}`, cur);
      }
      const {writes: quotaSetWrites, conflicts: quotaSetConflicts} =
        planEventQuotaSetWrites({sets: quotaSets, liveQuotas});
      if (quotaSetConflicts.length > 0) {
        throw new HttpError(409, 'המכסה של התפקיד שונתה בינתיים — יש לטעון מחדש');
      }

      // One atomic batch (≤500 ops — a meeting is far under).
      const batch = db.batch();
      for (const {id, doc} of plan.creates) {
        batch.create(db.collection(collections.assignments).doc(id), doc);
      }
      for (const {id, doc} of updatesToWrite) {
        batch.update(db.collection(collections.assignments).doc(id), doc);
      }
      for (const id of plan.deletes) {
        batch.delete(db.collection(collections.assignments).doc(id));
      }
      // Restore-to-quota writes ride the SAME batch as the assignment ops, so
      // the quota and the (re-created) assignment commit together or not at all.
      for (const w of quotaBumpWrites) {
        batch.update(db.collection(collections.events).doc(w.eventId), {
          [`roleRequirements.${w.roleType}`]: w.to,
          updatedAt: Timestamp.now(),
        });
      }
      // Exact quota targets ride the SAME batch as the assignment ops (staged
      // lower/set), so the quota and the (reindexed) assignments commit together.
      for (const w of quotaSetWrites) {
        batch.update(db.collection(collections.events).doc(w.eventId), {
          [`roleRequirements.${w.roleType}`]: w.to,
          updatedAt: Timestamp.now(),
        });
      }
      await batch.commit();

      // Audit each op (best-effort, after the atomic commit succeeded).
      for (const {id, doc} of plan.creates) {
        await writeAuditLog(db, collections, actor, 'assignment.insert', 'assignment', id, {}, {
          after: doc,
        });
      }
      for (const {id, doc} of updatesToWrite) {
        await writeAuditLog(db, collections, actor, 'assignment.update', 'assignment', id, {}, {
          before: before.get(id) ?? {},
          after: doc,
        });
      }
      for (const id of plan.deletes) {
        await writeAuditLog(db, collections, actor, 'assignment.delete', 'assignment', id, {}, {
          before: before.get(id) ?? {},
        });
      }
      for (const w of quotaBumpWrites) {
        await writeAuditLog(db, collections, actor, 'event.update', 'event', w.eventId, {
          quotaRestored: true,
          roleType: w.roleType,
        }, {
          before: {[`roleRequirements.${w.roleType}`]: w.from},
          after: {[`roleRequirements.${w.roleType}`]: w.to},
        });
      }
      for (const w of quotaSetWrites) {
        await writeAuditLog(db, collections, actor, 'event.update', 'event', w.eventId, {
          quotaSet: true,
          roleType: w.roleType,
        }, {
          before: {[`roleRequirements.${w.roleType}`]: w.from},
          after: {[`roleRequirements.${w.roleType}`]: w.to},
        });
      }
      await recordShamapChanges(collections, affectedEventIds, actor);

      return {
        ok: true,
        counts: {
          created: plan.creates.length,
          updated: plan.updates.length,
          deleted: plan.deletes.length,
          quotaBumped: quotaBumpWrites.length,
          quotaSet: quotaSetWrites.length,
        },
      };
    }

    case 'utility.clearAllData': {
      requireAdmin(actor);
      if (collections.teamMembers.startsWith('test_') == false) {
        throw new HttpError(403, 'clearAllData is only allowed in test mode');
      }
      const collectionNames = [
        collections.teamMembers,
        collections.events,
        collections.assignments,
        collections.assignmentLabels,
        collections.checklistItems,
        collections.presets,
        collections.tasks,
        collections.calendarSync,
        collections.eventCalendarSync,
        collections.eventCalendarJobs,
        collections.calendarMaintenanceJobs,
        collections.privateCredentials,
        collections.privateSessions,
        collections.privateGoogleCalendarAuth,
      ];
      for (const collectionName of collectionNames) {
        while (true) {
          const snapshot = await db.collection(collectionName).limit(400).get();
          if (snapshot.empty) break;
          if (collectionName === collections.calendarMaintenanceJobs) {
            for (const document of snapshot.docs) {
              await deleteGuestCleanupPartDocuments(document.ref);
            }
          }
          const batch = db.batch();
          for (const doc of snapshot.docs) {
            batch.delete(doc.ref);
          }
          await batch.commit();
        }
      }
      await writeAuditLog(db, collections, actor, operation, 'utility', actor.memberId);
      return {ok: true};
    }

    case 'calendar.saveSyncState': {
      const constraintId = requireString(payload['constraintId'], 'constraintId');
      const teamMemberId = requireString(payload['teamMemberId'], 'teamMemberId');
      requireSelfOrAdmin(actor, teamMemberId);
      await db.collection(collections.calendarSync).doc(constraintId).set({
        calendarEventId: requireString(payload['calendarEventId'], 'calendarEventId'),
        teamMemberId,
        status: requireString(payload['status'], 'status'),
        syncedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
        retryCount: 0,
        errorMessage: null,
      });
      return {ok: true};
    }

    case 'calendar.updateSyncStatus': {
      const constraintId = requireString(payload['constraintId'], 'constraintId');
      const existingDoc = await db.collection(collections.calendarSync).doc(constraintId).get();
      const teamMemberId = requireString(existingDoc.data()?.['teamMemberId'], 'teamMemberId');
      requireSelfOrAdmin(actor, teamMemberId);
      await existingDoc.ref.update(stripUndefined({
        status: requireString(payload['status'], 'status'),
        updatedAt: FieldValue.serverTimestamp(),
        errorMessage: optionalString(payload['errorMessage']),
        retryCount: payload['retryCount'],
      }));
      return {ok: true};
    }

    case 'calendar.removeSyncState': {
      const constraintId = requireString(payload['constraintId'], 'constraintId');
      const existingDoc = await db.collection(collections.calendarSync).doc(constraintId).get();
      const teamMemberId = requireString(existingDoc.data()?.['teamMemberId'], 'teamMemberId');
      requireSelfOrAdmin(actor, teamMemberId);
      await existingDoc.ref.delete();
      return {ok: true};
    }

    case 'calendar.atomicCheckAndSetSyncState': {
      const constraintId = requireString(payload['constraintId'], 'constraintId');
      const teamMemberId = requireString(payload['teamMemberId'], 'teamMemberId');
      requireSelfOrAdmin(actor, teamMemberId);
      const result = await db.runTransaction(async (transaction) => {
        const ref = db.collection(collections.calendarSync).doc(constraintId);
        const snapshot = await transaction.get(ref);
        if (snapshot.exists && snapshot.data()?.['status'] === 'synced') {
          return {
            action: 'update',
            calendarEventId: snapshot.data()?.['calendarEventId'] ?? null,
            teamMemberId: snapshot.data()?.['teamMemberId'] ?? null,
          };
        }
        transaction.set(ref, {
          calendarEventId: '',
          teamMemberId,
          status: 'pending',
          syncedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
          retryCount: 0,
          errorMessage: null,
          reservedBy: Date.now(),
        });
        return {
          action: 'create',
          calendarEventId: null,
          teamMemberId,
        };
      });
      return result as Record<string, unknown>;
    }

    case 'calendar.saveEventSyncState': {
      requireAdmin(actor);
      const eventId = requireString(payload['eventId'], 'eventId');
      await markAndEnqueueEventCalendarJobs(environment, [eventId], actor);
      return {ok: true};
    }

    case 'calendar.removeEventSyncState': {
      requireAdmin(actor);
      const eventId = requireString(payload['eventId'], 'eventId');
      await markAndEnqueueEventCalendarJobs(environment, [eventId], actor);
      return {ok: true};
    }

    case 'checklist.insert': {
      requireAdmin(actor);
      const item = payload['item'] as Record<string, unknown>;
      const itemId = requireString(item['id'], 'item.id');
      const nextItem = checklistItemDocFromJson(item);
      await db.runTransaction(async (transaction) => {
        await requireWritableEventInTransaction(
          transaction,
          collections,
          requireString(nextItem['eventId'], 'checklistItem.eventId'),
        );
        transaction.create(
          db.collection(collections.checklistItems).doc(itemId),
          nextItem,
        );
      });
      await writeAuditLog(db, collections, actor, operation, 'checklistItem', itemId, {
        name: item['name'],
      }, {
        after: nextItem,
      });
      return {ok: true};
    }

    case 'checklist.update': {
      const item = payload['item'] as Record<string, unknown>;
      const itemId = requireString(item['id'], 'item.id');
      const docRef = db.collection(collections.checklistItems).doc(itemId);
      const fallbackNow = new Date().toISOString();
      let existing: Record<string, unknown> = {};
      let nextItem: Record<string, unknown> = {};
      await db.runTransaction(async (transaction) => {
        const current = await transaction.get(docRef);
        if (!current.exists) throw new HttpError(404, 'Checklist item not found');
        existing = current.data() ?? {};
        const isResponsible = existing['responsibleId'] === actor.memberId;
        const ccIds = Array.isArray(existing['ccIds'])
          ? existing['ccIds'].map(String)
          : [];
        if (!actor.isAdmin && !isResponsible && !ccIds.includes(actor.memberId)) {
          throw new HttpError(403, 'אין לך הרשאה לערוך את הפריט');
        }

        const sourceEventId = requireString(
          existing['eventId'],
          'checklistItem.eventId',
        );
        if (actor.isAdmin || isResponsible) {
          nextItem = checklistItemDocFromJson(item);
          const destinationEventId = requireString(
            nextItem['eventId'],
            'checklistItem.eventId',
          );
          for (const eventId of new Set([sourceEventId, destinationEventId])) {
            await requireWritableEventInTransaction(transaction, collections, eventId);
          }
          transaction.update(docRef, nextItem);
          return;
        }

        const statusUpdate = {
          status: item['status'] ?? existing['status'] ?? false,
          statusLastUpdatedAt: toTimestamp(
            item['statusLastUpdatedAt'] ?? fallbackNow,
            'item.statusLastUpdatedAt',
          ),
          updatedAt: toTimestamp(item['updatedAt'] ?? fallbackNow, 'item.updatedAt'),
        };
        nextItem = {...existing, ...statusUpdate};
        await requireWritableEventInTransaction(transaction, collections, sourceEventId);
        transaction.update(docRef, statusUpdate);
      });
      const semanticAction = getChecklistUpdateSemanticAction(existing, nextItem);
      await writeAuditLog(db, collections, actor, operation, 'checklistItem', itemId, stripUndefined({
        name: item['name'] ?? existing['name'],
        semanticAction,
      }), {
        before: existing,
        after: nextItem,
      });
      return {ok: true};
    }

    case 'checklist.delete': {
      requireAdmin(actor);
      const itemId = requireString(payload['itemId'], 'itemId');
      const docRef = db.collection(collections.checklistItems).doc(itemId);
      const existingDoc = await docRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Checklist item not found');
      }
      const existing = existingDoc.data() ?? {};
      await docRef.delete();
      await writeAuditLog(db, collections, actor, operation, 'checklistItem', itemId, {
        name: existing['name'],
      }, {
        before: existing,
      });
      return {ok: true};
    }

    case 'checklist.deleteByEvent': {
      requireAdmin(actor);
      const eventId = requireString(payload['eventId'], 'eventId');
      const snapshot = await db.collection(collections.checklistItems).where('eventId', '==', eventId).get();
      const batch = db.batch();
      for (const doc of snapshot.docs) {
        batch.delete(doc.ref);
      }
      await batch.commit();
      await writeAuditLog(db, collections, actor, operation, 'checklistItemBatch', eventId, {
        deletedCount: snapshot.docs.length,
      });
      return {ok: true};
    }

    case 'checklist.addNote': {
      const checklistItemId = requireString(payload['checklistItemId'], 'checklistItemId');
      const noteData = payload['noteData'] as Record<string, unknown>;
      const docRef = db.collection(collections.checklistItems).doc(checklistItemId);
      const existingDoc = await docRef.get();
      if (!existingDoc.exists) throw new HttpError(404, 'Checklist item not found');
      const existing = existingDoc.data() ?? {};
      const isResponsible = existing['responsibleId'] === actor.memberId;
      const ccIds = Array.isArray(existing['ccIds']) ? existing['ccIds'].map(String) : [];
      if (!actor.isAdmin && !isResponsible && !ccIds.includes(actor.memberId)) {
        throw new HttpError(403, 'אין לך הרשאה להוסיף הערה לפריט');
      }
      const firestoreNote = checklistNotesToFirestore([noteData])[0];
      await docRef.update({
        notes: FieldValue.arrayUnion(firestoreNote),
        updatedAt: FieldValue.serverTimestamp(),
      });
      await writeAuditLog(
        db,
        collections,
        actor,
        operation,
        'checklistNote',
        String(firestoreNote['id'] ?? checklistItemId),
        {
          checklistItemId,
          checklistItemName: existing['name'],
        },
        {
          after: firestoreNote,
        },
      );
      return {ok: true};
    }

    case 'stage.insert': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const input = requireStagePayload(payload['stage']);
      const eventId = stageEventId(input);
      const now = Timestamp.now();
      const stage: StageDoc = await db.runTransaction(async (transaction) => {
        const eventDays = await readWritableEventDaysInTransaction(
          transaction,
          collections,
          eventId,
        );
        const next = buildNewStage(input, {now, actor: taskActor}, eventDays);
        transaction.create(db.collection(collections.stages).doc(next.id), next);
        return next;
      });
      await writeAuditLog(
        db, collections, actor, operation, 'stage', stage.id,
        stageAuditDetails(stage),
        {after: stage},
      );
      return {ok: true};
    }

    case 'stage.update': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const input = requireStagePayload(payload['stage']);
      const stageId = requireString(input['id'], 'stage.id');
      const docRef = db.collection(collections.stages).doc(stageId);
      const now = Timestamp.now();
      const {before, after} = await db.runTransaction(async (transaction) => {
        const snapshot = await transaction.get(docRef);
        if (!snapshot.exists) throw new HttpError(404, 'השלב לא נמצא');
        const existing = stageFromStored(stageId, snapshot.data() ?? {});
        const eventDays = await readWritableEventDaysInTransaction(
          transaction,
          collections,
          existing.eventId,
        );
        const next = applyStageEdit(existing, input, {now, actor: taskActor}, eventDays);
        transaction.set(docRef, next);
        return {before: existing, after: next};
      });
      await writeAuditLog(
        db, collections, actor, operation, 'stage', stageId,
        stageAuditDetails(after),
        {before, after},
      );
      return {ok: true};
    }

    case 'stage.setHidden': {
      // A manager hides a stage with all its tasks, or shows it again. The
      // tasks are not touched: one hidden on its own stays hidden.
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const stageId = requireString(payload['stageId'], 'stageId');
      const isHidden = requireBooleanField(payload['isHidden'], 'isHidden');
      const docRef = db.collection(collections.stages).doc(stageId);
      const now = Timestamp.now();
      const {before, after} = await db.runTransaction(async (transaction) => {
        const snapshot = await transaction.get(docRef);
        if (!snapshot.exists) throw new HttpError(404, 'השלב לא נמצא');
        const existing = stageFromStored(stageId, snapshot.data() ?? {});
        const next = applySetStageHidden(existing, isHidden, {now});
        transaction.set(docRef, next);
        return {before: existing, after: next};
      });
      await writeAuditLog(
        db, collections, actor, operation, 'stage', stageId,
        stageAuditDetails(after, {isHidden}),
        {before, after},
      );
      return {ok: true};
    }

    case 'stage.delete': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const stageId = requireString(payload['stageId'], 'stageId');
      const docRef = db.collection(collections.stages).doc(stageId);
      const {existing, taskCount} = await db.runTransaction(async (transaction) => {
        const snapshot = await transaction.get(docRef);
        if (!snapshot.exists) throw new HttpError(404, 'השלב לא נמצא');
        const stage = stageFromStored(stageId, snapshot.data() ?? {});
        const tasks = await transaction.get(
          db.collection(collections.tasks).where('stageId', '==', stageId),
        );
        // A stage holds tens of tasks, well under a transaction's 500 writes.
        for (const task of tasks.docs) transaction.delete(task.ref);
        transaction.delete(docRef);
        return {existing: stage, taskCount: tasks.size};
      });
      await writeAuditLog(
        db, collections, actor, operation, 'stage', stageId,
        stageAuditDetails(existing, {taskCount}),
        {before: existing},
      );
      return {ok: true};
    }

    case 'stage.deleteAll': {
      // Wipes an event's whole דו יומי plan: every stage and every task.
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const eventId = requireString(payload['eventId'], 'eventId');
      const counts = await db.runTransaction(async (transaction) => {
        await requireWritableEventInTransaction(transaction, collections, eventId);
        const [stageDocs, taskDocs] = await Promise.all([
          transaction.get(db.collection(collections.stages).where('eventId', '==', eventId)),
          transaction.get(db.collection(collections.tasks).where('eventId', '==', eventId)),
        ]);
        for (const task of taskDocs.docs) transaction.delete(task.ref);
        for (const stage of stageDocs.docs) transaction.delete(stage.ref);
        return {stageCount: stageDocs.size, taskCount: taskDocs.size};
      });
      await writeAuditLog(db, collections, actor, operation, 'event', eventId, counts);
      return {ok: true, ...counts};
    }

    case 'stage.import': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const eventId = importEventId(payload);
      const now = Timestamp.now();
      const {built, replayed} = await db.runTransaction(async (transaction) => {
        const eventDays = await readWritableEventDaysInTransaction(
          transaction,
          collections,
          eventId,
        );
        const next = buildStageImport(payload, {now, actor: taskActor}, eventDays);
        const existing = await transaction.get(
          db.collection(collections.stages).where('eventId', '==', eventId).limit(1),
        );
        if (!existing.empty) {
          // The client retries a request that timed out. If this import's own
          // first stage is already there, the first attempt went through.
          const own = await transaction.get(
            db.collection(collections.stages).doc(next.stages[0].id),
          );
          if (own.exists && own.data()?.['eventId'] === eventId) {
            return {built: next, replayed: true};
          }
          throw new HttpError(409, 'לאירוע כבר יש שלבים. ייבוא אפשרי רק לאירוע ללא שלבים.');
        }
        await requireTaskAssigneesInTransaction(
          transaction,
          collections,
          [...new Set(next.tasks.flatMap((task) => task.assigneeIds))],
        );
        for (const stage of next.stages) {
          transaction.create(db.collection(collections.stages).doc(stage.id), stage);
        }
        for (const task of next.tasks) {
          transaction.create(db.collection(collections.tasks).doc(task.id), task);
        }
        return {built: next, replayed: false};
      });
      if (!replayed) {
        await writeAuditLog(
          db, collections, actor, operation, 'event', eventId,
          {stageCount: built.stages.length, taskCount: built.tasks.length},
        );
      }
      return {ok: true, stageCount: built.stages.length, taskCount: built.tasks.length};
    }

    case 'stage.duplicate': {
      // A copy of one stage with all its tasks, in the same event: all or nothing.
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const eventId = stageEventId(requireStagePayload(payload['stage']));
      const now = Timestamp.now();
      const {built, replayed} = await db.runTransaction(async (transaction) => {
        const eventDays = await readWritableEventDaysInTransaction(
          transaction,
          collections,
          eventId,
        );
        const next = buildStageDuplicate(payload, {now, actor: taskActor}, eventDays);
        await requireStageOfEventInTransaction(
          transaction,
          collections,
          next.sourceStageId,
          eventId,
        );
        // The client retries a request that timed out. If the copy is already
        // there, the first attempt went through.
        const own = await transaction.get(
          db.collection(collections.stages).doc(next.stage.id),
        );
        if (own.exists && own.data()?.['eventId'] === eventId) {
          return {built: next, replayed: true};
        }
        await requireTaskAssigneesInTransaction(
          transaction,
          collections,
          [...new Set(next.tasks.flatMap((task) => task.assigneeIds))],
        );
        transaction.create(db.collection(collections.stages).doc(next.stage.id), next.stage);
        for (const task of next.tasks) {
          transaction.create(db.collection(collections.tasks).doc(task.id), task);
        }
        return {built: next, replayed: false};
      });
      if (!replayed) {
        await writeAuditLog(
          db, collections, actor, operation, 'stage', built.stage.id,
          stageAuditDetails(built.stage, {
            sourceStageId: built.sourceStageId,
            taskCount: built.tasks.length,
          }),
          {after: built.stage},
        );
      }
      return {ok: true, taskCount: built.tasks.length};
    }

    case 'stage.sync': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const eventId = syncEventId(payload);
      const now = Timestamp.now();
      const built = await db.runTransaction(async (transaction) => {
        const eventDays = await readWritableEventDaysInTransaction(
          transaction,
          collections,
          eventId,
        );
        const [stageDocs, taskDocs] = await Promise.all([
          transaction.get(db.collection(collections.stages).where('eventId', '==', eventId)),
          transaction.get(db.collection(collections.tasks).where('eventId', '==', eventId)),
        ]);
        const next = buildStageSync(
          payload,
          {now, actor: taskActor},
          eventDays,
          stageDocs.docs.map((doc) => stageFromStored(doc.id, doc.data())),
          taskDocs.docs.map((doc) => taskFromStored(doc.id, doc.data())),
        );
        await requireTaskAssigneesInTransaction(transaction, collections, next.newAssigneeIds);
        for (const stage of next.stageWrites) {
          transaction.set(db.collection(collections.stages).doc(stage.id), stage);
        }
        for (const task of next.taskWrites) {
          transaction.set(db.collection(collections.tasks).doc(task.id), task);
        }
        for (const id of next.taskDeletes) {
          transaction.delete(db.collection(collections.tasks).doc(id));
        }
        for (const id of next.stageDeletes) {
          transaction.delete(db.collection(collections.stages).doc(id));
        }
        return next;
      });
      const counts = {
        stageWrites: built.stageWrites.length,
        stageDeletes: built.stageDeletes.length,
        taskWrites: built.taskWrites.length,
        taskDeletes: built.taskDeletes.length,
      };
      await writeAuditLog(db, collections, actor, operation, 'event', eventId, counts);
      return {ok: true, ...counts};
    }

    case 'task.insert': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const next = buildNewTask(requireTaskPayload(payload['task']), {
        now: Timestamp.now(),
        actor: taskActor,
      });
      await db.runTransaction(async (transaction) => {
        await requireWritableEventInTransaction(transaction, collections, next.eventId);
        await requireStageOfEventInTransaction(
          transaction,
          collections,
          next.stageId,
          next.eventId,
        );
        await requireTaskAssigneesInTransaction(
          transaction,
          collections,
          next.assigneeIds,
        );
        transaction.create(db.collection(collections.tasks).doc(next.id), next);
      });
      await writeAuditLog(
        db, collections, actor, operation, 'task', next.id,
        taskAuditDetails(next),
        {after: next},
      );
      return {ok: true};
    }

    case 'task.update': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const input = requireTaskPayload(payload['task']);
      const taskId = requireString(input['id'], 'task.id');
      const now = Timestamp.now();
      const {before, after} = await mutateTaskInTransaction(
        collections,
        taskId,
        // The editing screen moves a task to another stage of its event; the
        // new stage is checked here, as on insert.
        (existing) => applyTaskEdit(
          existing,
          input,
          {now, actor: taskActor},
          {allowStageMove: true, applyHidden: true},
        ),
        async (transaction, existing, next) => {
          await requireWritableEventInTransaction(transaction, collections, next.eventId);
          if (next.stageId !== existing.stageId) {
            await requireStageOfEventInTransaction(
              transaction,
              collections,
              next.stageId,
              next.eventId,
            );
          }
          // Only newly added assignees are checked, so a task that still lists a
          // since-deleted member stays editable.
          await requireTaskAssigneesInTransaction(
            transaction,
            collections,
            next.assigneeIds.filter((id) => !existing.assigneeIds.includes(id)),
          );
        },
      );
      await writeAuditLog(
        db, collections, actor, operation, 'task', taskId,
        taskAuditDetails(after),
        {before, after},
      );
      return {ok: true};
    }

    case 'task.reorder': {
      // The editing screen's drag among a stage's tasks that share a time:
      // the stage's tasks in their new order, numbered in one transaction.
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const eventId = requireString(payload['eventId'], 'eventId');
      const stageId = requireString(payload['stageId'], 'stageId');
      const orderedIds = parseReorderIds(payload['taskIds']);
      const now = Timestamp.now();
      const changed = await db.runTransaction(async (transaction) => {
        await requireWritableEventInTransaction(transaction, collections, eventId);
        await requireStageOfEventInTransaction(transaction, collections, stageId, eventId);
        const snapshot = await transaction.get(
          db.collection(collections.tasks).where('stageId', '==', stageId),
        );
        const stageTasks = snapshot.docs.map((doc) => taskFromStored(doc.id, doc.data()));
        const next = planTaskReorder(stageTasks, orderedIds, now);
        for (const task of next) {
          transaction.update(db.collection(collections.tasks).doc(task.id), {
            order: task.order,
            updatedAt: task.updatedAt,
          });
        }
        return next.length;
      });
      await writeAuditLog(
        db, collections, actor, operation, 'stage', stageId,
        {eventId, taskIds: orderedIds, changed},
      );
      return {ok: true, changed};
    }

    case 'task.delete': {
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const taskId = requireString(payload['taskId'], 'taskId');
      const docRef = db.collection(collections.tasks).doc(taskId);
      const existingDoc = await docRef.get();
      if (!existingDoc.exists) throw new HttpError(404, 'המשימה לא נמצאה');
      const existing = taskFromStored(taskId, existingDoc.data() ?? {});
      await docRef.delete();
      await writeAuditLog(
        db, collections, actor, operation, 'task', taskId,
        taskAuditDetails(existing),
        {before: existing},
      );
      return {ok: true};
    }

    case 'task.setSubtaskDone': {
      const taskActor = taskActorFrom(actor);
      const taskId = requireString(payload['taskId'], 'taskId');
      const subtaskId = requireString(payload['subtaskId'], 'subtaskId');
      const isDone = requireBooleanField(payload['isDone'], 'isDone');
      const now = Timestamp.now();
      const {before, after} = await mutateTaskInTransaction(
        collections,
        taskId,
        (existing) => {
          requireTaskParticipant(existing, taskActor);
          return applySubtaskToggle(existing, subtaskId, isDone, {now, actor: taskActor});
        },
      );
      await writeAuditLog(db, collections, actor, operation, 'task', taskId, taskAuditDetails(after, {
        subtaskTitle:
          after.subtasks.find((subtask) => subtask.id === subtaskId)?.title ?? null,
        isDone,
      }), {
        before,
        after,
      });
      return {ok: true};
    }

    case 'task.setComplete': {
      const taskActor = taskActorFrom(actor);
      const taskId = requireString(payload['taskId'], 'taskId');
      const isComplete = requireBooleanField(payload['isComplete'], 'isComplete');
      const now = Timestamp.now();
      const {before, after} = await mutateTaskInTransaction(
        collections,
        taskId,
        (existing) => {
          requireTaskParticipant(existing, taskActor);
          return applySetComplete(existing, isComplete, {now, actor: taskActor});
        },
      );
      await writeAuditLog(db, collections, actor, operation, 'task', taskId, taskAuditDetails(after, {
        isComplete,
      }), {
        before,
        after,
      });
      return {ok: true};
    }

    case 'task.setHidden': {
      // A manager hides a task from team members, or shows it again.
      const taskActor = taskActorFrom(actor);
      requireTaskManager(taskActor);
      const taskId = requireString(payload['taskId'], 'taskId');
      const isHidden = requireBooleanField(payload['isHidden'], 'isHidden');
      const now = Timestamp.now();
      const {before, after} = await mutateTaskInTransaction(
        collections,
        taskId,
        (existing) => applySetHidden(existing, isHidden, {now, actor: taskActor}),
      );
      await writeAuditLog(db, collections, actor, operation, 'task', taskId, taskAuditDetails(after, {
        isHidden,
      }), {
        before,
        after,
      });
      return {ok: true};
    }

    case 'task.setAssigneeUpdate': {
      const taskActor = taskActorFrom(actor);
      const taskId = requireString(payload['taskId'], 'taskId');
      const text = payload['text'];
      if (typeof text !== 'string') {
        throw new HttpError(400, 'Missing or invalid text');
      }
      const now = Timestamp.now();
      const {before, after} = await mutateTaskInTransaction(
        collections,
        taskId,
        (existing) => {
          requireTaskParticipant(existing, taskActor);
          return applyAssigneeUpdate(existing, text, {now, actor: taskActor});
        },
      );
      // The saved text goes into the log entry itself: the task keeps only the
      // latest note, so the audit log is the history.
      await writeAuditLog(db, collections, actor, operation, 'task', taskId, taskAuditDetails(after, {
        assigneeUpdate: after.assigneeUpdate,
      }), {
        before,
        after,
      });
      return {ok: true};
    }

    case 'preset.insert': {
      requireAdmin(actor);
      const preset = payload['preset'] as Record<string, unknown>;
      const presetId = requireString(preset['id'], 'preset.id');
      const nextPreset = presetDocFromJson(preset);
      await db.collection(collections.presets).doc(presetId).set(nextPreset);
      await writeAuditLog(db, collections, actor, operation, 'preset', presetId, {
        name: preset['name'],
      }, {
        after: nextPreset,
      });
      return {ok: true};
    }

    case 'preset.update': {
      requireAdmin(actor);
      const preset = payload['preset'] as Record<string, unknown>;
      const presetId = requireString(preset['id'], 'preset.id');
      const presetRef = db.collection(collections.presets).doc(presetId);
      const existingDoc = await presetRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Preset not found');
      }
      const existing = existingDoc.data() ?? {};
      const nextPreset = presetDocFromJson(preset);
      await presetRef.update(nextPreset);
      await writeAuditLog(db, collections, actor, operation, 'preset', presetId, {
        name: preset['name'],
      }, {
        before: existing,
        after: nextPreset,
      });
      return {ok: true};
    }

    case 'preset.delete': {
      requireAdmin(actor);
      const presetId = requireString(payload['presetId'], 'presetId');
      const presetRef = db.collection(collections.presets).doc(presetId);
      const existingDoc = await presetRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Preset not found');
      }
      const existing = existingDoc.data() ?? {};
      await presetRef.delete();
      await writeAuditLog(db, collections, actor, operation, 'preset', presetId, {
        name: existing['name'],
      }, {
        before: existing,
      });
      return {ok: true};
    }

    case 'preset.loadIntoEvent': {
      requireAdmin(actor);
      const presetId = requireString(payload['presetId'], 'presetId');
      const eventId = requireString(payload['eventId'], 'eventId');
      const creatorAdminId = requireString(payload['creatorAdminId'], 'creatorAdminId');
      const presetDoc = await db.collection(collections.presets).doc(presetId).get();
      if (!presetDoc.exists) throw new HttpError(404, 'Preset not found');
      const preset = presetDoc.data() ?? {};
      const items = Array.isArray(preset['items']) ? preset['items'] : [];
      const now = new Date().toISOString();
      await db.runTransaction(async (transaction) => {
        await requireWritableEventInTransaction(transaction, collections, eventId);
        for (const rawItem of items) {
          const item = rawItem as Record<string, unknown>;
          const checklistItemId = randomUUID();
          const notes = typeof item['adminNote'] === 'string' &&
              item['adminNote'].trim().length > 0
            ? [
                {
                  id: randomUUID(),
                  content: item['adminNote'],
                  createdAt: Timestamp.fromDate(new Date(now)),
                  createdByTeamMemberId: creatorAdminId,
                  createdByTeamMemberName: null,
                  authorRole: 'מנהל',
                },
              ]
            : [];
          transaction.create(db.collection(collections.checklistItems).doc(checklistItemId), {
            eventId,
            name: item['name'],
            responsibleId: item['responsibleId'],
            ccIds: Array.isArray(item['ccIds']) ? item['ccIds'] : [],
            notes,
            status: false,
            createdAt: Timestamp.fromDate(new Date(now)),
            updatedAt: Timestamp.fromDate(new Date(now)),
            statusLastUpdatedAt: Timestamp.fromDate(new Date(now)),
            createdByAdminId: creatorAdminId,
          });
        }
      });
      await writeAuditLog(db, collections, actor, operation, 'preset', presetId, {
        eventId,
        count: items.length,
      });
      return {ok: true};
    }

    case 'assignmentLabel.insert': {
      requireAdmin(actor);
      const label = payload['label'] as Record<string, unknown>;
      const labelId = requireString(label['id'], 'label.id');
      const nextLabel = assignmentLabelDocFromJson(label);
      await db.collection(collections.assignmentLabels).doc(labelId).set(nextLabel);
      await writeAuditLog(db, collections, actor, operation, 'assignmentLabel', labelId, {
        name: label['hebrewName'],
      }, {
        after: nextLabel,
      });
      return {ok: true};
    }

    case 'assignmentLabel.update': {
      requireAdmin(actor);
      const label = payload['label'] as Record<string, unknown>;
      const labelId = requireString(label['id'], 'label.id');
      const labelRef = db.collection(collections.assignmentLabels).doc(labelId);
      const existingDoc = await labelRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Assignment label not found');
      }
      const existing = existingDoc.data() ?? {};
      const nextLabel = assignmentLabelDocFromJson(label);
      await labelRef.update(nextLabel);
      await writeAuditLog(db, collections, actor, operation, 'assignmentLabel', labelId, {
        name: label['hebrewName'],
      }, {
        before: existing,
        after: nextLabel,
      });
      return {ok: true};
    }

    case 'assignmentLabel.archive':
    case 'assignmentLabel.restore': {
      requireAdmin(actor);
      const labelId = requireString(payload['labelId'], 'labelId');
      const labelRef = db.collection(collections.assignmentLabels).doc(labelId);
      const existingDoc = await labelRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Assignment label not found');
      }
      const existing = existingDoc.data() ?? {};
      const nextLabel = {
        ...existing,
        isActive: operation === 'assignmentLabel.restore',
        updatedAt: FieldValue.serverTimestamp(),
      };
      await labelRef.update({
        isActive: operation === 'assignmentLabel.restore',
        updatedAt: FieldValue.serverTimestamp(),
      });
      await writeAuditLog(db, collections, actor, operation, 'assignmentLabel', labelId, {
        name: existing['hebrewName'],
      }, {
        before: existing,
        after: nextLabel,
      });
      return {ok: true};
    }

    case 'assignmentLabel.delete': {
      requireAdmin(actor);
      const labelId = requireString(payload['labelId'], 'labelId');
      const labelRef = db.collection(collections.assignmentLabels).doc(labelId);
      const existingDoc = await labelRef.get();
      if (!existingDoc.exists) {
        throw new HttpError(404, 'Assignment label not found');
      }
      const existing = existingDoc.data() ?? {};

      const assignmentsSnapshot = await db
        .collection(collections.assignments)
        .where('semanticLabelId', '==', labelId)
        .get();

      const assignmentDocs = assignmentsSnapshot.docs;
      const chunkSize = 400;
      for (let index = 0; index < assignmentDocs.length; index += chunkSize) {
        const batch = db.batch();
        for (const assignmentDoc of assignmentDocs.slice(index, index + chunkSize)) {
          batch.update(assignmentDoc.ref, {
            semanticLabelId: null,
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
        await batch.commit();
      }
      await labelRef.delete();

      await writeAuditLog(db, collections, actor, operation, 'assignmentLabel', labelId, {
        name: existing['hebrewName'],
        clearedAssignmentsCount: assignmentDocs.length,
      }, {
        before: existing,
      });
      return {ok: true};
    }

    case 'assignmentLabel.reorder': {
      requireAdmin(actor);
      const labelIdToSortOrder = payload['labelIdToSortOrder'] as Record<string, unknown>;
      const entries = Object.entries(labelIdToSortOrder);
      const batch = db.batch();
      for (const [labelId, sortOrder] of entries) {
        if (typeof sortOrder !== 'number' || !Number.isFinite(sortOrder)) {
          throw new Error(`Missing or invalid labelIdToSortOrder.${labelId}`);
        }
        batch.update(db.collection(collections.assignmentLabels).doc(labelId), {
          sortOrder,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
      await writeAuditLog(db, collections, actor, operation, 'assignmentLabel', actor.memberId, {
        count: entries.length,
      });
      return {ok: true};
    }

    case 'role.insert':
    case 'role.update':
    case 'role.archive':
    case 'role.restore':
    case 'role.delete':
    case 'role.reorder':
    case 'role.seed': {
      requireAdmin(actor);
      const listsRef = db.collection('utilities').doc('Lists');
      const listsData = await getUtilitiesListsDoc();
      const previousRoles = getRolesArray(listsData);
      let roles = getRolesArray(listsData);
      let auditEntityId = actor.memberId;
      let auditEntityType = 'role';
      let auditDetails: Record<string, unknown> = {
        count: roles.length,
      };
      let auditBefore: Record<string, unknown> | null = null;
      let auditAfter: Record<string, unknown> | null = null;

      if (operation === 'role.insert') {
        const role = payload['role'] as Record<string, unknown>;
        const roleId = requireString(role['id'], 'role.id');
        auditEntityId = roleId;
        auditDetails = {
          count: roles.length + 1,
          name: role['hebrewName'],
        };
        auditAfter = role;
        roles = [...roles, role];
      } else if (operation === 'role.update') {
        const role = payload['role'] as Record<string, unknown>;
        const roleId = requireString(role['id'], 'role.id');
        auditEntityId = roleId;
        auditBefore = roles.find((item) => item['id'] === roleId) ?? null;
        auditAfter = role;
        auditDetails = {
          count: roles.length,
          name: role['hebrewName'],
        };
        roles = roles.map((item) => (item['id'] === roleId ? role : item));
      } else if (operation === 'role.archive' || operation === 'role.restore') {
        const roleId = requireString(payload['roleId'], 'roleId');
        auditEntityId = roleId;
        auditBefore = roles.find((item) => item['id'] === roleId) ?? null;
        roles = roles.map((item) => {
          if (item['id'] !== roleId) return item;
          return {
            ...item,
            isArchived: operation === 'role.archive',
            isVisible: operation === 'role.restore' ? true : item['isVisible'],
            updatedAt: new Date().toISOString(),
          };
        });
        auditAfter = roles.find((item) => item['id'] === roleId) ?? null;
        auditDetails = {
          count: roles.length,
          name: auditAfter?.['hebrewName'] ?? auditBefore?.['hebrewName'],
        };
      } else if (operation === 'role.delete') {
        const roleId = requireString(payload['roleId'], 'roleId');
        auditEntityId = roleId;
        auditBefore = roles.find((item) => item['id'] === roleId) ?? null;
        auditDetails = {
          count: Math.max(roles.length - 1, 0),
          name: auditBefore?.['hebrewName'],
        };
        roles = roles.filter((item) => item['id'] !== roleId);
      } else if (operation === 'role.reorder') {
        const sortOrderMap = payload['roleIdToSortOrder'] as Record<string, number>;
        auditEntityType = 'roleBatch';
        auditDetails = {
          count: roles.length,
        };
        roles = roles.map((item) => ({
          ...item,
          sortOrder: sortOrderMap[String(item['id'])] ?? item['sortOrder'],
          updatedAt: new Date().toISOString(),
        }));
        auditBefore = {roles: previousRoles};
        auditAfter = {roles};
      } else if (operation === 'role.seed') {
        if (roles.length > 0) return {ok: true};
        const seedRoles = Array.isArray(payload['roles']) ? payload['roles'] : [];
        auditEntityType = 'roleBatch';
        auditDetails = {
          count: seedRoles.length,
        };
        auditAfter = {roles: seedRoles};
        roles = seedRoles as Array<Record<string, unknown>>;
      }

      await listsRef.set({Roles: roles}, {merge: true});
      await writeAuditLog(db, collections, actor, operation, auditEntityType, auditEntityId, auditDetails, {
        before: auditBefore,
        after: auditAfter,
      });
      return {ok: true};
    }

    case 'category.insert':
    case 'category.update':
    case 'category.delete':
    case 'category.permanentlyDelete':
    case 'category.restore': {
      requireAdmin(actor);
      const listsRef = db.collection('utilities').doc('Lists');
      const listsData = await getUtilitiesListsDoc();
      let categories = getCategoriesArray(listsData);
      let auditEntityId = actor.memberId;
      let auditDetails: Record<string, unknown> = {
        count: categories.length,
      };
      let auditBefore: Record<string, unknown> | null = null;
      let auditAfter: Record<string, unknown> | null = null;

      if (operation === 'category.insert') {
        const category = payload['category'] as Record<string, unknown>;
        const categoryId = requireString(category['id'], 'category.id');
        auditEntityId = categoryId;
        auditDetails = {
          count: categories.length + 1,
          name: category['name'],
        };
        auditAfter = category;
        categories = [...categories, category];
      } else if (operation === 'category.update') {
        const categoryId = requireString((payload['category'] as Record<string, unknown>)['id'], 'category.id');
        auditEntityId = categoryId;
        auditBefore = categories.find((item) => item['id'] === categoryId) ?? null;
        // An older build sends no שמ"פ switch: keep the stored one.
        const category = keepCategoryShamapFlag(auditBefore, payload['category'] as Record<string, unknown>);
        auditAfter = category;
        auditDetails = {
          count: categories.length,
          name: category['name'],
        };
        categories = categories.map((item) => (item['id'] === categoryId ? category : item));
      } else {
        const categoryId = requireString(payload['categoryId'], 'categoryId');
        auditEntityId = categoryId;
        auditBefore = categories.find((item) => item['id'] === categoryId) ?? null;
        if (operation === 'category.permanentlyDelete') {
          auditDetails = {
            count: Math.max(categories.length - 1, 0),
            name: auditBefore?.['name'],
          };
          categories = categories.filter((item) => item['id'] !== categoryId);
        } else {
          categories = categories.map((item) => {
            if (item['id'] !== categoryId) return item;
            return {
              ...item,
              isArchived: operation === 'category.delete',
              updatedAt: new Date().toISOString(),
            };
          });
          auditAfter = categories.find((item) => item['id'] === categoryId) ?? null;
          auditDetails = {
            count: categories.length,
            name: auditAfter?.['name'] ?? auditBefore?.['name'],
          };
        }
      }

      await listsRef.set({Categories: categories}, {merge: true});
      await writeAuditLog(db, collections, actor, operation, 'category', auditEntityId, auditDetails, {
        before: auditBefore,
        after: auditAfter,
      });
      // The category's שמ"פ switch moved (or a tracking category was deleted
      // for good): bring its events up to date now, so tracking starts at the
      // moment of the switch and stops with it (Omer, msgs 8697 / 8702).
      const shamapChange = shamapCategoryFlagChange(
        auditBefore,
        operation === 'category.permanentlyDelete' ? null : (auditAfter ?? auditBefore),
      );
      if (shamapChange != null) {
        const eventsSnap = await db.collection(collections.events)
          .where('categoryId', '==', auditEntityId)
          .get();
        await recordShamapChanges(
          collections,
          categoryEventsToResync(
            eventsSnap.docs.map((doc) => ({id: doc.id, data: doc.data()})),
            shamapChange,
            israelToday(Date.now()),
          ),
          actor,
        );
      }
      return {ok: true};
    }

    // "מה יש באירוע" items: a managed list beside the categories.
    case 'eventItem.insert':
    case 'eventItem.update':
    case 'eventItem.delete':
    case 'eventItem.permanentlyDelete':
    case 'eventItem.restore': {
      requireAdmin(actor);
      const listsRef = db.collection('utilities').doc('Lists');
      const listsData = await getUtilitiesListsDoc();
      const catalogue = Array.isArray(listsData['EventItems'])
        ? (listsData['EventItems'] as Array<Record<string, unknown>>)
        : [];
      const change = applyEventItemCatalogueMutation(catalogue, operation, payload, new Date().toISOString());
      await listsRef.set({EventItems: change.items}, {merge: true});
      await writeAuditLog(db, collections, actor, operation, 'eventItem', change.entityId, {
        count: change.items.length,
        name: change.after?.['name'] ?? change.before?.['name'],
      }, {
        before: change.before,
        after: change.after,
      });
      return {ok: true};
    }

    // Team tasks ("משימות"): their own collection; rules in team_tasks.ts.
    case 'teamTask.insert':
    case 'teamTask.update':
    case 'teamTask.delete':
    case 'teamTask.setStatus':
    case 'teamTask.setSubtaskDone':
    case 'teamTask.addUpdate':
    case 'teamTask.editUpdate':
    case 'teamTask.deleteUpdate':
    case 'teamTask.setMentionDone': {
      const taskActor = taskActorFrom(actor);
      const now = Timestamp.now();
      // Categories and topics live in utilities/Lists, outside the transaction
      // (as for every other reader of the lists).
      const listsData = await getUtilitiesListsDoc();
      const result = await db.runTransaction((transaction) =>
        runTeamTaskOperation(
          teamTaskStoreFor(transaction, collections, listsData),
          operation,
          payload,
          taskActor,
          now,
        ),
      );
      const shown = result.after ?? result.before;
      await writeAuditLog(
        db, collections, actor, operation, 'teamTask', result.entityId,
        shown == null ? result.details : teamTaskAuditDetails(shown, result.details),
        {before: result.before, after: result.after},
      );
      if (operation === 'teamTask.insert' || operation === 'teamTask.update') {
        // Awaited: on Cloud Run work left after the response is throttled.
        // Never throws (sendTaskAssignedPush).
        await sendTaskAssignedPush(pushStoreFor(collections), sendWebPush, {
          before: result.before,
          after: result.after,
          actorId: actor.memberId,
          site,
          routePrefix: environment === 'test' ? '/test' : '',
        });
      }
      if (operation === 'teamTask.addUpdate' || operation === 'teamTask.editUpdate') {
        // "@ תויגת במשימה" to every member the update newly tagged
        // (19/11/2026), also when editing it (14/12/2026). Never throws.
        await sendTaskMentionedPush(pushStoreFor(collections), sendWebPush, {
          before: result.before,
          after: result.after,
          actorId: actor.memberId,
          updateId: operation === 'teamTask.editUpdate' && typeof payload['updateId'] === 'string'
            ? payload['updateId']
            : null,
          site,
          routePrefix: environment === 'test' ? '/test' : '',
        });
      }
      return {ok: true};
    }

    case 'taskTopic.insert':
    case 'taskTopic.update':
    case 'taskTopic.delete':
    case 'taskTopic.permanentlyDelete':
    case 'taskTopic.restore': {
      const listsRef = db.collection('utilities').doc('Lists');
      const listsData = await getUtilitiesListsDoc();
      const topics = getTaskTopicsArray(listsData);
      const change = applyTaskTopicMutation(
        topics, operation, payload, new Date().toISOString(), taskActorFrom(actor),
      );
      // A topic deleted for good comes off its tasks (they move to "ללא
      // שיוך"), in the same batch as the list.
      const unlinked: string[] = [];
      const batch = db.batch();
      batch.set(listsRef, {TaskTopics: change.items}, {merge: true});
      if (operation === 'taskTopic.permanentlyDelete') {
        const linked = await db.collection(collections.teamTasks)
          .where('link.id', '==', change.entityId)
          .get();
        for (const doc of linked.docs) {
          if (!isLinkedToTopic(doc.data(), change.entityId)) continue;
          unlinked.push(doc.id);
          batch.update(doc.ref, {link: null, updatedAt: Timestamp.now()});
        }
      }
      await batch.commit();
      await writeAuditLog(db, collections, actor, operation, 'taskTopic', change.entityId, {
        count: change.items.length,
        name: change.after?.['name'] ?? change.before?.['name'],
        ...(unlinked.length > 0 ? {unlinkedTaskIds: unlinked} : {}),
      }, {
        before: change.before,
        after: change.after,
      });
      return {ok: true};
    }

    // "אירוע שעוד לא נוצר" (round 10): placeholders in utilities/Lists.
    case 'pendingEvent.insert':
    case 'pendingEvent.update':
    case 'pendingEvent.permanentlyDelete': {
      const listsRef = db.collection('utilities').doc('Lists');
      const listsData = await getUtilitiesListsDoc();
      const change = applyPendingEventMutation(
        getPendingEventsArray(listsData), operation, payload, new Date().toISOString(),
        taskActorFrom(actor),
      );
      // Deleted for good: its tasks move to "ללא שיוך", as for a topic.
      const unlinked: string[] = [];
      const batch = db.batch();
      batch.set(listsRef, {PendingEvents: change.items}, {merge: true});
      if (operation === 'pendingEvent.permanentlyDelete') {
        const linked = await db.collection(collections.teamTasks)
          .where('link.id', '==', change.entityId)
          .get();
        for (const doc of linked.docs) {
          if (!isLinkedToPendingEvent(doc.data(), change.entityId)) continue;
          unlinked.push(doc.id);
          batch.update(doc.ref, {link: null, updatedAt: Timestamp.now()});
        }
      }
      await batch.commit();
      await writeAuditLog(db, collections, actor, operation, 'pendingEvent', change.entityId, {
        name: change.after?.['name'] ?? change.before?.['name'],
        ...(unlinked.length > 0 ? {unlinkedTaskIds: unlinked} : {}),
      }, {before: change.before, after: change.after});
      return {ok: true};
    }

    // The real event now exists: every task of the placeholder moves to it,
    // and the placeholder leaves the list, in one batch.
    case 'pendingEvent.link': {
      const listsRef = db.collection('utilities').doc('Lists');
      const listsData = await getUtilitiesListsDoc();
      const plan = planPendingEventLink(
        getPendingEventsArray(listsData), payload, taskActorFrom(actor),
      );
      const eventSnapshot = await db.collection(collections.events).doc(plan.eventId).get();
      if (!eventSnapshot.exists ||
          eventSnapshot.data()?.[EVENT_DELETION_PENDING_FIELD] === true) {
        throw new HttpError(404, 'האירוע לא נמצא');
      }
      const linked = await db.collection(collections.teamTasks)
        .where('link.id', '==', plan.pendingEventId)
        .get();
      const moved: string[] = [];
      const batch = db.batch();
      const now = Timestamp.now();
      for (const doc of linked.docs) {
        if (!isLinkedToPendingEvent(doc.data(), plan.pendingEventId)) continue;
        moved.push(doc.id);
        batch.update(doc.ref, {
          link: {type: 'event', id: plan.eventId},
          eventIds: [plan.eventId],
          updatedAt: now,
        });
      }
      batch.set(listsRef, {PendingEvents: plan.items}, {merge: true});
      await batch.commit();
      await writeAuditLog(db, collections, actor, operation, 'pendingEvent', plan.pendingEventId, {
        name: plan.before['name'],
        eventId: plan.eventId,
        eventName: eventSnapshot.data()?.['name'] ?? null,
        movedTaskIds: moved,
      }, {before: plan.before, after: null});
      return {ok: true};
    }

    default:
      throw new HttpError(400, `Unsupported operation: ${operation}`);
  }
}

function getPendingEventsArray(listsData: Record<string, unknown>): Array<Record<string, unknown>> {
  return Array.isArray(listsData['PendingEvents'])
    ? (listsData['PendingEvents'] as Array<Record<string, unknown>>)
    : [];
}

function getTaskTopicsArray(listsData: Record<string, unknown>): Array<Record<string, unknown>> {
  return Array.isArray(listsData['TaskTopics'])
    ? (listsData['TaskTopics'] as Array<Record<string, unknown>>)
    : [];
}

/** A [TeamTaskStore] on one Firestore transaction. */
function teamTaskStoreFor(
  transaction: FirebaseFirestore.Transaction,
  collections: Collections,
  listsData: Record<string, unknown>,
): TeamTaskStore {
  const tasks = db.collection(collections.teamTasks);
  return {
    async getTask(id) {
      const snapshot = await transaction.get(tasks.doc(id));
      return snapshot.exists ? (snapshot.data() ?? {}) : null;
    },
    async eventExists(id) {
      const snapshot = await transaction.get(db.collection(collections.events).doc(id));
      return snapshot.exists && snapshot.data()?.[EVENT_DELETION_PENDING_FIELD] !== true;
    },
    async categoryExists(id) {
      return getCategoriesArray(listsData).some((category) => category['id'] === id);
    },
    async topicExists(id) {
      return getTaskTopicsArray(listsData).some((topic) => topic['id'] === id);
    },
    async pendingEventExists(id) {
      return getPendingEventsArray(listsData).some((entry) => entry['id'] === id);
    },
    async inactiveMemberIds(ids) {
      if (ids.length === 0) return [];
      const snapshots = await transaction.getAll(
        ...ids.map((id) => db.collection(collections.teamMembers).doc(id)),
      );
      return snapshots
        .filter((snapshot) => {
          const data = snapshot.data();
          return !snapshot.exists || data?.['isActive'] !== true || data?.['isArchived'] === true;
        })
        .map((snapshot) => snapshot.id);
    },
    async takeTeamTaskSerial() {
      const counter = db.collection(collections.counters).doc('teamTasks');
      const snapshot = await transaction.get(counter);
      const last = snapshot.data()?.['last'];
      const next = (typeof last === 'number' && Number.isInteger(last) && last > 0 ? last : 0) + 1;
      transaction.set(counter, {last: next}, {merge: true});
      return next;
    },
    async writeTask(doc: TeamTaskDoc) {
      transaction.set(tasks.doc(doc.id), doc);
    },
    async deleteTask(id) {
      transaction.delete(tasks.doc(id));
    },
  };
}

class HttpError extends Error {
  status: number;

  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

app.post('/auth/list-members', async (request: Request, response: Response) => {
  try {
    const environment = getEnvironmentMode(request.body?.environment);
    const collections = getCollections(environment);
    const snapshot = await db.collection(collections.teamMembers).orderBy('name').get();
    const members = snapshot.docs
      .map((doc) => {
        const data = doc.data();
        return {
          id: doc.id,
          uniqueKey: data['uniqueKey'] ?? '',
          name: data['name'] ?? '',
          isActive: data['isActive'] === true,
          hasPasscode: data['passcodeLength'] != null,
          passcodeLength: data['passcodeLength'] ?? null,
          allowMultipleAssignments: data['allowMultipleAssignments'] === true,
        };
      })
      .filter((member) => member.allowMultipleAssignments !== true);
    response.json({members});
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/auth/sign-in', async (request: Request, response: Response) => {
  try {
    const uniqueKey = requireString(request.body?.uniqueKey, 'uniqueKey');
    const passcode = requireString(request.body?.passcode, 'passcode');
    const environment = getEnvironmentMode(request.body?.environment);
    const collections = getCollections(environment);
    const memberResult = await readTeamMemberByUniqueKey(db, collections, uniqueKey);

    if (memberResult == null) {
      throw new HttpError(404, 'משתמש לא נמצא');
    }

    const memberData = memberResult.data;
    if (memberData['isActive'] !== true) {
      throw new HttpError(403, 'לא ניתן להתחבר עם משתמש לא פעיל');
    }

    const credentialRef = db.collection(collections.privateCredentials).doc(memberResult.id);
    const credentialDoc = await credentialRef.get();
    let isValid = false;
    let length: number | null =
      typeof memberData['passcodeLength'] === 'number'
        ? memberData['passcodeLength']
        : null;

    if (credentialDoc.exists) {
      const credentialData = credentialDoc.data();
      const hash = credentialData?.['passcodeHash'];
      if (typeof hash === 'string') {
        isValid = verifyPasscode(passcode, hash);
        length = typeof credentialData?.['passcodeLength'] === 'number'
          ? credentialData['passcodeLength']
          : length;
        if (isValid) {
          await credentialRef.set({
            passcodeValue: passcode,
            passcodeLength: length ?? passcode.length,
            updatedAt: FieldValue.serverTimestamp(),
          }, {merge: true});
        }
      }
    } else if (typeof memberData['passcode'] === 'string' && (memberData['passcode'] as string).length > 0) {
      isValid = memberData['passcode'] === passcode;
      if (isValid) {
        await upsertPrivatePasscodeCredential(
          collections,
          memberResult.id,
          passcode,
          length ?? passcode.length,
          {
            migratedFromLegacyFieldAt: FieldValue.serverTimestamp(),
          },
        );
        await db.collection(collections.teamMembers).doc(memberResult.id).update({
          passcode: FieldValue.delete(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    }

    if (!isValid) {
      throw new HttpError(403, 'קוד הגישה שגוי');
    }

    await ensureFirebaseAuthUser(memberResult.id, memberData);
    const customToken = await auth.createCustomToken(
      memberResult.id,
      stripUndefined({
        uniqueKey,
        isAdmin: memberData['isAdmin'] === true,
      }),
    );

    response.json({
      ok: true,
      customToken,
      memberId: memberResult.id,
      uniqueKey,
      passcodeLength: length ?? passcode.length,
      isAdmin: memberData['isAdmin'] === true,
    });
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/auth/validate-session', async (request: Request, response: Response) => {
  try {
    const auth = await authenticateRequest(request);
    response.json({
      ok: true,
      memberId: auth.actor.memberId,
      uniqueKey: auth.actor.uniqueKey,
      isAdmin: auth.actor.isAdmin,
    });
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/auth/sign-out', async (request: Request, response: Response) => {
  try {
    response.json({ok: true});
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/config', async (request: Request, response: Response) => {
  try {
    const environment = getEnvironmentMode(request.body?.environment);
    const result = await getCalendarConfigForClient(db, environment);
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/status', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    const result = await getCalendarStatusForClient(db, authContext.environment);
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/oauth/start', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    requireAdmin(authContext.actor);
    const redirectUri = requireString(request.body?.redirectUri, 'redirectUri');
    const result = await createCalendarAuthUrl(
      db,
      authContext.environment,
      redirectUri,
    );
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/oauth/exchange', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    requireAdmin(authContext.actor);
    const code = requireString(request.body?.code, 'code');
    const redirectUri = requireString(request.body?.redirectUri, 'redirectUri');
    const result = await exchangeCalendarAuthCode(
      db,
      authContext.environment,
      code,
      redirectUri,
      {
        memberId: authContext.actor.memberId,
        isAdmin: authContext.actor.isAdmin,
      },
    );
    const authResumeGeneration = await recordAuthResumeWindow(
      authContext.environment,
      authContext.actor,
    );
    await resumeAuthBlockedCalendarJobs(
      authContext.environment,
      authContext.actor,
    );
    await enqueueDelayedAuthResumeTasks(
      authContext.environment,
      authContext.actor,
      authResumeGeneration,
    );
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/oauth/sign-out', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    requireAdmin(authContext.actor);
    const result = await disconnectCalendarAuth(db, authContext.environment);
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/action', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    const action = requireString(request.body?.action, 'action');
    const payload =
      (request.body?.payload as Record<string, unknown> | undefined) ?? {};

    // Cached web builds used to be a second writer for app events. Keep their
    // response shapes, but route their intent through the durable reconciler so
    // only one backend path can mutate managed Google events or sync state.
    if (
      action === 'createAppEventCalendarEvents' ||
      action === 'createAppEventCalendarEventPart' ||
      action === 'updateAppEventCalendarEvents'
    ) {
      requireAdmin(authContext.actor);
      const rawEvent = payload['event'];
      if (rawEvent == null || typeof rawEvent !== 'object' || Array.isArray(rawEvent)) {
        throw new HttpError(400, 'Missing or invalid event');
      }
      const event = rawEvent as Record<string, unknown>;
      const eventId = requireString(event['eventId'], 'event.eventId');
      await markAndEnqueueEventCalendarJobs(
        authContext.environment,
        [eventId],
        authContext.actor,
      );

      if (action === 'createAppEventCalendarEventPart') {
        const eventType = requireString(payload['eventType'], 'eventType');
        if (eventType !== 'assembly' && eventType !== 'main' && eventType !== 'allDay') {
          throw new HttpError(400, 'Invalid eventType');
        }
        response.json({
          calendarEventId: buildDeterministicAppEventCalendarId(
            authContext.environment,
            eventId,
            eventType,
          ),
        });
        return;
      }

      if (action === 'createAppEventCalendarEvents') {
        const assemblyTime = typeof event['assemblyTime'] === 'string'
          ? event['assemblyTime']
          : '';
        const separatorTime = typeof event['separatorTime'] === 'string'
          ? event['separatorTime']
          : '';
        const endTime = typeof event['endTime'] === 'string' ? event['endTime'] : '';
        const useAllDay = assemblyTime.length === 0 || endTime.length === 0;
        const ids: Record<string, string> = {};
        if (useAllDay) {
          ids['main'] = buildDeterministicAppEventCalendarId(
            authContext.environment,
            eventId,
            'allDay',
          );
        } else {
          if (assemblyTime.length > 0 && separatorTime.length > 0) {
            ids['assembly'] = buildDeterministicAppEventCalendarId(
              authContext.environment,
              eventId,
              'assembly',
            );
          }
          ids['main'] = buildDeterministicAppEventCalendarId(
            authContext.environment,
            eventId,
            'main',
          );
        }
        response.json({result: ids});
        return;
      }

      response.json({result: null});
      return;
    }

    if (action === 'deleteAppEventCalendarEvents') {
      requireAdmin(authContext.actor);
      // The preceding event deactivate/delete mutation already wrote a
      // tombstone job. Never trust cached Google IDs as an independent delete.
      response.json({ok: true});
      return;
    }

    if (action === 'cleanupAppEventGuests') {
      throw new HttpError(
        400,
        'App-event guest cleanup must use the scoped maintenance job endpoint',
      );
    }

    const result = await executeCalendarActionWithQuotaCircuit(
      {
        memberId: authContext.actor.memberId,
        isAdmin: authContext.actor.isAdmin,
      },
      authContext.environment,
      action,
      payload,
    );
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/sync-app-event-attendees', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    requireAdmin(authContext.actor);
    // Compatibility no-op for cached web clients. Assignment membership no
    // longer has any Google Calendar attendee behavior.
    response.json({
      ok: true,
      scannedCount: 0,
      syncedCount: 0,
      skippedCount: 0,
      failedCount: 0,
      failedEventIds: [],
      attendeeSyncDisabled: true,
    });
  } catch (error) {
    handleError(response, error);
  }
});

function serializeConstraintSyncReport(
  constraintSummary: ConstraintSyncReport,
): Record<string, unknown> {
  return {
    scannedConstraintCount: constraintSummary.scannedCount,
    changedConstraintCount: constraintSummary.changedCount,
    upToDateConstraintCount: constraintSummary.upToDateCount,
    rejectedConstraintCount: constraintSummary.rejectedConstraintCount,
    retriedConstraintCount:
      constraintSummary.changedCount + constraintSummary.failedConstraintIds.length,
    successfulConstraintRetryCount: constraintSummary.changedCount,
    skippedConstraintCount: constraintSummary.upToDateCount,
    failedConstraintCount: constraintSummary.failedConstraintIds.length,
    failedConstraintIds: constraintSummary.failedConstraintIds,
    createdConstraintEventCount: constraintSummary.createdConstraintEventCount,
    updatedConstraintEventCount: constraintSummary.updatedConstraintEventCount,
    deletedConstraintEventCount: constraintSummary.deletedConstraintEventCount,
    repairedConstraintSyncStateCount: constraintSummary.repairedConstraintSyncStateCount,
    cleanedConstraintSyncStateCount: constraintSummary.cleanedSyncStateCount,
  };
}

app.post('/calendar/sync-events-and-constraints', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    requireAdmin(authContext.actor);

    const dependencies = {
      firestore: db,
      actor: {
        memberId: authContext.actor.memberId,
        isAdmin: authContext.actor.isAdmin,
      },
      environment: authContext.environment,
      collections: authContext.collections,
      calendarAction: async (
        action: string,
        payload: Record<string, unknown>,
      ) => await executeCalendarActionWithQuotaCircuit(
        authContext.actor,
        authContext.environment,
        action,
        payload,
      ),
      rejectConstraint: async (teamMemberId: string, constraintId: string) =>
        await updateConstraintStatusForTeamMember(
          authContext.collections,
          authContext.actor,
          teamMemberId,
          constraintId,
          'rejected',
          {
            wasAutoRejectedFromCalendar: true,
          },
        ),
    };

    // Chunked sync protocol. The client fetches the work list ('plan'), then
    // reconciles events in small batches ('events') so no single request runs
    // long enough to hit the client/function timeout, and finally syncs
    // constraints ('constraints'). Omitting `mode` runs the legacy one-shot
    // full sync so older clients keep working.
    const mode = optionalString(request.body?.mode) ?? 'all';

    if (mode === 'plan') {
      const eventIds = await listInScopeAppEventIds(dependencies);
      response.json({ok: true, eventIds});
      return;
    }

    if (mode === 'events') {
      const eventIds = optionalStringArray(request.body?.eventIds);
      const queuedCount = await markAndEnqueueEventCalendarJobs(
        authContext.environment,
        eventIds,
        authContext.actor,
      );
      response.json({
        ok: true,
        queuedEventCount: queuedCount,
        scannedEventCount: queuedCount,
        syncedEventCount: 0,
        skippedEventCount: 0,
        failedEventCount: 0,
        failedEventIds: [],
      });
      return;
    }

    if (mode === 'constraints') {
      const constraintSummary = await syncConstraintCalendars(dependencies);
      response.json({ok: true, ...serializeConstraintSyncReport(constraintSummary)});
      return;
    }

    // Legacy one-shot request: event work is queued through the single writer;
    // constraint behavior remains synchronous and unchanged.
    const eventIds = await listInScopeAppEventIds(dependencies);
    const queuedCount = await markAndEnqueueEventCalendarJobs(
      authContext.environment,
      eventIds,
      authContext.actor,
    );
    const constraintSummary = await syncConstraintCalendars(dependencies);

    response.json({
      ok: true,
      queuedEventCount: queuedCount,
      scannedEventCount: queuedCount,
      syncedEventCount: 0,
      skippedEventCount: 0,
      failedEventCount: 0,
      failedEventIds: [],
      ...serializeConstraintSyncReport(constraintSummary),
      message: `סנכרון ${queuedCount} אירועים הועבר לתור. סנכרון המגבלות הושלם.`,
    });
  } catch (error) {
    handleError(response, error);
  }
});

function serializeGuestCleanupJob(
  jobId: string,
  data: Record<string, unknown>,
): Record<string, unknown> {
  return {
    jobId,
    mode: data['mode'] === 'all' ? 'all' : 'omer',
    status: typeof data['status'] === 'string' ? data['status'] : 'queued',
    totalEventCount: Number(data['totalEventCount']) || 0,
    totalPartCount: Number(data['totalPartCount']) || 0,
    processedPartCount: Number(data['processedPartCount']) || 0,
    changedPartCount: Number(data['changedPartCount']) || 0,
    skippedPartCount: Number(data['skippedPartCount']) || 0,
    failedPartCount: Number(data['failedPartCount']) || 0,
    lastError: typeof data['lastError'] === 'string' ? data['lastError'] : null,
  };
}

app.post('/calendar/app-event-guest-cleanup/start', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    requireAdmin(authContext.actor);
    const mode = requireString(request.body?.mode, 'mode');
    if (mode !== 'omer' && mode !== 'all') {
      throw new HttpError(400, 'Invalid cleanup mode');
    }

    const jobId = randomUUID();
    const jobRef = db
      .collection(authContext.collections.calendarMaintenanceJobs)
      .doc(jobId);
    const lockRef = guestCleanupLockRef(authContext.collections);
    let existingActiveJob: {
      jobId: string;
      data: Record<string, unknown>;
    } | null = null;

    // The fixed lock document closes the race where two admins both observed
    // an empty active-job query and started overlapping cleanup passes.
    await db.runTransaction(async (transaction) => {
      existingActiveJob = null;
      const lock = await transaction.get(lockRef);
      const activeJobId = typeof lock.data()?.['activeJobId'] === 'string'
        ? lock.data()?.['activeJobId'] as string
        : null;
      if (activeJobId != null && activeJobId.length > 0) {
        const activeRef = db
          .collection(authContext.collections.calendarMaintenanceJobs)
          .doc(activeJobId);
        const active = await transaction.get(activeRef);
        const activeData = active.data() ?? {};
        const activeStatus = typeof activeData['status'] === 'string'
          ? activeData['status']
          : '';
        if (
          active.exists &&
          activeStatus !== 'completed' &&
          activeStatus !== 'failed'
        ) {
          if (activeData['mode'] !== mode) {
            throw new HttpError(
              409,
              'ניקוי משתתפים מסוג אחר כבר מתבצע. יש להמתין לסיומו.',
            );
          }
          existingActiveJob = {jobId: activeJobId, data: activeData};
          return;
        }
      }

      transaction.set(jobRef, {
        type: 'appEventGuestCleanup',
        mode,
        targetEmail: mode === 'omer' ? OMER_CLEANUP_EMAIL : null,
        stage: 'discovery',
        status: 'queued',
        totalEventCount: 0,
        totalPartCount: 0,
        processedPartCount: 0,
        changedPartCount: 0,
        skippedPartCount: 0,
        failedPartCount: 0,
        requestedByMemberId: authContext.actor.memberId,
        requestedByIsAdmin: authContext.actor.isAdmin,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      transaction.set(lockRef, {
        type: 'appEventGuestCleanupLock',
        activeJobId: jobId,
        updatedAt: FieldValue.serverTimestamp(),
      });
    });

    const activeJob = existingActiveJob as {
      jobId: string;
      data: Record<string, unknown>;
    } | null;
    if (activeJob != null) {
      response.json({
        ok: true,
        resumedExistingJob: true,
        ...serializeGuestCleanupJob(activeJob.jobId, activeJob.data),
      });
      return;
    }

    await enqueueGuestCleanupJob(
      authContext.environment,
      jobId,
      authContext.actor,
    );

    const initialJobData: Record<string, unknown> = {
      mode,
      status: 'queued',
      totalEventCount: 0,
      totalPartCount: 0,
      processedPartCount: 0,
      changedPartCount: 0,
      skippedPartCount: 0,
      failedPartCount: 0,
    };

    try {
      await writeAuditLog(
        db,
        authContext.collections,
        authContext.actor,
        'calendar.appEventGuestCleanup.start',
        'calendarMaintenance',
        jobId,
        {
          mode,
          status: 'queued',
        },
      );
    } catch (auditError) {
      console.error('[calendar-cleanup-error] failed to write start audit:', auditError);
    }

    response.json({ok: true, ...serializeGuestCleanupJob(jobId, initialJobData)});
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/calendar/app-event-guest-cleanup/status', async (request: Request, response: Response) => {
  try {
    const authContext = await authenticateRequest(request);
    requireAdmin(authContext.actor);
    const requestedJobId = optionalString(request.body?.jobId);
    let snapshot;
    if (requestedJobId != null && requestedJobId.length > 0) {
      snapshot = await db
        .collection(authContext.collections.calendarMaintenanceJobs)
        .doc(requestedJobId)
        .get();
      if (!snapshot.exists) throw new HttpError(404, 'Cleanup job not found');
    } else {
      const latest = await db
        .collection(authContext.collections.calendarMaintenanceJobs)
        .orderBy('createdAt', 'desc')
        .limit(1)
        .get();
      if (latest.empty) {
        response.json({ok: true, job: null});
        return;
      }
      snapshot = latest.docs[0];
    }
    response.json({
      ok: true,
      ...serializeGuestCleanupJob(snapshot.id, snapshot.data() ?? {}),
    });
  } catch (error) {
    handleError(response, error);
  }
});

app.get('/calendar/feed/:environment/:tokenFile', async (
  request: Request,
  response: Response,
) => {
  try {
    const environmentParam = String(request.params['environment'] ?? '');
    if (environmentParam !== 'prod' && environmentParam !== 'test') {
      response.status(404).send('Not found');
      return;
    }
    const environment: EnvironmentMode =
      environmentParam === 'test' ? 'test' : 'production';
    // getCollections is the existing prefixing helper (index.ts:182). Never
    // write a second copy of the prefix logic.
    const collections = getCollections(environment);

    const token = String(request.params['tokenFile'] ?? '').replace(/\.ics$/i, '');
    // Tokens are always generateCalendarFeedToken()'s output (index.ts:1578)
    // — exactly 43 base64url characters. Reject anything else before the
    // Firestore lookup: a scripted junk request then costs 0 reads instead
    // of 1, and the 404 stays byte-identical to every other failure path
    // below so it remains indistinguishable to the caller.
    if (!/^[A-Za-z0-9_-]{43}$/.test(token)) {
      response.status(404).send('Not found');
      return;
    }

    // The token lives on the Admin-SDK-only private credentials document, NOT
    // on teamMembers — every active member can read every teamMembers doc.
    // The credential doc's id IS the member id.
    const credentialSnapshot = await db
      .collection(collections.privateCredentials)
      .where('calendarFeedToken', '==', token)
      .limit(1)
      .get();
    // Unknown and malformed tokens are indistinguishable to a caller.
    if (credentialSnapshot.empty) {
      response.status(404).send('Not found');
      return;
    }

    const memberId = credentialSnapshot.docs[0].id;
    const memberDoc = await db
      .collection(collections.teamMembers)
      .doc(memberId)
      .get();
    if (!memberDoc.exists) {
      response.status(404).send('Not found');
      return;
    }
    const memberData = memberDoc.data() ?? {};
    // Feed access follows membership status: once a member is deactivated or
    // archived, their link must stop resolving, or someone who has left the
    // team would keep receiving live schedule updates indefinitely.
    if (memberData['isActive'] !== true || memberData['isArchived'] === true) {
      response.status(404).send('Not found');
      return;
    }
    const memberName = typeof memberData['name'] === 'string'
      ? memberData['name']
      : '';

    const assignmentsSnapshot = await db
      .collection(collections.assignments)
      .where('teamMemberId', '==', memberId)
      // Explicit order so the feed is byte-stable between polls. Without it a
      // reordered role list inside a DESCRIPTION would look like a change to
      // every subscriber's calendar on every refresh.
      .orderBy('__name__')
      .get();
    const assignments = assignmentsSnapshot.docs.map((doc) => {
      const data = doc.data() ?? {};
      return {
        eventId: typeof data['eventId'] === 'string' ? data['eventId'] : '',
        roleType: typeof data['roleType'] === 'string' ? data['roleType'] : '',
        notes: typeof data['notes'] === 'string' ? data['notes'] : '',
        // Absent or non-string hours are null; buildMemberFeedParts ignores
        // hours it cannot read.
        customStartAt: typeof data['customStartAt'] === 'string' ? data['customStartAt'] : null,
        customEndAt: typeof data['customEndAt'] === 'string' ? data['customEndAt'] : null,
      };
    }).filter((assignment) => assignment.eventId.length > 0);

    const eventIds = Array.from(new Set(assignments.map((a) => a.eventId)));
    const eventsById = new Map<string, Record<string, unknown>>();
    if (eventIds.length > 0) {
      const refs = eventIds.map(
        (id) => db.collection(collections.events).doc(id),
      );
      const eventDocs = await db.getAll(...refs);
      for (const doc of eventDocs) {
        if (doc.exists) {
          eventsById.set(doc.id, doc.data() ?? {});
        }
      }
    }

    const listsData = await getUtilitiesListsDoc();
    const roleHebrewNames: Record<string, string> = {};
    for (const role of getRolesArray(listsData)) {
      if (role == null || typeof role !== 'object') continue;
      const key = typeof role['key'] === 'string' ? role['key'] : '';
      const hebrewName = typeof role['hebrewName'] === 'string'
        ? role['hebrewName']
        : '';
      if (key.length > 0) {
        roleHebrewNames[key] = hebrewName.length > 0 ? hebrewName : key;
      }
    }

    const parts = buildMemberFeedParts({
      memberId: memberDoc.id,
      // EnvironmentMode and BackendEnvironmentMode are both
      // 'production' | 'test', so this passes through unchanged.
      environment,
      assignments,
      eventsById,
      roleHebrewNames,
    });

    const ics = renderIcsFeed({
      calendarName: memberName.length > 0 ? `שבצק – ${memberName}` : 'שבצק',
      dtstamp: new Date().toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, ''),
      parts,
    });

    // The ETag is computed over the feed body with DTSTAMP stripped, since
    // DTSTAMP changes on every render and would defeat every 304.
    const etag = `"${createHash('sha256')
      .update(ics.replace(/^DTSTAMP:.*$/gm, ''))
      .digest('base64url')}"`;
    response.setHeader('ETag', etag);
    // max-age=0 + must-revalidate, not a long max-age: the dialog tells
    // members Apple Calendar polls roughly every 5 minutes, and a hint that
    // lets a client skip revalidation for up to an hour would make most of
    // those polls a silent no-op. It also bounds how long a rotated
    // (revoked) link can keep serving from the client's own cache. The
    // ETag still saves bandwidth on a 304 — it just can't save the
    // Firestore reads above, which all happen before it's computed. Set
    // on both branches (RFC 7232 SHOULD) so the 304 reply is cached the
    // same way as the 200.
    response.setHeader('Cache-Control', 'public, max-age=0, must-revalidate');
    if (request.headers['if-none-match'] === etag) {
      response.status(304).end();
      return;
    }

    response.setHeader('Content-Type', 'text/calendar; charset=utf-8');
    response.status(200).send(ics);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/drive/action', async (request: Request, response: Response) => {
  try {
    const {actor} = await authenticateRequest(request);
    const action = requireString(request.body?.action, 'action');
    if (!canExecuteDriveAction(action)) {
      throw new HttpError(400, `Unsupported drive action: ${action}`);
    }

    if (action !== 'listFiles') {
      requireAdmin(actor);
    }

    const result = await executeDriveAction(
      db,
      action,
      (request.body as Record<string, unknown> | undefined) ?? {},
    );
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/drive/export', async (request: Request, response: Response) => {
  try {
    const {actor} = await authenticateRequest(request);
    requireAdmin(actor);

    const type = request.body?.type === 'assignments' ? 'assignments' : 'full';
    const rawMode = request.body?.mode;
    if (rawMode != null && rawMode !== 'perPerson' && rawMode !== 'perEvent') {
      throw new HttpError(400, `Unsupported assignment export mode: ${String(rawMode)}`);
    }
    const assignmentMode = rawMode === 'perEvent' ? 'perEvent' : 'perPerson';
    const rawEventIds = request.body?.eventIds;
    const eventIds = Array.isArray(rawEventIds)
      ? rawEventIds
          .filter((value): value is string => typeof value === 'string')
          .map((value) => value.trim())
          .filter((value) => value.length > 0)
      : [];

    if (type === 'assignments' && assignmentMode === 'perEvent' && eventIds.length === 0) {
      throw new HttpError(400, 'Select at least one event to export');
    }

    const result = await exportProductionDataToSheets(db, type, {
      assignmentMode,
      eventIds,
    });
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

app.post('/mutate', async (request: Request, response: Response) => {
  try {
    const {actor, environment, collections} = await authenticateRequest(request);
    const operation = requireString(request.body?.operation, 'operation');
    const payload =
      (request.body?.payload as Record<string, unknown> | undefined) ?? {};
    const result = await executeMutation(
      actor,
      environment,
      collections,
      operation,
      payload,
      pushSiteOf(response),
    );
    response.json(result);
  } catch (error) {
    handleError(response, error);
  }
});

// Web Push ("שובצת למשימה", push.ts). A device subscribes after "הפעל
// התראות" and again quietly on every sign-in; the document is keyed by the
// subscription, so the member signed in on the device owns it.
app.post('/push/subscribe', async (request: Request, response: Response) => {
  try {
    const {actor, environment, collections} = await authenticateRequest(request);
    const subscription = parseSubscription(request.body?.subscription);
    const device = typeof request.body?.device === 'string'
      ? (request.body.device as string).slice(0, 200)
      : null;
    const origin = typeof request.body?.origin === 'string'
      ? (request.body.origin as string).slice(0, 200)
      : null;
    const ref = db.collection(collections.pushSubscriptions)
      .doc(subscriptionDocId(subscription.endpoint));
    await db.runTransaction(async (transaction) => {
      const existing = await transaction.get(ref);
      const createdAt = existing.exists ? existing.get('createdAt') : null;
      transaction.set(ref, {
        memberId: actor.memberId,
        endpoint: subscription.endpoint,
        keys: subscription.keys,
        site: pushSiteOf(response),
        environment,
        device,
        origin,
        createdAt: createdAt ?? Timestamp.now(),
        lastSeenAt: Timestamp.now(),
      });
    });
    response.json({ok: true});
  } catch (error) {
    handleError(response, error);
  }
});

// The device stops getting notifications: "כיבוי" in the settings, or a
// sign-out (the next member signing in on it subscribes again).
app.post('/push/unsubscribe', async (request: Request, response: Response) => {
  try {
    const {collections} = await authenticateRequest(request);
    const endpoint = requireString(request.body?.endpoint, 'endpoint');
    await db.collection(collections.pushSubscriptions).doc(subscriptionDocId(endpoint)).delete();
    response.json({ok: true});
  } catch (error) {
    handleError(response, error);
  }
});

function pushSiteOf(response: Response): PushSite {
  return response.locals['pushSite'] === 'preview' ? 'preview' : 'main';
}

function pushStoreFor(collections: Collections): PushStore {
  return {
    async members(ids) {
      const found = new Map<string, Record<string, unknown>>();
      if (ids.length === 0) return found;
      const docs = await db.getAll(...ids.map((id) => db.collection(collections.teamMembers).doc(id)));
      for (const doc of docs) if (doc.exists) found.set(doc.id, doc.data() ?? {});
      return found;
    },
    async subscriptionsOf(memberIds, site) {
      const subscriptions: StoredSubscription[] = [];
      // `in` takes up to 30 values.
      for (let i = 0; i < memberIds.length; i += 30) {
        const snapshot = await db.collection(collections.pushSubscriptions)
          .where('memberId', 'in', memberIds.slice(i, i + 30))
          .get();
        for (const doc of snapshot.docs) {
          const data = doc.data();
          const docSite: PushSite = data['site'] === 'preview' ? 'preview' : 'main';
          if (docSite !== site) continue;
          subscriptions.push({
            id: doc.id,
            memberId: data['memberId'],
            site: docSite,
            endpoint: data['endpoint'],
            keys: data['keys'],
          });
        }
      }
      return subscriptions;
    },
    async deleteSubscription(id) {
      await db.collection(collections.pushSubscriptions).doc(id).delete();
    },
  };
}

async function sendWebPush(subscription: StoredSubscription, payload: string): Promise<void> {
  await webpush.sendNotification(
    {endpoint: subscription.endpoint, keys: subscription.keys},
    payload,
    {
      vapidDetails: {
        subject: PUSH_SUBJECT,
        publicKey: VAPID_PUBLIC_KEY,
        privateKey: vapidPrivateKey.value(),
      },
      TTL: 24 * 60 * 60,
      urgency: 'normal',
      timeout: 5000,
    },
  );
}

function handleError(response: Response, error: unknown): void {
  if (error instanceof DriveExportValidationError) {
    response.status(400).json({
      ok: false,
      error: error.message,
    });
    return;
  }

  if (error instanceof HttpError || error instanceof TaskError) {
    response.status(error.status).json({
      ok: false,
      error: error.message,
    });
    return;
  }

  if (error instanceof GoogleApiError && error.status === 429) {
    response.status(429).json({
      ok: false,
      error: error.message,
    });
    return;
  }

  response.status(500).json({
    ok: false,
    error: error instanceof Error ? error.message : 'Unknown error',
  });
}

export const api = onRequest(
  {
    region: 'us-central1',
    invoker: 'public',
    secrets: [vapidPrivateKey],
  },
  app,
);

// The same app under another name, called only by a preview build
// (`--dart-define=SHAVTZAK_API_FUNCTION=apiPreview`), so a branch's backend can
// be tried on production data while `api` keeps running main's code. Its push
// subscriptions are marked `preview` (push.ts, PushSite).
export const apiPreview = onRequest(
  {
    region: 'us-central1',
    invoker: 'public',
    secrets: [vapidPrivateKey],
  },
  (request, response) => {
    response.locals['pushSite'] = 'preview';
    app(request, response);
  },
);

// Test-only re-exports. Not part of the public API; used by the *.test.ts files.
export {
  normalizeDayInIsrael as __testNormalizeDayInIsrael,
  constraintMatchesDate as __testConstraintMatchesDate,
  memberAvailableForEvent as __testMemberAvailableForEvent,
  eventStretchFromData as __testEventStretchFromData,
  applySelfEditableFields as __testApplySelfEditableFields,
  teamMemberDocFromJson as __testTeamMemberDocFromJson,
  assignmentDocFromJson as __testAssignmentDocFromJson,
  eventDocFromJson as __testEventDocFromJson,
  requireValidCustomHours as __testRequireValidCustomHours,
  readHoursResolutions as __testReadHoursResolutions,
  hoursResolutionError as __testHoursResolutionError,
  getCollections as __testGetCollections,
};
