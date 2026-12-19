import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';

import '../shared/secondary_surface_visibility.dart';

import '../theme/tokens.dart';
import '../../kernel/utils/time_utils.dart';
import '../../l10n/app_localizations.dart';
import '../shared/secondary_surface.dart';

part 'progress_bar_painter.dart';
part 'progress_bar_listenable.dart';
part 'progress_bar_seek_hold.dart';
part 'progress_time_preview.dart';

class _HoverState {
  const _HoverState(this.hovering, this.x);
  static const empty = _HoverState(false, 0.0);
  final bool hovering;
  final double x;

  /// 值相等 —— 悬停态只由 hovering 与 x 两个值决定（不可变值类型契约）。
  ///
  /// [ValueNotifier] 的 setter 据此短路：同 x 的悬停事件（含命中区内的纯竖移）
  /// 写入等值后不再通知，两条合并链不再逐事件扇出；写入点因此无需自己判等。
  @override
  bool operator ==(Object other) =>
      other is _HoverState && other.hovering == hovering && other.x == x;

  /// 哈希与值相等同步，同样只由 hovering 与 x 决定。
  @override
  int get hashCode => Object.hash(hovering, x);
}

/// 悬停态通知器 —— 每次真实广播前把库内的悬停通知计数加一。
///
/// 计数只供测试缝读取，生产渲染逻辑不读它；[ValueNotifier] 的 setter 在值相等时
/// 短路，同值写入不会走到这里，所以计数就是「真实通知次数」。
class _HoverNotifier extends ValueNotifier<_HoverState> {
  _HoverNotifier() : super(_HoverState.empty);

  @override
  void notifyListeners() {
    _hoverNotificationCount++;
    super.notifyListeners();
  }
}

/// 进度条 — 已播放/未播放两层圆角矩形。
/// 支持：拖拽 seek（节流+阈值）、悬停展开动画、Tooltip 淡入淡出、
/// 滚轮 seek、悬停 thumb 与禁用状态。
///
/// 路径B Commit1:数据源从 [MediaEngine] 解耦为 [position]/[duration]
/// ValueListenable + [onSeek] 回调,seek-hold 逻辑不变(只换 position 来源)。
class ProgressBar extends StatefulWidget {
  /// 当前位置(ms)— seek-hold 监听它到达目标容差。
  final ValueListenable<int> position;

  /// 总时长(ms)— <=0 视为禁用态。
  final ValueListenable<int> duration;

  /// seek 回调(ms)— 拖拽/点击/瞬时 seek 统一出口。
  final void Function(int ms) onSeek;

  /// Window resize signal — when true, skip internal bar rebuild to save CPU.
  final ValueListenable<bool>? resizing;

  /// 用户开始拖动进度条回调 — 通知 AutoHideController 冻结隐藏计时
  final VoidCallback? onSeekStart;

  /// 用户结束拖动进度条回调 — 通知 AutoHideController 重启隐藏计时
  final VoidCallback? onSeekEnd;

  const ProgressBar({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    this.resizing,
    this.onSeekStart,
    this.onSeekEnd,
  });

