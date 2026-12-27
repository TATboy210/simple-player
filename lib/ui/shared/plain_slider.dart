import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';

/// 轻量滑条 — 无 OverlayPortal 的 Material [Slider] 替身.
///
/// Material [Slider] 恒挂一个值指示器 `OverlayPortal` (slider.dart 内
/// `OverlayPortalController()..show()`, showValueIndicator 也关不掉).
/// 该层的语义节点挂在 Overlay 根下而非滑条子树, Windows 无障碍桥每次
/// 语义更新都报 `Failed to update ui::AXTree` 并整树重建 — 控制栏常驻的
/// 音量条让鼠标移动 / 播放进度更新都触发这条错误洪流与卡顿.
///
/// 本控件只用普通子树: [Semantics] (slider 角色 + 增减动作) + [Focus]
/// (方向键) + 水平拖动手势 + [CustomPaint]. 回调序列与 Material 对齐:
/// - 指针: 按下 onChangeStart(旧值) → onChanged(落点值)…→ onChangeEnd;
///   手势被取消 (含竞技场落败的轻点) 同样以 onChangeEnd 收尾.
/// - 键盘 / 无障碍增减: 只发 onChanged (不发 start/end); 步长默认为区间 5%,
///   传 [keyboardStepper] 时由它决定 (Shift 为粗调).
class PlainSlider extends StatefulWidget {
  const PlainSlider({
    super.key,
    required this._value,
    this.valueListenable,
    required this.onChanged,
    this.min = 0.0,
    this.max = 1.0,
    this.onChangeStart,
    this.onChangeEnd,
    this.canContinueDrag,
    this.focusNode,
    this.activeColor = Tokens.accent,
    this.inactiveColor = Tokens.bgHover,
    this.trackHeight = 3,
    this.thumbRadius = 5,
    this.overlayRadius = 10,
    this.keyboardStepper,
    this.semanticValueBuilder,
    this.semanticLabel,
  });

  final double _value;

  /// When supplied, the live value drives paint, keyboard steps and semantics.
  final ValueListenable<double>? valueListenable;
  double get value => valueListenable?.value ?? _value;
  final double min;
  final double max;

  /// null = 禁用 (不响应指针/键盘, 语义标记 disabled).
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;

  /// 拖动时宿主换片或复位，旧指针后续的移动不应成为新一轮输入。
  /// 只约束指针事件，键盘与读屏步进仍可独立使用。
  final bool Function()? canContinueDrag;
  final FocusNode? focusNode;
  final Color activeColor;
  final Color inactiveColor;
  final double trackHeight;
  final double thumbRadius;

  /// 交互光晕半径 — 同时决定控件高度 (2×) 与轨道左右内缩, 与 Material
  /// overlayShape 的布局语义一致, 替换后控件尺寸不变.
  final double overlayRadius;

  /// 键盘 / 语义增减的步进闭包；null 时保持区间 5% 的既有步长。
  ///
  /// 返回步进后的值，由本控件钳制到 [min, max]。[direction] 为 +1 / -1；
  /// [coarse] 表示按着 Shift。闭包归调用方所有 — 视频页用它把步进落在
  /// 整数格上，音量条不传即逐位保持现状（Shift 也不改变步长）。
  final double Function(double value, int direction, bool coarse)?
  keyboardStepper;

  /// 语义值的格式化闭包；null 时保持既有的百分比字符串与树结构。
  final String Function(double value)? semanticValueBuilder;

  /// 语义标签；仅在传了 [semanticValueBuilder] 时随语义节点一起输出。
  final String? semanticLabel;

  /// 键盘 / 语义增减步长 (占区间比例) — 对齐 Material 无 divisions 时的 0.05.
  static const double keyboardStep = 0.05;

  @override
  State<PlainSlider> createState() => _PlainSliderState();
}

