// SpinControl — Steam 风格水平选择器控件（D-08/D-09/D-03/D-06/D-07/D-10）。
//
// 左箭头 + 动画值显示 + 右箭头，支持键盘 D-pad 左右键调整。
// 用于设置面板中的枚举选项切换（如语言、渲染器等）。

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';

/// Steam 风格水平选择器 — [left arrow] [animated value] [right arrow]
///
/// 用于设置面板中的枚举选项切换。支持鼠标点击箭头和键盘
/// ArrowLeft/ArrowRight 调整值（D-10），边界箭头变灰（D-03）。
///
/// ```dart
/// SpinControl(
///   options: ['zh', 'en'],
///   currentIndex: 0,
///   onChanged: (i) => setState(() => _index = i),
///   formatValue: (v) => v == 'zh' ? '中文' : 'English',
/// )
/// ```
class SpinControl extends StatefulWidget {
  /// 可选值列表（D-08）
  final List<String> options;

  /// 当前选中索引
  final int currentIndex;

  /// 选择变更回调
  final ValueChanged<int> onChanged;

  /// 自定义值格式化器（D-09），传入 raw option 返回显示文本
  final String Function(String)? formatValue;

  /// 读屏数值文案（可选）— 传入原始选项，返回朗读文本（例如带符号与本地化
  /// 单位的毫秒数）。null 时读屏朗读显示文本本身。
  final String Function(String raw)? semanticFormatterCallback;

  /// 数值变化是否作为无障碍实时区域播报 — 焦点不在数值上时（例如刚按了
  /// 别处的复位）也能听到新值。默认关闭。
  final bool announceValueChanges;

  /// 长译文或放大的文字可以撑高控件。其它紧凑行保留固定高度。
  final bool allowMultiline;

  /// 提供行名时，读屏把步进器作为一个可增减控件。
  final String? adjustmentLabel;

  /// 用于测试定位的可选 Key
  final Key? focusKey;

  const SpinControl({
    super.key,
    required this.options,
    required this.currentIndex,
    required this.onChanged,
    this.formatValue,
    this.semanticFormatterCallback,
    this.announceValueChanges = false,
    this.allowMultiline = false,
    this.adjustmentLabel,
    this.focusKey,
  });

  @override
  State<SpinControl> createState() => _SpinControlState();
}

class _SpinControlState extends State<SpinControl> {
  /// 滑动方向：+1 = 从右进入（点击右箭头），-1 = 从左进入（点击左箭头）
  int _slideDirection = 1;

  bool _focused = false;

  /// 是否在左边界（不可再左移）
  bool get _atLeftBoundary =>
      widget.options.isEmpty || widget.currentIndex <= 0;

  /// 是否在右边界（不可再右移）
  bool get _atRightBoundary =>
      widget.options.isEmpty ||
      widget.currentIndex >= widget.options.length - 1;

  /// 左箭头颜色 — 边界时变灰（D-03）
  Color get _leftArrowColor =>
      _atLeftBoundary ? Tokens.textTertiary : Tokens.textSecondary;

  /// 右箭头颜色 — 边界时变灰（D-03）
  Color get _rightArrowColor =>
      _atRightBoundary ? Tokens.textTertiary : Tokens.textSecondary;

  /// 格式化显示文本
  String get _displayText {
    if (widget.options.isEmpty) return '';
    final raw = widget.options[widget.currentIndex];
    return widget.formatValue?.call(raw) ?? raw;
  }

  /// 向左移动（减少索引）
  void _moveLeft() {
    if (_atLeftBoundary) return;
    setState(() => _slideDirection = -1);
    widget.onChanged(widget.currentIndex - 1);
  }

  /// 向右移动（增加索引）
  void _moveRight() {
    if (_atRightBoundary) return;
    setState(() => _slideDirection = 1);
    widget.onChanged(widget.currentIndex + 1);
  }

