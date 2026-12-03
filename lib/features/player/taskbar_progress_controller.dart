/// 任务栏进度控制器 — 播放进度 → WindowTaskbar 端口映射（D-02 仅进度）。
library;

import 'package:flutter/foundation.dart';

import '../../kernel/engine/engine_state.dart';
import '../../kernel/window_bridge/port/native_window.dart';

/// 播放进度 → 任务栏进度命令映射（12-02 D-02）。
///
/// 【进度源】与 ProgressBar 同源的引擎 ValueNotifier（position/duration ms
/// + MediaState——PlayerControlsState 亦由同一批引擎通知器转写，本控制器
/// 直订引擎源不复制既有 F4 监听结构）。
///
/// 【F4 分频纪律（Phase 9 先例硬约束）】整数 % 变化才产生一次 value 命令；
/// 状态跃迁（none/normal/paused）才产生一次状态命令；幂等去重——高频
/// position tick 不进 FFI。
///
/// 【T-12-05】duration<=0 不发 value（防除零/负值进 FFI）；
/// value clamp [0.0, 1.0]。
///
/// 【生命周期】构造即订阅三源；[dispose] 摘除监听。无媒体 → none 一次后
/// 零调用；不留脏进度（跃迁到 none 的状态命令在 [dispose] 前由 mediaState
/// 状态机驱动——closed/completed → none）。
class TaskbarProgressController {
  TaskbarProgressController({
    required this._positionMs,
    required this._durationMs,
    required this._mediaState,
    required this._sink,
  }) {
    _positionMs.addListener(_sync);
    _durationMs.addListener(_sync);
    _mediaState.addListener(_sync);
    // 初值快照：idle/初始 0 值映射为 none 且与 _lastState 初值相同 → 零调用
    // （不产生任务栏启动噪音）；有恢复场景（断点续播 pre-play 快照）由
    // 后续 notify 驱动，本快照仅校正状态基线。
    _sync();
  }

  final ValueListenable<int> _positionMs;
  final ValueListenable<int> _durationMs;
  final ValueListenable<MediaState> _mediaState;
  final void Function({required WindowTaskbarProgress state, double? value})
  _sink;

  /// 末次发出的任务栏状态（状态跃迁门）。
  WindowTaskbarProgress _lastState = WindowTaskbarProgress.none;

  /// 末次发出的整数 %（分频门；-1 = 跃迁后未发过 → 首个 % 必发一次）。
  int _lastPercent = -1;

  bool _disposed = false;

  /// 单一同步入口 — 任一源 notify 都走同一幂等管线（跃迁门 → none 早退 →
  /// 防除零 → clamp → 分频门）。
  void _sync() {
    if (_disposed) return;
    final target = switch (_mediaState.value) {
      MediaState.playing => WindowTaskbarProgress.normal,
      MediaState.paused => WindowTaskbarProgress.paused,
      // idle/opening/completed/error → 无进度（D-02：opening 不做
      // indeterminate——na.TaskbarProgressState.indeterminate 不暴露）。
      _ => WindowTaskbarProgress.none,
    };
    if (target != _lastState) {
      _lastState = target;
      _lastPercent = -1; // 跃迁重置分频门 → 跃迁后首个 % 必发一次值
      _sink(state: target);
    }
    if (target == WindowTaskbarProgress.none) return; // none 态零 value 调用
    final duration = _durationMs.value;
    if (duration <= 0) return; // T-12-05：防除零/负时长进 FFI
    final value =
        (_positionMs.value / duration).clamp(0.0, 1.0).toDouble();
    final percent = (value * 100).floor();
    if (percent == _lastPercent) return; // 同一整数 % 内 → 分频零调用
    _lastPercent = percent;
    _sink(state: target, value: value);
  }

  /// 摘除三源监听（幂等——重复调用 no-op；不留任务栏脏进度：调用方在
  /// dispose 前经 mediaState → completed/error 已收 none 一次）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _positionMs.removeListener(_sync);
    _durationMs.removeListener(_sync);
    _mediaState.removeListener(_sync);
  }
}
