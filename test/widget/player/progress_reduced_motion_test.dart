import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';
import 'package:simple_player_flutter/ui/shared/secondary_surface.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

class _TrackCanvas extends Fake implements Canvas {
  double? thickness;
  RRect? lastRect;

  @override
  void drawRRect(RRect rrect, Paint paint) {
    thickness ??= rrect.height;
    lastRect = rrect;
  }
}

void main() {
  final bar = find.byType(ProgressBar);
  late ValueNotifier<int> position;
  late ValueNotifier<int> duration;

  setUp(() {
    position = ValueNotifier(0);
    duration = ValueNotifier(60000);
    addTearDown(position.dispose);
    addTearDown(duration.dispose);
  });

  Widget host({bool reduce = true, double height = 24}) => MaterialApp(
    localizationsDelegates: l10nDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: reduce),
      child: Scaffold(
        body: Center(
          child: SizedBox(
            width: 240,
            height: height,
            child: ProgressBar(
              position: position,
              duration: duration,
              onSeek: (ms) => position.value = ms,
            ),
          ),
        ),
      ),
    ),
  );

  _TrackCanvas paintedBar(WidgetTester tester) {
    final paint = tester.widget<CustomPaint>(
      find.descendant(of: bar, matching: find.byType(CustomPaint)),
    );
    final canvas = _TrackCanvas();
    paint.painter?.paint(canvas, tester.getSize(bar));
    return canvas;
  }

  double? thickness(WidgetTester tester) => paintedBar(tester).thickness;

  for (final reduce in [false, true]) {
    testWidgets(
      'Preview follows the painted thumb, not the hit box (reduce=$reduce)',
      (tester) async {
        await tester.pumpWidget(
          host(reduce: reduce, height: Tokens.progressBarHeight),
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer();
        await mouse.moveTo(tester.getCenter(bar));
        await tester.pumpAndSettle();
        final thumb = paintedBar(tester).lastRect!;
        expect(thumb.height, 12);
        final top = tester.getTopLeft(bar).dy + thumb.top;
        final bubble = tester.getRect(find.byType(SecondarySurface));
        expect(top - bubble.bottom, closeTo(Tokens.spXs, .01));
        expect(tester.getSize(bar).height, Tokens.progressBarHeight);
        await mouse.removePointer();
      },
    );
  }

  void expectVisible(WidgetTester tester, String time) {
    final text = find.text(time);
    expect(text, findsOneWidget);
    final fades = tester.widgetList<FadeTransition>(
      find.ancestor(of: text, matching: find.byType(FadeTransition)),
    );
    expect(fades, isNotEmpty);
    for (final fade in fades) {
      expect(
        fade.opacity.value,
        1,
        reason: 'Preview $time must actually be visible',
      );
    }
    expect(tester.getRect(text).bottom, lessThan(tester.getCenter(bar).dy));
  }

  testWidgets(
    'G4 reduced motion keeps hover and drag times visible without expanding the track',
    (tester) async {
      await tester.pumpWidget(host());
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      final center = tester.getCenter(bar);
      await mouse.moveTo(center);
      await tester.pumpAndSettle();
      expectVisible(tester, '00:30');
      expect(thickness(tester), Tokens.progressBarThickness);
      await mouse.down(center);
      await mouse.moveBy(const Offset(25, 0));
      await mouse.moveTo(center + const Offset(60, 0));
      await tester.pumpAndSettle();
      expectVisible(tester, '00:45');
      await mouse.up();
      await tester.pumpAndSettle();
      expect(position.value, 45000);
      expectVisible(tester, '00:45');
      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(find.byType(Text), findsNothing);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'Changing motion preference during hover restores the correct track height',
    (tester) async {
      await tester.pumpWidget(host(reduce: false));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      await mouse.moveTo(tester.getCenter(bar));
      await tester.pumpAndSettle();
      expect(thickness(tester), Tokens.progressBarThicknessDrag);
      await tester.pumpWidget(host());
      expectVisible(tester, '00:30');
      expect(thickness(tester), Tokens.progressBarThickness);
      await tester.pumpWidget(host(reduce: false));
      await tester.pumpAndSettle();
      expect(thickness(tester), Tokens.progressBarThicknessDrag);
      await mouse.removePointer();
    },
  );

  testWidgets(
    'A reduced-motion drag without prior mouse hover shows a time until cancelled',
    (tester) async {
      await tester.pumpWidget(host());
      final center = tester.getCenter(bar);
      final touch = await tester.startGesture(center);
      await touch.moveBy(const Offset(25, 0));
      await touch.moveTo(center + const Offset(60, 0));
      await tester.pumpAndSettle();
      expectVisible(tester, '00:45');
      await touch.cancel();
      await tester.pumpAndSettle();
      expect(find.byType(Text), findsNothing);
    },
  );

  testWidgets('Releasing a drag outside the bar dismisses the preview', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    final center = tester.getCenter(bar);
    await mouse.moveTo(center);
    await mouse.down(center);
    await mouse.moveBy(const Offset(25, 0));
    await mouse.moveTo(center + const Offset(60, 50));
    await tester.pumpAndSettle();
    expectVisible(tester, '00:45');
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.byType(Text), findsNothing);
    await mouse.removePointer();
  });
}
