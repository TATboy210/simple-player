import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import 'plain_slider.dart';
import 'slider_commit_scheduler.dart';

/// 滑块设置行 — label + slider + 数值显示。
///
/// 行只做「本地读数加转发」，提交时序全部交给 [SliderCommitScheduler]：
/// 首值立即、窗口内至多送一次最新值、松手补齐末值。拖动期间引擎就能
/// 收到限频的预览写入，而不是等松手才写第一笔。
///
/// 行的可用宽度小于 [Tokens.sliderRowTwoLineBreakpoint] 时改成两行：上行
/// 是名称与读数，下行是整条滑条；够宽时保持名称、滑条、读数同一行。
///
/// ```dart
/// SettingSliderRow(
///   label: '亮度',
///   notifier: brightnessNotifier,
///   min: -1.0,
///   max: 1.0,
/// )
/// ```
class SettingSliderRow extends StatefulWidget {
  final String label;
  final ValueNotifier<double> notifier;
  final double min;
  final double max;
  final int displayMultiplier;
  final String? displaySuffix;

  /// 让待发值过期的信号源（复位纪元、换片等）；默认空列表。
  ///
  /// 做成列表是因为要同时挂多个信号源。任一信号通知时：丢弃待发值、
  /// 结束拖动、读数跟随来源。不能只靠来源通知 — 来源值没变的复位不会
  /// 触发来源的监听，待发值却必须过期。
  final List<Listenable> invalidateSignals;

  /// 离开页面或退出时同步提交尚未过期的最新输入。
  final Listenable? commitSignal;

  /// 透传给 [PlainSlider]；不传即通用滑条的既有行为（区间 5% 步长、
  /// 百分比语义、无标签）。
  final double Function(double value, int direction, bool coarse)?
  keyboardStepper;
  final String Function(double value)? semanticValueBuilder;
  final String? semanticLabel;

  /// 读数右侧的可选槽位（视频页的单项复位按钮挂在这里）；单行时紧跟读数，
  /// 两行时跟随读数留在上行。不传时不占位，行的高宽与引入本槽位之前一致。
  final Widget? trailing;

  /// 行导航可直接聚焦滑条，避免双行布局中先遇到尾部按钮。
  final FocusNode? sliderFocusNode;

  const SettingSliderRow({
    super.key,
    required this.label,
    required this.notifier,
    this.min = -1.0,
    this.max = 1.0,
    this.displayMultiplier = 100,
    this.displaySuffix,
    this.invalidateSignals = const <Listenable>[],
    this.keyboardStepper,
    this.semanticValueBuilder,
    this.semanticLabel,
    this.trailing,
    this.sliderFocusNode,
    this.commitSignal,
  });

  @override
  State<SettingSliderRow> createState() => _SettingSliderRowState();
}

class _SettingSliderRowState extends State<SettingSliderRow> {
  bool _hovered = false;
  bool _dragging = false;
  double? _writing;
  late final _display = ValueNotifier<double>(widget.notifier.value);

  /// 提交时序的唯一所有者；换源时整个换掉，旧回调随之过期。
  ///
  /// 前提：来源 notifier 比行活得久（由祖先持有，卸载先子后父），否则
  /// [dispose] 里补齐末值时会写到已释放的 notifier。
  late SliderCommitScheduler _scheduler;

  @override
  void initState() {
    super.initState();
    _scheduler = _createScheduler();
    widget.notifier.addListener(_syncFromSource);
    _listenToSignals(widget.invalidateSignals);
    widget.commitSignal?.addListener(_commitPending);
  }

  SliderCommitScheduler _createScheduler() => SliderCommitScheduler(
    commit: (value) {
      // 只在同步写入期间忽略本次回声，后续外部恢复相同数值仍要更新读数。
      _writing = value;
      try {
        widget.notifier.value = value;
      } finally {
        _writing = null;
      }
    },
  );

  void _listenToSignals(List<Listenable> signals) {
    for (final signal in signals) {
      signal.addListener(_onInvalidated);
    }
  }

  void _unlistenFromSignals(List<Listenable> signals) {
    for (final signal in signals) {
      signal.removeListener(_onInvalidated);
    }
  }

