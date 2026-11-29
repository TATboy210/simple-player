// ignore_for_file: avoid-dynamic, avoid-unnecessary-type-assertions
/// G1 稳态帧采样器单元测试 — 注入时钟 + @visibleForTesting seam，零真实帧调度依赖。
///
/// 覆盖：滚动窗聚合输出单条 steady_state_frames、窗口字段与
/// ResizeFrameMetricsReducer 数值同源、enabled=false 零 callback 零输出、
/// dispose 幂等且摘 callback、空闲窗口静默跳过（不产空记录）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/resize_frame_metrics.dart';
import 'package:simple_player_flutter/kernel/diagnostics/steady_state_frame_sampler.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SteadyStateFrameSampler', () {
    test('60s 窗满后输出单条 steady_state_frames 结构化记录', () {
      final logger = _RecordingLogger();
      final clock = _FakeMonotonicClock();
      final sampler = SteadyStateFrameSampler(
        enabled: true,
        windowSize: const Duration(seconds: 60),
        monotonicNow: clock.now,
        logger: logger,
      );

      // 窗内样本不触发输出。
      sampler.recordSamplesForTesting(const [
        ResizeFrameSample(buildUs: 20, rasterUs: 200, totalSpanUs: 2000),
        ResizeFrameSample(buildUs: 10, rasterUs: 100, totalSpanUs: 1000),
      ]);
      expect(logger.entries, isEmpty);

      // 时钟推进满窗 → 下一次样本注入时闭窗输出 window 0。
      clock.advance(const Duration(seconds: 60));
      sampler.recordSamplesForTesting(const [
        ResizeFrameSample(buildUs: 5, rasterUs: 50, totalSpanUs: 500),
      ]);
      expect(logger.entries, hasLength(1));
      final entry = logger.entries.single;
      expect(entry.message, 'steady_state_frames');
      expect(entry.context?.keys.toSet(), SteadyStateFrameSampler.contextKeys);
      expect(entry.context?['schemaVersion'], 1);
      expect(entry.context?['windowIndex'], 0);
      expect(entry.context?['sampleCount'], 2);

      // 新窗样本在窗满后归入 window 1。
      clock.advance(const Duration(seconds: 60));
      sampler.recordSamplesForTesting(const []);
      expect(logger.entries, hasLength(2));
      expect(logger.entries[1].context?['windowIndex'], 1);
      expect(logger.entries[1].context?['sampleCount'], 1);

      sampler.dispose();
    });

    test('归约数值与 ResizeFrameMetricsReducer 同源（P50/P95/P99 + jank 双档）', () {
      final logger = _RecordingLogger();
      final clock = _FakeMonotonicClock();
      final sampler = SteadyStateFrameSampler(
        enabled: true,
        windowSize: const Duration(seconds: 1),
        monotonicNow: clock.now,
        logger: logger,
      );

      const budget60 = ResizeFrameMetricsReducer.frameBudget60Us;
      const budget30 = ResizeFrameMetricsReducer.frameBudget30Us;
      sampler.recordSamplesForTesting([
        // 4 帧：恰预算(不计 jank)、超 60 预算、超 30 预算、再超 60 预算。
        const ResizeFrameSample(buildUs: 1, rasterUs: 1, totalSpanUs: budget60),
        const ResizeFrameSample(
          buildUs: 2,
          rasterUs: 2,
          totalSpanUs: budget60 + 1,
        ),
        const ResizeFrameSample(
          buildUs: 3,
          rasterUs: 3,
          totalSpanUs: budget30 + 1,
        ),
        const ResizeFrameSample(
          buildUs: 4,
          rasterUs: 4,
          totalSpanUs: budget30 + 5,
        ),
      ]);
      clock.advance(const Duration(seconds: 1));
      sampler.recordSamplesForTesting(const []);

      final context = logger.entries.single.context;
      // 与 Reducer 直接归约同批样本逐值对照 — 复用而非二次实现。
      final expected = ResizeFrameMetricsReducer.reduce([
        const ResizeFrameSample(buildUs: 1, rasterUs: 1, totalSpanUs: budget60),
        const ResizeFrameSample(
          buildUs: 2,
          rasterUs: 2,
          totalSpanUs: budget60 + 1,
        ),
        const ResizeFrameSample(
          buildUs: 3,
          rasterUs: 3,
          totalSpanUs: budget30 + 1,
        ),
        const ResizeFrameSample(
          buildUs: 4,
          rasterUs: 4,
          totalSpanUs: budget30 + 5,
        ),
      ]);
      expect(context?['buildAvgUs'], expected.build.avgUs);
      expect(context?['buildP50Us'], expected.build.p50Us);
      expect(context?['buildP95Us'], expected.build.p95Us);
      expect(context?['buildP99Us'], expected.build.p99Us);
      expect(context?['buildMaxUs'], expected.build.maxUs);
      expect(context?['rasterP50Us'], expected.raster.p50Us);
      expect(context?['rasterP95Us'], expected.raster.p95Us);
      expect(context?['rasterP99Us'], expected.raster.p99Us);
      expect(context?['rasterMaxUs'], expected.raster.maxUs);
      expect(context?['totalAvgUs'], expected.totalSpan.avgUs);
      expect(context?['totalP99Us'], expected.totalSpan.p99Us);
      expect(context?['jank60Count'], expected.jank60Count);
      expect(context?['jank60Ratio'], expected.jank60Ratio);
      expect(context?['jank30Count'], expected.jank30Count);
      expect(context?['jank30Ratio'], expected.jank30Ratio);

      sampler.dispose();
    });

    test('enabled=false 零 callback 零输出（Release 注入形态）', () {
      final logger = _RecordingLogger();
      final clock = _FakeMonotonicClock();
      final sampler = SteadyStateFrameSampler(
        enabled: false,
        windowSize: const Duration(seconds: 1),
        monotonicNow: clock.now,
        logger: logger,
      );

      sampler.recordSamplesForTesting(const [
        ResizeFrameSample(buildUs: 1, rasterUs: 1, totalSpanUs: 1),
      ]);
      clock.advance(const Duration(seconds: 5));
      sampler.recordSamplesForTesting(const [
        ResizeFrameSample(buildUs: 1, rasterUs: 1, totalSpanUs: 1),
      ]);

      expect(logger.entries, isEmpty);
      sampler.dispose();
    });

    test('dispose 后零输出且重复 dispose 安全', () {
      final logger = _RecordingLogger();
      final clock = _FakeMonotonicClock();
      final sampler = SteadyStateFrameSampler(
        enabled: true,
        windowSize: const Duration(seconds: 1),
        monotonicNow: clock.now,
        logger: logger,
      );

      sampler.dispose();
      sampler.dispose();
      sampler.recordSamplesForTesting(const [
        ResizeFrameSample(buildUs: 1, rasterUs: 1, totalSpanUs: 1),
      ]);
      clock.advance(const Duration(seconds: 2));
      sampler.recordSamplesForTesting(const []);

      expect(logger.entries, isEmpty);
    });

    test('空闲窗静默跳过 — 不产出零样本空记录', () {
      final logger = _RecordingLogger();
      final clock = _FakeMonotonicClock();
      final sampler = SteadyStateFrameSampler(
        enabled: true,
        windowSize: const Duration(seconds: 10),
        monotonicNow: clock.now,
        logger: logger,
      );

      // 3 个窗时长完全空闲后才有样本：跳过的空闲窗不产空记录。
      clock.advance(const Duration(seconds: 30));
      sampler.recordSamplesForTesting(const [
        ResizeFrameSample(buildUs: 1, rasterUs: 1, totalSpanUs: 1),
      ]);
      expect(logger.entries, isEmpty); // 样本归入当前窗，尚未闭窗。

      clock.advance(const Duration(seconds: 10));
      sampler.recordSamplesForTesting(const []);
      expect(logger.entries, hasLength(1)); // 仅闭窗 1 条 — 无空窗记录。
      // windowIndex 按时间槽推进（含被静默跳过的空闲窗）— 首个活动窗序号 1。
      expect(logger.entries.single.context?['windowIndex'], 1);

      sampler.dispose();
    });
  });
}

final class _LogEntry {
  const _LogEntry(this.message, this.context);

  final String message;
  final Map<String, Object?>? context;
}

class _RecordingLogger extends KernelLogger {
  final List<_LogEntry> entries = [];

  @override
  void trace(String message, {Map<String, Object?>? context}) {}

  @override
  void debug(String message, {Map<String, Object?>? context}) {
    entries.add(_LogEntry(message, context));
  }

  @override
  void info(String message, {Map<String, Object?>? context}) {}

  @override
  void warn(String message, {Map<String, Object?>? context}) {}

  @override
  void error(
    String message, {
    Map<String, Object?>? context,
    Object? error,
    StackTrace? stackTrace,
  }) {}

  @override
  void fatal(
    String message, {
    Map<String, Object?>? context,
    Object? error,
    StackTrace? stackTrace,
  }) {}
}

/// 带可推进单调时钟的假钟 — 与探针/metrics 测试同款。
final class _FakeMonotonicClock {
  Duration _elapsed = Duration.zero;

  Duration now() => _elapsed;

  void advance(Duration delta) {
    _elapsed += delta;
  }
}
