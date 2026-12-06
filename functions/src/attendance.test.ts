import test from 'node:test';
import assert from 'node:assert/strict';
import {Timestamp} from 'firebase-admin/firestore';
import {TaskError} from './tasks';
import {
  MAX_ATTENDANCE_LOG,
  applyAttendanceMark,
  attendanceDocId,
  canMarkAttendance,
  isEventDayToday,
  israelToday,
  israelWallMinutes,
  isSelfCheckInOpen,
  parseAttendanceMark,
  parseSelfMark,
  attendanceRole,
} from './attendance';
import {formatWallMinutes} from './event_stretch';

const is400 = (e: unknown) => e instanceof TaskError && e.status === 400;
const actor = {id: 'm1', name: 'דנה'};
const other = {id: 'm2', name: 'יובל'};
const mark = (arrived: boolean) => ({eventId: 'e1', memberId: 'p1', arrived});

test('attendanceDocId joins the event and the member', () => {
  assert.equal(attendanceDocId('e1', 'p1'), 'e1_p1');
});

test('canMarkAttendance: admins and members with the switch only', () => {
  assert.equal(canMarkAttendance(true, {}), true);
  assert.equal(canMarkAttendance(false, {canAccessAttendance: true}), true);
  assert.equal(canMarkAttendance(false, {canAccessAttendance: false}), false);
  assert.equal(canMarkAttendance(false, {}), false);
});

test('israelToday reads the Israel calendar day, not UTC', () => {
  // 2026-12-02 22:30 UTC = 2026-12-03 00:30 in Israel (winter, UTC+2).
  assert.equal(israelToday(Date.parse('2026-12-02T22:30:00Z')), '2026-12-03');
  assert.equal(israelToday(Date.parse('2026-12-02T21:59:00Z')), '2026-12-02');
});

test('isEventDayToday: any day of the event, nothing before or after', () => {
  const days = ['2026-12-02', '2026-12-03'];
  assert.equal(isEventDayToday(days, '2026-12-02'), true);
  assert.equal(isEventDayToday(days, '2026-12-03'), true);
  assert.equal(isEventDayToday(days, '2026-12-01'), false);
  assert.equal(isEventDayToday(days, '2026-12-04'), false);
});

test('parseAttendanceMark refuses a bad payload', () => {
  assert.deepEqual(parseAttendanceMark({eventId: 'e1', memberId: 'p1', arrived: true}), mark(true));
  assert.throws(() => parseAttendanceMark({memberId: 'p1', arrived: true}), is400);
  assert.throws(() => parseAttendanceMark({eventId: 'e1', memberId: 'a/b', arrived: true}), is400);
  assert.throws(() => parseAttendanceMark({eventId: 'e1', memberId: 'p1', arrived: 'yes'}), is400);
});

test('a first mark creates the document with one log entry', () => {
  const doc = applyAttendanceMark(null, mark(true), actor, 1000)!;
  assert.equal(doc.arrived, true);
  assert.equal(doc.markedById, 'm1');
  assert.equal(doc.markedByName, 'דנה');
  assert.equal(doc.markedAt.toMillis(), 1000);
  assert.equal(doc.createdAt.toMillis(), 1000);
  assert.equal(doc.log.length, 1);
  assert.deepEqual(
    {arrived: doc.log[0].arrived, byId: doc.log[0].byId, at: doc.log[0].at.toMillis()},
    {arrived: true, byId: 'm1', at: 1000},
  );
});

test('setting the state the document already has writes nothing', () => {
  const doc = applyAttendanceMark(null, mark(true), actor, 1000)!;
  assert.equal(applyAttendanceMark(doc, mark(true), other, 2000), null);
  // Unmarking someone never marked is nothing too.
  assert.equal(applyAttendanceMark(null, mark(false), actor, 1000), null);
});

test('an unmark keeps the history and the creation time', () => {
  const first = applyAttendanceMark(null, mark(true), actor, 1000)!;
  const second = applyAttendanceMark(first, mark(false), other, 2000)!;
  assert.equal(second.arrived, false);
  assert.equal(second.markedByName, 'יובל');
  assert.equal(second.createdAt.toMillis(), 1000);
  assert.deepEqual(second.log.map((e) => [e.arrived, e.byId]), [[true, 'm1'], [false, 'm2']]);
});

test('the log keeps only the newest entries', () => {
  const log = Array.from({length: MAX_ATTENDANCE_LOG}, (_, i) => ({
    arrived: i % 2 === 0,
    at: Timestamp.fromMillis(i),
    byId: `x${i}`,
    byName: 'x',
  }));
  const existing = {arrived: false, log, createdAt: Timestamp.fromMillis(0)};
  const next = applyAttendanceMark(existing, mark(true), actor, 99999)!;
  assert.equal(next.log.length, MAX_ATTENDANCE_LOG);
  assert.equal(next.log[0].byId, 'x1');
  assert.equal(next.log[next.log.length - 1].byId, 'm1');
});

// ---- Self check-in ("סימון הגעה" in השיבוצים שלי, 03/12/2026) ----

test('israelWallMinutes reads the Israel wall clock, in winter and in summer', () => {
  // Winter, UTC+2.
  assert.equal(formatWallMinutes(israelWallMinutes(Date.parse('2026-12-02T22:30:00Z'))), '2026-12-03T00:30');
  // Summer, UTC+3.
  assert.equal(formatWallMinutes(israelWallMinutes(Date.parse('2026-07-01T05:15:00Z'))), '2026-07-01T08:15');
});

