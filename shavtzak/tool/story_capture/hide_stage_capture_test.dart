// Captures the REAL דו יומי editing screen while a stage is hidden, with
// made-up names and tasks. Not part of the test suite: run
// it on purpose, from shavtzak/:
//
//   flutter test tool/story_capture/hide_stage_capture_test.dart --update-goldens
//
// PNGs land in tool/story_capture/out/hide_stage/.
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
      ).copyWith(isHidden: id == 'bake'),
  ];

  testWidgets('hide a stage', (tester) async {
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
    await capture(tester, 'hide_stage/1_shown');
    await tap('edit-stage-hide-ws');
    await frames();
    await capture(tester, 'hide_stage/2_hidden');
    await tester.pump(const Duration(seconds: 5));
    await tap('edit-stage-add');
    await tester.ensureVisible(find.byKey(const Key('stage-form-hidden')));
    await tester.tap(find.byKey(const Key('stage-form-hidden')));
    await tester.pumpAndSettle();
    await capture(tester, 'hide_stage/3_form');
    await tester.pump(const Duration(seconds: 12));
    await tester.tap(find.byKey(const Key('stage-form-cancel')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stage-form-discard-leave')));
    await tester.pumpAndSettle();
    // The same screen on a computer.
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1280, 800) * 2;
    await tester.pumpAndSettle();
    await capture(tester, 'hide_stage/4_wide');
    debugDisableShadows = true;
  });
}
