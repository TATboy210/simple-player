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
///
/// G6 过渡打点：setMode 全序列经 [onTransitionMoment] 可空 seam 外发
/// 五时刻（intent/uiSwap/suppress/snap/calibrate）— 纯同步邻位插入，
/// 零重排零 await；默认 null 时通知调用全部旁路（`?.` 单表达式），
/// 现网构造点零改动即兼容。
class ModeController {
  ModeController({
    required this.mode,
    required this.window,
    this.calibrationCooldown = const Duration(milliseconds: 120),
    this.onTransitionMoment,
  });

  // --- G6 五时刻常量（research 盘点四 §4.1 行号锁定表的 moment 名）---

  /// 意图时刻 — 全屏意图置位语句邻位（进全屏序的第 0 参考点）。
  static const momentIntent = 'intent';

  /// UI 换壳时刻 — mode 提交写点邻位（mode 提交时刻，D 列口径）。
  /// F14/F15 注记：进入/退出序中本时刻邻位后移（进入=snap 之后、退出=
  /// DWM 框架恢复之后；语义不变，时刻恒=mode 提交时刻；最大化向邻位
  /// 原位不动）。
  static const momentUiSwap = 'uiSwap';

  /// DWM 框架抑制/恢复时刻 — setFullscreenFrameSuppressed 邻位。
  static const momentSuppress = 'suppress';

  /// 原生几何命令时刻 — isFullScreen 写 / maximize()/unmaximize() 下发邻位。
  static const momentSnap = 'snap';

  /// 校准回写时刻 — 退出落回最大化回写（:87）与现查校准写（[_calibrate]）。
  static const momentCalibrate = 'calibrate';

  /// 校准冷却窗 — metrics 突发期间 `isMaximized` 同步 FFI 读按窗合并：
  /// 首沿即读 + 尾沿脏标记补读（约 2 次/120ms 窗）。默认与
  /// NormalBoundsTracker 同拍；契约 4 与契约 9 各自独立冷却，互不共享。
  final Duration calibrationCooldown;

  /// 模式单一数据源（UI 经 WindowService.mode 消费）。
  final ValueNotifier<WindowMode> mode;

  /// 取当前绑定的原生窗口（未绑定为 null）。
  final NativeWindow? Function() window;

