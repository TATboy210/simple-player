// ignore_for_file: no-empty-block
/// `StartupEntrance` 的行为测试 —— 外框淡入缝（关闭时零新增节点 / 开启后与居中
/// 内容同帧同参）与启动门的有界语义（就绪 / 超时 / 失败三条）。
///
/// `main()` 不在任何测试进程内执行，生产接线由源码文本契约测试锁定；本文件只锁
/// 缝本身的可观测行为。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/shared/empty_state.dart';
import 'package:simple_player_flutter/ui/shared/entrance_choreographer.dart';
import 'package:simple_player_flutter/ui/shared/startup_entrance.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 默认调色板的内容键 — 生产两个挂载点（壳 / 真源）共用的那一个键。
String _defaultKey() => EntranceChoreographer.keyFor(
  EntranceChoreographer.defaultBlobColors,
  EntranceChoreographer.defaultBlobOpacities,
);

/// 有界 settle — 泵推进 fake 微任务段，runAsync 放行真实异步段（toImage 的引擎
/// 回调），谓词成立即停；循环结束后断言收敛（先例
/// `entrance_choreography_test.dart` 的 `_settleUntil`）。至多 20 轮 × 50ms。
Future<void> _settleBlobs(WidgetTester tester) async {
  for (
    var i = 0;
    i < 20 && EntranceChoreographer.I.cachedImages(_defaultKey()) == null;
    i++
  ) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }
  await tester.pump();
  expect(
    EntranceChoreographer.I.cachedImages(_defaultKey()),
    isNotNull,
    reason: '不得带着在途光团生成结束用例',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // KernelLogger.I 未初始化即抛 StateError —— openGate 的 aurora_gate 诊断经
  // KernelLogger.I.debug 落盘（先例 entrance_choreography_test.dart）。
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  // 两个进程单例均带状态 —— setUp / tearDown 双复位，状态不得跨用例泄漏。
  setUp(() {
    StartupEntrance.I.resetForTesting();
    EntranceChoreographer.I.resetForTesting();
  });

  tearDown(() {
    StartupEntrance.I.resetForTesting();
    EntranceChoreographer.I.resetForTesting();
  });

  group('ChromeEntranceFade seam', () {
    testWidgets('关闭时原样返回同一 child 实例，widget 树零新增节点', (tester) async {
      // Arrange
      expect(StartupEntrance.I.chromeFadeEnabled, isFalse);
      const child = SizedBox(key: ValueKey('chrome-child'));

      // Act
      final wrapped = StartupEntrance.I.maybeWrapChrome(child);
      await tester.pumpWidget(
        Directionality(textDirection: TextDirection.ltr, child: wrapped),
      );

      // Assert — 同一实例（identical），树里没有 ChromeEntranceFade。
      expect(identical(wrapped, child), isTrue);
      expect(find.byType(ChromeEntranceFade), findsNothing);
      expect(find.byType(FadeTransition), findsNothing);
      expect(find.byKey(const ValueKey('chrome-child')), findsOneWidget);
    });

    testWidgets('开启后与居中内容同参淡入（Tokens.durationFade + easeOut）', (tester) async {
      // Arrange
      StartupEntrance.I.enableChromeFade();
      const child = SizedBox(key: ValueKey('chrome-child'));

      // Act — 挂载即起，无门控延迟。
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StartupEntrance.I.maybeWrapChrome(child),
        ),
      );

      // Assert — 恰一个 FadeTransition 包裹同一 child 实例。
      expect(find.byType(FadeTransition), findsOneWidget);
      final fade = tester.widget<FadeTransition>(find.byType(FadeTransition));
      expect(fade.child, same(child));
      expect(fade.opacity, isA<CurvedAnimation>());
      final curve = fade.opacity as CurvedAnimation;
      expect(curve.curve, Curves.easeOut);
      expect(curve.parent, isA<AnimationController>());
      final controller = curve.parent as AnimationController;
      expect(
        controller.duration,
        const Duration(milliseconds: Tokens.durationFade),
      );

      // Assert — t=0 约 0；50ms 后 > 0；200ms（400ms 中点）≈ easeOut(0.5) 且 < 1；
      // 450ms 后等于 1.0。
      expect(fade.opacity.value, closeTo(0, 1e-6));
      await tester.pump(const Duration(milliseconds: 50));
      expect(fade.opacity.value, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 150));
      expect(fade.opacity.value, closeTo(Curves.easeOut.transform(0.5), 1e-6));
      expect(fade.opacity.value, lessThan(1));
      await tester.pump(const Duration(milliseconds: 250));
      expect(fade.opacity.value, 1.0);
    });

    testWidgets('与 EmptyState 居中内容同帧同参淡入', (tester) async {
      // Arrange
      StartupEntrance.I.enableChromeFade();
      const chromeChild = SizedBox(key: ValueKey('chrome-child'));

      // Act — 同一次 pumpWidget 里挂居中内容与外框兄弟节点。
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: EmptyState(onOpenFile: () {}, fadeInOnMount: true),
                ),
                StartupEntrance.I.maybeWrapChrome(chromeChild),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      // Assert — EmptyState 内那唯一一个「child 为 RepaintBoundary」的
      // FadeTransition（即居中内容入场）与外框 FadeTransition 同帧同参。
      final contentFade = tester.widget<FadeTransition>(
        find.descendant(
          of: find.byType(EmptyState),
          matching: find.byWidgetPredicate(
            (Widget w) => w is FadeTransition && w.child is RepaintBoundary,
          ),
        ),
      );
      final chromeFade = tester.widget<FadeTransition>(
        find.descendant(
          of: find.byType(ChromeEntranceFade),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(
        (contentFade.opacity.value - chromeFade.opacity.value).abs(),
        lessThanOrEqualTo(1e-6),
      );

      // Assert — 淡入走完后两者都等于 1.0。
      await tester.pump(const Duration(milliseconds: 500));
      expect(contentFade.opacity.value, 1.0);
      expect(chromeFade.opacity.value, 1.0);

      // 用例纪律 — 不得带着在途光团生成结束。
      await _settleBlobs(tester);
    });
  });

  group('StartupEntrance.openGate', () {
    testWidgets('有界语义：就绪返回 true，超时与失败返回 false 且不抛', (tester) async {
      // Assert — 硬上界。
      expect(StartupEntrance.gateTimeout, const Duration(milliseconds: 300));

      // Act / Assert — 就绪。
      final ready = await tester.runAsync(
        () => StartupEntrance.I.openGate(
          timeout: const Duration(milliseconds: 50),
          ready: Future<void>.value(),
        ),
      );
      expect(ready, isTrue);

      // Act / Assert — 永不完成 → 超时返回 false，不抛。
      final timedOut = await tester.runAsync(
        () => StartupEntrance.I.openGate(
          timeout: const Duration(milliseconds: 50),
          ready: Completer<void>().future,
        ),
      );
      expect(timedOut, isFalse);
      expect(tester.takeException(), isNull);

      // Act / Assert — 生成失败（缓存层把失败包成 StateError）→ 返回 false，不抛。
      final failed = await tester.runAsync(
        () => StartupEntrance.I.openGate(
          timeout: const Duration(milliseconds: 50),
          ready: Future<void>.error(StateError('x')),
        ),
      );
      expect(failed, isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
