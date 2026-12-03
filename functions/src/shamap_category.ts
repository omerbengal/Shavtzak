import {Timestamp} from 'firebase-admin/firestore';
import {eventLocalDays} from './stages';

/**
 * The שמ"פ switch of a category (Omer, msgs 8697 / 8702, 03/12/2026): a
 * category marked `trackShamapChanges` tracks every event in it, whatever the
 * event's own switch says. The category wins; with it off each event falls
 * back to its own switch. Pure rules; `index.ts` runs them.
 */

type Doc = Record<string, unknown>;

function flagOf(doc: Doc | null | undefined): boolean {
  return doc?.['trackShamapChanges'] === true;
}

/** Whether the category [categoryId] (from `utilities/Lists`) has its switch on. */
export function categoryTracksShamap(categories: Doc[], categoryId: unknown): boolean {
  if (typeof categoryId !== 'string' || categoryId.length === 0) return false;
  return flagOf(categories.find((item) => item['id'] === categoryId));
}

/** An event is tracked when its own switch or its category's switch is on. */
export function isShamapTracked(event: Doc, categories: Doc[]): boolean {
  return flagOf(event) || categoryTracksShamap(categories, event['categoryId']);
}

/**
 * A `category.update` replaces the stored category whole: one without the
 * key (an older build) keeps the stored switch.
 */
export function keepCategoryShamapFlag(stored: Doc | null, incoming: Doc): Doc {
  if ('trackShamapChanges' in incoming || stored == null || !('trackShamapChanges' in stored)) {
    return incoming;
  }
  return {...incoming, trackShamapChanges: stored['trackShamapChanges']};
}

/** How a category write moved its switch; null = it did not. A deleted category counts as off. */
export function shamapCategoryFlagChange(before: Doc | null, after: Doc | null): 'on' | 'off' | null {
  const was = flagOf(before);
  const now = flagOf(after);
  if (was === now) return null;
  return now ? 'on' : 'off';
}

function millis(value: unknown): number | null {
  return value instanceof Timestamp ? value.toMillis() : null;
}

/**
 * The events of a category to bring up to date after its switch moved.
 * On: those whose last day (Israel) is today or later get a baseline now, so
 * tracking starts at the moment of the switch. Off: every one, so a baseline
 * the category alone kept goes inactive.
 */
export function categoryEventsToResync(
  events: Array<{id: string; data: Doc}>,
  change: 'on' | 'off',
  todayIso: string,
): string[] {
  if (change === 'off') return events.map((event) => event.id);
  const ids: string[] = [];
  for (const event of events) {
    const start = millis(event.data['startDate']);
    if (start == null) continue;
    const days = eventLocalDays(start, millis(event.data['endDate']));
    const last = days[days.length - 1];
    if (last != null && last >= todayIso) ids.push(event.id);
  }
  return ids;
}
