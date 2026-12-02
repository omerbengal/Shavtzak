import {Timestamp} from 'firebase-admin/firestore';
import {customHoursInterval, wallDayKeysTouched} from './event_stretch';
import {eventLocalDays} from './stages';
import {TaskError} from './tasks';

/**
 * The שמ"פ changes feed ("שינויים לשמ\"פ", 02/12/2026; spec
 * docs/superpowers/specs/2026-12-02-shmp-changes-design.md). An event marked
 * `trackShamapChanges` keeps a baseline in `shamapTracking/<eventId>`: its
 * location and, per assigned member, the days they come. After every write to
 * the event or its assignments the backend diffs that baseline against the
 * live state and writes one `shamapChanges` row per change that touches a
 * NON-permanent member. These are the pure rules; `index.ts` runs them in a
 * transaction.
 */

export type ShamapMemberDays = {from: string; to: string};

export type ShamapState = {
  location: string;
  members: Record<string, ShamapMemberDays>;
};

export type ShamapChangeKind = 'assigned' | 'unassigned' | 'days' | 'location' | 'eventDeleted';

export type ShamapDiffRow = {
  memberId: string;
  kind: ShamapChangeKind;
  /** The member's days after the change; null when they no longer come. */
  days: ShamapMemberDays | null;
  /** The member's days before, for `unassigned`, `days` and `eventDeleted`. */
  prevDays: ShamapMemberDays | null;
  /** The event's location after the change (before, for a removal). */
  location: string;
  /** The location before, for `location` only. */
  prevLocation: string | null;
};

const ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;

/** The place name of a stored location, `Name||lat,lng` without the point. */
export function stripLocation(raw: unknown): string {
  if (typeof raw !== 'string') return '';
  return raw.split('||')[0].trim();
}

/**
 * The days a member comes: the days their custom hours touch when both parse
 * and the end is after the start, else the event's first and last day.
 */
export function memberDays(eventDays: string[], customStart: unknown, customEnd: unknown): ShamapMemberDays {
  const interval = customHoursInterval(customStart, customEnd);
  if (interval != null) {
    const [from, to] = wallDayKeysTouched(interval);
    return {from, to};
  }
  return {from: eventDays[0] ?? '', to: eventDays[eventDays.length - 1] ?? ''};
}

function millis(value: unknown): number | null {
  return value instanceof Timestamp ? value.toMillis() : null;
}

/**
 * The live state of an event: its location and the days of every member
 * assigned in it. A member with several assignments shares one set of hours
 * (the backend enforces it), so the first readable hours win.
 */
export function buildShamapState(
  event: Record<string, unknown>,
  assignments: Array<Record<string, unknown>>,
): ShamapState {
  const start = millis(event['startDate']);
  const eventDays = start == null ? [] : eventLocalDays(start, millis(event['endDate']));
  const members: Record<string, ShamapMemberDays> = {};
  const withHours = new Set<string>();
  for (const assignment of assignments) {
    const memberId = assignment['teamMemberId'];
    if (typeof memberId !== 'string' || memberId.length === 0) continue;
    if (withHours.has(memberId)) continue;
    const hasHours = customHoursInterval(assignment['customStartAt'], assignment['customEndAt']) != null;
    if (members[memberId] != null && !hasHours) continue;
    members[memberId] = memberDays(eventDays, assignment['customStartAt'], assignment['customEndAt']);
    if (hasHours) withHours.add(memberId);
  }
  return {location: stripLocation(event['location']), members};
}

function sameDays(a: ShamapMemberDays, b: ShamapMemberDays): boolean {
  return a.from === b.from && a.to === b.to;
}

/**
 * The changes from [prev] to [next] that touch non-permanent members, in
 * member order: a member new to the event = `assigned` (with the current
 * location, so no separate location row), a member gone = `unassigned`,
 * otherwise moved days = `days` and a new location = `location`.
 */
export function diffShamapState(
  prev: ShamapState,
  next: ShamapState,
  isNonPermanent: (memberId: string) => boolean,
): ShamapDiffRow[] {
  const rows: ShamapDiffRow[] = [];
  const ids = Array.from(new Set([...Object.keys(prev.members), ...Object.keys(next.members)])).sort();
  const locationChanged = prev.location !== next.location;
  for (const memberId of ids) {
    if (!isNonPermanent(memberId)) continue;
    const before = prev.members[memberId] ?? null;
    const after = next.members[memberId] ?? null;
    if (before == null && after != null) {
      rows.push({memberId, kind: 'assigned', days: after, prevDays: null,
        location: next.location, prevLocation: null});
    } else if (before != null && after == null) {
      rows.push({memberId, kind: 'unassigned', days: null, prevDays: before,
        location: prev.location, prevLocation: null});
    } else if (before != null && after != null) {
      if (!sameDays(before, after)) {
        rows.push({memberId, kind: 'days', days: after, prevDays: before,
          location: next.location, prevLocation: null});
      }
      if (locationChanged) {
        rows.push({memberId, kind: 'location', days: after, prevDays: null,
          location: next.location, prevLocation: prev.location});
      }
    }
  }
  return rows;
}

/** One `eventDeleted` row per non-permanent member of a deleted event. */
export function deletedEventRows(
  prev: ShamapState,
  isNonPermanent: (memberId: string) => boolean,
): ShamapDiffRow[] {
  return Object.keys(prev.members).sort()
    .filter(isNonPermanent)
    .map((memberId) => ({memberId, kind: 'eventDeleted' as const, days: null,
      prevDays: prev.members[memberId], location: prev.location, prevLocation: null}));
}

/** A stored baseline, read defensively (a malformed one counts as empty). */
export function stateFromTracking(data: Record<string, unknown> | null | undefined): ShamapState {
  const members: Record<string, ShamapMemberDays> = {};
  const raw = data?.['members'];
  if (raw != null && typeof raw === 'object') {
    for (const [id, value] of Object.entries(raw as Record<string, unknown>)) {
      const entry = value as Record<string, unknown> | null;
      if (entry != null && typeof entry['from'] === 'string' && typeof entry['to'] === 'string') {
        members[id] = {from: entry['from'], to: entry['to']};
      }
    }
  }
  return {location: typeof data?.['location'] === 'string' ? (data['location'] as string) : '', members};
}

/** Who may tick a change: an admin, or a member with the שמ"פ switch. */
export function canHandleShamap(isAdmin: boolean, member: Record<string, unknown>): boolean {
  return isAdmin || member['canAccessShamapExport'] === true;
}

/** The `shamapChange.setHandled` payload, checked. */
export function parseSetHandled(payload: Record<string, unknown>): {changeId: string; handled: boolean} {
  const changeId = payload['changeId'];
  const handled = payload['handled'];
  if (typeof changeId !== 'string' || !ID_PATTERN.test(changeId)) {
    throw new TaskError(400, 'Missing or invalid changeId');
  }
  if (typeof handled !== 'boolean') throw new TaskError(400, 'Missing or invalid handled');
  return {changeId, handled};
}
