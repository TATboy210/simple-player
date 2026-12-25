// ignore_for_file: no-empty-block, prefer-async-await, avoid-unused-parameters
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';
import 'package:simple_player_flutter/kernel/engine/media_state.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/control_bar.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_controls_state.dart';
import 'package:simple_player_flutter/ui/player/player_video_controls.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart'
    as progress_bar;
import 'package:simple_player_flutter/ui/shared/osd_service.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_player_controls.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 通过 GlobalKey 在两个 slot 间移动 child，覆盖 Flutter reparent 生命周期。
class _ReparentHost extends StatefulWidget {
  const _ReparentHost({super.key, required this.childBuilder});

  /// 每次 host 重建都生成新的 widget 实例，确保同 key 的 State 走 didUpdateWidget。
  final Widget Function() childBuilder;

  @override
  State<_ReparentHost> createState() => _ReparentHostState();
}

class _ReparentHostState extends State<_ReparentHost> {
  bool _moved = false;

  void moveChild() => setState(() => _moved = !_moved);

  /// 生成新的 child widget，显式覆盖 reparent 后的 didUpdateWidget 路径。
  void rebuildChild() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final child = widget.childBuilder();
    return Scaffold(
      body: Stack(
        children: [
          if (!_moved) Positioned.fill(child: Center(child: child)),
          if (_moved)
            Positioned.fill(
              child: Align(alignment: Alignment.center, child: child),
            ),
        ],
      ),
    );
  }
}

