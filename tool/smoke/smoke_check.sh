#!/usr/bin/env bash
# tool/smoke/smoke_check.sh — VERIFY-02 冒烟基线一键判定脚本
# (Phase 3, Plan 03; D-08 混合形态机器半边 + D-09 5 分钟预算)
#
# 三铁律（沿 tool/audit/kernel_logger_gate.sh 先例逐段照抄形态）：
#   1. 只读 + stdout：本脚本自身零文件写入、零网络、零输入面；全部判定结论只
#      输出到 stdout（flutter/dart 工具链自身的内部缓存不在脚本写入面内）。
#   2. rg/grep 兼容层：优先 ripgrep，降级 GNU grep（大目录搜索走兼容层；
#      单文件锚点断言直接用 grep——Git Bash 恒有）。
#   3. exit 0 = PASS 汇总（SKIP 显式带原因且不计 FAIL；INFO 观测行不计判定）；
#      exit 1 = 有 FAIL，失败带证据行。
#
# 用法：bash tool/smoke/smoke_check.sh [static|test|dwm|all]（默认 static）
#   static —— 静态与工具链机器判读项（实测预算 < 300s，D-09）
#   test   —— flutter test 全量（显式调用才跑，不占 static 预算）
#   dwm    —— 会话期 DWM 属性探针（tool/smoke/dwm_attribute_probe.ps1，
#             03-04 交付并接通本挂点）：文件存在则委托运行并透传其输出，
#             退出码三态映射——0=PASS / 2=SKIP（目标窗口未找到，显式带原因，
#             不计 FAIL）/ 其余=FAIL；不存在输出 SKIP（03-04 前的占位口径）
#   all    —— static + test + dwm 依序聚合，不短路
#
# static 项清单（S01–S10）：
#   S01 守卫有牙自检：扫描集非空 + 合成违规样本正/负控自检（空扫即绿不是守卫）
#   S02 flutter analyze --no-pub --fatal-infos（0 issue）
#   S03 dart format scoped（window 桥面三目录）——漂移分类口径：工作树改动/
#       未跟踪文件漂移 = FAIL（活跃回归）；HEAD 已提交未动的预存漂移 = INFO
#       （全量 lib test 38 文件预存漂移系 Flutter 3.50.1 新 dart_style 规则
#       差异，03-01 deferred-items 存档在案；修复需独立全仓 format 专项提交，
#       本计划零提交不越权；Phase 11 清偿后保留原分类口径与 S10 双门并存）
#   S04 dwm_frame_bridge.dart 在位 + DWM 属性常量锚点（2/34/33 + 1/2）
#   S05 nativeapi_window.dart setFullscreenFrameSuppressed 含 isWindows 门控
#   S06 windows/runner 三符号在位（GetMainWindowHandle / SetCloseNotifier /
#       SetMinWindowSize）
#   S07 契约锁测试文件数 ≥ 12（实测 LIVE 计数，从不硬编码；阈值来自计划口径）
#   S08 nativeapi import 门观测（lib/ 下 package:nativeapi import 恰 4 文件，
#       与 12-nativeapi-capabilities 终态白名单（D-01 重开 3 文件 + D-03 单实
#       例接入 1 文件，12-03 D-04 退役后维持）同口径提前观测项——正式 gate
#       只报告不计门禁，输出 INFO 行）
#   S09 窗口几何持久化文件 best-effort（APPDATA 常见路径探测 windowSnapshot
#       键；找不到 SKIP + 原因，不计 FAIL）
#   S10 dart format full-repo 严格门禁（lib test integration_test scripts 四面
#       --set-exit-if-changed 零豁免；Phase 11 FE-HYGIENE-01 永久纪律执行体，
#       清偿后任何漂移即 FAIL；tool/dart_skills_lint/** 为 vendored 第三方
#       skills 样例目录，明确排除在项目自有 Dart 格式化门禁之外）
#
# [D-08 预估机器项排除存档] 「内容保护 supported 查询」不纳入 static：该查询
# 为应用运行期原生查询（需进程存活与窗口句柄），属会话期探针族（与 dwm 模式
# 同类），非 static 源码断言——待 03-04 探针族扩展时纳入。
#
# flutter 命令一律 --no-pub：工作树 pubspec.yaml（mpv 侧未提交改动）依赖解析
# 必失败（03-01 deferred-items 存档），--no-pub 用既有有效 package_config。
#
# 冒烟挂载决策：本脚本不挂 scripts/verify.sh（保持 verify.sh = 提交前三步门禁
# format→analyze→test 原样；冒烟挂载归 Phase 4 GUARD-01 统一裁决）。
#
# 清单互引（D-08 混合形态交接点）：人眼项清单 =
# .planning/phases/03-fullscreen-smoke/03-SMOKE-CHECKLIST.md——本脚本管机器项、
# 清单管人眼项；人眼项由 end-of-phase UAT 收割执行（与 03-04 03-FS02-ARCHIVE.md
# FS-02 全屏节互引；verifier 报告占 03-VERIFICATION.md 名）。
#
# 退出码口径：0 = 该模式全部判定项 PASS（SKIP/INFO 不计 FAIL）；1 = 任一 FAIL。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# rg / grep 兼容层（照抄 kernel_logger_gate.sh 形态）
if command -v rg >/dev/null 2>&1; then
  SEARCH_CMD="rg"
