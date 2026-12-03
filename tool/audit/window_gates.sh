#!/usr/bin/env bash
# tool/audit/window_gates.sh — GUARD-01 四门聚合审计脚本 (Phase 4, Plan 02; D-06)
#
# 四门 — Four static gates (02-RULING §六 定格规格照抄落地 + D-06 四门清单):
#   GATE ① (events)    nativeapi 事件订阅审计 — lib/kernel/window_bridge 全部 .dart
#                      剥注释后匹配事件订阅调用形状黑名单 + 层内 nativeapi import 门
#                      (与守卫测试 nativeapi_event_subscription_guard_test.dart 同口径:
#                      同一正则同一判定 — GUARD-02 不弱化, 门①只增脚本侧检查)。
#   GATE ② (platform)  Platform.isX 白名单审计 — lib/ 全部 .dart 剥注释后匹配
#                      Platform\.is[A-Z] 形状; 白名单外新增 = 门红 (新平台分支必须走
#                      WindowPlatformProfile 收口 — CONVENTIONS 硬约束的机器化)。
#   GATE ③ (runner)    runner 导出符号数核对 — 04-BASELINE 冻结 6 符号逐个 LIVE grep
#                      定义点 (不是数历史数字 — D21: 核对的是期望成员是否在位)。
#   GATE ④ (nativeapi) nativeapi_usage_gate — import 门 (lib/ 下 package:nativeapi
#                      import 与白名单集合全等) + na.* 符号白名单 (盘点 §1.1–1.4 权威
#                      46 符号)。规格文件名 nativeapi_usage_gate.sh 保留为本聚合脚本内
#                      门函数名 (D-06)。
#
# 用法: bash tool/audit/window_gates.sh [events|platform|runner|nativeapi|all]
#       (默认 all; main 聚合所有门跑完再定退出码, 不短路 — 沿 kernel_logger_gate.sh
#        先例 gate1 || exit_code=1 逐门累加)
#
# 设计原则（逐条照抄 tool/audit/kernel_logger_gate.sh 先例 + stdout-only 三铁律
# tool/audit/README.md D21/D23）:
#   1. 只读 + stdout: 本脚本零文件写入、零网络、零输入面; 全部判定结论只输出到
#      stdout。exit 0 = pass / exit 1 = fail 且失败带证据行 (Mimosa L3 门禁兼容)。
#   2. rg/grep 兼容层: 优先 ripgrep, 降级 GNU grep。目录扫描走兼容层; 单流/单文件
#      锚点断言直接用 grep (Git Bash 恒有 — 沿 smoke_check.sh 同款分工)。
#   3. 守卫必须有牙 (T-04-04 双牙内建, 空扫即绿不是守卫):
#      牙①扫描集为空先红 — 扫描目录零 .dart / 放行锚文件缺失 → 门禁先报错 return 1
#      (沿守卫测试 sanity 先例 nativeapi_event_subscription_guard_test.dart:109-123);
#      牙②合成违规样本自检 — 合成违规串喂给同一匹配/判定函数必须命中, 不命中则
#      守卫自身 return 1 (沿守卫测试自检红先例 :150-183 与 smoke_check.sh S01 正/负控)。
#   4. 批量扫描性能口径 (T-04-06: 四门纯静态秒级, 不构成提交流程阻塞): lib/ 规模
#      (~250 文件) 的剥注释+匹配合并为单进程 awk 批处理 (Windows 每进程孵化数十毫秒,
#      逐文件一进程的朴素循环是分钟级 — 判定语义逐字不变, 只是执行形态批量化)。
#
# ---------------------------------------------------------------------------
# 白名单口径存档 (白名单清单可硬编码 — 它是裁决规格不是统计数据; 但命中数必须
# 来自实时扫描, 从不硬编码计数 — tool/audit/README.md D21 铁律)
# ---------------------------------------------------------------------------
#
# [门① 黑名单同口径声明] 守卫测试 _subscriptionShapePattern 原文 (逐字符):
#   \.addListener\(|onWindowEvent|addEventListener|startEventListening|
#   addMessageHandler|EventEmitter|WindowMessageDispatcher(?=[(.])
#   本脚本的 rg/grep -E 兼容渲染把结尾零宽前瞻 (?=[(.]) 改写为消费字符
#   WindowMessageDispatcher[(.] — 行级命中判定语义完全等价 (匹配「Dispatcher 后
#   紧跟 ( 或 .」的调用形状; rg 默认 Rust regex 与 GNU grep -E 均不支持前瞻, 消费
#   字符版两后端一致)。注释剥离口径与守卫测试 stripComments 同旨 (整行 // 注释
#   全剥; 行内自 // 剥到行尾, // 前紧邻 : 时除外 — 防误伤 https:// 类字符串)。
#
# [门② Platform.isX 白名单 — 2026-11-28 LIVE grep 冻结, 恰 6 文件]:
#   lib/kernel/window_bridge/platform/platform_profile.dart   (收口本体)
#   lib/kernel/window_bridge/port/nativeapi_window.dart       (isWindows 门控)
#   lib/kernel/bridge/win32/ime_bridge.dart                   (IME 平台分支)
#   lib/features/player/native_file_dialog_adapters.dart      (对话框平台分支)
#   lib/kernel/engine/mpv_kit_engine_state.dart               (mpv 平台分支)
#   lib/kernel/diagnostics/source_line_reader.dart            (诊断平台分支)
#   白名单外新增 Platform.isX 即红 — 新平台分支必须走 WindowPlatformProfile 收口。
#   注记: platform_profile.dart 的 isX 字样现仅存在于 doc 注释 (剥注释后零命中) —
#   条目保留 (收口本体在位即白名单语义; 陈旧观测走 INFO 行不计判定)。
#
# [门③ 期望符号集 — 04-BASELINE §4④ 冻结 6 符号, 2026-11-28]:
#   SimplerPlayerGetMainWindowHandle  (windows dllexport + macos @_cdecl + linux)
#   SetCloseNotifier                  (关门专线, 无 SimplerPlayer 前缀 — windows+macos+linux)
#   SimplerPlayerSetMinWindowSize     (最小尺寸绕行防线 — 承重墙, 02-RULING §三)
#   SimplerPlayerShowOpenDialogAsync  (异步 STA 对话框主路径)
#   SimplerPlayerShowOpenDialog       (同步变体, flutter_window.cpp:66 dllexport;
#                                      lib/ 零 Dart 消费 — 核对存在性不入消费覆盖)
#   SimplerPlayerFreeString           (runner 分配字符串的释放配对)
#   同步变体存在性判定须排除 Async 后缀行 (Async 符号名包含同步符号名作前缀)。
#
# [门④ import 门白名单 — 分支判定注记, 12-nativeapi-capabilities D-01 已采用
#  option-a (2026-12-03): drop_target 经上游 #57 修复 (nativeapi/cnativeapi
#  0.6.3: RunOnOwningThread 属主线程注册 + helper 门控 + Revoke 重试 + 16ms
#  节流) 重开为拖放默认后端, 白名单转正恰 3 文件 + drop 组符号; 12-02 D-03
#  单实例锁接入后再增 1 文件 (恰 4 文件终态, 12-03 保持):
#     lib/kernel/window_bridge/port/nativeapi_window.dart
#     lib/features/player/native_file_dialog_adapters.dart
#     lib/features/player/drop_target_adapters.dart   (D-01 重开件)
#     lib/kernel/lifecycle/single_instance_adapter.dart (12-02 D-03 接入件)
#   drop 组符号 (na. 前缀 token 精确形态): na.DropTarget / DropTargetEvent /
#   DropTargetEntered/Moved/Exited/DroppedEvent / na.ListenerId。
#   single-instance 组符号 (12-02): na.Application / ApplicationEvent /
#   ApplicationSecondInstanceEvent / na.ListenerId — NativeCallable.listener
#   异步 post 家族 (≠ 几何事件家族; 门① 扫描面外豁免理由链见适配器头注释),
#   na.ApplicationStartedEvent 等其余 ApplicationEvent 族零消费不入表。
#   残留面 (顶层 HWND 注册未变——上游未采纳建议①) 真手裁决归 12-03 D3 冻结
#   专项; 冻结复发经 SIMPLER_PLAYER_DROP_BACKEND=desktop_drop 即时回退
#   (取证 04-DROP-TARGET-COMPARISON.md; 上游 issue libnativeapi/nativeapi#57)。
#   历史 option-b (恰 2 文件, 02-RULING §六原规格) 为 0.6.3 重开前的回退分支,
#   存档于 milestones/v1.0-phases/04-r0-r4/04-01 裁决终态, 本规格已由 D-01
#   取代。
#   判定口径 = 文件路径全等 且 import 行全等 (扩展自守卫测试
#   _allowlistedImportLine/_allowlistedImportPath 同口径; 放行文件内的其他
#   nativeapi import 同样算违规); 集合判定为全等 (双向): LIVE 白名单文件缺失同样红。
#   test/ 侧 nativeapi import 不进扫描 (守卫测试已覆盖, 不让测试稀释门语义)。
#
# [门④ 符号白名单 — 盘点 §1.1–1.4 权威 46 符号 + drop 组 7 (D-01) +
#  single-instance 组 3 (12-02 D-03; na.ListenerId 复用 drop 组条目) +
#  taskbar 组 2 (12-02 D-02) 转正, grep 级按 na.<root> 分组]:
#   na.Window                   28 项命令面 (§1.1: createWithNativeWindow/show/hide/
#                               focus/maximize/unmaximize/minimize/isMaximized/
#                               isMinimized/isFullScreen get+set/isAlwaysOnTop get+set/
#                               bounds get+set/setSize/center/minimumSize/hasShadow/
#                               titleBarStyle/isCornerPreferenceSupported/
#                               setCornerPreference/isContentProtectionSupported/
#                               setContentProtection/startDragging/startResizing/
#                               performTitleBarDoubleClick/dispose — 全部经
#                               nativeapi_window.dart 单点转发)
#   na.WindowManager            3 项 (§1.2: instance / getCurrent / getAll — 句柄定位
#                               兜底 + 对话框 owner; 承重墙 D-04)
#   na.DisplayManager           1 项 (§1.3: instance→getAll→display.workArea — 契约 10
#                               多屏可达性唯一数据源)
#   na.Rectangle na.Size        5 项纯数据类型 (§1.4: Rectangle/Size/ResizeEdge/
#   na.ResizeEdge                   TitleBarStyle/WindowCornerPreference)
#   na.TitleBarStyle
#   na.WindowCornerPreference
#   na.FileDialog               9 项 FileDialog 组 (§1.5: create/setParentWindow/
#   na.FileDialogMode               setFileTypes/open/lastError/result/paths/dispose/
#   na.FileDialogResult             FileDialogResult/FileDialogMode — RULING §六明示:
#                               FileDialog 段不因候选 1 收缩, mac/Linux 主路径仍用)
#   na.DropTarget               7 项 drop 组 (12-nativeapi-capabilities D-01 转正:
#   na.DropTargetEvent               DropTarget/DropTargetEvent/Entered/Moved/Exited/
#   na.DropTargetEnteredEvent        DroppedEvent/ListenerId typedef — nativeapi 0.6.3
#   na.DropTargetMovedEvent          #57 修复后重开, 经 drop_target_adapters.dart
#   na.DropTargetExitedEvent         单点消费; na.Window 组复用 (createWithNativeWindow
#   na.DropTargetDroppedEvent        包装) 不另立条目)
#   na.ListenerId
#   na.Application              3 项 single-instance 组 (12-nativeapi-capabilities
#   na.ApplicationEvent             D-03 接入: Application 单例锁 + second-instance
#   na.ApplicationSecondInstanceEvent 事件族 — 经 single_instance_adapter.dart 单点
#                                   消费 (进程生命周期持有; NativeCallable.listener
#                                   异步 post 家族, native 侧阻塞面全在独立
#                                   std::thread ListenLoop); na.ListenerId typedef
#                                   复用 drop 组已转正条目不另立; 按实际使用收敛 —
#                                   ApplicationStartedEvent 等其余事件族零消费不入表
#                                   (D-03 合法延伸盘点注记))
#   na.WindowTaskbar            2 项 taskbar 组 (12-nativeapi-capabilities D-02:
#   na.TaskbarProgressState         Window.taskbar getter → WindowTaskbar? +
#                                   TaskbarProgressState 进度态映射 — 仅进度族
#                                   (normal/paused/none), indeterminate/error 及
#                                   overlay/缩略图/按钮族不做 (D-02 裁决); 经
#                                   nativeapi_window.dart 单点转发, import 门
#                                   文件数不增 (ride 已白名单文件) — 符号表与
#                                   文件表是两张独立口径)
#   [DWM 属性 33 扩展注记 — D-06] Phase 3 路线 A 已在
#   lib/kernel/bridge/win32/dwm_frame_bridge.dart 直调 DWM 属性 33
#   (DWMWA_WINDOW_CORNER_PREFERENCE=33, dart:ffi 原生直调), 属窗口命令面合法扩展。
#   dwm_frame_bridge.dart 不 import nativeapi (import 门可证), 故扩展以本注记行存在,
#   不产生额外 na.* 白名单项。
#
# 退出码口径: 0 = 所选模式全门 PASS (SKIP 显式带原因不计 FAIL); 1 = 任一门 FAIL
# (失败带证据行)。未知子命令输出 SKIP 占位行 (显式带原因, 不产生 FAIL — 沿
# smoke_check.sh SKIP 口径)。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
LIB_DIR="$REPO_ROOT/lib"
BRIDGE_DIR="$REPO_ROOT/lib/kernel/window_bridge"

