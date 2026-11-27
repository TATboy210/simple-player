/// 全屏时抑制 DWM 非客户区框架 — 消除四周细缝的 Win11 根因修复。
///
/// Why this FFI exists（2026-11-27 实测，Win11，2560x1440 @100%）：
/// 全屏窗口的矩形与客户区都已精确覆盖显示器，但 DWM 仍在窗口四边各画约 2px
/// 的灰色边框（`DWMWA_BORDER_COLOR` 默认值）。外部把同一窗口设为
/// `DWMWA_NCRENDERING_POLICY=DISABLED` 且 `DWMWA_BORDER_COLOR=NONE` 后，边缘
/// 像素与内部一致，缝隙消失。这与 nativeapi frameless 分支设置的属性相同，
/// 但这里只在全屏期间生效：不改标题栏样式、不触碰 WM_NCCALCSIZE。
///
/// 常量逐一核对 Windows SDK `dwmapi.h`（勿凭记忆改）：
/// - `DWMWA_NCRENDERING_POLICY` = 2，`DWMNCRP_USEWINDOWSTYLE` = 0，`DWMNCRP_DISABLED` = 1
/// - `DWMWA_BORDER_COLOR` = 34，`DWMWA_COLOR_DEFAULT` = 0xFFFFFFFF，`DWMWA_COLOR_NONE` = 0xFFFFFFFE
/// - `DWMWA_WINDOW_CORNER_PREFERENCE` = 33，`DWMWCP_DONOTROUND` = 1，`DWMWCP_ROUND` = 2
///   （同族备查：`DWMWCP_DEFAULT` = 0，`DWMWCP_ROUNDSMALL` = 3）
///
/// 副作用：调用 `DwmSetWindowAttribute` 改写目标 HWND 的 DWM 属性（进程内生效）。
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../../diagnostics/kernel_logger.dart';

/// `DWMWA_NCRENDERING_POLICY`（dwmapi.h 枚举值 2）。
const int _dwmwaNcRenderingPolicy = 2;

/// `DWMNCRP_USEWINDOWSTYLE`：非客户区渲染跟随窗口样式（窗口默认值）。
const int _dwmncrpUseWindowStyle = 0;

/// `DWMNCRP_DISABLED`：关闭 DWM 非客户区渲染，窗口样式不再生效。
const int _dwmncrpDisabled = 1;

/// `DWMWA_BORDER_COLOR`（dwmapi.h 枚举值 34）。
const int _dwmwaBorderColor = 34;

/// `DWMWA_COLOR_DEFAULT`：恢复系统默认边框色。
const int _dwmwaColorDefault = 0xFFFFFFFF;

/// `DWMWA_COLOR_NONE`：不画边框线。
const int _dwmwaColorNone = 0xFFFFFFFE;

/// `DWMWA_WINDOW_CORNER_PREFERENCE`（dwmapi.h 枚举值 33）。
const int _dwmwaWindowCornerPreference = 33;

/// `DWMWCP_DONOTROUND`：方角 — 全屏期间禁用 DWM 圆角。非最大化式全屏
/// （nativeapi SetFullScreen 保留非最大化形态，IsZoomed=false）下 ROUND
/// 仍生效，DWM 会按圆角剪裁四角露出缺口 — 进入全屏须同事务切方角
/// （847cb5cf 四角缝隙根因，FULLSCREEN-GAP-PROBE 候选②）。
const int _dwmwcpDoNotRound = 1;

/// `DWMWCP_ROUND`：标准圆角 — 退出全屏恢复，与 init 装配
/// `applyCornerPreference(ROUND)` 语义一致（window_service.dart 装配点）。
/// 同族对照备查（SDK dwmapi.h）：`DWMWCP_DEFAULT` = 0 / `DWMWCP_ROUNDSMALL` = 3。
const int _dwmwcpRound = 2;

@Native<Int32 Function(IntPtr, Uint32, Pointer<Uint32>, Uint32)>(
  symbol: 'DwmSetWindowAttribute',
  assetId: 'dwmapi',
)
external int _dwmSetWindowAttribute(
  int hwnd,
  int attribute,
  Pointer<Uint32> value,
  int size,
);

/// 全屏时抑制（[suppressed] = true）或恢复系统默认（false）指定 HWND 的
/// DWM 框架绘制 — 三属性同事务（D-02 路线 A）：NCRENDERING_POLICY +
/// BORDER_COLOR + CORNER_PREFERENCE 在同一调用序列一次切换，消灭
/// 「边框已抑制但圆角还在」的中间态一帧风险。
///
/// 返回两次核心属性写（框架渲染策略 / 边框色）是否都成功（HRESULT == 0）；
/// corner preference 写为 best-effort — 不支持平台（Win10 等）对属性 33
/// 返回失败 HRESULT，仅记日志不并入整体 ok 判定（守卫降级 no-op 语义，
/// 不中断全屏切换）。失败只记日志并返回 false，不抛出 — 缝隙是视觉问题，
/// 不应中断全屏切换。
/// 调用方负责平台门控（仅 Windows）；[hwnd] 为 0 时直接返回 false。
bool setDwmFrameSuppressed(int hwnd, {required bool suppressed}) {
  if (hwnd == 0) return false;
  return using((arena) {
    // 先关框架渲染策略，再换边框色；两次调用互不依赖，任一失败都记录。
    final policy = arena<Uint32>()
      ..value = suppressed ? _dwmncrpDisabled : _dwmncrpUseWindowStyle;
    final policyHr = _dwmSetWindowAttribute(
      hwnd,
      _dwmwaNcRenderingPolicy,
      policy,
      sizeOf<Uint32>(),
    );
    final border = arena<Uint32>()
      ..value = suppressed ? _dwmwaColorNone : _dwmwaColorDefault;
    final borderHr = _dwmSetWindowAttribute(
      hwnd,
      _dwmwaBorderColor,
      border,
      sizeOf<Uint32>(),
    );
    // corner preference 同事务第三写（进入方角 / 退出恢复圆角）；best-effort：
    // 失败仅记日志（HRESULT 十六进制），不影响返回值 — Win10 等不支持平台
    // 自然 no-op 降级（D-10 守卫语义），不产生失败噪音级联。
    final corner = arena<Uint32>()
      ..value = suppressed ? _dwmwcpDoNotRound : _dwmwcpRound;
    final cornerHr = _dwmSetWindowAttribute(
      hwnd,
      _dwmwaWindowCornerPreference,
      corner,
      sizeOf<Uint32>(),
    );
    if (cornerHr != 0) {
      KernelLogger.I.w(
        '[DwmFrameBridge] corner preference write failed (best-effort) '
        'hr=0x${cornerHr.toRadixString(16)} suppressed=$suppressed',
      );
    }
    final ok = policyHr == 0 && borderHr == 0;
    if (!ok) {
      KernelLogger.I.w(
        '[DwmFrameBridge] DwmSetWindowAttribute failed '
        'policy=0x${policyHr.toRadixString(16)} '
        'border=0x${borderHr.toRadixString(16)} suppressed=$suppressed',
      );
    }
    return ok;
  });
}
