// Captures the REAL דו יומי editing screen while a stage and a task are
// duplicated, with made-up names and tasks. Not part of the test suite: run
// it on purpose, from shavtzak/:
//
//   flutter test tool/story_capture/duplicate_stage_capture_test.dart --update-goldens
//
// PNGs land in tool/story_capture/out/duplicate_stage/.
import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/core/theme/app_theme.dart';
import 'package:shavtzak/data/repositories/task_repository.dart';
import 'package:shavtzak/presentation/bloc/task/task_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_state.dart';
import 'package:shavtzak/presentation/screens/task/edit/event_edit_screen.dart';
import 'package:shavtzak/presentation/screens/task/tasks_place.dart';

import '../../test/support/fake_task_import_files.dart';
import '../../test/support/fake_task_repository.dart';
import '../../test/support/task_fixtures.dart';
import 'capture_support.dart';

void main() {
  final first = DateTime(2026, 12, 22);
  final second = DateTime(2026, 12, 23);
  final event = buildEvent(
      name: 'דו יומי מפקדים', startDate: first, endDate: second);
  final noa = buildMember(id: 'n', name: 'נועה כהן');
  final yoav = buildMember(id: 'y', name: 'יואב מזרחי');
  final workshops = buildStage(
    id: 'ws',
    title: 'סדנאות לבחירה',
    date: first,
    startTime: '08:00',
    endTime: '10:00',
    hotelLocation: 'קומת הסדנאות',
  );
  final stages = [
    workshops,
    buildStage(
        id: 'lunch',
        title: 'ארוחת צהריים',
        date: first,
        startTime: '13:00',
        endTime: '14:00'),
    buildStage(id: 'sum', title: 'סיכום', date: second, startTime: '12:00'),
  ];
  final tasks = [
    for (final (id, title, text, who) in [
      ('yoga', 'יוגה', 'מתחילה בשעה 08:00', noa),
      ('pil', 'פילאטיס', 'מתחילה בשעה 08:00', yoav),
      ('bake', 'אפייה', 'להביא סינרים', noa),
    ])
      buildTask(
        id: id,
        title: title,
        description: text,
        stage: workshops,
        assemblyTime: '07:45',
        event: event,
        assigneeIds: [who.id],
        assignees: [who],
      ),
  ];

  testWidgets('duplicate a stage, then a task', (tester) async {
    await loadStoryFonts();
    // Tests draw a shadow as a black frame; the app draws real ones.
    debugDisableShadows = false;
    await phone(tester);
    addTearDown(tester.view.reset);
    final repo = FakeTaskRepository()
      ..assigneesByEvent = {
        'e1': [noa, yoav],
      };
    final bloc = TaskBloc(repository: repo);
    final userBloc = MockUserSelectionBloc();
    addTearDown(() {
      unawaited(bloc.close());
      unawaited(repo.controller.close());
    });
    whenListen(userBloc, const Stream<UserSelectionState>.empty(),
        initialState: UserAuthenticated(
            buildMember(id: 'boss', name: 'מנהלת', isAdmin: true)));
    await tester.pumpWidget(RepositoryProvider<TaskRepository>.value(
      value: repo,
      child: MultiBlocProvider(
        providers: [
          BlocProvider<TaskBloc>.value(value: bloc),
          BlocProvider<UserSelectionBloc>.value(value: userBloc),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          home: EventEditScreen(
            eventId: 'e1',
            place: TasksPlace.standalone,
            clock: () => first,
            importFiles: FakeTaskImportFiles(),
          ),
        ),
      ),
    ));
    await tester.pump();
    void show() => repo.controller.add(TaskBoard(
          tasks: [
            ...tasks,
            for (final copy in repo.duplicatedStages) ...copy.tasks,
          ],
          events: [event],
          stages: [
            ...stages,
            for (final copy in repo.duplicatedStages) copy.stage,
          ],
          members: [noa, yoav],
        ));
    Future<void> tap(String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    // A second of frames: the jump to the copy takes several, and settling
    // would wait for its tint to fade.
    Future<void> frames() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    show();
    await tester.pumpAndSettle();
    await capture(tester, 'duplicate_stage/1_heading');
    await tap('edit-stage-duplicate-ws');
    await tester.enterText(
        find.descendant(
            of: find.byKey(const Key('edit-start')),
            matching: find.byType(EditableText)),
        '14:30');
    await tester.enterText(
        find.descendant(
            of: find.byKey(const Key('edit-end')),
            matching: find.byType(EditableText)),
        '16:30');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await capture(tester, 'duplicate_stage/2_window');
    await tap('stage-duplicate-confirm');
    show();
    await frames();
    await capture(tester, 'duplicate_stage/3_reminder');
    await tester.tap(find.byKey(const Key('stage-copy-reminder-ok')));
    await frames();
    await capture(tester, 'duplicate_stage/4_copy');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    final menu = find.byKey(const Key('edit-task-menu-yoga'));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await capture(tester, 'duplicate_stage/5_menu');
    await tap('edit-task-duplicate');
    await capture(tester, 'duplicate_stage/6_picker');
    await tester.pump(const Duration(seconds: 3));
    debugDisableShadows = true;
  });
}
