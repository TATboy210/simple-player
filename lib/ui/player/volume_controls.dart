import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import '../../l10n/app_localizations.dart';
import '../shared/glass_widgets.dart';
import '../shared/osd_overlay.dart';
import '../shared/plain_slider.dart';

/// 音量按钮（单击静音）
///
/// 路径B Commit1:数据源从 [MediaEngine] 解耦为 [volume]/[isMuted]
/// ValueListenable + [onToggleMute]/[onSetVolume] 回调。
/// v0.0.8.1 原生静音：mute 只切 [onToggleMute]（引擎写 mpv `mute` 属性），
/// 音量在静音期间不动 — 滑条停在原值，unmute 即恢复原响度，UI 侧无需
/// "静音前快照"（旧 _savedVolume 与引擎 _preMuteVolume 双份冗余已删）。
class VolumeButton extends StatefulWidget {
  final ValueListenable<double> volume;
  final ValueListenable<bool> isMuted;
  final VoidCallback onToggleMute;
  final void Function(double) onSetVolume;

  const VolumeButton({
    super.key,
    required this.volume,
    required this.isMuted,
    required this.onToggleMute,
    required this.onSetVolume,
  });

  @override
  State<VolumeButton> createState() => _VolumeButtonState();
}

class _VolumeButtonState extends State<VolumeButton> {
  /// isMuted + volume 合并监听源 — 单一订阅同时服务重建与自动取消静音,
  /// 取代原先"外层 isMuted VLB → 内层 volume VLB + 独立 volume addListener"
  /// 的重复订阅. 仅在源身份变化时重建.
  late Listenable _sources;

  /// 上次观测的音量 — 区分"音量变化"与"静音变化": 自动取消静音只应由
  /// 音量变化触发 (用户点击静音时音量 > 0 不得被误当拖滑块).
  double _lastVolume = 0;

  @override
  void initState() {
    super.initState();
    _lastVolume = widget.volume.value;
    _sources = Listenable.merge([widget.isMuted, widget.volume]);
    _sources.addListener(_onSourceChanged);
  }

  @override
  void didUpdateWidget(covariant VolumeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.volume != widget.volume ||
        oldWidget.isMuted != widget.isMuted) {
      _sources.removeListener(_onSourceChanged);
      _lastVolume = widget.volume.value;
      _sources = Listenable.merge([widget.isMuted, widget.volume]);
      _sources.addListener(_onSourceChanged);
    }
  }

  @override
  void dispose() {
    _sources.removeListener(_onSourceChanged);
    super.dispose();
  }

  /// 任一源变化: 音量变化时先做自动取消静音兜底, 再重建按钮.
  ///
  /// 静音状态下拖滑块到非零值 → 自动取消静音（UX 便捷操作）。
  /// 引擎侧 setVolume 零边界联动同语义，此处幂等兜底（兼容 FakeEngine）。
  void _onSourceChanged() {
    final volume = widget.volume.value;
    final volumeChanged = volume != _lastVolume;
    _lastVolume = volume;
    if (volumeChanged && volume > 0 && widget.isMuted.value) {
      widget.onToggleMute();
    }
    // ignore: no-empty-block
    if (mounted) setState(() {});
  }

  void _toggleMute() {
    final l10n = AppLocalizations.of(context);
    final unmuting = widget.isMuted.value;
    widget.onToggleMute();
    // unmute: 音量未被静音改动（原生静音语义）— OSD 直接显示当前值;
    // mute: 引擎层静音, 音量属性不动, 滑条保持原值.
    if (unmuting) {
      final v = widget.volume.value;
      OsdService.I.show('${(v * 100).round()}%', progress: v);
    } else {
      OsdService.I.show(l10n.mute, icon: Icons.volume_off);
    }
  }

  /// 图标随音量/静音变化: 静音或 0 → off, <0.5 → down, 否则 up.
  static IconData _iconFor({required bool muted, required double volume}) {
    if (muted || volume == 0) return Icons.volume_off;
    return volume < 0.5 ? Icons.volume_down : Icons.volume_up;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final muted = widget.isMuted.value;
    return GlassButton.iconOnly(
      icon: _iconFor(muted: muted, volume: widget.volume.value),
      iconSize: Tokens.iconLg,
      color: muted ? Tokens.accent : Tokens.textPrimary,
      onPressed: _toggleMute,
      tooltip: muted ? l10n.unmute : l10n.mute,
    );
  }
}

