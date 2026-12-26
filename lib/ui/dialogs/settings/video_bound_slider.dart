/// 视频页的绑定滑条 — 把 [SettingSliderRow] 的本地 notifier 与
/// [VideoProcessingService] 的单一状态对象双向同步；02-06 起的单项复位按钮
/// 加在这里。
library;

import 'package:material_ui/material_ui.dart';

import '../../../features/player/models/video_processing_state.dart';
import '../../../kernel/services/video_processing_service.dart';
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
  });

  final String label;
  final VideoProcessingService service;
  final double Function(VideoProcessingState) read;
  final ValueChanged<double> write;

  @override
  State<VideoBoundSlider> createState() => _VideoBoundSliderState();
}

class _VideoBoundSliderState extends State<VideoBoundSlider> {
  late final ValueNotifier<double> _notifier;

  @override
  void initState() {
    super.initState();
    _notifier = ValueNotifier<double>(widget.read(widget.service.state.value));
    widget.service.state.addListener(_syncFromService);
    _notifier.addListener(_writeToService);
  }

  @override
  void didUpdateWidget(VideoBoundSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) {
      // 服务重绑: 解绑旧服务、绑新服务, 读数取新服务的当前值。缺了它监听
      // 会留在旧服务上, 换服务后行不再跟随 (探针 B7)。
      oldWidget.service.state.removeListener(_syncFromService);
      widget.service.state.addListener(_syncFromService);
      _syncFromService();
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
    widget.service.state.removeListener(_syncFromService);
    _notifier.removeListener(_writeToService);
    _notifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SettingSliderRow(
      label: widget.label,
      notifier: _notifier,
      min: -1.0,
      max: 1.0,
      // 键盘与读屏的增减落在整数百分之一格上 (细调 1、Shift 粗调 10);
      // 读屏值带符号, 视觉读数不走这里。
      keyboardStepper: _hundredthsStep,
      semanticLabel: widget.label,
      semanticValueBuilder: _signedHundredths,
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

/// 读屏值 — 带符号的整数百分之一 (+37 / 0 / -50)。
///
/// 这里只给出带符号数值; 状态词由后续计划在本闭包里追加。视觉读数仍是
/// 37 / 0 / -50, 正数不带加号。
String _signedHundredths(double value) {
  final hundredths = (value * 100).round();
  return hundredths > 0 ? '+$hundredths' : '$hundredths';
}
