/// AppSettingsService 编排测试 (v0.0.6 Phase 4).
///
/// FakeEngine + 真 AppSettingsStore (mock SharedPreferences) — 回放/
/// 防抖写回/开关/flush 全链路. 防抖窗口注入零值, 事件循环下一轮即落盘.
library;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/kernel/window_bridge/port/native_window.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_native_window.dart';
import '../../helpers/window_service_test_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // Store/Service 走 KernelLogger — 测试环境显式初始化 (项目惯例).
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late VideoProcessingService videoProcessing;
  late WindowService windowService;
  late FakeNativeWindow native;
  late AppSettingsService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = FakeEngine();
    videoProcessing = VideoProcessingService(engine);
    native = FakeNativeWindow();
    windowService = makeTestWindowService(nativeWindow: native);
    // 陷阱 R5 绑定前提（INVENTORY §3.3）：真实现未绑定时 setContentProtection
    // 恒 failed 且不触底层——内容保护 apply/重放断言需已绑定语义（init 即
    // 绑定，几何恢复走 mock persistence，零真实 FFI；与 window_service_test
    // 范式一致）。
    await windowService.init();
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
  AppSettingsService buildService({WindowService? windowService}) {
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

    test('setSubtitleDelayMs 同步会话内镜像接收方 — 音频延迟与启动回放不触发', () async {
      final mirrored = <int>[];
      final hooked = AppSettingsService(
        engine: engine,
        videoProcessing: videoProcessing,
        store: AppSettingsStore(),
        onSubtitleDelayChanged: mirrored.add,
        engineWriteDebounce: Duration.zero,
        videoWriteDebounce: Duration.zero,
      );
      addTearDown(hooked.dispose);
      // 先写入非零持久值：启动回放它时不镜像，会话内偏好保持 0，
      // 换片恢复才会跳过并交给引擎自身的 file-scoped 重放。
      service.setSubtitleDelayMs(650);
      await Future<void>.delayed(Duration.zero);
      await hooked.initialize();
      expect(mirrored, isEmpty, reason: '启动回放不镜像');

      hooked.setAudioDelayMs(120);
      hooked.setSubtitleDelayMs(450);
      expect(mirrored, [450], reason: '只有字幕延迟写通道镜像新值');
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
        native.contentProtectionOutcome = outcome;
        // 翻转当前请求态驱动 apply — 保证每次都调桥.
        service.setContentProtection(!service.contentProtection.value);
        await Future<void>.delayed(Duration.zero);

        expect(
          service.contentProtectionOutcome.value,
          outcome,
          reason: 'outcome notifier 必须等于 facade 真实返回值 ($outcome)',
        );
      }
      // contentProtectionCallCount 计数面 → FakeNativeWindow 同名计数等价
      // 承接（真实现每次调用恰转发一次绑定端口——INVENTORY §2.3 #19）。
      expect(native.contentProtectionCallCount, 3);
    });

    test('OFF 方向 apply — 清除也走桥并记录注入 outcome (failed 可观察)', () async {
      await service.initialize();

      service.setContentProtection(true);
      await Future<void>.delayed(Duration.zero);
      native.contentProtectionOutcome = ContentProtectionOutcome.failed;
      service.setContentProtection(false);
      await Future<void>.delayed(Duration.zero);

      // lastContentProtectionValue 末值记录（真实现无对应观察位）→
      // FakeNativeWindow.contentProtectionValue 等价承接（末次请求态）。
      expect(native.contentProtectionValue, isFalse);
      expect(service.contentProtection.value, isFalse); // 请求态同步
      expect(
        service.contentProtectionOutcome.value,
        ContentProtectionOutcome.failed,
      );
    });

    test('重放 agreement — 持久化 true 时 initialize 后桥被调且记录真实结果', () async {
      final replayNative = FakeNativeWindow();
      // 三态注入经装配旋钮参数（装配时恒覆盖实例现值——注入语义的唯一入口；
      // 测试中段的状态翻转才直改实例字段）。
      final replayWindow = makeTestWindowService(
        nativeWindow: replayNative,
        contentProtectionOutcome: ContentProtectionOutcome.degraded,
      );
      // 装配默认 mock persistence 会重置 mock 存储（setMockInitialValues 幂等
      // 覆盖）——设置种子必须落在装配之后，否则回放读到空存储。
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsContentProtection': true,
      });
      // 陷阱 R5：桥断言需已绑定语义——init 即绑定（未绑定时桥恒 failed 且
      // 计数恒 0，断言退化为空证）。
      await replayWindow.init();
      final replayService = buildService(windowService: replayWindow);
      addTearDown(replayService.dispose);

      await replayService.initialize();
      await Future<void>.delayed(Duration.zero);

      expect(replayService.contentProtection.value, isTrue); // 回放读值
      expect(replayNative.contentProtectionCallCount, 1);
      expect(
        replayService.contentProtectionOutcome.value,
        ContentProtectionOutcome.degraded,
        reason:
            'agreement backstop: 注入 degraded → notifier degraded'
            '(非 fullEffect 请求回声)',
      );
    });

    test('重放跳过 — 持久化 false 时桥零调用 (省启动 FFI)', () async {
      final replayNative = FakeNativeWindow();
      final replayWindow = makeTestWindowService(nativeWindow: replayNative);
      // 装配默认 mock persistence 会重置 mock 存储——设置种子必须落在装配
      // 之后（同「重放 agreement」注记）。
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsContentProtection': false,
      });
      // 同上绑定前提——「桥零调用」证明要求绑定后仍未被触碰（非未绑定态
      // 的恒 0 空证）。
      await replayWindow.init();
      final replayService = buildService(windowService: replayWindow);
      addTearDown(replayService.dispose);

      await replayService.initialize();

      expect(replayService.contentProtection.value, isFalse);
      expect(replayNative.contentProtectionCallCount, 0);
    });

    test('null bridge — 翻 notifier + 落盘, 不调桥不宣称 (outcome 不动)', () async {
      // 存在但未注入 — 证明不走任何桥；bindNative:false = 显式未绑定装配
      // （假体在绑定外，未注入则设置服务无从触达任何桥）。
      final bareNative = FakeNativeWindow();
      final bareWindow = makeTestWindowService(
        bindNative: false,
        nativeWindow: bareNative,
      );
      final bareService = buildService(); // windowService: null (测试退路)
      addTearDown(bareService.dispose);
      // bareWindow 在位但未注入——陷阱 R5 未绑定语义观察：supported 门恒
      // false（真实现未绑定保守真值），佐证「不走任何桥」的装配前提。
      expect(bareWindow.isContentProtectionSupported, isFalse);

      await bareService.initialize();

      bareService.setContentProtection(true);
      await Future<void>.delayed(Duration.zero);

      expect(bareService.contentProtection.value, isTrue); // 请求态照常
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settingsContentProtection'), isTrue); // 照常落盘
      expect(bareNative.contentProtectionCallCount, 0); // 无桥调用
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
    test('关窗保存音量、静音、延迟和视频，重复调用与释放后均安全', () async {
      await service.initialize();
      engine.setVolume(0.65);
      engine.setMute(true);
      service.setAudioDelayMs(120);
      service.setSubtitleDelayMs(-80);
      videoProcessing.updateContrast(0.75);

      await Future.wait([service.flushForExit(), service.flushForExit()]);

      final data = await service.store.load();
      expect(data.volume, 0.65);
      expect(data.isMuted, isTrue);
      expect(data.audioDelayMs, 120);
      expect(data.subtitleDelayMs, -80);
      expect(data.video.contrast, 0.75);
      expect(service.pendingVolume, isNull);
      expect(service.pendingVideo, isNull);
      service.dispose();
      await expectLater(service.flushForExit(), completes);
    });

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

  group('flushForExit 写失败告警', () {
    /// 告警文案是否出现在捕获到的控制台输出里。
    bool hasSaveWarning(List<String> lines) => lines.any(
      (line) => line.contains('some preferences could not be saved'),
    );

    /// 以恒拒写的平台存储装配服务（回放读到的全是默认值）。
    AppSettingsService failingService() {
      final failing = AppSettingsService(
        engine: engine,
        videoProcessing: videoProcessing,
        store: AppSettingsStore(preferences: _FailingPreferences()),
        engineWriteDebounce: Duration.zero,
        videoWriteDebounce: Duration.zero,
      );
      addTearDown(failing.dispose);
      return failing;
    }

    test('存储层重试后仍写失败 → 记一条「some preferences could not be saved」告警', () async {
      final lines = _captureDebugPrint();
      final failing = failingService();
      await failing.initialize();
      failing.setResumeEnabled(false);

      await failing.flushForExit();

      expect(hasSaveWarning(lines), isTrue);
    });

    test('存储层全部写成功 → 不记这条告警', () async {
      final lines = _captureDebugPrint();

      await service.initialize();
      service.setResumeEnabled(false);
      await service.flushForExit();

      expect(hasSaveWarning(lines), isFalse);
    });
  });
}

/// 捕获 debugPrint 输出 —— 诊断单例的日志经控制台 sink 调用顶层 debugPrint
/// （test/diagnostics/kernel_logger_test.dart 的 `captureDebugPrint` 同款）。
List<String> _captureDebugPrint() {
  final lines = <String>[];
  final original = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) => lines.add(message ?? '');
  addTearDown(() => debugPrint = original);
  return lines;
}

/// 平台存储恒拒写 —— 令存储层 `flushForExit` 重试一次后如实返回 false。
class _FailingPreferences extends Fake implements SharedPreferences {
  @override
  Future<bool> setBool(String key, bool value) async => false;

  @override
  Object? get(String key) => null;
}
