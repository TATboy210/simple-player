import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import '../shared/control_bar_decoration.dart';
import '../shared/edge_glow.dart';
import '../shared/glass_widgets.dart';
import '../shared/startup_entrance.dart';
import 'control_bar_layout.dart';
import 'control_bar_view_model.dart';
import 'player_actions.dart';
import 'control_bar_layout_mode.dart';

class ControlBar extends StatelessWidget {
  static final _borderRadius = BorderRadius.circular(Tokens.controlBarRadius);

  /// 播放状态装饰 — 深色毛玻璃 + 蓝色微光边框（Phase 31 D-01: 提取至共享
  /// [ControlBarDecoration]；2026-12-01 D-02 视觉规格统一：tween 收归共享
  /// [ControlBarDecoration.playingIdleTween] 单源，面板 chrome 同构接入）
  static final _decorationPlaying = ControlBarDecoration.playing();

  /// 控制栏数据视图模型 — 路径B Commit1:从 engine 解耦的数据源 + 回调。
  final ControlBarViewModel vm;
  final PlayerActions actions;
  final bool enableBlur;
  final bool isIdle;
  final ValueListenable<bool>? isIdleListenable;

  /// 视频标题（显示在 Row 1 左侧）。
  ///
  /// 直接传值用于独立使用的控制栏；播放器路径使用 [titleListenable]，
  /// 将文件名更新限制在标题行。
  final String? title;
  final ValueListenable<String>? titleListenable;

  /// 淡入淡出动画 — opacity=0 时停用 BackdropFilter，但保持祖先链挂载。
  final Animation<double>? opacity;

  /// 装饰动画 — 驱动 playing/idle 状态切换的 DecorationTween 插值（D-01/D-02）
  final Animation<double>? decoration;

  /// 窗口 resize 信号 — 让 ProgressBar 冻结绘制几何（静止型冻结，无视觉跳变）；
  /// 玻璃模糊与辉光不随 resize 降级（视觉恒定策略，见 [_ControlBarBlur]）。
  final ValueListenable<bool>? resizing;

  /// 进度条 seek 开始/结束回调 — 透传给 ProgressBar,通知 AutoHideController
  /// 在 seek 期间冻结/重启隐藏计时
  final VoidCallback? onSeekStart;
  final VoidCallback? onSeekEnd;

  /// 非 seek 子控件的交互边界，透传至 Overlay 统一管理自动隐藏。
  final VoidCallback? onInteractionStart;
  final VoidCallback? onInteractionEnd;

  /// 全屏切换回调 — 透传给 ControlBarLayout → ControlBarActions → RightButtonGroup.
  /// PlayerVideoControls 传入的全屏切换回调，同时同步窗口和 video route。
  final VoidCallback? onToggleFullscreen;

  const ControlBar({
    super.key,
    required this.vm,
    this.actions = const PlayerActions(),
    this.enableBlur = true,
    this.isIdle = false,
    this.isIdleListenable,
    this.title,
    this.titleListenable,
    this.opacity,
    this.decoration,
    this.resizing,
    this.onSeekStart,
    this.onSeekEnd,
    this.onToggleFullscreen,
    this.onInteractionStart,
    this.onInteractionEnd,
  });

  @override
  Widget build(BuildContext context) {
    // decoration 非空时用 DecorationTween 插值，否则直接使用 playing 装饰
    // switch 表达式消除字段 `!`
    final effectiveDecoration = switch (decoration) {
      final d? => ControlBarDecoration.playingIdleTween.evaluate(d),
      null => _decorationPlaying,
    };

    // 控制栏入场包裹器 —— 由 ControlBar 自己在使用点从进程单例读取（不新增构造
    // 参数：controls_bar_layer.dart 是冻结面，不得经它传参）。它必须套在
    // GlassBlurLayer 的 child 之内，使 BackdropFilter.grouped 位于入场不透明度层
    // 之外、读回真实应用背景；关闭外框淡入时为 null，content 原样透传。
    final chromeContentWrapper = StartupEntrance.I.chromeContentWrapper;

    // 视觉恒定策略：不再向 EdgeGlow 注入 resize 降级信号 — 辉光在拖动全程
    // 保持完整渲染（组件内部分支保留，供标题栏等其他场景使用）。
    final content = EdgeGlow(
      borderRadius: _borderRadius,
      child: Material(
        color: Colors.transparent,
        child: _ResponsiveShell(bar: this, decoration: effectiveDecoration),
      ),
    );

    if (!enableBlur) {
      return RepaintBoundary(
        child: chromeContentWrapper?.call(content) ?? content,
      );
    }

    // opacity 渐变由 PlayerVideoControls 的动画控制器驱动；
    // 淡出尾部只停用滤镜，保持可交互后代的祖先拓扑稳定。
    return _buildBlur(content, chromeContentWrapper);
  }

