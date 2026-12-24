// ignore_for_file: avoid-unnecessary-stateful-widgets
/// 「音频」分区内容 (v0.0.6) — 音频延迟 / 字幕延迟 (毫秒级 SpinControl).
///
/// 写入通道: [AppSettingsService] — 引擎 (mpv audio-delay/sub-delay) +
/// 落盘; file-scoped 属性随新文件装载自动重放, 跨文件保持.
/// EQ 不在本期范围 (v0.0.6 用户裁决)。
///
/// 纵轴键盘导航 (v0.0.12 261009-upn)：宿主面板注入 [rowsFocusNode] 后与
/// General 同模式 — ↑↓ 在两行间移动焦点（首尾回绕）；Enter/Space 激活 =
/// 交焦当前行的 SpinControl 外壳焦点，←→ 在该层步进延迟值（SpinControl
/// D-10 同语义：边界即停）；↑↓ 随时把焦点收回行级（General「语言按钮
/// 权限移交」同款）；← 冒泡面板返回 tag 层。行高亮 = bgHover 常亮 +
/// 行首 accent 竖条（复用 General `_SettingsRow` 语法）。
///
/// 单项复位 (v0.0.14)：每行行尾一个玻璃图标按钮（tooltip 与读屏名称带
/// 项目名），点击、读屏激活或聚焦后 Enter/Space 把该延迟写回 0 ms；面板内
/// Tab 遍历把它排在本行值控件之后。行宽放不下标签时自动换成两行（标签在
/// 上，步进器与复位靠右在下），↑↓ 换行时把目标行滚入视口。
library;

import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../kernel/services/app_settings_service.dart';
import '../../../l10n/app_localizations.dart';
import '../../shared/glass_widgets.dart';
import '../../shared/spin_control.dart';
import '../../theme/tokens.dart';

/// 延迟可调范围 (毫秒) 与步长 — ±1s / 50ms 步进, 覆盖常见音画偏移场景.
const _delayMinMs = -1000;
const _delayMaxMs = 1000;
const _delayStepMs = 50;

/// 「音频」分区内容 — 订阅权威服务的延迟 revision。
/// Panel and keyboard setters refresh every mounted route without duplicating values.
class AudioSettingsContent extends StatefulWidget {
  const AudioSettingsContent({
    super.key,
    required this.settings,
    this.rowsFocusNode,
    this.scrollController,
  });

  /// 由当前设置 route 拥有，不跨 route 共享附着。
  final ScrollController? scrollController;

  final AppSettingsService settings;

  /// 行导航焦点节点 — 面板注入（↑↓/Enter 消费者）；null 时不挂键盘
  /// 导航（直 pump 测试退路，行 hover/点击不受影响）.
  final FocusNode? rowsFocusNode;

  @override
  State<AudioSettingsContent> createState() => _AudioSettingsContentState();
}

class _AudioSettingsContentState extends State<AudioSettingsContent> {
  /// 键盘行焦点索引 — 0 音频延迟 / 1 字幕延迟（行序恒定）.
  int _focusedRow = 0;

  /// 行级焦点是否在树 — 行高亮条件之一（Focus.hasFocus 含后代语义：
  /// 值控件外壳聚焦时保持 true，行高亮不闪断）.
  bool _rowsFocused = false;

  /// 行值控件外壳焦点 — Enter 激活的交焦落点；←→ 步进在此层消费
  /// （`_DelayRow._handleValueKeyEvent`），↑↓/Enter ignored 冒泡回行级.
  late final List<FocusNode> _valueFocusNodes = [
    FocusNode(debugLabel: 'audio-delay-row-value'),
    FocusNode(debugLabel: 'subtitle-delay-row-value'),
  ];

  /// 行复位按钮焦点 — 面板内 Tab 遍历的停靠点（排在行值控件之后）；
  /// Enter/Space 由按钮自身消费，不冒泡回行级。
  late final List<FocusNode> _resetFocusNodes = [
    FocusNode(debugLabel: 'audio-delay-row-reset'),
    FocusNode(debugLabel: 'subtitle-delay-row-reset'),
  ];

