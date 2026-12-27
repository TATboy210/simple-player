// ignore_for_file: avoid-unnecessary-stateful-widgets
/// 「视频」分区内容 (v0.0.6) — 亮度/对比度/饱和度/色调滑条 + 旋转 +
/// 宽高比 + 去隔行 + 硬解 + 重置。
///
/// 数据通道: 滑条经 [VideoProcessingService] (diff 同步引擎), 硬解经
/// [AppSettingsService] (引擎 + 落盘)。引擎侧经 mpv 属性落地, 状态
/// file-scoped 自动跨文件重放 — UI 无感知。
///
/// 订阅按字段划分: 页面 build 只拼列, 不订阅整份状态。四个调色行由
/// [VideoBoundSlider] 直接监听服务; 旋转、比例、去隔行各订阅自己字段的
/// [VideoFieldView] (派生值相等不通知)。改亮度时其余行不重建。
library;

import 'package:material_ui/material_ui.dart';
// services: LogicalKeyboardKey / KeyEventResult (material.dart 不完整导出).
import 'package:flutter/services.dart';
// foundation: ValueListenable（material_ui 不导出）.
import 'package:flutter/foundation.dart' show ValueListenable;

import '../../../kernel/models/aspect_ratio_mode.dart';
import '../../../kernel/services/app_settings_service.dart';
import '../../../kernel/services/video_processing_service.dart';
import '../../../l10n/app_localizations.dart';
import '../../shared/spin_control.dart';
import '../../theme/tokens.dart';
import 'video_bound_slider.dart';
import 'video_decode_status.dart';
import 'video_field_view.dart';
import 'video_setting_nav_row.dart';

/// 「视频」分区内容.
// ignore: avoid-unnecessary-stateful-widgets — 同 general 保守保留.
class VideoSettingsContent extends StatefulWidget {
  const VideoSettingsContent({
    super.key,
    required this.videoProcessing,
    this.settings,
    this.rowsFocusNode,
    this.scrollController,
    this.queueRevision,
    this.hwdecCurrent,
    this.deinterlaceActive,
  });

  /// 当前 route 独立附着的滚动控制器。
  final ScrollController? scrollController;

  final VideoProcessingService videoProcessing;

  /// 硬解开关通道 — null 时硬解行隐藏（纯视频处理仍可用）.
  final AppSettingsService? settings;

  /// 行导航焦点节点 — 面板注入（↑↓ 在页内控件间移动、Enter/Space 交给焦点
  /// 所在控件）；null 时不挂键盘行导航（组件级直 pump 测试退路）.
  final FocusNode? rowsFocusNode;

  /// 换片信号（引擎的 queueRevision）— 到达时让四行的待发值过期，不写任何值。
  /// null 时不接换片信号（组件级直 pump 测试退路）.
  final ValueListenable<int>? queueRevision;

  /// 实际解码方式，no 表示软解，null 表示属性不可用。
  final ValueListenable<String?>? hwdecCurrent;

  /// 去隔行是否实际生效，null 表示属性不可用。
  final ValueListenable<bool?>? deinterlaceActive;

  @override
  State<VideoSettingsContent> createState() => _VideoSettingsContentState();
}

class _VideoSettingsContentState extends State<VideoSettingsContent> {
  /// 旋转、比例、去隔行各自订阅的字段视图；别的字段变化时派生值相等，
  /// 这三行不重建。
  late VideoFieldView<int> _rotation;
  late VideoFieldView<AspectRatioMode> _aspectRatioMode;
  late VideoFieldView<bool> _deinterlaceEnabled;

  /// 每行一个作用域节点 — 不可聚焦，只给行导航定位用（「焦点在哪一行」与
  /// 「把焦点移到某一行的第一个控件」）；行序与 build 里的行序一致.
  final List<FocusNode> _rowScopes = [
    for (var i = 0; i < 8; i++) FocusNode(debugLabel: 'video-row-$i'),
  ];

  // 窄屏下复位按钮排在滑条前面，方向键仍应直接聚焦调节控件。
  final _sliders = List.generate(
    4,
    (i) => FocusNode(debugLabel: 'video-slider-$i'),
  );

