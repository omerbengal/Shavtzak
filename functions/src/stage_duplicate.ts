import {Timestamp} from 'firebase-admin/firestore';

import {buildStageImport} from './stage_import';
import {StageDoc} from './stages';
import {TaskActor, TaskDoc, TaskError} from './tasks';

/**
 * Pure rules of `stage.duplicate`: a copy of one stage with all its tasks, in
 * the event that already holds the source. The client sends the copy ready
 * (new ids, the chosen day and hours, the shifted assembly times); it goes
 * through the same builders as a single create, so nothing done and no
 * assignee update can come along. `index.ts` writes it in one transaction.
 */

const ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/;

export type StageDuplicate = {
  sourceStageId: string;
  stage: StageDoc;
  /** Numbered by their place in the payload, which is the source's order. */
  tasks: TaskDoc[];
};

export function buildStageDuplicate(
  payload: Record<string, unknown>,
  ctx: {now: Timestamp; actor: TaskActor},
  eventDays: string[],
): StageDuplicate {
  const rawStage = payload['stage'];
  if (rawStage == null || typeof rawStage !== 'object' || Array.isArray(rawStage)) {
    throw new TaskError(400, 'שלב לא תקין');
  }
  const {stages, tasks} = buildStageImport(
    {
      eventId: (rawStage as Record<string, unknown>)['eventId'],
      stages: [{stage: rawStage, tasks: payload['tasks']}],
    },
    ctx,
    eventDays,
  );
  const stage = stages[0];
  const sourceStageId = payload['sourceStageId'];
  if (
    typeof sourceStageId !== 'string' ||
    !ID_PATTERN.test(sourceStageId) ||
    sourceStageId === stage.id
  ) {
    throw new TaskError(400, 'שלב המקור לא תקין');
  }
  return {
    sourceStageId,
    stage,
    tasks: tasks.map((task, index) => ({...task, order: index})),
  };
}
