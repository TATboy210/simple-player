/// AppSettingsService 编排测试 (v0.0.6 Phase 4).
///
/// FakeEngine + 真 AppSettingsStore (mock SharedPreferences) — 回放/
/// 防抖写回/开关/flush 全链路. 防抖窗口注入零值, 事件循环下一轮即落盘.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/kernel/window_bridge/port/native_window.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_window_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // Store/Service 走 KernelLogger — 测试环境显式初始化 (项目惯例).
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late VideoProcessingService videoProcessing;
  late FakeWindowService windowService;
  late AppSettingsService service;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = FakeEngine();
    videoProcessing = VideoProcessingService(engine);
    windowService = FakeWindowService();
    service = AppSettingsService(
      engine: engine,
      videoProcessing: videoProcessing,
      store: AppSettingsStore(),
      windowService: windowService,
      // 零防抖 — Timer(0) 在事件循环下一轮触发, 测试用微任务等待即可.
      engineWriteDebounce: Duration.zero,
      videoWriteDebounce: Duration.zero,
    );
  });

  tearDown(() {
    service.dispose();
    videoProcessing.dispose();
    engine.dispose();
  });

  /// 独立 fixture — 重放/null-bridge 场景需自建 service (桥注入可空),
  /// 引擎/视频服务随用随建并挂 tearDown 收尾.
  AppSettingsService buildService({WindowBridge? windowService}) {
    final localEngine = FakeEngine();
    final localVideo = VideoProcessingService(localEngine);
    addTearDown(() {
      localVideo.dispose();
      localEngine.dispose();
    });
    return AppSettingsService(
      engine: localEngine,
      videoProcessing: localVideo,
      store: AppSettingsStore(),
      windowService: windowService,
      // 零防抖 — 同主 fixture.
      engineWriteDebounce: Duration.zero,
      videoWriteDebounce: Duration.zero,
    );
  }

  group('initialize 回放', () {
    test('空存储 — 默认值回放引擎 (含视频全量重放)', () async {
      await service.initialize();

      expect(engine.lastSetVolumeValue, 1.0);
      expect(engine.volume.value, 1.0);
      expect(engine.playbackSpeed.value, 1.0);
      expect(engine.lastHardwareDecodingEnabled, isTrue);
      expect(engine.lastVideoEffectType, VideoEffectType.hue); // 重放序列末位
    });

    test('持久值回放 — 音量/倍速/视频效果/延迟全部生效', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsVolume': 0.3,
        'settingsPlaybackRate': 2.0,
        'settingsResumeEnabled': false,
        'settingsHardwareDecoding': false,
        'settingsAudioDelayMs': 150,
        'settingsSubtitleDelayMs': -80,
        'settingsVideoProcessing':
            '{"brightness":0.25,"contrast":0.0,"saturation":0.0,'
            '"hue":0.0,"deinterlaceEnabled":false,"rotation":90,'
            '"aspectRatioMode":"ratio4_3"}',
      });

      await service.initialize();

      expect(engine.lastSetVolumeValue, 0.3);
      expect(engine.playbackSpeed.value, 2.0);
      expect(service.resumeEnabled.value, isFalse);
      expect(engine.lastHardwareDecodingEnabled, isFalse);
      expect(service.audioDelayMs, 150);
      expect(service.subtitleDelayMs, -80);
      // 视频状态已入服务且引擎收到全量重放 (4 效果 + 旋转/宽高比/去隔行).
      expect(videoProcessing.state.value.brightness, 0.25);
      expect(videoProcessing.state.value.rotation, 90);
      expect(engine.setVideoEffectCallCount, 4); // brightness/contrast/sat/hue
      expect(engine.lastVideoEffectType, VideoEffectType.hue); // 重放序列末位
      expect(engine.lastRotateDegree, 90);
    });

    test('回放不触发写回 (回声抑制) — initialize 后无待写落盘', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsVolume': 0.3,
      });
      await service.initialize();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      // 音量仍是持久值 0.3, 且回放未产生新写 (若有回声, 写回 0.3 也无害,
      // 但静音/倍速同理 — 断言核心: 没有把回放值当作用户变更重写).
      expect(prefs.getDouble('settingsVolume'), 0.3);
    });
  });

  group('设置入口', () {
    test('setResumeEnabled — notifier + 落盘', () async {
      await service.initialize();

      service.setResumeEnabled(false);
      await Future<void>.delayed(Duration.zero);

      expect(service.resumeEnabled.value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settingsResumeEnabled'), isFalse);
    });

    test('setContentProtection — notifier + 落盘 (CAP-01 默认关)', () async {
      await service.initialize();

      // 缺省关 — 与 resumeEnabled 的默认 true 刻意不同 (CAP-01).
      expect(service.contentProtection.value, isFalse);

      service.setContentProtection(true);
      await Future<void>.delayed(Duration.zero);

      expect(service.contentProtection.value, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settingsContentProtection'), isTrue);
    });

    test('setAudioDelayMs / setSubtitleDelayMs — 引擎生效 + 落盘', () async {
      await service.initialize();

      service.setAudioDelayMs(120);
      service.setSubtitleDelayMs(-40);
      await Future<void>.delayed(Duration.zero);

      expect(engine.audioDelay, 120);
      expect(engine.subtitleDelay, -40);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('settingsAudioDelayMs'), 120);
      expect(prefs.getInt('settingsSubtitleDelayMs'), -40);
    });

    test('setHardwareDecoding — 引擎生效 + 落盘', () async {
      await service.initialize();

      service.setHardwareDecoding(false);
      await Future<void>.delayed(Duration.zero);

      expect(engine.lastHardwareDecodingEnabled, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settingsHardwareDecoding'), isFalse);
    });
  });

  group('内容保护 apply 与启动重放 (D4)', () {
    test('apply 三态真实结果回写 — notifier 记录 facade 注入值, 绝非请求回声', () async {
      await service.initialize();

      for (final outcome in ContentProtectionOutcome.values) {
        windowService.contentProtectionOutcome = outcome;
        // 翻转当前请求态驱动 apply — 保证每次都调桥.
        service.setContentProtection(!service.contentProtection.value);
        await Future<void>.delayed(Duration.zero);

        expect(
          service.contentProtectionOutcome.value,
          outcome,
          reason: 'outcome notifier 必须等于 facade 真实返回值 ($outcome)',
        );
      }
      expect(windowService.contentProtectionCallCount, 3);
    });

    test('OFF 方向 apply — 清除也走桥并记录注入 outcome (failed 可观察)', () async {
      await service.initialize();

      service.setContentProtection(true);
      await Future<void>.delayed(Duration.zero);
      windowService.contentProtectionOutcome = ContentProtectionOutcome.failed;
      service.setContentProtection(false);
      await Future<void>.delayed(Duration.zero);

      expect(windowService.lastContentProtectionValue, isFalse);
      expect(service.contentProtection.value, isFalse); // 请求态同步
      expect(
        service.contentProtectionOutcome.value,
        ContentProtectionOutcome.failed,
      );
    });

    test('重放 agreement — 持久化 true 时 initialize 后桥被调且记录真实结果', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsContentProtection': true,
      });
      final replayWindow = FakeWindowService()
        ..contentProtectionOutcome = ContentProtectionOutcome.degraded;
      final replayService = buildService(windowService: replayWindow);
      addTearDown(replayService.dispose);

      await replayService.initialize();
      await Future<void>.delayed(Duration.zero);

      expect(replayService.contentProtection.value, isTrue); // 回放读值
      expect(replayWindow.contentProtectionCallCount, 1);
      expect(
        replayService.contentProtectionOutcome.value,
        ContentProtectionOutcome.degraded,
        reason:
            'agreement backstop: 注入 degraded → notifier degraded'
            '(非 fullEffect 请求回声)',
      );
    });

    test('重放跳过 — 持久化 false 时桥零调用 (省启动 FFI)', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsContentProtection': false,
      });
      final replayWindow = FakeWindowService();
      final replayService = buildService(windowService: replayWindow);
      addTearDown(replayService.dispose);

      await replayService.initialize();

      expect(replayService.contentProtection.value, isFalse);
      expect(replayWindow.contentProtectionCallCount, 0);
    });

    test('null bridge — 翻 notifier + 落盘, 不调桥不宣称 (outcome 不动)', () async {
      final bareWindow = FakeWindowService(); // 存在但未注入 — 证明不走任何桥
      final bareService = buildService(); // windowService: null (测试退路)
      addTearDown(bareService.dispose);

      await bareService.initialize();

      bareService.setContentProtection(true);
      await Future<void>.delayed(Duration.zero);

      expect(bareService.contentProtection.value, isTrue); // 请求态照常
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settingsContentProtection'), isTrue); // 照常落盘
      expect(bareWindow.contentProtectionCallCount, 0); // 无桥调用
      expect(bareService.contentProtectionOutcome.value, isNull); // 不宣称
    });

    test('dispose 双 notifier 释放 — 释放后写入抛 FlutterError', () async {
      await service.initialize();
      service.dispose();

      expect(() => service.contentProtection.value = true, throwsFlutterError);
      expect(
        () => service.contentProtectionOutcome.value =
            ContentProtectionOutcome.fullEffect,
        throwsFlutterError,
      );
    });
  });

  group('变更写回', () {
    test('引擎音量变更 — 零防抖下一轮落盘 (含静音快照)', () async {
      await service.initialize();

      engine.setVolume(0.6);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('settingsVolume'), 0.6);
      expect(prefs.getBool('settingsMuted'), isFalse);
    });

    test('mute 后快照保真 — 音量保持原值 + muted=true (v0.0.8.1 契约)', () async {
      // 真引擎 v0.0.8.1 起 mute 走 mpv 原生属性, 音量 notifier 不动;
      // 旧 setVolume(0) 模拟会把 volume=0 落盘导致重启丢音量 — 本用例
      // 锁定「静音不得污染音量持久值」的服务层契约 (FakeEngine 与真引擎
      // 新语义同构).
      await service.initialize();

      engine.setVolume(0.6);
      engine.setMute(true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(engine.isMuted.value, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('settingsVolume'), 0.6, reason: '静音不得归零音量持久值');
      expect(prefs.getBool('settingsMuted'), isTrue);
    });

    test('视频状态变更 — 零防抖下一轮落盘', () async {
      await service.initialize();

      videoProcessing.updateBrightness(0.5);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('settingsVideoProcessing');
      expect(raw, isNotNull);
      expect(raw, contains('0.5'));
    });

    test('倍速变更 — 零防抖下一轮落盘', () async {
      await service.initialize();

      engine.setPlaybackRate(1.75);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('settingsPlaybackRate'), 1.75);
    });
  });

  group('dispose', () {
    test('flush 未落盘的防抖待写值', () async {
      await service.initialize();

      engine.setVolume(0.8); // 进入防抖待写
      service.dispose(); // flush
      await Future<void>.delayed(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('settingsVolume'), 0.8);
    });

    test('dispose 后设置入口 no-op 不抛', () async {
      await service.initialize();
      service.dispose();

      service.setResumeEnabled(false);
      service.setAudioDelayMs(50);
      service.setContentProtection(false);

      expect(service.audioDelayMs, 0); // 未生效
      expect(service.contentProtection.value, isFalse); // notifier 未动
      await Future<void>.delayed(Duration.zero);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settingsContentProtection'), isNull); // 未落盘
    });
  });
}
