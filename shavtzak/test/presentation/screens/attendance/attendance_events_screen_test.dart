import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/data_sources/database_interface.dart';
import 'package:shavtzak/data/repositories/assignment_repository.dart';
import 'package:shavtzak/data/repositories/event_repository.dart';
import 'package:shavtzak/domain/entities/assignment.dart';
import 'package:shavtzak/domain/entities/category.dart';
import 'package:shavtzak/domain/entities/event.dart';
import 'package:shavtzak/domain/entities/event_attendance.dart';
import 'package:shavtzak/presentation/bloc/category/category_bloc.dart';
import 'package:shavtzak/presentation/bloc/category/category_event.dart';
import 'package:shavtzak/presentation/bloc/category/category_state.dart';
import 'package:shavtzak/presentation/screens/attendance/attendance_events_screen.dart';

import '../../../support/task_fixtures.dart';

class _MockCategoryBloc extends MockBloc<CategoryEvent, CategoryState>
    implements CategoryBloc {}

class _FakeDb extends Fake implements DatabaseInterface {
  final today = DateTime(2026, 12, 2);
  late final events = [
    Event(
      id: 'a',
      name: 'ערב הוקרה',
      startDate: today,
      endDate: today,
      startTime: '18:00',
      endTime: '22:00',
      teamEndTime: '23:00',
      assemblyTime: '16:00',
      actualShowStartTime: '',
      location: 'היכל התרבות, חיפה',
      requiresArmed: false,
      comments: 'להביא דגלים',
      categoryId: 'c1',
      roleRequirements: const {},
      createdAt: today,
      updatedAt: today,
    ),
    buildEvent(id: 'b', name: 'סיור צפון', startDate: today, categoryId: 'c2', location: 'צפת'),
    buildEvent(id: 'c', name: 'כנס', startDate: today, categoryId: null, location: 'תל אביב'),
    buildEvent(id: 'd', name: 'מחר', startDate: DateTime(2026, 12, 3), categoryId: 'c1'),
    buildEvent(id: 'f2', name: 'סיור בשבוע הבא', startDate: DateTime(2026, 12, 9), categoryId: 'c2'),
    buildEvent(
        id: 'f3', name: 'עתידי בהמתנה', startDate: DateTime(2026, 12, 4), isDeactivated: true),
    buildEvent(id: 'p1', name: 'מופע שעבר', startDate: DateTime(2026, 11, 20), categoryId: 'c1'),
    buildEvent(id: 'p2', name: 'סיור אתמול', startDate: DateTime(2026, 12, 1), categoryId: 'c2'),
    buildEvent(
        id: 'p3', name: 'בהמתנה שעבר', startDate: DateTime(2026, 11, 30), isDeactivated: true),
    for (var i = 0; i < 25; i++)
      buildEvent(id: 'old$i', name: 'ישן $i', startDate: DateTime(2026, 10, 1 + i), categoryId: null),
  ];

  @override
  Stream<List<Event>> watchEvents() => Stream.value(events);

  @override
  Stream<List<Assignment>> watchAssignmentsByEvent(String eventId) => Stream.value(const []);

  @override
  Stream<List<EventAttendance>> watchEventAttendance(String eventId) => Stream.value(const []);
}

Category _cat(String id, String name, int order) => Category(
      id: id,
      name: name,
      sortOrder: order,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );

