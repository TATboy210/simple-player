/// D-01 冻结毛玻璃快照基建 — 源边界捕获控制器 + 作用域 + 垫底绘制视图。
///
/// 交互门控上升沿对视频源 [RenderRepaintBoundary] 离屏捕获并按 [GlassTier] 同 sigma
/// 烘焙，交互期同档 [GlassBlurLayer] 共享复用（零背景采样），下降沿归零即释放。
/// 内存预算：单张约 `窗宽×窗高×DPR²×4B`，同档共享（≤2 张活跃），gate-fall 先回实时再
/// post-frame 释放；控制器 dispose 兜底释放全部在持与滞后图。
/// W4 sanity 门：异常/边界缺失/零尺寸/空图/物理尺寸不符（容差 0）一律失败并记 `reason`。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../kernel/diagnostics/kernel_logger.dart';
import 'glass_container.dart';

/// 捕获失败原因 — 写入结构化诊断日志的 `reason` 枚举。
enum GlassBackdropFailureReason {
  controllerDisposed,
  boundaryUnavailable,
  zeroSize,
  nullImage,
  sizeMismatch,
  exception,
}

/// 单次租约状态 — 驱动 [GlassBlurLayer] 的「保活→冻结→回实时 / 诚实降级」状态机。
enum GlassBackdropLeaseState { awaiting, ready, failed, released }

/// 将 filter 映射到 [GlassTier] 缓存单例族；非 GlassTier 滤镜返回 null。
GlassTier? resolveGlassTier(ui.ImageFilter? filter) =>
    (filter == null || identical(filter, GlassTier.normal.blurFilter))
    ? GlassTier.normal
    : (identical(filter, GlassTier.thin.blurFilter) ? GlassTier.thin : null);

/// 源边界几何与 DPR 快照 — 物理尺寸向上取整以对齐 SDK `OffsetLayer.toImage`。
final class GlassBackdropBoundaryInfo {
  const GlassBackdropBoundaryInfo({
    required this.logicalSize,
    required this.pixelRatio,
    this.boundary,
  });
  final Size logicalSize;
  final double pixelRatio;
  final RenderRepaintBoundary? boundary;
  int get expectedPhysicalWidth => (logicalSize.width * pixelRatio).ceil();
  int get expectedPhysicalHeight => (logicalSize.height * pixelRatio).ceil();
}

/// 捕获回调签名 — 生产走 `toImage` + 离屏 `saveLayer` 烘焙，测试注入确定性 Future。
typedef GlassBackdropCaptureFn = Future<FrozenBackdropSnapshot?> Function(
  GlassTier tier,
  GlassBackdropBoundaryInfo info,
);

/// 已烘焙的冻结底图句柄 — 包装 GPU [ui.Image] 与幂等释放钩子。
final class FrozenBackdropSnapshot {
  /// 生产构造：接管离屏烘焙产出的 [ui.Image] 所有权。
  FrozenBackdropSnapshot.fromImage({
    required ui.Image this.image,
    required this.pixelRatio,
    required this.sourceLogicalSize,
    this._onDispose,
  }) : width = image.width,
       height = image.height;

  /// 测试构造：无真实 GPU 图像时用于尺寸与释放计数确定性断言。
  @visibleForTesting
  FrozenBackdropSnapshot.forTesting({
    required this.width,
    required this.height,
    this.pixelRatio = 1.0,
    Size? sourceLogicalSize,
    this.image,
    this._onDispose,
  }) : sourceLogicalSize =
           sourceLogicalSize ?? Size(width / pixelRatio, height / pixelRatio);

  final ui.Image? image;
  final int width, height;
  final double pixelRatio;
  final Size sourceLogicalSize;
  final VoidCallback? _onDispose;
  bool _disposed = false;
  bool get isDisposed => _disposed;

  /// 幂等释放底层 GPU 图像 — 重复调用安全，避免二次 dispose。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    image?.dispose();
    _onDispose?.call();
  }
}

/// 单个消费面持有的冻结快照租约 — 经 [ChangeNotifier] 通知异步就绪或失败。
final class GlassBackdropLease extends ChangeNotifier {
  GlassBackdropLease._active(this._controller, _CaptureSession s)
    : _session = s,
      _state = s.state,
      _snapshot = s.snapshot;
  GlassBackdropLease._failed(this._failureReason)
    : _controller = null,
      _session = null,
      _state = GlassBackdropLeaseState.failed;

  final GlassBackdropScopeController? _controller;
  final _CaptureSession? _session;
  GlassBackdropLeaseState _state;
  FrozenBackdropSnapshot? _snapshot;
  GlassBackdropFailureReason? _failureReason;
  bool _released = false;

