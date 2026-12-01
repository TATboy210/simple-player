import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable, kReleaseMode;
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import 'glass_backdrop_scope.dart';
import 'glass_container.dart';

/// 统一玻璃模糊层 — ClipRRect + 模糊层 + D-01 冻结快照门控收敛点 (v0.0.8.2 → Phase 9)。
///
/// Unified glass blur layer — single gating funnel for all raw backdrop blur
/// sites (control bar / panels / dialogs / menus).
///
/// D-01 冻结快照策略（取代旧版「交互期停用即透明」语义）：
/// - 接入 [GlassBackdropScope] 且滤镜属 [GlassTier] 缓存单例族时：门控上升沿
///   （`suspend` 拖进度条或 `resizing` 拖拽缩放 `0→1`）经 `scope.acquire` 异步捕获
///   一帧离屏模糊底图；捕获在途保持实时模糊（零透明闪烁窗）；就绪后切入冻结态
///   （底层 [FrozenBackdropView] 垫底 + 实时模糊层 `enabled=false` 零背景采样）；
///   门控下降沿先当帧恢复实时模糊，再于 post-frame 调 `release` 归零释放图像。
/// - 捕获失败（边界缺失/异常/零尺寸/W4 sanity 门未通过）时保持实时模糊（真实玻璃），
///   控制器写入结构化诊断（reason 字段）；交互期透明降级已退役（2026-12-01 用户目检
///   指令：面板向控制栏设计看齐，玻璃全程在档）。未接入作用域的调用面维持原合取
///   门控行为（含透明降级），逐字节等价。
/// - 结构恒常与零重建契约：外层拓扑与单模糊层实例恒常（`findsOneWidget` 与 child
///   element identity 保持），child 外层恒包 [RepaintBoundary] 且作为常量子树透传。
/// - 与 [GlassContainer] 分工及 bar 视觉恒定契约（438e76a9）不变：控制栏不传
///   [resizing]，resize 期维持实时模糊，仅 scrub 挂起时走冻结快照。
/// - **面板 resize 门控退役（2026-12-01 用户三轮裁决）**：playlist/settings
///   面板不再传 [resizing]——resize 期 live blur 同控制栏（视觉稳定优先于
///   性能微优化；冻结底图在播放视频 + 连续几何变化下无法同时满足颜色稳定
///   与零位移）；[resizing] 参数保留为通用层契约（生产调用面已退役），
///   冻结快照生产服务域收窄为 scrub（F1 世界锚定在 scrub 域恰好正确）。
/// - **O2 分组模糊治理（#191207 / FE-SMOOTH-01）**：实时模糊构造面使用
///   [BackdropFilter.grouped]，就近查找祖先 [BackdropGroup] 共享 [BackdropKey]；
///   同 key + 相同无界滤镜（[GlassTier] 缓存单例无 bounds）且互不重叠的玻璃面
///   由引擎共享 backdrop 采样并可合并模糊 pass。无 [BackdropGroup] 祖先时自动
///   回退为 `backdropKey == null` 非分组路径，单测与独立调用面零异常。
class GlassBlurLayer extends StatefulWidget {
  const GlassBlurLayer({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.filter,
    this.opacity,
    this.suspend,
    this.resizing,
    this.enabled = true,
  });

  /// 测试覆盖开关 — 仅非 Release 生效，用于验证 `Tokens.blurDisabled` 编译开关等价行为。
  @visibleForTesting
  static bool? debugBlurDisabledOverride;

  /// 玻璃面内容 — build 期间作为常量子树传入 AnimatedBuilder，
  /// 门控翻转不重建此子树。
  final Widget child;

  /// 模糊区域圆角裁剪 — blur 面积与圆角外的采样一并排除。
  final BorderRadius borderRadius;

  /// 模糊滤镜 — 缺省 normal 档缓存单例。
  final ImageFilter? filter;

  /// 淡入门控 — value < 0.01 时停用模糊与冻结层（隐藏/淡出尾段零合成成本；
  /// ControlBar opacity 门控同语义）。通常传面板的 fade Animation。
  final Animation<double>? opacity;

  /// 交互挂起门控 — true 时优先走 D-01 冻结快照（如 seek 拖动期间，保持毛玻璃连续
  /// 且零背景采样）；未接入 [GlassBackdropScope] 或捕获失败时回退为透明停用。
  final ValueListenable<bool>? suspend;

