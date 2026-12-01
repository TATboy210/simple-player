/// PlayerServices unit tests — pure Dart, no mdk.dll dependency.
///
/// Tests the DI container construction and dispose lifecycle.
library;

import 'dart:async';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/clock.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/engine/models/audio_track_info.dart';
import 'package:simple_player_flutter/kernel/player_services.dart';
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

    group('closing listener wiring (v0.0.6.2)', () {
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