  /// 复位纪元 — 单项与整组复位先加一，四行的待发值一起过期。
  ///
  /// 复位必须主动让旧回调过期：服务状态值相等时 ValueNotifier 不通知，
  /// 只靠监听状态变化挡不住旧定时器回写（探针 B4）。
  final ValueNotifier<int> _resetEpoch = ValueNotifier<int>(0);

  /// 整组复位按钮的焦点节点 — 按钮恒在焦点序列里（Tab 可达、可点），但
  /// 不进视频页 ↓ 的行导航停靠序列。
  final FocusNode _resetAllFocusNode = FocusNode(debugLabel: 'video-reset-all');

  /// 每行的失效信号 — 复位纪元加换片信号（换片信号为 null 时只传纪元）。
  /// 换片只让待发值过期，不写任何值：mpv 默认跨文件保留运行时写入的属性。
  List<Listenable> get _rowInvalidateSignals => [
    _resetEpoch,
    ?widget.queueRevision,
  ];

  /// 可导航的行索引 — 四个滑条、旋转、比例、去隔行，加随 settings 显隐的硬解
  /// 行；复位按钮不在行导航内（方向键走不到，Tab 遍历仍可达）.
  int get _rowCount => widget.settings == null ? 7 : 8;

  @override
  void initState() {
    super.initState();
    _bindFieldViews();
    // ↓↑ 必须先于行内控件被消费（滑条自己吃方向键），故走早绑定处理器；
    // 只在焦点位于本页内时接管，其余按键一律 ignored.
    FocusManager.instance.addEarlyKeyEventHandler(_earlyRowsKey);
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
    FocusManager.instance.removeEarlyKeyEventHandler(_earlyRowsKey);
    for (final node in [..._rowScopes, ..._sliders]) {
      node.dispose();
    }
    _resetAllFocusNode.dispose();
    _resetEpoch.dispose();
    _disposeFieldViews();
    super.dispose();
  }

  /// 整组复位 — 先让四行的待发值过期（复位纪元加一），再调服务层
  /// `resetAll()`。范围不变：仍是 `resetAll()` 的 7 个字段（四项调色、旋转、
  /// 比例、去隔行）；硬解走 [AppSettingsService] 的独立通道，复位不碰它。
  void _resetAll() {
    _resetEpoch.value++;
    widget.videoProcessing.resetAll();
  }

  /// 早绑定按键 — 焦点在本页内时 ↓↑ 只在行间移动（不交给控件，也不调用
  /// 遍历组的 nextFocus/previousFocus），其余按键一律 ignored.
  KeyEventResult _earlyRowsKey(KeyEvent event) {
    final rows = widget.rowsFocusNode;
    if (rows == null || !rows.hasFocus || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    // 一次按下只移动一行。拦下重复事件，避免滑条误当成数值增减。
    if (event is KeyDownEvent) {
      _moveRow(key == LogicalKeyboardKey.arrowDown ? 1 : -1);
    }
    return KeyEventResult.handled;
  }

  /// 行节点按键 — 自身持有焦点时 Enter/Space 把焦点移到第一个控件；焦点在
  /// 控件上时不拦截（交给焦点所在控件）.
  KeyEventResult _handleRowsKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isActivate =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space;
    if (!isActivate || !node.hasPrimaryFocus) return KeyEventResult.ignored;
    _focusRow(0);
    return KeyEventResult.handled;
  }

  /// ↓↑ 行间移动 — 首尾回绕；焦点不在任何行内（停在行节点上）时 ↓ 进首行、
  /// ↑ 进末行.
  void _moveRow(int direction) {
    final current = _rowScopes.indexWhere((node) => node.hasFocus);
    final start = current < 0 && direction < 0 ? 0 : current;
    _focusRow((start + direction) % _rowCount);
  }

