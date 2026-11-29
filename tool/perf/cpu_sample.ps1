# tool/perf/cpu_sample.ps1 - G7 CPU% 外部采样脚本 (Phase 7, Plan 07-02 交付)
#
# research FE-CODEBASE-INVENTORY G7: 占用基线的 CPU 列缺失（缩放/过渡期 CPU 轴），
# raster/build 时长只是代理 — 本脚本补齐外部 CPU% 采集面。基线设计输入 F 列
# 用法：与 C 缩放 / D 过渡场景并行跑（外部采样不侵入进程），1s 间隔。
#
# stdout-only 三铁律（沿 tool/audit/README.md D21/D23 与 tool/smoke/
# dwm_attribute_probe.ps1 先例声明形态）：
#   1. 只读：仅调用 Get-Process 读取 TotalProcessorTime（Get 语义）；零注册表
#      改写、零窗口属性改写、零进程注入面。
#   2. 零文件写入、零网络、零输入面：全部采样行只输出到 stdout；不读 stdin、
#      不写任何文件（含临时文件）、不发起任何网络访问（stdout-only 门禁合规）。
#   3. 退出码口径：0 = 采样完成或目标进程中途退出（已采行输出 + 结束行）；
#      2 = 参数缺失/非法或目标进程不存在（usage 文本）。
#
# 用法（Git Bash 会话期，目标应用存活后执行）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool/perf/cpu_sample.ps1 -ProcessId <pid> [-DurationSec 60] [-IntervalSec 1]
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool/perf/cpu_sample.ps1 -ProcessName simple_player_flutter [-DurationSec 60] [-IntervalSec 1]
#
# 输出格式：每采样间隔一行 `timestamp_iso,cpu_percent`（UTC ISO8601，
# InvariantCulture 小数点保留 1 位），末尾附结束行 `timestamp_iso,end`。
# cpu_percent = (TotalProcessorTime 差值 ms) / (interval ms x 逻辑核数) x 100
# — 全进程（所有线程）占用率，>100 表示多核并发。采样面只读
# TotalProcessorTime，零优化动作（Phase 7 验收口径 1）。

param(
    [int]$ProcessId = 0,
    [string]$ProcessName = '',
    [int]$DurationSec = 60,
    [int]$IntervalSec = 1
)

$ErrorActionPreference = 'Stop'

# 输出编码：Windows PowerShell 5.1 重定向 stdout 默认走 OEM 代码页，会话捕获方
# （Git Bash / 07-03 采集规程）按 UTF-8 判读——显式切 UTF-8 保证时间戳不乱码；
# 无控制台句柄时设置失败则降级为系统默认（只读面不变）。
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Write-Usage {
    Write-Output 'usage: cpu_sample.ps1 -ProcessId <pid> | -ProcessName <name> [-DurationSec 60] [-IntervalSec 1]'
    Write-Output '  -ProcessId     target process PID (xor -ProcessName)'
    Write-Output '  -ProcessName   target process name (first match wins)'
    Write-Output '  -DurationSec   total sampling duration in seconds (default 60, must be > 0)'
    Write-Output '  -IntervalSec   sampling interval in seconds (default 1, must be > 0)'
    Write-Output '  output: timestamp_iso,cpu_percent lines on stdout; exit 0 = done/target exited, 2 = bad args'
}

function Format-IsoUtc {
    param([DateTime]$Value)
    return $Value.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'")
}

# --- 参数守卫：缺失/非法 → usage + 退出码 2 ---
if ($DurationSec -le 0 -or $IntervalSec -le 0) { Write-Usage; exit 2 }
$idGiven = $ProcessId -gt 0
$nameGiven = -not [string]::IsNullOrWhiteSpace($ProcessName)
if ($idGiven -eq $nameGiven) { Write-Usage; exit 2 }  # 二选一：全缺或全给均非法

# --- 目标进程解析（只读；不存在属参数有效性问题 → 退出码 2）---
if ($idGiven) {
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
} else {
    $proc = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue |
        Select-Object -First 1
}
if ($null -eq $proc) {
    Write-Output ("{0},target-not-found" -f (Format-IsoUtc ([DateTime]::UtcNow)))
    exit 2
}

# CPU% 分母用逻辑核数 — TotalProcessorTime 跨线程累计，>100% 表示多核并发。
$coreCount = [Environment]::ProcessorCount
$culture = [System.Globalization.CultureInfo]::InvariantCulture
$startTime = [DateTime]::UtcNow
$prevTotalMs = $proc.TotalProcessorTime.TotalMilliseconds

while ($true) {
    Start-Sleep -Seconds $IntervalSec
    # 每轮重新解析进程对象（Get-Process 返回新快照）— 目标中途退出时返回
    # null：输出已采行 + 结束行 + 退出码 0（部分样本仍可用于基线归因）。
    if ($idGiven) {
        $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    } else {
        $proc = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }
    $nowUtc = [DateTime]::UtcNow
    if ($null -eq $proc) {
        Write-Output ("{0},end" -f (Format-IsoUtc $nowUtc))
        exit 0
    }
    $totalMs = $proc.TotalProcessorTime.TotalMilliseconds
    $cpuPercent = ($totalMs - $prevTotalMs) / ($IntervalSec * 1000 * $coreCount) * 100
    Write-Output (
        '{0},{1}' -f (Format-IsoUtc $nowUtc), $cpuPercent.ToString('F1', $culture)
    )
    $prevTotalMs = $totalMs
    if (($nowUtc - $startTime).TotalSeconds -ge $DurationSec) {
        Write-Output ("{0},end" -f (Format-IsoUtc $nowUtc))
        exit 0
    }
}