  /// 行的上下文锚点 — ↑↓ 换行后据此把目标行滚入视口。
  final List<GlobalKey> _rowKeys = [
    GlobalKey(debugLabel: 'audio-delay-row'),
    GlobalKey(debugLabel: 'subtitle-delay-row'),
  ];

  /// 行数 — 两行延迟恒显（服务注入在分区级把关），键盘导航行序恒定.
  int get _rowCount => 2;

  /// 构造一行延迟 — [row] 为行序，[ms] 是服务权威值，[write] 是该延迟的
  /// 设置入口；复位把该延迟写回 0 ms。[semanticDelay] 把毫秒数转成读屏
  /// 文本（带符号与本语言单位）。
  _DelayRow _delayRow(
    int row,
    String label,
    String resetLabel,
    int ms,
    ValueChanged<int> write,
    String Function(int ms) semanticDelay,
  ) {
    final (:options, :index) = _delayChoices(ms);
    return _DelayRow(
      key: _rowKeys[row],
      label: label,
      resetLabel: resetLabel,
      options: options,
      currentIndex: index,
      formatValue: (raw) => '$raw ms',
      semanticDelay: semanticDelay,
      isFocused: _rowsFocused && _focusedRow == row,
      valueFocusNode: _valueFocusNodes[row],
      resetFocusNode: _resetFocusNodes[row],
      onChanged: (i) => write(int.parse(options[i])),
      // 按钮恒可用（可聚焦、读屏可激活）；已经是 0 ms 时不重复写入，
      // 避免无效的引擎下发、落盘与读屏播报。
      onReset: () {
        if (ms != 0) write(0);
      },
    );
  }

  /// [ms] 对应的步进选项与当前索引。
  ///
  /// 常规值落在 ±1000 / 50 ms 网格上，用整张静态选项表。旧偏好可能不在
  /// 网格上，快捷键还可超出面板范围：此时只给出「向范围内走一步 / 当前值」，
  /// 保留当前读数与毫秒精度，不在打开面板时改值。
  static ({List<String> options, int index}) _delayChoices(int ms) {
    final onGrid =
        ms >= _delayMinMs && ms <= _delayMaxMs && ms % _delayStepMs == 0;
    if (onGrid) {
      return (
        options: _delayOptions,
        index: (ms - _delayMinMs) ~/ _delayStepMs,
      );
    }
    return (
      options: [
        if (ms > _delayMinMs) '${math.max(_delayMinMs, ms - _delayStepMs)}',
        '$ms',
        if (ms < _delayMaxMs) '${math.min(_delayMaxMs, ms + _delayStepMs)}',
      ],
      index: ms > _delayMinMs ? 1 : 0,
    );
  }

  static const _optionCount = ((_delayMaxMs - _delayMinMs) ~/ _delayStepMs) + 1;

  /// SpinControl 选项 — 类加载单次初始化 (v0.0.8.2: 旧实现每次 build
  /// 分配 41 字符串 × 2 行; 稳定列表命中 identical 短路重建).
  static final _delayOptions = List<String>.generate(
    _optionCount,
    (i) => '${_delayMinMs + i * _delayStepMs}',
  );

