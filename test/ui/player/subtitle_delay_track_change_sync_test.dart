/// 字幕延迟换片同步回归 (v0.0.14 SET-04)。
///
/// 字幕延迟有两条写入路径：快捷键 `[` `]`（[subtitleDelayAdjuster]，同时
/// 记录会话内轨道偏好）与音频面板的 SpinControl（只写 [AppSettingsService]，
/// 由它把新值同步给会话内轨道偏好）。
/// 换片时 [PlaybackController] 经轨道表首帧调用
/// [TrackPreferenceService.restoreAfterOpen]，会用会话内偏好覆盖引擎延迟。
/// 任一路径改值后换片，引擎生效值都必须等于设置服务的权威值。
///
/// 全链路走真实代码：快捷键经 [buildPlayerKeyboardActions] 分发真实按键，
/// 面板经 [AudioSettingsContent] 的真实 SpinControl，换片经
/// [PlaybackController.openAndPlay] 加轨道表首帧；引擎用 FakeEngine。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/playback_controller.dart';
import 'package:simple_player_flutter/kernel/services/track_preference_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/audio_settings_content.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_keyboard_actions.dart';
import 'package:simple_player_flutter/ui/player/player_screen.dart';
import 'package:simple_player_flutter/ui/player/player_screen_actions.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;
import '../../helpers/window_service_test_kit.dart' show makeTestWindowService;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // AppSettingsService → KernelLogger（项目惯例）。
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late VideoProcessingService videoProcessing;
  late AppSettingsService settings;
  late TrackPreferenceService trackPreference;
  late PlaybackController controller;
  late WindowService windowService;
  late PlayerScreen screen;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = FakeEngine();
    videoProcessing = VideoProcessingService(engine);
    // 生产组合根（PlayerServices）同样给控制器挂会话内轨道偏好服务，并把
    // 它作为设置写通道的会话内镜像接收方。
    trackPreference = TrackPreferenceService(engine);
    settings = AppSettingsService(
      engine: engine,
      videoProcessing: videoProcessing,
      store: AppSettingsStore(),
      onSubtitleDelayChanged: trackPreference.recordSubtitleDelay,
    );
    controller = PlaybackController(
      engine: engine,
      trackPreferenceService: trackPreference,
    );
    windowService = makeTestWindowService();
    // 快捷键回调只读取 screen 的 controller 与 settingsServices，无需挂载。
    screen = PlayerScreen(
      engine: engine,
      controller: controller,
      windowService: windowService,
      videoSurfaceBuilder: () => const SizedBox.shrink(),
      settingsServices: SettingsServicesBundle(settings: settings),
    );
  });

  tearDown(() {
    controller.dispose();
    windowService.dispose();
    settings.dispose();
    videoProcessing.dispose();
    engine.dispose();
  });

  /// 挂载「键盘处理器包住音频面板」— 两条写入路径同时可达。
  Future<void> pumpSubject(WidgetTester tester) async {
    await settings.initialize();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => buildPlayerKeyboardActions(
            engine: engine,
            controller: controller,
            actions: const PlayerActions(),
            onAdjustSubtitleDelay: subtitleDelayAdjuster(screen),
            customBindings: const {},
            isFullscreen: false,
            context: context,
            child: Material(child: AudioSettingsContent(settings: settings)),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// 换片 — 真实装载路径加轨道表首帧；目录探测是真实 I/O，经 runAsync 放行。
  Future<void> changeTrack(WidgetTester tester, String path) async {
    await tester.runAsync(() async {
      expect(await controller.openAndPlay(path), true);
      engine.emitTrackTableChange();
      await pumpEventQueue();
    });
    await tester.pump();
  }

  /// 面板字幕延迟行的左箭头（第二行 SpinControl）。
  Finder subtitleDecrease() => find
      .descendant(
        of: find.byType(AudioSettingsContent),
        matching: find.byIcon(Icons.chevron_left),
      )
      .last;

  testWidgets('快捷键调过字幕延迟后，面板写入的新值在换片后仍是引擎生效值', (tester) async {
    await pumpSubject(tester);
    await changeTrack(tester, 'C:/test/first.mp4');

    // 快捷键 `]`：+500 ms，同时把 500 记进会话内轨道偏好。
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await tester.pump();
    expect(settings.subtitleDelayMs, 500);
    expect(engine.subtitleDelay, 500);
    expect(trackPreference.current.subtitleDelay, 500);

    // 面板把字幕延迟改成 450 ms — 用户可见的权威值与引擎值一致。
    await tester.tap(subtitleDecrease());
    await tester.pump();
    expect(settings.subtitleDelayMs, 450);
    expect(engine.subtitleDelay, 450);

    await changeTrack(tester, 'C:/test/second.mp4');

    // 换片后引擎生效值必须仍是面板写入的值，而不是更早的快捷键值。
    expect(
      engine.subtitleDelay,
      settings.subtitleDelayMs,
      reason: '换片后引擎字幕延迟与设置权威值不一致',
    );
  });

  testWidgets('只用面板改过的字幕延迟在换片后保持不变（排除范围）', (tester) async {
    await pumpSubject(tester);
    await changeTrack(tester, 'C:/test/first.mp4');

    await tester.tap(subtitleDecrease());
    await tester.pump();
    expect(settings.subtitleDelayMs, -50);
    expect(engine.subtitleDelay, -50);

    await changeTrack(tester, 'C:/test/second.mp4');

    expect(engine.subtitleDelay, settings.subtitleDelayMs);
  });

  testWidgets('快捷键调过字幕延迟后在面板复位，换片后仍是 0', (tester) async {
    await pumpSubject(tester);
    await changeTrack(tester, 'C:/test/first.mp4');

    await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await tester.pump();
    expect(trackPreference.current.subtitleDelay, 500);

    await tester.tap(
      find.byWidgetPredicate((w) => w is GlassButton && w.tooltip == '重置字幕延迟'),
    );
    await tester.pump();
    expect(settings.subtitleDelayMs, 0);
    expect(engine.subtitleDelay, 0);

    await changeTrack(tester, 'C:/test/second.mp4');

    expect(engine.subtitleDelay, 0, reason: '换片后不得回放更早的快捷键值');
    expect(engine.subtitleDelay, settings.subtitleDelayMs);
  });
}