# ---------------------------------------------------------------------------
# rg / grep 兼容层 (照抄 kernel_logger_gate.sh 形态)
# ---------------------------------------------------------------------------
if command -v rg >/dev/null 2>&1; then
  SEARCH_CMD="rg"
else
  SEARCH_CMD="grep"
fi

# 目录级 LIVE 搜索 (gate③ runner 符号核对用): 输出 path:line:content 证据行。
# Usage: search_live <pattern> <target...>  — 恒 return 0 (无命中输出空)。
search_live() {
  local pattern="$1"
  shift
  if [ "$SEARCH_CMD" = "rg" ]; then
    rg -n --no-heading "$pattern" "$@" 2>/dev/null || true
  else
    grep -rnI -E "$pattern" "$@" 2>/dev/null || true
  fi
}

# 路径归一化: 剥 REPO_ROOT 前缀 + 反斜杠转正斜杠 → 包根相对路径 (与守卫测试
# 路径口径一致, / 分隔)。
relpath() {
  local p="${1#"$REPO_ROOT"/}"
  printf '%s' "$p" | tr '\\' '/'
}

# ---------------------------------------------------------------------------
# 注释剥离 (与守卫测试 stripComments 同旨 — 守卫不被自家文档误伤):
#   整行注释 (trim 后以 // 开头, 覆盖 // 与 ///) 全剥; 行内自首个 // 剥到行尾;
#   // 前紧邻 : 时除外 (防误伤字符串里的 https://)。剥离不求语法完美: 多剥只会
#   把潜在违规一并去掉, 少剥有 WindowMessageDispatcher 调用形状收窄兜底。
# ---------------------------------------------------------------------------
strip_comments_stream() {
  awk '
    {
      line = $0
      t = line
      sub(/^[ \t\r]+/, "", t)
      if (t ~ /^\/\//) next
      idx = index(line, "//")
      if (idx > 1) {
        prev = substr(line, idx - 1, 1)
        if (prev != ":") line = substr(line, 1, idx - 1)
      }
      print line
    }
  '
}

# 单文件注释剥离: strip_dart_comments <file> → stdout
strip_dart_comments() {
  strip_comments_stream < "$1"
}

# 行首尾空白修剪 (含 \r — Windows CRLF 兼容)
trim_line() {
  printf '%s' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

# ---------------------------------------------------------------------------
# 批量扫描原语 (性能口径 — 头注释设计原则 4): 全部文件单进程 awk 剥注释+ERE
# 匹配, 输出 "relpath:lineno:content" 命中行。正则经程序源内插 (非 -v 传参, 避开
# -v 的反斜杠转义加工); 判定语义与守卫测试 stripComments + 正则逐字同口径。
# Usage: scan_stripped_hits <ERE> <file...>
# ---------------------------------------------------------------------------
scan_stripped_hits() {
  local ere="$1"
  shift
  REPO_ROOT_AWK="$REPO_ROOT" awk '
    function strip_line(line,    t, idx, prev) {
      t = line
      sub(/^[ \t\r]+/, "", t)
      if (t ~ /^\/\//) return ""
      idx = index(line, "//")
      if (idx > 1) {
        prev = substr(line, idx - 1, 1)
        if (prev != ":") line = substr(line, 1, idx - 1)
      }
      return line
    }
    function rel(p,    root) {
      root = ENVIRON["REPO_ROOT_AWK"]
      sub("^" root "/", "", p)
      gsub(/\\/, "/", p)
      return p
    }
    FNR == 1 { rf = rel(FILENAME) }
    {
      kept = strip_line($0)
      if (kept ~ /'"$ere"'/) printf "%s:%d:%s\n", rf, FNR, kept
    }
  ' "$@"
}

# 证据行 "rel:lineno:content" 拆解: 全局变量 EV_REL / EV_LINENO / EV_CONTENT
split_evidence_line() { # $1=证据行
  EV_REL="${1%%:*}"
  local rest="${1#*:}"
  EV_LINENO="${rest%%:*}"
  EV_CONTENT="${rest#*:}"
}

# ---------------------------------------------------------------------------
# GATE ① — events_gate: nativeapi 事件订阅审计 (契约 1「零订阅」机器形态)
# ---------------------------------------------------------------------------

# 门① 黑名单 — 守卫测试 _subscriptionShapePattern 同口径 (rg/grep -E 兼容渲染,
# 前瞻改写等价性见头注释 [门① 黑名单同口径声明])。
SUBSCRIPTION_BLACKLIST_ERE='\.addListener\(|onWindowEvent|addEventListener|startEventListening|addMessageHandler|EventEmitter|WindowMessageDispatcher[(.]'

# 门① 层内 import 门放行 — 与守卫测试 _allowlistedImportLine/_allowlistedImportPath
# 同口径 (整行精确匹配)。
GUARD_ANCHOR_REL="lib/kernel/window_bridge/port/nativeapi_window.dart"
ALLOWED_IMPORT_LINE="import 'package:nativeapi/nativeapi.dart' as na;"

# 黑名单匹配原语 (同一函数喂真实扫描与合成样本 — 自检才有意义)
subscription_hit_stream() { # stdin: 已剥注释文本; 命中 return 0
  grep -qE "$SUBSCRIPTION_BLACKLIST_ERE"
}

line_hits_subscription_shape() { # $1=单行
  printf '%s\n' "$1" | subscription_hit_stream
}

events_gate() {
  # —— 牙① 扫描 sanity: 扫描集为空先红 (空扫即绿不是守卫)
  local file_count
  file_count=$(find "$BRIDGE_DIR" -type f -name '*.dart' 2>/dev/null | wc -l || true)
  file_count=$((file_count + 0))
  if [ "$file_count" -eq 0 ]; then
    echo "GATE 1 FAIL (events): 扫描集为空 — lib/kernel/window_bridge 下零 .dart (空扫即绿不是守卫)"
    return 1
  fi
  if [ ! -f "$REPO_ROOT/$GUARD_ANCHOR_REL" ]; then
    echo "GATE 1 FAIL (events): 放行锚文件缺失: $GUARD_ANCHOR_REL (import 门失去锚点, 守卫语义不完整)"
    return 1
  fi

  # —— 牙② 合成违规样本自检: 正控必须命中 / 负控必须不命中 / landmine 注释剥离
  #      后必须零命中 (三向; 任一失守 = 匹配或剥离失效, 守卫自身不可信)
  local teeth_ok=true
  line_hits_subscription_shape 'emitter.addListener(() {}); // 调用形状违规' || teeth_ok=false
  line_hits_subscription_shape 'track(onWindowEvent); // 裸词违规' || teeth_ok=false
  line_hits_subscription_shape 'register(EventEmitter()); // 裸词违规' || teeth_ok=false
  line_hits_subscription_shape 'dispatch(WindowMessageDispatcher()); // 调用形状收窄命中' || teeth_ok=false
  if line_hits_subscription_shape 'win.show(); // 良性行不应命中'; then teeth_ok=false; fi
  if line_hits_subscription_shape 'final d = PlatformDispatcher.instance;'; then teeth_ok=false; fi
  # landmine 免疫 (守卫测试 :187-205 同款载重注释): 剥离后零命中
  local landmine_stripped
  landmine_stripped=$(printf '%s\n' \
      '// Windows:走 runner 导出符号 + WM_GETMINMAXINFO, 不走 nativeapi 的' \
      '// minimumSize setter — 后者注册 WindowMessageDispatcher handler 时对' \
      '// 宿主窗口做 GWLP_WNDPROC 全量替换, 拖拽热路径每条消息都付 dispatcher' \
      | strip_comments_stream)
  if printf '%s\n' "$landmine_stripped" | subscription_hit_stream; then teeth_ok=false; fi
  if [ "$teeth_ok" = false ]; then
    echo "GATE 1 FAIL (events): 合成违规样本自检失守 — 黑名单/注释剥离失效, 守卫自身不可信"
    return 1
  fi

  # —— 真实树扫描 (批量单进程): 黑名单命中 = 违规; 层内 import 门逐行判定
  #      (放行 = 锚文件 且 整行全等 — 守卫测试 findForbiddenNativeapiImports 同口径;
  #       放行文件内的其他 nativeapi import 同样算违规)
  local file_list=()
  mapfile -t file_list < <(find "$BRIDGE_DIR" -type f -name '*.dart' 2>/dev/null | sort)
  local bl_hits imp_hits
  bl_hits=$(scan_stripped_hits "$SUBSCRIPTION_BLACKLIST_ERE" "${file_list[@]}")
  imp_hits=$(scan_stripped_hits "package:nativeapi" "${file_list[@]}")

  local violations="" line
  [ -n "$bl_hits" ] && violations+="$bl_hits"$'\n'
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    split_evidence_line "$line"
    local trimmed
    trimmed=$(trim_line "$EV_CONTENT")
    if [ "$EV_REL" = "$GUARD_ANCHOR_REL" ] && [ "$trimmed" = "$ALLOWED_IMPORT_LINE" ]; then
      continue
    fi
    violations+="$EV_REL:$EV_LINENO: 违规 nativeapi import (层内唯一放行 = $GUARD_ANCHOR_REL 的命令通道 import): $trimmed"$'\n'
  done <<< "$imp_hits"

  if [ -n "$violations" ]; then
    echo "GATE 1 FAIL (events): lib/kernel/window_bridge 事件订阅黑名单/层内 import 门命中:"
    printf '%s' "$violations"
    return 1
  fi
  echo "GATE 1 PASS (events): nativeapi 事件订阅审计全绿 — 实扫 $file_count 个 .dart, 黑名单+层内 import 门零命中 (兼容层=$SEARCH_CMD)"
  return 0
}

# ---------------------------------------------------------------------------
# GATE ② — platform_gate: Platform.isX 白名单审计
# ---------------------------------------------------------------------------

# 形状: Platform. 后紧跟 is + 大写字母 (避免 PlatformDispatcher 类误伤; 剥注释消
# doc 提及噪音)。
PLATFORM_SHAPE_ERE='Platform\.is[A-Z]'

# 白名单 = 2026-11-28 LIVE grep 冻结的文件清单 (恰 6 文件, 见头注释) — 裁决规格
# 可硬编码; 命中文件集来自实时扫描 (D21)。
PLATFORM_WHITELIST=(
  "lib/kernel/window_bridge/platform/platform_profile.dart"
  "lib/kernel/window_bridge/port/nativeapi_window.dart"
  "lib/kernel/bridge/win32/ime_bridge.dart"
  "lib/features/player/native_file_dialog_adapters.dart"
  "lib/kernel/engine/mpv_kit_engine_state.dart"
  "lib/kernel/diagnostics/source_line_reader.dart"
)

platform_in_whitelist() { # $1=包根相对路径
  local p
  for p in "${PLATFORM_WHITELIST[@]}"; do
    [ "$1" = "$p" ] && return 0
  done
  return 1
}

platform_gate() {
  # —— 牙① 扫描 sanity: lib/ 扫描集非空 + 白名单文件全部在位 (白名单漂移先红)
  local file_count
  file_count=$(find "$LIB_DIR" -type f -name '*.dart' 2>/dev/null | wc -l || true)
  file_count=$((file_count + 0))
  if [ "$file_count" -eq 0 ]; then
    echo "GATE 2 FAIL (platform): 扫描集为空 — lib/ 下零 .dart (空扫即绿不是守卫)"
    return 1
  fi
  local p missing=""
  for p in "${PLATFORM_WHITELIST[@]}"; do
    [ -f "$REPO_ROOT/$p" ] || missing="$missing $p"
  done
  if [ -n "$missing" ]; then
    echo "GATE 2 FAIL (platform): 白名单文件缺失 (白名单与 LIVE 树漂移):${missing# }"
    return 1
  fi

  # —— 牙② 合成样本自检: 正控命中 / 负控不命中 (形状收窄与大小写敏感自证)
  local teeth_ok=true
  printf '%s\n' 'if (Platform.isWindows) { win.hide(); }' | grep -qE "$PLATFORM_SHAPE_ERE" || teeth_ok=false
  printf '%s\n' 'if (Platform.isMacOS) { x = 1; }' | grep -qE "$PLATFORM_SHAPE_ERE" || teeth_ok=false
  if printf '%s\n' 'if (platform.isWindows) { x = 1; }' | grep -qE "$PLATFORM_SHAPE_ERE"; then teeth_ok=false; fi
  if printf '%s\n' 'final dispatcher = PlatformDispatcher.instance;' | grep -qE "$PLATFORM_SHAPE_ERE"; then teeth_ok=false; fi
  if [ "$teeth_ok" = false ]; then
    echo "GATE 2 FAIL (platform): 合成样本自检失守 — Platform.isX 形状匹配失效, 守卫自身不可信"
    return 1
  fi

  # —— 真实树扫描 (批量单进程): 命中文件必须全在白名单内
  local file_list=()
  mapfile -t file_list < <(find "$LIB_DIR" -type f -name '*.dart' 2>/dev/null | sort)
  local plat_hits
  plat_hits=$(scan_stripped_hits "$PLATFORM_SHAPE_ERE" "${file_list[@]}")
  # 命中文件集合 (rel 去重)
  local hit_rels hit_files=0
  hit_rels=$(printf '%s\n' "$plat_hits" | sed 's/:.*//' | grep -v '^$' | sort -u || true)
  [ -n "$hit_rels" ] && hit_files=$(printf '%s\n' "$hit_rels" | grep -c . || true)

  local violations="" offending_rels="" r
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    if ! platform_in_whitelist "$r"; then
      offending_rels+="$r"$'\n'
      violations+="$r: 白名单外 Platform.isX 命中 (新平台分支必须走 WindowPlatformProfile 收口)"$'\n'
    fi
  done <<< "$hit_rels"

  # 观测行 (不计判定): 白名单文件本跑零命中 = 条目陈旧 (白名单是上界, 收缩不红)
  local stale=""
  for p in "${PLATFORM_WHITELIST[@]}"; do
    printf '%s\n' "$hit_rels" | grep -qxF "$p" || stale+="$p "
  done
  [ -n "$stale" ] && printf 'INFO GATE 2 (platform): 白名单条目本跑零命中 (陈旧条目观测, 不计判定): %s\n' "${stale% }"

  if [ -n "$violations" ]; then
    echo "GATE 2 FAIL (platform): lib/ 下 Platform.isX 白名单外命中:"
    printf '%s' "$violations"
    while IFS= read -r r; do
      [ -n "$r" ] || continue
      printf '%s\n' "$plat_hits" | grep -F "$r:" | sed 's/^/  /'
    done <<< "$offending_rels"
    return 1
  fi
  echo "GATE 2 PASS (platform): Platform.isX 审计全绿 — 实扫 $file_count 个 .dart, 命中文件 $hit_files 个全部在白名单内 (白名单 6 文件, 2026-11-28 LIVE 冻结)"
  return 0
}

# ---------------------------------------------------------------------------
# GATE ③ — runner_gate: runner 导出符号数核对 (期望成员是否在位的 LIVE 扫描)
# ---------------------------------------------------------------------------

# 期望符号集 = 04-BASELINE §4④ 冻结 6 符号 (裁决规格可硬编码; 命中来自 LIVE grep)
RUNNER_SYMBOLS=(
  "SimplerPlayerGetMainWindowHandle"
  "SetCloseNotifier"
  "SimplerPlayerSetMinWindowSize"
  "SimplerPlayerShowOpenDialogAsync"
  "SimplerPlayerShowOpenDialog"
  "SimplerPlayerFreeString"
)
RUNNER_ASYNC_VARIANT="SimplerPlayerShowOpenDialogAsync"

# 同步变体判定辅助: 从命中行滤除 Async 变体行 (符号名前缀包含关系 — grep 层
# 无法用 \b 跨后端一致表达, 用行级过滤两端一致)。
filter_out_async_lines() { # stdin: 证据行 → stdout: 滤除 Async 行
  grep -v "$RUNNER_ASYNC_VARIANT" || true
}

runner_gate() {
  # —— 牙① 扫描 sanity: 三平台 runner 面全部在位 (缺任一 = 扫描面残缺, 先红)
  local required=(
    "windows/runner/flutter_window.cpp"
    "windows/runner/main.cpp"
    "macos/Runner"
    "linux/runner"
  )
  local p missing=""
  for p in "${required[@]}"; do
    [ -e "$REPO_ROOT/$p" ] || missing="$missing $p"
  done
  if [ -n "$missing" ]; then
    echo "GATE 3 FAIL (runner): 扫描集残缺 — runner 面路径缺失 (空扫即绿不是守卫):${missing# }"
    return 1
  fi

  # —— 牙② 合成样本自检: 同步/Async 滤波正负控 (门③最易错点自证)
  local teeth_ok=true
  local filtered
  filtered=$(printf '%s\n' \
      'windows/runner/flutter_window.cpp:66:extern "C" __declspec(dllexport) int32_t SimplerPlayerShowOpenDialog(' \
      'windows/runner/flutter_window.cpp:164:extern "C" __declspec(dllexport) int32_t SimplerPlayerShowOpenDialogAsync(' \
      | filter_out_async_lines)
  printf '%s\n' "$filtered" | grep -q 'SimplerPlayerShowOpenDialog(' || teeth_ok=false
  printf '%s\n' "$filtered" | grep -q "$RUNNER_ASYNC_VARIANT" && teeth_ok=false
  filtered=$(printf '%s\n' \
      'windows/runner/flutter_window.cpp:164:extern "C" __declspec(dllexport) int32_t SimplerPlayerShowOpenDialogAsync(' \
      | filter_out_async_lines)
  [ -z "$filtered" ] || teeth_ok=false
  if [ "$teeth_ok" = false ]; then
    echo "GATE 3 FAIL (runner): 合成样本自检失守 — 同步/Async 滤波失效, 守卫自身不可信"
    return 1
  fi

  # —— 真实树扫描: 逐符号 LIVE grep 定义点 (windows/runner + macos/Runner + linux/runner)
  local missing_syms=()
  local sym hits
  for sym in "${RUNNER_SYMBOLS[@]}"; do
    hits=$(search_live "$sym" "$REPO_ROOT/windows/runner" "$REPO_ROOT/macos/Runner" "$REPO_ROOT/linux/runner")
    if [ "$sym" = "SimplerPlayerShowOpenDialog" ]; then
      # 同步变体: 滤除 Async 变体行后判定 (存在性核对 — lib/ 零 Dart 消费,
      # 04-BASELINE §4④: 核对存在性不入消费覆盖)
      hits=$(printf '%s\n' "$hits" | filter_out_async_lines)
    fi
    if [ -z "$hits" ]; then
      missing_syms+=("$sym")
    else
      printf 'INFO GATE 3 (runner): %s 在位 — %s\n' "$sym" "$(printf '%s\n' "$hits" | head -1)"
    fi
  done

  if [ "${#missing_syms[@]}" -gt 0 ]; then
    echo "GATE 3 FAIL (runner): 期望符号零命中 (runner 面漂移 — 04-BASELINE 冻结集 6 符号): ${missing_syms[*]}"
    return 1
  fi
  echo "GATE 3 PASS (runner): runner 导出符号核对全绿 — 冻结期望集 6 符号全部 LIVE 在位 (windows/runner + macos/Runner + linux/runner)"
  return 0
}

# ---------------------------------------------------------------------------
# GATE ④ — nativeapi_usage_gate: import 门 (集合全等) + na.* 符号白名单
# (02-RULING §六规格照抄; 规格文件名保留为本聚合脚本内门函数名 — D-06)
# ---------------------------------------------------------------------------

# import 门白名单 — option-a 分支 (12-nativeapi-capabilities D-01 已采用;
# 12-02 D-03 单实例锁 +1 = 恰 4 文件终态, 12-03 保持; 分支判定注记见头注释
# [门④ import 门白名单])。
NA_IMPORT_WHITELIST=(
  "lib/kernel/window_bridge/port/nativeapi_window.dart"
  "lib/features/player/native_file_dialog_adapters.dart"
  "lib/features/player/drop_target_adapters.dart"
  "lib/kernel/lifecycle/single_instance_adapter.dart"
)

# 符号白名单 — 盘点 §1.1–1.4 权威 46 符号 + drop 组 7 符号 (D-01 转正) +
# single-instance 组 3 符号 (12-02 D-03; na.ListenerId 复用 drop 组条目) +
# taskbar 组 2 符号 (12-02 D-02, ride nativeapi_window.dart 不增文件) 按
# na.<root> 分组 (23 roots; 逐组符号数与权威行见头注释 [门④ 符号白名单])。
# DWM 属性 33 扩展 = 头注释注记行 (无额外 root)。
NA_WHITELIST_ROOTS=(
  "na.Window"
  "na.WindowManager"
  "na.DisplayManager"
  "na.Rectangle"
  "na.Size"
  "na.ResizeEdge"
  "na.TitleBarStyle"
  "na.WindowCornerPreference"
  "na.FileDialog"
  "na.FileDialogMode"
  "na.FileDialogResult"
  "na.DropTarget"
  "na.DropTargetEvent"
  "na.DropTargetEnteredEvent"
  "na.DropTargetMovedEvent"
  "na.DropTargetExitedEvent"
  "na.DropTargetDroppedEvent"
  "na.ListenerId"
  "na.Application"
  "na.ApplicationEvent"
  "na.ApplicationSecondInstanceEvent"
  "na.WindowTaskbar"
  "na.TaskbarProgressState"
)

# import 门判定原语 (同一函数喂真实扫描与合成样本): 放行 = 路径在白名单 且
# 整行全等 ALLOWED_IMPORT_LINE (放行文件内的其他 nativeapi import 同样算违规)。
import_entry_is_allowed() { # $1=包根相对路径  $2=trim 后 import 行
  local p
  for p in "${NA_IMPORT_WHITELIST[@]}"; do
    if [ "$1" = "$p" ]; then
      [ "$2" = "$ALLOWED_IMPORT_LINE" ] && return 0
      return 1
    fi
  done
  return 1
}

# 符号门判定原语: LIVE 提取的 na.<root> 必须在白名单集内 (LIVE ⊆ 白名单; 白名单
# 是上界 — 白名单条目 LIVE 缺席不红, 只观测)。
symbol_in_whitelist() { # $1=na.<root> token
  local s
  for s in "${NA_WHITELIST_ROOTS[@]}"; do
    [ "$1" = "$s" ] && return 0
  done
  return 1
}

nativeapi_usage_gate() {
  # —— 牙① 扫描 sanity: lib/ 非空 + 白名单文件在位 (import 面整体消失由全等
  #      反向核红 — 放行锚零命中 = 门红)
  local file_count
  file_count=$(find "$LIB_DIR" -type f -name '*.dart' 2>/dev/null | wc -l || true)
  file_count=$((file_count + 0))
  if [ "$file_count" -eq 0 ]; then
    echo "GATE 4 FAIL (nativeapi): 扫描集为空 — lib/ 下零 .dart (空扫即绿不是守卫)"
    return 1
  fi
  local p missing=""
  for p in "${NA_IMPORT_WHITELIST[@]}"; do
    [ -f "$REPO_ROOT/$p" ] || missing="$missing $p"
  done
  if [ -n "$missing" ]; then
    echo "GATE 4 FAIL (nativeapi): import 门白名单文件缺失 (白名单与 LIVE 树漂移):${missing# }"
    return 1
  fi

  # —— 牙② 合成样本自检: import 判定原语三向 + 符号判定原语正负控 + 提取正控
  local teeth_ok=true
  import_entry_is_allowed "$GUARD_ANCHOR_REL" "$ALLOWED_IMPORT_LINE" || teeth_ok=false
  import_entry_is_allowed "lib/kernel/window_bridge/service/bogus.dart" "$ALLOWED_IMPORT_LINE" && teeth_ok=false
  import_entry_is_allowed "lib/features/player/native_file_dialog_adapters.dart" \
    "import 'package:nativeapi/event_stream.dart' as events;" && teeth_ok=false
  symbol_in_whitelist "na.Window" || teeth_ok=false
  symbol_in_whitelist "na.Clipboard" && teeth_ok=false
  printf '%s\n' 'final x = na.Clipboard.read();' | grep -oE 'na\.[A-Za-z_][A-Za-z0-9_]*' | grep -q 'na\.Clipboard' || teeth_ok=false
  if [ "$teeth_ok" = false ]; then
    echo "GATE 4 FAIL (nativeapi): 合成违规样本自检失守 — import/符号判定原语失效, 守卫自身不可信"
    return 1
  fi

  # —— 检查① import 门 (批量单进程): lib/ 下 package:nativeapi import 与白名单
  #      集合全等 (双向: 白名单外任何命中红; 白名单文件 LIVE 零命中同样红)
  local file_list=()
  mapfile -t file_list < <(find "$LIB_DIR" -type f -name '*.dart' 2>/dev/null | sort)
  local imp_hits violations="" live_seen="" line
  imp_hits=$(scan_stripped_hits "package:nativeapi" "${file_list[@]}")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    split_evidence_line "$line"
    local trimmed
    trimmed=$(trim_line "$EV_CONTENT")
    if import_entry_is_allowed "$EV_REL" "$trimmed"; then
      live_seen+="$EV_REL"$'\n'
    else
      violations+="$EV_REL:$EV_LINENO: 违规 nativeapi import (import 门白名单 option-a 恰 4 文件 且 整行须为命令通道 import): $trimmed"$'\n'
    fi
  done <<< "$imp_hits"
  # 全等反向核: 白名单文件必须每个都在 LIVE 命中面内 (锚 import 消失 = 门红)
  for p in "${NA_IMPORT_WHITELIST[@]}"; do
    printf '%s' "$live_seen" | grep -qxF "$p" || {
      violations+="$p: import 门白名单文件在 lib/ 零 nativeapi import (集合全等反向失守 — 放行锚消失)"$'\n'
    }
  done

  # —— 检查② 符号白名单: 放行文件 na.<root> LIVE 提取, 逐 token 对照白名单集
  #      (每文件单次剥离复用 — 提取/越界判定/观测行共用一份剥注释结果)
  local observed="" union_tokens="" p_stripped p_tokens t
  for p in "${NA_IMPORT_WHITELIST[@]}"; do
    p_stripped=$(strip_dart_comments "$REPO_ROOT/$p")
    p_tokens=$(printf '%s\n' "$p_stripped" | grep -oE 'na\.[A-Za-z_][A-Za-z0-9_]*' | sort -u || true)
    union_tokens+="$p_tokens"$'\n'
    observed+="  $p"$'\n'"$(printf '%s\n' "$p_stripped" | grep -oE 'na\.[A-Za-z_][A-Za-z0-9_]*' | sort | uniq -c | sort -rn | sed 's/^/    /')"$'\n'
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      symbol_in_whitelist "$t" || violations+="$p: 白名单外 na.* 符号命中: $t"$'\n'
    done <<< "$p_tokens"
  done

  # 观测行 (不计判定): 白名单 roots 本跑 LIVE 零命中 = 条目陈旧观测 (白名单是
  # 上界; 判定用 LIVE 提取 token 精确对照 — 构造调用 na.Rectangle(...) 亦计在位)
  local union_unique stale_roots="" s
  union_unique=$(printf '%s\n' "$union_tokens" | grep -v '^$' | sort -u || true)
  for s in "${NA_WHITELIST_ROOTS[@]}"; do
    printf '%s\n' "$union_unique" | grep -qxF "$s" || stale_roots+="$s "
  done
  [ -n "$stale_roots" ] && printf 'INFO GATE 4 (nativeapi): 符号白名单条目本跑零命中 (陈旧条目观测, 不计判定): %s\n' "${stale_roots% }"

  if [ -n "$violations" ]; then
    echo "GATE 4 FAIL (nativeapi): nativeapi_usage_gate 违规 — import 门/符号白名单命中:"
    printf '%s' "$violations"
    return 1
  fi
  echo "GATE 4 PASS (nativeapi): nativeapi_usage_gate 全绿 — import 门集合全等 (option-a 恰 4 文件: D-01 3 文件 + 12-02 D-03 单实例接入, 整行全等) + na.* 符号白名单零越界 (58 符号/23 roots; drop 组 D-01 + single-instance 组/taskbar 组 12-02 在案; DWM 属性 33 扩展注记在案; LIVE 用面观测如下)"
  printf '%s' "$observed"
  return 0
}

# ---------------------------------------------------------------------------
# 模式入口: events | platform | runner | nativeapi | all (默认 all; 聚合不短路)
# ---------------------------------------------------------------------------

run_all_gates() {
  echo "== window_gates.sh all (GUARD-01 四门聚合, 不短路 — D-06) =="
  local exit_code=0 gates_passed=0
  if events_gate; then gates_passed=$((gates_passed + 1)); else exit_code=1; fi
  if platform_gate; then gates_passed=$((gates_passed + 1)); else exit_code=1; fi
  if runner_gate; then gates_passed=$((gates_passed + 1)); else exit_code=1; fi
  if nativeapi_usage_gate; then gates_passed=$((gates_passed + 1)); else exit_code=1; fi
  printf 'WINDOW_GATES all %d/4 PASS (FAIL %d)\n' "$gates_passed" "$((4 - gates_passed))"
  return "$exit_code"
}

main() {
  local mode="${1:-all}"
  case "$mode" in
    events)    echo "== window_gates.sh events (GATE ①) =="; events_gate ;;
    platform)  echo "== window_gates.sh platform (GATE ②) =="; platform_gate ;;
    runner)    echo "== window_gates.sh runner (GATE ③) =="; runner_gate ;;
    nativeapi) echo "== window_gates.sh nativeapi (GATE ④ nativeapi_usage_gate) =="; nativeapi_usage_gate ;;
    all)       run_all_gates ;;
    *) printf 'SKIP %s 未知子命令 (可用: events|platform|runner|nativeapi|all; SKIP 显式带原因不计 FAIL — smoke_check.sh 口径)\n' "$mode"
       return 0 ;;
  esac
}

main "$@"
