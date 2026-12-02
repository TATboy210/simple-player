/// F10 (FE-RESP-02) 渐进挂载 + B1 双记录点行为锁.
///
/// 锁死四条契约 (10-02-PLAN Task 2 / ROADMAP SC2 后半):
/// 1. 壳挂载 — 首帧树含 EmptyState 渐进壳 (品牌 + 打开按钮 + 极光背景),
///    不再是空壳; 壳实例 engineState 为 null (引擎 bang 读法零触达);
/// 2. 换订 — 初始化完成后 PlayerScreen 挂载, post-ready EmptyState 持
///    engine.state 真源 (aurora 播放暂停语义保留);
/// 3. B1 双记录点 — 壳帧打 firstContentFrame (initState postFrame),
///    ready 帧打 contentReady (真实内容帧口径); 四锚齐输出 startup_anchors,
///    additive contentReadyMs 非 null 且晚于壳帧口径 firstContentFrameMs;
/// 4. 门禁消费 — 壳期点击打开按钮请求入 10-01 门禁队列 (零异常零分发),
///    ready 后恰分发一次; init 失败壳被错误 UI 替换 (既有行为零变化)。
///
/// 测试缝 (全部沿 10-01 先例, 生产默认值零变化):
/// - PlayerServicesDependencies.engineFactory — 计数引擎工厂;
/// - PlayerServicesDependencies.readinessBarrier — 挂起就绪置位构造 pre-ready 窗口;
/// - PlayerFeature.testingDependencies/testFilePickerGateway/testVideoSurfaceBuilder。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/features/player/file_picker_coordinator.dart';
import 'package:simple_player_flutter/features/player/player_feature.dart';
import 'package:simple_player_flutter/kernel/diagnostics/clock.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/startup_timeline.dart';
import 'package:simple_player_flutter/kernel/player_services.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/player_screen.dart';
import 'package:simple_player_flutter/ui/shared/aurora_background.dart';
import 'package:simple_player_flutter/ui/shared/empty_state.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_kernel_logger.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;
import '../../helpers/window_service_test_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('F10 渐进壳挂载与换订', () {
    testWidgets('首帧树含纯极光渐进壳 (无品牌/提示/按钮), 引擎构造计数 0, 壳 engineState 为 null', (
      tester,
    ) async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      // 首帧完成瞬间采样引擎构造计数 — 壳首帧时延后点尚未执行 (沿 10-01 F7)。
      var engineBuildsAtFrameEnd = -1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        engineBuildsAtFrameEnd = harness.engineBuilds;
      });

      await tester.pumpWidget(harness.build());

      expect(engineBuildsAtFrameEnd, 0, reason: '壳首帧时引擎构造计数为 0 (F7 延后点先于壳)');
      expect(find.byType(EmptyState), findsOneWidget, reason: '首帧树含渐进壳');
      expect(find.byType(AuroraBackground), findsOneWidget, reason: '极光背景随壳挂载');
      expect(
        find.byIcon(Icons.folder_open),
        findsNothing,
        reason: '壳期不渲染打开按钮 (纯极光壳)',
      );
      expect(
        find.text('S I M P L E   P L A Y E R'),
        findsNothing,
        reason: '壳期不渲染品牌文字 (用户裁定去突兀内容)',
      );
      expect(
        find.byIcon(Icons.play_circle_outline),
        findsNothing,
        reason: '壳期不渲染拖拽提示 (纯极光壳)',
      );
      expect(find.byType(PlayerScreen), findsNothing);
      final shell = tester.widget<EmptyState>(find.byType(EmptyState));
      expect(shell.shellMode, isTrue, reason: '壳实例启用 shellMode (纯极光)');
      expect(
        shell.engineState,
        isNull,
        reason: '壳实例 engineState 为 null (不触引擎 bang 读法)',
      );

      await tester.pump();
      expect(
        find.byType(PlayerScreen),
        findsOneWidget,
        reason: '初始化完成后换订 PlayerScreen',
      );
      // 本测试台 videoSurfaceBuilder 路径装配裸渲染面 (无 controls 组装),
      // post-ready EmptyState 经 PlayerScreen.emptyState 参数挂载 —
      // 断言该参数持真源实例 (aurora 播放暂停语义由既有
      // empty_state_play_guard_test 零修改全绿为证)。
      final screen = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
      expect(
        screen.emptyState,
        isA<EmptyState>(),
        reason: 'post-ready EmptyState 挂载于 PlayerScreen',
      );
      final postReady = screen.emptyState! as EmptyState;
      expect(
        postReady.engineState,
        same(harness.engine.state),
        reason: 'post-ready 实例持 engine.state 真源 (双实例换订)',
      );
      expect(postReady.shellMode, isFalse, reason: 'post-ready 真源非壳模式');
      expect(
        postReady.fadeInOnMount,
        isTrue,
        reason: 'post-ready 真源启用挂载错峰入场 (Tokens.durationStartupFade = 550ms)',
      );
    });

    test('冷启入场动效令牌 — 单源常量与编排参数锁', () {
      expect(Tokens.durationStartupFade, 550);
      expect(Tokens.curveEntrance, Curves.easeOutCubic);
      expect(Tokens.staggerEntrance, 100);
      expect(Tokens.staggerEntranceAction, 180);
      expect(Tokens.entranceSettleDelay, 200);
      expect(Tokens.entranceBrandingOffsetY, Tokens.spSm);
      expect(Tokens.staggerEntrance, lessThan(Tokens.staggerEntranceAction));
    });

    testWidgets(
      'EmptyState fadeInOnMount — 亮窗沉淀门控(200ms)后错峰入场(品牌+100ms 8px上移淡入 / 按钮+180ms淡入 / 550ms)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: l10nDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: EmptyState(onOpenFile: () {}, fadeInOnMount: true),
            ),
          ),
        );

        expect(find.byType(AuroraBackground), findsOneWidget);
        expect(find.text('S I M P L E   P L A Y E R'), findsOneWidget);
        expect(find.byIcon(Icons.folder_open), findsOneWidget);

        // 定位 EmptyState 内部的品牌入场 FadeTransition 与操作区入场 FadeTransition。
        final brandingFadeFinder = find.descendant(
          of: find.byType(EmptyState),
          matching: find.ancestor(
            of: find.text('S I M P L E   P L A Y E R'),
            matching: find.byType(FadeTransition),
          ),
        );
        final entranceFadesFinder = find.descendant(
          of: find.byType(EmptyState),
          matching: find.byWidgetPredicate(
            (w) => w is FadeTransition && w.child is AnimatedBuilder,
          ),
        );
        expect(brandingFadeFinder, findsOneWidget);
        // 品牌层(FadeTransition -> AnimatedBuilder -> Transform) 与
        // 操作层(FadeTransition -> AnimatedBuilder -> SizedBox) 均以 AnimatedBuilder 为子。
        expect(entranceFadesFinder, findsNWidgets(2));

        final brandingFade = tester.widget<FadeTransition>(brandingFadeFinder);
        final actionFade = tester
            .widgetList<FadeTransition>(entranceFadesFinder)
            .firstWhere((w) => !identical(w, brandingFade));

        double brandingTranslateY() {
          final transform = tester.widget<Transform>(
            find
                .ancestor(
                  of: find.text('S I M P L E   P L A Y E R'),
                  matching: find.byType(Transform),
                )
                .first,
          );
          return transform.transform.getTranslation().y;
        }

        // t=0: 挂载首帧，品牌与操作区均未入场，品牌位于 +8px 起点。
        expect(brandingFade.opacity.value, closeTo(0.0, 0.01));
        expect(actionFade.opacity.value, closeTo(0.0, 0.01));
        expect(
          brandingTranslateY(),
          closeTo(Tokens.entranceBrandingOffsetY, 0.01),
        );

        // t=150ms: 仍在 200ms 沉淀门控窗口内，入场动画尚未启动。
        await tester.pump(const Duration(milliseconds: 150));
        expect(
          brandingFade.opacity.value,
          closeTo(0.0, 0.01),
          reason: '门控期未满 200ms 不应提前启动品牌入场',
        );
        expect(
          actionFade.opacity.value,
          closeTo(0.0, 0.01),
          reason: '门控期未满 200ms 不应提前启动操作区入场',
        );

        // t=200ms: 门控到期触发 forward；再推进 140ms（入场内 t=+140ms）：
        // 品牌已过 +100ms 起点开始上移淡入，操作区未到 +180ms 仍保持 0。
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 140));
        expect(
          brandingFade.opacity.value,
          greaterThan(0.0),
          reason: '入场 +140ms 品牌应已开始淡入 (t=+100ms)',
        );
        expect(brandingFade.opacity.value, lessThan(1.0));
        expect(
          brandingTranslateY(),
          lessThan(Tokens.entranceBrandingOffsetY),
          reason: '品牌应同步向上位移离开 +8px 起点',
        );
        expect(brandingTranslateY(), greaterThan(0.0));
        expect(
          actionFade.opacity.value,
          closeTo(0.0, 0.01),
          reason: '入场 +140ms 早于操作区起点 +180ms，操作区必须滞后于品牌',
        );

        // 入场 +300ms：两者均在途中且品牌领先操作区。
        await tester.pump(const Duration(milliseconds: 160));
        expect(actionFade.opacity.value, greaterThan(0.0));
        expect(actionFade.opacity.value, lessThan(1.0));
        expect(
          brandingFade.opacity.value,
          greaterThan(actionFade.opacity.value),
          reason: '错峰编排中品牌进度持续领先操作区',
        );

        // 入场 +660ms：品牌 550ms 段 (100..650ms) 已落位，操作区 (180..730ms) 仍在收尾。
        await tester.pump(const Duration(milliseconds: 360));
        expect(brandingFade.opacity.value, closeTo(1.0, 0.01));
        expect(brandingTranslateY(), closeTo(0.0, 0.01));
        expect(actionFade.opacity.value, lessThan(1.0));

        // 入场 +750ms：操作区亦完整落位。
        await tester.pump(const Duration(milliseconds: 90));
        expect(actionFade.opacity.value, closeTo(1.0, 0.01));
      },
    );

    testWidgets('EmptyState fadeInOnMount — 门控期卸载取消定时器零异常且支持减少动画直落终态', (
      tester,
    ) async {
      // 1. 门控期内提前卸载：不得残留 pending timer。
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EmptyState(onOpenFile: () {}, fadeInOnMount: true),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);

      // 2. disableAnimations = true：跳过沉淀门控与错峰动画，立即落位 1.0。
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            localizationsDelegates: l10nDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: EmptyState(onOpenFile: () {}, fadeInOnMount: true),
            ),
          ),
        ),
      );
      final brandingFade = tester.widget<FadeTransition>(
        find.descendant(
          of: find.byType(EmptyState),
          matching: find.ancestor(
            of: find.text('S I M P L E   P L A Y E R'),
            matching: find.byType(FadeTransition),
          ),
        ),
      );
      expect(brandingFade.opacity.value, closeTo(1.0, 0.01));
    });

    testWidgets('init 失败 — 壳被错误 UI 替换 (既有行为零变化)', (tester) async {
      final barrier = Completer<void>();
      final harness = _Harness(readinessBarrier: barrier);
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());
      expect(find.byType(EmptyState), findsOneWidget, reason: '失败前壳在挂');

      barrier.completeError(StateError('init boom'));
      await tester.pump();
      await tester.pump();

      expect(
        find.byIcon(Icons.error_outline),
        findsOneWidget,
        reason: '错误兜底页呈现',
      );
      expect(find.byType(EmptyState), findsNothing, reason: '壳被错误 UI 替换');
      expect(find.byType(PlayerScreen), findsNothing);
    });
  });

  group('B1 双记录点 + additive contentReady', () {
    testWidgets(
      '壳帧打 firstContentFrame, ready 帧打 contentReady; 四锚齐输出且字段全非 null',
      (tester) async {
        var clockUs = 0;
        final sink = RecordingLogSink();
        final timeline = StartupTimeline(
          logger: KernelLoggerImpl(sink),
          monotonicNow: () => Duration(microseconds: clockUs),
        );
        final harness = _Harness();
        addTearDown(harness.dispose);

        // 预录 main.dart reveal 链两锚 (本测试树无 main.dart) — B1 触发集
        // = 三 G4 锚 + contentReady, 齐才输出。
        clockUs = 1000;
        timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
        clockUs = 2000;
        timeline.anchor(StartupTimeline.phaseRevealed);

        clockUs = 3000;
        await tester.pumpWidget(harness.build(timeline: timeline));
        // 壳帧 postFrame (initState 前移触发点) 已打 firstContentFrame。
        clockUs = 5000;
        await tester
            .pump(); // init 完成 → ready → setState 帧 postFrame 打 contentReady

        final anchors = sink.records
            .where((r) => r.$2 == 'startup_anchors')
            .toList();
        expect(anchors, hasLength(1), reason: '四锚齐 (contentReady 最后到达) 一次性输出');
        final ctx = anchors.single.$3!;
        expect(ctx['firstFrameRasterizedMs'], 1);
        expect(ctx['revealedMs'], 2);
        expect(
          ctx['firstContentFrameMs'],
          3,
          reason: '壳帧口径 (initState postFrame) — 触发点前移',
        );
        expect(
          ctx['contentReadyMs'],
          5,
          reason: '真实内容帧口径 (ready 块 postFrame, additive)',
        );
        expect(
          ctx['firstContentFrameMs'] as int,
          lessThan(ctx['contentReadyMs'] as int),
          reason: '壳帧口径早于真实内容帧口径',
        );
        expect(ctx['revealTimeoutCount'], 0);
        // 既有 startup_timeline 记录仍在 (mark/ready 停表面零改动)。
        expect(
          sink.records.where((r) => r.$2 == 'startup_timeline'),
          isNotEmpty,
        );
      },
    );
  });

  group('F10 壳期门禁消费 (T-10-03)', () {
    testWidgets('壳期点击打开按钮 — 请求入 10-01 门禁队列零异常, ready 后恰分发一次', (tester) async {
      final barrier = Completer<void>();
      // 真实临时媒体文件 — controller.openAndPlay 校验/同目录扫描走真实 IO。
      final mediaDir = Directory.systemTemp.createTempSync('f10_gate_');
      addTearDown(() => mediaDir.deleteSync(recursive: true));
      final media = File('${mediaDir.path}${Platform.pathSeparator}f10.mp4')
        ..createSync();
      final harness = _Harness(
        readinessBarrier: barrier,
        pickerPaths: <String>[media.path],
      );
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());

      // 壳期 (barrier 挂起) 触发打开命令 — 纯极光壳无按钮，经门禁入口入队。
      final dynamic state = tester.state(find.byType(PlayerFeature));
      await state.debugOpenFile();
      await tester.pump();
      expect(
        tester.takeException(),
        isNull,
        reason: '壳期点击零异常 (渐进壳交互面 → 未就绪服务链)',
      );
      expect(harness.pickerCalls, 0, reason: 'pre-ready 零分发 (入队)');
      expect(harness.engine.openPlaylistCallCount, 0);

      barrier.complete();
      await _driveRealIoChain(tester, harness);

      expect(harness.pickerCalls, 1, reason: 'ready 后排队请求恰分发一次');
      expect(
        harness.engine.openPlaylistCallCount,
        1,
        reason: '单文件经 controller 分发恰一次',
      );
    });
  });
}