else
  SEARCH_CMD="grep"
fi

# ---------------------------------------------------------------------------
# 判定输出层：每项一行 `PASS/FAIL/SKIP/INFO <编号> <说明>`，末尾聚合汇总行
# ---------------------------------------------------------------------------
PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
INFO_COUNT=0

record_pass() { printf 'PASS %s %s\n' "$1" "$2"; PASS_COUNT=$((PASS_COUNT + 1)); }
record_fail() { printf 'FAIL %s %s\n' "$1" "$2"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
record_skip() { printf 'SKIP %s %s\n' "$1" "$2"; SKIP_COUNT=$((SKIP_COUNT + 1)); }
record_info() { printf 'INFO %s %s\n' "$1" "$2"; INFO_COUNT=$((INFO_COUNT + 1)); }

summary_line() { # $1=模式名；有 FAIL 时输出汇总行并返回 1
  local mode="$1"
  local total=$((PASS_COUNT + FAIL_COUNT + SKIP_COUNT))
  printf 'SMOKE %s %s/%s PASS (FAIL %d, SKIP %d, INFO %d, 耗时 %ds)\n' \
    "$mode" "$PASS_COUNT" "$total" "$FAIL_COUNT" "$SKIP_COUNT" "$INFO_COUNT" "$SECONDS"
  [ "$FAIL_COUNT" -eq 0 ]
}

# ---------------------------------------------------------------------------
# 锚点匹配层（守卫有牙的基础设施）：ANCHOR_CONTENT = 合成流内容（自检用，
# 变量传递——同一 stdin 不能被多次 grep 消费，首调会吞掉整个管道缓冲），
# 否则 ANCHOR_SRC = 文件路径（每次 grep 独立重开文件）
# ---------------------------------------------------------------------------
ANCHOR_SRC=""
ANCHOR_CONTENT=""

grep_anchor() { # $1=ERE 模式；ANCHOR_CONTENT 非空时读合成流，否则读 ANCHOR_SRC 文件
  if [ -n "$ANCHOR_CONTENT" ]; then
    printf '%s\n' "$ANCHOR_CONTENT" | grep -qE "$1"
  else
    grep -qE "$1" "$ANCHOR_SRC"
  fi
}

# DWM 属性常量锚点集：输出缺失锚点名（空串 = 全在位）
missing_dwm_anchors() {
  local miss=""
  grep_anchor 'const int _dwmwaNcRenderingPolicy *= *2 *;'       || miss="$miss NCRENDERING_POLICY=2"
  grep_anchor 'const int _dwmwaBorderColor *= *34 *;'            || miss="$miss BORDER_COLOR=34"
  grep_anchor 'const int _dwmwaWindowCornerPreference *= *33 *;' || miss="$miss CORNER_PREFERENCE=33"
  grep_anchor 'const int _dwmwcpDoNotRound *= *1 *;'             || miss="$miss DONOTROUND=1"
  grep_anchor 'const int _dwmwcpRound *= *2 *;'                  || miss="$miss ROUND=2"
  printf '%s' "${miss# }"
}

# 契约锁计数阈值比较（阈值 12 = 11 契约锁 + dwm_frame_bridge_contract_test；
# 实测数来自 LIVE 扫描，阈值来自计划口径——计数从不硬编码）
check_contract_lock_threshold() { # $1=实测文件数
  [ "$1" -ge 12 ]
}

# rg/grep 兼容的多文件搜索：输出命中文件清单（无命中输出空）
search_in_dir() { # $1=pattern  $2=dir  $3=glob
  if [ "$SEARCH_CMD" = "rg" ]; then
    rg -l -g "$3" "$1" "$2" 2>/dev/null || true
  else
    grep -rl --include="$3" "$1" "$2" 2>/dev/null || true
  fi
}

# ---------------------------------------------------------------------------
# static 模式判定项 S01–S10
# ---------------------------------------------------------------------------

# S01 守卫有牙自检：扫描集非空先红 + 合成违规样本正/负控自检
gate_guard_teeth() {
  local required=(
    "lib"
    "test/unit/kernel/window_bridge"
    "windows/runner"
    "lib/kernel/bridge/win32/dwm_frame_bridge.dart"
    "lib/kernel/window_bridge/port/nativeapi_window.dart"
    "windows/runner/flutter_window.cpp"
  )
  local missing=""
  local p
  for p in "${required[@]}"; do
    [ -e "$REPO_ROOT/$p" ] || missing="$missing $p"
  done
  if [ -n "$missing" ]; then
    record_fail S01 "扫描集非空自检失败——必需路径缺失（空扫即绿不是守卫）:${missing# }"
    return 1
  fi
  # 正控：含全部 DWM 常量的合成流必须被判「全在位」；负控：抽掉 corner 常量
  # 的合成流必须被判「缺失 CORNER_PREFERENCE=33」——匹配器无牙则守卫不可信
  local synthetic_full='const int _dwmwaNcRenderingPolicy = 2;
const int _dwmwaBorderColor = 34;
const int _dwmwaWindowCornerPreference = 33;
const int _dwmwcpDoNotRound = 1;
const int _dwmwcpRound = 2;'
  local synthetic_neg='const int _dwmwaNcRenderingPolicy = 2;
const int _dwmwaBorderColor = 34;
const int _dwmwcpDoNotRound = 1;
const int _dwmwcpRound = 2;'
  ANCHOR_CONTENT="$synthetic_full"
  local miss_pos miss_neg
  miss_pos=$(missing_dwm_anchors)
  ANCHOR_CONTENT="$synthetic_neg"
  miss_neg=$(missing_dwm_anchors)
  ANCHOR_CONTENT=""
  local teeth_ok=true
  [ -z "$miss_pos" ] || teeth_ok=false
  case "$miss_neg" in
    *CORNER_PREFERENCE=33*) ;;
    *) teeth_ok=false ;;
  esac
  # 阈值比较逻辑自证：5 必须不过阈值、12 必须过阈值
  if check_contract_lock_threshold 5; then teeth_ok=false; fi
  check_contract_lock_threshold 12 || teeth_ok=false
  if [ "$teeth_ok" = false ]; then
    record_fail S01 "合成违规样本自检失败——守卫自身不可信（正控缺失判定='$miss_pos' / 负控缺失判定='$miss_neg'）"
    return 1
  fi
  record_pass S01 "守卫有牙自检：扫描集非空 + 合成样本正/负控 + 阈值比较逻辑自证通过（rg/grep 兼容层=$SEARCH_CMD）"
  return 0
}

