/// 视频页的绑定滑条 — 把 [SettingSliderRow] 的本地 notifier 与
/// [VideoProcessingService] 的单一状态对象双向同步；单项复位按钮加在这里
/// （读屏值同时带符号数值与状态词）。
library;

import 'package:material_ui/material_ui.dart';

import '../../../features/player/models/video_processing_state.dart';
import '../../../kernel/services/video_processing_service.dart';
import '../../../l10n/app_localizations.dart';
import '../../shared/glass_container.dart';
import '../../shared/setting_slider_row.dart';

/// 绑定滑条 — SettingSliderRow 的 ValueNotifier 与 VideoProcessingService
/// 单一状态对象双向同步: service 状态变化 → 本地 notifier (外部重放/
/// 重置场景); 本地 notifier 变化 (拖动防抖后) → update* 写入.
class VideoBoundSlider extends StatefulWidget {
  const VideoBoundSlider({
    super.key,
    required this.label,
    required this.service,
    required this.read,
    required this.write,
    required this.resetEpoch,
    required this.invalidateSignals,
    this.sliderFocusNode,
  });

  final String label;
  final FocusNode? sliderFocusNode;
  final VideoProcessingService service;
  final double Function(VideoProcessingState) read;
  final ValueChanged<double> write;

  /// 页面级复位纪元 — 单项与整组复位先加一，四行的待发值一起过期。
  ///
  /// 复位必须主动让旧回调过期：服务状态值相等时 ValueNotifier 不通知，
  /// 只靠监听状态变化挡不住旧定时器回写（探针 B4）。
  final ValueNotifier<int> resetEpoch;

  /// 让本行待发值过期的信号源 — 页面传入（复位纪元 + 换片信号）。
  final List<Listenable> invalidateSignals;

  @override
  State<VideoBoundSlider> createState() => _VideoBoundSliderState();
}

class _VideoBoundSliderState extends State<VideoBoundSlider> {
  late ValueNotifier<double> _notifier;

  /// 单项复位按钮的焦点节点 — 按钮恒在焦点序列里（Tab 可达、可点），但
  /// 不进视频页 ↓ 的行导航停靠序列（行导航按行索引移动，停在行内第一个控件）。
  late final FocusNode _resetFocusNode = FocusNode(
    debugLabel: 'video-reset-${widget.label}',
  );

  @override
  void initState() {
    super.initState();
    _bind();
  }

  void _bind() {
    _notifier = ValueNotifier<double>(widget.read(widget.service.state.value));
    widget.service.state.addListener(_syncFromService);
    _notifier.addListener(_writeToService);
  }

  void _unbind(VideoProcessingService service) {
    service.state.removeListener(_syncFromService);
    _notifier.removeListener(_writeToService);
    _notifier.dispose();
  }

  @override
  void didUpdateWidget(VideoBoundSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) {
      // 新服务使用独立的值源。即使读数相同，行也能识别换绑并丢弃旧提交。
      _unbind(oldWidget.service);
      _bind();
    }
  }

  /// service → 本地 (重置/持久回放等外部状态变化).
  void _syncFromService() {
    final value = widget.read(widget.service.state.value);
    if (_notifier.value != value) _notifier.value = value;
  }

  /// 本地 → service (拖动). 值相同 no-op 防回环.
  void _writeToService() => widget.write(_notifier.value);

  @override
  void dispose() {
    _unbind(widget.service);
    _resetFocusNode.dispose();
    super.dispose();
  }

  /// 单项复位 — 先让四行的待发值过期（复位纪元加一），再在该项当前值不为 0
  /// 时写回中性；已是 0 时不重复写入（沿用音频页的既有先例）。
  void _resetField() {
    widget.resetEpoch.value++;
    if (widget.read(widget.service.state.value) != 0) widget.write(0);
  }

  /// 读屏值 — 带符号的整数百分之一 + 当前状态词（中性 / 高于中性 / 低于中性）。
  /// 视觉读数不走这里，仍是 37 / 0 / -50。
  String _semanticValue(AppLocalizations l10n, double value) {
    final hundredths = (value * 100).round();
    final state = hundredths == 0
        ? l10n.videoValueNeutral
        : hundredths > 0
        ? l10n.videoValueAbove
        : l10n.videoValueBelow;
    return l10n.videoValueSemantic(_signedHundredths(value), state);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    String semanticValue(double value) => _semanticValue(l10n, value);
    final resetLabel = l10n.resetVideoField(widget.label);
    return SettingSliderRow(
      label: widget.label,
      sliderFocusNode: widget.sliderFocusNode,
      commitSignal: widget.service.commitRequests,
      notifier: _notifier,
      min: -1.0,
      max: 1.0,
      // 键盘与读屏的增减落在整数百分之一格上 (细调 1、Shift 粗调 10);
      // 读屏值带符号与状态词, 视觉读数不走这里。
      keyboardStepper: _hundredthsStep,
      semanticLabel: widget.label,
      semanticValueBuilder: semanticValue,
      // 复位纪元与换片信号（由页面并入本列表）都让本行的待发值过期（不提交）。
      invalidateSignals: widget.invalidateSignals,
      // 单项复位 — 与面板返回/关闭同款玻璃图标按钮：恒可点、恒在焦点序列里，
      // 读屏名称带项目名、值报当前的有符号数值与状态词。
      trailing: ValueListenableBuilder<double>(
        valueListenable: _notifier,
        builder: (context, value, _) => GlassButton.iconOnly(
          icon: Icons.restart_alt,
          tooltip: resetLabel,
          focusNode: _resetFocusNode,
          semanticsLabel: resetLabel,
          semanticsValue: semanticValue(value),
          onPressed: _resetField,
        ),
      ),
    );
  }
}

/// 键盘 / 读屏增减的步进 — 落在整数百分之一格上: 先把当前值四舍五入到
/// 格点, 再按方向走一步 (Shift 粗调 10 格), 钳在 -100..100。
///
/// 逐次累加会漂移 (连按十次 0.1 得 0.9999999999999999), 回到中性会留下
/// 残值; 先取整再走一步就不会。
double _hundredthsStep(double value, int direction, bool coarse) =>
    ((value * 100).round() + direction * (coarse ? 10 : 1)).clamp(-100, 100) /
    100;

/// 读屏的带符号数值 — 整数百分之一 (+37 / 0 / -50)，正数带 `+`。
String _signedHundredths(double value) {
  final hundredths = (value * 100).round();
  return hundredths > 0 ? '+$hundredths' : '$hundredths';
}
