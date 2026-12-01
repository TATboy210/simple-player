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
      expect(disposeCalls, 1, reason: '引用计数归零立即释放图像');
      expect(snapshot.isDisposed, isTrue);
      expect(controller.activeRefCountForTesting(GlassTier.normal), 0);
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

      // 二方释放：计数 1→0，图像释放
      leaseB.release();
      expect(disposeCalls, 1);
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
      expect(disposeCalls, 1);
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
      expect(pairDisposed, 1);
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
}
