import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/data_sources/database_interface.dart';
import 'package:shavtzak/data/repositories/assignment_repository.dart';
import 'package:shavtzak/data/repositories/event_repository.dart';
import 'package:shavtzak/domain/entities/event.dart';
import 'package:shavtzak/domain/entities/shamap_change.dart';
import 'package:shavtzak/presentation/bloc/category/category_bloc.dart';
import 'package:shavtzak/presentation/bloc/category/category_event.dart';
import 'package:shavtzak/presentation/bloc/category/category_state.dart';
import 'package:shavtzak/presentation/screens/shamap/shamap_changes_screen.dart';

class _MockCategoryBloc extends MockBloc<CategoryEvent, CategoryState>
    implements CategoryBloc {}

class _FakeDb extends Fake implements DatabaseInterface {
  final changes = StreamController<List<ShamapChange>>.broadcast();
  List<ShamapChange> current = const [];
  final sets = <(String, bool)>[];

  @override
  Stream<List<Event>> watchEvents() => Stream.value([
        Event(
          id: 'e1',
          name: 'ערב הוקרה',
          startDate: DateTime(2026, 12, 10),
          endDate: DateTime(2026, 12, 12),
          startTime: '19:00',
          endTime: '',
          assemblyTime: '17:00',
          teamEndTime: '23:00',
          location: 'היכל התרבות||32.1,34.8',
          requiresArmed: false,
          roleRequirements: const {},
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        ),
      ]);

  @override
  Stream<List<ShamapChange>> watchShamapChanges() async* {
    yield current;
    yield* changes.stream;
  }

  @override
  Future<void> setShamapChangeHandled(String changeId, bool handled) async {
    sets.add((changeId, handled));
  }
}

ShamapChange row(String id, String name, {bool handled = false}) =>
    ShamapChange(
      id: id,
      eventId: 'e1',
      eventName: 'ערב הוקרה',
      memberId: 'm$id',
      memberName: name,
      assigned: true,
      days: const ShamapDays('2026-12-10', '2026-12-12'),
      location: 'היכל התרבות',
      at: DateTime(2026, 12, 2, 9, int.parse(id)),
      byName: 'עומר',
      handled: handled,
      handledAt: handled ? DateTime(2026, 12, 2, 12) : null,
      handledByName: handled ? 'דנה' : '',
    );

void main() {
  late _FakeDb db;
  late _MockCategoryBloc categories;

  setUp(() {
    db = _FakeDb();
    categories = _MockCategoryBloc();
    whenListen(categories, const Stream<CategoryState>.empty(),
        initialState: const CategoriesLoaded(
            activeCategories: [], archivedCategories: []));
  });

  Widget app() => MultiRepositoryProvider(
        providers: [
          RepositoryProvider(create: (_) => AssignmentRepository(db)),
          RepositoryProvider(create: (_) => EventRepository(db)),
        ],
        child: BlocProvider<CategoryBloc>.value(
          value: categories,
          child: const MaterialApp(home: ShamapChangesScreen()),
        ),
      );

  testWidgets('rows under their event; a tick hides it and offers 5 s undo',
      (tester) async {
    db.current = [row('1', 'אבי כהן'), row('2', 'דנה לוי')];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('ערב הוקרה'), findsOneWidget);
    // The event's details sit in the header, under its name (msg 8487).
    expect(find.text('תאריך: \u206610.12–12.12\u2069 · מיקום: היכל התרבות'),
        findsOneWidget);
    expect(
        find.text('התייצבות: 17:00 | סיום צוות משוער: 23:00'), findsOneWidget);
    expect(find.text('2 שינויים פתוחים'), findsOneWidget);
    // label: before ← after, each value whole (msgs 8497 / 8502).
    expect(find.text('משובץ/ת \u206610.12–12.12\u2069'), findsWidgets);
    expect(find.text('לא משובץ/ת'), findsWidgets);

    await tester.tap(find.text('אבי כהן'));
    await tester.pump();
    expect(db.sets, [('1', true)]);
    expect(find.text('אבי כהן'), findsNothing);
    expect(find.text('שינוי אחד פתוח'), findsOneWidget);

    final snackBar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snackBar.duration, const Duration(seconds: 5));
    expect(snackBar.behavior, SnackBarBehavior.floating);

    await tester.pumpAndSettle();
    await tester.tap(find.text('ביטול'));
    await tester.pump();
    expect(db.sets, [('1', true), ('1', false)]);
    expect(find.text('אבי כהן'), findsOneWidget);
  });

  // Omer, msg 8667: a deleted event reads clearly, a red tag in its header
  // and the row's "האירוע נמחק" in red.
  testWidgets('a deleted event: red tag in the header, the row says so',
      (tester) async {
    db.current = [
      ShamapChange(
        id: '9',
        eventId: 'gone',
        eventName: 'טקס שבוטל',
        memberId: 'm9',
        memberName: 'אבי כהן',
        prevAssigned: true,
        prevDays: const ShamapDays('2026-12-10', '2026-12-10'),
        assigned: false,
        days: const ShamapDays('2026-12-10', '2026-12-10'),
        location: 'היכל התרבות',
        eventDeleted: true,
        at: DateTime(2026, 12, 3, 9),
        byName: 'עומר',
      ),
      row('1', 'דנה לוי'),
    ];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('טקס שבוטל'), findsOneWidget);
    expect(find.byKey(const ValueKey('shamap-event-deleted')), findsOneWidget);
    final after = tester.widget<Text>(find.text('האירוע נמחק').last);
    expect(after.style?.color, Colors.red.shade700);
    expect(find.text('משובץ/ת 10.12'), findsOneWidget);
  });

  testWidgets('"הצג מטופלים" shows handled rows with who handled them',
      (tester) async {
    db.current = [row('1', 'אבי כהן', handled: true)];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('אין שינויים לטפל בהם'), findsOneWidget);

    await tester.tap(find.byKey(const Key('shamap-show-handled')));
    await tester.pumpAndSettle();
    expect(find.text('אבי כהן'), findsOneWidget);
    expect(find.text('טופל ע"י דנה 02/12 12:00'), findsOneWidget);

    // Unticking brings it back for everyone, no undo needed.
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(db.sets, [('1', false)]);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a tick the stream already carries stays hidden', (tester) async {
    db.current = [row('1', 'אבי כהן')];
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('אבי כהן'));
    await tester.pump();
    db.changes.add([row('1', 'אבי כהן', handled: true)]);
    await tester.pumpAndSettle(const Duration(seconds: 6));
    expect(find.text('אבי כהן'), findsNothing);
    expect(find.text('אין שינויים לטפל בהם'), findsOneWidget);
  });
}
