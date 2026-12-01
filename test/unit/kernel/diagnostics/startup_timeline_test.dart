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
      timeline.anchor(StartupTimeline.phaseFirstContentFrame);
      timeline.anchor(StartupTimeline.phaseContentReady); // 触发输出（触发集最后到达者）

      expect(sink.records, hasLength(2));
      final (anchorLevel, anchorMessage, anchorContext) = sink.records[1];
      expect(anchorLevel, LogLevel.debug);
      expect(anchorMessage, 'startup_anchors');
      // ready() 前打的首帧锚 + ready() 后打的亮窗锚都在记录里。
      expect(anchorContext!['firstFrameRasterizedMs'], isA<int>());
      expect(anchorContext['revealedMs'], isA<int>());
      expect(anchorContext['firstContentFrameMs'], isA<int>());
      expect(
        anchorContext['contentReadyMs'],
        isA<int>(),
        reason: 'additive 字段在案且非 null',
      );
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
      nowUs = 120000;
      timeline.anchor(StartupTimeline.phaseContentReady);

      expect(sink.records, hasLength(2));
      final (_, _, context) = sink.records[1];
      // 三锚时间戳互不相同且递增 — 禁复用已停表（elapsed 冻结）的行为锁：
      // 若复用了 ready() 后已停的表，三值会全为同一冻结值。
      expect(context!['firstFrameRasterizedMs'], 1);
      expect(context['revealedMs'], 5);
      expect(context['firstContentFrameMs'], 90);
      expect(context['contentReadyMs'], 120, reason: 'additive 锚随注入时钟递增');
    });

    test('用例③ startup_anchors schema 锁 — 4 字段 + schemaVersion + additive 尾部追加，重复输出 no-op', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      timeline.anchor(StartupTimeline.phaseRevealed);
      timeline.anchor(StartupTimeline.phaseFirstContentFrame);
      timeline.anchor(StartupTimeline.phaseContentReady); // 触发输出
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized); // 已熔断，忽略
      timeline.anchor(StartupTimeline.phaseContentReady); // 已熔断，忽略

      expect(sink.records, hasLength(1));
      final (level, message, context) = sink.records.single;
      expect(level, LogLevel.debug);
      expect(message, 'startup_anchors');
      // schema 逐字锁定（FE-BASE-01 A 列字段名 + F10 additive 尾部追加）—
      // 任何增删字段都须同步改本用例并评估 07-03 采集脚本的解析面。
      expect(context!.keys.toSet(), <String>{
        'schemaVersion',
        'firstFrameRasterizedMs',
        'revealedMs',
        'firstContentFrameMs',
        'revealTimeoutCount',
        'contentReadyMs',
      });
      // 字段顺序锁 — 既有四字段位置守恒, additive 字段尾部追加。
      expect(context.keys.toList(), <String>[
        'schemaVersion',
        'firstFrameRasterizedMs',
        'revealedMs',
        'firstContentFrameMs',
        'revealTimeoutCount',
        'contentReadyMs',
      ]);
      expect(context['schemaVersion'], 1);
      expect(context['revealTimeoutCount'], 0);
      expect(
        context['contentReadyMs'],
        isA<int>(),
        reason: 'additive 字段非 null（B1-3：字段名在≠数据在）',
      );
    });

    test('用例④ 超时计数注入 — noteRevealTimeout 后 revealTimeoutCount=1', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      timeline.noteRevealTimeout(); // main.dart 超时路径的结构化面
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      timeline.anchor(StartupTimeline.phaseRevealed);
      timeline.anchor(StartupTimeline.phaseFirstContentFrame);
      timeline.anchor(StartupTimeline.phaseContentReady); // 触发输出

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
      timeline.anchor(StartupTimeline.phaseFirstContentFrame);
      timeline.anchor(StartupTimeline.phaseContentReady); // 触发集齐也不输出
      timeline.ready(); // 既有 no-op 语义同样适用

      expect(sink.records, isEmpty);
    });
  });

  // --- B1 输出触发不变量 (W-NEW-1) — 记录与输出触发拆分 ---
  //
  // anchor() 任意时刻首点记录不变; startup_anchors 一次性输出 = 触发集内
  // 全部锚点已记录 (三 G4 锚 + contentReady, 最后到达者触发)。firstContentFrame
  // (F10 壳帧口径) 先到不再触发输出 — 消除「壳帧先到 → 带 null 字段输出并
  // 丢弃真实值」的静默垃圾形态; 缺锚 (degraded-reveal 等) 整体不输出。
  group('B1 输出触发不变量（startup_anchors 一次性输出）', () {
    test(
      '用例⑥ 三 G4 锚齐而 contentReady 未到 — 不输出; contentReady 到达即输出且五字段全非 null',
      () {
        final sink = RecordingLogSink();
        final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

        timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
        timeline.anchor(StartupTimeline.phaseRevealed);
        timeline.anchor(StartupTimeline.phaseFirstContentFrame);
        expect(
          sink.records,
          isEmpty,
          reason: '触发集未齐 (contentReady 缺) → 整体不输出, 禁带 null 字段静默垃圾',
        );

        timeline.anchor(StartupTimeline.phaseContentReady); // 最后到达者触发
        expect(sink.records, hasLength(1));
        final context = sink.records.single.$3!;
        // 输出时五字段全部非 null（B1-3：字段名在 ≠ 数据在）。
        expect(context['firstFrameRasterizedMs'], isA<int>());
        expect(context['revealedMs'], isA<int>());
        expect(context['firstContentFrameMs'], isA<int>());
        expect(context['contentReadyMs'], isA<int>());
        expect(context['revealTimeoutCount'], 0);
      },
    );

    test('用例⑦ contentFrame 最先到达（壳帧口径前移形态）— 延迟到 contentReady 才输出且值正确', () {
      final sink = RecordingLogSink();
      var nowUs = 0;
      final timeline = StartupTimeline(
        logger: KernelLoggerImpl(sink),
        monotonicNow: () => Duration(microseconds: nowUs),
      );

      nowUs = 1000;
      timeline.anchor(StartupTimeline.phaseFirstContentFrame); // 壳帧最先到
      nowUs = 2000;
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      nowUs = 3000;
      timeline.anchor(StartupTimeline.phaseRevealed);
      expect(sink.records, isEmpty, reason: 'contentFrame 到达不再触发输出');

      nowUs = 4000;
      timeline.anchor(StartupTimeline.phaseContentReady); // 最后到达者触发
      expect(sink.records, hasLength(1));
      final context = sink.records.single.$3!;
      expect(context['firstFrameRasterizedMs'], 2);
      expect(context['revealedMs'], 3);
      expect(context['firstContentFrameMs'], 1, reason: '壳帧口径首点记录不受触发重构影响');
      expect(context['contentReadyMs'], 4, reason: '真实内容帧口径 (additive)');
    });

    test('用例⑧ contentFrame 居中/最后到达 — 任意排列输出值均正确, 同名锚首点为准', () {
      // 排列 A: contentFrame 居中 (fFR → fCF → revealed → cR)。
      final sinkA = RecordingLogSink();
      var nowUs = 0;
      final timelineA = StartupTimeline(
        logger: KernelLoggerImpl(sinkA),
        monotonicNow: () => Duration(microseconds: nowUs),
      );
      nowUs = 1000;
      timelineA.anchor(StartupTimeline.phaseFirstFrameRasterized);
      nowUs = 2000;
      timelineA.anchor(StartupTimeline.phaseFirstContentFrame);
      nowUs = 3000;
      timelineA.anchor(StartupTimeline.phaseRevealed);
      nowUs = 4000;
      timelineA.anchor(StartupTimeline.phaseContentReady);
      expect(sinkA.records, hasLength(1));
      final ctxA = sinkA.records.single.$3!;
      expect(ctxA['firstFrameRasterizedMs'], 1);
      expect(ctxA['firstContentFrameMs'], 2);
      expect(ctxA['revealedMs'], 3);
      expect(ctxA['contentReadyMs'], 4);

      // 排列 B: contentFrame 最后 (fFR → revealed → cR → fCF) — fCF 触发输出。
      final sinkB = RecordingLogSink();
      nowUs = 0;
      final timelineB = StartupTimeline(
        logger: KernelLoggerImpl(sinkB),
        monotonicNow: () => Duration(microseconds: nowUs),
      );
      nowUs = 1000;
      timelineB.anchor(StartupTimeline.phaseFirstFrameRasterized);
      nowUs = 2000;
      timelineB.anchor(StartupTimeline.phaseRevealed);
      nowUs = 3000;
      timelineB.anchor(StartupTimeline.phaseContentReady);
      nowUs = 4000;
      timelineB.anchor(StartupTimeline.phaseFirstContentFrame); // 最后到达者触发
      nowUs = 9000;
      timelineB.anchor(StartupTimeline.phaseContentReady); // 同名锚二点 — 首点为准
      expect(sinkB.records, hasLength(1));
      final ctxB = sinkB.records.single.$3!;
      expect(ctxB['firstFrameRasterizedMs'], 1);
      expect(ctxB['revealedMs'], 2);
      expect(ctxB['contentReadyMs'], 3, reason: '同名锚首点为准 (二点被忽略)');
      expect(ctxB['firstContentFrameMs'], 4);
    });

    test('用例⑨ degraded-reveal — revealed 缺锚整体不输出 (失败路径如实成文)', () {
      final sink = RecordingLogSink();
      final timeline = StartupTimeline(logger: KernelLoggerImpl(sink));

      // reveal 失败路径: revealed 锚不到达, 其余三锚齐 → 整体不输出
      // (罕见失败路径由 main.dart 既有 warn 链兜底, 不输出半截记录)。
      timeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
      timeline.anchor(StartupTimeline.phaseFirstContentFrame);
      timeline.anchor(StartupTimeline.phaseContentReady);
      expect(sink.records, isEmpty, reason: 'revealed 缺 → 整体不输出');
    });
  });
}
