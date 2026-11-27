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
/// DWM 框架绘制。
///
/// 返回两次 `DwmSetWindowAttribute` 是否都成功（HRESULT == 0）。失败只记日志并
/// 返回 false，不抛出 — 缝隙是视觉问题，不应中断全屏切换。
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