# S02 flutter analyze --no-pub --fatal-infos（0 issue）
gate_flutter_analyze() {
  if ! command -v flutter >/dev/null 2>&1; then
    record_fail S02 "flutter 不在 PATH——工具链缺失，无法判定"
    return 1
  fi
  local out rc
  out=$(cd "$REPO_ROOT" && flutter analyze --no-pub --fatal-infos 2>&1) && rc=0 || rc=$?
  if [ "$rc" -ne 0 ]; then
    record_fail S02 "flutter analyze --no-pub --fatal-infos 退出码 $rc（--fatal-infos 口径要求 0 issue）——证据行："
    printf '%s\n' "$out" | tail -20
    return 1
  fi
  record_pass S02 "flutter analyze --no-pub --fatal-infos：0 issue（$(printf '%s\n' "$out" | tail -1)）"
  return 0
}

# S03 dart format scoped（window 桥面三目录）+ 漂移分类（见头注释口径说明）
FORMAT_DIRS=(lib/kernel/window_bridge lib/kernel/bridge/win32 test/unit/kernel/window_bridge)

file_is_tracked() { # $1=仓库相对路径
  git -C "$REPO_ROOT" ls-files --error-unmatch -- "$1" >/dev/null 2>&1
}

file_preexisting_at_head() { # $1=仓库相对路径；0 = HEAD 已提交且工作树未改动
  git -C "$REPO_ROOT" diff --quiet HEAD -- "$1"
}

