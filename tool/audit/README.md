# tool/audit/

Phase 15（契约固化与基线盘点）产出的可重跑静态审计脚本集合。

## 设计原则（D21/D23）

- **只读 LIVE 代码，从不硬编码计数。** 任何审计目标（logger 调用点、
  `MemoryMonitor` 调用点、`openGeneration` 引用）的具体数字都来自脚本对
  `lib/` 的实时扫描，不来自任何历史文档的转述。历史数字会漂移（例如
  `package:logger` 调用点历史记录为 121 处/30 文件，LIVE 实测为 84 处/28
  文件），这正是"脚本读 LIVE code"设计要防范并捕获的现象，不是 bug。
- **统计逻辑与输出逻辑分离。** 每个脚本内部的 `count_*` 函数只做计数、
  不 print、不 exit；`format_json`/`format_markdown` 只读计数结果、不重新
  计数。这样"是否失败退出"的判断可以在不改动计数逻辑的前提下独立演进
  （见下方 `--enforce` 一节）。
- **可复现性优先于便利性。** 所有进入输出的 locations / 文件列表数组，
  在序列化前都先 `sort`，保证同一次代码状态下重复运行输出字节级一致
  （`generated_at` 时间戳除外）。

## 脚本清单

### `inventory.sh` — BASE-02 调用点盘点

```bash
bash tool/audit/inventory.sh            # 写入 15-BASELINE-AUDIT.json + .md
bash tool/audit/inventory.sh --stdout   # 打印到 stdout，不写文件（用于可复现性对比）
```

审计三个目标：

1. `package:logger` 风格调用（`log`/`logEngine`/`logBridge`/`logServices`/`logUi` 前缀）
2. `MemoryMonitor.start()`/`.snapshot()` 生产调用点（排除 `memory_monitor.dart`
   自身的 doc-comment 使用示例，避免自引用误报）
3. `openGeneration`/`_openGeneration` 引用（递归扫描整个 `lib/`，不假设只存在
   于某一个已知文件——实际分布在 `fvp_engine.dart` 与 `playback_navigator.dart`
   两处）

输出双格式：`15-BASELINE-AUDIT.json`（机器可读，供下游脚本/规划直接消费）与
`15-BASELINE-AUDIT.md`（人类可读表格视图）。

**验证可复现性：**

```bash
diff <(bash tool/audit/inventory.sh --stdout | grep -v '"generated_at"') \
     <(bash tool/audit/inventory.sh --stdout | grep -v '"generated_at"')
# 期望：空 diff，退出码 0
```

### `contract_completeness.sh` — BASE-01 契约完整性检查

```bash
bash tool/audit/contract_completeness.sh
```

对 `lib/kernel/engine/` 下 7 个 ISP 接口文件动态提取每个公开成员（getter/方法）
签名，检查其上方 `///` 文档块是否含至少一个契约标签行
（`requires:`/`ensures:`/`states:`/`modifies:`/`throws:`），或该接口顶部存在
类级组契约块（`EngineStateView` 等只读接口适用）。

成员数量为脚本动态提取，不依赖任何文档中写死的数字（例如 CONTEXT.md 曾写
`EngineStateView` 有"12 个"getter，但 LIVE 代码实际是 13 个 `ValueNotifier`
getter + 1 个 `mediaInfo` getter + `dispose()` = 15 个成员——脚本以此为准）。

Phase 15 阶段（契约文档尚未撰写）运行此脚本，6 个控制类接口会报告"缺失契约
标签"——这是预期结果，不是失败。Plan 02 撰写契约后，此脚本成为自动化验收
工具，替代人工逐个核对成员是否有契约。

### `window_gates.sh` — GUARD-01 四门聚合审计（Phase 4, Plan 02; D-06/02-RULING §六）

```bash
bash tool/audit/window_gates.sh            # 四门聚合（默认 all，不短路，末尾汇总行）
bash tool/audit/window_gates.sh events     # 单门①：nativeapi 事件订阅审计
bash tool/audit/window_gates.sh platform   # 单门②：Platform.isX 白名单审计
bash tool/audit/window_gates.sh runner     # 单门③：runner 导出符号数核对
bash tool/audit/window_gates.sh nativeapi  # 单门④：nativeapi_usage_gate
```