  @override
  void dispose() {
    for (final node in _valueFocusNodes) {
      node.dispose();
    }
    for (final node in _resetFocusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  /// 纵轴按键 — ↑↓ 回绕移动焦点行（并把焦点从值控件收回行级，General
  /// 「权限移交」同款）；Enter/Space 激活 = 交焦当前行值控件；其余
  /// ignored（← 冒泡给面板返回 tag 层）.
  KeyEventResult _handleRowsKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      // 方向键导航随时收回行级权威 — 值控件子模式即刻退出.
      widget.rowsFocusNode?.requestFocus();
      final dir = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      setState(() {
        _focusedRow = (_focusedRow + dir + _rowCount) % _rowCount;
      });
      _revealRow(_focusedRow, towardsEnd: dir > 0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      _activateRow(_focusedRow);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 把第 [row] 行滚入视口 — 行导航只换高亮、不换焦点节点，框架的遍历式
  /// 自动滚动不会发生。窄面板的两行式布局在字体放大后会高于内容视口，
  /// 焦点行必须跟着滚进来。向下移动时贴底、向上时贴顶（最小滚动量）；
  /// 减弱动效时直接跳到目标位置。
  void _revealRow(int row, {required bool towardsEnd}) {
    final context = _rowKeys[row].currentContext;
    if (context == null) return;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    unawaited(
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: towardsEnd
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: Tokens.durationNormal),
      ),
    );
  }

  /// 行激活 — Enter/Space 交焦当前行值控件（SpinControl 外壳焦点）；
  /// 延迟行无菜单/开关，值步进专属 ←→（此后由值控件层消费）.
  void _activateRow(int index) {
    if (index < 0 || index >= _valueFocusNodes.length) return;
    _valueFocusNodes[index].requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // 读屏文本：有符号毫秒数 + 本语言单位（视觉显示保持「450 ms」不变）。
    String semanticDelay(int ms) => l10n.delayMilliseconds(_signedMs(ms));

    return Focus(
      focusNode: widget.rowsFocusNode,
      onFocusChange: (focused) => setState(() => _rowsFocused = focused),
      onKeyEvent: _handleRowsKeyEvent,
      child: ValueListenableBuilder<int>(
        valueListenable: widget.settings.delayRevision,
        builder: (_, revision, _) => Padding(
          padding: const EdgeInsets.all(Tokens.spLg),
          child: SingleChildScrollView(
            controller: widget.scrollController,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Tokens.spXs,
              children: [
                _delayRow(
                  0,
                  l10n.audioDelay,
                  l10n.audioDelayReset,
                  widget.settings.audioDelayMs,
                  widget.settings.setAudioDelayMs,
                  semanticDelay,
                ),
                _delayRow(
                  1,
                  l10n.subtitleDelay,
                  l10n.subtitleDelayReset,
                  widget.settings.subtitleDelayMs,
                  widget.settings.setSubtitleDelayMs,
                  semanticDelay,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 读屏用的有符号毫秒数 — 正数带 `+`，负数沿用 `-`，0 不带符号。
String _signedMs(int ms) => ms > 0 ? '+$ms' : '$ms';

/// 延迟设置行 — label + SpinControl + 复位按钮。
///
/// [isFocused] 键盘焦点行高亮（bgHover 常亮 + 行首 accent 竖条，General
/// `_SettingsRow` 同语法）；[valueFocusNode] 为行值控件外壳焦点 — 聚焦时
/// ←→ 步进延迟值（与 SpinControl 自身 D-10 同语义：边界即停）。
/// [resetLabel] 是复位按钮的项目名（tooltip 与读屏名称）；[onReset] 把该
/// 延迟写回 0 ms。
class _DelayRow extends StatelessWidget {
  const _DelayRow({
    super.key,
    required this.label,
    required this.resetLabel,
    required this.options,
    required this.currentIndex,
    required this.formatValue,
    required this.onChanged,
    required this.onReset,
    required this.semanticDelay,
    this.isFocused = false,
    this.valueFocusNode,
    this.resetFocusNode,
  });

  final String label;

  /// 复位按钮的项目名 — tooltip 与读屏名称共用，两行各自独立。
  final String resetLabel;
  final List<String> options;
  final int currentIndex;
  final String Function(String) formatValue;
  final ValueChanged<int> onChanged;

  /// 复位 — 把该行的延迟写回 0 ms（经同一设置入口，不另立写通道）。
  final VoidCallback onReset;

  /// 毫秒数 → 读屏文本（带符号与本语言单位）— 数值节点与复位按钮共用。
  final String Function(int ms) semanticDelay;

  /// 键盘焦点行 — 恒亮高亮（与 hover 同色系并存）.
  final bool isFocused;

  /// 值控件外壳焦点节点 — null 时无键盘步进（指针路径不受影响）.
  final FocusNode? valueFocusNode;

  /// 复位按钮焦点节点 — 由宿主持有，null 时按钮使用自己的内部节点.
  final FocusNode? resetFocusNode;

  /// ←→ 值步进 — 与 SpinControl._moveLeft/_moveRight 同语义（边界即停），
  /// 经同一 [onChanged] 写服务（值语义单源，不在本层另立写通道）.
  KeyEventResult _handleValueKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    return switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => _step(-1),
      LogicalKeyboardKey.arrowRight => _step(1),
      // ↑↓/Enter/Space ignored — 冒泡回行级 Focus（行导航/激活）.
      _ => KeyEventResult.ignored,
    };
  }

  /// 当前显示的延迟（毫秒）— 选项文本即毫秒数。
  int get _currentMs => int.parse(options[currentIndex]);

  /// 步进一格 — 越界即停（D-03 边界变灰语义的键盘侧），吞键防泄漏.
  KeyEventResult _step(int delta) {
    final next = currentIndex + delta;
    if (next < 0 || next >= options.length) {
      return KeyEventResult.handled;
    }
    onChanged(next);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: Tokens.durationFast),
        padding: const EdgeInsets.symmetric(
          vertical: 3,
          horizontal: Tokens.spSm,
        ),
        decoration: BoxDecoration(
          color: isFocused ? Tokens.bgHover : Colors.transparent,
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        // 放得下时一行：标签居左，步进器与复位靠右；标签放不下时自动换成
        // 两行：标签在上，步进器与复位靠右在下。标签因此不折行也不截断，
        // 阅读、焦点与遍历顺序在两种布局下一致。
        child: OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.end,
          spacing: Tokens.spSm,
          overflowSpacing: Tokens.spXs,
          children: [_buildHeading(), _buildControls()],
        ),
      ),
    );
  }

  /// 标题块 — 焦点指示竖条 + 标签。
  Widget _buildHeading() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 焦点指示竖条 — 恒 2px 槽位（透明→accent 点亮），防布局跳动
        // （General _SettingsRow 同款语法）.
        AnimatedContainer(
          duration: const Duration(milliseconds: Tokens.durationFast),
          width: 2,
          height: 14,
          decoration: BoxDecoration(
            color: isFocused ? Tokens.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(Tokens.radiusBtn),
          ),
        ),
        const SizedBox(width: Tokens.spSm),
        // Flexible 给标签一个有界宽度：标签本身比整行还宽时折行，
        // 而不是让这一行横向溢出（Row 的非 flex 子项主轴无界）。
        Flexible(
          child: Text(
            label,
            style: const TextStyle(
              color: Tokens.textPrimary,
              fontSize: Tokens.fontCaption,
            ),
          ),
        ),
      ],
    );
  }

  /// 控件块 — 步进器 + 复位按钮（阅读、焦点与遍历顺序一致）。
  Widget _buildControls() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 值控件外壳焦点 — Enter 激活行的交焦落点；自身仅消费 ←→，
        // 其余键冒泡回行级 Focus（面板级 ← 返回 tag 层契约不变）.
        Focus(
          focusNode: valueFocusNode,
          onKeyEvent: (_, event) => _handleValueKeyEvent(event),
          child: SpinControl(
            options: options,
            currentIndex: currentIndex,
            formatValue: formatValue,
            onChanged: onChanged,
            // 读屏朗读带符号与本语言单位的数值，并播报每次变化
            // （焦点在复位按钮上时也能听到结果）。
            semanticFormatterCallback: (raw) => semanticDelay(int.parse(raw)),
            announceValueChanges: true,
          ),
        ),
        const SizedBox(width: Tokens.spSm),
        // 单项复位 — 与面板返回/关闭同款玻璃图标按钮（可聚焦，Enter/
        // Space 激活由按钮自身消费，不冒泡回行级）。
        GlassButton.iconOnly(
          icon: Icons.restart_alt,
          tooltip: resetLabel,
          focusNode: resetFocusNode,
          semanticsLabel: resetLabel,
          // 当前状态 — 读屏聚焦按钮时报出该项目此刻的有符号值。
          semanticsValue: semanticDelay(_currentMs),
          onPressed: onReset,
        ),
      ],
    );
  }
}