gate_dart_format_scoped() {
  if ! command -v dart >/dev/null 2>&1; then
    record_fail S03 "dart 不在 PATH——工具链缺失，无法判定"
    return 1
  fi
  local out rc
  out=$(cd "$REPO_ROOT" && dart format --set-exit-if-changed --output=none "${FORMAT_DIRS[@]}" 2>&1) && rc=0 || rc=$?
  if [ "$rc" -eq 0 ]; then
    record_pass S03 "dart format scoped（window 桥面三目录）：0 差异"
    return 0
  fi
  # 漂移分类：Changed 行 → 归一化路径 → 工作树已动/未跟踪=FAIL，HEAD 预存=INFO
  local drifted=()
  local line path
  while IFS= read -r line; do
    case "$line" in
      Changed\ *) drifted+=("${line#Changed }") ;;
    esac
  done <<< "$out"
  if [ "${#drifted[@]}" -eq 0 ]; then
    record_fail S03 "dart format scoped 退出码 $rc 且无 Changed 行（工具链异常）——证据行："
    printf '%s\n' "$out" | tail -10
    return 1
  fi
  local fail_files=()
  local preexisting=()
  for path in "${drifted[@]}"; do
    path=$(printf '%s' "$path" | tr '\\' '/')
    if file_is_tracked "$path" && file_preexisting_at_head "$path"; then
      preexisting+=("$path")
    else
      fail_files+=("$path")
    fi
  done
  for path in "${preexisting[@]}"; do
    record_info S03 "预存格式漂移（HEAD 已提交且工作树未动，03-01 deferred-items 存档；修复归全仓 format 专项提交，本脚本不越权）：$path"
  done
  if [ "${#fail_files[@]}" -gt 0 ]; then
    record_fail S03 "dart format scoped：工作树改动/新增文件存在格式漂移（活跃回归信号）：${fail_files[*]}"
    return 1
  fi
  record_pass S03 "dart format scoped（window 桥面三目录）：漂移全部为 HEAD 预存（INFO 见上），无活跃漂移"
  return 0
}