const wall = (moment: string) => Date.parse(`${moment}:00Z`) / 60000;

test('isSelfCheckInOpen: from two hours before the assembly up to the team end', () => {
  const window = {start: wall('2026-12-03T07:00'), end: wall('2026-12-03T17:00')};
  assert.equal(isSelfCheckInOpen(window, wall('2026-12-03T04:59')), false);
  assert.equal(isSelfCheckInOpen(window, wall('2026-12-03T05:00')), true);
  assert.equal(isSelfCheckInOpen(window, wall('2026-12-03T07:00')), true);
  assert.equal(isSelfCheckInOpen(window, wall('2026-12-03T12:00')), true);
  assert.equal(isSelfCheckInOpen(window, wall('2026-12-03T17:00')), false);
});

test('parseSelfMark takes only the event id', () => {
  assert.deepEqual(parseSelfMark({eventId: 'e1'}), {eventId: 'e1'});
  assert.throws(() => parseSelfMark({}), is400);
  assert.throws(() => parseSelfMark({eventId: 'a/b'}), is400);
});

test('the self check-in window on a real event document: two hours before assembly to team end, Israel time', async () => {
  const {__testEventStretchFromData: stretchOf} = await import('./index');
  // 03/12/2026 (winter, UTC+2), stored as Israel midnight.
  const event = {
    startDate: Timestamp.fromDate(new Date('2026-12-02T22:00:00Z')),
    endDate: Timestamp.fromDate(new Date('2026-12-02T22:00:00Z')),
    assemblyTime: '07:00',
    startTime: '08:00',
    endTime: '16:00',
    teamEndTime: '17:00',
  };
  const at = (utc: string) => isSelfCheckInOpen(stretchOf(event), israelWallMinutes(Date.parse(utc)));
  assert.equal(at('2026-12-03T02:59:00Z'), false); // 04:59
  assert.equal(at('2026-12-03T03:00:00Z'), true); // 05:00, two hours before
  assert.equal(at('2026-12-03T05:00:00Z'), true); // 07:00 assembly
  assert.equal(at('2026-12-03T14:59:00Z'), true); // 16:59
  assert.equal(at('2026-12-03T15:00:00Z'), false); // 17:00 team end
});

test('a multi-day event stays open through the nights, to the last day team end', async () => {
  const {__testEventStretchFromData: stretchOf} = await import('./index');
  const event = {
    startDate: Timestamp.fromDate(new Date('2026-12-02T22:00:00Z')), // 03/12
    endDate: Timestamp.fromDate(new Date('2026-12-03T22:00:00Z')), // 04/12
    assemblyTime: '18:00',
    teamEndTime: '12:00',
  };
  const at = (utc: string) => isSelfCheckInOpen(stretchOf(event), israelWallMinutes(Date.parse(utc)));
  assert.equal(at('2026-12-03T13:59:00Z'), false); // 03/12 15:59
  assert.equal(at('2026-12-03T14:00:00Z'), true); // 03/12 16:00, two hours before
  assert.equal(at('2026-12-03T23:30:00Z'), true); // 04/12 01:30
  assert.equal(at('2026-12-04T09:59:00Z'), true); // 04/12 11:59
  assert.equal(at('2026-12-04T10:00:00Z'), false); // 04/12 12:00
});

// ---- The "פקח" (permanent member checker, Omer msg 8641) ----

test('attendanceRole: managers first, then a permanent member, else nobody', () => {
  assert.equal(attendanceRole(true, {}), 'manager');
  assert.equal(attendanceRole(false, {canAccessAttendance: true, isPermanent: true}), 'manager');
  assert.equal(attendanceRole(false, {isPermanent: true}), 'checker');
  assert.equal(attendanceRole(false, {isPermanent: false}), null);
  assert.equal(attendanceRole(false, {}), null);
});

// A "שיבוץ מרובה" member is ticked per assignment (06/12/2026).

test('attendanceDocId adds the assignment for a per-assignment row', () => {
  assert.equal(attendanceDocId('e1', 'p1', 'a7'), 'e1_p1_a7');
});

test('parseAttendanceMark reads an optional assignmentId', () => {
  assert.deepEqual(
    parseAttendanceMark({eventId: 'e1', memberId: 'p1', arrived: true, assignmentId: 'a7'}),
    {eventId: 'e1', memberId: 'p1', arrived: true, assignmentId: 'a7'},
  );
  assert.throws(
    () => parseAttendanceMark({eventId: 'e1', memberId: 'p1', arrived: true, assignmentId: 'a/b'}),
    is400,
  );
});

test('applyAttendanceMark keeps the assignment on its document', () => {
  const doc = applyAttendanceMark(
    null,
    {eventId: 'e1', memberId: 'p1', arrived: true, assignmentId: 'a7'},
    {id: 'x', name: 'דנה'},
    Date.UTC(2026, 11, 6, 8),
  );
  assert.equal(doc?.assignmentId, 'a7');
  const plain = applyAttendanceMark(null, {eventId: 'e1', memberId: 'p1', arrived: true},
    {id: 'x', name: 'דנה'}, Date.UTC(2026, 11, 6, 8));
  assert.equal(plain != null && 'assignmentId' in plain, false);
});
