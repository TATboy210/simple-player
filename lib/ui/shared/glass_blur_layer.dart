import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show kReleaseMode, visibleForTesting;
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import 'glass_container.dart';

/// 统一玻璃模糊层 — ClipRRect + 模糊层 + 门控收敛点 (v0.0.8.2 → Phase 9)。
///
/// Unified glass blur layer — single gating funnel for all raw backdrop blur
/// sites (control bar / panels / dialogs / menus).
///
/// **全场景实时模糊（D-01 终局，2026-12-01 用户裁决）**：冻结快照策略经五轮
/// 目检与终审用户裁决退役——用户裁决原话「拖动进度条后控制栏后面的毛玻璃效果
/// 还是拖动前效果，总结就是需要做成实时反馈样式」：毛玻璃必须实时跟随当前画面
/// （含拖动中视频 seek 帧），不接受定格旧帧。scrub 门控随之退役（与 resize/
/// 稳态同构——全场景 live blur 单一路径），`GlassBackdropScope` 捕获基建、
/// 冻结状态机、透明降级回退一并删除（零死代码纪律；git 历史保留）。交互期
/// 毛玻璃常驻 = 实时模糊本身就是常驻玻璃（无任何交互期分支）。
///
/// 门控面（退役后仅存两源）：
/// - [opacity] 淡入门控 — value < 0.01 时停用模糊（隐藏/淡出尾段零合成成本；
///   ControlBar opacity 门控同语义）。通常传面板的 fade Animation。
/// - [enabled] 静态总开关 — false 恒停用（低配降级通路，D-14 同义）。
///
/// 结构恒常与零重建契约：外层拓扑与单模糊层实例恒常（`findsOneWidget` 与 child
/// element identity 保持），child 外层恒包 [RepaintBoundary] 且作为常量子树
/// 透传（门控翻转零重建）。
///
/// **O2 分组模糊治理（#191207 / FE-SMOOTH-01）**：实时模糊构造面使用
/// [BackdropFilter.grouped]，就近查找祖先 [BackdropGroup] 共享 [BackdropKey]；
/// 同 key + 相同无界滤镜（[GlassTier] 缓存单例无 bounds）且互不重叠的玻璃面
/// 由引擎共享 backdrop 采样并可合并模糊 pass。无 [BackdropGroup] 祖先时自动
/// 回退为非分组路径，单测与独立调用面零异常。
class GlassBlurLayer extends StatelessWidget {
  const GlassBlurLayer({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.filter,
    this.opacity,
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

  /// 淡入门控 — value < 0.01 时停用模糊（隐藏/淡出尾段零合成成本）。
  final Animation<double>? opacity;

  /// 静态总开关 — false 恒停用（低配降级通路，D-14 同义）。
  final bool enabled;

  bool get _isBlurDisabled =>
      Tokens.blurDisabled ||
      (!kReleaseMode && (debugBlurDisabledOverride ?? false));

  @override
  Widget build(BuildContext context) {
    final opacity = this.opacity;
    final constantChild = RepaintBoundary(child: child);
    // 无动态门控源 → 恒定结构，不引入 AnimatedBuilder。
    if (opacity == null) {
      return _buildBlur(constantChild, enabled: enabled);
    }
    return AnimatedBuilder(
      animation: opacity,
      // 常量子树 — 门控翻转零重建契约（与控制栏/设置面板先例一致）。
      child: constantChild,
      builder: (context, child) {
        // 编程错误守卫: child 缺失会让每帧 builder 新建子树, 静默破坏
        // 零重建契约 — debug 下立即失败优于静默退化.
        assert(child != null, 'child 必须传入 AnimatedBuilder 以保零重建契约');
        final visible = opacity.value >= 0.01;
        return _buildBlur(child!, enabled: enabled && visible);
      },
    );
  }

  Widget _buildBlur(Widget child, {required bool enabled}) {
    // O2 分组模糊：就近查找祖先 BackdropGroup 共享 BackdropKey（无组祖先自动
    // 回退非分组路径）；仍传 GlassTier 无界缓存单例。编译期取证开关在此单点
    // 收敛 — A/B 时全应用 blur 经由此处停用。
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter.grouped(
        filter: filter ?? GlassTier.normal.blurFilter,
        enabled: enabled && !_isBlurDisabled,
        child: child,
      ),
    );
  }
}
