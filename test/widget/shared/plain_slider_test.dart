// ignore_for_file: no-empty-block
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/ui/player/volume_controls.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';
import 'package:simple_player_flutter/ui/shared/setting_slider_row.dart';

/// PlainSlider 契约 — 替换 Material Slider 的根因: 后者常驻值指示器
/// OverlayPortal, 其语义节点挂在 Overlay 根下, Windows 无障碍桥每次更新报
/// `Failed to update ui::AXTree` 并重建整树 (控制栏鼠标移动卡顿源).
void main() {
  Widget host(Widget child) => MaterialApp(
    home: Scaffold(
      body: Center(child: SizedBox(width: 200, child: child)),
    ),
  );

  testWidgets('volume slider and setting row contain no OverlayPortal', (
    tester,
  ) async {
    final volume = ValueNotifier(0.5);
    final setting = ValueNotifier(0.0);
    addTearDown(volume.dispose);
    addTearDown(setting.dispose);
    await tester.pumpWidget(
      host(
        Column(
          children: [
            VolumeSlider(volume: volume, onSetVolume: (_) {}),
            SettingSliderRow(label: 'x', notifier: setting),
          ],
        ),
      ),
    );
    expect(find.byType(OverlayPortal), findsNothing);
    expect(find.byType(Slider), findsNothing);
  });

  testWidgets('pointer drag reports start/changed/end in Material order', (
    tester,
  ) async {
    final log = <String>[];
    var value = 0.5;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => PlainSlider(
            value: value,
            onChangeStart: (v) => log.add('start'),
            onChanged: (v) => setState(() => value = v),
            onChangeEnd: (v) => log.add('end:${v.toStringAsFixed(2)}'),
          ),
        ),
      ),
    );
    final rect = tester.getRect(find.byType(PlainSlider));
    final gesture = await tester.startGesture(rect.center);
    await gesture.moveTo(Offset(rect.right, rect.center.dy));
    await gesture.up();
    await tester.pump();
    expect(value, 1.0);
    expect(log, ['start', 'end:1.00']);
  });

  testWidgets('arrow keys step 5% via onChanged only when focused', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    final changes = <double>[];
    var starts = 0;
    await tester.pumpWidget(
      host(
        PlainSlider(
          focusNode: node,
          value: 0.5,
          onChanged: changes.add,
          onChangeStart: (_) => starts++,
        ),
      ),
    );
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    expect(changes, [closeTo(0.55, 1e-9), closeTo(0.45, 1e-9)]);
    expect(starts, 0, reason: '键盘路径不发 onChangeStart (Material 同语义)');
  });

  testWidgets('exposes slider semantics with increase/decrease actions', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(host(PlainSlider(value: 0.3, onChanged: (_) {})));
    expect(
      tester.getSemantics(find.byType(PlainSlider)),
      matchesSemantics(
        isSlider: true,
        isEnabled: true,
        hasEnabledState: true,
        isFocusable: true,
        value: '30%',
        increasedValue: '35%',
        decreasedValue: '25%',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    handle.dispose();
  });

  // ── 可选键盘步进、Shift 粗调与语义值回调：不传即逐位保持上面的现状 ──

  /// 整数百分之一网格的步进闭包：先把旧值四舍五入到格点，再走一步。
  ///
  /// 在整数格上算完只除一次，每个结果都是 k/100 的最近双精度数；逐次
  /// 累加 0.1 会漂移（第三次得到 0.30000000000000004）。
  double gridStep(double value, int direction, bool coarse) =>
      ((value * 100).round() + direction * (coarse ? 10 : 1)) / 100;

  String signed(double value) =>
      value < 0 ? '${(value * 100).round()}' : '+${(value * 100).round()}';

  /// 挂一个带网格步进的滑条并聚焦；返回它的值来源。
  Future<ValueNotifier<double>> pumpGridSlider(
    WidgetTester tester, {
    required List<double> changes,
    double start = 0,
    String Function(double)? semanticValueBuilder,
    String? semanticLabel,
  }) async {
    final value = ValueNotifier(start);
    addTearDown(value.dispose);
    await tester.pumpWidget(
      host(
        PlainSlider(
          value: value.value,
          valueListenable: value,
          keyboardStepper: gridStep,
          semanticValueBuilder: semanticValueBuilder,
          semanticLabel: semanticLabel,
          onChanged: (v) {
            changes.add(v);
            value.value = v;
          },
        ),
      ),
    );
    final focus = tester.widget<Focus>(
      find.descendant(
        of: find.byType(PlainSlider),
        matching: find.byType(Focus),
      ),
    );
    focus.focusNode!.requestFocus();
    await tester.pump();
    return value;
  }

  Future<void> tapKey(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(key);
    await tester.sendKeyUpEvent(key);
  }

  testWidgets('without a stepper Shift leaves the 5% step unchanged', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    final changes = <double>[];
    await tester.pumpWidget(
      host(PlainSlider(focusNode: node, value: 0.5, onChanged: changes.add)),
    );
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tapKey(tester, LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    // 音量条不传 stepper：Shift 不得改变既有步长（区间 5%）。
    expect(changes, [closeTo(0.55, 1e-9)]);
  });

  testWidgets(
    'a grid stepper lands exactly on each hundredth in ten fine steps',
    (tester) async {
      final changes = <double>[];
      await pumpGridSlider(tester, changes: changes);
      for (var i = 0; i < 10; i++) {
        await tapKey(tester, LogicalKeyboardKey.arrowRight);
      }
      expect(changes, [
        0.01,
        0.02,
        0.03,
        0.04,
        0.05,
        0.06,
        0.07,
        0.08,
        0.09,
        0.1,
      ]);
    },
  );

  testWidgets('holding Shift steps 0.1 instead of 0.01', (tester) async {
    final changes = <double>[];
    await pumpGridSlider(tester, changes: changes);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tapKey(tester, LogicalKeyboardKey.arrowRight);
    await tapKey(tester, LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(changes, [0.1, 0.0]);
  });

  testWidgets('ten Shift steps land exactly on 1.0 and ten back on 0.0', (
    tester,
  ) async {
    final changes = <double>[];
    await pumpGridSlider(tester, changes: changes);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (var i = 0; i < 10; i++) {
      await tapKey(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(changes, [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0]);
    for (var i = 0; i < 10; i++) {
      await tapKey(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(changes.skip(10), [
      0.9,
      0.8,
      0.7,
      0.6,
      0.5,
      0.4,
      0.3,
      0.2,
      0.1,
      0.0,
    ]);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  });

  testWidgets('key repeats go through the same stepping, Shift included', (
    tester,
  ) async {
    final changes = <double>[];
    await pumpGridSlider(tester, changes: changes);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    expect(changes, [0.01, 0.02, 0.03]);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(changes.skip(3), [0.13, 0.23]);
  });

  testWidgets(
    'a value builder formats value, increasedValue and decreasedValue with a label',
    (tester) async {
      final handle = tester.ensureSemantics();
      final changes = <double>[];
      final value = await pumpGridSlider(
        tester,
        changes: changes,
        start: 0.37,
        semanticValueBuilder: signed,
        semanticLabel: 'Brightness',
      );
      expect(
        tester.getSemantics(find.byType(PlainSlider)),
        matchesSemantics(
          isSlider: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
          label: 'Brightness',
          value: '+37',
          increasedValue: '+38',
          decreasedValue: '+36',
          hasIncreaseAction: true,
          hasDecreaseAction: true,
        ),
      );
      value.value = 0.38;
      await tester.pump();
      final data = tester
          .getSemantics(find.byType(PlainSlider))
          .getSemanticsData();
      expect(data.value, '+38');
      expect(data.increasedValue, '+39');
      handle.dispose();
    },
  );

  testWidgets('the semantic value follows every change the builder can see', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final changes = <double>[];
    // 带一位小数的格式化：同一整数百分比内的变化也会改变文本。
    final value = await pumpGridSlider(
      tester,
      changes: changes,
      start: 0.371,
      semanticValueBuilder: (v) => '+${(v * 1000).round() / 10}',
    );
    String text() =>
        tester.getSemantics(find.byType(PlainSlider)).getSemanticsData().value;
    expect(text(), '+37.1');
    // 0.371 → 0.374 仍四舍五入为 37%：挂在整数百分比上的实现不会刷新。
    value.value = 0.374;
    await tester.pump();
    expect(text(), '+37.4');
    handle.dispose();
  });
}
