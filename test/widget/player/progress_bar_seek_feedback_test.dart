import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

void main() {
  late ValueNotifier<int> position;
  late ValueNotifier<int> duration;
  late List<int> seeks;
  late TestGesture mouse;
  late Offset center;

  Future<void> mount(WidgetTester tester) async {
    position = ValueNotifier(1000);
    duration = ValueNotifier(60000);
    addTearDown(position.dispose);
    addTearDown(duration.dispose);
    seeks = [];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 180,
              height: 24,
              child: ProgressBar(
                position: position,
                duration: duration,
                onSeek: (ms) {
                  seeks.add(ms);
                  position.value = ms;
                },
              ),
            ),
          ),
        ),
      ),
    );
    center = tester.getCenter(find.byType(ProgressBar));
    mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: center - const Offset(20, 0));
    await mouse.moveTo(center);
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, double dx, {int waitMs = 35}) async {
    await mouse.down(center);
    await tester.pump(Duration(milliseconds: waitMs));
    if (dx != 0) await mouse.moveTo(center + Offset(dx, 0));
    await tester.pump(const Duration(milliseconds: 8));
  }

  for (final delay in [35, 150]) {
    testWidgets(
      'Mouse click with small travel seeks once at press point (${delay}ms)',
      (tester) async {
        await mount(tester);
        for (final dx in <double>[0, 1, 2, 3, 4, -3]) {
          seeks.clear();
          position.value = 1000;
          await mouse.moveTo(center);
          await press(tester, dx, waitMs: delay);
          if (dx == 2) await mouse.moveTo(center + const Offset(3, 0));
          await mouse.up();
          await tester.pumpAndSettle();
          expect(seeks, [30000], reason: 'horizontal travel $dx');
          expect(position.value, 30000);
        }
        await mouse.removePointer();
      },
    );
  }

  for (final dx in <double>[5, 45]) {
    testWidgets('Single mouse move of $dx seeks at release point', (
      tester,
    ) async {
      await mount(tester);
      await press(tester, dx);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(seeks, [((90 + dx) / 180 * 60000).round()]);
      await mouse.removePointer();
    });
  }

  testWidgets('Cancelled micro-drag does not seek', (tester) async {
    await mount(tester);
    await press(tester, 3);
    await mouse.cancel();
    await tester.pumpAndSettle();
    expect(seeks, isEmpty);
    await mouse.removePointer();
  });

  testWidgets('Losing duration before release prevents fallback seek', (
    tester,
  ) async {
    await mount(tester);
    await press(tester, 3);
    duration.value = 0;
    await mouse.up();
    await tester.pumpAndSettle();
    expect(seeks, isEmpty);
    await mouse.removePointer();
  });

  testWidgets(
    'Real drag keeps the leading and final seeks without an extra click',
    (tester) async {
      await mount(tester);
      await press(tester, 2);
      await mouse.moveTo(center + const Offset(9, 0));
      await mouse.moveTo(center + const Offset(45, 0));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(seeks, [33000, 45000]);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'Font notification remeasures stationary preview once, then reuses it',
    (tester) async {
      await mount(tester);
      expect(find.text('00:30'), findsOneWidget);
      final before = previewMeasureMissCountForTesting;
      Future<void> changeFonts() async {
        await tester.binding.handleSystemMessage(<String, Object>{
          'type': 'fontsChange',
        });
        await tester.pumpAndSettle();
      }

      await changeFonts();
      expect(previewMeasureMissCountForTesting, before + 1);
      await mouse.moveTo(center + const Offset(0.1, 0));
      await tester.pumpAndSettle();
      expect(previewMeasureMissCountForTesting, before + 1);
      await changeFonts();
      expect(previewMeasureMissCountForTesting, before + 2);
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
      await changeFonts();
      expect(tester.takeException(), isNull);
      expect(previewMeasureMissCountForTesting, before + 2);
    },
  );
}
