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

  // ── 设置行：提交时序交给 SliderCommitScheduler（探针 B1–B3、B6 的翻转）──
  // 这些探针在 HEAD 上是绿的，因为它们钉的是有缺陷的现状：拖动期间 0 次
  // 写入、卸载丢弃末值。下面的用例把断言翻过来。
  // 注意：addTearDown 先于框架卸载组件树运行。用例若在有待发值时失败，
  // 行在收尾卸载时补齐末值会连锁报一条「ValueNotifier used after being
  // disposed」，那不是独立的失败。

  /// 整数百分之一网格的步进闭包（与 plain_slider_test 同形）。
  double gridStep(double value, int direction, bool coarse) =>
      ((value * 100).round() + direction * (coarse ? 10 : 1)) / 100;

  String signed(double value) =>
      value < 0 ? '${(value * 100).round()}' : '+${(value * 100).round()}';

  testWidgets(
    'setting drag commits the first value at once and one latest value per window',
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
      for (var i = 1; i <= 10; i++) {
        bar.onChanged!(i / 10);
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('${i * 10}'), findsOneWidget);
      }
      // 探针 B1：HEAD 上松手前是 0 次写入。
      expect(writes, [0.1, 0.4, 0.7, 1.0]);
      bar.onChangeEnd!(1);
      await tester.pump(const Duration(milliseconds: 100));
      expect(writes, [0.1, 0.4, 0.7, 1.0]);
      expect(setting.value, 1.0);
      expect(tester.widget<CustomPaint>(canvas).painter, same(painter));
      expect(tester.widget<PlainSlider>(slider), same(bar));
    },
  );

  testWidgets('setting drag of 100 inputs stays inside the write bound', (
    tester,
  ) async {
    final setting = ValueNotifier(0.0);
    addTearDown(setting.dispose);
    final writes = <double>[];
    setting.addListener(() => writes.add(setting.value));
    await tester.pumpWidget(
      host(SettingSliderRow(label: 'Brightness', notifier: setting)),
    );
    final bar = tester.widget<PlainSlider>(slider);
    bar.onChangeStart?.call(0);
    for (var i = 1; i <= 100; i++) {
      bar.onChanged!(i / 100);
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 探针 B2：HEAD 上期间 0 次。上界 1 + 1600/50 + 1，下界排除「只在松手写」。
    expect(writes.length, inInclusiveRange(30, 34));
    bar.onChangeEnd!(1);
    expect(writes.last, 1.0);
    expect(setting.value, 1.0);
  });

  testWidgets(
    'setting keyboard hold commits while held and lands the last value',
    (tester) async {
      final setting = ValueNotifier(0.0);
      addTearDown(setting.dispose);
      final writes = <double>[];
      setting.addListener(() => writes.add(setting.value));
      await tester.pumpWidget(
        host(SettingSliderRow(label: 'Brightness', notifier: setting)),
      );
      final focus = tester.widget<Focus>(
        find.descendant(of: slider, matching: find.byType(Focus)),
      );
      focus.focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      for (var i = 0; i < 9; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 16));
      }
      // 探针 B3：HEAD 上按住期间 0 次写入。
      expect(writes, isNotEmpty);
      expect(find.text('100'), findsOneWidget);
      // 键盘没有松手回调：最后一次输入后 50 ms 内由窗口提交末值。
      await tester.pump(const Duration(milliseconds: 50));
      expect(writes.last, closeTo(1.0, 1e-9));
      expect(setting.value, closeTo(1.0, 1e-9));
    },
  );

  testWidgets('setting unmount within 50 ms of a step commits the last value', (
    tester,
  ) async {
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
    // 首步立即提交；第二步还压在窗口里。
    expect(setting.value, closeTo(0.1, 1e-9));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(setting.value, closeTo(0.1, 1e-9));
    // 探针 B6：HEAD 上卸载把未提交的步进丢弃。
    await tester.pumpWidget(const SizedBox.shrink());
    expect(setting.value, closeTo(0.2, 1e-9));
    await tester.pump(const Duration(milliseconds: 100));
    expect(setting.value, closeTo(0.2, 1e-9));
    expect(tester.takeException(), isNull);
  });

  testWidgets('setting source replacement drops the old pending value', (
    tester,
  ) async {
    final first = ValueNotifier(0.3);
    final next = ValueNotifier(-0.2);
    addTearDown(first.dispose);
    addTearDown(next.dispose);
    final firstWrites = <double>[];
    first.addListener(() => firstWrites.add(first.value));
    Widget subject(ValueNotifier<double> source) =>
        host(SettingSliderRow(label: 'Brightness', notifier: source));
    await tester.pumpWidget(subject(first));
    final oldBar = tester.widget<PlainSlider>(slider);
    oldBar.onChangeStart!(first.value);
    oldBar.onChanged!(0.9);
    oldBar.onChanged!(0.95);
    expect(firstWrites, [0.9]);
    // 换源：待发的 0.95 不得写进旧来源，也不得经旧回调写进新来源。
    await tester.pumpWidget(subject(next));
    await tester.pump(const Duration(milliseconds: 60));
    expect(firstWrites, [0.9]);
    expect(next.value, -0.2);
    expect(find.text('-20'), findsOneWidget);
    tester.widget<PlainSlider>(slider).onChanged!(0.5);
    expect(next.value, 0.5);
  });

  testWidgets(
    'setting external source change drops the pending value and wins',
    (tester) async {
      final setting = ValueNotifier(0.0);
      addTearDown(setting.dispose);
      await tester.pumpWidget(
        host(SettingSliderRow(label: 'Brightness', notifier: setting)),
      );
      final bar = tester.widget<PlainSlider>(slider);
      bar.onChangeStart?.call(0);
      bar.onChanged!(0.4);
      bar.onChanged!(0.6);
      expect(setting.value, 0.4);
      // 复位或外部新值：过时的 0.6 不得回写，读数跟随来源。
      setting.value = -0.4;
      await tester.pump();
      expect(find.text('-40'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(setting.value, -0.4);
      expect(tester.widget<PlainSlider>(slider).value, -0.4);
      // 复位之后迟到的松手也不得把过时的拖动值写回。
      bar.onChangeEnd!(0.6);
      expect(setting.value, -0.4);
    },
  );

  testWidgets('外部恢复上次提交值时读数也要恢复', (tester) async {
    final setting = ValueNotifier(0.0);
    addTearDown(setting.dispose);
    await tester.pumpWidget(
      host(SettingSliderRow(label: 'Brightness', notifier: setting)),
    );
    tester.widget<PlainSlider>(slider).onChanged!(.4);
    setting.value = 0;
    setting.value = .4;
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.widget<PlainSlider>(slider).value, .4);
    expect(find.text('40'), findsOneWidget);
  });

  testWidgets('换片前按住的指针不能继续写入，重新按下仍可调节', (tester) async {
    final setting = ValueNotifier(0.0);
    final revision = ValueNotifier(0);
    addTearDown(setting.dispose);
    addTearDown(revision.dispose);
    await tester.pumpWidget(
      host(
        SettingSliderRow(
          label: 'Brightness',
          notifier: setting,
          invalidateSignals: [revision],
        ),
      ),
    );
    final box = tester.getRect(slider);
    final drag = await tester.startGesture(
      box.centerLeft + const Offset(16, 0),
    );
    await drag.moveTo(box.center);
    await tester.pump();
    final expected = setting.value;
    expect(expected, isNot(0));
    revision.value++;
    await drag.moveTo(box.centerRight - const Offset(18, 0));
    await drag.moveTo(box.centerRight - const Offset(10, 0));
    await drag.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(setting.value, expected);
    await tester.tapAt(box.centerRight - const Offset(10, 0));
    await tester.pump(const Duration(milliseconds: 100));
    expect(setting.value, isNot(expected));
  });

  testWidgets(
    'setting invalidate signals drop the pending value and adopt the source',
    (tester) async {
      final setting = ValueNotifier(0.0);
      final resetEpoch = ChangeNotifier();
      addTearDown(setting.dispose);
      addTearDown(resetEpoch.dispose);
      await tester.pumpWidget(
        host(
          SettingSliderRow(
            label: 'Brightness',
            notifier: setting,
            invalidateSignals: [resetEpoch],
          ),
        ),
      );
      final bar = tester.widget<PlainSlider>(slider);
      bar.onChangeStart?.call(0);
      bar.onChanged!(0.4);
      bar.onChanged!(0.6);
      await tester.pump();
      expect(find.text('60'), findsOneWidget);
      // 来源没变也要能让待发值过期（换片、复位纪元这类信号）。
      resetEpoch.notifyListeners();
      await tester.pump();
      expect(find.text('40'), findsOneWidget);
      bar.onChangeEnd!(0.6);
      await tester.pump(const Duration(milliseconds: 100));
      expect(setting.value, 0.4);
      // 卸载后信号再触发不得触碰已释放的行：泄漏的监听会把来源的新值
      // 写进已释放的读数并触发断言。
      await tester.pumpWidget(const SizedBox.shrink());
      setting.value = 0.9;
      resetEpoch.notifyListeners();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('setting row forwards the stepper, value builder and label', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final setting = ValueNotifier(0.0);
    addTearDown(setting.dispose);
    await tester.pumpWidget(
      host(
        SettingSliderRow(
          label: 'Brightness',
          notifier: setting,
          keyboardStepper: gridStep,
          semanticValueBuilder: signed,
          semanticLabel: 'Brightness level',
        ),
      ),
    );
    expect(
      tester.getSemantics(slider),
      matchesSemantics(
        isSlider: true,
        isEnabled: true,
        hasEnabledState: true,
        isFocusable: true,
        label: 'Brightness level',
        value: '+0',
        increasedValue: '+1',
        decreasedValue: '-1',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    final focus = tester.widget<Focus>(
      find.descendant(of: slider, matching: find.byType(Focus)),
    );
    focus.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(setting.value, 0.1);
    handle.dispose();
  });
}
