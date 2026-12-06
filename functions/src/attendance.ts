import {Timestamp} from 'firebase-admin/firestore';
import {TaskError} from './tasks';
import type {WallInterval} from './event_stretch';

/**
 * Event attendance ("נוכחות באירועים", 02/12/2026): who of an event's assigned
 * members arrived. One document per member per event in `eventAttendance`
 * (`<eventId>_<memberId>`), holding the current state and a log of every mark
 * and unmark. Never deleted. Written only by `attendance.set`; these are its
 * pure rules (injected `now`), `index.ts` runs them in a transaction.
 */

/** The most log entries a document keeps; the oldest go first. */
export const MAX_ATTENDANCE_LOG = 200;

const ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;

export type AttendanceActor = {id: string; name: string};

export type AttendanceLogEntry = {
  arrived: boolean;
  at: Timestamp;
  byId: string;
  byName: string;
};

export type AttendanceDoc = {
  eventId: string;
  memberId: string;
  /** Set only on a "שיבוץ מרובה" member's per-assignment mark. */
  assignmentId?: string;
  arrived: boolean;
  markedAt: Timestamp;
  markedById: string;
  markedByName: string;
  log: AttendanceLogEntry[];
  createdAt: Timestamp;
  updatedAt: Timestamp;
};

/**
 * A "שיבוץ מרובה" member (`allowMultipleAssignments`, one name standing for
 * several people) holding several assignments in an event is ticked per
 * assignment (Omer, 06/12/2026): [assignmentId] names the row. Everyone
 * else is ticked once per event, without it.
 */
export type AttendanceMark = {
  eventId: string;
  memberId: string;
  arrived: boolean;
  assignmentId?: string;
};

export function attendanceDocId(eventId: string, memberId: string, assignmentId?: string): string {
  return assignmentId == null
    ? `${eventId}_${memberId}`
    : `${eventId}_${memberId}_${assignmentId}`;
}

/** Who may mark: an admin, or a member with "גישה למסך נוכחות". */
export function canMarkAttendance(isAdmin: boolean, member: Record<string, unknown>): boolean {
  return isAdmin || member['canAccessAttendance'] === true;
}

/**
 * Who may tick others on `attendance.set`: a "manager" (admin or "גישה למסך
 * נוכחות", any assigned member of an event running today), or a "checker":
 * a permanent member ("פקח" on their own card, Omer msg 8641), only in an
 * event they are assigned to and only inside its stretch (checked by the
 * caller). Null = no one.
 */
export function attendanceRole(
  isAdmin: boolean,
  member: Record<string, unknown>,
): 'manager' | 'checker' | null {
  if (canMarkAttendance(isAdmin, member)) return 'manager';
  return member['isPermanent'] === true ? 'checker' : null;
}

const israelDate = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Asia/Jerusalem',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
});

/** Today's Israel calendar day, `yyyy-MM-dd`. */
export function israelToday(nowMillis: number): string {
  return israelDate.format(new Date(nowMillis));
}

/** Whether [today] is one of an event's days ([eventLocalDays]). */
export function isEventDayToday(days: string[], today: string): boolean {
  return days.includes(today);
}

const israelWallParts = new Intl.DateTimeFormat('en-US', {
  timeZone: 'Asia/Jerusalem',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  hourCycle: 'h23',
});

/**
 * [nowMillis] on the Israel wall clock, in minutes since 1970-01-01 00:00 of
 * that clock: the scale of `event_stretch.ts`'s WallInterval.
 */
export function israelWallMinutes(nowMillis: number): number {
  const parts: Record<string, number> = {};
  for (const part of israelWallParts.formatToParts(new Date(nowMillis))) {
    if (part.type !== 'literal') parts[part.type] = Number(part.value);
  }
  return Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute) / 60000;
}

/**
 * How long before the event's assembly the self check-in and the 👮🏻 marking
 * open (Omer, 06/12/2026: two hours). Twin of `selfCheckInLead` in
 * `attendance_rules.dart`.
 */
export const SELF_CHECK_IN_LEAD_MINUTES = 120;

/**
 * Self check-in ("סימון הגעה" in השיבוצים שלי, 03/12/2026) and the 👮🏻
 * marking: open from [SELF_CHECK_IN_LEAD_MINUTES] before the event's assembly
 * up to its estimated team end (the stretch, also for a member with hours of
 * their own, Omer's choice), half-open.
 */
export function isSelfCheckInOpen(stretch: WallInterval, nowWallMinutes: number): boolean {
  return stretch.start - SELF_CHECK_IN_LEAD_MINUTES <= nowWallMinutes &&
    nowWallMinutes < stretch.end;
}

/** The `attendance.selfMark` payload, checked: the event only (the member is the caller). */
export function parseSelfMark(payload: Record<string, unknown>): {eventId: string} {
  const eventId = payload['eventId'];
  if (typeof eventId !== 'string' || !ID_PATTERN.test(eventId)) {
    throw new TaskError(400, 'Missing or invalid eventId');
  }
  return {eventId};
}

/** The `attendance.set` payload, checked. */
export function parseAttendanceMark(payload: Record<string, unknown>): AttendanceMark {
  const eventId = payload['eventId'];
  const memberId = payload['memberId'];
  const arrived = payload['arrived'];
  if (typeof eventId !== 'string' || !ID_PATTERN.test(eventId)) {
    throw new TaskError(400, 'Missing or invalid eventId');
  }
  if (typeof memberId !== 'string' || !ID_PATTERN.test(memberId)) {
    throw new TaskError(400, 'Missing or invalid memberId');
  }
  if (typeof arrived !== 'boolean') {
    throw new TaskError(400, 'Missing or invalid arrived');
  }
  const assignmentId = payload['assignmentId'];
  if (assignmentId == null) return {eventId, memberId, arrived};
  if (typeof assignmentId !== 'string' || !ID_PATTERN.test(assignmentId)) {
    throw new TaskError(400, 'Missing or invalid assignmentId');
  }
  return {eventId, memberId, arrived, assignmentId};
}

/**
 * The next document after [mark] by [actor], or null when [existing] already
 * holds that state (two markers at once, a double tap): nothing to write.
 */
export function applyAttendanceMark(
  existing: Record<string, unknown> | null,
  mark: AttendanceMark,
  actor: AttendanceActor,
  nowMillis: number,
): AttendanceDoc | null {
  const wasArrived = existing?.['arrived'] === true;
  if (existing != null && wasArrived === mark.arrived) return null;
  if (existing == null && !mark.arrived) return null;

  const now = Timestamp.fromMillis(nowMillis);
  const previousLog = Array.isArray(existing?.['log'])
    ? (existing!['log'] as AttendanceLogEntry[])
    : [];
  const log = [
    ...previousLog,
    {arrived: mark.arrived, at: now, byId: actor.id, byName: actor.name},
  ].slice(-MAX_ATTENDANCE_LOG);
  const createdAt = existing?.['createdAt'] instanceof Timestamp
    ? (existing['createdAt'] as Timestamp)
    : now;

  return {
    eventId: mark.eventId,
    memberId: mark.memberId,
    ...(mark.assignmentId == null ? {} : {assignmentId: mark.assignmentId}),
    arrived: mark.arrived,
    markedAt: now,
    markedById: actor.id,
    markedByName: actor.name,
    log,
    createdAt,
    updatedAt: now,
  };
}
