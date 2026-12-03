/// 任务栏进度控制器 — 播放进度 → WindowTaskbar 端口映射（D-02 仅进度）。
library;

import 'package:flutter/foundation.dart';

import '../../kernel/engine/engine_state.dart';
import '../../kernel/window_bridge/port/native_window.dart';

/// 播放进度 → 任务栏进度命令映射（12-02 D-02）。
///
/// 【进度源】与 ProgressBar 同源的引擎 ValueNotifier（position/duration ms
/// + MediaState——PlayerControlsState 亦由同源转写，本控制器直订引擎不复制
/// 既有 F4 监听结构）。
///
/// 【F4 分频纪律（Phase 9 先例硬约束）】整数 % 变化才产生一次 value 命令；
/// 状态跃迁（none/normal/paused）才产生一次状态命令；幂等去重——高频
/// position tick 不进 FFI。
///
/// 【T-12-05】duration<=0 不发 value（防除零/负值进 FFI）；
/// value clamp [0.0, 1.0]。
class TaskbarProgressController {
  TaskbarProgressController({
    required ValueListenable<int> positionMs,
    required ValueListenable<int> durationMs,
    required ValueListenable<MediaState> mediaState,
    required void Function({
      required WindowTaskbarProgress state,
      double? value,
    })
    sink,
  }) : _positionMs = positionMs,
       _durationMs = durationMs,
       _mediaState = mediaState,
       _sink = sink {
    throw UnimplementedError('TaskbarProgressController');
  }

  final ValueListenable<int> _positionMs;
  final ValueListenable<int> _durationMs;
  final ValueListenable<MediaState> _mediaState;
  final void Function({required WindowTaskbarProgress state, double? value})
  _sink;

  void dispose() {}
}