/// 音量滑块（内联水平条）
///
/// 拖拽期间使用 [Tokens.volumeThrottleMs] 节流引擎和 OSD 调用，
/// 松手时通过 [onChangeEnd] 立即同步最终值（零感知延迟）。
/// 鼠标滚轮保持无节流（离散事件，每秒 3-5 次）。
/// 键盘调节（聚焦滑条后方向键）与拖动共用同一条节流提交链：
/// 直达回调序列（只有 [PlainSlider.onChanged]、无 onChangeStart/End 的来源）
/// 经 State 自持 FocusNode 的 hasFocus 门放行 — 无焦点裸 onChanged
/// （旧手势残留 tearoff）一律拒绝提交；键盘分支不写局部拖拽值，
/// 视觉反馈经 [volume] 的引擎回声到达。
///
/// 路径B Commit1:数据源从 [MediaEngine] 解耦为 [volume] ValueListenable
/// + [onSetVolume] 回调。
class VolumeSlider extends StatefulWidget {
  final ValueListenable<double> volume;
  final void Function(double) onSetVolume;

  /// 子控件交互开始时通知上层冻结自动隐藏。
  final VoidCallback? onInteractionStart;

  /// 子控件交互结束时通知上层恢复既有自动隐藏策略。
  final VoidCallback? onInteractionEnd;

  /// 音量源身份键 — 显式声明音量数据源身份（源替换判定双信号之一）。
  ///
  /// Volume source identity key: an explicit, caller-declared identity for
  /// the volume data source. Contract: the value must stay stable across
  /// parent rebuilds and change only on a real source replacement (the
  /// production chain passes the `late final` PlayerControlsState instance).
  /// didUpdateWidget treats a sourceKey change as source replacement and
  /// cancels any in-flight drag; a same-key rebuild keeps the drag alive.
  /// null = 未声明：源替换检测仅依赖 volume notifier 实例身份（结构兜底
  /// 条款）。勿传入每次 build 新建的值（如内联 Object()）——那会复刻
  /// 「每次重建取消拖动」的误判（威胁 T-261009-fiu-02）。
  final Object? sourceKey;

  const VolumeSlider({
    super.key,
    required this.volume,
    required this.onSetVolume,
    this.onInteractionStart,
    this.onInteractionEnd,
    this.sourceKey,
  });

  @override
  State<VolumeSlider> createState() => _VolumeSliderState();
}

class _VolumeSliderState extends State<VolumeSlider> {
  /// 键盘路径焦点门 — State 自持节点，build 中传入 [PlainSlider.focusNode]。
  ///
  /// 键盘回归本体：直达回调序列（只有 onChanged、无 onChangeStart/End）
  /// 无法靠 _interacting 识别，必须靠焦点区分真实键盘调节与残留 tearoff。
  final FocusNode _focusNode = FocusNode(debugLabel: 'volume-slider');

  /// 节流定时器（null = 无活跃定时器）
  Timer? _throttleTimer;

  /// 节流窗口内的最新待提交音量值
  double? _pendingVolume;

  /// Local gesture authority is independent of throttled engine echoes.
  late final _displayVolume = ValueNotifier<double>(widget.volume.value);

  @override
  void initState() {
    super.initState();
    widget.volume.addListener(_syncVolume);
  }

  void _syncVolume() {
    if (_active && !_interacting) _displayVolume.value = widget.volume.value;
  }

  bool _interacting = false;
  bool _active = true;

  /// Pair the borrowed auto-hide hold with this gesture only.
  void _onChangedStart(double value) {
    if (!_active) return;
    _interacting = true;
    _displayVolume.value = value;
    widget.onInteractionStart?.call();
  }

