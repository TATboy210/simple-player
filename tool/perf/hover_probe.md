# Windows 悬停慢帧诊断

这个独立 Profile 入口使用真实的 MpvKitEngine、MpvVideo 和 PlayerVideoControls。它不经过主窗口的显示、单实例和偏好保存流程。使用本地、可信且短于测量时长的循环样本，关闭音轨。Flutter 进程内的鼠标事件不会移动桌面指针。

## 运行

在仓库根目录用 PowerShell 执行。先将 PROBE_MEDIA 设为本地样本的绝对路径。构建使用普通 Windows Profile 输出目录，执行完恢复主入口。

```powershell
$env:PROBE_OUTPUT = (New-Item -ItemType Directory -Force build/hover-probe).FullName
$env:PROBE_SECONDS = '60'
if (!(Test-Path -LiteralPath $env:PROBE_MEDIA -PathType Leaf)) { throw 'Missing sample' }
try {
  flutter build windows --profile --no-pub -t tool/perf/hover_probe.dart --dart-define=SIMPLER_PLAYER_BLUR_OFF=true
  if ($LASTEXITCODE) { throw 'Probe build failed' }
  $runner = (Resolve-Path build/windows/x64/runner/Profile).Path
  $proc = Start-Process -FilePath "$runner/simple_player_flutter.exe" -WorkingDirectory $runner -WindowStyle Hidden -Wait -PassThru
  if ($proc.ExitCode) { throw 'Probe failed' }
  Get-Content -LiteralPath "$env:PROBE_OUTPUT/hover-$($proc.Id).json" -Raw
} finally {
  flutter build windows --profile --no-pub -t lib/main.dart
  if ($LASTEXITCODE) { throw 'Rebuild the normal profile target before using it' }
}
```

## 判读

- 时长 10–600 秒，默认 60 秒。先检查静停 10 秒、移出后自动隐藏及重新唤醒，再开始连续悬停。单独运行，避免同时编译或采集其他性能任务。
- 只有进程退出码为 0 且 `completed` 为 true 的报告可用。每次运行使用进程号命名，不覆盖已有文件。样本须能播放且至少观察到一次位置回绕。
- `frames` 与 `worst` 包含启动、控件检查、连续悬停和收尾。以 `finishWallUs` 和 `sweepStartWallUs`、`sweepEndWallUs` 区分帧完成时段。启动期长帧不可算成悬停长帧。回绕通知的墙钟时间可能滞后。
- `samples` 最多保留前 64 个总时长超过 33,333 微秒的帧。额外帧计入 `dropped`，全程最慢帧另存。每行的 `beforeBuildUs`、`buildUs`、`beforeRasterUs`、`rasterUs` 相加应等于 `totalUs`。前两段的边界是构建开始，后两段的边界是栅格化开始。耗时均用同一帧的单调时钟计算。
- `callbackUs` 是记录回调内部计时，未包括系统投递、原有采样器和报告序列化。1 ms 定时器不保证 1000 Hz，以 `hoverEvents` 与实测时长描述输入。此工具不提供前台物理输入的 A/B 判定，也不改动 P7 数据。
