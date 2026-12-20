import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/ui/player/auto_hide_controller.dart';
import 'package:simple_player_flutter/ui/player/controls_bar_visibility.dart';
import 'package:simple_player_flutter/ui/player/controls_cursor_region.dart';
import 'package:simple_player_flutter/ui/shared/spin_control.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

void main() {
  for (final pause in [false, true]) {
    testWidgets(
      'Fade reverses without disappearing on ${pause ? "pause" : "re-entry"}',
      (tester) async {
        final playing = ValueNotifier(true);
        final hidden = ValueNotifier(false);
        final bar = AutoHideController(
          vsync: tester,
          isPlaying: playing,
          isFullscreen: false,
        );
        addTearDown(playing.dispose);
        addTearDown(hidden.dispose);
        addTearDown(bar.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Stack(
              children: [
                ControlsBarVisibility(
                  autoHide: bar,
                  child: const SizedBox(height: Tokens.controlBarHeight),
                ),
                ControlsCursorRegion(autoHide: bar, cursorHidden: hidden),
              ],
            ),
          ),
        );
        final rect = tester.getRect(
          find.byKey(const Key('player-controls-visibility')),
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(100, 100));
        await mouse.moveTo(rect.center);
        await tester.pump(const Duration(seconds: 10));
        expect(bar.opacity.value, 1);
        await mouse.moveTo(const Offset(100, 100));
        await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed));
        await tester.pump(const Duration(milliseconds: 70));
        final mid = bar.opacity.value;
        expect(mid, inExclusiveRange(0, 1));
        final changes = <bool>[];
        bar.visible.addListener(() => changes.add(bar.visible.value));
        if (pause) {
          playing.value = false;
        } else {
          await mouse.moveTo(rect.center);
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(bar.opacity.value, greaterThan(mid));
        await tester.pumpAndSettle();
        expect(bar.opacity.value, 1);
        expect(changes, isEmpty);
        await mouse.removePointer();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final reduced in [false, true]) {
    testWidgets(
      'Rapid settings changes retain focus and last value, reduced=$reduced',
      (tester) async {
        var index = 0;
        final updates = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(disableAnimations: reduced),
                child: StatefulBuilder(
                  builder: (context, update) => SpinControl(
                    options: const ['Alpha', 'Beta', 'Gamma'],
                    currentIndex: index,
                    onChanged: (next) {
                      updates.add(next);
                      update(() => index = next);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        final spin = find.byType(SpinControl);
        final focus = Focus.of(
          tester.element(find.descendant(of: spin, matching: find.byType(Row))),
        );
        focus.requestFocus();
        await tester.pump();
        await tester.tap(find.byIcon(Icons.chevron_right));
        await tester.pump();
        expect(find.text('Beta'), findsOneWidget);
        final switcher = find.descendant(
          of: spin,
          matching: find.byType(AnimatedSwitcher),
        );
        if (reduced) {
          expect(switcher, findsNothing);
          expect(find.text('Alpha'), findsNothing);
        } else {
          expect(
            tester.widget<AnimatedSwitcher>(switcher).duration,
            const Duration(milliseconds: 200),
          );
          expect(find.text('Alpha'), findsOneWidget);
        }
        await tester.pump(const Duration(milliseconds: 65));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(focus.hasPrimaryFocus, isTrue);
        expect(updates, [1, 2, 1]);
        expect(find.text('Beta'), findsOneWidget);
        expect(find.text('Alpha'), findsNothing);
        expect(find.text('Gamma'), findsNothing);
      },
    );
  }
}