  @override
  State<ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<ProgressBar>
    with TickerProviderStateMixin {
  final _dragNotifier = ValueNotifier<double?>(null);
  final ValueNotifier<_HoverState> _hoverNotifier = _HoverNotifier();

  /// 系统"减少动画"偏好 — 在 [didChangeDependencies] 同步, 不在 build 内写入.
  bool _reducedMotion = false;
  double? _dragStartX;
  ({int pointer, double x})? _pendingMouseClick;

  /// 绘制态合并监听源（不含高频 position，F4）：duration/drag/高度动画
  /// 变化时直驱 [_repaint] 纯重绘并同步整百分比 Semantics，不重建 CustomPaint。
  late _MergedListenable _paintListenable;

  /// 时间预览合并监听源：仅含 duration/drag/hover，与高度展开动画隔离，
  /// 悬停展开 200ms 期间不再每帧重算 [_ProgressTimePreview] 文本布局。
  late _MergedListenable _tooltipListenable;

  /// F4 纯 repaint 信号源与整百分比分频源（活跃 position 仅挂 1 个绘制/语义监听）。
  final _repaint = _RepaintSignal();
  final _percentNotifier = _PercentNotifier(0);
  ValueListenable<int>? _positionSource;
  ValueListenable<bool>? _resizingSource;
  Timer? _seekThrottle;
  int? _lastThrottledSeekMs;
  bool _pendingTrailingSeek = false;

  /// 修 C (事件驱动 v2): dragEnd 后监听 position 到达目标才清 drag, 替代 v1
  /// 固定 300ms 定时器; 含超时兜底防 seek 失败永久卡住.
  late final _SeekHold _seekHold = _SeekHold(
    isMounted: () => mounted,
    onDone: _clearDrag,
  );

  // Tooltip 淡入淡出动画
  late final AnimationController _tooltipFadeController;
  late final Animation<double> _tooltipOpacity;

  // 悬停展开动画（3dp → 5dp）
  late final AnimationController _expandController;
  late final Animation<double> _barHeightAnimation;

  /// 常驻进度条绘制层 — 单例 [_RepaintBarPainter] 经 [_repaint] 纯重绘，
  /// 播放 tick / 拖拽移动 / 悬停展开全程零重建（Slice B）。
  late final _RepaintBarPainter _barPainter = _RepaintBarPainter(
    readFraction: () => _effectiveFraction,
    readDragging: () => _dragNotifier.value != null,
    readBarHeight: () => _barHeightAnimation.value,
    readDisabled: () => _disabled,
    signal: _repaint,
  );
  late final Widget _barLayer = RepaintBoundary(
    child: CustomPaint(size: Size.infinite, painter: _barPainter),
  );

  double get _hoverX => _hoverNotifier.value.x;

  double get _effectiveFraction {
    final dur = widget.duration.value;
    if (dur <= 0) return 0;
    final drag = _dragNotifier.value;
    if (drag != null) return drag;
    return (widget.position.value / dur).clamp(0.0, 1.0);
  }

  int get _dragPositionMs =>
      ((_dragNotifier.value ?? 0) * widget.duration.value).round();

  bool get _disabled => widget.duration.value <= 0;

  int get _percent => (_effectiveFraction * 100).round();
  void _syncPercent() => _percentNotifier.update(_percent);

  /// 仅在非窗口 resize 冻结态通知 RenderCustomPaint 重绘。
  void _triggerRepaint() {
    if (widget.resizing?.value ?? false) return;
    _repaint.tick();
  }

  void _onPositionTick() {
    _syncPercent();
    _triggerRepaint();
  }

  void _onPaintStateChanged() {
    _syncPercent();
    _triggerRepaint();
  }

  void _onResizingChanged() {
    if (!(widget.resizing?.value ?? false)) {
      _repaint.tick();
    }
  }

  /// 单一 position 监听挂接（先摘旧源防泄漏，缓解 T-09-07）。
  void _attachPosition(ValueListenable<int> next) {
    _positionSource?.removeListener(_onPositionTick);
    _positionSource = next..addListener(_onPositionTick);
  }

  /// 窗口 resize 监听挂接 — 结束 resize 时补发一帧重绘还原最新进度。
  void _attachResizing(ValueListenable<bool>? next) {
    _resizingSource?.removeListener(_onResizingChanged);
    _resizingSource = next;
    _resizingSource?.addListener(_onResizingChanged);
  }

  @override
  void initState() {
    super.initState();
    _expandController = AnimationController(
      duration: const Duration(milliseconds: Tokens.progressExpandDurationMs),
      vsync: this,
    );
    _barHeightAnimation =
        Tween<double>(
          begin: Tokens.progressBarThickness,
          end: Tokens.progressBarThicknessDrag,
        ).animate(
          CurvedAnimation(parent: _expandController, curve: Curves.easeOut),
        );
    _tooltipFadeController = AnimationController(
      duration: const Duration(milliseconds: Tokens.durationNormal),
      vsync: this,
    );
    _tooltipOpacity = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _tooltipFadeController, curve: Curves.easeOut),
    );
    _percentNotifier.syncSilent(_percent);
    _attachPosition(widget.position);
    _attachResizing(widget.resizing);
    _paintListenable = _buildPaintListenable()
      ..addListener(_onPaintStateChanged);
    _tooltipListenable = _buildTooltipListenable();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 副作用写入从 build 移到依赖变更回调 — disableAnimationsOf 已注册依赖,
    // 偏好变化时本回调重跑, 与 build 内每帧读取等价.
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (_reducedMotion == reduce) return;
    _reducedMotion = reduce;
    if (reduce) {
      _expandController.reset();
    } else if (_hoverNotifier.value.hovering || _dragNotifier.value != null) {
      _expandController.forward();
    }
  }

  /// 合并绘制态源（duration/drag/高度动画，不含高频 position 与悬停 x）；悬停边沿
  /// 对条形像素的作用全部经高度展开动画传导，无需单独的边沿信号。
  _MergedListenable _buildPaintListenable() {
    return _MergedListenable([
      widget.duration,
      _dragNotifier,
      _barHeightAnimation,
    ]);
  }

  /// 合并时间预览源（仅 duration/drag/hover，隔离高度动画）。
  _MergedListenable _buildTooltipListenable() {
    return _MergedListenable([widget.duration, _dragNotifier, _hoverNotifier]);
  }

  /// Replaces owned merged listeners when external sources are swapped.
  void _replaceListenables() {
    _paintListenable.removeListener(_onPaintStateChanged);
    _paintListenable.dispose();
    _paintListenable = _buildPaintListenable()
      ..addListener(_onPaintStateChanged);
    _tooltipListenable.dispose();
    _tooltipListenable = _buildTooltipListenable();
  }

  @override
  void didUpdateWidget(ProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final position = widget.position;
    if (oldWidget.position != position ||
        oldWidget.duration != widget.duration ||
        oldWidget.resizing != widget.resizing) {
      if (oldWidget.duration != widget.duration) {
        _replaceListenables();
      }
      if (oldWidget.resizing != widget.resizing) {
        _attachResizing(widget.resizing);
      }
      if (oldWidget.position != position) {
        _attachPosition(position);
        if (_seekHold.isActive) {
          // 源替换: hold 记住旧源, cancel 从旧源摘除; 同目标在新源上重开.
          final target = _seekHold.targetMs;
          _seekHold.cancel();
          if (target != null) _seekHold.begin(position, target);
        }
      }
      // 父级随即重跑 build 消费最新分频值，不在此触发 build 期 setState。
      _percentNotifier.syncSilent(_percent);
      _triggerRepaint();
    }
  }

  @override
  void dispose() {
    _seekThrottle?.cancel();
    _seekThrottle = null;
    _seekHold.cancel();
    _positionSource?.removeListener(_onPositionTick);
    _positionSource = null;
    _resizingSource?.removeListener(_onResizingChanged);
    _resizingSource = null;
    _paintListenable.removeListener(_onPaintStateChanged);
    _paintListenable.dispose();
    _tooltipListenable.dispose();
    _repaint.dispose();
    _percentNotifier.dispose();
    _dragNotifier.dispose();
    _hoverNotifier.dispose();
    _expandController.dispose();
    _tooltipFadeController.dispose();
    super.dispose();
  }

  void _updateTooltipVisibility() {
    final show = _hoverNotifier.value.hovering || _dragNotifier.value != null;
    // 减弱动效只禁止轨道伸缩，时间提示仍需淡入。
    if (show) {
      if (!_reducedMotion) _expandController.forward();
      _tooltipFadeController.forward();
    } else {
      if (!_reducedMotion) _expandController.reverse();
      _tooltipFadeController.reverse();
    }
  }

  /// 清 drag 并刷新 tooltip — seek-hold 完成/取消路径共用.
  void _clearDrag() {
    _dragNotifier.value = null;
    _updateTooltipVisibility();
  }

  /// drag 结束/取消统一收尾 (v0.0.8.2 审查 H-1) — onSeekEnd **无条件配对**.
  ///
  /// [cancelled] = true 为手势被系统取消 (Flutter 只调 Cancel 不调 End)。
  /// 旧实现的 onSeekEnd 被 duration>0 守卫: 拖动中 duration 翻转 ≤0 (如
  /// 停止播放) 时释放被跳过 → scrubbing 挂起信号卡死, 三玻璃面模糊永久
  /// 冻结。start 无条件, end 也必须无条件; seek 补发/清理仍守卫 duration。
  void _finishDrag({required bool cancelled}) {
    _pendingMouseClick = null;
    _dragStartX = null;
    _seekThrottle?.cancel();
    _seekThrottle = null;
    _pendingTrailingSeek = false;
    _lastThrottledSeekMs = null;
    // 配对 onSeekStart — 重启隐藏计时(即使未真正拖动也保持 start/end 配对,
    // 避免 onSeekStart cancel 了 timer 却无 onSeekEnd 重启导致控件永显).
    widget.onSeekEnd?.call();
    final release = _dragNotifier.value;
    if (release == null) return;
    // 取消路径 / duration 已翻转 ≤0: 不补发 seek / 不进 seek-hold, 仅复位拖拽态.
    if (cancelled || widget.duration.value <= 0) {
      _clearDrag();
      return;
    }
    widget.onSeek(_dragPositionMs);
    // 修 C (事件驱动 v2): 不立即清 drag — 监听 position 到达目标容差内
    // 才清, 遮住旧 stream 回拨防回跳. 超时兜底防 seek 失败永久卡住.
    _seekHold.begin(widget.position, _dragPositionMs);
    // 减弱动效下只恢复真实悬停，触屏和移出条外的拖拽没有悬停位置。
    if (!_reducedMotion || _hoverNotifier.value.hovering) {
      _hoverNotifier.value = _HoverState(
        true,
        _reducedMotion ? release : _hoverX,
      );
    }
    _updateTooltipVisibility();
  }

  void _onEnter(PointerEnterEvent _) {
    if (_disabled) return;
    _hoverNotifier.value = _HoverState(true, _hoverX);
    _updateTooltipVisibility();
  }

  void _onExit(PointerExitEvent _) {
    // 普通模式沿用原悬停状态。减弱动效下拖拽值继续驱动气泡直到松手。
    if (_dragNotifier.value != null) {
      if (_reducedMotion) _hoverNotifier.value = _HoverState.empty;
      return;
    }
    _hoverNotifier.value = _HoverState.empty;
    _updateTooltipVisibility();
  }

  void _onHover(PointerHoverEvent details, double barWidth) {
    if (_disabled) return;
    // 修 D: 直接更新 — hover 事件系统已节流,无需 postFrame 防抖
    // (原 postFrame+_hoverScheduled 引入一帧延迟+漏更新,致 tooltip 不跟手)
    _hoverNotifier.value = _HoverState(
      true,
      (details.localPosition.dx / barWidth).clamp(0.0, 1.0),
    );
  }

  void _onDragStart(DragStartDetails details) {
    if (widget.duration.value <= 0) return;
    // 新 drag 开始 — 取消上次 dragEnd 未完成的 seek hold,
    // 防旧 listener 在新 drag 期间触发完成回调清掉新 drag 状态.
    _seekHold.cancel();
    // 通知 auto-hide 冻结隐藏计时(seek 期间控件不消失)
    widget.onSeekStart?.call();
    _dragStartX = details.localPosition.dx;
    _updateTooltipVisibility();
  }

  void _onDragUpdate(DragUpdateDetails details, double barWidth) {
    if (widget.duration.value <= 0) return;
    final dx = details.localPosition.dx;
    // 拖拽阈值：防止误触
    if (_dragNotifier.value == null) {
      final start = _dragStartX;
      if (start != null && (dx - start).abs() < Tokens.progressDragThreshold) {
        return;
      }
      _dragStartX = null;
      // 触屏没有悬停边沿，只在首次越过阈值时启动时间提示。
      if (_reducedMotion && !_hoverNotifier.value.hovering) {
        _tooltipFadeController.forward();
      }
    }
    _dragNotifier.value = (dx / barWidth).clamp(0.0, 1.0);
    // 修 B + Slice B 尾沿补发：leading + trailing throttle（上限仍为
    // progressSeekThrottleMs=150ms），拖移后中途悬停不再滞留在旧窗口起点。
    final targetMs = _dragPositionMs;
    if (!(_seekThrottle?.isActive ?? false)) {
      _dispatchThrottledSeek(targetMs);
    } else if (targetMs != _lastThrottledSeekMs) {
      _pendingTrailingSeek = true;
    }
  }

  /// 派发一次节流 seek 并启动 [Tokens.progressSeekThrottleMs] 冷却窗。
  void _dispatchThrottledSeek(int targetMs) {
    _lastThrottledSeekMs = targetMs;
    _pendingTrailingSeek = false;
    widget.onSeek(targetMs);
    _seekThrottle = Timer(
      const Duration(milliseconds: Tokens.progressSeekThrottleMs),
      _onSeekThrottleExpired,
    );
  }

  /// 节流冷却窗到期 — 若窗内仍有未派发的最新拖拽位则补发一次尾沿 seek。
  void _onSeekThrottleExpired() {
    _seekThrottle = null;
    if (!mounted || !_pendingTrailingSeek) return;
    if (_dragNotifier.value == null || widget.duration.value <= 0) {
      _pendingTrailingSeek = false;
      return;
    }
    final latestMs = _dragPositionMs;
    if (latestMs == _lastThrottledSeekMs) {
      _pendingTrailingSeek = false;
      return;
    }
    _dispatchThrottledSeek(latestMs);
  }

  void _onTapDown(TapDownDetails details, double barWidth) {
    _pendingMouseClick = null;
    if (widget.duration.value <= 0) return;
    // 瞬时 seek — 配对 start+end(等同 show + scheduleHide:
    // 闪现控件,3s 后隐藏)
    widget.onSeekStart?.call();
    final fraction = (details.localPosition.dx / barWidth).clamp(0.0, 1.0);
    widget.onSeek((fraction * widget.duration.value).round());
    widget.onSeekEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    // F4：壳经 child 固定脱离 position 高频面；duration 仅刷 cursor，
    // Semantics 经整 % 分频器驱动，bar 内容经低频源 + painter 纯 repaint 驱动。
    return LayoutBuilder(
      builder: (context, constraints) {
        final barWidth = constraints.maxWidth;
        final semanticsShell = AnimatedBuilder(
          animation: _percentNotifier,
          child: _buildGestureShell(barWidth),
          builder: (context, child) => Semantics(
            label: AppLocalizations.of(context).progressBar,
            value: '${_percentNotifier.value}%',
            slider: true,
            child: child,
          ),
        );
        return ValueListenableBuilder<int>(
          valueListenable: widget.duration,
          child: semanticsShell,
          builder: (context, durationMs, child) => MouseRegion(
            cursor: durationMs <= 0
                ? SystemMouseCursors.basic
                : SystemMouseCursors.click,
            onEnter: _onEnter,
            onExit: _onExit,
            onHover: (details) => _onHover(details, barWidth),
            child: child,
          ),
        );
      },
    );
  }

  // 鼠标轻移可能已被横拖识别器接管，却还没有达到条内的拖拽阈值。
  // 仅在真实抬起时补发。取消手势也可能走 dragEnd，不能在那里补发。
  void _onMouseUp(PointerUpEvent event, double barWidth) {
    final click = _pendingMouseClick;
    if (click == null || click.pointer != event.pointer) return;
    _pendingMouseClick = null;
    if (_dragStartX == null ||
        _dragNotifier.value != null ||
        _disabled ||
        barWidth <= 0) {
      return;
    }

    // 轻微抖动按原点击点跳转。单次大幅移动后直接松手则取释放点。
    final up = event.localPosition.dx;
    final x = (up - click.x).abs() < Tokens.progressDragThreshold
        ? click.x
        : up;
    final fraction = (x / barWidth).clamp(0.0, 1.0);
    widget.onSeek((fraction * widget.duration.value).round());
  }

  /// 固定手势 + 高度壳（经 child 透传，position tick 与拖拽全程零重建条形层）。
  Widget _buildGestureShell(double barWidth) {
    return Listener(
      onPointerDown: (event) {
        if (event.kind == PointerDeviceKind.mouse &&
            event.buttons == kPrimaryMouseButton &&
            !_disabled) {
          _pendingMouseClick = (
            pointer: event.pointer,
            x: event.localPosition.dx,
          );
        }
      },
      onPointerUp: (event) => _onMouseUp(event, barWidth),
      onPointerCancel: (event) {
        if (_pendingMouseClick?.pointer == event.pointer) {
          _pendingMouseClick = null;
        }
      },
      child: _buildGestureDetector(barWidth),
    );
  }

  Widget _buildGestureDetector(double barWidth) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 修 A: 回调始终非 null,体内判断 duration; H-1: End/Cancel 互斥配对 onSeekEnd。
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: (details) => _onDragUpdate(details, barWidth),
      onHorizontalDragEnd: (_) => _finishDrag(cancelled: false),
      onHorizontalDragCancel: () => _finishDrag(cancelled: true),
      onTapDown: (details) => _onTapDown(details, barWidth),
      child: SizedBox(
        height: Tokens.progressBarHeight,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            _barLayer,
            // tooltip 仅订阅 duration/drag/hover，与高度展开动画及 position tick 隔离。
            AnimatedBuilder(
              animation: _tooltipListenable,
              builder: (context, _) => _buildTooltip(barWidth),
            ),
          ],
        ),
      ),
    );
  }

  /// 悬停/拖拽时间提示 — 无目标分数或禁用态时为空占位.
  Widget _buildTooltip(double barWidth) {
    final drag = _dragNotifier.value;
    final hover = _hoverNotifier.value;
    final fraction = drag ?? (hover.hovering ? hover.x : null);
    if (fraction == null || _disabled) {
      return const SizedBox.shrink();
    }
    // Preview presentation is isolated from seek clocks and cached painting.
    return _ProgressTimePreview(
      fraction: fraction,
      text: formatMs((fraction * widget.duration.value).round()),
      barWidth: barWidth,
      opacity: _tooltipOpacity,
    );
  }
}

