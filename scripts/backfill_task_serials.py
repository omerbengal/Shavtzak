"""One-off backfill (Yuval via Omer, 01/12/2026): a running number on every team task.

From the merge on, `teamTask.insert` numbers each new task from the counter
`counters/teamTasks.last` (test: `test_counters`). Older tasks get their
number here: every task with no whole `serial` yet, in `createdAt` order (ties
by id), numbered from `last + 1` on; the counter is then set to the last one.
A number is never changed or reused: a task that already has one is left as is,
so a rerun numbers only what is still missing (a task written by a script, or
created by an older backend in between).

Dry run by default: prints the plan. `--apply` writes everything in ONE commit:
each task with a precondition on its `updateTime` (a task changed in between
fails the commit) and the counter with its own precondition (a task created in
between, which advanced it, fails the commit too). On a failure nothing is
written; run it again.

    python scripts/backfill_task_serials.py --env test             # dry run on test_teamTasks
    python scripts/backfill_task_serials.py --env test --apply
    python scripts/backfill_task_serials.py --env prod             # dry run
    python scripts/backfill_task_serials.py --env prod --apply     # after the deploy, with Omer's OK

Credentials: the Firebase CLI's own login on this machine, as in
`migrate_subtasks_to_tasks.py`.
"""

import argparse
import os
import sys
import urllib.error

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from migrate_subtasks_to_tasks import BASE, Firestore, plain  # noqa: E402

# One commit holds at most 500 writes (tasks + the counter).
MAX_WRITES = 500


def stored_serial(fields):
    """A task's serial: a whole number from 1 up, else None (as the backend reads it)."""
    value = fields.get('serial')
    if value is None:
        return None
    if 'integerValue' in value:
        number = int(value['integerValue'])
        return number if number > 0 else None
    if 'doubleValue' in value:
        number = value['doubleValue']
        return int(number) if float(number).is_integer() and number > 0 else None
    return None


def read_counter(store, name):
    """(last, updateTime) of the counter document; (0, None) when it does not exist."""
    try:
        doc = store._call(f'{BASE}/{name}')
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return 0, None
        raise
    last = stored_serial({'serial': doc.get('fields', {}).get('last')}) or 0
    return last, doc['updateTime']


def time_key(stamp):
    """A REST timestamp ("2026-11-08T08:00:00Z", maybe with up to 9 fraction
    digits) as a string that sorts in time order; none = first."""
    if not stamp:
        return ''
    whole, _, rest = stamp.rstrip('Z').partition('.')
    return f'{whole}.{rest.ljust(9, "0")}'


def plan(tasks, last):
    """[(doc, number)] for every task without a serial, oldest first, from last + 1."""
    missing = [doc for doc in tasks if stored_serial(doc.get('fields', {})) is None]
    missing.sort(key=lambda doc: (
        time_key(plain(doc.get('fields', {}).get('createdAt'))),
        doc['name'].split('/')[-1],
    ))
    return [(doc, last + i + 1) for i, doc in enumerate(missing)]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--env', choices=['test', 'prod'], required=True)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    prefix = 'test_' if args.env == 'test' else ''
    store = Firestore()
    tasks = store.list(f'{prefix}teamTasks')
    counter_name = f'{prefix}counters/teamTasks'
    last, counter_time = read_counter(store, counter_name)
    numbered = [stored_serial(doc.get('fields', {})) for doc in tasks]
    highest = max([n for n in numbered if n is not None], default=0)
    if highest > last:
        # Never hand out a number a task already holds.
        print(f'The counter ({last}) is below the highest stored number ({highest}): starting after it.')
        last = highest
    work = plan(tasks, last)
    print(f'{prefix}teamTasks: {len(tasks)} task(s), {len(tasks) - len(work)} numbered, '
          f'{len(work)} to number; counter {counter_name} = {last}.')
    for doc, number in work:
        fields = doc.get('fields', {})
        print(f'  #{number}  {plain(fields.get("createdAt"))}  "{plain(fields.get("title"))}"')
    if not work:
        print('\nNothing to do.')
        return
    print(f'\nCounter after: {work[-1][1]}.')
    if not args.apply:
        print('\nDry run: nothing written. Add --apply to write.')
        return
    if len(work) + 1 > MAX_WRITES:
        sys.exit(f'{len(work) + 1} writes do not fit one commit ({MAX_WRITES}).')
    writes = [{
        'update': {'name': doc['name'], 'fields': {'serial': {'integerValue': str(number)}}},
        'updateMask': {'fieldPaths': ['serial']},
        'currentDocument': {'updateTime': doc['updateTime']},
    } for doc, number in work]
    full_counter = f'{tasks[0]["name"].split("/documents/")[0]}/documents/{counter_name}'
    writes.append({
        'update': {'name': full_counter, 'fields': {'last': {'integerValue': str(work[-1][1])}}},
        'updateMask': {'fieldPaths': ['last']},
        'currentDocument': {'updateTime': counter_time} if counter_time else {'exists': False},
    })
    try:
        store.commit(writes)
    except urllib.error.HTTPError as error:
        sys.exit(f'Nothing written: {error.code} {error.read().decode()[:300]}\n'
                 'A task or the counter changed while this ran. Run it again.')
    print(f'\nDone: {len(work)} task(s) numbered, counter = {work[-1][1]}.')


if __name__ == '__main__':
    main()