  /// 处理键盘事件 — ArrowLeft/ArrowRight 调整值（D-10）
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _moveLeft();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _moveRight();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final text = _displayText;
    final value = Text(
      text,
      key: ValueKey<String>(text),
      textAlign: TextAlign.center,
      style: const TextStyle(
        color: Tokens.textPrimary,
        fontSize: Tokens.fontBody,
      ),
    );
    return Focus(
      key: widget.focusKey,
      onFocusChange: (focused) => setState(() => _focused = focused),
      onKeyEvent: _handleKeyEvent,
      child: _withAdjustmentSemantics(_buildControl(context, value)),
    );
  }

  Widget _withAdjustmentSemantics(Widget control) {
    final label = widget.adjustmentLabel;
    if (label == null || widget.options.isEmpty) return control;
    final format = widget.semanticFormatterCallback ?? widget.formatValue;
    String read(int index) {
      final raw = widget.options[index];
      return format?.call(raw) ?? raw;
    }

    final index = widget.currentIndex;
    return Semantics(
      container: true,
      excludeSemantics: true,
      focusable: true,
      focused: _focused,
      liveRegion: widget.announceValueChanges,
      label: label,
      value: read(index),
      decreasedValue: _atLeftBoundary ? null : read(index - 1),
      increasedValue: _atRightBoundary ? null : read(index + 1),
      onDecrease: _atLeftBoundary ? null : _moveLeft,
      onIncrease: _atRightBoundary ? null : _moveRight,
      child: control,
    );
  }

  Widget _buildControl(BuildContext context, Widget value) {
    return Container(
      constraints: widget.allowMultiline
          ? const BoxConstraints(minHeight: 36)
          : const BoxConstraints.tightFor(height: 36),
      decoration: BoxDecoration(
        // 聚焦边框 — 非聚焦时同宽透明边框防止布局跳动
        border: Border.all(
          color: _focused ? Tokens.borderHighlight : Colors.transparent,
          width: 2,
        ),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 左箭头
          _buildArrowButton(
            icon: Icons.chevron_left,
            color: _leftArrowColor,
            onTap: _atLeftBoundary ? null : _moveLeft,
          ),
          // 值显示区域 — ClipRect + AnimatedSwitcher 水平滑入/滑出（D-06/D-07）
          // 固定宽度 100px，避免在 SettingRow 的 Row 中收到无界约束
          _buildValueArea(context, value),
          // 右箭头
          _buildArrowButton(
            icon: Icons.chevron_right,
            color: _rightArrowColor,
            onTap: _atRightBoundary ? null : _moveRight,
          ),
        ],
      ),
    );
  }

  /// 值显示区域 — 调用方提供读屏文案或要求播报变化时，外包一层稳定的
  /// 语义节点：数值经 [Semantics.value] 播报，切值动画重建的文本不再另起
  /// 节点，实时区域才能在每次变化时播报。两者都未要求时与原先完全一致。
  Widget _buildValueArea(BuildContext context, Widget value) {
    final area = SizedBox(
      width: 100,
      child: ClipRect(
        child: MediaQuery.disableAnimationsOf(context)
            ? value
            : AnimatedSwitcher(
                duration: const Duration(milliseconds: Tokens.durationSwitcher),
                transitionBuilder: _buildSlideTransition,
                child: value,
              ),
      ),
    );
    if (widget.adjustmentLabel != null) return area;
    final formatter = widget.semanticFormatterCallback;
    if (formatter == null && !widget.announceValueChanges) return area;
    final raw = widget.options.isEmpty
        ? null
        : widget.options[widget.currentIndex];
    return Semantics(
      container: true,
      value: raw == null ? null : formatter?.call(raw),
      // 播报文本已含数值与单位 — 不再重复朗读显示文本。
      excludeSemantics: formatter != null,
      liveRegion: widget.announceValueChanges,
      focusable: true,
      focused: _focused,
      child: area,
    );
  }

  /// 构建滑入/滑出过渡 — 根据方向决定新值从哪边进入（D-06）
  Widget _buildSlideTransition(Widget child, Animation<double> animation) {
    final offset = Tween<Offset>(
      begin: Offset(_slideDirection.toDouble(), 0),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic));

    return SlideTransition(
      position: offset,
      child: FadeTransition(opacity: animation, child: child),
    );
  }

  /// 构建箭头按钮 — 32px 宽，InkWell hover/press 反馈
  Widget _buildArrowButton({
    required IconData icon,
    required Color color,
    required VoidCallback? onTap,
  }) {
    return SizedBox(
      width: 32,
      height: 36,
      child: InkWell(
        onTap: onTap,
        mouseCursor: onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        borderRadius: BorderRadius.circular(Tokens.radiusBtn),
        child: Center(
          child: Icon(icon, size: Tokens.iconMd, color: color),
        ),
      ),
    );
  }
}