# S04 dwm_frame_bridge.dart 在位 + DWM 属性常量锚点（三属性 + 两角值）
gate_dwm_bridge_anchors() {
  local file="$REPO_ROOT/lib/kernel/bridge/win32/dwm_frame_bridge.dart"
  if [ ! -f "$file" ]; then
    record_fail S04 "lib/kernel/bridge/win32/dwm_frame_bridge.dart 不存在"
    return 1
  fi
  ANCHOR_SRC="$file"
  local miss
  miss=$(missing_dwm_anchors)
  ANCHOR_SRC=""
  if [ -n "$miss" ]; then
    record_fail S04 "DWM 属性常量锚点缺失（2/34/33 + DONOTROUND=1/ROUND=2）：$miss"
    return 1
  fi
  record_pass S04 "dwm_frame_bridge.dart 在位且 DWM 属性常量锚点齐全（NCRENDERING=2 / BORDER_COLOR=34 / CORNER_PREFERENCE=33 / DONOTROUND=1 / ROUND=2）"
  return 0
}

# S05 nativeapi_window.dart setFullscreenFrameSuppressed 含 isWindows 门控
gate_iswindows_gate_anchor() {
  local file="$REPO_ROOT/lib/kernel/window_bridge/port/nativeapi_window.dart"
  if [ ! -f "$file" ]; then
    record_fail S05 "lib/kernel/window_bridge/port/nativeapi_window.dart 不存在"
    return 1
  fi
  if ! grep -q 'void setFullscreenFrameSuppressed' "$file"; then
    record_fail S05 "setFullscreenFrameSuppressed 声明缺失（全屏抑制门入口漂移）"
    return 1
  fi
  local body
  body=$(grep -A 12 'void setFullscreenFrameSuppressed' "$file" || true)
  if ! printf '%s\n' "$body" | grep -q 'Platform.isWindows'; then
    record_fail S05 "setFullscreenFrameSuppressed 函数体未含 Platform.isWindows 门控（FS-01③「isWindows + 桥内 HRESULT」口径漂移）——函数体证据："
    printf '%s\n' "$body"
    return 1
  fi
  record_pass S05 "setFullscreenFrameSuppressed 含 Platform.isWindows 门控（isWindows + 桥内 HRESULT 判定口径）"
  return 0
}

# S06 windows/runner 三符号在位（关门专线 / 句柄定位 / 最小尺寸绕行防线）
gate_runner_symbols() {
  local missing=()
  local sym hits
  for sym in SimplerPlayerGetMainWindowHandle SetCloseNotifier SimplerPlayerSetMinWindowSize; do
    hits="$(search_in_dir "$sym" "$REPO_ROOT/windows/runner" '*.cpp')$(search_in_dir "$sym" "$REPO_ROOT/windows/runner" '*.h')"
    if [ -z "$hits" ]; then
      missing+=("$sym")
    fi
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    record_fail S06 "windows/runner 符号缺失（三防线：句柄定位/关门专线/最小尺寸绕行）：${missing[*]}"
    return 1
  fi
  record_pass S06 "windows/runner 三符号在位（SimplerPlayerGetMainWindowHandle / SetCloseNotifier / SimplerPlayerSetMinWindowSize）"
  return 0
}

# S07 契约锁测试文件数 ≥ 12（LIVE 实测计数）
gate_contract_lock_count() {
  local dir="$REPO_ROOT/test/unit/kernel/window_bridge"
  if [ ! -d "$dir" ]; then
    record_fail S07 "test/unit/kernel/window_bridge/ 目录不存在（契约锁测试面整体缺失）"
    return 1
  fi
  local count
  count=$(find "$dir" -maxdepth 1 -type f -name '*_test.dart' | wc -l)
  count=$((count + 0))
  if check_contract_lock_threshold "$count"; then
    record_pass S07 "契约锁测试文件实测 $count 个（阈值 ≥12：11 契约锁 + dwm_frame_bridge_contract_test）"
    return 0
  fi
  record_fail S07 "契约锁测试文件实测 $count 个 < 12（契约锁被削弱——「测试数无解释下降即回滚」口径）"
  return 1
}

