import test from 'node:test';
import assert from 'node:assert/strict';
import {
  ShamapOpenRow,
  ShamapState,
  changedAspects,
  isNetZero,
  nowSideFromDoc,
  openRowFromDoc,
  planShamapRows,
} from './shamap_changes';

// One open row per member, net change only (Omer, msgs 8487 / 8491).

const days = (from: string, to: string) => ({from, to});
const all = () => true;
const plan = (
  prev: ShamapState,
  live: ShamapState,
  openRows = new Map<string, ShamapOpenRow>(),
  deleting = false,
  isTracked: (id: string) => boolean = all,
) => planShamapRows({prev, live, deleting, isTracked, openRows});

const full = days('2026-12-10', '2026-12-12');
const oneDay = days('2026-12-11', '2026-12-11');
const empty: ShamapState = {location: 'א', members: {}};
const withC: ShamapState = {location: 'א', members: {c: full}};
const openAssign = (id = 'r1') =>
  new Map([['c', {id, prev: {assigned: false, days: null, location: 'א'}}]]);

test('a first change opens a row from where the member stood', () => {
  assert.deepEqual(plan(empty, withC), [{
    op: 'create', memberId: 'c', eventDeleted: false,
    prev: {assigned: false, days: null, location: 'א'},
    now: {assigned: true, days: full, location: 'א'},
  }]);
});

test('a further change moves the open row, keeping where it started', () => {
  const moved = {location: 'ב', members: {c: full}};
  assert.deepEqual(plan(withC, moved, openAssign()), [{
    op: 'update', id: 'r1', memberId: 'c', eventDeleted: false,
    now: {assigned: true, days: full, location: 'ב'},
  }]);
});

test('custom hours added then removed while open = the row is deleted', () => {
  // Row opened when hours were added (prev = full days)...
  const open = new Map([['c', {id: 'r1', prev: {assigned: true, days: full, location: 'א'}}]]);
  const withHours = {location: 'א', members: {c: oneDay}};
  // ...and the hours are removed again: back to full days.
  assert.deepEqual(plan(withHours, withC, open), [{op: 'delete', id: 'r1', memberId: 'c'}]);
});

test('assigned then removed while open = the row is deleted', () => {
  assert.deepEqual(plan(withC, empty, openAssign()), [{op: 'delete', id: 'r1', memberId: 'c'}]);
});

test('removed with no open row = a removal row', () => {
  const [p] = plan(withC, empty);
  assert.equal(p.op, 'create');
  if (p.op !== 'create') return;
  assert.deepEqual(p.prev, {assigned: true, days: full, location: 'א'});
  assert.equal(p.now.assigned, false);
});

test('event deleted: a member assigned before the row gets eventDeleted', () => {
  const [p] = plan(withC, withC, new Map(), true);
  assert.equal(p.op, 'create');
  if (p.op !== 'create') return;
  assert.equal(p.eventDeleted, true);
  assert.equal(p.now.assigned, false);
});

// Omer, msg 8667: a deleted event is bigger than a removal, every tracked
// member assigned in it gets "האירוע נמחק", even one whose open row only
// said "שובץ" (it replaces that row).
test('event deleted: a member assigned only since the open row gets the row moved to eventDeleted', () => {
  assert.deepEqual(plan(withC, withC, openAssign(), true), [{
    op: 'update', id: 'r1', memberId: 'c', eventDeleted: true,
    now: {assigned: false, days: full, location: 'א'},
  }]);
});

test('event deleted: the row keeps the days the member was assigned at deletion', () => {
  const [p] = plan(withC, withC, new Map(), true);
  assert.equal(p.op, 'create');
  if (p.op !== 'create') return;
  assert.deepEqual(p.now, {assigned: false, days: full, location: 'א'});
});

test('event deleted: a member removed earlier keeps one row, now eventDeleted', () => {
  const removed = new Map([['c', {id: 'r1', prev: {assigned: true, days: full, location: 'א'}}]]);
  assert.deepEqual(plan(withC, empty, removed, true), [{
    op: 'update', id: 'r1', memberId: 'c', eventDeleted: true,
    now: {assigned: false, days: null, location: 'א'},
  }]);
});

test('event deleted: a member added and removed again before it (no row) gets nothing', () => {
  assert.deepEqual(plan(empty, empty, new Map(), true), []);
});

test('event deleted: every tracked member gets exactly one row, untracked none', () => {
  const live: ShamapState = {location: 'א', members: {c: full, d: oneDay, p: full}};
  const plans = plan(live, live, openAssign(), true, (id) => id !== 'p');
  assert.deepEqual(plans.map((x) => [x.op, x.memberId, 'eventDeleted' in x && x.eventDeleted]),
    [['update', 'c', true], ['create', 'd', true]]);
});

test('untracked members (permanent, multi-assignment) get nothing', () => {
  assert.deepEqual(plan(empty, withC, new Map(), false, () => false), []);
});

test('a member the change did not touch keeps their open row as is', () => {
  const live = {location: 'א', members: {c: full, d: full}};
  const rows = plan(withC, live, openAssign());
  assert.deepEqual(rows.map((r) => [r.op, r.memberId]), [['create', 'd']]);
});

test('isNetZero', () => {
  const s = {assigned: true, days: oneDay, location: 'א'};
  assert.equal(isNetZero(s, s, false), true);
  assert.equal(isNetZero(s, {...s, location: 'ב'}, false), false);
  assert.equal(isNetZero(s, {...s, days: full}, false), false);
  assert.equal(isNetZero({assigned: false, days: null, location: 'א'},
    {assigned: false, days: null, location: 'ב'}, false), true);
  assert.equal(isNetZero(s, {assigned: false, days: null, location: 'א'}, true), false);
});

test('openRowFromDoc reads where the row started', () => {
  assert.deepEqual(
    openRowFromDoc('r1', {prevAssigned: true, prevDays: {from: 'a', to: 'b'}, prevLocation: 'א'}),
    {id: 'r1', prev: {assigned: true, days: {from: 'a', to: 'b'}, location: 'א'}},
  );
  assert.deepEqual(openRowFromDoc('r2', {}), {id: 'r2', prev: {assigned: false, days: null, location: ''}});
});

test('changedAspects: each change on its own, so each gets its own who / when', () => {
  const a = {assigned: true, days: full, location: 'א'};
  assert.deepEqual(changedAspects(a, {...a, days: oneDay, location: 'ב'}), ['days', 'location']);
  assert.deepEqual(changedAspects({assigned: false, days: null, location: 'א'}, {...a, location: 'ב'}),
    ['assigned']);
  assert.deepEqual(changedAspects(a, {assigned: false, days: null, location: 'א'}), ['assigned']);
  assert.deepEqual(changedAspects(a, a), []);
});

test('nowSideFromDoc', () => {
  assert.deepEqual(nowSideFromDoc({assigned: true, days: {from: 'a', to: 'b'}, location: 'ב'}),
    {assigned: true, days: {from: 'a', to: 'b'}, location: 'ב'});
});