  Widget _buildBlur(
    Widget content,
    Widget Function(Widget child)? chromeContentWrapper,
  ) {
    // 全场景实时模糊（D-01 终局，2026-12-01 用户裁决）：scrub 挂起门控退役，
    // 拖动进度条期间玻璃实时跟随视频 seek 帧；仅存 opacity 淡出尾段门控。
    return GlassBlurLayer(
      borderRadius: ControlBar._borderRadius,
      opacity: opacity,
      child: chromeContentWrapper?.call(content) ?? content,
    );
  }
}

/// 控制栏外壳 — 按宽度断点选模式, 并按模式缓存 [ControlBarLayout] 子树.
///
/// Why: LayoutBuilder 在窗口 resize 的每个像素都重跑 builder; 旧实现每次
/// 新建 ControlBarLayout, 整个控制栏 (≈15 个 GlassButton + Tooltip/Focus/
/// Semantics 链) 随之全量重建 — Debug 下实测 ~13ms/帧, 是拖角缩放跟手慢的
/// 主因之一. 缓存后同一模式内返回同一 widget 实例, Element 直接短路, 只剩
/// 布局/绘制; 断点跨越或父级重建 (新的 [bar]) 时才重建.
class _ResponsiveShell extends StatefulWidget {
  const _ResponsiveShell({required this.bar, required this.decoration});

  final ControlBar bar;
  final Decoration decoration;

  @override
  State<_ResponsiveShell> createState() => _ResponsiveShellState();
}

class _ResponsiveShellState extends State<_ResponsiveShell> {
  ControlBarLayoutMode? _mode;
  Widget? _layout;

  @override
  void didUpdateWidget(_ResponsiveShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 父级重建 = 参数可能变化, 缓存作废.
    if (!identical(oldWidget.bar, widget.bar)) _layout = null;
  }

  /// side effect: 在 layout 阶段写缓存字段 (不 setState, 合法).
  Widget _layoutFor(ControlBarLayoutMode mode) {
    final cached = _layout;
    if (cached != null && _mode == mode) return cached;
    final bar = widget.bar;
    _mode = mode;
    return _layout = ControlBarLayout(
      vm: bar.vm,
      actions: bar.actions,
      mode: mode,
      isIdle: bar.isIdle,
      isIdleListenable: bar.isIdleListenable,
      title: bar.title,
      titleListenable: bar.titleListenable,
      resizing: bar.resizing,
      onSeekStart: bar.onSeekStart,
      onSeekEnd: bar.onSeekEnd,
      onToggleFullscreen: bar.onToggleFullscreen,
      onInteractionStart: bar.onInteractionStart,
      onInteractionEnd: bar.onInteractionEnd,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Match the child LayoutBuilder's post-padding width so the shell
      // height and its content always select the same responsive mode.
      final contentWidth = constraints.maxWidth - (Tokens.spSm * 2);
      final mode = ControlBarLayoutMode.fromWidth(contentWidth);
      final height = switch (mode) {
        ControlBarLayoutMode.normal => Tokens.controlBarHeight,
        ControlBarLayoutMode.minimal => Tokens.controlBarHeightMinimal,
      };
      return Container(
        height: height,
        decoration: widget.decoration,
        padding: const EdgeInsets.only(
          left: Tokens.spSm,
          right: Tokens.spSm,
          bottom: Tokens.controlBarContentBottomPadding,
        ),
        child: _layoutFor(mode),
      );
    },
  );
}