/// 控制栏状态桥测试 — [PlayerControlsState] 订阅 [PlayerPort] stream 转写为
/// ValueNotifier；seek 写走 engine（断点采样器同步获知意图）、倍速直达 port，
/// 音量/静音写走 engine。
///
/// 基础播放命令已统一由 PlayerActions → PlaybackController 负责，因此此处只锁定
/// media_kit Player stream 仍是播放图标和进度显示的数据源。
void main() {
  late FakeEngine engine;
  late FakePlayerControls port;
  late PlayerControlsState state;

  setUp(() {
    engine = FakeEngine();
    port = FakePlayerControls();
    state = PlayerControlsState(port, engine: engine);
    state.init();
  });

  tearDown(() {
    state.dispose();
    port.dispose();
    engine.dispose();
  });

  // 1. init 从 port 快照初始化 isPlaying; volume01 复用 engine.volume 单一数据源
  test('init 后 volume01 来自 engine.volume(单一数据源)', () {
    // 默认 FakePlayerControls: isPlayingNow=false → isPlaying=false.
    // v0.0.8.1: volume01 即 engine.volume notifier(感知曲线换算在引擎层),
    // port 的 volumeNow 不再参与 — 双源线性换算会使滑条漂移到 mpv 空间.
    expect(state.isPlaying.value, false);
    expect(state.volume01.value, 1.0);
    expect(state.volume01, same(engine.volume), reason: 'identity 保持契约');
  });

  // 2. seek 乐观更新 positionMs 并经引擎下发 — seek-hold 立即到达容差,
  //    且断点采样器（订阅 engine.position）同步获知拖动意图:
  //    拖动 seek 直达 mpv 绕过引擎镜像曾使「拖到中段立刻关窗」把拖动前
  //    的旧位置落成断点 (UAT ② 实锤 4125ms), 故命令路径必须走引擎。
  test('seek 乐观更新 positionMs 并经引擎下发', () {
    engine.duration.value = 60000;
    state.durationMs.value = 60000;
    state.seek(5000);
    expect(engine.seekToCallCount, 1);
    expect(engine.lastSeekToMs, 5000);
    expect(engine.position.value, 5000); // 引擎镜像同步获知 (断点采样依据)
    expect(state.positionMs.value, 5000); // 乐观更新立即生效,不等 stream
  });

  // 4. setVolume 写走 engine(感知曲线 + 原生静音在引擎层),不写 port
  test('setVolume 写走 engine,不写 port', () {
    state.setVolume(0.5);
    expect(engine.setVolumeCallCount, 1);
    expect(engine.lastSetVolumeValue, 0.5);
  });

  // 5. setRate 直写 port
  test('setRate 直写 port', () {
    state.setRate(2.0);
    expect(port.setRateCallCount, 1);
    expect(port.lastRate, 2.0);
  });

  // 6. stream.playing 推送 → isPlaying 更新(驱动播放/暂停图标)
  test('stream.playing 推送 → isPlaying 更新(驱动图标)', () async {
    port.emitPlaying(true);
    await Future<void>.delayed(Duration.zero);
    expect(state.isPlaying.value, true);
  });

  // 7. stream.position 推送 → positionMs 更新(驱动进度条)
  test('stream.position 推送 → positionMs 更新(驱动进度)', () async {
    port.emitPosition(const Duration(milliseconds: 3000));
    await Future<void>.delayed(Duration.zero);
    expect(state.positionMs.value, 3000);
  });

  // 8. volume01 跟随 engine.volume(引擎完成 mpv↔感知刻度换算);
  //    port.volume 流不再直驱 — 双源换算漂移回归守卫
  test('volume01 复用 engine.volume, port.volume 流不参与', () async {
    engine.setVolume(0.75);
    expect(state.volume01.value, closeTo(0.75, 1e-9));

    // port 层 mpv 空间推送(旧双源路径)不得影响 volume01.
    port.emitVolume(75.0);
    await Future<void>.delayed(Duration.zero);
    expect(state.volume01.value, closeTo(0.75, 1e-9), reason: '单一数据源契约');
  });

  test('dispose 后旧 port stream 不再更新 notifier', () async {
    final disposablePort = FakePlayerControls();
    final disposableEngine = FakeEngine();
    final disposableState = PlayerControlsState(
      disposablePort,
      engine: disposableEngine,
    )..init();

    disposablePort.emitPosition(const Duration(milliseconds: 1800));
    await Future<void>.delayed(Duration.zero);
    expect(disposableState.positionMs.value, 1800);

    expect(disposablePort.hasListeners, isTrue);
    disposableState.dispose();
    expect(disposablePort.hasListeners, isFalse);
    final positionAfterDispose = disposableState.positionMs.value;
    final isPlayingAfterDispose = disposableState.isPlaying.value;
    disposablePort.emitPosition(const Duration(milliseconds: 7200));
    disposablePort.emitPlaying(true);
    await Future<void>.delayed(Duration.zero);
    expect(disposableState.positionMs.value, positionAfterDispose);
    expect(disposableState.isPlaying.value, isPlayingAfterDispose);

    disposablePort.dispose();
    disposableEngine.dispose();
  });

  test('updateSources 迁移到新 port 和 engine 并解绑旧数据源', () async {
    final replacementPort = FakePlayerControls(
      isPlayingNow: true,
      positionNow: const Duration(milliseconds: 1200),
    );
    final replacementEngine = FakeEngine();
    replacementEngine.setVolume(0.4);
    addTearDown(replacementPort.dispose);
    addTearDown(replacementEngine.dispose);

    state.updateSources(replacementPort, engine: replacementEngine);

    expect(state.isPlaying.value, isTrue);
    expect(state.positionMs.value, 1200);
    expect(state.volume01.value, closeTo(0.4, 1e-9));
    expect(state.volume01, same(replacementEngine.volume), reason: '跟随新引擎实例');

    // 旧 port 已取消订阅，事件不能再污染当前控制状态。
    port.emitPosition(const Duration(milliseconds: 9000));
    port.emitPlaying(false);
    await Future<void>.delayed(Duration.zero);
    expect(state.positionMs.value, 1200);
    expect(state.isPlaying.value, isTrue);

    replacementPort.emitPosition(const Duration(milliseconds: 2400));
    replacementPort.emitPlaying(false);
    await Future<void>.delayed(Duration.zero);
    expect(state.positionMs.value, 2400);
    expect(state.isPlaying.value, isFalse);

    state.setVolume(0.25);
    state.toggleMute();
    state.setRate(1.5);
    expect(replacementEngine.lastSetVolumeValue, 0.25);
    expect(replacementEngine.isMuted.value, isTrue);
    expect(replacementPort.lastRate, 1.5);
  });

  group('PlayerVideoControls 生产装配', () {
    late FakeEngine widgetEngine;
    late FakeVideoControlsPort video;
    late ValueNotifier<String> currentFileName;

    /// 窗口模式单一数据源 — 全屏按钮图标/auto-hide/ESC 的驱动源(C2)。
    late ValueNotifier<WindowMode> windowMode;

    setUp(() {
      widgetEngine = FakeEngine();
      video = FakeVideoControlsPort();
      currentFileName = ValueNotifier<String>('movie.mp4');
      windowMode = ValueNotifier<WindowMode>(WindowMode.windowed);
    });

    tearDown(() {
      currentFileName.dispose();
      windowMode.dispose();
      video.dispose();
      widgetEngine.dispose();
    });

    Future<void> pumpControls(
      WidgetTester tester, {
      required PlayerActions actions,
      FakeVideoControlsPort? controlsPort,
      ValueListenable<bool>? resizing,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: PlayerVideoControls(
                video: controlsPort ?? video,
                engine: widgetEngine,
                actions: actions,
                currentFileName: currentFileName,
                windowMode: windowMode,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('GlobalKey reparent 后恢复 engine、resize 与字幕监听', (tester) async {
      final controlsKey = GlobalKey();
      final hostKey = GlobalKey<_ReparentHostState>();
      final resizing = ValueNotifier<bool>(false);
      addTearDown(resizing.dispose);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(
            width: 1280,
            height: 720,
            child: _ReparentHost(
              key: hostKey,
              childBuilder: () => PlayerVideoControls(
                key: controlsKey,
                video: video,
                engine: widgetEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final originalState = controlsKey.currentState;
      video.player.emitPlaying(true);
      await tester.pump();
      // 等待既有 auto-hide 延迟，制造 visible=true → false 的真实变化。
      await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed + 1));
      final hiddenPaddingCalls = video.subtitlePaddingCallCount;

      hostKey.currentState!.moveChild();
      await tester.pump();

      expect(controlsKey.currentState, same(originalState));
      expect(video.subtitlePaddingCallCount, greaterThan(hiddenPaddingCalls));

      // activate 后 visible listener 必须恢复；playing=false 会重新显示并更新安全区。
      video.player.emitPlaying(false);
      await tester.pump();
      expect(
        video.lastSubtitlePadding,
        const EdgeInsets.only(
          bottom: Tokens.controlBarHeight + Tokens.controlBarMarginBottom,
        ),
      );

      // 可见状态下再次 reparent，padding 仍只能包含一次控制栏 inset。
      hostKey.currentState!.moveChild();
      await tester.pump();
      expect(
        video.lastSubtitlePadding,
        const EdgeInsets.only(
          bottom: Tokens.controlBarHeight + Tokens.controlBarMarginBottom,
        ),
      );

      // activate 后 fullscreen 状态仍由 windowMode 驱动
      // (C2:port isFullscreen 不再是 UI 数据源)。
      windowMode.value = WindowMode.fullscreen;
      await tester.pump();
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);
      windowMode.value = WindowMode.windowed;
      await tester.pump();
      expect(find.byIcon(Icons.fullscreen), findsOneWidget);

      widgetEngine.play();
      await tester.pump();
      final backdropFinder = find.byType(BackdropFilter, skipOffstage: false);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);

      // 视觉恒定契约：resize 进入/退出均不改变滤镜状态。
      resizing.value = true;
      await tester.pump();
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);

      resizing.value = false;
      await tester.pump();
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);
    });

    testWidgets('拖动进度条期间毛玻璃全程实时启用（D-01 终局：全场景 live blur）', (tester) async {
      await pumpControls(tester, actions: const PlayerActions());

      // duration > 0 才有 seek 手势 (progress_bar.dart onHorizontalDragStart 守卫).
      video.player.emitDuration(const Duration(minutes: 1));
      video.player.emitPosition(const Duration(seconds: 10));
      await tester.pump();

      final backdropFinder = find.byType(BackdropFilter, skipOffstage: false);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);

      // 水平拖动进度条 (超过 progressDragThreshold) — D-01 终局（2026-12-01 用户裁决）：
      // scrub 挂起与冻结快照均已退役，拖动期间实时模糊全程在档，跟随 seek 画面实时反馈。
      final barCenter = tester.getCenter(find.byType(progress_bar.ProgressBar));
      final gesture = await tester.startGesture(barCenter);
      await gesture.moveBy(const Offset(60, 0));
      await tester.pump();
      expect(
        tester.widget<BackdropFilter>(backdropFinder).enabled,
        isTrue,
        reason: '全场景实时模糊：拖动进度条期间控制栏毛玻璃全程启用（不挂起、不透明化、不定格旧帧）',
      );
      expect(find.byType(BackdropFilter, skipOffstage: false), findsOneWidget);

      // 拖动中继续推进 — 持续保持实时模糊.
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);

      // 松手 — 全程连续，无 enabled 翻转跳变.
      await gesture.up();
      await tester.pump();
      expect(
        tester.widget<BackdropFilter>(backdropFinder).enabled,
        isTrue,
        reason: '松手后维持实时模糊，交互全程零跳变',
      );

      // 排空 seek throttle/hold 定时器, 避免 pending timer 不变量失败.
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('reparent 同时替换全部 source 后只响应新依赖', (tester) async {
      final replacementVideo = FakeVideoControlsPort(
        player: FakePlayerControls(isPlayingNow: true),
        isFullscreen: true,
        subtitlePadding: const EdgeInsets.only(top: 7),
      );
      final replacementEngine = FakeEngine();
      final oldResizing = ValueNotifier<bool>(false);
      final replacementResizing = ValueNotifier<bool>(false);
      final oldFileName = currentFileName;
      final replacementFileName = ValueNotifier<String>('replacement.mp4');
      addTearDown(replacementVideo.dispose);
      addTearDown(replacementEngine.dispose);
      addTearDown(oldResizing.dispose);
      addTearDown(replacementResizing.dispose);
      addTearDown(replacementFileName.dispose);

      final controlsKey = GlobalKey();
      final hostKey = GlobalKey<_ReparentHostState>();
      var activeVideo = video;
      var activeEngine = widgetEngine;
      ValueListenable<bool> activeResizing = oldResizing;
      ValueListenable<String> activeFileName = oldFileName;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(
            width: 1280,
            height: 720,
            child: _ReparentHost(
              key: hostKey,
              childBuilder: () => PlayerVideoControls(
                key: controlsKey,
                video: activeVideo,
                engine: activeEngine,
                actions: const PlayerActions(),
                currentFileName: activeFileName,
                windowMode: windowMode,
                resizing: activeResizing,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final originalState = controlsKey.currentState;

      // 在同一父树更新中替换全部外部 source 并移动 GlobalKey，覆盖
      // didUpdateWidget 与 deactivate/activate 的交错顺序。
      activeVideo = replacementVideo;
      activeEngine = replacementEngine;
      activeResizing = replacementResizing;
      activeFileName = replacementFileName;
      hostKey.currentState!.moveChild();
      await tester.pump();

      expect(controlsKey.currentState, same(originalState));
      expect(video.player.hasListeners, isFalse);
      expect(replacementVideo.player.hasListeners, isTrue);
      expect(replacementVideo.player.streamListenAccessCount, 5);
      expect(find.text('replacement.mp4'), findsOneWidget);
      expect(
        replacementVideo.lastSubtitlePadding,
        const EdgeInsets.only(
          top: 7,
          bottom: Tokens.controlBarHeight + Tokens.controlBarMarginBottom,
        ),
      );
      // C2:新 port 的 isFullscreen=true 不驱动图标 — 图标只由 windowMode
      // (当前 windowed)驱动,验证旧数据源契约已移除。
      expect(find.byIcon(Icons.fullscreen_exit), findsNothing);
      expect(find.byIcon(Icons.fullscreen), findsOneWidget);

      // 排空本控件已知的动画帧，再记录旧 source 后续事件不可产生的副作用。
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );
      final newPaddingBeforeOldEvents =
          replacementVideo.subtitlePaddingHistory.length;
      final sliderValuesBeforeOldEvents = tester
          .widgetList<PlainSlider>(find.byType(PlainSlider))
          .map((slider) => slider.value)
          .toList(growable: false);
      oldFileName.value = 'stale.mp4';
      oldResizing.value = true;
      video.player.emitPlaying(true);
      video.player.emitPosition(const Duration(milliseconds: 9000));
      widgetEngine.state.value = MediaState.idle;
      await tester.pump();

      expect(find.text('replacement.mp4'), findsOneWidget);
      expect(find.text('stale.mp4'), findsNothing);
      expect(
        tester
            .widgetList<PlainSlider>(find.byType(PlainSlider))
            .map((slider) => slider.value)
            .toList(growable: false),
        sliderValuesBeforeOldEvents,
        reason: '旧 player position 事件不得驱动当前进度条。',
      );
      expect(
        replacementVideo.subtitlePaddingHistory.length,
        newPaddingBeforeOldEvents,
      );
      expect(video.player.hasListeners, isFalse);

      // 每一种新 source 仍驱动当前控件：标题、resize、player/engine 与 route port。
      replacementFileName.value = 'latest.mp4';
      replacementResizing.value = true;
      replacementVideo.player.emitPosition(const Duration(milliseconds: 2400));
      replacementEngine.state.value = MediaState.playing;
      await tester.pump();
      expect(find.text('latest.mp4'), findsOneWidget);
      // 视觉恒定契约：resize 上升沿不再关闭 backdrop filter。
      final backdrop = find.byType(BackdropFilter, skipOffstage: false);
      expect(tester.widget<BackdropFilter>(backdrop).enabled, isTrue);
      replacementResizing.value = false;
      await tester.pump();
      expect(tester.widget<BackdropFilter>(backdrop).enabled, isTrue);

      // 重复 reparent 必须保持 State 和原本那一轮八条 stream subscription。
      hostKey.currentState!.moveChild();
      await tester.pump();
      hostKey.currentState!.moveChild();
      await tester.pump();
      expect(controlsKey.currentState, same(originalState));
      expect(replacementVideo.player.streamListenAccessCount, 5);
    });

    testWidgets('subtitle padding 按 source base 恢复且 replacement 后隔离旧 route', (
      tester,
    ) async {
      final firstBase = const EdgeInsets.only(left: 3, top: 4);
      final secondBase = const EdgeInsets.only(right: 5, bottom: 6);
      final firstVideo = FakeVideoControlsPort(
        player: FakePlayerControls(isPlayingNow: true),
        subtitlePadding: firstBase,
      );
      final secondVideo = FakeVideoControlsPort(
        player: FakePlayerControls(isPlayingNow: true),
        subtitlePadding: secondBase,
      );
      final secondEngine = FakeEngine();
      final resizing = ValueNotifier<bool>(false);
      final controlsKey = GlobalKey();
      final hostKey = GlobalKey<_ReparentHostState>();
      var activeVideo = firstVideo;
      var activeEngine = widgetEngine;
      addTearDown(firstVideo.dispose);
      addTearDown(secondVideo.dispose);
      addTearDown(secondEngine.dispose);
      addTearDown(resizing.dispose);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(
            width: 1280,
            height: 720,
            child: _ReparentHost(
              key: hostKey,
              childBuilder: () => PlayerVideoControls(
                key: controlsKey,
                video: activeVideo,
                engine: activeEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final firstVisible =
          firstBase +
          const EdgeInsets.only(
            bottom: Tokens.controlBarHeight + Tokens.controlBarMarginBottom,
          );
      expect(firstVideo.lastSubtitlePadding, firstVisible);

      // 真实 auto-hide 写回 base；随后显示与两次 reparent 都只能加一次 inset。
      await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed));
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );
      expect(firstVideo.lastSubtitlePadding, firstBase);
      firstVideo.player.emitPlaying(false);
      await tester.pump();
      expect(firstVideo.lastSubtitlePadding, firstVisible);
      hostKey.currentState!.moveChild();
      await tester.pump();
      hostKey.currentState!.moveChild();
      await tester.pump();
      expect(firstVideo.lastSubtitlePadding, firstVisible);

      // source replacement 在当前可见态立即使用第二个 source 自己的 base。
      final firstHistoryAtReplacement =
          firstVideo.subtitlePaddingHistory.length;
      activeVideo = secondVideo;
      activeEngine = secondEngine;
      hostKey.currentState!.rebuildChild();
      await tester.pump();
      final secondVisible =
          secondBase +
          const EdgeInsets.only(
            bottom: Tokens.controlBarHeight + Tokens.controlBarMarginBottom,
          );
      expect(secondVideo.lastSubtitlePadding, secondVisible);

      // 已替换的 route 不得再被 player、engine 或 resize 的旧事件写入。
      firstVideo.player.emitPlaying(true);
      widgetEngine.state.value = MediaState.playing;
      resizing.value = true;
      await tester.pump();
      expect(
        firstVideo.subtitlePaddingHistory.length,
        firstHistoryAtReplacement,
      );

      // 当前 source 在 hide/re-show 中仍以自己的 base 计算，且不累加 inset。
      resizing.value = false;
      secondVideo.player.emitPlaying(true);
      await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed));
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );
      expect(secondVideo.lastSubtitlePadding, secondBase);
      secondVideo.player.emitPlaying(false);
      await tester.pump();
      expect(secondVideo.lastSubtitlePadding, secondVisible);

      // 卸载后所有旧/新外部输入都不可继续写 route-local padding。
      final secondHistoryAtDispose = secondVideo.subtitlePaddingHistory.length;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      firstVideo.player.emitPlaying(false);
      secondVideo.player.emitPlaying(true);
      widgetEngine.state.value = MediaState.idle;
      secondEngine.state.value = MediaState.playing;
      resizing.value = true;
      currentFileName.value = 'after-dispose.mp4';
      await tester.pump();
      expect(secondVideo.subtitlePaddingHistory.length, secondHistoryAtDispose);
      expect(
        firstVideo.subtitlePaddingHistory.length,
        firstHistoryAtReplacement,
      );
    });

    testWidgets('替换 PlayerVideoControls source 后只响应新 port 和 engine', (
      tester,
    ) async {
      final replacementVideo = FakeVideoControlsPort(
        player: FakePlayerControls(isPlayingNow: true),
        isFullscreen: true,
      );
      final replacementEngine = FakeEngine();
      addTearDown(replacementVideo.dispose);
      addTearDown(replacementEngine.dispose);

      final controlsKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: PlayerVideoControls(
                key: controlsKey,
                video: video,
                engine: widgetEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 保持父级结构和 GlobalKey 不变，只替换 source，确保触发 didUpdateWidget。
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: PlayerVideoControls(
                key: controlsKey,
                video: replacementVideo,
                engine: replacementEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 旧 source 的事件不能再驱动控件，且后续新 engine 状态变化仍可驱动外壳。
      video.player.emitPlaying(true);
      replacementEngine.state.value = MediaState.playing;
      await tester.pump();
      // C2:新 port 的 isFullscreen=true 不再是图标数据源 — engine 状态变化
      // 后图标仍由 windowMode(windowed)决定。
      expect(find.byIcon(Icons.fullscreen_exit), findsNothing);

      replacementVideo.player.emitPlaying(false);
      await tester.pump();
      replacementVideo.isFullscreen = false;
      currentFileName.value = 'replacement.mp4';
      await tester.pump();
      expect(find.text('replacement.mp4'), findsOneWidget);
      // mode → fullscreen:图标立即切换为退出图标(单一数据源直驱,无需重建)。
      windowMode.value = WindowMode.fullscreen;
      await tester.pump();
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);
    });

    testWidgets('替换不同 video port 但共享 player 后立即同步字幕安全区', (tester) async {
      final replacementVideo = FakeVideoControlsPort(
        player: video.player,
        subtitlePadding: const EdgeInsets.only(top: 4),
      );
      final replacementEngine = FakeEngine();
      addTearDown(replacementEngine.dispose);

      final controlsKey = GlobalKey();
      var activeVideo = video;
      var activeEngine = widgetEngine;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: PlayerVideoControls(
                key: controlsKey,
                video: activeVideo,
                engine: activeEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 只替换 VideoControlsPort，保持底层 PlayerPort identity 不变；
      // 当前控制栏仍可见时，新 VideoState 也必须立即获得安全区。
      activeVideo = replacementVideo;
      activeEngine = replacementEngine;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: PlayerVideoControls(
                key: controlsKey,
                video: activeVideo,
                engine: activeEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        replacementVideo.lastSubtitlePadding,
        const EdgeInsets.only(
          top: 4,
          bottom: Tokens.controlBarHeight + Tokens.controlBarMarginBottom,
        ),
      );
    });

    testWidgets('仅替换 engine 且复用 video port 时字幕安全区不重复累加', (tester) async {
      final replacementEngine = FakeEngine();
      addTearDown(replacementEngine.dispose);
      final controlsKey = GlobalKey();
      var activeEngine = widgetEngine;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: PlayerVideoControls(
                key: controlsKey,
                video: video,
                engine: activeEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final expectedPadding = const EdgeInsets.only(
        bottom: Tokens.controlBarHeight + Tokens.controlBarMarginBottom,
      );
      expect(video.lastSubtitlePadding, expectedPadding);

      // 仅替换 engine，保留同一个 VideoControlsPort；旧 padding 已包含一次 inset，
      // 新一轮同步不得把它误当作基础值再叠加一次。
      activeEngine = replacementEngine;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 1280,
              height: 720,
              child: PlayerVideoControls(
                key: controlsKey,
                video: video,
                engine: activeEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(video.lastSubtitlePadding, expectedPadding);
      expect(video.subtitlePaddingHistory, isNotEmpty);
      expect(video.subtitlePaddingHistory.last, expectedPadding);
    });

    testWidgets('多次 reparent 后生命周期 listener 不重复且卸载后失效', (tester) async {
      final resizing = ValueNotifier<bool>(false);
      final controlsKey = GlobalKey();
      final hostKey = GlobalKey<_ReparentHostState>();
      addTearDown(resizing.dispose);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(
            width: 1280,
            height: 720,
            child: _ReparentHost(
              key: hostKey,
              childBuilder: () => PlayerVideoControls(
                key: controlsKey,
                video: video,
                engine: widgetEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 多次跨父节点移动，覆盖 deactivate/activate 重复进入的路径。
      hostKey.currentState!.moveChild();
      await tester.pump();
      hostKey.currentState!.moveChild();
      await tester.pump();
      expect(controlsKey.currentState, isNotNull);
      expect(video.player.hasListeners, isTrue);
      expect(video.player.streamListenAccessCount, 5);
      // 第二次 reparent 不能重新读取 8 条 stream，否则意味着重复初始化订阅。
      hostKey.currentState!.moveChild();
      await tester.pump();
      expect(video.player.streamListenAccessCount, 5);

      // 反复切换外部 resize source，验证 activate 后仍只保留当前 listener；
      // 这里不等待 auto-hide timer，避免把生命周期测试绑定到动画时钟。
      resizing.value = true;
      await tester.pump();
      expect(find.byType(BackdropFilter, skipOffstage: false), findsOneWidget);
      resizing.value = false;
      await tester.pump();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(video.player.hasListeners, isFalse);
      final paddingCallsAfterDispose = video.subtitlePaddingCallCount;

      resizing.value = true;
      widgetEngine.state.value = MediaState.playing;
      video.player.emitPlaying(true);
      await tester.pump();
      expect(video.subtitlePaddingCallCount, paddingCallsAfterDispose);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('reparent 后替换 source 再卸载不会泄漏旧新订阅', (tester) async {
      final replacementVideo = FakeVideoControlsPort(
        player: FakePlayerControls(isPlayingNow: true),
      );
      final replacementEngine = FakeEngine();
      final resizing = ValueNotifier<bool>(false);
      final controlsKey = GlobalKey();
      final hostKey = GlobalKey<_ReparentHostState>();
      var activeVideo = video;
      var activeEngine = widgetEngine;
      addTearDown(replacementVideo.dispose);
      addTearDown(replacementEngine.dispose);
      addTearDown(resizing.dispose);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(
            width: 1280,
            height: 720,
            child: _ReparentHost(
              key: hostKey,
              childBuilder: () => PlayerVideoControls(
                key: controlsKey,
                video: activeVideo,
                engine: activeEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
                resizing: resizing,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      hostKey.currentState!.moveChild();
      await tester.pump();
      activeVideo = replacementVideo;
      activeEngine = replacementEngine;
      hostKey.currentState!.rebuildChild();
      await tester.pump();

      expect(controlsKey.currentState, isNotNull);
      expect(video.player.hasListeners, isFalse);
      expect(replacementVideo.player.hasListeners, isTrue);
      expect(replacementVideo.player.streamListenAccessCount, 5);
      // FakeEngine 自身有内部状态派生 listener；旧/new source 的解绑由
      // stream 事件隔离和卸载后的无更新断言共同覆盖。
      final paddingCallsBeforeDispose =
          replacementVideo.subtitlePaddingCallCount;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      expect(replacementVideo.player.hasListeners, isFalse);
      video.player.emitPosition(const Duration(milliseconds: 9000));
      replacementVideo.player.emitPosition(const Duration(milliseconds: 12000));
      widgetEngine.state.value = MediaState.idle;
      replacementEngine.state.value = MediaState.playing;
      resizing.value = true;
      await tester.pump();

      expect(
        replacementVideo.subtitlePaddingCallCount,
        paddingCallsBeforeDispose,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('卸载 PlayerVideoControls 后解绑全部生命周期监听器', (tester) async {
      final resizing = ValueNotifier<bool>(false);
      addTearDown(resizing.dispose);

      await pumpControls(
        tester,
        resizing: resizing,
        actions: const PlayerActions(),
      );
      expect(video.player.hasListeners, isTrue);
      final paddingCallsBeforeDispose = video.subtitlePaddingCallCount;

      // 先真正卸载 State，再驱动所有外部 source；dispose 后不应留下回调入口。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(video.player.hasListeners, isFalse);

      widgetEngine.state.value = MediaState.playing;
      resizing.value = true;
      video.player.emitPlaying(true);
      video.player.emitPosition(const Duration(milliseconds: 9000));
      await tester.pump();

      expect(video.subtitlePaddingCallCount, paddingCallsBeforeDispose);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('VideoState 未挂载时字幕同步被生命周期 guard 拦截', (tester) async {
      await pumpControls(tester, actions: const PlayerActions());
      final paddingCallsBeforeUnmount = video.subtitlePaddingCallCount;

      // 模拟 media_kit VideoState 已离开树但 controls State 尚未 dispose 的窗口。
      video.isMounted = false;
      video.player.emitPlaying(true);
      await tester.pump();
      expect(video.subtitlePaddingCallCount, paddingCallsBeforeUnmount);

      // source 恢复挂载后，通过真实 reparent 触发 activate，同步安全区应恢复。
      final controlsKey = GlobalKey();
      final hostKey = GlobalKey<_ReparentHostState>();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(
            width: 1280,
            height: 720,
            child: _ReparentHost(
              key: hostKey,
              childBuilder: () => PlayerVideoControls(
                key: controlsKey,
                video: video,
                engine: widgetEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      video.isMounted = true;
      hostKey.currentState!.moveChild();
      await tester.pump();
      expect(
        video.subtitlePaddingCallCount,
        greaterThan(paddingCallsBeforeUnmount),
      );
    });

    testWidgets('单击后卸载 PlayerVideoControls 会取消双击检测 timer', (tester) async {
      var toggleCount = 0;
      await pumpControls(
        tester,
        actions: PlayerActions(onToggleFullscreen: () => toggleCount++),
      );

      // 控件上方的手势区第一次点击会创建 400ms 双击检测 timer。
      await tester.tap(find.byType(GestureDetector).first);
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 401));

      expect(toggleCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('reparent(deactivate→activate)后 fullscreen 仍由 windowMode 驱动', (
      tester,
    ) async {
      final controlsKey = GlobalKey();
      final hostKey = GlobalKey<_ReparentHostState>();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: l10nDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SizedBox(
            width: 1280,
            height: 720,
            child: _ReparentHost(
              key: hostKey,
              childBuilder: () => PlayerVideoControls(
                key: controlsKey,
                video: video,
                engine: widgetEngine,
                actions: const PlayerActions(),
                currentFileName: currentFileName,
                windowMode: windowMode,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 进入全屏后 reparent(deactivate→activate):activate 路径恢复 mode
      // 监听,图标必须继续反映 mode 状态(C2 单一数据源)。
      windowMode.value = WindowMode.fullscreen;
      await tester.pump();
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);
      hostKey.currentState!.moveChild();
      await tester.pump();

      expect(controlsKey.currentState, isNotNull);
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);
    });

    testWidgets('替换 currentFileName 后只响应新 notifier', (tester) async {
      final oldFileName = currentFileName;
      await pumpControls(tester, actions: const PlayerActions());
      expect(find.text('movie.mp4'), findsOneWidget);

      final replacement = ValueNotifier<String>('replacement.mp4');
      currentFileName = replacement;
      await pumpControls(tester, actions: const PlayerActions());
      expect(find.text('replacement.mp4'), findsOneWidget);
      expect(find.text('movie.mp4'), findsNothing);

      // 旧源已从合并监听器解绑；更新它不应安排新帧，而不是仅仅保持当前标题。
      expect(tester.binding.hasScheduledFrame, isFalse);
      oldFileName.value = 'stale.mp4';
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump();
      expect(find.text('replacement.mp4'), findsOneWidget);
      expect(find.text('stale.mp4'), findsNothing);

      // 新源仍然有效，后续更新必须安排新帧并驱动标题更新。
      replacement.value = 'latest.mp4';
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(find.text('latest.mp4'), findsOneWidget);

      // 先卸载仍订阅 replacement 的控件树，再释放 notifier，避免
      // ListenableBuilder 在 dispose 时从已释放源移除监听器。
      await tester.pumpWidget(const SizedBox.shrink());
      replacement.dispose();
      currentFileName = oldFileName;
    });

    testWidgets('四个基础按钮只命中 PlayerActions', (tester) async {
      var playPauseCount = 0;
      var stopCount = 0;
      final seekBackValues = <int>[];
      final seekForwardValues = <int>[];
      final actions = PlayerActions(
        onPlayPause: () => playPauseCount++,
        onSeekBack: seekBackValues.add,
        onSeekForward: seekForwardValues.add,
        onStop: () => stopCount++,
      );

      await pumpControls(tester, actions: actions);

      await tester.tap(find.byIcon(Icons.replay_10));
      await tester.tap(find.byIcon(Icons.play_arrow));
      await tester.tap(find.byIcon(Icons.forward_30));
      await tester.tap(find.byIcon(Icons.stop));
      await tester.pump();

      expect(seekBackValues, [Tokens.skipShortMs]);
      expect(playPauseCount, 1);
      expect(seekForwardValues, [Tokens.skipLongMs]);
      expect(stopCount, 1);
      expect(widgetEngine.togglePlayPauseCallCount, 0);
      expect(widgetEngine.skipBackCallCount, 0);
      expect(widgetEngine.skipForwardCallCount, 0);
    });

    testWidgets('Space Left Right 与按钮复用同一动作入口', (tester) async {
      var playPauseCount = 0;
      final seekBackValues = <int>[];
      final seekForwardValues = <int>[];
      final actions = PlayerActions(
        onPlayPause: () => playPauseCount++,
        onSeekBack: seekBackValues.add,
        onSeekForward: seekForwardValues.add,
      );

      await pumpControls(tester, actions: actions);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);

      expect(playPauseCount, 1);
      expect(seekBackValues, [Tokens.skipShortMs]);
      expect(seekForwardValues, [Tokens.skipLongMs]);
      expect(widgetEngine.togglePlayPauseCallCount, 0);
      expect(widgetEngine.skipBackCallCount, 0);
      expect(widgetEngine.skipForwardCallCount, 0);
    });

    testWidgets('替换 PlayerActions 后 ControlBar 按钮只调用新回调', (tester) async {
      var oldPlayPauseCount = 0;
      final oldSeekBackValues = <int>[];
      final oldSeekForwardValues = <int>[];
      final oldActions = PlayerActions(
        onPlayPause: () => oldPlayPauseCount++,
        onSeekBack: oldSeekBackValues.add,
        onSeekForward: oldSeekForwardValues.add,
      );

      await pumpControls(tester, actions: oldActions);
      final originalState = tester.state(find.byType(PlayerVideoControls));

      var newPlayPauseCount = 0;
      final newSeekBackValues = <int>[];
      final newSeekForwardValues = <int>[];
      final newActions = PlayerActions(
        onPlayPause: () => newPlayPauseCount++,
        onSeekBack: newSeekBackValues.add,
        onSeekForward: newSeekForwardValues.add,
      );

      // 同一 slot 更新 widget，确保测试覆盖 didUpdateWidget 而不是重新挂载 State。
      await pumpControls(tester, actions: newActions);
      expect(
        tester.state(find.byType(PlayerVideoControls)),
        same(originalState),
      );

      await tester.tap(find.byIcon(Icons.replay_10));
      await tester.tap(find.byIcon(Icons.play_arrow));
      await tester.tap(find.byIcon(Icons.forward_30));
      await tester.pump();

      expect(oldPlayPauseCount, 0);
      expect(oldSeekBackValues, isEmpty);
      expect(oldSeekForwardValues, isEmpty);
      expect(newPlayPauseCount, 1);
      expect(newSeekBackValues, [Tokens.skipShortMs]);
      expect(newSeekForwardValues, [Tokens.skipLongMs]);
    });

    testWidgets('F 使用当前 route 端口切换 media_kit 全屏', (tester) async {
      var fullscreenSyncCount = 0;
      final actions = PlayerActions(
        onToggleFullscreen: () => fullscreenSyncCount++,
      );

      await pumpControls(tester, actions: actions);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);

      expect(fullscreenSyncCount, 1);
      expect(video.toggleFullscreenCallCount, 1);
      expect(video.exitFullscreenCallCount, 0);
    });

    testWidgets('ESC 只退出当前 fullscreen route 端口', (tester) async {
      // C2:全屏判定来自 windowMode — 先置 fullscreen 再触发 ESC。
      windowMode.value = WindowMode.fullscreen;
      var fullscreenSyncCount = 0;
      final actions = PlayerActions(
        onToggleFullscreen: () => fullscreenSyncCount++,
      );

      await pumpControls(tester, actions: actions);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);

      expect(fullscreenSyncCount, 1);
      expect(video.exitFullscreenCallCount, 1);
      expect(video.toggleFullscreenCallCount, 0);
    });

    testWidgets('全屏按钮图标跟随 windowMode(图标卡死回归)', (tester) async {
      await pumpControls(tester, actions: const PlayerActions());
      // 窗口态:enter 图标
      expect(find.byIcon(Icons.fullscreen), findsOneWidget);
      expect(find.byIcon(Icons.fullscreen_exit), findsNothing);

      // → fullscreen:立即切换为退出图标
      windowMode.value = WindowMode.fullscreen;
      await tester.pump();
      expect(find.byIcon(Icons.fullscreen_exit), findsOneWidget);

      // → windowed(模拟退出全屏):立即还原 enter 图标 — 不依赖 Video
      // 重建时序(旧路径退出后 refreshView 空实现 + 参数相等抑制重建,
      // 图标永不同步回,即用户报告的"按钮没有变回全屏按钮")。
      windowMode.value = WindowMode.windowed;
      await tester.pump();
      expect(find.byIcon(Icons.fullscreen), findsOneWidget);
      expect(find.byIcon(Icons.fullscreen_exit), findsNothing);
    });

    testWidgets('窗口态 ESC 不触发全屏 route 操作', (tester) async {
      var fullscreenSyncCount = 0;
      final actions = PlayerActions(
        onToggleFullscreen: () => fullscreenSyncCount++,
      );

      await pumpControls(tester, actions: actions);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);

      expect(fullscreenSyncCount, 0);
      expect(video.exitFullscreenCallCount, 0);
      expect(video.toggleFullscreenCallCount, 0);
    });

    group('全屏 route 音量键 (v0.0.12 U3)', () {
      tearDown(() => OsdService.I.hide());

      // 全屏 route 键盘拓扑: pumpControls 树只挂 PlayerVideoControls 自带
      // Focus — KeyboardHandler 在 builder 外不进 route, 窗口态 handler 的
      // 全局回退守卫又对"其他路由的主焦点"放行, ↑↓ 此前落 ignored 成死键
      // (与帮助面板 "↑ / ↓ 音量" 宣传不对称)。
      testWidgets('ArrowUp 音量 +5% 且 OSD 反馈百分比', (tester) async {
        widgetEngine.setVolume(0.5);
        windowMode.value = WindowMode.fullscreen;
        await pumpControls(tester, actions: const PlayerActions());

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);

        expect(widgetEngine.lastSetVolumeValue, closeTo(0.55, 1e-9));
        expect(
          OsdService.I.message.value?.text,
          '55%',
          reason: '全屏 route 音量键须有 OSD 反馈(与窗口态同文案)',
        );
        // OSD hold 定时器在测试体结束时校验 — 体内显式取消 (tearDown 太晚).
        OsdService.I.hide();
      });

      testWidgets('ArrowDown 音量 -5% 且 OSD 反馈百分比', (tester) async {
        widgetEngine.setVolume(0.5);
        windowMode.value = WindowMode.fullscreen;
        await pumpControls(tester, actions: const PlayerActions());

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);

        expect(widgetEngine.lastSetVolumeValue, closeTo(0.45, 1e-9));
        expect(
          OsdService.I.message.value?.text,
          '45%',
          reason: '全屏 route 音量键须有 OSD 反馈(与窗口态同文案)',
        );
        OsdService.I.hide();
      });
    });

    group('长按方向键连发 seek (v0.0.12 V3 KeyRepeat)', () {
      tearDown(() => OsdService.I.hide());

      // 现状:controls 门禁 `event is! KeyDownEvent` 把 OS KeyRepeat 一并丢弃,
      // 长按 ←/→ 只 seek 一次,与桌面播放器惯例(按住方向键连续 seek)相悖。
      // 本组照 U6 菜单门禁先例(T-261009-fiw-01)锁定目标契约:仅 seek 键放行
      // KeyRepeat;音量 ↑↓/Space 等维持单击,按住重复不叠加(保守取舍)。
      testWidgets('长按 → KeyDown + 2×KeyRepeat 触发 3 次前进 seek', (tester) async {
        final seekForwardValues = <int>[];
        final actions = PlayerActions(onSeekForward: seekForwardValues.add);

        await pumpControls(tester, actions: actions);
        // 长按 →:KeyDown 之后 OS 以 KeyRepeatEvent 连发。
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);

        expect(seekForwardValues, [
          Tokens.skipLongMs,
          Tokens.skipLongMs,
          Tokens.skipLongMs,
        ], reason: '长按连发 seek 是桌面播放器惯例(U6 菜单同款门禁先例)');
      });

      testWidgets('长按 ← KeyDown + 2×KeyRepeat 触发 3 次后退 seek', (tester) async {
        final seekBackValues = <int>[];
        final actions = PlayerActions(onSeekBack: seekBackValues.add);

        await pumpControls(tester, actions: actions);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);

        expect(seekBackValues, [
          Tokens.skipShortMs,
          Tokens.skipShortMs,
          Tokens.skipShortMs,
        ], reason: '长按连发 seek 是桌面播放器惯例(U6 菜单同款门禁先例)');
      });

      testWidgets('音量键维持单击:KeyRepeat 不叠加音量变化(保守取舍)', (tester) async {
        widgetEngine.setVolume(0.5);
        await pumpControls(tester, actions: const PlayerActions());

        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);

        // 初始 setVolume(0.5) 计 1 次,KeyDown 经 adjustVolumeByKeyboard 再
        // 计 1 次;两次 KeyRepeat 必须在门禁吞掉,不产生第 3 次调用。
        expect(
          widgetEngine.setVolumeCallCount,
          2,
          reason: '音量键仅 KeyDown 触达,连发不叠加音量变化',
        );
        OsdService.I.hide();
      });

      testWidgets('Space 连发不叠加播放/暂停(激活键防连发)', (tester) async {
        var playPauseCount = 0;
        final actions = PlayerActions(onPlayPause: () => playPauseCount++);

        await pumpControls(tester, actions: actions);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.space);

        expect(playPauseCount, 1, reason: '按住 Space 不得连发播放/暂停');
      });
    });

    testWidgets('auto-hide 后 resize 保持控件隐藏且不暴露活跃语义', (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      final resizing = ValueNotifier<bool>(false);
      final playingPort = FakePlayerControls(isPlayingNow: true);
      final playingVideo = FakeVideoControlsPort(player: playingPort);
      addTearDown(resizing.dispose);
      addTearDown(playingVideo.dispose);

      try {
        await pumpControls(
          tester,
          controlsPort: playingVideo,
          resizing: resizing,
          actions: const PlayerActions(),
        );

        final visibilityFinder = find.byKey(
          const Key('player-controls-visibility'),
        );
        final initialVisibilityElement = tester.element(visibilityFinder);

        // 先完成 playing 状态的自动隐藏，建立 resize 开始前的真实 UI 状态。
        await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed));
        await tester.pump(
          const Duration(milliseconds: Tokens.durationControlsFade + 1),
        );
        expect(tester.widget<Visibility>(visibilityFinder).visible, isFalse);
        expect(find.bySemanticsLabel('Play'), findsNothing);

        // resize 只能冻结隐藏策略和改变绘制状态，不能重挂载控制栏可见性节点，
        // 也不能让视觉上隐藏的按钮重新进入活跃 semantics 遍历。
        resizing.value = true;
        await tester.pump();
        await tester.pump(
          const Duration(milliseconds: Tokens.durationControlsFade + 1),
        );
        expect(tester.widget<Visibility>(visibilityFinder).visible, isFalse);
        expect(
          tester.element(visibilityFinder),
          same(initialVisibilityElement),
        );
        expect(find.bySemanticsLabel('Play'), findsNothing);

        resizing.value = false;
        await tester.pump();
        expect(tester.widget<Visibility>(visibilityFinder).visible, isFalse);
        expect(
          tester.element(visibilityFinder),
          same(initialVisibilityElement),
        );
        expect(find.bySemanticsLabel('Play'), findsNothing);
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets('resize 期间与隐藏期 suppress 控制栏语义 settle 后恢复（AXTree 洪流回归）', (
      tester,
    ) async {
      // 契约 (v0.0.9 回退后): 恒定 ExcludeSemantics 会触发引擎 AXTree
      // "根节点缺失"型 CHECK 失败 (debug 构建致命, 启动闪退) — 仅条件化
      // 排除 resize/隐藏两态。settle 后语义恢复。
      // 验证用 SemanticsOwner.rootSemanticsNode 遍历 assembled 树。
      final semanticsHandle = tester.ensureSemantics();
      final resizing = ValueNotifier<bool>(false);
      addTearDown(resizing.dispose);

      Set<String> assembledSemanticsLabels() {
        // 测试渲染树的 semantics 由 binding 的 pipelineOwner 持有（rootPipelineOwner
        // 在 widget test 中是另一棵 owner 子树，rootSemanticsNode 为空）。
        // pipelineOwner 虽已 deprecated，但仍是 test 渲染树语义组装的正确 owner。
        // ignore: deprecated_member_use
        final owner = tester.binding.pipelineOwner.semanticsOwner;
        final root = owner?.rootSemanticsNode;
        final labels = <String>{};
        void visit(SemanticsNode node) {
          if (node.label.isNotEmpty) labels.add(node.label);
          node.visitChildren((SemanticsNode child) {
            visit(child);
            return true;
          });
        }

        if (root != null) visit(root);
        return labels;
      }

      try {
        await pumpControls(
          tester,
          resizing: resizing,
          actions: const PlayerActions(),
        );

        // 基线：非 playing 控制栏永显，'Play' 在 assembled 语义树中。
        expect(assembledSemanticsLabels(), contains('Play'));

        // resize 上升沿：控制栏子树语义从 assembled 树丢弃。
        resizing.value = true;
        await tester.pump();
        expect(assembledSemanticsLabels(), isNot(contains('Play')));

        // settle：翻回 excluding=false，控制栏语义恢复。
        resizing.value = false;
        await tester.pump();
        expect(assembledSemanticsLabels(), contains('Play'));
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets('暂停发生在自动淡出中仍恢复控制栏与 backdrop filter', (tester) async {
      final playingPort = FakePlayerControls(isPlayingNow: true);
      final playingVideo = FakeVideoControlsPort(player: playingPort);
      addTearDown(playingVideo.dispose);

      await pumpControls(
        tester,
        controlsPort: playingVideo,
        actions: const PlayerActions(),
      );

      final visibilityFinder = find.byKey(
        const Key('player-controls-visibility'),
      );
      final backdropFinder = find.byType(BackdropFilter, skipOffstage: false);
      expect(backdropFinder, findsOneWidget);
      final initialElement = tester.element(backdropFinder);

      // 先让 hide timer 到期；timer 回调只启动 reverse，再推进半个淡出
      // 周期以确认暂停发生在动画中段，而不是动画完成后。
      await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed));
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade ~/ 2),
      );
      expect(tester.widget<Visibility>(visibilityFinder).visible, isTrue);
      // opacity 仍高于 0.01 阈值，中段淡出不会提前关闭背景采样。
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);

      // 暂停必须反转尚未结束的 reverse animation，不能让其随后进入
      // dismissed 并隐藏控件。
      playingPort.emitPlaying(false);
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );

      expect(tester.widget<Visibility>(visibilityFinder).visible, isTrue);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);
      expect(tester.element(backdropFinder), same(initialElement));
    });

    testWidgets('auto-hide 淡出停用保留的控制栏 backdrop filter', (tester) async {
      final playingPort = FakePlayerControls(isPlayingNow: true);
      final playingVideo = FakeVideoControlsPort(player: playingPort);
      addTearDown(playingVideo.dispose);

      await pumpControls(
        tester,
        controlsPort: playingVideo,
        actions: const PlayerActions(),
      );

      // 控制栏淡出期间必须及早停止背景采样，但不能替换 Windows AX
      // 依赖的滤镜祖先链。
      final backdropFinder = find.byType(BackdropFilter, skipOffstage: false);
      expect(backdropFinder, findsOneWidget);
      final initialElement = tester.element(backdropFinder);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);

      await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed));
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );

      expect(backdropFinder, findsOneWidget);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isFalse);
      expect(tester.element(backdropFinder), same(initialElement));

      // FakePlayerControls 的 broadcast stream 异步投递；第一帧先让
      // PlayerControlsState → AutoHideController.show() 进入可见态。此时淡入
      // 动画尚未跨过 ControlBar 的 0.01 blur 阈值，滤镜必须仍保持关闭。
      playingPort.emitPlaying(false);
      await tester.pump();

      final visibilityFinder = find.byKey(
        const Key('player-controls-visibility'),
      );
      expect(tester.widget<Visibility>(visibilityFinder).visible, isTrue);
      expect(backdropFinder, findsOneWidget);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isFalse);
      expect(tester.element(backdropFinder), same(initialElement));

      // 先消费 forward() 调度的首个零 elapsed ticker frame；否则下一次带时长的
      // pump 可能只用于建立动画起点，尚未推进 opacity。
      await tester.pump();

      // 推进 show() 的淡入动画；opacity 跨过阈值后才恢复实时背景采样。
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );

      expect(backdropFinder, findsOneWidget);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);
      expect(tester.element(backdropFinder), same(initialElement));
    });

    testWidgets('resize 会话期间控制栏 backdrop filter 恒定且元素稳定', (tester) async {
      final resizing = ValueNotifier<bool>(false);
      addTearDown(resizing.dispose);
      // 使用非 idle 的 engine，锁定正常媒体态下的视觉恒定契约。
      widgetEngine.play();

      await pumpControls(
        tester,
        resizing: resizing,
        actions: const PlayerActions(),
      );

      final controlBarFinder = find.byType(ControlBar);
      final backdropFinder = find.descendant(
        of: controlBarFinder,
        matching: find.byType(BackdropFilter),
      );
      expect(backdropFinder, findsOneWidget);
      final initialElement = tester.element(backdropFinder);
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);

      // 视觉恒定：进入 resize 不得关闭实时采样或替换 Element。
      resizing.value = true;
      await tester.pump();
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);
      expect(tester.element(backdropFinder), same(initialElement));

      // 退出 resize 同样无状态翻转 — 玻璃质感拖动全程零跳变。
      resizing.value = false;
      await tester.pump();
      expect(tester.widget<BackdropFilter>(backdropFinder).enabled, isTrue);
      expect(tester.element(backdropFinder), same(initialElement));
    });

    testWidgets('playing stream 驱动自动隐藏且暂停后恢复常显', (tester) async {
      final playingPort = FakePlayerControls(isPlayingNow: true);
      final playingVideo = FakeVideoControlsPort(player: playingPort);
      addTearDown(playingVideo.dispose);

      await pumpControls(
        tester,
        controlsPort: playingVideo,
        actions: const PlayerActions(),
      );

      Visibility controlsVisibility() => tester.widget<Visibility>(
        find.byKey(const Key('player-controls-visibility')),
      );

      expect(controlsVisibility().visible, isTrue);
      await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed));
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );
      expect(controlsVisibility().visible, isFalse);

      playingPort.emitPlaying(false);
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: Tokens.durationControlsFade + 1),
      );
      expect(controlsVisibility().visible, isTrue);

      await tester.pump(const Duration(seconds: Tokens.hideDelayWindowed + 1));
      expect(controlsVisibility().visible, isTrue);
    });
  });
}