# S08 nativeapi import 门观测（只报告不计门禁——正式 gate 归 Phase 4 GUARD-01）
gate_nativeapi_import_observation() {
  local hits
  hits=$(search_in_dir 'import .*package:nativeapi' "$REPO_ROOT/lib" '*.dart')
  local count
  count=$(printf '%s\n' "$hits" | grep -c . || true)
  if [ "$count" -eq 4 ]; then
    record_info S08 "nativeapi import 门观测：lib/ 下 package:nativeapi import 恰 $count 文件（12-nativeapi-capabilities D-01 重开 3 文件 + D-03 单实例接入，12-03 D-04 退役后终态维持；正式 gate 归 Phase 4 GUARD-01）"
  else
    record_info S08 "nativeapi import 门观测：import 文件数 = $count（≠4，与 D-01 转正 + D-03 接入白名单漂移——正式 gate 归 Phase 4 GUARD-01，此处仅观测报告）：$(printf '%s' "$hits" | tr '\n' ' ')"
  fi
  return 0
}

# S09 窗口几何持久化文件 best-effort（找不到 SKIP + 原因，不计 FAIL）
gate_persistence_file() {
  local cands=()
  local f
  if [ -n "${APPDATA:-}" ]; then
    # shellcheck disable=SC2206
    for f in "$APPDATA"/*/shared_preferences.json "$APPDATA"/*/*/shared_preferences.json; do
      [ -f "$f" ] || continue
      case "$f" in
        *[Ss]imple*[Pp]layer* | *[Ss]imple*[Pp]layer*) cands+=("$f") ;;
      esac
    done
  fi
  if [ "${#cands[@]}" -eq 0 ]; then
    record_skip S09 "窗口几何持久化文件：未在 APPDATA 常见路径找到 *simple*player*/shared_preferences.json（best-effort 探测；APPDATA=${APPDATA:-<unset>}）"
    return 0
  fi
  for f in "${cands[@]}"; do
    if grep -q "windowSnapshot" "$f"; then
      record_pass S09 "窗口几何持久化文件在位且含 windowSnapshot 键：$f"
      return 0
    fi
  done
  record_skip S09 "持久化文件存在但未含 windowSnapshot 键（尚未保存窗口几何，或键名/路径漂移）：${cands[*]}"
  return 0
}

# S10 dart format full-repo 严格门禁（Phase 11 FE-HYGIENE-01 永久纪律执行体）
# 四面项目自有 Dart 树零豁免（无 S03 的预存/活跃分类）；tool/dart_skills_lint/**
# 为 vendored 第三方 skills 样例目录，明确排除。与 S03 窗口桥面分类口径双门并存。
FULL_REPO_FORMAT_DIRS=(lib test integration_test scripts)

gate_dart_format_full_repo() {
  if ! command -v dart >/dev/null 2>&1; then
    record_fail S10 "dart 不在 PATH——工具链缺失，无法判定"
    return 1
  fi
  local out rc
  out=$(cd "$REPO_ROOT" && dart format --set-exit-if-changed --output=none "${FULL_REPO_FORMAT_DIRS[@]}" 2>&1) && rc=0 || rc=$?
  if [ "$rc" -eq 0 ]; then
    record_pass S10 "dart format full-repo（lib test integration_test scripts）：0 差异（$(printf '%s\n' "$out" | tail -1)）"
    return 0
  fi
  record_fail S10 "dart format full-repo 存在格式漂移（严格口径退出码 $rc，FE-HYGIENE-01 永久纪律零豁免）——证据行："
  printf '%s\n' "$out" | tail -20
  return 1
}

# ---------------------------------------------------------------------------
# 模式入口：static / test / dwm / all（聚合不短路）
# ---------------------------------------------------------------------------

