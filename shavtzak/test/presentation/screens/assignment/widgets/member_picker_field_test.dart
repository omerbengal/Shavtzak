import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/domain/entities/team_member.dart';
import 'package:shavtzak/presentation/screens/assignment/widgets/member_picker_field.dart';

TeamMember _member(String id, String name) => TeamMember(
      id: id,
      name: name,
      isActive: true,
      isPermanent: false,
      constraints: const [],
      roleCapabilities: const {},
      createdAt: DateTime(2026, 10, 1),
      updatedAt: DateTime(2026, 10, 1),
      uniqueKey: 'key-$id',
    );

void main() {
  final members = [
    _member('m1', 'דנה כהן'),
    _member('m2', 'יוסי לוי'),
    _member('m3', 'דני אברהם'),
  ];

  Future<List<String>> pump(WidgetTester tester, {TeamMember? selected}) async {
    final picked = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: 140,
              child: MemberPickerField(
                selected: selected,
                members: members,
                enabled: true,
                backgroundColor: Colors.white,
                actions: const [
                  MemberPickerAction(
                    value: '__show_already_assigned__',
                    label: 'שובצו כבר',
                    icon: Icons.people,
                    color: Colors.orange,
                  ),
                ],
                onSelected: picked.add,
              ),
            ),
          ),
        ),
      ),
    ));
    return picked;
  }

  testWidgets('opens with the search bar unfocused', (tester) async {
    await pump(tester);
    await tester.tap(find.text('בחר...'));
    await tester.pumpAndSettle();

    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.focusNode.hasFocus, isFalse);
    expect(find.text('יוסי לוי'), findsOneWidget);
    expect(find.text('שובצו כבר'), findsOneWidget);
  });

  testWidgets('search narrows the members but keeps the actions',
      (tester) async {
    await pump(tester);
    await tester.tap(find.text('בחר...'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'דנ');
    await tester.pumpAndSettle();

    expect(find.text('דנה כהן'), findsOneWidget);
    expect(find.text('דני אברהם'), findsOneWidget);
    expect(find.text('יוסי לוי'), findsNothing);
    expect(find.text('שובצו כבר'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'zz');
    await tester.pumpAndSettle();
    expect(find.text('לא נמצאו חברי צוות'), findsOneWidget);
  });

  testWidgets('picking a member or an action reports its value',
      (tester) async {
    final picked = await pump(tester, selected: members[1]);
    expect(find.text('יוסי לוי'), findsOneWidget);

    await tester.tap(find.text('יוסי לוי'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('דנה כהן'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('יוסי לוי'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('שובצו כבר'));
    await tester.pumpAndSettle();

    expect(picked, ['m1', '__show_already_assigned__']);
  });

  group('search groups (שובצו כבר / בעלי מגבלות while searching)', () {
    final assigned = _member('a1', 'דנה שמואלי');
    final blocked = _member('b1', 'דניאל רז');
    final groups = [
      MemberPickerSearchGroup(
        value: '__search_already_assigned__',
        label: 'שובצו כבר',
        icon: Icons.people,
        color: Colors.orange,
        entries: [
          MemberPickerSearchEntry(
              member: assigned, subtitle: const Text('תפקידים: נהג')),
        ],
      ),
      MemberPickerSearchGroup(
        value: '__search_constrained__',
        label: 'בעלי מגבלות / לא זמינים',
        icon: Icons.block,
        color: Colors.red,
        entries: [
          MemberPickerSearchEntry(member: blocked),
          // Also in the first group: listed once, there.
          MemberPickerSearchEntry(member: assigned),
        ],
      ),
    ];

    test('matchSearchGroups: nothing without a query', () {
      expect(matchSearchGroups(groups, ''), isEmpty);
      expect(matchSearchGroups(groups, '  '), isEmpty);
    });

    test('matchSearchGroups: matches by name, drops empty groups and repeats',
        () {
      final all = matchSearchGroups(groups, 'דנ');
      expect(all.map((g) => g.value),
          ['__search_already_assigned__', '__search_constrained__']);
      expect(all[1].entries.map((e) => e.member.id), ['b1']);

      final one = matchSearchGroups(groups, 'רז');
      expect(one.single.value, '__search_constrained__');

      expect(matchSearchGroups(groups, 'דנ', excludeIds: {'a1', 'b1'}),
          isEmpty);
    });

    test('search pick values round-trip', () {
      final value = searchGroupValue('__search_constrained__', 'b1');
      final parsed = parseSearchGroupValue(
          value, ['__search_already_assigned__', '__search_constrained__']);
      expect(parsed?.group, '__search_constrained__');
      expect(parsed?.memberId, 'b1');
      expect(parseSearchGroupValue('m1', ['__search_constrained__']), isNull);
      expect(
          parseSearchGroupValue(
              '__search_constrained__:', ['__search_constrained__']),
          isNull);
    });

    testWidgets('show only while searching, and a tap reports group:id',
        (tester) async {
      final picked = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 140,
                child: MemberPickerField(
                  selected: null,
                  members: members,
                  enabled: true,
                  backgroundColor: Colors.white,
                  actions: const [],
                  loadSearchGroups: () async => groups,
                  onSelected: picked.add,
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('בחר...'));
      await tester.pumpAndSettle();

      // Scrolling the plain list: no groups.
      expect(find.text('דנה שמואלי'), findsNothing);
      expect(find.text('שובצו כבר'), findsNothing);

      await tester.enterText(find.byType(TextField), 'דנ');
      await tester.pumpAndSettle();
      expect(find.text('דנה כהן'), findsOneWidget);
      expect(find.text('שובצו כבר'), findsOneWidget);
      expect(find.text('דנה שמואלי'), findsOneWidget);
      expect(find.text('תפקידים: נהג'), findsOneWidget);
      expect(find.text('בעלי מגבלות / לא זמינים'), findsOneWidget);
      expect(find.text('דניאל רז'), findsOneWidget);

      // Only blocked members match: no "not found" line over them.
      await tester.enterText(find.byType(TextField), 'רז');
      await tester.pumpAndSettle();
      expect(find.text('לא נמצאו חברי צוות'), findsNothing);
      await tester.tap(find.text('דניאל רז'));
      await tester.pumpAndSettle();

      expect(picked, ['__search_constrained__:b1']);
    });
  });

  testWidgets('tapping outside closes without picking', (tester) async {
    final picked = await pump(tester);
    await tester.tap(find.text('בחר...'));
    await tester.pumpAndSettle();

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(picked, isEmpty);
  });
}