  /// G6 过渡五时刻通知 seam — 可空回调（默认 null = 零开销直通）。
  ///
  /// 通知纪律（T-07-01）：`onTransitionMoment?.call(...)` 纯同步单表达式、
  /// 既有语句邻位插入 — 零重排、零 await、零状态读副作用，不改变任何
  /// 既有早退分支与语句顺序。机器负检（grep 逐字计数，见 07-01-PLAN
  /// verify 节）：mode 提交写点恰 4 处、全屏意图置位恰 1 处（契约 4 顺序
  /// = v1.0 竞态修复成果，动序即真回归）。seam 持有的外部闭包（诊断
  /// trace）自守异常，不得反噬窗口命令路径。
  final void Function(String moment, WindowMode target)? onTransitionMoment;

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
      // F14 进入序（FE-TRANS-01）：意图先落（契约 4 校准让位锚不变）→
      // DWM 框架抑制（防边框帧，先于原生全屏）→ 原生全屏（几何 snap）→
      // mode 提交（UI 壳换出）收尾。旧序「先提交意图+模式再原生全屏」把
      // 全屏 UI 在窗口化几何上暴露了整个原生过渡窗（FE-BASELINE D 维
      // enter uiSwapToSnap median 215000us n=31 实锚的病灶帧族）；新序把
      // 壳换出延后到几何落定之后，配合引擎在 FFI 阻塞窗内先入队的 metrics
      // 消息，setMode 返回后的首帧即「全屏 UI + 全屏几何」。全屏期间原生
      // maximize 映射回 fullscreen；全屏属性经窗口线程同步执行，返回即落定。
      _fullscreenIntent = true;
      // G6 — intent 时刻（五时刻序的 0 参考点）。
      onTransitionMoment?.call(momentIntent, WindowMode.fullscreen);
      // 先抑制 DWM 框架，再进入原生全屏：否则进入瞬间边框线仍会露出一帧。
      window.setFullscreenFrameSuppressed(true);
      // G6 — DWM 框架抑制时刻。
      onTransitionMoment?.call(momentSuppress, WindowMode.fullscreen);
      window.isFullScreen = true;
      // G6 — 原生全屏命令时刻。
      onTransitionMoment?.call(momentSnap, WindowMode.fullscreen);
      // mode 提交（UI 壳换出）= 进全屏序收尾（F14 后移——写点全文件恰 4 处
      // 的机器负检口径不变，此处仅邻位后移）。
      mode.value = WindowMode.fullscreen;
      // G6 — UI 换壳提交时刻（语义不变：时刻恒=mode 提交时刻，邻位后移）。
      onTransitionMoment?.call(momentUiSwap, WindowMode.fullscreen);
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
        // G6 — 残留兜底恢复时刻（无 uiSwap 无会话归属，trace 侧忽略）。
        onTransitionMoment?.call(momentSuppress, target);
      }
      return;
    }
    if (wasFullscreen) {
      // F15 退出序（FE-TRANS-01，对称 F14 进入序）：原生还原（几何 snap，
      // isFullScreen=false 同步阻塞还原窗——FE-BASELINE D 维 exit uiSwapToSnap
      // median 124142us 病灶窗实锚）→ DWM 框架恢复 → mode 提交（UI 壳换出）
      // 收尾。旧序「先提交壳再原生还原」把窗口化 UI 在全屏几何上暴露了整个
      // 还原窗；新序把壳换出延后到几何落定与框架恢复之后，setMode 返回后的
      // 首帧即「窗口化 UI + 窗口化几何 + DWM 边框」。v1.0 顺序契约
      // （fullScreen=false 先于 frameSuppressed=false）与残留兜底 a/b/c 恢复
      // 点原相对序不变。
      // 退出全屏原生已还原进入前几何（含最大化）；目标 windowed 但宿主实际
      // 是最大化时落回 maximized。
      window.isFullScreen = false;
      // G6 — 原生全屏还原命令时刻。
      onTransitionMoment?.call(momentSnap, target);
      // 原生全屏还原后再恢复 DWM 框架，窗口化时边框线与系统一致。
      // 残留兜底 c) 正常退出（wasFullscreen=true）不发兜底 — 此处是唯一
      // 恢复点，多发会破坏「fullScreen=false 先于 frameSuppressed=false」
      // 顺序契约。
      window.setFullscreenFrameSuppressed(false);
      // G6 — DWM 框架恢复时刻。
      onTransitionMoment?.call(momentSuppress, target);
      // mode 提交（UI 壳换出）= 退出序收尾（F15 对称后移——分流自原共用
      // 写点，非全屏退出路径的同名写点在下方原相对位保留）。
      mode.value = target;
      // G6 — UI 换壳提交时刻（语义不变：时刻恒=壳提交时刻，邻位后移）。
      onTransitionMoment?.call(momentUiSwap, target);
      if (target.isWindowed && window.isMaximized) {
        mode.value = WindowMode.maximized;
        // G6 — 退出落回最大化的校准回写（research §4.1 归 calibrate）。
        onTransitionMoment?.call(momentCalibrate, WindowMode.maximized);
      }
      return;
    }
    // 非全屏退出路径（windowed↔maximized 命令向）：壳提交写点原相对位保留
    // （提交 → 残留兜底 b → maximize/unmaximize 命令——本向通知序零变化）。
    mode.value = target;
    // G6 — UI 换壳提交时刻（本向写点）。
    onTransitionMoment?.call(momentUiSwap, target);
    // 残留兜底 b) 非早退且非全屏退出（windowed→maximized/unmaximize 尾段）：
    // 异常残留下切 maximized 同样清抑制，先于原生命令下发。
    if (hasSuppressionResidue) {
      window.setFullscreenFrameSuppressed(false);
      // G6 — 残留兜底恢复时刻（先于原生命令下发）。
      onTransitionMoment?.call(momentSuppress, target);
    }
    if (target.isMaximized) {
      window.maximize();
      // G6 — maximize 命令下发时刻（ShowWindow 系统动画起点）。
      onTransitionMoment?.call(momentSnap, WindowMode.maximized);
    } else {
      window.unmaximize();
      // G6 — unmaximize 命令下发时刻。
      onTransitionMoment?.call(momentSnap, WindowMode.windowed);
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
    // G6 — 几何边沿现查校准写回时刻（读已落定的 notifier 值转发，零 FFI
    // 副作用 — 重读 isMaximized 会翻倍 FFI 读频并打红 D2 冷却窗读数断言）。
    onTransitionMoment?.call(momentCalibrate, mode.value);
  }

  /// 取消冷却 Timer（清理点：WindowService.dispose）— 新增 Timer 需要清理，
  /// 防止悬空回调在服务关闭后写 mode notifier。
  void dispose() {
    _calibrationTimer?.cancel();
    _calibrationTimer = null;
  }
}
