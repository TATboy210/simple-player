import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show Size;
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
      expect(context!['schemaVersion'], 2); // v2（Phase 8 几何共采样增补）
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

    test(
      'snap 开启退出会话（F15 后退出族首时刻）— originMoment=snap + sessionKind 收窗消歧不变',
      () {
        final sink = RecordingLogSink();
        var nowUs = 0;
        final trace = ModeTransitionTrace(
          logger: KernelLoggerImpl(sink),
          monotonicNow: () => Duration(microseconds: nowUs),
        );

        // F15 退出序首时刻 = snap（isFullScreen=false 的 ~124ms 阻塞之后），
        // 无 intent/uiSwap 前置。
        trace.onMoment(ModeController.momentSnap, WindowMode.windowed);
        nowUs = 120;
        trace.onMoment(ModeController.momentSuppress, WindowMode.windowed);
        nowUs = 200;
        trace.onMoment(ModeController.momentUiSwap, WindowMode.windowed);
        trace.recordSamplesForTesting(fifteenFrames());

        expect(sink.records, hasLength(1));
        final (_, _, context) = sink.records.single;
        // suppress 在场 → 收窗裁决 fullscreen-exit（与 restore 同形消歧不变）。
        expect(context!['sessionKind'], 'fullscreen-exit');
        expect(context['originMoment'], 'snap');
        expect(context['snapToUiSwapUs'], 200);
      },
    );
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

  group('ModeTransitionTrace v2 几何共采样（schemaVersion 2）', () {
    test('v2 记录：schemaVersion 2 + originMoment + 四新偏移 + v1 字段保留（F14 后 uiSwapToSnapUs 负序）', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final trace = ModeTransitionTrace(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
        physicalSizeOverride: () => const Size(1280, 720),
        frameWindowSize: 2,
      );

      // F14 进入序：intent → suppress → snap → uiSwap。
      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      nowUs = 200;
      trace.onMoment(ModeController.momentSuppress, WindowMode.fullscreen);
      nowUs = 400;
      trace.onMoment(ModeController.momentSnap, WindowMode.fullscreen);
      nowUs = 500;
      trace.onMoment(ModeController.momentUiSwap, WindowMode.fullscreen);
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 0,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);
      nowUs = 600;
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 1,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      expect(context!['schemaVersion'], 2);
      expect(context['originMoment'], 'intent');
      // 四新偏移（µs）。
      expect(context['intentToSuppressUs'], 200);
      expect(context['suppressToSnapUs'], 200);
      expect(context['intentToSnapUs'], 400);
      expect(context['snapToUiSwapUs'], 100);
      // v1 连续性字段照旧公式输出 — F14 后 uiSwapToSnapUs 翻负（-100）。
      expect(context['intentToUiSwapUs'], 500);
      expect(context['uiSwapToSnapUs'], -100);
      // 无边沿到达：逐帧几何 = 会话开启 seed 尺寸、纪元 0、tUs = 到达时刻；
      // 计数窗末端开放（全部 uiSwap 后帧按纪元滞后面计数）。
      final frames = context['frameSequence']! as List<dynamic>;
      expect(frames.first['tUs'], 500);
      expect(frames.first['windowPhysicalWidth'], 1280);
      expect(frames.first['windowPhysicalHeight'], 720);
      expect(frames.first['geometryEpoch'], 0);
      expect(frames.last['tUs'], 600);
      expect(context['mismatchFrameCount'], 2);
    });

    test('几何边沿时间线：入有界表 + 纪元推进 + 逐帧快照随边沿更新 + 会话外边沿缓存为下一会话 seed', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final trace = ModeTransitionTrace(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
        physicalSizeOverride: () => const Size(1280, 720),
        frameWindowSize: 2,
      );

      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      nowUs = 100;
      trace.noteGeometryEdge(1920, 1080);
      nowUs = 150;
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 0,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);
      nowUs = 200;
      trace.noteGeometryEdge(2560, 1440);
      nowUs = 250;
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 1,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      final edges = context!['edges']! as List<dynamic>;
      expect(edges, hasLength(2));
      expect(edges.first['tUs'], 100);
      expect(edges.first['width'], 1920);
      expect(edges.first['height'], 1080);
      expect(edges.first['epoch'], 1);
      expect(edges.last['epoch'], 2);
      final frames = context['frameSequence']! as List<dynamic>;
      expect(frames.first['windowPhysicalWidth'], 1920);
      expect(frames.first['windowPhysicalHeight'], 1080);
      expect(frames.first['geometryEpoch'], 1);
      expect(frames.last['windowPhysicalWidth'], 2560);
      expect(frames.last['geometryEpoch'], 2);

      // 会话外到达的边沿 → 缓存为下一会话开启 seed（纪元重 0）。
      nowUs = 400;
      trace.noteGeometryEdge(800, 600);
      nowUs = 500;
      trace.onMoment(ModeController.momentUiSwap, WindowMode.windowed);
      nowUs = 550;
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 0,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);
      nowUs = 600;
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 1,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);

      expect(sink.records, hasLength(2));
      final (_, _, context2) = sink.records.last;
      final frames2 = context2!['frameSequence']! as List<dynamic>;
      expect(frames2.first['windowPhysicalWidth'], 800);
      expect(frames2.first['windowPhysicalHeight'], 600);
      expect(frames2.first['geometryEpoch'], 0);
    });

    test('边沿表有界 — 超 32 条丢最旧（无界增长防），纪元计数不受截断影响', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final trace = ModeTransitionTrace(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
        frameWindowSize: 2,
      );

      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      for (var i = 1; i <= 40; i++) {
        nowUs = i * 10;
        trace.noteGeometryEdge(i, 999);
      }
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 0,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
        ModeTransitionFrameSample(
          index: 1,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);

      final (_, _, context) = sink.records.single;
      final edges = context!['edges']! as List<dynamic>;
      expect(edges, hasLength(32));
      expect(edges.first['epoch'], 9); // 最旧 8 条已丢
      expect(edges.last['epoch'], 40);
      final frames = context['frameSequence']! as List<dynamic>;
      expect(frames.first['geometryEpoch'], 40);
      expect(frames.first['windowPhysicalWidth'], 40);
    });

    test(
      'mismatchFrameCount（uiSwap 锚定）：post-uiSwap 旧纪元帧恰计 1；pre-uiSwap 与终态后帧不计',
      () {
        final sink = RecordingLogSink();
        var nowUs = 0;
        final trace = ModeTransitionTrace(
          logger: KernelLoggerImpl(sink),
          monotonicNow: () => Duration(microseconds: nowUs),
          physicalSizeOverride: () => const Size(1280, 720), // seed 旧尺寸（纪元 0）
          frameWindowSize: 3,
        );

        nowUs = 0;
        trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
        nowUs = 50;
        trace.recordSamplesForTesting(const [
          ModeTransitionFrameSample(
            index: 0,
            buildUs: 1000,
            rasterUs: 8000,
            totalSpanUs: 12000,
            tUs: 50, // pre-uiSwap 旧纪元 — 合法 pre-snap 帧，不计数
          ),
        ]);
        nowUs = 100;
        trace.onMoment(ModeController.momentUiSwap, WindowMode.fullscreen);
        nowUs = 150;
        trace.recordSamplesForTesting(const [
          ModeTransitionFrameSample(
            index: 1,
            buildUs: 1000,
            rasterUs: 8000,
            totalSpanUs: 12000,
            tUs: 150, // post-uiSwap 旧纪元 — 「模式已切、几何未达」病灶帧
          ),
        ]);
        nowUs = 200;
        trace.noteGeometryEdge(3840, 2160); // 终态几何边沿（纪元 1）
        nowUs = 250;
        trace.recordSamplesForTesting(const [
          ModeTransitionFrameSample(
            index: 2,
            buildUs: 1000,
            rasterUs: 8000,
            totalSpanUs: 12000,
            tUs: 250, // 终态边沿后新纪元 — 健康帧，不计数
          ),
        ]);

        final (_, _, context) = sink.records.single;
        expect(context!['mismatchFrameCount'], 1);
      },
    );

    test('mismatchFrameCount：终态边沿先于 uiSwap（全对齐）→ 0', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final trace = ModeTransitionTrace(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
        physicalSizeOverride: () => const Size(1280, 720),
        frameWindowSize: 1,
      );

      nowUs = 0;
      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      nowUs = 50;
      trace.noteGeometryEdge(3840, 2160); // 终态边沿先于 uiSwap
      nowUs = 100;
      trace.onMoment(ModeController.momentUiSwap, WindowMode.fullscreen);
      nowUs = 150;
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 0,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
          tUs: 150,
        ),
      ]);

      final (_, _, context) = sink.records.single;
      expect(context!['mismatchFrameCount'], 0);
    });

    test('尺寸源降级（null）— 逐帧几何 null 不抛、记录照常输出（binding 未初始化同型）', () {
      final sink = RecordingLogSink();
      final trace = ModeTransitionTrace(
        logger: KernelLoggerImpl(sink),
        physicalSizeOverride: () => null,
        frameWindowSize: 1,
      );

      trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
      trace.recordSamplesForTesting(const [
        ModeTransitionFrameSample(
          index: 0,
          buildUs: 1000,
          rasterUs: 8000,
          totalSpanUs: 12000,
        ),
      ]);

      final (_, _, context) = sink.records.single;
      final frames = context!['frameSequence']! as List<dynamic>;
      expect(frames.first['windowPhysicalWidth'], isNull);
      expect(frames.first['windowPhysicalHeight'], isNull);
      expect(frames.first['geometryEpoch'], 0);
      expect(context['schemaVersion'], 2);
    });

    test(
      'dispose 幂等（边沿在场）+ 会话内 dispose 无输出；Release 门下 noteGeometryEdge 忽略',
      () {
        final sink = RecordingLogSink();
        final trace = ModeTransitionTrace(
          logger: KernelLoggerImpl(sink),
          frameWindowSize: 15,
        );

        trace.onMoment(ModeController.momentIntent, WindowMode.fullscreen);
        trace.noteGeometryEdge(100, 200);
        trace.dispose();
        trace.dispose(); // 幂等
        expect(sink.records, isEmpty); // dispose 不输出（沿 v1 纪律）

        // Release 门：enabled=false 下边沿入口同被忽略 — 无会话无 seed 无输出。
        final releaseSink = RecordingLogSink();
        final releaseTrace = ModeTransitionTrace(
          logger: KernelLoggerImpl(releaseSink),
          enabled: false,
        );
        releaseTrace.noteGeometryEdge(100, 200);
        releaseTrace.onMoment(
          ModeController.momentIntent,
          WindowMode.fullscreen,
        );
        releaseTrace.recordSamplesForTesting(fifteenFrames());
        expect(releaseSink.records, isEmpty);
        releaseTrace.dispose();
      },
    );
  });
}