run_static() {
  echo "== smoke_check.sh static（预算 < 300s，D-09）=="
  # 守卫无牙 = 环境问题，先报错退出 1（空扫即绿不是守卫）
  if ! gate_guard_teeth; then
    echo "FATAL: 扫描集为空/守卫自检失败——static 模式拒绝继续" >&2
    exit 1
  fi
  gate_flutter_analyze || true             # S02
  gate_dart_format_scoped || true          # S03
  gate_dwm_bridge_anchors || true          # S04
  gate_iswindows_gate_anchor || true       # S05
  gate_runner_symbols || true              # S06
  gate_contract_lock_count || true         # S07
  gate_nativeapi_import_observation || true # S08（INFO 观测）
  gate_persistence_file || true            # S09（best-effort）
  gate_dart_format_full_repo || true       # S10（全仓严格口径）
  summary_line static
}

run_test() {
  echo "== smoke_check.sh test（flutter test 全量，显式调用才跑）=="
  if ! command -v flutter >/dev/null 2>&1; then
    record_fail T01 "flutter 不在 PATH——工具链缺失，无法判定"
    summary_line test
    return
  fi
  echo "运行 flutter test --no-pub --timeout 90s（全量约 2-4 分钟）…"
  local out rc
  out=$(cd "$REPO_ROOT" && flutter test --no-pub --timeout 90s 2>&1) && rc=0 || rc=$?
  if [ "$rc" -ne 0 ]; then
    record_fail T01 "flutter test --no-pub --timeout 90s 退出码 $rc（零豁免口径：失败按真实回归排查）——末尾证据行："
    printf '%s\n' "$out" | tail -40
  else
    record_pass T01 "flutter test --no-pub --timeout 90s 全量绿（$(printf '%s\n' "$out" | grep -E 'All tests passed!' | tail -1)）"
  fi
  summary_line test
}

run_dwm() { # 其余参数透传给探针
  echo "== smoke_check.sh dwm（会话期 DWM 属性探针）=="
  local probe="$REPO_ROOT/tool/smoke/dwm_attribute_probe.ps1"
  if [ ! -f "$probe" ]; then
    record_skip DW01 "dwm 属性探针未就绪（tool/smoke/dwm_attribute_probe.ps1 由 03-04 交付；本计划只留接口占位）"
    summary_line dwm
    return
  fi
  echo "委托探针 tool/smoke/dwm_attribute_probe.ps1（03-04 交付，挂点已接通）…"
  local out rc
  out=$(powershell -NoProfile -ExecutionPolicy Bypass -File "$probe" "$@" 2>&1) && rc=0 || rc=$?
  printf '%s\n' "$out"
  # 探针退出码三态映射（dwm_attribute_probe.ps1 头注释契约）：0=PASS / 2=SKIP
  # （目标窗口未找到——会话期应用未存活属正常形态，不计 FAIL）/ 其余=FAIL。
  case "$rc" in
    0) record_pass DW01 "dwm 属性探针运行完成（退出码 0：判读 PASS 或读值模式）" ;;
    2) record_skip DW01 "dwm 属性探针 SKIP（退出码 2：目标窗口未找到，探针自报原因见上；应用存活后重跑）" ;;
    *) record_fail DW01 "dwm 属性探针退出码 $rc（探针自报 FAIL，透传口径）" ;;
  esac
  summary_line dwm
}

run_all() { # 聚合不短路：三种模式全部跑完再定退出码（沿 main 聚合先例）
  echo "== smoke_check.sh all（static + test + dwm 聚合，不短路）=="
  local rc_total=0
  if ! run_static; then rc_total=1; fi
  if ! run_test; then rc_total=1; fi
  if ! run_dwm "$@"; then rc_total=1; fi
  printf 'SMOKE all 聚合：FAIL 总计 %d（static/test/dwm 三模式判定明细见上）\n' "$FAIL_COUNT"
  return "$rc_total"
}

main() {
  local mode="${1:-static}"
  case "$mode" in
    static) run_static ;;
    test)   run_test ;;
    dwm)    shift
            run_dwm "$@" ;;
    all)    shift
            run_all "$@" ;;
    *) printf '未知模式: %s（可用: static|test|dwm|all）\n' "$mode" >&2
       exit 1 ;;
  esac
}

main "$@"