  /// 窗口 resize 门控（可选）— true 时优先走 D-01 冻结快照，拖拽缩放期间复用烘焙
  /// 底图按全局几何差数学跟随（零背景采样、零重捕）；未接作用域或捕获失败回退透明。
  /// 仅面板壳接入；控制栏不传此参数（438e76a9 视觉恒定契约不变）。
  final ValueListenable<bool>? resizing;

  /// 静态总开关 — false 恒停用且不触发捕获（低配降级通路，D-14 同义）。
  final bool enabled;

  @override
  State<GlassBlurLayer> createState() => _GlassBlurLayerState();
}

final class _GlassBlurLayerState extends State<GlassBlurLayer> {
  static const Key _backdropKey = ValueKey<String>('glass-blur-backdrop');

  GlassBackdropScopeController? _scope;
  GlassBackdropLease? _lease;
  GlassTier? _leaseTier;
  final List<GlassBackdropLease> _pendingReleases = <GlassBackdropLease>[];
  bool _releaseScheduled = false;

  bool get _isBlurDisabled =>
      Tokens.blurDisabled ||
      (!kReleaseMode && (GlassBlurLayer.debugBlurDisabledOverride ?? false));

  @override
  void initState() {
    super.initState();
    _attachGateListeners(widget);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextScope = GlassBackdropScope.of(context);
    if (!identical(_scope, nextScope)) {
      _detachActiveLease(defer: false);
      _scope = nextScope;
    }
    _syncFreezeLifecycle(notify: false);
  }

