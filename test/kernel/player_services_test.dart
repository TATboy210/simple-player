/// PlayerServices unit tests — pure Dart, no mdk.dll dependency.
///
/// Tests the DI container construction and dispose lifecycle.
library;

import 'dart:async';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/clock.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/engine/models/audio_track_info.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/player_services.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';

import '../helpers/fake_engine.dart';
import '../helpers/window_service_test_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  group('PlayerServices', () {
    group('construction', () {
      test('windowService is assigned from constructor', () {
        // Arrange
        final windowService = makeTestWindowService();
        final services = PlayerServices(windowService: windowService);

        // Assert
        expect(services.windowService, same(windowService));
        windowService.dispose();
      });
    });

    group('dispose', () {
      test(
        'dispose before init is safe and does not dispose borrowed window',
        () {
          // Arrange
          final windowService = makeTestWindowService();
          final services = PlayerServices(windowService: windowService);

          // Act and assert
          expect(() => services.dispose(), returnsNormally);
          expect(() => windowService.mode.value, returnsNormally);
          windowService.dispose();
        },
      );

      test(
        'owns one bridge and detaches it before fake engine disposal',
        () async {
          // Arrange
          final windowService = makeTestWindowService();
          final engine = FakeEngine();
          final reporter = _reporter();
          final services = PlayerServices(
            windowService: windowService,
            testingDependencies: PlayerServicesDependencies(
              engineFactory: () => engine,
              reporter: reporter,
            ),
          );
          await services.init();

          // Act
          final opened = await services.controller.openAndPlay('');
          services.dispose();

          // Assert
          expect(opened, isFalse);
          expect(reporter.queuedReports, hasLength(1));
          expect(() => engine.lastError.value = null, returnsNormally);
          expect(() => services.dispose(), returnsNormally);
          windowService.dispose();
        },
      );
    });

    group('subtitle / track-preference wiring', () {
      // 生产接线回归: PlayerServices 曾构造 PlaybackController 时漏传
      // subtitleService / trackPreferenceService, 外挂字幕自动检测与轨道
      // 偏好恢复在生产里是空操作. 以 FakeEngine (不依赖 libmpv) 证明接线后
      // 两条链路真实生效.
      late Directory mediaDir;
      late WindowService windowService;
      late FakeEngine engine;
      late PlayerServices services;

      setUp(() async {
        mediaDir = await Directory.systemTemp.createTemp('ps_wiring_');
        windowService = makeTestWindowService();
        engine = FakeEngine();
        services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: () => engine,
            reporter: _reporter(),
          ),
        );
        await services.init();
      });

      tearDown(() async {
        services.dispose();
        windowService.dispose();
        if (await mediaDir.exists()) await mediaDir.delete(recursive: true);
      });

      test('controller 持有字幕服务与轨道偏好服务', () {
        expect(services.controller.subtitleService, isNotNull);
        expect(services.controller.trackPreferenceService, isNotNull);
      });

      test('openAndPlay 后同名外挂字幕被检测并加载', () async {
        final media = File('${mediaDir.path}/movie.mp4')..createSync();
        File('${mediaDir.path}/movie.srt').createSync();
        File('${mediaDir.path}/other.srt').createSync();

        expect(await services.controller.openAndPlay(media.path), isTrue);
        // 字幕检测是 unawaited 的异步目录扫描 — 泵事件队列直至落地.
        await pumpEventQueue();

        expect(engine.setExternalSubtitleCallCount, 1);
        expect(engine.lastExternalSubtitlePath, endsWith('movie.srt'));
      });

      test('已记录的音轨偏好在轨道表就绪后被恢复', () async {
        final media = File('${mediaDir.path}/movie.mp4')..createSync();
        engine.configureMedia(
          durationMs: 60000,
          audioTracks: const [
            AudioTrackInfo(index: 0, language: 'en'),
            AudioTrackInfo(index: 1, language: 'zh'),
          ],
        );
        // UI 层经 controller.trackPreferenceService 记录用户选择.
        services.controller.trackPreferenceService?.recordAudioTrack(1);

        expect(await services.controller.openAndPlay(media.path), isTrue);
        engine.emitTrackTableChange();
        await pumpEventQueue();

        expect(engine.switchAudioTrackCallCount, 1);
        expect(engine.lastSwitchAudioTrack, 1);
      });

      test('设置写通道改过的字幕延迟在换片后仍是引擎生效值', () async {
        final media = File('${mediaDir.path}/movie.mp4')..createSync();
        engine.configureMedia(durationMs: 60000);
        // 快捷键 `]` 的两次写入：持久化通道 + 会话内轨道偏好（+500 ms）。
        services.settings.setSubtitleDelayMs(500);
        services.controller.trackPreferenceService?.recordSubtitleDelay(500);
        expect(await services.controller.openAndPlay(media.path), isTrue);
        engine.emitTrackTableChange();
        await pumpEventQueue();
        expect(engine.subtitleDelay, 500);

        // 音频面板只经设置写通道改值，不触碰会话内轨道偏好。
        services.settings.setSubtitleDelayMs(450);
        expect(engine.subtitleDelay, 450);

        // 换片 — 轨道表首帧触发会话内偏好恢复。
        expect(await services.controller.openAndPlay(media.path), isTrue);
        engine.emitTrackTableChange();
        await pumpEventQueue();

        expect(
          engine.subtitleDelay,
          services.settings.subtitleDelayMs,
          reason: '换片后引擎字幕延迟被更早的快捷键值覆盖',
        );
      });
    });

    group('readiness face (F7 attach 前命令门禁)', () {
      test('init 前 isReady=false 且 whenReady 不完成; init 后 true 且幂等完成', () async {
        final windowService = makeTestWindowService();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: FakeEngine.new,
            reporter: _reporter(),
          ),
        );

        expect(services.isReady, isFalse);
        var firstGate = false;
        var secondGate = false;
        final first = services.whenReady.then((_) => firstGate = true);
        final second = services.whenReady.then((_) => secondGate = true);
        expect(firstGate, isFalse, reason: 'init 前 whenReady 不得完成');

        await services.init();
        await first;
        await second;
        expect(firstGate, isTrue);
        expect(secondGate, isTrue, reason: '重复调用同一完成态 (幂等)');
        expect(services.isReady, isTrue);

        services.dispose();
        windowService.dispose();
      });

      test('init 失败 — whenReady 以错误完成 (排队方优雅退出), isReady 保持 false', () async {
        final windowService = makeTestWindowService();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: () => throw StateError('boom'),
            reporter: _reporter(),
          ),
        );

        final initDone = services.init();
        await expectLater(initDone, throwsA(isA<StateError>()));
        await expectLater(services.whenReady, throwsA(isA<StateError>()));
        expect(services.isReady, isFalse);

        windowService.dispose();
      });

      test('readinessBarrier 缝 — 挂起就绪置位, 释放后 init 完成', () async {
        final windowService = makeTestWindowService();
        final gate = Completer<void>();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: FakeEngine.new,
            reporter: _reporter(),
            readinessBarrier: gate.future,
          ),
        );

        final initFuture = services.init();
        expect(services.isReady, isFalse, reason: 'barrier 未释放 → 就绪置位挂起');
        gate.complete();
        await initFuture;
        expect(services.isReady, isTrue);

        services.dispose();
        windowService.dispose();
      });
    });

    group('F8 设置初始化 ∥ attachVideo 并行化 (join-before-coordinator)', () {
      test('事件序 — 设置初始化启动先于 attachVideo 完成 (重叠), coordinator 晚于二者完成', () async {
        final events = <String>[];
        final attachGate = Completer<void>();
        final settingsGate = Completer<void>();
        final windowService = makeTestWindowService();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: FakeEngine.new,
            reporter: _reporter(),
            attachVideoStep: () async {
              events.add('attach-start');
              await attachGate.future;
              events.add('attach-done');
            },
            settingsFactory: (engine, videoProcessing) => _FakeSettingsService(
              engine: engine,
              videoProcessing: videoProcessing,
              events: events,
              initGate: settingsGate,
              // 模拟持久值非默认 — join 后 coordinator 读到的须是持久值.
              persistedResumeEnabled: false,
            ),
          ),
        );

        final initFuture = services.init();
        // 泵至两段启动事件就位 (fake 双方同步启动段, 数轮微任务即落地).
        for (var i = 0; i < 10 && events.length < 2; i++) {
          await pumpEventQueue();
        }
        expect(events, <String>[
          'settings-init-start',
          'attach-start',
        ], reason: '设置初始化构造后立即启动 (不在此 await), 先于 attach 步在途');

        // attach 先完成 — settings 初始化仍在途 → 并行重叠发生.
        attachGate.complete();
        await pumpEventQueue();
        expect(
          events,
          containsAllInOrder(<String>['settings-init-start', 'attach-done']),
          reason: 'settings 启动时点早于 attachVideo 完成时点 (重叠发生)',
        );
        expect(services.isReady, isFalse);
        expect(
          windowService.closingListeners,
          isEmpty,
          reason: 'join 未完成 → coordinator 未构造 (closing-listener 未注册)',
        );

        // settings 后完成 → join → controller/coordinator 构造 → 就绪.
        settingsGate.complete();
        await initFuture;
        expect(
          events,
          containsAllInOrder(<String>['attach-done', 'settings-init-done']),
          reason: '保序: join 于 attachVideo 完成之后',
        );
        expect(
          windowService.closingListeners,
          hasLength(1),
          reason: 'coordinator 构造晚于 attachVideo 完成与设置初始化完成 (注册观察位)',
        );
        expect(services.isReady, isTrue);
        expect(
          services.settings.resumeEnabled.value,
          isFalse,
          reason: 'resumeEnabled 时序契约: coordinator 构造前设置初始化已完成 (持久值非默认)',
        );

        services.dispose();
        windowService.dispose();
      });

      test('设置初始化失败 — 仍走统一回滚路径 rethrow, 行为与串行版一致', () async {
        final windowService = makeTestWindowService();
        final engine = FakeEngine();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: () => engine,
            reporter: _reporter(),
            settingsFactory: (engine, videoProcessing) => _FakeSettingsService(
              engine: engine,
              videoProcessing: videoProcessing,
              failure: StateError('settings boom'),
            ),
          ),
        );

        await expectLater(services.init(), throwsA(isA<StateError>()));
        await expectLater(services.whenReady, throwsA(isA<StateError>()));
        expect(services.isReady, isFalse);
        expect(windowService.closingListeners, isEmpty, reason: '失败路径零注册');
        // 统一回滚实证 — 引擎已随回滚销毁 (对已释放 notifier 置值即抛).
        expect(
          () => engine.textureId.value = 1,
          throwsA(anything),
          reason: 'init 失败后引擎随统一回滚路径释放',
        );

        windowService.dispose();
      });

      test('双失败注入 — attach 失败上抛后在途设置初始化滞后失败零 unhandled async error', () async {
        // W2 容纳面: catch 路径 rethrow 前对在途设置初始化挂日志型容纳 —
        // 无容纳时下方 completeError 无监听者 → unhandled async error →
        // test 框架判红; 本用例全绿即为「零 unhandled」断言.
        final events = <String>[];
        final settingsGate = Completer<void>();
        final windowService = makeTestWindowService();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: FakeEngine.new,
            reporter: _reporter(),
            attachVideoStep: () async => throw StateError('attach boom'),
            settingsFactory: (engine, videoProcessing) => _FakeSettingsService(
              engine: engine,
              videoProcessing: videoProcessing,
              events: events,
              initGate: settingsGate,
            ),
          ),
        );

        await expectLater(services.init(), throwsA(isA<StateError>()));
        expect(events, <String>['settings-init-start'], reason: '设置初始化已启动且仍在途');
        expect(services.isReady, isFalse);

        // 释放在途设置初始化 → 滞后失败 — 容纳链消化, 零 unhandled.
        settingsGate.completeError(StateError('settings boom'));
        await pumpEventQueue();
        await pumpEventQueue();
        expect(windowService.closingListeners, isEmpty, reason: '失败路径零注册');
        windowService.dispose();
      });

      test('attachVideo 失败 — 失败照常上抛, join 语义不吞设置初始化成功结果', () async {
        final windowService = makeTestWindowService();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: FakeEngine.new,
            reporter: _reporter(),
            attachVideoStep: () async => throw StateError('attach boom'),
            settingsFactory: (engine, videoProcessing) => _FakeSettingsService(
              engine: engine,
              videoProcessing: videoProcessing,
            ),
          ),
        );

        await expectLater(services.init(), throwsA(isA<StateError>()));
        expect(services.isReady, isFalse);
        expect(windowService.closingListeners, isEmpty);
        windowService.dispose();
      });
    });

    group('closing listener wiring (v0.0.6.2)', () {
      test('关窗监听完成前保存未到防抖时限的画面和倍速末值', () async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final window = makeTestWindowService();
        final engine = FakeEngine();
        final services = PlayerServices(
          windowService: window,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: () => engine,
            reporter: _reporter(),
          ),
        );
        addTearDown(window.dispose);
        addTearDown(services.dispose);
        await services.init();
        services.videoProcessing.updateBrightness(0.2);
        services.videoProcessing.updateBrightness(-0.45);
        engine.setPlaybackRate(1.5);

        await window.closingListeners.single();

        final restored = await AppSettingsStore().load();
        expect(restored.video.brightness, -0.45);
        expect(restored.playbackRate, 1.5);
        expect(services.settings.videoTimer?.isActive, isNot(true));
        expect(services.settings.rateTimer?.isActive, isNot(true));
      });

      test('init 注册 flushForExit 到关窗链; 触发即落盘不抛', () async {
        final windowService = makeTestWindowService();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: () => FakeEngine(),
            reporter: _reporter(),
          ),
        );
        await services.init();

        // init 后关窗链上恰好一个监听 (flushForExit) — 注册表观察位快照
        // （R4 陷阱 R3 承接：真实现注册表私有，经 @visibleForTesting
        // closingListeners 观察位断言，行为语义与旧假体等价）。
        expect(windowService.closingListeners, hasLength(1));

        // 触发监听 = 关窗链第 2.5 步 — 完成即落盘, 不抛.
        await expectLater(windowService.closingListeners.single(), completes);

        services.dispose();
        windowService.dispose();
      });

      test('dispose 先摘除关窗监听再销毁 coordinator', () async {
        final windowService = makeTestWindowService();
        final services = PlayerServices(
          windowService: windowService,
          testingDependencies: PlayerServicesDependencies(
            engineFactory: () => FakeEngine(),
            reporter: _reporter(),
          ),
        );
        await services.init();
        final listener = windowService.closingListeners.single;

        services.dispose();

        // 摘除被调用且注册表归零（removeClosingListenerCallCount 计数面 →
        // 长度 1→0 转移等价承接）；再次手动触发监听 → coordinator 已销毁
        // → no-op 不抛.
        expect(windowService.closingListeners, isEmpty);
        await expectLater(listener(), completes);
        windowService.dispose();
      });
    });
  });
}

