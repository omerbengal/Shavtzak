import test from 'node:test';
import assert from 'node:assert/strict';
import {Timestamp} from 'firebase-admin/firestore';

import {buildStageDuplicate} from './stage_duplicate';
import {MAX_IMPORT_TASKS} from './stage_import';
import {TaskActor, TaskError} from './tasks';

const now = Timestamp.fromMillis(1_800_000_000_000);
const manager: TaskActor = {memberId: 'm-admin', name: 'מנהל', isAdmin: true, canManageTasks: false, canManageTeamTasks: false};
const ctx = {now, actor: manager};
const days = ['2026-06-15', '2026-06-16'];

function stage(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    id: 's2', eventId: 'e1', title: 'סדנאות', date: '2026-06-16',
    startTime: '10:00', endTime: '12:00', requirements: 'מקרן', hotelLocation: 'לובי', notes: 'הערה',
    contacts: [{id: 'c2', name: 'הלל', phone: '0522010344', role: 'מנהל'}],
    ...overrides,
  };
}

function task(id: string, overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    id, eventId: 'e1', stageId: 's2', title: `משימה ${id}`, description: '',
    assemblyTime: '09:30', assigneeIds: ['m1'], subtasks: [],
    ...overrides,
  };
}

function payload(tasks: unknown[], overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {sourceStageId: 's1', stage: stage(), tasks, ...overrides};
}

function rejects(fn: () => unknown, status: number) {
  assert.throws(fn, (error: unknown) => error instanceof TaskError && error.status === status);
}

test('builds the stage and its tasks, numbered in the order sent', () => {
  const built = buildStageDuplicate(payload([task('t2'), task('t1'), task('t3')]), ctx, days);
  assert.equal(built.sourceStageId, 's1');
  assert.equal(built.stage.id, 's2');
  assert.equal(built.stage.date, '2026-06-16');
  assert.equal(built.stage.contacts[0].name, 'הלל');
  assert.equal(built.stage.createdById, 'm-admin');
  assert.deepEqual(built.tasks.map((t) => [t.id, t.order]), [['t2', 0], ['t1', 1], ['t3', 2]]);
});

test('the copy starts clean: nothing done and no update, hidden stays hidden', () => {
  const built = buildStageDuplicate(payload([task('t1', {
    isHidden: true, isComplete: true, assigneeUpdate: 'כמעט',
    subtasks: [{id: 'a', title: 'תגים', isDone: true}],
  })]), ctx, days);
  const copy = built.tasks[0];
  assert.equal(copy.isHidden, true);
  assert.equal(copy.isComplete, false);
  assert.equal(copy.completedAt, null);
  assert.equal(copy.assigneeUpdate, null);
  assert.deepEqual(copy.subtasks, [{id: 'a', title: 'תגים', isDone: false}]);
});

test('the copy of a hidden stage is hidden; its tasks keep their own flag', () => {
  const built = buildStageDuplicate(
    payload([task('t1'), task('t2', {isHidden: true})], {stage: stage({isHidden: true})}),
    ctx,
    days,
  );
  assert.equal(built.stage.isHidden, true);
  assert.deepEqual(built.tasks.map((t) => t.isHidden), [false, true]);
  assert.equal(buildStageDuplicate(payload([]), ctx, days).stage.isHidden, false);
});

test('a stage with no tasks can be copied', () => {
  assert.equal(buildStageDuplicate(payload([]), ctx, days).tasks.length, 0);
});

test('only a day of the event, and only valid hours', () => {
  rejects(() => buildStageDuplicate(payload([], {stage: stage({date: '2026-06-17'})}), ctx, days), 400);
  rejects(() => buildStageDuplicate(payload([], {stage: stage({endTime: '09:00'})}), ctx, days), 400);
});

test('every task belongs to the new stage and event, with an assignee', () => {
  rejects(() => buildStageDuplicate(payload([task('t1', {stageId: 's1'})]), ctx, days), 400);
  rejects(() => buildStageDuplicate(payload([task('t1', {eventId: 'e2'})]), ctx, days), 400);
  rejects(() => buildStageDuplicate(payload([task('t1', {assigneeIds: []})]), ctx, days), 400);
  rejects(() => buildStageDuplicate(payload([task('t1'), task('t1')]), ctx, days), 400);
});

test('the source is named and is not the copy itself', () => {
  rejects(() => buildStageDuplicate(payload([], {sourceStageId: ''}), ctx, days), 400);
  rejects(() => buildStageDuplicate(payload([], {sourceStageId: 'a/b'}), ctx, days), 400);
  rejects(() => buildStageDuplicate(payload([], {sourceStageId: 's2'}), ctx, days), 400);
});

test('at most what one transaction can write', () => {
  const tooMany = Array.from({length: MAX_IMPORT_TASKS + 1}, (_, i) => task(`t${i}`));
  rejects(() => buildStageDuplicate(payload(tooMany), ctx, days), 400);
});