void main() {
  late _FakeDb db;
  late _MockCategoryBloc categories;

  setUp(() {
    db = _FakeDb();
    categories = _MockCategoryBloc();
    whenListen(
      categories,
      const Stream<CategoryState>.empty(),
      initialState: CategoriesLoaded(
        activeCategories: [_cat('c1', 'מופעים', 1), _cat('c2', 'סיורים', 2)],
        archivedCategories: const [],
      ),
    );
  });

  Widget app([DateTime Function()? now]) => MultiRepositoryProvider(
        providers: [
          RepositoryProvider(create: (_) => AssignmentRepository(db)),
          RepositoryProvider(create: (_) => EventRepository(db)),
        ],
        child: BlocProvider<CategoryBloc>.value(
          value: categories,
          child: MaterialApp(
            home: AttendanceEventsScreen(now: now ?? () => DateTime(2026, 12, 2, 7)),
          ),
        ),
      );

  testWidgets('today\'s events under their categories, with hours, location and comments',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('מופעים'), findsOneWidget);
    expect(find.text('סיורים'), findsOneWidget);
    expect(find.text('אירועים ללא קטגוריה'), findsOneWidget);
    expect(find.text('מחר'), findsNothing);
    expect(
      tester.getTopLeft(find.text('מופעים')).dy,
      lessThan(tester.getTopLeft(find.text('סיורים')).dy),
    );
    expect(find.text('היכל התרבות, חיפה'), findsOneWidget);
    expect(find.textContaining('התייצבות: 16:00 | התכנסות: 18:00'), findsWidgets);
    expect(find.text('להביא דגלים'), findsOneWidget);
  });

  testWidgets('the search matches a category or a location', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'סיורים');
    await tester.pumpAndSettle();
    expect(find.text('סיור צפון'), findsOneWidget);
    expect(find.text('ערב הוקרה'), findsNothing);

    await tester.enterText(find.byType(TextField), 'תל אביב');
    await tester.pumpAndSettle();
    expect(find.text('כנס'), findsOneWidget);
    expect(find.text('סיור צפון'), findsNothing);

    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();
    expect(find.text('ערב הוקרה'), findsOneWidget);
    expect(find.text('סיור צפון'), findsOneWidget);
  });

  testWidgets('"אירועי עבר": folded, newest first, 20 at a time (msg 8616)', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('אירועי עבר'), findsOneWidget);
    expect(find.text('27'), findsOneWidget); // not on hold
    expect(find.text('סיור אתמול'), findsNothing); // folded

    await tester.tap(find.byKey(const Key('attendance-past-header')));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('סיור אתמול')).dy,
      lessThan(tester.getTopLeft(find.text('מופע שעבר')).dy),
    );
    expect(find.text('בהמתנה שעבר'), findsNothing);
    expect(find.text('ישן 7'), findsOneWidget);
    expect(find.text('ישן 6'), findsNothing); // past the first 20
    expect(find.text('הצג עוד (7)'), findsOneWidget);

    await tester.tap(find.text('הצג עוד (7)'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('ישן 0'), 300,
        scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)));
    expect(find.text('ישן 0'), findsOneWidget);
    expect(find.textContaining('הצג עוד'), findsNothing);
  });

  testWidgets('"אירועים עתידיים": folded, above "אירועי עבר", nearest first', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('אירועים עתידיים'), findsOneWidget);
    expect(find.text('2'), findsOneWidget); // not on hold
    expect(
      tester.getTopLeft(find.text('אירועים עתידיים')).dy,
      lessThan(tester.getTopLeft(find.text('אירועי עבר')).dy),
    );
    expect(find.text('מחר'), findsNothing); // folded

    await tester.tap(find.byKey(const Key('attendance-future-header')));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('מחר')).dy,
      lessThan(tester.getTopLeft(find.text('סיור בשבוע הבא')).dy),
    );
    expect(find.text('עתידי בהמתנה'), findsNothing);
    expect(find.text('סיור אתמול'), findsNothing); // the past section stays folded
    // Its own card shows the category, as a past event's.
    expect(find.text('סיורים'), findsWidgets);

    await tester.tap(find.byKey(const Key('attendance-future-header')));
    await tester.pumpAndSettle();
    expect(find.text('מחר'), findsNothing);
  });

  testWidgets('the search covers the future events too, and opens the section', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'שבוע הבא');
    await tester.pumpAndSettle();
    expect(find.text('סיור בשבוע הבא'), findsOneWidget);
    expect(find.text('מחר'), findsNothing);
    expect(find.text('לא נמצאו אירועי עבר'), findsOneWidget);
  });

  testWidgets("at midnight tomorrow's event moves from the future to today", (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var now = DateTime(2026, 12, 2, 23, 30);
    await tester.pumpWidget(app(() => now));
    await tester.pumpAndSettle();
    expect(find.text('מחר'), findsNothing); // folded in the future section

    now = DateTime(2026, 12, 3, 0, 0, 2);
    await tester.pump(const Duration(minutes: 31));
    await tester.pumpAndSettle();
    expect(find.text('מחר'), findsOneWidget); // today's, under "מופעים"
    expect(find.text('1'), findsOneWidget); // one future event left
  });

  testWidgets('the search covers the past events too, and opens the section', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'סיור');
    await tester.pumpAndSettle();
    expect(find.text('סיור צפון'), findsOneWidget);
    expect(find.text('סיור אתמול'), findsOneWidget);
    expect(find.text('מופע שעבר'), findsNothing);
  });

  testWidgets('an event that ended today moves to "אירועי עבר" (msg 10146)', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 22:30: "סיור צפון" and "כנס" ended at 22:00 (no team end); "ערב הוקרה"
    // runs to its team end, 23:00.
    var now = DateTime(2026, 12, 2, 22, 30);
    await tester.pumpWidget(app(() => now));
    await tester.pumpAndSettle();
    expect(find.text('ערב הוקרה'), findsOneWidget);
    expect(find.text('סיור צפון'), findsNothing); // in the folded section
    expect(find.text('29'), findsOneWidget);
    // The grouped view: a category whose events all ended has no section.
    expect(find.text('מופעים'), findsOneWidget);
    expect(find.text('סיורים'), findsNothing);
    expect(find.text('אירועים ללא קטגוריה'), findsNothing);

    // At 23:00 the open list moves "ערב הוקרה" too.
    now = DateTime(2026, 12, 2, 23, 0, 1);
    await tester.pump(const Duration(minutes: 31));
    await tester.pumpAndSettle();
    expect(find.text('ערב הוקרה'), findsNothing);
    expect(find.text('אין היום אירועים'), findsOneWidget);
    expect(find.text('מופעים'), findsNothing);
    expect(find.text('30'), findsOneWidget);

    await tester.tap(find.byKey(const Key('attendance-past-header')));
    await tester.pumpAndSettle();
    expect(find.text('ערב הוקרה'), findsOneWidget);
    expect(find.text('סיור צפון'), findsOneWidget);
  });
}
