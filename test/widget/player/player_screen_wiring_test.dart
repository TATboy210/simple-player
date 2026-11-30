/// PlayerScreen 控制层装配回归测试 (v0.0.6 清理轮).
///
/// 锁死"单一装配入口"契约: 生产 `_buildControls` 与测试 seam 必须给出
/// **完全一致**的 PlayerVideoControls 接线。回归背景: 曾存在双路径分叉,
/// 生产经顶层 helper 装配漏传 settingsServices, 导致"记住播放位置"的
/// 面板门控在实机上失效(数据层不记录但面板仍显示旧断点)。
///
/// O10 退出重绘保险丝用例（08-02）挂靠本文件——边沿语义经注入调度 seam
/// 直接驱动（不依赖真帧调度），接线面经 debugOnBuild 差分断言
/// （PlayerScreen 级重建只由 State.setState 触发；AnimatedBuilder 的 mode
/// 重建发生在其内部 element，不计入 debugOnBuild）。
library;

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
import 'package:simple_player_flutter/ui/player/exit_repaint_fuse.dart';
import 'package:simple_player_flutter/ui/player/player_screen.dart';
import 'package:simple_player_flutter/ui/playlist/playlist_panel.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_player_controls.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/window_service_test_kit.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late FakePlayerControls playerPort;
  late FakeVideoControlsPort videoPort;
  late VideoProcessingService videoProcessing;
  late AppSettingsService settings;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = FakeEngine();
    playerPort = FakePlayerControls();
    videoPort = FakeVideoControlsPort(player: playerPort);
    videoProcessing = VideoProcessingService(engine);
    settings = AppSettingsService(
      engine: engine,
      videoProcessing: videoProcessing,
      store: AppSettingsStore(),
    );
  });

  tearDown(() {
    settings.dispose();
    videoProcessing.dispose();
    engine.dispose();
  });

  Future<WindowService> pumpScreen(
    WidgetTester tester, {
    void Function()? debugOnBuild,
  }) async {
    final coordinator = PlaylistCoordinator(
      engine: engine,
      resumeEnabled: settings.resumeEnabled,
    );
    addTearDown(coordinator.dispose);
    final controller = PlaybackController(engine: engine);
    addTearDown(controller.dispose);
    final windowService = makeTestWindowService();
    addTearDown(windowService.dispose);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PlayerScreen(
          engine: engine,
          controller: controller,
          playlistCoordinator: coordinator,
          settingsServices: SettingsServicesBundle(
            videoProcessing: videoProcessing,
            settings: settings,
          ),
          windowService: windowService,
          videoSurfaceBuilder: () => const SizedBox.expand(),
          testVideoControls: videoPort,
          debugOnBuild: debugOnBuild,
        ),
      ),
    );
    await tester.pump();
    return windowService;
  }

  testWidgets('装配单一入口 — settingsServices 贯通到 PlaylistPanel', (tester) async {
    await pumpScreen(tester);

    // 空置态: 面板挂载 (playlistCoordinator 非空), 其 resumeEnabled 必须来自
    // settingsServices.settings.resumeEnabled — null 即生产接线断裂.
    final panel = tester.widget<PlaylistPanel>(find.byType(PlaylistPanel));
    expect(panel.resumeEnabled, same(settings.resumeEnabled));
  });

  group('ExitRepaintFuse 边沿语义（注入调度 seam 驱动 post-frame）', () {
    late ValueNotifier<WindowMode> mode;
    late List<VoidCallback> scheduled;
    late ExitRepaintFuse fuse;
    int nudges = 0;
    int fires = 0;

    setUp(() {
      mode = ValueNotifier(WindowMode.windowed);
      scheduled = <VoidCallback>[];
      nudges = 0;
      fires = 0;
      fuse = ExitRepaintFuse(
        mode: mode,
        nudge: () => nudges++,
        onFire: () => fires++,
        schedulePostFrame: (cb) => scheduled.add(cb),
      );
    });

    tearDown(() => fuse.dispose());

    void drainPending() {
      while (scheduled.isNotEmpty) {
        scheduled.removeAt(0)();
      }
    }

    test('fullscreen → windowed 边沿：恰一次挂起 nudge，驱动后 nudge/onFire 各一次', () {
      mode.value = WindowMode.fullscreen; // 进入边沿（基线 windowed）— 零触发
      drainPending();
      expect(nudges, 0);
      expect(fires, 0);

      mode.value = WindowMode.windowed; // 退出边沿 — 恰一次挂起
      expect(scheduled, hasLength(1));
      drainPending();
      expect(nudges, 1);
      expect(fires, 1);
    });

    test('windowed → fullscreen 零触发', () {
      mode.value = WindowMode.fullscreen;
      drainPending();
      expect(nudges, 0);
      expect(fires, 0);
      expect(scheduled, isEmpty);
    });

    test('windowed↔maximized 零触发（最大化往返不属退出边沿）', () {
      mode.value = WindowMode.maximized;
      drainPending();
      mode.value = WindowMode.windowed;
      drainPending();
      expect(nudges, 0);
      expect(fires, 0);
      expect(scheduled, isEmpty);
    });

    test('快速双过渡 ≤1 挂起 nudge — 挂起期内不重复排队', () {
      mode.value = WindowMode.fullscreen;
      drainPending();
      mode.value = WindowMode.windowed; // 退出边沿 — 排 1 个
      mode.value = WindowMode.fullscreen; // 再进入边沿 — 不排队
      mode.value = WindowMode.windowed; // 挂起期内的退出边沿 — 去重不排队
      expect(scheduled, hasLength(1));
      drainPending();
      expect(nudges, 1);
      expect(fires, 1);
    });

    test('dispose 后零触发 — 摘 listener 且挂起回调作废', () {
      mode.value = WindowMode.fullscreen;
      drainPending();
      mode.value = WindowMode.windowed; // 挂起排队
      expect(scheduled, hasLength(1));
      fuse.dispose();
      drainPending(); // addPostFrameCallback 不可取消 — 回调体内 disposed 旗标拦截
      expect(nudges, 0);
      expect(fires, 0);
      mode.value = WindowMode.fullscreen; // listener 已摘 — 后续边沿零调度
      mode.value = WindowMode.windowed;
      expect(scheduled, isEmpty);
    });
  });

  testWidgets('O10 保险丝接线 — 退出边沿触发恰一次 PlayerScreen 级强制重绘 passe', (tester) async {
    var builds = 0;
    final windowService = await pumpScreen(
      tester,
      debugOnBuild: () => builds++,
    );
    await tester.pump(); // 首帧 settle

    windowService.mode.value = WindowMode.fullscreen;
    await tester.pump();
    await tester.pump(); // 进入边沿零触发 — 无 nudge 驱动的重建
    final buildsAfterEnter = builds;

    windowService.mode.value = WindowMode.windowed;
    await tester.pump(); // 退出边沿帧 — post-frame 调度 nudge（setState 排下一帧）
    await tester.pump(); // nudge 驱动的重绘 passe
    expect(builds - buildsAfterEnter, 1);
  });

  testWidgets('O10 保险丝接线 — windowed↔maximized 往返零触发', (tester) async {
    var builds = 0;
    final windowService = await pumpScreen(
      tester,
      debugOnBuild: () => builds++,
    );
    await tester.pump();

    windowService.mode.value = WindowMode.maximized;
    await tester.pump();
    await tester.pump();
    windowService.mode.value = WindowMode.windowed;
    await tester.pump();
    await tester.pump();
    expect(builds, lessThanOrEqualTo(2)); // 仅有挂载期基线重建，无 nudge 驱动重建
  });
}
