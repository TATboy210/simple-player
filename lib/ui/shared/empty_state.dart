import '../../kernel/engine/engine_state.dart';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../theme/tokens.dart';
import 'aurora_background.dart';
import 'glass_container.dart';

/// 待机界面 — 极光呼吸背景 + 悬浮品牌文字 + 打开文件按钮
///
/// 拖拽动效：文件拖入时按钮渐变虚化，提示文字渐进实体化显示。
/// 视觉分层：
/// 1. AuroraBackground（3 个 Lissajous 光团）
/// 2. 居中悬浮内容（品牌名 + 操作按钮/拖拽提示），无边框沉浸式
class EmptyState extends StatefulWidget {
  final VoidCallback? onOpenFile;

  /// 文件拖拽悬停状态（由 DropHandler 通过父级传入）
  ///
  /// 仅在未提供 [dragHoveringListenable] 时生效（旧路径，向后兼容）。
  final bool isDragHovering;

  /// 拖拽悬停状态源（v0.0.9 P0-2）— 提供时优先于 [isDragHovering]。
  ///
  /// hover 翻转由 listener 直接驱动 [AnimationController]（动画系统自驱
  /// FadeTransition/AnimatedBuilder 子树），**不触发本 widget rebuild** —
  /// 宿主因此可以把 EmptyState 实例缓存为恒稳定 identity。
  final ValueListenable<bool>? dragHoveringListenable;

  /// 播放引擎状态 — 传递给 AuroraBackground，非 idle 时暂停 Ticker
  final ValueNotifier<MediaState>? engineState;

  /// F10 渐进壳模式 — 仅渲染 [AuroraBackground]，不呈现品牌文字/打开按钮/拖拽提示。
  final bool shellMode;

  /// 挂载时居中内容淡入动效 — post-ready 真源实例从 0 → 1 淡入
  ///（[Tokens.durationFade] = 400ms），避免壳到内容切换时的突兀跳变。
  final bool fadeInOnMount;

  const EmptyState({
    super.key,
    this.onOpenFile,
    this.isDragHovering = false,
    this.dragHoveringListenable,
    this.engineState,
    this.shellMode = false,
    this.fadeInOnMount = false,
  });

  @override
  State<EmptyState> createState() => _EmptyStateState();
}

class _EmptyStateState extends State<EmptyState> with TickerProviderStateMixin {
  late final AnimationController _dragAnim;
  late final CurvedAnimation _dragCurve;
  AnimationController? _entranceAnim;
  CurvedAnimation? _entranceCurve;

