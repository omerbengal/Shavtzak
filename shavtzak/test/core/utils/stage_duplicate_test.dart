import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/utils/stage_duplicate.dart';
import 'package:shavtzak/core/utils/task_utils.dart';
import 'package:shavtzak/domain/entities/stage.dart';
import 'package:shavtzak/domain/entities/subtask.dart';
import 'package:shavtzak/domain/entities/task_item.dart';

import '../../support/task_fixtures.dart';

void main() {
  final now = DateTime(2026, 10, 10, 10);
  final tue = DateTime(2026, 10, 20);
  final wed = DateTime(2026, 10, 21);
  final dana = buildMember(id: 'm1', name: 'דנה');
  final yoav = buildMember(id: 'm2', name: 'יואב');

  final source = buildStage(
    id: 's1',
    title: 'סדנאות לבחירה',
    date: tue,
    startTime: '08:00',
    endTime: '10:00',
    requirements: 'מקרן',
    hotelLocation: 'לובי',
    notes: 'להגיע מוקדם',
    contacts: const [
      StageContact(id: 'c1', name: 'הלל', phone: '0522010344', role: 'מנהל'),
    ],
  );

  TaskItem task(
    String id, {
    String? at,
    String description = '',
    Stage? stage,
  }) =>
      buildTask(
        id: id,
        title: 'משימה $id',
        description: description,
        stage: stage ?? source,
        assemblyTime: at,
        assignees: [dana],
      );

  StageCopy copy(
    List<TaskItem> tasks, {
    Stage? from,
    DateTime? day,
    String? start = '08:00',
    String? end = '10:00',
  }) {
    var counter = 0;
    return copyStage(
      from ?? source,
      tasks: tasks,
      day: day ?? tue,
      startTime: start,
      endTime: end,
      currentUserId: 'boss',
      now: now,
      newId: () => 'id${counter++}',
    );
  }

  group('the start difference', () {
    test('is new start minus old start', () {
      expect(startShift('08:00', '14:30'), 390);
      expect(startShift('14:30', '08:00'), -390);
      expect(startShift('08:00', '08:00'), 0);
    });

    test('is none when either side has no start', () {
      expect(startShift(null, '08:00'), isNull);
      expect(startShift('08:00', null), isNull);
      expect(startShift('08:00', ''), isNull);
    });

    test('moves a time, or empties one that leaves the day', () {
      expect(shiftTime('07:45', 390), '14:15');
      expect(shiftTime('08:00', -480), '00:00');
      expect(shiftTime('23:00', 59), '23:59');
      expect(shiftTime('07:45', -480), isNull);
      expect(shiftTime('23:00', 60), isNull);
    });
  });

  group('copying a stage', () {
    test('every detail is kept, with new ids and the chosen day and hours', () {
      final result = copy(const [], day: wed, start: '14:30', end: '16:30');
      final stage = result.copy.stage;
      expect(stage.id, isNot(source.id));
      expect(stage.eventId, source.eventId);
      expect(stage.title, 'סדנאות לבחירה');
      expect(stage.date, wed);
      expect(stage.startTime, '14:30');
      expect(stage.endTime, '16:30');
      expect(stage.requirements, 'מקרן');
      expect(stage.hotelLocation, 'לובי');
      expect(stage.notes, 'להגיע מוקדם');
      expect(stage.contacts.single.id, isNot('c1'));
      expect(stage.contacts.single.copyWith(id: 'c1'), source.contacts.single);
    });

    test('assembly times move by the start difference', () {
      final result = copy([task('a', at: '07:45'), task('b', at: '09:00')],
          start: '14:30', end: '15:00');
      expect([for (final t in result.copy.tasks) t.assemblyTime],
          ['14:15', '15:30']);
    });

    test('only the end changed: the times stay', () {
      final result = copy([task('a', at: '07:45')], end: '13:00');
      expect(result.copy.tasks.single.assemblyTime, '07:45');
      expect(result.copy.stage.endTime, '13:00');
    });

    test('only the day changed: the times stay', () {
      final result = copy([task('a', at: '07:45')], day: wed);
      expect(result.copy.tasks.single.assemblyTime, '07:45');
      expect(result.copy.tasks.single.dueAt, DateTime(2026, 10, 21, 7, 45));
    });

    test('no start on either side: the times stay', () {
      final untimed = buildStage(id: 's0', date: tue);
      expect(
        copy([task('a', at: '07:45', stage: untimed)],
                from: untimed, start: '14:00', end: null)
            .copy
            .tasks
            .single
            .assemblyTime,
        '07:45',
      );
      expect(
        copy([task('a', at: '07:45')], start: null, end: null)
            .copy
            .tasks
            .single
            .assemblyTime,
        '07:45',
      );
    });

    test('a time that leaves the day is emptied and listed', () {
      final result =
          copy([task('a', at: '07:45'), task('b', at: '09:00')], start: '00:10');
      expect(result.copy.tasks[0].assemblyTime, isNull);
      expect(result.copy.tasks[1].assemblyTime, '01:10');
      expect(result.toCheck.single.title, 'משימה a');
      expect(result.toCheck.single.emptiedTime, '07:45');
      expect(result.toCheck.single.timeTexts, isEmpty);
    });

    test('a description with a time is copied as it is and listed', () {
      const text = 'להביא מזרנים\nמתחילה בשעה 08:00';
      final result = copy([
        task('a', at: '07:45', description: text),
        task('b', at: '07:45', description: 'להביא 12 מזרנים'),
      ], start: '14:30');
      expect(result.copy.tasks.first.description, text);
      expect(result.toCheck.single.title, 'משימה a');
      expect(result.toCheck.single.timeTexts, ['מתחילה בשעה 08:00']);
      expect(result.toCheck.single.emptiedTime, isNull);
    });

    test('nothing to check: an empty list', () {
      expect(copy([task('a', at: '07:45')], start: '14:30').toCheck, isEmpty);
    });

    test('the copy of a hidden stage is hidden, its tasks as they were', () {
      final result = copyStage(
        source.copyWith(isHidden: true),
        tasks: [task('a'), task('b').copyWith(isHidden: true)],
        day: source.date,
        startTime: source.startTime,
        endTime: source.endTime,
        currentUserId: 'm1',
        now: now,
      );
      expect(result.copy.stage.isHidden, isTrue);
      expect(result.copy.tasks.map((t) => t.isHidden), [false, true]);
    });

    test('tasks start clean, hidden stays hidden, the order is kept', () {
      final done = buildTask(
        id: 'a',
        title: 'ת',
        stage: source,
        assemblyTime: '07:45',
        assigneeIds: const ['m1', 'm2'],
        assignees: [dana, yoav],
        isComplete: true,
        completedAt: now,
        completedById: 'm1',
        assigneeUpdate: 'כמעט',
        assigneeUpdateById: 'm1',
        subtasks: const [Subtask(id: 'x', title: 'תגים', isDone: true)],
      ).copyWith(isHidden: true, order: 0);
      // Dragged before a title that sorts first.
      final second = task('b', at: '07:45').copyWith(title: 'א', order: 1);
      final result = copy([done, second]);
      final first = result.copy.tasks.first;
      expect(first.id, isNot('a'));
      expect(first.stageId, result.copy.stage.id);
      expect(first.title, 'ת');
      expect(first.assigneeIds, ['m1', 'm2']);
      expect(first.isHidden, isTrue);
      expect(first.isComplete, isFalse);
      expect(first.completedAt, isNull);
      expect(first.assigneeUpdate, isNull);
      expect(first.subtasks.single.id, isNot('x'));
      expect(first.subtasks.single.title, 'תגים');
      expect(first.subtasks.single.isDone, isFalse);
      expect([for (final t in sortTasks(result.copy.tasks)) t.title],
          ['ת', 'א']);
      final ids = [
        result.copy.stage.id,
        for (final t in result.copy.tasks) t.id,
      ];
      expect(ids.toSet(), hasLength(ids.length));
    });
  });

  test('a copied task keeps its time and gets the chosen stage', () {
    var counter = 0;
    final target = buildStage(id: 's2', date: wed, startTime: '14:00');
    final result = copyTask(
      task('a', at: '07:45', description: 'בשעה 08:00')
          .copyWith(order: 3, isComplete: true),
      to: target,
      currentUserId: 'boss',
      now: now,
      newId: () => 'id${counter++}',
    );
    expect(result.id, 'id0');
    expect(result.stageId, 's2');
    expect(result.assemblyTime, '07:45');
    expect(result.description, 'בשעה 08:00');
    expect(result.order, isNull);
    expect(result.isComplete, isFalse);
  });

  test('someone deleted is left out; a task left with nobody is named', () {
    final half = buildTask(
        id: 'a', assigneeIds: const ['gone', 'm1'], assignees: [dana]);
    final orphan =
        buildTask(id: 'b', title: 'פירוק', assigneeIds: const ['gone']);
    expect(copy([half]).copy.tasks.single.assigneeIds, ['m1']);
    expect(duplicateBlocker([half]), isNull);
    expect(duplicateBlocker([half, orphan]), contains('"פירוק"'));
  });

  group('clock times in a description', () {
    test('are found in their own line', () {
      expect(timeTexts('מתחילה בשעה 08:00'), ['מתחילה בשעה 08:00']);
      expect(timeTexts('א\n  8:30-9:45 הכנה \nב\nעד 23:59.'),
          ['8:30-9:45 הכנה', 'עד 23:59.']);
      expect(timeTexts('להתייצב בשעה 8 בלובי'), ['להתייצב בשעה 8 בלובי']);
      expect(timeTexts('משעה 9.30'), ['משעה 9.30']);
    });

    test('numbers, dates and phones are not times', () {
      for (final text in [
        '',
        'להביא 12 כיסאות',
        'ב-20.10 או 20/10/26',
        '050-1234567',
        'יחס 25:70',
        'שעתיים לפני',
        '1:2',
      ]) {
        expect(timeTexts(text), isEmpty, reason: text);
      }
    });

    test('a long line is cut round the time', () {
      final text = '${'מילה ' * 30}בשעה 08:00 ${'מילה ' * 30}';
      final found = timeTexts(text).single;
      expect(found, contains('בשעה 08:00'));
      expect(found.length, lessThan(90));
      expect(found, startsWith('…'));
      expect(found, endsWith('…'));
    });
  });
}
