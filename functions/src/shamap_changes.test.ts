import test from 'node:test';
import assert from 'node:assert/strict';
import {Timestamp} from 'firebase-admin/firestore';
import {TaskError} from './tasks';
import {
  ShamapState,
  buildShamapState,
  canHandleShamap,
  deletedEventRows,
  diffShamapState,
  memberDays,
  parseSetHandled,
  stripLocation,
} from './shamap_changes';

const is400 = (e: unknown) => e instanceof TaskError && e.status === 400;
const allNonPermanent = () => true;
const days = (from: string, to: string) => ({from, to});
// Israel midnight of 2026-12-10 / 2026-12-12 (winter, UTC+2).
const event = {
  startDate: Timestamp.fromDate(new Date('2026-12-09T22:00:00Z')),
  endDate: Timestamp.fromDate(new Date('2026-12-11T22:00:00Z')),
  location: 'היכל התרבות||32.07,34.78',
};

test('stripLocation keeps the place name only', () => {
  assert.equal(stripLocation('היכל התרבות||32.07,34.78'), 'היכל התרבות');
  assert.equal(stripLocation('  בסיס  '), 'בסיס');
  assert.equal(stripLocation(null), '');
});

test('memberDays: the event days, or the custom hours days when readable', () => {
  const eventDays = ['2026-12-10', '2026-12-11', '2026-12-12'];
  assert.deepEqual(memberDays(eventDays, null, null), days('2026-12-10', '2026-12-12'));
  assert.deepEqual(
    memberDays(eventDays, '2026-12-11T08:00', '2026-12-11T20:00'),
    days('2026-12-11', '2026-12-11'),
  );
  // An end at exactly midnight does not touch the next day.
  assert.deepEqual(
    memberDays(eventDays, '2026-12-10T18:00', '2026-12-12T00:00'),
    days('2026-12-10', '2026-12-11'),
  );
  // Unreadable hours count as no hours.
  assert.deepEqual(memberDays(eventDays, 'x', '2026-12-11T20:00'), days('2026-12-10', '2026-12-12'));
});

test('buildShamapState: location + one entry per assigned member', () => {
  const state = buildShamapState(event, [
    {teamMemberId: 'a'},
    {teamMemberId: 'a'},
    {teamMemberId: 'b', customStartAt: '2026-12-11T08:00', customEndAt: '2026-12-11T20:00'},
  ]);
  assert.deepEqual(state, {
    location: 'היכל התרבות',
    members: {a: days('2026-12-10', '2026-12-12'), b: days('2026-12-11', '2026-12-11')},
  });
});

const base: ShamapState = {
  location: 'א',
  members: {a: days('2026-12-10', '2026-12-12'), b: days('2026-12-10', '2026-12-12')},
};

test('diff: nothing changed = no rows', () => {
  assert.deepEqual(diffShamapState(base, base, allNonPermanent), []);
});

test('diff: a new member = assigned, with current days and location', () => {
  const next = {...base, members: {...base.members, c: days('2026-12-11', '2026-12-11')}};
  assert.deepEqual(diffShamapState(base, next, allNonPermanent), [{
    memberId: 'c', kind: 'assigned', days: days('2026-12-11', '2026-12-11'), prevDays: null,
    location: 'א', prevLocation: null,
  }]);
});

test('diff: a removed member = unassigned, with the days they had', () => {
  const next = {...base, members: {a: base.members.a}};
  assert.deepEqual(diffShamapState(base, next, allNonPermanent), [{
    memberId: 'b', kind: 'unassigned', days: null, prevDays: days('2026-12-10', '2026-12-12'),
    location: 'א', prevLocation: null,
  }]);
});

test('diff: days moved = days row with before and after', () => {
  const next = {...base, members: {...base.members, a: days('2026-12-11', '2026-12-12')}};
  assert.deepEqual(diffShamapState(base, next, allNonPermanent), [{
    memberId: 'a', kind: 'days', days: days('2026-12-11', '2026-12-12'),
    prevDays: days('2026-12-10', '2026-12-12'), location: 'א', prevLocation: null,
  }]);
});

test('diff: location changed = one row per member still assigned', () => {
  const next = {location: 'ב', members: base.members};
  const rows = diffShamapState(base, next, allNonPermanent);
  assert.deepEqual(rows.map((r) => [r.memberId, r.kind, r.prevLocation, r.location]), [
    ['a', 'location', 'א', 'ב'],
    ['b', 'location', 'א', 'ב'],
  ]);
});

test('diff: a member new to the event while the location changed gets only "assigned"', () => {
  const next = {location: 'ב', members: {c: days('2026-12-10', '2026-12-12')}};
  const rows = diffShamapState({location: 'א', members: {}}, next, allNonPermanent);
  assert.deepEqual(rows.map((r) => [r.memberId, r.kind]), [['c', 'assigned']]);
});

test('diff: location and days changed together = two rows for that member', () => {
  const next = {location: 'ב', members: {a: days('2026-12-11', '2026-12-12')}};
  const rows = diffShamapState({location: 'א', members: {a: base.members.a}}, next, allNonPermanent);
  assert.deepEqual(rows.map((r) => r.kind), ['days', 'location']);
});

test('diff: permanent members never get rows', () => {
  const next = {location: 'ב', members: {c: days('2026-12-10', '2026-12-10')}};
  assert.deepEqual(diffShamapState(base, next, () => false), []);
});

test('deletedEventRows: one eventDeleted row per non-permanent member', () => {
  const rows = deletedEventRows(base, (id) => id === 'b');
  assert.deepEqual(rows, [{
    memberId: 'b', kind: 'eventDeleted', days: null, prevDays: days('2026-12-10', '2026-12-12'),
    location: 'א', prevLocation: null,
  }]);
});

test('canHandleShamap: admins and the shamap switch only', () => {
  assert.equal(canHandleShamap(true, {}), true);
  assert.equal(canHandleShamap(false, {canAccessShamapExport: true}), true);
  assert.equal(canHandleShamap(false, {}), false);
});

test('parseSetHandled checks the id and the flag', () => {
  assert.deepEqual(parseSetHandled({changeId: 'abc_1', handled: true}), {changeId: 'abc_1', handled: true});
  assert.throws(() => parseSetHandled({changeId: '', handled: true}), is400);
  assert.throws(() => parseSetHandled({changeId: 'a/b', handled: true}), is400);
  assert.throws(() => parseSetHandled({changeId: 'abc', handled: 'yes'}), is400);
});

test('eventDocFromJson: trackShamapChanges is written only when sent', async () => {
  const {__testEventDocFromJson: eventDocFromJson} = await import('./index');
  const sent = {
    id: 'e1', name: 'x', startDate: '2026-12-10T00:00:00.000', endDate: '2026-12-10T00:00:00.000',
    createdAt: '2026-12-01T10:00:00.000Z', updatedAt: '2026-12-01T10:00:00.000Z',
  };
  assert.equal('trackShamapChanges' in eventDocFromJson(sent), false);
  assert.equal(eventDocFromJson({...sent, trackShamapChanges: true})['trackShamapChanges'], true);
  assert.equal(eventDocFromJson({...sent, trackShamapChanges: false})['trackShamapChanges'], false);
});