  /// 使用 Flutter 的焦点遍历回调，同时把调节控件滚入可视区域。
  void _focusRow(int index) {
    final node = index < _sliders.length
        ? _sliders[index]
        : _firstControl(_rowScopes[index]);
    if (node?.context != null) {
      FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
        node!,
        alignment: 0.5,
      );
    }
  }

  /// 子树里第一个可聚焦的节点（前序）.
  FocusNode? _firstControl(FocusNode root) {
    for (final child in root.children) {
      if (child.canRequestFocus) return child;
      final nested = _firstControl(child);
      if (nested != null) return nested;
    }
    return null;
  }

  /// 行作用域 — 不可聚焦的 Focus，只给行导航定位用；不参与语义树
  /// （includeSemantics: false — 行内控件的语义节点保持原样）.
  Widget _row(int index, Widget child) => Focus(
    focusNode: _rowScopes[index],
    canRequestFocus: false,
    includeSemantics: false,
    child: child,
  );

  @override
  Widget build(BuildContext context) => Shortcuts(
    // 在面板拦截播放快捷键之前，就地分发开关和按钮的激活意图。
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
          ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
          ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.numpadEnter, includeRepeats: false):
          ActivateIntent(),
    },
    child: _buildRows(context),
  );

  Widget _buildRows(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FocusTraversalGroup(
      child: Focus(
        focusNode: widget.rowsFocusNode,
        skipTraversal: true,
        // 不给整页加语义节点：控件自己的语义（滑条值、开关状态）保持原样。
        includeSemantics: false,
        onKeyEvent: _handleRowsKeyEvent,
        child: Padding(
          padding: const EdgeInsets.all(Tokens.spLg),
          child: SingleChildScrollView(
            controller: widget.scrollController,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Tokens.spXs,
              children: [
                _row(
                  0,
                  VideoBoundSlider(
                    label: l10n.brightness,
                    sliderFocusNode: _sliders[0],
                    service: widget.videoProcessing,
                    read: (s) => s.brightness,
                    write: (v) => widget.videoProcessing.updateBrightness(v),
                    resetEpoch: _resetEpoch,
                    invalidateSignals: _rowInvalidateSignals,
                  ),
                ),
                _row(
                  1,
                  VideoBoundSlider(
                    label: l10n.contrast,
                    sliderFocusNode: _sliders[1],
                    service: widget.videoProcessing,
                    read: (s) => s.contrast,
                    write: (v) => widget.videoProcessing.updateContrast(v),
                    resetEpoch: _resetEpoch,
                    invalidateSignals: _rowInvalidateSignals,
                  ),
                ),
                _row(
                  2,
                  VideoBoundSlider(
                    label: l10n.saturation,
                    sliderFocusNode: _sliders[2],
                    service: widget.videoProcessing,
                    read: (s) => s.saturation,
                    write: (v) => widget.videoProcessing.updateSaturation(v),
                    resetEpoch: _resetEpoch,
                    invalidateSignals: _rowInvalidateSignals,
                  ),
                ),
                _row(
                  3,
                  VideoBoundSlider(
                    label: l10n.hue,
                    sliderFocusNode: _sliders[3],
                    service: widget.videoProcessing,
                    read: (s) => s.hue,
                    write: (v) => widget.videoProcessing.updateHue(v),
                    resetEpoch: _resetEpoch,
                    invalidateSignals: _rowInvalidateSignals,
                  ),
                ),
                const SizedBox(height: Tokens.spSm),
                _row(
                  4,
                  ValueListenableBuilder<int>(
                    valueListenable: _rotation,
                    builder: (context, rotation, _) =>
                        _buildRotationRow(l10n, rotation),
                  ),
                ),
                _row(
                  5,
                  ValueListenableBuilder<AspectRatioMode>(
                    valueListenable: _aspectRatioMode,
                    builder: (context, mode, _) =>
                        _buildAspectRatioRow(l10n, mode),
                  ),
                ),
                VideoSettingNote(text: l10n.aspectFillUnverified),
                _row(
                  6,
                  ValueListenableBuilder<bool>(
                    valueListenable: _deinterlaceEnabled,
                    builder: (context, enabled, _) => _buildSwitchRow(
                      label: l10n.enableDeinterlace,
                      value: enabled,
                      onChanged: (v) =>
                          widget.videoProcessing.updateDeinterlace(v),
                    ),
                  ),
                ),
                if (widget.deinterlaceActive case final active?)
                  DeinterlaceActualStatus(
                    videoPresent: widget.videoProcessing.videoPresent,
                    preferred: _deinterlaceEnabled,
                    active: active,
                  ),
                if (widget.settings case final settings?) ...[
                  _row(7, _buildHardwareDecodingRow(l10n, settings)),
                  VideoSettingNote(text: l10n.hardwareDecodingDesc),
                  if (widget.hwdecCurrent case final current?)
                    HwdecActualStatus(
                      videoPresent: widget.videoProcessing.videoPresent,
                      preferred: settings.hardwareDecoding,
                      current: current,
                    ),
                  // 硬解单列 — 开关行下方明示「重置画面不会更改硬件解码」。
                  VideoSettingNote(text: l10n.resetVideoNote),
                ],
                const SizedBox(height: Tokens.spSm),
                Align(
                  alignment: Alignment.centerRight,
                  // 整组复位按钮：可见文字仍是「重置全部」，读屏名称换成带
                  // 项目名的完整清单；excludeSemantics 去掉内层按钮自己的
                  // 语义节点，避免读屏重复播报。
                  child: Semantics(
                    container: true,
                    excludeSemantics: true,
                    label: l10n.resetAllVideoSemantics,
                    button: true,
                    focusable: true,
                    onTap: _resetAll,
                    child: TextButton(
                      focusNode: _resetAllFocusNode,
                      onPressed: _resetAll,
                      child: Text(
                        l10n.resetAll,
                        style: const TextStyle(
                          color: Tokens.textSecondary,
                          fontSize: Tokens.fontCaption,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 旋转行 — 0/90/180/270 四段 SpinControl (mpv video-rotate).
  Widget _buildRotationRow(AppLocalizations l10n, int rotation) {
    const degrees = <int>[0, 90, 180, 270];
    final index = degrees.indexOf(rotation).clamp(0, degrees.length - 1);
    return VideoSettingNavRow(
      label: l10n.rotation,
      child: SpinControl(
        allowMultiline: true,
        adjustmentLabel: l10n.rotation,
        options: [for (final d in degrees) '$d°'],
        currentIndex: index,
        onChanged: (i) => widget.videoProcessing.updateRotation(degrees[i]),
      ),
    );
  }

  /// 拉伸与裁剪填充须先在实机上确认画面几何，暂不开放选择。
  static const _selectableAspects = [
    AspectRatioMode.keepOriginal,
    AspectRatioMode.ratio4_3,
    AspectRatioMode.ratio16_9,
    AspectRatioMode.ratio21_9,
  ];

  /// 旧值仅作为当前值放在左边界，向右切到原始后即从列表消失。
  Widget _buildAspectRatioRow(AppLocalizations l10n, AspectRatioMode mode) {
    final modes = _selectableAspects.contains(mode)
        ? _selectableAspects
        : [mode, ..._selectableAspects];
    String label(String raw) => _aspectLabel(l10n, raw);

    return VideoSettingNavRow(
      label: l10n.aspectRatio,
      child: SpinControl(
        allowMultiline: true,
        options: [for (final m in modes) m.name],
        adjustmentLabel: l10n.aspectRatio,
        currentIndex: modes.indexOf(mode),
        formatValue: label,
        onChanged: (i) {
          final next = modes[i];
          if (_selectableAspects.contains(next)) {
            widget.videoProcessing.updateAspectRatio(next);
          }
        },
      ),
    );
  }

  /// 宽高比模式显示名 — 枚举 name → 本地化标签 (比率字符串语言无关).
  static String _aspectLabel(AppLocalizations l10n, String raw) =>
      switch (AspectRatioMode.values.firstWhere((m) => m.name == raw)) {
        AspectRatioMode.keepOriginal => l10n.aspectRatioOriginal,
        AspectRatioMode.stretch => l10n.aspectModeUnverified(
          l10n.aspectRatioStretch,
        ),
        AspectRatioMode.cropFill => l10n.aspectModeUnverified(
          l10n.aspectRatioCropFill,
        ),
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
    return VideoSettingNavRow(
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