class _PlainSliderState extends State<PlainSlider> {
  FocusNode? _ownFocusNode;
  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownFocusNode ??= FocusNode(debugLabel: 'slider'));

  bool _dragging = false;
  bool _hovered = false;
  bool _focused = false;

  /// 拖动中最近一次报告的值 — 取消/结束时作为 onChangeEnd 参数.
  double _lastValue = 0;

  bool get _enabled => widget.onChanged != null;
  double get _span => widget.max - widget.min;

  /// value → [0,1] 归一化 (区间退化时恒 0, 防除零).
  double get _fraction =>
      _span <= 0 ? 0 : ((widget.value - widget.min) / _span).clamp(0.0, 1.0);

  final _repaint = _SliderRepaint();
  late final _percent = ValueNotifier<int>((_fraction * 100).round());

  /// 语义文本 — 只在传入 [PlainSlider.semanticValueBuilder] 的路径上驱动
  /// Semantics。`_percent` 按整数百分比通知，同一格内的变化 (0.371 → 0.374)
  /// 不会刷新；读屏值必须跟得上每一次数值变化。
  late final _semanticText = ValueNotifier<String>(
    widget.semanticValueBuilder?.call(widget.value) ?? '',
  );
  late final _painter = _PlainSliderPainter(
    repaint: _repaint,
    configuration: () => widget,
    readFraction: () => _fraction,
    readOverlayAlpha: () => _dragging
        ? 0.24
        : (_hovered || _focused)
        ? 0.12
        : 0,
  );

  void _refreshValue() {
    _repaint.tick();
    _percent.value = (_fraction * 100).round();
    // ValueNotifier 对相等的值不通知：格式化串没变就不重建语义节点。
    final builder = widget.semanticValueBuilder;
    if (builder != null) _semanticText.value = builder(widget.value);
  }

  @override
  void initState() {
    super.initState();
    widget.valueListenable?.addListener(_refreshValue);
  }

  @override
  void didUpdateWidget(PlainSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.valueListenable, widget.valueListenable)) {
      oldWidget.valueListenable?.removeListener(_refreshValue);
      widget.valueListenable?.addListener(_refreshValue);
    }
    // A retained painter is not replaced when colors, bounds or enabled change.
    _refreshValue();
  }

  @override
  void dispose() {
    widget.valueListenable?.removeListener(_refreshValue);
    _percent.dispose();
    _semanticText.dispose();
    _repaint.dispose();
    _ownFocusNode?.dispose();
    super.dispose();
  }

  /// 本地横坐标 → 值 (轨道左右各内缩 overlayRadius).
  double _valueAt(double dx, double width) {
    final inset = widget.overlayRadius;
    final track = width - inset * 2;
    final t = track <= 0 ? 0.0 : ((dx - inset) / track).clamp(0.0, 1.0);
    return widget.min + t * _span;
  }

  void _start(Offset local, double width) {
    if (!_enabled) return;
    _dragging = true;
    widget.onChangeStart?.call(widget.value);
    _update(local, width);
    _repaint.tick();
  }

  void _update(Offset local, double width) {
    if (!_dragging) return;
    if (widget.canContinueDrag?.call() == false) {
      _dragging = false;
      _repaint.tick();
      return;
    }
    _lastValue = _valueAt(local.dx, width);
    widget.onChanged?.call(_lastValue);
  }

  void _end() {
    if (!_dragging) return;
    _dragging = false;
    widget.onChangeEnd?.call(_lastValue);
    if (mounted) _repaint.tick();
  }

  /// 从当前值走一步后的值 (已钳制) — 键盘、语义动作与语义增减值共用.
  ///
  /// 传了 [PlainSlider.keyboardStepper] 就由它决定步长 (落在调用方的格上),
  /// 否则保持区间 5% 的既有累加步长.
  double _stepped(int direction, bool coarse) {
    final stepper = widget.keyboardStepper;
    final next = stepper == null
        ? widget.value + direction * PlainSlider.keyboardStep * _span
        : stepper(widget.value, direction, coarse);
    return next.clamp(widget.min, widget.max);
  }

  /// 键盘 / 语义动作单步 — 只发 onChanged (Material 同语义).
  void _step(int direction, {bool coarse = false}) {
    final onChanged = widget.onChanged;
    if (onChanged == null) return;
    onChanged(_stepped(direction, coarse));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_enabled || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    // Shift 状态取自 HardwareKeyboard 全局按压集 (KeyEvent 无此 getter);
    // 没传 stepper 时步长与它无关, 音量语义不变.
    final coarse =
        widget.keyboardStepper != null &&
        HardwareKeyboard.instance.isShiftPressed;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp) {
      _step(1, coarse: coarse);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowDown) {
      _step(-1, coarse: coarse);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // 两条语义路径共用同一棵 Focus 子树.
    final slider = Focus(
      focusNode: _focusNode,
      canRequestFocus: _enabled,
      onKeyEvent: _onKey,
      onFocusChange: (f) {
        _focused = f;
        _repaint.tick();
      },
      child: MouseRegion(
        cursor: _enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) {
          _hovered = true;
          _repaint.tick();
        },
        onExit: (_) {
          _hovered = false;
          _repaint.tick();
        },
        child: SizedBox(
          height: widget.overlayRadius * 2,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onHorizontalDragDown: (d) => _start(d.localPosition, width),
                onHorizontalDragUpdate: (d) => _update(d.localPosition, width),
                onHorizontalDragEnd: (_) => _end(),
                onHorizontalDragCancel: _end,
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: Size(width, widget.overlayRadius * 2),
                    painter: _painter,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    final builder = widget.semanticValueBuilder;
    if (builder == null) {
      // Only the accessibility label depends on rounded percentage changes.
      return ValueListenableBuilder<int>(
        valueListenable: _percent,
        builder: (_, percent, child) {
          const step = PlainSlider.keyboardStep * 100;
          return Semantics(
            slider: true,
            enabled: _enabled,
            focusable: _enabled,
            value: '$percent%',
            increasedValue: '${(percent + step).clamp(0, 100).round()}%',
            decreasedValue: '${(percent - step).clamp(0, 100).round()}%',
            onIncrease: _enabled ? () => _step(1) : null,
            onDecrease: _enabled ? () => _step(-1) : null,
            child: child,
          );
        },
        child: slider,
      );
    }
    // 调用方的格式化: 读屏值、增减值 (各走一步细调) 与标签都由它给出.
    return ValueListenableBuilder<String>(
      valueListenable: _semanticText,
      builder: (_, text, child) => Semantics(
        slider: true,
        enabled: _enabled,
        focusable: _enabled,
        label: widget.semanticLabel,
        value: text,
        increasedValue: builder(_stepped(1, false)),
        decreasedValue: builder(_stepped(-1, false)),
        onIncrease: _enabled ? () => _step(1) : null,
        onDecrease: _enabled ? () => _step(-1) : null,
        child: child,
      ),
      child: slider,
    );
  }
}

class _SliderRepaint extends ChangeNotifier {
  void tick() => notifyListeners();
}

class _PlainSliderPainter extends CustomPainter {
  _PlainSliderPainter({
    required super.repaint,
    required this.configuration,
    required this.readFraction,
    required this.readOverlayAlpha,
  });

  final PlainSlider Function() configuration;
  final double Function() readFraction;
  final double Function() readOverlayAlpha;
  final _paint = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    final style = configuration();
    final active = style.activeColor;
    final overlayRadius = style.overlayRadius;
    final trackHeight = style.trackHeight;
    final overlayAlpha = readOverlayAlpha();
    final enabled = style.onChanged != null;
    final cy = size.height / 2;
    final left = overlayRadius;
    final right = size.width - overlayRadius;
    if (right <= left) return;
    final thumbX = left + (right - left) * readFraction();
    final radius = Radius.circular(trackHeight / 2);
    final activeColor = enabled ? active : active.withValues(alpha: 0.38);

    final paint = _paint..color = style.inactiveColor;
    canvas.drawRRect(
      RRect.fromLTRBR(
        left,
        cy - trackHeight / 2,
        right,
        cy + trackHeight / 2,
        radius,
      ),
      paint,
    );
    paint.color = activeColor;
    canvas.drawRRect(
      RRect.fromLTRBR(
        left,
        cy - trackHeight / 2,
        thumbX,
        cy + trackHeight / 2,
        radius,
      ),
      paint,
    );
    if (overlayAlpha > 0) {
      paint.color = active.withValues(alpha: overlayAlpha);
      canvas.drawCircle(Offset(thumbX, cy), overlayRadius, paint);
    }
    paint.color = activeColor;
    canvas.drawCircle(Offset(thumbX, cy), style.thumbRadius, paint);
  }

  @override
  bool shouldRepaint(_PlainSliderPainter old) => false;
}
