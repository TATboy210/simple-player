import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/ui/player/auto_hide_controller.dart';

class _Counter extends Ticker {
  _Counter(super.onTick);
  int stops = 0;

  @override
  void stop({bool canceled = false}) {
    stops++;
    super.stop(canceled: canceled);
  }
}

class _Provider implements TickerProvider {
  late final _Counter counter;

  @override
  Ticker createTicker(TickerCallback onTick) => counter = _Counter(onTick);
}

void main() {
  for (final delay in [0, 70]) {
    testWidgets('Pausing ${delay}ms into fade-out restores controls', (
      tester,
    ) async {
      final provider = _Provider();
      final playing = ValueNotifier(true);
      final c = AutoHideController(
        vsync: provider,
        isPlaying: playing,
        isFullscreen: false,
      );
      addTearDown(playing.dispose);
      addTearDown(c.dispose);
      c.hide();
      if (delay > 0) {
        await tester.pump();
        await tester.pump(Duration(milliseconds: delay));
        expect(c.opacity.value, inExclusiveRange(0.0, 1.0));
      }
      final before = provider.counter.stops;
      playing.value = false;
      expect(provider.counter.stops, greaterThan(before));
      await tester.pumpAndSettle();
      expect(c.visible.value, isTrue);
      expect(c.opacity.value, 1);
    });
  }

  testWidgets(
    'Mouse moves keep the hide timer alive without restarting visible controls',
    (tester) async {
      final provider = _Provider();
      final playing = ValueNotifier(true);
      final c = AutoHideController(
        vsync: provider,
        isPlaying: playing,
        isFullscreen: false,
      );
      addTearDown(playing.dispose);
      addTearDown(c.dispose);
      var timers = 0;
      var notifications = 0;
      c.opacity.addListener(() => notifications++);
      // On this SDK forward() stops the ticker even at the upper bound.
      // Only mouse moves can trigger that path during this interval.
      final initial = provider.counter.stops;
      await runZoned(
        () async {
          for (var i = 0; i <= 1000; i += 10) {
            c.onMouseMove(Duration(milliseconds: i));
            if (i < 1000) await tester.pump(const Duration(milliseconds: 10));
          }
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            timers++;
            return parent.createTimer(zone, duration, callback);
          },
        ),
      );
      final stops = provider.counter.stops - initial;
      expect(notifications, 0);
      expect(c.visible.value, isTrue);
      expect(c.opacity.value, 1);
      expect(timers, 11);
      expect(stops, 0);
    },
  );
}
