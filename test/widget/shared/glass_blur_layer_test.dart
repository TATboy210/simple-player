import 'dart:ui' show ImageFilter;

import 'package:flutter/rendering.dart' show RenderBackdropFilter;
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
import 'package:simple_player_flutter/ui/shared/glass_blur_layer.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_player_controls.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;
import '../../helpers/window_service_test_kit.dart';

/// GlassBlurLayer 统一玻璃门控层契约 (v0.0.8.2 → Phase 9 全场景实时模糊) —
/// 门控翻转只换 BackdropFilter.enabled 布尔, 子树恒挂载 (渲染结构恒定),
/// filter 走 GlassTier 缓存单例, 数量恒为 1 (findsOneWidget 契约).
///
/// D-01 冻结快照退役（2026-12-01 用户裁决「需要做成实时反馈样式」）：本文件
/// 原有 suspend/resizing 挂起用例与 wired 冻结生命周期用例随冻结基建一并删除
/// （git 历史保留）；现存契约 = 全场景 live blur（opacity/enabled 双门控）+
/// O2 分组几何 + PlayerScreen 生产接线冒烟。
void main() {
  Future<void> pumpLayer(
    WidgetTester tester, {
    Animation<double>? opacity,
    bool enabled = true,
    ImageFilter? filter,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GlassBlurLayer(
            opacity: opacity,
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

  testWidgets('全场景实时模糊 — 无任何交互期停用分支，blur 恒随 opacity 门控', (tester) async {
    // D-01 终局契约（2026-12-01 用户裁决）：scrub/resize 门控已随冻结基建
    // 删除（编译级）；运行时面 = GlassBlurLayer 除 opacity/enabled 外无任何
    // 可停用实时模糊的输入。层实例自身只暴露 opacity 门控。
    final controller = AnimationController(vsync: tester, value: 1.0);
    addTearDown(controller.dispose);
    await pumpLayer(tester, opacity: controller);

    final layer = tester.widget<GlassBlurLayer>(find.byType(GlassBlurLayer));
    expect(layer.enabled, isTrue);
    expect(identical(layer.opacity, controller), isTrue, reason: '单一门控源');

    // 门控翻转（等价旧 scrub 翻转路径）只动 enabled 布尔，拓扑零重建。
    final elementBefore = tester.element(find.text('glass-content'));
    controller.value = 0.0;
    await tester.pump();
    expect(backdrop(tester).enabled, isFalse);
    controller.value = 1.0;
    await tester.pump();
    expect(backdrop(tester).enabled, isTrue);
    expect(
      tester.element(find.text('glass-content')),
      same(elementBefore),
      reason: '门控翻转不得重建子树拓扑',
    );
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

    testWidgets('用例③ 组内 opacity 门控翻转：数量恒 1 且 backdropKey 保持', (tester) async {
      final controller = AnimationController(vsync: tester, value: 1.0);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: GlassBlurLayer(
                opacity: controller,
                child: const Text('grouped-live'),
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
      expect(backdrop(tester).enabled, isTrue);

      // 门控翻转全程 key 与数量不变（全场景 live blur：无冻结分支可偏离）。
      controller.value = 0.0;
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(backdrop(tester).enabled, isFalse);
      expect(
        backdropRenderObject(tester, find.byType(BackdropFilter)).backdropKey,
        same(initialKey),
      );

      controller.value = 1.0;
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

  testWidgets('PlayerScreen 生产接线冒烟：全场景 live blur（无冻结作用域）', (tester) async {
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

    // D-01 终局（2026-12-01 用户裁决）：无冻结作用域可查（类型已删除），
    // 玻璃面 = 全场景实时模糊。可见玻璃面的 BackdropFilter 恒启用。
    expect(tester.takeException(), isNull);
    final layers = find.byType(GlassBlurLayer);
    expect(layers, findsWidgets, reason: '控制栏/面板玻璃层在树中');
    final barFinder = find.descendant(
      of: find.byType(ControlBar),
      matching: find.byType(BackdropFilter),
    );
    expect(
      tester.widget<BackdropFilter>(barFinder).enabled,
      isTrue,
      reason: '控制栏毛玻璃实时启用（无 scrub 挂起分支）',
    );
  });
}
