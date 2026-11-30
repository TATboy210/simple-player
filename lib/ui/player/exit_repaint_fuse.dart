import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../kernel/window_bridge/window_bridge.dart';

/// post-frame 调度函数形态 — 测试 seam（注入捕获式调度手动驱动收帧，
/// 不依赖真帧时序；缺省走 [ExitRepaintFuse._defaultPostFrameSchedule]）。
@visibleForTesting
typedef ExitRepaintFuseScheduler = void Function(void Function() callback);

/// O10 退出重绘保险丝（bd#106「模式恢复路径强制重绘」兜底模式）。
///
/// S-W04 定性（08-TRANSITION-EVIDENCE §SW04）：退出裸窗/错位帧族与纹理
/// 重建侧无涉（textureIdChanges 全 log 为 0），病灶在合成/布局 jank 帧与
/// DWM chrome 时序域——本保险丝是纯表现层兜底：fullscreen → 非全屏边沿
/// （windowed/maximized 都算退出落点）单发一次 post-frame nudge，强制一次
/// 重绘 passe。有界性三件套：
/// - 挂起期内不重复排队（快速双过渡 ≤1 挂起 nudge）；
/// - [dispose] 摘 listener 并作废挂起回调（addPostFrameCallback 无取消
///   API，以 disposed 旗标在回调头拦截）；
/// - 边沿条件限退出向（windowed↔maximized 与进入向零触发）。
///
/// 零 mpv 触碰、零窗口命令——不涉 v2.0 红线域。命中与否经 [onFire] 外报
/// （接线方守卫 KernelLogger 记录，供 08-03 fire 日志裁决）。调度缺省
/// [WidgetsBinding.addPostFrameCallback] 包 try/on——binding 未初始化环境
/// 不挂即不触发（07-01 偏差 3 口径）。
final class ExitRepaintFuse {
  /// 创建保险丝并挂载 mode 监听 — 边沿基线取挂载时点的 mode 值
  /// （挂载即全屏时，首个「非全屏化」落点仍视为退出边沿）。
  ExitRepaintFuse({
    required ValueListenable<WindowMode> mode,
    required this.nudge,
    this.onFire,
    @visibleForTesting ExitRepaintFuseScheduler? schedulePostFrame,
  }) : _mode = mode,
       _schedule = schedulePostFrame ?? _defaultPostFrameSchedule {
    _last = mode.value;
    mode.addListener(_onModeChanged);
  }

  static void _defaultPostFrameSchedule(void Function() callback) {
    try {
      // 下一帧渲染完成后触发 nudge —— 强制一次重绘 passe（bd#106 兜底面）。
      WidgetsBinding.instance.addPostFrameCallback((_) => callback());
    } on Object {
      // binding 未初始化环境降级 —— 不挂即不触发（07-01 偏差 3 口径）。
    }
  }

  final ValueListenable<WindowMode> _mode;
  final VoidCallback nudge;
  final void Function()? onFire;
  final ExitRepaintFuseScheduler _schedule;

  WindowMode _last = WindowMode.windowed;
  bool _pending = false;
  bool _disposed = false;

  void _onModeChanged() {
    if (_disposed) return;
    final current = _mode.value;
    final previous = _last;
    _last = current;
    // 边沿条件 = 前值 fullscreen 且新值非全屏（退出向单边沿）。
    if (!previous.isFullscreen || current.isFullscreen) return;
    if (_pending) return; // 挂起期内单发去重。
    _pending = true;
    _schedule(_fire);
  }

  void _fire() {
    if (_disposed || !_pending) return;
    _pending = false;
    nudge();
    onFire?.call();
  }

  /// 摘 listener 并作废挂起回调 — 重复调用安全（幂等）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pending = false;
    _mode.removeListener(_onModeChanged);
  }
}
