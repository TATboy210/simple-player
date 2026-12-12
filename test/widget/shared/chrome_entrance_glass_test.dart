/// 控制栏入场包裹点的结构契约（v3.0 审计 002 / G-01-1b 毛玻璃半边）。
///
/// 契约（01-07 Task 1）：
/// 1. 入场淡入必须落在 `GlassBlurLayer` 的 child **之内** —— 使
///    `BackdropFilter.grouped` 位于入场不透明度层**之外**、读回真实应用背景；
/// 2. 外框淡入关闭时 widget 树零新增节点（玻璃结构本身不变）；
/// 3. 与 `EmptyState` 居中内容同帧同参淡入；
/// 4. `enableBlur == false` 分支同样带入场淡入（不得只改模糊分支）。
///
/// 构造纪律：测试**不传任何新参数** —— 包裹器由 `ControlBar` 自己在 build 里从
/// `StartupEntrance.I.chromeContentWrapper` 读取，测试只通过进程单例的开关驱动。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/control_bar.dart';
import 'package:simple_player_flutter/ui/player/control_bar_view_model.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/shared/empty_state.dart';
import 'package:simple_player_flutter/ui/shared/entrance_choreographer.dart';
import 'package:simple_player_flutter/ui/shared/glass_blur_layer.dart';
import 'package:simple_player_flutter/ui/shared/startup_entrance.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

String _defaultKey() => EntranceChoreographer.keyFor(
  EntranceChoreographer.defaultBlobColors,
  EntranceChoreographer.defaultBlobOpacities,
);

/// 有界 settle —— 与 `startup_entrance_test.dart` 的 `_settleBlobs` 同形：
/// 不得带着在途光团生成结束用例。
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

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late ValueNotifier<bool> isFullscreen;

  setUp(() {
    StartupEntrance.I.resetForTesting();
    EntranceChoreographer.I.resetForTesting();
    engine = FakeEngine();
    isFullscreen = ValueNotifier<bool>(false);
  });

  tearDown(() {
    StartupEntrance.I.resetForTesting();
    EntranceChoreographer.I.resetForTesting();
    engine.dispose();
    isFullscreen.dispose();
  });

  ControlBarViewModel buildVm(FakeEngine e) => ControlBarViewModel(
    isPlaying: e.isPlayingNotifier,
    position: e.position,
    duration: e.duration,
    volume: e.volume,
    isMuted: e.isMuted,
    rate: e.playbackSpeed,
    isFullscreen: isFullscreen,
    onSeek: e.seekTo,
    onPlayPause: e.togglePlayPause,
    onSeekBack: e.skipBack,
    onSeekForward: e.skipForward,
    onToggleMute: () => e.setMute(!e.isMuted.value),
    onSetVolume: e.setVolume,
    onSetRate: e.setPlaybackRate,
  );

  Widget buildBar({required bool enableBlur}) => MaterialApp(
    localizationsDelegates: l10nDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SizedBox(
        width: 800,
        height: 200,
        child: ControlBar(
          vm: buildVm(engine),
          actions: const PlayerActions(),
          enableBlur: enableBlur,
        ),
      ),
    ),
  );

  testWidgets('淡入在玻璃之内、滤镜在不透明度层之外', (tester) async {
    // Arrange
    StartupEntrance.I.enableChromeFade();

    // Act
    await tester.pumpWidget(buildBar(enableBlur: true));
    await tester.pump();

    // Assert —— 恰一个 ChromeEntranceFade，且它位于 GlassBlurLayer 之内。
    expect(find.byType(ChromeEntranceFade), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(GlassBlurLayer),
        matching: find.byType(ChromeEntranceFade),
      ),
      findsOneWidget,
    );
    // Assert —— 入场不透明度层之内没有滤镜（滤镜留在它之外，读回真实背景）。
    expect(
      find.descendant(
        of: find.byType(ChromeEntranceFade),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    // Assert —— 入场开启态下那唯一的滤镜确实存在、就在玻璃之内（正向断言：
    // 上一条在滤镜缺失时会空真）。
    expect(
      find.descendant(
        of: find.byType(GlassBlurLayer),
        matching: find.byType(BackdropFilter),
      ),
      findsOneWidget,
    );
  });

  testWidgets('关闭外框淡入时零新增节点，玻璃结构不变', (tester) async {
    // Arrange —— 保持默认关闭。
    expect(StartupEntrance.I.chromeFadeEnabled, isFalse);

    // Act
    await tester.pumpWidget(buildBar(enableBlur: true));
    await tester.pump();

    // Assert —— 没有入场包装，且玻璃层与那唯一的滤镜仍在（结构未被改动）。
    expect(find.byType(ChromeEntranceFade), findsNothing);
    expect(find.byType(GlassBlurLayer), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('与 EmptyState 居中内容同帧同参淡入', (tester) async {
    // Arrange
    StartupEntrance.I.enableChromeFade();

    // Act —— 同一次 pumpWidget 里挂居中内容与控制栏。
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
              SizedBox(
                width: 800,
                height: 200,
                child: ControlBar(
                  vm: buildVm(engine),
                  actions: const PlayerActions(),
                  enableBlur: true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // Assert —— EmptyState 内那唯一一个「child 为 RepaintBoundary」的
    // FadeTransition（即居中内容入场）与控制栏入场 FadeTransition 同帧同参。
    // 控制栏一侧按「由 CurvedAnimation 驱动」钉住入场淡入 —— 内容里将来出现
    // 别的 FadeTransition（如悬停淡入）不会让本用例误红。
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
        matching: find.byWidgetPredicate(
          (Widget w) => w is FadeTransition && w.opacity is CurvedAnimation,
        ),
      ),
    );
    expect(
      (contentFade.opacity.value - chromeFade.opacity.value).abs(),
      lessThanOrEqualTo(1e-6),
    );

    // Assert —— 淡入走完后两者都等于 1.0。
    await tester.pump(const Duration(milliseconds: 500));
    expect(contentFade.opacity.value, 1.0);
    expect(chromeFade.opacity.value, 1.0);

    // 用例纪律 —— 不得带着在途光团生成结束。
    await _settleBlobs(tester);
  });

  testWidgets('非模糊分支仍带入场淡入', (tester) async {
    // Arrange
    StartupEntrance.I.enableChromeFade();

    // Act
    await tester.pumpWidget(buildBar(enableBlur: false));
    await tester.pump();

    // Assert —— 关闭模糊时入场淡入仍在，且其内没有滤镜。
    expect(find.byType(ChromeEntranceFade), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ChromeEntranceFade),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
  });
}
