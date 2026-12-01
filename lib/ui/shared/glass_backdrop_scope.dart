/// D-01 冻结毛玻璃快照基建 — 源边界捕获控制器 + 作用域 + 垫底绘制视图。
///
/// 交互门控上升沿对视频源 [RenderRepaintBoundary] 离屏捕获并按 [GlassTier] 同 sigma
/// 烘焙，交互期同档 [GlassBlurLayer] 共享复用（零背景采样），下降沿归零即释放。
/// 内存预算：单张约 `窗宽×窗高×DPR²×4B`，同档共享（≤2 张活跃）+ replay 单槽
/// （per-tier ≤1 张，gate-fall 转存、gate-rise 即刻垫底、换新即弃旧），gate-fall
/// 活跃图转存 replay（2026-12-01 裁决 F3）；控制器 dispose 兜底释放全部在持、
/// replay 与滞后图。
/// W4 sanity 门：异常/边界缺失/零尺寸/空图/物理尺寸不符（容差 0）一律失败并记 `reason`。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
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

  /// F2 重捕在途标志 — 防重入（replay/旧帧继续垫底直至换图）。
  bool refreshing = false;
}

/// 冻结底图捕获控制器 — 统一协调同档多玻璃面的并发共享捕获与引用计数释放。
///
/// 2026-12-01 裁决增补（D-02 视觉规格统一修复包）：
/// - **F2 会话级刷新**：注入 [resizeSessionListenable]（窗口 resize 会话 id），
///   每次新缩放会话起手对活跃会话发起重捕——冻结帧在拖拽起手即对齐当前窗口；
/// - **F3 replay 单槽**：租约归零不再直接 dispose 底图，而是转存 per-tier 单槽
///   replay（换新即弃旧）；再次 gate-rise 时以 replay 帧即刻垫底（awaiting 实时
///   blur 窗仅在控制器生命周期内首次捕获存在），重捕就绪后原位换图；
/// - **P0 轨迹**：[traceLogEvent] 结构化事件记录 acquire/ready/kept/release
///   全链路（诊断取证面，第三轮验证的判别依据）。
/// 内存预算：每档活跃 ≤2 张 + replay 单槽 ≤1 张（换新即弃旧），dispose 全清。
final class GlassBackdropScopeController {
  /// 结构化诊断事件名 — 捕获失败或 sanity 门未通过时写入 [KernelLogger]。
  static const String failureLogEvent = 'glass_backdrop_capture_failed';

  /// P0 轨迹事件名 — 冻结状态机全链路结构化事件（acquire/ready/kept/release）。
  static const String traceLogEvent = 'glass_freeze_trace';

  GlassBackdropScopeController({
    required this.boundaryKey,
    this._logger,
    @visibleForTesting this._captureFnForTesting,
    @visibleForTesting this._boundaryResolverForTesting,
  });

  /// 包裹视频渲染子树的源 [RenderRepaintBoundary] 键（仅视频面，不含覆盖控制层）。
  final GlobalKey boundaryKey;

  /// 窗口 resize 会话 id 源（F2）— 值变化即对新会话起手的活跃冻结帧发起重捕。
  /// WindowService 可在宿主 didUpdateWidget 中替换，故走显式重挂而非构造注入。
  ValueListenable<int>? _resizeSessionListenable;
  final KernelLogger? _logger;
  final GlassBackdropCaptureFn? _captureFnForTesting;
  final GlassBackdropBoundaryInfo? Function()? _boundaryResolverForTesting;
  final Map<GlassTier, _CaptureSession> _slots = <GlassTier, _CaptureSession>{};

  /// F3 replay 单槽（per-tier ≤1 张）— gate-fall 转存、gate-rise 即刻垫底。
  final Map<GlassTier, FrozenBackdropSnapshot> _replay =
      <GlassTier, FrozenBackdropSnapshot>{};
  bool _disposed = false;
  bool get isDisposed => _disposed;

  @visibleForTesting
  int activeRefCountForTesting(GlassTier tier) => _slots[tier]?.refCount ?? 0;

  @visibleForTesting
  bool hasReplayForTesting(GlassTier tier) => _replay[tier] != null;

  /// F2 接线 — 重挂 resize 会话 id 源（宿主 initState / windowService 替换共用）。
  void attachResizeSessionListenable(ValueListenable<int>? listenable) {
    if (identical(_resizeSessionListenable, listenable)) return;
    _resizeSessionListenable?.removeListener(_onResizeSessionChanged);
    _resizeSessionListenable = listenable;
    listenable?.addListener(_onResizeSessionChanged);
  }