  @override
  void didUpdateWidget(SettingSliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.notifier, widget.notifier)) {
      // 服务重绑：旧调度器的回调全部过期，新来源从自己的值起步。
      oldWidget.notifier.removeListener(_syncFromSource);
      widget.notifier.addListener(_syncFromSource);
      _scheduler
        ..invalidate()
        ..dispose();
      _scheduler = _createScheduler();
      _dragging = false;
      _adoptSourceValue();
    }
    // 信号源可能随重建或换源而变：先解绑旧表再绑新表，同一个信号不重复挂。
    _unlistenFromSignals(oldWidget.invalidateSignals);
    _listenToSignals(widget.invalidateSignals);
    if (!identical(widget.commitSignal, oldWidget.commitSignal)) {
      oldWidget.commitSignal?.removeListener(_commitPending);
      widget.commitSignal?.addListener(_commitPending);
    }
  }

  /// 来源通知：自己提交的回声不动待发状态；复位或外部新值优先，读数
  /// 跟随来源，过时的待发值不得回写。
  void _syncFromSource() {
    if (widget.notifier.value == _writing) return;
    _onInvalidated();
  }

  /// 让待发值过期、结束拖动，并让读数回到来源。
  void _onInvalidated() {
    _scheduler.invalidate();
    _dragging = false;
    _adoptSourceValue();
  }

  void _adoptSourceValue() {
    _display.value = widget.notifier.value;
  }

  // 拖动与键盘共用：读数立即跟手，提交交给调度器（首值立即、窗口内限频）。
  void _change(double value) {
    _display.value = value;
    _scheduler.offer(value);
  }

  // 松手与指针取消共用 onChangeEnd：把窗口里的末值立即补齐。
  void _finish(double value) {
    if (!_dragging) return;
    _commitPending();
  }

  void _commitPending() {
    _dragging = false;
    _scheduler.finish();
  }

  @override
  void dispose() {
    // 普通关面板与切页都先提交最终值，再释放调度器与监听。
    _scheduler
      ..finish()
      ..dispose();
    _unlistenFromSignals(widget.invalidateSignals);
    widget.commitSignal?.removeListener(_commitPending);
    widget.notifier.removeListener(_syncFromSource);
    _display.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 断点量的是行自己的可用宽度（含左右内边距），与 Tokens 的取值依据
        // 同口径。
        final twoLine =
            constraints.maxWidth < Tokens.sliderRowTwoLineBreakpoint;
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: Tokens.durationFast),
            // 两行时行高由内容决定：上行是文本行高，下行是滑条自身高度，
            // 中间留 Tokens.spXs；单行沿用固定的 42。
            height: twoLine ? null : 42,
            padding: const EdgeInsets.symmetric(horizontal: Tokens.spSm),
            decoration: BoxDecoration(
              color: _hovered ? Tokens.bgHover : Colors.transparent,
              borderRadius: BorderRadius.circular(Tokens.radiusSm),
            ),
            child: twoLine ? _buildTwoLine() : _buildSingleLine(),
          ),
        );
      },
    );
  }

  Widget _buildSingleLine() => Row(
    children: [
      SizedBox(width: 64, child: _label),
      Expanded(child: _slider),
      _readout,
      ..._trailing,
    ],
  );

  Widget _buildTwoLine() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(child: _label),
          _readout,
          ..._trailing,
        ],
      ),
      const SizedBox(height: Tokens.spXs),
      _slider,
    ],
  );

  Widget get _label => Text(
    widget.label,
    style: const TextStyle(
      color: Tokens.textSecondary,
      fontSize: Tokens.fontOverline,
    ),
  );

  Widget get _slider => PlainSlider(
    key: ObjectKey(widget.notifier),
    focusNode: widget.sliderFocusNode,
    trackHeight: 4,
    thumbRadius: 7,
    overlayRadius: 14,
    value: widget.notifier.value,
    valueListenable: _display,
    min: widget.min,
    max: widget.max,
    keyboardStepper: widget.keyboardStepper,
    semanticValueBuilder: widget.semanticValueBuilder,
    semanticLabel: widget.semanticLabel,
    onChangeStart: (_) => _dragging = true,
    canContinueDrag: () => _dragging,
    onChanged: _change,
    onChangeEnd: _finish,
  );

  Widget get _readout => SizedBox(
    width: 36,
    child: ValueListenableBuilder<double>(
      valueListenable: _display,
      builder: (_, value, _) => Text(
        '${(value * widget.displayMultiplier).round()}'
        '${widget.displaySuffix ?? ''}',
        textAlign: TextAlign.right,
        style: const TextStyle(
          color: Tokens.textTertiary,
          fontSize: Tokens.fontOverline,
          fontFeatures: [Tokens.tabularFigures],
        ),
      ),
    ),
  );

  /// trailing 槽位及其与读数的间距；不传时为空，不占任何宽度。
  List<Widget> get _trailing => [
    if (widget.trailing case final trailing?) ...[
      const SizedBox(width: Tokens.spXs),
      trailing,
    ],
  ];
}
