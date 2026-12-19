import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/ui/playlist/playlist_film_button.dart';
import 'package:simple_player_flutter/ui/playlist/playlist_tokens.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

Widget _host(bool reduce, VoidCallback onTap) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduce),
    child: Scaffold(
      body: Center(
        child: SizedBox(
          width: 160,
          height: 56,
          child: PlaylistFilmButton(
            icon: Icons.play_arrow,
            label: 'Play',
            onTap: onTap,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  final button = find.byType(PlaylistFilmButton);
  final icon = find.byIcon(Icons.play_arrow);
  final label = find.text('Play');
  const fade = Duration(milliseconds: Tokens.durationControlsFade);
  double opacity(WidgetTester tester, Finder child) => tester
      .widget<FadeTransition>(
        find.ancestor(of: child, matching: find.byType(FadeTransition)).first,
      )
      .opacity
      .value;

  testWidgets(
    'Film hover reveals both together without timers or horizontal movement',
    (tester) async {
      var taps = 0;
      await tester.pumpWidget(_host(true, () => taps++));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      var timers = 0;
      await runZoned(
        () => mouse.moveTo(tester.getCenter(button)),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            timers++;
            return parent.createTimer(zone, duration, callback);
          },
          createPeriodicTimer: (self, parent, zone, duration, callback) {
            timers++;
            return parent.createPeriodicTimer(zone, duration, callback);
          },
        ),
      );
      expect(timers, 0);
      await tester.pump();
      final x = tester.getCenter(icon).dx;
      await tester.pump(const Duration(milliseconds: 16));
      expect(opacity(tester, icon), greaterThan(0));
      expect(opacity(tester, label), opacity(tester, icon));
      await tester.pump(fade);
      expect(opacity(tester, label), 1);
      expect(tester.getCenter(icon).dx, x);
      await tester.tap(button);
      expect(taps, 1);
      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(opacity(tester, icon), 0);
      expect(opacity(tester, label), 0);
      await mouse.removePointer();
    },
  );

  testWidgets('Enabling reduced motion cancels a pending second stage', (
    tester,
  ) async {
    const iconDelay = Duration(milliseconds: PlaylistTokens.filmIconDelayMs);
    const textDelay = Duration(milliseconds: PlaylistTokens.filmTextDelayMs);
    final timers = <Timer>[];
    await tester.pumpWidget(_host(false, () {}));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await runZoned(
      () => mouse.moveTo(tester.getCenter(button)),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createTimer(zone, duration, callback);
          if (duration == iconDelay || duration == textDelay) timers.add(timer);
          return timer;
        },
      ),
    );
    await tester.pump(iconDelay - const Duration(milliseconds: 1));
    expect(opacity(tester, icon), 0);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(fade);
    expect(opacity(tester, icon), 1);
    expect(timers, hasLength(2));
    expect(timers.last.isActive, isTrue);
    await tester.pumpWidget(_host(true, () {}));
    expect(timers.last.isActive, isFalse);
    expect(opacity(tester, label), 1);
    final x = tester.getCenter(icon).dx;
    await tester.pumpWidget(_host(false, () {}));
    await tester.pump(textDelay);
    expect(tester.getCenter(icon).dx, closeTo(x, 0.01));
    await mouse.removePointer();
  });
}
