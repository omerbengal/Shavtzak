import test from 'node:test';
import assert from 'node:assert/strict';
import {Timestamp} from 'firebase-admin/firestore';
import {
  categoryEventsToResync,
  categoryTracksShamap,
  isShamapTracked,
  keepCategoryShamapFlag,
  shamapCategoryFlagChange,
} from './shamap_category';

const categories = [
  {id: 'on', name: 'מעקב', trackShamapChanges: true},
  {id: 'off', name: 'רגיל', trackShamapChanges: false},
  {id: 'old', name: 'ישנה'},
];

test('categoryTracksShamap reads the flag of the event category', () => {
  assert.equal(categoryTracksShamap(categories, 'on'), true);
  assert.equal(categoryTracksShamap(categories, 'off'), false);
  assert.equal(categoryTracksShamap(categories, 'old'), false);
  assert.equal(categoryTracksShamap(categories, 'missing'), false);
  assert.equal(categoryTracksShamap(categories, null), false);
  assert.equal(categoryTracksShamap(categories, ''), false);
});

test('isShamapTracked: the event switch OR its category switch', () => {
  assert.equal(isShamapTracked({trackShamapChanges: true, categoryId: 'off'}, categories), true);
  assert.equal(isShamapTracked({trackShamapChanges: false, categoryId: 'on'}, categories), true);
  assert.equal(isShamapTracked({categoryId: 'on'}, categories), true);
  assert.equal(isShamapTracked({trackShamapChanges: false, categoryId: 'off'}, categories), false);
  assert.equal(isShamapTracked({trackShamapChanges: false}, categories), false);
  // A string "true" is not a switch.
  assert.equal(isShamapTracked({trackShamapChanges: 'true'}, []), false);
});

test('keepCategoryShamapFlag: an update without the key keeps the stored switch (old builds)', () => {
  assert.deepEqual(
    keepCategoryShamapFlag({id: 'on', trackShamapChanges: true}, {id: 'on', name: 'חדש'}),
    {id: 'on', name: 'חדש', trackShamapChanges: true},
  );
  assert.deepEqual(
    keepCategoryShamapFlag({id: 'on', trackShamapChanges: true}, {id: 'on', trackShamapChanges: false}),
    {id: 'on', trackShamapChanges: false},
  );
  assert.deepEqual(keepCategoryShamapFlag(null, {id: 'x'}), {id: 'x'});
  assert.deepEqual(keepCategoryShamapFlag({id: 'x'}, {id: 'x'}), {id: 'x'});
});

test('shamapCategoryFlagChange: on / off / nothing', () => {
  assert.equal(shamapCategoryFlagChange(null, {trackShamapChanges: true}), 'on');
  assert.equal(shamapCategoryFlagChange({trackShamapChanges: false}, {trackShamapChanges: true}), 'on');
  assert.equal(shamapCategoryFlagChange({trackShamapChanges: true}, {trackShamapChanges: false}), 'off');
  // Deleted for good: its events fall back to their own switch.
  assert.equal(shamapCategoryFlagChange({trackShamapChanges: true}, null), 'off');
  assert.equal(shamapCategoryFlagChange({trackShamapChanges: true}, {trackShamapChanges: true}), null);
  assert.equal(shamapCategoryFlagChange({}, {name: 'x'}), null);
  assert.equal(shamapCategoryFlagChange(null, null), null);
});

// Israel midnight of the given day in winter (UTC+2).
const day = (iso: string) => Timestamp.fromDate(new Date(Date.parse(`${iso}T00:00:00+02:00`)));

test('categoryEventsToResync: on = events not ended yet; off = every event', () => {
  const events = [
    {id: 'past', data: {startDate: day('2026-11-01'), endDate: day('2026-11-02')}},
    {id: 'endsToday', data: {startDate: day('2026-12-01'), endDate: day('2026-12-03')}},
    {id: 'future', data: {startDate: day('2026-12-10'), endDate: day('2026-12-12')}},
    {id: 'oneDayFuture', data: {startDate: day('2026-12-20')}},
    {id: 'noDate', data: {}},
  ];
  assert.deepEqual(
    categoryEventsToResync(events, 'on', '2026-12-03'),
    ['endsToday', 'future', 'oneDayFuture'],
  );
  assert.deepEqual(
    categoryEventsToResync(events, 'off', '2026-12-03'),
    ['past', 'endsToday', 'future', 'oneDayFuture', 'noDate'],
  );
});
