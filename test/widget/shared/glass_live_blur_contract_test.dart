import 'dart:ui' show ImageFilter;

import 'package:flutter/rendering.dart' show RenderBackdropFilter;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/kernel/services/playlist_coordinator.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/player/control_bar.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_video_controls.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart'
    as progress_bar;
import 'package:simple_player_flutter/ui/playlist/playlist_panel.dart';
import 'package:simple_player_flutter/ui/shared/control_bar_decoration.dart';
import 'package:simple_player_flutter/ui/shared/edge_glow.dart';
import 'package:simple_player_flutter/ui/shared/empty_state.dart';
import 'package:simple_player_flutter/ui/shared/glass_blur_layer.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_player_controls.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// Phase 9 终态玻璃全场景实时模糊契约测试（D-01 终局 + D-02 三面同构 +
/// D-14 静态降级 + O2 分组稳定性 + W2 多分辨率互不重叠）。
void main() {
  BackdropFilter backdrop(WidgetTester tester, [Finder? scope]) {
    final finder = scope == null
        ? find.byType(BackdropFilter)
        : find.descendant(of: scope, matching: find.byType(BackdropFilter));
    return tester.widget<BackdropFilter>(finder);
  }

  RenderBackdropFilter backdropRo(WidgetTester tester, Finder finder) =>
      tester.renderObject<RenderBackdropFilter>(finder);

  Future<void> pumpGlass(
    WidgetTester tester, {
    Animation<double>? opacity,
    bool enabled = true,
    BorderRadius borderRadius = BorderRadius.zero,
    ImageFilter? filter,
    Widget child = const Text('live-glass'),
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GlassBlurLayer(
            opacity: opacity,
            enabled: enabled,
            borderRadius: borderRadius,
            filter: filter,
            child: child,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('Opacity 门控阈值与边界精确性', () {
    testWidgets('opacity=0.0 停用实时采样', (tester) async {
      final c = AnimationController(vsync: tester, value: 0.0);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c);
      expect(backdrop(tester).enabled, isFalse);
    });

    testWidgets('opacity=0.005（淡出尾段）停用实时采样', (tester) async {
      final c = AnimationController(vsync: tester, value: 0.005);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c);
      expect(backdrop(tester).enabled, isFalse);
    });

    testWidgets('opacity=0.0099 仍低于 0.01 阈值停用', (tester) async {
      final c = AnimationController(vsync: tester, value: 0.0099);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c);
      expect(backdrop(tester).enabled, isFalse);
    });

    testWidgets('opacity=0.01 恰达阈值启用', (tester) async {
      final c = AnimationController(vsync: tester, value: 0.01);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c);
      expect(backdrop(tester).enabled, isTrue);
    });

    testWidgets('opacity 正向/反向穿越 0.01 边沿精准翻转', (tester) async {
      final c = AnimationController(vsync: tester, value: 0.0);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c);
      expect(backdrop(tester).enabled, isFalse);

      c.value = 0.01;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue);

      c.value = 0.009;
      await tester.pump();
      expect(backdrop(tester).enabled, isFalse);

      c.value = 1.0;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue);
    });

    testWidgets('非单调 opacity 序列每帧匹配 value >= 0.01', (tester) async {
      final c = AnimationController(vsync: tester, value: 1.0);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c);

      for (final v in [0.5, 0.008, 0.012, 0.0, 0.25, 0.001, 0.01, 0.99]) {
        c.value = v;
        await tester.pump();
        expect(backdrop(tester).enabled, v >= 0.01);
      }
    });
  });

  group('D-14 静态降级与编译取证开关', () {
    testWidgets('无 opacity 时 enabled=false 恒停用', (tester) async {
      await pumpGlass(tester, enabled: false);
      expect(backdrop(tester).enabled, isFalse);
      expect(find.text('live-glass'), findsOneWidget);
    });

    testWidgets('enabled=false 压过全部 opacity 取值', (tester) async {
      final c = AnimationController(vsync: tester, value: 0.0);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c, enabled: false);

      for (final v in [0.0, 0.01, 0.5, 1.0]) {
        c.value = v;
        await tester.pump();
        expect(backdrop(tester).enabled, isFalse);
      }
    });

    testWidgets('enabled 动态 true↔false 翻转立即生效且结构恒常', (tester) async {
      await pumpGlass(tester, enabled: true);
      final elBefore = tester.element(find.text('live-glass'));
      expect(backdrop(tester).enabled, isTrue);

      await pumpGlass(tester, enabled: false);
      expect(backdrop(tester).enabled, isFalse);
      expect(tester.element(find.text('live-glass')), same(elBefore));

      await pumpGlass(tester, enabled: true);
      expect(backdrop(tester).enabled, isTrue);
      expect(tester.element(find.text('live-glass')), same(elBefore));
    });

    testWidgets('debugBlurDisabledOverride=true 无 opacity 路径停用', (
      tester,
    ) async {
      GlassBlurLayer.debugBlurDisabledOverride = true;
      addTearDown(() => GlassBlurLayer.debugBlurDisabledOverride = null);

      await pumpGlass(tester, enabled: true);
      expect(backdrop(tester).enabled, isFalse);
    });

    testWidgets('debugBlurDisabledOverride=true 有 opacity=1.0 路径停用', (
      tester,
    ) async {
      GlassBlurLayer.debugBlurDisabledOverride = true;
      addTearDown(() => GlassBlurLayer.debugBlurDisabledOverride = null);

      final c = AnimationController(vsync: tester, value: 1.0);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c, enabled: true);
      expect(backdrop(tester).enabled, isFalse);
    });

    testWidgets('debugBlurDisabledOverride=false 恢复实时模糊', (tester) async {
      GlassBlurLayer.debugBlurDisabledOverride = false;
      addTearDown(() => GlassBlurLayer.debugBlurDisabledOverride = null);

      await pumpGlass(tester, enabled: true);
      expect(backdrop(tester).enabled, isTrue);
    });
  });

  group('拓扑恒常与零重建契约', () {
    testWidgets('无 opacity 路径不引入冗余 AnimatedBuilder', (tester) async {
      await pumpGlass(tester);
      expect(
        find.descendant(
          of: find.byType(GlassBlurLayer),
          matching: find.byType(AnimatedBuilder),
        ),
        findsNothing,
      );
    });

    testWidgets('有 opacity 路径恰引入 1 个 AnimatedBuilder', (tester) async {
      final c = AnimationController(vsync: tester, value: 1.0);
      addTearDown(c.dispose);
      await pumpGlass(tester, opacity: c);
      expect(
        find.descendant(
          of: find.byType(GlassBlurLayer),
          matching: find.byType(AnimatedBuilder),
        ),
        findsOneWidget,
      );
    });

    testWidgets('child 外层恒包 RepaintBoundary 隔离重绘', (tester) async {
      await pumpGlass(tester);
      expect(
        find.ancestor(
          of: find.text('live-glass'),
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
      );
    });

    testWidgets('连续 20 帧淡入淡出期间 child 构建计数恒为 1（零重建实证）', (tester) async {
      var childBuilds = 0;
      final c = AnimationController(vsync: tester, value: 0.0);
      addTearDown(c.dispose);

      await pumpGlass(
        tester,
        opacity: c,
        child: _BuildCounter(onBuild: () => childBuilds++),
      );
      expect(childBuilds, 1);

      for (var i = 1; i <= 20; i++) {
        c.value = i / 20.0;
        await tester.pump();
      }
      expect(childBuilds, 1, reason: 'AnimatedBuilder.child 常量子树门控帧零重建');
    });

    testWidgets('opacity 动画源替换后旧源失联、新源接管且 child identity 保持', (tester) async {
      final c1 = AnimationController(vsync: tester, value: 1.0);
      final c2 = AnimationController(vsync: tester, value: 0.0);
      addTearDown(() {
        c1.dispose();
        c2.dispose();
      });

      await pumpGlass(tester, opacity: c1);
      final elBefore = tester.element(find.text('live-glass'));
      expect(backdrop(tester).enabled, isTrue);

      await pumpGlass(tester, opacity: c2);
      expect(backdrop(tester).enabled, isFalse);
      expect(tester.element(find.text('live-glass')), same(elBefore));

      c1.value = 0.0;
      await tester.pump();
      expect(backdrop(tester).enabled, isFalse);

      c2.value = 1.0;
      await tester.pump();
      expect(backdrop(tester).enabled, isTrue);
      expect(tester.element(find.text('live-glass')), same(elBefore));
    });

    testWidgets('borderRadius 透传 ClipRRect 并响应更新', (tester) async {
      final r1 = BorderRadius.circular(12);
      final r2 = BorderRadius.circular(22);

      await pumpGlass(tester, borderRadius: r1);
      final clipFinder = find.descendant(
        of: find.byType(GlassBlurLayer),
        matching: find.byType(ClipRRect),
      );
      expect(tester.widget<ClipRRect>(clipFinder).borderRadius, r1);

      await pumpGlass(tester, borderRadius: r2);
      expect(tester.widget<ClipRRect>(clipFinder).borderRadius, r2);
    });
  });

  group('O2 分组与多组隔离稳定性', () {
    testWidgets('同组三面各自独立门控翻转不互相污染且共享 key', (tester) async {
      final cA = AnimationController(vsync: tester, value: 1.0);
      final cB = AnimationController(vsync: tester, value: 0.0);
      addTearDown(() {
        cA.dispose();
        cB.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: Column(
                children: [
                  GlassBlurLayer(
                    key: const ValueKey('g-a'),
                    opacity: cA,
                    child: const Text('a'),
                  ),
                  GlassBlurLayer(
                    key: const ValueKey('g-b'),
                    opacity: cB,
                    child: const Text('b'),
                  ),
                  const GlassBlurLayer(key: ValueKey('g-c'), child: Text('c')),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final fA = find.descendant(
        of: find.byKey(const ValueKey('g-a')),
        matching: find.byType(BackdropFilter),
      );
      final fB = find.descendant(
        of: find.byKey(const ValueKey('g-b')),
        matching: find.byType(BackdropFilter),
      );
      final fC = find.descendant(
        of: find.byKey(const ValueKey('g-c')),
        matching: find.byType(BackdropFilter),
      );

      expect(
        backdrop(tester, find.byKey(const ValueKey('g-a'))).enabled,
        isTrue,
      );
      expect(
        backdrop(tester, find.byKey(const ValueKey('g-b'))).enabled,
        isFalse,
      );
      expect(
        backdrop(tester, find.byKey(const ValueKey('g-c'))).enabled,
        isTrue,
      );
      final keyA = backdropRo(tester, fA).backdropKey;
      expect(keyA, isNotNull);
      expect(backdropRo(tester, fB).backdropKey, same(keyA));
      expect(backdropRo(tester, fC).backdropKey, same(keyA));
    });

    testWidgets('组内 enabled=false 降级面保持 backdropKey 不变', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: const GlassBlurLayer(enabled: false, child: Text('off')),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(backdrop(tester).enabled, isFalse);
      expect(
        backdropRo(tester, find.byType(BackdropFilter)).backdropKey,
        isNotNull,
      );
    });

    testWidgets('两个并行 BackdropGroup 产生不同 backdropKey 互不混用', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                BackdropGroup(
                  child: const GlassBlurLayer(
                    key: ValueKey('grp-1'),
                    child: Text('1'),
                  ),
                ),
                BackdropGroup(
                  child: const GlassBlurLayer(
                    key: ValueKey('grp-2'),
                    child: Text('2'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final k1 = backdropRo(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('grp-1')),
          matching: find.byType(BackdropFilter),
        ),
      ).backdropKey;
      final k2 = backdropRo(
        tester,
        find.descendant(
          of: find.byKey(const ValueKey('grp-2')),
          matching: find.byType(BackdropFilter),
        ),
      ).backdropKey;
      expect(k1, isNotNull);
      expect(k2, isNotNull);
      expect(k1, isNot(same(k2)));
    });

    testWidgets('自定义 ImageFilter 零包装透传', (tester) async {
      final custom = ImageFilter.blur(sigmaX: 5, sigmaY: 5);
      await pumpGlass(tester, filter: custom);
      expect(identical(backdrop(tester).filter, custom), isTrue);
    });

    testWidgets('组内连续 10 轮淡出淡入全程 backdropKey 与数量稳定', (tester) async {
      final c = AnimationController(vsync: tester, value: 1.0);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BackdropGroup(
              child: GlassBlurLayer(opacity: c, child: const Text('cycle')),
            ),
          ),
        ),
      );
      await tester.pump();

      final initialKey = backdropRo(
        tester,
        find.byType(BackdropFilter),
      ).backdropKey;
      for (var i = 0; i < 10; i++) {
        c.value = 0.0;
        await tester.pump();
        expect(backdrop(tester).enabled, isFalse);
        c.value = 1.0;
        await tester.pump();
        expect(backdrop(tester).enabled, isTrue);
        expect(
          backdropRo(tester, find.byType(BackdropFilter)).backdropKey,
          same(initialKey),
        );
        expect(find.byType(BackdropFilter), findsOneWidget);
      }
    });

    testWidgets('GlassTier.normal 与 GlassTier.thin 滤镜单例身份稳定且互异', (
      tester,
    ) async {
      expect(
        identical(GlassTier.normal.blurFilter, GlassTier.normal.blurFilter),
        isTrue,
      );
      expect(
        identical(GlassTier.thin.blurFilter, GlassTier.thin.blurFilter),
        isTrue,
      );
      expect(
        identical(GlassTier.normal.blurFilter, GlassTier.thin.blurFilter),
        isFalse,
      );
    });
  });

  group('生产全场景交互实时模糊零回归（三面同开）', () {
    Future<
      ({
        FakeVideoControlsPort video,
        FakeEngine engine,
        ValueNotifier<WindowMode> windowMode,
        ValueNotifier<bool> resizing,
      })
    >
    pumpThreeSurfaces(
      WidgetTester tester, {
      Size surface = const Size(1280, 720),
    }) async {
      await tester.binding.setSurfaceSize(surface);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final video = FakeVideoControlsPort(
        player: FakePlayerControls(isPlayingNow: true),
      );
      final engine = FakeEngine();
      final coordinator = PlaylistCoordinator(engine: engine);
      final fileName = ValueNotifier<String>('sample.mkv');
      final windowMode = ValueNotifier<WindowMode>(WindowMode.windowed);
      final resizing = ValueNotifier<bool>(false);
      final playlistVisible = ValueNotifier<bool>(true);
      final settingsVisible = ValueNotifier<bool>(true);
      addTearDown(() {
        settingsVisible.dispose();
        playlistVisible.dispose();
        resizing.dispose();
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
                resizing: resizing,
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
      return (
        video: video,
        engine: engine,
        windowMode: windowMode,
        resizing: resizing,
      );
    }

    void expectAllThreeLive(WidgetTester tester) {
      expect(backdrop(tester, find.byType(ControlBar)).enabled, isTrue);
      expect(backdrop(tester, find.byType(PlaylistPanel)).enabled, isTrue);
      expect(backdrop(tester, find.byType(SettingsPanel)).enabled, isTrue);
    }

    testWidgets('scrub 拖动进度条期间三玻璃面全程实时启用', (tester) async {
      final ctx = await pumpThreeSurfaces(tester);
      ctx.video.player.emitDuration(const Duration(minutes: 2));
      ctx.video.player.emitPosition(const Duration(seconds: 20));
      await tester.pump();

      final barCenter = tester.getCenter(find.byType(progress_bar.ProgressBar));
      final gesture = await tester.startGesture(barCenter);
      await gesture.moveBy(const Offset(80, 0));
      await tester.pump();
      expectAllThreeLive(tester);

      await gesture.up();
      await tester.pump();
      expectAllThreeLive(tester);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('resizing 缩放期间三玻璃面全程实时启用', (tester) async {
      final ctx = await pumpThreeSurfaces(tester);
      ctx.resizing.value = true;
      await tester.pump();
      expectAllThreeLive(tester);

      ctx.resizing.value = false;
      await tester.pump();
      expectAllThreeLive(tester);
    });

    testWidgets('并发 resizing + scrub 拖动期间三玻璃面全程实时启用', (tester) async {
      final ctx = await pumpThreeSurfaces(tester);
      ctx.video.player.emitDuration(const Duration(minutes: 2));
      ctx.video.player.emitPosition(const Duration(seconds: 15));
      await tester.pump();

      ctx.resizing.value = true;
      await tester.pump();
      final barCenter = tester.getCenter(find.byType(progress_bar.ProgressBar));
      final gesture = await tester.startGesture(barCenter);
      await gesture.moveBy(const Offset(50, 0));
      await tester.pump();
      expectAllThreeLive(tester);

      await gesture.up();
      ctx.resizing.value = false;
      await tester.pump();
      expectAllThreeLive(tester);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('windowed↔maximized 翻转后三面实时模糊与共享 normal key 保持', (
      tester,
    ) async {
      final ctx = await pumpThreeSurfaces(tester);
      final barF = find.descendant(
        of: find.byType(ControlBar),
        matching: find.byType(BackdropFilter),
      );
      final kBefore = backdropRo(tester, barF).backdropKey;

      ctx.windowMode.value = WindowMode.maximized;
      await tester.pump();
      expectAllThreeLive(tester);
      expect(backdropRo(tester, barF).backdropKey, same(kBefore));

      ctx.windowMode.value = WindowMode.windowed;
      await tester.pump();
      expectAllThreeLive(tester);
      expect(backdropRo(tester, barF).backdropKey, same(kBefore));
    });

    testWidgets('windowed↔fullscreen 翻转后三面实时模糊与共享 normal key 保持', (
      tester,
    ) async {
      final ctx = await pumpThreeSurfaces(tester);
      final barF = find.descendant(
        of: find.byType(ControlBar),
        matching: find.byType(BackdropFilter),
      );
      final kBefore = backdropRo(tester, barF).backdropKey;

      ctx.windowMode.value = WindowMode.fullscreen;
      await tester.pump();
      expectAllThreeLive(tester);
      expect(backdropRo(tester, barF).backdropKey, same(kBefore));

      ctx.windowMode.value = WindowMode.windowed;
      await tester.pump();
      expectAllThreeLive(tester);
      expect(backdropRo(tester, barF).backdropKey, same(kBefore));
    });

    testWidgets('W2 多分辨率锁：800×600 窄窗下同 key 三面几何依然互不重叠', (tester) async {
      await pumpThreeSurfaces(tester, surface: const Size(800, 600));
      final barRect = tester.getRect(
        find.descendant(
          of: find.byType(ControlBar),
          matching: find.byType(BackdropFilter),
        ),
      );
      final playlistRect = tester.getRect(
        find.descendant(
          of: find.byType(PlaylistPanel),
          matching: find.byType(BackdropFilter),
        ),
      );
      final settingsRect = tester.getRect(
        find.descendant(
          of: find.byType(SettingsPanel),
          matching: find.byType(BackdropFilter),
        ),
      );
      expect(barRect.overlaps(playlistRect), isFalse);
      expect(barRect.overlaps(settingsRect), isFalse);
      expect(playlistRect.overlaps(settingsRect), isFalse);
    });

    testWidgets('W2 多分辨率锁：1920×1080 宽窗下同 key 三面几何互不重叠', (tester) async {
      await pumpThreeSurfaces(tester, surface: const Size(1920, 1080));
      final barRect = tester.getRect(
        find.descendant(
          of: find.byType(ControlBar),
          matching: find.byType(BackdropFilter),
        ),
      );
      final playlistRect = tester.getRect(
        find.descendant(
          of: find.byType(PlaylistPanel),
          matching: find.byType(BackdropFilter),
        ),
      );
      final settingsRect = tester.getRect(
        find.descendant(
          of: find.byType(SettingsPanel),
          matching: find.byType(BackdropFilter),
        ),
      );
      expect(barRect.overlaps(playlistRect), isFalse);
      expect(barRect.overlaps(settingsRect), isFalse);
      expect(playlistRect.overlaps(settingsRect), isFalse);
    });

    testWidgets('D-02 三面同构锁：ControlBar/Playlist/Settings 全接单源 EdgeGlow 与顶部渐变', (
      tester,
    ) async {
      await pumpThreeSurfaces(tester);
      for (final surfaceType in [ControlBar, PlaylistPanel, SettingsPanel]) {
        expect(
          find.descendant(
            of: find.byType(surfaceType),
            matching: find.byType(EdgeGlow),
          ),
          findsOneWidget,
          reason: '$surfaceType 须接入单源 EdgeGlow',
        );
        expect(
          find.descendant(
            of: find.byType(surfaceType),
            matching: find.byType(ControlBarTopGradientLight),
          ),
          findsOneWidget,
          reason: '$surfaceType 须接入单源 ControlBarTopGradientLight',
        );
      }
      // 共享装饰 tween 单源不漂移。
      expect(ControlBarDecoration.playingIdleTween.begin, isNotNull);
      expect(ControlBarDecoration.playingIdleTween.end, isNotNull);
    });
  });
}

/// 计数型占位子树 — 用于零重建断言。
final class _BuildCounter extends StatelessWidget {
  const _BuildCounter({required this.onBuild});

  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return const Text('counted-child');
  }
}
