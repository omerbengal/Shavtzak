// Self check-in on the member's own card (השיבוצים שלי, 03/12/2026).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/data/data_sources/firestore_database.dart' show DatabaseException;
import 'package:shavtzak/domain/entities/event_attendance.dart';
import 'package:shavtzak/presentation/screens/user/self_check_in_bar.dart';

import '../../../support/task_fixtures.dart';

void main() {
  // Assembly 16:00, team end 23:00, on 03/12/2026.
  final event = buildEvent(id: 'e1', name: 'ערב הוקרה', startDate: DateTime(2026, 12, 3))
      .copyWith(teamEndTime: '23:00');

  late DateTime now;
  late int marks;
  Object? failure;

  setUp(() {
    now = DateTime.utc(2026, 12, 3, 17, 30);
    marks = 0;
    failure = null;
  });

  var checkerOpened = 0;

  Widget app({EventAttendance? mark, bool permanent = false}) => MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: SelfCheckInBar(
              event: event,
              mark: mark,
              wallNow: () => now,
              onOpenChecker: permanent ? () => checkerOpened++ : null,
              onMark: () async {
                if (failure != null) throw failure!;
                marks++;
              },
            ),
          ),
        ),
      );

  testWidgets('inside the window: confirm, then the green line', (tester) async {
    await tester.pumpWidget(app());
    expect(find.text('סימון הגעה'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('selfCheckInButton')));
    await tester.pumpAndSettle();
    expect(find.text('לסמן שהגעת לערב הוקרה?\nאחרי הסימון אי אפשר לבטל.'), findsOneWidget);

    await tester.tap(find.text('הגעתי'));
    await tester.pumpAndSettle();
    expect(marks, 1);
    expect(find.text('הגעת ב-17:30'), findsOneWidget);
    expect(find.byKey(const ValueKey('selfCheckInButton')), findsNothing);
  });

  testWidgets('"ביטול" in the confirm sends nothing', (tester) async {
    await tester.pumpWidget(app());
    await tester.tap(find.byKey(const ValueKey('selfCheckInButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ביטול'));
    await tester.pumpAndSettle();
    expect(marks, 0);
    expect(find.byKey(const ValueKey('selfCheckInButton')), findsOneWidget);
  });

  testWidgets('a refusal shows the server\'s reason and keeps the button', (tester) async {
    failure = DatabaseException('אפשר לסמן הגעה רק משעת ההתייצבות ועד סיום הצוות המשוער');
    await tester.pumpWidget(app());
    await tester.tap(find.byKey(const ValueKey('selfCheckInButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('הגעתי'));
    await tester.pumpAndSettle();
    expect(find.text('אפשר לסמן הגעה רק משעת ההתייצבות ועד סיום הצוות המשוער'), findsOneWidget);
    expect(find.byKey(const ValueKey('selfCheckInButton')), findsOneWidget);
  });

  testWidgets('a network failure shows a generic retry line', (tester) async {
    failure = DatabaseException('Failed backend mutation attendance.selfMark: timeout');
    await tester.pumpWidget(app());
    await tester.tap(find.byKey(const ValueKey('selfCheckInButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('הגעתי'));
    await tester.pumpAndSettle();
    expect(find.text('הסימון לא נשמר, נסו שוב'), findsOneWidget);
  });

  testWidgets('nothing shows until two hours before assembly, then the button appears (06/12/2026)', (tester) async {
    now = DateTime.utc(2026, 12, 3, 13, 59);
    await tester.pumpWidget(app());
    expect(find.text('סימון הגעה'), findsNothing);

    now = DateTime.utc(2026, 12, 3, 14, 0, 1);
    await tester.pump(const Duration(minutes: 1, seconds: 2));
    expect(find.text('סימון הגעה'), findsOneWidget);
  });

  testWidgets('after the team end, unmarked: nothing', (tester) async {
    now = DateTime.utc(2026, 12, 3, 23, 0);
    await tester.pumpWidget(app());
    expect(find.byType(ElevatedButton), findsNothing);
    expect(find.textContaining('הגעת'), findsNothing);
  });

  testWidgets('marked by a manager: the green line, no button', (tester) async {
    await tester.pumpWidget(app(
      mark: EventAttendance(
        eventId: 'e1',
        memberId: 'm1',
        arrived: true,
        markedAt: DateTime.utc(2026, 12, 3, 14, 20), // 16:20 in Israel
        markedById: 'boss',
      ),
    ));
    expect(find.text('הגעת ב-16:20'), findsOneWidget);
    expect(find.text('סימון הגעה'), findsNothing);
  });

  group('"פקח" square for a permanent member (msg 8641)', () {
    const square = ValueKey('attendanceCheckerButton');

    testWidgets('right of the self-mark button, in the window, opens the list', (tester) async {
      checkerOpened = 0;
      await tester.pumpWidget(app(permanent: true));
      expect(find.text('👮🏻'), findsOneWidget);
      // RTL: "מצד ימין" of the button.
      expect(tester.getCenter(find.byKey(square)).dx,
          greaterThan(tester.getCenter(find.byKey(const ValueKey('selfCheckInButton'))).dx));
      await tester.tap(find.byKey(square));
      expect(checkerOpened, 1);
    });

    testWidgets('stays after he marked himself, next to the green line', (tester) async {
      await tester.pumpWidget(app(
        permanent: true,
        mark: EventAttendance(
            eventId: 'e1', memberId: 'm1', arrived: true, markedAt: DateTime.utc(2026, 12, 3, 15)),
      ));
      expect(find.byKey(square), findsOneWidget);
      expect(find.byKey(const ValueKey('selfCheckInArrived')), findsOneWidget);
    });

    testWidgets('not for a member who is not permanent, nor outside the window', (tester) async {
      await tester.pumpWidget(app());
      expect(find.byKey(square), findsNothing);

      now = DateTime.utc(2026, 12, 3, 23, 30);
      await tester.pumpWidget(app(
        permanent: true,
        mark: EventAttendance(
            eventId: 'e1', memberId: 'm1', arrived: true, markedAt: DateTime.utc(2026, 12, 3, 15)),
      ));
      expect(find.byKey(square), findsNothing);
      expect(find.byKey(const ValueKey('selfCheckInArrived')), findsOneWidget);
    });
  });
}
