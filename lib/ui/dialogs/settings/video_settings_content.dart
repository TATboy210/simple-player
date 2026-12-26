// ignore_for_file: avoid-unnecessary-stateful-widgets
/// 「视频」分区内容 (v0.0.6) — 亮度/对比度/饱和度/色调滑条 + 旋转 +
/// 宽高比 + 去隔行 + 硬解 + 重置。
///
/// 数据通道: 滑条经 [VideoProcessingService] (diff 同步引擎), 硬解经
/// [AppSettingsService] (引擎 + 落盘)。引擎侧经 mpv 属性落地, 状态
/// file-scoped 自动跨文件重放 — UI 无感知。
///
/// 订阅按字段划分: 页面 build 只拼列, 不订阅整份状态。四个调色行由
/// [_BoundSlider] 直接监听服务; 旋转、比例、去隔行各订阅自己字段的
/// [VideoFieldView] (派生值相等不通知)。改亮度时其余行不重建。
library;

import 'package:material_ui/material_ui.dart';

import '../../../features/player/models/video_processing_state.dart';
import '../../../kernel/models/aspect_ratio_mode.dart';
import '../../../kernel/services/app_settings_service.dart';
import '../../../kernel/services/video_processing_service.dart';
import '../../../l10n/app_localizations.dart';
import '../../shared/setting_slider_row.dart';
import '../../shared/spin_control.dart';
import '../../theme/tokens.dart';
import 'video_field_view.dart';

/// 「视频」分区内容.
// ignore: avoid-unnecessary-stateful-widgets — 同 general 保守保留.
class VideoSettingsContent extends StatefulWidget {
  const VideoSettingsContent({
    super.key,
    required this.videoProcessing,
    this.settings,
    this.scrollController,
  });

  /// 当前 route 独立附着的滚动控制器。
  final ScrollController? scrollController;

  final VideoProcessingService videoProcessing;

  /// 硬解开关通道 — null 时硬解行隐藏（纯视频处理仍可用）.
  final AppSettingsService? settings;

  @override
  State<VideoSettingsContent> createState() => _VideoSettingsContentState();
}

class _VideoSettingsContentState extends State<VideoSettingsContent> {
  /// 旋转、比例、去隔行各自订阅的字段视图；别的字段变化时派生值相等，
  /// 这三行不重建。
  late VideoFieldView<int> _rotation;
  late VideoFieldView<AspectRatioMode> _aspectRatioMode;
  late VideoFieldView<bool> _deinterlaceEnabled;

  @override
  void initState() {
    super.initState();
    _bindFieldViews();
  }