stdout-only 三铁律（只读无文件写入无网络无输入面 / rg-grep 兼容层 / exit 0=pass、
exit 1=fail 带证据行）逐条沿用 kernel_logger_gate.sh 先例；守卫有牙双牙内建
（扫描集空先红 + 合成违规样本自检必命中，沿守卫测试 sanity/自检红先例与
smoke_check.sh S01 模式）。白名单清单可硬编码（裁决规格），命中数必须来自实时
扫描（D21 铁律）。

四门口径一句话：

1. **events** — lib/kernel/window_bridge 剥注释后匹配事件订阅调用形状黑名单 +
   层内 import 门；黑名单正则与守卫测试 `_subscriptionShapePattern` 同口径（同一
   正则同一判定，GUARD-02 不弱化——脚本侧只增检查不动测试断言）。
2. **platform** — lib/ 剥注释后匹配 `Platform\.is[A-Z]`；命中文件必须全部在
   2026-11-28 LIVE 冻结的 6 文件白名单内（白名单外新增 = 门红，新平台分支必须走
   WindowPlatformProfile 收口）。
3. **runner** — 04-BASELINE §4④ 冻结 6 符号逐个 LIVE grep 定义点（windows/runner +
   macos/Runner + linux/runner）；同步变体 `SimplerPlayerShowOpenDialog` 判定滤除
   Async 后缀行（存在性核对，lib/ 零 Dart 消费）。
4. **nativeapi（nativeapi_usage_gate）** — import 门（lib/ 下 package:nativeapi
   import 与白名单集合全等，双向）+ na.* 符号白名单（盘点 §1.1–1.4 权威 46 符号，
   grep 级 11 roots）。规格文件名 nativeapi_usage_gate.sh 保留为聚合脚本内门函数名
   （D-06）。

门④白名单扩展注记（两行存档）：

- **DWM 属性 33 扩展**（D-06）：Phase 3 路线 A 已在 dwm_frame_bridge.dart 直调
  DWMWA_WINDOW_CORNER_PREFERENCE=33（dart:ffi 原生直调），属窗口命令面合法扩展；
  该文件不 import nativeapi，扩展以脚本头注记行存在，不产生额外 na.* 白名单项。
- **drop 组扩展（仅 option-a 分支——未采用）**：D-01 依赖块激活 drop_target 时白名单
  扩第 3 文件 drop_target_adapters.dart + na.DropTarget/DropTarget*Event/ListenerId
  符号组；实测 explorer.exe 冻结已归档禁用（04-DROP-TARGET-COMPARISON.md，上游
  issue libnativeapi/nativeapi#57），**option-b 回退生效 = 2 文件原规格（RULING §六），
  drop 组不写入**；分支判定依据与日期注记在脚本头注释（规格重开需新裁决）。

挂载决策存档（RULING §六 deferred 项在本计划落定）：**本地 verify.sh 常驻 + CI
不动**——scripts/verify.sh 四步化（format → analyze → window_gates → test），
set -euo pipefail 下门红即中止提交前流程，是 ROADMAP SC1「从 R1 起每步运行全绿」
的执行机制；CI 沿 analyze/test 直接调用形态保持，后续接 CI 留独立事务。

## `--enforce` 演进路径（占位，语义留 Phase 17 填充）

D23 锁定的设计是：同一套统计脚本未来只需新增一个 `--enforce` flag 分支，
调用现有的 `count_*` 函数、把返回值与某个阈值比较，达标则正常退出、超标则
非零退出——不需要重写任何计数逻辑本身。

Phase 15 不实现 `--enforce` 本身（语义、阈值、CI 集成方式留给 Phase 17
LOG-01 决定），但脚本结构已经满足这一演进路径的前提条件：计数函数与
格式化/输出函数是分离的独立函数，计数结果以 shell 变量形式返回，可以被
未来新增的 `--enforce` 分支直接复用而不触碰 `count_*` 函数体。

## 环境依赖

脚本优先使用 `ripgrep`（`rg`）；若当前 shell 环境未安装 `rg` 二进制（例如
部分 Windows Git Bash 终端只带有 GNU `grep`），脚本会自动降级为
`grep -P`（PCRE 模式）等价实现，产出的计数结果与 `rg` 后端完全一致——两种
后端已在本次 Phase 15 执行中交叉验证过（`grep -P` 版本产出的 84/28/2/2 与
`rg` 版本一致）。日常开发建议安装 `rg` 以获得更快的执行速度，但脚本本身
不强制要求。
