import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/ui/shared/glass_backdrop_scope.dart';
import 'package:simple_player_flutter/ui/shared/glass_container.dart';

/// 记录型 LogSink — 断言结构化诊断日志含预期事件名与 reason 字段。
final class _RecordingLogSink implements LogSink {
  final List<({LogLevel level, String msg, Map<String, Object?>? context})>
  records = [];

  @override
  void log(
    LogLevel level,
    String msg, {
    Map<String, Object?>? context,
    Object? error,
    StackTrace? stackTrace,
  }) {
    records.add((level: level, msg: msg, context: context));
  }
}

void main() {
  const logicalSize = Size(400, 200);
  const pixelRatio = 2.0;
  // 物理尺寸 = ceil(logicalSize * pixelRatio) = 800 x 400
  const physicalWidth = 800;
  const physicalHeight = 400;

  late _RecordingLogSink sink;
  late KernelLogger logger;

  setUp(() {
    sink = _RecordingLogSink();
    logger = KernelLoggerImpl(sink);
  });

  GlassBackdropScopeController makeController({
    required GlassBackdropCaptureFn captureFn,
    GlassBackdropBoundaryInfo? Function()? boundaryResolver,
    double dpr = pixelRatio,
  }) {
    return GlassBackdropScopeController(
      boundaryKey: GlobalKey(debugLabel: 'test-backdrop-boundary'),
      logger: logger,
      captureFnForTesting: captureFn,
      boundaryResolverForTesting:
          boundaryResolver ??
          () => GlassBackdropBoundaryInfo(
            logicalSize: logicalSize,
            pixelRatio: dpr,
          ),
    );
  }

  group('GlassBackdropScopeController 捕获生命周期与引用计数', () {
    test('用例① 捕获→持有→释放：awaiting→ready→release 归零即 dispose', () async {
      final completer = Completer<FrozenBackdropSnapshot?>();
      var captureCalls = 0;
      var disposeCalls = 0;

      final controller = makeController(
        captureFn: (tier, info) {
          captureCalls++;
          return completer.future;
        },
      );
      addTearDown(controller.dispose);

      final lease = controller.acquire(GlassTier.normal);
      var notifications = 0;
      lease.addListener(() => notifications++);

      expect(captureCalls, 1);
      expect(lease.state, GlassBackdropLeaseState.awaiting);
      expect(lease.snapshot, isNull);
      expect(controller.activeRefCountForTesting(GlassTier.normal), 1);

      final snapshot = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => disposeCalls++,
      );
      completer.complete(snapshot);
      await Future<void>.microtask(() {});

      expect(notifications, 1);
      expect(lease.state, GlassBackdropLeaseState.ready);
      expect(identical(lease.snapshot, snapshot), isTrue);
      expect(disposeCalls, 0);

      lease.release();
      expect(lease.state, GlassBackdropLeaseState.released);
      // F3：归零转存 replay 单槽（不直接 dispose）；dispose 兜底释放。
      expect(disposeCalls, 0, reason: '归零转存 replay 单槽，不直接释放');
      expect(snapshot.isDisposed, isFalse);
      expect(controller.hasReplayForTesting(GlassTier.normal), isTrue);
      expect(controller.activeRefCountForTesting(GlassTier.normal), 0);
      controller.dispose();
      expect(disposeCalls, 1, reason: '控制器 dispose 兜底释放 replay 槽');
    });

    test('用例② 并发共享：两方 acquire 共享同一捕获，首方 release 不释放，双方 release 归零释放', () async {
      final completer = Completer<FrozenBackdropSnapshot?>();
      var captureCalls = 0;
      var disposeCalls = 0;

      final controller = makeController(
        captureFn: (tier, info) {
          captureCalls++;
          return completer.future;
        },
      );
      addTearDown(controller.dispose);

      final leaseA = controller.acquire(GlassTier.normal);
      final leaseB = controller.acquire(GlassTier.normal);

      expect(captureCalls, 1, reason: '并发请求共享单次捕获');
      expect(leaseA.state, GlassBackdropLeaseState.awaiting);
      expect(leaseB.state, GlassBackdropLeaseState.awaiting);
      expect(controller.activeRefCountForTesting(GlassTier.normal), 2);

      final snapshot = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => disposeCalls++,
      );
      completer.complete(snapshot);
      await Future<void>.microtask(() {});

      expect(leaseA.state, GlassBackdropLeaseState.ready);
      expect(leaseB.state, GlassBackdropLeaseState.ready);
      expect(identical(leaseA.snapshot, leaseB.snapshot), isTrue);

      // 一方释放：计数 2→1，图像保持
      leaseA.release();
      expect(disposeCalls, 0);
      expect(controller.activeRefCountForTesting(GlassTier.normal), 1);

      // 二方释放：计数 1→0，转存 replay 单槽（不直接释放）
      leaseB.release();
      expect(disposeCalls, 0);
      expect(controller.hasReplayForTesting(GlassTier.normal), isTrue);
      expect(controller.activeRefCountForTesting(GlassTier.normal), 0);
    });

    test('用例③ gate 内去重：活跃窗口内捕获完成后再次 acquire 直接复用已持图', () async {
      var captureCalls = 0;
      var disposeCalls = 0;
      final snapshot = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => disposeCalls++,
      );

      final controller = makeController(
        captureFn: (tier, info) async {
          captureCalls++;
          return snapshot;
        },
      );
      addTearDown(controller.dispose);

      final leaseA = controller.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});
      expect(leaseA.state, GlassBackdropLeaseState.ready);
      expect(captureCalls, 1);

      // 捕获已完成且仍被 leaseA 持有 — 再次 acquire 不得重捕
      final leaseB = controller.acquire(GlassTier.normal);
      expect(captureCalls, 1, reason: '活跃持有窗口内复用已持图，不重复触发 captureFn');
      expect(leaseB.state, GlassBackdropLeaseState.ready);
      expect(identical(leaseB.snapshot, snapshot), isTrue);
      expect(controller.activeRefCountForTesting(GlassTier.normal), 2);

      leaseA.release();
      expect(disposeCalls, 0);
      leaseB.release();
      expect(disposeCalls, 0, reason: '双方归零转存 replay 单槽');
      expect(controller.hasReplayForTesting(GlassTier.normal), isTrue);
    });

    test(
      '用例④ 失败降级：captureFn 抛异常→失败态 + 计数归零 + 结构化诊断含 reason=exception',
      () async {
        final completer = Completer<FrozenBackdropSnapshot?>();
        final controller = makeController(
          captureFn: (tier, info) => completer.future,
        );
        addTearDown(controller.dispose);

        final lease = controller.acquire(GlassTier.normal);
        var notified = false;
        lease.addListener(() => notified = true);

        completer.completeError(Exception('gpu-capture-failed'));
        await Future<void>.microtask(() {});

        expect(notified, isTrue);
        expect(lease.state, GlassBackdropLeaseState.failed);
        expect(lease.failureReason, GlassBackdropFailureReason.exception);
        expect(lease.snapshot, isNull);
        expect(controller.activeRefCountForTesting(GlassTier.normal), 0);

        // 结构化诊断行已记录
        final failureLog = sink.records.where(
          (r) => r.msg == GlassBackdropScopeController.failureLogEvent,
        );
        expect(failureLog, isNotEmpty);
        expect(failureLog.last.context?['reason'], 'exception');

        // 失败句柄再调 release 安全幂等
        expect(() => lease.release(), returnsNormally);
      },
    );

    test('用例⑤ 边界缺失与零尺寸：context 空/非边界/zeroSize 走失败路径并记结构化诊断', () {
      // (a) 边界缺失（未挂载 GlobalKey，无 resolver 注入）
      final unmountedController = GlassBackdropScopeController(
        boundaryKey: GlobalKey(debugLabel: 'unmounted-key'),
        logger: logger,
      );
      addTearDown(unmountedController.dispose);

      final leaseMissing = unmountedController.acquire(GlassTier.normal);
      expect(leaseMissing.state, GlassBackdropLeaseState.failed);
      expect(
        leaseMissing.failureReason,
        GlassBackdropFailureReason.boundaryUnavailable,
      );
      expect(sink.records.last.context?['reason'], 'boundaryUnavailable');

      // (b) 零尺寸边界
      final zeroController = makeController(
        captureFn: (_, _) async => null,
        boundaryResolver: () => const GlassBackdropBoundaryInfo(
          logicalSize: Size.zero,
          pixelRatio: pixelRatio,
        ),
      );
      addTearDown(zeroController.dispose);

      final leaseZero = zeroController.acquire(GlassTier.normal);
      expect(leaseZero.state, GlassBackdropLeaseState.failed);
      expect(leaseZero.failureReason, GlassBackdropFailureReason.zeroSize);
      expect(sink.records.last.context?['reason'], 'zeroSize');
    });

    test('用例⑥ dispose 幂等：控制器 dispose 后 acquire 安全失败且无二次 dispose', () async {
      var disposeCalls = 0;
      final snapshot = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => disposeCalls++,
      );
      final controller = makeController(captureFn: (_, _) async => snapshot);

      final lease = controller.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});
      expect(lease.state, GlassBackdropLeaseState.ready);

      controller.dispose();
      expect(disposeCalls, 1, reason: '控制器销毁即释放所有持有图像');

      // 重复 dispose 与后续 lease.release 均幂等，不触发二次 dispose
      controller.dispose();
      lease.release();
      lease.release();
      expect(disposeCalls, 1);

      // 销毁后再 acquire 安全返回失败态
      final afterDispose = controller.acquire(GlassTier.normal);
      expect(afterDispose.state, GlassBackdropLeaseState.failed);
      expect(
        afterDispose.failureReason,
        GlassBackdropFailureReason.controllerDisposed,
      );
    });

    test('用例⑦ in-flight release（W4/I5）：未完成即 release 完成即弃且不影响并发等待者', () async {
      // (a) 单调用方：acquire → in-flight release → Future 完成即弃，不进入持有态
      final completerSolo = Completer<FrozenBackdropSnapshot?>();
      var soloDisposed = 0;
      final soloController = makeController(
        captureFn: (_, _) => completerSolo.future,
      );
      addTearDown(soloController.dispose);

      final soloLease = soloController.acquire(GlassTier.normal);
      expect(soloLease.state, GlassBackdropLeaseState.awaiting);
      soloLease.release();
      expect(soloLease.state, GlassBackdropLeaseState.released);
      expect(soloController.activeRefCountForTesting(GlassTier.normal), 0);

      final orphan = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => soloDisposed++,
      );
      completerSolo.complete(orphan);
      await Future<void>.microtask(() {});

      expect(soloDisposed, 1, reason: 'in-flight release 后滞后到达的图必须立即释放');
      expect(orphan.isDisposed, isTrue);
      expect(soloController.activeRefCountForTesting(GlassTier.normal), 0);

      // (b) 双调用方：A/B 同时 acquire → A in-flight release → B 正常收到图 → B release 才释放
      final completerPair = Completer<FrozenBackdropSnapshot?>();
      var pairDisposed = 0;
      final pairController = makeController(
        captureFn: (_, _) => completerPair.future,
      );
      addTearDown(pairController.dispose);

      final leaseA = pairController.acquire(GlassTier.normal);
      final leaseB = pairController.acquire(GlassTier.normal);
      leaseA.release();
      expect(pairController.activeRefCountForTesting(GlassTier.normal), 1);

      final shared = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => pairDisposed++,
      );
      completerPair.complete(shared);
      await Future<void>.microtask(() {});

      expect(pairDisposed, 0, reason: 'B 仍在等待，不得提前释放');
      expect(leaseB.state, GlassBackdropLeaseState.ready);
      expect(identical(leaseB.snapshot, shared), isTrue);

      leaseB.release();
      expect(pairDisposed, 0, reason: '归零转存 replay 单槽（F3）');
      expect(pairController.hasReplayForTesting(GlassTier.normal), isTrue);
    });

    test('用例⑧ W4 捕获内容 sanity 门：null 图与错尺寸图均拒入冻结态并记诊断', () async {
      // (a) 返回 null 图
      final nullController = makeController(captureFn: (_, _) async => null);
      addTearDown(nullController.dispose);

      final nullLease = nullController.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});

      expect(nullLease.state, GlassBackdropLeaseState.failed);
      expect(nullLease.failureReason, GlassBackdropFailureReason.nullImage);
      expect(nullLease.snapshot, isNull);
      expect(sink.records.last.context?['reason'], 'nullImage');

      // (b) 尺寸差 1px（容差 0）→ 立即 dispose 错图 + 视同失败 reason=sizeMismatch
      var badDisposed = 0;
      final badSnapshot = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth - 1,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => badDisposed++,
      );
      final mismatchController = makeController(
        captureFn: (_, _) async => badSnapshot,
      );
      addTearDown(mismatchController.dispose);

      final mismatchLease = mismatchController.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});

      expect(mismatchLease.state, GlassBackdropLeaseState.failed);
      expect(
        mismatchLease.failureReason,
        GlassBackdropFailureReason.sizeMismatch,
      );
      expect(mismatchLease.snapshot, isNull);
      expect(badDisposed, 1, reason: '错尺寸图不得泄漏，拒绝同时立即 dispose');
      expect(sink.records.last.context?['reason'], 'sizeMismatch');
      expect(sink.records.last.context?['expectedWidth'], physicalWidth);
      expect(sink.records.last.context?['actualWidth'], physicalWidth - 1);
    });
  });

  group('GlassBackdropScope InheritedWidget 与 FrozenBackdropView 渲染', () {
    testWidgets('of(context) 无 scope 返回 null，接入后返回同一控制器', (tester) async {
      GlassBackdropScopeController? unscoped;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              unscoped = GlassBackdropScope.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(unscoped, isNull);

      final controller = makeController(captureFn: (_, _) async => null);
      addTearDown(controller.dispose);
      GlassBackdropScopeController? scoped;
      await tester.pumpWidget(
        MaterialApp(
          home: GlassBackdropScope(
            controller: controller,
            child: Builder(
              builder: (context) {
                scoped = GlassBackdropScope.of(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(identical(scoped, controller), isTrue);
    });

    testWidgets('FrozenBackdropView 映射绘制源边界子矩形无异常', (tester) async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 100, 100),
        ui.Paint()..color = const Color(0xFF112233),
      );
      final picture = recorder.endRecording();
      final image = picture.toImageSync(100, 100);
      picture.dispose();

      final snapshot = FrozenBackdropSnapshot.fromImage(
        image: image,
        pixelRatio: 1.0,
        sourceLogicalSize: const Size(100, 100),
      );
      addTearDown(snapshot.dispose);

      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 100,
              height: 100,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    key: boundaryKey,
                    child: const ColoredBox(color: Color(0xFF000000)),
                  ),
                  Positioned(
                    left: 10,
                    top: 60,
                    width: 80,
                    height: 30,
                    child: FrozenBackdropView(
                      snapshot: snapshot,
                      sourceBoundaryKey: boundaryKey,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.byType(FrozenBackdropView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('F3 replay 单槽 — gate-rise 即刻垫底与原位换图', () {
    test('释放后再次 acquire 即 ready（replay 帧垫底）+ 重捕就绪原位换图', () async {
      var disposeCalls = 0;
      final first = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => disposeCalls++,
      );
      final second = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => disposeCalls++,
      );
      final snapshots = [first, second];
      var captureCalls = 0;
      final controller = makeController(
        captureFn: (_, _) async {
          final i = captureCalls++;
          return i < snapshots.length ? snapshots[i] : null;
        },
      );
      addTearDown(controller.dispose);

      // 第一轮：fresh 捕获 → finalize 即入 replay 槽（held 期间同帧引用）。
      final lease1 = controller.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});
      expect(lease1.state, GlassBackdropLeaseState.ready);
      expect(
        controller.hasReplayForTesting(GlassTier.normal),
        isTrue,
        reason: 'finalize 成功即入 replay 槽（与活跃帧同实例，零额外内存）',
      );
      lease1.release();
      expect(controller.hasReplayForTesting(GlassTier.normal), isTrue);

      // 第二轮：replay 即刻 ready（无 awaiting 窗）+ 重捕在途。
      final lease2 = controller.acquire(GlassTier.normal);
      expect(
        lease2.state,
        GlassBackdropLeaseState.ready,
        reason: 'F3：replay 帧即刻垫底，无实时 blur 窗',
      );
      expect(identical(lease2.snapshot, first), isTrue);
      expect(captureCalls, 2, reason: 'replay 垫底的同时重捕已在途');
      await Future<void>.microtask(() {});

      // 重捕就绪 → 原位换图：新帧在场、旧 replay 帧释放、replay 槽替换。
      expect(lease2.state, GlassBackdropLeaseState.ready);
      expect(identical(lease2.snapshot, second), isTrue);
      expect(disposeCalls, 1, reason: '旧 replay 帧（first）换新即弃');
      expect(controller.hasReplayForTesting(GlassTier.normal), isTrue);
      lease2.release();
      expect(disposeCalls, 1, reason: 'second 转存 replay 槽');
      controller.dispose();
      expect(disposeCalls, 2, reason: 'dispose 兜底释放 replay 槽（second）');
    });
  });

  group('F2 resize 会话级重捕', () {
    test('会话 id 变化触发重捕换图；重捕失败保旧帧垫底且诊断照记', () async {
      var disposeCalls = 0;
      final sessionKey = ValueNotifier<int>(0);
      addTearDown(sessionKey.dispose);
      final first = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
        onDispose: () => disposeCalls++,
      );
      var captureCalls = 0;
      var failNext = false;
      final controller = makeController(
        captureFn: (_, _) async {
          captureCalls++;
          if (failNext) throw Exception('refresh-capture-error');
          return first;
        },
      );
      addTearDown(controller.dispose);
      controller.attachResizeSessionListenable(sessionKey);

      final lease = controller.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});
      expect(lease.state, GlassBackdropLeaseState.ready);
      expect(captureCalls, 1);

      // 新缩放会话起手 → 活跃会话重捕。
      sessionKey.value = 1;
      expect(captureCalls, 2, reason: '会话级刷新即刻触发');
      await Future<void>.microtask(() {}); // 让 value=1 重捕结算（防重入复位）
      // 重捕失败（保旧帧垫底，不进失败态，诊断 warn 照记）。
      failNext = true;
      sessionKey.value = 2;
      await Future<void>.microtask(() {});
      expect(lease.state, GlassBackdropLeaseState.ready, reason: '保旧帧垫底');
      expect(lease.failureReason, isNull, reason: '租约不进失败态');
      expect(
        sink.records
            .where((r) => r.msg == GlassBackdropScopeController.failureLogEvent)
            .isNotEmpty,
        isTrue,
        reason: '重捕失败诊断照记（诚实性在诊断面）',
      );
      // 恢复成功 → 换图。
      failNext = false;
      sessionKey.value = 3;
      await Future<void>.microtask(() {});
      expect(identical(lease.snapshot, first), isTrue);
      expect(disposeCalls, 0);
    });

    test('awaiting 会话与会话刷新防重入：重复触发不叠加捕获', () async {
      final sessionKey = ValueNotifier<int>(0);
      addTearDown(sessionKey.dispose);
      final completer = Completer<FrozenBackdropSnapshot?>();
      var captureCalls = 0;
      final controller = makeController(
        captureFn: (_, _) {
          captureCalls++;
          return completer.future;
        },
      );
      addTearDown(controller.dispose);
      controller.attachResizeSessionListenable(sessionKey);

      final lease = controller.acquire(GlassTier.normal);
      expect(lease.state, GlassBackdropLeaseState.awaiting);
      // awaiting 期刷新跳过（已在捕获）；replay 无历史帧 → 保持 awaiting。
      sessionKey.value = 1;
      expect(captureCalls, 1, reason: '在途捕获防重入');
      expect(lease.state, GlassBackdropLeaseState.awaiting);
    });
  });

  group('P0 glass_freeze_trace 轨迹发射', () {
    List<Map<String, Object?>> phases(_RecordingLogSink sink) => sink.records
        .where((r) => r.msg == GlassBackdropScopeController.traceLogEvent)
        .map((r) => r.context ?? <String, Object?>{})
        .toList();

    test('acquireFresh→captureReady→releaseReplay 全链路事件带上下文', () async {
      var captureCalls = 0;
      final controller = makeController(
        captureFn: (_, _) async {
          captureCalls++;
          return FrozenBackdropSnapshot.forTesting(
            width: physicalWidth,
            height: physicalHeight,
            pixelRatio: pixelRatio,
            sourceLogicalSize: logicalSize,
          );
        },
      );
      addTearDown(controller.dispose);

      final lease = controller.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});
      lease.release();

      final phaseNames = phases(sink)
          .map((Map<String, Object?> c) => c['phase'])
          .toList();
      expect(
        phaseNames,
        containsAll(<String?>['acquireFresh', 'captureReady']),
      );
      expect(phaseNames.last, 'releaseReplay');
      final ready = phases(sink)
          .firstWhere((Map<String, Object?> c) => c['phase'] == 'captureReady');
      expect(ready['tier'], 'normal');
      expect(ready['width'], physicalWidth);
      expect(ready['height'], physicalHeight);
      expect(ready['refresh'], isFalse);
      expect(ready['latencyMs'], isA<int>());
      expect(
        sink.records
            .where((r) => r.msg == GlassBackdropScopeController.traceLogEvent)
            .last
            .level,
        LogLevel.debug,
        reason: 'P0 轨迹走 debug 级（Release 自动 no-op）',
      );
      expect(captureCalls, 1);
    });

    test('refreshStart/captureKeptPrevious 事件携带会话与 reason 上下文', () async {
      final sessionKey = ValueNotifier<int>(0);
      addTearDown(sessionKey.dispose);
      final good = FrozenBackdropSnapshot.forTesting(
        width: physicalWidth,
        height: physicalHeight,
        pixelRatio: pixelRatio,
        sourceLogicalSize: logicalSize,
      );
      var failNext = false;
      final controller = makeController(
        captureFn: (_, _) async {
          if (failNext) throw Exception('trace-refresh-error');
          return good;
        },
      );
      addTearDown(controller.dispose);
      controller.attachResizeSessionListenable(sessionKey);

      final lease = controller.acquire(GlassTier.normal);
      await Future<void>.microtask(() {});
      failNext = true;
      sessionKey.value = 1;
      await Future<void>.microtask(() {});

      final phaseNames = phases(sink)
          .map((Map<String, Object?> c) => c['phase'])
          .toList();
      expect(phaseNames, contains('refreshStart'));
      expect(phaseNames.last, 'captureKeptPrevious');
      final kept = phases(sink).last;
      expect(kept['reason'], 'exception');
      expect(kept['tier'], 'normal');
      expect(lease.state, GlassBackdropLeaseState.ready);
    });
  });

  group('F1 frozenPaintParts 1:1 anchored 几何', () {
    test('恰好覆盖：仅核心区无条带', () {
      final parts = FrozenBackdropView.frozenPaintParts(
        selfSize: const Size(100, 100),
        selfGlobal: Offset.zero,
        sourceGlobal: Offset.zero,
        imageWidth: 100,
        imageHeight: 100,
        pixelRatio: 1.0,
      );
      expect(parts.length, 1);
      expect(parts.first.dst, const ui.Rect.fromLTWH(0, 0, 100, 100));
      expect(parts.first.src, const ui.Rect.fromLTWH(0, 0, 100, 100));
    });

    test('放大拖拽：右/下溢出产生边缘条带与角块（1:1 不放大核心）', () {
      final parts = FrozenBackdropView.frozenPaintParts(
        selfSize: const Size(150, 150),
        selfGlobal: Offset.zero,
        sourceGlobal: Offset.zero,
        imageWidth: 100,
        imageHeight: 100,
        pixelRatio: 1.0,
      );
      // 核心 + 右带 + 下带 + 右下角 = 4。
      expect(parts.length, 4);
      expect(parts[0].dst, const ui.Rect.fromLTWH(0, 0, 100, 100));
      expect(parts[1].src, const ui.Rect.fromLTWH(99, 0, 1, 100));
      expect(parts[1].dst, const ui.Rect.fromLTWH(100, 0, 50, 100));
      expect(parts[2].src, const ui.Rect.fromLTWH(0, 99, 100, 1));
      expect(parts[2].dst, const ui.Rect.fromLTWH(0, 100, 100, 50));
      expect(parts[3].src, const ui.Rect.fromLTWH(99, 99, 1, 1));
      expect(parts[3].dst, const ui.Rect.fromLTWH(100, 100, 50, 50));
    });

    test('偏移部分覆盖：面板右移 50px 后右溢出采样右缘线', () {
      final parts = FrozenBackdropView.frozenPaintParts(
        selfSize: const Size(100, 100),
        selfGlobal: const Offset(50, 0),
        sourceGlobal: Offset.zero,
        imageWidth: 100,
        imageHeight: 100,
        pixelRatio: 1.0,
      );
      // 核心在本地 (-50,0,100,100)：核心右缘贴合面板 50px 处，右溢 50px 采右缘。
      expect(parts.length, 2);
      expect(parts[0].dst, const ui.Rect.fromLTWH(-50, 0, 100, 100));
      expect(parts[1].src, const ui.Rect.fromLTWH(99, 0, 1, 100));
      expect(parts[1].dst, const ui.Rect.fromLTWH(50, 0, 50, 100));
    });

    test('dpr=2：物理图像按 1/2 逻辑比例锚定', () {
      final parts = FrozenBackdropView.frozenPaintParts(
        selfSize: const Size(400, 200),
        selfGlobal: Offset.zero,
        sourceGlobal: Offset.zero,
        imageWidth: 800,
        imageHeight: 400,
        pixelRatio: 2.0,
      );
      expect(parts.length, 1);
      expect(parts.first.dst, const ui.Rect.fromLTWH(0, 0, 400, 200));
    });

    test('零尺寸/不相交：空列表与满铺兜底', () {
      expect(
        FrozenBackdropView.frozenPaintParts(
          selfSize: Size.zero,
          selfGlobal: Offset.zero,
          sourceGlobal: Offset.zero,
          imageWidth: 100,
          imageHeight: 100,
          pixelRatio: 1.0,
        ),
        isEmpty,
      );
      final fallback = FrozenBackdropView.frozenPaintParts(
        selfSize: const Size(100, 100),
        selfGlobal: const Offset(500, 500),
        sourceGlobal: Offset.zero,
        imageWidth: 100,
        imageHeight: 100,
        pixelRatio: 1.0,
      );
      expect(fallback.length, 1);
      expect(fallback.first.dst, const ui.Rect.fromLTWH(0, 0, 100, 100));
    });
  });
}
