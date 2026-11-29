# tool/smoke/dwm_attribute_probe.ps1 - FS-02 DWM 属性只读探针（Phase 3, Plan 03-04 交付）
#
# stdout-only 三铁律（沿 tool/audit/kernel_logger_gate.sh 先例声明形态）：
#   1. 只读：仅调用 dwmapi.dll 的 DwmGetWindowAttribute（Get 语义）；绝不调用
#      DwmSetWindowAttribute 或任何改写窗口状态的 API（威胁模型 T-03-09/T-03-10
#      缓解口径：误调 Set 会改窗口属性，本探针面只有 Get）。
#   2. 零文件写入、零网络、零输入面：全部判定结论只输出到 stdout；不读 stdin、
#      不写任何文件（含临时文件）、不发起任何网络访问。
#   3. 退出码口径：0 = PASS（判读全过，或未带 -Expect 的纯读值模式）；1 = FAIL
#      （任一属性判读不符或参数错误）；2 = SKIP（目标窗口未找到——显式带原因，
#      上游 smoke_check.sh dwm 模式按 SKIP 口径透传，不计 FAIL）。
#
# 判读口径（预期值表与 lib/kernel/bridge/win32/dwm_frame_bridge.dart 常量逐一
# 对照；改桥常量时必须同步改此表并重跑 -SelfTest 守卫）：
#   fullscreen : 属性 33 DWMWA_WINDOW_CORNER_PREFERENCE = 1          (DWMWCP_DONOTROUND)
#                属性 34 DWMWA_BORDER_COLOR             = 0xFFFFFFFE (DWMWA_COLOR_NONE)
#                属性 2  DWMWA_NCRENDERING_POLICY       = 1          (DWMNCRP_DISABLED)
#   windowed   : 属性 33 DWMWA_WINDOW_CORNER_PREFERENCE = 2          (DWMWCP_ROUND)
#                属性 34 DWMWA_BORDER_COLOR             = 0xFFFFFFFF (DWMWA_COLOR_DEFAULT)
#                属性 2  DWMWA_NCRENDERING_POLICY       = 0          (DWMNCRP_USEWINDOWSTYLE)
#
#   - 预期值表以 Win11 DWM 语义为基准（属性 33 在 Win10 Get 失败属预期 no-op
#     平台——HRESULT 如实上报；Win10 对照走 03-VERIFICATION.md ④节 gate-out 口径）。
#   - -Expect 缺省时只打印读值不判读（03-VERIFICATION.md ①节基线复现用：修复前
#     全屏读值应等于 windowed 列语义 = DWM 属性全未切换的机器证据）。
#
# 用法（Git Bash 会话期，目标应用存活后执行）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool/smoke/dwm_attribute_probe.ps1 -SelfTest
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool/smoke/dwm_attribute_probe.ps1 [-Expect fullscreen|windowed]
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool/smoke/dwm_attribute_probe.ps1 -ProcessName simple_player_flutter -Expect fullscreen
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool/smoke/dwm_attribute_probe.ps1 -WindowHandle 0x000A1B2C -Expect windowed
#   smoke_check.sh dwm 模式委托本探针并透传参数与退出码：
#     bash tool/smoke/smoke_check.sh dwm [-Expect fullscreen]
#
# 目标窗口解析：-WindowHandle 显式 HWND 优先（hex/dec 均可）；否则按 -ProcessName
# 找进程（先精确名再通配名）取第一个 MainWindowHandle 非零的进程。找不到进程 /
# 主窗口句柄为 0 = SKIP 退出码 2。

