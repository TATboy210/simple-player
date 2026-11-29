import 'dart:async';

import 'package:flutter/foundation.dart';

import '../port/native_window.dart';
import '../window_mode.dart';

/// 窗口模式控制（契约 4）— 意图先落 + 几何边沿现查校准。
///
/// setMode 语义 =「意图立即提交，原生状态在下一几何边沿校准」：
/// nativeapi 命令为同步 FFI marshal，无事件流可等（契约 1 零订阅），
/// maximize/unmaximize 的实际落定由引擎指标边沿触发 [syncFromNative]
/// 现查 `isMaximized` 收敛 — 与阶段二实机验证的行为一致。
class ModeController {
  ModeController({
    required this.mode,
    required this.window,
    this.calibrationCooldown = const Duration(milliseconds: 120),
  });

  /// 校准冷却窗 — metrics 突发期间 `isMaximized` 同步 FFI 读按窗合并：
  /// 首沿即读 + 尾沿脏标记补读（约 2 次/120ms 窗）。默认与
  /// NormalBoundsTracker 同拍；契约 4 与契约 9 各自独立冷却，互不共享。
  final Duration calibrationCooldown;

  /// 模式单一数据源（UI 经 WindowService.mode 消费）。
  final ValueNotifier<WindowMode> mode;

  /// 取当前绑定的原生窗口（未绑定为 null）。
  final NativeWindow? Function() window;

  Timer? _calibrationTimer;
  bool _calibrationDirty = false;

  bool _fullscreenIntent = false;

  /// 全屏意图已提交（进入/退出过渡期间校准让位，防止原生中间态把
  /// fullscreen 冲成 windowed）。
  bool get fullscreenIntent => _fullscreenIntent;

  /// 提交目标模式。全屏=同步属性写；maximize/unmaximize=命令即返。
  Future<void> setMode(WindowMode target) async {
    final window = this.window();
    if (window == null) return;
    final wasFullscreen = mode.value.isFullscreen;
    if (target.isFullscreen) {
      if (wasFullscreen) return;
      // 先提交意图+模式（全屏期间原生 maximize 映射回 fullscreen），再执行
      // 原生全屏。全屏属性经窗口线程同步执行，返回即落定。
      _fullscreenIntent = true;
      mode.value = WindowMode.fullscreen;
      // 先抑制 DWM 框架，再进入原生全屏：否则进入瞬间边框线仍会露出一帧。
      window.setFullscreenFrameSuppressed(true);
      window.isFullScreen = true;
      return;
    }
    // FS-01④ 全屏意图残留兜底（D-03，调查报告 §7.4）：异常落定（全屏中崩溃/
    // 直接关窗）后校准回写把 mode notifier 写回非全屏，但上文置位的全屏意图
    // 未走正常退出清抑制路径 — 残留的 suppressed=true 会让后续窗口化形态缺
    // DWM 边框。在早退检查之前捕获（早退与非早退两路都要据此分派），随后
    // 清零保持原行原序。hide-first 关窗发生在全屏时窗口已隐藏无视觉影响，
    // 下次会话 init 重设属性，风险可控 — 按 §7.4「已知边角」口径落兜底。
    // 注意：正常退出路径 residue 恒为 true（意图先置、退出分支内恢复），
    // 兜底恢复绝不可在此无条件发出，否则会在 fullScreen=false 之前多发一次
    // 恢复，打红既有顺序契约（fullScreen=false 先于 frameSuppressed=false）。
    final hasSuppressionResidue = _fullscreenIntent;
    _fullscreenIntent = false;
    if (mode.value == target) {
      // 残留兜底 a) 早退分支（此分支 wasFullscreen 恒为 false）：异常落定后
      // 用户再提交同模式 setMode — 恢复 suppressed=false 恰一次。
      if (hasSuppressionResidue) {
        window.setFullscreenFrameSuppressed(false);
      }
      return;
    }
    mode.value = target;
    if (wasFullscreen) {
      // 退出全屏原生已还原进入前几何（含最大化）；目标 windowed 但宿主实际
      // 是最大化时落回 maximized。
      window.isFullScreen = false;
      // 原生全屏还原后再恢复 DWM 框架，窗口化时边框线与系统一致。
      // 残留兜底 c) 正常退出（wasFullscreen=true）不发兜底 — 此处是唯一
      // 恢复点，多发会破坏「fullScreen=false 先于 frameSuppressed=false」
      // 顺序契约。
      window.setFullscreenFrameSuppressed(false);
      if (target.isWindowed && window.isMaximized) {
        mode.value = WindowMode.maximized;
      }
      return;
    }
    // 残留兜底 b) 非早退且非全屏退出（windowed→maximized/unmaximize 尾段）：
    // 异常残留下切 maximized 同样清抑制，先于原生命令下发。
    if (hasSuppressionResidue) {
      window.setFullscreenFrameSuppressed(false);
    }
    if (target.isMaximized) {
      window.maximize();
    } else {
      window.unmaximize();
    }
  }

  /// 现查宿主 `isMaximized` 校准 [mode] — 一次轻量 FFI 读按冷却窗节流。
  ///
  /// 首沿立即读并启动冷却窗；窗内到达的后续 tick 只置脏，尾沿补读一次
  /// （突发合并为「首沿 + 尾沿」至多 2 次读/窗）。动机：native_window.dart
  /// :15-16 热路径约束——resize/move 时几何边沿逐帧到达，逐 tick 同步 FFI
  /// 读占用窗口线程。早退分支（全屏意图/全屏中/未亮窗/window null）发生在
  /// 节流簿记之前：没有读就没有冷却窗。限的是每帧频率而非边沿数——每个
  /// 几何边沿仍保有校准机会（首沿即读或尾沿补读）。
  void syncFromNative({required bool revealed}) {
    // 零成本布尔检查前置、window() 取值后置——与上方文档注释「早退发生在
    // 节流簿记之前」语义对齐，不改变任何早退分支的可见行为。
    if (!revealed || _fullscreenIntent || mode.value.isFullscreen) return;
    final window = this.window();
    if (window == null) return;
    if (_calibrationTimer?.isActive ?? false) {
      _calibrationDirty = true;
      return;
    }
    _calibrate();
    _calibrationTimer = Timer(calibrationCooldown, () {
      if (!_calibrationDirty) return;
      _calibrationDirty = false;
      _calibrate();
    });
  }

  /// 执行一次现查校准（读 `isMaximized` 并写 [mode]）。
  void _calibrate() {
    final window = this.window();
    if (window == null) return;
    // 契约 4「全屏期间校准让位」的尾沿补全：120ms 置脏窗内进全屏时，尾沿
    // Timer 回调此前会绕过 syncFromNative 入口守卫直接读 isMaximized，并把
    // mode 冲回 windowed、留下意图残留。
    if (_fullscreenIntent || mode.value.isFullscreen) return;
    mode.value = window.isMaximized
        ? WindowMode.maximized
        : WindowMode.windowed;
  }

  /// 取消冷却 Timer（清理点：WindowService.dispose）— 新增 Timer 需要清理，
  /// 防止悬空回调在服务关闭后写 mode notifier。
  void dispose() {
    _calibrationTimer?.cancel();
    _calibrationTimer = null;
  }
}