  @override
  void didUpdateWidget(covariant GlassBlurLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.opacity, widget.opacity) ||
        !identical(oldWidget.suspend, widget.suspend) ||
        !identical(oldWidget.resizing, widget.resizing)) {
      _detachGateListeners(oldWidget);
      _attachGateListeners(widget);
    }
    _syncFreezeLifecycle(notify: false);
  }

  @override
  void dispose() {
    _detachGateListeners(widget);
    _detachActiveLease(defer: false);
    _flushPendingReleases();
    super.dispose();
  }

  void _attachGateListeners(GlassBlurLayer target) {
    target.opacity?.addListener(_onGateChanged);
    target.suspend?.addListener(_onGateChanged);
    target.resizing?.addListener(_onGateChanged);
  }

  void _detachGateListeners(GlassBlurLayer target) {
    target.opacity?.removeListener(_onGateChanged);
    target.suspend?.removeListener(_onGateChanged);
    target.resizing?.removeListener(_onGateChanged);
  }

  void _onGateChanged() => _syncFreezeLifecycle(notify: true);

  void _onLeaseChanged() {
    if (!mounted) return;
    // 持有期内持续监听（F2 重捕换图 / F3 replay 垫底转换均经 notify 驱动重绘）。
    setState(() {});
  }

  /// 同步冻结租约状态机：gate-rise 申请捕获、gate-fall 先回实时再 post-frame 释放。
  void _syncFreezeLifecycle({required bool notify}) {
    final scope = _scope;
    final tier = resolveGlassTier(widget.filter);
    final visible = (widget.opacity?.value ?? 1.0) >= 0.01;
    final suspended =
        (widget.suspend?.value ?? false) || (widget.resizing?.value ?? false);
    final wantFrozen =
        scope != null &&
        tier != null &&
        widget.enabled &&
        !_isBlurDisabled &&
        visible &&
        suspended;

    if (wantFrozen) {
      if (_lease != null && _leaseTier == tier) return;
      if (_lease != null) _detachActiveLease(defer: true);
      final lease = scope.acquire(tier);
      _lease = lease;
      _leaseTier = tier;
      // 持有期内全程监听：awaiting→ready 与 F2 重捕换图均经 notify 驱动重建。
      lease.addListener(_onLeaseChanged);
      if (notify && mounted) setState(() {});
      return;
    }

    if (_lease == null) return;
    // 先清当前租约使本帧立即恢复实时模糊，再在帧尾释放旧底图（先回实时后释放）。
    _detachActiveLease(defer: true);
    if (notify && mounted) setState(() {});
  }

  void _detachActiveLease({required bool defer}) {
    final lease = _lease;
    if (lease == null) return;
    lease.removeListener(_onLeaseChanged);
    _lease = null;
    _leaseTier = null;
    if (!defer) {
      lease.release();
      return;
    }
    _pendingReleases.add(lease);
    if (_releaseScheduled) return;
    _releaseScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _releaseScheduled = false;
      _flushPendingReleases();
    });
  }

  void _flushPendingReleases() {
    if (_pendingReleases.isEmpty) return;
    final batch = _pendingReleases.toList(growable: false);
    _pendingReleases.clear();
    for (final lease in batch) {
      lease.release();
    }
  }

  @override
  Widget build(BuildContext context) {
    final opacity = widget.opacity;
    final suspend = widget.suspend;
    final resizing = widget.resizing;
    final constantChild = RepaintBoundary(child: widget.child);
    // 无任何动态门控源 → 恒定结构，不引入 AnimatedBuilder。
    if (opacity == null && suspend == null && resizing == null) {
      return _buildBlur(
        constantChild,
        enabled: widget.enabled,
        frozenSnapshot: null,
      );
    }
    final sources = <Listenable>[?opacity, ?suspend, ?resizing];
    return AnimatedBuilder(
      animation: Listenable.merge(sources),
      // 常量子树 — 门控翻转零重建契约（与控制栏/设置面板先例一致）。
      child: constantChild,
      builder: (context, child) {
        // 编程错误守卫: child 缺失会让每帧 builder 新建子树, 静默破坏
        // 零重建契约 — debug 下立即失败优于静默退化.
        assert(child != null, 'child 必须传入 AnimatedBuilder 以保零重建契约');
        final visible = (opacity?.value ?? 1) >= 0.01;
        final suspended =
            (suspend?.value ?? false) || (resizing?.value ?? false);
        final (:blurEnabled, :frozenSnapshot) = _resolveRenderMode(
          visible: visible,
          suspended: suspended,
        );
        return _buildBlur(
          child!,
          enabled: blurEnabled,
          frozenSnapshot: frozenSnapshot,
        );
      },
    );
  }

  ({bool blurEnabled, FrozenBackdropSnapshot? frozenSnapshot})
  _resolveRenderMode({required bool visible, required bool suspended}) {
    final lease = _lease;
    if (lease == null || !visible || !widget.enabled || _isBlurDisabled) {
      // 未接作用域/淡出尾段/静态禁用/未挂起 → 原合取门控公式逐字节等价。
      return (
        blurEnabled: widget.enabled && visible && !suspended,
        frozenSnapshot: null,
      );
    }
    return switch (lease.state) {
      // 捕获在途：F3 replay 有历史帧时以 replay 帧垫底（见 acquireReplay），
      // 仅控制器生命周期内首次捕获（无任何历史帧）短暂保持实时 blur。
      GlassBackdropLeaseState.awaiting => (
        blurEnabled: true,
        frozenSnapshot: null,
      ),
      // 冻结态：关闭实时背景采样 + 渲染烘焙底图垫底。
      GlassBackdropLeaseState.ready => (
        blurEnabled: false,
        frozenSnapshot: lease.snapshot,
      ),
      // 捕获失败/已释放：保持实时毛玻璃（真实玻璃非虚构），透明降级退役。
      // 2026-12-01 用户目检指令「其他面板向控制栏的设计看齐」：交互期玻璃
      // 必须全程在档——捕获失败时回退到实时模糊（快照策略出现前的原行为，
      // 视觉连续且毛玻璃为真），诚实性保留在结构化诊断面（reason 落日志），
      // 不再以 enabled=false 透明化呈现。
      GlassBackdropLeaseState.failed || GlassBackdropLeaseState.released => (
        blurEnabled: true,
        frozenSnapshot: null,
      ),
    };
  }

  Widget _buildBlur(
    Widget child, {
    required bool enabled,
    required FrozenBackdropSnapshot? frozenSnapshot,
  }) {
    final scope = _scope;
    // O2 分组模糊：就近查找祖先 BackdropGroup 共享 BackdropKey（无组祖先回退 null）；
    // 仍传 GlassTier 无界缓存单例，enabled/结构恒常/D-01 冻结分支语义保持不变。
    final backdrop = BackdropFilter.grouped(
      key: scope == null ? null : _backdropKey,
      filter: widget.filter ?? GlassTier.normal.blurFilter,
      // 编译期取证开关在此单点收敛 — A/B 时全应用 blur 经由此处停用。
      enabled: enabled && !_isBlurDisabled,
      child: child,
    );
    return ClipRRect(
      borderRadius: widget.borderRadius,
      child: scope == null
          ? backdrop
          : Stack(
              fit: StackFit.passthrough,
              children: <Widget>[
                if (frozenSnapshot != null)
                  Positioned.fill(
                    child: FrozenBackdropView(
                      snapshot: frozenSnapshot,
                      sourceBoundaryKey: scope.boundaryKey,
                    ),
                  ),
                backdrop,
              ],
            ),
    );
  }
}