param(
    [string]$ProcessName = 'simple_player_flutter',
    [string]$WindowHandle = '',
    [string]$Expect = '',
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'

# 输出编码：Windows PowerShell 5.1 重定向 stdout 默认走 OEM 代码页，会话捕获方
# （Git Bash / smoke_check.sh）按 UTF-8 判读——显式切 UTF-8 保证中文与判定 token
# 不乱码；无控制台句柄时设置失败则降级为系统默认（只读面不变）。
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------------------
# 预期值表（fullscreen / windowed x 属性 33/34/2；与 dwm_frame_bridge.dart 常量
# 逐一对照，-SelfTest 会做两侧对照校验——守卫有牙）
# 注意：PowerShell 十六进制字面量 0xFFFFFFFF/0xFFFFFFFE 被解析为 Int32 负数
# （-1/-2），直接 [uint32] 转换负数会抛错——一律用 [Convert]::ToUInt32(hex,16)。
# ---------------------------------------------------------------------------
$script:ExpectedTable = @{
    fullscreen = @(
        @{ Attr = [uint32]33; Name = 'DWMWA_WINDOW_CORNER_PREFERENCE'; Value = [uint32]1;                           Sem = 'DWMWCP_DONOTROUND' },
        @{ Attr = [uint32]34; Name = 'DWMWA_BORDER_COLOR';             Value = [Convert]::ToUInt32('FFFFFFFE', 16); Sem = 'DWMWA_COLOR_NONE' },
        @{ Attr = [uint32]2;  Name = 'DWMWA_NCRENDERING_POLICY';       Value = [uint32]1;                           Sem = 'DWMNCRP_DISABLED' }
    )
    windowed = @(
        @{ Attr = [uint32]33; Name = 'DWMWA_WINDOW_CORNER_PREFERENCE'; Value = [uint32]2;                           Sem = 'DWMWCP_ROUND' },
        @{ Attr = [uint32]34; Name = 'DWMWA_BORDER_COLOR';             Value = [Convert]::ToUInt32('FFFFFFFF', 16); Sem = 'DWMWA_COLOR_DEFAULT' },
        @{ Attr = [uint32]2;  Name = 'DWMWA_NCRENDERING_POLICY';       Value = [uint32]0;                           Sem = 'DWMNCRP_USEWINDOWSTYLE' }
    )
}

# 桥侧常量对照表（-SelfTest 用）：预期值 <- 对应 dwm_frame_bridge.dart 常量名
$script:BridgeCrossCheck = @(
    @{ Desc = 'attr id 33'; Bridge = '_dwmwaWindowCornerPreference'; Expect = 33 },
    @{ Desc = 'attr id 34'; Bridge = '_dwmwaBorderColor';            Expect = 34 },
    @{ Desc = 'attr id 2';  Bridge = '_dwmwaNcRenderingPolicy';      Expect = 2 },
    @{ Desc = 'fullscreen 33'; Bridge = '_dwmwcpDoNotRound';         Expect = 1 },
    @{ Desc = 'windowed 33';   Bridge = '_dwmwcpRound';              Expect = 2 },
    @{ Desc = 'fullscreen 34'; Bridge = '_dwmwaColorNone';           Expect = '0xFFFFFFFE' },
    @{ Desc = 'windowed 34';   Bridge = '_dwmwaColorDefault';        Expect = '0xFFFFFFFF' },
    @{ Desc = 'fullscreen 2';  Bridge = '_dwmncrpDisabled';          Expect = 1 },
    @{ Desc = 'windowed 2';    Bridge = '_dwmncrpUseWindowStyle';    Expect = 0 }
)

function Format-DwmValue {
    # 属性 34 (BORDER_COLOR) 以 hex 展示（0xFFFFFFFE/0xFFFFFFFF 语义直观），
    # 其余属性以十进制展示（预期值表口径）。
    param([uint32]$Attr, [uint32]$Value)
    if ($Attr -eq 34) {
        return ('0x{0:X8}' -f $Value)
    }
    return ('{0}' -f $Value)
}

function Invoke-SelfTest {
    # 自检模式：打印全屏/窗口化 x 三属性预期值表（6 行）并做桥源码对照（守卫有牙：
    # 常量表写错时自检输出即暴露 / 桥常量漂移时对照 FAIL）。供 CI 与计划 verify 使用。
    Write-Output 'DWM 探针自检 - 预期值表（与 lib/kernel/bridge/win32/dwm_frame_bridge.dart 常量逐一对照）'
    foreach ($mode in @('fullscreen', 'windowed')) {
        Write-Output ("{0}:" -f $mode)
        foreach ($row in $script:ExpectedTable[$mode]) {
            Write-Output ("  属性={0} {1} 预期={2}({3})" -f $row.Attr, $row.Name, (Format-DwmValue -Attr $row.Attr -Value $row.Value), $row.Sem)
        }
    }
    # 桥源码对照（best-effort：桥文件经脚本位置上溯定位；找不到则跳过不判失败）
    $bridgePath = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'lib/kernel/bridge/win32/dwm_frame_bridge.dart'
    if (-not (Test-Path -LiteralPath $bridgePath)) {
        Write-Output ("CROSS-CHECK SKIP: 未找到桥源码文件（{0}）——仅打印预期值表，不影响自检通过" -f $bridgePath)
        Write-Output 'SELFTEST PASS（预期值表 6 行齐备）'
        exit 0
    }
    $bridgeText = [System.IO.File]::ReadAllText($bridgePath)
    $crossFail = 0
    foreach ($item in $script:BridgeCrossCheck) {
        $pattern = ('\b' + [regex]::Escape($item.Bridge) + '\s*=\s*(0[xX][0-9A-Fa-f]+|\d+)')
        $match = [regex]::Match($bridgeText, $pattern)
        if (-not $match.Success) {
            Write-Output ("CROSS-CHECK FAIL {0}: 桥常量 {1} 未找到（源码漂移或改名）" -f $item.Desc, $item.Bridge)
            $crossFail++
            continue
        }
        $captured = $match.Groups[1].Value
        $probeShown = ('{0}' -f $item.Expect)
        if ($captured.ToLower() -eq $probeShown.ToLower()) {
            Write-Output ("CROSS-CHECK PASS {0}: 探针预期={1} = 桥常量 {2}={3}" -f $item.Desc, $probeShown, $item.Bridge, $captured)
        }
        else {
            Write-Output ("CROSS-CHECK FAIL {0}: 探针预期={1} != 桥常量 {2}={3}（两侧常量表漂移）" -f $item.Desc, $probeShown, $item.Bridge, $captured)
            $crossFail++
        }
    }
    if ($crossFail -gt 0) {
        Write-Output ("SELFTEST FAIL（预期值表 6 行已打印，但桥源码对照 {0} 项不符——守卫有牙，先对齐常量表再复测）" -f $crossFail)
        exit 1
    }
    Write-Output 'SELFTEST PASS（预期值表 6 行齐备 + 桥源码对照 9 项全过）'
    exit 0
}

function Add-DwmProbeType {
    # P/Invoke dwmapi 的 DwmGetWindowAttribute（只读 Get；同一进程重复进入时跳过
    # 重复编译——-File 单进程形态通常只走一次）。
    if ('DwmAttributeProbeNative' -as [type]) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class DwmAttributeProbeNative
{
    // 只读 Get；PreserveSig 保持 HRESULT 返回值语义（非抛异常）。
    [DllImport("dwmapi.dll", PreserveSig = true)]
    public static extern int DwmGetWindowAttribute(IntPtr hwnd, uint attribute, out uint value, uint sizeOfValue);
}
"@
}

function Read-DwmAttribute {
    # 读单属性：返回 @{ Hr = HRESULT; Value = DWORD }。Get 失败时 Value 无意义，
    # 调用方按 Hr 分支如实上报（Win10 属性 33 属预期 no-op 平台）。
    param([IntPtr]$Hwnd, [uint32]$Attr)
    $value = [uint32]0
    $hr = [DwmAttributeProbeNative]::DwmGetWindowAttribute($Hwnd, $Attr, [ref]$value, [uint32]4)
    return @{ Hr = [int32]$hr; Value = $value }
}

function Resolve-TargetWindow {
    # 目标窗口解析：-WindowHandle 显式优先，其次按进程名找 MainWindowHandle。
    # 返回 @{ Hwnd; Source; Title }；窗口不可得时返回 $null 并已输出 SKIP 行。
    if ($WindowHandle -ne '') {
        $num = 0
        try {
            if ($WindowHandle -match '^\s*0[xX]') {
                $num = [Convert]::ToInt64(($WindowHandle -replace '^\s*0[xX]', ''), 16)
            }
            else {
                $num = [Convert]::ToInt64($WindowHandle, 10)
            }
        }
        catch {
            Write-Output ("FAIL 参数错误: -WindowHandle '{0}' 无法解析为 HWND（支持 hex 0x... / 十进制）" -f $WindowHandle)
            exit 1
        }
        if ($num -eq 0) {
            Write-Output 'SKIP 显式 -WindowHandle 为 0（HWND 0 无效——请传真实窗口句柄）'
            exit 2
        }
        return @{ Hwnd = [IntPtr]$num; Source = ('explicit -WindowHandle {0}' -f $WindowHandle); Title = '' }
    }
    $procs = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) {
        # 通配名兜底：进程名尾缀差异（如 _debug）时不至于 SKIP 过早
        $procs = @(Get-Process -Name ('*{0}*' -f $ProcessName) -ErrorAction SilentlyContinue)
    }
    if ($procs.Count -eq 0) {
        Write-Output ("SKIP 进程不存在: 未找到名称匹配 '{0}' 的进程（应用未启动？会话期探针需应用存活后运行）" -f $ProcessName)
        exit 2
    }
    $target = $null
    foreach ($p in $procs) {
        if ($null -ne $p.MainWindowHandle -and $p.MainWindowHandle -ne [IntPtr]::Zero) {
            $target = $p
            break
        }
    }
    if ($null -eq $target) {
        Write-Output ("SKIP MainWindowHandle 为 0: 匹配到 {0} 个名称匹配进程但均无主窗口（应用启动中或窗口未创建）" -f $procs.Count)
        exit 2
    }
    return @{ Hwnd = $target.MainWindowHandle; Source = ('process {0} ({1}) MainWindowHandle' -f $target.Id, $target.ProcessName); Title = ('{0}' -f $target.MainWindowTitle) }
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
if ($SelfTest) {
    Invoke-SelfTest
}

if ($Expect -ne '' -and -not $script:ExpectedTable.ContainsKey($Expect)) {
    Write-Output ("FAIL 参数错误: -Expect 仅接受 fullscreen|windowed（缺省 = 纯读值模式），收到 '{0}'" -f $Expect)
    exit 1
}

Add-DwmProbeType

$targetWindow = Resolve-TargetWindow
$hwnd = $targetWindow.Hwnd
# T-03-10 accept 口径：HWND/标题属本机进程信息，stdout-only 无外泄路径。
Write-Output ("目标窗口: HWND=0x{0:X} 来源={1}" -f $hwnd.ToInt64(), $targetWindow.Source)
if ($targetWindow.Title -ne '') {
    Write-Output ("窗口标题: {0}" -f $targetWindow.Title)
}

$judge = ($Expect -ne '')
$passCount = 0
$failCount = 0
$modeRows = $script:ExpectedTable['windowed']
if ($judge) {
    $modeRows = $script:ExpectedTable[$Expect]
}

foreach ($row in $modeRows) {
    $result = Read-DwmAttribute -Hwnd $hwnd -Attr $row.Attr
    if ($result.Hr -ne 0) {
        # Get 失败分两类（0x80070057 = E_INVALIDARG 实测于 2026-11-28 Win11 26300：
        #   属性 34/2 为 Win32 文档化 set-only 属性——DwmGetWindowAttribute 对它们
        #   按规范拒绝读取，机器通道对这两个值天然不可达，其真值裁决归人眼
        #   （D-06 半自动分工的设计归宿）；属性 33 在 Win10 Get 失败属预期 no-op 平台。
        # set-only 属性记 SKIP（不计 FAIL——不是修复失败，是 Windows 不给读）；
        # 其余 Get 失败在判读模式仍记 FAIL——机器口径不猜值。
        $isSetOnly = ($result.Hr -eq 0x80070057) -and ($row.Attr -ne 33)
        if ($judge) {
            if ($isSetOnly) {
                Write-Output ("SKIP 属性={0}({1}) set-only 属性（Get 按 Win32 规范拒绝 HRESULT=0x{2:X8}）——机器不可读，真值裁决归人眼四边检查" -f $row.Attr, $row.Name, $result.Hr)
            }
            else {
                Write-Output ("FAIL 属性={0}({1}) 读值=<Get 失败 HRESULT=0x{2:X8}> 预期={3}({4})" -f $row.Attr, $row.Name, $result.Hr, (Format-DwmValue -Attr $row.Attr -Value $row.Value), $row.Sem)
                $failCount++
            }
        }
        else {
            Write-Output ("INFO 属性={0}({1}) 读值=<Get 失败 HRESULT=0x{2:X8}>" -f $row.Attr, $row.Name, $result.Hr)
        }
        continue
    }
    $shown = Format-DwmValue -Attr $row.Attr -Value $result.Value
    if ($judge) {
        $expectedShown = Format-DwmValue -Attr $row.Attr -Value $row.Value
        if ($result.Value -eq $row.Value) {
            Write-Output ("PASS 属性={0}({1}) 读值={2}({3}) 预期={4}({5})" -f $row.Attr, $row.Name, $shown, $row.Sem, $expectedShown, $row.Sem)
            $passCount++
        }
        else {
            Write-Output ("FAIL 属性={0}({1}) 读值={2} 预期={3}({4})" -f $row.Attr, $row.Name, $shown, $expectedShown, $row.Sem)
            $failCount++
        }
    }
    else {
        Write-Output ("INFO 属性={0}({1}) 读值={2}" -f $row.Attr, $row.Name, $shown)
    }
}

if ($judge) {
    Write-Output ("DWM 判读汇总[{0}]: PASS {1}/3, FAIL {2}/3, SKIP set-only（属性 34/2 机器不可读——真值裁决归人眼四边检查；预期值表见脚本头注释与 .planning/phases/03-fullscreen-smoke/03-VERIFICATION.md）" -f $Expect, $passCount, $failCount)
    if ($failCount -gt 0) {
        exit 1
    }
    exit 0
}
Write-Output 'DWM 读值模式完成（-Expect 缺省：只读值不判读，03-VERIFICATION.md ①节基线复现口径）'
exit 0
