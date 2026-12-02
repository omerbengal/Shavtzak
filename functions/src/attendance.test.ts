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
  parseAttendanceMark,
} from './attendance';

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
