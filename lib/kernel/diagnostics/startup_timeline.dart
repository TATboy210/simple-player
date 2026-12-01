import 'package:flutter/foundation.dart' show kReleaseMode;

import 'kernel_logger.dart';

/// 启动计时器 — 纯诊断工具（单一职责：测量并记录启动时序）。
///
/// 打点式 API：线性启动序列中按序调用 [mark]，相邻打点之差即该阶段耗时；
/// 全部就绪后调用 [ready]，以单条结构化日志输出逐阶段耗时（与
/// ResizeFrameMetrics 的 toContext 同风格，便于 grep 与机器解析）。
///
/// 不持有任何 UI 状态 — 原 StartupCoordinator 的进度广播随生产不可达的
/// 进度 Splash 一并移除；窗口初始化失败等用户可见错误态由 PlayerFeature /
/// App 自行渲染，与本计时器无关。
///
/// 用法：
/// ```dart
/// final timeline = StartupTimeline();
/// timeline.mark(StartupTimeline.phaseInfrastructure); // 窗口服务就绪后
/// timeline.mark(StartupTimeline.phasePlayerInit);     // 播放器服务就绪后
/// timeline.ready();                                   // 输出 Timeline 日志
/// ```
final class StartupTimeline {
  /// 阶段锚点常量 — 避免调用方散落裸字符串导致口径漂移。
  static const phaseInfrastructure = 'infrastructure';

  /// PlayerServices 初始化段起点（v0.0.9 P1 启动打点细化）—
  /// `playerServicesMs` 即 services.init() 段耗时（engine/controller/
  /// settings 等串行构造），此前粗粒度 playerInit 无法区分慢点。
  static const phasePlayerServices = 'playerServices';

  /// 播放列表恢复排程锚点 — restoreFromDisk 已移出启动关键路径
  /// （unawaited），`restoreDispatchMs` ≈ 0；若未来有人把 await 加回
  /// 关键路径，此段耗时会显著变大，作为回归锚。
  static const phaseRestoreDispatch = 'restoreDispatch';
  static const phasePlayerInit = 'playerInit';

  // --- G4 启动锚点常量（FE-BASE-01 A 列字段名定版）---

  /// 首帧栅格化锚 — waitUntilFirstFrameRasterized 完成即打点（真实首帧
  /// 时延的测量终点；research 盘点二 §2.3：此前真实首帧耗时只活在
  /// reveal 超时 warn 的迟到补记文本里）。
  static const phaseFirstFrameRasterized = 'firstFrameRasterized';

  /// 亮窗锚 — windowService.reveal() 成功即打点（「窗口出现=内容可见」
  /// 时延的测量终点）。
  static const phaseRevealed = 'revealed';

  /// 首内容帧锚 — 首个非空壳内容帧。F10 (FE-RESP-02) 起触发点前移到渐进壳
  /// 首帧（player_feature initState postFrameCallback；此前壳帧是空壳，
  /// research 盘点二 §2.1）——壳含品牌 + 打开按钮 + 极光背景，语义
  /// 「首个非空壳内容帧」不变，口径为**壳帧**。真实内容帧口径由 additive
  /// [phaseContentReady] 承载（同口径对照 FE-BASELINE）。
  /// B1 路线 b：本锚不再是输出触发锚（记录与输出触发拆分，见
  /// [_anchorTriggerSet]）。
  static const phaseFirstContentFrame = 'firstContentFrame';

  /// 真实内容帧锚（F10 additive，B1-2 取舍 = 加）— _ready 置位后的首帧
  /// （post-ready 真源实例挂载帧），与 FE-BASELINE 2064/2419 的「真实内容
  /// 帧」口径同口径对照。firstContentFrame（壳帧口径）与本锚的差值即
  /// 「壳 → 真实内容」段；对照叙述禁把壳帧口径与基线并列成「内容提前」。
  static const phaseContentReady = 'contentReady';