/// 纯 repaint 信号源（F4）：单点转发 position tick 到 RenderCustomPaint。
class _RepaintSignal extends ChangeNotifier {
  /// 当前挂在重绘信号上的监听器个数 —— 按挂摘的调用次数加减（同一闭包重复注册
  /// 时每次注册各占一个实例），只为让监听器守恒可观测，不参与重绘逻辑。
  int _listenerCount = 0;

  /// 库内只读的监听器数；测试经测试缝取用，生产渲染逻辑不读。
  int get listenerCount => _listenerCount;

  @override
  void addListener(VoidCallback listener) {
    _listenerCount++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    // 对未注册的闭包调 removeListener 是静默返回；计数减到 0 为止，不进负数。
    if (_listenerCount > 0) {
      _listenerCount--;
    }
    super.removeListener(listener);
  }

  void tick() => notifyListeners();
}

// ── 测试缝 ──

/// 悬停通知器的真实通知次数 —— 库私有的进程级累计，由 [_HoverNotifier] 递增，
/// 不复位；测试一律读差值。
int _hoverNotificationCount = 0;

/// 仅供 widget 测试观测悬停通知次数的只读测试缝，不参与生产渲染逻辑。
@visibleForTesting
int get hoverNotificationCountForTesting => _hoverNotificationCount;

