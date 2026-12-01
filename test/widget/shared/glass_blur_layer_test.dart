import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart'
    show RenderBackdropFilter, RenderRepaintBoundary;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/playback_controller.dart';
import 'package:simple_player_flutter/kernel/services/playlist_coordinator.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/player/control_bar.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_screen.dart';
import 'package:simple_player_flutter/ui/player/player_video_controls.dart';
import 'package:simple_player_flutter/ui/playlist/playlist_panel.dart';
import 'package:simple_player_flutter/ui/shared/empty_state.dart';
import 'package:simple_player_flutter/ui/shared/glass_backdrop_scope.dart';
import 'package:simple_player_flutter/ui/shared/glass_blur_layer.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_player_controls.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;
import '../../helpers/window_service_test_kit.dart';

/// GlassBlurLayer 统一玻璃门控层契约 (v0.0.8.2) —
/// 门控翻转只换 BackdropFilter.enabled 布尔, 子树恒挂载 (渲染结构恒定),
/// filter 走 GlassTier 缓存单例, 数量恒为 1 (findsOneWidget 契约).
void main() {
  Future<void> pumpLayer(
    WidgetTester tester, {
    Animation<double>? opacity,
    ValueListenable<bool>? suspend,
    ValueListenable<bool>? resizing,
    bool enabled = true,
    ImageFilter? filter,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GlassBlurLayer(
            opacity: opacity,
            suspend: suspend,
            resizing: resizing,
            enabled: enabled,
            filter: filter,
            child: const Text('glass-content'),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  BackdropFilter backdrop(WidgetTester tester) =>
      tester.widget<BackdropFilter>(find.byType(BackdropFilter));

  testWidgets('无门控源 — 恒启用且 BackdropFilter 数量恒 1', (tester) async {
    await pumpLayer(tester);

    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(backdrop(tester).enabled, isTrue);
    expect(find.text('glass-content'), findsOneWidget);
  });

  testWidgets('opacity<0.01 停用 — 模糊关但子树仍挂载', (tester) async {
    final controller = AnimationController(vsync: tester, value: 0.0);
    addTearDown(controller.dispose);
    await pumpLayer(tester, opacity: controller);

    expect(backdrop(tester).enabled, isFalse, reason: '淡出尾段停用采样');
    expect(find.text('glass-content'), findsOneWidget, reason: '子树恒挂载');

    controller.value = 1.0;
    await tester.pump();
    expect(backdrop(tester).enabled, isTrue);
  });

  testWidgets('suspend 挂起/恢复 — element identity 保持 (拓扑恒定)', (tester) async {
    final suspend = ValueNotifier<bool>(false);
    addTearDown(suspend.dispose);
    await pumpLayer(tester, suspend: suspend);
    expect(backdrop(tester).enabled, isTrue);

    final elementBefore = tester.element(find.text('glass-content'));

    suspend.value = true;
    await tester.pump();
    expect(backdrop(tester).enabled, isFalse, reason: 'seek 拖动期间挂起');
    expect(find.text('glass-content'), findsOneWidget);

    suspend.value = false;
    await tester.pump();
    expect(backdrop(tester).enabled, isTrue, reason: '松手一帧恢复');

    expect(
      tester.element(find.text('glass-content')),
      same(elementBefore),
      reason: '门控翻转不得重建子树拓扑',
    );
  });

  testWidgets('resizing 挂起/恢复 — 拖拽缩放期间停用且子树 identity 保持', (tester) async {
    final resizing = ValueNotifier<bool>(false);
    addTearDown(resizing.dispose);
    await pumpLayer(tester, resizing: resizing);
    expect(backdrop(tester).enabled, isTrue);

    final elementBefore = tester.element(find.text('glass-content'));

    resizing.value = true;
    await tester.pump();
    expect(backdrop(tester).enabled, isFalse, reason: 'resize 期间挂起');

    resizing.value = false;
    await tester.pump();
    expect(backdrop(tester).enabled, isTrue, reason: 'resize 结束恢复');
    expect(tester.element(find.text('glass-content')), same(elementBefore));
  });

  testWidgets('enabled=false 静态开关 — 恒停用 (低配降级通路)', (tester) async {
    final controller = AnimationController(vsync: tester, value: 1.0);
    addTearDown(controller.dispose);
    await pumpLayer(tester, opacity: controller, enabled: false);

    expect(backdrop(tester).enabled, isFalse);
  });

  testWidgets('filter 缺省 normal 档缓存单例透传', (tester) async {
    await pumpLayer(tester);

    expect(
      identical(backdrop(tester).filter, GlassTier.normal.blurFilter),
      isTrue,
      reason: '零分配契约 — 与控制栏同一 filter 实例',
    );
  });

  testWidgets('自定义 filter 透传 (thin 档)', (tester) async {
    await pumpLayer(tester, filter: GlassTier.thin.blurFilter);

    expect(
      identical(backdrop(tester).filter, GlassTier.thin.blurFilter),
      isTrue,
    );
  });

  group('门控组合矩阵 (合取式 enabled && visible && !suspended)', () {
    testWidgets('opacity≥0.01 + suspend=true — 挂起压过可见 (生产主组合)', (tester) async {
      final controller = AnimationController(vsync: tester, value: 1.0);
      final suspend = ValueNotifier<bool>(true);
      addTearDown(controller.dispose);
      addTearDown(suspend.dispose);
      await pumpLayer(tester, opacity: controller, suspend: suspend);

      expect(backdrop(tester).enabled, isFalse, reason: '可见但挂起 → 停用');
    });

    testWidgets('opacity<0.01 + suspend=true — 双违规仍停用', (tester) async {
      final controller = AnimationController(vsync: tester, value: 0.0);
      final suspend = ValueNotifier<bool>(true);
      addTearDown(controller.dispose);
      addTearDown(suspend.dispose);
      await pumpLayer(tester, opacity: controller, suspend: suspend);

      expect(backdrop(tester).enabled, isFalse);
    });

    testWidgets('fade 穿越阈值期间 suspend 释放 — 终态由 opacity 决定', (tester) async {
      final controller = AnimationController(vsync: tester, value: 0.0);
      final suspend = ValueNotifier<bool>(true);
      addTearDown(controller.dispose);
      addTearDown(suspend.dispose);
      await pumpLayer(tester, opacity: controller, suspend: suspend);
      expect(backdrop(tester).enabled, isFalse);

      // fade 已过阈值但仍在挂起 — 终态仍停用.
      controller.value = 1.0;
      await tester.pump();
      expect(backdrop(tester).enabled, isFalse, reason: 'suspend 仍 true');

      // 释放挂起 — 立即恢复 (竞态终态 = 合取式求值结果).
      suspend.value = false;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue);
    });
  });

  group('D-01 冻结快照 wired 契约（GlassBackdropScope 接入）', () {
    const boundaryLogicalSize = Size(400, 200);
    const dpr = 1.0;

    GlassBackdropScopeController makeScopedController(
      GlobalKey boundaryKey, {
      required GlassBackdropCaptureFn captureFn,
    }) {
      return GlassBackdropScopeController(
        boundaryKey: boundaryKey,
        captureFnForTesting: captureFn,
        boundaryResolverForTesting: () => const GlassBackdropBoundaryInfo(
          logicalSize: boundaryLogicalSize,
          pixelRatio: dpr,
        ),
      );
    }

    Future<void> pumpWiredLayer(
      WidgetTester tester, {
      required GlassBackdropScopeController controller,
      required GlobalKey boundaryKey,
      Animation<double>? opacity,
      ValueListenable<bool>? suspend,
      ValueListenable<bool>? resizing,
      bool enabled = true,
      ImageFilter? filter,
      Widget child = const Text('glass-content'),
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GlassBackdropScope(
              controller: controller,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    key: boundaryKey,
                    child: const ColoredBox(color: Color(0xFF102030)),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: GlassBlurLayer(
                      opacity: opacity,
                      suspend: suspend,
                      resizing: resizing,
                      enabled: enabled,
                      filter: filter,
                      child: child,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('用例① wired suspend 冻结生命周期 + F3 replay 垫底与原位换图', (tester) async {
      final boundaryKey = GlobalKey();
      final completer = Completer<FrozenBackdropSnapshot?>();
      final completer2 = Completer<FrozenBackdropSnapshot?>();
      final completers = <Completer<FrozenBackdropSnapshot?>>[
        completer,
        completer2,
      ];
      final events = <String>[];
      var disposeCalls = 0;

      final controller = makeScopedController(
        boundaryKey,
        captureFn: (_, _) => completers.removeAt(0).future,
      );
      addTearDown(controller.dispose);
      final suspend = ValueNotifier<bool>(false);
      addTearDown(suspend.dispose);

      await pumpWiredLayer(
        tester,
        controller: controller,
        boundaryKey: boundaryKey,
        suspend: suspend,
      );

      expect(backdrop(tester).enabled, isTrue);
      expect(find.byType(FrozenBackdropView), findsNothing);

      // gate-rise: 捕获未完成前保持实时 blur（无透明窗）
      suspend.value = true;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue, reason: '捕获在途保持实时 blur');
      expect(find.byType(FrozenBackdropView), findsNothing);

      // 捕获完成 → 冻结态（enabled=false + 冻结底图在场 + 内容子树仍在）
      completer.complete(
        FrozenBackdropSnapshot.forTesting(
          width: 400,
          height: 200,
          pixelRatio: dpr,
          sourceLogicalSize: boundaryLogicalSize,
          onDispose: () {
            disposeCalls++;
            events.add('snapshot-disposed');
          },
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(backdrop(tester).enabled, isFalse, reason: '冻结期停用实时背景采样');
      expect(find.byType(FrozenBackdropView), findsOneWidget);
      expect(find.text('glass-content'), findsOneWidget);
      expect(disposeCalls, 0);

      // gate-fall: 先在当帧恢复实时 blur；底图转存 replay 单槽（F3，不直接释放）
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (disposeCalls == 0 && backdrop(tester).enabled) {
          events.add('live-restored');
        }
      });
      suspend.value = false;
      await tester.pump();

      expect(backdrop(tester).enabled, isTrue, reason: 'gate-fall 立即回实时');
      expect(find.byType(FrozenBackdropView), findsNothing, reason: '冻结层移除');
      expect(disposeCalls, 0, reason: '归零转存 replay 单槽（F3，不直接释放）');
      expect(events, ['live-restored'], reason: '当帧恢复实时模糊在案');

      // F3 re-rise: 再次 gate-rise → replay 帧即刻垫底（无实时 blur 窗），
      // 同时重捕在途；新帧就绪后原位换图。
      suspend.value = true;
      await tester.pump();
      expect(
        backdrop(tester).enabled,
        isFalse,
        reason: 'F3：replay 帧垫底，gate-rise 即冻结（无实时 blur 窗）',
      );
      expect(find.byType(FrozenBackdropView), findsOneWidget);
      completer2.complete(
        FrozenBackdropSnapshot.forTesting(
          width: 400,
          height: 200,
          pixelRatio: dpr,
          sourceLogicalSize: boundaryLogicalSize,
          onDispose: () => disposeCalls++,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(backdrop(tester).enabled, isFalse);
      expect(find.byType(FrozenBackdropView), findsOneWidget);
      expect(disposeCalls, 1, reason: '重捕就绪原位换图：旧 replay 帧（first）换新即弃');
      suspend.value = false;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue);
      expect(find.byType(FrozenBackdropView), findsNothing);
    });

    testWidgets('用例② wired resizing 同构生命周期（面板缩放域）', (tester) async {
      final boundaryKey = GlobalKey();
      final completer = Completer<FrozenBackdropSnapshot?>();
      var disposeCalls = 0;

      final controller = makeScopedController(
        boundaryKey,
        captureFn: (_, _) => completer.future,
      );
      addTearDown(controller.dispose);
      final resizing = ValueNotifier<bool>(false);
      addTearDown(resizing.dispose);

      await pumpWiredLayer(
        tester,
        controller: controller,
        boundaryKey: boundaryKey,
        resizing: resizing,
      );

      resizing.value = true;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue, reason: '缩放起手捕获在途保实时');
      expect(find.byType(FrozenBackdropView), findsNothing);

      completer.complete(
        FrozenBackdropSnapshot.forTesting(
          width: 400,
          height: 200,
          pixelRatio: dpr,
          sourceLogicalSize: boundaryLogicalSize,
          onDispose: () => disposeCalls++,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(backdrop(tester).enabled, isFalse);
      expect(find.byType(FrozenBackdropView), findsOneWidget);

      resizing.value = false;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue);
      expect(find.byType(FrozenBackdropView), findsNothing);
      expect(disposeCalls, 0, reason: '归零转存 replay 单槽（F3，不直接释放）');
    });

    testWidgets('用例③ 捕获失败保持实时毛玻璃（透明降级退役）且无异常外溢', (tester) async {
      final boundaryKey = GlobalKey();
      final controller = makeScopedController(
        boundaryKey,
        captureFn: (_, _) => Future<FrozenBackdropSnapshot?>.error(
          Exception('mock-capture-error'),
        ),
      );
      addTearDown(controller.dispose);
      final suspend = ValueNotifier<bool>(false);
      addTearDown(suspend.dispose);

      await pumpWiredLayer(
        tester,
        controller: controller,
        boundaryKey: boundaryKey,
        suspend: suspend,
      );

      suspend.value = true;
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      // 2026-12-01 用户目检指令：交互期透明降级退役——失败回退实时模糊（真实
      // 玻璃，面板向控制栏设计看齐），诚实性由结构化诊断承载而非视觉面透明化。
      expect(backdrop(tester).enabled, isTrue, reason: '失败期保持实时毛玻璃');
      expect(find.byType(FrozenBackdropView), findsNothing);

      suspend.value = false;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue);
    });

    testWidgets('用例⑤ 全生命周期结构恒常：BackdropFilter 恒 1 且 child identity 保持', (
      tester,
    ) async {
      final boundaryKey = GlobalKey();
      final completer = Completer<FrozenBackdropSnapshot?>();
      final controller = makeScopedController(
        boundaryKey,
        captureFn: (_, _) => completer.future,
      );
      addTearDown(controller.dispose);
      final suspend = ValueNotifier<bool>(false);
      addTearDown(suspend.dispose);

      await pumpWiredLayer(
        tester,
        controller: controller,
        boundaryKey: boundaryKey,
        suspend: suspend,
      );

      final childElementBefore = tester.element(find.text('glass-content'));
      final backdropElementBefore = tester.element(find.byType(BackdropFilter));
      expect(find.byType(BackdropFilter), findsOneWidget);

      suspend.value = true;
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(
        tester.element(find.text('glass-content')),
        same(childElementBefore),
      );

      completer.complete(
        FrozenBackdropSnapshot.forTesting(
          width: 400,
          height: 200,
          pixelRatio: dpr,
          sourceLogicalSize: boundaryLogicalSize,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.byType(FrozenBackdropView), findsOneWidget);
      expect(
        tester.element(find.text('glass-content')),
        same(childElementBefore),
      );
      expect(
        tester.element(find.byType(BackdropFilter)),
        same(backdropElementBefore),
      );

      suspend.value = false;
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.byType(FrozenBackdropView), findsNothing);
      expect(
        tester.element(find.text('glass-content')),
        same(childElementBefore),
      );
      expect(
        tester.element(find.byType(BackdropFilter)),
        same(backdropElementBefore),
      );
    });

    testWidgets('用例⑥ blurDisabled 等价面下冻结分支不激活且零捕获', (tester) async {
      GlassBlurLayer.debugBlurDisabledOverride = true;
      addTearDown(() => GlassBlurLayer.debugBlurDisabledOverride = null);

      final boundaryKey = GlobalKey();
      var captureCalls = 0;
      final controller = makeScopedController(
        boundaryKey,
        captureFn: (_, _) async {
          captureCalls++;
          return FrozenBackdropSnapshot.forTesting(
            width: 400,
            height: 200,
            pixelRatio: dpr,
            sourceLogicalSize: boundaryLogicalSize,
          );
        },
      );
      addTearDown(controller.dispose);
      final suspend = ValueNotifier<bool>(false);
      addTearDown(suspend.dispose);

      await pumpWiredLayer(
        tester,
        controller: controller,
        boundaryKey: boundaryKey,
        suspend: suspend,
      );

      expect(backdrop(tester).enabled, isFalse);
      suspend.value = true;
      await tester.pump();
      await tester.pump();

      expect(captureCalls, 0, reason: 'blurDisabled 关停时不得发起捕获');
      expect(backdrop(tester).enabled, isFalse);
      expect(find.byType(FrozenBackdropView), findsNothing);
    });

    testWidgets('用例⑦ PlayerScreen 生产接线冒烟：scope 与视频源边界键在树中可达', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      KernelLoggerImpl.resetForTesting();
      KernelLoggerImpl.init();

      final engine = FakeEngine();
      final playerPort = FakePlayerControls();
      final videoPort = FakeVideoControlsPort(player: playerPort);
      final videoProcessing = VideoProcessingService(engine);
      final settings = AppSettingsService(
        engine: engine,
        videoProcessing: videoProcessing,
        store: AppSettingsStore(),
      );
      final coordinator = PlaylistCoordinator(
        engine: engine,
        resumeEnabled: settings.resumeEnabled,
      );
      final playback = PlaybackController(engine: engine);
      final windowService = makeTestWindowService();
      addTearDown(() {
        windowService.dispose();
        playback.dispose();
        coordinator.dispose();
        settings.dispose();
        videoProcessing.dispose();
        engine.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PlayerScreen(
            engine: engine,
            controller: playback,
            playlistCoordinator: coordinator,
            settingsServices: SettingsServicesBundle(
              videoProcessing: videoProcessing,
              settings: settings,
            ),
            windowService: windowService,
            videoSurfaceBuilder: () => const SizedBox.expand(),
            testVideoControls: videoPort,
          ),
        ),
      );
      await tester.pump();

      final controlsContext = tester.element(find.byType(PlayerVideoControls));
      final scopeController = GlassBackdropScope.of(controlsContext);
      expect(scopeController, isNotNull, reason: '控制层须经 context 查找命中 scope');

      final boundaryRo = scopeController?.boundaryKey.currentContext
          ?.findRenderObject();
      expect(
        boundaryRo,
        isA<RenderRepaintBoundary>(),
        reason: '视频子树源 RepaintBoundary 须挂载并经 boundaryKey 可达',
      );
    });
  });

  group('O2 BackdropFilter.grouped 分组与几何互不重叠契约', () {
    RenderBackdropFilter backdropRenderObject(
      WidgetTester tester,
      Finder finder,
    ) => tester.renderObject<RenderBackdropFilter>(finder);

    testWidgets('用例① 组内查找：BackdropGroup 下多面共享同一非 null backdropKey', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: const Column(
                children: [
                  GlassBlurLayer(
                    key: ValueKey('surface-a'),
                    child: Text('glass-a'),
                  ),
                  GlassBlurLayer(
                    key: ValueKey('surface-b'),
                    child: Text('glass-b'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final roA = backdropRenderObject(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('surface-a')),
          matching: find.byType(BackdropFilter),
        ),
      );
      final roB = backdropRenderObject(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('surface-b')),
          matching: find.byType(BackdropFilter),
        ),
      );
      expect(roA.backdropKey, isNotNull, reason: '组内须经 grouped 绑定共享 key');
      expect(roB.backdropKey, same(roA.backdropKey), reason: '同组多面须共享同一 key');
    });

    testWidgets('用例② 无组回退：无 BackdropGroup 祖先时 backdropKey 为 null 且零异常', (
      tester,
    ) async {
      await pumpLayer(tester);

      final ro = backdropRenderObject(tester, find.byType(BackdropFilter));
      expect(ro.backdropKey, isNull, reason: '无组祖先时安全回退非分组路径');
      expect(backdrop(tester).enabled, isTrue);
    });

    testWidgets('用例③ 组内 gate 翻转（含 D-01 冻结分支）：数量恒 1 且 backdropKey 保持', (
      tester,
    ) async {
      final boundaryKey = GlobalKey();
      final completer = Completer<FrozenBackdropSnapshot?>();
      final controller = GlassBackdropScopeController(
        boundaryKey: boundaryKey,
        captureFnForTesting: (_, _) => completer.future,
        boundaryResolverForTesting: () => const GlassBackdropBoundaryInfo(
          logicalSize: Size(400, 200),
          pixelRatio: 1.0,
        ),
      );
      addTearDown(controller.dispose);
      final suspend = ValueNotifier<bool>(false);
      addTearDown(suspend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GlassBackdropScope(
              controller: controller,
              child: BackdropGroup(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      key: boundaryKey,
                      child: const ColoredBox(color: Color(0xFF102030)),
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: GlassBlurLayer(
                        suspend: suspend,
                        child: const Text('grouped-frozen'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final initialKey = backdropRenderObject(
        tester,
        find.byType(BackdropFilter),
      ).backdropKey;
      expect(initialKey, isNotNull);
      expect(find.byType(BackdropFilter), findsOneWidget);

      // gate-rise → awaiting → ready（冻结态）→ gate-fall（回实时）全程 key 与数量不变。
      suspend.value = true;
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(backdrop(tester).enabled, isTrue);

      completer.complete(
        FrozenBackdropSnapshot.forTesting(
          width: 400,
          height: 200,
          pixelRatio: 1.0,
          sourceLogicalSize: const Size(400, 200),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(backdrop(tester).enabled, isFalse);
      expect(
        backdropRenderObject(tester, find.byType(BackdropFilter)).backdropKey,
        same(initialKey),
      );

      suspend.value = false;
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(backdrop(tester).enabled, isTrue);
      expect(
        backdropRenderObject(tester, find.byType(BackdropFilter)).backdropKey,
        same(initialKey),
      );
    });

    testWidgets('用例⑤ 现树控制层三面共享 normal key 且几何两两互不重叠（含 EmptyState 异 key 隔离）', (
      tester,
    ) async {
      const surface = Size(1280, 720);
      await tester.binding.setSurfaceSize(surface);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final video = FakeVideoControlsPort(player: FakePlayerControls());
      final engine = FakeEngine();
      final coordinator = PlaylistCoordinator(engine: engine);
      final fileName = ValueNotifier<String>('');
      final windowMode = ValueNotifier<WindowMode>(WindowMode.windowed);
      final playlistVisible = ValueNotifier<bool>(true);
      final settingsVisible = ValueNotifier<bool>(true);
      addTearDown(() {
        settingsVisible.dispose();
        playlistVisible.dispose();
        windowMode.dispose();
        fileName.dispose();
        coordinator.dispose();
        engine.dispose();
        video.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: surface.width,
              height: surface.height,
              child: PlayerVideoControls(
                video: video,
                engine: engine,
                actions: const PlayerActions(),
                currentFileName: fileName,
                windowMode: windowMode,
                playlistVisible: playlistVisible,
                playlistCoordinator: coordinator,
                settingsVisible: settingsVisible,
                emptyState: EmptyState(
                  engineState: engine.state,
                  onOpenFile: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final barFinder = find.descendant(
        of: find.byType(ControlBar),
        matching: find.byType(BackdropFilter),
      );
      final playlistFinder = find.descendant(
        of: find.byType(PlaylistPanel),
        matching: find.byType(BackdropFilter),
      );
      final settingsFinder = find.descendant(
        of: find.byType(SettingsPanel),
        matching: find.byType(BackdropFilter),
      );

      final barRo = backdropRenderObject(tester, barFinder);
      final playlistRo = backdropRenderObject(tester, playlistFinder);
      final settingsRo = backdropRenderObject(tester, settingsFinder);

      // 三面同属 controls_layers normal 组（同非 null key、同 σ11.5 滤镜）。
      expect(barRo.backdropKey, isNotNull);
      expect(playlistRo.backdropKey, same(barRo.backdropKey));
      expect(settingsRo.backdropKey, same(barRo.backdropKey));
      expect(
        identical(
          tester.widget<BackdropFilter>(barFinder).filter,
          GlassTier.normal.blurFilter,
        ),
        isTrue,
      );
      expect(
        identical(
          tester.widget<BackdropFilter>(playlistFinder).filter,
          GlassTier.normal.blurFilter,
        ),
        isTrue,
      );
      expect(
        identical(
          tester.widget<BackdropFilter>(settingsFinder).filter,
          GlassTier.normal.blurFilter,
        ),
        isTrue,
      );

      // W2 机器锁定面：同 key 三面几何两两互不重叠（布局漂移即红）。
      final barRect = tester.getRect(barFinder);
      final playlistRect = tester.getRect(playlistFinder);
      final settingsRect = tester.getRect(settingsFinder);
      expect(barRect.isEmpty, isFalse);
      expect(playlistRect.isEmpty, isFalse);
      expect(settingsRect.isEmpty, isFalse);
      expect(
        barRect.overlaps(playlistRect),
        isFalse,
        reason: 'bar($barRect) 与 playlist($playlistRect) 严禁同 key 重叠',
      );
      expect(
        barRect.overlaps(settingsRect),
        isFalse,
        reason: 'bar($barRect) 与 settings($settingsRect) 严禁同 key 重叠',
      );
      expect(
        playlistRect.overlaps(settingsRect),
        isFalse,
        reason: 'playlist($playlistRect) 与 settings($settingsRect) 严禁同 key 重叠',
      );

      // 异 key 隔离：EmptyState 与打开中的 SettingsPanel 几何重叠，但二者不得共享 normal key。
      final emptyBackdrops = find.descendant(
        of: find.byType(EmptyState),
        matching: find.byType(BackdropFilter),
      );
      expect(emptyBackdrops, findsNWidgets(2));
      for (final element in emptyBackdrops.evaluate()) {
        final ro = element.renderObject;
        expect(ro, isA<RenderBackdropFilter>());
        if (ro is RenderBackdropFilter) {
          expect(
            ro.backdropKey,
            isNot(same(barRo.backdropKey)),
            reason: 'EmptyState 玻璃面不得继承 controls_layers normal key',
          );
        }
      }
    });
  });
}