  StartupTimeline({
    KernelLogger? logger,
    Duration Function()? monotonicNow,
    // 注入 seam — 测试传 false 验证 Release no-op 全链（kReleaseMode 是
    // 编译期常量, 单测内恒 false, 无注入则 Release 分支不可达）。跨库测试
    // 无法引用私有名, 故用公开参数名而非 this._enabled 初始化形参
    //（ResizeFrameMetrics/VideoTextureResizeProbe 的 this._enabled 先例
    // 在测试侧不可引用, 其 Release 分支因此从未有测试覆盖）。
    bool enabled = !kReleaseMode,
  }) : _logger = logger ?? KernelLogger.I,
       // ignore: prefer_initializing_formals
       _enabled = enabled,
       // G4 锚点时钟 — 与下方 _stopwatch 完全独立的第二只表（见其注释）。
       _anchorStopwatch = monotonicNow == null ? (Stopwatch()..start()) : null,
       _monotonicNow = monotonicNow;

  final KernelLogger _logger;

  /// 纯诊断工具 — Release 下零价值：Stopwatch 不启动、打点即丢弃，
  /// mark/ready/anchor 全链路 no-op（P2 诊断瘦身，调用方无需感知）。
  final bool _enabled;

  /// 必须在字段初始化时 start — P2 瘦身曾误删 ..start() 致 elapsed 恒 0,
  /// 全部打点归零 (2026-10-03 UAT 实证)。Release 下闲置 Stopwatch 仅是
  /// 一个惰性读时钟对象, 成本可忽略 (mark/ready 已由 _enabled 早退)。
  ///
  /// 注意：此表会被 [ready] `stop()` — 停表后 elapsed 冻结在 stop 时刻，
  /// 之后再读只会得到同一冻结值。G4 锚点时间戳禁止复用此表（锚点走
  /// 下方独立的 [_anchorStopwatch]，构造即 start 且永不 stop）。
  final Stopwatch _stopwatch = Stopwatch()..start();

  /// G4 锚点专用时钟 — 构造即 start、**永不 stop**（与 [_stopwatch] 被
  /// [ready] 停表相对）。测试经构造参数 `monotonicNow` 注入确定性时钟
  /// （沿 VideoTextureResizeProbe 的注入先例）：注入时此表保持 null。
  final Stopwatch? _anchorStopwatch;
  final Duration Function()? _monotonicNow;

  /// 锚点时间戳表（µs，锚点时钟起点 = 构造时刻）— 同名锚点以首点为准。
  final Map<String, int> _anchorUs = {};

  /// startup_anchors 一次性输出触发集（B1 路线 b）— 三 G4 锚 +
  /// [phaseContentReady] 同口径对照锚。记录与输出触发拆分：[anchor] 任意
  /// 时刻首点记录不变（putIfAbsent 语义不变）；触发集内全部锚点已记录
  /// （最后到达者）才输出一次 — 解除「壳帧先到 → 带 null 字段输出并丢弃
  /// 真实值」的静默垃圾形态（W-NEW-1：触发集含 contentReady，正常会话
  /// 输出时各 Ms 字段全已记录）；缺锚（degraded-reveal 等）整体不输出，
  /// 失败路径如实成文。
  static const List<String> _anchorTriggerSet = <String>[
    phaseFirstFrameRasterized,
    phaseRevealed,
    phaseFirstContentFrame,
    phaseContentReady,
  ];

  /// G8 reveal 超时结构化计数 — main.dart 超时路径置 1，随 startup_anchors
  /// 输出（基线采集可机器数出超时次数，不再只活在 warn 文本里）。
  int _revealTimeoutCount = 0;

  /// 有序打点表 — Dart Map 保持插入序，遍历即可还原阶段先后。
  final Map<String, int> _marks = {};

  bool _reported = false;

  /// startup_anchors 已输出（重复输出 no-op — 与 [_reported] 同纪律）。
  bool _anchorsReported = false;

  /// 记录一个时间点。重复标记同一阶段以首点为准；[ready] 后为 no-op。
  void mark(String phase) {
    if (!_enabled || _reported) return;
    _marks.putIfAbsent(phase, () => _stopwatch.elapsedMilliseconds);
  }