  /// 拖拽与键盘共用的节流入口：拖动走局部值门控（视觉即时更新，引擎与
  /// OSD 仍为 100ms），非拖动走焦点门控的同一节流提交链。
  void _onChanged(double rawValue) {
    if (!_active) return;
    // 入口统一钳制（威胁 T-261009fit-01 防御纵深）：PlainSlider 自身已钳制其
    // intent 产生的值，直接回调通路（键盘/残留 tearoff）仍可能送入越界值，
    // 写法对齐滚轮路径的既有 clamp 风格。
    final v = rawValue.clamp(0.0, 1.0);
    if (_interacting) {
      _displayVolume.value = v;
      _pendingVolume = v;
      _throttleTimer ??= Timer(
        const Duration(milliseconds: Tokens.volumeThrottleMs),
        _flushPending,
      );
      return;
    }
    // ── 键盘分支：只有「焦点」能区分真实键盘调节与残留 tearoff ──
    // didUpdateWidget 的 _cancelDrag 后 State 实例存活且 _active 仍为 true，
    // 删掉此门则 volume_drag_feedback_test 的替换用例（旧回调不得复活
    // 定时器）必然转红，这是红线而非多余防御。
    if (!_focusNode.hasFocus) return;
    // 键盘调节没有 onChangeEnd 来清残留：不得直接覆盖显示值
    // （否则滑条冻死在旧值对抗引擎回声）；视觉反馈经 widget.volume 的
    // 引擎回声到达，与门控前旧实现一致。
    _pendingVolume = v;
    _throttleTimer ??= Timer(
      const Duration(milliseconds: Tokens.volumeThrottleMs),
      _flushPending,
    );
  }

  /// 定时器到期：用最新值一次性通知引擎和 OSD
  void _flushPending() {
    _throttleTimer = null;
    final v = _pendingVolume;
    _pendingVolume = null;
    if (!_active || v == null) return;
    widget.onSetVolume(v);
    OsdService.I.show('${(v * 100).round()}%', progress: v);
  }

  /// 松手时立即同步最终值（取消定时器，零延迟）
  void _onChangedEnd(double v) {
    if (!_active || !_interacting) return;
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _pendingVolume = null;
    widget.onSetVolume(v);
    OsdService.I.show('${(v * 100).round()}%', progress: v);
    _interacting = false;
    _syncVolume();
    widget.onInteractionEnd?.call();
  }

  /// Discard uncommitted work; lifecycle hooks must not call setState in build.
  void _cancelDrag({VoidCallback? onEnd}) {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _pendingVolume = null;
    final wasInteracting = _interacting;
    _interacting = false;
    _syncVolume();
    if (wasInteracting) (onEnd ?? widget.onInteractionEnd)?.call();
  }

  @override
  void didUpdateWidget(VolumeSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.volume, widget.volume)) {
      oldWidget.volume.removeListener(_syncVolume);
      widget.volume.addListener(_syncVolume);
    }
    // 双信号取消设计（威胁 T-261009-fiu-01）：任一信号触发即取消在途拖动。
    // ① notifier 实例身份（结构兜底条款，措辞不动）——即使调用方漏换
    //    sourceKey，实例替换仍触发取消；
    // ② 显式 sourceKey 契约——替代旧回调相等性推断条款：回调比较依赖
    //    tear-off == 身份语义，上游 tear-off→lambda 重构后每次重建都会
    //    误判为源替换而中途取消拖动；显式声明把身份信号契约化。
    // _cancelDrag 的旧 onInteractionEnd hook 语义（用旧 widget 通知）原样保留。
    if (!identical(oldWidget.volume, widget.volume) ||
        oldWidget.sourceKey != widget.sourceKey) {
      _cancelDrag(onEnd: oldWidget.onInteractionEnd);
    }
  }

  @override
  void deactivate() {
    _active = false;
    _cancelDrag();
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _active = true;
    _syncVolume();
  }

  @override
  void dispose() {
    widget.volume.removeListener(_syncVolume);
    _cancelDrag();
    _displayVolume.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: Tokens.volumeSliderWidth,
      child: Listener(
        // 指针取消须先于滑条手势收尾丢弃待提交值 (滑条把取消当 onChangeEnd).
        onPointerCancel: (_) => _cancelDrag(),
        // 滚轮是离散事件（~3-5 次/秒），无需节流
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            final delta = event.scrollDelta.dy > 0 ? -0.05 : 0.05;
            final v = (widget.volume.value + delta).clamp(0.0, 1.0);
            widget.onSetVolume(v);
            OsdService.I.show('${(v * 100).round()}%', progress: v);
          }
        },
        child: PlainSlider(
          focusNode: _focusNode,
          value: widget.volume.value,
          valueListenable: _displayVolume,
          onChangeStart: _onChangedStart,
          onChanged: _onChanged,
          onChangeEnd: _onChangedEnd,
        ),
      ),
    );
  }
}