  @override
  void initState() {
    super.initState();
    _dragAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: Tokens.emptyDragEnterMs),
      reverseDuration: const Duration(milliseconds: Tokens.emptyDragExitMs),
      value: 0,
    );
    _dragCurve = CurvedAnimation(
      parent: _dragAnim,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
    if (widget.fadeInOnMount && !widget.shellMode) {
      _entranceAnim = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: Tokens.durationFade),
      );
      _entranceCurve = CurvedAnimation(
        parent: _entranceAnim!,
        curve: Curves.easeOut,
      );
      _entranceAnim!.forward();
    }
    // AnimatedBuilder 驱动重建，addListener+setState 会导致整个 build() 每帧重建
    // （包括 AuroraBackground），AnimatedBuilder 只重建包裹的子树

    widget.dragHoveringListenable?.addListener(_onHoverChanged);
    _syncHoverAnim();
  }

  /// 当前生效的 hover 状态 — listenable 优先，bool 参数为旧路径兜底。
  bool get _isHovering =>
      widget.dragHoveringListenable?.value ?? widget.isDragHovering;

  /// hover 翻转 → 仅驱动拖拽动画，不 rebuild（UI 由动画系统表达）。
  void _onHoverChanged() => _syncHoverAnim();

  void _syncHoverAnim() {
    if (_isHovering) {
      _dragAnim.forward();
    } else {
      _dragAnim.reverse();
    }
  }

  @override
  void didUpdateWidget(EmptyState oldWidget) {
    super.didUpdateWidget(oldWidget);
    // listenable 源替换 — 迁移监听并按新源同步动画。
    if (widget.dragHoveringListenable != oldWidget.dragHoveringListenable) {
      oldWidget.dragHoveringListenable?.removeListener(_onHoverChanged);
      widget.dragHoveringListenable?.addListener(_onHoverChanged);
      _syncHoverAnim();
    } else if (widget.dragHoveringListenable == null &&
        widget.isDragHovering != oldWidget.isDragHovering) {
      // 旧 bool 路径（listenable 未提供时向后兼容）。
      _syncHoverAnim();
    }
  }

  @override
  void dispose() {
    widget.dragHoveringListenable?.removeListener(_onHoverChanged);
    _entranceCurve?.dispose();
    _entranceAnim?.dispose();
    _dragCurve.dispose();
    _dragAnim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.shellMode) {
      return AuroraBackground(engineState: widget.engineState);
    }

    final l10n = AppLocalizations.of(context);
    // 静态子组件 — 只构建一次，跨动画帧复用
    final openButton = GlassButton(
      icon: Icons.folder_open,
      label: l10n.openFile,
      tooltip: l10n.openFileTooltip,
      isPrimary: true,
      onPressed: widget.onOpenFile,
    );
    final dragHint = _buildDragHint(context);

    Widget content = widget.onOpenFile != null
        ? AnimatedBuilder(
            animation: _dragAnim,
            builder: (context, _) {
              return RepaintBoundary(
                child: Align(
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildBranding(context),
                      const SizedBox(height: Tokens.spXl),
                      SizedBox(
                        height: Tokens.emptyActionAreaHeight,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            FadeTransition(
                              opacity: ReverseAnimation(_dragCurve),
                              child: Transform.scale(
                                scale:
                                    1.0 -
                                    Tokens.emptyOpenButtonShrink *
                                        _dragCurve.value,
                                child: openButton,
                              ),
                            ),
                            IgnorePointer(
                              child: FadeTransition(
                                opacity: _dragCurve,
                                child: Transform.translate(
                                  offset: Offset(
                                    0,
                                    Tokens.spSm * (1 - _dragCurve.value),
                                  ),
                                  child: dragHint,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          )
        : Align(alignment: Alignment.center, child: _buildBranding(context));

    if (_entranceCurve != null) {
      content = FadeTransition(opacity: _entranceCurve!, child: content);
    }

    return Stack(
      children: [
        // Layer 0: 极光呼吸背景（不参与动画，不重建）
        AuroraBackground(engineState: widget.engineState),

        // Layer 1: 居中悬浮内容 — AnimatedBuilder 只重建动画相关子树
        content,
      ],
    );
  }

  /// 品牌名 — 字间距拉宽，字重轻量
  Widget _buildBranding(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      children: [
        Text(
          l10n.brandName,
          style: const TextStyle(
            fontSize: Tokens.fontBranding,
            fontWeight: Tokens.weightExtraLight,
            color: Tokens.textPrimary,
            letterSpacing: 4,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l10n.emptyStateSubtitle,
          style: const TextStyle(
            fontSize: Tokens.fontCaption,
            color: Tokens.textDisabled,
            letterSpacing: 2,
          ),
        ),
      ],
    );
  }

  /// 拖拽提示 — 毛玻璃容器 + 图标 + 文字
  ///
  /// O2 thin 组（σ8.0，隐式 BackdropKey）：仅包裹本 thin 档玻璃面，不与同居中
  /// Stack 的 openButton（GlassButton label 路径默认 GlassTier.normal σ11.5）
  /// 共享 key——避免拖拽交叉淡入淡出期的异 σ 同 key 重叠（SDK 语义红线）。
  Widget _buildDragHint(BuildContext context) {
    return BackdropGroup(
      child: GlassContainer(
        tier: GlassTier.thin,
        borderRadius: BorderRadius.circular(Tokens.radiusPopup),
        padding: const EdgeInsets.symmetric(
          horizontal: Tokens.spMd,
          vertical: Tokens.spSm,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.play_circle_outline,
              size: Tokens.iconLg,
              color: Tokens.accent,
            ),
            const SizedBox(width: Tokens.spSm),
            Text(
              AppLocalizations.of(context).dragHint,
              style: const TextStyle(
                color: Tokens.textSecondary,
                fontSize: Tokens.fontCaption,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
