/// 极光光团进程级共享缓存契约测试 (v3.0 审计 002 / FE-START-01)。
///
/// 只经公开接口断言 (arm / ensureImages / cachedImages / keyFor /
/// resetForTesting, 以及两个生产挂载点的 widget 配置) — tdd SKILL.md:10:
/// 测试验证行为而非实现细节。
///
/// 缓存层契约:
/// 1. keyFor 内容寻址 — 内容相等即同键, 任一颜色 / 不透明度不同即异键;
/// 2. 在途单飞 — 未预生成时同步连发两次请求只生成一份 (同一列表实例);
/// 3. arm 幂等 — 重复调用不产生第二次生成;
/// 4. 淘汰上限 2 键 — 第 3 键完成时逐出最早键并释放其图像;
/// 5. 失败不缓存 — 失败 Future 以 StateError 完成、在途键清除、同参重试得新
///    Future。
///
/// 挂载级契约 (审计 002 验收向量 V1–V5; V2 在途腿与 V3 即上面的缓存层用例):
/// - V1 壳 + 真源合计生成 1 次 — 两个挂载点共用同一缓存列表;
/// - V2 二次挂载命中 — 不 arm 直接挂载, 缓存只可能由 widget 经缓存请求填充;
/// - V4 生成失败优雅降级 — 一条 WARNING 行 + 纯色底 + 不上错误卡 + 重新挂载重试;
/// - V5 实例销毁不销毁共享图像;
/// - V5b 在途卸载 — 完成回调晚于 dispose 到达时不触碰已释放的 repaint 通知器。
///
/// 测试纪律: 进程单例带状态 — setUp / tearDown 均 resetForTesting; 触发过生成
/// 的用例结束前必须收敛并断言 (在途生成不得跨用例, 01-RESEARCH「测试设施事实」
/// 第 3 条); toImage 的完成时机属引擎实现行为而非契约 (RESEARCH A5), 故以
/// pump + runAsync 有界交替 settle。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/engine/engine_state.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/shared/aurora_background.dart';
import 'package:simple_player_flutter/ui/shared/empty_state.dart';
import 'package:simple_player_flutter/ui/shared/entrance_choreographer.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 挂载单个 AuroraBackground (aurora_background_test.dart `_buildSubject`
/// 同形: Stack 祖先 + 默认调色板可覆写)。
Widget _auroraHost({
  List<Color> blobColors = EntranceChoreographer.defaultBlobColors,
  List<double> blobOpacities = EntranceChoreographer.defaultBlobOpacities,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Stack(
        children: [
          AuroraBackground(
            blobColors: blobColors,
            blobOpacities: blobOpacities,
          ),
        ],
      ),
    ),
  );
}

/// 壳配置 — 生产挂载点 player_feature.dart `_progressiveShell` 同形
/// (const EmptyState(engineState: null, shellMode: true), 仅渲染极光背景)。
/// 与真源配置用不同 key: 两个实例是先卸载后新建的两个 State, 而非同一
/// State 的 didUpdateWidget。
Widget _shellApp() {
  return const MaterialApp(
    home: Scaffold(
      body: EmptyState(
        key: ValueKey('shell'),
        engineState: null,
        shellMode: true,
      ),
    ),
  );
}

/// 真源配置 — 生产挂载点 player_feature.dart `_emptyState` 同形
/// (onOpenFile / dragHoveringListenable / engineState / fadeInOnMount: true)。
/// 真源空置态读 AppLocalizations, 故带本地化委托。
Widget _realApp(ValueNotifier<bool> hover, ValueNotifier<MediaState> state) {
  return MaterialApp(
    localizationsDelegates: l10nDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: EmptyState(
        key: const ValueKey('real'),
        onOpenFile: () {},
        dragHoveringListenable: hover,
        engineState: state,
        fadeInOnMount: true,
      ),
    ),
  );
}

/// 空树 — 卸载挂载中的实例 (aurora_background_test.dart 清理用例同形)。
const _blankApp = MaterialApp(home: Scaffold(body: SizedBox()));

