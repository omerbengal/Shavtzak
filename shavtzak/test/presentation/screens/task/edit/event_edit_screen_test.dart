import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shavtzak/data/repositories/task_repository.dart';
import 'package:shavtzak/domain/entities/stage.dart';
import 'package:shavtzak/domain/entities/subtask.dart';
import 'package:shavtzak/domain/entities/task_item.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/bloc/task/task_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_bloc.dart';
import 'package:shavtzak/presentation/bloc/user_selection/user_selection_state.dart';
import 'package:shavtzak/presentation/screens/task/edit/event_edit_screen.dart';
import 'package:shavtzak/presentation/screens/task/tasks_place.dart';

import '../../../../support/event_tasks_harness.dart';
import '../../../../support/fake_task_import_files.dart';
import '../../../../support/fake_task_repository.dart';
import '../../../../support/sample_event.dart';
import '../../../../support/task_fixtures.dart';

void main() {
  final admin = buildMember(id: 'boss', name: 'מנהלת', isAdmin: true);
  final member = buildMember(id: 'm1', name: 'דנה');

  final detailedWs = buildStage(
    id: 'ws',
    title: 'סדנאות',
    date: sampleTue,
    startTime: '14:30',
    endTime: '17:00',
    hotelLocation: 'חדרי הסדנה',
    notes: 'להגיע מוקדם',
    requirements: 'מקרן ומסך',
    contacts: const [
      StageContact(id: 'c1', name: 'הלל', role: 'מנהל', phone: '0522010344'),
    ],
  );

  TaskBoard board([
    List<TaskItem>? tasks,
    Set<String> hiddenStages = const {},
  ]) =>
      TaskBoard(
        tasks: tasks ?? sampleTasks,
        events: [sampleEvent],
        stages: [
          for (final stage in sampleStages)
            (stage.id == 'ws' ? detailedWs : stage)
                .copyWith(isHidden: hiddenStages.contains(stage.id)),
        ],
        members: [sDana, sYoav],
      );

  Future<FakeTaskRepository> pump(
    WidgetTester tester, {
    TeamMember? user,
    Size size = const Size(1280, 3200),
    List<TaskItem>? tasks,
    Set<String> hiddenStages = const {},
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = FakeTaskRepository()
      ..assigneesByEvent = {
        'e1': [sDana, sYoav],
      };
    final bloc = TaskBloc(repository: repo);
    final userBloc = MockUserSelectionBloc();
    addTearDown(() {
      unawaited(bloc.close());
      if (!repo.controller.isClosed) unawaited(repo.controller.close());
    });
    whenListen(
      userBloc,
      const Stream<UserSelectionState>.empty(),
      initialState: UserAuthenticated(user ?? admin),
    );
    const place = TasksPlace.standalone;
    await tester.pumpWidget(RepositoryProvider<TaskRepository>.value(
      value: repo,
      child: MultiBlocProvider(
        providers: [
          BlocProvider<TaskBloc>.value(value: bloc),
          BlocProvider<UserSelectionBloc>.value(value: userBloc),
        ],
        child: MaterialApp.router(
          routerConfig: GoRouter(
            initialLocation: place.editRoute('e1'),
            routes: [
              GoRoute(
                path: place.listRoute,
                builder: (context, state) => const Text('list'),
                routes: [
                  GoRoute(
                    path: ':eventId',
                    builder: (context, state) =>
                        const Scaffold(body: Text('מסך האירוע')),
                    routes: [
                      GoRoute(
                        path: 'edit',
                        builder: (context, state) => EventEditScreen(
                          eventId: state.pathParameters['eventId']!,
                          place: place,
                          clock: () => sampleNow,
                          importFiles: FakeTaskImportFiles(),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    repo.controller.add(board(tasks, hiddenStages));
    await tester.pump();
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets('manager sees every stage and task detail', (tester) async {
    await pump(tester);
    expect(find.byKey(const Key('edit-stage-ws')), findsOneWidget);
    expect(find.text('חדרי הסדנה'), findsOneWidget);
    expect(find.text('להגיע מוקדם'), findsOneWidget);
    expect(find.text('מקרן ומסך'), findsOneWidget);
    expect(find.byKey(const Key('edit-contact-chip-c1')), findsOneWidget);
    expect(find.byKey(const Key('edit-task-row-ws-later')), findsOneWidget);
    expect(find.text('חלוקת ערכות למשתתפים'), findsOneWidget);
    // Not a progress screen.
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('non-manager sees אין הרשאה', (tester) async {
    await pump(tester, user: member);
    expect(find.byKey(const Key('edit-no-access')), findsOneWidget);
    expect(find.byKey(const Key('edit-list')), findsNothing);
  });

  testWidgets('editing a title dispatches UpdateTask with the new title',
      (tester) async {
    final repo = await pump(tester);
    await tester.tap(find.text('חלוקת ערכות למשתתפים'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-text')), 'ערכות חדשות');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(repo.updatedTasks.single.id, 'ws-later');
    expect(repo.updatedTasks.single.title, 'ערכות חדשות');
    // Shown at once, before the stream brings it back.
    expect(find.text('ערכות חדשות'), findsOneWidget);
  });

  testWidgets('two quick edits build on each other', (tester) async {
    final repo = await pump(tester);
    await tester.tap(find.text('חלוקת ערכות למשתתפים'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-text')), 'ערכות');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-task-description-ws-later')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-text')), 'בכניסה');
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(repo.updatedTasks, hasLength(2));
    expect(repo.updatedTasks.last.title, 'ערכות');
    expect(repo.updatedTasks.last.description, 'בכניסה');
  });

  testWidgets('a refused save puts the stored value back', (tester) async {
    final repo = await pump(tester);
    repo.failWith = Exception('boom');
    await tester.tap(find.text('חלוקת ערכות למשתתפים'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-text')), 'לא יישמר');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('לא יישמר'), findsNothing);
    expect(find.text('חלוקת ערכות למשתתפים'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('editing a stage location dispatches UpdateStage',
      (tester) async {
    final repo = await pump(tester);
    await tester.tap(find.text('חדרי הסדנה'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('edit-text')), 'אולם ב');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(repo.updatedStages.single.hotelLocation, 'אולם ב');
    expect(repo.updatedStages.single.contacts, detailedWs.contacts);
  });

  testWidgets('moving a task from its menu sends the new stage',
      (tester) async {
    final repo = await pump(tester);
    await tester.tap(find.byKey(const Key('edit-task-menu-ws-later')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-task-move')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('edit-move-to-dinner')));
    await tester.pumpAndSettle();
    expect(repo.updatedTasks.single.stageId, 'dinner');
  });

  testWidgets('the time is edited in a small window, not in its cell',
      (tester) async {
    final repo = await pump(tester);
    await tester.tap(find.byKey(const Key('edit-task-time-ws-later')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-value-sheet')), findsOneWidget);
    expect(find.byKey(const Key('edit-value-editor')), findsNothing);
    await tester.enterText(
        find.descendant(
            of: find.byKey(const Key('edit-time')),
            matching: find.byType(EditableText)),
        '18:15');
    await tester.tap(find.byKey(const Key('edit-value-save')));
    await tester.pumpAndSettle();
    expect(repo.updatedTasks.single.assemblyTime, '18:15');
  });

  testWidgets('dragging a task onto another stage moves it', (tester) async {
    final repo = await pump(tester);
    final handle = find.byKey(const Key('edit-task-drag-ws-later'));
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture
        .moveTo(tester.getCenter(find.byKey(const Key('edit-stage-dinner'))));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(repo.updatedTasks.single.stageId, 'dinner');
  });

  testWidgets('on a phone a long press drags a task onto another stage',
      (tester) async {
    final repo = await pump(tester, size: const Size(400, 5000));
    // The top line (time and name) picks up the whole task.
    final top = find.byKey(const Key('edit-task-longdrag-ws-later'));
    await tester.ensureVisible(top);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(tester.getCenter(top));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture
        .moveTo(tester.getCenter(find.byKey(const Key('edit-stage-dinner'))));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(repo.updatedTasks.single.stageId, 'dinner');
  });

  testWidgets('on a phone a short tap still edits, not drags', (tester) async {
    final repo = await pump(tester, size: const Size(400, 5000));
    await tester.tap(find.text('חלוקת ערכות למשתתפים'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-value-sheet')), findsOneWidget);
    expect(repo.updatedTasks, isEmpty);
  });

  testWidgets(
      'holding a dragged task at the bottom edge scrolls down, '
      'at the top scrolls back up', (tester) async {
    await pump(tester, size: const Size(1280, 700));
    double offset() => tester
        .state<ScrollableState>(find
            .descendant(
                of: find.byKey(const Key('edit-list')),
                matching: find.byType(Scrollable))
            .first)
        .position
        .pixels;
    final handle = find.byKey(const Key('edit-task-drag-ws-later'));
    await tester.ensureVisible(handle);
    await tester.pumpAndSettle();
    final start = offset();
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveTo(const Offset(640, 695));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final down = offset();
    expect(down, greaterThan(start));
    // In the middle it stays put.
    await gesture.moveTo(const Offset(640, 350));
    await tester.pump(const Duration(milliseconds: 16));
    final held = offset();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(offset(), held);
    await gesture.moveTo(const Offset(640, 2));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(offset(), lessThan(held));
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a phone card shows its whole time, on one line', (tester) async {
    await pump(tester, size: const Size(400, 5000));
    final time = find.descendant(
      of: find.byKey(const Key('edit-task-time-ws-later')),
      matching: find.text('15:45'),
    );
    final paragraph = tester.renderObject<RenderParagraph>(time);
    expect(paragraph.size.width,
        greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)));
    expect(paragraph.size.height,
        lessThan(paragraph.getMinIntrinsicHeight(double.infinity) * 1.5));
  });

  testWidgets('a phone shows a long event name on two lines', (tester) async {
    await pump(tester, size: const Size(400, 5000));
    final title = tester.widget<Text>(find.byKey(const Key('edit-title')));
    expect(title.data, 'דו יומי הנהלה');
    expect(title.maxLines, 2);
    expect(find.textContaining('עריכה · '), findsOneWidget);
  });

  testWidgets('narrow window shows task cards', (tester) async {
    await pump(tester, size: const Size(400, 5000));
    expect(find.byKey(const Key('edit-task-card-ws-later')), findsOneWidget);
    expect(find.byKey(const Key('edit-task-row-ws-later')), findsNothing);
    // Requirements fold away on a phone.
    expect(find.text('מקרן ומסך'), findsNothing);
    await tester.ensureVisible(find.byKey(const Key('edit-stage-more-ws')));
    await tester.tap(find.byKey(const Key('edit-stage-more-ws')));
    await tester.pumpAndSettle();
    expect(find.text('מקרן ומסך'), findsOneWidget);
  });

  testWidgets('search keeps matching tasks and hides empty stages',
      (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const Key('edit-search')), 'ערכות');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-task-row-ws-later')), findsOneWidget);
    expect(find.byKey(const Key('edit-stage-dinner')), findsNothing);
  });

  testWidgets('the search X clears the query and brings every stage back',
      (tester) async {
    await pump(tester);
    expect(find.byKey(const Key('edit-search-clear')), findsNothing);
    await tester.enterText(find.byKey(const Key('edit-search')), 'ערכות');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-stage-dinner')), findsNothing);
    await tester.tap(find.byKey(const Key('edit-search-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-search-clear')), findsNothing);
    expect(find.byKey(const Key('edit-stage-dinner')), findsOneWidget);
    // The search is an AppTextField: in tests a plain TextField inside it.
    final field = tester.widget<TextField>(find.descendant(
        of: find.byKey(const Key('edit-search')),
        matching: find.byType(TextField)));
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('back returns to the event screen', (tester) async {
    await pump(tester);
    // arrow_back is mirrored under RTL, so it points right: the Hebrew back.
    expect(
      find.descendant(
        of: find.byKey(const Key('edit-back')),
        matching: find.byIcon(Icons.arrow_back),
      ),
      findsOneWidget,
    );
    expect(Directionality.of(tester.element(find.byKey(const Key('edit-back')))),
        TextDirection.rtl);
    await tester.tap(find.byKey(const Key('edit-back')));
    await tester.pumpAndSettle();
    expect(find.text('מסך האירוע'), findsOneWidget);
  });

  testWidgets('the event screen shows עריכה to managers only', (tester) async {
    await pumpEventTasks(tester,
        user: admin,
        board: board(),
        clock: () => sampleNow,
        size: tallPhoneSize);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tasks-edit')), findsOneWidget);
  });

  testWidgets('a member gets no עריכה button', (tester) async {
    await pumpEventTasks(tester,
        user: sDana,
        board: board(),
        clock: () => sampleNow,
        size: tallPhoneSize);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tasks-edit')), findsNothing);
  });

  // ---- order among tasks due at the same moment ----

  // A second task at 15:45 in "סדנאות", next to "חלוקת ערכות למשתתפים";
  // by title it comes first ("א" before "ח").
  final twin = tWsLater.copyWith(
    id: 'ws-twin',
    title: 'איסוף תגים',
    description: 'מהקבלה',
    subtasks: const [Subtask(id: 'q', title: 'ספירה', isDone: true)],
  );
  List<TaskItem> withTwin() => [...sampleTasks, twin];

  Future<void> dragTo(WidgetTester tester, Finder from, Offset to,
      {bool longPress = false}) async {
    await tester.ensureVisible(from);
    await tester.pumpAndSettle();
    // A mouse on a wide window; a finger for a long press.
    final gesture = await tester.startGesture(
      tester.getCenter(from),
      kind: longPress ? PointerDeviceKind.touch : PointerDeviceKind.mouse,
    );
    if (longPress) {
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    } else {
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump();
    }
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  Offset topOf(WidgetTester tester, Finder finder) =>
      tester.getTopLeft(finder) + Offset(tester.getSize(finder).width / 2, 6);

  testWidgets(
      'a task dropped on the top of one due at the same moment goes '
      'before it, at once', (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    double y(String id) =>
        tester.getTopLeft(find.byKey(Key('edit-task-row-$id'))).dy;
    expect(y('ws-twin'), lessThan(y('ws-later')));

    await dragTo(
      tester,
      find.byKey(const Key('edit-task-drag-ws-later')),
      topOf(tester, find.byKey(const Key('edit-task-row-ws-twin'))),
    );

    expect(
      repo.calls,
      contains('reorder:ws:ws-done,ws-theirs,ws-soon,ws-later,ws-twin,'
          'ws-untimed'),
    );
    expect(y('ws-later'), lessThan(y('ws-twin')));
    expect(repo.updatedTasks, isEmpty);
  });

  testWidgets('a task dropped on one due at another time stays put',
      (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    await dragTo(
      tester,
      find.byKey(const Key('edit-task-drag-ws-later')),
      topOf(tester, find.byKey(const Key('edit-task-row-ws-soon'))),
    );
    expect(repo.calls.where((call) => call.startsWith('reorder')), isEmpty);
    expect(repo.updatedTasks, isEmpty);
  });

  testWidgets('on a phone a task long-pressed by its top line reorders too',
      (tester) async {
    final repo =
        await pump(tester, tasks: withTwin(), size: const Size(400, 6000));
    await dragTo(
      tester,
      find.byKey(const Key('edit-task-longdrag-ws-later')),
      topOf(tester, find.byKey(const Key('edit-task-card-ws-twin'))),
      longPress: true,
    );
    expect(
        repo.calls.where((call) => call.startsWith('reorder')), hasLength(1));
  });

  // ---- copying a value to another task ----

  testWidgets('a description dragged onto an empty one is copied at once',
      (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    await dragTo(
      tester,
      find.byKey(const Key('edit-field-drag-description-ws-twin')),
      tester.getCenter(find.byKey(const Key('edit-task-description-ws-later'))),
    );
    final saved = repo.updatedTasks.single;
    expect(saved.id, 'ws-later');
    expect(saved.description, 'מהקבלה');
    expect(find.byKey(const Key('edit-copy-confirm')), findsNothing);
  });

  testWidgets('a value dropped on one that has a value asks first',
      (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    Future<void> dragAssignees() => dragTo(
          tester,
          find.byKey(const Key('edit-field-drag-assignees-ws-soon')),
          tester
              .getCenter(find.byKey(const Key('edit-task-assignees-ws-later'))),
        );

    await dragAssignees();
    expect(find.byKey(const Key('edit-copy-confirm')), findsOneWidget);
    await tester.tap(find.byKey(const Key('edit-copy-cancel')));
    await tester.pumpAndSettle();
    expect(repo.updatedTasks, isEmpty);

    await dragAssignees();
    await tester.tap(find.byKey(const Key('edit-copy-replace')));
    await tester.pumpAndSettle();
    expect(repo.updatedTasks.single.assigneeIds, ['m1', 'm2']);
  });

  testWidgets('copied subtasks are new and unticked; the source keeps its own',
      (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    await dragTo(
      tester,
      find.byKey(const Key('edit-field-drag-subtasks-ws-twin')),
      tester.getCenter(find.byKey(const Key('edit-task-subtasks-ws-later'))),
    );
    final saved = repo.updatedTasks.single;
    expect(saved.id, 'ws-later');
    expect(saved.subtasks.single.title, 'ספירה');
    expect(saved.subtasks.single.id, isNot('q'));
    expect(saved.subtasks.single.isDone, isFalse);
  });

  testWidgets(
      'wide: a mouse drag on the drag handle in the open editor reorders '
      'the subtasks, and a click outside saves the new order',
      (tester) async {
    final three = twin.copyWith(subtasks: const [
      Subtask(id: 'a', title: 'אחת', isDone: true),
      Subtask(id: 'b', title: 'שתיים'),
      Subtask(id: 'c', title: 'שלוש'),
    ]);
    final repo = await pump(tester, tasks: [...sampleTasks, three]);
    final value = find.byKey(const Key('edit-task-subtasks-ws-twin'));
    await tester.ensureVisible(value);
    await tester.pumpAndSettle();
    await tester.tap(value);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-value-editor')), findsOneWidget);

    final handle = find.descendant(
      of: find.byKey(const Key('edit-value-editor')),
      matching: find.byIcon(Icons.drag_indicator),
    );
    final rowHeight =
        tester.getSize(find.byKey(const Key('edit-subtask-0'))).height;
    final gesture = await tester.startGesture(
      tester.getCenter(handle.first),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(Offset(0, rowHeight * 0.2));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-value-editor')), findsOneWidget);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(
      [for (final s in repo.updatedTasks.single.subtasks) s.id],
      ['b', 'a', 'c'],
    );
  });

  testWidgets(
      'wide: the open subtasks editor spreads over the assignees column, '
      'and both columns are back in place once it closes', (tester) async {
    await pump(tester, tasks: withTwin());
    final value = find.byKey(const Key('edit-task-subtasks-ws-twin'));
    final assignees = find.byKey(const Key('edit-task-assignees-ws-twin'));
    await tester.ensureVisible(value);
    await tester.pumpAndSettle();
    final cell = tester.getRect(value);
    final assigneesCell = tester.getRect(assignees);
    // RTL: the assignees are the column right of the subtasks.
    expect(assigneesCell.left, greaterThan(cell.right));

    await tester.tap(value);
    await tester.pumpAndSettle();
    final editor = tester.getRect(find.byKey(const Key('edit-value-editor')));
    expect(editor.left, moreOrLessEquals(cell.left, epsilon: 1));
    expect(editor.right, moreOrLessEquals(assigneesCell.right, epsilon: 1));

    // No caret on open (an iPhone would show no keyboard for it): a tap
    // puts it in a line, and Escape from there closes the editor.
    await tester.tap(find.byKey(const Key('edit-subtask-0')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-value-editor')), findsNothing);
    expect(tester.getRect(value), cell);
    expect(tester.getRect(assignees), assigneesCell);
  });

  testWidgets('a value is copied into a task of another stage too',
      (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    await dragTo(
      tester,
      find.byKey(const Key('edit-field-drag-subtasks-ws-twin')),
      tester.getCenter(
          find.byKey(const Key('edit-task-subtasks-dinner-guests'))),
    );
    final saved = repo.updatedTasks.single;
    expect(saved.id, 'dinner-guests');
    expect(saved.stageId, 'dinner');
    expect(saved.subtasks.single.title, 'ספירה');
    expect(saved.subtasks.single.isDone, isFalse);
  });

  testWidgets('on a phone a long press copies a value into another stage',
      (tester) async {
    final repo = await pump(tester,
        tasks: withTwin(), size: const Size(400, 6000));
    await dragTo(
      tester,
      find.byKey(const Key('edit-field-drag-description-ws-twin')),
      tester.getCenter(
          find.byKey(const Key('edit-task-description-dinner-guests'))),
      longPress: true,
    );
    final saved = repo.updatedTasks.single;
    expect(saved.id, 'dinner-guests');
    expect(saved.description, 'מהקבלה');
  });

  testWidgets('a click on a value still edits it', (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    await tester.tap(find.byKey(const Key('edit-task-description-ws-twin')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-value-editor')), findsOneWidget);
    expect(repo.updatedTasks, isEmpty);
  });

  for (final phone in [false, true]) {
    testWidgets(
        'the assignees picker opens cleanly ${phone ? 'on a phone' : 'wide'}',
        (tester) async {
      await pump(tester,
          tasks: withTwin(),
          size: phone ? const Size(400, 6000) : const Size(1280, 3200));
      final value = find.byKey(const Key('edit-task-assignees-ws-later'));
      await tester.ensureVisible(value);
      await tester.pumpAndSettle();
      await tester.tap(value);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('edit-assignee-m2')), findsOneWidget);
      await tester.tap(find.byKey(const Key('edit-assignee-m2')));
      await tester.pumpAndSettle();
    });
  }

  testWidgets('a mouse click that shakes a few pixels still edits',
      (tester) async {
    final repo = await pump(tester, tasks: withTwin());
    final value = find.byKey(const Key('edit-task-description-ws-twin'));
    await tester.ensureVisible(value);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(value),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(4, 3));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('edit-value-editor')), findsOneWidget);
    expect(repo.updatedTasks, isEmpty);
  });

  testWidgets('on a phone a long press on a value copies it', (tester) async {
    final repo =
        await pump(tester, tasks: withTwin(), size: const Size(400, 6000));
    await dragTo(
      tester,
      find.byKey(const Key('edit-field-drag-description-ws-twin')),
      tester.getCenter(find.byKey(const Key('edit-task-description-ws-later'))),
      longPress: true,
    );
    expect(repo.updatedTasks.single.description, 'מהקבלה');
  });

  // ---- duplicating ----

  Finder field(String key) => find.descendant(
      of: find.byKey(Key(key)), matching: find.byType(EditableText));

  Future<void> openStageCopy(WidgetTester tester, String id) async {
    final button = find.byKey(Key('edit-stage-duplicate-$id'));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  /// The stream brings everything the repository was sent.
  Future<void> arrive(
    WidgetTester tester,
    FakeTaskRepository repo, {
    List<TaskItem>? tasks,
  }) async {
    final before = board(tasks);
    repo.controller.add(TaskBoard(
      tasks: [
        ...before.tasks,
        for (final copy in repo.duplicatedStages) ...copy.tasks,
        ...repo.insertedTasks,
      ],
      events: before.events,
      stages: [
        ...before.stages,
        for (final copy in repo.duplicatedStages) copy.stage,
      ],
      members: before.members,
    ));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  for (final (name, size) in [
    ('wide', const Size(1280, 900)),
    ('a phone', const Size(390, 844)),
  ]) {
    testWidgets(
        'a stage is copied with all its tasks, moved by the start '
        'difference ($name)', (tester) async {
      final tasks = [
        for (final task in sampleTasks)
          task.id == 'ws-soon'
              ? task.copyWith(
                  isHidden: true, description: 'מתחילה בשעה 15:30')
              : task,
      ];
      final repo = await pump(tester, size: size, tasks: tasks);
      await openStageCopy(tester, 'ws');
      expect(find.text('שכפול השלב "סדנאות"'), findsOneWidget);
      final note = tester.widget<Text>(
          find.byKey(const Key('stage-duplicate-shift-note')));
      expect(note.data, 'שעות ההתייצבות של המשימות יזוזו באותו הפרש');
      expect(note.style!.fontWeight, FontWeight.bold);
      expect(note.style!.color, Colors.red.shade700);
      // Starts from the source's hours.
      expect(tester.widget<EditableText>(field('edit-start')).controller.text,
          '14:30');
      expect(tester.widget<EditableText>(field('edit-end')).controller.text,
          '17:00');
      // Only the event's days.
      await tapKey(tester, 'stage-duplicate-day');
      expect(find.text('יום שלישי 20/10'), findsWidgets);
      await tester.tap(find.text('יום רביעי 21/10').last);
      await tester.pumpAndSettle();
      await tester.enterText(field('edit-start'), '09:30');
      await tester.enterText(field('edit-end'), '10:00');
      await tester.pumpAndSettle();
      await tapKey(tester, 'stage-duplicate-confirm');

      final copy = repo.duplicatedStages.single;
      expect(repo.calls.last, 'duplicateStage:ws');
      expect(copy.stage.title, 'סדנאות');
      expect(copy.stage.date, sampleWed);
      expect(copy.stage.startTime, '09:30');
      expect(copy.stage.endTime, '10:00');
      expect(
        {for (final task in copy.tasks) task.title: task.assemblyTime},
        {
          'הכנת מצגות לסדנה': '09:00',
          'הקמת עמדת קפה': '09:15',
          'הכנת חדר סדנה 2': '10:00',
          'חלוקת ערכות למשתתפים': '10:45',
          'החזרת ציוד הסדנה למחסן': null,
        },
      );
      expect(copy.tasks.every((task) => !task.isComplete), isTrue);

      // The reminder is up at once, and stays until it is closed.
      expect(find.text('השלב שוכפל ✅'), findsOneWidget);
      expect(find.textContaining('במשימה אחת כתובה שעה'), findsOneWidget);
      expect(find.textContaining('"מתחילה בשעה 15:30"', findRichText: true),
          findsOneWidget);
      await tester.tapAt(const Offset(3, 3));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('stage-copy-reminder')), findsOneWidget);

      await arrive(tester, repo, tasks: tasks);
      await tapKey(tester, 'stage-copy-reminder-ok');
      expect(find.byKey(const Key('stage-copy-reminder')), findsNothing);
      // The screen went to the new stage.
      final card = find.byKey(Key('edit-stage-${copy.stage.id}'));
      final top = tester.getTopLeft(card).dy;
      expect(top, inInclusiveRange(0, size.height / 2));
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the copy takes tasks a filter leaves out, and a filter that '
      'hides it is cleared', (tester) async {
    final repo = await pump(tester);
    // 15:45 is on one task; moved, its copy no longer matches.
    await tester.enterText(field('edit-search'), '15:45');
    await tester.pumpAndSettle();
    expect(find.text('הקמת עמדת קפה'), findsNothing);
    await openStageCopy(tester, 'ws');
    await tester.enterText(field('edit-start'), '10:00');
    await tapKey(tester, 'stage-duplicate-confirm');
    final copy = repo.duplicatedStages.single;
    expect(copy.tasks, hasLength(5));
    // Nothing to check: no reminder.
    expect(find.byKey(const Key('stage-copy-reminder')), findsNothing);
    await arrive(tester, repo);
    await tester.pumpAndSettle(const Duration(seconds: 3));
    expect(find.byKey(Key('edit-stage-${copy.stage.id}')), findsOneWidget);
    expect(find.text('הקמת עמדת קפה'), findsNWidgets(2));
  });

  testWidgets('a time that leaves the day is left empty and listed',
      (tester) async {
    final repo = await pump(tester);
    await openStageCopy(tester, 'ws');
    await tester.enterText(field('edit-start'), '00:20');
    await tapKey(tester, 'stage-duplicate-confirm');
    final times = {
      for (final task in repo.duplicatedStages.single.tasks)
        task.title: task.assemblyTime,
    };
    expect(times['הכנת מצגות לסדנה'], isNull);
    expect(times['הקמת עמדת קפה'], '00:05');
    expect(find.textContaining('במשימה אחת שעת ההתייצבות יצאה מהיממה'),
        findsOneWidget);
    expect(find.textContaining('הכנת מצגות לסדנה: ', findRichText: true),
        findsOneWidget);
    await tapKey(tester, 'stage-copy-reminder-ok');
  });

  testWidgets('a stage with no start says the times will not move',
      (tester) async {
    await pump(tester);
    await openStageCopy(tester, 'rooms');
    expect(find.textContaining('לא יזוזו'), findsOneWidget);
    await tapKey(tester, 'stage-duplicate-cancel');
    await openStageCopy(tester, 'ws');
    expect(find.textContaining('לא יזוזו'), findsNothing);
    await tester.enterText(field('edit-start'), '');
    await tester.pumpAndSettle();
    expect(find.textContaining('לא יזוזו'), findsOneWidget);
  });

  testWidgets('bad hours and a refusal are shown in the window; trying '
      'again sends the same copy', (tester) async {
    final repo = await pump(tester);
    await openStageCopy(tester, 'ws');
    await tester.enterText(field('edit-end'), '14:00');
    await tapKey(tester, 'stage-duplicate-confirm');
    expect(find.byKey(const Key('stage-duplicate-error')), findsOneWidget);
    expect(repo.duplicatedStages, isEmpty);
    await tester.enterText(field('edit-end'), '18:00');
    repo.failWith = Exception('boom');
    await tapKey(tester, 'stage-duplicate-confirm');
    expect(find.byKey(const Key('stage-duplicate-dialog')), findsOneWidget);
    expect(find.byKey(const Key('stage-duplicate-error')), findsOneWidget);
    repo.failWith = null;
    await tapKey(tester, 'stage-duplicate-confirm');
    expect(find.byKey(const Key('stage-duplicate-dialog')), findsNothing);
    expect(repo.duplicatedStages, hasLength(2));
    expect(repo.duplicatedStages[1].stage.id, repo.duplicatedStages[0].stage.id);
  });

  testWidgets('a task left with nobody stops the copy and is named',
      (tester) async {
    final repo = await pump(tester, tasks: [
      for (final task in sampleTasks)
        task.id == 'ws-later'
            ? task.copyWith(assigneeIds: ['gone'], assignees: [])
            : task,
    ]);
    await openStageCopy(tester, 'ws');
    expect(find.byKey(const Key('stage-duplicate-dialog')), findsNothing);
    expect(find.textContaining('"חלוקת ערכות למשתתפים". יש לבחור אחראי'),
        findsOneWidget);
    expect(repo.duplicatedStages, isEmpty);
  });

  Future<void> openTaskCopy(WidgetTester tester, String id) async {
    final menu = find.byKey(Key('edit-task-menu-$id'));
    await tester.ensureVisible(menu);
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tapKey(tester, 'edit-task-duplicate');
  }

  for (final (name, size) in [
    ('wide', const Size(1280, 900)),
    ('a phone', const Size(390, 844)),
  ]) {
    testWidgets('a task is copied beside itself with one confirm ($name)',
        (tester) async {
      final repo = await pump(tester, size: size);
      await openTaskCopy(tester, 'ws-soon');
      // Its own stage is already marked, and in view.
      expect(find.byKey(const Key('edit-duplicate-mark-ws-true')).hitTestable(),
          findsOneWidget);
      await tapKey(tester, 'edit-duplicate-task-confirm');
      final copy = repo.insertedTasks.single;
      expect(copy.id, isNot('ws-soon'));
      expect(copy.stageId, 'ws');
      expect(copy.title, 'הכנת חדר סדנה 2');
      expect(copy.assemblyTime, '15:00');
      expect(copy.assigneeIds, ['m1', 'm2']);
      expect(copy.subtasks.map((s) => s.title),
          tWsSoon.subtasks.map((s) => s.title));
      expect(copy.subtasks.any((s) => s.isDone), isFalse);
      await arrive(tester, repo);
      await tester.pumpAndSettle(const Duration(seconds: 3));
      expect(find.text('הכנת חדר סדנה 2'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a task is copied into another stage', (tester) async {
    final repo = await pump(tester);
    await openTaskCopy(tester, 'ws-soon');
    await tapKey(tester, 'edit-move-to-dinner');
    // A tap only marks it.
    expect(repo.insertedTasks, isEmpty);
    expect(find.byKey(const Key('edit-duplicate-mark-dinner-true')),
        findsOneWidget);
    await tapKey(tester, 'edit-duplicate-task-confirm');
    expect(repo.insertedTasks.single.stageId, 'dinner');
    expect(repo.insertedTasks.single.assemblyTime, '15:00');
    expect(repo.updatedTasks, isEmpty);
  });

  testWidgets('cancelling a task copy sends nothing; a refusal is said',
      (tester) async {
    final repo = await pump(tester);
    await openTaskCopy(tester, 'ws-soon');
    await tapKey(tester, 'edit-move-cancel');
    expect(repo.insertedTasks, isEmpty);
    repo.failWith = Exception('boom');
    await openTaskCopy(tester, 'ws-soon');
    await tapKey(tester, 'edit-duplicate-task-confirm');
    expect(find.byType(SnackBar), findsOneWidget);
  });

  // ---- hiding a stage ----

  for (final (name, size) in [
    ('wide', const Size(1280, 3200)),
    ('a phone', const Size(390, 6000)),
  ]) {
    testWidgets('a stage is hidden and shown with its eye ($name)',
        (tester) async {
      final repo = await pump(tester, size: size);
      IconData eye() => tester
          .widget<Icon>(find.descendant(
              of: find.byKey(const Key('edit-stage-hide-ws')),
              matching: find.byType(Icon)))
          .icon!;
      // The icon is the state, the text the action (msg 6357).
      expect(eye(), Icons.visibility);
      expect(
          find.descendant(
              of: find.byKey(const Key('edit-stage-hide-ws')),
              matching: find.text('הסתרה')),
          findsOneWidget);
      expect(find.byTooltip('הסתרת השלב מהצוות'), findsWidgets);
      expect(find.byKey(const Key('edit-stage-hidden-ws')), findsNothing);

      await tapKey(tester, 'edit-stage-hide-ws');
      expect(repo.calls, ['stageHidden:ws:true']);
      // It stays here, marked, before the stream brings it back.
      expect(eye(), Icons.visibility_off);
      expect(find.byTooltip('הצגת השלב לצוות'), findsOneWidget);
      expect(find.byKey(const Key('edit-stage-hidden-ws')), findsOneWidget);
      expect(find.text('מוסתר'), findsOneWidget);
      expect(find.text('חלוקת ערכות למשתתפים'), findsOneWidget);
      expect(find.textContaining('מוסתרים: שלב אחד, 5 משימות'), findsOneWidget);

      repo.controller.add(board(null, {'ws'}));
      await tester.pumpAndSettle();
      await tapKey(tester, 'edit-stage-hide-ws');
      expect(repo.calls.last, 'stageHidden:ws:false');
      expect(find.byKey(const Key('edit-stage-hidden-ws')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 12));
    });
  }

  testWidgets('a hide the backend refuses leaves the stage shown',
      (tester) async {
    final repo = await pump(tester);
    repo.failWith = Exception('no');
    await tapKey(tester, 'edit-stage-hide-ws');
    expect(find.byKey(const Key('edit-stage-hidden-ws')), findsNothing);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('an edit and a hide right after it both hold', (tester) async {
    final repo = await pump(tester);
    await tester.tap(find.text('להגיע מוקדם'));
    await tester.pumpAndSettle();
    await tester.enterText(field('edit-text'), 'להגיע ב-14');
    await tester.tap(find.byKey(const Key('edit-stage-hide-ws')),
        warnIfMissed: false);
    await tester.pumpAndSettle();
    if (!repo.calls.contains('stageHidden:ws:true')) {
      await tapKey(tester, 'edit-stage-hide-ws');
    }
    expect(repo.updatedStages.single.notes, 'להגיע ב-14');
    expect(find.text('להגיע ב-14'), findsOneWidget);
    expect(find.byKey(const Key('edit-stage-hidden-ws')), findsOneWidget);
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('a hidden stage is copied hidden, and marked in the stage list',
      (tester) async {
    final repo = await pump(tester, hiddenStages: {'ws'});
    await openStageCopy(tester, 'ws');
    await tapKey(tester, 'stage-duplicate-confirm');
    expect(repo.duplicatedStages.single.stage.isHidden, isTrue);

    await tapKey(tester, 'edit-task-menu-dinner-guests');
    await tapKey(tester, 'edit-task-move');
    expect(find.byKey(const Key('edit-move-hidden-ws')), findsOneWidget);
    expect(find.byKey(const Key('edit-move-hidden-lunch')), findsNothing);
    await tester.pump(const Duration(seconds: 12));
  });
}
