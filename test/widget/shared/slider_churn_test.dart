import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/ui/player/volume_controls.dart';
import 'package:simple_player_flutter/ui/shared/osd_overlay.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';
import 'package:simple_player_flutter/ui/shared/setting_slider_row.dart';

void main() {
  final slider = find.byType(PlainSlider);
  final canvas = find.descendant(
    of: slider,
    matching: find.byType(CustomPaint),
  );
  Widget host(Widget child) => MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(width: 320, child: Center(child: child)),
      ),
    ),
  );

  testWidgets(
    '100 volume updates retain the painter and paint the last value',
    (tester) async {
      final volume = ValueNotifier(0.5);
      final writes = <double>[];
      addTearDown(volume.dispose);
      addTearDown(OsdService.I.hide);
      await tester.pumpWidget(
        host(VolumeSlider(volume: volume, onSetVolume: writes.add)),
      );
      final bar = tester.widget<PlainSlider>(slider);
      final painters = <CustomPainter?>{
        tester.widget<CustomPaint>(canvas).painter,
      };
      var builds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (element.widget is VolumeSlider) builds++;
      };
      try {
        bar.onChangeStart!(0.5);
        for (var i = 1; i <= 100; i++) {
          bar.onChanged!(i / 100);
          await tester.pump(const Duration(milliseconds: 8));
          painters.add(tester.widget<CustomPaint>(canvas).painter);
        }
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(builds, lessThanOrEqualTo(1));
      expect(painters, hasLength(1));
      expect(
        canvas,
        paints..circle(
          x: tester.getSize(canvas).width - bar.overlayRadius,
          radius: bar.thumbRadius,
        ),
      );
      expect(writes.length, inInclusiveRange(1, 8));
      bar.onChangeEnd!(1);
      expect(writes.last, 1);
      final count = writes.length;
      await tester.pump(const Duration(milliseconds: 150));
      expect(writes, hasLength(count));
      expect(tester.widget<PlainSlider>(slider).value, volume.value);
    },
  );

  testWidgets('a burst paints the final value and detaches the old source', (
    tester,
  ) async {
    final first = ValueNotifier(0.2);
    final next = ValueNotifier(0.4);
    addTearDown(first.dispose);
    addTearDown(next.dispose);
    final steps = <double>[];
    Widget subject(ValueNotifier<double> source) => host(
      PlainSlider(value: 0, valueListenable: source, onChanged: steps.add),
    );
    await tester.pumpWidget(subject(first));
    final painter = tester.widget<CustomPaint>(canvas).painter;
    for (var i = 1; i <= 100; i++) {
      first.value = i / 100;
    }
    await tester.pump();
    expect(tester.widget<CustomPaint>(canvas).painter, same(painter));
    expect(canvas, paints..circle(x: 310, radius: 5));
    expect(tester.getSemantics(slider).getSemanticsData().value, '100%');
    await tester.pumpWidget(subject(next));
    first.value = 0.7;
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump();
    expect(tester.getSemantics(slider).getSemanticsData().value, '40%');
    expect(canvas, paints..circle(x: 130, radius: 5));
    final semantics = tester.widget<Semantics>(
      find.descendant(
        of: slider,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.slider == true,
        ),
      ),
    );
    semantics.properties.onIncrease!();
    expect(steps.single, closeTo(0.45, 1e-9));
    await tester.pumpWidget(const SizedBox.shrink());
    next.value = 0.3;
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'setting readout tracks drag, debounce and release have separate timing',
    (tester) async {
      final setting = ValueNotifier(0.0);
      addTearDown(setting.dispose);
      final writes = <double>[];
      setting.addListener(() => writes.add(setting.value));
      await tester.pumpWidget(
        host(SettingSliderRow(label: 'Brightness', notifier: setting)),
      );
      final painter = tester.widget<CustomPaint>(canvas).painter;
      final bar = tester.widget<PlainSlider>(slider);
      bar.onChangeStart?.call(0);
      bar.onChanged!(0.4);
      await tester.pump(const Duration(milliseconds: 49));
      expect(find.text('40'), findsOneWidget);
      expect(writes, isEmpty);
      bar.onChanged!(0.6);
      await tester.pump(const Duration(milliseconds: 49));
      expect(find.text('60'), findsOneWidget);
      expect(writes, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(writes, [0.6]);
      bar.onChanged!(0.8);
      bar.onChangeEnd!(0.8);
      expect(writes, [0.6, 0.8]);
      await tester.pump();
      expect(find.text('80'), findsOneWidget);
      expect(tester.widget<CustomPaint>(canvas).painter, same(painter));
      expect(tester.widget<PlainSlider>(slider), same(bar));
      await tester.pump(const Duration(milliseconds: 80));
      expect(writes, [0.6, 0.8]);
      setting.value = -0.4;
      await tester.pump();
      expect(find.text('-40'), findsOneWidget);
      expect(tester.widget<PlainSlider>(slider).value, -0.4);
    },
  );

  testWidgets(
    'setting source replacement and unmount discard pending updates',
    (tester) async {
      final first = ValueNotifier(0.3);
      final next = ValueNotifier(-0.2);
      addTearDown(first.dispose);
      addTearDown(next.dispose);
      Widget subject(ValueNotifier<double> source) =>
          host(SettingSliderRow(label: 'Brightness', notifier: source));
      await tester.pumpWidget(subject(first));
      final oldBar = tester.widget<PlainSlider>(slider);
      oldBar.onChangeStart!(first.value);
      oldBar.onChanged!(0.9);
      await tester.pumpWidget(subject(next));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('-20'), findsOneWidget);
      expect(first.value, 0.3);
      expect(next.value, -0.2);
      tester.widget<PlainSlider>(slider).onChanged!(0.5);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 60));
      expect(next.value, -0.2);
    },
  );

  testWidgets(
    'setting keyboard repeats use local steps and commit without an end',
    (tester) async {
      final setting = ValueNotifier(0.0);
      addTearDown(setting.dispose);
      await tester.pumpWidget(
        host(SettingSliderRow(label: 'Brightness', notifier: setting)),
      );
      final focus = tester.widget<Focus>(
        find.descendant(of: slider, matching: find.byType(Focus)),
      );
      focus.focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 49));
      expect(find.text('20'), findsOneWidget);
      expect(setting.value, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(setting.value, closeTo(0.2, 1e-9));
      setting.value = 0;
      await tester.pump();
      expect(find.text('0'), findsOneWidget);
    },
  );
}