  GlassBackdropLeaseState get state => _state;
  FrozenBackdropSnapshot? get snapshot =>
      _state == GlassBackdropLeaseState.ready ? _snapshot : null;
  GlassBackdropFailureReason? get failureReason => _failureReason;
  bool get isReady =>
      _state == GlassBackdropLeaseState.ready && _snapshot != null;

  /// 主动释放租约（幂等）；引用计数归零时由控制器释放底层图像。
  void release() => _close(true);
  void _detach() => _close(false);

  void _close(bool notify) {
    if (_released) return;
    _released = true;
    _state = GlassBackdropLeaseState.released;
    _snapshot = null;
    final s = _session;
    final c = _controller;
    if (notify && s != null && c != null) c._releaseLease(this, s);
    super.dispose();
  }

  void _finish(
    GlassBackdropLeaseState next, {
    FrozenBackdropSnapshot? snap,
    GlassBackdropFailureReason? reason,
  }) {
    if (_released) return;
    _state = next;
    _snapshot = snap;
    _failureReason = reason;
    notifyListeners();
  }
}

final class _CaptureSession {
  _CaptureSession(this.tier, this.expectedInfo);
  final GlassTier tier;
  GlassBackdropBoundaryInfo expectedInfo;
  final List<GlassBackdropLease> leases = <GlassBackdropLease>[];
  GlassBackdropLeaseState state = GlassBackdropLeaseState.awaiting;
  FrozenBackdropSnapshot? snapshot;
  int refCount = 0;
  bool cancelled = false;
}

/// 冻结底图捕获控制器 — 统一协调同档多玻璃面的并发共享捕获与引用计数释放。
final class GlassBackdropScopeController {
  /// 结构化诊断事件名 — 捕获失败或 sanity 门未通过时写入 [KernelLogger]。
  static const String failureLogEvent = 'glass_backdrop_capture_failed';

  GlassBackdropScopeController({
    required this.boundaryKey,
    this._logger,
    @visibleForTesting this._captureFnForTesting,
    @visibleForTesting this._boundaryResolverForTesting,
  });

  /// 包裹视频渲染子树的源 [RepaintBoundary] 键（仅视频面，不含覆盖控制层）。
  final GlobalKey boundaryKey;
  final KernelLogger? _logger;
  final GlassBackdropCaptureFn? _captureFnForTesting;
  final GlassBackdropBoundaryInfo? Function()? _boundaryResolverForTesting;
  final Map<GlassTier, _CaptureSession> _slots = <GlassTier, _CaptureSession>{};
  bool _disposed = false;
  bool get isDisposed => _disposed;

  @visibleForTesting
  int activeRefCountForTesting(GlassTier tier) => _slots[tier]?.refCount ?? 0;

  /// 申请指定 [GlassTier] 的冻结底图租约（活跃窗口内共享，异常前提即刻失败）。
  GlassBackdropLease acquire(GlassTier tier) {
    if (_disposed) {
      return _failNow(tier, GlassBackdropFailureReason.controllerDisposed);
    }
    final existing = _slots[tier];
    if (existing != null && existing.state != GlassBackdropLeaseState.failed) {
      return _attach(existing);
    }
    final info = _resolveBoundary();
    if (info == null) {
      return _failNow(tier, GlassBackdropFailureReason.boundaryUnavailable);
    }
    if (info.logicalSize.width <= 0 || info.logicalSize.height <= 0) {
      return _failNow(tier, GlassBackdropFailureReason.zeroSize);
    }
    final session = _CaptureSession(tier, info);
    _slots[tier] = session;
    final lease = _attach(session);
    unawaited(_runCapture(session));
    return lease;
  }