  /// F2 — resize 会话起手：对全部活跃（被持有且已就绪）会话发起重捕。
  /// awaiting 会话跳过（已在捕获）；失败语义见 [_runCapture] keepPrevious。
  void refreshActiveSessions() {
    if (_disposed) return;
    for (final s in _slots.values) {
      if (s.refCount <= 0 || s.refreshing) continue;
      if (s.state != GlassBackdropLeaseState.ready) continue;
      s.refreshing = true;
      _trace(
        'refreshStart',
        tier: s.tier,
        context: <String, Object?>{
          'sessionKey': _resizeSessionListenable?.value,
        },
      );
      unawaited(_runCapture(s, keepPrevious: true));
    }
  }

  void _onResizeSessionChanged() => refreshActiveSessions();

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
    final replay = _replay[tier];
    if (replay != null) {
      // F3：replay 帧即刻垫底（ready 态），重捕就绪后原位换图——无实时 blur 窗。
      session
        ..snapshot = replay
        ..state = GlassBackdropLeaseState.ready;
      _trace('acquireReplay', tier: tier);
    } else {
      _trace('acquireFresh', tier: tier);
    }
    _slots[tier] = session;
    final lease = _attach(session);
    unawaited(_runCapture(session, keepPrevious: replay != null));
    return lease;
  }

  /// 幂等释放全部活跃会话、replay 槽与 GPU 图像；此后 [acquire] 一律安全失败。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _resizeSessionListenable?.removeListener(_onResizeSessionChanged);
    _resizeSessionListenable = null;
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
    for (final img in _replay.values) {
      img.dispose();
    }
    _replay.clear();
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
    // 计数归零：立即摘槽；持图转存 replay 单槽（F3，换新即弃旧）而非直接
    // dispose——下一轮 gate-rise 即刻垫底，消除交互期实时 blur 窗与源切换 pop。
    // 在途捕获仍按 cancelled 即弃（ finalize 路径兜底 dispose，防孤儿图）。
    s.cancelled = true;
    s.refreshing = false;
    if (identical(_slots[s.tier], s)) _slots.remove(s.tier);
    final held = s.snapshot;
    if (held != null) {
      final prev = _replay[s.tier];
      _replay[s.tier] = held;
      if (prev != null && !identical(prev, held)) prev.dispose();
      _trace('releaseReplay', tier: s.tier);
    } else {
      _trace('release', tier: s.tier);
    }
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

  Future<void> _runCapture(
    _CaptureSession s, {
    required bool keepPrevious,
  }) async {
    const exc = GlassBackdropFailureReason.exception;
    final sw = Stopwatch()..start();
    _trace(
      'captureStart',
      tier: s.tier,
      context: <String, Object?>{'refresh': keepPrevious},
    );
    try {
      final fn = _captureFnForTesting;
      final img = fn != null
          ? await fn(s.tier, s.expectedInfo)
          : await _captureAndBake(s);
      _finalize(
        s,
        img,
        keepPrevious: keepPrevious,
        latencyMs: sw.elapsedMilliseconds,
      );
    } on Exception catch (e) {
      _captureFailed(s, exc, keepPrevious: keepPrevious, detail: '$e');
    } on FlutterError catch (e) {
      _captureFailed(s, exc, keepPrevious: keepPrevious, detail: e.message);
    } on StateError catch (e) {
      _captureFailed(s, exc, keepPrevious: keepPrevious, detail: e.message);
    }
  }

  /// 捕获完成结算 — [keepPrevious] 为真时（F2 重捕 / F3 replay 垫底会话）
  /// 失败与 sanity 未过均**保留旧帧继续垫底**（诚实性在诊断面：reason 照记），
  /// 成功则原位换图并替换 replay 单槽；[keepPrevious] 为假时维持既有失败语义。
  void _finalize(
    _CaptureSession s,
    FrozenBackdropSnapshot? img, {
    required bool keepPrevious,
    required int latencyMs,
  }) {
    if (s.cancelled || _disposed) {
      img?.dispose();
      return;
    }
    final expW = s.expectedInfo.expectedPhysicalWidth;
    final expH = s.expectedInfo.expectedPhysicalHeight;
    if (img == null) {
      _captureFailed(
        s,
        GlassBackdropFailureReason.nullImage,
        keepPrevious: keepPrevious,
      );
      return;
    }
    if (img.width != expW || img.height != expH) {
      final extra = <String, Object?>{
        'expectedWidth': expW,
        'expectedHeight': expH,
        'actualWidth': img.width,
        'actualHeight': img.height,
      };
      img.dispose();
      _captureFailed(
        s,
        GlassBackdropFailureReason.sizeMismatch,
        keepPrevious: keepPrevious,
        extra: extra,
      );
      return;
    }
    // 成功：原位换图（旧帧 = replay/旧底图，先重指再释放，杜绝悬空引用）。
    final old = s.snapshot;
    final prevReplay = _replay[s.tier];
    s.snapshot = img;
    s.state = GlassBackdropLeaseState.ready;
    s.refreshing = false;
    _replay[s.tier] = img;
    for (final l in s.leases.toList(growable: false)) {
      l._finish(GlassBackdropLeaseState.ready, snap: img);
    }
    if (old != null && !identical(old, img)) old.dispose();
    if (prevReplay != null &&
        !identical(prevReplay, old) &&
        !identical(prevReplay, img)) {
      prevReplay.dispose();
    }
    _trace(
      'captureReady',
      tier: s.tier,
      context: <String, Object?>{
        'latencyMs': latencyMs,
        'width': img.width,
        'height': img.height,
        'refresh': keepPrevious,
        'refCount': s.refCount,
      },
    );
  }

  /// 捕获失败统一入口 — [keepPrevious] 时保旧帧垫底（诊断照记不降透明）。
  void _captureFailed(
    _CaptureSession s,
    GlassBackdropFailureReason reason, {
    required bool keepPrevious,
    String? detail,
    Map<String, Object?>? extra,
  }) {
    if (keepPrevious && s.snapshot != null && !s.cancelled && !_disposed) {
      s.refreshing = false;
      _logFailure(s.tier, reason, detail: detail, extra: extra);
      _trace(
        'captureKeptPrevious',
        tier: s.tier,
        context: <String, Object?>{'reason': reason.name},
      );
      return;
    }
    _fail(s, reason, detail: detail, extra: extra);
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

  /// P0 轨迹 — 冻结状态机结构化事件（debug 级；诊断取证与验证轮判别依据）。
  void _trace(String phase, {GlassTier? tier, Map<String, Object?>? context}) {
    final log =
        _logger ?? (KernelLoggerImpl.isInitialized ? KernelLogger.I : null);
    log?.debug(
      traceLogEvent,
      context: <String, Object?>{
        'phase': phase,
        'tier': ?tier?.name,
        ...?context,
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

/// 冻结底图垫底视图 — 单子 [RenderProxyBox]，1:1 anchored 采样 + 边缘延展。
///
/// F1（2026-12-01 裁决）：烘焙图按原生像素比例（1 图像像素 = 1/[pixelRatio] 逻辑
/// 像素）钉在源边界全局原点上——拖拽缩放期仅纯 paint 平移跟随，**零缩放重采样**
/// （颜色场稳定，A1 根因消除）；面板溢出源图覆盖区的部分以图像边缘 1px 列/行
/// 延展补齐（blur 烘焙后边缘平滑，视觉无缝）。
class FrozenBackdropView extends SingleChildRenderObjectWidget {
  const FrozenBackdropView({
    super.key,
    required this.snapshot,
    this.sourceBoundaryKey,
    super.child,
  });
  final FrozenBackdropSnapshot snapshot;
  final GlobalKey? sourceBoundaryKey;

  /// F1 纯几何 — 核心 1:1 覆盖区 + 边缘/四角延展条带（dst 本地坐标，src 图像坐标）。
  /// 供 painter 与单测共用；异常几何（零尺寸/不相交）退化为满铺拉伸兜底。
  @visibleForTesting
  static List<({ui.Rect src, ui.Rect dst})> frozenPaintParts({
    required Size selfSize,
    required Offset selfGlobal,
    required Offset sourceGlobal,
    required int imageWidth,
    required int imageHeight,
    required double pixelRatio,
  }) {
    if (selfSize.isEmpty ||
        pixelRatio <= 0 ||
        imageWidth <= 0 ||
        imageHeight <= 0) {
      return const <({ui.Rect src, ui.Rect dst})>[];
    }
    final clip = Offset.zero & selfSize;
    final srcUnit = 1.0 / pixelRatio;
    final srcFull = ui.Rect.fromLTWH(
      0,
      0,
      imageWidth.toDouble(),
      imageHeight.toDouble(),
    );
    final core = (sourceGlobal - selfGlobal) & srcFull.size / pixelRatio;
    if (!core.overlaps(clip)) {
      return <({ui.Rect src, ui.Rect dst})>[(src: srcFull, dst: clip)];
    }
    final lx = core.left.clamp(clip.left, clip.right);
    final rx = core.right.clamp(clip.left, clip.right);
    final ty = core.top.clamp(clip.top, clip.bottom);
    final by = core.bottom.clamp(clip.top, clip.bottom);
    final parts = <({ui.Rect src, ui.Rect dst})>[(src: srcFull, dst: core)];
    final colL = ui.Rect.fromLTWH(0, 0, srcUnit, srcFull.height);
    final colR = ui.Rect.fromLTWH(
      srcFull.right - srcUnit,
      0,
      srcUnit,
      srcFull.height,
    );
    final rowT = ui.Rect.fromLTWH(0, 0, srcFull.width, srcUnit);
    final rowB = ui.Rect.fromLTWH(
      0,
      srcFull.bottom - srcUnit,
      srcFull.width,
      srcUnit,
    );
    // 四向条带：clip 溢出核心区的边缘带（中带段），采样对应整缘 1px 线。
    if (clip.left < lx) {
      parts.add((src: colL, dst: ui.Rect.fromLTRB(clip.left, ty, lx, by)));
    }
    if (clip.right > rx) {
      parts.add((src: colR, dst: ui.Rect.fromLTRB(rx, ty, clip.right, by)));
    }
    if (clip.top < ty) {
      parts.add((src: rowT, dst: ui.Rect.fromLTRB(lx, clip.top, rx, ty)));
    }
    if (clip.bottom > by) {
      parts.add((src: rowB, dst: ui.Rect.fromLTRB(lx, by, rx, clip.bottom)));
    }
    // 四角：双向溢出区，采样对应角像素块（blur 烘焙后角块平滑无缝）。
    if (clip.left < lx && clip.top < ty) {
      parts.add((
        src: ui.Rect.fromLTWH(0, 0, srcUnit, srcUnit),
        dst: ui.Rect.fromLTRB(clip.left, clip.top, lx, ty),
      ));
    }
    if (clip.right > rx && clip.top < ty) {
      parts.add((
        src: ui.Rect.fromLTWH(srcFull.right - srcUnit, 0, srcUnit, srcUnit),
        dst: ui.Rect.fromLTRB(rx, clip.top, clip.right, ty),
      ));
    }
    if (clip.left < lx && clip.bottom > by) {
      parts.add((
        src: ui.Rect.fromLTWH(0, srcFull.bottom - srcUnit, srcUnit, srcUnit),
        dst: ui.Rect.fromLTRB(clip.left, by, lx, clip.bottom),
      ));
    }
    if (clip.right > rx && clip.bottom > by) {
      parts.add((
        src: ui.Rect.fromLTWH(
          srcFull.right - srcUnit,
          srcFull.bottom - srcUnit,
          srcUnit,
          srcUnit,
        ),
        dst: ui.Rect.fromLTRB(rx, by, clip.right, clip.bottom),
      ));
    }
    return parts;
  }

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
      // 源边界当前全局原点（拖拽缩放期逐帧跟随；缺失时退化为画布原点）。
      var sourceGlobal = Offset.zero;
      final ro = _sourceBoundaryKey?.currentContext?.findRenderObject();
      if (ro is RenderBox && ro.attached) {
        sourceGlobal = ro.localToGlobal(Offset.zero);
      }
      final paint = ui.Paint()..filterQuality = ui.FilterQuality.low;
      for (final part in FrozenBackdropView.frozenPaintParts(
        selfSize: size,
        selfGlobal: localToGlobal(Offset.zero),
        sourceGlobal: sourceGlobal,
        imageWidth: img.width,
        imageHeight: img.height,
        pixelRatio: _snapshot.pixelRatio,
      )) {
        context.canvas.drawImageRect(
          img,
          part.src,
          part.dst.shift(offset),
          paint,
        );
      }
    }
    super.paint(context, offset);
  }
}