/// F10 行为锁测试台 — FakeEngine 计数工厂 + fake picker + 录制日志 sink
/// (player_feature_deferred_init_test 同款结构)。
class _Harness {
  _Harness({Completer<void>? readinessBarrier, List<String>? pickerPaths})
    : _barrierCompleter = readinessBarrier,
      _pickerPaths = pickerPaths ?? <String>['D:/media/f10.mp4'] {
    _dependencies = PlayerServicesDependencies(
      engineFactory: () {
        engineBuilds++;
        return engine;
      },
      reporter: _makeReporter(),
      readinessBarrier: _barrierCompleter?.future,
    );
    _timelineServices = _HarnessServices(
      windowService: makeTestWindowService(),
    );
  }

  final FakeEngine engine = FakeEngine();
  final RecordingLogSink logSink = RecordingLogSink();
  final Completer<void>? _barrierCompleter;
  final List<String> _pickerPaths;
  late final PlayerServicesDependencies _dependencies;
  late final _HarnessServices _timelineServices;
  int engineBuilds = 0;
  int pickerCalls = 0;

  Widget build({StartupTimeline? timeline}) {
    return MaterialApp(
      localizationsDelegates: l10nDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PlayerFeature(
        startupTimeline:
            timeline ?? StartupTimeline(logger: KernelLoggerImpl(logSink)),
        windowService: _timelineServices.windowService,
        testingDependencies: _dependencies,
        testFilePickerGateway: _FakePicker(
          onPick: () => pickerCalls++,
          paths: _pickerPaths,
        ),
        testVideoSurfaceBuilder: () => const SizedBox.expand(),
      ),
    );
  }