  /// 结束计时并输出结构化启动耗时日志；重复调用为 no-op。
  ///
  /// side effect: 停止内部 Stopwatch 并向 kernel logger 发出一条 info 记录，
  /// context 字段形如 `<phase>Ms` + `totalMs`（保留一位小数）。
  void ready() {
    if (!_enabled || _reported) return;
    _reported = true;

    var previousMs = 0;
    final context = <String, Object?>{};
    for (final entry in _marks.entries) {
      context['${entry.key}Ms'] = entry.value - previousMs;
      previousMs = entry.value;
    }
    _stopwatch.stop();
    context['totalMs'] = _stopwatch.elapsedMicroseconds / 1000;

    _logger.info('startup_timeline', context: context);
  }

  // --- G4 启动锚点 API（独立于上方停表的测量面，既有 mark/ready 逐字不动）---

  /// 当前锚点时刻（µs）— 注入时钟优先，缺省读独立的、永不停表的
  /// [_anchorStopwatch]（[ready] 停表后此钟仍递增）。
  int _nowAnchorUs() {
    final injected = _monotonicNow?.call();
    if (injected != null) return injected.inMicroseconds;
    return _anchorStopwatch?.elapsedMicroseconds ?? 0;
  }

  /// 记录一个 G4 启动锚点（[phaseFirstFrameRasterized] /
  /// [phaseRevealed] / [phaseFirstContentFrame] / [phaseContentReady]）。
  ///
  /// 与 [mark]/[ready] 的停表完全解耦：锚点无论发生在 [ready] 之前还是
  /// 之后都被记录（时间戳来自永不停表的锚点时钟，ready 后仍递增）。
  /// 同名锚点以首点为准；B1 输出触发不变量 = 触发集（[_anchorTriggerSet]）
  /// 内全部锚点已记录，最后到达者触发一次性输出 — firstContentFrame
  /// （壳帧）先到时输出等待其余锚点；重复输出 no-op；Release（_enabled
  /// =false）全链 no-op。
  void anchor(String name) {
    if (!_enabled || _anchorsReported) return;
    _anchorUs.putIfAbsent(name, _nowAnchorUs);
    for (final required in _anchorTriggerSet) {
      if (!_anchorUs.containsKey(required)) return;
    }
    _reportAnchors();
  }

  /// G8 — reveal 超时结构化计数：main.dart 首帧等待超时路径调用一次，
  /// startup_anchors 记录 revealTimeoutCount=1。Release 下 no-op。
  void noteRevealTimeout() {
    if (!_enabled) return;
    _revealTimeoutCount = 1;
  }

  /// 输出 startup_anchors — 单条 debug 结构化记录（machine-readable，
  /// grep 单面可解析，沿 resize_frame_metrics 的 context 风格）。
  ///
  /// schema（FE-BASE-01 A 列字段名定版 + F10 additive 尾部追加，改动须同步
  /// startup_timeline_test 锁字段用例）：schemaVersion: 1 /
  /// firstFrameRasterizedMs / revealedMs / firstContentFrameMs /
  /// revealTimeoutCount（相对锚点时钟的毫秒，µs~/1000 取整）/
  /// contentReadyMs（additive 同口径对照锚）。既有四字段位置/名称/语义
  /// 守恒；parse_metrics.py 按字段名选取不受追加影响。缺锚防御：触发集
  /// 齐后才输出（触发集内缺锚不可达），保留作鲁棒性防御 — 已到锚输出
  /// 实测值、缺锚字段置 null，不抛。
  void _reportAnchors() {
    _anchorsReported = true;

    int? msOf(String name) {
      final us = _anchorUs[name];
      return us == null ? null : us ~/ 1000;
    }

    _logger.debug(
      'startup_anchors',
      context: <String, Object?>{
        'schemaVersion': 1,
        'firstFrameRasterizedMs': msOf(phaseFirstFrameRasterized),
        'revealedMs': msOf(phaseRevealed),
        'firstContentFrameMs': msOf(phaseFirstContentFrame),
        'revealTimeoutCount': _revealTimeoutCount,
        'contentReadyMs': msOf(phaseContentReady),
      },
    );
  }
}