/// Builds a reporter suitable for service lifecycle tests.
ErrorReporterImpl _reporter() {
  var sequence = 0;
  return ErrorReporterImpl.forTesting(
    clock: FakeClock(DateTime.utc(2026, 8, 28)),
    eventIdGenerator: () => 'service-${++sequence}',
    currentMediaPath: () => null,
  );
}

/// F8 测试台 — fake 设置服务 (真实服务子类, 仅覆写 initialize).
///
/// 覆写 initialize 带事件记录 + 可控延迟/失败钩子; store 给默认构造
/// (覆写后 store.load 永不触达, 不读 shared_preferences)。
class _FakeSettingsService extends AppSettingsService {
  _FakeSettingsService({
    required super.engine,
    required super.videoProcessing,
    this.events,
    this.initGate,
    this.failure,
    this.persistedResumeEnabled = true,
  }) : super(store: AppSettingsStore());

  /// 共享事件日志 — 与 fake attachVideo 步共记一条时序 (containsAllInOrder 断言).
  final List<String>? events;

  /// initialize 可控延迟钩子 — 非 null 时等待 gate 完成再续跑 (构造并行窗口).
  final Completer<void>? initGate;

  /// 非 null 时 initialize 以该错误失败 (gate 释放后 / 无 gate 即刻).
  final Object? failure;

  /// 模拟持久值 — false 以证明 join 后 coordinator 读到持久值 (时序契约).
  final bool persistedResumeEnabled;

  @override
  Future<void> initialize() async {
    events?.add('settings-init-start');
    final gate = initGate;
    if (gate != null) await gate.future;
    final failure = this.failure;
    if (failure != null) throw failure;
    resumeEnabled.value = persistedResumeEnabled;
    events?.add('settings-init-done');
  }
}