  void dispose() {
    _timelineServices.dispose();
    engine.dispose();
  }
}

/// 测试台借入服务 — 只为集中持有 windowService 生命周期 (逐测试构造销毁)。
class _HarnessServices {
  _HarnessServices({required this.windowService});

  final WindowService windowService;

  void dispose() => windowService.dispose();
}

/// fake picker — 记录调用次数, 返回注入路径。
class _FakePicker implements FilePickerGateway {
  _FakePicker({required this.onPick, this._paths});

  final VoidCallback onPick;
  final List<String>? _paths;

  @override
  Future<List<String>?> pickMediaPaths() async {
    onPick();
    return _paths;
  }
}

ErrorReporterImpl _makeReporter() {
  var sequence = 0;
  return ErrorReporterImpl.forTesting(
    clock: FakeClock(DateTime.utc(2026, 12, 2)),
    eventIdGenerator: () => 'f10-progressive-${++sequence}',
    currentMediaPath: () => null,
  );
}

/// 驱动 controller.openAndPlay 的多段真实 IO 链 (player_feature_deferred_init_test
/// 同款) — 泵推进 fake 微任务段, runAsync 放行真实 IO 段, 有界轮询至引擎侧计数翻转。
Future<void> _driveRealIoChain(WidgetTester tester, _Harness harness) async {
  for (var i = 0; i < 20 && harness.engine.openPlaylistCallCount == 0; i++) {
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
  }
  await tester.pump();
}