/// 仅供 widget 测试观测重绘信号的监听器数，不参与生产渲染逻辑；
/// 传入的 painter 不是本库的进度绘制器时返回 null。
@visibleForTesting
int? repaintListenerCountForTesting(CustomPainter painter) => switch (painter) {
  _RepaintBarPainter(:final _signal) => _signal.listenerCount,
  _ => null,
};

/// 整百分比分频通知器（F4 a11y）：仅整 % 边沿异值通知 Semantics；[syncSilent] 供 build 期同步。
class _PercentNotifier extends ChangeNotifier implements ValueListenable<int> {
  _PercentNotifier(this._value);
  int _value;
  @override
  int get value => _value;

  void update(int next) {
    if (_value == next) return;
    _value = next;
    notifyListeners();
  }

  void syncSilent(int next) => _value = next;
}

/// 纯 repaint 进度绘制器（F4 + Slice B）：paint 时现读原始进度/拖拽/高度/禁用态，
/// 单例复用由 [_RepaintSignal] 直驱重绘，播放与拖拽均以亚百分比浮点精度绘制。
class _RepaintBarPainter extends CustomPainter {
  _RepaintBarPainter({
    required this.readFraction,
    required this.readDragging,
    required this.readBarHeight,
    required this.readDisabled,
    required _RepaintSignal signal,
  }) : _signal = signal,
       super(repaint: signal);

  final double Function() readFraction;
  final bool Function() readDragging;
  final double Function() readBarHeight;
  final bool Function() readDisabled;

  /// 自持的重绘信号引用：CustomPainter 不暴露 repaint，子类持有它才能让监听器数
  /// 可观测；重绘仍全走父类的 repaint 通道，重绘路径本身没有变。
  final _RepaintSignal _signal;

  @override
  void paint(Canvas canvas, Size size) {
    _BarPainter(
      playedFraction: readFraction(),
      dragging: readDragging(),
      barHeight: readBarHeight(),
      disabled: readDisabled(),
    ).paint(canvas, size);
  }

  @override
  bool shouldRepaint(_RepaintBarPainter old) => false;
}