  @override
  void didUpdateWidget(VideoSettingsContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.videoProcessing, widget.videoProcessing)) {
      // 服务重绑: 旧视图连同对旧服务的订阅一起释放, 新视图从新服务起步。
      _disposeFieldViews();
      _bindFieldViews();
    }
  }

  void _bindFieldViews() {
    final state = widget.videoProcessing.state;
    _rotation = VideoFieldView<int>(state, (s) => s.rotation);
    _aspectRatioMode = VideoFieldView<AspectRatioMode>(
      state,
      (s) => s.aspectRatioMode,
    );
    _deinterlaceEnabled = VideoFieldView<bool>(
      state,
      (s) => s.deinterlaceEnabled,
    );
  }

  void _disposeFieldViews() {
    _rotation.dispose();
    _aspectRatioMode.dispose();
    _deinterlaceEnabled.dispose();
  }

  @override
  void dispose() {
    _disposeFieldViews();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.all(Tokens.spLg),
      child: SingleChildScrollView(
        controller: widget.scrollController,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: Tokens.spXs,
          children: [
            _BoundSlider(
              label: l10n.brightness,
              service: widget.videoProcessing,
              read: (s) => s.brightness,
              write: (v) => widget.videoProcessing.updateBrightness(v),
            ),
            _BoundSlider(
              label: l10n.contrast,
              service: widget.videoProcessing,
              read: (s) => s.contrast,
              write: (v) => widget.videoProcessing.updateContrast(v),
            ),
            _BoundSlider(
              label: l10n.saturation,
              service: widget.videoProcessing,
              read: (s) => s.saturation,
              write: (v) => widget.videoProcessing.updateSaturation(v),
            ),
            _BoundSlider(
              label: l10n.hue,
              service: widget.videoProcessing,
              read: (s) => s.hue,
              write: (v) => widget.videoProcessing.updateHue(v),
            ),
            const SizedBox(height: Tokens.spSm),
            ValueListenableBuilder<int>(
              valueListenable: _rotation,
              builder: (context, rotation, _) =>
                  _buildRotationRow(l10n, rotation),
            ),
            ValueListenableBuilder<AspectRatioMode>(
              valueListenable: _aspectRatioMode,
              builder: (context, mode, _) => _buildAspectRatioRow(l10n, mode),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: _deinterlaceEnabled,
              builder: (context, enabled, _) => _buildSwitchRow(
                label: l10n.enableDeinterlace,
                value: enabled,
                onChanged: (v) => widget.videoProcessing.updateDeinterlace(v),
              ),
            ),
            if (widget.settings case final settings?)
              _buildHardwareDecodingRow(l10n, settings),
            const SizedBox(height: Tokens.spSm),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => widget.videoProcessing.resetAll(),
                child: Text(
                  l10n.resetAll,
                  style: const TextStyle(
                    color: Tokens.textSecondary,
                    fontSize: Tokens.fontCaption,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 旋转行 — 0/90/180/270 四段 SpinControl (mpv video-rotate).
  Widget _buildRotationRow(AppLocalizations l10n, int rotation) {
    const degrees = <int>[0, 90, 180, 270];
    final index = degrees.indexOf(rotation).clamp(0, degrees.length - 1);
    return _SettingNavRow(
      label: l10n.rotation,
      child: SpinControl(
        options: [for (final d in degrees) '$d'],
        currentIndex: index,
        onChanged: (i) => widget.videoProcessing.updateRotation(degrees[i]),
      ),
    );
  }

  /// 宽高比行 — 六模式 SpinControl (stretch/cropFill 引擎侧诚实降级).
  Widget _buildAspectRatioRow(AppLocalizations l10n, AspectRatioMode mode) {
    final modes = AspectRatioMode.values;
    final index = modes.indexOf(mode).clamp(0, modes.length - 1);
    return _SettingNavRow(
      label: l10n.aspectRatio,
      child: SpinControl(
        options: [for (final m in modes) m.name],
        currentIndex: index,
        formatValue: (raw) => _aspectLabel(l10n, raw),
        onChanged: (i) => widget.videoProcessing.updateAspectRatio(modes[i]),
      ),
    );
  }

  /// 宽高比模式显示名 — 枚举 name → 本地化标签 (比率字符串语言无关).
  static String _aspectLabel(AppLocalizations l10n, String raw) =>
      switch (AspectRatioMode.values.firstWhere((m) => m.name == raw)) {
        AspectRatioMode.keepOriginal => l10n.aspectRatioOriginal,
        AspectRatioMode.stretch => l10n.aspectRatioStretch,
        AspectRatioMode.cropFill => l10n.aspectRatioCropFill,
        AspectRatioMode.ratio4_3 => '4:3',
        AspectRatioMode.ratio16_9 => '16:9',
        AspectRatioMode.ratio21_9 => '21:9',
      };

  /// 硬解行 — AppSettingsService 通道 (mpv hwdec + 落盘).
  Widget _buildHardwareDecodingRow(
    AppLocalizations l10n,
    AppSettingsService settings,
  ) {
    return ValueListenableBuilder<bool>(
      valueListenable: settings.hardwareDecoding,
      builder: (context, enabled, _) => _buildSwitchRow(
        label: l10n.hardwareDecoding,
        value: enabled,
        onChanged: settings.setHardwareDecoding,
      ),
    );
  }

  /// 通用开关行 — 行本体点击与 Switch 均可切换.
  Widget _buildSwitchRow({
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return _SettingNavRow(
      label: label,
      onTap: () => onChanged(!value),
      child: Switch(
        value: value,
        // activeColor 已废弃 (Flutter 3.31+) — 用 activeThumbColor.
        activeThumbColor: Tokens.accent,
        onChanged: onChanged,
      ),
    );
  }
}

/// 绑定滑条 — SettingSliderRow 的 ValueNotifier 与 VideoProcessingService
/// 单一状态对象双向同步: service 状态变化 → 本地 notifier (外部重放/
/// 重置场景); 本地 notifier 变化 (拖动防抖后) → update* 写入.
class _BoundSlider extends StatefulWidget {
  const _BoundSlider({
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
  State<_BoundSlider> createState() => _BoundSliderState();
}

class _BoundSliderState extends State<_BoundSlider> {
  late final ValueNotifier<double> _notifier;

  @override
  void initState() {
    super.initState();
    _notifier = ValueNotifier<double>(widget.read(widget.service.state.value));
    widget.service.state.addListener(_syncFromService);
    _notifier.addListener(_writeToService);
  }

  @override
  void didUpdateWidget(_BoundSlider oldWidget) {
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

/// 设置导航行骨架 — label + 右侧控件 (本地复刻 general 的 _SettingsRow,
/// 因后者为私有类; hover 高亮同 token).
class _SettingNavRow extends StatefulWidget {
  const _SettingNavRow({required this.label, required this.child, this.onTap});

  final String label;
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<_SettingNavRow> createState() => _SettingNavRowState();
}

class _SettingNavRowState extends State<_SettingNavRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: Tokens.durationFast),
          padding: const EdgeInsets.symmetric(
            vertical: 3,
            horizontal: Tokens.spSm,
          ),
          decoration: BoxDecoration(
            color: _hovered ? Tokens.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  style: const TextStyle(
                    color: Tokens.textPrimary,
                    fontSize: Tokens.fontCaption,
                  ),
                ),
              ),
              widget.child,
            ],
          ),
        ),
      ),
    );
  }
}
