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

  Widget app() => MultiRepositoryProvider(
        providers: [
          RepositoryProvider(create: (_) => AssignmentRepository(db)),
          RepositoryProvider(create: (_) => EventRepository(db)),
        ],
        child: BlocProvider<CategoryBloc>.value(
          value: categories,
          child: MaterialApp(
            home: AttendanceEventsScreen(now: () => DateTime(2026, 12, 2, 7)),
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
}