  /// 幂等释放全部活跃会话与 GPU 图像；此后 [acquire] 一律安全失败。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final sessions = _slots.values.toList(growable: false);
    _slots.clear();
    for (final s in sessions) {
      s.cancelled = true;
      s.snapshot?.dispose();
      s.snapshot = null;
      for (final l in s.leases.toList(growable: false)) {
        l._detach();
      }
      s.leases.clear();
      s.refCount = 0;
    }
  }

  GlassBackdropLease _failNow(GlassTier t, GlassBackdropFailureReason r) {
    _logFailure(t, r);
    return GlassBackdropLease._failed(r);
  }

  GlassBackdropLease _attach(_CaptureSession s) {
    s.refCount++;
    final lease = GlassBackdropLease._active(this, s);
    s.leases.add(lease);
    return lease;
  }

  void _releaseLease(GlassBackdropLease lease, _CaptureSession s) {
    s.leases.remove(lease);
    if (s.refCount > 0) s.refCount--;
    if (s.refCount > 0) return;
    // 计数归零：无论在途还是已持图，立即摘槽并释放图像（防孤儿图，W4/I5）。
    s.cancelled = true;
    if (identical(_slots[s.tier], s)) _slots.remove(s.tier);
    s.snapshot?.dispose();
    s.snapshot = null;
  }

  GlassBackdropBoundaryInfo? _resolveBoundary() {
    final resolver = _boundaryResolverForTesting;
    if (resolver != null) return resolver();
    final ctx = boundaryKey.currentContext;
    final ro = ctx?.findRenderObject();
    if (ctx == null ||
        ro is! RenderRepaintBoundary ||
        !ro.attached ||
        !ro.hasSize) {
      return null;
    }
    final dpr = View.maybeOf(ctx)?.devicePixelRatio ?? 1.0;
    return GlassBackdropBoundaryInfo(
      logicalSize: ro.size,
      pixelRatio: dpr > 0 ? dpr : 1.0,
      boundary: ro,
    );
  }

  Future<void> _runCapture(_CaptureSession s) async {
    const exc = GlassBackdropFailureReason.exception;
    try {
      final fn = _captureFnForTesting;
      final img = fn != null
          ? await fn(s.tier, s.expectedInfo)
          : await _captureAndBake(s);
      _finalize(s, img);
    } on Exception catch (e) {
      _fail(s, exc, detail: '$e');
    } on FlutterError catch (e) {
      _fail(s, exc, detail: e.message);
    } on StateError catch (e) {
      _fail(s, exc, detail: e.message);
    }
  }

  void _finalize(_CaptureSession s, FrozenBackdropSnapshot? img) {
    if (s.cancelled || _disposed) {
      img?.dispose();
      return;
    }
    if (img == null) return _fail(s, GlassBackdropFailureReason.nullImage);
    final expW = s.expectedInfo.expectedPhysicalWidth;
    final expH = s.expectedInfo.expectedPhysicalHeight;
    if (img.width != expW || img.height != expH) {
      final extra = <String, Object?>{
        'expectedWidth': expW,
        'expectedHeight': expH,
        'actualWidth': img.width,
        'actualHeight': img.height,
      };
      img.dispose();
      return _fail(s, GlassBackdropFailureReason.sizeMismatch, extra: extra);
    }
    s.snapshot = img;
    s.state = GlassBackdropLeaseState.ready;
    for (final l in s.leases.toList(growable: false)) {
      l._finish(GlassBackdropLeaseState.ready, snap: img);
    }
  }

  /// 生产管线：帧尾可绘 → `toImage` → 离屏 `saveLayer` 烘焙 → `toImageSync`。
  Future<FrozenBackdropSnapshot?> _captureAndBake(_CaptureSession s) async {
    final b = s.expectedInfo.boundary;
    if (b == null || !b.attached) return null;
    // 脏边界等到帧尾完成绘制再调 toImage，避免 debug 触发 !debugNeedsPaint 断言。
    if (b.debugNeedsPaint) await SchedulerBinding.instance.endOfFrame;
    if (s.cancelled || _disposed || !b.attached || !b.hasSize) return null;
    final liveSize = b.size;
    if (b.debugNeedsPaint || liveSize.isEmpty) return null;
    final dpr = s.expectedInfo.pixelRatio;
    s.expectedInfo = GlassBackdropBoundaryInfo(
      logicalSize: liveSize,
      pixelRatio: dpr,
      boundary: b,
    );
    final raw = await b.toImage(pixelRatio: dpr);
    if (s.cancelled || _disposed) {
      raw.dispose();
      return null;
    }
    return _bakeBlur(raw, s.tier, dpr, liveSize);
  }

  FrozenBackdropSnapshot _bakeBlur(
    ui.Image raw,
    GlassTier tier,
    double dpr,
    Size logicalSize,
  ) {
    ui.Picture? pic;
    try {
      final bounds =
          Offset.zero & Size(raw.width.toDouble(), raw.height.toDouble());
      final sigma = tier.sigma * dpr;
      final filter = ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: ui.TileMode.clamp,
      );
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec, bounds);
      // 离屏烘焙等价原语：saveLayer+imageFilter 绘原图，边缘 clamp 防暗边渗入。
      canvas.saveLayer(bounds, ui.Paint()..imageFilter = filter);
      canvas.drawImageRect(raw, bounds, bounds, ui.Paint());
      canvas.restore();
      pic = rec.endRecording();
      return FrozenBackdropSnapshot.fromImage(
        image: pic.toImageSync(raw.width, raw.height),
        pixelRatio: dpr,
        sourceLogicalSize: logicalSize,
      );
    } finally {
      pic?.dispose();
      raw.dispose();
    }
  }

  void _fail(
    _CaptureSession s,
    GlassBackdropFailureReason reason, {
    String? detail,
    Map<String, Object?>? extra,
  }) {
    if (identical(_slots[s.tier], s)) _slots.remove(s.tier);
    s.state = GlassBackdropLeaseState.failed;
    s.refCount = 0;
    if (!s.cancelled && !_disposed) {
      _logFailure(s.tier, reason, detail: detail, extra: extra);
      for (final l in s.leases.toList(growable: false)) {
        l._finish(GlassBackdropLeaseState.failed, reason: reason);
      }
    }
    s.leases.clear();
  }

  void _logFailure(
    GlassTier tier,
    GlassBackdropFailureReason reason, {
    String? detail,
    Map<String, Object?>? extra,
  }) {
    final log =
        _logger ?? (KernelLoggerImpl.isInitialized ? KernelLogger.I : null);
    log?.warn(
      failureLogEvent,
      context: <String, Object?>{
        'reason': reason.name,
        'tier': tier.name,
        'detail': ?detail,
        ...?extra,
      },
    );
  }
}