/// 默认调色板的内容键 — 生产两个挂载点 (壳 / 真源) 共用的那一个键。
String _defaultKey() => EntranceChoreographer.keyFor(
  EntranceChoreographer.defaultBlobColors,
  EntranceChoreographer.defaultBlobOpacities,
);

/// 有界 settle — 泵推进 fake 微任务段, runAsync 放行真实异步段 (toImage 的
/// 引擎回调), 谓词成立即停; 循环结束后断言收敛 (先例
/// player_feature_progressive_mount_test.dart `_driveRealIoChain`)。
///
/// 至多 20 轮 × 50ms。不收敛即判红 — 不得带着在途生成结束用例。
Future<void> _settleUntil(
  WidgetTester tester,
  bool Function() isReady, {
  required String reason,
}) async {
  for (var i = 0; i < 20 && !isReady(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }
  await tester.pump();
  expect(isReady(), isTrue, reason: reason);
}

/// 经 runAsync 放行真实异步, 请求并等待一个键的图像就绪 (该键的首个请求方)。
Future<List<ui.Image>> _ensureImages(
  WidgetTester tester,
  EntranceChoreographer choreographer, {
  required List<Color> colors,
  required List<double> opacities,
}) async {
  final outcome = await tester.runAsync(
    () => choreographer.ensureImages(colors: colors, opacities: opacities),
  );
  if (outcome == null) {
    throw StateError('runAsync 内 ensureImages 未返回结果');
  }
  return outcome;
}

/// 断言图像列表非 null、恰 3 张且全部未释放 — 进程级缓存独占持有的不变量。
void _expectLiveImages(List<ui.Image>? images, {required String reason}) {
  expect(images, isNotNull, reason: '$reason — 列表非 null');
  final list = images ?? const <ui.Image>[];
  expect(list, hasLength(3), reason: '$reason — 恰 3 张');
  for (final image in list) {
    expect(image.debugDisposed, isFalse, reason: '$reason — 图像未释放');
  }
}

/// 断言 3 张图像全部已释放 (被逐出键的释放契约)。
void _expectDisposedImages(List<ui.Image> images, {required String reason}) {
  expect(images, hasLength(3), reason: '$reason — 恰 3 张');
  for (final image in images) {
    expect(image.debugDisposed, isTrue, reason: '$reason — 图像已释放');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // KernelLogger.I 未初始化即抛 StateError (kernel_logger.dart); 预热失败分支
  // 经它落 WARN — 先例 player_feature_progressive_mount_test.dart。
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late EntranceChoreographer choreo;

  setUp(() {
    choreo = EntranceChoreographer.I;
    choreo.resetForTesting();
  });

  tearDown(() {
    choreo.resetForTesting();
  });

  /// 捕获 debugPrint 输出 — 重定向顶层 callback 到行列表, 测试结束自动还原。
  ///
  /// Captures sink output by reassigning the top-level `debugPrint` callback
  /// (a settable variable in flutter/foundation) and registers restoration
  /// via [addTearDown]. Local to main() so it cannot leak state across files.
  /// (test/diagnostics/kernel_logger_test.dart `captureDebugPrint` 同款 —
  /// 控制台 WARN 经 _DebugPrintOutput 调用顶层 debugPrint, 重定向即截获。)
  List<String> captureDebugPrint() {
    final lines = <String>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      lines.add(message ?? '');
    };
    addTearDown(() => debugPrint = original);
    return lines;
  }

  group('EntranceChoreographer.keyFor', () {
    test('内容寻址 — 内容相等的独立列表同键, 颜色或不透明度不同即异键', () {
      // 两个独立构造、内容相等的列表 (非常量同一性) — 键按内容寻址。
      final colorsA = <Color>[
        Tokens.auroraBlue1,
        Tokens.auroraBlue2,
        Tokens.auroraBlue3,
      ];
      final colorsB = List<Color>.of(<Color>[
        Tokens.auroraBlue1,
        Tokens.auroraBlue2,
        Tokens.auroraBlue3,
      ]);
      final opacitiesA = <double>[0.08, 0.06, 0.05];
      final opacitiesB = List<double>.of(<double>[0.08, 0.06, 0.05]);
      expect(identical(colorsA, colorsB), isFalse, reason: '前置: 两列表独立');

      final keyA = EntranceChoreographer.keyFor(colorsA, opacitiesA);
      final keyB = EntranceChoreographer.keyFor(colorsB, opacitiesB);
      expect(keyA, keyB, reason: '内容相等 → 同键');

      // 任一不透明度不同 → 异键
      final keyOpacity = EntranceChoreographer.keyFor(colorsA, <double>[
        0.09,
        0.06,
        0.05,
      ]);
      expect(keyOpacity, isNot(keyA), reason: '不透明度不同 → 异键');

      // 任一颜色不同 → 异键
      final keyColor = EntranceChoreographer.keyFor(<Color>[
        Tokens.auroraBlue1,
        Tokens.auroraBlue1,
        Tokens.auroraBlue3,
      ], opacitiesA);
      expect(keyColor, isNot(keyA), reason: '颜色不同 → 异键');

      // 键文本以图像尺寸 token 的数值开头 (尺寸入键)。
      expect(keyA, startsWith('${Tokens.auroraBlobImageSize}|'));
    });
  });

  group('EntranceChoreographer 缓存层', () {
    testWidgets('在途单飞 — 未预生成时同步连发两次请求只生成一份 (同一列表实例)', (tester) async {
      final key = _defaultKey();
      expect(choreo.cachedImages(key), isNull, reason: '前置: 全新复位、未 arm, 缓存为空');

      late final List<ui.Image> first;
      late final List<ui.Image> second;
      await tester.runAsync(() async {
        // 两次调用在任何 settle 之前同步连发 — 第二次只能合流到在途请求
        // (缺少在途合流时第二次会生成另一份列表, same 断言即红)。
        final firstFuture = choreo.ensureImages(
          colors: EntranceChoreographer.defaultBlobColors,
          opacities: EntranceChoreographer.defaultBlobOpacities,
        );
        final secondFuture = choreo.ensureImages(
          colors: EntranceChoreographer.defaultBlobColors,
          opacities: EntranceChoreographer.defaultBlobOpacities,
        );
        final results = await Future.wait([firstFuture, secondFuture]);
        first = results[0];
        second = results[1];
      });

      expect(second, same(first), reason: '在途合流: 两次请求共享同一列表实例');
      expect(choreo.cachedImages(key), same(first), reason: '就绪后缓存即该列表');
      _expectLiveImages(first, reason: '在途单飞产物');
      expect(choreo.cachedImages(null), isNull, reason: '空键安全返回 null');
    });

    testWidgets('arm 幂等 — 重复调用不产生第二次生成 (缓存列表同一, 图像未释放)', (tester) async {
      // 同步连调两次 — 行为层锁: 不产生第二次生成。
      choreo.arm();
      choreo.arm();
      final key = _defaultKey();
      await _settleUntil(
        tester,
        () => choreo.cachedImages(key) != null,
        reason: 'arm 后有界 settle 内图像就绪',
      );

      final before = choreo.cachedImages(key);
      expect(before, isNotNull);

      // 就绪后再调一次 — 缓存列表同一且未释放。
      choreo.arm();
      await tester.pump();
      await tester.pump();

      final after = choreo.cachedImages(key);
      expect(after, same(before), reason: '重复 arm 不替换缓存列表');
      _expectLiveImages(after, reason: '重复 arm 后');
    });

    testWidgets('淘汰上限 2 键 — 第 3 键逐出最早键并释放, 第 4 键逐出次旧键', (tester) async {
      // 互不相同的不透明度列表 → 四个互异的内容键 (颜色组同一)。
      const paletteA = <double>[0.08, 0.06, 0.05];
      const paletteB = <double>[0.07, 0.06, 0.05];
      const paletteC = <double>[0.09, 0.06, 0.05];
      const paletteD = <double>[0.1, 0.06, 0.05];
      final colors = EntranceChoreographer.defaultBlobColors;
      final keyA = EntranceChoreographer.keyFor(colors, paletteA);
      final keyB = EntranceChoreographer.keyFor(colors, paletteB);
      final keyC = EntranceChoreographer.keyFor(colors, paletteC);
      final keyD = EntranceChoreographer.keyFor(colors, paletteD);

      // 依次生成并逐个等待就绪 — 插入序 = 生成序 A → B → C → D。
      final imagesA = await _ensureImages(
        tester,
        choreo,
        colors: colors,
        opacities: paletteA,
      );
      final imagesB = await _ensureImages(
        tester,
        choreo,
        colors: colors,
        opacities: paletteB,
      );

      // 第 2 键完成: A、B 共存 (零淘汰)。
      expect(choreo.cachedImages(keyA), same(imagesA), reason: '第 2 键后 A 仍在');
      expect(choreo.cachedImages(keyB), same(imagesB), reason: '第 2 键后 B 仍在');
      _expectLiveImages(imagesA, reason: '第 2 键后 A');
      _expectLiveImages(imagesB, reason: '第 2 键后 B');

      final imagesC = await _ensureImages(
        tester,
        choreo,
        colors: colors,
        opacities: paletteC,
      );

      // 第 3 键完成: 仅最早键 A 被逐出并释放; B、C 仍在且未释放。
      expect(choreo.cachedImages(keyA), isNull, reason: '第 3 键后 A 被逐出');
      _expectDisposedImages(imagesA, reason: '被逐出的 A');
      expect(choreo.cachedImages(keyB), same(imagesB), reason: '第 3 键后 B 仍在');
      expect(choreo.cachedImages(keyC), same(imagesC), reason: '第 3 键后 C 仍在');
      _expectLiveImages(imagesB, reason: '第 3 键后 B');
      _expectLiveImages(imagesC, reason: '第 3 键后 C');

      final imagesD = await _ensureImages(
        tester,
        choreo,
        colors: colors,
        opacities: paletteD,
      );

      // 第 4 键完成: 次旧键 B 被逐出并释放; 存活恰为最新两键 C、D。
      expect(choreo.cachedImages(keyB), isNull, reason: '第 4 键后 B 被逐出');
      _expectDisposedImages(imagesB, reason: '被逐出的 B');
      expect(choreo.cachedImages(keyC), same(imagesC), reason: '第 4 键后 C 仍在');
      expect(choreo.cachedImages(keyD), same(imagesD), reason: '第 4 键后 D 仍在');
      _expectLiveImages(imagesC, reason: '第 4 键后 C');
      _expectLiveImages(imagesD, reason: '第 4 键后 D');
    });

    testWidgets(
      '失败不缓存 — 失败 Future 以 StateError 完成, 全部合流方同一错误, 在途键清除, 同参重试得新 Future',
      (tester) async {
        // 空调色板: 首个 toImage 之后 colors[0] 越界 → 确定性失败路径, 无需测试缝。
        final key = EntranceChoreographer.keyFor(const [], const []);
        expect(choreo.cachedImages(key), isNull);

        await tester.runAsync(() async {
          // 首次调用 + 同步连发的合流方 (任何 settle 之前): 两个失败 Future 都在
          // 调用后立刻挂上 onError (否则成未处理异步错误)。
          Object? firstError;
          Object? joinedError;
          final first = choreo.ensureImages(
            colors: const [],
            opacities: const [],
          );
          final joined = choreo.ensureImages(
            colors: const [],
            opacities: const [],
          );
          await first.then<Object?>(
            (_) => fail('空调色板生成应失败'),
            onError: (Object error) => firstError = error,
          );
          await joined.then<Object?>(
            (_) => fail('合流方应随在途请求一同失败'),
            onError: (Object error) => joinedError = error,
          );
          expect(firstError, isA<StateError>(), reason: '失败以 StateError 完成');
          expect(joinedError, same(firstError), reason: '生成失败时全部合流方收到同一错误');
          expect(choreo.cachedImages(key), isNull, reason: '失败不入缓存');

          // 同参重试: 在途键已清 → 得到新的 Future 对象, 并再次以 StateError 完成。
          Object? retryError;
          final retry = choreo.ensureImages(
            colors: const [],
            opacities: const [],
          );
          expect(retry, isNot(same(first)), reason: '重试得到新 Future (在途键已清)');
          await retry.then<Object?>(
            (_) => fail('同参重试应再次失败'),
            onError: (Object error) => retryError = error,
          );
          expect(retryError, isA<StateError>(), reason: '重试再次以 StateError 完成');
          expect(choreo.cachedImages(key), isNull, reason: '重试失败仍不入缓存');

          // 其它键的生成不受影响。
          final images = await choreo.ensureImages(
            colors: EntranceChoreographer.defaultBlobColors,
            opacities: EntranceChoreographer.defaultBlobOpacities,
          );
          _expectLiveImages(images, reason: '失败之后的默认调色板');
          expect(choreo.cachedImages(_defaultKey()), same(images));
          expect(choreo.cachedImages(key), isNull);
        });
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('EntranceChoreographer 挂载级契约 (AuroraBackground 只持键)', () {
    testWidgets('V5 实例销毁不销毁共享图像 — 卸载后缓存列表同一且未释放', (tester) async {
      final key = _defaultKey();
      // 不 arm 直接挂载: 缓存只可能由 widget 经缓存请求来填充。
      await tester.pumpWidget(_auroraHost());
      await _settleUntil(
        tester,
        () => choreo.cachedImages(key) != null,
        reason: '挂载后有界 settle 内图像经缓存就绪',
      );
      final before = choreo.cachedImages(key);
      expect(before, isNotNull);

      await tester.pumpWidget(_blankApp);
      await tester.pump();

      expect(find.byType(AuroraBackground), findsNothing, reason: '实例已卸载');
      expect(choreo.cachedImages(key), same(before), reason: '卸载后缓存列表同一');
      _expectLiveImages(before, reason: '实例卸载后');
      expect(tester.takeException(), isNull);
    });

    testWidgets('V5b 在途卸载 — 完成回调晚于 dispose 到达时不触碰已释放的 repaint 通知器', (
      tester,
    ) async {
      final key = _defaultKey();
      // 同一同步段内挂载再卸载 — 与 AutomatedTestWidgetsFlutterBinding.pump 同构, 但
      // 不经 TestAsyncUtils.guard (连调两次即撞 guard 冲突)。attachRootWidget 对已有
      // 根只 markNeedsBuild, 构建发生在帧内; 而每一次 await 都足以让 4 段 toImage 全部
      // 完成 (以 await pumpWidget 挂载时「卸载时仍在途」前置断言实测即红), 只有同步段
      // 才能把「在途」钉住。
      final binding = tester.binding;
      void mountInSyncSegment(Widget widget) {
        binding.attachRootWidget(binding.wrapWithDefaultView(widget));
        binding.handleBeginFrame(null);
        binding.handleDrawFrame();
      }

      mountInSyncSegment(_auroraHost());
      mountInSyncSegment(_blankApp);
      expect(find.byType(AuroraBackground), findsNothing, reason: '实例已卸载');
      expect(choreo.cachedImages(key), isNull, reason: '前置: dispose 时生成仍在途');

      await _settleUntil(
        tester,
        () => choreo.cachedImages(key) != null,
        reason: '卸载后在途生成仍有界 settle 内完成入缓存',
      );
      await tester.pump();

      _expectLiveImages(choreo.cachedImages(key), reason: '在途卸载后共享图像仍归缓存独占');
      expect(
        tester.takeException(),
        isNull,
        reason: '完成回调触碰已释放的 _repaint 即在此变红',
      );
    });

    testWidgets('V2 二次挂载命中 — 卸载后再次挂载复用同一缓存列表', (tester) async {
      final key = _defaultKey();
      await tester.pumpWidget(_auroraHost());
      await _settleUntil(
        tester,
        () => choreo.cachedImages(key) != null,
        reason: '首次挂载后有界 settle 内图像就绪',
      );
      final first = choreo.cachedImages(key);
      expect(first, isNotNull);

      await tester.pumpWidget(_blankApp);
      await tester.pump();
      await tester.pumpWidget(_auroraHost());
      await _settleUntil(
        tester,
        () => choreo.cachedImages(key) != null,
        reason: '二次挂载后缓存就绪',
      );

      expect(find.byType(AuroraBackground), findsOneWidget);
      final second = choreo.cachedImages(key);
      expect(second, same(first), reason: '二次挂载命中同一列表 (不重新生成)');
      _expectLiveImages(second, reason: '二次挂载后');
      expect(tester.takeException(), isNull);
    });

    testWidgets('V1 壳 + 真源合计生成 1 次 — 两挂载点共用预热产物 (同一缓存列表)', (tester) async {
      final key = _defaultKey();
      choreo.arm();
      await _settleUntil(
        tester,
        () => choreo.cachedImages(key) != null,
        reason: 'arm 后有界 settle 内预热产物就绪',
      );
      final before = choreo.cachedImages(key);
      _expectLiveImages(before, reason: '预热产物');

      final hover = ValueNotifier<bool>(false);
      final state = ValueNotifier<MediaState>(MediaState.idle);
      addTearDown(hover.dispose);
      addTearDown(state.dispose);

      // 阶段 1: 壳实例 (engineState: null, shellMode: true)。
      await tester.pumpWidget(_shellApp());
      await tester.pump();
      expect(find.byType(AuroraBackground), findsOneWidget, reason: '壳期恰一个背景');
      expect(find.byKey(const ValueKey('shell')), findsOneWidget);
      expect(choreo.cachedImages(key), same(before), reason: '壳挂载不替换缓存列表');
      _expectLiveImages(before, reason: '壳挂载后');
      expect(tester.takeException(), isNull);

      // 阶段 2: 换挂真源实例 (不同 key → 先卸载后新建的另一个 State)。
      await tester.pumpWidget(_realApp(hover, state));
      await tester.pump();
      expect(find.byType(AuroraBackground), findsOneWidget, reason: '真源期恰一个背景');
      expect(find.byKey(const ValueKey('shell')), findsNothing);
      expect(find.byKey(const ValueKey('real')), findsOneWidget);
      expect(choreo.cachedImages(key), same(before), reason: '真源挂载不重新生成');
      _expectLiveImages(before, reason: '真源挂载后');
      expect(tester.takeException(), isNull);
    });

    testWidgets('V4 widget 失败降级 — 一条 WARNING 行、不上错误卡、失败不缓存、重新挂载重试', (
      tester,
    ) async {
      final lines = captureDebugPrint();
      const warnMessage = '[aurora] blob image request failed';
      // 控制台 WARN 前缀是 WARNING: (logger 包 Level.warning 名大写), 不是 WARN:。
      List<String> warnLines() => lines
          .where(
            (line) =>
                line.startsWith('WARNING: ') && line.contains(warnMessage),
          )
          .toList();
      final key = EntranceChoreographer.keyFor(const [], const []);

      // 空调色板挂载: 生成确定性失败 → 落一条 WARN。
      await tester.pumpWidget(
        _auroraHost(blobColors: const [], blobOpacities: const []),
      );
      await _settleUntil(
        tester,
        () => warnLines().isNotEmpty,
        reason: '失败后有界 settle 内出现 WARN 行',
      );

      expect(warnLines(), hasLength(1), reason: '恰一条 WARN 行');
      expect(tester.takeException(), isNull, reason: '不上错误卡 (无未处理异步错误)');
      expect(
        find.byType(AuroraBackground),
        findsOneWidget,
        reason: 'widget 仍在树中',
      );
      expect(choreo.cachedImages(key), isNull, reason: '失败结果不缓存');

      // 同参重新挂载: 再次请求、再次失败 → 又一条 WARN (重试成立)。
      await tester.pumpWidget(_blankApp);
      await tester.pump();
      await tester.pumpWidget(
        _auroraHost(blobColors: const [], blobOpacities: const []),
      );
      await _settleUntil(
        tester,
        () => warnLines().length >= 2,
        reason: '重新挂载再次失败后出现第二条 WARN 行',
      );

      expect(warnLines(), hasLength(2), reason: '重新挂载恰再落一条 WARN 行');
      expect(choreo.cachedImages(key), isNull, reason: '重试失败仍不缓存');
      expect(find.byType(AuroraBackground), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
