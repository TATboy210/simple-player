import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/startup_timeline.dart';

import '../../../helpers/fake_kernel_logger.dart';

/// StartupTimeline 单元测试 — 打点/收尾幂等与结构化日志字段契约。
///
/// 经 `KernelLoggerImpl(RecordingLogSink)` 捕获日志；打点间隔为同步零耗时，
/// 只锁「字段名 + 数值域」契约，不锁具体毫秒值（避免 flaky）。
void main() {
  group('StartupTimeline', () {
    test('ready 输出逐阶段差值与 totalMs，阶段字段齐全', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.mark(StartupTimeline.phaseInfrastructure);
      timeline.mark(StartupTimeline.phasePlayerInit);
      timeline.ready();

      expect(sink.records, hasLength(1));
      final (level, message, context) = sink.records.single;
      expect(level, LogLevel.info);
      expect(message, 'startup_timeline');
      final ctx = context!;
      expect(
        ctx.keys,
        containsAll(['infrastructureMs', 'playerInitMs', 'totalMs']),
      );
      expect(ctx['infrastructureMs'], isA<int>());
      expect(ctx['playerInitMs'], isA<int>());
      expect(ctx['infrastructureMs'] as int, greaterThanOrEqualTo(0));
      expect(ctx['playerInitMs'] as int, greaterThanOrEqualTo(0));
      expect(ctx['totalMs'], isA<num>());
      expect(
        ctx['totalMs'] as num,
        greaterThanOrEqualTo((ctx['infrastructureMs'] as int).toDouble()),
      );
    });

    test('重复 mark 同一阶段以首点为准', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.mark(StartupTimeline.phaseInfrastructure);
      timeline.mark(StartupTimeline.phaseInfrastructure); // 二次标记应被忽略
      timeline.mark(StartupTimeline.phasePlayerInit);
      timeline.ready();

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      // 两阶段 + total，恰好三个 Ms 字段 — 二次标记未产生新条目。
      expect(context!.keys.where((String k) => k.endsWith('Ms')), hasLength(3));
      expect(context['playerInitMs'], isA<int>());
    });

    test('ready 之后 mark 与 ready 均为 no-op', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.mark(StartupTimeline.phaseInfrastructure);
      timeline.ready();
      timeline.mark(StartupTimeline.phasePlayerInit); // 应被忽略
      timeline.ready(); // 应被忽略

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      // 只有 infrastructure 一段被打点：infrastructureMs + totalMs 共两个。
      expect(context!.keys.where((String k) => k.endsWith('Ms')), hasLength(2));
      expect(context.containsKey('playerInitMs'), isFalse);
    });
  });

  // --- G4 启动锚（startup_anchors）— FE-BASE-01 A 列测量面 ---
  //
  // 锚点时间戳注入确定性时钟断言字段名与数值（schema 锁）；既有
  // startup_timeline 4 阶段记录 schema 由上方既有用例零修改全绿锁定。
  group('StartupTimeline G4 启动锚（startup_anchors）', () {
    test('用例① ready() 前打锚 — 既有 4 阶段 schema 逐字同，ready 后锚仍可记录', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.mark(StartupTimeline.phaseInfrastructure);
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      timeline.ready(); // 既有 startup_timeline 记录（schema 锁见上方既有用例）
      timeline.anchor(StartupTimeline.phaseRevealed); // ready 后仍被记录
      timeline.anchor(StartupTimeline.phaseFirstContentFrame); // 触发输出

      expect(sink.records, hasLength(2));
      final (anchorLevel, anchorMessage, anchorContext) = sink.records[1];
      expect(anchorLevel, LogLevel.debug);
      expect(anchorMessage, 'startup_anchors');
      // ready() 前打的首帧锚 + ready() 后打的亮窗锚都在记录里。
      expect(anchorContext!['firstFrameRasterizedMs'], isA<int>());
      expect(anchorContext['revealedMs'], isA<int>());
      expect(anchorContext['firstContentFrameMs'], isA<int>());
    });

    test('用例② ready() 后打锚 — 锚点时钟独立于停表，时间戳随注入时钟递增', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final timeline = StartupTimeline(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
      );

      timeline.mark(StartupTimeline.phaseInfrastructure);
      timeline.ready(); // _stopwatch 停表（elapsed 冻结）
      nowUs = 1000;
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      nowUs = 5000;
      timeline.anchor(StartupTimeline.phaseRevealed);
      nowUs = 90000;
      timeline.anchor(StartupTimeline.phaseFirstContentFrame);

      expect(sink.records, hasLength(2));
      final (_, _, context) = sink.records[1];
      // 三锚时间戳互不相同且递增 — 禁复用已停表（elapsed 冻结）的行为锁：
      // 若复用了 ready() 后已停的表，三值会全为同一冻结值。
      expect(context!['firstFrameRasterizedMs'], 1);
      expect(context['revealedMs'], 5);
      expect(context['firstContentFrameMs'], 90);
    });

    test('用例③ startup_anchors schema 锁 — 4 字段 + schemaVersion，重复输出 no-op', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      timeline.anchor(StartupTimeline.phaseRevealed);
      timeline.anchor(StartupTimeline.phaseFirstContentFrame); // 触发输出
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized); // 已熔断，忽略
      timeline.anchor(StartupTimeline.phaseFirstContentFrame); // 已熔断，忽略

      expect(sink.records, hasLength(1));
      final (level, message, context) = sink.records.single;
      expect(level, LogLevel.debug);
      expect(message, 'startup_anchors');
      // schema 逐字锁定（FE-BASE-01 A 列字段名）— 任何增删字段都须同步
      // 改本用例并评估 07-03 采集脚本的解析面。
      expect(context!.keys.toSet(), <String>{
        'schemaVersion',
        'firstFrameRasterizedMs',
        'revealedMs',
        'firstContentFrameMs',
        'revealTimeoutCount',
      });
      expect(context['schemaVersion'], 1);
      expect(context['revealTimeoutCount'], 0);
    });

    test('用例④ 超时计数注入 — noteRevealTimeout 后 revealTimeoutCount=1', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.noteRevealTimeout(); // main.dart 超时路径的结构化面
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      timeline.anchor(StartupTimeline.phaseRevealed);
      timeline.anchor(StartupTimeline.phaseFirstContentFrame);

      expect(sink.records, hasLength(1));
      final (_, _, context) = sink.records.single;
      expect(context!['revealTimeoutCount'], 1);
    });

    test('用例⑤ Release（enabled=false 注入）— 锚点 API 与输出全 no-op', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(
        logger: KernelLoggerImpl(sink),
        enabled: false,
      );

      timeline.mark(StartupTimeline.phaseInfrastructure);
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      timeline.noteRevealTimeout();
      timeline.anchor(StartupTimeline.phaseFirstContentFrame); // 不触发输出
      timeline.ready(); // 既有 no-op 语义同样适用

      expect(sink.records, isEmpty);
    });
  });
}
