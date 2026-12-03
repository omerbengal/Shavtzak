import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shavtzak/presentation/screens/event/widgets/shamap_track_switch.dart';

void main() {
  Widget host({required bool value, required bool byCategory, ValueChanged<bool>? onChanged}) {
    return MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: ShamapTrackSwitch(
            value: value,
            byCategory: byCategory,
            onChanged: onChanged ?? (_) {},
          ),
        ),
      ),
    );
  }

  testWidgets('the event own switch works as before', (tester) async {
    bool? got;
    await tester.pumpWidget(host(value: false, byCategory: false, onChanged: (v) => got = v));

    final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(tile.value, isFalse);
    expect(tile.onChanged, isNotNull);
    expect(find.text('להתריע על שינויים בשיבוצים'), findsOneWidget);
    expect(find.text('מופעל מהקטגוריה'), findsNothing);

    await tester.tap(find.byType(SwitchListTile));
    expect(got, isTrue);
  });

  testWidgets('a tracking category shows it on, greyed and untouchable', (tester) async {
    bool? got;
    await tester.pumpWidget(host(value: false, byCategory: true, onChanged: (v) => got = v));

    final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(tile.value, isTrue);
    expect(tile.onChanged, isNull);
    expect(find.text('מופעל מהקטגוריה'), findsOneWidget);

    await tester.tap(find.byType(SwitchListTile));
    expect(got, isNull);
  });
}