/// 冻结底图捕获作用域 — 使任意深度的 [GlassBlurLayer] 经 `context` 自动发现控制器。
class GlassBackdropScope extends InheritedWidget {
  const GlassBackdropScope({
    super.key,
    required this.controller,
    required super.child,
  });
  final GlassBackdropScopeController controller;

  /// 查找最近的捕获控制器；未接作用域时返回 null（调用面保持原有降级行为）。
  static GlassBackdropScopeController? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<GlassBackdropScope>()
      ?.controller;

  @override
  bool updateShouldNotify(GlassBackdropScope oldWidget) =>
      !identical(controller, oldWidget.controller);
}

/// 冻结底图垫底视图 — 单子 [RenderProxyBox]，按全局几何差将烘焙图子矩形映射至自身。
class FrozenBackdropView extends SingleChildRenderObjectWidget {
  const FrozenBackdropView({
    super.key,
    required this.snapshot,
    this.sourceBoundaryKey,
    super.child,
  });
  final FrozenBackdropSnapshot snapshot;
  final GlobalKey? sourceBoundaryKey;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFrozenBackdrop(snapshot, sourceBoundaryKey);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    if (renderObject is _RenderFrozenBackdrop) {
      renderObject.update(snapshot, sourceBoundaryKey);
    }
  }
}

final class _RenderFrozenBackdrop extends RenderProxyBox {
  _RenderFrozenBackdrop(this._snapshot, this._sourceBoundaryKey);
  FrozenBackdropSnapshot _snapshot;
  GlobalKey? _sourceBoundaryKey;

  void update(FrozenBackdropSnapshot snapshot, GlobalKey? key) {
    if (identical(_snapshot, snapshot) && identical(_sourceBoundaryKey, key)) {
      return;
    }
    _snapshot = snapshot;
    _sourceBoundaryKey = key;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final img = _snapshot.image;
    if (img != null && !_snapshot.isDisposed && !size.isEmpty) {
      final src = _sourceRect(img.width.toDouble(), img.height.toDouble());
      if (src != null) {
        final paint = ui.Paint()..filterQuality = ui.FilterQuality.low;
        context.canvas.drawImageRect(img, src, offset & size, paint);
      }
    }
    super.paint(context, offset);
  }

  ui.Rect? _sourceRect(double w, double h) {
    if (w <= 0 || h <= 0) return null;
    var srcOrigin = Offset.zero;
    var srcSize = _snapshot.sourceLogicalSize;
    final ro = _sourceBoundaryKey?.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize) {
      srcOrigin = ro.localToGlobal(Offset.zero);
      if (!ro.size.isEmpty) srcSize = ro.size;
    }
    if (srcSize.width <= 0 || srcSize.height <= 0) {
      return ui.Rect.fromLTWH(0, 0, w, h);
    }
    // 拖拽缩放期纯 paint 比例跟随，零重捕；clamp 防越界。
    final o = localToGlobal(Offset.zero) - srcOrigin;
    final sx = w / srcSize.width;
    final sy = h / srcSize.height;
    final l = (o.dx * sx).clamp(0.0, w);
    final t = (o.dy * sy).clamp(0.0, h);
    final r = ((o.dx + size.width) * sx).clamp(0.0, w);
    final b = ((o.dy + size.height) * sy).clamp(0.0, h);
    return (r > l && b > t) ? ui.Rect.fromLTRB(l, t, r, b) : null;
  }
}
