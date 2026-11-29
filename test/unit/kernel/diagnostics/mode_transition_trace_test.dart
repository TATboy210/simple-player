import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/mode_transition_trace.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/mode_controller.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_mode.dart';

import '../../../helpers/fake_kernel_logger.dart';

/// ModeTransitionTrace 单元测试 — G6 五时刻偏移 + ~15 帧闭窗逐帧序列。
///
/// 时刻戳经 `monotonicNow` 注入确定性时钟、帧样本经
/// `recordSamplesForTesting` seam 注入（不依赖真实帧调度）；墙钟兜底用
/// 注入的收窄上限 + fakeAsync 驱动。schema 字段名锁见各用例（改动须
/// 同步 mode_transition_trace.dart 头注）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  /// 构造 15 帧有界样本（第 15 帧触发帧数收窗），末帧超 30fps 预算。
  List<ModeTransitionFrameSample> fifteenFrames({int heavyIndex = 14}) => [
    for (var i = 0; i < 15; i++)
      ModeTransitionFrameSample(
        index: i,
        buildUs: 1000,
        rasterUs: 8000,
        totalSpanUs: i == heavyIndex ? 80000 : 12000,
      ),
  ];

  group('ModeTransitionTrace 五时刻偏移 + 逐帧序列', () {
    test('fullscreen-enter：intent 为 0 参考的偏移 + 15 帧闭窗 + jank30 标记', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final trace = ModeTransitionTrace(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
      );

      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      nowUs = 300;
      trace.onMoment(ModeController.momentUiSwap, WindowMode.fullscreen);
      nowUs = 700;
      trace.onMoment(ModeController.momentSuppress, WindowMode.fullscreen);
      nowUs = 1100;
      trace.onMoment(ModeController.momentSnap, WindowMode.fullscreen);
      trace.recordSamplesForTesting(fifteenFrames());

      expect(sink.records, hasLength(1));
      final (level, message, context) = sink.records.single;
      expect(level, LogLevel.debug);
      expect(message, 'mode_transition_trace');
      expect(context!['schemaVersion'], 1);
      expect(context['sessionKind'], 'fullscreen-enter');
      // 五时刻偏移（µs，intent 为 0 参考点）— 逐字字段锁。
      expect(context['intentToUiSwapUs'], 300);
      expect(context['uiSwapToSuppressUs'], 400);
      expect(context['uiSwapToSnapUs'], 800);
      expect(context['uiSwapToCalibrateUs'], isNull); // 进全屏无校准时刻
      // 逐帧序列（闭窗顺序，index 0 起）+ jank30 统计。
      final frames = context['frameSequence']! as List<dynamic>;
      expect(frames, hasLength(15));
      expect(frames.first['index'], 0);
      expect(frames.first['buildUs'], 1000);
      expect(frames.first['rasterUs'], 8000);
      expect(frames.first['totalSpanUs'], 12000);
      expect(frames.first['jank30'], isFalse);
      expect(frames.last['index'], 14);
      expect(frames.last['totalSpanUs'], 80000);
      expect(frames.last['jank30'], isTrue); // > 33333 预算
      expect(context['jank30Count'], 1);
      expect(context['sampleCount'], 15);
    });

    test('fullscreen-exit：uiSwap 开启（intent 缺失 → intentToUiSwapUs null）+ calibrate 偏移', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final trace = ModeTransitionTrace(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
      );

      trace.onMoment(ModeController.momentUiSwap, WindowMode.windowed);
      nowUs = 500;
      trace.onMoment(ModeController.momentSnap, WindowMode.windowed);
      nowUs = 900;
      trace.onMoment(ModeController.momentSuppress, WindowMode.windowed);
      nowUs = 1400;
      trace.onMoment(ModeController.momentCalibrate, WindowMode.maximized);
      trace.recordSamplesForTesting(fifteenFrames());

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      // suppress 在场 → 裁决为 fullscreen-exit（与 restore 同形消歧）。
      expect(context!['sessionKind'], 'fullscreen-exit');
      expect(context['intentToUiSwapUs'], isNull); // intent 仅进全屏会话存在
      expect(context['uiSwapToSuppressUs'], 900);
      expect(context['uiSwapToSnapUs'], 500);
      expect(context['uiSwapToCalibrateUs'], 1400);
    });

    test('restore：uiSwap→windowed 开启且无 suppress 时刻 — 会话类 restore', () {
      final sink = RecordingLogSink();
      final trace = ModeTransitionTrace(logger: KernelLoggerImpl(sink));

      trace.onMoment(ModeController.momentUiSwap, WindowMode.windowed);
      trace.onMoment(ModeController.momentSnap, WindowMode.windowed);
      trace.recordSamplesForTesting(fifteenFrames());

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      expect(context!['sessionKind'], 'restore');
      expect(context['uiSwapToSuppressUs'], isNull);
    });

    test('maximize：uiSwap→maximized 开启 — 会话类 maximize', () {
      final sink = RecordingLogSink();
      final trace = ModeTransitionTrace(logger: KernelLoggerImpl(sink));

      trace.onMoment(ModeController.momentUiSwap, WindowMode.maximized);
      trace.onMoment(ModeController.momentSnap, WindowMode.maximized);
      trace.recordSamplesForTesting(fifteenFrames());

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      expect(context!['sessionKind'], 'maximize');
    });

    test('无会话时刻忽略 — 残留兜底 suppress（无 intent/uiSwap 归属）不开启会话', () {
      final sink = RecordingLogSink();
      final trace = ModeTransitionTrace(logger: KernelLoggerImpl(sink));

      trace.onMoment(ModeController.momentSuppress, WindowMode.windowed);
      trace.onMoment(ModeController.momentSnap, WindowMode.windowed);
      trace.onMoment(ModeController.momentCalibrate, WindowMode.windowed);

      expect(sink.records, isEmpty);
    });
  });

  group('ModeTransitionTrace 闭窗边界', () {
    test('帧数上限收窗 — 恰 15 帧触发单条输出，后续样本被忽略', () {
      final sink = RecordingLogSink();
      final trace = ModeTransitionTrace(logger: KernelLoggerImpl(sink));

      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      trace.recordSamplesForTesting(fifteenFrames());
      trace.recordSamplesForTesting(fifteenFrames()); // 会话已收窗 — 忽略

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      expect(context!['sampleCount'], 15);
    });

    test('墙钟兜底收窗 — 引擎零帧时上限先到即收窗（fakeAsync 驱动）', () {
      fakeAsync((async) {
        final sink = RecordingLogSink();
        final trace = ModeTransitionTrace(
          logger: KernelLoggerImpl(sink),
          wallClockCap: const Duration(milliseconds: 50),
          // 注入 fakeAsync 原生 Timer — 默认 root-zone 调度不入 FakeAsync
          // 账本（生产零悬挂不变量），单测用注入换回可 elapse 的假钟。
          scheduleWallClockCap: (duration, callback) =>
              Timer(duration, callback),
        );

        trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
        async.elapse(const Duration(milliseconds: 60)); // 兜底 Timer 触发

        expect(sink.records, hasLength(1));
        final (_, _, context) = sink.records.single;
        expect(context!['sessionKind'], 'fullscreen-enter');
        expect(context['sampleCount'], 0);
        expect((context['frameSequence']! as List<dynamic>), isEmpty);
        trace.dispose();
      });
    });

    test('dispose 后零记录 — 注入样本与时刻通知全忽略，重复 dispose 幂等', () {
      final sink = RecordingLogSink();
      final trace = ModeTransitionTrace(logger: KernelLoggerImpl(sink));

      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      trace.dispose();
      trace.dispose(); // 幂等
      trace.recordSamplesForTesting(fifteenFrames());
      trace.onMoment(ModeController.momentUiSwap, WindowMode.fullscreen);

      expect(sink.records, isEmpty);
    });
  });

  group('ModeTransitionTrace Release 门（enabled=false 注入）', () {
    test('通知忽略 + 零挂载零输出 — 时刻不开启会话、无墙钟 Timer', () {
      fakeAsync((async) {
        final sink = RecordingLogSink();
        final trace = ModeTransitionTrace(
          logger: KernelLoggerImpl(sink),
          enabled: false,
        );

        trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
        trace.recordSamplesForTesting(fifteenFrames());
        async.elapse(const Duration(seconds: 2)); // 若误挂兜底 Timer 会在此暴露

        expect(sink.records, isEmpty);
        trace.dispose();
      });
    });
  });
}
